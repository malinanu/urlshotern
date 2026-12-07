-- Performance optimization migration for URL shortener
-- Creates critical indexes for query optimization
-- Uses CONCURRENTLY to avoid locking tables during index creation
-- This file should be run during low-traffic hours or with manual downtime planning
--
-- Edited 2026-12-07 so that a brand-new database migrates cleanly. Number 003
-- is recorded on every existing database (production included), so this file
-- never runs there again and the edits only affect new databases. See
-- "Migrating a brand-new database" in docs/DATABASE_MIGRATIONS.md.
--   * idx_click_events_recent is gone: NOW() in an index predicate is always
--     rejected ("functions in index predicate must be marked IMMUTABLE").
--   * idx_click_events_referrer and idx_click_events_user_agent are gone:
--     B-tree indexes on unbounded TEXT make a click with a User-Agent or
--     Referer of a few KB fail to insert ("index row size exceeds maximum").
--   * The analytics-table indexes are skipped when those tables do not exist
--     yet; on a new database the app creates them after migrations run.

-- ============================================================================
-- CRITICAL INDEXES FOR HIGH-TRAFFIC QUERIES
-- ============================================================================

-- Index for country filtering with time range queries
-- Improves: Country statistics queries, geographic analytics
-- Expected improvement: 30-50% faster country filtering
CREATE INDEX CONCURRENTLY IF NOT EXISTS
    idx_click_events_short_country_time
    ON click_events(short_code, country_code, clicked_at DESC)
    WHERE country_code IS NOT NULL;

-- Index for user dashboard queries
-- Improves: Getting URLs created by a user with recent first
-- Expected improvement: 40-60% faster user dashboard loading
CREATE INDEX CONCURRENTLY IF NOT EXISTS
    idx_url_mappings_user_created
    ON url_mappings(user_id, created_at DESC)
    WHERE is_active = true;

-- Index for IP-based duplicate/fraud detection
-- Improves: Detecting repeated clicks from same IP, bot detection
-- Expected improvement: 20-40% faster fraud detection
CREATE INDEX CONCURRENTLY IF NOT EXISTS
    idx_click_events_ip
    ON click_events(ip_address, clicked_at DESC);

-- Index for domain-based lookups
-- Improves: Custom domain functionality queries
-- Expected improvement: 50% faster custom domain queries
CREATE INDEX CONCURRENTLY IF NOT EXISTS
    idx_url_mappings_domain_active
    ON url_mappings(custom_domain, is_active)
    WHERE custom_domain IS NOT NULL;

-- (idx_click_events_recent, idx_click_events_referrer and
-- idx_click_events_user_agent were removed; see the header.)

-- Index for team-based queries
-- Improves: Team dashboard, team analytics
-- Expected improvement: 40-60% faster team queries
CREATE INDEX CONCURRENTLY IF NOT EXISTS
    idx_url_mappings_team_active
    ON url_mappings(team_id, created_at DESC)
    WHERE is_active = true AND team_id IS NOT NULL;

-- ============================================================================
-- ANALYTICS TABLE INDEXES
-- ============================================================================

-- geographic_analytics, device_analytics, time_analytics and
-- referrer_analytics are created by the app (internal/storage/postgres.go)
-- after migrations run, so on a new database they do not exist yet. Plain
-- CREATE INDEX, because CONCURRENTLY cannot run inside a DO block; it only
-- matters on a table that already holds data.
DO $$
BEGIN
    -- Geographic analytics filtering (40-60% faster geographic queries)
    IF to_regclass('geographic_analytics') IS NOT NULL THEN
        CREATE INDEX IF NOT EXISTS idx_geographic_analytics_lookup
            ON geographic_analytics(short_code, country_code, created_at DESC);
        ANALYZE geographic_analytics;
    END IF;

    -- Device type analysis (30-50% faster device queries)
    IF to_regclass('device_analytics') IS NOT NULL THEN
        CREATE INDEX IF NOT EXISTS idx_device_analytics_device_type
            ON device_analytics(short_code, device_type, created_at DESC);
        ANALYZE device_analytics;
    END IF;

    -- Heatmap and hourly analytics (40-60% faster time-based queries)
    IF to_regclass('time_analytics') IS NOT NULL THEN
        CREATE INDEX IF NOT EXISTS idx_time_analytics_heatmap
            ON time_analytics(short_code, click_date DESC, hour_of_day);
        ANALYZE time_analytics;
    END IF;

    -- Referrer analytics (30-50% faster referrer analytics)
    IF to_regclass('referrer_analytics') IS NOT NULL THEN
        CREATE INDEX IF NOT EXISTS idx_referrer_analytics_lookup
            ON referrer_analytics(short_code, referrer_domain);
        ANALYZE referrer_analytics;
    END IF;
END $$;

-- ============================================================================
-- STATISTICS UPDATE
-- ============================================================================
-- Update query planner statistics after index creation
-- This allows PostgreSQL to make better query planning decisions

ANALYZE click_events;
ANALYZE url_mappings;
-- (The analytics tables are analyzed in the DO block above, when they exist.)

-- ============================================================================
-- INDEX VERIFICATION QUERIES (for monitoring)
-- ============================================================================
-- Run these queries to verify indexes were created successfully:
--
-- SELECT indexname, tablename, indexdef
-- FROM pg_indexes
-- WHERE tablename IN ('click_events', 'url_mappings', 'geographic_analytics', 'device_analytics', 'time_analytics')
-- AND indexname LIKE 'idx_%'
-- ORDER BY tablename, indexname;
--
-- Check index sizes:
-- SELECT
--     schemaname,
--     tablename,
--     indexname,
--     pg_size_pretty(pg_relation_size(indexrelname::regclass)) as index_size
-- FROM pg_indexes
-- WHERE schemaname = 'public'
-- ORDER BY pg_relation_size(indexrelname::regclass) DESC;
--
-- Check index usage:
-- SELECT
--     schemaname,
--     tablename,
--     indexname,
--     idx_scan,
--     idx_tup_read,
--     idx_tup_fetch
-- FROM pg_stat_user_indexes
-- ORDER BY idx_scan DESC;
-- ============================================================================
