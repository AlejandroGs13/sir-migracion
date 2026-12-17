-- Fase 0: data-quality profile of the raw SIR tables (schema sir_raw).
-- Read-only on real data: it only creates pg_temp objects.
-- Rules mirror the old validators (mig_validar_fecha, _monto, _notario,
-- _antecedente) so the numbers predict what the migration would reject.
--
-- usage: psql -X -d sir_local -f sql/fase0_perfilado.sql

\set ON_ERROR_STOP on
\pset footer off

-- Same accepted formats as mig_validar_fecha; it also flags dates that do not
-- exist (31/02/1990) and dates in the future, which the old validator let through.
CREATE FUNCTION pg_temp.fecha_estado(v text) RETURNS text LANGUAGE plpgsql IMMUTABLE AS $$
DECLARE
    s text := btrim(v);
    p text[];
    d date;
BEGIN
    IF s IS NULL OR s IN ('', '0') THEN RETURN 'vacia'; END IF;
    IF s ~ '^\d{1,2}/\d{1,2}/\d{2}$' THEN RETURN 'anio_2_digitos'; END IF;
    p := regexp_match(s, '^(\d{1,2})[/-](\d{1,2})[/-](\d{4})( \d{2}:\d{2}:\d{2})?$');
    IF p IS NULL THEN RETURN 'formato_invalido'; END IF;
    IF p[3]::int < 1900 THEN RETURN 'anio_menor_1900'; END IF;
    d := make_date(p[3]::int, p[2]::int, p[1]::int);
    IF d > current_date THEN RETURN 'futura'; END IF;
    RETURN 'ok';
EXCEPTION WHEN others THEN
    RETURN 'fecha_inexistente';
END $$;

-- Same accepted formats as mig_validar_monto.
CREATE FUNCTION pg_temp.monto_estado(v text) RETURNS text LANGUAGE sql IMMUTABLE AS $$
    SELECT CASE
        WHEN coalesce(replace(v, ' ', ''), '') = '' THEN 'vacio'
        WHEN replace(v, ' ', '') ~ '^\$?((\d{1,3}(,\d{3})*)|\d+)(\.\d*)?$' THEN 'ok'
        ELSE 'formato_invalido'
    END
$$;

-- Same as mig_validar_notario, without the catalog lookup (catalogs live in IFREO).
CREATE FUNCTION pg_temp.notario_estado(v text) RETURNS text LANGUAGE sql IMMUTABLE AS $$
    SELECT CASE
        WHEN coalesce(btrim(v), '') = '' THEN 'vacio'
        WHEN btrim(v) !~ '^[0-9]+$' THEN 'no_numerico'
        WHEN btrim(v)::numeric = 0 THEN 'cero_foraneo'
        ELSE 'numero'
    END
$$;

-- Every register row with a common shape. seccion = section the row belongs to.
CREATE TEMP TABLE registro AS
SELECT 'imxlibros01' tabla, '1' seccion, id_gabinete, activo, tomo, registro, acto, notario, antecedentes,
       finscripcion, fprelacion, finstrumento, reserva, NULL monto_recibo, NULL folio_recibo, x::text fila
FROM sir_raw.imxlibros01 x
UNION ALL SELECT 'imxhipotecas', '2', id_gabinete, activo, tomo, registro, acto, NULL, antecedentes,
       finscripcion, NULL, NULL, NULL, NULL, NULL, x::text FROM sir_raw.imxhipotecas x
UNION ALL SELECT 'imxarrendamiento', '3', id_gabinete, activo, tomo, registro, acto, NULL, antecedentes,
       finscripcion, NULL, NULL, NULL, NULL, NULL, x::text FROM sir_raw.imxarrendamiento x
UNION ALL SELECT 'imxac', '4', id_gabinete, activo, tomo, registro, acto, NULL, antecedentes,
       finscripcion, NULL, NULL, NULL, NULL, NULL, x::text FROM sir_raw.imxac x
UNION ALL SELECT 'imxresoluciones', '5', id_gabinete, activo, tomo, registro, acto, NULL, antecedentes,
       finscripcion, NULL, NULL, NULL, NULL, NULL, x::text FROM sir_raw.imxresoluciones x
UNION ALL SELECT 'imxplanestatal', '6', id_gabinete, activo, tomo, registro, NULL, NULL, NULL,
       finscripcion, NULL, NULL, NULL, NULL, NULL, x::text FROM sir_raw.imxplanestatal x
UNION ALL SELECT 'imxoperacion', CASE WHEN btrim(tipo_caso) ~ '^1?00[1-9]$|^[1-9]$'
                                     THEN right(btrim(tipo_caso), 1) END,
       id_gabinete, activo, tomo, registro, acto, notario, antecedentes,
       finscripcion, fprelacion, finstrumento, reserva, monto_recibo, folio_recibo, x::text
FROM sir_raw.imxoperacion x;

-- Keys an antecedent can point to: section;tomo;registro.
CREATE TEMP TABLE clave AS
SELECT DISTINCT seccion, btrim(tomo) tomo, btrim(registro) registro FROM registro WHERE seccion IS NOT NULL;
CREATE INDEX ON clave (seccion, tomo, registro);

CREATE TEMP TABLE perfil (grupo text, chequeo text, tabla text, filas bigint, ejemplo text);

INSERT INTO perfil
SELECT '1 volumen', 'filas', tabla, count(*), NULL FROM registro GROUP BY tabla
UNION ALL
SELECT '1 volumen', 'activo=' || coalesce(btrim(activo), '(nulo)'), tabla, count(*), NULL FROM registro GROUP BY 2, 3
UNION ALL
SELECT '1 volumen', 'tipo_caso fuera de catalogo', 'imxoperacion', count(*), min(btrim(tipo_caso))
FROM sir_raw.imxoperacion WHERE coalesce(btrim(tipo_caso), '') !~ '^1?00[1-9]$|^[1-9]$';

INSERT INTO perfil
SELECT '2 identidad', 'id_gabinete vacio o no numerico', tabla, count(*), min(id_gabinete)
FROM registro WHERE coalesce(btrim(id_gabinete), '') !~ '^[0-9]+$' GROUP BY tabla
UNION ALL
SELECT '2 identidad', 'id_gabinete repetido', tabla, count(*), min(id_gabinete)
FROM (SELECT tabla, id_gabinete FROM registro GROUP BY 1, 2 HAVING count(*) > 1) d GROUP BY tabla
UNION ALL
SELECT '2 identidad', 'tomo o registro vacio', tabla, count(*), NULL
FROM registro WHERE coalesce(btrim(tomo), '') = '' OR coalesce(btrim(registro), '') = '' GROUP BY tabla
UNION ALL
SELECT '2 identidad', 'tomo;registro repetido en la seccion', 'seccion ' || seccion, count(*), min(tomo || ';' || registro)
FROM (SELECT seccion, btrim(tomo) tomo, btrim(registro) registro FROM registro
      WHERE seccion IS NOT NULL GROUP BY 1, 2, 3 HAVING count(*) > 1) d GROUP BY seccion;

INSERT INTO perfil
SELECT '3 fechas', c || ': ' || pg_temp.fecha_estado(v), tabla, count(*), min(v)
FROM registro, LATERAL (VALUES ('finscripcion', finscripcion), ('fprelacion', fprelacion),
                               ('finstrumento', finstrumento)) f(c, v)
WHERE NOT (c <> 'finscripcion' AND tabla <> 'imxlibros01' AND tabla <> 'imxoperacion')
  AND pg_temp.fecha_estado(v) <> 'ok'
GROUP BY 2, 3;

INSERT INTO perfil
SELECT '4 valores', 'monto_recibo: ' || pg_temp.monto_estado(monto_recibo), tabla, count(*), min(monto_recibo)
FROM registro WHERE tabla = 'imxoperacion' GROUP BY 2, 3
UNION ALL
SELECT '4 valores', 'notario: ' || pg_temp.notario_estado(notario), tabla, count(*), min(notario)
FROM registro WHERE tabla IN ('imxlibros01', 'imxoperacion') GROUP BY 2, 3
UNION ALL
SELECT '4 valores', 'folio_recibo exento (EX/EZ)', tabla, count(*), min(folio_recibo)
FROM registro WHERE folio_recibo ~ '^E[XZ]' GROUP BY 3
UNION ALL
SELECT '4 valores', 'texto con doble codificacion (Ã/Â)', tabla, count(*), NULL
FROM registro WHERE fila ~ '[ÃÂ]' GROUP BY 3;

INSERT INTO perfil
SELECT '5 antecedentes', estado, tabla, count(*), min(a)
FROM (
    SELECT tabla, btrim(antecedentes) a,
           CASE
               WHEN coalesce(btrim(antecedentes), '') = '' THEN 'vacio'
               WHEN btrim(antecedentes) !~ '^[0-9]+;[a-zA-Z0-9]+;[a-zA-Z0-9]+$' THEN 'formato_invalido'
               WHEN split_part(btrim(antecedentes), ';', 1) NOT IN ('1','2','3','4','5','6','7','8','9') THEN 'seccion_invalida'
               WHEN EXISTS (SELECT 1 FROM clave k
                            WHERE k.seccion = split_part(btrim(antecedentes), ';', 1)
                              AND k.tomo = split_part(btrim(antecedentes), ';', 2)
                              AND k.registro = split_part(btrim(antecedentes), ';', 3)) THEN 'encontrado'
               ELSE 'no_encontrado'
           END estado
    FROM registro
) a GROUP BY 2, 3;

-- Documents hang from a record by (titulo_aplicacion, id_gabinete).
CREATE TEMP TABLE doc AS
SELECT lower(btrim(titulo_aplicacion)) app, id_gabinete, id_carpeta_padre, id_documento FROM sir_raw.imx_documento;

INSERT INTO perfil
SELECT '6 documentos', 'documentos', 'imx' || app, count(*), NULL FROM doc GROUP BY app
UNION ALL
SELECT '6 documentos', 'documento sin registro', 'imx' || d.app, count(*), min(d.id_gabinete)
FROM doc d
WHERE NOT EXISTS (SELECT 1 FROM registro r WHERE r.tabla = 'imx' || d.app AND r.id_gabinete = d.id_gabinete)
GROUP BY d.app
UNION ALL
SELECT '6 documentos', 'registro sin documento', r.tabla, count(*), min(r.id_gabinete)
FROM registro r
WHERE NOT EXISTS (SELECT 1 FROM doc d WHERE 'imx' || d.app = r.tabla AND d.id_gabinete = r.id_gabinete)
GROUP BY r.tabla
UNION ALL
SELECT '6 documentos', 'documento sin paginas', 'imx' || d.app, count(*), NULL
FROM doc d
WHERE NOT EXISTS (SELECT 1 FROM sir_raw.imx_pagina p
                  WHERE lower(btrim(p.titulo_aplicacion)) = d.app AND p.id_gabinete = d.id_gabinete
                    AND p.id_carpeta_padre = d.id_carpeta_padre AND p.id_documento = d.id_documento)
GROUP BY d.app
UNION ALL
SELECT '6 documentos', 'pagina con volumen inexistente', 'imx_pagina', count(*), min(p.volumen)
FROM sir_raw.imx_pagina p
WHERE NOT EXISTS (SELECT 1 FROM sir_raw.imx_volumen v WHERE v.volumen = p.volumen);

SELECT grupo, chequeo, tabla, filas, left(ejemplo, 40) ejemplo FROM perfil ORDER BY grupo, tabla, chequeo;
