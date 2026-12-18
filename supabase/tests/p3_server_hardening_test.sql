-- ═════════════════════════════════════════════════════════════════════════════
-- p3_server_hardening_test.sql
-- اختبارات المرحلة الثالثة: عزل المدير بالمزرعة + تحصين الدوال + قرارات الطلب
-- يُشغَّل بصلاحية test_runner (non-superuser, NOBYPASSRLS) عبر run_all.py
--
-- ملاحظة: بيانات fixtures تُزرع بصلاحية postgres لأن test_runner لا يملك
-- INSERT على public.farms (بذور البنية، لا بيانات أعمال). كل فحص RLS يجري
-- بعد ذلك بصلاحية test_runner الحقيقية.
-- ═════════════════════════════════════════════════════════════════════════════
BEGIN;

CREATE SCHEMA IF NOT EXISTS tests;

CREATE OR REPLACE FUNCTION tests.p3_set_user(p_user uuid) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
    IF p_user IS NULL THEN
        PERFORM set_config('request.jwt.claims', '', true);
    ELSE
        PERFORM set_config('request.jwt.claims',
            jsonb_build_object('sub', p_user, 'role', 'authenticated')::text, true);
    END IF;
    PERFORM set_config('app.skip_sync_trigger', 'off', true);
END
$$;

CREATE OR REPLACE FUNCTION tests.p3_assert(p_label text, p_cond boolean, p_detail text DEFAULT '')
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    IF p_cond IS TRUE THEN
        RAISE NOTICE 'PASS [%] %', p_label, p_detail;
    ELSE
        RAISE EXCEPTION 'FAIL [%] %', p_label, p_detail;
    END IF;
END
$$;

REVOKE ALL ON FUNCTION tests.p3_set_user(uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION tests.p3_assert(text, boolean, text) FROM PUBLIC;

-- حارس: لا تُشغّل بصلاحية مفرطة
DO $guard$
BEGIN
    IF current_user <> 'test_runner' THEN
        RAISE EXCEPTION 'ABORT: run as test_runner (got %)', current_user;
    END IF;
END
$guard$;

-- ═════════════════════════════════════════════════════════════════════════════
-- M0) بذور الاختبار (postgres: بيانات مرجعية لا بيانات أعمال)
-- ═════════════════════════════════════════════════════════════════════════════
SET LOCAL ROLE postgres;

-- ملاحظة: القيم تلتزم بقوائم expenses_category_check / revenue_category_check
INSERT INTO public.expenses (id, farm_id, date, category, description, amount)
VALUES ('0e000000-0000-0000-0000-0000000000a1',
        '00000000-0000-0000-0000-000000000001', current_date,
        'other', 'P3 seed farm A', 100),
       ('0e000000-0000-0000-0000-0000000000b1',
        '00000000-0000-0000-0000-000000000002', current_date,
        'other', 'P3 seed farm B', 200);

INSERT INTO public.revenue (id, farm_id, date, category, amount)
VALUES ('0f000000-0000-0000-0000-0000000000b1',
        '00000000-0000-0000-0000-000000000002', current_date, 'eggSales', 300);

SET LOCAL ROLE test_runner;

DO $$
BEGIN
    RAISE NOTICE 'PASS [M0.1] بذور الاختبار جاهزة';
END
$$;

-- ═════════════════════════════════════════════════════════════════════════════
-- M1) عزل المدير بالمزرعة — user_manages_farm وليس الدور وحده
-- ═════════════════════════════════════════════════════════════════════════════

SELECT tests.p3_set_user('00000000-0000-0000-0000-00000000000a');

SELECT tests.p3_assert('M1.1 مدير A يرى مصروف مزرعته',
    (SELECT count(*) FROM public.expenses
      WHERE id = '0e000000-0000-0000-0000-0000000000a1') = 1,
    'صف مزرعته مرئي');

SELECT tests.p3_assert('M1.2 مدير A لا يرى مصروف مزرعة B',
    (SELECT count(*) FROM public.expenses
      WHERE id = '0e000000-0000-0000-0000-0000000000b1') = 0,
    'صف المزرعة الأخرى محجوب');

SELECT tests.p3_assert('M1.3 مدير A لا يرى إيرادات مزرعة B',
    (SELECT count(*) FROM public.revenue
      WHERE id = '0f000000-0000-0000-0000-0000000000b1') = 0,
    'revenue محجوبة عبر نفس القيد');

-- M1.4 الكتابة على مزرعة أخرى مرفوضة — نتحقق من الأثر الفعلي لا من نوع الاستثناء
DO $$
DECLARE v_denied boolean := false; v_visible bigint;
BEGIN
    BEGIN
        INSERT INTO public.expenses (farm_id, date, category, description, amount)
        VALUES ('00000000-0000-0000-0000-000000000002', current_date,
                'other', 'cross-farm write attempt', 1);
    EXCEPTION WHEN insufficient_privilege THEN
        v_denied := true; -- الرفض المتوقع من RLS (SQLSTATE 42501)
    END;

    -- حتى لو لم يُرفع خطأ، لا يجوز أن يصبح الصف مرئياً لمدير A
    SELECT count(*) INTO v_visible FROM public.expenses
     WHERE farm_id = '00000000-0000-0000-0000-000000000002'
       AND description = 'cross-farm write attempt';

    IF v_visible > 0 THEN
        RAISE EXCEPTION 'FAIL [M1.4] مدير A أنشأ/رأى مصروفاً على مزرعة B';
    END IF;
    IF v_denied THEN
        RAISE NOTICE 'PASS [M1.4] كتابة مدير A على مزرعة B مرفوضة (42501)';
    ELSE
        RAISE NOTICE 'PASS [M1.4] كتابة مدير A على مزرعة B محجوبة بلا أثر';
    END IF;
END
$$;

-- M1.5 system_admin يتجاوز قيد المزرعة عمداً
SELECT tests.p3_set_user('00000000-0000-0000-0000-00000000000e');
SELECT tests.p3_assert('M1.5 system_admin يرى المزرعتين',
    (SELECT count(*) FROM public.expenses
      WHERE id IN ('0e000000-0000-0000-0000-0000000000a1',
                   '0e000000-0000-0000-0000-0000000000b1')) = 2,
    'is_system_admin() استثناء مقصود');

-- ═════════════════════════════════════════════════════════════════════════════
-- M2) anon محروم من الدوال الحساسة، والدخول ما زال يعمل
-- ═════════════════════════════════════════════════════════════════════════════

DO $$
DECLARE v_has boolean;
BEGIN
    v_has := has_function_privilege('anon', 'public.app_password_from_pin(text)', 'EXECUTE');
    IF v_has THEN
        RAISE EXCEPTION 'FAIL [M2.1] anon ما زال ينفّذ app_password_from_pin';
    END IF;
    RAISE NOTICE 'PASS [M2.1] anon محروم من app_password_from_pin';

    v_has := has_function_privilege('authenticated', 'public.app_password_from_pin(text)', 'EXECUTE');
    IF v_has THEN
        RAISE EXCEPTION 'FAIL [M2.2] authenticated ما زال ينفّذ app_password_from_pin';
    END IF;
    RAISE NOTICE 'PASS [M2.2] authenticated محروم من app_password_from_pin';

    v_has := has_function_privilege('anon', 'public.find_user_by_phone(text)', 'EXECUTE');
    IF NOT v_has THEN
        RAISE EXCEPTION 'FAIL [M2.3] anon فقد find_user_by_phone — تسجيل الدخول مكسور';
    END IF;
    RAISE NOTICE 'PASS [M2.3] anon يحتفظ بـ find_user_by_phone (لازم للدخول)';

    v_has := has_function_privilege('anon', 'public.check_login_allowed(text)', 'EXECUTE');
    IF NOT v_has THEN
        RAISE EXCEPTION 'FAIL [M2.4] anon فقد check_login_allowed — تسجيل الدخول مكسور';
    END IF;
    RAISE NOTICE 'PASS [M2.4] anon يحتفظ بـ check_login_allowed';

    IF NOT has_function_privilege('authenticated', 'public.user_manages_farm(uuid)', 'EXECUTE') THEN
        RAISE EXCEPTION 'FAIL [M2.5] user_manages_farm سُحبت — كل سياسات RLS ستتعطل';
    END IF;
    IF NOT has_function_privilege('authenticated', 'public.user_has_farm_access(uuid)', 'EXECUTE') THEN
        RAISE EXCEPTION 'FAIL [M2.5] user_has_farm_access سُحبت — كل سياسات RLS ستتعطل';
    END IF;
    RAISE NOTICE 'PASS [M2.5] دوال RLS ما زالت قابلة للتنفيذ';

    v_has := has_function_privilege('anon',
        'public.apply_inventory_system_delta(uuid,text,text,numeric,text,uuid,timestamptz)', 'EXECUTE');
    IF v_has THEN
        RAISE EXCEPTION 'FAIL [M2.6] anon ينفّذ apply_inventory_system_delta';
    END IF;
    RAISE NOTICE 'PASS [M2.6] anon محروم من apply_inventory_system_delta';
END
$$;

-- M2.7 محاولة فعلية: anon يستدعي find_user_by_phone بلا خطأ صلاحية
DO $$
DECLARE v_ok boolean := false;
BEGIN
    SET LOCAL ROLE anon;
    BEGIN
        PERFORM public.find_user_by_phone('000000000000');
        v_ok := true;
    EXCEPTION WHEN insufficient_privilege THEN
        v_ok := false;
    END;
    SET LOCAL ROLE test_runner;
    IF NOT v_ok THEN
        RAISE EXCEPTION 'FAIL [M2.7] anon ممنوع فعلياً من find_user_by_phone';
    END IF;
    RAISE NOTICE 'PASS [M2.7] anon يستدعي find_user_by_phone بلا خطأ صلاحية';
END
$$;

-- ═════════════════════════════════════════════════════════════════════════════
-- M3) الحذف يفشل بصدق عندما تفشل كتابة sync_changes (لا ابتلاع صامت)
-- ═════════════════════════════════════════════════════════════════════════════
-- نُفرغ المطالبات عن قصد: populate_sync_changes ينسحب عندما يكون auth.uid()
-- فارغاً، فيبقى trg_sync_tombstone_* هو الكاتب الوحيد لـ sync_changes.
-- بدون ذلك يرمي القيد على أثر populate لا على أثر الـ tombstone، فيصبح
-- الاختبار يقيس التريغّر الخطأ.
SELECT tests.p3_set_user(NULL);

SET LOCAL ROLE postgres;

DO $$
DECLARE v_raised boolean := false;
BEGIN
    INSERT INTO public.farms (id, name, owner_id)
    VALUES ('00000000-0000-0000-0000-0000000000fd', 'P3_DELETE_PROBE', NULL);

    INSERT INTO public.customers (id, farm_id, name, phone)
    VALUES ('00000000-0000-0000-0000-0000000000c9',
            '00000000-0000-0000-0000-0000000000fd', 'p3 cust', '07700009999');

    -- نجبر كتابة الأثر على الفشل بقيد مؤقت.
    -- NOT VALID ضروري: صف الـ INSERT نفسه أنشأ أثراً بنفس record_id،
    -- فبدون NOT VALID يرفض ALTER CONSTRAINT الصفوف الموجودة مسبقاً.
    ALTER TABLE public.sync_changes
      ADD CONSTRAINT zz_p3_probe
      CHECK (record_id <> '00000000-0000-0000-0000-0000000000c9') NOT VALID;

    BEGIN
        DELETE FROM public.customers WHERE id = '00000000-0000-0000-0000-0000000000c9';
    EXCEPTION WHEN raise_exception THEN
        v_raised := true;
    END;

    IF NOT v_raised THEN
        RAISE EXCEPTION 'FAIL [M3.1] فشل أثر المزامنة ابتُلع صامتاً ولم يُرفع خطأ';
    END IF;
    RAISE NOTICE 'PASS [M3.1] فشل الأثر يرفع خطأ ولا يُبتلع';

    IF NOT EXISTS (SELECT 1 FROM public.customers
                    WHERE id = '00000000-0000-0000-0000-0000000000c9') THEN
        RAISE EXCEPTION 'FAIL [M3.2] الحذف مرّ رغم فشل الأثر — ذرّية مكسورة';
    END IF;
    RAISE NOTICE 'PASS [M3.2] الحذف بقي ذرّياً (الصف لم يُحذف)';

    ALTER TABLE public.sync_changes DROP CONSTRAINT zz_p3_probe;
END
$$;

-- M3.3 حذف مزرعة كاملة لا يفشل بسبب cascade (23503 يُحوَّل تحذيراً)
DO $$
DECLARE v_ok boolean := false;
BEGIN
    INSERT INTO public.farms (id, name, owner_id)
    VALUES ('00000000-0000-0000-0000-0000000000fc', 'P3_CASCADE_PROBE', NULL);
    INSERT INTO public.customers (id, farm_id, name, phone)
    VALUES ('00000000-0000-0000-0000-0000000000c8',
            '00000000-0000-0000-0000-0000000000fc', 'cascade cust', '07700009998');

    BEGIN
        DELETE FROM public.farms WHERE id = '00000000-0000-0000-0000-0000000000fc';
        v_ok := true;
    EXCEPTION WHEN OTHERS THEN
        v_ok := false;
    END;

    IF NOT v_ok THEN
        RAISE EXCEPTION 'FAIL [M3.3] حذف المزرعة فشل — تحصين الأثر كسر الـ cascade';
    END IF;
    RAISE NOTICE 'PASS [M3.3] حذف المزرعة cascade يعمل (23503 يُحوَّل تحذيراً)';
END
$$;

SET LOCAL ROLE test_runner;

-- ═════════════════════════════════════════════════════════════════════════════
-- M4) dispatch_requests: notes + طبع القرار على الخادم
-- ═════════════════════════════════════════════════════════════════════════════

SELECT tests.p3_set_user('00000000-0000-0000-0000-00000000000a');

DO $$
DECLARE v_res jsonb;
BEGIN
    SELECT public.sync_records_batch(jsonb_build_array(jsonb_build_object(
        'table_name','dispatch_requests','operation','insert',
        'operation_id','3a000000-0000-0000-0000-000000000001',
        'record_id','3b000000-0000-0000-0000-000000000001',
        'farm_id','00000000-0000-0000-0000-000000000001',
        'data', jsonb_build_object(
            'cartons',5,'trays',1,'total_eggs',150,'stock_eggs',150,
            'notes','ملاحظة يجب أن تُحفظ')
    ))) INTO v_res;

    IF (v_res->>'affected')::int <> 1 THEN
        RAISE EXCEPTION 'FAIL [M4.1] إنشاء طلب البيان فشل: %', v_res::text;
    END IF;
    RAISE NOTICE 'PASS [M4.1] إنشاء طلب بيان ناجح';
END
$$;

SELECT tests.p3_assert('M4.2 notes محفوظة على الخادم',
    (SELECT notes FROM public.dispatch_requests
      WHERE id='3b000000-0000-0000-0000-000000000001') = 'ملاحظة يجب أن تُحفظ',
    'العمود لم يعد يُهمَل في قائمة السماح');

SELECT tests.p3_assert('M4.3 الطلب يبدأ pending بلا قرار',
    (SELECT status = 'pending' AND decided_at IS NULL AND decided_by IS NULL
       FROM public.dispatch_requests WHERE id='3b000000-0000-0000-0000-000000000001'),
    'لا قرار قبل الاعتماد');

-- M4.4 المدير يعتمد ويحاول تزوير decided_by/decided_at
DO $$
DECLARE v_ver bigint;
BEGIN
    SELECT version INTO v_ver FROM public.dispatch_requests
     WHERE id='3b000000-0000-0000-0000-000000000001';

    PERFORM public.sync_records_batch(jsonb_build_array(jsonb_build_object(
        'table_name','dispatch_requests','operation','update',
        'operation_id','3a000000-0000-0000-0000-000000000002',
        'record_id','3b000000-0000-0000-0000-000000000001',
        'farm_id','00000000-0000-0000-0000-000000000001',
        'previous_version', v_ver,
        'data', jsonb_build_object(
            'status','approved',
            'decided_by','99999999-9999-9999-9999-999999999999',
            'decided_at','1990-01-01T00:00:00Z')
    )));
END
$$;

SELECT tests.p3_assert('M4.4 الاعتماد يطبَع decided_by بالمتصل الحقيقي',
    (SELECT decided_by FROM public.dispatch_requests
      WHERE id='3b000000-0000-0000-0000-000000000001')
      = '00000000-0000-0000-0000-00000000000a'::uuid,
    'التزوير في الحمولة أُبطل');

SELECT tests.p3_assert('M4.5 الاعتماد يطبَع decided_at بالخادم',
    (SELECT decided_at > now() - interval '10 minutes'
       FROM public.dispatch_requests
      WHERE id='3b000000-0000-0000-0000-000000000001'),
    'الوقت من NOW() لا من العميل');

SELECT tests.p3_assert('M4.6 الحالة أصبحت approved',
    (SELECT status FROM public.dispatch_requests
      WHERE id='3b000000-0000-0000-0000-000000000001') = 'approved',
    'القرار مطبّق');

-- M4.7 الرفض يطبَع أيضاً
DO $$
DECLARE v_ver bigint;
BEGIN
    SELECT version INTO v_ver FROM public.dispatch_requests
     WHERE id='3b000000-0000-0000-0000-000000000001';

    PERFORM public.sync_records_batch(jsonb_build_array(jsonb_build_object(
        'table_name','dispatch_requests','operation','update',
        'operation_id','3a000000-0000-0000-0000-000000000003',
        'record_id','3b000000-0000-0000-0000-000000000001',
        'farm_id','00000000-0000-0000-0000-000000000001',
        'previous_version', v_ver,
        'data', jsonb_build_object('status','rejected')
    )));
END
$$;

SELECT tests.p3_assert('M4.7 الرفض يطبَع قراراً',
    (SELECT status='rejected' AND decided_by IS NOT NULL AND decided_at IS NOT NULL
       FROM public.dispatch_requests WHERE id='3b000000-0000-0000-0000-000000000001'),
    'الرفض قرار أيضاً');

-- M4.8 العودة إلى pending تمسح القرار
DO $$
DECLARE v_ver bigint;
BEGIN
    SELECT version INTO v_ver FROM public.dispatch_requests
     WHERE id='3b000000-0000-0000-0000-000000000001';

    PERFORM public.sync_records_batch(jsonb_build_array(jsonb_build_object(
        'table_name','dispatch_requests','operation','update',
        'operation_id','3a000000-0000-0000-0000-000000000004',
        'record_id','3b000000-0000-0000-0000-000000000001',
        'farm_id','00000000-0000-0000-0000-000000000001',
        'previous_version', v_ver,
        'data', jsonb_build_object('status','pending')
    )));
END
$$;

SELECT tests.p3_assert('M4.8 العودة إلى pending تمسح القرار',
    (SELECT decided_at IS NULL AND decided_by IS NULL
       FROM public.dispatch_requests WHERE id='3b000000-0000-0000-0000-000000000001'),
    'لا قرار معلّق على طلب غير محسوم');

-- M4.9 مدير مزرعة أخرى لا يرى الطلب ولا يعدّله
SELECT tests.p3_set_user('00000000-0000-0000-0000-00000000000c');

SELECT tests.p3_assert('M4.9 مدير B لا يرى طلب مزرعة A',
    (SELECT count(*) FROM public.dispatch_requests
      WHERE id='3b000000-0000-0000-0000-000000000001') = 0,
    'RLS يعزل الطلب');

DO $$
DECLARE v_res jsonb;
BEGIN
    SELECT public.sync_records_batch(jsonb_build_array(jsonb_build_object(
        'table_name','dispatch_requests','operation','update',
        'operation_id','3a000000-0000-0000-0000-000000000005',
        'record_id','3b000000-0000-0000-0000-000000000001',
        'farm_id','00000000-0000-0000-0000-000000000001',
        'previous_version', 1,
        'data', jsonb_build_object('status','approved')
    ))) INTO v_res;

    IF v_res->'errors'->>0 IS NULL
       OR position('AUTHORIZATION_DENIED' in (v_res->'errors'->0->>'message')) = 0 THEN
        RAISE EXCEPTION 'FAIL [M4.10] مدير B لم يُرفض على طلب مزرعة A: %', v_res::text;
    END IF;
    RAISE NOTICE 'PASS [M4.10] مدير B مرفوض على طلب مزرعة A';
END
$$;

-- ═════════════════════════════════════════════════════════════════════════════
-- M5) inventory_transactions: العمود farm_id + المزامنة الكاملة
-- ═════════════════════════════════════════════════════════════════════════════

SELECT tests.p3_set_user('00000000-0000-0000-0000-00000000000a');

DO $$
DECLARE v_res jsonb;
BEGIN
    SELECT public.sync_records_batch(jsonb_build_array(jsonb_build_object(
        'table_name','inventory_transactions','operation','insert',
        'operation_id','5a000000-0000-0000-0000-000000000001',
        'record_id','5b000000-0000-0000-0000-000000000001',
        'farm_id','00000000-0000-0000-0000-000000000001',
        'data', jsonb_build_object(
            'item_id',(SELECT id FROM public.inventory_items
                        WHERE farm_id='00000000-0000-0000-0000-000000000001' LIMIT 1),
            'type','in','quantity',5,'note','p3 probe')
    ))) INTO v_res;

    IF (v_res->>'affected')::int <> 1 THEN
        RAISE EXCEPTION 'FAIL [M5.1] إدراج حركة المخزون فشل: %', v_res::text;
    END IF;
    RAISE NOTICE 'PASS [M5.1] إدراج حركة المخزون عبر المزامنة ناجح';
END
$$;

SELECT tests.p3_assert('M5.2 farm_id للحركة مملوء على الخادم',
    (SELECT farm_id FROM public.inventory_transactions
      WHERE id='5b000000-0000-0000-0000-000000000001')
      = '00000000-0000-0000-0000-000000000001'::uuid,
    'العمود الجديد أُدخل من مظروف السجل');

-- M5.3 الحذف عبر المزامنة (كان يفشل: record "old" has no field "farm_id")
DO $$
DECLARE v_res jsonb; v_ver bigint;
BEGIN
    SELECT version INTO v_ver FROM public.inventory_transactions
     WHERE id='5b000000-0000-0000-0000-000000000001';

    SELECT public.sync_records_batch(jsonb_build_array(jsonb_build_object(
        'table_name','inventory_transactions','operation','delete',
        'operation_id','5a000000-0000-0000-0000-000000000002',
        'record_id','5b000000-0000-0000-0000-000000000001',
        'farm_id','00000000-0000-0000-0000-000000000001',
        'previous_version', v_ver,
        'data','{}'::jsonb
    ))) INTO v_res;

    IF (v_res->>'affected')::int <> 1 THEN
        RAISE EXCEPTION 'FAIL [M5.3] حذف حركة المخزون فشل: %', v_res::text;
    END IF;
    RAISE NOTICE 'PASS [M5.3] حذف حركة المخزون عبر المزامنة ناجح';
END
$$;

SELECT tests.p3_assert('M5.4 الحركة حُذفت حذفاً لطيفاً',
    (SELECT deleted_at IS NOT NULL FROM public.inventory_transactions
      WHERE id='5b000000-0000-0000-0000-000000000001'),
    'deleted_at مملوء');

SELECT tests.p3_assert('M5.5 المدير يملك كتابة flock_movements',
    public.sync_can_write('manager','flock_movements'),
    'الجدول أُدخل طبقة المزامنة');

SELECT tests.p3_assert('M5.6 العامل لا يملك كتابة flock_movements',
    NOT public.sync_can_write('worker','flock_movements'),
    'الصلاحية تبقى للمدير فقط');

SELECT tests.p3_assert('M5.7 stock_adjustments في قائمة كتابة المدير',
    public.sync_can_write('manager','stock_adjustments'),
    'كان مطلوباً صراحة');

DO $$
BEGIN
    RAISE NOTICE '=== p3_server_hardening_test: جميع الفحوص نجحت ===';
END
$$;

ROLLBACK;
