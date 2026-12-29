-- Phase 0: schemas and control tables of the SIR migration.
-- Runs in the IFREO database. Idempotent; never drops or changes existing data.
-- Usage: psql -X -1 -v ON_ERROR_STOP=1 -f sql/00_esquemas.sql
--
-- sirdba1_migracion (previous, Flyway-owned) is left untouched on purpose.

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
