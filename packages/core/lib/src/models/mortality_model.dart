import '../constants/enums.dart';

/// نموذج سجل النفوق
class MortalityModel {
  final String? id;
  final String farmId;
  final String flockId;
  final DateTime date;
  final int count;
  final MortalityReason reason;
  final String? reasonOther;
  final String? notes;
  final String? imageUrl;
  final String workerId;
  final SyncStatus syncStatus;
  final int? sectionNo;
  final int version;
  final int? previousVersion;

  /// حالة المراجعة — يضبطها الخادم فقط (قراءة فقط على العميل).
  /// 'pending' | 'approved' | 'returned'
  final String reviewStatus;

  /// ملاحظة المراجع (عند الإرجاع)
  final String? reviewNote;

  /// وقت المراجعة (من الخادم)
  final DateTime? reviewedAt;

  /// معرّف من راجع السجل (من الخادم)
  final String? reviewedBy;

  const MortalityModel({
    this.id,
    required this.farmId,
    required this.flockId,
    required this.date,
    required this.count,
    required this.reason,
    this.reasonOther,
    this.notes,
    this.imageUrl,
    required this.workerId,
    this.syncStatus = SyncStatus.pending,
    this.sectionNo,
    this.version = 1,
    this.previousVersion,
    this.reviewStatus = 'pending',
    this.reviewNote,
    this.reviewedAt,
    this.reviewedBy,
  });

  MortalityModel copyWith({
    String? id,
    String? farmId,
    String? flockId,
    DateTime? date,
    int? count,
    MortalityReason? reason,
    String? reasonOther,
    String? notes,
    String? imageUrl,
    String? workerId,
    SyncStatus? syncStatus,
    int? sectionNo,
    int? version,
    int? previousVersion,
    String? reviewStatus,
    String? reviewNote,
    DateTime? reviewedAt,
    String? reviewedBy,
    bool clearImage = false,
  }) {
    return MortalityModel(
      id: id ?? this.id,
      farmId: farmId ?? this.farmId,
      flockId: flockId ?? this.flockId,
      date: date ?? this.date,
      count: count ?? this.count,
      reason: reason ?? this.reason,
      reasonOther: reasonOther ?? this.reasonOther,
      notes: notes ?? this.notes,
      // ═══ PHASE 3: `copyWith(imageUrl: null)` لا يُصفّر الحقل (كل الحقول
      // تستخدم `?? this.x`). فشل رفع الصورة يستوجب مسح مسار الملف المحلي
      // قبل إرسال السجل، وإلا وصل مسار جهاز العامل إلى الخادم. لذلك أُضيف
      // علم صريح على نمط `ExpenseModel.clearFlock`.
      imageUrl: clearImage ? null : (imageUrl ?? this.imageUrl),
      workerId: workerId ?? this.workerId,
      syncStatus: syncStatus ?? this.syncStatus,
      sectionNo: sectionNo ?? this.sectionNo,
      version: version ?? this.version,
      previousVersion: previousVersion ?? this.previousVersion,
      reviewStatus: reviewStatus ?? this.reviewStatus,
      reviewNote: reviewNote ?? this.reviewNote,
      reviewedAt: reviewedAt ?? this.reviewedAt,
      reviewedBy: reviewedBy ?? this.reviewedBy,
    );
  }

  bool get isValid => count > 0 && date.isBefore(DateTime.now().add(const Duration(days: 1)));

  factory MortalityModel.fromJson(Map<String, dynamic> json) {
    return MortalityModel(
      id: json['id'] as String?,
      farmId: json['farm_id'] as String,
      flockId: json['flock_id'] as String,
      date: DateTime.parse(json['date'] as String),
      count: json['count'] as int,
      reason: MortalityReason.fromDbValue(json['reason'] as String? ?? ''),
      reasonOther: json['reason_other'] as String?,
      notes: json['notes'] as String?,
      imageUrl: json['image_url'] as String?,
      workerId: json['worker_id'] as String,
      sectionNo: json['section_no'] as int?,
      syncStatus: SyncStatus.values.firstWhere(
        (e) => e.name == json['sync_status'],
        orElse: () => SyncStatus.pending,
      ),
      version: json['version'] as int? ?? 1,
      // ═══ حالة المراجعة — قراءة فقط من الخادم (لا تُرسل أبداً) ═══
      reviewStatus: (json['review_status'] as String?) ?? 'pending',
      reviewNote: json['review_note'] as String?,
      reviewedAt: json['reviewed_at'] != null
          ? DateTime.tryParse(json['reviewed_at'] as String)
          : null,
      reviewedBy: json['reviewed_by'] as String?,
    );
  }

  Map<String, dynamic> toJson() => {
        if (id != null) 'id': id,
        'farm_id': farmId,
        'flock_id': flockId,
        'date': date.toIso8601String().split('T').first,
        'count': count,
        'reason': reason.dbValue,
        'reason_other': reasonOther,
        'notes': notes,
        'image_url': imageUrl,
        'worker_id': workerId,
        if (sectionNo != null) 'section_no': sectionNo,
        'sync_status': syncStatus.name,
        'version': version,
      };
}
