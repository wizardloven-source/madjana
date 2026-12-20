import '../constants/app_constants.dart';

/// دوال حساب البيض والتحويلات
class EggCalculator {
  /// حساب إجمالي البيض باستخدام الحساب الصحيح لمجموعة المال فقط
  /// الصيغة الصحيحة: إجمالي البيض = (الكراتين * 360) + (الصحون * 30) + البيضات السائبة
  ///
  /// ملاحظة: في الرسم البياني، 'trays' تقابل 'extraTrays' (الصحون الإضافية غير الموجودة في الكراتين).
  /// التحويل الثابت من الكراتين+الصحون+البيض السائب إلى إجمالي البيض متسق مع الدومين.
  static int calculateTotal({
    required int cartons,
    required int trays, // الصحون الإضافية (مختلفة عن الكراتين)
    required int looseEggs,
  }) {
    return (cartons * AppConstants.eggsPerCarton) +
        (trays * AppConstants.eggsPerTray) +
        looseEggs;
  }

  /// تحويل البيض إلى كراتين/صحون/بيضات (التحويل التلقائي) مع ضمان التمثيل الصحيح لمجموعة المال
  ///
  /// مخرجات المعامل (cartons، trays، looseEggs) هي قيم غير سالبة وكسر صحيح.
  /// التحويل: نضمن عدم تخزين الكسور في حقول الكراتين/الصحون;
  /// يصبح الكرتون هو floor(الإجمالي / 360); يصبح الطبق = floor((الإجمالي % 360) / 30);
  /// يصبح البيض السائب = الإجمالي % 30.
  static EggBreakdown normalize({
    required int cartons,
    required int trays, // الصحون الإضافية (مختلفة عن الكراتين)
    required int looseEggs,
  }) {
    final totalEggs = calculateTotal(cartons: cartons, trays: trays, looseEggs: looseEggs);

    // تحويل إلى تمثيل صحيح لمجموعة المال: الكراتين، الصحون، البيض السائب
    final finalCartons = totalEggs ~/ AppConstants.eggsPerCarton;
    final remainingAfterCartons = totalEggs % AppConstants.eggsPerCarton;
    final finalTrays = remainingAfterCartons ~/ AppConstants.eggsPerTray;
    final finalLoose = remainingAfterCartons % AppConstants.eggsPerTray;

    return EggBreakdown(
      cartons: finalCartons,
      trays: finalTrays,
      looseEggs: finalLoose,
    );
  }

  /// تحويل كيلو علف إلى عدد أكياس
  static double kgToBags(double kg) => kg / AppConstants.kgPerBag;

  /// تحويل أطنان إلى كيلو
  static double tonsToKg(double tons) => tons * AppConstants.kgPerTon;

  // ─── صحون الكرتون: مطابقة معادلات الخادم حرفياً ───
  //
  // الخادم هو مصدر الحقيقة لرصيد الصحون: مشغّلات
  // `trays_on_production_change` و`trays_on_dispatch_change` و
  // `trays_on_carton_purchase` في
  // `supabase/migrations/20261003002900_inventory_trays_tracking.sql`
  // تعدّل `trays_empty`/`trays_filled` تلقائياً. الدوال هنا تعيد إنتاج
  // **نفس المعادلات** بالضبط، لسببين:
  //   1. التحقق من التطابق في الاختبارات (أي انحراف = خطأ محاسبي صامت).
  //   2. تمكين الحساب المحلي لاحقاً دون إعادة كتابة المنطق.
  //
  // قيد مهم: هذه الدوال **لا تُطبَّق على المخزون المحلي اليوم**. العميل لا
  // يرسل `quantity` لعناصر النظام (`system_key != null`)، وتعديلها محلياً
  // مع دفع `adjustStock` للسيرفر يُنتج عدّاً مزدوجاً. انظر تعليق
  // `local_database.dart` عند تعريف `trays_empty`.

  /// عدد الصحون التي يشغلها [eggs] بيضة، مقرَّباً لأعلى.
  ///
  /// مطابق لـ `CEIL(v_eggs / v_tray_size)` في الخادم:
  ///   - `:280` فرق الإنتاج  `CEIL(new/tray) - CEIL(old/tray)`
  ///   - `:341` فرق التخريج  `CEIL(old/tray) - CEIL(new/tray)`
  ///
  /// التقريب لأعلى مقصود: صحن نصف ممتلئ صحنٌ مستهلك فعلياً.
  /// [eggsPerTray] يُمرَّر من إعدادات المزرعة (`farms.eggs_per_tray`)
  /// لا من ثابت، لأن المزارع تختلف. صفر أو أقل ⇒ صفر (لا قسمة غير معرّفة).
  static int traysForEggs({required int eggs, int eggsPerTray = AppConstants.eggsPerTray}) {
    if (eggsPerTray <= 0) return 0;
    if (eggs <= 0) return 0;
    return (eggs + eggsPerTray - 1) ~/ eggsPerTray;
  }

  /// فرق رصيد الصحون المعبأة عند تغيّر إنتاج البيض من [oldEggs] إلى [newEggs].
  ///
  /// مطابق لـ `v_delta := CEIL(new/tray) - CEIL(old/tray)` في `:280`.
  /// موجب = إنتاج زاد ⇒ صحون معبأة أكثر. سالب = خصم.
  static int filledDelta({
    required int oldEggs,
    required int newEggs,
    int eggsPerTray = AppConstants.eggsPerTray,
  }) {
    return traysForEggs(eggs: newEggs, eggsPerTray: eggsPerTray) -
        traysForEggs(eggs: oldEggs, eggsPerTray: eggsPerTray);
  }

  /// فرق رصيد الصحون الفارغة عند شراء [deltaBundles] ربطة.
  ///
  /// مطابق لـ `v_delta := (v_new - v_old) * v_bundle` في `:398–407`، حيث
  /// `v_bundle` من `farms.trays_per_bundle`. موجب للشراء، سالب للتصحيح لأسفل.
  static int emptyDeltaFromBundles({
    required int deltaBundles,
    int traysPerBundle = AppConstants.traysPerBundle,
  }) {
    return deltaBundles * traysPerBundle;
  }

  /// تحويل ربطة ← صحن (بسعة المزرعة).
  static int bundlesToTrays({
    required int bundles,
    int traysPerBundle = AppConstants.traysPerBundle,
  }) {
    return bundles * traysPerBundle;
  }

  /// تحويل صحن ← ربطة، كاملاً أو جزئياً.
  ///
  /// قد يُعيد كسراً (نصف ربطة)؛ لا يُقرَّب، لأن التقريب يخفي نقصاً.
  static double traysToBundles({
    required int trays,
    int traysPerBundle = AppConstants.traysPerBundle,
  }) {
    if (traysPerBundle <= 0) return 0;
    return trays / traysPerBundle;
  }

  /// تحويل صحن ← كرتون كامل. `traysPerCarton` من الإعدادات لا من ثابت.
  static double traysToCartons({
    required int trays,
    int traysPerCarton = AppConstants.traysPerCarton,
  }) {
    if (traysPerCarton <= 0) return 0;
    return trays / traysPerCarton;
  }
}

/// نتيجة التحويل
class EggBreakdown {
  final int cartons;
  final int trays;
  final int looseEggs;

  const EggBreakdown({
    required this.cartons,
    required this.trays,
    required this.looseEggs,
  });

  /// إجمالي البيض محسوب وفقًا لصيغة مجموعة المال الصحيحة
  int get total => EggCalculator.calculateTotal(
        cartons: cartons,
        trays: trays,
        looseEggs: looseEggs,
      );
}
