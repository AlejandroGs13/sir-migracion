# sir-migracion

Migración manual de SIR (Oracle, esquema `SIRDBA1`) a IFREO (PostgreSQL).

No forma parte de Flyway ni se ejecuta al iniciar la aplicación. Se ejecuta cuando hace falta, con un solo comando, desde tu computadora. El resultado se guarda en una base **local** o en la base de un **servidor de desarrollo**.

> **No subas dumps, CSV ni logs a este repositorio.** Contienen datos personales. `dump/`, `out/` y `local.env` ya están en `.gitignore`.

## Requisitos

Se instalan una sola vez. Probado en macOS.

| Requisito | Cómo obtenerlo |
|---|---|
| Docker Desktop | Debe estar abierto durante la migración |
| PostgreSQL 15 con `psql` | `brew install postgresql@15` y `brew services start postgresql@15` |
| Espacio en disco | Unos 50 GB libres |
| Base local de IFREO | Ver abajo |
| Usuario de PostgreSQL | Superusuario (el que crea Homebrew ya lo es) |

**Base local de IFREO.** Si todavía no la tienes:

1. Créala vacía: `createdb ifreo`
2. Inicia `ifreo-back` una vez con esa base. Flyway crea las tablas y los catálogos.
3. Detén la aplicación.

## Cargar un dump

1. Descarga el dump y colócalo en la carpeta `dump/`. Deja solo un archivo `.dmp`.
2. Abre Docker Desktop y detén `ifreo-back`.
3. Ejecuta:

   ```bash
   ./migrar.sh
   ```

4. Revisa el dump y la base que muestra, y escribe el nombre de la base para confirmar.

Al terminar muestra `Done` con el total de registros y un resumen de los datos por revisar. Con un dump de 3.4 GB tarda unos 25 minutos: 11 en Oracle y 14 en PostgreSQL. La primera vez también descarga la imagen de Oracle y crea `local.env` con la contraseña del Oracle local.

### Qué hace

| Paso | Qué ocurre |
|---|---|
| 1/4 | Importa el dump en un Oracle local, dentro de Docker |
| 2/4 | Copia las tablas a PostgreSQL (`sir_raw`) y comprueba que tengan las mismas filas que el dump |
| 3/4 | Convierte y valida los datos (`sir_staging`) y anota los problemas |
| 4/4 | Reemplaza la carga anterior, enlaza antecedentes, carga documentos y compara todo contra SIR |

### Qué debes saber

- **Los registros de SIR cargados antes se borran y se vuelven a cargar.** Los creados en la aplicación se conservan.
- **Si algo falla, IFREO queda como estaba.** El paso 4 se guarda completo o no se guarda.
- De los documentos solo se cargan nombres y rutas. Los archivos siguen en el servidor de SIR.
- El dump debe ser un solo archivo de `expdp` con el esquema `SIRDBA1`.

### Datos por revisar

Los problemas encontrados quedan en `sir_migracion.incidencias`: `error` es un valor incorrecto y `observacion` es uno que conviene revisar. No impiden la carga.

```bash
psql -d ifreo -c "SELECT * FROM sir_migracion.incidencias WHERE NOT solventado LIMIT 50"
```

## Si algo sale mal

El detalle está en `out/migrar.log`. Puede contener datos personales: no lo compartas.

| Mensaje o síntoma | Qué hacer |
|---|---|
| `there is no .dmp file` / `leave only one .dmp file` | Deja exactamente un `.dmp` en `dump/` |
| `Docker is not running` | Abre Docker Desktop y espera a que inicie |
| `has no IFREO tables` | Inicia `ifreo-back` una vez con esa base |
| `an application is connected` | Detén `ifreo-back` |
| `It must be local` | `PGHOST` es para tu base local. Para un servidor usa `--servidor` |
| `could duplicate them` | La base tiene registros de SIR que no cargaron estos scripts. Usa una base local nueva; en el servidor, revisa con el equipo quién los cargó |
| `cannot replace the previous load` | El servidor ya tiene una carga de SIR, y reemplazarla requiere un superusuario |
| `ids are already in use` | Se crearon demasiados registros desde que se prepararon los datos. Repite con `--servidor --solo-cargar` |
| `was prepared for` / `the catalogs of ... changed` | Lo preparado es para otro servidor, o sus catálogos cambiaron. Repite con `--servidor --solo-cargar` |
| `the server does not answer` | Se cortó la conexión. Cuando vuelva, ejecuta `./migrar.sh --solo-enviar` |
| `another load is still open` | Otra persona está cargando, o el servidor aún no cierra un envío cortado. Espera 2 minutos y ejecuta `./migrar.sh --solo-enviar` |
| `cannot create schemas` | Pide el permiso `CREATE` sobre la base del servidor |
| `this computer needs that version` | Instala en tu computadora la versión de PostgreSQL del servidor, o una posterior |
| `loaded records changed after the load` | Alguien modificó registros migrados. El script no los borra para no perder ese trabajo |
| `table ... is not in the dump` | El dump está incompleto o no es el correcto |
| `ORA-01017` (contraseña) | Se perdió el `local.env` original. Borra el Oracle local y repite: `docker rm -f sir-oracle; docker volume rm sir-oracle-data` |
| Falló el paso 3 o 4 | Corrige la causa y repite sin pasar por Oracle: `./migrar.sh --solo-cargar` |

## Cargar en el servidor de desarrollo

Todo el trabajo pesado se hace en tu computadora: Oracle, la validación, la carga y la comparación contra SIR. Al servidor solo se envían las filas finales.

### Antes de empezar

- Avisa al equipo y pide un **respaldo** de la base del servidor.
- Despliega primero la versión de `ifreo-back` que incluye las migraciones V283 y V284.
- Conéctate a la red o VPN desde la que se llega a la base.
- Tu PostgreSQL local debe tener la misma versión que el servidor, o una posterior.
- Agrega a `local.env` los datos de la base. Son los de **PostgreSQL**, no los de Tomcat:

  ```bash
  SERVER_PGHOST=servidor
  SERVER_PGPORT=5432
  SERVER_PGDATABASE=base
  SERVER_PGUSER=usuario
  ```

  La contraseña se pide al ejecutar. Si prefieres guardarla, agrega `SERVER_PGPASSWORD='...'` entre comillas simples.
- Ese usuario debe poder leer todas las tablas, escribir en las de `service_record` y crear esquemas en la base. El dueño de la base ya puede.

### Ejecutar

```bash
./migrar.sh --servidor
```

Si ya cargaste ese dump en tu base local, los datos de SIR siguen ahí y puedes omitir Oracle:

```bash
./migrar.sh --servidor --solo-cargar
```

Antes de cambiar algo muestra la base de destino y pide escribir `servidor:puerto/base` para confirmar.

### Qué hace

| Etapa | Dónde trabaja |
|---|---|
| Copia la estructura y los catálogos del servidor a una base temporal (`sir_preparacion`) | Lectura breve en el servidor |
| Valida, carga y compara contra SIR en esa base temporal | Tu computadora |
| Envía las filas finales, comprueba que llegaron completas y las guarda | Servidor |

### Qué debes saber

- **La aplicación puede seguir encendida en la primera carga.** No se bloquean tablas, y los registros de SIR aparecen todos juntos al final.
- **Si algo falla o se corta la conexión, el servidor queda como estaba.** Lo preparado se conserva en tu computadora; para enviarlo otra vez: `./migrar.sh --solo-enviar`. Ese comando comprueba primero si ya se había guardado, así que no duplica nada.
- **Reemplazar una carga anterior exige más.** El usuario del servidor debe ser superusuario. Además, mientras se borra la carga anterior y se envía la nueva, la aplicación no puede guardar cambios en los registros ni, en algunos casos, consultar documentos. Hazlo fuera del horario de trabajo.
- **Tiempo y espacio.** En un ensayo con el volumen real (868,631 registros y 19 millones de filas de documentos) la preparación local tardó 17 minutos, sin contar Oracle, y el envío 6. Ese ensayo fue contra una base en la misma computadora: por red depende de la conexión, porque se envían unos 4 GB (cerca de 30 minutos a 20 Mbps). En el servidor ocupa unos 6 GB, y necesita espacio adicional mientras guarda.
- No lo uses en producción sin un plan aprobado. Cuando se empiecen a modificar registros migrados en la aplicación, ya no se podrán reemplazar con un dump nuevo: haría falta un script de actualización, que no existe.

## Usar otra base u otro puerto

Agrega a `local.env` lo que necesites cambiar:

```bash
PGDATABASE=ifreo_pruebas
PGPORT=5433
PGUSER=mi_usuario
PGPASSWORD='mi_contraseña'
```

## Consultar el Oracle local

Al terminar, Oracle queda encendido para consultar los datos originales (por ejemplo, con DBeaver): `localhost:1521`, servicio `FREEPDB1`, usuario `system`, contraseña en `local.env`.

```bash
set -a; . ./local.env; set +a
oracle/oracle.sh import all   # opcional: importa también las demás tablas del dump
oracle/oracle.sh stop         # apaga Oracle; los datos se conservan
```

Para liberar el espacio: `docker volume rm sir-oracle-data`.

## Paso a paso

`migrar.sh` ejecuta estos scripts de `sql/`. Úsalos por separado solo para investigar un problema, siempre con `-1`:

```bash
psql -X -1 -v ON_ERROR_STOP=1 -d ifreo -f sql/10_validacion.sql
```

| Script | Qué hace |
|---|---|
| `fase0_perfilado.sql` | Perfil de calidad de los datos de SIR. Solo lectura, no lo usa `migrar.sh` |
| `00_esquemas.sql` | Crea las tablas de control (`sir_migracion`) |
| `10_validacion.sql` | Convierte y valida: `sir_raw` → `sir_staging` |
| `20_carga.sql` | Carga los registros en IFREO. Omite los ya cargados, nunca los actualiza |
| `30_antecedentes.sql` | Enlaza cada antecedente con su registro |
| `40_documentos.sql` | Carga los documentos digitalizados |
| `80_conciliacion.sql` | Compara los registros contra SIR. Falla si hay diferencias |
| `85_conciliacion_documentos.sql` | Compara los documentos contra SIR. Falla si hay diferencias |
| `91_revertir_documentos.sql` | Deshace la carga de documentos. Va antes que `90` |
| `90_revertir_carga.sql` | Deshace la carga de registros |
| `70_envio_reserva.sql`, `75_envio_verificacion.sql` | Reservan los identificadores en el servidor y comprueban lo recibido. Solo funcionan dentro de `migrar.sh --servidor` |

Los actos que SIR escribe distinto se agregan en `sir_migracion.equivalencia_acto` (`sql/00_esquemas.sql`).

## Pruebas

Usan bases temporales que se borran al terminar. Necesitan la base local `ifreo`, de la que solo copian la estructura y los catálogos.

```bash
sql/test/run.sh            # los scripts SQL
sql/test/migrar_test.sh    # migrar.sh en una base local
sql/test/servidor_test.sh  # migrar.sh --servidor, con una base local que hace de servidor
```

## Más información

- [Reglas de negocio y decisiones](docs/contexto-negocio.md)
