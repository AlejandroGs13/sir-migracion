# Business context: SIR -> IFREO migration

Fuente: 6 archivos de Google Drive (cuenta salinaskycifreo), leidos en solo lectura el 2026-12-17.

| Abreviatura | Archivo | fileId |
|---|---|---|
| DOCX | MigracionSIR.docx (reglas de negocio) | 1lM6IqRibcwc0I0crMYffOFAPbj1SiyXK |
| MAP | SIR_tablas_migracion (Google Sheet; hojas I, II, III, IV, V, VI, VII, IX, SEC-INC, DOC, DOC-INC) | 1kBFQ0iLFwnWx4ZCV0O6Z1TwAoCtG0nB2t25XXmHlp8U |
| CAT | Catalogos_SIR.xlsx | 1UA_yP13rgvo3ajJL2nxhiuwKnjmVEwVA |
| INC | INCIDENCIAS_SIR.xlsx | 1_UKBl2xGfQB69OAh0b9ar0OzjHxEepih |
| INC1 | INCIDENCIAS_SIR_SEC_I.xlsx | 1ogXhmBcjhHGjUi4Q-S7SdECmbixlKsIh |
| IMP | INCIDENCIAS_IMPORTACION_DB.txt (log de impdp Oracle) | 1PJpLpjiJhHzMBvoAudhZauptDzDVcT1F |

Notas de lectura:
- Las citas van entre comillas, literales (incluidas las faltas de ortografia del original).
- El DOCX no tiene numeracion de secciones; se cita por su encabezado en mayusculas (TABLAS, FECHAS, NUMEROS, SOLICITANTE, VOLUMEN, PAGO, REGISTRO ACTIVO, ANTECEDENTES, INTERESADOS, etc.).
- Hoja "VIII" no existe en MAP (las hojas son I-VII y IX). La hoja "VI" de MAP tiene encabezado "IMXLIBRO01" (parece copia de la hoja I), no IMXPLANESTATAL.
- En MAP la columna VALOR de `registro_servicio.seccion_id` dice "1 (IMXLIBROS01)" en casi todas las hojas (copia/pega); solo la hoja III dice "3 (IMXARRENDAMIENTO)".
- Hay un unico comentario abierto en MAP (anclado a SEC-INC, referencia rota `#REF!`): "Se pueden migrar y enviar el dato como incidencia para su revision".

---

## General rules (DOCX, seccion TABLAS)

- Alcance: "Se migrarán todos los trámites existentes en la BD SIR al nuevo esquema de datos del Sistema de IFREO."
- Origen historico vs. operacion: "Las tablas IMXLIBROS01, IMXHIPOTECAS, IMXAC, IMXPLANESTATAL Y IMXARRENDAMIENTO tiene la información que se cargó antes de iniciar la operación el Sistema SIR" y "La tabla IMXOPERACION tiene la información capturada a partir del inicio de operación del Sistema SIR."
- Duplicados: "La duplicidad de información se debe a que se insertaron manualmente los registros para solventar la visualización de los datos dentro del Sistema SIR." y "Cuando exista duplicidad de la información, se debe mostrar estos registros al usuario para que determine cuál es el correcto. El registro correcto pasará a un estado ACTIVO y el otro a uno de BAJA."
- Tomo UNICO: "La tabla IMXOPERACION tiene los TOMOS con valor a UNICO, las demás tablas de operación tienen los TOMOS con valor diferente a UNICO."
- Saneamiento de texto: "serán saneados, se eliminarán los saltos de línea, tabulaciones y espacios al principio y al final del texto."
- Validacion posterior: "Todos los trámites migrados deben tener un proceso de validación, en el cual se solventará las incidencias encontradas y se corregirá la información que el usuario considere necesaria. Se llevará un control para saber qué trámites fueron validados, y si la información fue actualizada."
- Definicion de incidencia: "Una incidencia es un un acontecimiento diferente al esperado, este se da cuando una fecha no es la correcta, el texto no es un número, el valor no se encontró en un catálogo, entre otros eventos."
- Bloqueo por antecedente: "No se puede iniciar un trámite si su antecedente tiene alguna incidencia, todas las incidencias deben ser solventadas."
- Fecha de registro: "La fecha de registro será la fecha en que se migre la información." (MAP: `registro_servicio.fecha_registro` = "Fecha de captura").

### Section -> source tables (DOCX)

| Seccion | Tabla 1 | Tabla 2 |
|---|---|---|
| 1 | imxlibros01 | imxoperacion. Sección 1 y 1001 |
| 2 | imxhipotecas | imxoperacion. Sección 2 y 1002 |
| 3 | imxarrendamiento | imxoperacion. Sección 3 y 1003 |
| 4 | imxac | imxoperacion. Sección 4 y 1004 |
| 5 | imxresoluciones | imxoperacion. Sección 5 y 1005 |
| 6 | imxplanestatal | imxoperacion. Sección 6 y 1006 |
| 7 | imxoperacion. Sección 7 y 1007 | |
| 8 | imxoperacion. Sección 8 y 1008 | |
| 9 | imxoperacion. Sección 9 y 1009 | |

---

## F1 - Dates

DOCX, seccion FECHAS:
- "Las Fechas están almacenadas como texto, se requiere convertir a un tipo de dato válido antes de migrarlos al nuevo esquema."
- Formatos identificados: d/m/aa (año 2 digitos, sep "/"), d/m/aaaa, d/m/aaaa hh:mm:ss (sep "/ :"), d-m-aaaa (sep "-"); dia y mes de 1 a 2 digitos.
- "Se mandaran a incidencia para su revisión:" "Los años de 2 dígitos", "Las fechas inferiores a 01/01/1900", "Las fechas que no sean válidas o que no tengan un formato correcto".
- "Los campos con los siguientes valores se pasarán a NULL": "Campo vacío", "Campo que solo contenga espacios", "Campo donde el año sea 0".
- FECHA INSTRUMENTO: "La fecha del instrumento debe ser una fecha válida."
- SUBDIVISIÓN: "La fecha de permiso debe ser una fecha válida".

Resumen de la regla:
- 2 digitos (01/01/03) -> incidencia (no se infiere siglo).
- Año < 1900 -> incidencia.
- 00/00/1995 o 31/02/2012 -> incidencia (fecha no valida). Pero si el año es 0 (p. ej. 00/00/0000) -> NULL segun la regla "año sea 0". Nota: SEC-INC si reporta "00/00/0000" (6) como "día no valido", contradiccion menor con la regla.
- Texto libre (01/FEB/12, 0013, --/03/2007) -> incidencia (formato incorrecto).
- Fechas futuras: no dice nada.

Evidencia en MAP hoja SEC-INC, grupo "INSTRUMENTO, PRELACION, PERMISO DIVISION" (6,707 valores distintos):

| Mensaje | Valores distintos | Registros |
|---|---|---|
| "año no valido" | 6,101 | 23,460 (23,428 con año 2 digitos; 32 con año 4 digitos <1900 tipo 07/04/1654, 14/07/1896, 03/12/0205) |
| "fecha no valida" | 564 | 606 (p. ej. 01/FEB/12, 01/0372012, --/03/2007, 0013) |
| "mes no valido" | 21 | 22 (p. ej. 01/24/2020, 05/72/2001 = formato mm/dd) |
| "valor de hora/fecha fuera de rango" | 14 | 16 (29/02/2006, 31/02/2012) |
| "día no valido" | 7 | 12 (00/00/0000 x6, 00/04/2000) |

## F2 - Antecedents (ANTECEDENTES = seccion;tomo;registro)

DOCX, seccion ANTECEDENTES:
- "El antecedente está compuesto de 3 partes separadas por punto y coma"
- "Sección. Debe ser un número y debe existir en el catálogo de secciones."
- "Tomo. Está compuesto de números y letras." / "Registro, está compuesto de números y letras"
- "Se debe buscar el TOMO y REGISTRO del antecedente en los trámites si no existe se manda a incidencia."
- Secciones validas en el antecedente por seccion del tramite: S1: 1,2,3,5; S2: 1,2,5; S3: 1,2,5; S4: 4; S5: 1,2,3,4,6; S6: 5; S7: "TODAS"; S8: "PUEDE TENER O NO"; S9: "N/A".
- Tabla de obligatoriedad: ANTECEDENTES es "OPC" en secciones 1-5 (tanto en historicas como en OPERACIÓN).

MAP (hojas I-IX): `antecedentes.seccion_id` <- ANTECEDENTES (1); `antecedentes.tomo` <- ANTECEDENTES (2); `antecedentes.registro` <- ANTECEDENTES (3); `antecedentes.registro_servicio_id` = "FK registro_servicio" (el tramite que *tiene* el antecedente). Columnas destino sin origen: `folio_sir`, `condiciones`, `anio`, `tomo_bis`, `bis`.

Lo que NO dice: no hay regla para cuando TOMO;REGISTRO coincide con varios tramites, ni para placeholders (0, X, 00); no menciona "historial traslativo" ni una columna `antecedente_registro_id` (enlace al registro previo). El unico modelo de enlace documentado es la busqueda por TOMO+REGISTRO y, si no existe, incidencia.

Evidencia (MAP SEC-INC, grupo ANTECEDENTES, 44,575 valores distintos):

| Mensaje | Distintos | Registros | Ejemplos |
|---|---|---|---|
| "no es un antecedente valido" | 37,576 | 51,396 | "1;;" (822), "0" (628), "LIBROS01;IA1986;69" (437), "SIN ANTECEDENTES REGISTRALES" (199), "CERTIFICADO PARCELARIO" (43) |
| "antecedente no encontrado" | 6,956 | 25,537 | "1;X;X" (8,199), "4;0;0" (6,740), "4;UNICO;0" (252), "1;00;00" (104) |
| "antecedente no valido" | 31 | 940 | "1;0;0" (868), "1;UNICO;0" (18) |
| "antecedente no requerido para la seccion 9" | 8 | 8 | |
| "seccion no valida" | 4 | 5 | "0;0;0", "11;ZA25;143" |

Ambiguedad de enlace documentada en INC/INC1 (sin regla de resolucion):
- INC "ANTECEND1" (290 filas): cadenas TOMO/REGISTRO -> ANTECEDENTE de varios niveles (p. ej. A385;26 -> A660;196 -> UNICO;2986), donde un mismo antecedente tiene multiples hijos.
- INC "ANTECED2" / INC1 "ANTECED. FLUJO": flujo LIBROS -> OPERACIONES (B110;180 -> UNICO;48425 -> HIPOTECA UNICO;15147 -> ... -> certificados tipo caso 8 con antecedente 1;UNICO;48425).
- INC "ANTECED3" / INC1 "ANTECEDENTES": "NOTA: Se muestran los antecedentes diferentes encontrados en las tablas IMXLIBROS01 y IMXOPERACION" -> 120 filas (82 IMXLIBROS01, 38 IMXOPERACION) sobre 47 pares TOMO/REGISTRO; el mismo TOMO/REGISTRO apunta a antecedentes distintos (p. ej. A926;275 -> "1;A687;52" y "1;AA687;52").

## F3 - tomo/registro uniqueness, record identity

- DOCX: solo la regla de duplicados ("se debe mostrar estos registros al usuario para que determine cuál es el correcto. El registro correcto pasará a un estado ACTIVO y el otro a uno de BAJA.") y "La tabla IMXOPERACION tiene los TOMOS con valor a UNICO". No define una llave unica.
- MAP: TOMO y REGISTRO son NOT NULL en las tablas historicas y nullable en IMXOPERACION (VARCHAR2(7)); no aparecen mapeados a `registro_servicio` en hojas I-IX. MAP "DOC-INC" los mapea a `registro_servicio_ext.tomo`, `registro_servicio_ext.registro`, `registro_servicio_ext.finscripcion`, `registro_servicio_ext.reservante`, `registro_servicio_ext.clave_catastro` (tabla `registro_servicio_ext`, no presente en hojas I-IX).
- Identidad tecnica: ID_GABINETE NUMBER NOT NULL en todas las tablas fuente; `registro_servicio.folio` <- FOLIOTRAMITE (folio SIR).
- Evidencia de duplicados:
  - INC "TOMO-REG DUP": "Tablas IMXLIBROS01 y IMXOPERACION relacionadas por las columnas TOMO y REGISTRO, donde TIPO_CASO es 1 o 101. Se tomo como pivote la tabla IMXLIBROS01" -> 248 combinaciones (185 en IMXLIBROS01, 63 en IMXOPERACION); 215 con 2 repeticiones, 15 con 3, 18 con 4.
  - INC1 "TOMO-REGISTRO": "NOTA: Información repetida de TOMO y REGISTRO. En la tabla IMXOPERACION solo se consideraron las Secciones 1 y 1001." -> 571 filas (505 IMXLIBROS01, 66 IMXOPERACION), 260 pares distintos.
  - INC "FOLIO SIR DUP" (IMXOPERACION): 332 filas, 159 folios distintos (incluye folio "0"); tipo_caso 1 (166), 8 (60), 7 (41), 1001 (23), 2 (13), 9 (12), 4 (7), 1004 (6), 1002 (3), 1007 (1).
  - INC1 "FOLIO SIR": "NOTA: Folios SIR repetidos en la Seccion 1 y 1001 de la tabla IMXOPERACION" -> 136 filas, 63 folios.
  - INC "FOLIO SIR DIF": IMXOPERACION vs CG_CASO por ID_GABINETE, 86 filas con folio distinto (p. ej. SIR-0004281 vs SIR-0004281A).
  - INC "TIPO CASO DIF": 215 filas con tipo_caso distinto entre IMXOPERACION y CG_CASO (1001<->1: 83; 1<->7: 46; 1<->2: 17; 8<->1: 9 ...). Ambas hojas tienen una etiqueta "NO APLICA" sin filas marcadas en los valores (posible leyenda de color; no se pudo determinar).
  - INC "COMPARAR" (9,230 filas) / INC1 "COMPARACION" (8,689 filas): mismos TOMO/REGISTRO(/ACTO) en IMXLIBROS01 e IMXOPERACION con datos distintos (acto, vendedor/comprador, municipio, notario, volumen, instrumento, antecedentes, fechas, reserva, clave catastral).

## F4 - ACTIVO field (value N)

- MAP: columna fuente `ACTIVO CHAR(8)` aparece en todas las tablas fuente, pero **sin columna destino** (filas sueltas al final de cada hoja). No hay transformacion documentada.
- El significado de ACTIVO = 'N' en SIR: no dice nada.
- No confundir con `registro_servicio.activo` (destino), que tiene su propia regla (ver "Vigencia").

## F5 - Notary 0 / foreign notary, amount, exempt EX/EZ

DOCX, seccion SOLICITANTE:
- "Si el trámite tiene número de notario, la información se migrará a la tabla “Solicitante”."
- "Existen dos tipos de notarios: locales y foráneos." / "Si el notario es local, el número de notario debe estar registrado en el catálogo de notarios."
- "Los notarios foráneos, están clasificados con los siguientes valores:" 0, 00, 000, 0000.
- "Se mandaran a incidencia para su revisión y captura de datos faltantes:" "El solicitante es un notario foráneo."

MAP: `solicitante.tipo_solicitante_id` = "2 (notario)"; `solicitante.notario_id` = "FK notario (locales)"; `solicitante.tipo_notario_id` = "1 (local, >0), 2(foraneo, =0)" <- NOTARIO; `numero_notario`, `nombre_completo`, `estado_id` = "foraneos". `notario.numero` <- NOTARIO (Catalogo).
CAT "catalogo_notarios": ID 1 = NUMERO 0 "NOTARIO FORANEO" (ESTADO False); 106 notarios. CAT "Cat_Estados": 32 estados, "Oaxaca" con observacion "Omitir" (aplica a foraneos). CAT "Cat Notario Formulario": formularios con notario = Registro de Propiedad, Hipotecas, Asociaciones, Anotaciones Marginales, Certificados, MultiOperación.

Evidencia (MAP SEC-INC, grupo NOTARIO): "capturar notario foreaneo" 23,509 registros (0 = 12,471; 00 = 219; 000 = 8; 0000 = 10,811); "numero de notario no encontrado" 172 valores / 20,727 registros (p. ej. 0001, 0002, 002, 0020); "numero de notario no valido" 19 valores / 51 registros (p. ej. "0,067", "|").

DOCX, seccion PAGO:
- "El pago está compuesto por FOLIO y MONTO, o en su caso si es EXENTO de pago."
- "El Monto puede tener o no decimales, y pueden estar separados en millares con comas."
- "No es posible determinar si los campos de folio, monto y exento de pago son válidos, por lo que toda la información se mandará a incidencia para su revisión."
- Obligatoriedad: PAGO vacio para tablas historicas; "REQ" en OPERACIÓN secciones 1-5.

MAP: `pago.folio` <- FOLIO_RECIBO (VARCHAR2 55), `pago.monto` (varchar 255) <- MONTO_RECIBO (VARCHAR2 20), solo desde IMXOPERACION; `pago.exento` bool sin origen.
Folios EX/EZ como marca de exento: no dice nada (ni en DOCX ni en MAP). NUMEROS (DOCX): "Toda información que no sea un número" -> incidencia.

## F6 - Text encoding (Ã, Â)

- Documentos: no dice nada sobre codificacion. La unica regla de texto es el saneamiento (saltos de linea, tabulaciones, espacios).
- Evidencia: INC1 "COMPARACION" contiene "BOLAÃ¿OS" (Ñ corrupta). IMP muestra errores ORA-12899 por crecimiento de bytes al convertir juego de caracteres (p. ej. RESERVANTE "actual: 112, maximum: 110" con bytes `...4D55C3BF` = "MUÿ"), lo que indica doble codificacion en origen.

## F7 - Scanned documents and pages

- DOCX: no dice nada.
- MAP hoja "DOC" (solo listas de columnas, sin reglas ni transformaciones):
  - Fuente `imx_documento`: titulo_aplicacion, id_gabinete, id_carpeta_padre, id_documento, nombre_documento, nombre_usuario, prioridad, id_tipo_docto, fh_creacion, fh_modificacion, numero_accesos, numero_paginas, titulo, autor, materia, descripcion, clase_documento, estado_documento, tamano_bytes, compartir, token_compartir.
  - Fuente `imx_pagina`: titulo_aplicacion, id_gabinete, id_carpeta_padre, id_documento, numero_pagina, volumen, tipo_volumen, nom_archivo_vol, nom_archivo_org, tipo_pagina, anotaciones, estado_pagina, tamano_bytes.
  - Fuente `imx_volumen`: volumen, unidad_disco, ruta_base, ruta_directorio, capacidad, tipo_volumen.
  - Valores de titulo_aplicacion: AC, ARRENDAMIENTO, CERTIFICADOS, COMERCIO, HIPOTECAS, INDICE, LIBROS01, OPERACION, PLANESTATAL, RESOLUCIONES, USR_GRALES.
  - Destino `archivos_digitalizacion`: id, nombre_documento, folio, acto, ruta, documento_a_escanear_id, fecha_registro.
  - Destino `tramite_documentos`: id, nombre_archivo, ruta_directorio, id_documento, fecha_creacion, servicio_id, id_tipo_documento, numero_pagina, nombre_documento, ruta_base, fecha_modificacion.
  - La alineacion por filas sugiere: nombre_documento -> nombre_archivo; ruta -> ruta_directorio; documento_a_escanear_id -> id_documento; fecha_registro -> fecha_creacion. No hay mapeo explicito columna a columna desde imx_*.
- id_gabinete = -1: no dice nada.
- Volumetria (IMP): IMX_PAGINA 18,107,109 filas (1.185 GB); IMX_DOCUMENTO 3,354,798; IMX_CARPETA 1,425,504; IMX_PAGINA_FIRMA 2,065,043; IMX_VOLUMEN 12,588; IMX_ORG_CARPETA 401,136.
- VOLUMEN (campo de tramite, no de imagen), DOCX: "No es posible determinar si el volumen es válido o no, por lo que todos los volúmenes se mandaran a incidencia para su validación." MAP: `propiedad.volumen` int4 <- VOLUMEN VARCHAR2(10).

## F8 - IMXOPERACION tipo_caso

DOCX, seccion TABLAS (catalogo de SECCIÓN / tipo de caso):

| ID correcto | Sección | ID Ventanilla |
|---|---|---|
| 1 | REGISTRO DE LA PROPIEDAD | 1001 |
| 2 | HIPOTECAS Y DEMAS GRAVAMENES | 1002 |
| 3 | ARRENDAMIENTOS | 1003 |
| 4 | SOCIEDADES Y ASOCIACIONES CIVILES | 1004 |
| 5 | SENTENCIAS | 1005 |
| 6 | PLAN DE DESARROLLO URBANO | 1006 |
| 7 | Anotaciones Marginales | 1007 |
| 8 | Certificados | 1008 |
| 9 | Multi Operaciones Ligadas | 1009 |

- "El catálogo de SECCIÓN tiene duplicado los nombres de las secciones pero con diferente “id”. El motivo por el cual se duplicó fue por una iniciativa llamada “ventanilla única”. Estos ids se utilizan en la tabla IMXOPERACION."
- "Los trámites con id de ventanilla única (1001 al 1009) se deben mapear a su id correspondiente, por ejemplo, el 1001 se migrará como 1. A estos trámites se les agregara una bandera que indique que ese registro pertenece a “ventanilla única”."
- CAT "catalogo_seccion_Servicios" (SIR CG_TIPO_CASO): 1-9 con TC_WHO_CAN_INIT "RECEPCION_DOCS"; 1001-1009 con "VU_RECEPCION_DOCS"; TC_GAVETA_DEFINITIVA: LIBROS01, HIPOTECAS, ARRENDAMIENTO, AC, RESOLUCIONES, PLANESTATAL, ANOTACIONES, CERTIFICADOS (9 y 1009 sin gaveta). Nota al pie: "* se validara que la infirmacion se halla mgrado correctamente".
- Tipo 8 (Certificados): DOCX lo incluye en alcance ("Sección 8 | imxoperacion. Sección 8 y 1008"); antecedente "PUEDE TENER O NO"; INTERESADOS "N/A \*\* depende del tipo de certificado"; TABLAS/OPERACIÓN: solo SERVICIO = REQ. **No hay hoja "VIII" en MAP** (sin mapeo de columnas para certificados). CAT actos seccion 8: CERTIFICADO DE INSCRIPCION O NO INSCRIPCION; CERTIFICADO DE EXISTENCIA O NO DE GRAVAMEN; CERTIFICADO DE PROPIEDAD O NO PROPIEDAD; HISTORIA DEL TRACTO SUCESIVO REGISTRAL; COPIA CERTIFICADA.
- Tipo 7 (Anotaciones Marginales): antecedente "TODAS"; MAP hoja VII -> `datos_anotacion_marginal` (volumen, fecha_contrato "agregar columna", detaller_instrumento, acto_contrato_id, reserva_id "Catalogo, agreagar columna") enlazado por `registro_servicio.detalles_anotacion_marginal_id`; `interesado.tipo_interesado_id` "¿null?". CAT actos seccion 7: 25 actos (ACUERDO ADMINISTRATIVO, ANOTACION DE DEMANDA, AVISO PREVENTIVO, CANCELACION..., RECTIFICACION DE MEDIDAS, SEGUNDO TESTIMONIO, ...).
- Volumen de 129k filas tipo 8: los documentos no dan conteos por tipo_caso.

## P10 - IMXCERTIFICADOS, IMXCOMERCIO, IMXINDICE

- DOCX: no aparecen en la tabla de "Las tablas a migrar son"; la seccion 8 se toma de "imxoperacion. Sección 8 y 1008", no de IMXCERTIFICADOS.
- CAT IMX_APLICACION las lista como gavetas: "8 | IMXCERTIFICADOS | CERTIFICADOS | Certificados emitidos", "IMXCOMERCIO | COMERCIO | COMERCIO", "IMXINDICE | INDICE | INDICES" (las dos ultimas sin id de seccion).
- MAP "DOC" incluye CERTIFICADOS, COMERCIO e INDICE como valores de titulo_aplicacion (documentos digitalizados), sin hojas de mapeo de datos.
- Conclusion: no se documenta su migracion como tramites; solo aparecen como origen de documentos. IMP: IMXCERTIFICADOS 28 filas, IMXCOMERCIO 83,419, IMXINDICE 81.

---

## Other topics

### Vigencia / VIGENTE / registro_servicio.activo
- MAP hoja I: `registro_servicio.activo` bool NOT NULL, VALOR "No es un atencedente (VIGENTE)". Hojas V y VI: "No es un atencedente". Hojas II, III, IV: "False".
- DOCX, REGISTRO ACTIVO (SECCIÓN I): "Para determinar si un trámite está activo o no, se buscará el TOMO y REGISTRO en la columna ANTECEDENTES de la Sección I en las tablas IMXLIBROS 01 e IMXOPERACION, si no existen coincidencias el ESTATUS del trámite será ACTIVO."
- "Existen trámites que no se pueden determinar si están ACTIVOS, estos trámites corresponden principalmente a ventas parciales o totales. El usuario tendrá que determinar si un trámite está ACTIVO iniciando un proceso jurídico, si se determina que es ACTIVO, deberá cambiarse su ESTATUS."
- REGISTRO ACTIVO (DISTINTO A LA SECCIÓN I): "No es posible determinar si un registro está activo, por lo que todos serán falsos."
- CAT "Cat Estatus": "Capturado", "En proceso de digitalización" (sin relacion explicita con la migracion).

### Oficina (office) assignment
- No dice nada. (IMP registra CONTROL_DISTRITOS con 3 filas, sin regla asociada.)

### Does every record generate an incidencia?
- No como regla general, pero varias reglas lo producen en masa: "todos los volúmenes se mandaran a incidencia"; PAGO "toda la información se mandará a incidencia"; notario foraneo -> incidencia. Ademas: fechas invalidas, no numeros, acto/reserva fuera de catalogo, antecedente no encontrado.
- En la practica, todo tramite con VOLUMEN o PAGO tendra al menos una incidencia.
- Comentario MAP: "Se pueden migrar y enviar el dato como incidencia para su revision".

### Acto y reserva (catalog)
- DOCX ACTO: "El nombre del acto debe existir en el catálogo de actos." / "El acto de un trámite no puede pertenecer a una sección diferente a la del trámite, por ejemplo, el acto de un trámite de la Sección I no puede ser Hipoteca que pertenece a la Sección II."
- DOCX RESERVA: "La reserva debe existir en el catálogo de reservas." CAT "Cat Reservas": DE DOMINIO, DE USUFRUCTO.
- CAT "catalogo_Actos": 84 actos (S1: 42, S2: 3, S3: 1, S4: 3, S5: 5, S7: 25, S8: 5; S6 y S9 sin actos), con columnas CONSECUTIVO/VALOR/TABLA hacia MXACTO01, MXACTHIP, etc.

### ERPP overlap / duplicates
- "ERPP": no dice nada. La duplicidad documentada es entre tablas historicas e IMXOPERACION (ver F3) y entre IMXOPERACION y CG_CASO.

### Origen catalog
- No dice nada sobre un catalogo "origen". La distincion de origen documentada es la bandera de "ventanilla única" (tipo_caso 1001-1009). IMP muestra la tabla IMX_ORIGEN_DOCTO (2 filas), sin regla.

### Interesados (DOCX)
| Seccion | Interesado 1 | Interesado 2 |
|---|---|---|
| 1 | vendedor (2) | comprador (1) |
| 2 | acreedor (3) | deudor (4) |
| 3 | arrendador (5) | arrendatario (6) |
| 4* | N/A | N/A |
| 5 | sociedad (7) ** de acuerdo a la seccion | persona (8) |
| 6 | N/A - pendiente | N/A |
| 7 | N/A ** de acuerdo a la seccion | N/A |
| 8* | N/A ** depende del tipo de certificado | N/A |
| 9 | N/A | N/A |

### Required/optional blocks (DOCX, tablas "TABLAS" y "OPERACIÓN")
- Historicas: SERVICIO REQ en 1-9; SOLICITANTE OPC solo en 1; PROPIEDAD REQ en 1-3; PAGO vacio; SUBDIVISIÓN REQ en 1; ANTECEDENTES OPC en 1-5; INTERESADOS REQ en 1-4; ARRENDAMIENTO y SENTENCIA "REQ" en columna 1 (posible desalineacion de la tabla).
- OPERACIÓN: SERVICIO REQ 1-9; SOLICITANTE OPC 1-5; PROPIEDAD REQ 1-3; PAGO REQ 1-5; SUBDIVISIÓN vacio; ANTECEDENTES OPC 1-5; INTERESADOS REQ 1,2,3,5 y OPC 4.

### Subdivision (DOCX)
- "La fecha de permiso debe ser una fecha válida" / "El número de lote debe ser un número". Evidencia SEC-INC NUM LOTES: 8 valores / 10 registros no numericos ("20 LOTES", "1 Y 2").

---

## Mapping spreadsheet summary (MAP), per section

Comun a todas las hojas (destino `service_record`):
- `registro_servicio`: id autoincremental; fecha_registro = fecha de captura/migracion; fecha_prelacion <- FPRELACION (VARCHAR2 20; en I tambien desde IMXLIBROS01); seccion_id <- TIPO_CASO (VARCHAR2 30); folio <- FOLIOTRAMITE (VARCHAR2 20, solo IMXOPERACION); activo (ver Vigencia); FKs solicitante_id, propiedad_id, pago_id, subdivision_id, datos_arrendamiento_id, datos_sentencia_id, detalles_anotacion_marginal_id, datos_multi_operacione_id.
- `solicitante`: tipo_solicitante_id = 2 (notario); notario_id FK notario (locales); tipo_notario_id 1 local (>0) / 2 foraneo (=0) <- NOTARIO VARCHAR2(5); numero_notario, nombre_completo, estado_id para foraneos.
- `notario.numero` <- NOTARIO (catalogo).
- `pago.folio` <- FOLIO_RECIBO; `pago.monto` <- MONTO_RECIBO (solo IMXOPERACION).
- `antecedentes.seccion_id/tomo/registro` <- ANTECEDENTES (1)/(2)/(3); registro_servicio_id FK.
- `interesado.nombre` <- columnas de interesados; tipo_solicitante_id = 1 (Particular); tipo_interesado_id segun seccion.
- Columnas fuente SIN destino en hojas I-IX: ID_GABINETE, ACTIVO, TOMO, REGISTRO, MUNICIPIO, FINSCRIPCION, RESERVANTE, CLV_CATASTRO, UBICACION (solo LIBROS01), CALLENUMERO, COLPUEBLO, CPOSTAL, REFERENCIA, ACTOR3, ACTOR4, OBJETO. DOC-INC asigna parte de ellas a `registro_servicio_ext` (tomo, registro, finscripcion, reservante, clave_catastro) y `propiedad.reserva_id`, `propiedad.caracter`.

| Hoja | Fuente | Tablas destino especificas | Notas |
|---|---|---|---|
| I | IMXLIBROS01 + IMXOPERACION (1/1001) | propiedad: caracter <- CARACTER (solo LIBROS), volumen <- VOLUMEN, fecha_contrato <- FINSTRUMENTO, detaller_instrumento <- INSTRUMENTO (30/50), acto_contrato_id <- ACTO (45/70, catalogo), reserva_id <- RESERVA (catalogo). subdivision (solo LIBROS): numero_permiso <- PERMISO_DIV, autorizado_por <- AUTORIZA_DIV, fecha_contrato <- FPERMISO_DIV, numero_lotes <- NUM_LOTES. interesado.nombre <- VENDEDOR/COMPRADOR (LIBROS) y ENAJENANTES/ADQUIRIENTES (OP); tipo_interesado 2 vendedor / 1 comprador | activo = "No es un atencedente (VIGENTE)" |
| II | IMXHIPOTECAS + IMXOPERACION | propiedad (volumen, fecha_contrato, instrumento solo desde OP; acto desde ambas; reserva solo OP). interesado.nombre <- ACREEDOR/DEUDOR; tipo 3/4 | activo = False |
| III | IMXARRENDAMIENTO + IMXOPERACION | datos_arrendamiento (volumen, fecha_contrato, detaller_instrumento, acto_contrato_id, reserva_id; plazo_arrendamiento, monto_anual sin origen); solicitante.arrendamiento_id FK. interesado <- ARRENDADOR/ARRENDATARIO; tipo 5/6. OBJETO tambien en IMXARRENDAMIENTO | activo = False; seccion_id = 3 |
| IV | IMXAC + IMXOPERACION | propiedad (como II) + nombre_sociedad_asociacion <- SOCIEDAD VARCHAR2(500). interesado.nombre solo desde OP; tipo "2 (VENDEDOR), 1 (COMPRADOR)" (copiado de I) | activo = False |
| V | IMXRESOLUCIONES + IMXOPERACION | datos_sentencia (volumen, fecha_contrato, detaller_instrumento, act_id <- ACTO, reserva_id). interesado.nombre <- ENTIDAD/PERSONA; tipo 7 sociedad / 8 persona | activo = "No es un atencedente" |
| VI | encabezado dice IMXLIBRO01 (deberia ser IMXPLANESTATAL) + IMXOPERACION | propiedad desde OP solamente; interesado tipo 2/1 | activo = "No es un atencedente"; hoja aparentemente no terminada |
| VII | IMXOPERACION (7/1007) | datos_anotacion_marginal (volumen, fecha_contrato "agregar columna", detaller_instrumento, acto_contrato_id, reserva_id "Catalogo, agreagar columna"); registro_servicio.detalles_anotacion_marginal_id FK | tipo_interesado "¿null?" |
| (VIII) | no existe hoja | - | certificados sin mapeo |
| IX | IMXOPERACION (9/1009) | multiple_operaciones (volumen, fecha_contrato, detaller_instrumento, acto_contrato_id, reserva_id; folio "Null"). datos_operacion: folio = "FOLIOTRAMITE-[N]"; seccion_id, acto_id, nomenclatura_antecedente, importe_recibido = "RELACINADO (FPRELACION)" (importe "pendiente"); registro_servicio_id = "Id de seccion IX" | Multi operaciones ligadas por FPRELACION; tipo_interesado "¿null?" |

MAP "DOC-INC" (campos a revisar/incidencia por gaveta: Arrendamientos, Hipotecas, Plan Desarrollo U, Registro Propiedad, Sentencias, Soc. y Asoc, Tramites Sir): registro_servicio.seccion_id (Caso), propiedad.acto_contrato_id (Acto), antecedentes, fecha_prelacion, interesado (Arrendador/Acredor/Vendedor/Persona/Sociedad/Enajenante y Arrendatario/Deudor/Comprador/Adquiriente), solicitante.notario_id, propiedad.volumen, detaller_instrumento, fecha_contrato, registro_servicio_ext.tomo/registro/finscripcion/reservante/clave_catastro, propiedad.reserva_id, pago.folio/monto (Folio Recibo/Monto Recibo), registro_servicio.folio (Folio Sir), propiedad.caracter, subdivision.*; sin destino: Objeto, Calle y numero, Col o Poblacion, Municipio, Codigo Postal, Referencia, Tercer/Cuarto Actor, Ubicacion, Entidad.

---

## Incidencias files: categories and counts

### MAP hoja SEC-INC (validacion de reglas; conteos de registros)
| Grupo | Mensaje | Valores distintos | Registros |
|---|---|---|---|
| NOTARIO | capturar notario foreaneo | 4 | 23,509 |
| NOTARIO | numero de notario no encontrado | 172 | 20,727 |
| NOTARIO | numero de notario no valido | 19 | 51 |
| FECHAS (instrumento, prelacion, permiso division) | año no valido | 6,101 | 23,460 |
| FECHAS | fecha no valida | 564 | 606 |
| FECHAS | mes no valido | 21 | 22 |
| FECHAS | valor de hora/fecha fuera de rango | 14 | 16 |
| FECHAS | día no valido | 7 | 12 |
| ACTO | acto no encontrado | 244 | 102,560 (top: COMPRA VENTA PRIVADA 35,005; "(3) CANCELACION DE GRAVAMEN" 29,480; "(6) AVISO PREVENTIVO" 13,712; "(6) OTROS" 8,384; "(1) RECTIFICACION DE MEDIDAS" 4,157) |
| ACTO | el acto pertenece a otra seccion (1,2,4,5,7,8) | 26 | 9,014 (seccion 4: 8,759, p. ej. CONSTITUCION DE SOCIEDAD 4,223) |
| RESERVA | reserva no encontrada | 62 | 1,578 |
| NUM LOTES | no es un numero | 8 | 10 |
| ANTECEDENTES | no es un antecedente valido | 37,576 | 51,396 |
| ANTECEDENTES | antecedente no encontrado | 6,956 | 25,537 |
| ANTECEDENTES | antecedente no valido | 31 | 940 |
| ANTECEDENTES | antecedente no requerido para la seccion 9 | 8 | 8 |
| ANTECEDENTES | seccion no valida | 4 | 5 |

Observacion: muchos "acto no encontrado" son actos con prefijo de seccion "(n) " (p. ej. "(3) CANCELACION DE GRAVAMEN") o variantes de escritura ("COMPRA VENTA PRIVADA" vs catalogo "COMPRAVENTA PRIVADA").

### INC (INCIDENCIAS_SIR.xlsx)
| Hoja | Descripcion (literal del encabezado) | Filas |
|---|---|---|
| TOMO-REG DUP | "TOMO y REGISTRO duplicado ... donde TIPO_CASO es 1 o 101. Se tomo como pivote la tabla IMXLIBROS01" | 248 |
| FOLIO SIR DUP | "FOLIO SIR duplicado Tabla IMXOPERACION" | 332 (159 folios) |
| FOLIO SIR DIF | "FOLIOS SIR Diferentes Tablas IMXOPERACION y CG_CASO relacionadas por la columna ID_GABINETE" | 86 |
| TIPO CASO DIF | "TIPOS DE CASO diferentes Tablas IMXOPERACION y CG_CASO relacionadas por la columna ID_GABINETE" | 215 |
| COMPARAR | "Campos comunes con informacion diferente Tablas IMXLIBROS01 y IMXOPERACION relacionadas por las columnas TOMO y REGISTRO" | 9,230 |
| ANTECEND1 | Cadenas TOMO/REGISTRO -> ANTECEDENTE (hasta 8 niveles) | 290 |
| ANTECED2 | Flujo de antecedentes TABLA LIBROS -> TABLA OPERACIONES (ejemplo B110;180) | 16 |
| ANTECED3 | Antecedentes distintos para el mismo TOMO/REGISTRO (TABLA LIBROS) | 80 |

### INC1 (INCIDENCIAS_SIR_SEC_I.xlsx, solo seccion I)
| Hoja | Nota (literal) | Filas |
|---|---|---|
| TOMO-REGISTRO | "Información repetida de TOMO y REGISTRO. En la tabla IMXOPERACION solo se consideraron las Secciones 1 y 1001." | 571 (505 LIBROS01, 66 OPERACION; 260 pares) |
| FOLIO SIR | "Folios SIR repetidos en la Seccion 1 y 1001 de la tabla IMXOPERACION" | 136 (63 folios; 116 sec 1, 20 sec 1001) |
| COMPARACION | "Se compararon las tablas IMXLIBROS01 y IMXOPERACION, se relacionaron a traves de las columnas TOMO, REGISTRO y ACTO." | 8,689 |
| ANTECEDENTES | "Se muestran los antecedentes diferentes encontrados en las tablas IMXLIBROS01 y IMXOPERACION" | 120 (47 pares) |
| ANTECED. FLUJO | igual a ANTECED2 | 16 |

### IMP (INCIDENCIAS_IMPORTACION_DB.txt)
Filas rechazadas por ORA-12899 (valor demasiado largo tras conversion de caracteres):
| Tabla | Columna | Rechazadas | Importadas |
|---|---|---|---|
| IMXOPERACION | RESERVANTE (112, 132 > 110) | 2 | 364,044 de 364,046 |
| IMXHIPOTECAS | DEUDOR (111 > 110) | 1 | 111,136 de 111,137 |
| CONTROL_UBICACIONES | INFLEXIONES, UBICACION | 3 | 163,153 de 163,156 |
| CONTROL_MEDIDAS | COLINDA_CON | 1 | 550,630 de 550,631 |
| CG_CASO_OPERACION | CO_OBSERVACION | 1 | 200,957 de 200,958 |
| CONTROL_GRAVAMENES | OBSERVACIONES | 3 | 23,981 de 23,984 |
| IMX_USUARIO_EXPEDIENTE | CORREO | 1 | 446 de 447 |

Conteos de tablas migrables (IMP): IMXLIBROS01 442,995; IMXOPERACION 364,044; IMXHIPOTECAS 111,136; IMXAC 13,483; IMXRESOLUCIONES 7,705; IMXARRENDAMIENTO 328; IMXPLANESTATAL 27; IMXCERTIFICADOS 28; IMXCOMERCIO 83,419; IMXINDICE 81; CG_CASO 248,590; RPP_ANTECEDENTE 23,867.

---

## Later agreements and extra sources (read 2026-12-28)

| Abreviatura | Archivo | fileId |
|---|---|---|
| AGR | IFREO_seguimiento de acuerdos para ERPP.pptx (2026-09-22) | 10IoI6f10kgJtMv8GVBibLz4fmL3qBQbG |
| INC31 | INCIDENCIAS_SIR._v3.1.docx (2025-07-17) | 1Jvj2YVQjvkr4WY8OJEezNIQ6NxgBRxt6 |
| PRES | Migracion IFREO (presentacion, 2025-07-17) | 1ai2TbEyRYB-ewkpfELA7MtRrPh1afjgUL9faL1Lb0hA |
| EST | Estimacion de Trabajo IFREO (2025-04-15) | 1Dii61voydX-W3g1HsOIrcLz_09MKdMuR-8YCbosPg7k |

- **Estado del registro (AGR, "Resuelto")**: "Registros provenientes de SIR: todos nacen sin estado, ya que en SIR no es posible determinar su estado real (vigente, en proceso, cancelado o reingresado)." / "El administrador seria el encargado de hacer el cambio". Posterior al DOCX (REGISTRO ACTIVO, SECCION I) y es lo que implementa V240 (`vigencia = NULL`).
- **Pagos (AGR, "Resuelto")**: "para que un mismo tramite pueda tener multiples pagos asociados (relacion uno-a-muchos)", tanto en SIR como en ERPP.
- **Antecedentes sin oficina (AGR, "Resuelto")**: un administrador les asigna la oficina manualmente.
- **Oficina de SIR (EST)**: "en el caso de las Oficinas Centrales, actualmente opera el Sistema Informatico Registral (SIR), mientras que en el resto de registradurias, opera el [...] (ERPP)".
- **Unicidad (INC31, PRES)**: tomo+registro debe ser unico por seccion y tambien el folio SIR por seccion; es valido repetirlos entre secciones distintas. IMXLIBROS01 e IMXOPERACION se relacionan por TOMO y REGISTRO, IMXLIBROS01 es la tabla pivote y ambas "deberian mostrar la misma informacion".

---

## ACUERDO_IFREO.docx (Confluence, pagina 957612033, 2026-06-30)

La copia leida no tiene nombres, firmas ni fechas en "FIRMAS DE APROBACION": tratarla como acuerdo sin aprobacion confirmada.

| Regla | Contenido |
|---|---|
| 2.2.2 | Duplicados: se muestran al usuario; el correcto pasa a ACTIVO y el otro a BAJA, con bitacora (usuario, fecha y hora) |
| 2.3.3 | tipo_caso 1001-1009 se mapea a 1-9 con `ventanilla_unica = TRUE` |
| 2.5.2 | A incidencia: anio de 2 digitos, fecha menor a 01/01/1900, fecha no valida |
| 2.5.3 | A NULL: vacio, solo espacios, anio 0 |
| 2.5.6 | Fecha de registro = fecha de migracion |
| 2.6.1 | Notario 0, 00, 000, 0000 = foraneo, a incidencia |
| 2.6.2, 2.6.6 | Todos los volumenes y todos los pagos, a incidencia |
| 2.6.4, 2.6.5 | Acto o reserva fuera de catalogo, a incidencia |
| 2.7.6 | Registro historico sin formato `AAAA-n`, a incidencia |
| 3.1.1 | "Antecedente no localizado" es incidencia |
| 3.1.3 | No se puede iniciar un tramite si su antecedente tiene alguna incidencia |
| 3.1.4 | Si se permite iniciarlo, con notificacion visual (contradice 3.1.3) |
| 3.3 | Seccion I ACTIVO si nadie la cita como antecedente; las demas INACTIVO. El acuerdo de 2026-09-22 es posterior: nacen sin estado |

Contraste con los datos (IMXLIBROS01 + IMXOPERACION, 863,711 filas; las otras tablas de seccion no se midieron):

- 798,190 filas (92.4%) tendrian al menos una incidencia por volumen, pago, notario 0 o fecha. Con 2.7.6 serian todas: ningun registro tiene formato `AAAA-n`.
- Anio de 2 digitos: 144,701 filas de IMXLIBROS01 (31.8%) y 24 de IMXOPERACION.
- 2.2.3 dice que solo IMXOPERACION usa tomo UNICO, pero IMXLIBROS01 tiene 125,982 filas con UNICO. Casi coincide con los 125,171 gemelos de la seccion I: apunta a que son las copias manuales (inferencia, no confirmada).

---

## Previous behaviour (Flyway procedures V240/V241 and helpers)

Default rule for whatever the documents leave open (user decision, 2026-12-28).

| Topic | What the previous migration did |
|---|---|
| Duplicates | Loaded both rows. Section-table rows with tomo `UNICO` get `activo = FALSE`; IMXOPERACION rows get `activo = TRUE` |
| Incidents | Validation findings go to a migration table. V240 disables application incidents: "deshabilitado: no se crean incidencias en migracion" |
| Vigencia | V240 sets NULL; V241 lost it by a renumbering mistake |
| Future dates | Loaded as they are; only years before 1900 are rejected |
| Two-digit years | Date NULL plus a finding; the original row is kept in `service_record_raw` |
| EX/EZ | Prefix of `folio_recibo`: payment marked as exempt |
| Damaged encoding | Loaded as it is |
| Antecedent with several matches | Accepted when at least one exists; stored as text, never linked to a record |
| Documents with id_gabinete -1 | Skipped silently: no record matches |
| `ACTIVO` column | Never read (always 'N' in the register tables) |
| Certificates (section VIII) | Not migrated: there is no procedure for tipo_caso 8/1008 (131,078 rows) |
| Antecedent with an incident | Backend only returns a `hasReport` flag; no block found there (frontend not checked) |

### How the application reads the migrated data

| Where (ifreo-back) | Effect with SIR loaded |
|---|---|
| `HistorySearch`: inactive records are shown as `CANCELLED` | Inactive copies are not linked, otherwise each act would appear twice. The searched act is matched by text, so its own inactive copy does appear, as cancelled |
| The inscription date of a migrated SIR record (origin SIR with `service_record_raw`) is read from `finscripcion`; every other record uses `fecha_registro` | `fecha_registro` is the migration date (business rule). Before the fix every migrated act showed the day of the load, also in the certificate. 604,771 of 868,631 records have a date; the rest show none. When the application corrects or issues the inscription of a migrated record, it updates `finscripcion`. **Fixed** in ifreo-back (`d77c8605`, local branch). Still open: three front-end screens read `registrationDate` instead of the new `inscriptionDate`. The reports are not affected, they only count origin SIFREO. |
| `HistorySearch` requires an act of the catalog | Section I records without act are left out of the history: 31,934, of which 684 are in the middle of a chain. The rest of the chain is still shown |
| `HistorySearch.MAX_HISTORY_SIZE = 100`, counting every ancestor and descendant | 167 groups (49,066 records) reach the limit, so their history returns an error. Following only ancestors, the longest chain has 11 links |
| `BackGroundInfoRepository.findGravamensByAntecedentScope` and its paged version match by text when there is no link, and do not filter `activo` | 30,029 inactive section II copies were listed as extra liens, not cancelled, on 24,502 properties. Fixed in ifreo-back (local branch): the three lien queries skip inactive records |
| `interesado.registro_servicio_id` has no index | Each read of a record's parties scans the whole table (1.4 M rows). Fixed in ifreo-back V284 (local branch): 35 ms to 0.04 ms |

### Documents

`imx_documento` + `imx_pagina` + `imx_volumen` -> `service_record.tramite_documentos`, one row per page, matched by table name and `id_gabinete`. Same columns, order and rows as `mig_documentos` (V101).

| Case | Rows | What the load does |
|---|---|---|
| Pages renamed in the volume (`nom_archivo_org` and `nom_archivo_vol` differ in more than the extension) | 20,151 | Uses the name in the volume. The previous procedure kept the original name |
| `.xml` and `.pdf` pages whose volume name is `.tif` | 1.36 M | Keeps the original name, as before. **Not confirmed**: the application only turns `.jpg` into `.tif`, so if the file server has them as `.tif` they will not open. Check a few in the file server |
| Documents without pages | 19,221 | One row without file, as before |
| Documents of rows that are not migrated (certificates, commerce, index, cabinet -1) | 1.13 M | Not loaded |
| Records without any document | 641 records | Nothing to load |
| Two documents with the same name in one record | 86,100 records | Loaded, as before. The application groups by name and sorts by page, so their pages are shown mixed. The row id keeps the right order (folder, document, page) |

Defects of the previous procedures that the new scripts do not repeat:

| Previous defect | Now |
|---|---|
| Sections IV, VI and VII of IMXOPERACION looked up the act in section I | The act is looked up in the section of the row |
| Notary 0 was stored as local | Stored as foreign (tipo_notario 2) |
| An antecedent not found lost its tomo and registro | The text is kept |
| Children of a multi-operation were searched by `id_gabinete` alone, a number that repeats between tables in 283,131 cases | Searched by table and `id_gabinete` |
| Every operation of the same second was a child, including the multi-operation itself and requests with their own folio | Only rows with the same `fprelacion` and no folio of their own (72,555; 253 with a folio are left out) |
| A child could inherit the act of the previous one, and took the migration date as `fecha_prelacion` | Each child has its own act and date |
| `multiple_operaciones.registro_servicio_id` does not exist in the current schema, so section IX could not load | Linked by `registro_servicio.datos_multi_operacione_id`, like the application |
| Empty rows for parties, payment, subdivision and antecedent when SIR had no data | Not created |

Measured on the dump: 168,157 section rows have tomo `UNICO` and 167,268 have their twin in IMXOPERACION. The other 889 (660 in section I) have none, so the previous rule would leave them inactive with no active counterpart. They stay active (approved 2026-12-28).

---

## Open items the documents do not resolve
1. Fechas futuras.
2. Antecedente con multiples coincidencias de TOMO;REGISTRO, y placeholders (0, X, 00, UNICO;0): solo hay "incidencia si no existe".
3. Llave de identidad / unicidad de tomo-registro (solo "usuario decide ACTIVO/BAJA").
4. Significado de ACTIVO = 'N' en SIR (sin destino en el mapeo).
5. Folios EX/EZ como exento.
6. Reparacion de codificacion (Ã, Â, ÿ).
7. Mapeo columna a columna de documentos/paginas y tratamiento de id_gabinete = -1.
8. Seccion 8 (certificados) sin hoja de mapeo; seccion VI con hoja aparentemente copiada.
9. Asignacion de oficina, catalogo de origen, ERPP.
10. Columnas fuente sin destino (MUNICIPIO, UBICACION, CALLENUMERO, CPOSTAL, OBJETO, ACTOR3/4) salvo lo que DOC-INC asigna a `registro_servicio_ext`.
