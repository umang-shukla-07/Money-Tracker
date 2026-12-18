-- ==============================================================================
-- Migration 001: Align review_status constraint & category seeds (Task A3)
-- Safe to run on an existing Supabase project where tables were already created.
-- Preserves 'auto' as a distinct status (does NOT convert 'auto' to 'confirmed').
-- ==============================================================================

-- 1. Normalize any legacy/outdated review_status values before updating constraint
UPDATE transactions
SET review_status = CASE
    WHEN LOWER(TRIM(review_status)) IN ('auto', 'confirmed', 'needs_review', 'flagged')
        THEN LOWER(TRIM(review_status))
    WHEN LOWER(TRIM(review_status)) IN ('auto_categorized', 'automatic')
        THEN 'auto'
    WHEN LOWER(TRIM(review_status)) IN ('approved', 'verified', 'manual')
        THEN 'confirmed'
    WHEN LOWER(TRIM(review_status)) IN ('flag', 'suspicious')
        THEN 'flagged'
    ELSE 'needs_review'
END
WHERE review_status IS NULL
   OR review_status NOT IN ('auto', 'confirmed', 'needs_review', 'flagged');

-- 2. Replace old CHECK constraint with canonical status set and 'auto' default
ALTER TABLE transactions
    DROP CONSTRAINT IF EXISTS transactions_review_status_check;

ALTER TABLE transactions
    ALTER COLUMN review_status SET DEFAULT 'auto';

ALTER TABLE transactions
    ADD CONSTRAINT transactions_review_status_check
    CHECK (review_status IN ('auto', 'confirmed', 'needs_review', 'flagged'));

-- 3. Ensure cat_income exists for Salary & Income categorization alignment
INSERT INTO categories (id, name, icon, color, is_system, description)
VALUES (
    'cat_income',
    'Salary & Income',
    'account_balance_wallet',
    '#00F0FF',
    true,
    'Monthly payroll, freelance earnings, interest credits'
)
ON CONFLICT DO NOTHING;

