-- ==============================================================================
-- Migration 002: Enforce strict RLS user isolation across all user-owned tables
-- (Task A4)
-- Checks actual column data_type (uuid vs text) on existing dashboard tables so
-- policies compare auth.uid() compatibly without type errors.
-- ==============================================================================

ALTER TABLE transactions ENABLE ROW LEVEL SECURITY;
ALTER TABLE categories ENABLE ROW LEVEL SECURITY;
ALTER TABLE merchant_rules ENABLE ROW LEVEL SECURITY;

DO $$
DECLARE
    tbl TEXT;
    col_type TEXT;
    owner_expr TEXT;
BEGIN
    FOREACH tbl IN ARRAY ARRAY['transactions', 'categories', 'merchant_rules']
    LOOP
        SELECT data_type INTO col_type
        FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = tbl
          AND column_name = 'user_id';

        IF col_type IS NULL THEN
            RAISE EXCEPTION 'Missing user_id column on public.% — verify table schema before applying RLS.', tbl;
        END IF;

        IF col_type = 'uuid' THEN
            owner_expr := 'user_id IS NOT NULL AND auth.uid() = user_id';
        ELSE
            RAISE NOTICE 'public.%.user_id has type % (expected uuid); applying text-cast RLS check.', tbl, col_type;
            owner_expr := 'user_id IS NOT NULL AND auth.uid()::text = user_id::text';
        END IF;

        IF tbl = 'transactions' THEN
            EXECUTE 'DROP POLICY IF EXISTS "User transactions isolation" ON public.transactions';
            EXECUTE format(
                'CREATE POLICY "User transactions isolation" ON public.transactions FOR ALL TO authenticated USING (%s) WITH CHECK (%s)',
                owner_expr,
                owner_expr
            );
        ELSIF tbl = 'categories' THEN
            EXECUTE 'DROP POLICY IF EXISTS "Read categories policy" ON public.categories';
            IF col_type = 'uuid' THEN
                EXECUTE 'CREATE POLICY "Read categories policy" ON public.categories FOR SELECT TO authenticated USING (user_id IS NULL OR auth.uid() = user_id)';
            ELSE
                EXECUTE 'CREATE POLICY "Read categories policy" ON public.categories FOR SELECT TO authenticated USING (user_id IS NULL OR auth.uid()::text = user_id::text)';
            END IF;

            EXECUTE 'DROP POLICY IF EXISTS "Manage user categories" ON public.categories';
            EXECUTE format(
                'CREATE POLICY "Manage user categories" ON public.categories FOR ALL TO authenticated USING (%s) WITH CHECK (%s)',
                owner_expr,
                owner_expr
            );
        ELSIF tbl = 'merchant_rules' THEN
            EXECUTE 'DROP POLICY IF EXISTS "Read merchant rules policy" ON public.merchant_rules';
            IF col_type = 'uuid' THEN
                EXECUTE 'CREATE POLICY "Read merchant rules policy" ON public.merchant_rules FOR SELECT TO authenticated USING (user_id IS NULL OR auth.uid() = user_id)';
            ELSE
                EXECUTE 'CREATE POLICY "Read merchant rules policy" ON public.merchant_rules FOR SELECT TO authenticated USING (user_id IS NULL OR auth.uid()::text = user_id::text)';
            END IF;

            EXECUTE 'DROP POLICY IF EXISTS "Manage user merchant rules" ON public.merchant_rules';
            EXECUTE format(
                'CREATE POLICY "Manage user merchant rules" ON public.merchant_rules FOR ALL TO authenticated USING (%s) WITH CHECK (%s)',
                owner_expr,
                owner_expr
            );
        END IF;
    END LOOP;
END $$;
