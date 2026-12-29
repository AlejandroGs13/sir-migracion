-- Checks sql/10_validacion.sql against 10_validacion_fixture.sql.
CREATE FUNCTION pg_temp.codigos(t text, g bigint) RETURNS text LANGUAGE sql AS $$
    SELECT coalesce(string_agg(campo || ':' || codigo, ' ' ORDER BY campo, codigo), '')
    FROM sir_migracion.incidencias WHERE tabla_origen = t AND id_gabinete = g
$$;
CREATE FUNCTION pg_temp.es(caso text, obtenido anyelement, esperado anyelement) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    IF obtenido IS DISTINCT FROM esperado THEN
        RAISE EXCEPTION '%: got «%», expected «%»', caso, obtenido, esperado;
    END IF;
END $$;
DO $$
DECLARE
    l sir_staging.registro;
    o sir_staging.registro;
BEGIN
    -- Dates
    PERFORM pg_temp.es(v, (sir_staging.fecha(v)).codigo, e) FROM (VALUES
        ('1/2/2000', NULL), ('01-02-2000', NULL), ('01/02/2000 23:59:59', NULL), ('29/02/2000', NULL),
        ('', NULL), ('  ', NULL), ('0', NULL), ('00/00/0000', NULL),
        ('1/1/00', 'fecha_anio_2_digitos'), ('01/01/1899', 'fecha_menor_1900'), ('29/02/1999', 'fecha_inexistente'),
        ('00/00/1995', 'fecha_inexistente'), ('01/13/1995', 'fecha_inexistente'), ('01/01/2000 25:00:00', 'fecha_no_valida'),
        ('01/02-2000', 'fecha_no_valida'), ('ayer', 'fecha_no_valida'), ('01/01/2983', 'fecha_futura')) x(v, e);
    PERFORM pg_temp.es('day first', (sir_staging.fecha('1/2/2000')).valor, timestamp '2000-02-01');
    PERFORM pg_temp.es('future kept', (sir_staging.fecha('01/01/2983')).valor, timestamp '2983-01-01');
    PERFORM pg_temp.es('year 0 is null', (sir_staging.fecha('00/00/0000')).valor, NULL::timestamp);
    -- Amounts
    PERFORM pg_temp.es('monto ' || v, sir_staging.monto(v), e) FROM (VALUES
        ('$1,234.50', 1234.50), ('300.', 300), ('1 000', 1000), ('-2', NULL), ('12,34', NULL), ('abc', NULL)) x(v, e);

    -- Scope: certificates and unknown case types are not staged
    PERFORM pg_temp.es('staged rows', (SELECT count(*) FROM sir_staging.registro), 14::bigint);
    PERFORM pg_temp.es('bad tipo_caso', pg_temp.codigos('imxoperacion', 5), 'tipo_caso:tipo_caso_no_valido');
    PERFORM pg_temp.es('certificate', pg_temp.codigos('imxoperacion', 4), '');

    -- Twins: the book copy is inactive only when the operation exists in the same section
    SELECT * INTO l FROM sir_staging.registro WHERE tabla_origen = 'imxlibros01' AND id_gabinete = 1;
    SELECT * INTO o FROM sir_staging.registro WHERE tabla_origen = 'imxoperacion' AND id_gabinete = 1;
    PERFORM pg_temp.es('twin book', l.activo, false);
    PERFORM pg_temp.es('twin operation', o.activo, true);
    PERFORM pg_temp.es('UNICO without twin', (SELECT activo FROM sir_staging.registro WHERE tabla_origen = 'imxlibros01' AND id_gabinete = 2), true);
    PERFORM pg_temp.es('twin is not a duplicate', pg_temp.codigos('imxoperacion', 1), 'pago:pago_por_validar');

    -- Clean row
    PERFORM pg_temp.es('book 1', pg_temp.codigos('imxlibros01', 1), 'volumen:volumen_por_validar');
    PERFORM pg_temp.es('active act wins', l.acto_id, 2);
    PERFORM pg_temp.es('notary', l.notario_id, 10);
    PERFORM pg_temp.es('local notary', l.tipo_notario_id, 1);
    PERFORM pg_temp.es('reserva', l.reserva_id, 1::bigint);
    PERFORM pg_temp.es('lots', l.num_lotes, 3::numeric);
    PERFORM pg_temp.es('exempt', o.exento, true);
    PERFORM pg_temp.es('amount', o.monto, 1234.50);
    PERFORM pg_temp.es('time kept', o.fprelacion, timestamp '2020-02-01 10:20:30');

    -- Findings
    PERFORM pg_temp.es('book 2', pg_temp.codigos('imxlibros01', 2),
        'finscripcion:fecha_anio_2_digitos notario:notario_foraneo num_lotes:numero_no_valido reserva:reserva_no_encontrada');
    PERFORM pg_temp.es('book 3', pg_temp.codigos('imxlibros01', 3),
        'acto:acto_de_otra_seccion antecedentes:antecedente_no_encontrado finscripcion:fecha_inexistente notario:notario_no_encontrado');
    PERFORM pg_temp.es('book 4', pg_temp.codigos('imxlibros01', 4),
        'acto:acto_no_encontrado antecedentes:antecedente_no_valido notario:notario_no_valido');
    PERFORM pg_temp.es('book 5', pg_temp.codigos('imxlibros01', 5),
        'antecedentes:antecedente_seccion_no_permitida finscripcion:fecha_futura notario:notario_no_encontrado');
    PERFORM pg_temp.es('ambiguous', pg_temp.codigos('imxlibros01', 6), 'antecedentes:antecedente_ambiguo');
    PERFORM pg_temp.es('placeholder', pg_temp.codigos('imxlibros01', 7),
        'antecedentes:antecedente_en_cero finscripcion:fecha_menor_1900 registro:registro_duplicado');
    PERFORM pg_temp.es('0;0 is not a duplicate key', pg_temp.codigos('imxlibros01', 9), 'finscripcion:fecha_no_valida');
    PERFORM pg_temp.es('foreign notary', (SELECT tipo_notario_id FROM sir_staging.registro WHERE tabla_origen = 'imxlibros01' AND id_gabinete = 2), 2);

    -- Antecedent: the inactive twin does not make it ambiguous; lost values are kept
    PERFORM pg_temp.es('one active match', (SELECT antecedente_coincidencias FROM sir_staging.registro WHERE tabla_origen = 'imxlibros01' AND id_gabinete = 2), 1);
    PERFORM pg_temp.es('not found keeps key', (SELECT antecedente_tomo || ';' || antecedente_registro FROM sir_staging.registro WHERE tabla_origen = 'imxlibros01' AND id_gabinete = 3), 'A1;9');

    -- Equivalences approved by the business area
    PERFORM pg_temp.es('act equivalence', (SELECT acto_id::int FROM sir_staging.registro WHERE tabla_origen = 'imxlibros01' AND id_gabinete = 10), 6);
    PERFORM pg_temp.es('act equivalence has no finding', pg_temp.codigos('imxlibros01', 10), '');
    -- Act is looked up in the section of the row, ignoring a "(n) " prefix; section 9 accepts any
    PERFORM pg_temp.es('act in section 7', (SELECT acto_id FROM sir_staging.registro WHERE tabla_origen = 'imxoperacion' AND id_gabinete = 2), 5);
    PERFORM pg_temp.es('act in section 9', (SELECT acto_id FROM sir_staging.registro WHERE tabla_origen = 'imxoperacion' AND id_gabinete = 3), 3);
    PERFORM pg_temp.es('ventanilla', (SELECT ventanilla_unica AND seccion_id = 7 FROM sir_staging.registro WHERE tabla_origen = 'imxoperacion' AND id_gabinete = 2), true);
    PERFORM pg_temp.es('bad amount', pg_temp.codigos('imxoperacion', 2), 'monto_recibo:monto_no_valido pago:pago_por_validar');

    -- Control
    PERFORM pg_temp.es('batch', (SELECT count(*) FROM sir_migracion.lote WHERE estado = 'terminado' AND fase = 'validacion' AND tabla_origen = 'imxoperacion' AND filas_leidas = 5 AND filas_escritas = 3) > 0, true);
END $$;
\echo OK 10_validacion
