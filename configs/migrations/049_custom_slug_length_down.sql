-- Migration 049: Custom slug length (DOWN)
-- Shrinks short_code columns back to VARCHAR(10). Refuses to run while any
-- stored code is longer than 10 characters, since those rows would not fit.

BEGIN;

DO $$
DECLARE
    from_len CONSTANT int := 15;
    to_len   CONSTANT int := 10;
    v   RECORD;
    col RECORD;
    found_long boolean;
BEGIN
    -- short_code columns to widen. Inherited columns (partitions) follow their parent.
    CREATE TEMP TABLE slug_cols ON COMMIT DROP AS
    SELECT a.attrelid, a.attnum, n.nspname AS schema_name, c.relname AS table_name
    FROM pg_attribute a
    JOIN pg_class c ON c.oid = a.attrelid
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE a.attname = 'short_code'
      AND NOT a.attisdropped
      AND a.attinhcount = 0
      AND c.relkind IN ('r', 'p')
      AND n.nspname = current_schema()
      AND a.atttypid = 'varchar'::regtype
      AND a.atttypmod = from_len + 4;  -- typmod of VARCHAR(n) is n + 4

    FOR col IN SELECT * FROM slug_cols LOOP
        EXECUTE format('SELECT EXISTS (SELECT 1 FROM %I.%I WHERE length(short_code) > %s)',
            col.schema_name, col.table_name, to_len) INTO found_long;
        IF found_long THEN
            RAISE EXCEPTION '%.% has short codes longer than % characters; shorten or remove them before rolling back',
                col.schema_name, col.table_name, to_len;
        END IF;
    END LOOP;

    -- Views reading those columns, plus views built on top of them.
    CREATE TEMP TABLE slug_views ON COMMIT DROP AS
    WITH RECURSIVE deps AS (
        SELECT r.ev_class AS view_oid, 1 AS depth
        FROM slug_cols t
        JOIN pg_depend d ON d.refclassid = 'pg_class'::regclass
                        AND d.refobjid = t.attrelid
                        AND d.refobjsubid = t.attnum
                        AND d.classid = 'pg_rewrite'::regclass
        JOIN pg_rewrite r ON r.oid = d.objid
        WHERE r.ev_class <> t.attrelid
        UNION
        SELECT r.ev_class, deps.depth + 1
        FROM deps
        JOIN pg_depend d ON d.refclassid = 'pg_class'::regclass
                        AND d.refobjid = deps.view_oid
                        AND d.classid = 'pg_rewrite'::regclass
        JOIN pg_rewrite r ON r.oid = d.objid
        WHERE r.ev_class <> deps.view_oid
    )
    SELECT c.oid, max(deps.depth) AS depth, n.nspname AS schema_name, c.relname AS view_name,
           c.relkind = 'm' AS is_materialized, c.relispopulated AS is_populated,
           regexp_replace(pg_get_viewdef(c.oid), ';\s*$', '') AS definition
    FROM deps
    JOIN pg_class c ON c.oid = deps.view_oid
    JOIN pg_namespace n ON n.oid = c.relnamespace
    GROUP BY c.oid, n.nspname, c.relname, c.relkind, c.relispopulated;

    -- Indexes on materialized views are dropped with them, so keep their definitions.
    CREATE TEMP TABLE slug_view_indexes ON COMMIT DROP AS
    SELECT i.indexdef
    FROM pg_indexes i
    JOIN slug_views sv ON i.schemaname = sv.schema_name AND i.tablename = sv.view_name
    WHERE sv.is_materialized;

    FOR v IN SELECT * FROM slug_views ORDER BY depth DESC LOOP
        RAISE NOTICE 'Dropping view %.% to shrink short_code', v.schema_name, v.view_name;
        EXECUTE format('DROP %s %I.%I',
            CASE WHEN v.is_materialized THEN 'MATERIALIZED VIEW' ELSE 'VIEW' END,
            v.schema_name, v.view_name);
    END LOOP;

    FOR col IN SELECT * FROM slug_cols ORDER BY table_name LOOP
        RAISE NOTICE 'Shrinking %.%.short_code to VARCHAR(%)', col.schema_name, col.table_name, to_len;
        EXECUTE format('ALTER TABLE %I.%I ALTER COLUMN short_code TYPE VARCHAR(%s)',
            col.schema_name, col.table_name, to_len);
    END LOOP;

    FOR v IN SELECT * FROM slug_views ORDER BY depth LOOP
        RAISE NOTICE 'Recreating view %.%', v.schema_name, v.view_name;
        EXECUTE format('CREATE %s %I.%I AS %s %s',
            CASE WHEN v.is_materialized THEN 'MATERIALIZED VIEW' ELSE 'VIEW' END,
            v.schema_name, v.view_name, v.definition,
            CASE WHEN v.is_materialized AND NOT v.is_populated THEN 'WITH NO DATA' ELSE '' END);
    END LOOP;

    FOR v IN SELECT indexdef FROM slug_view_indexes LOOP
        EXECUTE v.indexdef;
    END LOOP;
END $$;

COMMIT;
