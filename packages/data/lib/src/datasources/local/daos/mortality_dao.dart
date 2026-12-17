import 'package:core/core.dart';
import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';
import '../local_database.dart';

/// DAO للنفوق
class MortalityDao {
  static const String _table = 'mortality';
  static const _uuid = Uuid();

  Future<String> insert(MortalityModel record) async {
    final db = await LocalDatabase.database;
    // ═══ PHASE 3 ═══
    // إن حمل النموذج معرّفاً مسبقاً نستخدمه بدل توليد آخر. الشاشة تحتاجه
    // لتشتق مسار تخزين الصورة من معرّف السجل نفسه، بدل رفعها بمسار فيه
    // فجوة (`farms/x/mortality//file.jpg`) ثم محاولة ربطها لاحقاً.
    final id = record.id ?? _uuid.v4();

    await db.insert(_table, {
      'id': id,
      'farm_id': record.farmId,
      'flock_id': record.flockId,
      'date': record.date.toIso8601String().split('T').first,
      'count': record.count,
      'reason': record.reason.dbValue,
      'reason_other': record.reasonOther,
      'notes': record.notes,
      'image_url': record.imageUrl,
      'section_no': record.sectionNo,
      'worker_id': record.workerId,
      'sync_status': SyncStatus.pending.name,
      'version': record.version,
      'created_at': DateTime.now().toIso8601String(),
      'updated_at': DateTime.now().toIso8601String(),
    });

    await LocalDatabase.enqueueChange(
      tableName: _table,
      recordId: id,
      action: 'INSERT',
      farmId: record.farmId,
      payload: _syncPayload(record),
    );

    return id;
  }

  /// ═══ PHASE 3 ═══
  /// حمولة المزامنة لسجل النفوق.
  ///
  /// `image_url` كان **مستبعداً عمداً** من هذه الحمولة، بينما الخادم يقبله
  /// ضمن قائمة أعمدة الجدول المسموح بها
  /// (`ARRAY['flock_id','date','count','reason','reason_other','notes',
  /// 'image_url','section_no','worker_id']`). النتيجة: حتى لو نجح رفع الصورة
  /// إلى التخزين، بقي عمود `image_url` فارغاً على الخادم، فتُفقد الصورة من
  /// منظور أي جهاز آخر. أُضيف الحقل الآن — لكن **بشرطين**:
  /// 1. ألا تكون القيمة مسار ملف محلي (`file://` أو `C:\...`)، لأن الخادم
  ///    سيخزّن مسار جهاز العامل الذي لا معنى له عند غيره.
  /// 2. أن تكون رابطاً بعيداً فعلياً (http/https).
  static Map<String, dynamic> _syncPayload(MortalityModel record) {
    final payload = <String, dynamic>{
      'flock_id': record.flockId,
      'date': record.date.toIso8601String().split('T').first,
      'count': record.count,
      'reason': record.reason.dbValue,
      'reason_other': record.reasonOther,
      'notes': record.notes,
      'section_no': record.sectionNo,
      'worker_id': record.workerId,
    };
    final imageUrl = record.imageUrl;
    if (imageUrl != null && _isRemoteUrl(imageUrl)) {
      payload['image_url'] = imageUrl;
    }
    return payload;
  }

  static bool _isRemoteUrl(String value) {
    if (!value.startsWith('http://') && !value.startsWith('https://')) {
      return false;
    }
    return Uri.tryParse(value)?.hasAuthority ?? false;
  }

  /// ═══ PHASE 3 ═══
  /// تثبيت رابط الصورة على سجل محفوظ مسبقاً، بعد نجاح رفعٍ متأخر
  /// (إعادة محاولة أو رفع بعد رجوع الشبكة).
  ///
  /// يحدّث الصفّ محلياً **ويُدرج عملية UPDATE في طابور المزامنة** بحيث يصل
  /// الرابط إلى الخادم. بدون ذلك يبقى `image_url` فارغاً على الخادم للأبد.
  /// لا يُنشئ نسخة إصدار جديدة إن كان الرابط نفسه مسجّلاً بالفعل.
  Future<bool> updateImageUrl(String id, String imageUrl) async {
    if (!_isRemoteUrl(imageUrl)) return false;

    final db = await LocalDatabase.database;
    final existing = await db.query(
      _table,
      columns: ['image_url', 'version', 'farm_id'],
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (existing.isEmpty) return false;
    if (existing.first['image_url'] == imageUrl) return true;

    final version = (existing.first['version'] as int?) ?? 1;
    final farmId = existing.first['farm_id'] as String?;

    await db.update(
      _table,
      {
        'image_url': imageUrl,
        // الصورة صارت على الخادم — لم تبق حاجة للمسار المحلي.
        'pending_image_path': null,
        'sync_status': SyncStatus.pending.name,
        'updated_at': DateTime.now().toIso8601String(),
      },
      where: 'id = ?',
      whereArgs: [id],
    );

    await LocalDatabase.enqueueChange(
      tableName: _table,
      recordId: id,
      action: 'UPDATE',
      farmId: farmId,
      previousVersion: version,
      payload: {'image_url': imageUrl},
    );

    return true;
  }

  /// ═══ PHASE 3 ═══
  /// تسجيل مسار صورة محلية فشل رفعها (حتى لا تُفقد الصورة نهائياً).
  ///
  /// كان فشل الرفع يعني فقداناً صامتاً: لا طابور رفع ولا عمود يحفظ المسار.
  /// العمود `pending_image_path` محلي فقط — لا يُرسل في المزامنة.
  Future<void> setPendingImagePath(String id, String? localPath) async {
    final db = await LocalDatabase.database;
    await db.update(
      _table,
      {'pending_image_path': localPath},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  /// ═══ PHASE 3 ═══
  /// السجلات التي لها صورة معلّقة (فشل رفعها) ولم يُثبَّت لها رابط بعد.
  Future<List<Map<String, String>>> getPendingImageUploads() async {
    final db = await LocalDatabase.database;
    final rows = await db.query(
      _table,
      columns: ['id', 'pending_image_path', 'farm_id'],
      where:
          "pending_image_path IS NOT NULL AND pending_image_path != '' "
          "AND (image_url IS NULL OR image_url = '')",
      orderBy: 'created_at DESC',
    );
    return rows
        .map((row) => {
              'id': row['id'] as String,
              'path': row['pending_image_path'] as String,
              'farm_id': (row['farm_id'] as String?) ?? '',
            })
        .toList();
  }

  /// جلب العدد الحالي للقطيع (من آخر حالة معروفة محلياً)
  Future<int> getFlockCurrentCount(String flockId) async {
    final db = await LocalDatabase.database;
    final result = await db.query(
      'flocks',
      where: 'id = ?',
      whereArgs: [flockId],
    );
    if (result.isEmpty) return 0;
    return result.first['current_count'] as int? ?? 0;
  }

  /// جلب سجلات اليوم
  Future<List<MortalityModel>> getTodayRecords(String farmId) async {
    final db = await LocalDatabase.database;
    final today = DateTime.now().toIso8601String().split('T').first;

    final maps = await db.query(
      _table,
      where: 'farm_id = ? AND date = ?',
      whereArgs: [farmId, today],
      orderBy: 'created_at DESC',
    );

    return maps.map(_fromMap).toList();
  }

  /// جلب كل السجلات (مع فلاتر)
  Future<List<MortalityModel>> getAll({
    String? farmId,
    DateTime? fromDate,
    DateTime? toDate,
  }) async {
    final db = await LocalDatabase.database;
    final where = <String>[];
    final args = <dynamic>[];

    if (farmId != null) {
      where.add('farm_id = ?');
      args.add(farmId);
    }
    if (fromDate != null) {
      where.add('date >= ?');
      args.add(fromDate.toIso8601String().split('T').first);
    }
    if (toDate != null) {
      where.add('date <= ?');
      args.add(toDate.toIso8601String().split('T').first);
    }

    final maps = await db.query(
      _table,
      where: where.isEmpty ? null : where.join(' AND '),
      whereArgs: args.isEmpty ? null : args,
      orderBy: 'date DESC, created_at DESC',
    );

    return maps.map(_fromMap).toList();
  }

  /// جلب السجلات المعلقة
  Future<List<MortalityModel>> getPendingRecords({int limit = 50}) async {
    final db = await LocalDatabase.database;
    final maps = await db.query(
      _table,
      where: 'sync_status = ?',
      whereArgs: [SyncStatus.pending.name],
      limit: limit,
    );
    return maps.map(_fromMap).toList();
  }

  /// تحديث حالة المزامنة
  Future<void> updateSyncStatus(String id, SyncStatus status) async {
    final db = await LocalDatabase.database;
    await db.update(
      _table,
      {
        'sync_status': status.name,
        'updated_at': DateTime.now().toIso8601String(),
      },
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  /// استبدال السجل المحلي بالنسخة السحابية (حل التعارض)
  Future<void> replaceWithRemote(MortalityModel model) async {
    final db = await LocalDatabase.database;
    await db.update(
      _table,
      {
        'farm_id': model.farmId,
        'flock_id': model.flockId,
        'date': model.date.toIso8601String().split('T').first,
        'count': model.count,
        'reason': model.reason.dbValue,
        'reason_other': model.reasonOther,
        'notes': model.notes,
        'image_url': model.imageUrl,
        'worker_id': model.workerId,
        'sync_status': SyncStatus.synced.name,
        // ═══ C1 FIX: تخزين إصدار الخادم المحلول ═══
        'version': model.version,
        'updated_at': DateTime.now().toIso8601String(),
      },
      where: 'id = ?',
      whereArgs: [model.id],
    );
  }

  Future<int> countPending() async {
    final db = await LocalDatabase.database;
    final result = await db.rawQuery(
      'SELECT COUNT(*) as count FROM $_table WHERE sync_status = ?',
      [SyncStatus.pending.name],
    );
    return Sqflite.firstIntValue(result) ?? 0;
  }

  /// حذف سجل
  Future<void> delete(String id) async {
    final db = await LocalDatabase.database;
    final existing = await db.query(_table,
        columns: ['version', 'farm_id'],
        where: 'id = ?',
        whereArgs: [id],
        limit: 1);
    final ver =
        existing.isNotEmpty ? (existing.first['version'] as int?) ?? 1 : 1;
    // farm_id يُقرأ من الصفّ نفسه قبل حذفه. كان الحذف يُدخل العملية في الطابور
    // بلا farmId، فيسقط `queueChange` إلى `getActiveFarmId()` من جدول session.
    // فإن بدّل العامل المدجنة قبل المزامنة وُسم الحذف بمدجنة الجلسة الجديدة،
    // فيُرفض بـAUTHORIZATION_DENIED أو يُطبَّق على السجل الخطأ.
    // مسار الإدراج في هذا الملف (:33–48) كان يُمرّر `farmId: record.farmId`
    // صراحةً؛ الحذف لم يُلحَق به.
    final farmId =
        existing.isNotEmpty ? existing.first['farm_id'] as String? : null;
    await db.delete(_table, where: 'id = ?', whereArgs: [id]);
    await LocalDatabase.enqueueChange(
      tableName: _table,
      recordId: id,
      action: 'DELETE',
      farmId: farmId,
      previousVersion: ver,
      payload: {'id': id},
    );
  }

  MortalityModel _fromMap(Map<String, dynamic> map) {
    return MortalityModel(
      id: map['id'] as String,
      farmId: map['farm_id'] as String,
      flockId: map['flock_id'] as String,
      date: DateTime.parse(map['date'] as String),
      count: map['count'] as int,
      reason: MortalityReason.fromDbValue(map['reason'] as String? ?? ''),
      reasonOther: map['reason_other'] as String?,
      notes: map['notes'] as String?,
      imageUrl: map['image_url'] as String?,
      workerId: map['worker_id'] as String,
      syncStatus: SyncStatus.values.firstWhere(
        (e) => e.name == map['sync_status'],
        orElse: () => SyncStatus.pending,
      ),
      // ═══ حالة المراجعة — قراءة فقط (تصل من الخادم عبر pull) ═══
      reviewStatus: (map['review_status'] as String?) ?? 'pending',
      reviewNote: map['review_note'] as String?,
      reviewedAt: map['reviewed_at'] != null
          ? DateTime.tryParse(map['reviewed_at'] as String)
          : null,
      reviewedBy: map['reviewed_by'] as String?,
      // ═══ C1 FIX: قراءة الإصدار من قاعدة البيانات ═══
      version: (map['version'] as int?) ?? 1,
    );
  }
}
