-- Documents of SIR. Only for a scratch database.
CREATE TABLE sir_raw.imx_documento (titulo_aplicacion text, id_gabinete text, id_carpeta_padre text, id_documento text, nombre_documento text,
    id_tipo_docto text, fh_creacion text, fh_modificacion text);
CREATE TABLE sir_raw.imx_pagina (titulo_aplicacion text, id_gabinete text, id_carpeta_padre text, id_documento text, numero_pagina text,
    volumen text, nom_archivo_vol text, nom_archivo_org text);
CREATE TABLE sir_raw.imx_volumen (volumen text, unidad_disco text, ruta_base text, ruta_directorio text);

INSERT INTO sir_raw.imx_volumen VALUES ('V1', 'e:\', 'AlmLib\vols\', '_volumen\\000\V1\'), ('V2', 'e:\', ' AlmLib\vols\ ', '_volumen\000\V2\');
INSERT INTO sir_raw.imx_documento VALUES
    ('LIBROS01',  '1',   '0', '0', ' Registro ',  '3', '2007-11-07 10:20:30', '2008-01-02 00:00:00'),
    ('LIBROS01',  '1',   '1', '0', 'INSTRUMENTO', '2', '2009-01-01 00:00:00', NULL),  -- same id in another folder
    ('LIBROS01',  '2',   '0', '0', 'Registro',    '3', NULL, NULL),                   -- no pages
    ('AC ',       '1',   '0', '0', 'Registro',    '7', NULL, NULL),                   -- title with a space
    ('OPERACION', '1',   '0', '0', 'FIRMADO',     '1', NULL, NULL),                   -- same cabinet number, another table
    ('OPERACION', '23',  '0', '0', 'CERTIFICADO', '2', NULL, NULL),                   -- its record is not migrated
    ('COMERCIO',  '1',   '0', '0', 'Registro',    '2', NULL, NULL);                   -- not a migrated table
INSERT INTO sir_raw.imx_pagina VALUES
    ('LIBROS01',  '1',   '1', '0', '1', 'V1', '00000003.tif', '00000003.jpg'),
    ('LIBROS01',  '1',   '0', '0', '10', 'V1', '00000002.tif', '00000002.jpg'),
    ('LIBROS01',  '1',   '0', '0', '2', 'V1', 'Imx00001.TIF', 'Imx00001.jpg'),
    ('LIBROS01',  '1',   '0', '9', '1', 'V1', 'lost.tif', 'lost.jpg'),                -- page without document
    ('AC',        '1',   '0', '0', '1', 'V2', '414000011792.tif', '46D98898.jpg'),    -- file renamed in the volume
    ('OPERACION', '1',   '0', '0', '1', 'V2', '044001303.tif', '044001303.xml'),
    ('OPERACION', '23',  '0', '0', '1', 'V2', 'a.tif', 'a.jpg'),
    ('COMERCIO',  '1',   '0', '0', '1', 'V2', 'b.tif', 'b.jpg'),
    ('LIBROS01',  '9.5874E+10', '0', '0', '1', 'V2', 'c.tif', 'c.jpg');               -- number cut by the export
