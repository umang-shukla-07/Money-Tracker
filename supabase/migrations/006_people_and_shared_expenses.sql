-- ==============================================================================
-- Migration 006: People & Shared Expenses tables with strict RLS isolation
-- Supports: Personal lending/borrowing, partial repayments, people history,
-- expense groups, equal/custom splits, and personal-vs-shared separation.
-- ==============================================================================

CREATE TABLE IF NOT EXISTS public.people (
    id TEXT PRIMARY KEY,
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    name TEXT NOT NULL,
    phone TEXT,
    notes TEXT,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    deleted BOOLEAN NOT NULL DEFAULT false
);

CREATE TABLE IF NOT EXISTS public.person_debts (
    id TEXT PRIMARY KEY,
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    person_id TEXT NOT NULL REFERENCES public.people(id) ON DELETE CASCADE,
    direction TEXT NOT NULL CHECK (direction IN ('lent', 'borrowed')),
    principal_amount BIGINT NOT NULL CHECK (principal_amount > 0),
    paid_amount BIGINT NOT NULL DEFAULT 0 CHECK (paid_amount >= 0),
    date TEXT NOT NULL,
    reason TEXT,
    due_date TEXT,
    notes TEXT,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    deleted BOOLEAN NOT NULL DEFAULT false
);

CREATE TABLE IF NOT EXISTS public.expense_groups (
    id TEXT PRIMARY KEY,
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    name TEXT NOT NULL,
    description TEXT,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    deleted BOOLEAN NOT NULL DEFAULT false
);

CREATE TABLE IF NOT EXISTS public.group_members (
    id TEXT PRIMARY KEY,
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    group_id TEXT NOT NULL REFERENCES public.expense_groups(id) ON DELETE CASCADE,
    person_id TEXT REFERENCES public.people(id) ON DELETE SET NULL,
    display_name TEXT NOT NULL,
    is_self BOOLEAN NOT NULL DEFAULT false,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    deleted BOOLEAN NOT NULL DEFAULT false
);

CREATE TABLE IF NOT EXISTS public.group_expenses (
    id TEXT PRIMARY KEY,
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    group_id TEXT NOT NULL REFERENCES public.expense_groups(id) ON DELETE CASCADE,
    title TEXT NOT NULL,
    total_amount BIGINT NOT NULL CHECK (total_amount > 0),
    paid_by_member_id TEXT NOT NULL,
    paid_by_is_self BOOLEAN NOT NULL DEFAULT true,
    split_mode TEXT NOT NULL DEFAULT 'equal' CHECK (split_mode IN ('equal', 'custom')),
    category_name TEXT NOT NULL DEFAULT 'Food & Dining',
    date TEXT NOT NULL,
    notes TEXT,
    linked_transaction_id TEXT REFERENCES public.transactions(id) ON DELETE SET NULL,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    deleted BOOLEAN NOT NULL DEFAULT false
);

CREATE TABLE IF NOT EXISTS public.group_expense_splits (
    id TEXT PRIMARY KEY,
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    expense_id TEXT NOT NULL REFERENCES public.group_expenses(id) ON DELETE CASCADE,
    group_id TEXT NOT NULL REFERENCES public.expense_groups(id) ON DELETE CASCADE,
    member_id TEXT NOT NULL REFERENCES public.group_members(id) ON DELETE CASCADE,
    person_id TEXT REFERENCES public.people(id) ON DELETE SET NULL,
    member_name TEXT NOT NULL,
    is_self BOOLEAN NOT NULL DEFAULT false,
    share_amount BIGINT NOT NULL CHECK (share_amount >= 0),
    paid_amount BIGINT NOT NULL DEFAULT 0 CHECK (paid_amount >= 0),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    deleted BOOLEAN NOT NULL DEFAULT false
);

CREATE TABLE IF NOT EXISTS public.debt_repayments (
    id TEXT PRIMARY KEY,
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    person_id TEXT NOT NULL REFERENCES public.people(id) ON DELETE CASCADE,
    debt_id TEXT REFERENCES public.person_debts(id) ON DELETE CASCADE,
    group_split_id TEXT REFERENCES public.group_expense_splits(id) ON DELETE CASCADE,
    amount BIGINT NOT NULL CHECK (amount > 0),
    direction TEXT NOT NULL CHECK (direction IN ('received', 'paid')),
    date TEXT NOT NULL,
    notes TEXT,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    deleted BOOLEAN NOT NULL DEFAULT false
);

-- Performance & FK covering indexes
CREATE INDEX IF NOT EXISTS idx_people_user_updated ON public.people(user_id, updated_at DESC);
CREATE INDEX IF NOT EXISTS idx_person_debts_user_updated ON public.person_debts(user_id, updated_at DESC);
CREATE INDEX IF NOT EXISTS idx_person_debts_person_id ON public.person_debts(person_id);
CREATE INDEX IF NOT EXISTS idx_expense_groups_user_updated ON public.expense_groups(user_id, updated_at DESC);
CREATE INDEX IF NOT EXISTS idx_group_members_user_updated ON public.group_members(user_id, updated_at DESC);
CREATE INDEX IF NOT EXISTS idx_group_members_group_id ON public.group_members(group_id);
CREATE INDEX IF NOT EXISTS idx_group_members_person_id ON public.group_members(person_id);
CREATE INDEX IF NOT EXISTS idx_group_expenses_user_updated ON public.group_expenses(user_id, updated_at DESC);
CREATE INDEX IF NOT EXISTS idx_group_expenses_group_id ON public.group_expenses(group_id);
CREATE INDEX IF NOT EXISTS idx_group_expenses_linked_tx ON public.group_expenses(linked_transaction_id);
CREATE INDEX IF NOT EXISTS idx_group_splits_user_updated ON public.group_expense_splits(user_id, updated_at DESC);
CREATE INDEX IF NOT EXISTS idx_group_splits_expense_id ON public.group_expense_splits(expense_id);
CREATE INDEX IF NOT EXISTS idx_group_splits_group_id ON public.group_expense_splits(group_id);
CREATE INDEX IF NOT EXISTS idx_group_splits_member_id ON public.group_expense_splits(member_id);
CREATE INDEX IF NOT EXISTS idx_group_splits_person_id ON public.group_expense_splits(person_id);
CREATE INDEX IF NOT EXISTS idx_debt_repayments_user_updated ON public.debt_repayments(user_id, updated_at DESC);
CREATE INDEX IF NOT EXISTS idx_debt_repayments_person_id ON public.debt_repayments(person_id);
CREATE INDEX IF NOT EXISTS idx_debt_repayments_debt_id ON public.debt_repayments(debt_id);
CREATE INDEX IF NOT EXISTS idx_debt_repayments_group_split_id ON public.debt_repayments(group_split_id);

-- Strict RLS isolation (using initplan (select auth.uid()) optimization)
DO $$
DECLARE
    tbl TEXT;
BEGIN
    FOREACH tbl IN ARRAY ARRAY[
        'people',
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

