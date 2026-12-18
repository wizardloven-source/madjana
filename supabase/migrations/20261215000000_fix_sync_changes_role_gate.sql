-- ═════════════════════════════════════════════════════════════════════════════
-- إصلاح حرج: تسريب البيانات المالية عبر جدول `sync_changes` للعاملين
--
-- المشكلة (مُثبتة على قاعدة الإنتاج):
--   سياسة `sync_changes_select` كانت تتحقق من **العضوية فقط**:
--       USING (public.user_has_farm_access(farm_id))
--   بينما `populate_sync_changes` ينسخ الصف كاملاً (`to_jsonb(NEW)`) إلى
--   `payload`. النتيجة أن العامل — الذي تُحجب عنه `opening_balances` و
--   `payments` و `expenses` بسياسات RLS على الجداول نفسها — كان يقرأ محتواها
--   المالي كاملاً من `sync_changes` عبر PostgREST مباشرة:
--
--       عدد صفوف opening_balances المرئية للعامل من الجدول الأصلي   = 0
--       عددها المرئي عبر sync_changes                              = 885
--       مع total_payments / total_revenues / initial_birds مكشوفة
--
--   مسار المزامنة الرسمي (`pull_remote_changes`) كان محصّناً أصلاً لأن الدالة
--   `SECURITY DEFINER` وتُرشِّح بـ`sync_can_read`. الثغرة كانت في القراءة
--   المباشرة للجدول، وهي متاحة لأي عميل يملك مفتاح anon + JWT العامل.
--
-- الإصلاح:
--   1. تضييق سياسة SELECT لتطابق قواعد القراءة المُعتمدة في المزامنة نفسها
--      (`sync_can_read`) بدل العضوية المجرّدة.
--   2. حجب `revenue` عن العامل في `sync_can_read`: جدول إيرادات مالي بحت،
--      ولا يوجد أي استخدام له في تطبيق الموبايل (الموبايل لا يستورد
--      `RevenueModel` ولا `revenueRepository` إطلاقاً)، فبقاؤه في قائمة
--      العامل كان يبقي جزءاً من التسريب المالي مفتوحاً.
--
-- ما لا يتأثر:
--   * `pull_remote_changes` (SECURITY DEFINER، مالكها postgres، والجدول بلا
--     FORCE RLS) تتجاوز RLS فلا تتعطّل المزامنة. و`sync_can_read` هي نفسها
--     المستخدمة هناك، فالمسارَان صارا متطابقين بدل أن يتعارضا.
--   * جداول العامل التشغيلية (egg_production, mortality, feed_consumption,
--     feed_received, egg_dispatch, medications, dispatch_requests,
--     inventory_items) تبقى مقروءة كما هي — `inventory_items` لا يحوي أي
--     عمود سعري (تحقّق: id, farm_id, name, unit, quantity,
--     low_stock_threshold, notes, version, updated_at, deleted_at,
--     sync_status, flock_id, system_key).
--   * المدير و`system_admin` لا يتغيّران: `sync_can_read` يمنحهما كل ما
--     كانا يقرآنه.
--
-- عكوسة بالكامل: لا حذف بيانات، فقط نصّ سياسة ودالة.
-- ═════════════════════════════════════════════════════════════════════════════

BEGIN;

-- ─────────────────────────────────────────────────────────────────────────────
-- 1) سياسة القراءة: العضوية + أهلية الجدول لهذا الدور
-- ─────────────────────────────────────────────────────────────────────────────
DROP POLICY IF EXISTS sync_changes_select ON public.sync_changes;

CREATE POLICY sync_changes_select ON public.sync_changes
    FOR SELECT TO authenticated
    USING (
        public.user_has_farm_access(farm_id)
        AND public.sync_can_read(public.current_user_role(), table_name)
    );

COMMENT ON POLICY sync_changes_select ON public.sync_changes IS
    'العامل يرى تغييرات الجداول التشغيلية فقط. الجداول المالية (opening_balances, payments, expenses, revenue, stock_adjustments) للمدير وحده. مطابقة لقواعد pull_remote_changes.';

-- ─────────────────────────────────────────────────────────────────────────────
-- 2) سحب `revenue` من قائمة قراءة العامل (مالي بحت، بلا أي مستهلك في الموبايل)
-- ─────────────────────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.sync_can_read(p_role text, p_table text)
RETURNS boolean
LANGUAGE sql
IMMUTABLE
SET search_path TO 'public', 'pg_temp'
AS $function$
    SELECT
        CASE p_role
            WHEN 'worker' THEN p_table IN (
                'egg_production', 'mortality', 'feed_consumption',
                'feed_received', 'egg_dispatch', 'medications',
                'dispatch_requests', 'inventory_items'
            )
            WHEN 'manager' THEN p_table IN (
                'egg_production', 'mortality', 'feed_consumption',
                'feed_received', 'egg_dispatch', 'medications',
                'customers', 'flocks', 'expenses', 'payments',
                'inventory_items', 'inventory_transactions',
                'opening_balances', 'revenue', 'stock_adjustments',
                'dispatch_requests', 'flock_movements'
            )
            WHEN 'system_admin' THEN p_table NOT IN ('users', 'farms')
            ELSE false
        END;
$function$;

COMMENT ON FUNCTION public.sync_can_read(text, text) IS
    'هل يقرأ هذا الدور هذا الجدول عبر المزامنة؟ العامل: تشغيلي فقط، بلا أي جدول مالي.';

COMMIT;
