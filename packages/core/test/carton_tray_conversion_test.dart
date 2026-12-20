import 'package:test/test.dart';
import 'package:core/core.dart';

/// اختبارات دورة الكرتون: ربطة ↔ صحن ↔ كرتون، وتطابق معادلات الخادم.
///
/// **المرجع:** `supabase/migrations/20261003002900_inventory_trays_tracking.sql`
/// (مشغّلات `trays_empty`/`trays_filled`). الخادم هو مصدر الحقيقة للرصيد؛
/// هذه الاختبارات تثبت أن دوال العميل تعيد إنتاج **نفس** المعادلات حرفياً،
/// فأي انحراف مستقبلي يفشل هنا بدل أن يصبح خطأً محاسبياً صامتاً.
///
/// **قاعدة ثابتة:** كل سعة (`eggsPerTray`, `traysPerBundle`, `traysPerCarton`)
/// تُحقن في الاختبار ولا تُؤخذ من ثابت، لأن المزارع تختلف في أحجامها —
/// وإلا لكان الاختبار يثبّت افتراضياً بدل أن يتحقق من السلوك.
void main() {
  // ─── التقريب لأعلى: CEIL(eggs / eggsPerTray) ───

  group('traysForEggs — مطابقة CEIL في الخادم', () {
    test('يقابل SQL: CEIL(300 / 30) = 10', () {
      expect(EggCalculator.traysForEggs(eggs: 300), 10);
    });

    test('صحن واحد لبيضة واحدة — لا صفر', () {
      // CEIL(1/30) = 1. التقريب لأسفل كان سيعطي صفراً ويخسر صحناً.
      expect(EggCalculator.traysForEggs(eggs: 1), 1);
    });

    test('صحن كامل بالضبط لا يزيد صحناً زائداً', () {
      // حالة الحدّ: 30/30 = 1 بالضبط. خطأ +1 هنا كان سيثقل كل إنتاج لاحق.
      expect(EggCalculator.traysForEggs(eggs: 30), 1);
      expect(EggCalculator.traysForEggs(eggs: 60), 2);
    });

    test('بيضة زائدة واحدة تفتح صحناً جديداً', () {
      // CEIL(31/30) = 2 — الفرق بين التقريب لأعلى ولأسفل يظهر هنا.
      expect(EggCalculator.traysForEggs(eggs: 31), 2);
    });

    test('سعة محقونة 12 (لا الافتراضية 30)', () {
      // لو كانت الدالة تستعمل الثابت لتجاهلت الوسيط: 60/12=5 ≠ 60/30=2.
      expect(EggCalculator.traysForEggs(eggs: 60, eggsPerTray: 12), 5);
      expect(EggCalculator.traysForEggs(eggs: 13, eggsPerTray: 12), 2);
    });

    test('صفر وأقل من صفر ⇒ صفر', () {
      expect(EggCalculator.traysForEggs(eggs: 0), 0);
      expect(EggCalculator.traysForEggs(eggs: -5), 0);
    });

    test('سعة صفر أو سالبة ⇒ صفر (لا قسمة غير معرّفة)', () {
      // حرس يقابل `IF v_tray_size <= 0` في الخادم؛ بدونه انفجار.
      expect(EggCalculator.traysForEggs(eggs: 100, eggsPerTray: 0), 0);
      expect(EggCalculator.traysForEggs(eggs: 100, eggsPerTray: -30), 0);
    });
  });

  // ─── فرق الإنتاج: :280 ───

  group('filledDelta — الإنتاج (سطر 280)', () {
    test('يقابل SQL: CEIL(720/30) − CEIL(360/30) = 12', () {
      expect(EggCalculator.filledDelta(oldEggs: 360, newEggs: 720), 12);
    });

    test('الإنتاج يزيد المعبّأ — الإشارة موجبة', () {
      expect(
        EggCalculator.filledDelta(oldEggs: 0, newEggs: 90),
        greaterThan(0),
      );
    });

    test('تصحيح لأسفل يعطي إشارة سالبة', () {
      // تعديل سجل إنتاج من 300 إلى 60: CEIL(2) − CEIL(10) = −8.
      expect(EggCalculator.filledDelta(oldEggs: 300, newEggs: 60), -8);
    });

    test('تعديل بلا تغيير ⇒ صفر (والخادم يخرج مبكراً عندها)', () {
      // يقابل `IF v_delta = 0 THEN RETURN` في :281 — لا حركة ولا قيد.
      expect(EggCalculator.filledDelta(oldEggs: 300, newEggs: 300), 0);
    });

    test('فرق دون صحن كامل قد يكون صفراً رغم تغيّر البيض', () {
      // 10 → 20 بيضة: كلاهما داخل الصحن الأول ⇒ 1 − 1 = 0.
      // هذا سلوك الخادم نفسه، لا خطأ: الحساب بالصحن لا بالبيضة.
      expect(EggCalculator.filledDelta(oldEggs: 10, newEggs: 20), 0);
    });

    test('سعة محقونة 12 تعطي فرقاً مختلفاً عن الافتراضي', () {
      // 360→720 بسعة 12: 60−30 = 30 صحناً (لا 12).
      expect(
        EggCalculator.filledDelta(oldEggs: 360, newEggs: 720, eggsPerTray: 12),
        30,
      );
    });

    test('سطر 341 (التخريج) = سالب فرق الإنتاج', () {
      // الخادم: CEIL(old) − CEIL(new) في :341، أي عكس الإشارة تماماً.
      // نخزّن النفي هنا صريحاً ليكون التطابق مقروءاً لا ضمنياً.
      const oldEggs = 720;
      const newEggs = 360;
      final dispatchDelta = -EggCalculator.filledDelta(
        oldEggs: oldEggs,
        newEggs: newEggs,
      );
      // CEIL(720/30) − CEIL(360/30) = 24 − 12 = 12 ✅ مطابق لـ :341
      expect(dispatchDelta, 12);
    });
  });

  // ─── الشراء: :407 ───

  group('emptyDeltaFromBundles — الشراء (سطر 407)', () {
    test('يقابل SQL: (5 − 0) × 100 = 500', () {
      expect(EggCalculator.emptyDeltaFromBundles(deltaBundles: 5), 500);
    });

    test('تعديل فاتورة من 5 إلى 3 ربطة ⇒ −200', () {
      // يقابل TG_OP='UPDATE' في :399–401: (3−5)×100 = −200.
      expect(EggCalculator.emptyDeltaFromBundles(deltaBundles: -2), -200);
    });

    test('حذف الفاتورة ⇒ سالب كامل (v_new := 0)', () {
      // يقابل فرع DELETE في :402–405.
      expect(EggCalculator.emptyDeltaFromBundles(deltaBundles: -5), -500);
    });

    test('سعة محقونة 80 (لا الافتراضية 100)', () {
      // 3 × 80 = 240 لا 300 — يثبت أن الوسيط يُحترم.
      expect(
        EggCalculator.emptyDeltaFromBundles(
          deltaBundles: 3,
          traysPerBundle: 80,
        ),
        240,
      );
    });

    test('صفر ربطة ⇒ صفر حركة', () {
      expect(EggCalculator.emptyDeltaFromBundles(deltaBundles: 0), 0);
    });
  });

  // ─── سلّم التحويل بين الوحدات الثلاث ───

  group('سلّم ربطة ↔ صحن ↔ كرتون', () {
    test('ربطة ← صحن بسعة افتراضية', () {
      expect(EggCalculator.bundlesToTrays(bundles: 3), 300);
    });

    test('ربطة ← صحن بسعة محقونة 80', () {
      expect(EggCalculator.bundlesToTrays(bundles: 3, traysPerBundle: 80), 240);
    });

    test('صحن ← ربطة كاملة', () {
      expect(EggCalculator.traysToBundles(trays: 300), 3.0);
    });

    test('صحن ← ربطة جزئية لا تُقرَّب', () {
      // 150/100 = 1.5 ربطة. التقريب إلى 2 كان سيُخفي نقصاً بمقدار 50 صحناً.
      expect(EggCalculator.traysToBundles(trays: 150), 1.5);
    });

    test('صحن ← كرتون: 24 صحناً = 2 كرتون', () {
      expect(EggCalculator.traysToCartons(trays: 24), 2.0);
    });

    test('صحن ← كرتون جزئي', () {
      expect(EggCalculator.traysToCartons(trays: 6), 0.5);
    });

    test('سعة صفر ⇒ صفر لا قسمة على صفر', () {
      expect(EggCalculator.traysToBundles(trays: 100, traysPerBundle: 0), 0);
      expect(EggCalculator.traysToCartons(trays: 12, traysPerCarton: 0), 0);
    });

    test('دورة كاملة: ربطة → صحن → كرتون → بيض تعود متسقة', () {
      // 2 ربطة = 200 صحن = 200×30 = 6000 بيضة.
      // 6000 بيضة ÷ 360 = 16.67 كرتون؛ والصيغة الأخرى: 200 ÷ 12 = 16.67.
      // الاتساق بين المسارين هو ما يمنع تناقض الأرقام في الواجهة.
      const bundles = 2;
      final trays = EggCalculator.bundlesToTrays(bundles: bundles);
      final byTrays = EggCalculator.traysToCartons(trays: trays);
      final eggs = EggCalculator.calculateTotal(
        cartons: 0,
        trays: trays,
        looseEggs: 0,
      );
      final byEggs = eggs / AppConstants.eggsPerCarton;
      expect(trays, 200);
      expect(byTrays, closeTo(byEggs, 1e-9));
    });
  });

  // ─── رصيد افتتاحي: backfill_inventory_trays() :450–486 ───

  group('الرصيد الافتتاحي للصحون الفارغة', () {
    test('فارغة = إجمالي المشترى − المعبّأ (ولا تقل عن صفر)', () {
      // الخادم: GREATEST(Σ(carton_bundles)×trays_per_bundle − filled, 0).
      // GREATEST(...,0) مقصود: مزرعة استهلكت أكثر مما اشترت لا تُسجّل رصيداً
      // سالباً، وإلا صار الرصيد ديناً وهمياً.
      const purchasedBundles = 10;
      const filledTrays = 350;
      final purchasedTrays =
          EggCalculator.bundlesToTrays(bundles: purchasedBundles);
      final empty = purchasedTrays - filledTrays;
      expect(empty, 650);
      expect(empty < 0 ? 0 : empty, 650);
    });

    test('استهلاك يفوق الشراء ⇒ صفر لا سالب', () {
      const purchasedBundles = 1;
      const filledTrays = 200; // أكثر من 100 صحن مشترى
      final purchasedTrays =
          EggCalculator.bundlesToTrays(bundles: purchasedBundles);
      final raw = purchasedTrays - filledTrays;
      expect(raw, lessThan(0));
      expect(raw < 0 ? 0 : raw, 0); // يقابل GREATEST(..., 0)
    });
  });
}
