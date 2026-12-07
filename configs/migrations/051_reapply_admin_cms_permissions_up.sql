-- Migration 051: Re-apply admin CMS permissions (UP)
--
-- Follow-up for 031_fix_admin_cms_permissions_up.sql, which shares its number
-- with 031_migrate_admins_to_rbac_up.sql. scripts/run-migrations.sh records
-- migrations by number only, and production recorded 031 when the RBAC
-- migration shipped (Feb 2026), so the CMS fix added on 2026-03-05 was skipped
-- as "already applied". The admin role has therefore lacked cms.* permissions;
-- only users with the legacy is_admin flag got through, via the bypass in
-- RequirePermission.
--
-- Same grants as 031_fix_admin_cms_permissions. Idempotent: rows that already
-- exist are left alone, so databases where 031 did run see no change.

INSERT INTO role_permissions (role_id, permission_id)
SELECT r.id, p.id
FROM roles r
CROSS JOIN permissions p
WHERE r.name = 'admin'
  AND p.name IN (
    'cms.pages.create', 'cms.pages.read', 'cms.pages.update',
    'cms.pages.delete', 'cms.pages.publish',
    'cms.blocks.create', 'cms.blocks.read', 'cms.blocks.update', 'cms.blocks.delete',
    'cms.media.upload', 'cms.media.delete',
    'cms.settings.read', 'cms.settings.update'
  )
ON CONFLICT (role_id, permission_id) DO NOTHING;
