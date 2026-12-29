# sir-migracion

Migración manual de SIR (Oracle, esquema `SIRDBA1`) a IFREO (PostgreSQL).

No forma parte de Flyway ni se ejecuta al iniciar la aplicación. Se ejecuta cuando hace falta, con un solo comando, en una base **local**.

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
| `only runs against a local database` | El script no trabaja con bases remotas, a propósito |
| `could duplicate them` | La base tiene registros de SIR que no cargaron estos scripts. Usa una base local nueva |
| `loaded records changed after the load` | Alguien modificó registros migrados. El script no los borra para no perder ese trabajo |
| `table ... is not in the dump` | El dump está incompleto o no es el correcto |
| `ORA-01017` (contraseña) | Se perdió el `local.env` original. Borra el Oracle local y repite: `docker rm -f sir-oracle; docker volume rm sir-oracle-data` |
| Falló el paso 3 o 4 | Corrige la causa y repite sin pasar por Oracle: `./migrar.sh --solo-cargar` |

## Usar otra base u otro puerto

Agrega a `local.env` lo que necesites cambiar:

```bash
PGDATABASE=ifreo_pruebas
PGPORT=5433
PGUSER=mi_usuario
PGPASSWORD=mi_contraseña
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

Los actos que SIR escribe distinto se agregan en `sir_migracion.equivalencia_acto` (`sql/00_esquemas.sql`).

## Pruebas

Usan bases temporales que se borran al terminar. Necesitan la base local `ifreo`, de la que solo copian la estructura y los catálogos.

```bash
sql/test/run.sh           # los scripts SQL
sql/test/migrar_test.sh   # migrar.sh
```

## Base compartida o producción

Este proyecto **no** está listo para ejecutarse ahí. Antes se necesita un plan aprobado y un respaldo. Además, después de que se empiecen a modificar registros migrados en la aplicación, ya no se pueden reemplazar con un dump nuevo: haría falta un script de actualización, que no existe.

## Más información

- [Reglas de negocio y decisiones](docs/contexto-negocio.md)
