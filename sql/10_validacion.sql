-- Phase 1: converts and validates the SIR rows (sir_raw -> sir_staging.registro).
-- Writes nothing to service_record. Can be run again: it rebuilds the staging
-- table and the unsolved findings; solved findings are kept.
-- Usage: psql -X -1 -v ON_ERROR_STOP=1 -f sql/10_validacion.sql
--
-- Rules: ACUERDO_IFREO / MigracionSIR and, where they are silent, the previous
-- Flyway procedures. See docs/contexto-negocio.md.

\set ON_ERROR_STOP on
SAVEPOINT exige_transaccion;  -- fails here, before any change, when -1 is missing
SET client_min_messages = warning;
SET work_mem = '256MB';

-- ---------------------------------------------------------------- converters

CREATE OR REPLACE FUNCTION sir_staging.limpio(v text) RETURNS text LANGUAGE sql IMMUTABLE AS $$
    SELECT nullif(btrim(v, E' \t\n\r\f\v'), '')
$$;

-- Day first. valor is NULL when the date cannot be trusted; codigo says why.
CREATE OR REPLACE FUNCTION sir_staging.fecha(v text, OUT valor timestamp, OUT codigo text) LANGUAGE plpgsql IMMUTABLE AS $$
DECLARE
    s text := sir_staging.limpio(v);
    p text[];
    dia int; mes int; anio int;
BEGIN
    IF s IS NULL OR s ~ '^0+$' OR s ~ '^\d{1,2}[/-]\d{1,2}[/-](0|0000)$' THEN RETURN; END IF;  -- empty or year 0
    IF s ~ '^\d{1,2}[/-]\d{1,2}[/-]\d{2}$' THEN codigo := 'fecha_anio_2_digitos'; RETURN; END IF;
    p := regexp_match(s, '^(\d{1,2})([/-])(\d{1,2})\2(\d{4})(?: ((?:[01]\d|2[0-3]):[0-5]\d:[0-5]\d))?$');
    IF p IS NULL THEN codigo := 'fecha_no_valida'; RETURN; END IF;
    dia := p[1]; mes := p[3]; anio := p[4];
    IF anio < 1900 THEN codigo := 'fecha_menor_1900'; RETURN; END IF;
    IF mes NOT BETWEEN 1 AND 12 OR dia < 1
       OR dia > extract(day FROM make_date(anio, mes, 1) + interval '1 month - 1 day') THEN
        codigo := 'fecha_inexistente'; RETURN;
    END IF;
    valor := make_date(anio, mes, dia) + coalesce(p[5], '00:00:00')::time;
    -- Fixed to the day of the dump so that every run gives the same result.
    IF valor >= date '2026-12-11' THEN codigo := 'fecha_futura'; END IF;
END $$;

CREATE OR REPLACE FUNCTION sir_staging.monto(v text) RETURNS numeric LANGUAGE sql IMMUTABLE AS $$
    SELECT CASE WHEN replace(sir_staging.limpio(v), ' ', '') ~ '^\$?(\d{1,3}(,\d{3})*|\d+)(\.\d*)?$'
                THEN rtrim(translate(v, E'$, \t\n\r', ''), '.')::numeric END
$$;

-- --------------------------------------------------------------------- batch

CREATE TEMP TABLE lote_actual ON COMMIT DROP AS
WITH nuevo AS (
    INSERT INTO sir_migracion.lote (fase, tabla_origen)
    SELECT 'validacion', nombre FROM sir_migracion.tabla_origen
    RETURNING id, tabla_origen
)
SELECT * FROM nuevo;

-- ------------------------------------------------------- one shape for all rows

CREATE TEMP TABLE origen ON COMMIT DROP AS
SELECT x.tabla_origen, x.id_gabinete::bigint AS id_gabinete, x.seccion_id, x.tipo_caso,
       sir_staging.limpio(x.tomo) AS tomo, sir_staging.limpio(x.registro) AS registro,
       sir_staging.limpio(x.acto) AS acto,
       regexp_replace(sir_staging.limpio(x.acto), '^\(\d+\) *', '') AS acto_nombre,  -- "(3) CANCELACION" -> "CANCELACION"
       sir_staging.limpio(x.notario) AS notario,
       sir_staging.limpio(x.volumen) AS volumen, sir_staging.limpio(x.reserva) AS reserva,
       sir_staging.limpio(x.antecedentes) AS antecedentes,
       x.finstrumento, x.fprelacion, x.finscripcion, x.fpermiso_div,
       sir_staging.limpio(x.num_lotes) AS num_lotes,
       sir_staging.limpio(x.folio_recibo) AS folio_recibo, sir_staging.limpio(x.monto_recibo) AS monto_recibo
FROM (
    SELECT 'imxlibros01' AS tabla_origen, id_gabinete, 1 AS seccion_id, NULL AS tipo_caso, tomo, registro, acto, notario,
           volumen, reserva, antecedentes, finstrumento, fprelacion, finscripcion, fpermiso_div, num_lotes,
           NULL AS folio_recibo, NULL AS monto_recibo
    FROM sir_raw.imxlibros01
    UNION ALL
    SELECT 'imxhipotecas', id_gabinete, 2, NULL, tomo, registro, acto, NULL, NULL, NULL, antecedentes,
           NULL, NULL, finscripcion, NULL, NULL, NULL, NULL FROM sir_raw.imxhipotecas
    UNION ALL
    SELECT 'imxarrendamiento', id_gabinete, 3, NULL, tomo, registro, acto, NULL, NULL, NULL, antecedentes,
           NULL, NULL, finscripcion, NULL, NULL, NULL, NULL FROM sir_raw.imxarrendamiento
    UNION ALL
    SELECT 'imxac', id_gabinete, 4, NULL, tomo, registro, acto, NULL, NULL, NULL, antecedentes,
           NULL, NULL, finscripcion, NULL, NULL, NULL, NULL FROM sir_raw.imxac
    UNION ALL
    SELECT 'imxresoluciones', id_gabinete, 5, NULL, tomo, registro, acto, NULL, NULL, NULL, antecedentes,
           NULL, NULL, finscripcion, NULL, NULL, NULL, NULL FROM sir_raw.imxresoluciones
    UNION ALL
    SELECT 'imxplanestatal', id_gabinete, 6, NULL, tomo, registro, NULL, NULL, NULL, NULL, NULL,
           NULL, NULL, finscripcion, NULL, NULL, NULL, NULL FROM sir_raw.imxplanestatal
    UNION ALL
    -- 1-9, or 1001-1009 for "ventanilla unica"; anything else has no section
    SELECT 'imxoperacion', id_gabinete, CASE WHEN tc ~ '^(100)?[1-9]$' THEN right(tc, 1)::int END, coalesce(tc, ''),
           tomo, registro, acto, notario, volumen, reserva, antecedentes, finstrumento, fprelacion, finscripcion,
           NULL, NULL, folio_recibo, monto_recibo
    FROM (SELECT *, sir_staging.limpio(tipo_caso) AS tc FROM sir_raw.imxoperacion) op
) x;
ANALYZE origen;

-- Section-table rows with tomo UNICO are manual copies of an operation. The copy
-- is inactive, but only when that operation really exists.
CREATE TEMP TABLE vigente ON COMMIT DROP AS
SELECT o.tabla_origen, o.id_gabinete, op.registro IS NULL AS activo
FROM origen o
LEFT JOIN (SELECT DISTINCT seccion_id, registro FROM origen
           WHERE tabla_origen = 'imxoperacion' AND tomo = 'UNICO' AND registro IS NOT NULL) op
       ON o.tabla_origen <> 'imxoperacion' AND o.tomo = 'UNICO'
      AND op.seccion_id = o.seccion_id AND op.registro = o.registro
WHERE o.seccion_id <> 8;  -- certificates were never migrated
ANALYZE vigente;

-- Active rows per key: finds duplicates and resolves antecedents.
CREATE TEMP TABLE llave ON COMMIT DROP AS
SELECT seccion_id, tomo, registro, count(*)::int AS filas
FROM origen JOIN vigente USING (tabla_origen, id_gabinete)
WHERE activo AND tomo IS NOT NULL AND registro IS NOT NULL
  AND NOT (tomo ~ '^0+$' AND registro ~ '^0+$')
GROUP BY 1, 2, 3;
ANALYZE llave;

-- Section 9 groups operations of any section, so it accepts every act.
CREATE TEMP TABLE cat_acto ON COMMIT DROP AS
WITH acto AS (
    SELECT id, seccion_id, sir_staging.limpio(descripcion_acto) AS nombre, origen_id, activo FROM catalogs.actos
)
SELECT DISTINCT ON (s.seccion_id, x.nombre) s.seccion_id::int, x.nombre, x.id
FROM (SELECT *, false AS equivalente FROM acto
      UNION ALL
      SELECT a.id, a.seccion_id, e.acto_sir, a.origen_id, a.activo, true
      FROM sir_migracion.equivalencia_acto e JOIN acto a ON a.seccion_id = e.seccion_id AND a.nombre = e.acto_catalogo) x
CROSS JOIN LATERAL (VALUES (x.seccion_id), (9)) s(seccion_id)
WHERE x.nombre IS NOT NULL
ORDER BY s.seccion_id, x.nombre, x.equivalente, x.origen_id = 6, NOT x.activo, x.id;  -- own acts before ERPP ones
ANALYZE cat_acto;

-- Each distinct date is converted once: 0.4M values instead of 3.4M.
CREATE TEMP TABLE fecha_sir ON COMMIT DROP AS
SELECT texto, f.valor, f.codigo
FROM (SELECT finstrumento AS texto FROM origen UNION SELECT fprelacion FROM origen
      UNION SELECT finscripcion FROM origen UNION SELECT fpermiso_div FROM origen) t
CROSS JOIN LATERAL sir_staging.fecha(t.texto) f
WHERE texto IS NOT NULL;
ANALYZE fecha_sir;

-- ---------------------------------------------------------------- validation

CREATE TEMP TABLE validado ON COMMIT DROP AS
SELECT o.*, v.activo,
       coalesce(o.tipo_caso ~ '^100', false) AS ventanilla_unica,
       a.id AS acto_id,
       CASE WHEN o.acto IS NULL OR a.id IS NOT NULL THEN NULL
            WHEN EXISTS (SELECT 1 FROM cat_acto c WHERE c.nombre = o.acto_nombre) THEN 'acto_de_otra_seccion'
            ELSE 'acto_no_encontrado' END AS acto_codigo,
       n.id AS notario_id,
       CASE WHEN n.id IS NOT NULL THEN CASE WHEN n.numero = 0 THEN 2 ELSE 1 END END AS tipo_notario_id,
       CASE WHEN o.notario ~ '^0+$' THEN 'notario_foraneo'
            WHEN o.notario !~ '^\d+$' THEN 'notario_no_valido'
            WHEN o.notario IS NOT NULL AND n.id IS NULL THEN 'notario_no_encontrado' END AS notario_codigo,
       r.id AS reserva_id,
       fi.valor AS finstrumento_v, fi.codigo AS finstrumento_c,
       fp.valor AS fprelacion_v,   fp.codigo AS fprelacion_c,
       fs.valor AS finscripcion_v, fs.codigo AS finscripcion_c,
       fd.valor AS fpermiso_div_v, fd.codigo AS fpermiso_div_c,
       CASE WHEN o.num_lotes ~ '^\d+$' THEN o.num_lotes::numeric END AS num_lotes_v,
       sir_staging.monto(o.monto_recibo) AS monto,
       CASE WHEN o.folio_recibo IS NOT NULL THEN o.folio_recibo ~ '^E[XZ]' END AS exento,
       coalesce(k.filas, 0) AS filas_llave,
       an.p[1]::numeric AS ante_seccion, an.p[2] AS ante_tomo, an.p[3] AS ante_registro,
       coalesce(ak.filas, 0) AS ante_filas,
       an.p[1]::numeric = ANY (CASE o.seccion_id
            WHEN 1 THEN '{1,2,3,5}' WHEN 2 THEN '{1,2,5}' WHEN 3 THEN '{1,2,5}'
            WHEN 4 THEN '{4}' WHEN 5 THEN '{1,2,3,4,6}' WHEN 6 THEN '{5}'
            ELSE '{1,2,3,4,5,6,7,8,9}' END::numeric[]) AS ante_permitido
FROM origen o
JOIN vigente v USING (tabla_origen, id_gabinete)
LEFT JOIN fecha_sir fi ON fi.texto = o.finstrumento
LEFT JOIN fecha_sir fp ON fp.texto = o.fprelacion
LEFT JOIN fecha_sir fs ON fs.texto = o.finscripcion
LEFT JOIN fecha_sir fd ON fd.texto = o.fpermiso_div
CROSS JOIN LATERAL (SELECT regexp_match(o.antecedentes, '^(\d+);([a-zA-Z0-9]+);([a-zA-Z0-9]+)$') AS p) an
LEFT JOIN cat_acto a ON a.seccion_id = o.seccion_id AND a.nombre = o.acto_nombre
-- Compared as text: a cast here could run before a "is it a number" check ("32DF").
LEFT JOIN catalogs.notario n ON n.origen_id = 2 AND n.numero::text = coalesce(nullif(ltrim(o.notario, '0'), ''), CASE WHEN o.notario <> '' THEN '0' END)
LEFT JOIN catalogs.reserva r ON r.reserva = o.reserva
LEFT JOIN llave k ON k.seccion_id = o.seccion_id AND k.tomo = o.tomo AND k.registro = o.registro
LEFT JOIN llave ak ON ak.seccion_id = an.p[1]::numeric AND ak.tomo = an.p[2] AND ak.registro = an.p[3];

-- ------------------------------------------------------------------- staging
-- Converted values only; the load takes free text from sir_raw by key.

DROP TABLE IF EXISTS sir_staging.registro;
CREATE TABLE sir_staging.registro AS
SELECT tabla_origen, id_gabinete, seccion_id, ventanilla_unica, activo, tomo, registro,
       acto_id, notario_id, tipo_notario_id, reserva_id,
       finstrumento_v AS finstrumento, fprelacion_v AS fprelacion,
       finscripcion_v::date AS finscripcion, fpermiso_div_v AS fpermiso_div,
       num_lotes_v AS num_lotes, folio_recibo, monto, exento,
       CASE WHEN ante_seccion BETWEEN 1 AND 9 THEN ante_seccion::int END AS antecedente_seccion_id,
       ante_tomo AS antecedente_tomo, ante_registro AS antecedente_registro,
       ante_filas AS antecedente_coincidencias  -- active rows with that key; 1 = can be linked
FROM validado;
ALTER TABLE sir_staging.registro ADD PRIMARY KEY (tabla_origen, id_gabinete);
CREATE INDEX ON sir_staging.registro (seccion_id, tomo, registro);
ANALYZE sir_staging.registro;

-- ------------------------------------------------------------------ findings

CREATE TEMP TABLE regla (codigo text PRIMARY KEY, severidad text, mensaje text) ON COMMIT DROP;
INSERT INTO regla VALUES
    ('tipo_caso_no_valido',            'error',       'El tipo de caso no corresponde a ninguna sección; no se migra'),
    ('fecha_anio_2_digitos',           'error',       'Fecha con año de 2 dígitos'),
    ('fecha_menor_1900',               'error',       'Fecha anterior a 01/01/1900'),
    ('fecha_inexistente',              'error',       'El día o el mes no existe'),
    ('fecha_no_valida',                'error',       'Formato de fecha no reconocido'),
    ('fecha_futura',                   'observacion', 'Fecha posterior a la copia de SIR; se conserva'),
    ('acto_no_encontrado',             'error',       'El acto no existe en el catálogo'),
    ('acto_de_otra_seccion',           'error',       'El acto existe en el catálogo, pero en otra sección'),
    ('notario_foraneo',                'observacion', 'Notario foráneo; faltan sus datos'),
    ('notario_no_encontrado',          'error',       'El número de notario no existe en el catálogo'),
    ('notario_no_valido',              'error',       'El notario no es un número'),
    ('reserva_no_encontrada',          'error',       'La reserva no existe en el catálogo'),
    ('numero_no_valido',               'error',       'No es un número'),
    ('monto_no_valido',                'error',       'El monto no es válido'),
    ('volumen_por_validar',            'observacion', 'No es posible determinar si el volumen es válido'),
    ('pago_por_validar',               'observacion', 'No es posible determinar si folio, monto y exención son válidos'),
    ('registro_duplicado',             'error',       'Otro registro activo tiene la misma sección, tomo y registro'),
    ('antecedente_no_valido',          'error',       'El antecedente no tiene el formato sección;tomo;registro'),
    ('antecedente_no_encontrado',      'error',       'No existe un registro con ese antecedente'),
    ('antecedente_seccion_no_permitida','error',      'Esta sección no admite antecedentes de esa sección'),
    ('antecedente_en_cero',            'observacion', 'El antecedente es 0;0: no identifica un registro'),
    ('antecedente_ambiguo',            'observacion', 'Varios registros activos coinciden con el antecedente');

DELETE FROM sir_migracion.incidencias i USING sir_migracion.lote l
WHERE l.id = i.lote_id AND l.fase = 'validacion' AND NOT i.solventado;

INSERT INTO sir_migracion.incidencias (tabla_origen, id_gabinete, lote_id, campo, valor_sir, codigo, severidad, mensaje)
SELECT h.tabla_origen, h.id_gabinete, l.id, h.campo, h.valor, h.codigo, r.severidad, r.mensaje
FROM (
    SELECT tabla_origen, id_gabinete, 'tipo_caso' AS campo, tipo_caso AS valor, 'tipo_caso_no_valido' AS codigo
    FROM origen WHERE seccion_id IS NULL
    UNION ALL
    SELECT v.tabla_origen, v.id_gabinete, c.campo, c.valor, c.codigo
    FROM validado v CROSS JOIN LATERAL (VALUES
        ('finstrumento', v.finstrumento, v.finstrumento_c),
        ('fprelacion',   v.fprelacion,   v.fprelacion_c),
        ('finscripcion', v.finscripcion, v.finscripcion_c),
        ('fpermiso_div', v.fpermiso_div, v.fpermiso_div_c),
        ('acto',         v.acto,         v.acto_codigo),
        ('notario',      v.notario,      v.notario_codigo),
        ('reserva',      v.reserva,      CASE WHEN v.reserva IS NOT NULL AND v.reserva_id IS NULL THEN 'reserva_no_encontrada' END),
        ('num_lotes',    v.num_lotes,    CASE WHEN v.num_lotes IS NOT NULL AND v.num_lotes_v IS NULL THEN 'numero_no_valido' END),
        ('monto_recibo', v.monto_recibo, CASE WHEN v.monto_recibo IS NOT NULL AND v.monto IS NULL THEN 'monto_no_valido' END),
        ('volumen',      v.volumen,      CASE WHEN v.volumen IS NOT NULL THEN 'volumen_por_validar' END),
        ('pago',         concat_ws(' / ', v.folio_recibo, v.monto_recibo),
                         CASE WHEN v.folio_recibo IS NOT NULL OR v.monto_recibo IS NOT NULL THEN 'pago_por_validar' END),
        ('registro',     concat_ws(';', v.seccion_id, v.tomo, v.registro),
                         CASE WHEN v.activo AND v.filas_llave > 1 THEN 'registro_duplicado' END),
        ('antecedentes', v.antecedentes, CASE
            WHEN v.antecedentes IS NULL THEN NULL
            WHEN v.ante_tomo IS NULL OR v.ante_seccion NOT BETWEEN 1 AND 9 THEN 'antecedente_no_valido'
            WHEN v.ante_tomo ~ '^0+$' AND v.ante_registro ~ '^0+$' THEN 'antecedente_en_cero'
            WHEN v.ante_filas = 0 THEN 'antecedente_no_encontrado'
            WHEN NOT v.ante_permitido THEN 'antecedente_seccion_no_permitida'
            WHEN v.ante_filas > 1 THEN 'antecedente_ambiguo' END)
    ) c(campo, valor, codigo)
    WHERE c.codigo IS NOT NULL
) h
JOIN lote_actual l USING (tabla_origen)
LEFT JOIN regla r USING (codigo)  -- a code without rule breaks NOT NULL on purpose
ON CONFLICT (tabla_origen, id_gabinete, campo, codigo) DO NOTHING;

UPDATE sir_migracion.lote l
SET estado = 'terminado', fin = clock_timestamp(),
    filas_leidas = (SELECT count(*) FROM origen o WHERE o.tabla_origen = l.tabla_origen),
    filas_escritas = (SELECT count(*) FROM sir_staging.registro r WHERE r.tabla_origen = l.tabla_origen),
    mensaje = (SELECT 'certificados sin migrar: ' || count(*) FROM origen o
               WHERE o.tabla_origen = l.tabla_origen AND o.seccion_id = 8 HAVING count(*) > 0)
WHERE l.id IN (SELECT id FROM lote_actual);

-- ------------------------------------------------------------------- summary

SELECT tabla_origen, filas_leidas, filas_escritas, mensaje
FROM sir_migracion.lote WHERE id IN (SELECT id FROM lote_actual) ORDER BY 1;

SELECT severidad, codigo, count(*) AS hallazgos, count(DISTINCT (tabla_origen, id_gabinete)) AS registros
FROM sir_migracion.incidencias WHERE NOT solventado GROUP BY 1, 2 ORDER BY 1, 3 DESC;
