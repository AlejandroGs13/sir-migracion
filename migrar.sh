#!/usr/bin/env bash
# Loads a SIR dump into an IFREO database, from start to end.
#
# usage: ./migrar.sh                 put the .dmp file in dump/ first
#        ./migrar.sh --solo-cargar   skip Oracle and use the SIR data already in sir_raw (retry a failed load)
#        ./migrar.sh --servidor [--solo-cargar]
#                                    same, but the result goes to the database of a server. The work is done in this
#                                    computer, in a temporary copy, and the server only receives the final rows
#        ./migrar.sh --solo-enviar   send again what --servidor already prepared (the connection failed)
#
# SIR records loaded before are deleted and loaded again. Everything that changes IFREO
# runs in one transaction: if any step or check fails, IFREO stays as it was.
#
# env (optional, also in local.env): PGPORT, PGUSER, PGPASSWORD, PGDATABASE (default ifreo), OUT_DIR, DUMP_DIR
#      with --servidor: SERVER_PGHOST, SERVER_PGPORT, SERVER_PGDATABASE, SERVER_PGUSER, SERVER_PGPASSWORD (asked if missing)
set -euo pipefail
cd "$(dirname "$0")"
die() { echo "ERROR: $*" >&2; exit 1; }

from_dump=1 to_server='' prepare=1
for option in "$@"; do
  case "$option" in
    --solo-cargar) from_dump= ;;
    --servidor) to_server=1 ;;
    --solo-enviar) from_dump= to_server=1 prepare= ;;
    *) sed -n '2,15p' "$0"; exit 1 ;;
  esac
done

LOCAL_ENV="${LOCAL_ENV:-$PWD/local.env}"  # the tests use another one
if [ ! -f "$LOCAL_ENV" ]; then
  (umask 077; echo "ORACLE_PASSWORD=S$(openssl rand -hex 12)" > "$LOCAL_ENV")  # only for the local Oracle container
  echo "local.env created"
fi
set -a; . "$LOCAL_ENV"; set +a
export PGHOST="${PGHOST:-localhost}" PGDATABASE="${PGDATABASE:-ifreo}" OUT_DIR="${OUT_DIR:-$PWD/out}"
export PGCONNECT_TIMEOUT=15 PGCLIENTENCODING=UTF8
unset PGHOSTADDR PGSERVICE PGOPTIONS

# ---------------------------------------------------------------- checks, before changing anything

case "$PGHOST" in
  localhost|127.0.0.1|::1|/*) ;;
  *) die "PGHOST is $PGHOST. It must be local; to load into a server use --servidor." ;;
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

on_server() {  # runs a PostgreSQL client against the server
  PGHOST="$SERVER_PGHOST" PGPORT="${SERVER_PGPORT:-5432}" PGDATABASE="$SERVER_PGDATABASE" PGUSER="$SERVER_PGUSER" PGPASSWORD="${SERVER_PGPASSWORD:-}" "$@"
}
on_target() { if [ -n "$to_server" ]; then on_server "$@"; else "$@"; fi; }  # the database that gets the records
local_query() { psql -X -At -v ON_ERROR_STOP=1 -c "$1" "${2:-$PGDATABASE}"; }
query() { on_target psql -X -At -v ON_ERROR_STOP=1 -c "$1"; }
database_exists() { [ "$(local_query "SELECT count(*) FROM pg_database WHERE datname = '$1'" postgres)" = 1 ]; }
# Sorted, because editing a row and undoing it changes its place in the dump.
catalogs_hash() { on_server pg_dump -a -x -O -n catalogs | grep -vE '^\\(un)?restrict ' | LC_ALL=C sort | openssl md5 | sed 's/.* //'; }
was_saved() {  # prints t when the server already has the prepared data; fails when the server does not answer
  local last
  last=$(local_query "SELECT format('(%s, %L::timestamptz)', id, inicio) FROM sir_migracion.lote ORDER BY id DESC LIMIT 1" "$prep")
  [ "$(query "SELECT to_regclass('sir_migracion.lote') IS NOT NULL")" = t ] || { query "SELECT false"; return; }
  query "SELECT count(*) = 1 FROM sir_migracion.lote WHERE (id, inicio) = $last"
}

prep='' mark="temporary, created by sir-migracion/migrar.sh"
target="$PGDATABASE" place="$PGDATABASE on $PGHOST"
if [ -n "$to_server" ]; then
  [ -n "${SERVER_PGHOST:-}" ] && [ -n "${SERVER_PGDATABASE:-}" ] && [ -n "${SERVER_PGUSER:-}" ] ||
    die "set SERVER_PGHOST, SERVER_PGDATABASE and SERVER_PGUSER in local.env"
  target="$SERVER_PGHOST:${SERVER_PGPORT:-5432}/$SERVER_PGDATABASE" place="$target (server), user $SERVER_PGUSER"
  prep="${PREP_DATABASE:-sir_preparacion}"
  [ "$(local_query "SELECT rolsuper FROM pg_roles WHERE rolname = current_user" postgres)" = t ] || die "the local database user must be a superuser"
  ! database_exists "$prep" || [ "$(local_query "SELECT shobj_description(oid, 'pg_database') FROM pg_database WHERE datname = '$prep'" postgres)" = "$mark" ] ||
    die "the local database $prep was not created by this script and would be deleted: set another name in PREP_DATABASE"
  if [ -z "${SERVER_PGPASSWORD:-}" ] && [ -t 0 ]; then
    read -r -s -p "Password of $SERVER_PGUSER on $SERVER_PGHOST (empty to use ~/.pgpass): " SERVER_PGPASSWORD; echo
  fi
fi

query "SELECT 1" >/dev/null || die "cannot connect to database $place"
[ "$(query "SELECT to_regclass('service_record.registro_servicio') IS NOT NULL")" = t ] ||
  die "$target has no IFREO tables: start ifreo-back once against it, so that Flyway creates them"
[ -n "$from_dump" ] || [ -z "$prepare" ] || [ "$(local_query "SELECT to_regclass('sir_raw.imxoperacion') IS NOT NULL")" = t ] ||
  die "there is no SIR data in sir_raw of the local database $PGDATABASE: run it without --solo-cargar"
if [ -z "$to_server" ]; then
  [ "$(query "SELECT count(*) FROM pg_stat_activity WHERE datname = current_database() AND application_name LIKE 'PostgreSQL JDBC%'")" = 0 ] ||
    die "an application is connected to $PGDATABASE: stop ifreo-back first"
else
  [ "$(query "SHOW server_encoding")" = UTF8 ] || die "the encoding of $target is not UTF8"
  version="SELECT current_setting('server_version_num')::int / 10000"
  theirs=$(query "$version")
  [ "$theirs" -le "$(local_query "$version" postgres)" ] && [ "$theirs" -le "$(pg_dump --version | sed -E 's/^[^0-9]*([0-9]+).*/\1/')" ] ||
    die "the server has PostgreSQL $theirs: this computer needs that version or a later one"
  [ "$(query "SELECT to_regnamespace('sir_migracion') IS NOT NULL OR has_database_privilege(current_database(), 'CREATE')")" = t ] ||
    die "user $SERVER_PGUSER cannot create schemas in $target: ask for the CREATE permission on the database"
fi

if [ -z "$prepare" ]; then
  database_exists "$prep" && [ "$(local_query "SELECT to_regclass('public.envio_destino') IS NOT NULL" "$prep")" = t ] ||
    die "there is nothing prepared to send: run ./migrar.sh --servidor"
  prepared=$(local_query "SELECT destino FROM public.envio_destino" "$prep")
  [ "$prepared" = "$target" ] || die "the data was prepared for $prepared, not for $target"
  if [ "$(was_saved)" = t ]; then
    echo "The prepared data had already been saved in $target: there is nothing to send."
    dropdb "$prep"
    exit 0
  fi
  [ "$(local_query "SELECT catalogos FROM public.envio_destino" "$prep")" = "$(catalogs_hash)" ] ||
    die "the catalogs of $target changed after the data was prepared: prepare it again with --servidor --solo-cargar"
fi

loaded=0
[ "$(query "SELECT to_regclass('sir_migracion.migracion') IS NOT NULL")" = f ] || loaded=$(query "SELECT count(*) FROM sir_migracion.migracion")
migrated=$(query "SELECT count(*) FROM service_record.registro_servicio r JOIN catalogs.origen o ON o.id = r.origen_id
                  WHERE o.sistema = 'SIR' AND r.service_record_raw IS NOT NULL")
[ "$migrated" = "$loaded" ] ||
  die "$target has $migrated migrated SIR records, but these scripts loaded $loaded. Loading now could duplicate them."
# 90_revertir_carga.sql turns foreign key triggers off while it deletes.
[ "$loaded" = 0 ] || query "BEGIN; SET LOCAL session_replication_role = replica; ROLLBACK" >/dev/null 2>&1 ||
  die "this user cannot replace the previous load of $target: it must be a superuser"
if [ -n "$from_dump" ]; then echo "Dump:      $DUMP_FILE ($(du -hL "$DUMP_FILE" | cut -f1 | tr -d ' '))"
elif [ -n "$prepare" ]; then echo "Dump:      not used, SIR data already in sir_raw of the local database $PGDATABASE"
else echo "Dump:      not used, data already prepared in the local database $prep"; fi
echo "Database:  $place"
[ "$loaded" = 0 ] || echo "The $loaded SIR records loaded before will be deleted and loaded again."
read -r -p "Type $target to continue: " answer || true
[ "${answer:-}" = "$target" ] || die "cancelled, nothing changed"

# ---------------------------------------------------------------- run

mkdir -p "$OUT_DIR"
log="$OUT_DIR/migrar.log" sending=
exec > >(tee "$log") 2>&1
on_exit() {
  local status=$? saved=f
  [ $status != 0 ] || return 0
  if [ -n "$sending" ] && ! saved=$(was_saved); then
    echo "FAILED, and the server does not answer. It has all the new data or none of it: when it is back, run ./migrar.sh --solo-enviar, which checks it first. Log: $log"
  elif [ "$saved" = t ]; then
    echo "The SIR records WERE SAVED in $target, but a later step failed. Run ./migrar.sh --solo-enviar to finish. Log: $log"
  else
    echo "FAILED. IFREO keeps the SIR records it had before.${sending:+ The prepared data is still in the local database $prep: fix the cause and run ./migrar.sh --solo-enviar.} Log: $log"
  fi
}
trap on_exit EXIT
step() { echo; echo "== $(date +%H:%M:%S) $*"; }

if [ -n "$from_dump" ]; then
  database_exists "$PGDATABASE" || createdb "$PGDATABASE"  # with --servidor it only keeps sir_raw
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
    got=$(local_query "SELECT count(*) FROM sir_raw.$t")
    [ "$got" = "$expected" ] || die "table $t: the dump has $expected rows, sir_raw has $got"
  done
  echo "every table has the same rows as the dump"
fi

if [ -n "$to_server" ] && [ -n "$prepare" ]; then
  step "Local copy of the structure and catalogs of $target"
  restore() { psql -X -q -v ON_ERROR_STOP=1 "$prep" >/dev/null; }
  dropdb --if-exists "$prep"
  createdb -T template0 -E UTF8 "$prep"
  local_query "COMMENT ON DATABASE \"$prep\" IS '$mark'" postgres >/dev/null
  catalogs=$(catalogs_hash)
  on_server pg_dump -s -x -O -N 'sir_*' | restore
  on_server pg_dump -a -x -O --disable-triggers -n catalogs | restore
  pg_dump -x -O -n sir_raw "$PGDATABASE" | restore
  psql -X -q -1 -v ON_ERROR_STOP=1 -f sql/00_esquemas.sql "$prep"
  # The ids given here are the final ones: they start a million after the last one of the server.
  query "SELECT format('SELECT setval(%L, %s);', format('%I.%I', schemaname, sequencename), coalesce(last_value, 0) + 1000000)
         FROM pg_sequences WHERE schemaname IN ('service_record', 'sir_migracion')" | restore
  local_query "ANALYZE" "$prep"
fi
[ -z "$to_server" ] || export PGDATABASE="$prep"  # from here on, the local work is done in the copy

if [ -n "$prepare" ]; then
  step "3/4 Validation"
  for f in 00_esquemas 10_validacion; do psql -X -q -1 -v ON_ERROR_STOP=1 -f "sql/$f.sql"; done

  step "4/4 Load into $PGDATABASE and comparison with SIR"
  revert=
  [ -n "$to_server" ] || [ "$loaded" = 0 ] || revert="-f sql/91_revertir_documentos.sql -f sql/90_revertir_carga.sql"
  # 80 and 85 use the same temporary table name.
  # shellcheck disable=SC2086
  psql -X -1 -v ON_ERROR_STOP=1 $revert \
    -f sql/20_carga.sql -f sql/30_antecedentes.sql -f sql/40_documentos.sql \
    -f sql/80_conciliacion.sql -c "DROP TABLE diferencia" -f sql/85_conciliacion_documentos.sql
fi

# ---------------------------------------------------------------- send to the server

# In the order of the foreign keys. The local copy has no other rows in these tables.
with_id="sir_migracion.lote service_record.solicitante service_record.propiedad service_record.subdivision
  service_record.datos_arrendamiento service_record.datos_sentencia service_record.datos_anotacion_marginal service_record.multiple_operaciones
  service_record.registro_servicio service_record.pago service_record.interesado service_record.antecedentes service_record.datos_operacion
  service_record.tramite_documentos"

copy_table() {  # $1 = local table, $2 = table in the server; writes a COPY command with its rows
  local columns
  columns=$(local_query "SELECT string_agg(quote_ident(attname), ', ' ORDER BY attnum) FROM pg_attribute WHERE attrelid = '$1'::regclass AND attnum > 0 AND NOT attisdropped")
  echo "SELECT to_char(clock_timestamp(), 'HH24:MI:SS') || ' $1';"
  echo "COPY $2 ($columns) FROM STDIN;"
  psql -X -q -v ON_ERROR_STOP=1 -c "SET datestyle = 'ISO, YMD'" -c "COPY $1 ($columns) TO STDOUT"
  echo '\.'
}

# Writes everything the server has to run. COMMIT is the last line: if this stops halfway, for
# any reason, the server never gets it and undoes the whole transaction.
send() {
  local t
  echo "BEGIN; SET LOCAL datestyle = 'ISO, YMD'; SET client_min_messages = warning;"
  # Without this, a connection cut in silence can keep the transaction and its locks open for hours in the server.
  echo "SET tcp_keepalives_idle = 60; SET tcp_keepalives_interval = 10; SET tcp_keepalives_count = 6;"
  cat <<'SQL'
DO $$ BEGIN
    IF NOT pg_try_advisory_xact_lock(hashtext('sir_migracion.carga')) THEN
        RAISE EXCEPTION 'another load is still open in the server; if the connection was cut, the server closes it in about 2 minutes';
    END IF;
END $$;
SQL
  echo '\i sql/00_esquemas.sql'
  [ "$loaded" = 0 ] || printf '%s\n' '\i sql/91_revertir_documentos.sql' '\i sql/90_revertir_carga.sql'
  echo "DELETE FROM sir_migracion.incidencias WHERE NOT solventado;"
  echo "CREATE TEMP TABLE rango (tabla text, secuencia text, primero bigint, ultimo bigint, filas bigint) ON COMMIT DROP;"
  for t in $with_id; do
    # Some sequences are not owned by their column, so the name comes from the default value.
    local_query "SELECT format('INSERT INTO rango VALUES (%L, %L, %s, %s, %s);', '$t',
                   coalesce(pg_get_serial_sequence('$t', 'id'),
                     (SELECT split_part(pg_get_expr(adbin, adrelid), '''', 2) FROM pg_attrdef JOIN pg_attribute ON attrelid = adrelid AND attnum = adnum
                      WHERE adrelid = '$t'::regclass AND attname = 'id')),
                   min(id), max(id), count(*)) FROM $t HAVING count(*) > 0"
  done
  echo '\i sql/70_envio_reserva.sql'
  for t in $with_id sir_migracion.migracion sir_migracion.lote_documentos; do copy_table "$t" "$t"; done
  echo "CREATE TEMP TABLE incidencia (LIKE sir_migracion.incidencias) ON COMMIT DROP;"
  copy_table sir_migracion.incidencias incidencia
  echo '\i sql/75_envio_verificacion.sql'
  echo "COMMIT;"
}

if [ -n "$to_server" ]; then
  [ -z "$prepare" ] || local_query "CREATE TABLE public.envio_destino AS SELECT '$target'::text AS destino, '$catalogs'::text AS catalogos" >/dev/null
  step "Sending to $target, in one transaction"
  sending=1
  send | on_server psql -X -q -At -v ON_ERROR_STOP=1 -f - "keepalives_idle=60 keepalives_interval=10 keepalives_count=6"
  # Not essential: the server does this by itself later.
  for t in $with_id; do query "ANALYZE $t" >/dev/null || true; done
fi

step "Done: $(query "SELECT count(*) FROM sir_migracion.migracion") SIR records in $target, same as in SIR"
on_target psql -X -P pager=off -c "SELECT severidad, codigo, count(*) AS registros FROM sir_migracion.incidencias WHERE NOT solventado GROUP BY 1, 2 ORDER BY 1, 3 DESC"
echo "Findings to review are in sir_migracion.incidencias. Log: $log"
[ -z "$from_dump" ] || echo "The local Oracle is still running; to stop it: docker rm -f ${ORACLE_CONTAINER:-sir-oracle}"
sending=
[ -z "$to_server" ] || dropdb "$prep" || echo "The records are saved. Delete the local database $prep when nothing is using it: dropdb $prep"
