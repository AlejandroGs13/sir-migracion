#!/usr/bin/env bash
# Reads the SIR Oracle Data Pump export and copies its tables into Postgres schema sir_raw.
#
# usage: oracle/oracle.sh start | import | export | load | stop
#   start   run a local Oracle Free container with the dump mounted read-only
#   import  impdp the tables listed in oracle/tables.txt into schema SIRDBA1
#           (import all: every other table in the dump, to browse it in Oracle)
#   export  write one CSV + one Postgres DDL file per table into $OUT_DIR
#   load    create schema sir_raw in Postgres and \copy every CSV into it
#   stop    remove the container (data stays in volume <container>-data)
#
# env: DUMP_FILE (required for start), ORACLE_PASSWORD (required), TABLES_FILE,
#      ORACLE_CONTAINER (default sir-oracle), OUT_DIR (default ./out), PGHOST/PGPORT/PGDATABASE/PGUSER (load)
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
CONTAINER="${ORACLE_CONTAINER:-sir-oracle}"
IMAGE=gvenzl/oracle-free:23-slim-faststart
OUT_DIR="${OUT_DIR:-$HERE/../out}"
: "${ORACLE_PASSWORD:?set ORACLE_PASSWORD}"

ora_sql() {  # run SQL*Plus as SYSTEM inside the container, reading SQL from stdin
  docker exec -i -e NLS_LANG=AMERICAN_AMERICA.AL32UTF8 "$CONTAINER" \
    sqlplus -s -L "system/${ORACLE_PASSWORD}@//localhost/FREEPDB1"
}

tables() { grep -vE '^\s*(#|$)' "${TABLES_FILE:-$HERE/tables.txt}"; }

case "${1:-}" in
  start)
    : "${DUMP_FILE:?set DUMP_FILE to the .dmp path}"
    mkdir -p "$OUT_DIR"
    # Port only on localhost; data in a named volume so it survives restarts.
    docker run -d --name "$CONTAINER" \
      -p 127.0.0.1:1521:1521 \
      -v "$CONTAINER-data":/opt/oracle/oradata \
      -e ORACLE_PASSWORD="$ORACLE_PASSWORD" \
      -v "$DUMP_FILE:/dumps/sir.dmp:ro" \
      -v "$(cd "$OUT_DIR" && pwd):/out" \
      "$IMAGE" >/dev/null
    echo "waiting for Oracle..."
    # not grep -q: it closes the pipe early, and with pipefail the wait never ends
    until docker logs "$CONTAINER" 2>&1 | grep "DATABASE IS READY TO USE" >/dev/null; do
      [ "$(docker inspect -f '{{.State.Running}}' "$CONTAINER")" = true ] || { docker logs --tail 20 "$CONTAINER"; echo "Oracle stopped" >&2; exit 1; }
      sleep 5
    done
    echo "Oracle ready"
    ;;

  import)
    ora_sql <<SQL
WHENEVER SQLERROR EXIT FAILURE
CREATE OR REPLACE DIRECTORY sir_dump AS '/dumps';
CREATE OR REPLACE DIRECTORY sir_out AS '/out';
DECLARE n INT; BEGIN
  SELECT count(*) INTO n FROM dba_users WHERE username = 'SIRDBA1';
  IF n = 0 THEN EXECUTE IMMEDIATE 'CREATE USER sirdba1 IDENTIFIED BY "${ORACLE_PASSWORD}" QUOTA UNLIMITED ON users'; END IF;
END;
/
GRANT CREATE SESSION TO sirdba1;
EXIT
SQL
    list=$(tables | sed "s/.*/'&'/" | paste -sd, -)
    filter="include=TABLE:\"IN ($list)\""
    # 'all' skips the listed tables (already loaded) and Data Pump's own job tables.
    mode=""; [ "${2:-}" = all ] && mode=-all && filter="include=TABLE
exclude=TABLE:\"IN ($list)\"
exclude=TABLE:\"LIKE 'SYS_EXPORT%'\""
    impdp() {  # $1 = content, $2 = table_exists_action
      docker exec -i "$CONTAINER" bash -c 'cat > /tmp/sir.par' <<PAR
directory=sir_dump
dumpfile=sir.dmp
logfile=sir_out:impdp-$1${mode}.log
schemas=SIRDBA1
$filter
exclude=GRANT,REF_CONSTRAINT,INDEX,TRIGGER
transform=segment_attributes:n
content=$1
table_exists_action=$2
PAR
      docker exec "$CONTAINER" impdp "system/${ORACLE_PASSWORD}@//localhost/FREEPDB1" parfile=/tmp/sir.par
    }
    # The dump is WE8MSWIN1252 and this database is AL32UTF8: accented text grows
    # in bytes, so VARCHAR2(n BYTE) rejects rows. Create the tables first, switch
    # every VARCHAR2 column to CHAR semantics, then load the data.
    impdp metadata_only replace
    ora_sql <<'SQL'
WHENEVER SQLERROR EXIT FAILURE
BEGIN
  FOR c IN (SELECT table_name, column_name, char_length FROM dba_tab_columns
            WHERE owner = 'SIRDBA1' AND data_type = 'VARCHAR2' AND char_used = 'B'
              AND table_name IN (SELECT table_name FROM dba_tables WHERE owner = 'SIRDBA1')) LOOP
    EXECUTE IMMEDIATE 'ALTER TABLE sirdba1."' || c.table_name || '" MODIFY ("'
      || c.column_name || '" VARCHAR2(' || c.char_length || ' CHAR))';
  END LOOP;
END;
/
EXIT
SQL
    # A VARCHAR2 stays capped at 4000 bytes even in CHAR semantics: in 'all' mode,
    # turn 4000-char columns into CLOB (tables are still empty here), or long
    # accented text such as CONTROL_UBICACIONES.INFLEXIONES gets rejected.
    [ -n "$mode" ] && ora_sql <<'SQL'
WHENEVER SQLERROR EXIT FAILURE
BEGIN
  FOR c IN (SELECT table_name t, column_name c FROM dba_tab_columns
            WHERE owner = 'SIRDBA1' AND data_type = 'VARCHAR2' AND char_length = 4000
              AND table_name IN (SELECT table_name FROM dba_tables t WHERE owner = 'SIRDBA1'
                                 AND NOT EXISTS (SELECT 1 FROM dba_segments s
                                   WHERE s.owner = t.owner AND s.segment_name = t.table_name))) LOOP
    EXECUTE IMMEDIATE 'ALTER TABLE sirdba1."' || c.t || '" ADD ("TMP_CLOB" CLOB)';
    EXECUTE IMMEDIATE 'ALTER TABLE sirdba1."' || c.t || '" DROP COLUMN "' || c.c || '"';
    EXECUTE IMMEDIATE 'ALTER TABLE sirdba1."' || c.t || '" RENAME COLUMN "TMP_CLOB" TO "' || c.c || '"';
  END LOOP;
END;
/
EXIT
SQL
    impdp data_only append
    ;;

  export)
    # LONG / LONG RAW columns are skipped: only IMX_PAGINA.ANOTACIONES has one
    # (299 of 20M rows) and the migration never reads it.
    for t in $(tables); do
      lower=$(echo "$t" | tr 'A-Z' 'a-z')
      echo "exporting $t"
      cols=$(ora_sql <<SQL
SET HEADING OFF FEEDBACK OFF PAGESIZE 0 LINESIZE 32767
SELECT listagg(lower(column_name), ',') WITHIN GROUP (ORDER BY column_id) FROM dba_tab_columns
WHERE owner = 'SIRDBA1' AND table_name = '$t' AND data_type NOT LIKE 'LONG%';
EXIT
SQL
)
      cols=$(echo "$cols" | tr -d '[:space:]')
      # Postgres DDL: every column as text, same order as the CSV.
      echo "CREATE TABLE sir_raw.$lower ($(echo "$cols" | sed 's/,/ text, /g') text);" > "$OUT_DIR/$lower.ddl.sql"
      ora_sql <<SQL >/dev/null
SET MARKUP CSV ON QUOTE ON
SET HEADING OFF FEEDBACK OFF PAGESIZE 0 LINESIZE 32767 TRIMSPOOL ON ARRAYSIZE 5000
SET NUMWIDTH 38
ALTER SESSION SET NLS_DATE_FORMAT = 'YYYY-MM-DD HH24:MI:SS';
ALTER SESSION SET NLS_TIMESTAMP_FORMAT = 'YYYY-MM-DD HH24:MI:SS.FF6';
ALTER SESSION SET NLS_NUMERIC_CHARACTERS = '.,';
SPOOL /out/$lower.csv
SELECT $cols FROM sirdba1.$t;
SPOOL OFF
EXIT
SQL
      echo "  csv lines: $(wc -l < "$OUT_DIR/$lower.csv" | tr -d ' ')"
    done
    ;;

  load)
    psql -X -v ON_ERROR_STOP=1 -c "CREATE SCHEMA IF NOT EXISTS sir_raw"
    for t in $(tables); do
      lower=$(echo "$t" | tr 'A-Z' 'a-z')
      echo "loading $lower"
      psql -X -v ON_ERROR_STOP=1 -q \
        -c "DROP TABLE IF EXISTS sir_raw.$lower" \
        -f "$OUT_DIR/$lower.ddl.sql" \
        -c "\\copy sir_raw.$lower FROM '$OUT_DIR/$lower.csv' WITH (FORMAT csv)" \
        -c "ANALYZE sir_raw.$lower" \
        -c "SELECT '  rows: ' || count(*) FROM sir_raw.$lower" -At
    done
    ;;

  stop)
    docker rm -f "$CONTAINER"
    ;;

  *)
    sed -n '2,12p' "$0"; exit 1 ;;
esac
