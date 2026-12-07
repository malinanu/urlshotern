#!/bin/sh
# Builds brand-new databases from nothing and checks that they migrate, and that
# the app's startup DDL then succeeds, the way a new deployment would:
#
#   empty  CREATE DATABASE and nothing else, like urlshortener_db on the central
#          Postgres. scripts/run-migrations.sh loads configs/database.sql itself.
#   base   CREATE DATABASE, then configs/database.sql, which is what
#          docker-compose does through docker-entrypoint-initdb.d.
#
# For each database:
#   1. scripts/run-migrations.sh must succeed and record every migration number
#   2. the app's startup DDL must succeed (TestStartupDDLOnMigratedDatabase in
#      internal/storage runs it twice: first start, then a restart)
#   3. scripts/run-migrations.sh again, as on a container restart, must apply
#      nothing
# Then both databases must have the same tables, columns, constraints, indexes,
# views and functions.
#
# Existing databases (production) never take this path: they only run the
# migrations they have not recorded yet. So nothing else tests it, and a
# migration that assumes an existing table breaks every new deployment.
#
# Needs psql and go. It DROPS and recreates the two databases named below, so
# point it at a throwaway server, for example:
#
#   docker run -d --name pg15 -e POSTGRES_PASSWORD=pw -p 5432:5432 postgres:15
#   DB_USER=postgres DB_PASSWORD=pw scripts/test-fresh-database.sh
#
# Environment:
#   DB_HOST, DB_PORT, DB_USER, DB_PASSWORD   the app's role, as for the app and
#                    scripts/run-migrations.sh. It owns the new databases and
#                    does not need to be a superuser.
#   ADMIN_USER, ADMIN_PASSWORD               a role allowed to create and drop
#                    databases (defaults: DB_USER, DB_PASSWORD)
#   FRESH_DB_PREFIX  database name prefix (default migration_check): the script
#                    uses <prefix>_empty and <prefix>_base and leaves them in
#                    place afterwards for inspection.
#
# CI runs this in the "Fresh Database Migrations" job of
# .github/workflows/ci-cd.yml.

set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
MIGRATIONS_DIR="$ROOT/configs/migrations"
BASE_SCHEMA_FILE="$ROOT/configs/database.sql"

DB_HOST="${DB_HOST:-localhost}"
DB_PORT="${DB_PORT:-5432}"
DB_USER="${DB_USER:-urlshortener}"
DB_PASSWORD="${DB_PASSWORD:?Set DB_PASSWORD (and DB_HOST, DB_PORT, DB_USER) for a throwaway Postgres}"
ADMIN_USER="${ADMIN_USER:-$DB_USER}"
ADMIN_PASSWORD="${ADMIN_PASSWORD:-$DB_PASSWORD}"
FRESH_DB_PREFIX="${FRESH_DB_PREFIX:-migration_check}"

case "$FRESH_DB_PREFIX" in
    *[!a-z0-9_]* | "") echo "FRESH_DB_PREFIX must be lowercase letters, digits and underscores" >&2; exit 2 ;;
esac

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

admin_psql() {
    PGPASSWORD="$ADMIN_PASSWORD" psql -w -X -q -v ON_ERROR_STOP=1 \
        -h "$DB_HOST" -p "$DB_PORT" -U "$ADMIN_USER" -d postgres "$@"
}

app_psql() {
    db="$1"
    shift
    PGPASSWORD="$DB_PASSWORD" psql -w -X -q -v ON_ERROR_STOP=1 \
        -h "$DB_HOST" -p "$DB_PORT" -U "$DB_USER" -d "$db" "$@"
}

run_migrations() {
    # POSTGRES_PASSWORD is left out on purpose: the runner then skips its
    # optional superuser GRANT step, as it does wherever the app's role owns
    # the database.
    env -u POSTGRES_PASSWORD \
        DB_HOST="$DB_HOST" DB_PORT="$DB_PORT" DB_USER="$DB_USER" \
        DB_PASSWORD="$DB_PASSWORD" DB_NAME="$1" MIGRATIONS_DIR="$MIGRATIONS_DIR" \
        sh "$ROOT/scripts/run-migrations.sh" </dev/null
}

fail() {
    echo "❌ $*" >&2
    exit 1
}

# Every number the runner should record, one per line.
find "$MIGRATIONS_DIR" -name '*_up.sql' -exec basename {} \; \
    | grep -oE '^[0-9]+' | sort -u > "$WORK/expected_versions"

# Structure only; names and definitions, in a stable order.
SCHEMA_QUERY="
SELECT 'column', table_name || '.' || column_name || ' ' || data_type
       || coalesce('(' || character_maximum_length || ')', '')
       || ' null=' || is_nullable || ' default=' || coalesce(column_default, '')
FROM information_schema.columns WHERE table_schema = 'public'
UNION ALL
SELECT 'constraint', conrelid::regclass || ' ' || conname || ' ' || pg_get_constraintdef(oid)
FROM pg_constraint WHERE connamespace = 'public'::regnamespace
UNION ALL
SELECT 'index', indexdef FROM pg_indexes WHERE schemaname = 'public'
UNION ALL
SELECT 'view', viewname || ' ' || definition FROM pg_views WHERE schemaname = 'public'
UNION ALL
SELECT 'function', p.proname || '(' || pg_get_function_identity_arguments(p.oid) || ')'
FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
UNION ALL
SELECT 'trigger', tgrelid::regclass || ' ' || tgname
FROM pg_trigger WHERE NOT tgisinternal AND tgrelid::regclass::text NOT LIKE 'pg_%'
ORDER BY 1, 2;"

check_database() {
    kind="$1"
    db="${FRESH_DB_PREFIX}_${kind}"
    log="$WORK/$kind.log"

    echo ""
    echo "════ $db: brand-new database ($kind) ════"
    admin_psql -c "DROP DATABASE IF EXISTS $db" -c "CREATE DATABASE $db OWNER \"$DB_USER\""
    if [ "$kind" = "base" ]; then
        echo "📄 Loading configs/database.sql, as docker-entrypoint-initdb.d does"
        app_psql "$db" -f "$BASE_SCHEMA_FILE" >/dev/null
    fi

    echo "🔄 First start: scripts/run-migrations.sh"
    if ! run_migrations "$db" > "$log" 2>&1; then
        tail -n 40 "$log"
        fail "$db: scripts/run-migrations.sh failed (last 40 lines above)"
    fi
    grep -E 'New, empty database|Applied:|Skipped:' "$log" || true

    app_psql "$db" -tA -c "SELECT version FROM schema_migrations ORDER BY version" > "$WORK/recorded_versions"
    if ! diff "$WORK/expected_versions" "$WORK/recorded_versions" > "$WORK/versions.diff"; then
        cat "$WORK/versions.diff"
        fail "$db: schema_migrations does not hold exactly the migration numbers on disk (< missing, > unexpected)"
    fi
    echo "   ✅ All $(wc -l < "$WORK/expected_versions" | tr -d ' ') migration numbers recorded"

    echo "🚀 App startup DDL (first start and a restart)"
    if ! (cd "$ROOT" && STARTUP_DDL_TEST=1 DB_HOST="$DB_HOST" DB_PORT="$DB_PORT" \
        DB_USER="$DB_USER" DB_PASSWORD="$DB_PASSWORD" DB_NAME="$db" DB_SSLMODE=disable \
        go test -count=1 -run '^TestStartupDDLOnMigratedDatabase$' -v ./internal/storage/); then
        fail "$db: the app's startup DDL failed on the migrated database"
    fi

    echo "🔁 Restart: scripts/run-migrations.sh again"
    if ! run_migrations "$db" > "$log" 2>&1; then
        tail -n 40 "$log"
        fail "$db: scripts/run-migrations.sh failed on restart"
    fi
    if ! grep -q 'Applied: 0$' "$log"; then
        grep -E 'Applying|Applied:' "$log" || true
        fail "$db: a restart applied migrations again; something is not being recorded"
    fi
    echo "   ✅ Nothing applied on restart"

    app_psql "$db" -tA -F ' | ' -c "$SCHEMA_QUERY" > "$WORK/schema_$kind"
}

check_database empty
check_database base

echo ""
if ! diff -u "$WORK/schema_empty" "$WORK/schema_base" > "$WORK/schema.diff"; then
    head -n 80 "$WORK/schema.diff"
    fail "the empty and base databases ended up with different schemas (first 80 lines of the diff above)"
fi
echo "✅ Both brand-new databases migrated, ran the app's startup DDL and ended up with the same schema ($(wc -l < "$WORK/schema_base" | tr -d ' ') objects)."
