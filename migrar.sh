#!/usr/bin/env bash
# Loads a SIR dump into a local IFREO database, from start to end.
#
# usage: ./migrar.sh                 put the .dmp file in dump/ first
#        ./migrar.sh --solo-cargar   skip Oracle and use the SIR data already in sir_raw (retry a failed load)
#
# SIR records loaded before are deleted and loaded again. Everything that changes IFREO
# runs in one transaction: if any step or check fails, IFREO stays as it was.
#
# env (optional, also in local.env): PGPORT, PGUSER, PGPASSWORD, PGDATABASE (default ifreo), OUT_DIR, DUMP_DIR
set -euo pipefail
cd "$(dirname "$0")"
die() { echo "ERROR: $*" >&2; exit 1; }

case "${1:-}" in
  '') from_dump=1 ;;
  --solo-cargar) from_dump= ;;
  *) sed -n '2,10p' "$0"; exit 1 ;;
esac

if [ ! -f local.env ]; then
  (umask 077; echo "ORACLE_PASSWORD=S$(openssl rand -hex 12)" > local.env)  # only for the local Oracle container
  echo "local.env created"
fi
set -a; . ./local.env; set +a
export PGHOST="${PGHOST:-localhost}" PGDATABASE="${PGDATABASE:-ifreo}" OUT_DIR="${OUT_DIR:-$PWD/out}"
unset PGHOSTADDR PGSERVICE PGOPTIONS

# ---------------------------------------------------------------- checks, before changing anything

case "$PGHOST" in
  localhost|127.0.0.1|::1|/*) ;;
  *) die "PGHOST is $PGHOST. This script only runs against a local database." ;;
esac

if [ -n "$from_dump" ]; then
  dumps=$(find -L "${DUMP_DIR:-dump}" -maxdepth 1 -type f -iname '*.dmp')
  [ -n "$dumps" ] || die "there is no .dmp file in ${DUMP_DIR:-dump}/"
  [ "$(echo "$dumps" | wc -l)" -eq 1 ] || die "leave only one .dmp file in ${DUMP_DIR:-dump}/:
$dumps"
  DUMP_FILE="$(cd "$(dirname "$dumps")" && pwd)/$(basename "$dumps")"
  export DUMP_FILE
  docker info >/dev/null 2>&1 || die "Docker is not running: open Docker Desktop and try again"
fi

if ! command -v psql >/dev/null; then
  for d in /opt/homebrew/opt/postgresql@*/bin /usr/local/opt/postgresql@*/bin; do [ -x "$d/psql" ] && PATH="$d:$PATH"; done
fi
command -v psql >/dev/null || die "psql is not installed (brew install postgresql@15)"
query() { psql -X -At -v ON_ERROR_STOP=1 -c "$1"; }

query "SELECT 1" >/dev/null || die "cannot connect to database $PGDATABASE on $PGHOST"
[ "$(query "SELECT to_regclass('service_record.registro_servicio') IS NOT NULL")" = t ] ||
  die "$PGDATABASE has no IFREO tables: start ifreo-back once against it, so that Flyway creates them"
[ "$(query "SELECT rolsuper FROM pg_roles WHERE rolname = current_user")" = t ] ||
  die "the database user must be a superuser (needed to delete the previous load)"
[ "$(query "SELECT count(*) FROM pg_stat_activity WHERE datname = current_database() AND application_name LIKE 'PostgreSQL JDBC%'")" = 0 ] ||
  die "an application is connected to $PGDATABASE: stop ifreo-back first"
[ -n "$from_dump" ] || [ "$(query "SELECT to_regclass('sir_raw.imxoperacion') IS NOT NULL")" = t ] ||
  die "there is no SIR data in sir_raw: run ./migrar.sh without --solo-cargar"

loaded=0
[ "$(query "SELECT to_regclass('sir_migracion.migracion') IS NOT NULL")" = f ] || loaded=$(query "SELECT count(*) FROM sir_migracion.migracion")
migrated=$(query "SELECT count(*) FROM service_record.registro_servicio r JOIN catalogs.origen o ON o.id = r.origen_id
                  WHERE o.sistema = 'SIR' AND r.service_record_raw IS NOT NULL")
[ "$migrated" = "$loaded" ] ||
  die "$PGDATABASE has $migrated migrated SIR records, but these scripts loaded $loaded. Loading now could duplicate them."

if [ -n "$from_dump" ]; then echo "Dump:      $DUMP_FILE ($(du -hL "$DUMP_FILE" | cut -f1 | tr -d ' '))"
else echo "Dump:      not used, SIR data already in sir_raw"; fi
echo "Database:  $PGDATABASE on $PGHOST"
[ "$loaded" = 0 ] || echo "The $loaded SIR records loaded before will be deleted and loaded again."
read -r -p "Type the database name to continue: " answer || true
[ "${answer:-}" = "$PGDATABASE" ] || die "cancelled, nothing changed"

# ---------------------------------------------------------------- run

mkdir -p "$OUT_DIR"
log="$OUT_DIR/migrar.log"
exec > >(tee "$log") 2>&1
trap 'status=$?; [ $status = 0 ] || echo "FAILED. IFREO keeps the SIR records it had before. Log: $log"' EXIT
step() { echo; echo "== $(date +%H:%M:%S) $*"; }

if [ -n "$from_dump" ]; then
  step "1/4 Dump to local Oracle"
  oracle/oracle.sh stop >/dev/null 2>&1 || true  # the dump is mounted when the container is created
  oracle/oracle.sh start
  oracle/oracle.sh import
  step "2/4 Oracle to sir_raw"
  oracle/oracle.sh export
  oracle/oracle.sh load
  # A table missing in the dump would keep its old rows in Oracle, and a cut CSV loads without errors.
  for t in $(grep -vE '^[[:space:]]*(#|$)' oracle/tables.txt); do
    expected=$(sed -nE "s/^.*\"SIRDBA1\"\\.\"$t\"[: ].* ([0-9]+) rows.*$/\\1/p" "$OUT_DIR/impdp-data_only.log" | awk '{ n += $1 } END { if (NR) print n }')
    [ -n "$expected" ] || die "table $t is not in the dump"
    got=$(query "SELECT count(*) FROM sir_raw.$t")
    [ "$got" = "$expected" ] || die "table $t: the dump has $expected rows, sir_raw has $got"
  done
  echo "every table has the same rows as the dump"
fi

step "3/4 Validation"
for f in 00_esquemas 10_validacion; do psql -X -q -1 -v ON_ERROR_STOP=1 -f "sql/$f.sql"; done

step "4/4 Load into $PGDATABASE and comparison with SIR"
# 80 and 85 use the same temporary table name.
psql -X -1 -v ON_ERROR_STOP=1 -f sql/91_revertir_documentos.sql -f sql/90_revertir_carga.sql \
  -f sql/20_carga.sql -f sql/30_antecedentes.sql -f sql/40_documentos.sql \
  -f sql/80_conciliacion.sql -c "DROP TABLE diferencia" -f sql/85_conciliacion_documentos.sql

step "Done: $(query "SELECT count(*) FROM sir_migracion.migracion") SIR records in $PGDATABASE, same as in SIR"
psql -X -P pager=off -c "SELECT severidad, codigo, count(*) AS registros FROM sir_migracion.incidencias WHERE NOT solventado GROUP BY 1, 2 ORDER BY 1, 3 DESC"
echo "Findings to review are in sir_migracion.incidencias. Log: $log"
[ -z "$from_dump" ] || echo "The local Oracle is still running; to stop it: docker rm -f ${ORACLE_CONTAINER:-sir-oracle}"
