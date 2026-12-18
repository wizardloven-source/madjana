-- ═══════════════════════════════════════════════════════════════════════
-- FIX-3: مسار ذرّي لتسجيل حركة مخزون على صنف يدوي (غير نظامي)
--
-- المشكلة التي يعالجها هذا الترحيل:
--   كان `SupabaseInventoryDatasource.insertTransaction` يُنفّذ استدعاءين
--   منفصلين عبر PostgREST:
--     1) INSERT INTO inventory_transactions
--     2) UPDATE inventory_items SET quantity = <الجديد>
--   والثاني **لا يمكن أن ينجح أبداً** لأن `protect_inventory_quantity`
--   يمنع أي تغيير في `quantity` ما لم يُضبط
--   `app.allow_inventory_update = 'on'`، وهو ما لا يملك العميل صلاحية فعله.
--   النتيجة: صفّ دفتر حركة يُسجَّل بلا أي تغيير مقابل في الرصيد ⇒ انحراف دائم
--   بين الدفتر والكمية، إضافةً إلى عدم ذرّية الاستدعاءين.
--
-- الحل:
--   دالة SECURITY DEFINER واحدة تُنفّذ الخطوتين في معاملة واحدة، تماماً على
--   نمط `apply_inventory_system_delta` القائم (ضبط الـGUC داخلياً ثم UPDATE
--   ثم INSERT في الدفتر). الفرق أن هذه الدالة تخدم الأصناف اليدوية أيضاً
--   (system_key IS NULL) لا عناصر النظام فقط.
--
-- ملاحظات أمنية:
--   * لا تُقبل `p_farm_id` من العميل — تُشتق من الصف نفسه، فلا يمكن حقن
--     مزرعة أخرى.
--   * تُعيد التحقّق من صلاحية المدير على المزرعة داخل الدالة، لأن
--     SECURITY DEFINER يتجاوز RLS.
--   * قيم `type` محصورة في 'in'/'out' فقط.
--   * `p_quantity` يجب أن تكون > 0.
--   * تُرفض الكمية السالبة برسالة عربية واضحة بدل خطأ trigger خام.
--
-- قابلية التراجع: إسقاط الدالة وحدها (`DROP FUNCTION`) يُلغي الترحيل بالكامل؛
-- لا تغيير في بنية الجداول ولا في البيانات.
-- ═══════════════════════════════════════════════════════════════════════

BEGIN;

CREATE OR REPLACE FUNCTION public.apply_inventory_transaction(
    p_item_id uuid,
    p_is_input boolean,
    p_quantity numeric,
    p_note text DEFAULT NULL,
    p_user_id uuid DEFAULT NULL
)
RETURNS public.inventory_items
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = 'public', 'pg_temp'
AS $function$
DECLARE
    v_item      public.inventory_items;
    v_delta     numeric;
    v_new_qty   numeric;
    v_type      text;
BEGIN
    -- ── 1) التحقّق من المدخلات ──────────────────────────────────────
    IF p_item_id IS NULL THEN
        RAISE EXCEPTION 'معرّف الصنف مطلوب';
    END IF;

    IF p_quantity IS NULL OR p_quantity <= 0 THEN
        RAISE EXCEPTION 'كمية الحركة يجب أن تكون أكبر من صفر';
    END IF;

    -- ── 2) قراءة الصنف وقفله (يمنع سباق تعديلين متزامنين) ──────────
    SELECT * INTO v_item
      FROM public.inventory_items
     WHERE id = p_item_id
       AND deleted_at IS NULL
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'الصنف غير موجود أو محذوف';
    END IF;

    -- ── 3) إعادة التحقّق من الصلاحية (SECURITY DEFINER يتجاوز RLS) ─
    IF NOT (public.user_manages_farm(v_item.farm_id) OR public.is_system_admin()) THEN
        RAISE EXCEPTION 'غير مصرّح بتعديل مخزون هذه المزرعة';
    END IF;

    -- ── 4) حساب الاتجاه والرصيد الجديد ─────────────────────────────
    v_type  := CASE WHEN p_is_input THEN 'in' ELSE 'out' END;
    v_delta := CASE WHEN p_is_input THEN p_quantity ELSE -p_quantity END;
    v_new_qty := COALESCE(v_item.quantity, 0) + v_delta;

    -- رسالة عربية واضحة بدل استثناء trigger الخام.
    -- (عناصر النظام لها استثناء في trigger يسمح بالسالب مع تحذير فقط.)
    IF v_new_qty < 0 AND v_item.system_key IS NULL THEN
        RAISE EXCEPTION 'الكمية المتوفرة (%) لا تكفي للصرف المطلوب (%)',
            COALESCE(v_item.quantity, 0), p_quantity;
    END IF;

    -- ── 5) تحديث الرصيد مع رفع حارس protect_inventory_quantity ─────
    -- الضبط محلي للمعاملة (is_local = true) فيزول تلقائياً عند نهايتها.
    PERFORM set_config('app.allow_inventory_update', 'on', true);

    UPDATE public.inventory_items
       SET quantity   = v_new_qty,
           version    = COALESCE(version, 1) + 1,
           updated_at = now()
     WHERE id = p_item_id
    RETURNING * INTO v_item;

    PERFORM set_config('app.allow_inventory_update', 'off', true);

    -- ── 6) تسجيل الحركة في الدفتر (نفس المعاملة ⇒ ذرّية كاملة) ─────
    INSERT INTO public.inventory_transactions (item_id, date, type, quantity, note, user_id, farm_id)
    VALUES (p_item_id, now(), v_type, p_quantity, p_note, p_user_id, v_item.farm_id);

    RETURN v_item;
END;
$function$;

COMMENT ON FUNCTION public.apply_inventory_transaction(uuid, boolean, numeric, text, uuid) IS
'تسجيل حركة مخزون ذرّية على صنف (يدوي أو نظامي): تعدّل الكمية وتسجّل الحركة في معاملة واحدة. تتجاوز حارس protect_inventory_quantity داخلياً وترفض الرصيد السالب للأصناف اليدوية.';

-- الصلاحيات: الدالة تُنادى من العميل عبر PostgREST بصفة authenticated.
-- سحب PUBLIC وحده لا يكفي هنا لأن `pg_default_acl` في هذا المشروع يمنح
-- EXECUTE تلقائياً لكل دالة جديدة في `public` إلى anon و authenticated معاً،
-- فيجب سحب anon صراحةً أيضاً. الزائر المجهول لا يجوز أن يحرّك مخزون مزرعة.
REVOKE ALL ON FUNCTION public.apply_inventory_transaction(uuid, boolean, numeric, text, uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.apply_inventory_transaction(uuid, boolean, numeric, text, uuid) FROM anon;
GRANT EXECUTE ON FUNCTION public.apply_inventory_transaction(uuid, boolean, numeric, text, uuid) TO authenticated, service_role;

COMMIT;
