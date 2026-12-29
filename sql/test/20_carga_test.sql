-- Checks sql/20_carga.sql against both fixtures.
CREATE FUNCTION pg_temp.es(caso text, obtenido anyelement, esperado anyelement) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    IF obtenido IS DISTINCT FROM esperado THEN RAISE EXCEPTION '%: got «%», expected «%»', caso, obtenido, esperado; END IF;
END $$;
CREATE FUNCTION pg_temp.reg(t text, g bigint) RETURNS service_record.registro_servicio LANGUAGE sql AS $$
    SELECT r FROM service_record.registro_servicio r JOIN sir_migracion.migracion m ON m.registro_servicio_id = r.id
    WHERE m.tabla_origen = t AND m.id_gabinete = g
$$;
CREATE FUNCTION pg_temp.partes(r int) RETURNS text LANGUAGE sql AS $$
    SELECT string_agg(nombre || ':' || coalesce(tipo_interesado_id::text, '-'), ' ' ORDER BY id) FROM service_record.interesado WHERE registro_servicio_id = r
$$;
DO $$
DECLARE
    r service_record.registro_servicio;
    p service_record.propiedad;
BEGIN
    PERFORM pg_temp.es('every staged row is loaded once', (SELECT count(*) FROM sir_migracion.migracion), (SELECT count(*) FROM sir_staging.registro));
    PERFORM pg_temp.es('records', (SELECT count(*) FROM service_record.registro_servicio WHERE origen_id = 2), (SELECT count(*) FROM sir_staging.registro));

    -- Book row of section I, with everything
    r := pg_temp.reg('imxlibros01', 1);
    SELECT * INTO p FROM service_record.propiedad WHERE id = r.propiedad_id;
    PERFORM pg_temp.es('book', concat_ws('|', r.activo, r.seccion_id, r.tomo, r.registro, r.finscripcion, r.reservante, r.clave_catastro, r.ventanilla_unica), 'f|1|UNICO|100|1990-02-01|RES|CLV|f');
    PERFORM pg_temp.es('no status and no validity', r.status_id IS NULL AND r.vigencia IS NULL, true);
    PERFORM pg_temp.es('property', concat_ws('|', p.acto_contrato_id, p.volumen, p.detaller_instrumento, p.caracter, p.reserva_id), '2|5|22|X|1');
    PERFORM pg_temp.es('notary', (SELECT concat_ws('|', tipo_solicitante_id, notario_id, tipo_notario_id) FROM service_record.solicitante WHERE id = r.solicitante_id), '2|10|1');
    PERFORM pg_temp.es('subdivision', (SELECT concat_ws('|', numero_permiso, autorizado_por, numero_lotes) FROM service_record.subdivision WHERE id = r.subdivision_id), 'P1|AYTO|3');
    PERFORM pg_temp.es('parties', pg_temp.partes(r.id), 'ANA:2 LUIS:1');
    PERFORM pg_temp.es('original row', r.service_record_raw ->> 'vendedor', ' ANA ');
    PERFORM pg_temp.es('books have no payment', (SELECT count(*) FROM service_record.pago WHERE registro_servicio_id = r.id), 0::bigint);

    r := pg_temp.reg('imxlibros01', 2);
    PERFORM pg_temp.es('UNICO without twin stays active', r.activo, true);
    PERFORM pg_temp.es('foreign notary', (SELECT concat_ws('|', notario_id, tipo_notario_id) FROM service_record.solicitante WHERE id = r.solicitante_id), '85|2');
    PERFORM pg_temp.es('antecedent', (SELECT concat_ws('|', seccion_id, tomo, registro) FROM service_record.antecedentes WHERE registro_servicio_id = r.id), '1|UNICO|100');
    PERFORM pg_temp.es('no empty parties', pg_temp.partes(r.id), NULL);
    PERFORM pg_temp.es('antecedent not found keeps its text', (SELECT concat_ws('|', seccion_id, tomo, registro) FROM service_record.antecedentes WHERE registro_servicio_id = (pg_temp.reg('imxlibros01', 3)).id), '1|A1|9');
    PERFORM pg_temp.es('unreadable antecedent has no row', (SELECT count(*) FROM service_record.antecedentes WHERE registro_servicio_id = (pg_temp.reg('imxlibros01', 4)).id), 0::bigint);
    PERFORM pg_temp.es('no notary, no applicant', (pg_temp.reg('imxlibros01', 6)).solicitante_id, NULL::int);

    -- The other book sections
    r := pg_temp.reg('imxhipotecas', 1);
    PERFORM pg_temp.es('section II', (SELECT acto_contrato_id FROM service_record.propiedad WHERE id = r.propiedad_id) || ' ' || pg_temp.partes(r.id), '3 BANCO:3 JUAN:4');
    r := pg_temp.reg('imxarrendamiento', 1);
    PERFORM pg_temp.es('section III', (r.datos_arrendamiento_id IS NOT NULL AND r.propiedad_id IS NULL)::text || ' ' || pg_temp.partes(r.id), 'true DUEÑO:5');
    r := pg_temp.reg('imxac', 1);
    PERFORM pg_temp.es('section IV', (SELECT nombre_sociedad_asociacion FROM service_record.propiedad WHERE id = r.propiedad_id), 'ACME SC');
    r := pg_temp.reg('imxresoluciones', 1);
    PERFORM pg_temp.es('section V', (r.datos_sentencia_id IS NOT NULL)::text || ' ' || pg_temp.partes(r.id), 'true JUZGADO:7 PEDRO:8');
    r := pg_temp.reg('imxplanestatal', 1);
    PERFORM pg_temp.es('section VI', r.seccion_id = 6 AND r.propiedad_id IS NOT NULL, true);

    -- Operations
    r := pg_temp.reg('imxoperacion', 1);
    PERFORM pg_temp.es('operation', concat_ws('|', r.folio, r.fecha_prelacion, r.ventanilla_unica, pg_temp.partes(r.id)), 'SIR-1|2020-02-01 10:20:30|f|EVA:2');
    PERFORM pg_temp.es('payment', (SELECT concat_ws('|', folio, monto, exento, posicion) FROM service_record.pago WHERE registro_servicio_id = r.id), 'EX123|1234.5|t|0');
    r := pg_temp.reg('imxoperacion', 2);
    PERFORM pg_temp.es('section VII', (SELECT acto_contrato_id FROM service_record.datos_anotacion_marginal WHERE id = r.detalles_anotacion_marginal_id), 5::bigint);
    PERFORM pg_temp.es('ventanilla', r.ventanilla_unica, true);

    -- Multi-operation: only its two children, numbered, each with its own act
    r := pg_temp.reg('imxoperacion', 3);
    PERFORM pg_temp.es('section IX', r.datos_multi_operacione_id IS NOT NULL, true);
    PERFORM pg_temp.es('children', (SELECT string_agg(concat_ws('|', folio, seccion_id, acto_id, nomenclatura_antecedente, fecha_prelacion), ' + ' ORDER BY folio)
        FROM service_record.datos_operacion WHERE registro_servicio_id = r.id),
        'SIR-3-1|1|2|1;UNICO;200|2020-03-01 09:00:00 + SIR-3-2|2|3|2020-03-01 09:00:00');
    PERFORM pg_temp.es('no orphan children', (SELECT count(*) FROM service_record.datos_operacion), 3::bigint);
    PERFORM pg_temp.es('child of a multi-operation without folio', (SELECT coalesce(folio, 'null') FROM service_record.datos_operacion WHERE registro_servicio_id = (pg_temp.reg('imxoperacion', 30)).id), 'null');

    -- Untouched: application records and the application inbox
    PERFORM pg_temp.es('application record', (SELECT count(*) FROM service_record.registro_servicio WHERE folio = 'APP-1' AND origen_id = 1 AND vigencia = 'VIGENTE'), 1::bigint);
    PERFORM pg_temp.es('no application incidents', (SELECT count(*) FROM service_record.incidencias), 0::bigint);
    PERFORM pg_temp.es('batches', (SELECT sum(filas_escritas) FROM sir_migracion.lote WHERE fase = 'carga' AND estado = 'terminado'), (SELECT count(*)::numeric FROM sir_staging.registro));
END $$;
\echo OK 20_carga
