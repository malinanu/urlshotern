# Database Migrations Guide

This document explains how database migrations work in this project and how to use them.

## Overview

The URL Shortener uses a migration-based approach to manage database schema changes. Migrations are SQL files that are applied in order to keep the database schema up to date.

## Automatic Migration System

**✅ Migrations run automatically when the Docker container starts!**

When you start the application with Docker, the following happens:

1. Container starts
2. Waits for database to be ready
3. Creates `schema_migrations` table if it doesn't exist
4. Checks which migrations have been applied
5. Applies any pending migrations in order
6. Starts the application

This means **on any new PC, all migrations will run automatically** when you start the containers!

## Migration Files Location

```
configs/migrations/
├── 000_schema_migrations.sql         # Creates migration tracking table
├── 002_polar_integration_up.sql      # Polar payment tables
├── 002_polar_integration_down.sql    # Rollback for polar tables
├── 006_add_name_column_to_users_up.sql
├── 007_fix_users_column_names_up.sql
├── 008_add_missing_users_columns_up.sql
├── 009_add_verification_tables_up.sql
├── 010_fix_user_sessions_up.sql
├── 011_add_custom_alias_to_url_mappings_up.sql
└── ... (more migrations)
```

## Migration Naming Convention

Migrations follow this naming pattern:
```
<version>_<description>_<direction>.sql
```

Examples:
- `002_polar_integration_up.sql` - Migration version 002, going "up" (applying)
- `002_polar_integration_down.sql` - Migration version 002, going "down" (rolling back)

## Creating a New Migration

### 1. Choose the Next Version Number

Check the highest existing version:
```bash
ls configs/migrations/*_up.sql | sort -V | tail -1
```

Use the next sequential number (e.g., if last is `011`, use `012`). Before you merge, check that no other open branch has taken the same number.

**Every `_up.sql` file needs its own number.** `scripts/run-migrations.sh` records a migration in `schema_migrations` by its number only (`012`, not the file name). If two `_up.sql` files share a number, the one that reaches a database in a later deploy than its twin is skipped as "already applied", with no error. This is how production missed `031_fix_admin_cms_permissions` and `048_microsite_published_version` (see [Duplicate migration numbers](#duplicate-migration-numbers)).

CI enforces this: `TestMigrationNumbersAreUnique` in `internal/migrations` fails when two `_up.sql` files share a number, and when a file name is not `NNN_lowercase_words_up.sql` with exactly three digits. Run it locally with:
```bash
go test ./internal/migrations/
```

### 2. Create the Migration Files

Create both "up" and "down" versions:

**Up migration** (`012_your_feature_up.sql`):
```sql
-- Migration: Your Feature Description
-- Description: Detailed explanation of what this migration does
-- Author: Your Name
-- Date: 2025-12-23

-- Your SQL changes here
ALTER TABLE users ADD COLUMN new_field VARCHAR(100);

-- Add indexes if needed
CREATE INDEX idx_users_new_field ON users(new_field);

-- Add comments
COMMENT ON COLUMN users.new_field IS 'Description of the field';
```

**Down migration** (`012_your_feature_down.sql`):
```sql
-- Migration Rollback: Your Feature Description
-- Author: Your Name
-- Date: 2025-12-23

-- Reverse the changes
DROP INDEX IF EXISTS idx_users_new_field;
ALTER TABLE users DROP COLUMN IF EXISTS new_field;
```

### 3. Test the Migration

#### Option A: Manual Testing (Current Environment)
```bash
# Apply migration
cat configs/migrations/012_your_feature_up.sql | docker exec -i docker-postgres-1 psql -U urlshortener -d urlshortener_db

# Record it
docker exec docker-postgres-1 psql -U urlshortener -d urlshortener_db -c "INSERT INTO schema_migrations (version) VALUES ('012');"

# Test rollback
cat configs/migrations/012_your_feature_down.sql | docker exec -i docker-postgres-1 psql -U urlshortener -d urlshortener_db

# Remove migration record
docker exec docker-postgres-1 psql -U urlshortener -d urlshortener_db -c "DELETE FROM schema_migrations WHERE version = '012';"
```

#### Option B: Rebuild Containers (Clean Test)
```bash
# Stop and remove containers
docker-compose -f docker/docker-compose.yml down -v

# Rebuild and start (migrations will run automatically)
docker-compose -f docker/docker-compose.yml build
docker-compose -f docker/docker-compose.yml up -d

# Check logs to see migrations running
docker-compose -f docker/docker-compose.yml logs app | grep migration
```

## Running Migrations Manually

### Using the Migration Script

**On Linux/macOS:**
```bash
chmod +x scripts/run-migrations.sh
./scripts/run-migrations.sh
```

**On Windows (PowerShell):**
```powershell
.\scripts\run-migrations.ps1
```

**With custom parameters:**
```powershell
.\scripts\run-migrations.ps1 `
  -DbHost localhost `
  -DbPort 5432 `
  -DbUser urlshortener `
  -DbPassword securepassword `
  -DbName urlshortener_db
```

### Checking Migration Status

**See which migrations have been applied:**
```bash
docker exec docker-postgres-1 psql -U urlshortener -d urlshortener_db -c "SELECT version, applied_at FROM schema_migrations ORDER BY version;"
```

**See pending migrations:**
```bash
# List all migration files
ls configs/migrations/*_up.sql

# Compare with applied migrations
docker exec docker-postgres-1 psql -U urlshortener -d urlshortener_db -c "SELECT version FROM schema_migrations;"
```

## Migration Best Practices

### ✅ DO:

1. **Always create both up and down migrations** - Even if you never plan to rollback
2. **Use IF EXISTS / IF NOT EXISTS** - Makes migrations idempotent
3. **Add comments** - Explain what the migration does and why
4. **Test rollbacks** - Ensure the down migration actually reverses the up migration
5. **Use transactions** - Wrap complex migrations in BEGIN/COMMIT
6. **Add indexes** - Don't forget to index new columns that will be queried
7. **Provide default values** - When adding NOT NULL columns to existing tables
8. **Document dependencies** - Note if a migration depends on application code changes

### ❌ DON'T:

1. **Don't modify existing migrations** - Once applied in production, never change them
2. **Don't skip or reuse version numbers** - Use sequential numbering; a reused number means one of the two files never runs on existing databases
3. **Don't mix DDL and data changes** - Keep schema and data migrations separate
4. **Don't use DROP TABLE without IF EXISTS** - Can cause issues on rollback
5. **Don't forget foreign keys** - Maintain referential integrity
6. **Don't hardcode data** - Use appropriate default values instead

## Example Migration Template

```sql
-- Migration: <Feature Name>
-- Description: <Detailed description of what this does>
-- Dependencies: <Any app code or other migrations this depends on>
-- Author: <Your name>
-- Date: <YYYY-MM-DD>

-- Start transaction for atomic operation
BEGIN;

-- Your changes here
ALTER TABLE table_name ADD COLUMN new_column VARCHAR(100);

-- Add indexes for performance
CREATE INDEX IF NOT EXISTS idx_table_new_column ON table_name(new_column);

-- Add constraints
ALTER TABLE table_name ADD CONSTRAINT constraint_name CHECK (new_column IS NOT NULL);

-- Add documentation
COMMENT ON COLUMN table_name.new_column IS 'Description of what this column stores';

-- Commit transaction
COMMIT;
```

## Troubleshooting

### Migration fails to apply

1. Check the error message in logs:
   ```bash
   docker-compose -f docker/docker-compose.yml logs app
   ```

2. Connect to database and check table structure:
   ```bash
   docker exec -it docker-postgres-1 psql -U urlshortener -d urlshortener_db
   \d table_name
   ```

3. Check if migration was partially applied:
   ```bash
   docker exec docker-postgres-1 psql -U urlshortener -d urlshortener_db -c "SELECT version FROM schema_migrations WHERE version = 'XXX';"
   ```

4. If needed, manually fix and retry:
   ```bash
   # Fix the database state manually
   # Delete the failed migration record
   docker exec docker-postgres-1 psql -U urlshortener -d urlshortener_db -c "DELETE FROM schema_migrations WHERE version = 'XXX';"

   # Fix the migration file
   # Restart the container to retry
   docker-compose -f docker/docker-compose.yml restart app
   ```

### Migration already applied but not in database

If `schema_migrations` table is out of sync:

```bash
# Manually record the migration
docker exec docker-postgres-1 psql -U urlshortener -d urlshortener_db -c "INSERT INTO schema_migrations (version) VALUES ('XXX') ON CONFLICT DO NOTHING;"
```

### Starting fresh

To completely reset the database:

```bash
# Stop containers and remove volumes
docker-compose -f docker/docker-compose.yml down -v

# Start again (this will recreate everything)
docker-compose -f docker/docker-compose.yml up -d
```

## Migration History

| Version | Description | Date |
|---------|-------------|------|
| 000 | Initial schema migrations table | 2025-12-23 |
| 002 | Polar payment integration | 2025-12-23 |
| 006 | Add name column to users | 2025-12-23 |
| 007 | Fix users column names (email_verified) | 2025-12-23 |
| 008 | Add missing users columns (provider, account_type) | 2025-12-23 |
| 009 | Add verification tables | 2025-12-23 |
| 010 | Fix user_sessions table | 2025-12-23 |
| 011 | Add custom_alias to url_mappings | 2025-12-23 |

## Duplicate migration numbers

Before the CI check existed, four numbers were given to two `_up.sql` files each. Because the runner reads `schema_migrations` once before it starts, both files run when they reach a database in the same deploy; the second is skipped only when it arrives in a later deploy than its twin. Until 2026-02-12 the runner also did not stop on SQL errors, so a migration whose statements failed was still recorded as applied.

The production database (`urlshortener_db` on the Oracle server) was created empty around 2026-02-07 and first migrated by the runner of that time. What that means for each pair:

| Number | Files (first added → added later) | Production | Follow-up |
|--------|-----------------------------------|------------|-----------|
| 002 | `002_polar_integration` (2025-12-19) → `002_fix_api_keys_schema` (2025-12-24) | Both ran on the first deploy. Not skipped. | None needed |
| 003 | `003_performance_optimization` (2025-12-19) → `003_fix_api_keys_id_type` (2025-12-24) | Both ran on the first deploy, but `003_performance_optimization` partly failed (errors were ignored then): `idx_click_events_recent` can never be created (`NOW()` in an index predicate), and the four analytics-table indexes need tables the app creates only after migrations run. | Deliberately none, see below |
| 031 | `031_migrate_admins_to_rbac` (2026-02-15) → `031_fix_admin_cms_permissions` (2026-03-05) | `031` was recorded when the RBAC migration shipped (production was deployed often between the two dates), so **`031_fix_admin_cms_permissions` was almost certainly skipped**. The admin role then lacks its `cms.*` permissions; only legacy `is_admin` users get through, via the bypass in `RequirePermission`. | `051_reapply_admin_cms_permissions` |
| 048 | `048_privacy_compliance` (2026-11-01) → `048_microsite_published_version` (2026-12-07) | **`048_microsite_published_version` was skipped**, so `microsites.published_version` is missing. | Renumbered to `050` (PR #101) |

These conclusions come from git history, not from the live database. To confirm them, run the read-only check against production:
```bash
docker exec -i <postgres-container> psql -U <db-user> -d urlshortener_db < scripts/check-duplicate-migrations.sql
```
It prints when each duplicated number was recorded (compare with the dates above) and whether each file's schema and data effects are present.

`003_performance_optimization` is not re-applied automatically because it is not safe to as written. Besides the index that can never be built, `idx_click_events_user_agent` and `idx_click_events_referrer` are B-tree indexes on unbounded `TEXT`: with them in place, a click whose User-Agent or Referer is a few KB of random text fails to insert ("index row size exceeds maximum"), and that click is lost. Building the remaining indexes at container start would also hold up the app's start for as long as the builds take. If those indexes are wanted, add them in a new migration (or by hand, `CONCURRENTLY`, off-peak) after checking that the queries use them.

On a brand-new database the pairs behave differently from production: both files of each pair are new in the same run, so both run. Today that run stops at `003_performance_optimization` (the `NOW()` index), and a fresh database has further unrelated failures later in the chain, so building an empty database from the migrations alone does not currently work.

002, 003 and 031 stay on the allowlist (`KnownDuplicates` in `internal/migrations/numbering.go`); 048 stopped being a duplicate when the Pages file was renamed to 050. Never rename the allowlisted files: their numbers are already recorded in `schema_migrations` on existing databases. Nothing may be added to the allowlist.

## See Also

- [Database Schema Documentation](../configs/database.sql)
- [Docker Setup Guide](../docker/README.md)
- [Development Guide](../README.md)
