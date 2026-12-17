/// بيانات عنبر واحد داخل قطيع قديم
class OpeningSectionModel {
  final int sectionNo;
  final int initialBirds;
  final int mortalityCount;

  const OpeningSectionModel({
    required this.sectionNo,
    required this.initialBirds,
    this.mortalityCount = 0,
  });

  Map<String, dynamic> toJson() => {
        'section_no': sectionNo,
        'initial_birds': initialBirds,
        'mortality_count': mortalityCount,
      };

  factory OpeningSectionModel.fromJson(Map<String, dynamic> json) {
    return OpeningSectionModel(
      sectionNo: json['section_no'] as int,
      initialBirds: json['initial_birds'] as int,
      mortalityCount: json['mortality_count'] as int? ?? 0,
    );
  }
}

/// الأرصدة الافتتاحية لقطيع قديم دخل الخدمة قبل النظام
///
/// تُحفظ مرة واحدة عند إعداد قطيع قديم، وتُضاف إلى مجاميع
/// لوحة التحكم والتقارير (إنتاج بيض، تخريج، علف، نفوق، مدفوعات، إيرادات).
class OpeningBalanceModel {
  final String id;
  final String farmId;
  final String flockId;

  /// تاريخ تجهيز الأرصدة
  final DateTime createdAt;

  /// إجمالي البيض المنتج حتى الآن
  final int eggsProduced;

  /// إجمالي البيض المُخرَّج حتى الآن
  final int eggsDispatched;

  /// إجمالي العلف المستهلك حتى الآن (كغ)
  final double feedConsumedKg;

  /// عدد الدجاج الأولي قبل تشغيل النظام
  final int initialBirds;

  /// إجمالي النفوق حتى الآن
  final int mortalityCount;

  /// إجمالي المدفوعات المصروفة حتى الآن
  final double totalPayments;

  /// إجمالي الإيرادات المحصّلة حتى الآن
  final double totalRevenues;

  /// تفصيل العنابر (كُل عنبر: العدد الأولي + النفوق)
  final List<OpeningSectionModel> sections;

  /// هل هذه الأرصدة **مُجمَّعة بلا تواريخ**؟
  ///
  /// معالج القطيع القديم يسأل «أدخل الإجمالي المتراكم منذ بدء الدورة حتى
  /// الآن»، أي أن الرقم إجمالي واحد لا يعرف توزيعه على أيام. تفريقه على
  /// منحنى زمني مُختلق يجعل تقارير الفترات كاذبة (بيض يظهر في أيام لم
  /// يُنتج فيها). لذلك تُعلَّم هذه الأرصدة كمُجمَّعة، وتُحتسب:
  ///   - كاملة في التقارير التراكمية (عمر الدورة).
  ///   - **مستثناة** من تقارير الفترات المحدودة، مع تنبيه مراجعة ظاهر.
  ///
  /// الافتراضي `false` حتى تبقى الأرصدة القديمة والاختبارات كما هي.
  final bool isAggregated;

  /// تاريخ استحقاق الأرصدة المُجمَّعة (آخر يوم شمله الإجمالي)، إن عُرف.
  ///
  /// هذا **ليس** تاريخ توزيع: هو نهاية نافذة الإجمالي فقط، ويُستخدم لفحص
  /// «هل يقع هذا الرصيد داخل نطاق التقرير المطلوب؟» بدل تفريقه على أيام.
  final DateTime? asOfDate;

  const OpeningBalanceModel({
    required this.id,
    required this.farmId,
    required this.flockId,
    required this.createdAt,
    this.eggsProduced = 0,
    this.eggsDispatched = 0,
    this.feedConsumedKg = 0,
    this.initialBirds = 0,
    this.mortalityCount = 0,
    this.totalPayments = 0,
    this.totalRevenues = 0,
    this.sections = const [],
    this.isAggregated = false,
    this.asOfDate,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'farm_id': farmId,
        'flock_id': flockId,
        'created_at': createdAt.toIso8601String(),
        'eggs_produced': eggsProduced,
        'eggs_dispatched': eggsDispatched,
        'feed_consumed_kg': feedConsumedKg,
        'initial_birds': initialBirds,
        'mortality_count': mortalityCount,
        'total_payments': totalPayments,
        'total_revenues': totalRevenues,
        'sections': sections.map((s) => s.toJson()).toList(),
        'is_aggregated': isAggregated,
        if (asOfDate != null) 'as_of_date': asOfDate!.toIso8601String(),
      };

  factory OpeningBalanceModel.fromJson(Map<String, dynamic> json) {
    return OpeningBalanceModel(
      id: json['id'] as String,
      farmId: json['farm_id'] as String,
      flockId: json['flock_id'] as String,
      createdAt: DateTime.parse(json['created_at'] as String),
      eggsProduced: json['eggs_produced'] as int? ?? 0,
      eggsDispatched: json['eggs_dispatched'] as int? ?? 0,
      feedConsumedKg: (json['feed_consumed_kg'] as num?)?.toDouble() ?? 0,
      initialBirds: json['initial_birds'] as int? ?? 0,
      mortalityCount: json['mortality_count'] as int? ?? 0,
      totalPayments: (json['total_payments'] as num?)?.toDouble() ?? 0,
      totalRevenues: (json['total_revenues'] as num?)?.toDouble() ?? 0,
      sections: (json['sections'] as List? ?? const [])
          .map((e) => OpeningSectionModel.fromJson(
              Map<String, dynamic>.from(e as Map)))
          .toList(),
      isAggregated: _asBool(json['is_aggregated']),
      asOfDate: _asDate(json['as_of_date']),
    );
  }

  /// يقبل `true/false` من الخادم و`0/1` أو نصاً من SQLite والنسخ الاحتياطية.
  static bool _asBool(Object? raw) {
    if (raw == null) return false;
    if (raw is bool) return raw;
    if (raw is num) return raw != 0;
    final text = raw.toString().trim().toLowerCase();
    return text == '1' || text == 'true';
  }

  static DateTime? _asDate(Object? raw) {
    if (raw == null) return null;
    final text = raw.toString();
    if (text.isEmpty) return null;
    return DateTime.tryParse(text);
  }

  /// إجمالي النفوق عبر العنابر (للتحقق من تطابقه مع الكلي)
  int get sectionsMortalityTotal =>
      sections.fold(0, (s, sec) => s + sec.mortalityCount);

  /// عدد الطيور الحالي المقدر = الأولي - النفوق الكلي
  int get currentBirds => initialBirds - mortalityCount;

  /// نهاية نافذة الإجمالي: تاريخ الاستحقاق إن وُجد، وإلا تاريخ التجهيز.
  DateTime get effectiveAsOf => asOfDate ?? createdAt;

  /// مخزون البيض الافتتاحي الصافي (منتج − مُخرَّج)
  int get netEggs => eggsProduced - eggsDispatched;

  /// نسخة معدّلة تُستخدم عند ترحيل الأرصدة القديمة أو تصحيح علم التجميع.
  OpeningBalanceModel copyWith({
    bool? isAggregated,
    DateTime? asOfDate,
    bool clearAsOfDate = false,
  }) {
    return OpeningBalanceModel(
      id: id,
      farmId: farmId,
      flockId: flockId,
      createdAt: createdAt,
      eggsProduced: eggsProduced,
      eggsDispatched: eggsDispatched,
      feedConsumedKg: feedConsumedKg,
      initialBirds: initialBirds,
      mortalityCount: mortalityCount,
      totalPayments: totalPayments,
      totalRevenues: totalRevenues,
      sections: sections,
      isAggregated: isAggregated ?? this.isAggregated,
      asOfDate: clearAsOfDate ? null : (asOfDate ?? this.asOfDate),
    );
  }
}
