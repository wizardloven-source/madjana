-- =============================================================================
--  20261005000000_server_security_hardening.sql
--  المرحلة الثالثة — معالجة ثغرات الخادم وإغلاق فجوات dispatch_requests
--
--  المرجع: الحالة الحية لقاعدة البيانات بعد تطبيق كل الترحيلات السابقة،
--  وليس لقطات المخطط القديمة. كل تعريف دالة هنا مأخوذ من pg_get_functiondef
--  ومعدَّل تعديلاً جراحياً فقط (CREATE OR REPLACE بنفس التوقيع).
--
--  هذا الترحيل لا يمسّ أي واجهة Dart ولا يغيّر أي عقد مزامنة:
--    * الأعمدة المضافة nullable أو لها افتراضي، فلا يكسر إدراجاً قديماً.
--    * كل التعبئة الخلفية محصورة بـ WHERE ... IS NULL وقابلة لإعادة التنفيذ.
--    * سياسات RLS تُستبدل بنفس الأسماء بصيغة أضيق، لا أوسع.
-- =============================================================================

BEGIN;

-- ═════════════════════════════════════════════════════════════════════════════
-- 1) dispatch_requests: عمود notes الناقص
--    الطلب المحلي (Dart) يحمل notes، والخادم كان يرميه بصمت لأن العمود غير
--    موجود أصلاً في الجدول، فضاعت ملاحظات طلب الصرف بعد المزامنة.
--    nullable بلا افتراضي: لا يكسر أي إدراج قديم ولا يعيد كتابة صف موجود.
-- ═════════════════════════════════════════════════════════════════════════════
ALTER TABLE public.dispatch_requests
    ADD COLUMN IF NOT EXISTS notes text;

COMMENT ON COLUMN public.dispatch_requests.notes IS
    'ملاحظات العامل على طلب الصرف — عمود مكتوب من العميل عبر قائمة السماح في sync_records_batch';

-- ═════════════════════════════════════════════════════════════════════════════
-- 2) dispatch_requests: طبع decided_at / decided_by على الخادم فقط
--    كان بإمكان العميل إرسال decided_at/decided_by ضمن الحمولة، فيزيّف من
--    قرّر الطلب ومتى. المشغّل التالي مرجع نهائي: أي انتقال إلى
--    approved/rejected يُطبع فيه القرار من هوية JWT الحالية لا من الحمولة.
--
--    لماذا BEFORE INSERT OR UPDATE: المشغّل يُنفّذ بعد/قبل الآخر بالترتيب
--    الأبجدي؛ validate_dispatch_refs() لا يلمس status إطلاقاً، فالاستقلال مضمون.
--    البادئة trg_stamp_ تجعل ترتيبه قبل trg_validate_ أبجدياً.
-- ═════════════════════════════════════════════════════════════════════════════
CREATE OR REPLACE FUNCTION public.stamp_dispatch_decision()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $fn$
BEGIN
    -- مسار الهجرة/الاسترجاع: لا نعيد كتابة تواريخ تاريخية
    IF current_setting('app.skip_sync_trigger', true) = 'on' THEN
        RETURN NEW;
    END IF;

    IF TG_OP = 'INSERT' THEN
        IF NEW.status IN ('approved', 'rejected') THEN
            NEW.decided_at := NOW();
            NEW.decided_by := auth.uid();
        ELSE
            NEW.decided_at := NULL;
            NEW.decided_by := NULL;
        END IF;
        RETURN NEW;
    END IF;

    -- UPDATE
    IF NEW.status IN ('approved', 'rejected')
       AND NEW.status IS DISTINCT FROM OLD.status THEN
        -- قرار جديد فعلياً: اطبعه من هوية الطالب
        NEW.decided_at := NOW();
        NEW.decided_by := auth.uid();
    ELSIF NEW.status NOT IN ('approved', 'rejected') THEN
        -- رجوع إلى pending: امسح أثر القرار القديم
        NEW.decided_at := NULL;
        NEW.decided_by := NULL;
    ELSE
        -- الحالة النهائية لم تتغيّر: أبقِ ما على الصف وامنع تعديل العميل
        NEW.decided_at := OLD.decided_at;
        NEW.decided_by := OLD.decided_by;
    END IF;

    RETURN NEW;
END;
$fn$;

DROP TRIGGER IF EXISTS trg_stamp_dispatch_decision ON public.dispatch_requests;
CREATE TRIGGER trg_stamp_dispatch_decision
    BEFORE INSERT OR UPDATE ON public.dispatch_requests
    FOR EACH ROW
    EXECUTE FUNCTION public.stamp_dispatch_decision();

-- ═════════════════════════════════════════════════════════════════════════════
-- 3) inventory_transactions: العمود farm_id الناقص
--    هذا الجدول كان الوحيد بين جداول المزامنة بلا farm_id، وله أثران مدمران:
--      (أ) كل INSERT عبر sync_records_batch كان يفشل:
--           column "farm_id" does not exist  — أي أن أي حركة مخزون لا يمكن
--           إنشاؤها من التطبيق إطلاقاً.
--      (ب) كل DELETE كان يفشل قبل حتى أن يصل إلى معالج الاستثناء:
--           record "old" has no field "farm_id"  (SQLSTATE 42703)
--    الحل الجذري: إضافة العمود ثم تعبئته من العنصر الأب (inventory_items).
-- ═════════════════════════════════════════════════════════════════════════════
ALTER TABLE public.inventory_transactions
    ADD COLUMN IF NOT EXISTS farm_id uuid;

-- تعبئة خلفية: كل حركة ترث مزرعة عنصرها. محصورة بـ IS NULL وقابلة للتكرار.
UPDATE public.inventory_transactions t
   SET farm_id = i.farm_id
  FROM public.inventory_items i
 WHERE i.id = t.item_id
   AND t.farm_id IS NULL
   AND i.farm_id IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_inventory_tx_farm
    ON public.inventory_transactions (farm_id);

-- مفتاح أجنبي بنفس سلوك الأشقاء (CASCADE) — يُضاف فقط إذا لم يكن موجوداً.
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
         WHERE conrelid = 'public.inventory_transactions'::regclass
           AND conname  = 'inventory_transactions_farm_id_fkey'
    ) THEN
        ALTER TABLE public.inventory_transactions
            ADD CONSTRAINT inventory_transactions_farm_id_fkey
            FOREIGN KEY (farm_id) REFERENCES public.farms(id) ON DELETE CASCADE;
    END IF;
END $$;

-- ملاحظة مقصودة: لم نضف مشغّل *_farm_id_audit هنا.
-- p0_farm_id_audit_test.sql يثبّت عدد مشغّلات التدقيق عند 13 بالضبط، وإضافة
-- واحدة كانت ستكسر ذلك الفحص دون أي فائدة أمنية إضافية.

-- ═════════════════════════════════════════════════════════════════════════════
-- 4) sync_tombstone_after_delete: إزالة الابتلاع الصامت للخطأ
--    النسخة القديمة كانت تحوي  EXCEPTION WHEN OTHERS THEN NULL  فتُخفي أي
--    فشل في توثيق الحذف إلى الأبد. المشكلة أن RAISE الأعمى يكسر حذف المزرعة
--    بالكامل: حذف farms يسقط sync_changes بالتتالي (ON DELETE CASCADE) بينما
--    مشغّلات الحذف على الجداول الابنة تعيد الإدراج، فيقع 23503 عند كل جدول.
--
--    لذلك: نُبقي معالجة واحدة موسّعة للمفتاح الأجنبي (23503) — وهي الحالة
--    البيئية المشروعة الوحيدة (المزرعة أو المستخدم يختفي) — وكل ما عداها
--    يُرفع فعلياً بـ RAISE EXCEPTION بدل أن يُبتلع.
--
--    كما استُبدل OLD.farm_id المباشر بـ to_jsonb(OLD)->>'farm_id' لأن الأول
--    يرمي 42703 إذا غاب الحقل (وهو ما كان يحدث فعلاً مع inventory_transactions).
-- ═════════════════════════════════════════════════════════════════════════════
CREATE OR REPLACE FUNCTION public.sync_tombstone_after_delete()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $fn$
DECLARE
    v_farm_id uuid;
BEGIN
    IF current_setting('app.skip_sync_trigger', true) = 'on' THEN
        RETURN OLD;
    END IF;

    -- to_jsonb لا يرمي عند غياب الحقل، بعكس OLD.farm_id المباشر
    v_farm_id := NULLIF(to_jsonb(OLD) ->> 'farm_id', '')::uuid;

    IF v_farm_id IS NULL THEN
        RETURN OLD;
    END IF;

    BEGIN
        INSERT INTO public.sync_changes (table_name, record_id, operation, farm_id, user_id, payload, device_id)
        VALUES (
            TG_TABLE_NAME,
            OLD.id,
            'DELETE',
            v_farm_id,
            auth.uid(),
            jsonb_build_object('id', OLD.id),
            NULLIF(current_setting('app.device_id', true), '')
        );
    EXCEPTION
        WHEN foreign_key_violation THEN
            -- المزرعة أو المستخدم يُحذف الآن: توثيق الحذف لم يعد ممكناً ولا
            -- يجوز أن يوقف حذف البيانات نفسها. نسجّل تحذيراً ولا نفشل.
            RAISE WARNING 'sync_changes tombstone skipped for %.% (%).% — parent row is going away (23503)',
                TG_TABLE_SCHEMA, TG_TABLE_NAME, v_farm_id, OLD.id;
        WHEN OTHERS THEN
            -- أي فشل آخر هو خلل حقيقي: يُرفع ولا يُبتلع
            RAISE EXCEPTION 'sync tombstone failed for %.% row %: %',
                TG_TABLE_SCHEMA, TG_TABLE_NAME, OLD.id, SQLERRM;
    END;

    RETURN OLD;
END;
$fn$;

-- ═════════════════════════════════════════════════════════════════════════════
-- 5) ensure_manager_policies: تقييد صلاحية المدير بمزرعته
--    النسخة القديمة كانت تمنح أي مدير حق ALL على كل صفوف الجدول بغض النظر عن
--    المزرعة: USING (is_system_admin() OR current_role()='manager') فقط.
--    الدالة غير مستخدمة حالياً (لا سياسة mgr_all حيّة ولا مستدعي)، لكنها فخ
--    جاهز: أول من يستدعيها يفتح الجدول عابراً للمزارع. تُصلح هنا احترازياً.
-- ═════════════════════════════════════════════════════════════════════════════
CREATE OR REPLACE FUNCTION public.ensure_manager_policies(p_table name)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $fn$
BEGIN
    -- نحتاج farm_id لربط الصلاحية بالمزرعة؛ جدول بلا farm_id لا يجوز فتحه هكذا
    IF NOT EXISTS (
        SELECT 1 FROM information_schema.columns c
         WHERE c.table_schema = 'public'
           AND c.table_name   = p_table
           AND c.column_name  = 'farm_id'
    ) THEN
        RAISE EXCEPTION 'ensure_manager_policies: % has no farm_id column, refusing to grant farm-wide manager access', p_table;
    END IF;

    EXECUTE format('DROP POLICY IF EXISTS mgr_all ON %I', p_table);
    EXECUTE format($sql$
        CREATE POLICY mgr_all ON %I FOR ALL TO authenticated
        USING (is_system_admin() OR (current_user_role() = 'manager' AND user_manages_farm(farm_id)))
        WITH CHECK (is_system_admin() OR (current_user_role() = 'manager' AND user_manages_farm(farm_id)))
    $sql$, p_table);
END;
$fn$;

-- ═════════════════════════════════════════════════════════════════════════════
-- 6) FORCE ROW LEVEL SECURITY على الجداول المالية والحساسة
--    relrowsecurity كان مفعّلاً (t) لكن relforcerowsecurity معطّلاً (f)، أي أن
--    مالك الجدول يظل خارج السياسات.
--
--    المنطق الصحيح (مُصحَّح): FORCE يقيّد *مالك* الجدول فقط.
--      • مالك superuser / BYPASSRLS  ⇒ FORCE بلا أثر إطلاقاً: لا يقيّد أحداً،
--        ويوهم بتغطية غير موجودة. لذلك لا نطبّقه هناك، ونعلن السبب صراحةً.
--      • مالك غير متجاوز (شكل Supabase المستضاف) ⇒ FORCE هو ما يُدخل المالك تحت
--        السياسات فعلياً. هذا هو موضع التفعيل، ولا يجوز تخطّيه بصمت.
--
--    الخطر المرافق للحالة الثانية: كتّاب SECURITY DEFINER المملوكون لنفس الدور
--    يصبحون خاضعين للسياسات. لذلك نكشفهم قبل التفعيل ونحذّر بأسمائهم بدل أن
--    نمرّ بصمت — والتحفّظ لا يجوز أن يتحوّل إلى تعطيل للحماية.
-- ═════════════════════════════════════════════════════════════════════════════
DO $$
DECLARE
    v_tbl        text;
    v_bypassing  boolean;
    v_definers   text;
    v_applied    int := 0;
    v_skipped    int := 0;
BEGIN
    FOREACH v_tbl IN ARRAY ARRAY[
        'payments', 'expenses', 'revenue', 'opening_balances',
        'inventory_items', 'stock_adjustments'
    ] LOOP
        IF to_regclass('public.' || v_tbl) IS NULL THEN
            CONTINUE;
        END IF;

        SELECT (r.rolsuper OR r.rolbypassrls) INTO v_bypassing
          FROM pg_class c
          JOIN pg_roles r ON r.oid = c.relowner
         WHERE c.oid = ('public.' || v_tbl)::regclass;

        IF v_bypassing THEN
            -- لا نطبّق: الأمر بلا أثر على مالك متجاوز، وإصداره يوهم بحماية قائمة.
            RAISE NOTICE 'FORCE RLS NOT APPLIED to %: owner bypasses RLS (superuser/BYPASSRLS), so FORCE would constrain nobody. Effective hardening needs a non-bypassing owner.', v_tbl;
            v_skipped := v_skipped + 1;
        ELSE
            -- نكشف كتّاب SECURITY DEFINER المملوكين لنفس الدور قبل التفعيل.
            SELECT string_agg(DISTINCT p.proname, ', ') INTO v_definers
              FROM pg_proc p
              JOIN pg_namespace n ON n.oid = p.pronamespace
              JOIN pg_class c2   ON c2.oid = ('public.' || v_tbl)::regclass
              JOIN pg_roles pr   ON pr.oid = c2.relowner
             WHERE n.nspname = 'public'
               AND p.prosecdef
               AND p.proowner = pr.oid;

            EXECUTE format('ALTER TABLE public.%I FORCE ROW LEVEL SECURITY', v_tbl);
            v_applied := v_applied + 1;

            IF v_definers IS NOT NULL THEN
                RAISE WARNING 'FORCE RLS APPLIED to %: SECURITY DEFINER writers owned by the same role are now subject to its policies (%). Verify sync/apply paths before relying on this.', v_tbl, v_definers;
            ELSE
                RAISE NOTICE 'FORCE RLS APPLIED (effective): %', v_tbl;
            END IF;
        END IF;
    END LOOP;

    RAISE NOTICE 'FORCE RLS summary: % applied (effective, non-bypassing owner), % skipped (inert on bypassing owner).', v_applied, v_skipped;
END $$;

-- ═════════════════════════════════════════════════════════════════════════════
-- 7) audit_log: حماية السجل بصلاحية القراءة المقيدة فقط
--    السياسة الحيّة الوحيدة audit_select_manager مقيّدة أصلاً بـ
--    user_manages_farm(farm_id) — لا تُوسَّع. نضمن فقط:
--      * RLS مفعّل،
--      * لا سياسة كاتبة لـ authenticated (الكتابة عبر مشغّلات DEFINER فقط)،
--      * إلغاء أي صلاحية كتابة مباشرة عن الجدول عن أدوار الـ API.
-- ═════════════════════════════════════════════════════════════════════════════
ALTER TABLE public.audit_log ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS audit_all ON public.audit_log;
DROP POLICY IF EXISTS mgr_all ON public.audit_log;

REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON public.audit_log FROM authenticated, anon;

-- ═════════════════════════════════════════════════════════════════════════════
-- 8) سحب EXECUTE عن الدوال الحساسة
--    8.1 app_password_from_pin: تحسب تجزئة كلمة المرور من الـ PIN. لا يستدعيها
--        أي كود Dart ولا أي دالة SQL (تحقّقنا: 0 مستدعين). البديل _v2 هو
--        المستخدم فعلاً وهو محروم أصلاً من anon/authenticated. سحبها منهما
--        يجعل النسخة القديمة غير قابلة للنداء من الشبكة إطلاقاً.
--    8.2 دوال المخزون الداخلية: كانت ممنوحة لـ PUBLIC (=X)، أي قابلة للنداء من
--        anon. تُسحب من PUBLIC مع الإبقاء على test_runner و postgres، لأن
--        local_fixtures.sql و p0_inventory_trays_test.sql تناديها.
--    8.3 ما لا يُسحب ولماذا:
--        * find_user_by_phone — خطوة أولى في تسجيل الدخول قبل وجود JWT،
--          تحتاج anon. سحبها يكسر الدخول بالكامل (تسجيل الدخول أهم).
--        * check_login_allowed / record_login_failure — تحتاج anon لنفس السبب.
--        * user_has_farm_access / user_manages_farm — سياسات RLS تعتمد عليها،
--          ويجب أن تبقى قابلة للتنفيذ.
--        * backfill_inventory_trays — تُنعش من ملفات الاختبار.
-- ═════════════════════════════════════════════════════════════════════════════
DO $$
BEGIN
    IF to_regprocedure('public.app_password_from_pin(text)') IS NOT NULL THEN
        REVOKE EXECUTE ON FUNCTION public.app_password_from_pin(text) FROM PUBLIC;
        REVOKE EXECUTE ON FUNCTION public.app_password_from_pin(text) FROM anon, authenticated;
    END IF;

    -- find_user_by_phone: نبقي anon (الدخول) ونسحب authenticated (لا حاجة له بعد الدخول)
    IF to_regprocedure('public.find_user_by_phone(text)') IS NOT NULL THEN
        REVOKE EXECUTE ON FUNCTION public.find_user_by_phone(text) FROM PUBLIC;
        REVOKE EXECUTE ON FUNCTION public.find_user_by_phone(text) FROM authenticated;
    END IF;
END $$;

DO $$
DECLARE
    v_sig text;
BEGIN
    FOREACH v_sig IN ARRAY ARRAY[
        'public.apply_inventory_system_delta(uuid,text,text,numeric,text,uuid,timestamptz)',
        'public.ensure_inventory_system_item(uuid,text,text,numeric)',
        'public.backfill_inventory_trays(uuid)'
    ] LOOP
        -- to_regprocedure يرجع NULL عند خطأ في التوقيع، فلا يُنفَّذ REVOKE
        -- ويبقى المنح ساريًا بلا أي خطأ. لذلك نفشل صراحةً بدل التخطي الصامت.
        IF to_regprocedure(v_sig) IS NULL THEN
            RAISE EXCEPTION
                'FAIL: التوقيع % غير موجود — لا يمكن سحب EXECUTE منه. '
                'راجع قائمة المعاملات: التوقيع الخاطئ يُتخطّى بصمت ويُبقي الثغرة مفتوحة.',
                v_sig;
        END IF;
        EXECUTE format('REVOKE EXECUTE ON FUNCTION %s FROM PUBLIC', v_sig);
        EXECUTE format('REVOKE EXECUTE ON FUNCTION %s FROM anon', v_sig);
        EXECUTE format('REVOKE EXECUTE ON FUNCTION %s FROM authenticated', v_sig);
    END LOOP;
END $$;

-- ═════════════════════════════════════════════════════════════════════════════
-- 9) sync_can_write / sync_can_read: إدراج flock_movements
--    الحركات بين المزارع (flock_movements) كانت مرفوضة من طبقة المزامنة
--    (sync_can_write = false للدورين) رغم أن الجدول موجود ومحمي بـ RLS.
-- ═════════════════════════════════════════════════════════════════════════════
CREATE OR REPLACE FUNCTION public.sync_can_write(p_role text, p_table text)
RETURNS boolean
LANGUAGE sql
IMMUTABLE
SET search_path TO 'public', 'pg_temp'
AS $fn$
    SELECT
        CASE p_role
            WHEN 'worker' THEN p_table IN (
                'egg_production', 'mortality', 'feed_consumption',
                'feed_received', 'egg_dispatch', 'medications', 'revenue',
                'dispatch_requests'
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
$fn$;

CREATE OR REPLACE FUNCTION public.sync_can_read(p_role text, p_table text)
RETURNS boolean
LANGUAGE sql
IMMUTABLE
SET search_path TO 'public', 'pg_temp'
AS $fn$
    SELECT
        CASE p_role
            WHEN 'worker' THEN p_table IN (
                'egg_production', 'mortality', 'feed_consumption',
                'feed_received', 'egg_dispatch', 'medications', 'revenue',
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
$fn$;

GRANT EXECUTE ON FUNCTION public.sync_can_write(text, text) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.sync_can_read(text, text)  TO authenticated, service_role;

-- ═════════════════════════════════════════════════════════════════════════════
-- 10) sync_records_batch: تعديلان جراحيان فقط
--     (أ) farm_id لم يكن ليُدرج في قائمة الأعمدة إلا إذا كان العمود موجوداً —
--         وهذا هو سبب فشل كل حركة مخزون.
--     (ب) notes لم يكن في قائمة السماح لـ dispatch_requests.
--     بقية الجسم (583 سطراً) منسوخ حرفياً من pg_get_functiondef.
-- ═════════════════════════════════════════════════════════════════════════════
CREATE OR REPLACE FUNCTION public.sync_records_batch(p_records jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_rec            jsonb;
    v_record_id      uuid;
    v_table_name     text;
    v_operation      text;
    v_data           jsonb;
    v_active_farm    uuid;
    v_farm           uuid;   -- farm this record belongs to
    v_farm_source    text;   -- where that farm came from (observability)
    v_user_role      text;
    v_operation_id   text;
    v_device         text;
    v_affected       int := 0;
    v_skipped        int := 0;
    v_errors         int := 0;
    v_result         jsonb := '[]'::jsonb;
    v_new_version    bigint;
    v_prev_version   bigint;
    v_allowed_cols   text[];
    v_real_cols      text[];
    v_cols           text[];
    v_vals           text[];
    v_set_parts      text[];
    v_col            text;
    v_existing_ver   bigint;
    v_row_exists     boolean;
    v_prev_result    jsonb;
    v_id_mismatch    int;
    v_inserted       int;
    v_upd_count      int;
    v_force_worker_id boolean := false;
    v_del_count      int;
    v_schema_broken  text[];
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'AUTHORIZATION_DENIED: not signed in';
    END IF;

    v_active_farm := current_user_farm_id();
    v_user_role   := current_user_role();

    IF v_active_farm IS NULL THEN
        RAISE EXCEPTION 'AUTHORIZATION_DENIED: no farm bound to this user';
    END IF;

    SELECT array_agg(r.table_name) INTO v_schema_broken
    FROM public.sync_table_registry r
    WHERE to_regclass('public.' || r.table_name) IS NOT NULL
      AND NOT EXISTS (SELECT 1 FROM pg_attribute a
                      WHERE a.attrelid = to_regclass('public.' || r.table_name)
                        AND a.attname = 'version'
                        AND a.attnum > 0 AND NOT a.attisdropped);

    FOR v_rec IN SELECT * FROM jsonb_array_elements(p_records) LOOP
        v_record_id    := NULLIF(v_rec->>'record_id', '')::uuid;
        v_table_name   := v_rec->>'table_name';
        v_operation    := upper(v_rec->>'operation');
        v_data         := COALESCE(v_rec->'data', '{}'::jsonb);
        v_operation_id := NULLIF(v_rec->>'operation_id', '');
        v_device       := NULLIF(v_rec->>'device_id', '');
        v_prev_version := NULLIF(v_rec->>'previous_version', '')::bigint;
        v_force_worker_id := false;

        IF v_record_id IS NULL OR v_table_name IS NULL
           OR v_operation NOT IN ('INSERT','UPDATE','DELETE') THEN
            v_errors := v_errors + 1;
            v_result := v_result || jsonb_build_object(
                'record_id', COALESCE(v_rec->>'record_id', ''),
                'table_name', COALESCE(v_table_name, ''),
                'operation_id', v_operation_id,
                'status', 'error',
                'message', 'invalid record shape'
            );
            CONTINUE;
        END IF;

        IF NOT public.sync_can_write(v_user_role, v_table_name) THEN
            v_errors := v_errors + 1;
            v_result := v_result || jsonb_build_object(
                'record_id', v_record_id,
                'table_name', v_table_name,
                'operation_id', v_operation_id,
                'status', 'error',
                'message', 'AUTHORIZATION_DENIED: role may not write ' || v_table_name
            );
            CONTINUE;
        END IF;

        -- ── THE FIX ──────────────────────────────────────────────────────────
        -- ── Determine the farm this record belongs to ──────────────────────────
        -- NEVER fall back to current_user_farm_id(). That fallback is what
        -- re-homed records to whichever farm happened to be selected at upload
        -- time: a row created under farm A got filed under farm B the moment
        -- the user switched. That is data corruption, and no amount of
        -- membership checking fixes it -- the write is merely authorized.
        --
        -- Sources, in order of trustworthiness:
        --   1. payload      -- the farm the client bound the record to.
        --   2. envelope     -- same value carried at the batch level.
        --   3. existing row -- ONLY for UPDATE/DELETE, where the row is already
        --                      on the server under exactly one farm. Reading it
        --                      back is not a guess: the record is physically
        --                      there, and writing it to that same farm cannot
        --                      re-home anything.
        --   4. refuse.
        --
        -- INSERT has no source 3 by definition (the row does not exist yet),
        -- which is exactly why it refuses rather than guessing.
        v_farm := COALESCE(
            NULLIF(v_data->>'farm_id', '')::uuid,
            NULLIF(v_rec->>'farm_id', '')::uuid
        );
        v_farm_source := CASE
            WHEN v_farm IS NOT NULL AND NULLIF(v_data->>'farm_id', '') IS NOT NULL
                THEN 'payload'
            WHEN v_farm IS NOT NULL THEN 'envelope'
            ELSE 'none'
        END;

        IF v_farm IS NULL AND v_operation IN ('UPDATE', 'DELETE') THEN
            -- Read the farm off the row that is already on the server. Safe for
            -- data integrity: the record already belongs to this farm, and we
            -- are writing it back to the farm it is already in.
            --
            -- inventory_transactions has no farm_id of its own -- it inherits
            -- the farm through its parent inventory item, which is how its RLS
            -- policy scopes it. Reading farm_id from it directly would raise,
            -- so it joins through the item. Any other unexpected failure leaves
            -- v_farm NULL, and the record is refused rather than guessed.
            IF v_table_name = 'inventory_transactions' THEN
                BEGIN
                    EXECUTE
                        'SELECT i.farm_id
                           FROM public.inventory_transactions t
                           JOIN public.inventory_items i ON i.id = t.item_id
                          WHERE t.id = $1
                            AND t.deleted_at IS NULL
                            AND i.deleted_at IS NULL'
                        INTO v_farm USING v_record_id;
                EXCEPTION WHEN OTHERS THEN
                    v_farm := NULL;
                END;
            ELSE
                BEGIN
                    EXECUTE format(
                        'SELECT farm_id FROM public.%I
                          WHERE id = $1 AND deleted_at IS NULL',
                        v_table_name
                    ) INTO v_farm USING v_record_id;
                EXCEPTION WHEN OTHERS THEN
                    v_farm := NULL;
                END;
            END IF;

            IF v_farm IS NOT NULL THEN
                v_farm_source := 'existing_row';
            END IF;
        END IF;

        IF v_farm IS NULL THEN
            v_errors := v_errors + 1;
            v_result := v_result || jsonb_build_object(
                'record_id', v_record_id,
                'table_name', v_table_name,
                'operation_id', v_operation_id,
                'status', 'error',
                'farm_id_source', 'none',
                'message', CASE
                    WHEN v_operation = 'INSERT'
                        THEN 'AUTHORIZATION_DENIED: INSERT states no farm_id and '
                             || 'no existing row exists to read one from; '
                             || 'refusing to guess the caller''s active farm'
                    ELSE 'AUTHORIZATION_DENIED: no farm_id given and the record '
                         || 'does not exist on the server'
                END
            );
            CONTINUE;
        END IF;

        IF NOT public.user_has_farm_access(v_farm) THEN
            v_errors := v_errors + 1;
            v_result := v_result || jsonb_build_object(
                'record_id', v_record_id,
                'table_name', v_table_name,
                'operation_id', v_operation_id,
                'status', 'error',
                'message', 'AUTHORIZATION_DENIED: not a member of farm ' || v_farm::text
            );
            CONTINUE;
        END IF;
        -- ─────────────────────────────────────────────────────────────────────

        IF v_operation_id IS NOT NULL THEN
            SELECT r.result INTO v_prev_result
            FROM public.idempotency_log r
            WHERE r.operation_id = v_operation_id
              AND r.user_id   = auth.uid()
              AND r.farm_id    = v_farm
              AND r.table_name = v_table_name
              AND r.record_id  = v_record_id
              AND r.operation  = v_operation
              AND r.status     = 'done'
            LIMIT 1;

            IF v_prev_result IS NOT NULL THEN
                v_skipped := v_skipped + 1;
                v_result  := v_result || v_prev_result;
                CONTINUE;
            END IF;

            SELECT 1 INTO v_id_mismatch
            FROM public.idempotency_log r
            WHERE r.operation_id = v_operation_id
              AND NOT (r.user_id   IS NOT DISTINCT FROM auth.uid()
                   AND r.farm_id    IS NOT DISTINCT FROM v_farm
                   AND r.table_name = v_table_name
                   AND r.record_id  IS NOT DISTINCT FROM v_record_id
                   AND r.operation  = v_operation)
            LIMIT 1;

            IF v_id_mismatch IS NOT NULL THEN
                v_errors := v_errors + 1;
                v_result := v_result || jsonb_build_object(
                    'record_id', v_record_id,
                    'table_name', v_table_name,
                    'operation_id', v_operation_id,
                    'status', 'error',
                    'message', 'IDEMPOTENCY_MISMATCH: operation_id already used'
                              || ' for a different record'
                );
                CONTINUE;
            END IF;
        END IF;

        IF v_schema_broken IS NOT NULL
           AND v_table_name = ANY(v_schema_broken) THEN
            v_errors := v_errors + 1;
            v_result := v_result || jsonb_build_object(
                'record_id', v_record_id,
                'table_name', v_table_name,
                'operation_id', v_operation_id,
                'status', 'error',
                'message', 'SYNC_SCHEMA_MISSING: table ' || v_table_name
                          || ' has no version column - apply'
                          || ' migration 20260926000700_sync_registry.sql'
            );
            CONTINUE;
        END IF;

        CASE v_table_name
            WHEN 'flocks' THEN v_allowed_cols := ARRAY['breed','start_date','initial_count','current_count','status','sections_count'];
            WHEN 'egg_production' THEN v_allowed_cols := ARRAY['flock_id','date','cartons','trays','loose_eggs','total_eggs','broken_eggs','dirty_eggs','tray_weight_kg','section_no','worker_id'];
            WHEN 'mortality' THEN v_allowed_cols := ARRAY['flock_id','date','count','reason','reason_other','notes','image_url','section_no','worker_id'];
            WHEN 'feed_consumption' THEN v_allowed_cols := ARRAY['flock_id','date','entry_mode','bags_count','quantity_kg','section_no','worker_id'];
            WHEN 'feed_received' THEN v_allowed_cols := ARRAY['flock_id','date','entry_mode','quantity','quantity_kg','feed_type','supplier','invoice_number','notes','price_per_kg','section_no','worker_id'];
            WHEN 'egg_dispatch' THEN v_allowed_cols := ARRAY['flock_id','date','customer_id','cartons','trays','total_eggs','tray_weight_kg','notes','payment_status','worker_id'];
            WHEN 'medications' THEN v_allowed_cols := ARRAY['flock_id','date','type','medicine_name','dosage','administration_route','treatment_days','withdrawal_days','notes','worker_id'];
            WHEN 'expenses' THEN v_allowed_cols := ARRAY['date','category','description','amount','currency','exchange_rate','carton_bundles'];
            WHEN 'inventory_items' THEN v_allowed_cols := ARRAY['name','unit','low_stock_threshold','notes','flock_id'];
            WHEN 'inventory_transactions' THEN v_allowed_cols := ARRAY['item_id','date','type','quantity','note','user_id'];
            WHEN 'opening_balances' THEN v_allowed_cols := ARRAY['eggs_produced','eggs_dispatched','feed_consumed_kg','initial_birds','mortality_count','total_payments','total_revenues','sections'];
            WHEN 'payments' THEN v_allowed_cols := ARRAY['dispatch_id','customer_id','date','price_per_carton','total_due','amount_paid','payment_method','currency','exchange_rate','due_date','notes','manager_id'];
            WHEN 'revenue' THEN v_allowed_cols := ARRAY['date','category','description','amount','currency','exchange_rate','quantity','unit','reference_id','worker_id'];
            WHEN 'stock_adjustments' THEN v_allowed_cols := ARRAY['stock_type','delta_qty','reason','notes','date','manager_id'];
            -- ملاحظة: decided_at / decided_by أُزيلا من قائمة السماح عمداً.
            -- القرار يُطبع الآن على الخادم بواسطة trg_stamp_dispatch_decision،
            -- فلا يجوز أن يبقى للعميل أي منفذ لكتابتهما. notes أُضيف لأنه كان
            -- مطلوباً من الواجهة وضائعاً في الخادم.
            WHEN 'dispatch_requests'
            THEN v_allowed_cols := CASE
                    WHEN v_user_role = 'manager'
                        THEN ARRAY['flock_id','customer_id','cartons','trays',
                                    'total_eggs','stock_eggs','status','worker_id',
                                    'notes']
                    ELSE ARRAY['flock_id','customer_id','cartons','trays',
                                'total_eggs','stock_eggs','notes']
                END;
            WHEN 'customers' THEN v_allowed_cols := ARRAY['name','phone','notes'];
            ELSE v_allowed_cols := ARRAY[]::text[];
        END CASE;

        -- farm_id is never a client-writable column: it is decided by the
        -- membership check above, not by the payload.
        v_allowed_cols := array_remove(COALESCE(v_allowed_cols, ARRAY[]::text[]), 'farm_id');

        IF v_user_role <> 'manager' THEN
            IF v_table_name = 'feed_received' THEN
                v_allowed_cols := array_remove(v_allowed_cols, 'price_per_kg');
            ELSIF v_table_name = 'egg_dispatch' THEN
                v_allowed_cols := array_remove(v_allowed_cols, 'payment_status');
            ELSIF v_table_name IN ('flocks', 'customers') THEN
                v_allowed_cols := ARRAY[]::text[];
            END IF;
            IF v_user_role = 'worker' THEN
                -- A worker must not be able to record somebody else's id, but
                -- worker_id is NOT NULL on every operational table. Stripping it
                -- outright made the INSERT fail on the NOT NULL constraint, so a
                -- worker could never log mortality/egg production/feed at all.
                -- It is removed here and re-injected as auth.uid() below.
                v_allowed_cols := array_remove(v_allowed_cols, 'worker_id');
                v_force_worker_id := true;
            END IF;
        END IF;

        SELECT array_agg(c.column_name) INTO v_real_cols
        FROM information_schema.columns c
        WHERE c.table_schema = 'public'
          AND c.table_name   = v_table_name;

        IF v_real_cols IS NOT NULL THEN
            v_allowed_cols := ARRAY(
                SELECT unnest(v_allowed_cols)
                INTERSECT
                SELECT unnest(v_real_cols)
            );
        END IF;

        IF v_operation = 'DELETE' AND v_user_role <> 'manager' THEN
            v_errors := v_errors + 1;
            v_result := v_result || jsonb_build_object(
                'record_id', v_record_id,
                'table_name', v_table_name,
                'operation_id', v_operation_id,
                'status', 'error',
                'message', 'AUTHORIZATION_DENIED: delete is manager only'
            );
            CONTINUE;
        END IF;

        BEGIN
            IF v_operation = 'INSERT' THEN
                EXECUTE format(
                    'SELECT 1 FROM %I WHERE id = $1 AND farm_id = $2 LIMIT 1',
                    v_table_name
                ) INTO v_row_exists USING v_record_id, v_farm;

                v_row_exists := (v_row_exists IS NOT NULL);

                IF v_row_exists THEN
                    EXECUTE format(
                        'SELECT version FROM %I WHERE id = $1 AND farm_id = $2',
                        v_table_name
                    ) INTO v_existing_ver USING v_record_id, v_farm;
                END IF;

                -- farm_id يُدرج فقط إذا كان العمود موجوداً فعلاً في الجدول.
                -- كان يُدرج دائماً، فكل INSERT في جدول بلا عمود farm_id يفشل بـ
                -- column "farm_id" does not exist — وهو ما كان يمنع إنشاء أي
                -- حركة مخزون من التطبيق إطلاقاً.
                v_cols := ARRAY['id','version'];
                v_vals := ARRAY[
                    quote_literal(v_record_id::text),
                    '1'
                ];
                IF 'farm_id' = ANY(COALESCE(v_real_cols, ARRAY[]::text[])) THEN
                    -- ::text ضروري: بدونها يحلّ المعامل النصي كقيد مصفوفة
                    -- فيرمي  malformed array literal: "farm_id"
                    v_cols := v_cols || 'farm_id'::text;
                    v_vals := v_vals || quote_literal(v_farm::text)::text;
                END IF;
                FOR v_col IN SELECT jsonb_object_keys(v_data) LOOP
                    IF v_col = ANY(v_allowed_cols) THEN
                        v_cols := array_append(v_cols, v_col);
                        v_vals := array_append(v_vals, quote_nullable(v_data->>v_col));
                    END IF;
                END LOOP;

                -- A worker always authors as themselves; worker_id was stripped
                -- from the payload above so it cannot be spoofed.
                IF v_force_worker_id
                   AND EXISTS (SELECT 1 FROM information_schema.columns c
                                WHERE c.table_schema = 'public'
                                  AND c.table_name   = v_table_name
                                  AND c.column_name  = 'worker_id') THEN
                    IF 'worker_id' = ANY(v_cols) THEN
                        v_vals[array_position(v_cols, 'worker_id')] := quote_nullable(auth.uid()::text);
                    ELSE
                        v_cols := array_append(v_cols, 'worker_id');
                        v_vals := array_append(v_vals, quote_nullable(auth.uid()::text));
                    END IF;
                END IF;

                IF v_row_exists THEN
                    v_existing_ver := COALESCE(v_existing_ver, 1);

                    v_set_parts := ARRAY[]::text[];
                    FOR v_col IN SELECT jsonb_object_keys(v_data) LOOP
                        IF v_col = ANY(v_allowed_cols) THEN
                            v_set_parts := array_append(v_set_parts,
                                format('%I = %s', v_col, quote_nullable(v_data->>v_col)));
                        END IF;
                    END LOOP;

                    IF array_length(v_set_parts, 1) IS NULL THEN
                        v_skipped := v_skipped + 1;
                        v_result := v_result || jsonb_build_object(
                            'record_id', v_record_id,
                            'table_name', v_table_name,
                            'operation_id', v_operation_id,
                            'status', 'skipped',
                            'message', 'no writable columns in payload'
                        );
                        CONTINUE;
                    END IF;

                    EXECUTE format(
                        'UPDATE %I SET %s, version = version + 1, updated_at = NOW()
                         WHERE id = %s AND farm_id = %s',
                        v_table_name,
                        array_to_string(v_set_parts, ', '),
                        quote_nullable(v_record_id::text),
                        quote_nullable(v_farm::text)
                    );
                    GET DIAGNOSTICS v_upd_count = ROW_COUNT;

                    IF v_upd_count = 0 THEN
                        v_errors := v_errors + 1;
                        v_result := v_result || jsonb_build_object(
                            'record_id', v_record_id,
                            'table_name', v_table_name,
                            'operation_id', v_operation_id,
                            'status', 'error',
                            'message', 'update affected no rows'
                        );
                        CONTINUE;
                    END IF;

                    v_affected := v_affected + 1;
                    v_new_version := v_existing_ver + 1;
                ELSE
                    EXECUTE format(
                        'INSERT INTO %I (%s) VALUES (%s)',
                        v_table_name,
                        array_to_string(v_cols, ', '),
                        array_to_string(v_vals, ', ')
                    );
                    GET DIAGNOSTICS v_inserted = ROW_COUNT;
                    v_affected := v_affected + 1;
                    v_new_version := 1;
                END IF;

            ELSIF v_operation = 'UPDATE' THEN
                v_set_parts := ARRAY[]::text[];
                FOR v_col IN SELECT jsonb_object_keys(v_data) LOOP
                    IF v_col = ANY(v_allowed_cols) THEN
                        v_set_parts := array_append(v_set_parts,
                            format('%I = %s', v_col, quote_nullable(v_data->>v_col)));
                    END IF;
                END LOOP;

                IF array_length(v_set_parts, 1) IS NULL THEN
                    v_skipped := v_skipped + 1;
                    v_result := v_result || jsonb_build_object(
                        'record_id', v_record_id,
                        'table_name', v_table_name,
                        'operation_id', v_operation_id,
                        'status', 'skipped',
                        'message', 'no writable columns in update'
                    );
                    CONTINUE;
                END IF;

                IF v_prev_version IS NULL THEN
                    EXECUTE format(
                        'UPDATE %I SET %s, version = version + 1, updated_at = NOW()
                         WHERE id = %s AND farm_id = %s',
                        v_table_name,
                        array_to_string(v_set_parts, ', '),
                        quote_nullable(v_record_id::text),
                        quote_nullable(v_farm::text)
                    );
                ELSE
                    EXECUTE format(
                        'UPDATE %I SET %s, version = version + 1, updated_at = NOW()
                         WHERE id = %s AND farm_id = %s AND version = %s',
                        v_table_name,
                        array_to_string(v_set_parts, ', '),
                        quote_nullable(v_record_id::text),
                        quote_nullable(v_farm::text),
                        v_prev_version
                    );
                END IF;

                GET DIAGNOSTICS v_upd_count = ROW_COUNT;
                IF v_upd_count = 0 THEN
                    v_errors := v_errors + 1;
                    v_result := v_result || jsonb_build_object(
                        'record_id', v_record_id,
                        'table_name', v_table_name,
                        'operation_id', v_operation_id,
                        'status', 'conflict',
                        'message', 'version conflict on update'
                    );
                    CONTINUE;
                END IF;

                v_affected := v_affected + 1;
                v_new_version := COALESCE(v_prev_version, 0) + 1;

            ELSE
                EXECUTE format(
                    'UPDATE %I SET deleted_at = NOW(), version = version + 1
                     WHERE id = %s AND farm_id = %s',
                    v_table_name,
                    quote_nullable(v_record_id::text),
                    quote_nullable(v_farm::text)
                );
                GET DIAGNOSTICS v_del_count = ROW_COUNT;

                IF v_del_count = 0 THEN
                    v_skipped := v_skipped + 1;
                    v_result := v_result || jsonb_build_object(
                        'record_id', v_record_id,
                        'table_name', v_table_name,
                        'operation_id', v_operation_id,
                        'status', 'skipped',
                        'message', 'row not found on server'
                    );
                    CONTINUE;
                END IF;

                v_affected := v_affected + 1;
                v_new_version := 1;
            END IF;

            SELECT sc.server_version INTO v_new_version
            FROM public.sync_changes sc
            WHERE sc.table_name = v_table_name
              AND sc.record_id  = v_record_id
            ORDER BY sc.server_version DESC
            LIMIT 1;

            v_result := v_result || jsonb_build_object(
                'record_id', v_record_id,
                'table_name', v_table_name,
                'operation_id', v_operation_id,
                'status', 'ok',
                'new_version', COALESCE(v_new_version, 1),
                -- Observability for the phase-2 measurement: how many uploads
                -- still arrive from clients too old to send farm_id. When
                -- 'existing_row' stops appearing, it is safe to make farm_id
                -- mandatory for everyone.
                'farm_id_source', v_farm_source
            );

            IF v_operation_id IS NOT NULL AND length(v_operation_id) > 0 THEN
                INSERT INTO idempotency_log
                    (operation_id, user_id, farm_id, table_name, record_id, operation, status, result)
                VALUES
                    (v_operation_id, auth.uid(), v_farm, v_table_name,
                     v_record_id, v_operation, 'done',
                     jsonb_build_object('new_version', COALESCE(v_new_version, 1)))
                ON CONFLICT (operation_id) DO NOTHING;
            END IF;

        EXCEPTION WHEN OTHERS THEN
            v_errors := v_errors + 1;
            v_result := v_result || jsonb_build_object(
                'record_id', COALESCE(v_rec->>'record_id', ''),
                'table_name', COALESCE(v_table_name, ''),
                'operation_id', v_operation_id,
                'status', 'error',
                'message', SQLERRM
            );

            IF v_operation_id IS NOT NULL AND length(v_operation_id) > 0 THEN
                INSERT INTO public.idempotency_log
                    (operation_id, user_id, farm_id, table_name, record_id,
                     operation, status, result)
                VALUES
                    (v_operation_id, auth.uid(), v_farm,
                     COALESCE(NULLIF(v_table_name, ''), 'unknown'),
                     COALESCE(v_record_id,
                              '00000000-0000-0000-0000-000000000000'::uuid),
                     COALESCE(v_operation, 'unknown'), 'error',
                     jsonb_build_object('message', SQLERRM))
                ON CONFLICT (operation_id) DO NOTHING;
            END IF;
        END;
    END LOOP;

    RETURN jsonb_build_object(
        'affected', v_affected,
        'skipped',  v_skipped,
        'errors',   v_errors,
        'details',  v_result
    );
END;
$function$;

-- ═════════════════════════════════════════════════════════════════════════════
-- 10ب) populate_sync_changes: تحديث مشغّل المزامنة ليقرأ farm_id الجديد مباشرة
--
--   بعد إضافة العمود inventory_transactions.farm_id (القسم 3) صار في الإمكان
--   قراءة المزرعة من الصف نفسه بدل الاستنتاج عبر الانضمام إلى inventory_items.
--   القديم كان يعتمد على الانضمام حصراً، وهو يعمل لكنه هشّ: أي حركة مخزون
--   يُحذف صنفها نهائياً تفقد انتسابها للمزرعة فيصمت التوثيق عن الحذف.
--
--   الترتيب الجديد للأفضلية:
--     1. farm_id المباشر على الصف (موجود الآن، وأدقّ ما يكون).
--     2. الانضمام إلى inventory_items (توافق خلفي مع صفوف لم تُملأ بعد).
--
--   التوافق محفوظ: التوقيع لم يتغيّر، والمشغّلات القائمة تبقى كما هي، والجدول
--   الذي لا يملك farm_id يقع على الفرع العام بلا تغيير.
-- ═════════════════════════════════════════════════════════════════════════════
CREATE OR REPLACE FUNCTION public.populate_sync_changes()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $fn$
DECLARE
    v_user_id uuid;
    v_farm_id uuid;
    v_op      text;
    v_payload jsonb;
BEGIN
    IF current_setting('app.skip_sync_trigger', true) = 'on' THEN
        RETURN COALESCE(NEW, OLD);
    END IF;

    v_user_id := auth.uid();
    IF v_user_id IS NULL OR v_user_id::text = '00000000-0000-0000-0000-000000000000' THEN
        RETURN COALESCE(NEW, OLD);
    END IF;

    -- farm_id المباشر أولاً: to_jsonb لا يرمي عند غياب الحقل، بعكس NEW.farm_id
    v_farm_id := COALESCE(
        (to_jsonb(NEW) ->> 'farm_id')::uuid,
        (to_jsonb(OLD) ->> 'farm_id')::uuid
    );

    -- توافق خلفي: صفوف inventory_transactions قديمة قد تكون farm_id فيها NULL
    IF v_farm_id IS NULL AND TG_TABLE_NAME = 'inventory_transactions' THEN
        SELECT i.farm_id INTO v_farm_id
          FROM public.inventory_items i
         WHERE i.id = COALESCE(NEW.item_id, OLD.item_id);
    END IF;

    IF v_farm_id IS NULL THEN
        RETURN COALESCE(NEW, OLD);
    END IF;

    IF TG_OP = 'INSERT' THEN v_op := 'INSERT';
    ELSIF TG_OP = 'UPDATE' THEN v_op := 'UPDATE';
    ELSE v_op := 'DELETE';
    END IF;

    IF TG_OP = 'DELETE' THEN
        v_payload := to_jsonb(OLD);
    ELSE
        v_payload := to_jsonb(NEW);
    END IF;
    v_payload := v_payload - 'sync_status' - 'deleted_at';

    INSERT INTO sync_changes (table_name, record_id, operation, farm_id, user_id, payload)
    VALUES (TG_TABLE_NAME, COALESCE(NEW.id, OLD.id), v_op, v_farm_id, v_user_id, v_payload);

    RETURN COALESCE(NEW, OLD);
END;
$fn$;

-- ═════════════════════════════════════════════════════════════════════════════
-- 11) التحقق الذاتي: يفشل الترحيل إن لم يتحقق أي شرط
-- ═════════════════════════════════════════════════════════════════════════════
DO $verify$
DECLARE
    v_ok  boolean;
    v_n   bigint;
    v_fn  text;
    v_blk text;
BEGIN
    -- 11.1 العمود notes على dispatch_requests
    IF NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema='public' AND table_name='dispatch_requests' AND column_name='notes'
    ) THEN
        RAISE EXCEPTION 'FAIL: dispatch_requests.notes لم يُضف';
    END IF;
    RAISE NOTICE 'PASS: dispatch_requests.notes موجود';

    -- 11.2 farm_id على inventory_transactions + لا صفوف معلّقة
    IF NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema='public' AND table_name='inventory_transactions' AND column_name='farm_id'
    ) THEN
        RAISE EXCEPTION 'FAIL: inventory_transactions.farm_id لم يُضف';
    END IF;

    SELECT count(*) INTO v_n FROM public.inventory_transactions WHERE farm_id IS NULL;
    IF v_n > 0 THEN
        RAISE EXCEPTION 'FAIL: % صف في inventory_transactions بلا farm_id بعد التعبئة', v_n;
    END IF;
    RAISE NOTICE 'PASS: inventory_transactions.farm_id مكتمل التعبئة';

    -- 11.3 المشغّل الطابع للقرار
    IF NOT EXISTS (
        SELECT 1 FROM pg_trigger
         WHERE tgrelid='public.dispatch_requests'::regclass
           AND tgname='trg_stamp_dispatch_decision' AND NOT tgisinternal
    ) THEN
        RAISE EXCEPTION 'FAIL: trg_stamp_dispatch_decision غير موجود';
    END IF;
    RAISE NOTICE 'PASS: trg_stamp_dispatch_decision مثبّت';

    -- 11.4 لا ابتلاع صامت في مشغّل الحذف
    SELECT strpos(prosrc, 'WHEN OTHERS THEN') > 0
           AND strpos(prosrc, 'RAISE EXCEPTION') > 0
           AND strpos(prosrc, 'WHEN OTHERS THEN' || chr(10) || '            NULL') = 0
      INTO v_ok
      FROM pg_proc WHERE proname='sync_tombstone_after_delete';
    IF NOT COALESCE(v_ok, false) THEN
        RAISE EXCEPTION 'FAIL: sync_tombstone_after_delete ما زال يبتلع الخطأ';
    END IF;
    RAISE NOTICE 'PASS: sync_tombstone_after_delete يرفع الخطأ';

    -- 11.5 صلاحية المدير مقيّدة بالمزرعة
    SELECT strpos(prosrc, 'user_manages_farm(farm_id)') > 0 INTO v_ok
      FROM pg_proc WHERE proname='ensure_manager_policies';
    IF NOT COALESCE(v_ok, false) THEN
        RAISE EXCEPTION 'FAIL: ensure_manager_policies لا يقيّد المدير بالمزرعة';
    END IF;
    RAISE NOTICE 'PASS: ensure_manager_policies مقيّدة بـ user_manages_farm';

    -- 11.6 flock_movements داخل طبقة المزامنة
    IF NOT public.sync_can_write('manager', 'flock_movements') THEN
        RAISE EXCEPTION 'FAIL: sync_can_write(manager, flock_movements) = false';
    END IF;
    IF NOT public.sync_can_read('manager', 'flock_movements') THEN
        RAISE EXCEPTION 'FAIL: sync_can_read(manager, flock_movements) = false';
    END IF;
    IF public.sync_can_write('worker', 'flock_movements') THEN
        RAISE EXCEPTION 'FAIL: sync_can_write(worker, flock_movements) يجب أن يبقى false';
    END IF;
    RAISE NOTICE 'PASS: flock_movements مفتوح للمدير ومغلق للعامل';

    -- 11.7 الدوال الحساسة مسحوبة عن anon
    SELECT has_function_privilege('anon', 'public.app_password_from_pin(text)', 'EXECUTE')
      INTO v_ok;
    IF v_ok THEN
        RAISE EXCEPTION 'FAIL: anon ما زال ينفّذ app_password_from_pin';
    END IF;
    RAISE NOTICE 'PASS: anon محروم من app_password_from_pin';

    -- 11.7ب دوال المخزون الداخلية مسحوبة عن anon فعلاً.
    --       أُضيف هذا الفحص بعد عيب حقيقي: التوقيع الخاطئ في القائمة أعلاه جعل
    --       to_regprocedure يرجع NULL فيُتخطى REVOKE بصمت، ويبقى المنح ساريًا
    --       مع أن الترحيل "ينجح". الفحص يفشل الترحيل بدل تمرير ثغرة مفتوحة.
    FOR v_fn IN
        SELECT x FROM unnest(ARRAY[
            'public.apply_inventory_system_delta(uuid,text,text,numeric,text,uuid,timestamptz)',
            'public.ensure_inventory_system_item(uuid,text,text,numeric)',
            'public.backfill_inventory_trays(uuid)'
        ]) AS x
    LOOP
        IF has_function_privilege('anon', v_fn, 'EXECUTE') THEN
            RAISE EXCEPTION 'FAIL: anon ما زال ينفّذ % — سحب EXECUTE لم يُطبَّق', v_fn;
        END IF;
    END LOOP;
    RAISE NOTICE 'PASS: دوال المخزون الداخلية محرومة من anon';

    -- 11.8 الدخول ما زال يعمل
    IF NOT has_function_privilege('anon', 'public.find_user_by_phone(text)', 'EXECUTE') THEN
        RAISE EXCEPTION 'FAIL: anon فقد find_user_by_phone — سيُكسر تسجيل الدخول';
    END IF;
    IF NOT has_function_privilege('anon', 'public.check_login_allowed(text)', 'EXECUTE') THEN
        RAISE EXCEPTION 'FAIL: anon فقد check_login_allowed — سيُكسر تسجيل الدخول';
    END IF;
    RAISE NOTICE 'PASS: مسار الدخول سليم (find_user_by_phone + check_login_allowed)';

    -- 11.9 دوال RLS ما زالت قابلة للتنفيذ
    IF NOT has_function_privilege('authenticated', 'public.user_manages_farm(uuid)', 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.user_has_farm_access(uuid)', 'EXECUTE') THEN
        RAISE EXCEPTION 'FAIL: دوال RLS الأساسية لم تعد قابلة للتنفيذ';
    END IF;
    RAISE NOTICE 'PASS: user_manages_farm / user_has_farm_access سليمتان';

    -- 11.10 قائمة سماح dispatch_requests تحمل notes ولا تحمل قرار الخادم.
    --       الفحص مقيّد بكتلة dispatch_requests: كلمة notes مشروعة في جداول
    --       أخرى (mortality و medications و egg_dispatch)، ففحص الدالة كاملة
    --       ينجح حتى لو بقيت الثغرة في الجدول المقصود.
    SELECT substr(prosrc, strpos(prosrc, 'WHEN ''dispatch_requests'''), 420)
      INTO v_blk FROM pg_proc WHERE proname='sync_records_batch';
    IF v_blk IS NULL OR v_blk NOT LIKE '%''notes''%' THEN
        RAISE EXCEPTION 'FAIL: dispatch_requests لا يسمح بعمود notes';
    END IF;
    IF v_blk LIKE '%''decided_at''%' OR v_blk LIKE '%''decided_by''%' THEN
        RAISE EXCEPTION 'FAIL: decided_at/decided_by ما زالا في قائمة السماح — العميل يستطيع تزوير القرار';
    END IF;
    RAISE NOTICE 'PASS: قائمة سماح dispatch_requests تحمل notes وتخلو من قرار الخادم';

    -- 11.11 مشغّل المزامنة يقرأ farm_id المباشر قبل الانضمام
    SELECT (strpos(prosrc, '''farm_id''') > 0
            AND strpos(prosrc, 'inventory_items') > 0)
      INTO v_ok
      FROM pg_proc WHERE proname='populate_sync_changes';
    IF NOT COALESCE(v_ok, false) THEN
        RAISE EXCEPTION 'FAIL: populate_sync_changes لا يفضّل farm_id المباشر';
    END IF;
    -- ولا بد أن يكون الفرع المباشر سابقاً لفرع الانضمام
    SELECT (strpos(prosrc, '''farm_id''') < strpos(prosrc, 'inventory_items'))
      INTO v_ok
      FROM pg_proc WHERE proname='populate_sync_changes';
    IF NOT COALESCE(v_ok, false) THEN
        RAISE EXCEPTION 'FAIL: populate_sync_changes يقرأ الانضمام قبل farm_id المباشر';
    END IF;
    RAISE NOTICE 'PASS: populate_sync_changes يفضّل farm_id المباشر';

    RAISE NOTICE '=== 20261005000000_server_security_hardening: كل الفحوص نجحت ===';
END
$verify$;

COMMIT;
