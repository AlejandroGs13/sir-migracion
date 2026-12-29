# sir-migracion

Manual migration of SIR (Oracle, schema `SIRDBA1`) into IFREO (PostgreSQL).

It is **not** part of Flyway and **never** runs on application startup. It is run on demand, in phases, by someone with database access.

## Status

Work in progress. See `odd/tasks/sir-migracion.md` for specs, tasks and log.

## Pipeline

1. **Oracle dump → local Oracle.** The source is a Data Pump export (`expdp`, Oracle 11.2, schema `SIRDBA1`). It can only be read with `impdp`, so it is imported into a local Oracle Free container.
2. **Local Oracle → Postgres staging.** The SIR tables are exported to CSV and loaded into schema `sir_raw` with `\copy`.
3. **Staging → IFREO.** Phased SQL scripts (`sql/`) validate, load by batches, link antecedents, reconcile and, if needed, roll back.

## Usage

```bash
cp -n /dev/null local.env   # then set ORACLE_PASSWORD and DUMP_FILE (git-ignored)
set -a; . ./local.env; set +a
export PGHOST=localhost PGDATABASE=sir_local   # createdb sir_local first
oracle/oracle.sh start && oracle/oracle.sh import && oracle/oracle.sh export && oracle/oracle.sh load
oracle/oracle.sh import all   # optional: every other dump table, only to browse in Oracle
psql -X -f sql/fase0_perfilado.sql            # data-quality profile, read-only
oracle/oracle.sh stop
```

Phases, in the IFREO database (local only for now). Each one can be run again safely:

```bash
export PGDATABASE=ifreo
oracle/oracle.sh load                                          # sir_raw in the IFREO database
psql -X -1 -v ON_ERROR_STOP=1 -f sql/00_esquemas.sql           # control tables
psql -X -1 -v ON_ERROR_STOP=1 -f sql/10_validacion.sql         # sir_raw -> sir_staging + findings, ~75 s
psql -X -1 -v ON_ERROR_STOP=1 -f sql/20_carga.sql              # sir_staging -> service_record, ~3 min (-v tabla=imxac: one table)
psql -X -1 -v ON_ERROR_STOP=1 -f sql/30_antecedentes.sql       # links antecedents, after loading every table
psql -X -1 -v ON_ERROR_STOP=1 -f sql/40_documentos.sql         # scanned documents, 19 M rows, ~6 min
psql -X -1 -v ON_ERROR_STOP=1 -f sql/80_conciliacion.sql       # SIR against IFREO, 24 checks; changes nothing, fails if anything differs
psql -X -1 -v ON_ERROR_STOP=1 -f sql/85_conciliacion_documentos.sql  # documents of SIR against IFREO
psql -X -1 -v ON_ERROR_STOP=1 -f sql/91_revertir_documentos.sql  # undo the documents; always before 90
psql -X -1 -v ON_ERROR_STOP=1 -f sql/90_revertir_carga.sql     # undo the load, ~90 s (-v lote=N: one batch); needs a superuser
sql/test/run.sh                                                # all tests, in a scratch database
```

The load skips rows that are already loaded and never updates them: to load corrected data, revert and load again. The rollback deletes nothing if the application changed a loaded record in any way (each one has a fingerprint, `sir_migracion.migracion.huella`) or if any other row refers to it. Stop the application before reverting; reads go on, writes wait. Any later phase that changes loaded records must refresh their fingerprint.

The scripts refuse to run without `-1`.

Documents are names and paths only: the files stay in the SIR file server. While they load, the application can read documents but not write them.

After linking antecedents, a single batch can no longer be reverted if other batches point to it: revert everything.

Acts that SIR writes differently go in `sir_migracion.equivalencia_acto` (`sql/00_esquemas.sql`), then run the validation again.

Findings are in `sir_migracion.incidencias`: `error` is a value that is provably wrong, `observacion` is one to review.

## Rules

- Never run against a shared database without an approved runbook and a backup.
- Every phase is idempotent: running it again must not duplicate data.
