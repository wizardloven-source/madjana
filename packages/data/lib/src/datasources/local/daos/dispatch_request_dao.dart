import 'package:core/core.dart';
import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';
import '../local_database.dart';

/// DAO لطلبات التخريج (approvals)
///
/// كل كتابة هنا تُسجَّل في `sync_queue` عبر `LocalDatabase.enqueueChange`
/// حتى تُرفع للخادم ضمن دفعة المزامنة القادمة — نفس نمط بقية الـ DAOs.
///
/// الأعمدة موحّدة مع جدول الخادم `dispatch_requests`:
/// `cartons`, `trays`, `total_eggs`, `stock_eggs`, `flock_id`, `worker_id`,
/// `status`, `notes`, `created_at`, `updated_at`, `decided_at`, `decided_by`.
class DispatchRequestDao {
  static const String _table = 'dispatch_requests';
  static const _uuid = Uuid();

  Future<String> insert(DispatchRequestModel record) async {
    final db = await LocalDatabase.database;
    final id = _uuid.v4();
    final now = DateTime.now().toIso8601String();

    await db.insert(_table, {
      'id': id,
      'farm_id': record.farmId,
      if (record.flockId != null) 'flock_id': record.flockId,
      'customer_id': record.customerId,
      'cartons': record.cartons,
      'trays': record.trays,
      'total_eggs': record.totalEggs,
      'stock_eggs': record.stockEggs,
      'status': record.status,
      if (record.workerId != null) 'worker_id': record.workerId,
      'notes': record.notes,
      'sync_status': SyncStatus.pending.name,
      'version': 1,
      'created_at': record.createdAt.toIso8601String(),
      'updated_at': now,
    });

    // الحمولة تبقى داخل قائمة الأعمدة المسموحة على الخادم
    // (v_allowed_cols في sync_records_batch) — لا decided_at/decided_by هنا.
    await LocalDatabase.enqueueChange(
      tableName: _table,
      recordId: id,
      action: 'INSERT',
      farmId: record.farmId,
      payload: {
        if (record.flockId != null) 'flock_id': record.flockId,
        if (record.customerId != null) 'customer_id': record.customerId,
        'cartons': record.cartons,
        'trays': record.trays,
        'total_eggs': record.totalEggs,
        'stock_eggs': record.stockEggs,
        'status': record.status,
        if (record.workerId != null) 'worker_id': record.workerId,
        if (record.notes != null) 'notes': record.notes,
      },
    );

    return id;
  }

  Future<List<DispatchRequestModel>> getAll({String? farmId}) async {
    final db = await LocalDatabase.database;
    final where = <String>['deleted_at IS NULL'];
    final args = <dynamic>[];

    if (farmId != null) {
      where.add('farm_id = ?');
      args.add(farmId);
    }

    final maps = await db.query(
      _table,
      where: where.join(' AND '),
      whereArgs: args.isEmpty ? null : args,
      orderBy: 'created_at DESC',
    );
    return maps.map(_fromMap).toList();
  }

  Future<List<DispatchRequestModel>> getByFarm(String farmId) =>
      getAll(farmId: farmId);

  /// الطلبات المعلّقة فقط — تُستخدم شاشة الموافقات وبادج العدّاد
  Future<List<DispatchRequestModel>> getPending({String? farmId}) async {
    final db = await LocalDatabase.database;
    final where = <String>["status = ?", 'deleted_at IS NULL'];
    final args = <dynamic>[DispatchRequestModel.statusPending];

    if (farmId != null) {
      where.add('farm_id = ?');
      args.add(farmId);
    }

    final maps = await db.query(
      _table,
      where: where.join(' AND '),
      whereArgs: args,
      orderBy: 'created_at DESC',
    );
    return maps.map(_fromMap).toList();
  }

  /// عدّاد الطلبات المعلّقة (للبادج في الشاشة/لوحة التحكم)
  Future<int> countPending({String? farmId}) async {
    final db = await LocalDatabase.database;
    final where = <String>["status = ?", 'deleted_at IS NULL'];
    final args = <dynamic>[DispatchRequestModel.statusPending];

    if (farmId != null) {
      where.add('farm_id = ?');
      args.add(farmId);
    }

    final rows = await db.rawQuery(
      'SELECT COUNT(*) AS count FROM $_table WHERE ${where.join(' AND ')}',
      args,
    );
    return Sqflite.firstIntValue(rows) ?? 0;
  }

  Future<DispatchRequestModel?> getById(String id) async {
    final db = await LocalDatabase.database;
    final rows = await db.query(
      _table,
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    return rows.isEmpty ? null : _fromMap(rows.first);
  }

  /// قرار المدير: اعتماد أو رفض.
  ///
  /// يكتب محلياً (status + decided_at + decided_by + updated_at) ثم يُسجّل
  /// العملية في `sync_queue` مع `previous_version` لتطبيق OCC على الخادم.
  Future<void> decide({
    required String id,
    required String status,
    String? decidedBy,
    DateTime? decidedAt,
  }) =>
      _applyDecision(
        id: id,
        status: status,
        decidedBy: decidedBy,
        decidedAt: decidedAt,
      );

  /// تحديث الحالة فقط — يبقى للتوافق مع الشاشات القديمة.
  Future<void> updateStatus(String id, String status) =>
      decide(id: id, status: status);

  /// اعتماد الطلب
  Future<void> approve({
    required String id,
    String? decidedBy,
    DateTime? decidedAt,
  }) =>
      _applyDecision(
        id: id,
        status: DispatchRequestModel.statusApproved,
        decidedBy: decidedBy,
        decidedAt: decidedAt,
      );

  /// رفض الطلب
  Future<void> reject({
    required String id,
    String? decidedBy,
    DateTime? decidedAt,
  }) =>
      _applyDecision(
        id: id,
        status: DispatchRequestModel.statusRejected,
        decidedBy: decidedBy,
        decidedAt: decidedAt,
      );

  Future<void> _applyDecision({
    required String id,
    required String status,
    String? decidedBy,
    DateTime? decidedAt,
  }) async {
    final db = await LocalDatabase.database;
    final now = DateTime.now();
    final decided = decidedAt ?? now;

    final existing = await db.query(
      _table,
      columns: ['farm_id', 'version'],
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (existing.isEmpty) return;

    final farmId = existing.first['farm_id'] as String?;
    final version = (existing.first['version'] as num?)?.toInt() ?? 1;

    await db.update(
      _table,
      {
        'status': status,
        'decided_at': decided.toIso8601String(),
        if (decidedBy != null) 'decided_by': decidedBy,
        'updated_at': now.toIso8601String(),
        'sync_status': SyncStatus.pending.name,
      },
      where: 'id = ?',
      whereArgs: [id],
    );

    // status داخل قائمة الأعمدة المسموحة للمدير؛ decided_at/decided_by
    // مخصّصة للمدير أيضاً في v_allowed_cols لكن نُبقيها محلية فقط لأن
    // بعض إصدارات الخادم لا تتضمنها في الجدول الأساسي.
    await LocalDatabase.enqueueChange(
      tableName: _table,
      recordId: id,
      action: 'UPDATE',
      previousVersion: version,
      farmId: farmId,
      payload: {'status': status},
    );
  }

  /// حذف محلي (tombstone): يُعلَّم deleted_at ويُسجَّل DELETE في الطابور.
  Future<void> delete(String id) async {
    final db = await LocalDatabase.database;
    final existing = await db.query(
      _table,
      columns: ['farm_id', 'version'],
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (existing.isEmpty) return;

    final farmId = existing.first['farm_id'] as String?;
    final version = (existing.first['version'] as num?)?.toInt() ?? 1;
    final now = DateTime.now().toIso8601String();

    await db.update(
      _table,
      {
        'deleted_at': now,
        'updated_at': now,
        'sync_status': SyncStatus.pending.name,
      },
      where: 'id = ?',
      whereArgs: [id],
    );

    await LocalDatabase.enqueueChange(
      tableName: _table,
      recordId: id,
      action: 'DELETE',
      previousVersion: version,
      farmId: farmId,
      payload: const {},
    );
  }

  DispatchRequestModel _fromMap(Map<String, dynamic> map) {
    // fromJson في النموذج يتسامح مع الأسماء القديمة
    // (requested_cartons / requested_trays) والقيم النصية من SQLite.
    return DispatchRequestModel.fromJson(map);
  }
}
