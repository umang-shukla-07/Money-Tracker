-- ==============================================================================
-- LedgerLens Supabase Database Schema
-- Multi-user local-first synchronization with Row-Level Security (RLS)
-- ==============================================================================

-- 1. CATEGORIES TABLE
CREATE TABLE IF NOT EXISTS categories (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL UNIQUE,
    icon TEXT NOT NULL,
    color TEXT NOT NULL,
    is_system BOOLEAN NOT NULL DEFAULT false,
    description TEXT,
    user_id UUID REFERENCES auth.users(id) ON DELETE CASCADE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now())
);

-- 2. MERCHANT RULES TABLE (Heuristic engine overrides)
CREATE TABLE IF NOT EXISTS merchant_rules (
    id TEXT PRIMARY KEY,
    pattern TEXT NOT NULL,
    merchant_name TEXT NOT NULL,
    category_name TEXT NOT NULL,
    is_regex BOOLEAN NOT NULL DEFAULT false,
    priority INTEGER NOT NULL DEFAULT 0,
    user_id UUID REFERENCES auth.users(id) ON DELETE CASCADE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now())
);

-- 2B. IMPORT BATCHES TABLE (Created before transactions for FK safety)
CREATE TABLE IF NOT EXISTS import_batches (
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

-- 3. TRANSACTIONS TABLE
CREATE TABLE IF NOT EXISTS transactions (
    id TEXT PRIMARY KEY,
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    date TEXT NOT NULL,
    tx_time TEXT,
    amount BIGINT NOT NULL, -- Stored as integer paise (₹1.00 = 100 paise)
    direction TEXT NOT NULL CHECK (direction IN ('credit', 'debit')),
    raw_description TEXT NOT NULL,
    clean_merchant_name TEXT NOT NULL,
    category_name TEXT NOT NULL,
    category_id TEXT REFERENCES categories(id) ON DELETE SET NULL,
    confidence DOUBLE PRECISION NOT NULL DEFAULT 1.0,
    review_status TEXT NOT NULL DEFAULT 'auto' CHECK (review_status IN ('auto', 'confirmed', 'needs_review', 'flagged')),
    payment_status TEXT NOT NULL DEFAULT 'unknown' CHECK (payment_status IN ('success', 'failed', 'pending', 'unknown')),
    purpose TEXT NOT NULL DEFAULT 'ordinary' CHECK (purpose IN ('ordinary', 'loan', 'repayment', 'shared_expense', 'gift', 'refund')),
    import_batch_id TEXT REFERENCES import_batches(id) ON DELETE SET NULL,
    hash TEXT NOT NULL,
    fingerprint TEXT,
    bank_reference TEXT,
    balance BIGINT,
    bank_format TEXT,
    source TEXT NOT NULL DEFAULT 'statement' CHECK (source IN ('statement', 'manual', 'sms')),
    notes TEXT,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    deleted BOOLEAN NOT NULL DEFAULT false,
    created_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now())
);

-- 4. PERFORMANCE & SYNC INDEXES
CREATE INDEX IF NOT EXISTS idx_categories_user_id
    ON categories(user_id);

CREATE INDEX IF NOT EXISTS idx_merchant_rules_user_id
    ON merchant_rules(user_id);

CREATE INDEX IF NOT EXISTS idx_transactions_category_id
    ON transactions(category_id);

CREATE INDEX IF NOT EXISTS idx_transactions_user_updated 
    ON transactions(user_id, updated_at DESC);

CREATE INDEX IF NOT EXISTS idx_transactions_user_hash 
    ON transactions(user_id, hash);

CREATE INDEX IF NOT EXISTS idx_transactions_user_fingerprint
    ON transactions(user_id, fingerprint);

CREATE INDEX IF NOT EXISTS idx_transactions_user_bank_ref
    ON transactions(user_id, bank_reference);

CREATE INDEX IF NOT EXISTS idx_transactions_user_date 
    ON transactions(user_id, date DESC);

CREATE INDEX IF NOT EXISTS idx_transactions_user_import_batch
    ON transactions(user_id, import_batch_id);

CREATE INDEX IF NOT EXISTS idx_transactions_user_purpose
    ON transactions(user_id, purpose);

-- 5. ROW LEVEL SECURITY (RLS) CONFIGURATION
-- Strict data isolation: each sibling can only read and mutate their own records

ALTER TABLE transactions ENABLE ROW LEVEL SECURITY;
ALTER TABLE categories ENABLE ROW LEVEL SECURITY;
ALTER TABLE merchant_rules ENABLE ROW LEVEL SECURITY;

-- Transactions Policies (Strict per-user isolation)
DROP POLICY IF EXISTS "User transactions isolation" ON transactions;
CREATE POLICY "User transactions isolation"
    ON transactions
    FOR ALL
    TO authenticated
    USING (user_id IS NOT NULL AND (select auth.uid()) = user_id)
    WITH CHECK (user_id IS NOT NULL AND (select auth.uid()) = user_id);

-- Categories Policies (System defaults readable by authenticated users, mutations strictly scoped to owner)
DROP POLICY IF EXISTS "Read categories policy" ON categories;
CREATE POLICY "Read categories policy"
    ON categories
    FOR SELECT
    TO authenticated
    USING (user_id IS NULL OR (select auth.uid()) = user_id);

DROP POLICY IF EXISTS "Manage user categories" ON categories;
DROP POLICY IF EXISTS "Insert user categories" ON categories;
DROP POLICY IF EXISTS "Update user categories" ON categories;
DROP POLICY IF EXISTS "Delete user categories" ON categories;

CREATE POLICY "Insert user categories"
    ON categories
    FOR INSERT
    TO authenticated
    WITH CHECK (user_id IS NOT NULL AND (select auth.uid()) = user_id);

CREATE POLICY "Update user categories"
    ON categories
    FOR UPDATE
    TO authenticated
    USING (user_id IS NOT NULL AND (select auth.uid()) = user_id)
    WITH CHECK (user_id IS NOT NULL AND (select auth.uid()) = user_id);

CREATE POLICY "Delete user categories"
    ON categories
    FOR DELETE
    TO authenticated
    USING (user_id IS NOT NULL AND (select auth.uid()) = user_id);

-- Merchant Rules Policies (System defaults readable by authenticated users, mutations strictly scoped to owner)
DROP POLICY IF EXISTS "Read merchant rules policy" ON merchant_rules;
CREATE POLICY "Read merchant rules policy"
    ON merchant_rules
    FOR SELECT
    TO authenticated
    USING (user_id IS NULL OR (select auth.uid()) = user_id);

DROP POLICY IF EXISTS "Manage user merchant rules" ON merchant_rules;
DROP POLICY IF EXISTS "Insert user merchant rules" ON merchant_rules;
DROP POLICY IF EXISTS "Update user merchant rules" ON merchant_rules;
DROP POLICY IF EXISTS "Delete user merchant rules" ON merchant_rules;

CREATE POLICY "Insert user merchant rules"
    ON merchant_rules
    FOR INSERT
    TO authenticated
    WITH CHECK (user_id IS NOT NULL AND (select auth.uid()) = user_id);

CREATE POLICY "Update user merchant rules"
    ON merchant_rules
    FOR UPDATE
    TO authenticated
    USING (user_id IS NOT NULL AND (select auth.uid()) = user_id)
    WITH CHECK (user_id IS NOT NULL AND (select auth.uid()) = user_id);

CREATE POLICY "Delete user merchant rules"
    ON merchant_rules
    FOR DELETE
    TO authenticated
    USING (user_id IS NOT NULL AND (select auth.uid()) = user_id);

-- 6. SYSTEM DEFAULT CATEGORIES SEED DATA
INSERT INTO categories (id, name, icon, color, is_system, description)
VALUES
    ('cat_food', 'Food & Dining', 'restaurant', '#FF6B6B', true, 'Restaurants, cafes, food delivery (Swiggy, Zomato)'),
    ('cat_groceries', 'Groceries', 'shopping_basket', '#4ECDC4', true, 'Supermarkets, quick-commerce (Blinkit, Instamart, Zepto)'),
    ('cat_shopping', 'Shopping', 'shopping_bag', '#FFE66D', true, 'Ecommerce (Amazon, Flipkart, Myntra) & retail stores'),
    ('cat_transport', 'Transportation', 'directions_car', '#1A535C', true, 'Ride-hailing (Uber, Ola, Rapido), metro, fuel'),
    ('cat_bills', 'Bills & Utilities', 'receipt_long', '#F7FFF7', true, 'Electricity, broadband, mobile recharges, rent'),
    ('cat_investments', 'Investments & SIP', 'trending_up', '#70C1B3', true, 'Mutual fund SIPs (Zerodha, Groww), stocks, PPF'),
    ('cat_entertainment', 'Entertainment', 'movie', '#247BA0', true, 'OTT subscriptions (Netflix, Spotify, Prime), movies'),
    ('cat_travel', 'Travel', 'flight', '#E0A96D', true, 'Flights, trains (IRCTC), hotels, vacations'),
    ('cat_income', 'Salary & Income', 'account_balance_wallet', '#00F0FF', true, 'Monthly payroll, freelance earnings, interest credits'),
    ('cat_other', 'Other', 'more_horiz', '#A0AEC0', true, 'Unclassified and miscellaneous transactions')
ON CONFLICT DO NOTHING;


-- 7. PEOPLE & SHARED EXPENSES TABLES (Multi-User Isolated with RLS)
CREATE TABLE IF NOT EXISTS people (
    id TEXT PRIMARY KEY,
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    name TEXT NOT NULL,
    phone TEXT,
    notes TEXT,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    deleted BOOLEAN NOT NULL DEFAULT false
);

CREATE TABLE IF NOT EXISTS person_debts (
    id TEXT PRIMARY KEY,
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    person_id TEXT NOT NULL REFERENCES people(id) ON DELETE CASCADE,
    direction TEXT NOT NULL CHECK (direction IN ('lent', 'borrowed')),
    principal_amount BIGINT NOT NULL CHECK (principal_amount > 0),
    paid_amount BIGINT NOT NULL DEFAULT 0 CHECK (paid_amount >= 0),
    date TEXT NOT NULL,
    reason TEXT,
    due_date TEXT,
    notes TEXT,
    linked_transaction_id TEXT REFERENCES transactions(id) ON DELETE SET NULL,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    deleted BOOLEAN NOT NULL DEFAULT false
);

CREATE TABLE IF NOT EXISTS expense_groups (
    id TEXT PRIMARY KEY,
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    name TEXT NOT NULL,
    description TEXT,
    is_collaborative BOOLEAN NOT NULL DEFAULT false,
    invite_code TEXT,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    deleted BOOLEAN NOT NULL DEFAULT false
);

CREATE TABLE IF NOT EXISTS group_members (
    id TEXT PRIMARY KEY,
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    group_id TEXT NOT NULL REFERENCES expense_groups(id) ON DELETE CASCADE,
    person_id TEXT REFERENCES people(id) ON DELETE SET NULL,
    display_name TEXT NOT NULL,
    is_self BOOLEAN NOT NULL DEFAULT false,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    deleted BOOLEAN NOT NULL DEFAULT false
);

CREATE TABLE IF NOT EXISTS group_expenses (
    id TEXT PRIMARY KEY,
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    group_id TEXT NOT NULL REFERENCES expense_groups(id) ON DELETE CASCADE,
    title TEXT NOT NULL,
    total_amount BIGINT NOT NULL CHECK (total_amount > 0),
    paid_by_member_id TEXT NOT NULL,
    paid_by_is_self BOOLEAN NOT NULL DEFAULT true,
    split_mode TEXT NOT NULL DEFAULT 'equal' CHECK (split_mode IN ('equal', 'custom', 'percentage')),
    category_name TEXT NOT NULL DEFAULT 'Food & Dining',
    date TEXT NOT NULL,
    notes TEXT,
    linked_transaction_id TEXT REFERENCES transactions(id) ON DELETE SET NULL,
    idempotency_key TEXT,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    deleted BOOLEAN NOT NULL DEFAULT false
);

CREATE TABLE IF NOT EXISTS transaction_refund_links (
    id TEXT PRIMARY KEY,
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    refund_transaction_id TEXT NOT NULL REFERENCES transactions(id) ON DELETE CASCADE,
    original_transaction_id TEXT NOT NULL REFERENCES transactions(id) ON DELETE CASCADE,
    refund_amount BIGINT NOT NULL CHECK (refund_amount > 0),
    status TEXT NOT NULL DEFAULT 'suggested' CHECK (status IN ('suggested', 'confirmed', 'rejected')),
    match_basis TEXT,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    deleted BOOLEAN NOT NULL DEFAULT false
);

CREATE TABLE IF NOT EXISTS group_collaborators (
    id TEXT PRIMARY KEY,
    group_id TEXT NOT NULL REFERENCES expense_groups(id) ON DELETE CASCADE,
    owner_user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    member_user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    role TEXT NOT NULL DEFAULT 'member' CHECK (role IN ('owner', 'member')),
    status TEXT NOT NULL DEFAULT 'invited' CHECK (status IN ('invited', 'active', 'removed')),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    deleted BOOLEAN NOT NULL DEFAULT false,
    UNIQUE (group_id, member_user_id)
);

CREATE TABLE IF NOT EXISTS group_expense_splits (
    id TEXT PRIMARY KEY,
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    expense_id TEXT NOT NULL REFERENCES group_expenses(id) ON DELETE CASCADE,
    group_id TEXT NOT NULL REFERENCES expense_groups(id) ON DELETE CASCADE,
    member_id TEXT NOT NULL REFERENCES group_members(id) ON DELETE CASCADE,
    person_id TEXT REFERENCES people(id) ON DELETE SET NULL,
    member_name TEXT NOT NULL,
    is_self BOOLEAN NOT NULL DEFAULT false,
    share_amount BIGINT NOT NULL CHECK (share_amount >= 0),
    paid_amount BIGINT NOT NULL DEFAULT 0 CHECK (paid_amount >= 0),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    deleted BOOLEAN NOT NULL DEFAULT false
);

CREATE TABLE IF NOT EXISTS debt_repayments (
    id TEXT PRIMARY KEY,
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    person_id TEXT NOT NULL REFERENCES people(id) ON DELETE CASCADE,
    debt_id TEXT REFERENCES person_debts(id) ON DELETE CASCADE,
    group_split_id TEXT REFERENCES group_expense_splits(id) ON DELETE CASCADE,
    amount BIGINT NOT NULL CHECK (amount > 0),
    direction TEXT NOT NULL CHECK (direction IN ('received', 'paid')),
    date TEXT NOT NULL,
    notes TEXT,
    linked_transaction_id TEXT REFERENCES transactions(id) ON DELETE SET NULL,
    idempotency_key TEXT,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    deleted BOOLEAN NOT NULL DEFAULT false
);

CREATE TABLE IF NOT EXISTS transaction_refund_links (
    id TEXT PRIMARY KEY,
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    refund_transaction_id TEXT NOT NULL REFERENCES transactions(id) ON DELETE CASCADE,
    original_transaction_id TEXT NOT NULL REFERENCES transactions(id) ON DELETE CASCADE,
    refund_amount BIGINT NOT NULL CHECK (refund_amount > 0),
    status TEXT NOT NULL DEFAULT 'suggested' CHECK (status IN ('suggested', 'confirmed', 'rejected')),
    match_basis TEXT,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    deleted BOOLEAN NOT NULL DEFAULT false
);

CREATE TABLE IF NOT EXISTS group_collaborators (
    id TEXT PRIMARY KEY,
    group_id TEXT NOT NULL REFERENCES expense_groups(id) ON DELETE CASCADE,
    owner_user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    member_user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    role TEXT NOT NULL DEFAULT 'member' CHECK (role IN ('owner', 'member')),
    status TEXT NOT NULL DEFAULT 'invited' CHECK (status IN ('invited', 'active', 'removed')),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    deleted BOOLEAN NOT NULL DEFAULT false,
    UNIQUE (group_id, member_user_id)
);

CREATE TABLE IF NOT EXISTS person_identifiers (
    id TEXT PRIMARY KEY,
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    person_id TEXT NOT NULL REFERENCES people(id) ON DELETE CASCADE,
    identifier_type TEXT NOT NULL CHECK (identifier_type IN ('upi_id', 'phone', 'account_ref', 'alias')),
    identifier_value TEXT NOT NULL,
    confirmed BOOLEAN NOT NULL DEFAULT true,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    deleted BOOLEAN NOT NULL DEFAULT false
);

CREATE TABLE IF NOT EXISTS transaction_person_links (
    id TEXT PRIMARY KEY,
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    transaction_id TEXT NOT NULL REFERENCES transactions(id) ON DELETE CASCADE,
    person_id TEXT NOT NULL REFERENCES people(id) ON DELETE CASCADE,
    confidence DOUBLE PRECISION NOT NULL DEFAULT 1.0,
    match_basis TEXT,
    status TEXT NOT NULL DEFAULT 'suggested' CHECK (status IN ('suggested', 'confirmed', 'rejected')),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    deleted BOOLEAN NOT NULL DEFAULT false
);

CREATE INDEX IF NOT EXISTS idx_import_batches_user_updated ON import_batches(user_id, updated_at DESC);
CREATE INDEX IF NOT EXISTS idx_people_user_updated ON people(user_id, updated_at DESC);
CREATE INDEX IF NOT EXISTS idx_person_identifiers_user_updated ON person_identifiers(user_id, updated_at DESC);
CREATE INDEX IF NOT EXISTS idx_person_identifiers_person_id ON person_identifiers(person_id);
CREATE INDEX IF NOT EXISTS idx_person_identifiers_lookup ON person_identifiers(user_id, identifier_type, identifier_value);
CREATE INDEX IF NOT EXISTS idx_tx_person_links_user_updated ON transaction_person_links(user_id, updated_at DESC);
CREATE INDEX IF NOT EXISTS idx_tx_person_links_tx_id ON transaction_person_links(transaction_id);
CREATE INDEX IF NOT EXISTS idx_tx_person_links_person_id ON transaction_person_links(person_id);
CREATE INDEX IF NOT EXISTS idx_person_debts_user_updated ON person_debts(user_id, updated_at DESC);
CREATE INDEX IF NOT EXISTS idx_person_debts_person_id ON person_debts(person_id);
CREATE INDEX IF NOT EXISTS idx_person_debts_linked_tx ON person_debts(linked_transaction_id);
CREATE INDEX IF NOT EXISTS idx_expense_groups_user_updated ON expense_groups(user_id, updated_at DESC);
CREATE INDEX IF NOT EXISTS idx_group_members_user_updated ON group_members(user_id, updated_at DESC);
CREATE INDEX IF NOT EXISTS idx_group_members_group_id ON group_members(group_id);
CREATE INDEX IF NOT EXISTS idx_group_members_person_id ON group_members(person_id);
CREATE INDEX IF NOT EXISTS idx_group_expenses_user_updated ON group_expenses(user_id, updated_at DESC);
CREATE INDEX IF NOT EXISTS idx_group_expenses_group_id ON group_expenses(group_id);
CREATE INDEX IF NOT EXISTS idx_group_expenses_linked_tx ON group_expenses(linked_transaction_id);
CREATE INDEX IF NOT EXISTS idx_group_splits_user_updated ON group_expense_splits(user_id, updated_at DESC);
CREATE INDEX IF NOT EXISTS idx_group_splits_expense_id ON group_expense_splits(expense_id);
CREATE INDEX IF NOT EXISTS idx_group_splits_group_id ON group_expense_splits(group_id);
CREATE INDEX IF NOT EXISTS idx_group_splits_member_id ON group_expense_splits(member_id);
CREATE INDEX IF NOT EXISTS idx_group_splits_person_id ON group_expense_splits(person_id);
CREATE INDEX IF NOT EXISTS idx_debt_repayments_user_updated ON debt_repayments(user_id, updated_at DESC);
CREATE INDEX IF NOT EXISTS idx_debt_repayments_person_id ON debt_repayments(person_id);
CREATE INDEX IF NOT EXISTS idx_debt_repayments_debt_id ON debt_repayments(debt_id);
CREATE INDEX IF NOT EXISTS idx_debt_repayments_group_split_id ON debt_repayments(group_split_id);
CREATE INDEX IF NOT EXISTS idx_debt_repayments_linked_tx ON debt_repayments(linked_transaction_id);
CREATE UNIQUE INDEX IF NOT EXISTS idx_repayments_user_idempotency ON debt_repayments(user_id, idempotency_key) WHERE idempotency_key IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_refund_links_user_updated ON transaction_refund_links(user_id, updated_at DESC);
CREATE INDEX IF NOT EXISTS idx_refund_links_refund_tx ON transaction_refund_links(refund_transaction_id);
CREATE INDEX IF NOT EXISTS idx_group_collaborators_member ON group_collaborators(member_user_id, group_id);

DO $$
DECLARE
    tbl TEXT;
BEGIN
    FOREACH tbl IN ARRAY ARRAY[
        'import_batches',
        'transaction_refund_links',
        'people',
        'person_identifiers',
        'transaction_person_links',
        'person_debts',
        'expense_groups',
        'group_members',
        'group_expenses',
        'group_expense_splits',
        'debt_repayments'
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

ALTER TABLE public.group_collaborators ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Collaborative group member isolation" ON public.group_collaborators;
CREATE POLICY "Collaborative group member isolation"
    ON public.group_collaborators
    FOR ALL
    TO authenticated
    USING ((select auth.uid()) = owner_user_id OR (select auth.uid()) = member_user_id)
    WITH CHECK ((select auth.uid()) = owner_user_id OR (select auth.uid()) = member_user_id);
