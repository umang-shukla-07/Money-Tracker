-- ==============================================================================
-- Migration 004: Add FK covering indexes & optimize RLS initplan policies
-- Eliminates per-row auth.uid() re-evaluation and duplicate permissive SELECT policies.
-- ==============================================================================

-- 1. Covering indexes for foreign keys
CREATE INDEX IF NOT EXISTS idx_categories_user_id
    ON public.categories(user_id);

CREATE INDEX IF NOT EXISTS idx_merchant_rules_user_id
    ON public.merchant_rules(user_id);

CREATE INDEX IF NOT EXISTS idx_transactions_category_id
    ON public.transactions(category_id);

-- 2. Optimize RLS policies with (select auth.uid()) and single SELECT policies
DROP POLICY IF EXISTS "User transactions isolation" ON public.transactions;
CREATE POLICY "User transactions isolation"
    ON public.transactions
    FOR ALL
    TO authenticated
    USING (user_id IS NOT NULL AND (select auth.uid()) = user_id)
    WITH CHECK (user_id IS NOT NULL AND (select auth.uid()) = user_id);

DROP POLICY IF EXISTS "Read categories policy" ON public.categories;
CREATE POLICY "Read categories policy"
    ON public.categories
    FOR SELECT
    TO authenticated
    USING (user_id IS NULL OR (select auth.uid()) = user_id);

DROP POLICY IF EXISTS "Manage user categories" ON public.categories;
DROP POLICY IF EXISTS "Insert user categories" ON public.categories;
DROP POLICY IF EXISTS "Update user categories" ON public.categories;
DROP POLICY IF EXISTS "Delete user categories" ON public.categories;

CREATE POLICY "Insert user categories"
    ON public.categories
    FOR INSERT
    TO authenticated
    WITH CHECK (user_id IS NOT NULL AND (select auth.uid()) = user_id);

CREATE POLICY "Update user categories"
    ON public.categories
    FOR UPDATE
    TO authenticated
    USING (user_id IS NOT NULL AND (select auth.uid()) = user_id)
    WITH CHECK (user_id IS NOT NULL AND (select auth.uid()) = user_id);

CREATE POLICY "Delete user categories"
    ON public.categories
    FOR DELETE
    TO authenticated
    USING (user_id IS NOT NULL AND (select auth.uid()) = user_id);

DROP POLICY IF EXISTS "Read merchant rules policy" ON public.merchant_rules;
CREATE POLICY "Read merchant rules policy"
    ON public.merchant_rules
    FOR SELECT
    TO authenticated
    USING (user_id IS NULL OR (select auth.uid()) = user_id);

DROP POLICY IF EXISTS "Manage user merchant rules" ON public.merchant_rules;
DROP POLICY IF EXISTS "Insert user merchant rules" ON public.merchant_rules;
DROP POLICY IF EXISTS "Update user merchant rules" ON public.merchant_rules;
DROP POLICY IF EXISTS "Delete user merchant rules" ON public.merchant_rules;

CREATE POLICY "Insert user merchant rules"
    ON public.merchant_rules
    FOR INSERT
    TO authenticated
    WITH CHECK (user_id IS NOT NULL AND (select auth.uid()) = user_id);

CREATE POLICY "Update user merchant rules"
    ON public.merchant_rules
    FOR UPDATE
    TO authenticated
    USING (user_id IS NOT NULL AND (select auth.uid()) = user_id)
    WITH CHECK (user_id IS NOT NULL AND (select auth.uid()) = user_id);

CREATE POLICY "Delete user merchant rules"
    ON public.merchant_rules
    FOR DELETE
    TO authenticated
    USING (user_id IS NOT NULL AND (select auth.uid()) = user_id);
