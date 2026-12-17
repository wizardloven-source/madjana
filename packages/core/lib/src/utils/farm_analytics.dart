/// حسابات تحليلية جوهرية للمدجنة — **المصدر الوحيد للحقيقة**
///
/// كل صيغة رقمية تُعرض في أي واجهة (سطح المكتب أو الموبايل) أو تُستعمل في
/// أي مزوّد (provider) يجب أن تُستدعى من هنا ولا تُكتب مرة ثانية:
///
/// - معدل الإنتاج اليومي والمتوسط %
/// - معدل النفوق اليومي والتراكمي % مع حدود الإنذار
/// - مخزون البيض (= افتتاحي + منتج − مُخرَّج)
/// - تكلفة البيضة الواحدة
/// - تنبؤ نفاد العلف بالأيام
///
/// عند تغيير أي معادلة محلّياً في شاشة أو مزوّد، تنشأ أرقام متعارضة بين
/// الشاشات لنفس البيانات. لذلك لا تُكرِّر هذه المعادلات خارج هذا الملف.
class FarmAnalytics {
  FarmAnalytics._();

  /// حد التحذير لمعدل النفوق اليومي (%)
  static const double mortalityWarningRate = 0.10;

  /// حد الخطر لمعدل النفوق اليومي (%)
  static const double mortalityDangerRate = 0.20;

  /// حد التحذير لمعدل النفوق التراكمي (%) على مدى عمر الدورة
  static const double cumulativeMortalityWarningRate = 5.0;

  /// حد الخطر لمعدل النفوق التراكمي (%) على مدى عمر الدورة
  static const double cumulativeMortalityDangerRate = 10.0;

  /// عدد الأيام التي تحتها يصبح تنبؤ العلف خطراً
  static const double feedDangerDays = 3;

  /// عدد الأيام التي تحتها يصبح تنبؤ العلف تحذيراً
  static const double feedWarningDays = 7;

  /// معدل الإنتاج اليومي %
  ///
  /// [eggs] بيض يوم واحد، [birdCount] الطيور الحية
  /// مثال: 1000 طائر أنتجت 900 بيضة => 90%
  static double productionRate({
    required int eggs,
    required int birdCount,
  }) {
    if (birdCount <= 0 || eggs <= 0) return 0;
    return eggs / birdCount * 100;
  }

  /// متوسط معدل الإنتاج لفترة %
  ///
  /// [totalEggs] مجموع البيض، [days] عدد الأيام
  static double avgProductionRate({
    required int totalEggs,
    required int birdCount,
    required int days,
  }) {
    if (birdCount <= 0 || days <= 0 || totalEggs <= 0) return 0;
    return totalEggs / (birdCount * days) * 100;
  }

  /// متوسط معدل الإنتاج % باستخدام **متوسط عدد الطيور** بدل العدد الحالي.
  ///
  /// يُستعمل عند حساب أداء قطيع تراكمي على مدى عمره: العدد الحالي متناقص
  /// بسبب النفوق، فقسمة بيض الدورة كلها عليه تبالغ في المعدل. المتوسط بين
  /// العدد الأولي والحالي أقرب إلى مجموع الطيور الحاضنة كل يوم.
  static double avgProductionRateFromBirdAverage({
    required int totalEggs,
    required double avgBirdCount,
    required int days,
  }) {
    if (avgBirdCount <= 0 || days <= 0 || totalEggs <= 0) return 0;
    return totalEggs / (avgBirdCount * days) * 100;
  }

  /// متوسط عدد الطيور خلال فترة = (العدد الأولي + العدد الحالي) ÷ 2
  static double averageBirdCount({
    required int initialBirds,
    required int currentBirds,
  }) {
    if (initialBirds <= 0 && currentBirds <= 0) return 0;
    final avg = (initialBirds + currentBirds) / 2;
    return avg < 0 ? 0 : avg;
  }

  /// معدل النفوق اليومي % لفترة
  ///
  /// مثال: 3 طيور نفقت من 1000 خلال يوم واحد => 0.3% (خطر)
  static double dailyMortalityRate({
    required int totalDeaths,
    required int birdCount,
    required int days,
  }) {
    if (birdCount <= 0 || days <= 0) return 0;
    return totalDeaths / (birdCount * days) * 100;
  }

  /// معدل النفوق **التراكمي** % منذ بداية الدورة
  ///
  /// مثال: 80 طائراً نفق من 1000 => 8%
  static double cumulativeMortalityRate({
    required int totalDeaths,
    required int initialBirds,
  }) {
    if (initialBirds <= 0 || totalDeaths <= 0) return 0;
    return totalDeaths / initialBirds * 100;
  }

  /// تصنيف حالة معدل النفوق: ok | warning | danger
  static String mortalityLevel(double dailyRatePercent) {
    if (dailyRatePercent >= mortalityDangerRate) return 'danger';
    if (dailyRatePercent >= mortalityWarningRate) return 'warning';
    return 'ok';
  }

  /// تصنيف معدل النفوق التراكمي: ok | warning | danger
  static String cumulativeMortalityLevel(double cumulativeRatePercent) {
    if (cumulativeRatePercent >= cumulativeMortalityDangerRate) return 'danger';
    if (cumulativeRatePercent >= cumulativeMortalityWarningRate) {
      return 'warning';
    }
    return 'ok';
  }

  /// مخزون البيض الحالي (بالبيضات)
  ///
  /// = رصيد افتتاحي + كل ما أُنتج − كل ما خُرِّج. لا يُسمح بقيمة سالبة
  /// لأن المخزون الفعلي لا يكون سالباً، وأي سالب يعني قيد تخريج زائد.
  static int eggInventory({
    int openingEggs = 0,
    required int producedEggs,
    required int dispatchedEggs,
  }) {
    final net = openingEggs + producedEggs - dispatchedEggs;
    return net < 0 ? 0 : net;
  }

  /// تكلفة البيضة الواحدة
  ///
  /// صفر عند غياب الإنتاج — وليس قسماً على صفر.
  static double costPerEgg({
    required double totalCost,
    required int totalEggs,
  }) {
    if (totalEggs <= 0 || totalCost <= 0) return 0;
    return totalCost / totalEggs;
  }

  /// نسبة الهدر (المكسور + الوسخ) من إجمالي الإنتاج، بالمئة.
  ///
  /// صفر عند غياب الإنتاج بدل قسمة على صفر.
  static double wasteRate({
    required int totalEggs,
    required int brokenEggs,
    required int dirtyEggs,
  }) {
    if (totalEggs <= 0) return 0;
    return (brokenEggs + dirtyEggs) / totalEggs * 100;
  }

  /// متوسط يومي = الإجمالي ÷ عدد الأيام (صفر عند غياب الأيام).
  static double perDay({required num total, required int days}) {
    if (days <= 0) return 0;
    return total / days;
  }

  /// نصيب الطير = الإجمالي ÷ عدد الطيور (صفر عند غياب الطيور).
  static double perBird({required num total, required int birds}) {
    if (birds <= 0) return 0;
    return total / birds;
  }

  /// نسبة [part] من [whole] بالمئة (صفر عند غياب الأساس).
  static double percentOf({required double part, required double whole}) {
    if (whole == 0) return 0;
    return part / whole * 100;
  }

  /// النسبة المئوية للتغيير بين قيمتين (تُستعمل في الاتجاهات والمقارنات)
  ///
  /// تعيد 0 عندما تكون القيمة المرجعية صفراً بدل قسمة غير معرّفة.
  static double percentChange({
    required double current,
    required double previous,
  }) {
    if (previous == 0) return 0;
    return (current - previous) / previous * 100;
  }

  /// عدد الأيام المتوقعة حتى نفاد العلف
  ///
  /// يعيد null إذا لا يوجد استهلاك (لا يمكن التقدير)
  static double? feedDaysLeft({
    required double stockKg,
    required double avgDailyConsumptionKg,
  }) {
    if (avgDailyConsumptionKg <= 0 || stockKg < 0) return null;
    return stockKg / avgDailyConsumptionKg;
  }

  /// هامش (ربح) البيضة الواحدة = (الإيراد − التكلفة) ÷ عدد البيض.
  ///
  /// لا يُصفَّر عند سالبية الهامش — الخسارة رقم حقيقي، بخلاف [costPerEgg]
  /// الذي يحرس تكلفةً سالبة بلا معنى. الحارس الوحيد هنا غياب الإنتاج.
  static double marginPerEgg({
    required double revenue,
    required double totalCost,
    required int totalEggs,
  }) {
    if (totalEggs <= 0) return 0;
    return (revenue - totalCost) / totalEggs;
  }

  /// تصنيف حالة العلف: ok | warning | danger | unknown
  static String feedLevel(double? daysLeft) {
    if (daysLeft == null) return 'unknown';
    if (daysLeft <= feedDangerDays) return 'danger';
    if (daysLeft <= feedWarningDays) return 'warning';
    return 'ok';
  }
}
