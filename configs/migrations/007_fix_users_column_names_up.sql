-- Migration: Fix users table column names for consistency
-- Description: Renames columns to match application expectations
-- The application code expects 'email_verified' and 'phone_verified'
-- but the database has 'is_email_verified' and 'is_phone_verified'
-- Author: Claude Code
-- Date: 2025-12-23

-- Rename is_email_verified to email_verified, and is_phone_verified to
-- phone_verified, where the old names exist. configs/database.sql and the
-- app's own users table already use the new names, so a new database skips
-- the renames (guard added 2026-12-07; 007 is recorded on every existing
-- database, so this file does not run there again).
DO $$
DECLARE
    r RECORD;
BEGIN
    FOR r IN SELECT * FROM (VALUES
        ('is_email_verified', 'email_verified'),
        ('is_phone_verified', 'phone_verified')
    ) AS t(old_name, new_name)
    LOOP
        IF EXISTS (SELECT 1 FROM information_schema.columns
                   WHERE table_schema = current_schema() AND table_name = 'users' AND column_name = r.old_name)
           AND NOT EXISTS (SELECT 1 FROM information_schema.columns
                   WHERE table_schema = current_schema() AND table_name = 'users' AND column_name = r.new_name) THEN
            EXECUTE format('ALTER TABLE users RENAME COLUMN %I TO %I', r.old_name, r.new_name);
        END IF;
    END LOOP;
END $$;

-- Add comments for documentation
COMMENT ON COLUMN users.email_verified IS 'Whether the user email address has been verified';
COMMENT ON COLUMN users.phone_verified IS 'Whether the user phone number has been verified';
