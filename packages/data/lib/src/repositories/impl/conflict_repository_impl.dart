import 'package:core/core.dart';
import 'package:data/data.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';
import 'dart:convert';

/// أي طرف فاز في التعارض — بعد تطبيع المصطلحات القادمة من الشاشات.
enum _ConflictWinner { client, server }

/// تنفيذ مستودع التعارضات (SQLite محلي عبر LocalDatabase)
class ConflictRepositoryImpl implements ConflictRepository {
  const ConflictRepositoryImpl();

  @override
  Future<List<ConflictModel>> getAllConflicts({String? tableName, String? status}) async {
    final db = await LocalDatabase.database;

    var query = 'SELECT * FROM conflicts WHERE 1=1';
    final args = <dynamic>[];

    if (tableName != null) {
      query += ' AND table_name = ?';
      args.add(tableName);
    }

    if (status != null) {
      query += ' AND status = ?';
      args.add(status);
    }

    query += ' ORDER BY created_at DESC';

    final records = await db.rawQuery(query, args);
    return records.map(_fromRow).toList();
  }

  /// حل تعارض إصدار يدوياً — نقطة الحلّ الوحيدة في طبقة البيانات.
  ///
  /// ═══ العطب الذي كان هنا ═══
  /// كانت الدالة تنفّذ `UPDATE conflicts SET status='resolved'` فقط. أي أن
  /// الصراع كان يُغلق على الورق بينما يبقى صفّ `sync_queue` بحالة
  /// `status='conflict'` إلى الأبد: بيانات المستخدم لا تُرفع أبداً، وعدّاد
  /// التعارضات (`getConflictCount` يقرأ من `sync_queue` أيضاً) لا ينقص،
  /// فيظل التنبيه «لديك سجل بتعارض» ظاهراً بعد أن «حلّه» المستخدم. المستخدم
  /// يرى نجاحاً، والبيانات لا تتحرك — أسوأ أشكال الفشل.
  ///
  /// ═══ ما تفعله الآن ═══
  /// 1. تُطبّع مصطلحات الحلّ وتتحقق منها **قبل أي كتابة** (فلا يُغلق صراع
  ///    بحلٍّ مجهول ثم يُترك الطابور بلا معالجة).
  /// 2. تُنفّذ كل شيء داخل معاملة واحدة: إما يُحلّ الصراع كاملاً (طابور +
  ///    جدول الصراعات) أو لا شيء.
  /// 3. فوز الجهاز ⇒ إعادة الصفّ إلى `pending` بحمولته الأصلية (التي تحمل
  ///    `previous_version` اللازم لفحص OCC على الخادم) فيُرفع في الدورة القادمة.
  /// 4. فوز الخادم ⇒ تُطبَّق بيانات الخادم على السجل المحلي وتُصفّى العملية
  ///    المعلّقة، فلا يُعاد تنبيه المستخدم لصراع حُلّ.
  ///
  /// [resolution] يقبل المفردتين المستخدمتين في التطبيق: `client`/`client_wins`
  /// و`server`/`server_wins`. قيم `merge`/`ignore` أو أي قيمة أخرى تُرفض
  /// بـ`ArgumentError` عربي قبل لمس قاعدة البيانات — الدمج اليدوي غير منفّذ،
  /// والتجاهل له دالته الخاصة [ignoreConflict].
  @override
  Future<void> resolveConflict(String conflictId, {required String resolution}) async {
    // ── 1) تحقق كامل قبل أي كتابة ──────────────────────────────────
    final winner = _normalizeResolution(resolution);

    final conflict = await getConflictById(conflictId);
    if (conflict == null) {
      throw StateError(
        'التعارض $conflictId غير موجود — ربما حُلّ أو حُذف من جهاز آخر',
      );
    }
    if (conflict.status != 'pending') {
      // حلٌّ مكرّر (نقرتان، أو جهاز آخر سبقنا): لا نُعيد كتابة صفّ محلول.
      debugPrint(
        'madjana: resolveConflict($conflictId) — الصراع ليس معلّقاً '
        '(status=${conflict.status})، لا تغيير',
      );
      return;
    }
    final serverData = conflict.serverData ?? const <String, dynamic>{};
    if (winner == _ConflictWinner.server && serverData.isEmpty) {
      throw StateError(
        'لا تتوفر بيانات خادم للتعارض ${conflict.tableName}/${conflict.recordId} '
        '— لا يمكن اعتماد نسخة الخادم، اختر الاحتفاظ ببياناتك',
      );
    }

    final db = await LocalDatabase.database;
    final now = DateTime.now().toIso8601String();

    // ── 2) معاملة واحدة: الطابور + جدول الصراعات معاً ───────────────
    await db.transaction((txn) async {
      if (winner == _ConflictWinner.client) {
        await _requeueClientSide(txn, conflict, now);
      } else {
        await _applyServerSide(txn, conflict, now);
      }

      await txn.update(
        'conflicts',
        <String, dynamic>{
          'status': 'resolved',
          'resolution': resolution,
          'resolved_at': now,
        },
        where: 'id = ?',
        whereArgs: [conflictId],
      );
    });
  }

  /// تجاهل التعارض: لا يُرفع شيء ولا تُطبَّق نسخة الخادم، لكن الصفّ المعلّق
  /// يجب أن يكفّ عن المطالبة بقرار.
  ///
  /// كان يتجاهل الطابور تماماً، فيبقى الصفّ `conflict` في `sync_queue` ويبقى
  /// عدّاد التعارضات كما هو: المستخدم «يتجاهل» التعارض فلا يختفي التنبيه.
  /// الآن نُصفّي صفّ الطابور المرتبط (بحالة `synced` كي لا يُعاد رفعه) ونغلق
  /// صفّ الصراع.
  @override
  Future<void> ignoreConflict(String conflictId) async {
    final db = await LocalDatabase.database;
    final now = DateTime.now().toIso8601String();

    await db.transaction((txn) async {
      await _retireQueueRow(txn, conflictId, now);
      await txn.update(
        'conflicts',
        <String, dynamic>{
          'status': 'ignored',
          'ignored_at': now,
        },
        where: 'id = ?',
        whereArgs: [conflictId],
      );
    });
  }

  @override
  Future<void> addConflict(ConflictModel conflict) async {
    final db = await LocalDatabase.database;
    await db.insert('conflicts', {
      'id': conflict.id,
      'table_name': conflict.tableName,
      'record_id': conflict.recordId,
      'client_data': jsonEncode(conflict.clientData),
      'server_data': conflict.serverData != null ? jsonEncode(conflict.serverData) : null,
      'status': conflict.status,
      'suggested_action': conflict.suggestedAction,
      'created_at': conflict.createdAt.toIso8601String(),
    });
  }

  @override
  Future<ConflictModel?> getConflictById(String id) async {
    final db = await LocalDatabase.database;
    final records = await db.query('conflicts', where: 'id = ?', whereArgs: [id]);

    if (records.isEmpty) return null;
    return _fromRow(records.first);
  }

  // ═══════════════════════════════════════════════════════════════
  // تطبيع المصطلحات
  // ═══════════════════════════════════════════════════════════════

  /// تُطبّع مصطلحات الحلّ إلى طرف فائز، وترفض ما لا تعرفه صراحةً.
  ///
  /// يوجد في التطبيق مصطلحاتان: `client_wins`/`server_wins` في
  /// `ResolveConflictUseCase` وشاشة الصراعات على سطح المكتب، و`client`/`server`
  /// في مواصفة هذه المرحلة وشاشة الهاتف الجديدة. قبول الاثنين يُبقي
  /// الشاشتين تعملان بلا تعديل سطح المكتب (خارج نطاقي)؛ وتوحيد المصطلح
  /// داخلياً يمنع أن يعني الحلّ الواحد شيئين مختلفين في مكانين.
  _ConflictWinner _normalizeResolution(String resolution) {
    switch (resolution.trim().toLowerCase()) {
      case 'client':
      case 'client_wins':
      case 'client-wins':
        return _ConflictWinner.client;
      case 'server':
      case 'server_wins':
      case 'server-wins':
        return _ConflictWinner.server;
      default:
        // `merge` مرفوض عمداً: الدمج اليدوي حقل مقابل حقل غير منفّذ، وقبول
        // الاسم بلا تنفيذه كان سيُغلق الصراع بلا حلّ فعلي (نجاح كاذب).
        throw ArgumentError.value(
          resolution,
          'resolution',
          'قيمة حلّ غير مدعومة — المسموح: client_wins أو server_wins',
        );
    }
  }

  // ═══════════════════════════════════════════════════════════════
  // فوز الجهاز: إعادة الصفّ إلى الطابور
  // ═══════════════════════════════════════════════════════════════

  /// يُعيد العملية إلى `pending` كي تُرفع بيانات الجهاز في الدورة القادمة.
  ///
  /// الحمولة **لا تُعاد كتابتها**: الصفّ المحجوز يحمل الحمولة الأصلية نفسها
  /// التي رُفضت، وهي تتضمن `previous_version` الذي يفحصه الخادم (OCC). إعادة
  /// بناء الحمولة من `client_data` كانت ستُفقد هذا الحقل فيُرفض الصفّ مرة
  /// أخرى بالصراع ذاته — أي إصلاح يبدو ناجحاً ويعيد المشكلة.
  Future<void> _requeueClientSide(
    DatabaseExecutor txn,
    ConflictModel conflict,
    String now,
  ) async {
    // هل جدول صفّاً آخر معلّقاً/فاشلاً للسجل نفسه؟ شاشة سطح المكتب وحالة
    // الاستخدام تُدخلان صفّاً جديداً عبر `queueChange` **قبل** استدعاء
    // `resolveConflict`. لو أعدنا إدخال صفّ ثالث لَرُفع السجل مرتين: الثانية
    // بـ`previous_version` قديم ⇒ صراع جديد فوراً بعد «الحل».
    final twin = await txn.query(
      'sync_queue',
      columns: const ['id'],
      where: "table_name = ? AND record_id = ? AND id <> ? "
          "AND status IN ('pending', 'failed')",
      whereArgs: [conflict.tableName, conflict.recordId, conflict.id],
      limit: 1,
    );
    if (twin.isNotEmpty) {
      // المستدعي جدول الرفع بنفسه: نكتفي بتصفية صفّ الصراع كي لا يتكرر.
      await _retireQueueRow(txn, conflict.id, now);
      return;
    }

    final existing = await txn.query(
      'sync_queue',
      columns: const ['id'],
      where: 'id = ?',
      whereArgs: [conflict.id],
      limit: 1,
    );

    if (existing.isNotEmpty) {
      await txn.rawUpdate(
        '''
        UPDATE sync_queue
           SET status = 'pending',
               attempts = 0,
               last_error = NULL,
               last_error_code = NULL,
               next_retry_at = NULL,
               updated_at = ?
         WHERE id = ?
        ''',
        [now, conflict.id],
      );
      return;
    }

    // لا صفّ طابور إطلاقاً (صراع قديم أو صفّ حُذف): نُنشئ صفّاً جديداً.
    await _insertQueueRow(txn, conflict, now);
  }

  /// يُدرج صفّ طابور جديداً يحمل بيانات الجهاز للصراع.
  Future<void> _insertQueueRow(
    DatabaseExecutor txn,
    ConflictModel conflict,
    String now,
  ) async {
    final payload = _cleanPayload(conflict.clientData);

    // ⚠️ نمرّر `txn` لا `db`: هذه الدالة تعمل **داخل** معاملة مفتوحة على
    // `sync_queue`. استعمال `LocalDatabase.database` هنا يفتح استعلاماً على
    // اتصال آخر ينتظر قفل الكتابة الذي تحمله معاملتنا، بينما معاملتنا تنتظر
    // نتيجة الاستعلام — انتظار متبادل لا يُحلّ. الأثر العملي: `resolveConflict`
    // تتجمّد بلا نهاية بدل أن ترمي، فيتوقف التطبيق والاختبارات معاً.
    // (ظهر فعلياً: اختبار `repositories_impl_test` علِق 4 ساعات.)
    final farmId = await _resolveFarmId(txn, conflict);
    if (farmId.isEmpty) {
      // نفس قاعدة `queueChange`: بلا مدجنة لا رفع. الرمي صراحةً أفضل من صفّ
      // يُرفض على الخادم بصمت بينما الشاشة تقول «تم الحل».
      throw StateError(
        'بيانات التعارض ${conflict.tableName}/${conflict.recordId} لا تحمل '
        'farm_id — لا يمكن إعادة الإرسال إلى مدجنة غير معروفة',
      );
    }

    final recordExists = await _recordExists(
      txn,
      conflict.tableName,
      conflict.recordId,
    );
    final operationId = const Uuid().v4();

    await txn.insert('sync_queue', <String, dynamic>{
      'id': operationId,
      'operation_id': operationId,
      'farm_id': farmId,
      'table_name': conflict.tableName,
      'record_id': conflict.recordId,
      'action': recordExists ? 'UPDATE' : 'INSERT',
      'payload': jsonEncode(payload),
      'user_id': _resolveUserId(conflict),
      'attempts': 0,
      'status': 'pending',
      'created_at': now,
      'updated_at': now,
    });
  }

  // ═══════════════════════════════════════════════════════════════
  // فوز الخادم: تطبيق نسخة الخادم محلياً
  // ═══════════════════════════════════════════════════════════════

  /// يُطبّق `server_data` على الجدول المحلي ويُصفّي صفّ الطابور المعلّق.
  ///
  /// لا نُدخل صفّ رفع هنا: «فوز الخادم» يعني أن ما على الخادم هو الصحيح،
  /// فرفع نسخة الخادم إليه مرة أخرى لا معنى له. القيمة المحلية تُحدَّث مباشرةً
  /// مع `sync_status='synced'` كي لا يُعاد إدخالها في الطابور من بيانات أخرى.
  Future<void> _applyServerSide(
    DatabaseExecutor txn,
    ConflictModel conflict,
    String now,
  ) async {
    await _applyServerData(txn, conflict);
    await _retireQueueRow(txn, conflict.id, now);
  }

  /// كتابة بيانات الخادم في الجدول المحلي، بأعمدة موجودة فعلاً فقط.
  ///
  /// الجدول قد لا يكون موجوداً على هذا الجهاز (تطبيق أقدم)، والقيم قد تكون
  /// مصفوفات/كائنات/منطقية: كل ما لا يقبله SQLite كما هو يُسلسل أو يُحوَّل،
  /// وإلا فشل السجل كله وصار «الحل» خطأً.
  Future<void> _applyServerData(
    DatabaseExecutor txn,
    ConflictModel conflict,
  ) async {
    final serverData = conflict.serverData ?? const <String, dynamic>{};
    if (serverData.isEmpty) return;

    final columns = await txn.rawQuery('PRAGMA table_info(${conflict.tableName})');
    if (columns.isEmpty) {
      debugPrint(
        'madjana: _applyServerData — الجدول ${conflict.tableName} غير موجود '
        'على هذا الجهاز، لا شيء لتطبيقه',
      );
      return;
    }
    final localCols = columns.map((c) => c['name'] as String).toSet();

    final values = <String, dynamic>{};
    for (final entry in serverData.entries) {
      if (entry.key == 'id') continue;
      if (!localCols.contains(entry.key)) continue;
      final v = entry.value;
      if (v == null) continue; // لا نمسح حقولًا محلية بقيمة غائبة
      values[entry.key] =
          v is bool ? (v ? 1 : 0) : (v is List || v is Map ? jsonEncode(v) : v);
    }
    if (localCols.contains('sync_status')) values['sync_status'] = 'synced';
    if (values.isEmpty) return;

    final setParts = values.keys.map((k) => '$k = ?').join(', ');
    await txn.rawUpdate(
      'UPDATE ${conflict.tableName} SET $setParts WHERE id = ?',
      [...values.values, conflict.recordId],
    );
  }

  // ═══════════════════════════════════════════════════════════════
  // مشتركات
  // ═══════════════════════════════════════════════════════════════

  /// يُخرج صفّ الطابور من حالة `conflict` دون رفعه (بحالة `synced`).
  ///
  /// نستعمل `synced` لا حذفاً: الصفّ يبقى أثراً للعملية، و`getPendingChanges`
  /// لا يقرأ إلا `pending`، فالتنبيه ينطفئ بلا خطر إعادة رفع مفاجئة.
  Future<void> _retireQueueRow(
    DatabaseExecutor txn,
    String conflictId,
    String now,
  ) async {
    await txn.rawUpdate(
      '''
      UPDATE sync_queue
         SET status = 'synced',
             next_retry_at = NULL,
             updated_at = ?
       WHERE id = ? AND status = 'conflict'
      ''',
      [now, conflictId],
    );
  }

  /// نسخة الحمولة الصالحة للرفع: بلا الأعمدة النظامية، مع `previous_version`.
  Map<String, dynamic> _cleanPayload(Map<String, dynamic> clientData) {
    final clean = Map<String, dynamic>.from(clientData)
      ..remove('id')
      ..remove('farm_id')
      ..remove('sync_status')
      ..remove('deleted_at')
      ..remove('created_at')
      ..remove('updated_at');
    // version يصبح previous_version: الخادم يفحص به التفاؤل (OCC).
    if (clean.containsKey('version')) {
      final v = clean.remove('version');
      if (v is int) clean['previous_version'] = v;
    }
    return clean;
  }

  /// مدجنة التعارض: من الحمولتين ثم من الجلسة النشطة.
  ///
  /// [txn] إلزامي لأن المستدعي الوحيد يعمل داخل معاملة؛ الاستعلام عبر
  /// `LocalDatabase.database` من داخلها يُنتج انتظاراً متبادلاً (انظر التعليق
  /// عند نداء هذه الدالة).
  Future<String> _resolveFarmId(
    DatabaseExecutor txn,
    ConflictModel conflict,
  ) async {
    final fromClient =
        (conflict.clientData['farm_id'] ?? '').toString().trim();
    if (fromClient.isNotEmpty) return fromClient;
    final fromServer = (conflict.serverData?['farm_id'] ?? '').toString().trim();
    if (fromServer.isNotEmpty) return fromServer;

    // آخر محاولة: جلسة هذا الجهاز — بنفس اتصال المعاملة.
    try {
      final session = await txn.query('session', where: 'id = 1', limit: 1);
      if (session.isNotEmpty) {
        final farmId = session.first['farm_id']?.toString() ?? '';
        if (farmId.isNotEmpty) return farmId;
      }
    } on Exception catch (e) {
      debugPrint('madjana: _resolveFarmId(session) فشل: $e');
    }
    return '';
  }

  String _resolveUserId(ConflictModel conflict) {
    final fromClient = (conflict.clientData['worker_id'] ??
            conflict.clientData['created_by'] ??
            '')
        .toString()
        .trim();
    if (fromClient.isNotEmpty) return fromClient;
    return (conflict.serverData?['worker_id'] ??
            conflict.serverData?['created_by'] ??
            '')
        .toString()
        .trim();
  }

  Future<bool> _recordExists(
    DatabaseExecutor txn,
    String tableName,
    String recordId,
  ) async {
    try {
      final rows = await txn.query(
        tableName,
        columns: const ['id'],
        where: 'id = ?',
        whereArgs: [recordId],
        limit: 1,
      );
      return rows.isNotEmpty;
    } catch (e) {
      debugPrint('madjana: _recordExists($tableName) فشل: $e');
      return false;
    }
  }

  /// تحويل صف SQLite إلى نموذج، مع فك ترميز حقلَي client_data/server_data
  ConflictModel _fromRow(Map<String, dynamic> row) {
    Map<String, dynamic> decode(String? raw) {
      if (raw == null || raw.isEmpty) return <String, dynamic>{};
      try {
        return Map<String, dynamic>.from(jsonDecode(raw));
      } catch (e) {
        debugPrint('madjana: decode conflict payload fallback: $e');
        return <String, dynamic>{};
      }
    }

    return ConflictModel(
      id: row['id'] as String,
      tableName: row['table_name'] as String,
      recordId: row['record_id'] as String,
      clientData: decode(row['client_data'] as String?),
      serverData: row['server_data'] != null ? decode(row['server_data'] as String?) : null,
      status: row['status'] as String? ?? 'pending',
      createdAt: DateTime.tryParse(row['created_at'] as String? ?? '') ?? DateTime.now(),
      suggestedAction: row['suggested_action'] as String? ?? 'manual_review',
    );
  }
}
