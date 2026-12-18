-- ==============================================================================
-- Migration 005: Add transaction source column ('statement', 'manual', 'sms')
-- Preserves existing rows with default 'statement'.
-- ==============================================================================

ALTER TABLE public.transactions
    ADD COLUMN IF NOT EXISTS source TEXT NOT NULL DEFAULT 'statement';

ALTER TABLE public.transactions
    DROP CONSTRAINT IF EXISTS transactions_source_check;

ALTER TABLE public.transactions
    ADD CONSTRAINT transactions_source_check
    CHECK (source IN ('statement', 'manual', 'sms'));

