-- Extends 10_validacion_fixture.sql with what the load reads. Only for a scratch database.
ALTER TABLE sir_raw.imxlibros01 ADD instrumento text, ADD vendedor text, ADD comprador text, ADD caracter text,
    ADD permiso_div text, ADD autoriza_div text, ADD reservante text, ADD clv_catastro text;
ALTER TABLE sir_raw.imxac ADD sociedad text;
ALTER TABLE sir_raw.imxhipotecas ADD acreedor text, ADD deudor text;
ALTER TABLE sir_raw.imxarrendamiento ADD arrendador text, ADD arrendatario text;
ALTER TABLE sir_raw.imxresoluciones ADD entidad text, ADD persona text;
ALTER TABLE sir_raw.imxoperacion ADD instrumento text, ADD enajenantes text, ADD adquirientes text, ADD foliotramite text,
    ADD reservante text, ADD clv_catastro text;

UPDATE sir_raw.imxlibros01 SET instrumento = '22', vendedor = ' ANA ', comprador = 'LUIS', caracter = 'X', permiso_div = 'P1',
    autoriza_div = 'AYTO', reservante = 'RES', clv_catastro = 'CLV' WHERE id_gabinete = '1';
UPDATE sir_raw.imxac SET sociedad = 'ACME SC';
INSERT INTO sir_raw.imxhipotecas (id_gabinete, tomo, registro, acto, acreedor, deudor) VALUES ('1', 'H1', '1', 'EMBARGO', 'BANCO', 'JUAN');
INSERT INTO sir_raw.imxarrendamiento (id_gabinete, tomo, registro, arrendador) VALUES ('1', 'R1', '1', 'DUEÑO');
INSERT INTO sir_raw.imxresoluciones (id_gabinete, tomo, registro, entidad, persona) VALUES ('1', 'S1', '1', 'JUZGADO', 'PEDRO');
INSERT INTO sir_raw.imxplanestatal (id_gabinete, tomo, registro, finscripcion) VALUES ('1', 'P1', '1', '01/02/1990');

UPDATE sir_raw.imxoperacion SET foliotramite = 'SIR-1', enajenantes = 'EVA' WHERE id_gabinete = '1';
-- Operation 3 is a multi-operation. Its children share fprelacion and have no folio of their own.
UPDATE sir_raw.imxoperacion SET foliotramite = 'SIR-3', fprelacion = '01/03/2020 09:00:00' WHERE id_gabinete = '3';
INSERT INTO sir_raw.imxoperacion (id_gabinete, tipo_caso, tomo, registro, acto, fprelacion, foliotramite, antecedentes) VALUES
    ('20', '1', 'UNICO', '520', 'DONACION', '01/03/2020 09:00:00', NULL, '1;UNICO;200'),
    ('21', '2', 'UNICO', '521', 'EMBARGO',  '01/03/2020 09:00:00', ' ', NULL),
    ('22', '1', 'UNICO', '522', 'DONACION', '01/03/2020 09:00:00', 'SIR-22', NULL),  -- own folio: another request
    ('23', '8', NULL, NULL, NULL,           '01/03/2020 09:00:00', NULL, NULL);      -- certificate: not migrated

-- A multi-operation without folio, and its child.
INSERT INTO sir_raw.imxoperacion (id_gabinete, tipo_caso, acto, fprelacion) VALUES
    ('30', '9', NULL, '02/03/2020 09:00:00'), ('31', '1', 'DONACION', '02/03/2020 09:00:00');

-- Antecedents: 41 -> 40 links; 42 is an inactive copy; 43 and 44 point at each other;
-- 45 points at itself; 46 has two candidates (A3;1 is repeated).
INSERT INTO sir_raw.imxlibros01 (id_gabinete, tomo, registro, antecedentes) VALUES
    ('40', 'E1', '1', NULL), ('41', 'E1', '2', '1;E1;1'), ('42', 'UNICO', '522', '1;E1;1'),
    ('43', 'E1', '3', '1;E1;4'), ('44', 'E1', '4', '1;E1;3'), ('45', 'E1', '5', '1;E1;5'), ('46', 'E1', '6', '1;A3;1');

-- A record created by the application, which the migration must never touch.
INSERT INTO service_record.registro_servicio (seccion_id, folio, origen_id) VALUES (1, 'APP-1', 1);
INSERT INTO service_record.pago (registro_servicio_id, folio) SELECT id, 'APP' FROM service_record.registro_servicio;
INSERT INTO service_record.interesado (registro_servicio_id, nombre) SELECT id, 'APP' FROM service_record.registro_servicio;
INSERT INTO service_record.tramite_documentos (servicio_id, nombre_documento) SELECT id, 'APP' FROM service_record.registro_servicio;
