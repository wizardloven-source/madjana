import 'dart:convert';
import 'dart:math';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:core/core.dart';
import 'package:sqflite/sqflite.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../datasources/local/local_database.dart';
import '../datasources/local/daos/expense_dao.dart';

/// تنفيذ مستودع المزامنة (المرحلة 2)
class SyncRepositoryImpl implements SyncRepository {
  final SupabaseClient _supabase;

  /// حارس منع المزامنة المتوازية (زر يدوي + مزامنة تلقائية معاً).
  /// المزامنة المزدوجة تعيد رفع الطابور نفسه مرتين وتولّد صراعات OCC.
  bool _syncInProgress = false;

  SyncRepositoryImpl({
    required dynamic eggDao,
    required dynamic mortalityDao,
    required dynamic feedDao,
    required dynamic dispatchDao,
    required dynamic medicationDao,
    required dynamic customerDao,
    required dynamic paymentDao,
    ExpenseDao? expenseDao,
    required dynamic syncQueueDao,
    required dynamic remoteEgg,
    required dynamic remoteMortality,
    required dynamic remoteFeed,
    required dynamic remoteDispatch,
    required dynamic remoteMedication,
    required dynamic remotePayment,
    SupabaseClient? supabaseClient,
  }) : _supabase = supabaseClient ?? Supabase.instance.client;

  @override
  Future<List<SyncChangeModel>> getPendingChanges({
    int limit = 50,
    String? farmId,
  }) async {
    final db = await LocalDatabase.database;
    final now = DateTime.now().toIso8601String();
    final filterByFarm = farmId != null && farmId.trim().isNotEmpty;
    
    // ✅ تحسين الأداء: تحديد الأعمدة المطلوبة فقط بدلاً من SELECT *
    final results = await db.rawQuery('''
      SELECT operation_id, farm_id, table_name, record_id, action, 
             created_at, user_id, payload, status, attempts, last_error
      FROM sync_queue
      WHERE status = 'pending'
        AND (next_retry_at IS NULL OR next_retry_at <= ?)
        ${filterByFarm ? "AND (farm_id IS NULL OR farm_id = ?)" : ""}
      ORDER BY created_at ASC
      LIMIT ?
    ''', filterByFarm ? [now, farmId, limit] : [now, limit]);

    // farm_id is read from the queue row itself: the farm the record was
    // filed under at local creation time.
    //
    // It used to be overwritten with userMetadata['farm_id'] (the user's
    // active farm on the server), which is what filed records under the
    // wrong farm: a record created on farm A was uploaded as farm B after
    // the user switched.
    //
    // There is NO fallback to metadata now. For legacy rows with no farm_id
    // we read the farm from the local record itself (the authoritative
    // source) and persist it back into the queue row. If we cannot find it
    // we neither guess nor upload under some other farm: we record
    // last_error and leave the row unsent.
    final out = <SyncChangeModel>[];

    for (final map in results) {
      final queueFarmId = (map['farm_id'] ?? '').toString().trim();
      var resolvedFarmId = queueFarmId;

      if (resolvedFarmId.isEmpty) {
        resolvedFarmId = await _recoverFarmIdFromLocalRecord(
          db,
          tableName: (map['table_name'] ?? '').toString(),
          recordId: (map['record_id'] ?? '').toString(),
        );
        if (resolvedFarmId.isNotEmpty) {
          await db.update(
            'sync_queue',
            {'farm_id': resolvedFarmId},
            where: 'operation_id = ?',
            whereArgs: [map['operation_id']],
          );
        } else {
          await db.update(
            'sync_queue',
            {
              'last_error':
                  'farm_id غير معروف للسجل المحلي؛ لا يمكن رفعه دون مخاطرة '
                      'بتسجيله تحت مزرعة خاطئة',
              'next_retry_at': DateTime.now()
                  .add(const Duration(minutes: 30))
                  .toIso8601String(),
            },
            where: 'operation_id = ?',
            whereArgs: [map['operation_id']],
          );
          continue;
        }
      }

      out.add(SyncChangeModel.fromMap({
        'operation_id': map['operation_id'],
        'farm_id': resolvedFarmId,
        'table_name': map['table_name'],
        'record_id': map['record_id'],
        'operation': (map['action'] as String? ?? 'INSERT').toLowerCase(),
        'changed_at': map['created_at'] ?? DateTime.now().toIso8601String(),
        'user_id': map['user_id'],
        'payload': map['payload'],
        'status': map['status'] ?? 'pending',
        'attempts': map['attempts'] ?? 0,
        'error_message': map['last_error'],
      }));
    }
    return out;
  }

  /// يستخرج مزرعة سجل محلي من جدوله الأصلي.
  ///
  /// يُستخدم فقط لإصلاح صفوف الطابور القديمة التي حُفظت قبل أن يحمل
  /// الطابور `farm_id` (v24 وما قبلها). يُعيد سلسلة فارغة إن لم يُعرف
  /// الجدول أو لم يُوجد السجل.
  Future<String> _recoverFarmIdFromLocalRecord(
    Database db, {
    required String tableName,
    required String recordId,
  }) async {
    if (tableName.isEmpty || recordId.isEmpty) return '';
    if (!_farmScopedTables.contains(tableName)) return '';
    // allowlist صارم: لا تُبنى أي أسماء جداول من مُدخلات المستخدم
    try {
      final rows = await db.rawQuery(
        'SELECT farm_id FROM "$tableName" WHERE id = ? LIMIT 1',
        [recordId],
      );
      if (rows.isEmpty) return '';
      return (rows.first['farm_id'] ?? '').toString().trim();
    } catch (e) {
      debugPrint('madjana: recoverFarmId query failed: $e');
      return '';
    }
  }

  /// الجداول المحلية التي تحمل عمود `farm_id`.
  ///
  /// هذه أسماء جداول SQLite الفعلية، لا أسماء جداول Postgres البعيدة:
  /// `mortality` و `egg_dispatch` محلياً مقابل `mortality_records` و
  /// `dispatches` على السيرفر. استخدام الاسم البعيد كان يجعل الاستعلام
  /// يفشل بصمت ويُعيد '' فتُحجَز كل صف قديم بلا سبب.
  static const _farmScopedTables = <String>{
    'flocks',
    'customers',
    'egg_dispatch',
    'egg_production',
    'expenses',
    'feed_consumption',
    'feed_received',
    'inventory_items',
    'inventory_transactions',
    'medications',
    'mortality',
    'opening_balances',
    'payments',
    'revenue',
    'stock_adjustments',
    'dispatch_requests',
  };

  @override
  Future<List<SyncChangeModel>> getQueueItems({int limit = 100}) async {
    final db = await LocalDatabase.database;
    // ✅ تحسين الأداء: تحديد الأعمدة المطلوبة فقط
    final results = await db.rawQuery('''
      SELECT operation_id, farm_id, table_name, record_id, action,
             created_at, user_id, payload, status, attempts, last_error
      FROM sync_queue
      ORDER BY created_at DESC
      LIMIT ?
    ''', [limit]);

    return results
        .map((map) => SyncChangeModel.fromMap({
              'operation_id': map['operation_id'],
              'farm_id': map['farm_id'] ?? '',
              'table_name': map['table_name'],
              'record_id': map['record_id'],
              'operation': (map['action'] as String? ?? 'INSERT').toLowerCase(),
              'changed_at':
                  map['created_at'] ?? DateTime.now().toIso8601String(),
              'user_id': map['user_id'],
              'payload': map['payload'],
              'status': map['status'] ?? 'pending',
              'attempts': map['attempts'] ?? 0,
              'error_message': map['last_error'],
            }))
        .toList();
  }

  @override
  Future<void> queueChange(SyncChangeModel change) async {
    final db = await LocalDatabase.database;
    final operationId =
        (change.operationId == null || change.operationId!.isEmpty)
            ? _newOperationId()
            : change.operationId;

    // أولويةfarm_id: من حمولة السجل نفسه، ثم من النموذج، ثم المزرعة النشطة
    // محلياً. الأولوية للحمولة مهمة: سجل أُنشئ تحت مزرعة ثم تغيّرت الجلسة قبل
    // رفعه يجب أن يبقى تحت مزرعته الأصلية لا مزرعة الجلسة الحالية.
    final payloadFarmId = (change.payload?['farm_id'] ?? '').toString().trim();
    final farmId = payloadFarmId.isNotEmpty
        ? payloadFarmId
        : (change.farmId.trim().isNotEmpty
            ? change.farmId
            : await LocalDatabase.getActiveFarmId());

    // farm_id فارغ ليس تفصيلاً شكلياً: الدالة الخادمية تُرشّح السجلات
    // بالمدجنة، فعملية بلا farm_id إمّا تُرفض أو — الأسوأ — تُنسب لمدجنة
    // خاطئة. كان الفارغ يُكتب ساكناً (`?? ''`) فلا يعلم أحد حتى يضيع السجل.
    // الآن نرمي استثناءً صريحاً: الحفظ المحلي تمّ مسبقاً، والاستثناء يظهر في
    // سجل الأخطاء بدل ضياع صامت.
    if (farmId.toString().trim().isEmpty) {
      throw StateError(
        'madjana: لا يمكن جدولة ${change.tableName}/${change.recordId} '
        'للمزامنة بلا farm_id (لا في الحمولة ولا في النموذج ولا في المزرعة '
        'النشطة)',
      );
    }

    final row = <String, dynamic>{
      'id': operationId,
      'operation_id': operationId,
      'table_name': change.tableName,
      'record_id': change.recordId,
      'action': change.operation.name.toUpperCase(),
      'payload': change.payload != null ? jsonEncode(change.payload) : '',
      'user_id': change.userId ?? '',
      'attempts': 0,
      'status': change.status.name,
      'created_at': change.changedAt.toIso8601String(),
      'updated_at': DateTime.now().toIso8601String(),
      'farm_id': farmId,
    };
    await db.insert('sync_queue', row);
  }

  /// يولّد معرّف عملية فريد (UUID v4) مستقل عن السجل.
  String _newOperationId() {
    final rng = Random.secure();
    final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
    bytes[6] = (bytes[6] & 0x0F) | 0x40; // version 4
    bytes[8] = (bytes[8] & 0x3F) | 0x80; // variant
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-${hex.substring(16, 20)}-'
        '${hex.substring(20)}';
  }

  @override
  Future<void> markAsSynced(List<String> ids) async {
    if (ids.isEmpty) return;
    final db = await LocalDatabase.database;
    for (var id in ids) {
      await db.rawUpdate('''
        UPDATE sync_queue
        SET status = 'synced', updated_at = ?
        WHERE id = ?
      ''', [DateTime.now().toIso8601String(), id]);
    }
  }

  @override
  Future<void> markAsFailed(String id, String errorMessage,
      {int? attempts}) async {
    final db = await LocalDatabase.database;
    await db.rawUpdate('''
      UPDATE sync_queue
      SET status = 'failed',
          last_error = ?,
          last_error_code = NULL,
          attempts = COALESCE(?, attempts),
          updated_at = ?
      WHERE id = ?
    ''', [errorMessage, attempts, DateTime.now().toIso8601String(), id]);
  }

  /// تثبيت صراع إصدار على عمليةٍ في الطابور **وتسجيله** في جدول `conflicts`.
  ///
  /// قبل هذا التعديل كان الدالة تُحدّث `sync_queue` فقط. النتيجة: عملية تصل
  /// من دالة النشر بحالة `conflict` كانت تبقى في الطابور بلا أي صفّ في
  /// `conflicts`، وشاشة «تعارضات المزامنة» على سطح المكتب تقرأ `conflicts`
  /// وحدها — فتعرض «لا توجد تعارضات معلقة» بينما يوجد تعارض حقيقي لا يمكن
  /// للمستخدم رؤيته أو حلّه. أي أن الصراع كان يُسجَّل في مكان لا يقرأه أحد.
  ///
  /// الصفّ يُكتب بـ`ConflictAlgorithm.replace` على مفتاح `operation_id` كي
  /// تكون إعادة الصراع نفسه (بعد محاولة يدوية) تحديثاً لصفّه لا صفّاً جديداً.
  @override
  Future<void> markAsConflict(
    String id, {
    String? tableName,
    String? recordId,
    Map<String, dynamic>? clientPayload,
    Map<String, dynamic>? serverPayload,
    String? message,
  }) async {
    final db = await LocalDatabase.database;
    final now = DateTime.now().toIso8601String();
    final errorText = (message == null || message.trim().isEmpty)
        ? 'version conflict on update'
        : message.trim();

    await db.rawUpdate('''
      UPDATE sync_queue
      SET status = 'conflict',
          last_error = ?,
          last_error_code = 'CONFLICT',
          next_retry_at = NULL,
          updated_at = ?
      WHERE id = ?
    ''', [errorText, now, id]);

    // بلا اسم جدول أو معرّف سجل لا يمكن بناء صفّ صراع مفهوم؛ نسجّل السبب
    // بدل إدخال صفّ ناقص يظهر في الشاشة بلا معنًى.
    final resolvedTable = (tableName ?? '').trim();
    final resolvedRecord = (recordId ?? '').trim();
    if (resolvedTable.isEmpty || resolvedRecord.isEmpty) {
      debugPrint(
          'madjana: markAsConflict($id) بلا table_name/record_id — لم يُسجَّل صفّ صراع');
      return;
    }

    await db.insert(
      'conflicts',
      {
        'id': id,
        'table_name': resolvedTable,
        'record_id': resolvedRecord,
        'client_data': jsonEncode(clientPayload ?? const <String, dynamic>{}),
        'server_data': jsonEncode(serverPayload ?? const <String, dynamic>{}),
        'status': 'pending',
        'suggested_action': null,
        'resolution': null,
        'created_at': now,
        'resolved_at': null,
        'ignored_at': null,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// «متخطّى» في الخادم تعني: السجل غير موجود أو لا ينتمي لهذه المزرعة،
  /// أي أن العملية **لم تُطبَّق**. لا يجوز اعتبارها نجاحاً ثم حذفها من
  /// الطابور — تفقد العملية نهائياً. نُبقيها `pending` مع رمز خطأ ظاهر
  /// للمستخدم ليقرر: هل السجل حُذف على الخادم عمداً، أم أن المزرعة خاطئة؟
  Future<void> markAsSkipped(String id, String reason) async {
    final db = await LocalDatabase.database;
    await db.rawUpdate('''
      UPDATE sync_queue
      SET status = 'pending',
          last_error = ?,
          last_error_code = 'SKIPPED_NOT_FOUND',
          updated_at = ?
      WHERE id = ?
    ''', [reason, DateTime.now().toIso8601String(), id]);
  }

  @override
  Future<void> cleanupOldSyncedRecords({int daysToKeep = 30}) async {
    try {
      final db = await LocalDatabase.database;
      await db.rawUpdate('''
        DELETE FROM sync_queue
        WHERE status = 'synced'
        AND updated_at < ?
      ''', [
        DateTime.now().subtract(Duration(days: daysToKeep)).toIso8601String()
      ]);
    } catch (e) {
      // تنظيف قديم: غير حرج لدورة المزامنة، لكن لا نخفيه — نسجّله.
      debugPrint('cleanupOldSyncedRecords failed: $e');
    }
  }

  @override
  Future<int> getPendingCount() async {
    final db = await LocalDatabase.database;
    final result = await db.rawQuery(
      "SELECT COUNT(*) as count FROM sync_queue WHERE status = 'pending'",
    );
    return result.first['count'] as int? ?? 0;
  }

  @override
  Future<int> getSyncedCount() async {
    final db = await LocalDatabase.database;
    final result = await db.rawQuery(
      "SELECT COUNT(*) as count FROM sync_queue WHERE status = 'synced'",
    );
    return result.first['count'] as int? ?? 0;
  }

  @override
  Future<int> getFailedCount() async {
    final db = await LocalDatabase.database;
    final result = await db.rawQuery(
      "SELECT COUNT(*) as count FROM sync_queue WHERE status = 'failed'",
    );
    return result.first['count'] as int? ?? 0;
  }

  @override
  Future<int> getConflictCount() async {
    final db = await LocalDatabase.database;
    // العدّ من المصدرين: الطابور وجدول الصراعات. كان العدّ من `sync_queue`
    // وحده، فصفوف الصراع التي يكتبها _handleOCCConflict قد تبقى معلّقة في
    // `conflicts` بعد إعادة جدولة العملية (فيصبح الطابور `pending` بلا صراع
    // ظاهر) — أو العكس. نأخذ الأكبر لأن الرقم يُعرَض كتنبيه «تحتاج تدخلاً»،
    // وإخفاء صراع حقيقي أخطر من إظهار رقم أكبر بقليل.
    final queueResult = await db.rawQuery(
      "SELECT COUNT(*) as count FROM sync_queue WHERE status = 'conflict'",
    );
    final conflictsResult = await db.rawQuery(
      "SELECT COUNT(*) as count FROM conflicts WHERE status = 'pending'",
    );
    final queueCount = queueResult.first['count'] as int? ?? 0;
    final conflictsCount = conflictsResult.first['count'] as int? ?? 0;
    return queueCount > conflictsCount ? queueCount : conflictsCount;
  }

  /// تحديث version السجل في SQLite بعد المزامنة الناجحة
  Future<void> _updateLocalVersion(
      String recordId, String tableName, int newVersion) async {
    try {
      final db = await LocalDatabase.database;
      final allowedTables = [
        'egg_production',
        'mortality',
        'feed_consumption',
        'feed_received',
        'egg_dispatch',
        'medications',
        'customers',
        'flocks',
        'expenses',
        'payments',
        'inventory_items',
        'inventory_transactions',
        'stock_adjustments',
        'dispatch_requests',
      ];
      if (allowedTables.contains(tableName)) {
        await db.rawUpdate(
          'UPDATE $tableName SET version = ? WHERE id = ?',
          [newVersion, recordId],
        );
      }
    } catch (e) {
      // تحديث version محلي best-effort: فشله غير حرج للمزامنة نفسها،
      // لكن لا نخفيه — نسجّله للإشراف.
      debugPrint('_updateLocalVersion($tableName, $recordId) failed: $e');
    }
  }

  @override
  Future<void> clearAllPending() async {
    try {
      final db = await LocalDatabase.database;
      await db.rawUpdate(
        "DELETE FROM sync_queue WHERE status = 'pending'",
      );
    } catch (e) {
      debugPrint('clearAllPending failed: $e');
    }
  }

  @override
  Future<int> retryAllFailed() async {
    final db = await LocalDatabase.database;

    // معرّفات العمليات المعلَّقة كصراع قبل إعادة الجدولة: نحتاجها لحذف صفوف
    // `conflicts` المقابلة بعد نجاح إعادة المحاولة، وإلا بقي الصراع معروضاً
    // للأبد رغم أن العملية رُفعت فعلاً (صفّ «معلّق» لا يزيله شيء).
    final conflictedQueueIds = <String>[];
    try {
      final conflictRows = await db.query(
        'sync_queue',
        columns: ['id'],
        where: "status = 'conflict'",
      );
      for (final row in conflictRows) {
        final qid = (row['id'] ?? '').toString();
        if (qid.isNotEmpty) conflictedQueueIds.add(qid);
      }
    } catch (e) {
      debugPrint('retryAllFailed: جمع صفوف الصراع فشل: $e');
    }

    // تصحيح الـ payload للسجلات الفاشلة: استبدال worker_id الفارغ بمعرّف
    // المستخدم الحالي (كان سبب رفض feed_received من كل الأجهزة قبل إصلاح
    // النموذج). يُنفَّذ فقط للسجلات التي تحمل worker_id فارغاً أو مفقوداً.
    try {
      final currentUid = _supabase.auth.currentUser?.id ?? '';
      final failedRows = await db.query(
        'sync_queue',
        columns: ['id', 'table_name', 'payload'],
        where: "status IN ('failed', 'conflict')",
      );
      for (final row in failedRows) {
        final id = row['id'] as String;
        final tableName = row['table_name'] as String? ?? '';
        final rawPayload = row['payload'] as String? ?? '{}';
        if (!['feed_received'].contains(tableName)) continue;

        try {
          final payload = jsonDecode(rawPayload) as Map<String, dynamic>;
          final hasInvalidWorkerId = payload['worker_id'] == null ||
              (payload['worker_id'] is String &&
                  (payload['worker_id'] as String).isEmpty);
          if (hasInvalidWorkerId && currentUid.isNotEmpty) {
            payload['worker_id'] = currentUid;
            await db.update(
              'sync_queue',
              {'payload': jsonEncode(payload)},
              where: 'id = ?',
              whereArgs: [id],
            );
          }
        } catch (e) {
          debugPrint('madjana: normalize failed payload: $e');
          // payload غير صالح للتحليل: نحاول الرفع كما هو، وسيعيد رفضه الخادم.
        }
      }
    } catch (e) {
      debugPrint('retryAllFailed normalize failed: $e');
    }

    // إعادة المحاولة اليدوية تشمل الصراعات أيضاً — وهذا تعارض مقصود مع
    // `_requeueRetryableFailed` الذي يبقى على 'failed' وحدها.
    //
    // السبب: الصراع إصدارٌ قديم لا خطأ شبكة. إعادة المحاولة التلقائية عليه
    // تعني حلقة صامتة لا تنتهي (نفس الإصدار يُرفض في كل دورة مزامنة كل ٣٠
    // ثانية، بلا أي تدخل يغيّر النتيجة). أما ضغطة المستخدم اليدوية فهي قرار
    // واعٍ بعد أن رأى الصراع، فمن حقها إعادة الإرسال — ويبقى الحلّ النهائي
    // في شاشة التعارضات حيث تُعرض الحمولتان.
    final result = await db.rawUpdate(
      "UPDATE sync_queue SET status = 'pending', attempts = 0, "
      "last_error = NULL, last_error_code = NULL, next_retry_at = NULL, "
      "updated_at = ? WHERE status IN ('failed', 'conflict')",
      [DateTime.now().toIso8601String()],
    );

    // لم تبق العملية صراعاً بعد الآن، فصفّ الصراع المعلّق المقابل لها صار
    // قديماً. نحذف «المعلّق» فقط: الصفوف المحلولة أو المتجاهَلة سجلٌّ تاريخي
    // لا يُمحى.
    for (final qid in conflictedQueueIds) {
      try {
        await db.delete(
          'conflicts',
          where: "id = ? AND status = 'pending'",
          whereArgs: [qid],
        );
      } catch (e) {
        debugPrint('retryAllFailed: حذف صفّ الصراع $qid فشل: $e');
      }
    }

    return result;
  }

  /// إعادة إنزال عمليات الطابور الفاشلة تلقائياً عند فتح الاتصال، دون
  /// استهلاك ميزانية المحاولات غير الضرورية على السجلات المؤجَّلة.
  ///
  /// الفرق عن [retryAllFailed]: هنا نتجاوز السجلات التي أنهت ميزانيتها
  /// (`attempts >= maxRetryAttempts`) كي لا نغرق الخادم بسجلاتٍ لا يمكن
  /// إصلاحها آلياً (صراع دائم أو payload مرفوض)، ونعيد فقط ما يصلح
  /// للرفع مجدداً. تُستدعى قبل كل `syncNow` أو تزامن دوري، فلا تُعلَّق
  /// الشارة الحمراء لعمليةٍ فشلت مرةً واحدة ونجحت لاحقاً.
  ///
  /// **لا تشمل `status = 'conflict'` عمداً** (بخلاف [retryAllFailed]):
  /// الصراع ليس عطلاً عابراً بل إصدارٌ أقدم من نسخة السيرفر، فإعادة إرساله
  /// تلقائياً كل ٣٠ ثانية تُنتج رفضاً متكرراً بلا أي تغيير في النتيجة —
  /// حلقة صامتة تُخفي الحاجة إلى تدخل بشري. الصراع يخرج من هذه الحالة إمّا
  /// بحلٍّ من شاشة التعارضات أو بضغطة مستخدم واعية على «إعادة المحاولة».
  Future<void> _requeueRetryableFailed() async {
    try {
      final db = await LocalDatabase.database;
      await db.rawUpdate('''
        UPDATE sync_queue SET
          status = 'pending',
          last_error = NULL,
          last_error_code = NULL,
          next_retry_at = NULL,
          updated_at = ?
        WHERE status = 'failed' AND attempts < ?
      ''', [DateTime.now().toIso8601String(), _maxRetryAttempts]);
    } catch (e) {
      debugPrint('_requeueRetryableFailed failed: $e');
    }
  }

  @override
  Future<BatchSyncResult> uploadBatch(List<SyncChangeModel> records) async {
    if (records.isEmpty) {
      return BatchSyncResult(successIds: [], failedIds: []);
    }

    try {
      final deviceId = await LocalDatabase.getDeviceId();
      final payload = records.map((r) {
        final p = r.payload ?? {};
        if (r.operationId == null || r.operationId!.isEmpty) {
          throw StateError(
            'uploadBatch: operationId is null/empty for ${r.tableName}/${r.recordId}. '
            'All records must come through queueChange() which generates operationId.',
          );
        }

        // farm_id من صف الطابور: المزرعة التي سُجّل السجل تحتها وقت إنشائه
        // محلياً. كان يُحذف من الحمولة ولا يُرسل إطلاقاً، فيرجع الخادم إلى
        // current_user_farm_id() (المزرعة النشطة على السيرفر) — وهو سبب
        // تسجيل قطعان نديم بركات تحت الجرار.
        //
        // يُرسل مرتين عمداً: كحقل مستقل (v_rec->>'farm_id') وداخل data
        // (v_data->>'farm_id')، لأن الخادم يقرأ الأول قبل الثاني.
        final farmId = r.farmId.trim();
        if (farmId.isEmpty) {
          debugPrint(
            'uploadBatch: ${r.tableName}/${r.recordId} has no farm_id; '
            'server will fall back to the active farm. Re-queue if unexpected.',
          );
        }
        final data = <String, dynamic>{...p};
        if (farmId.isNotEmpty) data['farm_id'] = farmId;

        return {
          'table_name': r.tableName,
          'record_id': r.recordId,
          'operation': r.operation.name,
          'operation_id': r.operationId,
          'data': data,
          'device_id': deviceId,
          'farm_id': farmId.isEmpty ? null : farmId,
          'previous_version': p['previous_version'] ?? p['version'],
        };
      }).toList();

      final response = await _supabase.functions.invoke(
        'sync_records',
        body: {'records': payload},
      );

      if (response.status == 409) {
        // OCC VERSION_MISMATCH: انقل العمليات إلى حالة 'conflict' واحفظ
        // الحمولتين المحلية والخادم في جدول conflicts.
        await _handleOCCConflict(response, records);
        return BatchSyncResult(
          successIds: [],
          failedIds: [],
          conflictIds: records
              .map((r) => r.recordId)
              .toList(growable: false),
          errorMessage: 'OCC_VERSION_MISMATCH',
        );
      }

      if (response.data != null && response.data is Map) {
        final resp = response.data as Map;
        final details = resp['details'] as List<dynamic>? ?? [];
        final serverSuccess = resp['success'] == true;

        final successOps = <String>[];
        final failedOps = <String>[];
        final conflictOps = <String>[];
        final skippedOps = <String>[];
        final successRecordIds = <String>[];
        final failedRecordIds = <String>[];
        final conflictRecordIds = <String>[];
        final failedMessageById = <String, String>{};
        final skippedMessageById = <String, String>{};
        // صراع الإصدار يحتاج رسالة الخادم وحمولته ليُعرَض للمستخدم بمعنًى.
        // تفاصيل الخادم الفعلية (RPC) تحمل {record_id, table_name,
        // operation_id, status, message} فقط — لا حمولة صفّ ولا إصدارات —
        // لذا نبني من الحقول المتاحة خريطة تشخيصية، ونُبقي حمولة العملية
        // المحلية كما هي من الطابور.
        final conflictMessageById = <String, String>{};
        final conflictServerById = <String, Map<String, dynamic>>{};
        // فهرس العملية → العملية نفسها، كي يصل markAsConflict إلى اسم الجدول
        // ومعرّف السجل وحمولته حين يُسجّل صفّ الصراع في جدول `conflicts`.
        final opsById = <String, SyncChangeModel>{};
        for (final r in records) {
          final opId = r.operationId;
          if (opId != null && opId.isNotEmpty) opsById[opId] = r;
        }

        // عندما يعيد خادم النشر "نجاح كلي" دون تفاصيل لكل سجل، نعتبر كل
        // العملية نجحت (الخادم التزم بها ورفعها لقاعدة البيانات).
        // كانت الحالة السابقة تعلّم كل سجل "failed" فوراً عندما يكون
        // response.details فارغاً، فيظهر شعار "فاشلة" رغم نجاح الرفع.
        if (serverSuccess && details.isEmpty) {
          final allKeys = records.map((r) => r.operationId!).toList();
          await markAsSynced(allKeys);
          return BatchSyncResult(
            successIds: records.map((r) => r.recordId).toList(),
            failedIds: [],
          );
        }

        // بناء خريطة (record_id → تفاصيل) للمطابقة.
        // Edge Function قد ترفض سجلات غير صالحة (validateRecord) وتُطبّع
        // البيانات قبل إرسالها للـ SQL، لذلك details أقصر من records — لا
        // يمكن المطابقة بالفهرس.
        // records — لا يمكن المطابقة بالفهرس.
        // قائمة details محفوظة الترتيب لكل record_id: نفس السجل قد يحمل
        // عمليات متعددة في نفس الدفعة (insert ثم update)، فمطابقة record_id
        // وحده مبهمة. الترتيب مُعتمد لأن الخادم يعيد details بنفس ترتيب
        // العمليات التي تولاّها (jsonb_array_elements + إلحاق متسلسل).
        final detailByRecordId = <String, List<Map<String, dynamic>>>{};
        for (final d in details) {
          if (d is Map) {
            final rid = d['record_id'] as String?;
            if (rid != null) {
              detailByRecordId
                  .putIfAbsent(rid, () => <Map<String, dynamic>>[])
                  .add(d as Map<String, dynamic>);
            }
          }
        }

        // سجلات مرفوضةEdge Function (ليست في details أصلاً)
        final rejectedIds = <String>[];

        for (final r in records) {
          Map<String, dynamic>? detail;
          final queue = detailByRecordId[r.recordId];
          if (queue != null) {
            final opId = r.operationId;
            if (opId != null && opId.isNotEmpty) {
              final byOp =
                  queue.where((d) => d['operation_id'] == opId).toList();
              if (byOp.isNotEmpty) {
                detail = byOp.first;
                queue.remove(detail);
              }
            }
            if (detail == null && queue.isNotEmpty) {
              detail = queue.removeAt(0);
            }
          }
          if (detail == null) {
            // السجل مرفوض من Edge Function (validateRecord فشل)
            rejectedIds.add(r.recordId);
            failedOps.add(r.operationId!);
            failedRecordIds.add(r.recordId);
            failedMessageById[r.operationId!] =
                'السجل مرفوض من الخادم (validateRecord فشل)';
            continue;
          }

          final status = detail['status'] as String?;
          final tableName = detail['table_name'] as String?;
          final queueKey = r.operationId!;

          switch (status) {
            case 'ok':
              successOps.add(queueKey);
              successRecordIds.add(r.recordId);
              final newVersion = detail['new_version'] as int?;
              if (newVersion != null && tableName != null) {
                await _updateLocalVersion(r.recordId, tableName, newVersion);
              }
              break;
            case 'conflict':
              conflictOps.add(queueKey);
              conflictRecordIds.add(r.recordId);
              conflictMessageById[queueKey] =
                  (detail['message'] as String?) ??
                      'version conflict on update';
              // الحقول التي قد يضيفها الخادم مستقبلاً تُحفظ إن وُجدت، ولا
              // يُخترع ما لا يوجد: خريطة فارغة أفضل من بيانات كاذبة.
              conflictServerById[queueKey] = <String, dynamic>{
                if (detail['server_version'] != null)
                  'server_version': detail['server_version'],
                if (detail['client_version'] != null)
                  'client_version': detail['client_version'],
                if (detail['new_version'] != null)
                  'new_version': detail['new_version'],
                if (detail['record_id'] != null)
                  'record_id': detail['record_id'],
                if (detail['table_name'] != null)
                  'table_name': detail['table_name'],
                'message': conflictMessageById[queueKey],
              };
              break;
            case 'skipped':
              // الخادم لم يطبّق العملية: السجل غير موجود، أو لا ينتمي لهذه
              // المزرعة، أو (للإيرادات) مسجّل مسبقاً. ليست نجاحاً — بقاؤها
              // في الطابور تحمي من حذف تعديل محلي لم يُرفع. نُبقيها pending
              // مع رسالة صريحة بدل ابتلاعها.
              skippedOps.add(queueKey);
              skippedMessageById[queueKey] = (detail['message'] as String?) ??
                  'الخادم لم يطبّع العملية (السجل غير موجود على الخادم '
                      'أو لا ينتمي لهذه المزرعة) — لم تُحذف بياناتك محلياً، '
                      'راجع السجل قبل إعادة المحاولة';
              break;
            case 'error':
              failedOps.add(queueKey);
              failedRecordIds.add(r.recordId);
              failedMessageById[queueKey] =
                  (detail['message'] as String?) ?? 'Sync error';
              break;
          }
        }

        if (successOps.isNotEmpty) await markAsSynced(successOps);
        for (var id in failedOps) {
          await markAsFailed(id, failedMessageById[id] ?? 'Sync error');
        }
        for (var id in conflictOps) {
          await markAsConflict(
            id,
            tableName: opsById[id]?.tableName,
            recordId: opsById[id]?.recordId,
            clientPayload: opsById[id]?.payload,
            serverPayload: conflictServerById[id],
            message: conflictMessageById[id],
          );
        }
        for (var id in skippedOps) {
          await markAsSkipped(
              id, skippedMessageById[id] ?? 'الخادم لم يطبّع العملية');
        }

        return BatchSyncResult(
          successIds: successRecordIds,
          failedIds: failedRecordIds,
          conflictIds: conflictRecordIds,
        );
      } else {
        throw Exception('Invalid response from sync function');
      }
    } catch (e) {
      debugPrint('madjana: uploadBatch failed: $e');
      // خطأ شبكة/خادم عام: لا نُحوِّل العمليات إلى failed فوراً.
      // نعيدها إلى pending مع زيادة attempts + جدولة retry لاحق.
      final msg = e.toString();
      final now = DateTime.now();
      for (var record in records) {
        final queueKey = (record.operationId?.trim().isNotEmpty ?? false)
            ? record.operationId!
            : record.recordId;
        final attempts = record.attempts + 1;
        final shouldKeepPending = attempts < _maxRetryAttempts;
        if (shouldKeepPending) {
          await _markPendingWithRetry(queueKey, attempts, msg, now);
        } else {
          await markAsFailed(queueKey, msg, attempts: attempts);
        }
      }
      return BatchSyncResult(
        successIds: [],
        failedIds: records.map((r) => r.recordId).toList(),
        errorMessage: e.toString(),
      );
    }
  }

  static const int _maxRetryAttempts = 5;

  /// يعيد العملية إلى pending مع زيادة عدد المحاولات وتحديد وقت إعادة المحاولة
  Future<void> _markPendingWithRetry(
      String id, int attempts, String error, DateTime now) async {
    final db = await LocalDatabase.database;
    final nextRetry = _backoffDelay(attempts);
    final nextRetryAt = now.add(nextRetry).toIso8601String();
    await db.rawUpdate('''
      UPDATE sync_queue
      SET status = 'pending',
          attempts = ?,
          last_error = ?,
          last_error_code = 'RETRYABLE',
          next_retry_at = ?,
          updated_at = ?
      WHERE id = ?
    ''', [attempts, error, nextRetryAt, now.toIso8601String(), id]);
  }

  /// فاصل زمني متزايد (exp backoff) للمحاولة المطلوبة:
  /// 1→5s, 2→15s, 3→1m, 4→5m, 5→30m
  static Duration _backoffDelay(int attempt) {
    const table = [0, 5, 15, 60, 300, 1800];
    final index = attempt < table.length ? attempt : table.length - 1;
    return Duration(seconds: table[index]);
  }

  @override
  Future<PullResult> pullAndMerge(String farmId) async {
    try {
      final db = await LocalDatabase.database;

      // 0) مصالحة الحذف المركزي: أية سجلات محلية متزامنة لم تعد حيّة على
      // الخادم (حذف مباشر من SQL/عرض الجداول لا يولّد tombstone في
      // sync_changes) تُحذف محلياً كي لا تعود البيانات المحذوفة للظهور.
      await _reconcileServerDeleted(db, farmId);

      // 1) قراءة آخر إصدار مُستلم لهذه المزرعة (watermark لكل مدجنة
      // — لا يمكن مشاركة صف واحد بين المداجن وإلا تُحجب نسخ المدجنات
      // الأقل تقدماً مثل ما حدث مع حكمون/الجرار).
      final stateRows = await db.query('sync_state',
          where: 'id = ?', whereArgs: [farmId], limit: 1);
      final lastVersion = stateRows.isNotEmpty
          ? (stateRows.first['last_pulled_version'] as int?) ?? 0
          : 0;

      // 2) استدعاء RPC للحصول على التغييرات الجديدة
      final response = await _supabase.rpc(
        'pull_remote_changes',
        params: {
          'p_farm_id': farmId,
          'p_from_version': lastVersion,
        },
      );

      if (response == null || response is! Map) {
        return const PullResult();
      }

      final latestVersion = (response['latest_version'] as num?)?.toInt() ?? 0;
      final resyncRequired = response['resync_required'] as bool? ?? false;
      final changes = (response['changes'] as List?) ?? [];

      // الجهاز متأخر أكثر من فترة الاحتفاظ — لا يمكن تطبيق delta ناقص،
      // يلزم إعادة مزامنة كاملة (يُعالجها المتصل بنفسه).
      if (resyncRequired) {
        return PullResult(latestVersion: latestVersion, resyncRequired: true);
      }

      if (changes.isEmpty) {
        return PullResult(latestVersion: latestVersion);
      }

      // 3) دمج كل تغيير في SQLite
      int applied = 0;
      int conflicts = 0;
      // Commit-point: لا نتجاوز watermark عن آخر نسخة نجحت
      // دون فشل قبلها. هذا يضمن إعادة سحب النسخة الفاشلة في
      // السحب التالي.
      int commitPointVersion = lastVersion;
      int? minFailedVersion;

      // الجداول الموجودة فعلياً محلياً: أي تغيير لجدول غير محلي
      // (مثل app_notifications) نتخطاه ولا نعتبره فشلاً، وإلا
      // سيعلّق commit-point ويتوقف وصول كل الإصدارات الأحدث.
      final localTablesResult = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table'",
      );
      final localTables =
          localTablesResult.map((r) => r['name'] as String).toSet();

      await db.transaction((txn) async {
        for (final change in changes) {
          final c = change as Map<String, dynamic>;
          final tableName = c['table_name'] as String;
          final recordId = c['record_id'] as String;
          final operation = c['operation'] as String;
          final payload = c['payload'] as Map<String, dynamic>? ?? {};
          final serverVersion = (c['server_version'] as num?)?.toInt() ?? 0;

          // جدول غير موجود محلياً على هذا الجهاز: لا يمكن تطبيقه —
          // نتخطاه ونُقدّم commit-point فوقه كي لا يُعاد إلى الأبد
          // ولا يُعطّل وصول السجلات الأحدث.
          if (!localTables.contains(tableName)) {
            if (serverVersion > commitPointVersion) {
              commitPointVersion = serverVersion;
            }
            debugPrint('pullAndMerge: skipping non-local table $tableName');
            continue;
          }

          try {
            // فحص الوجود المحلي
            final existing = await txn.query(
              tableName,
              where: 'id = ?',
              whereArgs: [recordId],
              limit: 1,
            );
            final exists = existing.isNotEmpty;

            if (operation == 'DELETE') {
              if (exists) {
                await txn
                    .delete(tableName, where: 'id = ?', whereArgs: [recordId]);
                applied++;
              }
            } else if (operation == 'INSERT') {
              if (!exists) {
                await _insertRecord(txn, tableName, recordId, payload);
                applied++;
              } else {
                await _updateRecord(txn, tableName, recordId, payload);
                applied++;
              }
            } else if (operation == 'UPDATE') {
              if (exists) {
                await _updateRecord(txn, tableName, recordId, payload);
                applied++;
              } else {
                await _insertRecord(txn, tableName, recordId, payload);
                applied++;
              }
            }
            // نجاح — تحديث commit-point إذا كانت هذه أعلى نسخة متعاقبة نجحت
            if (serverVersion > commitPointVersion) {
              commitPointVersion = serverVersion;
            }
          } catch (e) {
            debugPrint('pullAndMerge row failed for $tableName/$recordId: $e');
            conflicts++;
            if (minFailedVersion == null || serverVersion < minFailedVersion!) {
              minFailedVersion = serverVersion;
            }
            // صف واحد معطوب لا يُجمّد السحب كله: نُكمِل بقية الصفوف،
            // وعند نجاح صف لاحق يتقدم commit-point تلقائياً متجاوزاً
            // الصف المعطوب كي تتدفق كل الإصدارات الأحدث.
          }
        }
      });

      // 4) تحديث آخر إصدار مُستلم لهذه المزرعة — فقط إلى commit-point
      // (لا نتجاوزه عن فشل، وإلا لن يُسحب السجل الفاشل مرة أخرى).
      // لا يتقدّم commit-point إلى ما بعد أول نسخة فاشلة، وإلا لن يُعاد
      // سحب الصف الفاشل في المزامنة التالية (يُقفل forever حسب ترتيب ASC).
      if (minFailedVersion != null &&
          minFailedVersion! - 1 < commitPointVersion) {
        commitPointVersion = minFailedVersion! - 1;
      }
      final effectiveVersion = commitPointVersion;
      if (effectiveVersion > lastVersion) {
        await db.rawInsert(
          '''INSERT OR REPLACE INTO sync_state (id, last_pulled_version, updated_at)
             VALUES (?, ?, ?)''',
          [farmId, effectiveVersion, DateTime.now().toIso8601String()],
        );
      }

      return PullResult(
        downloadedCount: changes.length,
        appliedCount: applied,
        conflictCount: conflicts,
        latestVersion: latestVersion,
      );
    } catch (e) {
      debugPrint('madjana: pullAndMerge failed: $e');
      return PullResult(errorMessage: e.toString());
    }
  }

  /// مصالحة الحذف المركزي — تُحذف محلياً أي سجلات بحالة synced لم تعد
  /// حيّة على الخادم (deleted_at IS NULL)، استناداً إلى RPC sync_live_ids.
  ///
  /// مغطاة بمهلة: مرة كل 30 دقيقة كحد أقصى حتى على الأجهزة المفتوحة دوماً.
  /// أية أخطاء (RPC غير متاح في قاعدة قديمة/انقطاع شبكة) تُتخطّى بصمت
  /// لأن الاتصال نفسه يُعالج في syncNow.
  Future<void> _reconcileServerDeleted(Database db, String farmId) async {
    try {
      final stateRows = await db.query(
        'sync_reconcile_state',
        where: 'farm_id = ?',
        whereArgs: [farmId],
        limit: 1,
      );
      final lastReconcile = stateRows.isNotEmpty
          ? DateTime.tryParse(stateRows.first['updated_at']?.toString() ?? '')
          : null;
      if (lastReconcile != null &&
          lastReconcile.isAfter(
            DateTime.now().subtract(const Duration(minutes: 30)),
          )) {
        return;
      }

      final response = await _supabase.rpc(
        'sync_live_ids',
        params: {'p_farm_id': farmId},
      );
      if (response is! Map) {
        return;
      }

      final live = response as Map<String, dynamic>;
      for (final entry in live.entries) {
        final tableName = entry.key;

        // مفاتيح نظامية لا تمثّل جداول: تحذيرات أخطاء + علم إعادة مزامنة.
        if (tableName == 'resync_required' ||
            tableName == '_warning' ||
            tableName.startsWith('_')) {
          continue;
        }

        // قيمة غير قائمة (رقم/نص) تعني استجابة غير متوقعة ⇒ نتخطاها
        // بأمان بدل رمي استع-cast يبتلع الصيانة كاملة.
        final rawValue = entry.value;
        if (rawValue is! List) {
          debugPrint('reconcile: unexpected sync_live_ids shape for '
              '$tableName (${rawValue.runtimeType}) — skipped');
          continue;
        }
        final ids = rawValue.map((e) => e.toString()).toSet();

        // الجداول المحلية بلا عمود sync_status (مثل opening_balances)
        // لا تأتي من مسار المزامنة — لا نلمسها.
        final cols = await db.rawQuery('PRAGMA table_info($tableName)');
        final hasSyncStatus = cols.any((c) {
          final name = c['name'];
          return name != null && name.toString() == 'sync_status';
        });
        if (!hasSyncStatus) continue;

        final localRows = await db.query(
          tableName,
          columns: ['id', 'sync_status', 'version'],
          where: 'farm_id = ? AND deleted_at IS NULL',
          whereArgs: [farmId],
        );

        // هل هذه المزرعة لديها عمليات لم تكتمل بعد لهذا الجدول؟
        // صفٌّ في الطابور لم يُرفع بعد (pending/failed/conflict) يعني أن
        // غيابه عن قائمة الحيّة **لا يعني** أنه محذوف على الخادم: غالباً
        // لم يُرفع أصلاً. حذفه الآن = فقدان تعديل محلي نهائي.
        final outstandingOps = await db.query(
          'sync_queue',
          columns: ['record_id'],
          where:
              "table_name = ? AND status IN ('pending', 'failed', 'conflict')"
              ' AND farm_id = ?',
          whereArgs: [tableName, farmId],
        );
        final outstandingRecordIds =
            outstandingOps.map((r) => r['record_id']?.toString() ?? '').toSet();

        final stale = localRows
            .map((r) => (
                  id: r['id']?.toString() ?? '',
                  syncStatus: r['sync_status']?.toString(),
                  version: (r['version'] as int?) ?? 1,
                ))
            .where((e) {
          if (e.id.isEmpty || ids.contains(e.id)) return false;
          // أي عملية معلّقة على هذا السجل ⇒ لا نلمسه أبداً.
          if (outstandingRecordIds.contains(e.id)) return false;
          // محذوف ناعماً على الخادم ⇒ نطهّر السجل المحلي.
          return e.syncStatus == SyncStatus.synced.name;
        }).toList();
        if (stale.isEmpty) continue;

        for (final row in stale) {
          await db.delete(
            tableName,
            where: 'id = ?',
            whereArgs: [row.id],
          );
          // purge يجب أن يُبثّ لبقية الأجهزة كـ tombstone، وإلا سحبته
          // الأجهزة الأخرى من جديد في الدورة القادمة. version الحالية
          // مطلوبة لـ OCC حتى يقبل الخادم الحذف.
          await LocalDatabase.enqueueChange(
            tableName: tableName,
            recordId: row.id,
            action: 'DELETE',
            previousVersion: row.version,
            payload: const {},
          );
        }
        debugPrint(
          'reconcile: purged ${stale.length} stale rows from $tableName',
        );
      }

      // ختم وقت المصالحة.
      //
      // ملاحظة مهمة: كان يُكتب في `sync_state` — وهو جدول **watermark السحب**
      // لا جدول حالة المصالحة. إنشاء صف لمزرعة لم تسحب بعد كان يكسر
      // `expect(sync_state, isEmpty)`، والأسوأ: INSERT OR REPLACE كان
      // يصفّر last_pulled_version في الدورة التالية فيجبر الجهاز على
      // إعادة سحب كامل التاريخ. نستعمل جدولاً منفصلاً للمصالحة فقط.
      final now = DateTime.now().toIso8601String();
      final updated = await db.rawUpdate(
        'UPDATE sync_reconcile_state SET updated_at = ? WHERE farm_id = ?',
        [now, farmId],
      );
      if (updated == 0) {
        await db.rawInsert(
          'INSERT OR IGNORE INTO sync_reconcile_state (farm_id, updated_at)'
          ' VALUES (?, ?)',
          [farmId, now],
        );
      }
    } catch (e) {
      debugPrint('reconcile server deletes skipped: $e');
    }
  }

  /// إدراج سجل من البيانات البعيدة في SQLite
  Future<void> _insertRecord(
    DatabaseExecutor txn,
    String tableName,
    String recordId,
    Map<String, dynamic> payload,
  ) async {
    // اكتشاف الأعمدة المدعومة في الجدول المحلي
    final columns = await txn.rawQuery('PRAGMA table_info($tableName)');
    final localCols = columns.map((c) => c['name'] as String).toSet();

    // إضافة id إذا لم يكن موجوداً في payload
    final data = Map<String, dynamic>.from(payload)..['id'] = recordId;

    // أعمدة NOT NULL بدون default (created_at/updated_at) لا تأتي من الخادم
    // في بعض التدفقات — تسد الفجوة كي لا يُسقط السجل صامتاً.
    await _fillRequiredHousekeeping(txn, tableName, data);

    // فلترة الأعمدة غير المدعومة
    final filtered = <String, dynamic>{};
    for (final entry in data.entries) {
      if (localCols.contains(entry.key)) {
        filtered[entry.key] = _normalizeDbValue(entry.value);
      }
    }

    if (filtered.isEmpty) return;

    final cols = filtered.keys.join(', ');
    final placeholders = List.filled(filtered.length, '?').join(', ');
    final values = filtered.values.toList();

    // INSERT عادي (لا OR IGNORE): أي انتهاك قيد يظهر كـ conflict صريح
    // ويعاد سحبه لاحقاً بدلاً من إسقاط السجل بصمت.
    await txn.rawInsert(
      'INSERT INTO $tableName ($cols) VALUES ($placeholders)',
      values,
    );
  }

  /// يحوّل قيم payload (من JSON منقوص من الخادم) إلى صيغ SQLite الصالحة:
  /// المصفوفات/الكائنات (مثل sections) تُسلسل نصياً، الأنصاف تُصبح 1/0،
  /// والتواريخ تُحوَّل إلى ISO — وإلا يرفض SQLite الربط ويفشل السجل كاملاً
  /// فيعلّق commit-point ويوقف وصول كل الإصدارات الأحدث.
  dynamic _normalizeDbValue(dynamic value) {
    if (value == null) return null;
    if (value is bool) return value ? 1 : 0;
    if (value is DateTime) return value.toIso8601String();
    if (value is List || value is Map) return jsonEncode(value);
    return value;
  }

  /// يملأ أعمدة housekeeping الإلزامية (NOT NULL بلا default) المفقودة
  /// أو الفارغة في سجلات السحب قبل الإدراج، كي لا يرفض SQLite السجل كاملاً.
  /// (مثال: egg_dispatch.customer_id / worker_id NOT NULL قد تصل null من
  /// الخادم في تخريج المدير بلا عميل/عامل — نمنحها قيمة آمنة حسب النوع.)
  Future<void> _fillRequiredHousekeeping(
    DatabaseExecutor txn,
    String tableName,
    Map<String, dynamic> data,
  ) async {
    final cols = await txn.rawQuery('PRAGMA table_info($tableName)');
    for (final c in cols) {
      final name = c['name'] as String;
      if (c['notnull'] != 1) continue;

      final hasValue = data.containsKey(name) && data[name] != null;
      if (hasValue) continue;

      final hasDefault = c['dflt_value'] != null;
      if (!data.containsKey(name) && hasDefault) continue;

      data[name] = _defaultForColumn(c['type'] as String?, name);
    }
  }

  /// قيمة افتراضية آمنة حسب نوع العمود (نص / عدد / تاريخ)
  dynamic _defaultForColumn(String? type, String name) {
    if (name == 'created_at' || name == 'updated_at') {
      return DateTime.now().toIso8601String();
    }
    final t = (type ?? '').toUpperCase();
    if (t.contains('INT') ||
        t.contains('BOOL') ||
        t.contains('REAL') ||
        t.contains('DOUBLE') ||
        t.contains('FLOAT') ||
        t.contains('NUM') ||
        t.contains('DEC')) {
      return 0;
    }
    return '';
  }

  /// تحديث سجل من البيانات البعيدة في SQLite
  Future<void> _updateRecord(
    DatabaseExecutor txn,
    String tableName,
    String recordId,
    Map<String, dynamic> payload,
  ) async {
    final columns = await txn.rawQuery('PRAGMA table_info($tableName)');
    final localCols = columns.map((c) => c['name'] as String).toSet();

    final data = Map<String, dynamic>.from(payload)..['id'] = recordId;

    final setParts = <String>[];
    final values = <dynamic>[];

    for (final entry in data.entries) {
      if (localCols.contains(entry.key) && entry.key != 'id') {
        setParts.add('${entry.key} = ?');
        values.add(_normalizeDbValue(entry.value));
      }
    }

    if (setParts.isEmpty) return;

    values.add(recordId);
    await txn.rawUpdate(
      'UPDATE $tableName SET ${setParts.join(', ')} WHERE id = ?',
      values,
    );
  }

  @override
  Future<FullSyncResult> syncNow(String farmId) async {
    if (_syncInProgress) {
      return FullSyncResult(
        uploadedCount: 0,
        downloadedCount: 0,
        failedCount: 0,
        completedAt: DateTime.now(),
        errorMessage: 'Sync already in progress',
      );
    }
    _syncInProgress = true;
    try {
      // لا نترك السجلات الفاشلة إلى الأبد: كل مزامنة تعيد تلقائياً
      // السجلات التي ما تزال ضمن ميزانية المحاولات (attempts < الحد)
      // إلى الصف ليُرفعها الخادم من جديد. أربط هذا في بداية المزامنة
      // عمداً بعد استقرار الاتصال كي تُصفَّى شارة «العمليات الفاشلة»
      // بعد أول نجاح ولا يبقى شعار أحمر مضلِّل. أما السجلات التي أنهت
      // ميزانيتها فتفشل نهائياً وتحتاج تدخلاً بشرياً (تحرير/حذف يدوي)
      // ولا تُعاد تلقائياً — حتى لا نغرق في حلقة لا نهائية للبيانات
      // المرفوضة أصلاً من الخادم.
      await _requeueRetryableFailed();
      final pending = await getPendingChanges(limit: 100, farmId: farmId);
      final uploadResult = await uploadBatch(pending);
      final pullResult = await pullAndMerge(farmId);
      await cleanupOldSyncedRecords(daysToKeep: 30);

      // P1-008: إذا طلب الخادم إعادة مزامنة كاملة، نُعيد تعيين
      // آخر إصدار مُستلم ونسحب من الصفر لمنع الانجراف الدائم.
      if (pullResult.resyncRequired) {
        try {
          final db = await LocalDatabase.database;
          await db.rawUpdate(
            '''INSERT OR REPLACE INTO sync_state (id, last_pulled_version, updated_at)
               VALUES (?, 0, ?)''',
            [farmId, DateTime.now().toIso8601String()],
          );
          // سحب ثانٍ فوري من الإصدار 0
          final retryPull = await pullAndMerge(farmId);
          await _recordHistory(FullSyncResult(
            uploadedCount: 0,
            downloadedCount: retryPull.appliedCount,
            failedCount: retryPull.conflictCount,
            completedAt: DateTime.now(),
          ));
        } catch (resyncErr) {
          debugPrint('resync recovery failed: $resyncErr');
        }
      }

      final result = FullSyncResult(
        uploadedCount: uploadResult.successCount,
        downloadedCount: pullResult.appliedCount,
        failedCount: uploadResult.failedCount + pullResult.conflictCount,
        completedAt: DateTime.now(),
        resyncRequired: pullResult.resyncRequired,
        errorMessage: uploadResult.errorMessage ?? pullResult.errorMessage,
      );

      await _recordHistory(result);
      return result;
    } catch (e) {
      debugPrint('madjana: syncNow failed: $e');
      final result = FullSyncResult(
        uploadedCount: 0,
        downloadedCount: 0,
        failedCount: 1,
        completedAt: DateTime.now(),
        errorMessage: e.toString(),
      );
      await _recordHistory(result);
      return result;
    } finally {
      _syncInProgress = false;
    }
  }

  @override
  Future<List<SyncHistoryEntry>> getSyncHistory({int limit = 20}) async {
    try {
      final db = await LocalDatabase.database;
      final rows = await db.query(
        'sync_history',
        orderBy: 'created_at DESC',
        limit: limit,
      );
      return rows.map(SyncHistoryEntry.fromMap).toList();
    } catch (e) {
      // تاريخ غير حرج للعرض فقط: نسجّله ولا نخفيه، ونعيد قائمة فارغة.
      debugPrint('getSyncHistory failed: $e');
      return [];
    }
  }

  Future<void> _recordHistory(FullSyncResult result) async {
    try {
      final db = await LocalDatabase.database;
      await db.insert('sync_history', {
        'id': DateTime.now().microsecondsSinceEpoch.toString(),
        'created_at': result.completedAt.toIso8601String(),
        'uploaded': result.uploadedCount,
        'downloaded': result.downloadedCount,
        'failed': result.failedCount,
        'errored_tables': '',
        'error_message': result.errorMessage,
      });
    } catch (e) {
      debugPrint('_recordHistory failed: $e');
    }
  }

  /// معالجة حدث OCC VERSION_MISMATCH (HTTP 409) من خادم النشر.
  ///
  /// لكل عملية في الحزمة:
  /// 1) نقل صفّ الطابور من 'pending' إلى 'conflict' (مع إبقاء حمولته المحلية).
  /// 2) تسجيل صراع في جدول `conflicts` يحفظ الحمولتين المحلية والخادم.
  ///
  /// ملاحظات تنفيذية:
  /// - نستخدم `conflicts` (الجدول الفعلي في المخطط) وليس `local_conflicts`.
  /// - كل الصفوف تُعالج داخل معاملة واحدة عبر `db.transaction` بدل
  ///   `startTransaction` اليدوي.
  /// - التحديث بـ`WHERE id = ?` لأن الطابور يستخدم `id` كمفتاح أساسي
  ///   (انظر DDL في LocalDatabase).
  Future<void> _handleOCCConflict(
    FunctionResponse response,
    List<SyncChangeModel> records,
  ) async {
    final db = await LocalDatabase.database;
    final serverPayload = _extractConflictServerPayload(response.data);
    final now = DateTime.now().toIso8601String();

    await db.transaction((txn) async {
      for (final record in records) {
        final operationId = record.operationId;
        if (operationId == null || operationId.isEmpty) continue;

        // 1) نُبقي الصف في الطابور لكن بحالة 'conflict' كي لا يُعاد رفعه
        //    تلقائياً قبل حل الصراع يدوياً.
        await txn.rawUpdate(
          '''
          UPDATE sync_queue
             SET status = 'conflict',
                 last_error = 'OCC_VERSION_MISMATCH',
                 last_error_code = '409',
                 next_retry_at = NULL,
                 updated_at = ?
           WHERE id = ? AND status = 'pending'
          ''',
          [now, operationId],
        );

        // 2) نسجّل الصراع مع الحمولة المحلية وحمولة الخادم، لتتمكن شاشة
        //    الصراعات من عرض الفرق والبتّ فيه.
        final localPayload = record.payload ?? const <String, dynamic>{};
        await txn.insert(
          'conflicts',
          {
            'id': operationId,
            'table_name': record.tableName,
            'record_id': record.recordId,
            'client_data': jsonEncode(localPayload),
            'server_data': jsonEncode(serverPayload),
            'status': 'pending',
            'suggested_action': null,
            'resolution': null,
            'created_at': now,
            'resolved_at': null,
            'ignored_at': null,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    });
  }

  /// يستخرج حمولة الخادم من استجابة دالة النشر بأمان.
  ///
  /// قد تكون الاستجابة خريطة جاهزة، أو خريطة تحمل تفاصيل أول صراع، أو نصاً
  /// JSON. أي شكل غير متوقع يُرجع خريطة فارغة بدل رمي استثناء، لأن تعذّر
  /// قراءة الحمولة لا يجوز أن يمنع تسجيل الصراع نفسه.
  Map<String, dynamic> _extractConflictServerPayload(dynamic data) {
    try {
      dynamic decoded = data;
      if (decoded is String) {
        decoded = jsonDecode(decoded);
      }
      if (decoded is Map) {
        final map = Map<String, dynamic>.from(decoded);
        final details = map['details'];
        if (details is List && details.isNotEmpty && details.first is Map) {
          final first = Map<String, dynamic>.from(details.first as Map);
          final row = first['record'] ?? first['server_record'] ?? first['data'];
          if (row is Map) return Map<String, dynamic>.from(row);
        }
        final record = map['record'] ?? map['server_record'];
        if (record is Map) return Map<String, dynamic>.from(record);
        return map;
      }
    } catch (e) {
      debugPrint('_extractConflictServerPayload failed: $e');
    }
    return const <String, dynamic>{};
  }
}
