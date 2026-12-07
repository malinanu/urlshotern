-- ============================================================================
-- Which of the duplicate-numbered migrations actually took effect? (read-only)
-- ============================================================================
-- scripts/run-migrations.sh records migrations by number only (002, not
-- 002_polar_integration_up.sql) and reads schema_migrations once before it
-- starts. So for two _up.sql files with the same number:
--   * if both are new to a database in the same deploy, both run (sorted by name)
--   * if one reaches the database in a later deploy than its twin, it is
--     skipped as "already applied", with no error
-- Also, until 2026-02-12 the runner did not stop on SQL errors: a migration
-- whose statements failed was still recorded as applied.
--
-- Run against production (nothing is written; the transaction is READ ONLY):
--   docker exec -i <postgres-container> psql -U <db-user> -d urlshortener_db < scripts/check-duplicate-migrations.sql
--
-- Reading section 1: compare applied_at with the date the twin file was added.
-- If the number was recorded before that, the twin was skipped on this database.
--   002  002_fix_api_keys_schema added        2025-12-23 22:18 UTC
--   003  003_fix_api_keys_id_type added       2025-12-24 11:29 UTC
--   031  031_fix_admin_cms_permissions added  2026-03-05 16:46 UTC
--   048  048_microsite_published_version      2026-12-07 11:58 UTC
-- (applied_at is TIMESTAMP WITHOUT TIME ZONE in the runner's table, written in
-- the database server's time zone, which is UTC in the official postgres image.)
--
-- Reading section 2: each row is one effect a file was meant to leave behind.
-- present = false means that effect is missing today, whatever the reason.
-- ============================================================================

BEGIN TRANSACTION READ ONLY;

\echo
\echo '== 1. When each duplicated number was recorded =='
SELECT version, applied_at
FROM schema_migrations
WHERE version IN ('002', '003', '031', '048', '049', '050', '051')
ORDER BY version;

\echo
\echo '== 2. Schema effects of each duplicate file =='
WITH checks(file, kind, a, b, note) AS (
    VALUES
    -- 002_fix_api_keys_schema: its extra indexes (idx_api_keys_expires_at,
    -- idx_api_keys_created_at, idx_api_key_usage_endpoint/_status_code) are
    -- dropped again by 003_fix_api_keys_id_type, so they are not checked.
    ('002_fix_api_keys_schema',         'notnull',  'api_keys', 'key_prefix', NULL),
    ('002_fix_api_keys_schema',         'column',   'api_keys', 'description', NULL),
    ('002_fix_api_keys_schema',         'column',   'api_keys', 'rate_limit', NULL),
    ('002_fix_api_keys_schema',         'column',   'api_keys', 'last_used_ip', NULL),
    ('002_fix_api_keys_schema',         'column',   'api_keys', 'updated_at', NULL),
    ('002_fix_api_keys_schema',         'unique',   'api_keys', 'key_hash', NULL),
    ('002_fix_api_keys_schema',         'table',    'api_key_usage', NULL, NULL),

    ('002_polar_integration',           'table',    'polar_subscriptions', NULL, NULL),
    ('002_polar_integration',           'table',    'polar_products', NULL, NULL),
    ('002_polar_integration',           'table',    'polar_webhook_events', NULL, NULL),
    ('002_polar_integration',           'index',    'idx_polar_subscriptions_user_id', NULL, NULL),
    ('002_polar_integration',           'index',    'idx_polar_subscriptions_status', NULL, NULL),
    ('002_polar_integration',           'index',    'idx_polar_subscriptions_customer_id', NULL, NULL),
    ('002_polar_integration',           'index',    'idx_polar_subscriptions_subscription_id', NULL, NULL),
    ('002_polar_integration',           'index',    'idx_user_polar_sub', NULL, NULL),
    ('002_polar_integration',           'index',    'idx_polar_products_plan_type', NULL, NULL),
    ('002_polar_integration',           'index',    'idx_polar_products_org_id', NULL, NULL),
    ('002_polar_integration',           'index',    'idx_polar_products_is_archived', NULL, NULL),
    ('002_polar_integration',           'index',    'idx_polar_webhook_events_event_type', NULL, NULL),
    ('002_polar_integration',           'index',    'idx_polar_webhook_events_status', NULL, NULL),
    ('002_polar_integration',           'index',    'idx_polar_webhook_events_processed_at', NULL, NULL),
    ('002_polar_integration',           'index',    'idx_polar_webhook_events_polar_event_id', NULL, NULL),
    ('002_polar_integration',           'function', 'update_updated_at_column', NULL, NULL),
    ('002_polar_integration',           'trigger',  'polar_subscriptions', 'update_polar_subscriptions_updated_at', NULL),
    ('002_polar_integration',           'trigger',  'polar_products', 'update_polar_products_updated_at', NULL),
    ('002_polar_integration',           'trigger',  'polar_webhook_events', 'update_polar_webhook_events_updated_at', NULL),

    -- The app (internal/storage/postgres.go) creates the same api_keys and
    -- api_key_usage tables when they are missing, so these show the end state
    -- the code needs rather than proof that 003 ran.
    ('003_fix_api_keys_id_type',        'coltype',  'api_keys', 'id:uuid', NULL),
    ('003_fix_api_keys_id_type',        'coltype',  'api_key_usage', 'api_key_id:uuid', NULL),
    ('003_fix_api_keys_id_type',        'fk',       'api_keys', 'users', NULL),
    ('003_fix_api_keys_id_type',        'fk',       'api_key_usage', 'api_keys', NULL),
    ('003_fix_api_keys_id_type',        'index',    'idx_api_keys_key_prefix', NULL, NULL),

    ('003_performance_optimization',    'index',    'idx_click_events_short_country_time', NULL, NULL),
    ('003_performance_optimization',    'index',    'idx_url_mappings_user_created', NULL, NULL),
    ('003_performance_optimization',    'index',    'idx_click_events_ip', NULL, NULL),
    ('003_performance_optimization',    'index',    'idx_url_mappings_domain_active', NULL, NULL),
    ('003_performance_optimization',    'index',    'idx_click_events_recent', NULL,
        'never created anywhere: NOW() in an index predicate is rejected by Postgres'),
    ('003_performance_optimization',    'index',    'idx_click_events_referrer', NULL, NULL),
    ('003_performance_optimization',    'index',    'idx_click_events_user_agent', NULL, NULL),
    ('003_performance_optimization',    'index',    'idx_url_mappings_team_active', NULL, NULL),
    ('003_performance_optimization',    'index',    'idx_geographic_analytics_lookup', NULL,
        'table is created by the app after migrations run, so a fresh database never gets this'),
    ('003_performance_optimization',    'index',    'idx_device_analytics_device_type', NULL,
        'table is created by the app after migrations run, so a fresh database never gets this'),
    ('003_performance_optimization',    'index',    'idx_time_analytics_heatmap', NULL,
        'table is created by the app after migrations run, so a fresh database never gets this'),
    ('003_performance_optimization',    'index',    'idx_referrer_analytics_lookup', NULL,
        'table is created by the app after migrations run, so a fresh database never gets this'),

    ('048_privacy_compliance',          'column',   'users', 'date_of_birth', NULL),
    ('048_privacy_compliance',          'column',   'users', 'is_minor', NULL),
    ('048_privacy_compliance',          'column',   'users', 'age_verified_at', NULL),
    ('048_privacy_compliance',          'table',    'email_suppressions', NULL, NULL),
    ('050_microsite_published_version', 'column',   'microsites', 'published_version',
        'was 048_microsite_published_version until PR #101')
)
SELECT
    file,
    kind || ' ' || a || COALESCE(' / ' || b, '') AS effect,
    CASE kind
        WHEN 'table' THEN to_regclass(quote_ident(current_schema()) || '.' || quote_ident(a)) IS NOT NULL
        WHEN 'column' THEN EXISTS (
            SELECT 1 FROM information_schema.columns
            WHERE table_schema = current_schema() AND table_name = a AND column_name = b)
        WHEN 'notnull' THEN EXISTS (
            SELECT 1 FROM information_schema.columns
            WHERE table_schema = current_schema() AND table_name = a AND column_name = b AND is_nullable = 'NO')
        WHEN 'coltype' THEN EXISTS (
            SELECT 1 FROM information_schema.columns
            WHERE table_schema = current_schema() AND table_name = a
              AND column_name = split_part(b, ':', 1) AND data_type = split_part(b, ':', 2))
        WHEN 'index' THEN EXISTS (
            SELECT 1 FROM pg_class c
            JOIN pg_index i ON i.indexrelid = c.oid
            JOIN pg_namespace n ON n.oid = c.relnamespace
            WHERE n.nspname = current_schema() AND c.relname = a AND i.indisvalid)
        WHEN 'unique' THEN EXISTS (
            SELECT 1 FROM pg_index i
            JOIN pg_class t ON t.oid = i.indrelid
            JOIN pg_namespace n ON n.oid = t.relnamespace
            JOIN pg_attribute att ON att.attrelid = t.oid AND att.attnum = i.indkey[0]
            WHERE n.nspname = current_schema() AND t.relname = a AND i.indisunique
              AND i.indnatts = 1 AND att.attname = b)
        WHEN 'fk' THEN EXISTS (
            SELECT 1 FROM pg_constraint k
            JOIN pg_class t ON t.oid = k.conrelid
            JOIN pg_class r ON r.oid = k.confrelid
            JOIN pg_namespace n ON n.oid = t.relnamespace
            WHERE k.contype = 'f' AND n.nspname = current_schema() AND t.relname = a AND r.relname = b)
        WHEN 'function' THEN EXISTS (
            SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
            WHERE n.nspname = current_schema() AND p.proname = a)
        WHEN 'trigger' THEN EXISTS (
            SELECT 1 FROM pg_trigger tg
            JOIN pg_class t ON t.oid = tg.tgrelid
            JOIN pg_namespace n ON n.oid = t.relnamespace
            WHERE n.nspname = current_schema() AND t.relname = a AND tg.tgname = b AND NOT tg.tgisinternal)
    END AS present,
    note
FROM checks
ORDER BY file, present, effect;

\echo
\echo '== 3. Data effects of the two 031 files =='
-- 031_migrate_admins_to_rbac gave every is_admin user the admin role and every
-- role-less user the user role. Non-zero counts can be legitimate (roles
-- changed since), so read them as "worth a look", not as proof it was skipped.
-- 031_fix_admin_cms_permissions (re-applied by 051) grants the admin role 13
-- CMS permissions: expect 13 once 051 has run.
SELECT '031_migrate_admins_to_rbac' AS file,
       'is_admin users without the admin role' AS effect,
       count(*) AS n
FROM users u
WHERE u.is_admin
  AND NOT EXISTS (
      SELECT 1 FROM user_roles ur JOIN roles r ON r.id = ur.role_id
      WHERE ur.user_id = u.id AND r.name = 'admin')
UNION ALL
SELECT '031_migrate_admins_to_rbac', 'users with no role at all', count(*)
FROM users u
WHERE NOT EXISTS (SELECT 1 FROM user_roles ur WHERE ur.user_id = u.id)
UNION ALL
SELECT '031_fix_admin_cms_permissions', 'CMS permissions granted to the admin role (of 13)', count(*)
FROM role_permissions rp
JOIN roles r ON r.id = rp.role_id
JOIN permissions p ON p.id = rp.permission_id
WHERE r.name = 'admin'
  AND p.name IN (
    'cms.pages.create', 'cms.pages.read', 'cms.pages.update',
    'cms.pages.delete', 'cms.pages.publish',
    'cms.blocks.create', 'cms.blocks.read', 'cms.blocks.update', 'cms.blocks.delete',
    'cms.media.upload', 'cms.media.delete',
    'cms.settings.read', 'cms.settings.update');

ROLLBACK;
