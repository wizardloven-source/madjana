import 'dart:convert';
import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';
import '../local_database.dart';

/// DAO لطابور المزامنة
///
/// ملاحظة الاتساق: المحرك في [SyncRepositoryImpl] يعتمد على عمود `id`
/// (= operation_id) لمطابقة العمليات وتحديث حالتها. هذا الـ DAO القديم
/// يُبقي نفس الاتفاقية: `insert` يولّد operation_id ويخزنه في `id`
/// و`operation_id`، وكل تحديثات الحالة تتم بعمود `id` — لا بـ record_id
/// (الذي قد يحمل عمليات متعددة لنفس السجل).
class SyncQueueDao {
  static const String _table = 'sync_queue';
  static const _uuid = Uuid();

  Future<String> insert({
    required String tableName,
    required String recordId,
    required Map<String, dynamic> payload,
    required String userId,
    String action = 'INSERT',
  }) async {
    final db = await LocalDatabase.database;
    final now = DateTime.now().toIso8601String();
    final operationId = _uuid.v4();

    await db.insert(_table, {
      'id': operationId,
      'operation_id': operationId,
      'table_name': tableName,
      'record_id': recordId,
      'action': action,
      'payload': jsonEncode(payload),
      'user_id': userId,
      'attempts': 0,
      'status': 'pending',
      'created_at': now,
      'updated_at': now,
    });
    return operationId;
  }

  Future<int> countByStatus(String status) async {
    final db = await LocalDatabase.database;
    final result = await db.rawQuery(
      'SELECT COUNT(*) as count FROM $_table WHERE status = ?',
      [status],
    );
    return Sqflite.firstIntValue(result) ?? 0;
  }

  Future<void> updateStatus(String operationId, String status) async {
    final db = await LocalDatabase.database;
    await db.update(
      _table,
      {
        'status': status,
        'updated_at': DateTime.now().toIso8601String(),
      },
      where: 'id = ?',
      whereArgs: [operationId],
    );
  }

  Future<void> incrementAttempts(String operationId) async {
    final db = await LocalDatabase.database;
    await db.rawUpdate(
      'UPDATE $_table SET attempts = attempts + 1, updated_at = ? WHERE id = ?',
      [DateTime.now().toIso8601String(), operationId],
    );
  }

  Future<void> updateError(String operationId, String error) async {
    final db = await LocalDatabase.database;
    await db.update(
      _table,
      {
        'last_error': error,
        'status': 'failed',
        'updated_at': DateTime.now().toIso8601String(),
      },
      where: 'id = ?',
      whereArgs: [operationId],
    );
  }

  Future<Map<String, dynamic>?> findByRecordId(String recordId) async {
    final db = await LocalDatabase.database;
    final rows = await db.query(_table, where: 'record_id = ?', whereArgs: [recordId], limit: 1);
    return rows.isEmpty ? null : rows.first;
  }

  Future<void> insertError(String error) async {
    final db = await LocalDatabase.database;
    final now = DateTime.now().toIso8601String();
    await db.insert(_table, {
      'id': _uuid.v4(),
      'table_name': 'errors',
      'record_id': _uuid.v4(),
      'action': 'ERROR',
      'payload': jsonEncode({'error': error}),
      'user_id': '',
      'attempts': 0,
      'last_error': error,
      'status': 'failed',
      'created_at': now,
      'updated_at': now,
    });
  }

  /// حذف السجلات المتزامنة القديمة لتقليل حجم الطابور
  Future<void> cleanSynced({int olderThanDays = 7}) async {
    final db = await LocalDatabase.database;
    final cutoff = DateTime.now()
        .subtract(Duration(days: olderThanDays))
        .toIso8601String();
    await db.delete(
      _table,
      where: 'status = ? AND updated_at < ?',
      whereArgs: ['synced', cutoff],
    );
  }

  /// علامة إدخالات الطابور كصراع (من حالة 'pending' إلى 'conflict')
  ///
  /// يحافظ على الحمولة المحلية لتجنب فقدان البيانات: لا يُعاد كتابة `payload`
  /// هنا إطلاقًا، لأن استبداله بحمولة الخادم يعني فقدان تعديل المستخدم غير المرفوع.
  Future<void> markAsConflict(
    String entryId,
    String errorMessage,
    Map<String, dynamic>? serverPayload,
  ) async {
    final db = await LocalDatabase.database;
    final now = DateTime.now().toIso8601String();
    await db.update(
      _table,
      {
        'status': 'conflict',
        'last_error': errorMessage,
        'updated_at': now,
      },
      where: 'id = ? AND status = ?',
      whereArgs: [entryId, 'pending'],
    );
  }

  /// تزيد عدد المحاولات وتعيد الحالة إلى 'failed' بعد عدد المحاولات المسموح به.
  Future<void> incrementAndMaybeFail(String operationId, {int maxAttempts = 5}) async {
    final db = await LocalDatabase.database;
    final current = await db.query(
      _table,
      columns: ['attempts', 'status'],
      where: 'id = ?',
      whereArgs: [operationId],
    );
    if (current.isEmpty) return;
    final attempts = (current.first['attempts'] as int?) ?? 0;
    if (attempts >= maxAttempts) {
      await updateStatus(operationId, 'failed');
    } else {
      await incrementAttempts(operationId);
    }
  }

  /// استعلام إدخالات الطابور ذات الحالة 'pending' بترتيب الإدخال.
  Future<List<Map<String, dynamic>>> getPendingOperations(int limit) async {
    final db = await LocalDatabase.database;
    return db.query(
      _table,
      where: 'status = ? AND attempts < 5',
      whereArgs: ['pending'],
      limit: limit,
      orderBy: 'created_at ASC',
    );
  }

  /// استعلام إدخالات الطابور ذات الحالة 'conflict' للمعالجة اليدوية.
  Future<List<Map<String, dynamic>>> getConflictOperations({int limit = 100}) async {
    final db = await LocalDatabase.database;
    return db.query(
      _table,
      where: 'status = ?',
      whereArgs: ['conflict'],
      limit: limit,
      orderBy: 'created_at DESC',
    );
  }

  /// يُعيد إدخالًا محصورًا في حالة الصراع إلى الطابور كمعلّق بعد حل الصراع يدويًا.
  Future<void> resolveConflictAndRequeue(String entryId) async {
    final db = await LocalDatabase.database;
    final now = DateTime.now().toIso8601String();
    await db.update(
      _table,
      {
        'status': 'pending',
        'attempts': 0,
        'last_error': null,
        'last_error_code': null,
        'next_retry_at': null,
        'updated_at': now,
      },
      where: 'id = ? AND status = ?',
      whereArgs: [entryId, 'conflict'],
    );
  }
}
