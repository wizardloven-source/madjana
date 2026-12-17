import '../models/opening_balance_model.dart';
import 'phase1_analytics.dart' show ReportMode;

/// مستوى خطورة ملاحظة في مراجعة الأرصدة الافتتاحية.
enum OpeningBalanceAuditLevel {
  /// لا يمنع الحساب لكنه يُعرض للمدير (تحذير مراجعة).
  warning,

  /// رقم مستحيل أو متناقض يفسد أي تقرير يعتمد عليه.
  error,
}

/// ملاحظة واحدة في مراجعة الأرصدة الافتتاحية.
///
/// تُعرض للمدير كتنبيه ظاهر بدل «تسوية» صامتة.
class OpeningBalanceAuditIssue {
  const OpeningBalanceAuditIssue({
    required this.code,
    required this.level,
    required this.message,
    required this.flockId,
    this.actual,
    this.declared,
  });

  /// رمز ثابت للاختبارات وللتفريق البرمجي بين الأنواع.
  final String code;

  final OpeningBalanceAuditLevel level;

  /// نص عربي جاهز للعرض.
  final String message;

  final String flockId;

  /// القيمة المحسوبة (إن وُجدت).
  final int? actual;

  /// القيمة المُعلنة في الرصيد (إن وُجدت).
  final int? declared;

  bool get isError => level == OpeningBalanceAuditLevel.error;

  @override
  String toString() => 'OpeningBalanceAuditIssue($code, ${level.name}, '
      'flock: $flockId, actual: $actual, declared: $declared)';
}

/// مراجعة الأرصدة الافتتاحية — **جهة التحقق الوحيدة**.
///
/// الخلفية: معالج القطيع القديم يسأل عن «الإجمالي المتراكم منذ بدء الدورة
/// حتى الآن». هذا الرقم إجمالي واحد لا يعرف توزيعه على أيام. لا شيء في
/// البيانات يخبرنا كم بيضة في أي يوم، وأي تفريق «تخميني» على منحنى زمني
/// يخلق أرقاماً كاذبة في تقارير الفترات وتقارير النفوق اليومي.
///
/// القرار المعتمد هنا:
///   * الإجمالي يُحتسب **كاملاً** في الوضع التراكمي (`ReportMode.cumulative`).
///   * الإجمالي **لا يُوزَّع** ولا يدخل تقارير الفترات المحدودة أبداً.
///   * الفرق بين مجموع العنابر والكلي، وأي رقم مستحيل، يظهر كتنبيه مراجعة.
class OpeningBalanceAudit {
  OpeningBalanceAudit._();

  /// رمز: مجموع نفوق العنابر لا يطابق النفوق الكلي.
  static const String codeSectionsMismatch = 'sections_mismatch';

  /// رمز: لا يوجد عدد طيور أولي — الرصيد بلا معنى.
  static const String codeMissingInitialBirds = 'missing_initial_birds';

  /// رمز: النفوق أكبر من العدد الأولي (عدد حالي سالب).
  static const String codeMortalityExceedsInitial = 'mortality_exceeds_initial';

  /// رمز: المُخرَّج أكبر من المُنتَج (مخزون افتتاحي سالب).
  static const String codeDispatchedExceedsProduced = 'dispatched_exceeds_produced';

  /// رمز: تاريخ الاستحقاق يسبق تاريخ التجهيز.
  static const String codeAsOfBeforeCreated = 'as_of_before_created';

  /// رمز: رصيد مُجمَّع لا يدخل تقرير فترة — تنبيه مفهومي لا خطأ بيانات.
  static const String codeAggregatedExcludedFromPeriod =
      'aggregated_excluded_from_period';

  /// يفحص رصيداً واحداً ويعيد ملاحظاته (فارغة = سليم).
  static List<OpeningBalanceAuditIssue> check(OpeningBalanceModel balance) {
    final issues = <OpeningBalanceAuditIssue>[];

    if (balance.initialBirds <= 0) {
      issues.add(OpeningBalanceAuditIssue(
        code: codeMissingInitialBirds,
        level: OpeningBalanceAuditLevel.error,
        message: 'الرصيد الافتتاحي بلا عدد طيور أولي — '
            'لن تُحسب نسب النفوق والإنتاج لهذا القطيع.',
        flockId: balance.flockId,
        actual: 0,
        declared: balance.initialBirds,
      ));
    }

    if (balance.mortalityCount > balance.initialBirds &&
        balance.initialBirds > 0) {
      issues.add(OpeningBalanceAuditIssue(
        code: codeMortalityExceedsInitial,
        level: OpeningBalanceAuditLevel.error,
        message: 'النفوق الافتتاحي (${balance.mortalityCount}) أكبر من العدد '
            'الأولي (${balance.initialBirds}) — راجع الأرقام المُدخلة.',
        flockId: balance.flockId,
        actual: balance.initialBirds,
        declared: balance.mortalityCount,
      ));
    }

    // مجموع العنابر مقابل الكلي: اختلاف يعني أن أحد الرقمين خاطئ، ولا شيء
    // يخبرنا أيّهما. نُظهر التنبيه ولا نُصحّح تلقائياً.
    if (balance.sections.isNotEmpty) {
      final sectionTotal = balance.sectionsMortalityTotal;
      if (sectionTotal != balance.mortalityCount) {
        issues.add(OpeningBalanceAuditIssue(
          code: codeSectionsMismatch,
          level: OpeningBalanceAuditLevel.warning,
          message: 'مجموع نفوق العنابر ($sectionTotal) لا يطابق النفوق الكلي '
              '(${balance.mortalityCount}) — فرق '
              '${(sectionTotal - balance.mortalityCount).abs()}.',
          flockId: balance.flockId,
          actual: sectionTotal,
          declared: balance.mortalityCount,
        ));
      }
    }

    // لا مخزون سابق في رصيد ابتدائي، فالمُخرَّج لا يجوز أن يتجاوز المُنتَج.
    if (balance.eggsDispatched > balance.eggsProduced) {
      issues.add(OpeningBalanceAuditIssue(
        code: codeDispatchedExceedsProduced,
        level: OpeningBalanceAuditLevel.warning,
        message: 'البيض المُخرَّج (${balance.eggsDispatched}) أكبر من '
            'المُنتَج (${balance.eggsProduced}) — المخزون الافتتاحي سالب.',
        flockId: balance.flockId,
        actual: balance.eggsProduced,
        declared: balance.eggsDispatched,
      ));
    }

    if (balance.asOfDate != null &&
        balance.asOfDate!.isBefore(balance.createdAt)) {
      issues.add(OpeningBalanceAuditIssue(
        code: codeAsOfBeforeCreated,
        level: OpeningBalanceAuditLevel.warning,
        message: 'تاريخ استحقاق الأرصدة يسبق تاريخ تسجيلها — راجع التواريخ.',
        flockId: balance.flockId,
      ));
    }

    return issues;
  }

  /// يفحص مجموعة أرصدة ويعيد كل ملاحظاتها.
  static List<OpeningBalanceAuditIssue> checkAll(
          Iterable<OpeningBalanceModel> balances) =>
      [for (final b in balances) ...check(b)];

  /// تنبيه وضع التقرير: هل يحتوي هذا الرصيد إجمالياً مستثنى من فترة؟
  ///
  /// يعيد `null` إذا لم يكن هناك ما يُنبَّه عليه (رصيد حركات مؤرخة، أو
  /// التقرير تراكمي فالإجمالي محتسب).
  static OpeningBalanceAuditIssue? periodExclusionWarning(
    OpeningBalanceModel balance,
    ReportMode mode,
  ) {
    if (mode != ReportMode.period) return null;
    if (!balance.isAggregated) return null;
    return OpeningBalanceAuditIssue(
      code: codeAggregatedExcludedFromPeriod,
      level: OpeningBalanceAuditLevel.warning,
      message: 'أرصدة القطيع القديم إجمالية بلا تواريخ، لذلك لا تدخل تقارير '
          'الفترة. اعرض التقرير «تراكمي» لتشملها.',
      flockId: balance.flockId,
    );
  }
}

/// مجموع الأرصدة الافتتاحية بوضع تقرير محدد — **مصدر واحد للجمع**.
///
/// كل شاشة كانت تجمع الحقول بنفسها (`fold` متكرر في ستة مواضع)؛ أي اختلاف
/// في شرط الوضع يُنتج أرقاماً متعارضة. هنا الشرط مرة واحدة.
class OpeningBalanceTotals {
  const OpeningBalanceTotals({
    this.initialBirds = 0,
    this.mortalityCount = 0,
    this.eggsProduced = 0,
    this.eggsDispatched = 0,
    this.feedConsumedKg = 0,
    this.totalPayments = 0,
    this.totalRevenues = 0,
    this.includedCount = 0,
    this.excludedCount = 0,
    this.hasAggregated = false,
    this.excludedForPeriod = false,
  });

  /// لا شيء — يُستخدم كقيمة ابتدائية آمنة.
  static const OpeningBalanceTotals empty = OpeningBalanceTotals();

  final int initialBirds;
  final int mortalityCount;
  final int eggsProduced;
  final int eggsDispatched;
  final double feedConsumedKg;
  final double totalPayments;
  final double totalRevenues;

  /// عدد الأرصدة التي دخلت المجموع.
  final int includedCount;

  /// عدد الأرصدة المستثناة (لأن الوضع «فترة»).
  final int excludedCount;

  /// هل في المزرعة أرصدة مُجمَّعة (بلا تواريخ)؟
  final bool hasAggregated;

  /// هل استُثنيت الأرصدة لأن التقرير لفترة محدودة؟
  final bool excludedForPeriod;

  /// مخزون البيض الافتتاحي الصافي.
  int get netEggs => eggsProduced - eggsDispatched;

  /// الطيور الحالية المقدرة من الأرصدة.
  int get currentBirds => initialBirds - mortalityCount;

  bool get isEmpty => includedCount == 0;

  /// يجمع الأرصدة وفق وضع التقرير.
  ///
  /// * [ReportMode.cumulative] — تُحتسب كل الأرصدة (ومعها الإجماليات).
  /// * [ReportMode.period] — **لا يُحتسب أي رصيد افتتاحي**: لا تاريخ لأي
  ///   بيضة منه، وتوزيعه على الأيام تخمين. تعود النتيجة أصفاراً مع
  ///   `excludedForPeriod = true` ليعرض النداء تنبيهاً.
  static OpeningBalanceTotals sum(
    Iterable<OpeningBalanceModel> balances, {
    ReportMode mode = ReportMode.cumulative,
  }) {
    final list = balances.toList(growable: false);
    final hasAggregated = list.any((b) => b.isAggregated);

    if (mode == ReportMode.period) {
      return OpeningBalanceTotals(
        includedCount: 0,
        excludedCount: list.length,
        hasAggregated: hasAggregated,
        excludedForPeriod: list.isNotEmpty,
      );
    }

    var initialBirds = 0;
    var mortality = 0;
    var produced = 0;
    var dispatched = 0;
    var feed = 0.0;
    var payments = 0.0;
    var revenues = 0.0;

    for (final b in list) {
      initialBirds += b.initialBirds;
      mortality += b.mortalityCount;
      produced += b.eggsProduced;
      dispatched += b.eggsDispatched;
      feed += b.feedConsumedKg;
      payments += b.totalPayments;
      revenues += b.totalRevenues;
    }

    return OpeningBalanceTotals(
      initialBirds: initialBirds,
      mortalityCount: mortality,
      eggsProduced: produced,
      eggsDispatched: dispatched,
      feedConsumedKg: feed,
      totalPayments: payments,
      totalRevenues: revenues,
      includedCount: list.length,
      hasAggregated: hasAggregated,
    );
  }

  /// المجموع كأرصدة مفتاحية للعرض في بطاقة واحدة.
  Map<String, num> asDisplayMap() => {
        'initial_birds': initialBirds,
        'mortality_count': mortalityCount,
        'eggs_produced': eggsProduced,
        'eggs_dispatched': eggsDispatched,
        'net_eggs': netEggs,
        'feed_consumed_kg': feedConsumedKg,
        'total_payments': totalPayments,
        'total_revenues': totalRevenues,
      };
}
