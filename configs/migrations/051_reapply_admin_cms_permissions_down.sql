-- Migration 051: Re-apply admin CMS permissions (DOWN)
--
-- Intentionally does nothing. 051 only adds grants that 031 was meant to make,
-- and it cannot tell its own rows from rows 031 created on databases where 031
-- did run, so deleting here could take access away that 031 granted. To revoke
-- the admin role's CMS permissions, run 031_fix_admin_cms_permissions_down.sql.
SELECT 1;
