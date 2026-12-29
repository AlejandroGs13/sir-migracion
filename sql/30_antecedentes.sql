-- Phase 3: links each antecedent to its record (antecedentes.antecedente_registro_id).
-- The application builds the history of a property with this link.
-- Run it after loading every table. Can be run again: it only fills empty links.
-- Usage: psql -X -1 -v ON_ERROR_STOP=1 -f sql/30_antecedentes.sql
--
-- Only active records, and only when exactly one active record matches. Inactive
-- copies are not linked: the application would show the same act twice, once as
-- cancelled.

\set ON_ERROR_STOP on
SAVEPOINT exige_transaccion;  -- fails here, before any change, when -1 is missing
SET client_min_messages = warning;
SET work_mem = '256MB';

SELECT pg_advisory_xact_lock(hashtext('sir_migracion.carga'));

CREATE TEMP TABLE lote_enlace ON COMMIT DROP AS
WITH nuevo AS (INSERT INTO sir_migracion.lote (fase) VALUES ('antecedentes') RETURNING id) SELECT id FROM nuevo;

CREATE TEMP TABLE enlace ON COMMIT DROP AS
SELECT a.id AS antecedente_id, h.tabla_origen, h.id_gabinete, h.registro_servicio_id AS hijo, p.registro_servicio_id AS padre,
       sir_migracion.huella_fila(to_jsonb(a)) AS huella_antes
FROM sir_staging.registro s
JOIN sir_migracion.migracion h USING (tabla_origen, id_gabinete)
JOIN service_record.antecedentes a ON a.registro_servicio_id = h.registro_servicio_id AND a.antecedente_registro_id IS NULL
     AND a.seccion_id = s.antecedente_seccion_id AND a.tomo = s.antecedente_tomo AND a.registro = s.antecedente_registro
JOIN sir_staging.registro d ON d.activo AND d.seccion_id = s.antecedente_seccion_id AND d.tomo = s.antecedente_tomo AND d.registro = s.antecedente_registro
JOIN sir_migracion.migracion p ON p.tabla_origen = d.tabla_origen AND p.id_gabinete = d.id_gabinete
JOIN service_record.registro_servicio r ON r.id = p.registro_servicio_id AND r.activo
JOIN service_record.registro_servicio c ON c.id = h.registro_servicio_id AND c.activo
WHERE s.activo AND s.antecedente_coincidencias = 1
  AND NOT EXISTS (SELECT 1 FROM sir_migracion.incidencias i WHERE i.tabla_origen = s.tabla_origen AND i.id_gabinete = s.id_gabinete
                  AND i.codigo = 'antecedente_seccion_no_permitida' AND NOT i.solventado);
CREATE INDEX ON enlace (hijo);
ANALYZE enlace;

-- A record cannot come from itself, nor two records from each other, whether the
-- other link is new or was already stored.
WITH circular AS (
    DELETE FROM enlace e
    WHERE e.hijo = e.padre
       OR EXISTS (SELECT 1 FROM enlace o WHERE o.hijo = e.padre AND o.padre = e.hijo)
       OR EXISTS (SELECT 1 FROM service_record.antecedentes a WHERE a.registro_servicio_id = e.padre AND a.antecedente_registro_id = e.hijo)
    RETURNING e.tabla_origen, e.id_gabinete
)
INSERT INTO sir_migracion.incidencias (tabla_origen, id_gabinete, lote_id, campo, valor_sir, codigo, severidad, mensaje)
SELECT DISTINCT c.tabla_origen, c.id_gabinete, l.id, 'antecedentes', s.antecedente_seccion_id || ';' || s.antecedente_tomo || ';' || s.antecedente_registro,
       'antecedente_circular', 'error', 'El registro se señala a sí mismo, o dos registros se señalan entre sí'
FROM circular c JOIN sir_staging.registro s USING (tabla_origen, id_gabinete) CROSS JOIN lote_enlace l
ON CONFLICT (tabla_origen, id_gabinete, campo, codigo) DO NOTHING;

UPDATE service_record.antecedentes a SET antecedente_registro_id = e.padre FROM enlace e WHERE a.id = e.antecedente_id;

-- Only the change made here enters the fingerprint, so an earlier change made by
-- the application is still noticed by the rollback.
UPDATE sir_migracion.migracion m SET huella = m.huella + c.cambio
FROM (SELECT e.hijo, sum(sir_migracion.huella_fila(to_jsonb(a)) - e.huella_antes) AS cambio
      FROM enlace e JOIN service_record.antecedentes a ON a.id = e.antecedente_id GROUP BY 1) c
WHERE m.registro_servicio_id = c.hijo;
ANALYZE service_record.antecedentes;

UPDATE sir_migracion.lote SET estado = 'terminado', fin = clock_timestamp(),
    filas_leidas = (SELECT count(*) FROM service_record.antecedentes a JOIN sir_migracion.migracion m USING (registro_servicio_id)),
    filas_escritas = (SELECT count(*) FROM enlace)
WHERE id = (SELECT id FROM lote_enlace);

SELECT l.filas_leidas AS antecedentes, l.filas_escritas AS enlazados,
       (SELECT count(*) FROM sir_migracion.incidencias WHERE codigo = 'antecedente_circular' AND NOT solventado) AS circulares
FROM sir_migracion.lote l WHERE l.id = (SELECT id FROM lote_enlace);
