-- ============================================================================
-- اختبار المرحلة الثانية — تناظر مصفوفة أدوار المزامنة + حالة المراجعة
-- ============================================================================
-- يتحقق من الترقية 20261215000002_sync_role_matrix_and_record_review.sql:
--   • Item 1: sync_role_rules + sync_can_read/sync_can_write
--             (لم يبقَ أي جدول قابل للكتابة من العامل خارج جداول قراءته)
--   • Item 2: أعمدة المراجعة + القيود + الدوال + المشغّلات
--
-- طريقة التشغيل: Supabase SQL Editor / psql على نسخة **Stage** بعد الترقية.
-- كل شيء داخل BEGIN/ROLLBACK ⇒ لا تغيير دائم.
-- لا يعتمد على أي بيانات مسبقة: فحص كتالوجي + استدعاء دوال نقية فقط،
-- لذلك يعمل على قاعدة فارغة وعلى قاعدة كاملة بالتساوي.
--
-- كل فحص يطبع PASS/FAIL عبر tests_phase2.assert؛ أول FAIL يرمي استثناءً
-- ليوقف السكربت (سلوك مقصود: اختبار واحد فاشل يجب أن يُرى).
--
-- ⚠️ لاحظ: هذا السكربت **يفشل عمداً** على التيار المتوقع لملفّين قديمين
--    يثبّتان السلوك المعطوب (p0_isolation_and_sync_test.sql:330-331 يطلب
--    sync_can_write('worker','revenue') = true، وrevenue_sync_regression_test.sql:66-69
--    يطلب sync_can_read('worker','revenue') = true). هذا الملف يحلّ محلهما
--    في نقطة الإيرادات للعامل.
-- ============================================================================

BEGIN;

CREATE SCHEMA IF NOT EXISTS tests_phase2;

CREATE OR REPLACE FUNCTION tests_phase2.assert(
    p_label text,
    p_cond boolean,
    p_detail text DEFAULT ''
) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    IF p_cond THEN
        RAISE NOTICE 'PASS [%] %', p_label, p_detail;
    ELSE
        RAISE EXCEPTION 'FAIL [%] %', p_label, p_detail;
    END IF;
END;
$$;

-- ════════════════════════════════════════════════════════════════════════════
-- القسم 1: Item 1 — تناظر مصفوفة الأدوار
-- ════════════════════════════════════════════════════════════════════════════

-- 1.1) جدول المصفوفة موجود ومحمي
-- to_regclass لا information_schema: الجدول ممنوع تماماً على anon/authenticated،
-- وinformation_schema.tables يُخفي كل جدول لا يملك المُستدعي صلاحية عليه —
-- فالفحص به يفشل دائماً حتى لو كان الجدول موجوداً.
SELECT tests_phase2.assert(
    'جدول sync_role_rules موجود',
    to_regclass('public.sync_role_rules') IS NOT NULL
);

SELECT tests_phase2.assert(
    'RLS مفعّل على sync_role_rules',
    (SELECT relrowsecurity FROM pg_class
     WHERE oid = 'public.sync_role_rules'::regclass)
);

SELECT tests_phase2.assert(
    'sync_role_rules غير مكشوف لـ anon/authenticated (لا صلاحيات مباشرة)',
    NOT has_table_privilege('anon', 'public.sync_role_rules', 'SELECT')
    AND NOT has_table_privilege('authenticated', 'public.sync_role_rules', 'SELECT')
);

-- 1.2) البذور: 8 قراءة + 7 كتابة للعامل، و17/17 للمدير
-- SET LOCAL ROLE postgres: sync_role_rules ممنوع تماماً على anon/authenticated
-- (وهذا مقصود ومُختبَر أدناه). الفحوص الأربعة التالية تتصرّف كمالك الجدول فقط،
-- ثم نعود إلى test_runner قبل أي فحص سلوكي. SET LOCAL يبطل تلقائياً عند
-- ROLLBACK فلا يتسرّب شيء خارج هذا الملف.
SET LOCAL ROLE postgres;

SELECT tests_phase2.assert(
    'عدد صفوف العامل = 9',
    (SELECT count(*) FROM public.sync_role_rules WHERE role = 'worker') = 9,
    (SELECT count(*)::text FROM public.sync_role_rules WHERE role = 'worker')
);

SELECT tests_phase2.assert(
    'قراءة العامل = 8 جداول',
    (SELECT count(*) FROM public.sync_role_rules
     WHERE role = 'worker' AND can_read) = 8,
    (SELECT count(*)::text FROM public.sync_role_rules WHERE role = 'worker' AND can_read)
);

SELECT tests_phase2.assert(
    'كتابة العامل = 7 جداول',
    (SELECT count(*) FROM public.sync_role_rules
     WHERE role = 'worker' AND can_write) = 7,
    (SELECT count(*)::text FROM public.sync_role_rules WHERE role = 'worker' AND can_write)
);

SELECT tests_phase2.assert(
    'المدير: 17 قراءة و17 كتابة',
    (SELECT count(*) FROM public.sync_role_rules
     WHERE role = 'manager' AND can_read) = 17
    AND (SELECT count(*) FROM public.sync_role_rules
         WHERE role = 'manager' AND can_write) = 17
);

-- 1.3) الثابت الحاسم: لا جدول قابل للكتابة من العامل خارج جداول قراءته
-- (هذا هو جوهر العطل: revenue كان في قائمة الكتابة وخارج قائمة القراءة)
SELECT tests_phase2.assert(
    'كتابة العامل ⊆ قراءة العامل',
    NOT EXISTS (
        SELECT 1 FROM public.sync_role_rules w
        WHERE w.role = 'worker' AND w.can_write AND NOT w.can_read
    ),
    COALESCE((
        SELECT string_agg(w.table_name, ', ')
        FROM public.sync_role_rules w
        WHERE w.role = 'worker' AND w.can_write AND NOT w.can_read
    ), 'لا استثناءات')
);

SET LOCAL ROLE test_runner;

-- 1.4) الإصلاح المحدد: revenue ممنوع تماماً على العامل
SELECT tests_phase2.assert(
    'الإصلاح: sync_can_write(worker, revenue) = false',
    public.sync_can_write('worker', 'revenue') IS FALSE,
    'كان true قبل الترقية'
);

SELECT tests_phase2.assert(
    'الإصلاح: sync_can_read(worker, revenue) = false',
    public.sync_can_read('worker', 'revenue') IS FALSE
);

SELECT tests_phase2.assert(
    'المدير يكتب revenue (الصلاحية المالية لم تُمسّ)',
    public.sync_can_write('manager', 'revenue') IS TRUE
);

-- 1.5) inventory_items: قراءة بلا كتابة للعامل (بالتصميم — شاشة قراءة فقط)
SELECT tests_phase2.assert(
    'العامل يقرأ inventory_items',
    public.sync_can_read('worker', 'inventory_items') IS TRUE
);

SELECT tests_phase2.assert(
    'العامل لا يكتب inventory_items',
    public.sync_can_write('worker', 'inventory_items') IS FALSE
);

-- 1.6) flock_movements: العامل لا يكتب، المدير يكتب
SELECT tests_phase2.assert(
    'العامل لا يكتب flock_movements',
    public.sync_can_write('worker', 'flock_movements') IS FALSE
);

SELECT tests_phase2.assert(
    'المدير يكتب flock_movements',
    public.sync_can_write('manager', 'flock_movements') IS TRUE
);

-- 1.7) الجداول المالية / المرجعية مغلقة تماماً على العامل
SELECT tests_phase2.assert(
    'الجداول المالية مغلقة على العامل (payments/expenses/customers/flocks)',
    public.sync_can_read('worker', 'payments') IS FALSE
    AND public.sync_can_write('worker', 'payments') IS FALSE
    AND public.sync_can_read('worker', 'expenses') IS FALSE
    AND public.sync_can_write('worker', 'expenses') IS FALSE
    AND public.sync_can_read('worker', 'customers') IS FALSE
    AND public.sync_can_write('worker', 'customers') IS FALSE
    AND public.sync_can_read('worker', 'flocks') IS FALSE
    AND public.sync_can_write('worker', 'flocks') IS FALSE
);

-- 1.8) نظام إدارة النظام: كل شيء ما عدا users/farms
SELECT tests_phase2.assert(
    'system_admin يقرأ ويكتب كل الجداول ما عدا users/farms',
    public.sync_can_read('system_admin', 'revenue') IS TRUE
    AND public.sync_can_write('system_admin', 'revenue') IS TRUE
    AND public.sync_can_read('system_admin', 'flock_movements') IS TRUE
    AND public.sync_can_read('system_admin', 'users') IS FALSE
    AND public.sync_can_read('system_admin', 'farms') IS FALSE
);

-- 1.9) الفشل المغلق: دور مجهول أو جدول مجهول ⇒ false (لا استثناء)
SELECT tests_phase2.assert(
    'دور مجهول ⇒ false',
    public.sync_can_read('intruder', 'egg_production') IS FALSE
    AND public.sync_can_write('intruder', 'egg_production') IS FALSE
);

SELECT tests_phase2.assert(
    'جدول مجهول ⇒ false',
    public.sync_can_read('worker', 'no_such_table_xyz') IS FALSE
    AND public.sync_can_write('manager', 'no_such_table_xyz') IS FALSE
);

-- 1.10) الدالتان SECURITY DEFINER + STABLE + search_path مثبّت
SELECT tests_phase2.assert(
    'sync_can_read/sync_can_write: SECURITY DEFINER',
    (SELECT bool_and(p.prosecdef) FROM pg_proc p
     JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public'
       AND p.proname IN ('sync_can_read', 'sync_can_write'))
);

SELECT tests_phase2.assert(
    'sync_can_read/sync_can_write: STABLE (لا IMMUTABLE)',
    (SELECT bool_and(p.provolatile = 's') FROM pg_proc p
     JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public'
       AND p.proname IN ('sync_can_read', 'sync_can_write')),
    'IMMUTABLE كان يكذب: النتيجة صارت تعتمد على جدول'
);

SELECT tests_phase2.assert(
    'sync_can_read/sync_can_write: search_path مثبّت',
    (SELECT bool_and(array_to_string(p.proconfig, ',') LIKE '%search_path%')
     FROM pg_proc p
     JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public'
       AND p.proname IN ('sync_can_read', 'sync_can_write'))
);

SELECT tests_phase2.assert(
    'anon لا يستطيع تنفيذ sync_can_read',
    NOT has_function_privilege('anon', 'public.sync_can_read(text, text)', 'EXECUTE')
);

-- ════════════════════════════════════════════════════════════════════════════
-- القسم 2: Item 2 — حالة المراجعة
-- ════════════════════════════════════════════════════════════════════════════

-- 2.1) الأعمدة الأربعة على الجداول الثلاثة
SELECT tests_phase2.assert(
    'أعمدة المراجعة الأربعة موجودة على egg_production/mortality/feed_consumption',
    (
        SELECT count(*) FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name IN ('egg_production', 'mortality', 'feed_consumption')
          AND column_name IN ('review_status', 'review_note', 'reviewed_by', 'reviewed_at')
    ) = 12,
    'المتوقع 12 = 3 جداول × 4 أعمدة'
);

SELECT tests_phase2.assert(
    'review_status غير قابل للعدم وافتراضيه pending',
    (
        SELECT count(*) FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name IN ('egg_production', 'mortality', 'feed_consumption')
          AND column_name = 'review_status'
          AND is_nullable = 'NO'
          AND column_default LIKE '''pending''%'
    ) = 3
);

-- 2.2) القيود: ثلاث حالات فقط، والملاحظة إلزامية عند الإرجاع
SELECT tests_phase2.assert(
    'قيد review_status_check موجود على الجداول الثلاثة',
    (
        SELECT count(DISTINCT conrelid) FROM pg_constraint
        WHERE conname LIKE '%_review_status_check'
          AND conrelid IN (
              'public.egg_production'::regclass,
              'public.mortality'::regclass,
              'public.feed_consumption'::regclass
          )
    ) = 3
);

SELECT tests_phase2.assert(
    'قيد review_status يذكر الحالات الثلاث pending/approved/returned',
    (
        SELECT count(DISTINCT conrelid) FROM pg_constraint
        WHERE conname LIKE '%_review_status_check'
          AND pg_get_constraintdef(oid) LIKE '%pending%'
          AND pg_get_constraintdef(oid) LIKE '%approved%'
          AND pg_get_constraintdef(oid) LIKE '%returned%'
          AND conrelid IN (
              'public.egg_production'::regclass,
              'public.mortality'::regclass,
              'public.feed_consumption'::regclass
          )
    ) = 3
);

SELECT tests_phase2.assert(
    'قيد review_note_check موجود (الإرجاع يفرض ملاحظة غير فارغة)',
    (
        SELECT count(DISTINCT conrelid) FROM pg_constraint
        WHERE conname LIKE '%_review_note_check'
          AND pg_get_constraintdef(oid) LIKE '%returned%'
          AND conrelid IN (
              'public.egg_production'::regclass,
              'public.mortality'::regclass,
              'public.feed_consumption'::regclass
          )
    ) = 3
);

-- 2.3) المشغّلات
SELECT tests_phase2.assert(
    'مشغّل trg_stamp_*_review موجود على الجداول الثلاثة',
    (
        SELECT count(DISTINCT c.relname) FROM pg_trigger t
        JOIN pg_class c ON c.oid = t.tgrelid
        WHERE NOT t.tgisinternal
          AND t.tgname LIKE 'trg_stamp_%_review'
          AND c.relname IN ('egg_production', 'mortality', 'feed_consumption')
    ) = 3
);

-- 2.4) الدوال
SELECT tests_phase2.assert(
    'stamp_record_review موجودة وSECURITY DEFINER',
    EXISTS (
        SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'public' AND p.proname = 'stamp_record_review'
          AND p.prosecdef
    )
);

SELECT tests_phase2.assert(
    'review_daily_record موجودة وSECURITY DEFINER',
    EXISTS (
        SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'public' AND p.proname = 'review_daily_record'
          AND p.prosecdef
    )
);

-- ملاحظة: دوال المراجعة plpgsql وتكتب فعلاً ⇒ VOLATILE هو التوصيف الصحيح.
-- (الـ STABLE مطلوب فقط لـ sync_can_read/sync_can_write، وهو مُختبر في 1.10.)
SELECT tests_phase2.assert(
    'دوال المراجعة ليست IMMUTABLE (يكتبان فعلاً)',
    (SELECT bool_and(p.provolatile <> 'i') FROM pg_proc p
     JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public'
       AND p.proname IN ('stamp_record_review', 'review_daily_record'))
);

-- 2.5) الحارس الأساسي: العامل لا يستطيع استدعاء دالة المراجعة
SELECT tests_phase2.assert(
    'anon لا يستطيع تنفيذ review_daily_record',
    NOT has_function_privilege(
        'anon',
        'public.review_daily_record(text, uuid, text, text)',
        'EXECUTE'
    )
);

-- 2.6) فهرسات المراجعة
SELECT tests_phase2.assert(
    'فهارس idx_*_review موجودة (قراءة سريعة لقائمة الانتظار)',
    (
        SELECT count(DISTINCT tablename) FROM pg_indexes
        WHERE schemaname = 'public'
          AND indexname LIKE 'idx_%_review'
          AND tablename IN ('egg_production', 'mortality', 'feed_consumption')
    ) = 3
);

-- 2.7) سلوك القيد فعلياً: الإرجاع بلا ملاحظة يجب أن يُرفض.
-- مهم: نتحقق من **اسم القيد** المخالف عبر GET STACKED DIAGNOSTICS، لأن أي
-- قيد آخر (مثل check_reason_other) قد يرمي check_violation فيُوهمنا بنجاح
-- كاذب. لو خالف قيدٌ آخر نُعيد رفع الاستثناء ليظهر كفشل حقيقي.
DO $$
DECLARE
    v_rejected   boolean := false;
    v_worker     uuid;
    v_farm       uuid;
    v_flock      uuid;
    v_constraint text;
BEGIN
    -- نجلب قطيعاً من نفس المزرعة، وإلا رفض التحقق الأبوّي الصفَّ لسبب لا علاقة
    -- له بالمراجعة. الترتيب: مزرعة ← قطيعها ← عامل.
    SELECT f.id, fl.id INTO v_farm, v_flock
      FROM public.farms f
      JOIN public.flocks fl ON fl.farm_id = f.id
     LIMIT 1;
    SELECT id INTO v_worker FROM public.users LIMIT 1;

    IF v_farm IS NULL OR v_worker IS NULL THEN
        RAISE NOTICE 'SKIP [حدث فعلي لقيد الإرجاع] لا توجد مزرعة/قطيع/عامل كافٍ';
        RETURN;
    END IF;

    BEGIN
        INSERT INTO public.mortality (
            farm_id, flock_id, date, count, reason, worker_id,
            created_at, updated_at,
            review_status, review_note
        ) VALUES (
            v_farm, v_flock, CURRENT_DATE,
            1, 'unknown', v_worker,
            NOW(), NOW(),
            'returned', NULL
        );
    EXCEPTION WHEN check_violation THEN
        -- مهم: أي قيد آخر (check_reason_other مثلاً) قد يرمي check_violation
        -- فيُوهمنا بنجاح كاذب. نتحقق من اسم القيد صراحةً.
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint = 'mortality_review_note_check' THEN
            v_rejected := true;
        ELSE
            RAISE EXCEPTION
                'FAIL [حدث فعلي لقيد الإرجاع] قيد آخر رفض الصف: % — لا يُحسب نجاحاً', v_constraint;
        END IF;
    WHEN others THEN
        RAISE EXCEPTION
            'FAIL [حدث فعلي لقيد الإرجاع] تعذّر تجهيز الصف (%) — لا يمكن الحكم على القيد', SQLERRM;
    END;

    IF v_rejected THEN
        RAISE NOTICE 'PASS [حدث فعلي لقيد الإرجاع] الإرجاع بلا ملاحظة مرفوض بالقيد الصحيح';
    ELSE
        RAISE EXCEPTION 'FAIL [حدث فعلي لقيد الإرجاع] الإرجاع بلا ملاحظة قُبل — القيد لا يعمل';
    END IF;
END $$;

-- 2.8) المشغّل يفرض pending على الإدراج مهما أرسل العميل
DO $$
DECLARE
    v_farm   uuid;
    v_worker uuid;
    v_flock  uuid;
    v_id     uuid := gen_random_uuid();
    v_status text;
BEGIN
    SELECT f.id, fl.id INTO v_farm, v_flock
      FROM public.farms f
      JOIN public.flocks fl ON fl.farm_id = f.id
     LIMIT 1;
    SELECT id INTO v_worker FROM public.users LIMIT 1;

    IF v_farm IS NULL OR v_worker IS NULL THEN
        RAISE NOTICE 'SKIP [المشغّل يفرض pending] لا توجد مزرعة/قطيع/عامل كافٍ';
        RETURN;
    END IF;

    -- ملاحظة: العميل يحاول ادّعاء 'approved' عند الإدراج
    INSERT INTO public.mortality (
        id, farm_id, flock_id, date, count, reason, worker_id,
        created_at, updated_at,
        review_status
    ) VALUES (
        v_id, v_farm, v_flock, CURRENT_DATE,
        1, 'unknown', v_worker,
        NOW(), NOW(),
        'approved'  -- محاولة تلاعب: عميل يزعم الاعتماد
    );

    SELECT review_status INTO v_status
    FROM public.mortality WHERE id = v_id;

    IF v_status = 'pending' THEN
        RAISE NOTICE 'PASS [المشغّل يفرض pending] الإدراج بـ approved أُعيد إلى pending';
    ELSE
        RAISE EXCEPTION 'FAIL [المشغّل يفرض pending] الحالة بقيت % — العميل يستطيع تزوير الاعتماد', v_status;
    END IF;
END $$;

-- ════════════════════════════════════════════════════════════════════════════
-- النتيجة
-- ════════════════════════════════════════════════════════════════════════════
DO $$
BEGIN
    RAISE NOTICE '════════════════════════════════════════════════════';
    RAISE NOTICE 'كل فحوص المرحلة الثانية نجحت (لم يُرمَ أي FAIL).';
    RAISE NOTICE 'تذكير: ملفّا الاختبار القديمان يثبّتان revenue=worker ويجب استبدالهما بهذا الملف.';
    RAISE NOTICE '════════════════════════════════════════════════════';
END $$;

ROLLBACK;
