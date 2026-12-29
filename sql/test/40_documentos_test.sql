-- Checks sql/40_documentos.sql.
DO $$
DECLARE
    v text;
    esperado text := concat_ws(E'\n',
        'imxac:1|0|Registro|7|1|414000011792.tif|AlmLib\vols\|_volumen\000\V2\||',
        'imxlibros01:1|0|Registro|3|2|Imx00001.jpg|AlmLib\vols\|_volumen\000\V1\|2007-11-07 10:20:30|2008-01-02 00:00:00',
        'imxlibros01:1|0|Registro|3|10|00000002.jpg|AlmLib\vols\|_volumen\000\V1\|2007-11-07 10:20:30|2008-01-02 00:00:00',
        'imxlibros01:1|0|INSTRUMENTO|2|1|00000003.jpg|AlmLib\vols\|_volumen\000\V1\|2009-01-01 00:00:00|',
        'imxlibros01:2|0|Registro|3||||||',
        'imxoperacion:1|0|FIRMADO|1|1|044001303.xml|AlmLib\vols\|_volumen\000\V2\||');
BEGIN
    -- inside a record, the id keeps the order folder, document, page
    SELECT string_agg(concat(m.tabla_origen, ':', m.id_gabinete, '|', t.id_documento, '|', t.nombre_documento, '|', t.id_tipo_documento, '|', t.numero_pagina, '|',
        t.nombre_archivo, '|', t.ruta_base, '|', t.ruta_directorio, '|', t.fecha_creacion, '|', t.fecha_modificacion), E'\n' ORDER BY m.tabla_origen, m.id_gabinete, t.id) INTO v
    FROM service_record.tramite_documentos t JOIN sir_migracion.migracion m ON m.registro_servicio_id = t.servicio_id;
    IF v IS DISTINCT FROM esperado THEN RAISE EXCEPTION E'documents:\n%\nexpected:\n%', v, esperado; END IF;
    SELECT string_agg(concat_ws(' ', estado, filas_escritas), ',') INTO v FROM sir_migracion.lote WHERE fase = 'documentos' AND filas_escritas > 0 AND estado <> 'revertido';
    IF v IS DISTINCT FROM 'terminado 6' THEN RAISE EXCEPTION 'batch: %', v; END IF;
END $$;
\echo OK 40_documentos
