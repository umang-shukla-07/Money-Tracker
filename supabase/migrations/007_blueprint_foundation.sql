-- ==============================================================================
-- Migration 007: Blueprint Stage A Foundation & Accounting
-- Adds: import_batches, person_identifiers, transaction_person_links,
--       transactions classification/status/time/batch columns,
--       person_debts & debt_repayments transaction links,
--       and 'percentage' split mode on group_expenses.
-- ==============================================================================

-- 1. IMPORT BATCHES
CREATE TABLE IF NOT EXISTS public.import_batches (
    id TEXT PRIMARY KEY,
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    file_name TEXT NOT NULL,
    file_type TEXT NOT NULL,
    bank_format TEXT,
    source TEXT NOT NULL DEFAULT 'statement' CHECK (source IN ('statement', 'manual', 'sms')),
    imported_count INTEGER NOT NULL DEFAULT 0,
    duplicate_count INTEGER NOT NULL DEFAULT 0,
    review_count INTEGER NOT NULL DEFAULT 0,
    imported_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    deleted BOOLEAN NOT NULL DEFAULT false
);

-- 2. TRANSACTIONS FOUNDATION COLUMNS
ALTER TABLE public.transactions
    ADD COLUMN IF NOT EXISTS tx_time TEXT,
    ADD COLUMN IF NOT EXISTS payment_status TEXT NOT NULL DEFAULT 'unknown'
        CHECK (payment_status IN ('success', 'failed', 'pending', 'unknown')),
    ADD COLUMN IF NOT EXISTS purpose TEXT NOT NULL DEFAULT 'ordinary'
        CHECK (purpose IN ('ordinary', 'loan', 'repayment', 'shared_expense', 'gift', 'refund')),
    ADD COLUMN IF NOT EXISTS import_batch_id TEXT REFERENCES public.import_batches(id) ON DELETE SET NULL;

-- 3. TRANSACTION LINKS ON DEBTS & REPAYMENTS
ALTER TABLE public.person_debts
    ADD COLUMN IF NOT EXISTS linked_transaction_id TEXT REFERENCES public.transactions(id) ON DELETE SET NULL;

ALTER TABLE public.debt_repayments
    ADD COLUMN IF NOT EXISTS linked_transaction_id TEXT REFERENCES public.transactions(id) ON DELETE SET NULL;

-- 4. ALLOW 'percentage' SPLIT MODE ON GROUP EXPENSES
ALTER TABLE public.group_expenses
    DROP CONSTRAINT IF EXISTS group_expenses_split_mode_check;
ALTER TABLE public.group_expenses
    ADD CONSTRAINT group_expenses_split_mode_check
    CHECK (split_mode IN ('equal', 'custom', 'percentage'));

-- 5. PERSON IDENTIFIERS (Verified handles/aliases only for deterministic attribution)
CREATE TABLE IF NOT EXISTS public.person_identifiers (
    id TEXT PRIMARY KEY,
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    person_id TEXT NOT NULL REFERENCES public.people(id) ON DELETE CASCADE,
    identifier_type TEXT NOT NULL CHECK (identifier_type IN ('upi_id', 'phone', 'account_ref', 'alias')),
    identifier_value TEXT NOT NULL,
    confirmed BOOLEAN NOT NULL DEFAULT true,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    deleted BOOLEAN NOT NULL DEFAULT false
);

-- 6. TRANSACTION-PERSON LINKS (Tracks 'suggested' vs 'confirmed' vs 'rejected')
CREATE TABLE IF NOT EXISTS public.transaction_person_links (
    id TEXT PRIMARY KEY,
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    transaction_id TEXT NOT NULL REFERENCES public.transactions(id) ON DELETE CASCADE,
    person_id TEXT NOT NULL REFERENCES public.people(id) ON DELETE CASCADE,
    confidence DOUBLE PRECISION NOT NULL DEFAULT 1.0,
    match_basis TEXT,
    status TEXT NOT NULL DEFAULT 'suggested' CHECK (status IN ('suggested', 'confirmed', 'rejected')),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    deleted BOOLEAN NOT NULL DEFAULT false
);

-- 7. INDEXES
CREATE INDEX IF NOT EXISTS idx_transactions_user_import_batch
    ON public.transactions(user_id, import_batch_id);
CREATE INDEX IF NOT EXISTS idx_transactions_user_purpose
    ON public.transactions(user_id, purpose);
CREATE INDEX IF NOT EXISTS idx_import_batches_user_updated
    ON public.import_batches(user_id, updated_at DESC);
CREATE INDEX IF NOT EXISTS idx_person_identifiers_user_updated
    ON public.person_identifiers(user_id, updated_at DESC);
CREATE INDEX IF NOT EXISTS idx_person_identifiers_person_id
    ON public.person_identifiers(person_id);
CREATE INDEX IF NOT EXISTS idx_person_identifiers_lookup
    ON public.person_identifiers(user_id, identifier_type, identifier_value);
CREATE INDEX IF NOT EXISTS idx_tx_person_links_user_updated
    ON public.transaction_person_links(user_id, updated_at DESC);
CREATE INDEX IF NOT EXISTS idx_tx_person_links_tx_id
    ON public.transaction_person_links(transaction_id);
CREATE INDEX IF NOT EXISTS idx_tx_person_links_person_id
    ON public.transaction_person_links(person_id);
CREATE INDEX IF NOT EXISTS idx_person_debts_linked_tx
    ON public.person_debts(linked_transaction_id);
CREATE INDEX IF NOT EXISTS idx_debt_repayments_linked_tx
    ON public.debt_repayments(linked_transaction_id);

-- 8. STRICT MULTI-USER RLS ISOLATION
DO $$
DECLARE
    tbl TEXT;
BEGIN
    FOREACH tbl IN ARRAY ARRAY[
        'import_batches',
        'person_identifiers',
        'transaction_person_links'
    ]
    LOOP
        EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY;', tbl);
        EXECUTE format('DROP POLICY IF EXISTS "User %s isolation" ON public.%I;', tbl, tbl);
        EXECUTE format(
            'CREATE POLICY "User %s isolation" ON public.%I FOR ALL TO authenticated USING (user_id IS NOT NULL AND (select auth.uid()) = user_id) WITH CHECK (user_id IS NOT NULL AND (select auth.uid()) = user_id);',
            tbl,
            tbl
        );
    END LOOP;
END $$;

