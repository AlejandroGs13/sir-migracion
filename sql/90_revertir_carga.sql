-- Deletes the records loaded by 20_carga.sql, using the map in sir_migracion.migracion.
-- Records created by the application are never deleted. If the application changed
-- a loaded record in any way, or anything else refers to it, nothing is deleted.
-- Usage: psql -X -1 -v ON_ERROR_STOP=1 [-v lote=12] -f sql/90_revertir_carga.sql
--
-- Once antecedents are linked (30_antecedentes.sql), a batch that others point to
-- can only be reverted together with them, that is, without -v lote.
--
-- Needs a superuser: foreign key triggers are off during the delete, because most
-- of those columns have no index and each check would read a whole table. The
-- checks below do that work once, before deleting.

\set ON_ERROR_STOP on
SAVEPOINT exige_transaccion;  -- fails here, before any change, when -1 is missing
SET client_min_messages = warning;
SET work_mem = '256MB';
\if :{?lote}
\else
    \set lote 0
\endif

SELECT pg_advisory_xact_lock(hashtext('sir_migracion.carga'));
-- Reads go on; writes wait, including inserts of rows that point to these tables.
LOCK TABLE service_record.registro_servicio, service_record.solicitante, service_record.propiedad, service_record.subdivision,
    service_record.datos_arrendamiento, service_record.datos_sentencia, service_record.datos_anotacion_marginal,
    service_record.multiple_operaciones, service_record.pago, service_record.interesado, service_record.antecedentes,
    service_record.datos_operacion,
    -- these hold record ids without a foreign key, so they need their own lock
    service_record.registro_servicio_asignacion, service_record.registro_servicio_life, service_record.acervo_versiones,
    service_record.incidencias IN EXCLUSIVE MODE;

CREATE TEMP TABLE lote_revertir ON COMMIT DROP AS
SELECT id FROM sir_migracion.lote WHERE fase = 'carga' AND estado = 'terminado' AND :lote IN (0, id);
SELECT set_config('sir.lote', (:lote)::text, true);

CREATE TEMP TABLE revertir ON COMMIT DROP AS
SELECT r.id, r.solicitante_id, r.propiedad_id, r.subdivision_id, r.datos_arrendamiento_id, r.datos_sentencia_id,
       r.detalles_anotacion_marginal_id, r.datos_multi_operacione_id
FROM sir_migracion.migracion m JOIN service_record.registro_servicio r ON r.id = m.registro_servicio_id
WHERE m.lote_id IN (SELECT id FROM lote_revertir);
ANALYZE revertir;

-- Every row to delete.
CREATE TEMP TABLE borrar (tabla regclass, id bigint, PRIMARY KEY (tabla, id)) ON COMMIT DROP;
INSERT INTO borrar
SELECT DISTINCT d.tabla::regclass, d.id FROM revertir CROSS JOIN LATERAL (VALUES
    ('service_record.registro_servicio', revertir.id::bigint), ('service_record.solicitante', solicitante_id), ('service_record.propiedad', propiedad_id),
    ('service_record.subdivision', subdivision_id), ('service_record.datos_arrendamiento', datos_arrendamiento_id),
    ('service_record.datos_sentencia', datos_sentencia_id), ('service_record.datos_anotacion_marginal', detalles_anotacion_marginal_id),
    ('service_record.multiple_operaciones', datos_multi_operacione_id)) d(tabla, id)
WHERE d.id IS NOT NULL;
INSERT INTO borrar SELECT 'service_record.pago'::regclass, t.id            FROM service_record.pago t            JOIN revertir r ON r.id = t.registro_servicio_id;
INSERT INTO borrar SELECT 'service_record.interesado'::regclass, t.id      FROM service_record.interesado t      JOIN revertir r ON r.id = t.registro_servicio_id;
INSERT INTO borrar SELECT 'service_record.antecedentes'::regclass, t.id    FROM service_record.antecedentes t    JOIN revertir r ON r.id = t.registro_servicio_id;
INSERT INTO borrar SELECT 'service_record.datos_operacion'::regclass, t.id FROM service_record.datos_operacion t JOIN revertir r ON r.id = t.registro_servicio_id;
ANALYZE borrar;

DO $$
DECLARE
    f record;
    n bigint;
BEGIN
    IF current_setting('sir.lote') <> '0' AND NOT EXISTS (SELECT 1 FROM lote_revertir) THEN
        RAISE EXCEPTION 'batch % is not a finished load; nothing was deleted', current_setting('sir.lote');
    END IF;

    -- The application does not raise registro_servicio.version when only a party, a
    -- payment or the property changes, so the content is compared with the load.
    SELECT count(*) INTO n
    FROM sir_migracion.migracion m
    JOIN sir_migracion.huellas(ARRAY(SELECT id FROM lote_revertir)) h ON h.registro_id = m.registro_servicio_id
    WHERE m.huella IS DISTINCT FROM h.huella;
    IF n > 0 THEN RAISE EXCEPTION '% loaded records changed after the load; nothing was deleted', n; END IF;

    -- References from rows that stay: foreign keys, and columns that hold record ids without one.
    FOR f IN
        SELECT c.conrelid::regclass AS tabla, a.attname AS columna, c.confrelid::regclass AS destino
        FROM pg_constraint c JOIN pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = c.conkey[1]
        WHERE c.contype = 'f' AND c.confrelid IN (SELECT DISTINCT b.tabla FROM borrar b)
        UNION
        SELECT a.attrelid::regclass, a.attname, 'service_record.registro_servicio'::regclass
        FROM pg_attribute a JOIN pg_class k ON k.oid = a.attrelid
        WHERE k.relkind = 'r' AND k.relnamespace = 'service_record'::regnamespace AND a.atttypid IN ('int4'::regtype, 'int8'::regtype)
          AND a.attname IN ('registro_servicio_id', 'servicio_id', 'service_record_id', 'antecedente_registro_id')
    LOOP
        EXECUTE format('SELECT count(*) FROM %s t JOIN borrar b ON b.tabla = %L::regclass AND b.id = t.%I', f.tabla, f.destino, f.columna)
             || CASE WHEN f.tabla IN (SELECT b.tabla FROM borrar b)
                     THEN format(' WHERE NOT EXISTS (SELECT 1 FROM borrar d WHERE d.tabla = %L::regclass AND d.id = t.id)', f.tabla) ELSE '' END
        INTO n;
        IF n > 0 THEN RAISE EXCEPTION '%.% refers to loaded records % times; nothing was deleted', f.tabla, f.columna, n; END IF;
    END LOOP;
    SELECT count(*) INTO n FROM service_record.incidencias i CROSS JOIN LATERAL unnest(i.record_id_baja) u(id) JOIN revertir r ON r.id = u.id;
    IF n > 0 THEN RAISE EXCEPTION 'service_record.incidencias.record_id_baja refers to loaded records % times; nothing was deleted', n; END IF;

    SET LOCAL session_replication_role = replica;
    FOR f IN SELECT DISTINCT tabla FROM borrar LOOP
        EXECUTE format('DELETE FROM %s t USING borrar b WHERE b.tabla = %L::regclass AND b.id = t.id', f.tabla, f.tabla);
    END LOOP;
    SET LOCAL session_replication_role = origin;
END $$;

DELETE FROM sir_migracion.migracion WHERE lote_id IN (SELECT id FROM lote_revertir);
UPDATE sir_migracion.lote SET estado = 'revertido'
WHERE id IN (SELECT id FROM lote_revertir) OR (:lote = 0 AND fase = 'antecedentes' AND estado = 'terminado');

SELECT count(*) AS registros_revertidos FROM revertir;
