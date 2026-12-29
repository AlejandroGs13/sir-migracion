-- Runs in the server, inside the transaction of "migrar.sh --servidor", before the rows arrive.
-- Checks that the ids given in the local copy are still free, and moves the sequences past them.
-- Needs the temporary table rango (tabla, secuencia, primero, ultimo, filas), created by migrar.sh.
--
-- The local copy starts far after the last id of the server, so the application can
-- keep creating records meanwhile and no table has to be locked.

DO $$
DECLARE
    r record;
    usado boolean;
    ultimo_usado bigint;
BEGIN
    FOR r IN SELECT * FROM rango LOOP
        EXECUTE format('SELECT EXISTS (SELECT 1 FROM %s WHERE id BETWEEN %s AND %s)', r.tabla, r.primero, r.ultimo) INTO usado;
        SELECT s.last_value INTO ultimo_usado FROM pg_sequences s WHERE format('%I.%I', s.schemaname, s.sequencename)::regclass = r.secuencia::regclass;
        IF usado OR (ultimo_usado >= r.primero AND ultimo_usado < r.ultimo) THEN
            RAISE EXCEPTION 'ids are already in use in %; prepare the data again with --servidor --solo-cargar', r.tabla;
        END IF;
        -- Sequences are not undone by a rollback: a failed send only leaves unused ids.
        IF ultimo_usado IS NULL OR ultimo_usado < r.ultimo THEN PERFORM setval(r.secuencia::regclass, r.ultimo); END IF;
    END LOOP;
END $$;
