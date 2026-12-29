-- Self-check for sql/00_esquemas.sql. Leaves no data behind (ROLLBACK).
-- Usage: psql -X -v ON_ERROR_STOP=1 -f sql/test/00_esquemas_test.sql
BEGIN;
DO $$
DECLARE
    v_lote bigint;
    v_n int;
BEGIN
    INSERT INTO sir_migracion.lote (fase, tabla_origen, seccion_id)
    VALUES ('carga', 'imxlibros01', 1) RETURNING id INTO v_lote;
    ASSERT (SELECT estado = 'en_proceso' AND fin IS NULL FROM sir_migracion.lote WHERE id = v_lote), 'new batch must be en_proceso';

    INSERT INTO sir_migracion.migracion (tabla_origen, id_gabinete, seccion_id, lote_id, registro_servicio_id)
    VALUES ('imxlibros01', -1, 1, v_lote, -1);

    -- A second run must not map the same SIR row again.
    INSERT INTO sir_migracion.migracion (tabla_origen, id_gabinete, seccion_id, lote_id, registro_servicio_id)
    VALUES ('imxlibros01', -1, 1, v_lote, -2) ON CONFLICT DO NOTHING;
    GET DIAGNOSTICS v_n = ROW_COUNT;
    ASSERT v_n = 0, 'same SIR row mapped twice';

    -- id_gabinete is only unique inside its own table.
    INSERT INTO sir_migracion.migracion (tabla_origen, id_gabinete, seccion_id, lote_id, registro_servicio_id)
    VALUES ('imxoperacion', -1, 1, v_lote, -2);

    BEGIN
        INSERT INTO sir_migracion.migracion (tabla_origen, id_gabinete, seccion_id, lote_id, registro_servicio_id)
        VALUES ('imxoperacion', -2, 1, v_lote, -2);
        RAISE EXCEPTION 'two SIR rows mapped to one IFREO record';
    EXCEPTION WHEN unique_violation THEN NULL;
    END;

    INSERT INTO sir_migracion.incidencias (tabla_origen, id_gabinete, lote_id, campo, valor_sir, codigo, severidad, mensaje)
    VALUES ('imxlibros01', -1, v_lote, 'finscripcion', '01/02/85', 'anio_2_digitos', 'error', 'x');
    ASSERT (SELECT NOT solventado FROM sir_migracion.incidencias WHERE lote_id = v_lote), 'incident must start unsolved';
    INSERT INTO sir_migracion.incidencias (tabla_origen, id_gabinete, lote_id, campo, valor_sir, codigo, severidad, mensaje)
    VALUES ('imxlibros01', -1, v_lote, 'finscripcion', '01/02/85', 'anio_2_digitos', 'error', 'x') ON CONFLICT DO NOTHING;
    GET DIAGNOSTICS v_n = ROW_COUNT;
    ASSERT v_n = 0, 'same incident recorded twice';

    BEGIN
        INSERT INTO sir_migracion.migracion (tabla_origen, id_gabinete, seccion_id, lote_id, registro_servicio_id)
        VALUES ('typo', -3, 1, v_lote, -3);
        RAISE EXCEPTION 'unknown source table accepted';
    EXCEPTION WHEN foreign_key_violation THEN NULL;
    END;

    BEGIN
        UPDATE sir_migracion.lote SET estado = 'terminado' WHERE id = v_lote;
        RAISE EXCEPTION 'batch closed without end time';
    EXCEPTION WHEN check_violation THEN NULL;
    END;

    ASSERT (SELECT count(*) = 7 FROM sir_migracion.tabla_origen), 'expected the 7 register tables';
    ASSERT to_regnamespace('sir_staging') IS NOT NULL, 'missing schema sir_staging';
END $$;
ROLLBACK;
\echo OK 00_esquemas
