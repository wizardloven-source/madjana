-- ============================================================================
--  20261004000000_add_performance_indexes.sql
--  تحسين الأداء (P2) — إضافة فهارس للاستعلامات المتكررة
-- ============================================================================
--
--  المشكلة: بعض الاستعلامات (خاصة في المزامنة والتقارير) تفتقر إلى فهارس،
--  مما يسبب بطئاً في الأداء مع زيادة البيانات.
--
--  الحل: إضافة فهارس على الأعمدة الأكثر استخداماً في WHERE و ORDER BY.
-- ============================================================================

BEGIN;

-- 1. فهارس على جدول sync_changes (المزامنة)
CREATE INDEX IF NOT EXISTS idx_sync_changes_farm_id 
    ON public.sync_changes (farm_id);

CREATE INDEX IF NOT EXISTS idx_sync_changes_server_version 
    ON public.sync_changes (server_version);

CREATE INDEX IF NOT EXISTS idx_sync_changes_farm_server 
    ON public.sync_changes (farm_id, server_version);

-- 2. فهارس على جدول customers (العملاء)
CREATE INDEX IF NOT EXISTS idx_customers_farm_id 
    ON public.customers (farm_id);

CREATE INDEX IF NOT EXISTS idx_customers_is_global 
    ON public.customers (is_global) WHERE is_global = true;

CREATE INDEX IF NOT EXISTS idx_customers_farm_global 
    ON public.customers (farm_id, is_global);

-- 3. فهارس على الجداول المالية (التقارير)
-- ✅ استخدام العمود "date" كما هو موجود فعلاً
CREATE INDEX IF NOT EXISTS idx_payments_farm_date 
    ON public.payments (farm_id, date);

CREATE INDEX IF NOT EXISTS idx_expenses_farm_date 
    ON public.expenses (farm_id, date);

CREATE INDEX IF NOT EXISTS idx_revenue_farm_date 
    ON public.revenue (farm_id, date);

-- 4. فهارس على جدول egg_dispatch (التخريج)
CREATE INDEX IF NOT EXISTS idx_egg_dispatch_farm_id 
    ON public.egg_dispatch (farm_id);

CREATE INDEX IF NOT EXISTS idx_egg_dispatch_date 
    ON public.egg_dispatch (date);

-- 5. فهارس على جدول egg_production (الإنتاج)
CREATE INDEX IF NOT EXISTS idx_egg_production_farm_id 
    ON public.egg_production (farm_id);

CREATE INDEX IF NOT EXISTS idx_egg_production_date 
    ON public.egg_production (date);

-- 6. التحقق: تأكد من إنشاء الفهارس
DO $verify$
DECLARE
    v_count int;
BEGIN
    SELECT COUNT(*) INTO v_count
    FROM pg_indexes
    WHERE schemaname = 'public'
      AND indexname LIKE 'idx_%'
      AND indexname IN (
        'idx_sync_changes_farm_id',
        'idx_sync_changes_server_version',
        'idx_sync_changes_farm_server',
        'idx_customers_farm_id',
        'idx_customers_is_global',
        'idx_customers_farm_global',
        'idx_payments_farm_date',
        'idx_expenses_farm_date',
        'idx_revenue_farm_date',
        'idx_egg_dispatch_farm_id',
        'idx_egg_dispatch_date',
        'idx_egg_production_farm_id',
        'idx_egg_production_date'
      );

    IF v_count < 13 THEN
        RAISE EXCEPTION 'ABORT: expected 13 indexes, found %.', v_count;
    END IF;

    RAISE NOTICE 'VERIFIED — % performance indexes created successfully.', v_count;
END
$verify$;

COMMIT;