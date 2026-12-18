-- ============================================================================
-- المرحلة الثالثة — ROLLBACK: تجريد التحصين الأمني للخادم
-- ============================================================================
--  يَعْكِس 20261005000000_server_security_hardening.sql
--  للتنفيذ:
--      psql -f supabase/migrations/20261005000001_rollback_server_security_hardening.sql
--
--  ملاحظة: build_test_db.py يتخطى أي ملف يحوي "rollback"، فلا يُطبَّق تلقائياً.
--
--  ⚠ ما يفقده هذا الملف
--    1) حذف notes من قائمة السماح يُعيد إسقاط ملاحظات المستخدم بصمت عند المزامنة.
--    2) إعادة decided_at/decided_by إلى قائمة السماح تُعيد التزوير من العميل.
--    3) DROP COLUMN لعمود farm_id يُفقد كل ربط مزرعة تمت تعبئته للحركات.
--       لذلك لا نحذف الأعمدة هنا (راجع القسم 1 أدناه).
--    4) إعادة الثغرة الأصلية: ابتلاع أخطاء الأثر (EXCEPTION WHEN OTHERS THEN NULL)
--       وفتح سياسة المدير على كل المزارع.
--
--  IDEMPOTENT. إعادة التنفيذ آمنة.
-- ============================================================================

BEGIN;
SET LOCAL lock_timeout = '10s';

-- ────────────────────────────────────────────────────────────────────────────
-- 1) الأعمدة المضافة: نُبقيها عمداً.
--    DROP COLUMN على notes أو inventory_transactions.farm_id يمحو بيانات
--    أُدخلت بعد الترقية، وهو تدمير لا رجعة فيه مقابل استعادة شكل مخطط قديم.
--    العمود الزائد غير ضار: العمودان قابلان للـ NULL ولا يعتمد عليهما قارئ.
--    من يريد الحذف فعلاً فليتحقق أولاً:
--        SELECT count(*) FROM public.dispatch_requests WHERE notes IS NOT NULL;
--        SELECT count(*) FROM public.inventory_transactions WHERE farm_id IS NOT NULL;
-- ────────────────────────────────────────────────────────────────────────────

-- ────────────────────────────────────────────────────────────────────────────
-- 2) إسقاط محفّز طبع القرار (يعيد القرار إلى العميل، أي الثغرة الأصلية)
-- ────────────────────────────────────────────────────────────────────────────
DROP TRIGGER IF EXISTS trg_stamp_dispatch_decision ON public.dispatch_requests;
DROP FUNCTION IF EXISTS public.stamp_dispatch_decision();

-- ────────────────────────────────────────────────────────────────────────────
-- 3) إعادة قيود RLS إلى حالتها السابقة (بلا FORCE)
--    ملاحظة: هذا يُعطّل الحماية الإضافية ضد مالك الجدول المتجاوز للـ RLS.
-- ────────────────────────────────────────────────────────────────────────────
DO $rb$
DECLARE
    t text;
BEGIN
    FOREACH t IN ARRAY ARRAY[
        'payments', 'expenses', 'revenue',
        'opening_balances', 'inventory_items', 'stock_adjustments'
    ]
    LOOP
        IF to_regclass('public.' || t) IS NOT NULL THEN
            EXECUTE format('ALTER TABLE public.%I NO FORCE ROW LEVEL SECURITY', t);
        END IF;
    END LOOP;
    RAISE NOTICE 'ROLLBACK: FORCE RLS أُزيل عن الجداول المالية';
END;
$rb$;

-- ────────────────────────────────────────────────────────────────────────────
-- 4) audit_log: إعادة منح INSERT للمصادَقين (كان ar قبل التحصين)
--    المنح وحده لا يفتح الكتابة: لا توجد سياسة INSERT، فالـ RLS يمنعها.
--    أُعيد للأمانة التاريخية فقط.
-- ────────────────────────────────────────────────────────────────────────────
GRANT INSERT ON public.audit_log TO authenticated;

-- ────────────────────────────────────────────────────────────────────────────
-- 5) إعادة منح EXECUTE على الدوال الحسّاسة
--    ⚠ هذا يفتح app_password_from_pin للزائر (anon) و authenticated مرة أخرى.
--    الدالة تُرجع سرّ PIN، ففتحها لغير المصادَق ثغرة حقيقية.
-- ────────────────────────────────────────────────────────────────────────────
GRANT EXECUTE ON FUNCTION public.app_password_from_pin(text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.apply_inventory_system_delta(uuid, text, text, numeric, text, uuid, timestamptz) TO PUBLIC;
GRANT EXECUTE ON FUNCTION public.ensure_inventory_system_item(uuid, text, text, numeric) TO PUBLIC;
GRANT EXECUTE ON FUNCTION public.backfill_inventory_trays(uuid) TO PUBLIC;

-- ────────────────────────────────────────────────────────────────────────────
-- 6) إعادة قوائم القراءة والكتابة إلى ما قبل التحصين (بلا flock_movements)
-- ────────────────────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.sync_can_write(p_role text, p_table text)
 RETURNS boolean
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$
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
                'dispatch_requests'
            )
            WHEN 'system_admin' THEN p_table NOT IN ('users', 'farms')
            ELSE false
        END;
$function$;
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
                'feed_received', 'egg_dispatch', 'medications', 'revenue',
                'dispatch_requests', 'inventory_items'
            )
            WHEN 'manager' THEN p_table IN (
                'egg_production', 'mortality', 'feed_consumption',
                'feed_received', 'egg_dispatch', 'medications',
                'customers', 'flocks', 'expenses', 'payments',
                'inventory_items', 'inventory_transactions',
                'opening_balances', 'revenue', 'stock_adjustments',
                'dispatch_requests'
            )
            WHEN 'system_admin' THEN p_table NOT IN ('users', 'farms')
            ELSE false
        END;
$function$;

-- ────────────────────────────────────────────────────────────────────────────
-- 7) إعادة محفّز الأثر إلى صيغته المبتلِعة للخطأ (الثغرة الأصلية)
--    بعد هذا السطر يعود فشل توثيق الحذف صامتاً: الحذف ينجح والأثر يضيع.
-- ────────────────────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.sync_tombstone_after_delete()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
    IF current_setting('app.skip_sync_trigger', true) = 'on' THEN
        RETURN OLD;
    END IF;

    IF OLD.farm_id IS NULL THEN
        RETURN OLD;
    END IF;

    BEGIN
        INSERT INTO public.sync_changes (table_name, record_id, operation, farm_id, user_id, payload, device_id)
        VALUES (
            TG_TABLE_NAME,
            OLD.id,
            'DELETE',
            OLD.farm_id,
            auth.uid(),
            jsonb_build_object('id', OLD.id),
            NULLIF(current_setting('app.device_id', true), '')
        );
    EXCEPTION WHEN OTHERS THEN
        NULL; -- توثيق الحذف غير حرج للعملية نفسها
    END;

    RETURN OLD;
END;
$function$;
-- ────────────────────────────────────────────────────────────────────────────
-- 8) إعادة سياسة المدير إلى نطاقها غير المقيّد بالمزرعة (الثغرة الأصلية)
--    ملاحظة: الدالة نائمة (لا سياستها مستخدمة)، فالأثر وقائي فقط.
-- ────────────────────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.ensure_manager_policies(p_table name)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
    EXECUTE format('DROP POLICY IF EXISTS mgr_all ON %I', p_table);
    EXECUTE format('CREATE POLICY mgr_all ON %I FOR ALL TO authenticated USING (is_system_admin() OR current_user_role() = ''manager'') WITH CHECK (is_system_admin() OR current_user_role() = ''manager'')', p_table);
END;
$function$;
-- ────────────────────────────────────────────────────────────────────────────
-- 9) إعادة محفّز المزامنة إلى قراءة farm_id عبر الانضمام أولاً
--    يعيد عيباً كامناً: حركة مخزون حُذف صنفها نهائياً تفقد مزرعتها ويضيع أثرها.
-- ────────────────────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.populate_sync_changes()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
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

    IF TG_TABLE_NAME = 'inventory_transactions' THEN
        SELECT i.farm_id INTO v_farm_id
          FROM public.inventory_items i
         WHERE i.id = COALESCE(NEW.item_id, OLD.item_id);
    ELSE
        -- to_jsonb لا يرمي عند غياب الحقل، بعكس NEW.farm_id المباشر
        v_farm_id := COALESCE(
            (to_jsonb(NEW) ->> 'farm_id')::uuid,
            (to_jsonb(OLD) ->> 'farm_id')::uuid
        );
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
$function$;
-- ────────────────────────────────────────────────────────────────────────────
-- 10) إعادة دالة الدفعة إلى نسختها السابقة
--     تعيد decided_at/decided_by إلى قائمة السماح وتُسقط notes منها.
-- ────────────────────────────────────────────────────────────────────────────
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
            WHEN 'dispatch_requests'
            THEN v_allowed_cols := CASE
                    WHEN v_user_role = 'manager'
                        THEN ARRAY['flock_id','customer_id','cartons','trays',
                                    'total_eggs','stock_eggs','status','worker_id',
                                    'decided_at','decided_by']
                    ELSE ARRAY['flock_id','customer_id','cartons','trays',
                                'total_eggs','stock_eggs']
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

                v_cols := ARRAY['id','farm_id','version'];
                v_vals := ARRAY[
                    quote_literal(v_record_id::text),
                    quote_literal(v_farm::text),
                    '1'
                ];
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
$function$;
-- ────────────────────────────────────────────────────────────────────────────
-- 11) تحقّق: يجب أن تعود الثغرات الأصلية قائمة
-- ────────────────────────────────────────────────────────────────────────────
DO $rb_verify$
DECLARE
    v_src          text;
    v_blk          text;
    v_tomb_swallow boolean;
BEGIN
    -- نفحص كتلة dispatch_requests وحدها: كلمة notes مشروعة في جداول أخرى
    -- (medications و egg_dispatch و feed_received...)، ففحص الدالة كلها يعطي
    -- نتيجة كاذبة. هذه الكتلة هي موضع الخلل بالتحديد.
    SELECT prosrc INTO v_src FROM pg_proc WHERE proname = 'sync_records_batch';
    v_blk := substr(v_src, strpos(v_src, 'WHEN ''dispatch_requests'''), 420);

    IF v_blk LIKE '%''notes''%' THEN
        RAISE EXCEPTION 'ROLLBACK FAIL: notes ما زال في قائمة سماح dispatch_requests';
    END IF;
    IF v_blk NOT LIKE '%''decided_by''%' THEN
        RAISE EXCEPTION 'ROLLBACK FAIL: decided_by لم يعد إلى قائمة سماح dispatch_requests';
    END IF;

    SELECT prosrc LIKE '%EXCEPTION WHEN OTHERS THEN%'
           AND prosrc LIKE '%NULL;%' INTO v_tomb_swallow
      FROM pg_proc WHERE proname = 'sync_tombstone_after_delete';

    IF NOT v_tomb_swallow THEN
        RAISE EXCEPTION 'ROLLBACK FAIL: محفّز الأثر لم يعد مبتلِعاً للخطأ';
    END IF;

    IF public.sync_can_write('manager', 'flock_movements') THEN
        RAISE EXCEPTION 'ROLLBACK FAIL: flock_movements ما زال في قائمة المدير';
    END IF;

    -- تأكيد عودة المنح: الدوال الداخلية رجعت لـ PUBLIC، والـ PIN رجع لـ anon.
    IF NOT has_function_privilege('anon', 'public.ensure_inventory_system_item(uuid,text,text,numeric)', 'EXECUTE') THEN
        RAISE EXCEPTION 'ROLLBACK FAIL: anon لم يستعد EXECUTE على ensure_inventory_system_item';
    END IF;

    IF NOT has_function_privilege('anon', 'public.app_password_from_pin(text)', 'EXECUTE') THEN
        RAISE EXCEPTION 'ROLLBACK FAIL: anon لم يستعد EXECUTE على app_password_from_pin';
    END IF;

    RAISE NOTICE '=== rollback 20261005000000: عادت الحالة السابقة كما هو متوقع ===';
END;
$rb_verify$;

COMMIT;
