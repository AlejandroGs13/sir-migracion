-- Checks sql/30_antecedentes.sql.
DO $$
DECLARE
    v text;
    n bigint;
BEGIN
    -- child id -> parent id, both as SIR ids of imxlibros01 or table:id
    SELECT string_agg(h.tabla_origen || ':' || h.id_gabinete || '->' || p.tabla_origen || ':' || p.id_gabinete, ' ' ORDER BY h.tabla_origen, h.id_gabinete) INTO v
    FROM service_record.antecedentes a
    JOIN sir_migracion.migracion h ON h.registro_servicio_id = a.registro_servicio_id
    JOIN sir_migracion.migracion p ON p.registro_servicio_id = a.antecedente_registro_id;
    -- 2 -> operation 1 (the active one, not its copy); 20 -> 2; 5 -> imxac 1 is a section not allowed for section I
    IF v IS DISTINCT FROM 'imxlibros01:2->imxoperacion:1 imxlibros01:41->imxlibros01:40 imxoperacion:20->imxlibros01:2' THEN RAISE EXCEPTION 'links: %', v; END IF;
    SELECT string_agg(id_gabinete::text, ' ' ORDER BY id_gabinete) INTO v FROM sir_migracion.incidencias WHERE codigo = 'antecedente_circular';
    IF v IS DISTINCT FROM '43 44 45' THEN RAISE EXCEPTION 'circular findings: %', v; END IF;
    SELECT count(*) INTO n FROM sir_migracion.migracion m
    JOIN sir_migracion.huellas(ARRAY(SELECT id FROM sir_migracion.lote WHERE fase = 'carga')) h ON h.registro_id = m.registro_servicio_id WHERE m.huella IS DISTINCT FROM h.huella;
    IF n > 0 THEN RAISE EXCEPTION '% fingerprints not refreshed', n; END IF;
    SELECT filas_escritas INTO n FROM sir_migracion.lote WHERE fase = 'antecedentes' AND estado = 'terminado' ORDER BY id LIMIT 1;
    IF n IS DISTINCT FROM 3 THEN RAISE EXCEPTION 'batch wrote %', n; END IF;
END $$;
\echo OK 30_antecedentes
