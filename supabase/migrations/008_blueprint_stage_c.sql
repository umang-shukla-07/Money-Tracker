-- ==============================================================================
-- Migration 008: Blueprint Stage C (Reconciliation, Refund Links, Reminders & Collaborative Groups)
-- Adds: transaction_refund_links, idempotency_key on debt_repayments,
--       is_collaborative & invite_code on expense_groups,
--       and group_collaborators table with multi-member RLS foundation.
-- ==============================================================================

-- 1. REFUND / REVERSAL LINKS
CREATE TABLE IF NOT EXISTS public.transaction_refund_links (
    id TEXT PRIMARY KEY,
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    refund_transaction_id TEXT NOT NULL REFERENCES public.transactions(id) ON DELETE CASCADE,
    original_transaction_id TEXT NOT NULL REFERENCES public.transactions(id) ON DELETE CASCADE,
    refund_amount BIGINT NOT NULL CHECK (refund_amount > 0),
    status TEXT NOT NULL DEFAULT 'suggested' CHECK (status IN ('suggested', 'confirmed', 'rejected')),
    match_basis TEXT,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    deleted BOOLEAN NOT NULL DEFAULT false
);

-- 2. IDEMPOTENCY KEY ON DEBT REPAYMENTS
ALTER TABLE public.debt_repayments
    ADD COLUMN IF NOT EXISTS idempotency_key TEXT;

CREATE UNIQUE INDEX IF NOT EXISTS idx_repayments_user_idempotency
    ON public.debt_repayments(user_id, idempotency_key)
    WHERE idempotency_key IS NOT NULL;

-- 3. COLLABORATIVE GROUP SUPPORT COLUMNS & COLLABORATORS TABLE
ALTER TABLE public.expense_groups
    ADD COLUMN IF NOT EXISTS is_collaborative BOOLEAN NOT NULL DEFAULT false,
    ADD COLUMN IF NOT EXISTS invite_code TEXT;

CREATE TABLE IF NOT EXISTS public.group_collaborators (
    id TEXT PRIMARY KEY,
    group_id TEXT NOT NULL REFERENCES public.expense_groups(id) ON DELETE CASCADE,
    owner_user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    member_user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    role TEXT NOT NULL DEFAULT 'member' CHECK (role IN ('owner', 'member')),
    status TEXT NOT NULL DEFAULT 'invited' CHECK (status IN ('invited', 'active', 'removed')),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    deleted BOOLEAN NOT NULL DEFAULT false,
    UNIQUE (group_id, member_user_id)
);

-- 4. INDEXES
CREATE INDEX IF NOT EXISTS idx_refund_links_user_updated
    ON public.transaction_refund_links(user_id, updated_at DESC);
CREATE INDEX IF NOT EXISTS idx_refund_links_refund_tx
    ON public.transaction_refund_links(refund_transaction_id);
CREATE INDEX IF NOT EXISTS idx_group_collaborators_member
    ON public.group_collaborators(member_user_id, group_id);

-- 5. STRICT RLS POLICIES
ALTER TABLE public.transaction_refund_links ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "User transaction_refund_links isolation" ON public.transaction_refund_links;
CREATE POLICY "User transaction_refund_links isolation"
    ON public.transaction_refund_links
    FOR ALL
    TO authenticated
    USING (user_id IS NOT NULL AND (select auth.uid()) = user_id)
    WITH CHECK (user_id IS NOT NULL AND (select auth.uid()) = user_id);

ALTER TABLE public.group_collaborators ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Collaborative group member isolation" ON public.group_collaborators;
CREATE POLICY "Collaborative group member isolation"
    ON public.group_collaborators
    FOR ALL
    TO authenticated
    USING ((select auth.uid()) = owner_user_id OR (select auth.uid()) = member_user_id)
    WITH CHECK ((select auth.uid()) = owner_user_id OR (select auth.uid()) = member_user_id);

-- Optional shared read policy for collaborative groups without exposing unrelated personal tables
DROP POLICY IF EXISTS "Collaborators read shared groups" ON public.expense_groups;
CREATE POLICY "Collaborators read shared groups"
    ON public.expense_groups
    FOR SELECT
    TO authenticated
    USING (
        is_collaborative = true
        AND EXISTS (
            SELECT 1 FROM public.group_collaborators gc
            WHERE gc.group_id = expense_groups.id
              AND gc.member_user_id = (select auth.uid())
              AND gc.status = 'active'
              AND gc.deleted = false
        )
    );

