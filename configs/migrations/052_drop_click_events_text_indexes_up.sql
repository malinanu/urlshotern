-- Migration 052: Drop the B-tree indexes on click_events.user_agent and
-- click_events.referrer (UP)
--
-- 003_performance_optimization created
--   idx_click_events_user_agent ON click_events(short_code, user_agent)
--   idx_click_events_referrer   ON click_events(short_code, referrer)
-- Both columns hold the client's raw User-Agent and Referer headers. A B-tree
-- entry must fit in 2704 bytes, so a click whose header is longer fails to
-- insert ("index row size ... exceeds btree version 4 maximum 2704") and is
-- lost. Anyone can send such a header.
--
-- No query filters, groups or sorts click_events by these columns, so the
-- indexes only cost writes. They are dropped, not replaced.
--
-- DROP INDEX CONCURRENTLY cannot run inside a transaction block. The runners
-- apply this file with `psql -f` and no --single-transaction, so each statement
-- commits on its own. Do not add BEGIN/COMMIT to this file.
--
-- IF EXISTS: a database may lack either index (003 partly failed on databases
-- built while the runner ignored SQL errors), and it makes the file safe to run
-- again. An INVALID index left by a failed CREATE INDEX CONCURRENTLY is dropped
-- the same way.

DROP INDEX CONCURRENTLY IF EXISTS idx_click_events_user_agent;
DROP INDEX CONCURRENTLY IF EXISTS idx_click_events_referrer;
