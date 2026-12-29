-- Runs in the server, inside the transaction of "migrar.sh --servidor", after the rows arrive.
-- Everything was already compared with SIR in the local copy; this checks that it arrived complete.
-- Needs the temporary tables rango and incidencia, created by migrar.sh.

-- The findings already solved in the server stay.
INSERT INTO sir_migracion.incidencias (tabla_origen, id_gabinete, lote_id, campo, valor_sir, codigo, severidad, mensaje, fecha)
SELECT tabla_origen, id_gabinete, lote_id, campo, valor_sir, codigo, severidad, mensaje, fecha FROM incidencia ORDER BY id
ON CONFLICT (tabla_origen, id_gabinete, campo, codigo) DO NOTHING;

ANALYZE sir_migracion.migracion;

DO $$
DECLARE
    r record;
    n bigint;
    menor bigint;
BEGIN
    FOR r IN SELECT * FROM rango WHERE tabla <> 'service_record.tramite_documentos' LOOP
        EXECUTE format('SELECT count(*) FROM %s WHERE id BETWEEN %s AND %s', r.tabla, r.primero, r.ultimo) INTO n;
        IF n <> r.filas THEN RAISE EXCEPTION '%: % rows were sent and % arrived', r.tabla, r.filas, n; END IF;
    END LOOP;

    SELECT count(*) INTO n FROM sir_migracion.lote_documentos l CROSS JOIN LATERAL sir_migracion.huella_documentos(l.primer_id, l.ultimo_id) h
    WHERE (h.filas, h.huella) IS DISTINCT FROM (l.filas, l.huella);
    IF n > 0 THEN RAISE EXCEPTION 'the documents are not the same as in the local copy'; END IF;

    -- Only the smallest batch, not to read every record again in the server.
    SELECT lote_id INTO menor FROM sir_migracion.migracion GROUP BY 1 ORDER BY count(*) LIMIT 1;
    SELECT count(*) INTO n
    FROM sir_migracion.migracion m LEFT JOIN sir_migracion.huellas(ARRAY[menor]) h ON h.registro_id = m.registro_servicio_id
    WHERE m.lote_id = menor AND m.huella IS DISTINCT FROM h.huella;
    IF n > 0 THEN RAISE EXCEPTION '% records are not the same as in the local copy', n; END IF;
END $$;
