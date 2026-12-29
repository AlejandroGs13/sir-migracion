-- Tiny SIR sample for 10_validacion_test.sql. Only for a scratch database.
SET session_replication_role = replica;  -- catalogs without their parent rows
TRUNCATE catalogs.actos, catalogs.notario, catalogs.reserva CASCADE;
INSERT INTO catalogs.actos (id, descripcion_acto, seccion_id, origen_id, activo) VALUES
    (1, 'DONACION', 1, 1, false), (2, 'DONACION', 1, 1, true), (3, 'EMBARGO', 2, 1, true),
    (4, 'CONVENIO MODIFICATORIO', 2, 1, true), (5, 'CONVENIO MODIFICATORIO', 7, 1, true),
    (6, 'COMPRAVENTA PRIVADA', 1, 1, false);
INSERT INTO catalogs.notario (id, numero, notario, origen_id) VALUES (85, 0, 'FORANEO', 2), (10, 10, 'LOCAL', 2), (11, 77, 'OTRO ORIGEN', 1);
INSERT INTO catalogs.reserva (id, reserva) VALUES (1, 'DE DOMINIO');
SET session_replication_role = origin;

CREATE SCHEMA sir_raw;
CREATE TABLE sir_raw.imxlibros01 (id_gabinete text, tomo text, registro text, acto text, notario text, volumen text, antecedentes text,
    fprelacion text, finscripcion text, finstrumento text, reserva text, fpermiso_div text, num_lotes text);
CREATE TABLE sir_raw.imxhipotecas (id_gabinete text, tomo text, registro text, acto text, antecedentes text, finscripcion text);
CREATE TABLE sir_raw.imxarrendamiento (LIKE sir_raw.imxhipotecas);
CREATE TABLE sir_raw.imxac (LIKE sir_raw.imxhipotecas);
CREATE TABLE sir_raw.imxresoluciones (LIKE sir_raw.imxhipotecas);
CREATE TABLE sir_raw.imxplanestatal (id_gabinete text, tomo text, registro text, finscripcion text);
CREATE TABLE sir_raw.imxoperacion (id_gabinete text, tipo_caso text, tomo text, registro text, acto text, notario text, volumen text,
    antecedentes text, fprelacion text, finscripcion text, finstrumento text, reserva text, folio_recibo text, monto_recibo text);

INSERT INTO sir_raw.imxlibros01 (id_gabinete, tomo, registro, acto, notario, volumen, antecedentes, finscripcion, reserva, num_lotes) VALUES
    (1, 'UNICO', '100', 'DONACION', '10', '5', NULL, '01/02/1990', 'DE DOMINIO', '3'),      -- twin of operation 1
    (2, 'UNICO', '200', E' DONACION\n', '0', NULL, '1;UNICO;100', '01/02/85', 'OTRA', 'x'),  -- no twin: stays active
    (3, 'A1', '1', 'EMBARGO', '999', NULL, '1;A1;9', '31/02/1990', NULL, NULL),
    (4, 'A1', '2', 'NO EXISTE', 'ABC', NULL, 'texto libre', '0', NULL, NULL),
    (5, 'A1', '3', NULL, '77', NULL, '4;A1;1', '01/01/2099', NULL, NULL),
    (6, 'A2', '1', NULL, NULL, NULL, '1;A3;1', NULL, NULL, NULL),
    (7, 'A3', '1', NULL, NULL, NULL, '1;0;0', '01/01/1899', NULL, NULL),
    (8, 'A3', '1', NULL, NULL, NULL, NULL, '1-2-2000', NULL, NULL),
    (9, '0', '0', NULL, NULL, NULL, NULL, '01 DE FEBRERO 1937', NULL, NULL),
    (10, 'A4', '1', 'COMPRA VENTA PRIVADA', NULL, NULL, NULL, NULL, NULL, NULL);          -- known equivalence
INSERT INTO sir_raw.imxac (id_gabinete, tomo, registro) VALUES (1, 'A1', '1');
INSERT INTO sir_raw.imxoperacion (id_gabinete, tipo_caso, tomo, registro, acto, fprelacion, folio_recibo, monto_recibo) VALUES
    (1, '1', 'UNICO', '100', 'DONACION', '01/02/2020 10:20:30', 'EX123', '$1,234.50'),
    (2, '1007', 'UNICO', '100', '(3) CONVENIO MODIFICATORIO', NULL, '55', '-2'),
    (3, '9', NULL, NULL, 'EMBARGO', NULL, NULL, NULL),
    (4, '8', NULL, NULL, NULL, NULL, NULL, NULL),
    (5, 'BASURA', NULL, NULL, NULL, NULL, NULL, NULL);
