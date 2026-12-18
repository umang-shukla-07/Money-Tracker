-- ==============================================================================
-- Migration 003: Add fingerprint & bank_reference for user-scoped deduplication
-- (Task A5)
-- Preserves all existing primary key transaction IDs and relationships.
-- ==============================================================================

ALTER TABLE transactions
    ADD COLUMN IF NOT EXISTS fingerprint TEXT,
    ADD COLUMN IF NOT EXISTS bank_reference TEXT;

-- Backfill fingerprint from legacy hash without altering existing IDs
UPDATE transactions
SET fingerprint = hash
WHERE fingerprint IS NULL;

-- Drop any global unique hash constraint if present so multi-user accounts never collide
ALTER TABLE transactions
    DROP CONSTRAINT IF EXISTS transactions_hash_key;

-- Scoped performance & duplicate-lookup indexes per user
CREATE INDEX IF NOT EXISTS idx_transactions_user_fingerprint
    ON transactions(user_id, fingerprint);

CREATE INDEX IF NOT EXISTS idx_transactions_user_bank_ref
    ON transactions(user_id, bank_reference);

