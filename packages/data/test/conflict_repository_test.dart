import 'dart:convert';
import 'dart:io';

import 'package:data/src/datasources/local/local_database.dart';
import 'package:data/src/repositories/impl/conflict_repository_impl.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/db_harness.dart';

/// اختبارات حلّ التعارضات على الطبقة المحلية.
///
/// العيب الذي تحرسه هذه الاختبارات: `resolveConflict` كانت تُغلق صفّ الصراع
/// فقط ولا تلمس `sync_queue`، فبيانات المستخدم لا تُرفع أبداً والعدّاد لا ينقص.
/// الاختبار الأول يثبت أن «الاحتفاظ ببياناتي» يُعيد الصفّ إلى `pending` مع
/// صفّرة المحاولات، والثاني يثبت أن الحلّ غير المعروف يُرفض **قبل** أي كتابة.
void main() {
  setUpAll(enableFfiDatabase);

  late Directory dbDir;
  late ConflictRepositoryImpl repo;

  setUp(() async {
    dbDir = await createDbHarness('conflicts');
    repo = const ConflictRepositoryImpl();
  });

  tearDown(() => tearDownDbHarness(dbDir));

  /// يُدرج صراعاً وصفّ طابور بالمعرّف نفسه — نفس ما يفعله `markAsConflict`.
  Future<void> seedConflict({
    required String id,
    String tableName = 'egg_production',
    String recordId = 'rec-1',
    Map<String, dynamic>? clientData,
    Map<String, dynamic>? serverData,
    String queueStatus = 'conflict',
  }) async {
    final db = await LocalDatabase.database;
    final now = DateTime.now().toIso8601String();
    final payload = clientData ??
        <String, dynamic>{
          'id': recordId,
          'farm_id': 'farm-1',
          'count': 12,
          'version': 3,
        };

    await db.insert('sync_queue', <String, dynamic>{
      'id': id,
      'operation_id': id,
      'farm_id': 'farm-1',
      'table_name': tableName,
      'record_id': recordId,
      'action': 'UPDATE',
      'payload': jsonEncode(payload),
      'user_id': 'worker-1',
      'attempts': 3,
      'last_error': 'OCC_VERSION_MISMATCH',
      'last_error_code': '409',
      'status': queueStatus,
      'created_at': now,
      'updated_at': now,
    });

    await db.insert('conflicts', <String, dynamic>{
      'id': id,
      'table_name': tableName,
      'record_id': recordId,
      'client_data': jsonEncode(payload),
      'server_data': jsonEncode(serverData ?? {'count': 20, 'version': 5}),
      'status': 'pending',
      'created_at': now,
    });
  }

  group('resolveConflict — الاحتفاظ ببيانات الجهاز', () {
    test('يُعيد الصفّ إلى pending بصفّرة المحاولات ويُغلق الصراع', () async {
      await seedConflict(id: 'q-1');

      await repo.resolveConflict('q-1', resolution: 'client_wins');

      final db = await LocalDatabase.database;
      final queue = (await db.query(
        'sync_queue',
        where: 'id = ?',
        whereArgs: ['q-1'],
      ))
          .single;

      // لبّ الإصلاح: قبل التعديل كان الصفّ يبقى `conflict` إلى الأبد.
      expect(queue['status'], 'pending');
      expect(queue['attempts'], 0);
      expect(queue['last_error'], isNull);
      expect(queue['last_error_code'], isNull);
      expect(queue['next_retry_at'], isNull);

      // الحمولة الأصلية محفوظة كما هي — وفيها `previous_version` اللازم
      // لفحص التفاؤل على الخادم؛ إعادة بنائها كانت ستُفقد الحقل.
      final payload = jsonDecode(queue['payload'] as String) as Map;
      expect(payload['count'], 12);

      final conflict = (await db.query(
        'conflicts',
        where: 'id = ?',
        whereArgs: ['q-1'],
      ))
          .single;
      expect(conflict['status'], 'resolved');
      expect(conflict['resolution'], 'client_wins');
      expect(conflict['resolved_at'], isNotNull);

      // وصفّ الطابور صار قابلاً للقراءة كعملية معلّقة فعلية.
      expect(await repo.getConflictById('q-1'), isNotNull);
      expect(await repo.getAllConflicts(status: 'pending'), isEmpty);
    });

    test('يقبل مصطلح client المختصر مثل client_wins', () async {
      await seedConflict(id: 'q-2');

      await repo.resolveConflict('q-2', resolution: 'client');

      final db = await LocalDatabase.database;
      final queue = (await db.query(
        'sync_queue',
        where: 'id = ?',
        whereArgs: ['q-2'],
      ))
          .single;
      expect(queue['status'], 'pending');
    });

    test('يُنشئ صفّ طابور جديداً إن لم يوجد صفّ مرتبط', () async {
      // صراع بلا صفّ طابور (حالة قديمة): يجب أن يُرفع لا أن يُغلق فقط.
      final db = await LocalDatabase.database;
      final now = DateTime.now().toIso8601String();
      await db.insert('conflicts', <String, dynamic>{
        'id': 'orphan-1',
        'table_name': 'mortality',
        'record_id': 'm-1',
        'client_data': jsonEncode(<String, dynamic>{
          'id': 'm-1',
          'farm_id': 'farm-1',
          'count': 4,
          'version': 2,
        }),
        'server_data': jsonEncode(<String, dynamic>{'count': 9}),
        'status': 'pending',
        'created_at': now,
      });

      await repo.resolveConflict('orphan-1', resolution: 'client_wins');

      final rows = await db.query(
        'sync_queue',
        where: 'table_name = ? AND record_id = ? AND status = ?',
        whereArgs: ['mortality', 'm-1', 'pending'],
      );
      expect(rows, hasLength(1));
      final payload = jsonDecode(rows.single['payload'] as String) as Map;
      expect(payload['count'], 4);
      // version يصبح previous_version: الخادم يفحص به التفاؤل.
      expect(payload['previous_version'], 2);
      expect(payload.containsKey('version'), isFalse);
    });
  });

  group('resolveConflict — اعتماد بيانات الخادم', () {
    test('يُصفّي صفّ الطابور ولا يُدخل عملية رفع', () async {
      await seedConflict(id: 'q-3');

      await repo.resolveConflict('q-3', resolution: 'server_wins');

      final db = await LocalDatabase.database;
      final queue = (await db.query(
        'sync_queue',
        where: 'id = ?',
        whereArgs: ['q-3'],
      ))
          .single;
      // synced لا pending: فوز الخادم يعني أن ما عليه صحيح، فلا معنى لرفعه.
      expect(queue['status'], 'synced');

      final conflict = (await db.query(
        'conflicts',
        where: 'id = ?',
        whereArgs: ['q-3'],
      ))
          .single;
      expect(conflict['status'], 'resolved');
      expect(conflict['resolution'], 'server_wins');
    });
  });

  group('resolveConflict — المدخلات المرفوضة', () {
    test('قيمة غير معروفة ترمي ArgumentError وتترك كل شيء كما هو', () async {
      await seedConflict(id: 'q-4');

      await expectLater(
        repo.resolveConflict('q-4', resolution: 'whatever'),
        throwsA(isA<ArgumentError>()),
      );

      final db = await LocalDatabase.database;
      final conflict = (await db.query(
        'conflicts',
        where: 'id = ?',
        whereArgs: ['q-4'],
      ))
          .single;
      // لم يُغلق الصراع: الرفض قبل أي كتابة، فلا «نجاح كاذب».
      expect(conflict['status'], 'pending');
      expect(conflict['resolved_at'], isNull);

      final queue = (await db.query(
        'sync_queue',
        where: 'id = ?',
        whereArgs: ['q-4'],
      ))
          .single;
      expect(queue['status'], 'conflict');
    });

    test('merge مرفوض لأن الدمج اليدوي غير منفّذ', () async {
      await seedConflict(id: 'q-5');

      await expectLater(
        repo.resolveConflict('q-5', resolution: 'merge'),
        throwsA(isA<ArgumentError>()),
      );

      expect(
        (await repo.getConflictById('q-5'))!.status,
        'pending',
      );
    });

    test('تعارض غير موجود يرمي StateError', () async {
      await expectLater(
        repo.resolveConflict('ghost', resolution: 'client_wins'),
        throwsA(isA<StateError>()),
      );
    });
  });

  group('ignoreConflict', () {
    test('يُغلق الصراع ويُصفّي الطابور كي ينطفئ العدّاد', () async {
      await seedConflict(id: 'q-6');

      await repo.ignoreConflict('q-6');

      final db = await LocalDatabase.database;
      final conflict = (await db.query(
        'conflicts',
        where: 'id = ?',
        whereArgs: ['q-6'],
      ))
          .single;
      expect(conflict['status'], 'ignored');
      expect(conflict['ignored_at'], isNotNull);

      final queue = (await db.query(
        'sync_queue',
        where: 'id = ?',
        whereArgs: ['q-6'],
      ))
          .single;
      // بلا هذا يبقى `getConflictCount` أعلى من صفر بعد «التجاهل».
      expect(queue['status'], 'synced');
    });
  });
}
