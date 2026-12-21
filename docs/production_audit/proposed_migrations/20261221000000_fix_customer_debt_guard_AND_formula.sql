-- ============================================================================
-- ملف ترحيل **مقترح** — لم يُطبَّق على أي قاعدة بيانات.
--
-- موضعه خارج supabase/migrations/ مقصوداً: تطبيقه يحتاج قراراً صريحاً
-- وتنفيذاً يدوياً في محرر SQL بعد نسخة احتياطية. لا db push، ولا
-- --include-all، ولا migration repair، ولا كتابة في schema_migrations.
--
-- ⚠️ شرط تنفيذ إلزامي: يُنفَّذ هذا الملف **كمستخدم postgres من محرر SQL
--    الإداري**، لا من اتصال تطبيق ولا بهوية مستخدم Supabase عادية.
--    السبب: البند (3) أدناه يُحدِّث كل صفوف public.customers، وفي النسخة
--    المنشورة يعمل المُشغِّل trg_customers_scope_guard على INSERT **و**
--    UPDATE معاً (schema_production.sql). ودالته تفحص auth.uid() IS NULL
--    لتعرف أنها في سياق صيانة إدارية:
--      * postgres / محرر SQL  ⇒ auth.uid() IS NULL ⇒ بلا تقييد على is_global.
--      * هوية تطبيق غير إدارية ⇒ قد يدخل فرع NEW.is_global := OLD.is_global.
--    التنفيذ بهوية تطبيق لا يُتلف البيانات (القيمة لا تتغيّر فعلياً)، لكنه
--    يجعل نتيجة البند (3) معتمدة على صلاحية المنفِّذ بدل أن تكون حتمية.
--    لا يُعدَّل أي كود SQL لهذا الشرط — التحقق في الترويسة كافٍ وحده.
--
-- ⚠️ تحقّق مسبق مستحسن (لا يعدّل شيئاً، يُظهر الحالة الحيّة للمُشغِّلات):
--    SELECT tgname, pg_get_triggerdef(oid) FROM pg_trigger
--    WHERE tgrelid = 'public.customers'::regclass AND NOT tgisinternal;
--    إن ظهر trg_customers_scope_guard بصيغة INSERT فقط فالنسخة الحيّة أقدم
--    من schema_production.sql، والشرط أعلاه يبقى صحيحاً على أي حال.
--
-- يعالج عيبين مترابطين في `customers.total_debt`:
--
--   [B1] المُشغِّل يُبطل الحارس بدل أن يُعيده إلى حالته الأولى.
--        guard_customers_total_debt() يسمح بالكتابة فقط إذا كان
--        current_setting('app.allow_debt_update', true) IS NULL.
--        recalc_customer_debt() يكتب 'off' في نهاية عمله، و'off' ليس NULL،
--        فيبقى الحارس معطَّلاً حتى نهاية المعاملة — أي أي كود يكتب
--        total_debt بعد أول إعادة حساب يمرّ بلا اعتراض.
--        الإصلاح: الحارس يقبل القيمة 'on' حصراً (لا "أي شيء غير NULL")،
--        فيصير 'off' و'' وNULL كلها حالات مُقفِلة.
--
--   [B2] معادلة إعادة الحساب تُضاعف قيمة الفاتورة المقسَّطة.
--        الصيغة الحالية: SUM(total_due - amount_paid) على كل صفوف الدفع،
--        و`total_due` مكرَّر في كل صف قسط ⇒ فاتورة مليون على 3 أقساط
--        تُخزَّن 3 ملايين. الصيغة المصحَّحة تُجمِّع بالفاتورة
--        (dispatch_id) بنفس قاعدة CustomerAnalytics.calculate في
--        packages/core/lib/src/services/phase1_analytics.dart:878-888:
--        القيمة = أقصى total_due للفاتورة ناقص مجموع المسدَّد لها،
--        وتُحتسب فقط إن كانت موجبة. السجلات بلا dispatch_id تُحسب صفاً صفاً.
--
-- ملاحظة توافق: B2 يجعل الأرقام المخزَّنة تطابق ما تعرضه الشاشات
-- (المحسوب ديناميكياً)، فلا يبقى فرق بين `customers.total_debt` والتحليلات.
-- ============================================================================

BEGIN;

-- ────────────────────────────────────────────────────────────────────────────
-- 1) الحارس: القبول بـ 'on' فقط
-- ────────────────────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.guard_customers_total_debt()
RETURNS TRIGGER AS $$
BEGIN
    -- COALESCE يوحّد NULL و'' في قيمة واحدة، ثم نقبل 'on' وحدها.
    -- أي قيمة أخرى (ومنها 'off' التي يتركها المُشغِّل) تُقفل التعديل.
    IF COALESCE(current_setting('app.allow_debt_update', true), '') <> 'on' THEN
        NEW.total_debt := OLD.total_debt;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

-- ────────────────────────────────────────────────────────────────────────────
-- 2) إعادة الحساب: معادلة بالفاتورة لا بالصف
-- ────────────────────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.recalc_customer_debt()
RETURNS TRIGGER AS $$
DECLARE
    v_cust  uuid;
    v_custs uuid[];
BEGIN
    IF TG_OP = 'DELETE' THEN
        v_custs := ARRAY[OLD.customer_id];
    ELSIF TG_OP = 'INSERT' THEN
        v_custs := ARRAY[NEW.customer_id];
    ELSE
        v_custs := ARRAY[OLD.customer_id, NEW.customer_id];
    END IF;

    PERFORM set_config('app.allow_debt_update', 'on', true);
    FOR v_cust IN
        SELECT DISTINCT v
        FROM unnest(v_custs) AS t(v)
        WHERE v IS NOT NULL
    LOOP
        UPDATE customers
        SET total_debt = (
            SELECT COALESCE(SUM(t.due), 0)
            FROM (
                -- الفواتير: قيمة واحدة لكل dispatch_id مهما تعدّدت أقساطها
                SELECT
                    MAX(p.total_due) - SUM(p.amount_paid) AS due
                FROM public.payments p
                WHERE p.customer_id = v_cust
                  AND p.deleted_at IS NULL
                  AND p.dispatch_id IS NOT NULL
                GROUP BY p.dispatch_id

                UNION ALL

                -- دفعات بلا فاتورة: تُحسب صفاً صفاً
                SELECT SUM(p.total_due - p.amount_paid) AS due
                FROM public.payments p
                WHERE p.customer_id = v_cust
                  AND p.deleted_at IS NULL
                  AND p.dispatch_id IS NULL
                HAVING SUM(p.total_due - p.amount_paid) > 0
            ) t
            WHERE t.due > 0
        ),
        updated_at = NOW()
        WHERE id = v_cust;
    END LOOP;
    -- 'off' كافٍ الآن لأن الحارس لا يقبل إلا 'on'
    PERFORM set_config('app.allow_debt_update', 'off', true);

    RETURN COALESCE(NEW, OLD);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- ────────────────────────────────────────────────────────────────────────────
-- 3) تصحيح الأرصدة المخزَّنة القائمة
--
--    إصلاح الدالة لا يُصلح ما خُزِّن خطأً. هذا التصحيح يُعيد حساب كل زبون
--    مرة واحدة. مقصود داخل نفس المعاملة: إما يصحّ الجميع أو لا شيء.
--    الحارس لا يعترض لأننا نضبط 'on' صراحةً.
-- ────────────────────────────────────────────────────────────────────────────
-- `PERFORM` صالحة داخل PL/pgSQL فقط؛ هنا سياق SQL عادي ⇒ SELECT.
SELECT set_config('app.allow_debt_update', 'on', true);

UPDATE public.customers c
SET total_debt = COALESCE((
        SELECT SUM(t.due)
        FROM (
            SELECT MAX(p.total_due) - SUM(p.amount_paid) AS due
            FROM public.payments p
            WHERE p.customer_id = c.id
              AND p.deleted_at IS NULL
              AND p.dispatch_id IS NOT NULL
            GROUP BY p.dispatch_id

            UNION ALL

            SELECT SUM(p.total_due - p.amount_paid) AS due
            FROM public.payments p
            WHERE p.customer_id = c.id
              AND p.deleted_at IS NULL
              AND p.dispatch_id IS NULL
            HAVING SUM(p.total_due - p.amount_paid) > 0
        ) t
        WHERE t.due > 0
    ), 0),
    updated_at = NOW();

SELECT set_config('app.allow_debt_update', 'off', true);

COMMIT;

-- ============================================================================
-- تحقّق بعد التنفيذ (يُشغَّل يدوياً، للقراءة فقط):
--
--   -- 1) هل يطابق المخزَّن المحسوب؟ يجب أن يكون فارغاً:
--   SELECT c.id, c.total_debt, COALESCE(SUM(t.due), 0) AS computed
--   FROM public.customers c
--   LEFT JOIN LATERAL (
--       SELECT MAX(p.total_due) - SUM(p.amount_paid) AS due
--       FROM public.payments p
--       WHERE p.customer_id = c.id AND p.deleted_at IS NULL
--         AND p.dispatch_id IS NOT NULL
--       GROUP BY p.dispatch_id
--       UNION ALL
--       SELECT SUM(p.total_due - p.amount_paid)
--       FROM public.payments p
--       WHERE p.customer_id = c.id AND p.deleted_at IS NULL
--         AND p.dispatch_id IS NULL
--   ) t ON t.due > 0
--   GROUP BY c.id, c.total_debt
--   HAVING c.total_debt <> COALESCE(SUM(t.due), 0);
--
--   -- 2) هل الحارس صار مُقفِلاً فعلاً؟ يجب أن يُعيد القيمة القديمة:
--   UPDATE public.customers SET total_debt = 999999 WHERE id = '<uuid>';
--   -- ثم: SELECT total_debt FROM public.customers WHERE id = '<uuid>';
--
--   -- 3) هل يعمل المُشغِّل على إدراج دفع؟ يجب ألا يفشل:
--   --    أدرج قسطاً تجريبياً في معاملة ثم تراجع (ROLLBACK).
--
-- تراجع (Rollback) إن لزم: أعد تعريف الدالتين من
-- supabase/migrations/UNIFIED_schema.sql:1217-1270 ثم شغّل تصحيح البند 3
-- بعد إرجاع المعادلة القديمة — لكن الأرصدة ستُضاعف من جديد.
-- ============================================================================
