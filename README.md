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

Control schema, in the IFREO database (local only for now). It can be run again safely:

```bash
export PGDATABASE=ifreo
psql -X -1 -v ON_ERROR_STOP=1 -f sql/00_esquemas.sql
psql -X -v ON_ERROR_STOP=1 -f sql/test/00_esquemas_test.sql   # self-check, rolls back
```

## Rules

- Never run against a shared database without an approved runbook and a backup.
- Every phase is idempotent: running it again must not duplicate data.
