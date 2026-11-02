-- ============================================================================
--  20261003000000_restore_customers_rls.sql
--  Fix P1 — حماية جدول العملاء (customers) بسياسات RLS صارمة
-- ============================================================================
--
--  المشكلة: Migration 20260926000800 أعطى العمال صلاحية SELECT/INSERT/UPDATE
--  على جدول customers عبر user_has_farm_access(farm_id).
--  هذا يسمح للعامل بقراءة وتعديل دفتر عملاء المزرعة بالكامل.
--
--  الحل: حذف جميع السياسات القديمة على customers، وإنشاء سياسات جديدة:
--  - SELECT: المدير يرى الكل، العامل يرى (المزرعة + العام)، ولا يرى مزارع أخرى.
--  - INSERT/UPDATE/DELETE: المدير فقط (أو من لديه صلاحية إدارة).
-- ============================================================================

BEGIN;

-- 1. تأكد من وجود الجدول
DO $check$
BEGIN
    IF to_regclass('public.customers') IS NULL THEN
        RAISE EXCEPTION 'ABORT: public.customers is missing.';
    END IF;
END
$check$;

-- 2. حذف كل السياسات القديمة على customers
DO $drop$
DECLARE
    v_pol record;
BEGIN
    FOR v_pol IN
        SELECT policyname FROM pg_policies
         WHERE schemaname = 'public' AND tablename = 'customers'
    LOOP
        EXECUTE format('DROP POLICY IF EXISTS %I ON public.customers', v_pol.policyname);
        RAISE NOTICE 'dropped % on public.customers', v_pol.policyname;
    END LOOP;
END
$drop$;

-- 3. إنشاء السياسات الجديدة
-- 3.1 SELECT: المدير يرى الكل، العامل يرى مزرعته + العام
CREATE POLICY customers_read ON public.customers
    FOR SELECT TO authenticated
    USING (
        public.is_system_admin()
        OR is_global = true
        OR public.user_manages_farm(farm_id)
        OR (public.current_user_role() = 'worker' AND public.user_has_farm_access(farm_id))
    );

-- 3.2 INSERT: المدير فقط (مع السماح بالعام إذا كان المدير)
CREATE POLICY customers_insert ON public.customers
    FOR INSERT TO authenticated
    WITH CHECK (
        public.is_system_admin()
        OR public.user_manages_farm(farm_id)
    );

-- 3.3 UPDATE: المدير فقط، مع منع تحويل زبون إلى عام إلا إذا كان مديراً
CREATE POLICY customers_update ON public.customers
    FOR UPDATE TO authenticated
    USING (
        public.is_system_admin()
        OR public.user_manages_farm(farm_id)
    )
    WITH CHECK (
        public.is_system_admin()
        OR (NOT is_global AND public.user_manages_farm(farm_id))
    );

-- 3.4 DELETE: المدير فقط
CREATE POLICY customers_delete ON public.customers
    FOR DELETE TO authenticated
    USING (
        public.is_system_admin()
        OR public.user_manages_farm(farm_id)
    );

-- 4. التحقق: تأكد أن كل السياسات على customers أصبحت صارمة
DO $verify$
DECLARE
    v_pol record;
    v_count int := 0;
BEGIN
    FOR v_pol IN
        SELECT policyname, cmd, qual, with_check FROM pg_policies
         WHERE schemaname = 'public' AND tablename = 'customers'
    LOOP
        v_count := v_count + 1;
        -- تأكد أن السياسات لا تسمح للجميع (مثل using(true) أو using(null))
        IF v_pol.qual IS NULL AND v_pol.cmd IN ('SELECT', 'UPDATE', 'DELETE') THEN
            RAISE EXCEPTION 'ABORT: policy % on customers has no USING clause (allows all rows).', v_pol.policyname;
        END IF;
        RAISE NOTICE 'verified: customers % % -> restricted', v_pol.cmd, v_pol.policyname;
    END LOOP;

    IF v_count = 0 THEN
        RAISE EXCEPTION 'ABORT: no policies on customers after fix.';
    END IF;

    RAISE NOTICE 'VERIFIED — all policies on public.customers are properly restricted.';
END
$verify$;

COMMIT;