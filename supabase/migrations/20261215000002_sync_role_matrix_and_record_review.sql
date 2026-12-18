-- ═════════════════════════════════════════════════════════════════════════════
-- المرحلة 2 — إصلاحان جذريان:
--   (أ) توحيد مصدر `sync_can_read` / `sync_can_write` في جدول واحد، وإزالة
--       الشذوذة الحقيقية الوحيدة: `revenue` في قائمة كتابة العامل.
--   (ب) حالة مراجعة صريحة للسجلات اليومية (إنتاج/نفوق/استهلاك علف)، يكتبها
--       الخادم فقط، ولا يملك العامل أي منفذ لكتابتها من العميل.
--
-- ═══════════════════════════════════════════════════════════════════════════
-- (أ) لماذا التوحيد؟
-- ═══════════════════════════════════════════════════════════════════════════
--   حتى الآن كانت القوائم مكرّرة نصياً في دالتين مستقلتين:
--     sync_can_write ← 20261005000000_server_security_hardening.sql:336–360
--     sync_can_read  ← 20261215000000_fix_sync_changes_role_gate.sql:64–88
--   والنسخ المتأخرة تُغطّي ما قبلها، فبقي فرق حقيقي واحد بين الدالتين:
--
--       العامل يقرأ   : egg_production, mortality, feed_consumption,
--                       feed_received, egg_dispatch, medications,
--                       dispatch_requests, inventory_items          (8)
--       العامل يكتب   : egg_production, mortality, feed_consumption,
--                       feed_received, egg_dispatch, medications,
--                       revenue, dispatch_requests                  (8)
--
--   ⇒ `revenue` **يُكتب** من العامل ولا **يُقرأ** له، و`inventory_items`
--     **يُقرأ** له ولا **يُكتب**. الثانية صحيحة بالتصميم (شاشة المخزون في
--     الموبايل للقراءة فقط: `inventory_readonly_screen.dart`)، والأولى خطأ:
--     جدول إيرادات مالي لا يملك العامل أي شاشة له، ولا `RevenueModel` في
--     تطبيق الموبايل إطلاقاً. أي أن القائمة كانت تفتح باباً بلا نافذة.
--
--     الحماية الفعلية على `revenue` قائمة أصلاً في RLS
--     (20261002000000_restore_financial_rls.sql:130–154 → user_manages_farm)،
--     فالهجوم محجوب اليوم؛ لكن بقاء `revenue` في قائمة الكتابة يعني أن أي
--     مراجعة مستقبلية لسياسة RLS تُعيد فتحه بصمت. هذا الترحيل يسدّ الطابق
--     الثاني بعد الأول (defense in depth).
--
--   بعد هذا الترحيل تصبح العلاقة المطلوبة: **قائمة كتابة العامل ⊆ قائمة
--   قراءته** (وليس التساوي — `inventory_items` تبقى قراءة فقط).
--
-- ═══════════════════════════════════════════════════════════════════════════
--   تغيير دلالي يجب الانتباه له: الدالتان كانتا `IMMUTABLE`، وهذا مستحيل مع
--   مصدر جدولي. صارتا `STABLE` (ثابتتان داخل الجملة الواحدة، ومتغيّرتان بين
--   الجمل). كل مستهلكيهما (سياسة RLS على `sync_changes`، ودالة
--   `sync_records_batch`، و`pull_remote_changes`، و`sync_live_ids`) تنفّذ
--   استعلامات SQL عادية — أي أن `STABLE` هو التوصيف الصحيح، و`IMMUTABLE` كان
--   مبالغة غير ضارة. لا يوجد أي فهرس أو عمود مُولَّد (generated column)
--   يعتمد عليهما، فلا يتعطّل شيء.
--
--   (ما يحرّم `IMMUTABLE` أصلاً: دالة `IMMUTABLE` تقرأ جدولاً تُعيد نتائج
--   خاطئة عند التخطيط المسبق؛ ولو أُضيف سطر جديد للجدول لن تراه.)
-- ═════════════════════════════════════════════════════════════════════════════

BEGIN;

-- ─────────────────────────────────────────────────────────────────────────────
-- 1) مصدر الحقيقة الواحد: مصفوفة (الدور × الجدول × قراءة/كتابة)
--
--    * لا تُدرج في `sync_table_registry` عمداً: تلك قائمة **جداول بيانات**
--      تُزامَن (يُضاف لها version/updated_at/deleted_at وتُولَّد لها
--      مشغّلات populate_sync_changes). هذه مصفوفة تصريح، لا بيانات مستخدم،
--      وليست موضوع مزامنة. إدراجها كان سيجعلها تظهر في sync_changes وتُقحَم
--      في كل دورة سحب.
-- ─────────────────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.sync_role_rules (
    role      text NOT NULL CHECK (role IN ('worker', 'manager')),
    table_name text NOT NULL,
    can_read  boolean NOT NULL DEFAULT false,
    can_write boolean NOT NULL DEFAULT false,
    note      text,
    PRIMARY KEY (role, table_name)
);

COMMENT ON TABLE public.sync_role_rules IS
    'مصفوفة تصريح المزامنة: الدور × الجدول → قراءة/كتابة. المصدر الوحيد لكل من sync_can_read و sync_can_write. system_admin و ELSE يبقيان في الدالة (قاعدة، لا مصفوفة).';

-- لا RLS على المصفوفة: ليست بيانات مستخدم، ولا تُقرأ من أي عميل مباشرة
-- (الدوال SECURITY DEFINER). نسحب كل شيء عن anon/authenticated صراحةً.
ALTER TABLE public.sync_role_rules ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS sync_role_rules_none ON public.sync_role_rules;
CREATE POLICY sync_role_rules_none ON public.sync_role_rules
    FOR SELECT TO authenticated
    USING (false);
REVOKE ALL ON public.sync_role_rules FROM anon;
REVOKE ALL ON public.sync_role_rules FROM authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- 2) البذر: إعادة إنتاج القوائم الحيّة **حرفياً** (لا إضافة ولا حذف إلا المطلوب)
-- ─────────────────────────────────────────────────────────────────────────────
INSERT INTO public.sync_role_rules (role, table_name, can_read, can_write, note) VALUES
    -- ── العامل: قراءة تشغيلية فقط، بلا أي جدول مالي ──
    ('worker',  'egg_production',         true,  true,  'سجل الإنتاج اليومي'),
    ('worker',  'mortality',              true,  true,  'سجل النفوق'),
    ('worker',  'feed_consumption',       true,  true,  'استهلاك العلف'),
    ('worker',  'feed_received',          true,  true,  'استلام العلف'),
    ('worker',  'egg_dispatch',           true,  true,  'التخريج'),
    ('worker',  'medications',            true,  true,  'الأدوية'),
    ('worker',  'dispatch_requests',      true,  true,  'طلبات التخريج'),
    ('worker',  'inventory_items',        true,  false, 'قراءة فقط بالتصميم: شاشة مخزون للعرض، الكميات تُدار بمشغّلات الخادم'),
    ('worker',  'revenue',                false, false, 'مالي بحت: لا نموذج ولا شاشة في الموبايل. أُزيل من الكتابة في هذا الترحيل'),

    -- ── المدير: كل ما كان، بحرفيته ──
    ('manager', 'egg_production',         true,  true,  NULL),
    ('manager', 'mortality',              true,  true,  NULL),
    ('manager', 'feed_consumption',       true,  true,  NULL),
    ('manager', 'feed_received',          true,  true,  NULL),
    ('manager', 'egg_dispatch',           true,  true,  NULL),
    ('manager', 'medications',            true,  true,  NULL),
    ('manager', 'customers',              true,  true,  NULL),
    ('manager', 'flocks',                 true,  true,  NULL),
    ('manager', 'expenses',               true,  true,  NULL),
    ('manager', 'payments',               true,  true,  NULL),
    ('manager', 'inventory_items',        true,  true,  NULL),
    ('manager', 'inventory_transactions', true,  true,  NULL),
    ('manager', 'opening_balances',       true,  true,  NULL),
    ('manager', 'revenue',                true,  true,  NULL),
    ('manager', 'stock_adjustments',      true,  true,  NULL),
    ('manager', 'dispatch_requests',      true,  true,  NULL),
    ('manager', 'flock_movements',        true,  true,  'حركات القطعان: للمدير فقط، مغلقة للعامل — يفرضه فحص 20261005000000:1135–1137')
ON CONFLICT (role, table_name) DO UPDATE
    SET can_read  = EXCLUDED.can_read,
        can_write = EXCLUDED.can_write,
        note      = EXCLUDED.note;

-- ═════════════════════════════════════════════════════════════════════════════
-- 3) الدالتان: غلافان رقيقان فوق المصفوفة نفسها
--    `system_admin` و`ELSE` يبقيان في الـ CASE لأن الأول قاعدة (NOT IN) لا
--    صفوف، والثاني سلوك افتراضي (رفض).
-- ═════════════════════════════════════════════════════════════════════════════
CREATE OR REPLACE FUNCTION public.sync_can_read(p_role text, p_table text)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $fn$
    SELECT CASE
        -- system_admin: كل شيء عدا إدارة المستخدمين والمزارع
        WHEN p_role = 'system_admin' THEN p_table NOT IN ('users', 'farms')
        -- العامل والمدير: من المصفوفة، والغياب = رفض
        WHEN p_role IN ('worker', 'manager') THEN COALESCE((
            SELECT r.can_read
              FROM public.sync_role_rules r
             WHERE r.role = p_role AND r.table_name = p_table
        ), false)
        ELSE false
    END;
$fn$;

CREATE OR REPLACE FUNCTION public.sync_can_write(p_role text, p_table text)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $fn$
    SELECT CASE
        WHEN p_role = 'system_admin' THEN p_table NOT IN ('users', 'farms')
        WHEN p_role IN ('worker', 'manager') THEN COALESCE((
            SELECT r.can_write
              FROM public.sync_role_rules r
             WHERE r.role = p_role AND r.table_name = p_table
        ), false)
        ELSE false
    END;
$fn$;

COMMENT ON FUNCTION public.sync_can_read(text, text) IS
    'هل يقرأ هذا الدور هذا الجدول عبر المزامنة؟ العامل: تشغيلي فقط، بلا أي جدول مالي. المصدر: sync_role_rules.';
COMMENT ON FUNCTION public.sync_can_write(text, text) IS
    'هل يكتب هذا الدور هذا الجدول عبر المزامنة؟ العامل: بلا revenue وبلا inventory_items. المصدر: sync_role_rules.';

-- إعادة تطبيق المنح (CREATE OR REPLACE يحافظ عليها عادةً، لكن هذا صريح)
GRANT EXECUTE ON FUNCTION public.sync_can_read(text, text)  TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.sync_can_write(text, text) TO authenticated, service_role;
REVOKE EXECUTE ON FUNCTION public.sync_can_read(text, text)  FROM anon;
REVOKE EXECUTE ON FUNCTION public.sync_can_write(text, text) FROM anon;

-- ═════════════════════════════════════════════════════════════════════════════
-- 4) فحص التكافؤ: يفشل الترحيل إن اختلف جدول واحد عن القوائم المرجعية
--    (هذا الفحص هو ما يسمح بالانتقال من CASE ثابت إلى جدول بأمان)
-- ═════════════════════════════════════════════════════════════════════════════
DO $verify_matrix$
DECLARE
    v_all      text[] := ARRAY[
        'egg_production','mortality','feed_consumption','feed_received',
        'egg_dispatch','medications','customers','flocks','expenses',
        'payments','inventory_items','inventory_transactions',
        'opening_balances','revenue','stock_adjustments',
        'dispatch_requests','flock_movements','users','farms','user_farms',
        'sync_changes','sync_table_registry','change_requests'
    ];
    v_ref_read  text[];
    v_ref_write text[];
    v_t         text;
    v_n         bigint;   -- للعدّ؛ v_t محجوزة لأسماء الجداول
BEGIN
    -- القيم المرجعية مكتوبة صراحةً هنا (لا في الجدول) حتى يكون الفحص مستقلاً
    v_ref_read := ARRAY[
        'egg_production','mortality','feed_consumption','feed_received',
        'egg_dispatch','medications','dispatch_requests','inventory_items'
    ];
    v_ref_write := ARRAY[
        'egg_production','mortality','feed_consumption','feed_received',
        'egg_dispatch','medications','dispatch_requests'
    ];

    FOREACH v_t IN ARRAY v_all LOOP
        IF public.sync_can_read('worker', v_t) <> (v_t = ANY (v_ref_read)) THEN
            RAISE EXCEPTION
                'FAIL: sync_can_read(worker, %) = % — المتوقع %',
                v_t, public.sync_can_read('worker', v_t), (v_t = ANY (v_ref_read));
        END IF;
        IF public.sync_can_write('worker', v_t) <> (v_t = ANY (v_ref_write)) THEN
            RAISE EXCEPTION
                'FAIL: sync_can_write(worker, %) = % — المتوقع %',
                v_t, public.sync_can_write('worker', v_t), (v_t = ANY (v_ref_write));
        END IF;
        -- المدير: نفس القائمة للقراءة والكتابة، 17 جدولاً
        IF public.sync_can_write('manager', v_t) <> public.sync_can_read('manager', v_t) THEN
            RAISE EXCEPTION 'FAIL: عدم تماثل للمدير على %', v_t;
        END IF;
        -- system_admin: كل شيء عدا users/farms
        IF public.sync_can_read('system_admin', v_t) <> (v_t NOT IN ('users','farms')) THEN
            RAISE EXCEPTION 'FAIL: system_admin على % خالف القاعدة', v_t;
        END IF;
    END LOOP;

    -- الفحوص الحاسمة المفردة (منصوص عليها في تقارير سابقة، يجب ألا تنكسر)
    IF public.sync_can_write('worker', 'revenue') THEN
        RAISE EXCEPTION 'FAIL: revenue ما زال مفتوحاً للكتابة من العامل — الإصلاح لم يُطبَّق';
    END IF;
    IF public.sync_can_read('worker', 'revenue') THEN
        RAISE EXCEPTION 'FAIL: revenue مفتوح للقراءة من العامل';
    END IF;
    IF public.sync_can_write('worker', 'inventory_items') THEN
        RAISE EXCEPTION 'FAIL: inventory_items يجب أن يبقى ممنوع الكتابة عن العامل';
    END IF;
    IF NOT public.sync_can_read('worker', 'inventory_items') THEN
        RAISE EXCEPTION 'FAIL: inventory_items يجب أن يبقى مقروءاً للعامل';
    END IF;
    IF public.sync_can_write('worker', 'flock_movements') THEN
        RAISE EXCEPTION 'FAIL: sync_can_write(worker, flock_movements) يجب أن يبقى false (20261005000000:1135–1137)';
    END IF;
    IF NOT public.sync_can_write('manager', 'flock_movements') THEN
        RAISE EXCEPTION 'FAIL: flock_movements مفتوح للمدير ومغلق للعامل — الشرط الأول انكسر';
    END IF;
    IF public.sync_can_write('worker', 'payments') OR
       public.sync_can_write('worker', 'expenses') OR
       public.sync_can_write('worker', 'customers') OR
       public.sync_can_write('worker', 'flocks') THEN
        RAISE EXCEPTION 'FAIL: جدول مالي/إداري انفتح للعامل';
    END IF;
    IF public.sync_can_read('unknown_role', 'egg_production') THEN
        RAISE EXCEPTION 'FAIL: دور مجهول يجب أن يُرفض';
    END IF;
    IF public.sync_can_read('worker', 'table_that_does_not_exist') THEN
        RAISE EXCEPTION 'FAIL: جدول غير معروف يجب أن يُرفض';
    END IF;

    -- 8 قراءة / 7 كتابة للعامل، 17 للمدير
    -- v_n عدد صحيح مستقل: v_t نصّية تُستخدم حلقةً على أسماء الجداول أعلاه،
    -- وإعادة استخدامها هنا كان يرفع «operator does not exist: text <> integer».
    SELECT count(*) INTO v_n FROM public.sync_role_rules WHERE role='worker' AND can_read;
    IF v_n <> 8 THEN RAISE EXCEPTION 'FAIL: عدد قراءات العامل % ≠ 8', v_n; END IF;
    SELECT count(*) INTO v_n FROM public.sync_role_rules WHERE role='worker' AND can_write;
    IF v_n <> 7 THEN RAISE EXCEPTION 'FAIL: عدد كتابات العامل % ≠ 7', v_n; END IF;
    SELECT count(*) INTO v_n FROM public.sync_role_rules WHERE role='manager' AND can_read;
    IF v_n <> 17 THEN RAISE EXCEPTION 'FAIL: عدد قراءات المدير % ≠ 17', v_n; END IF;
    SELECT count(*) INTO v_n FROM public.sync_role_rules WHERE role='manager' AND can_write;
    IF v_n <> 17 THEN RAISE EXCEPTION 'FAIL: عدد كتابات المدير % ≠ 17', v_n; END IF;

    RAISE NOTICE 'PASS: sync_role_rules مطابقة للقوائم المرجعية (عامل 8/7، مدير 17/17)';
END
$verify_matrix$;

-- ═════════════════════════════════════════════════════════════════════════════
-- 5) حالة المراجعة للسجلات اليومية
--
--    المشكلة: لا توجد اليوم أي حالة لما يحدث بعد أن يُرسل العامل سجله. الشاشات
--    تُظهر «محلي/بانتظار المزامنة» (حالة نقل، لا حالة اعتماد) ثم يختفي السجل
--    من الاهتمام. لا يوجد ما يميّز «أُرسل ولم يُراجَع» عن «رُوجع واعتُمد» عن
--    «أُعيد إليك لخطأ فيه».
--
--    الأعمدة الأربعة تُكتب من الخادم فقط:
--      review_status ∈ pending | approved | returned    (NOT NULL, DEFAULT pending)
--      review_note   — ملاحظة الإرجاع (نص حر)
--      reviewed_by   — auth.uid() للطالب الذي اتخذ القرار
--      reviewed_at   — وقت القرار
--
--    ولا تُضاف إلى قائمة السماح في sync_records_batch عمداً (نمط
--    decided_at/decided_by في 20261005000000:668–671). النتيجة: أي محاولة من
--    العميل لتمريرها تُسقَط عند تقاطع v_allowed_cols مع الأعمدة الحقيقية
--    (20261005000000:708–730)، فلا يبقى للعامل أي منفذ.
-- ═════════════════════════════════════════════════════════════════════════════
DO $add_review_columns$
DECLARE
    v_table text;
BEGIN
    FOREACH v_table IN ARRAY ARRAY['egg_production', 'mortality', 'feed_consumption'] LOOP
        EXECUTE format(
            'ALTER TABLE public.%I ADD COLUMN IF NOT EXISTS review_status text NOT NULL DEFAULT ''pending''',
            v_table);
        EXECUTE format(
            'ALTER TABLE public.%I ADD COLUMN IF NOT EXISTS review_note text', v_table);
        EXECUTE format(
            'ALTER TABLE public.%I ADD COLUMN IF NOT EXISTS reviewed_by uuid', v_table);
        EXECUTE format(
            'ALTER TABLE public.%I ADD COLUMN IF NOT EXISTS reviewed_at timestamptz', v_table);

        -- قيد القيم المسموحة (اسم ثابت وقابل للتكرار)
        EXECUTE format('ALTER TABLE public.%I DROP CONSTRAINT IF EXISTS %I',
                       v_table, v_table || '_review_status_check');
        EXECUTE format(
            'ALTER TABLE public.%I ADD CONSTRAINT %I CHECK (review_status IN (''pending'', ''approved'', ''returned''))',
            v_table, v_table || '_review_status_check');

        -- «مُرجع بلا ملاحظة» غير مفيد: نمنعه
        EXECUTE format('ALTER TABLE public.%I DROP CONSTRAINT IF EXISTS %I',
                       v_table, v_table || '_review_note_check');
        EXECUTE format(
            'ALTER TABLE public.%I ADD CONSTRAINT %I CHECK (review_status <> ''returned'' OR (review_note IS NOT NULL AND length(btrim(review_note)) > 0))',
            v_table, v_table || '_review_note_check');
    END LOOP;

    RAISE NOTICE 'PASS: أعمدة المراجعة مضافة على السجلات اليومية الثلاثة';
END
$add_review_columns$;

-- ─────────────────────────────────────────────────────────────────────────────
-- 6) آلة الحالة: مشغّل واحد يخدم الجداول الثلاثة
--
--    INSERT  → دائماً 'pending'، وبلا أثر مراجعة (حتى لو أرسل العميل شيئاً).
--    UPDATE  → الحالتان:
--      (أ) **تغيّر بيانات تشغيلية** (أي عمود غير أعمدة المراجعة/البيانات
--          الوصفية) ⇒ العامل عدّل سجلاً مُراجَعاً ⇒ يُعاد تلقائياً إلى
--          'pending' وتُمحى ملاحظة المراجعة. هذا بالضبط مسار «الإعادة للدخول»
--          المطلوب: مُرجع بملاحظة → يعدّل العامل → بانتظار المراجعة.
--          لاحظ أن sync_records_batch يرفع `version` في كل تحديث، فيكفي وحده
--          لتشغيل هذا الفرع عند أي كتابة قادمة من العميل.
--      (ب) **تغيّر review_status وحده** (مسار RPC أدناه) ⇒ يُطبع القرار الآن:
--          reviewed_at := NOW(), reviewed_by := auth.uid()؛ والعودة إلى
--          'pending' تمسح الأثر. وإن لم تتغيّر الحالة: تُستعاد قيم الصف ولا
--          يُقبل أي تعديل من العميل على الأعمدة الأربعة.
-- ─────────────────────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.stamp_record_review()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $fn$
DECLARE
    -- أعمدة لا تُحتسب «بيانات» عند مقارنة الصف
    v_meta text[] := ARRAY[
        'review_status', 'review_note', 'reviewed_by', 'reviewed_at',
        'version', 'updated_at', 'sync_status'
    ];
    v_data_changed boolean;
BEGIN
    -- مسار الهجرة/الاسترجاع: لا نعيد كتابة قرارات تاريخية
    IF current_setting('app.skip_sync_trigger', true) = 'on' THEN
        RETURN NEW;
    END IF;

    IF TG_OP = 'INSERT' THEN
        NEW.review_status := 'pending';
        NEW.review_note   := NULL;
        NEW.reviewed_by   := NULL;
        NEW.reviewed_at   := NULL;
        RETURN NEW;
    END IF;

    -- UPDATE: هل تغيّرت بيانات تشغيلية فعلية؟
    v_data_changed :=
        (to_jsonb(NEW) - v_meta) IS DISTINCT FROM (to_jsonb(OLD) - v_meta);

    IF v_data_changed THEN
        -- سجل مُراجَع عُدّل من العميل ⇒ يعود للطابور
        IF OLD.review_status <> 'pending' THEN
            NEW.review_status := 'pending';
            NEW.review_note   := NULL;
            NEW.reviewed_by   := NULL;
            NEW.reviewed_at   := NULL;
        END IF;
    ELSIF NEW.review_status IS DISTINCT FROM OLD.review_status THEN
        -- قرار مراجعة فعلي (RPC فقط يستطيع الوصول إلى هنا)
        IF NEW.review_status = 'pending' THEN
            NEW.review_note := NULL;
            NEW.reviewed_by := NULL;
            NEW.reviewed_at := NULL;
        ELSE
            NEW.reviewed_at := NOW();
            NEW.reviewed_by := auth.uid();
        END IF;
    ELSE
        -- لا تغيير في البيانات ولا في الحالة: امنع أي تعديل على أثر المراجعة
        NEW.review_status := OLD.review_status;
        NEW.review_note   := OLD.review_note;
        NEW.reviewed_by   := OLD.reviewed_by;
        NEW.reviewed_at   := OLD.reviewed_at;
    END IF;

    RETURN NEW;
END;
$fn$;

DO $install_review_triggers$
DECLARE
    v_table text;
BEGIN
    FOREACH v_table IN ARRAY ARRAY['egg_production', 'mortality', 'feed_consumption'] LOOP
        EXECUTE format(
            'DROP TRIGGER IF EXISTS %I ON public.%I',
            'trg_stamp_' || v_table || '_review', v_table);
        EXECUTE format(
            'CREATE TRIGGER %I BEFORE INSERT OR UPDATE ON public.%I
                 FOR EACH ROW EXECUTE FUNCTION public.stamp_record_review()',
            'trg_stamp_' || v_table || '_review', v_table);
    END LOOP;
    RAISE NOTICE 'PASS: مشغّلات المراجعة مثبّتة على الجداول الثلاثة';
END
$install_review_triggers$;

-- ─────────────────────────────────────────────────────────────────────────────
-- 7) قناة القرار: RPC واحد للمدير (لا يملك العامل أي منفذ)
--
--    لماذا RPC ولا عمود قابل للكتابة: لأن العميل لا يستطيع أن يكتب
--    review_status إطلاقاً (ليس في قائمة السماح)، فلو لم توجد قناة خادمية
--    لما استطاع المدير الاعتماد أيضاً. هذا التصميم يمنح المدير السلطة ويعزلها
--    عن مسار المزامنة العام.
--
--    الحُرّاس بالترتيب:
--      1. مسجّل دخول (auth.uid() ليس NULL)
--      2. الدور manager أو system_admin
--      3. user_manages_farm(farm_id) — نطاق المزرعة
--      4. الجدول من القائمة البيضاء (اسم الجدول يُدخل عبر format %I، والقائمة
--         تجعل الحقن مستحيلاً بنيوياً)
--      5. قرار من approved/returned فقط
--      6. 'returned' يتطلب ملاحظة غير فارغة
-- ─────────────────────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.review_daily_record(
    p_table     text,
    p_record_id uuid,
    p_decision  text,
    p_note      text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $fn$
DECLARE
    v_role   text;
    v_farm   uuid;
    v_status text;
    v_rows   int;
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'AUTHORIZATION_DENIED: not signed in';
    END IF;

    v_role := public.current_user_role();
    IF v_role NOT IN ('manager', 'system_admin') THEN
        RAISE EXCEPTION 'AUTHORIZATION_DENIED: only a manager may review records (role=%)', v_role;
    END IF;

    IF p_table NOT IN ('egg_production', 'mortality', 'feed_consumption') THEN
        RAISE EXCEPTION 'INVALID_TABLE: % ليست سجلاً يومياً قابلاً للمراجعة', p_table;
    END IF;

    IF p_decision NOT IN ('approved', 'returned') THEN
        RAISE EXCEPTION 'INVALID_DECISION: % — المسموح approved أو returned', p_decision;
    END IF;

    IF p_decision = 'returned' AND (p_note IS NULL OR length(btrim(p_note)) = 0) THEN
        RAISE EXCEPTION 'REVIEW_NOTE_REQUIRED: الإرجاع يتطلب ملاحظة تشرح المطلوب';
    END IF;

    EXECUTE format('SELECT farm_id FROM public.%I WHERE id = $1 AND deleted_at IS NULL', p_table)
       INTO v_farm USING p_record_id;

    IF v_farm IS NULL THEN
        RAISE EXCEPTION 'RECORD_NOT_FOUND: لا يوجد سجل % بهذا المعرّف', p_table;
    END IF;

    IF NOT public.user_manages_farm(v_farm) THEN
        RAISE EXCEPTION 'AUTHORIZATION_DENIED: this record belongs to a farm you do not manage';
    END IF;

    -- لا نلمس updated_at/version: تغييرهما كان سيُفعّل فرع «تغيّر البيانات»
    -- في المشغّل ويعيد الحالة إلى pending فوراً.
    EXECUTE format(
        'UPDATE public.%I
            SET review_status = $1,
                review_note   = $2
          WHERE id = $3 AND deleted_at IS NULL',
        p_table)
       USING p_decision, p_note, p_record_id;

    GET DIAGNOSTICS v_rows = ROW_COUNT;
    IF v_rows <> 1 THEN
        RAISE EXCEPTION 'REVIEW_FAILED: عُدّل % صفاً بدل صف واحد', v_rows;
    END IF;

    RETURN jsonb_build_object(
        'table_name',    p_table,
        'record_id',     p_record_id,
        'review_status', p_decision,
        'review_note',   p_note,
        'reviewed_at',   NOW(),
        'reviewed_by',   auth.uid()
    );
END;
$fn$;

COMMENT ON FUNCTION public.review_daily_record(text, uuid, text, text) IS
    'قرار مراجعة على سجل يومي (إنتاج/نفوق/علف). المدير أو system_admin، وداخل مزرعته فقط. العامل لا يملك أي مسار لكتابة حالة المراجعة.';

REVOKE EXECUTE ON FUNCTION public.review_daily_record(text, uuid, text, text) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION public.review_daily_record(text, uuid, text, text) FROM anon;
GRANT  EXECUTE ON FUNCTION public.review_daily_record(text, uuid, text, text) TO authenticated, service_role;

-- فهرس خفيف لشاشة «بانتظار المراجعة» في سطح المكتب
CREATE INDEX IF NOT EXISTS idx_egg_production_review
    ON public.egg_production (farm_id, review_status, date DESC)
    WHERE deleted_at IS NULL;
CREATE INDEX IF NOT EXISTS idx_mortality_review
    ON public.mortality (farm_id, review_status, date DESC)
    WHERE deleted_at IS NULL;
CREATE INDEX IF NOT EXISTS idx_feed_consumption_review
    ON public.feed_consumption (farm_id, review_status, date DESC)
    WHERE deleted_at IS NULL;

-- ─────────────────────────────────────────────────────────────────────────────
-- 8) فحوص البنية (تفشل الترحيل بدل تمرير حالة نصف مطبَّقة)
-- ─────────────────────────────────────────────────────────────────────────────
DO $verify_review$
DECLARE
    v_table text;
    v_col   text;
BEGIN
    FOREACH v_table IN ARRAY ARRAY['egg_production', 'mortality', 'feed_consumption'] LOOP
        FOREACH v_col IN ARRAY ARRAY['review_status', 'review_note', 'reviewed_by', 'reviewed_at'] LOOP
            IF NOT EXISTS (
                SELECT 1 FROM information_schema.columns
                 WHERE table_schema = 'public' AND table_name = v_table
                   AND column_name = v_col
            ) THEN
                RAISE EXCEPTION 'FAIL: العمود %.% غير موجود', v_table, v_col;
            END IF;
        END LOOP;

        IF NOT EXISTS (
            SELECT 1 FROM pg_trigger
             WHERE tgrelid = to_regclass('public.' || v_table)
               AND tgname = 'trg_stamp_' || v_table || '_review'
               AND NOT tgisinternal
        ) THEN
            RAISE EXCEPTION 'FAIL: مشغّل المراجعة مفقود على %', v_table;
        END IF;

        -- العمود NOT NULL بافتراض صحيح
        IF (SELECT column_default FROM information_schema.columns
             WHERE table_schema='public' AND table_name=v_table
               AND column_name='review_status') NOT LIKE '''pending''%' THEN
            RAISE EXCEPTION 'FAIL: review_status.% بلا افتراضي pending', v_table;
        END IF;
    END LOOP;

    -- الدوال صارت STABLE وليست IMMUTABLE
    IF EXISTS (
        SELECT 1 FROM pg_proc
         WHERE proname IN ('sync_can_read', 'sync_can_write')
           AND provolatile <> 's'
    ) THEN
        RAISE EXCEPTION 'FAIL: sync_can_read/write ما زالتا ليستا STABLE';
    END IF;

    -- RPC موجودة وموقّعة صحيحاً
    IF to_regprocedure('public.review_daily_record(text,uuid,text,text)') IS NULL THEN
        RAISE EXCEPTION 'FAIL: review_daily_record غير موجودة';
    END IF;
    IF has_function_privilege('anon',
         'public.review_daily_record(text,uuid,text,text)', 'EXECUTE') THEN
        RAISE EXCEPTION 'FAIL: anon ينفّذ review_daily_record';
    END IF;

    RAISE NOTICE 'PASS: أعمدة المراجعة ومشغّلاتها ودالة القرار في مكانها';
END
$verify_review$;

COMMIT;

-- ═════════════════════════════════════════════════════════════════════════════
-- ROLLBACK (يدوي، لا يُنفَّذ تلقائياً) — أعِد ما كان بالحرف
-- ═════════════════════════════════════════════════════════════════════════════
-- BEGIN;
--   DROP FUNCTION IF EXISTS public.review_daily_record(text, uuid, text, text);
--   DROP INDEX IF EXISTS public.idx_egg_production_review;
--   DROP INDEX IF EXISTS public.idx_mortality_review;
--   DROP INDEX IF EXISTS public.idx_feed_consumption_review;
--   DROP TRIGGER IF EXISTS trg_stamp_egg_production_review  ON public.egg_production;
--   DROP TRIGGER IF EXISTS trg_stamp_mortality_review       ON public.mortality;
--   DROP TRIGGER IF EXISTS trg_stamp_feed_consumption_review ON public.feed_consumption;
--   DROP FUNCTION IF EXISTS public.stamp_record_review();
--   -- الأعمدة تُترك عمداً (حذفها يفقد قرارات مراجعة تاريخية). لحذفها فعلاً:
--   -- ALTER TABLE public.egg_production   DROP CONSTRAINT IF EXISTS egg_production_review_status_check;
--   -- ALTER TABLE public.mortality        DROP CONSTRAINT IF EXISTS mortality_review_status_check;
--   -- ALTER TABLE public.feed_consumption DROP CONSTRAINT IF EXISTS feed_consumption_review_status_check;
--   -- ALTER TABLE public.egg_production   DROP CONSTRAINT IF EXISTS egg_production_review_note_check;
--   -- ALTER TABLE public.mortality        DROP CONSTRAINT IF EXISTS mortality_review_note_check;
--   -- ALTER TABLE public.feed_consumption DROP CONSTRAINT IF EXISTS feed_consumption_review_note_check;
--   -- ALTER TABLE public.egg_production   DROP COLUMN IF EXISTS review_status, DROP COLUMN IF EXISTS review_note, DROP COLUMN IF EXISTS reviewed_by, DROP COLUMN IF EXISTS reviewed_at;
--   -- ALTER TABLE public.mortality        DROP COLUMN IF EXISTS review_status, DROP COLUMN IF EXISTS review_note, DROP COLUMN IF EXISTS reviewed_by, DROP COLUMN IF EXISTS reviewed_at;
--   -- ALTER TABLE public.feed_consumption DROP COLUMN IF EXISTS review_status, DROP COLUMN IF EXISTS review_note, DROP COLUMN IF EXISTS reviewed_by, DROP COLUMN IF EXISTS reviewed_at;
--
--   -- إعادة الدالتين إلى CASE الثابت (المصدر السابق بالحرف)
--   CREATE OR REPLACE FUNCTION public.sync_can_write(p_role text, p_table text)
--   RETURNS boolean LANGUAGE sql IMMUTABLE
--   SET search_path TO 'public', 'pg_temp'
--   AS $fn$
--       SELECT CASE p_role
--           WHEN 'worker' THEN p_table IN (
--               'egg_production','mortality','feed_consumption','feed_received',
--               'egg_dispatch','medications','revenue','dispatch_requests')
--           WHEN 'manager' THEN p_table IN (
--               'egg_production','mortality','feed_consumption','feed_received',
--               'egg_dispatch','medications','customers','flocks','expenses',
--               'payments','inventory_items','inventory_transactions',
--               'opening_balances','revenue','stock_adjustments',
--               'dispatch_requests','flock_movements')
--           WHEN 'system_admin' THEN p_table NOT IN ('users','farms')
--           ELSE false END;
--   $fn$;
--   CREATE OR REPLACE FUNCTION public.sync_can_read(p_role text, p_table text)
--   RETURNS boolean LANGUAGE sql IMMUTABLE
--   SET search_path TO 'public', 'pg_temp'
--   AS $fn$
--       SELECT CASE p_role
--           WHEN 'worker' THEN p_table IN (
--               'egg_production','mortality','feed_consumption','feed_received',
--               'egg_dispatch','medications','dispatch_requests','inventory_items')
--           WHEN 'manager' THEN p_table IN (
--               'egg_production','mortality','feed_consumption','feed_received',
--               'egg_dispatch','medications','customers','flocks','expenses',
--               'payments','inventory_items','inventory_transactions',
--               'opening_balances','revenue','stock_adjustments',
--               'dispatch_requests','flock_movements')
--           WHEN 'system_admin' THEN p_table NOT IN ('users','farms')
--           ELSE false END;
--   $fn$;
--   GRANT EXECUTE ON FUNCTION public.sync_can_read(text, text)  TO authenticated, service_role;
--   GRANT EXECUTE ON FUNCTION public.sync_can_write(text, text) TO authenticated, service_role;
--   DROP TABLE IF EXISTS public.sync_role_rules;
-- COMMIT;
-- ═════════════════════════════════════════════════════════════════════════════
