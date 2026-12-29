-- Deletes the records loaded by 20_carga.sql, using the map in sir_migracion.migracion.
-- Records created by the application are never deleted. If any loaded record was
-- already edited or referenced by the application, it stops and deletes nothing.
-- Usage: psql -X -1 -v ON_ERROR_STOP=1 [-v lote=12] -f sql/90_revertir_carga.sql
--
-- Needs a superuser: foreign key triggers are off during the delete, because most
-- of those columns have no index and each check would read a whole table. The
-- checks below and at the end do that work once.

SET client_min_messages = warning;
SET work_mem = '256MB';
\if :{?lote}
\else
    \set lote 0
\endif

SELECT pg_advisory_xact_lock(hashtext('sir_migracion.carga'));
LOCK TABLE service_record.registro_servicio IN SHARE ROW EXCLUSIVE MODE;

CREATE TEMP TABLE revertir ON COMMIT DROP AS
SELECT r.id, m.lote_id, r.solicitante_id, r.propiedad_id, r.subdivision_id, r.datos_arrendamiento_id, r.datos_sentencia_id,
       r.detalles_anotacion_marginal_id, r.datos_multi_operacione_id, r.version, r.status_id, r.origen_id
FROM sir_migracion.migracion m JOIN service_record.registro_servicio r ON r.id = m.registro_servicio_id
WHERE :lote IN (0, m.lote_id);
CREATE UNIQUE INDEX ON revertir (id);
ANALYZE revertir;

-- Tables written by the load; any other reference comes from the application.
CREATE TEMP TABLE propia (tabla regclass, columna name) ON COMMIT DROP;
INSERT INTO propia VALUES
    ('service_record.pago', 'registro_servicio_id'), ('service_record.interesado', 'registro_servicio_id'),
    ('service_record.antecedentes', 'registro_servicio_id'), ('service_record.datos_operacion', 'registro_servicio_id');

DO $$
DECLARE
    f record;
    n bigint;
BEGIN
    SELECT count(*) INTO n FROM revertir WHERE version <> 0 OR status_id IS NOT NULL OR origen_id <> 2;
    IF n > 0 THEN RAISE EXCEPTION '% loaded records were already edited in the application; nothing was deleted', n; END IF;
    FOR f IN
        SELECT c.conrelid::regclass AS tabla, a.attname AS columna
        FROM pg_constraint c JOIN pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = c.conkey[1]
        WHERE c.contype = 'f' AND c.confrelid = 'service_record.registro_servicio'::regclass
        UNION SELECT 'service_record.antecedentes'::regclass, 'antecedente_registro_id'  -- has no foreign key
        EXCEPT SELECT tabla, columna FROM propia
    LOOP
        -- References between records of this same rollback are fine.
        EXECUTE format('SELECT count(*) FROM %s t JOIN revertir r ON r.id = t.%I WHERE NOT EXISTS (SELECT 1 FROM revertir d WHERE d.id = %s)',
                       f.tabla, f.columna,
                       CASE WHEN f.tabla = 'service_record.registro_servicio'::regclass THEN 't.id'
                            WHEN f.tabla IN (SELECT tabla FROM propia) THEN 't.registro_servicio_id' ELSE 'NULL' END) INTO n;
        IF n > 0 THEN RAISE EXCEPTION '%.% references % loaded records; nothing was deleted', f.tabla, f.columna, n; END IF;
    END LOOP;
END $$;

SET LOCAL session_replication_role = replica;
DELETE FROM service_record.datos_operacion t USING revertir r WHERE t.registro_servicio_id = r.id;
DELETE FROM service_record.antecedentes    t USING revertir r WHERE t.registro_servicio_id = r.id;
DELETE FROM service_record.interesado      t USING revertir r WHERE t.registro_servicio_id = r.id;
DELETE FROM service_record.pago            t USING revertir r WHERE t.registro_servicio_id = r.id;
DELETE FROM service_record.registro_servicio        t USING revertir r WHERE t.id = r.id;
DELETE FROM service_record.solicitante              t USING revertir r WHERE t.id = r.solicitante_id;
DELETE FROM service_record.propiedad                t USING revertir r WHERE t.id = r.propiedad_id;
DELETE FROM service_record.subdivision              t USING revertir r WHERE t.id = r.subdivision_id;
DELETE FROM service_record.datos_arrendamiento      t USING revertir r WHERE t.id = r.datos_arrendamiento_id;
DELETE FROM service_record.datos_sentencia          t USING revertir r WHERE t.id = r.datos_sentencia_id;
DELETE FROM service_record.datos_anotacion_marginal t USING revertir r WHERE t.id = r.detalles_anotacion_marginal_id;
DELETE FROM service_record.multiple_operaciones     t USING revertir r WHERE t.id = r.datos_multi_operacione_id;
SET LOCAL session_replication_role = origin;

DELETE FROM sir_migracion.migracion m WHERE :lote IN (0, m.lote_id);
UPDATE sir_migracion.lote l SET estado = 'revertido'
WHERE fase = 'carga' AND estado = 'terminado' AND :lote IN (0, l.id);

-- The details must not be shared with a record that stays.
DO $$
DECLARE
    c text;
    n bigint;
BEGIN
    FOREACH c IN ARRAY '{solicitante_id,propiedad_id,subdivision_id,datos_arrendamiento_id,datos_sentencia_id,detalles_anotacion_marginal_id,datos_multi_operacione_id}'::text[] LOOP
        EXECUTE format('SELECT count(*) FROM service_record.registro_servicio t JOIN revertir r USING (%I)', c) INTO n;
        IF n > 0 THEN RAISE EXCEPTION '% records that stay use a deleted %', n, c; END IF;
    END LOOP;
END $$;

SELECT count(*) AS registros_revertidos FROM revertir;
