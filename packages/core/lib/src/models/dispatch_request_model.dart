import '../utils/egg_calculator.dart';

/// نموذج طلب التخريج (approvals)
///
/// طلب يُنشئه العامل عندما يحاول تخريج كمية أكبر من المخزون المتاح،
/// ثم يعتمده أو يرفضه المدير.
///
/// **توحيد الأسماء:** الأعمدة هنا مطابقة حرفياً لأعمدة الجدول على الخادم
/// (`dispatch_requests` في `schema_production.sql`)، بعد أن كانت النسخة
/// السابقة تستخدم `requested_cartons` / `requested_trays` محلياً مقابل
/// `cartons` / `trays` على الخادم — وهو أحد أسباب فشل المزامنة.
///
/// **حالة التوافق:** القراءة (`fromJson` / `fromMap`) تتسامح مع الأسماء
/// القديمة (`requested_cartons` / `requested_trays`) الموجودة في قواعد
/// البيانات المحلية المبنية قبل الترقية، حتى لا تُفقد الطلبات القديمة.
class DispatchRequestModel {
  /// حالات الطلب المعتمدة (مطابقة لقيم CHECK/الاستخدام على الخادم)
  static const String statusPending = 'pending';
  static const String statusApproved = 'approved';
  static const String statusRejected = 'rejected';

  final String? id;
  final String farmId;

  /// القطيع الذي يخصّه الطلب (اختياري — الخادم يسمح به)
  final String? flockId;

  /// الزبون المطلوب التخريج له (اختياري — الخادم يسمح بـ NULL)
  final String? customerId;

  /// الكمية المطلوبة بالكراتين (الكرتون = 360 بيضة)
  final int cartons;

  /// الكمية المطلوبة بالصحون الإضافية (الصحن = 30 بيضة)
  final int trays;

  /// إجمالي البيض المطلوب — محسوب تلقائياً ككراتين + صحون
  final int totalEggs;

  /// المخزون المتاح وقت إنشاء الطلب (سياق القرار للمدير)
  final int stockEggs;

  /// الحالة: pending / approved / rejected
  final String status;

  /// العامل الذي أنشأ الطلب
  final String? workerId;

  /// ملاحظات العامل (الخادم يقبل `notes` في قائمة الأعمدة المسموحة)
  final String? notes;

  final DateTime createdAt;
  final DateTime? updatedAt;

  /// وقت قرار المدير — يُسجَّل محلياً ويرفع ضمن حمولة status
  final DateTime? decidedAt;

  /// معرّف المدير الذي اتخذ القرار
  final String? decidedBy;

  const DispatchRequestModel({
    this.id,
    required this.farmId,
    this.flockId,
    this.customerId,
    this.cartons = 0,
    this.trays = 0,
    int? totalEggs,
    this.stockEggs = 0,
    this.status = statusPending,
    this.workerId,
    this.notes,
    required this.createdAt,
    this.updatedAt,
    this.decidedAt,
    this.decidedBy,
  }) : totalEggs = totalEggs ?? (cartons * 360) + (trays * 30);

  /// هل الطلب ما زال بانتظار قرار المدير؟
  bool get isPending => status == statusPending;

  /// هل اعتمده المدير؟
  bool get isApproved => status == statusApproved;

  /// هل رفضه المدير؟
  bool get isRejected => status == statusRejected;

  /// فرق الطلب عن المخزون (موجب = طلب أكبر من المتاح)
  int get deficit =>
      totalEggs - stockEggs;

  /// نسخة معدّلة بالقرار — تُستخدم من شاشة الموافقات
  DispatchRequestModel decided({
    required String status,
    required DateTime decidedAt,
    String? decidedBy,
  }) {
    return DispatchRequestModel(
      id: id,
      farmId: farmId,
      flockId: flockId,
      customerId: customerId,
      cartons: cartons,
      trays: trays,
      totalEggs: totalEggs,
      stockEggs: stockEggs,
      status: status,
      workerId: workerId,
      notes: notes,
      createdAt: createdAt,
      updatedAt: updatedAt,
      decidedAt: decidedAt,
      decidedBy: decidedBy ?? this.decidedBy,
    );
  }

  factory DispatchRequestModel.fromJson(Map<String, dynamic> json) {
    final cartons = _asInt(
      json['cartons'] ?? json['requested_cartons'],
    );
    final trays = _asInt(
      json['trays'] ?? json['requested_trays'],
    );

    return DispatchRequestModel(
      id: json['id']?.toString(),
      farmId: json['farm_id']?.toString() ?? '',
      flockId: _asNullableString(json['flock_id']),
      customerId: _asNullableString(json['customer_id']),
      cartons: cartons,
      trays: trays,
      totalEggs: json['total_eggs'] == null
          ? null
          : _asInt(json['total_eggs']),
      stockEggs: _asInt(json['stock_eggs']),
      status: _normalizeStatus(json['status']?.toString()),
      workerId: _asNullableString(json['worker_id']),
      notes: _asNullableString(json['notes']),
      createdAt: _asDate(json['created_at']) ?? DateTime.now(),
      updatedAt: _asDate(json['updated_at']),
      decidedAt: _asDate(json['decided_at']),
      decidedBy: _asNullableString(json['decided_by']),
    );
  }

  /// قراءة من صف SQLite — القيم قد تعود نصاً أو عدداً حسب العمود
  factory DispatchRequestModel.fromMap(Map<String, dynamic> map) =>
      DispatchRequestModel.fromJson(map);

  Map<String, dynamic> toJson() => {
        if (id != null) 'id': id,
        'farm_id': farmId,
        if (flockId != null) 'flock_id': flockId,
        if (customerId != null) 'customer_id': customerId,
        'cartons': cartons,
        'trays': trays,
        'total_eggs': totalEggs,
        'stock_eggs': stockEggs,
        'status': status,
        if (workerId != null) 'worker_id': workerId,
        if (notes != null) 'notes': notes,
        'created_at': createdAt.toIso8601String(),
        if (updatedAt != null) 'updated_at': updatedAt!.toIso8601String(),
        if (decidedAt != null) 'decided_at': decidedAt!.toIso8601String(),
        if (decidedBy != null) 'decided_by': decidedBy,
      };

  Map<String, dynamic> toMap() => toJson();

  /// إجمالي البيض من الكراتين/الصحون — مصدر واحد للحساب
  static int computeTotalEggs({required int cartons, required int trays}) =>
      EggCalculator.calculateTotal(
        cartons: cartons,
        trays: trays,
        looseEggs: 0,
      );

  // ── مساعدات تحويل متسامحة ─────────────────────────────────────────

  static int _asInt(dynamic value) {
    if (value == null) return 0;
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse(value.toString()) ?? 0;
  }

  static String? _asNullableString(dynamic value) {
    if (value == null) return null;
    final text = value.toString();
    return text.isEmpty || text == 'null' ? null : text;
  }

  static DateTime? _asDate(dynamic value) {
    if (value == null) return null;
    if (value is DateTime) return value;
    return DateTime.tryParse(value.toString());
  }

  /// توحيد الحالات القديمة/الغريبة إلى الثلاث المعتمدة
  static String _normalizeStatus(String? raw) {
    switch (raw?.toLowerCase().trim()) {
      case 'approved':
      case 'accepted':
      case 'معتمد':
        return statusApproved;
      case 'rejected':
      case 'declined':
      case 'مرفوض':
        return statusRejected;
      default:
        return statusPending;
    }
  }
}
