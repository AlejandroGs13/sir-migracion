-- Phase 0: schemas and control tables of the SIR migration.
-- Runs in the IFREO database. Idempotent; never drops or changes existing data.
-- Usage: psql -X -1 -v ON_ERROR_STOP=1 -f sql/00_esquemas.sql
--
-- sirdba1_migracion (previous, Flyway-owned) is left untouched on purpose.

\set ON_ERROR_STOP on
SAVEPOINT exige_transaccion;  -- fails here, before any change, when -1 is missing
SET client_min_messages = warning;

CREATE SCHEMA IF NOT EXISTS sir_staging;    -- typed and validated SIR rows (phase 1)
CREATE SCHEMA IF NOT EXISTS sir_migracion;  -- control: batches, map and incidents

-- The seven SIR register tables; the names match sir_raw.
CREATE TABLE IF NOT EXISTS sir_migracion.tabla_origen (
    nombre text PRIMARY KEY
);
INSERT INTO sir_migracion.tabla_origen (nombre) VALUES
    ('imxlibros01'), ('imxhipotecas'), ('imxarrendamiento'), ('imxac'),
    ('imxresoluciones'), ('imxplanestatal'), ('imxoperacion')
ON CONFLICT DO NOTHING;

-- One row per executed batch: progress, reconciliation and rollback unit.
CREATE TABLE IF NOT EXISTS sir_migracion.lote (
    id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    fase          text        NOT NULL CHECK (fase IN ('validacion', 'carga', 'documentos', 'antecedentes')),
    tabla_origen  text        REFERENCES sir_migracion.tabla_origen,
    seccion_id    int         CHECK (seccion_id BETWEEN 1 AND 9),
    estado        text        NOT NULL DEFAULT 'en_proceso'
                              CHECK (estado IN ('en_proceso', 'terminado', 'fallido', 'revertido')),
    inicio        timestamptz NOT NULL DEFAULT clock_timestamp(),
    fin           timestamptz,
    filas_leidas  bigint      NOT NULL DEFAULT 0,
    filas_escritas bigint     NOT NULL DEFAULT 0,
    mensaje       text,
    CHECK ((estado = 'en_proceso') = (fin IS NULL))
);

-- SIR row -> IFREO record. The primary key is what makes the load idempotent.
-- No foreign key to service_record: this tool must not constrain the application
-- tables. Reconciliation reports records that no longer exist.
CREATE TABLE IF NOT EXISTS sir_migracion.migracion (
    tabla_origen         text   NOT NULL REFERENCES sir_migracion.tabla_origen,
    id_gabinete          bigint NOT NULL,
    seccion_id           int    NOT NULL CHECK (seccion_id BETWEEN 1 AND 9),
    lote_id              bigint NOT NULL REFERENCES sir_migracion.lote,
    registro_servicio_id int    NOT NULL UNIQUE,
    PRIMARY KEY (tabla_origen, id_gabinete)
);
CREATE INDEX IF NOT EXISTS migracion_lote_idx ON sir_migracion.migracion (lote_id);

-- Validation findings, keyed by SIR row so they exist before the load.
-- They stay here and are NOT application incidents (service_record.incidencias).
CREATE TABLE IF NOT EXISTS sir_migracion.incidencias (
    id           bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    tabla_origen text        NOT NULL REFERENCES sir_migracion.tabla_origen,
    id_gabinete  bigint      NOT NULL,
    lote_id      bigint      NOT NULL REFERENCES sir_migracion.lote,
    campo        text        NOT NULL,
    valor_sir    text,
    codigo       text        NOT NULL,
    severidad    text        NOT NULL CHECK (severidad IN ('error', 'observacion')),
    mensaje      text        NOT NULL,
    solventado   boolean     NOT NULL DEFAULT false,
    fecha        timestamptz NOT NULL DEFAULT now(),
    UNIQUE (tabla_origen, id_gabinete, campo, codigo)
);
CREATE INDEX IF NOT EXISTS incidencias_lote_idx ON sir_migracion.incidencias (lote_id);

-- Fingerprint of a record as it was loaded, with everything that hangs from it.
-- The rollback compares it to know whether the application changed the record.
ALTER TABLE sir_migracion.migracion ADD COLUMN IF NOT EXISTS huella numeric;

CREATE OR REPLACE FUNCTION sir_migracion.huella_fila(j jsonb) RETURNS numeric LANGUAGE sql IMMUTABLE AS $$
    SELECT hashtextextended(jsonb_strip_nulls(j)::text, 0)::numeric
$$;

-- Current fingerprint of the records of some batches. NULL columns do not count, so
-- a new empty column in the application does not change it. It is a function with a
-- text body on purpose: a view would block changes to the application tables.
CREATE OR REPLACE FUNCTION sir_migracion.huellas(lotes bigint[]) RETURNS TABLE (registro_id int, huella numeric)
LANGUAGE sql STABLE SET timezone = 'UTC' AS $$
    WITH r AS MATERIALIZED (
        SELECT t.id, t.solicitante_id, t.propiedad_id, t.subdivision_id, t.datos_arrendamiento_id, t.datos_sentencia_id,
               t.detalles_anotacion_marginal_id, t.datos_multi_operacione_id
        FROM sir_migracion.migracion m JOIN service_record.registro_servicio t ON t.id = m.registro_servicio_id
        WHERE m.lote_id = ANY (lotes)
    ), fila(id, j) AS (
        SELECT r.id, to_jsonb(t) FROM r JOIN service_record.registro_servicio t ON t.id = r.id
        UNION ALL SELECT r.id, to_jsonb(t) FROM r JOIN service_record.solicitante t ON t.id = r.solicitante_id
        UNION ALL SELECT r.id, to_jsonb(t) FROM r JOIN service_record.propiedad t ON t.id = r.propiedad_id
        UNION ALL SELECT r.id, to_jsonb(t) FROM r JOIN service_record.subdivision t ON t.id = r.subdivision_id
        UNION ALL SELECT r.id, to_jsonb(t) FROM r JOIN service_record.datos_arrendamiento t ON t.id = r.datos_arrendamiento_id
        UNION ALL SELECT r.id, to_jsonb(t) FROM r JOIN service_record.datos_sentencia t ON t.id = r.datos_sentencia_id
        UNION ALL SELECT r.id, to_jsonb(t) FROM r JOIN service_record.datos_anotacion_marginal t ON t.id = r.detalles_anotacion_marginal_id
        UNION ALL SELECT r.id, to_jsonb(t) FROM r JOIN service_record.multiple_operaciones t ON t.id = r.datos_multi_operacione_id
        UNION ALL SELECT r.id, to_jsonb(t) FROM r JOIN service_record.pago t ON t.registro_servicio_id = r.id
        UNION ALL SELECT r.id, to_jsonb(t) FROM r JOIN service_record.interesado t ON t.registro_servicio_id = r.id
        UNION ALL SELECT r.id, to_jsonb(t) FROM r JOIN service_record.antecedentes t ON t.registro_servicio_id = r.id
        UNION ALL SELECT r.id, to_jsonb(t) FROM r JOIN service_record.datos_operacion t ON t.registro_servicio_id = r.id
    )
    SELECT id, sum(sir_migracion.huella_fila(j)) FROM fila GROUP BY id
$$;

-- SIR acts written differently from the IFREO catalog. By name, because catalog
-- ids may differ between databases. Add here the ones the business area confirms.
CREATE TABLE IF NOT EXISTS sir_migracion.equivalencia_acto (
    seccion_id    int  NOT NULL CHECK (seccion_id BETWEEN 1 AND 9),
    acto_sir      text NOT NULL,
    acto_catalogo text NOT NULL,
    PRIMARY KEY (seccion_id, acto_sir)
);
INSERT INTO sir_migracion.equivalencia_acto VALUES
    (1, 'COMPRA VENTA PRIVADA', 'COMPRAVENTA PRIVADA'),
    (1, 'PROCEDE',              'PROCEDE / INSUS / RAN / CORETT')
ON CONFLICT DO NOTHING;

COMMENT ON SCHEMA sir_migracion IS 'Control de la migración manual de SIR (repositorio sir-migracion)';
COMMENT ON SCHEMA sir_staging IS 'Datos de SIR tipados y validados, previos a la carga en IFREO';
COMMENT ON COLUMN sir_migracion.incidencias.severidad IS 'error: dato comprobablemente incorrecto; observacion: dato por revisar que no es un error';

-- Rows of service_record.tramite_documentos written by each batch of 40_documentos.sql.
CREATE TABLE IF NOT EXISTS sir_migracion.lote_documentos (
    lote_id   bigint PRIMARY KEY REFERENCES sir_migracion.lote (id),
    primer_id integer NOT NULL,
    ultimo_id integer NOT NULL,
    filas     bigint NOT NULL,
    huella    numeric NOT NULL
);

-- Rows and fingerprint of a range of documents, to notice any later change.
CREATE OR REPLACE FUNCTION sir_migracion.huella_documentos(primero integer, ultimo integer, OUT filas bigint, OUT huella numeric)
LANGUAGE sql STABLE SET datestyle = 'ISO' AS $$
    SELECT count(*), coalesce(sum(hashtextextended(ROW(t.id, t.servicio_id, t.id_documento, t.nombre_documento, t.id_tipo_documento, t.numero_pagina,
        t.nombre_archivo, t.ruta_base, t.ruta_directorio, t.fecha_creacion, t.fecha_modificacion)::text, 0)), 0)
    FROM service_record.tramite_documentos t WHERE t.id BETWEEN primero AND ultimo
$$;
