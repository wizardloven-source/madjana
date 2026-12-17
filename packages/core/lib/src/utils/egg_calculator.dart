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