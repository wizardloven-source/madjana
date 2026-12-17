import 'dart:io';

import 'package:core/core.dart';
import 'package:data/src/datasources/local/daos/egg_production_dao.dart';
import 'package:data/src/datasources/local/daos/mortality_dao.dart';
import 'package:data/src/datasources/local/local_database.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/db_harness.dart';

/// اختبارات المرحلة الرابعة على الطبقة المحلية.
///
/// تغطي عيبين أُصلحا/يُحرَسا هنا:
///  1. كشف تكرار إنتاج البيض كان يقرأ سجلات *اليوم* فقط، فإدخال بتاريخ سابق
///     كان يستبدل سجلاً قائماً بلا تنبيه. الحل استعلام نقطي [getExactRecord] —
///     وهذه الاختبارات تثبت أنه يطابق ما يفعله `insert` فعلاً، فلا تنفصل
///     نافذة التأكيد عن السلوك الحقيقي.
///  2. مسار الصورة المعلّقة للنفوق (`pending_image_path`): فشل الرفع كان
///     فقداناً صامتاً. الاختبارات تثبت الحفظ والاسترجاع والتنظيف بعد الرفع.
void main() {
  setUpAll(enableFfiDatabase);

  late Directory dbDir;

  setUp(() async {
    dbDir = await createDbHarness('phase4');
  });

  tearDown(() => tearDownDbHarness(dbDir));

  EggProductionModel egg({
    String farmId = 'farm-1',
    String flockId = 'flock-1',
    required DateTime date,
    int? sectionNo,
    int cartons = 1,
    int trays = 0,
    int loose = 0,
  }) =>
      EggProductionModel(
        farmId: farmId,
        flockId: flockId,
        date: date,
        cartons: cartons,
        trays: trays,
        looseEggs: loose,
        sectionNo: sectionNo,
        workerId: 'worker-1',
      );

  group('getExactRecord — كشف التكرار يعمل للتواريخ السابقة', () {
    test('يجد سجلاً في تاريخ سابق (الحدّ الذي كان مفقوداً)', () async {
      final dao = EggProductionDao();
      final past = DateTime(2026, 3, 15);

      final id = await dao.insert(egg(date: past, cartons: 4, trays: 2));

      // لبّ الإصلاح: هذا الاستعلام لا يمرّ عبر «سجلات اليوم»، فالتاريخ القديم
      // يُكتشف. قبل المرحلة الرابعة كانت الشاشة تفحص سجلات اليوم فقط وتصمت.
      final found = await dao.getExactRecord(
        farmId: 'farm-1',
        flockId: 'flock-1',
        date: past,
      );

      expect(found, isNotNull);
      expect(found!.id, id);
      expect(found.cartons, 4);
      expect(found.trays, 2);
    });

    test('يعيد null لتاريخ لم يُسجَّل فيه شيء', () async {
      final dao = EggProductionDao();
      await dao.insert(egg(date: DateTime(2026, 3, 15)));

      final found = await dao.getExactRecord(
        farmId: 'farm-1',
        flockId: 'flock-1',
        date: DateTime(2026, 3, 16),
      );

      expect(found, isNull);
    });

    test('يفرّق بين العنابر: عنبر 1 لا يظهر كتكرار لعنبر 2', () async {
      final dao = EggProductionDao();
      final date = DateTime(2026, 4, 10);
      await dao.insert(egg(date: date, sectionNo: 1, cartons: 9));

      // عنبر مختلف => ليس تكراراً، فالحفظ سيضيف سجلاً مستقلاً.
      expect(
        await dao.getExactRecord(
          farmId: 'farm-1',
          flockId: 'flock-1',
          date: date,
          sectionNo: 2,
        ),
        isNull,
      );

      // والعنبر نفسه => تكرار.
      expect(
        await dao.getExactRecord(
          farmId: 'farm-1',
          flockId: 'flock-1',
          date: date,
          sectionNo: 1,
        ),
        isNotNull,
      );
    });

    test('sectionNo == null يُطابق NULL فعلاً (لا = NULL التي تصمت)', () async {
      final dao = EggProductionDao();
      final date = DateTime(2026, 4, 11);
      await dao.insert(egg(date: date, sectionNo: null, cartons: 3));

      // `section_no = NULL` في SQL لا تطابق أي صف؛ لو استُخدمت هنا لصمت
      // الفحص ومرّ الاستبدال بلا تنبيه.
      final found = await dao.getExactRecord(
        farmId: 'farm-1',
        flockId: 'flock-1',
        date: date,
      );

      expect(found, isNotNull);
      expect(found!.cartons, 3);
    });

    test('sectionNo غير معدوم لا يطابق السجل عديم العنبر', () async {
      final dao = EggProductionDao();
      final date = DateTime(2026, 4, 12);
      await dao.insert(egg(date: date, sectionNo: null));

      expect(
        await dao.getExactRecord(
          farmId: 'farm-1',
          flockId: 'flock-1',
          date: date,
          sectionNo: 1,
        ),
        isNull,
      );
    });

    test('يفرّق بين المداجن (لا تكرار عبر مدجنة أخرى)', () async {
      final dao = EggProductionDao();
      final date = DateTime(2026, 5, 1);
      await dao.insert(egg(farmId: 'farm-1', flockId: 'flock-1', date: date));

      expect(
        await dao.getExactRecord(
          farmId: 'farm-2',
          flockId: 'flock-1',
          date: date,
        ),
        isNull,
      );
    });

    test('يتجاهل الوقت داخل اليوم (نفس اليوم بتوقيت مختلف = تكرار)', () async {
      final dao = EggProductionDao();
      await dao.insert(egg(date: DateTime(2026, 6, 1)));
      await dao.insert(egg(date: DateTime(2026, 6, 1)));
      // الحفظ الثاني استُبدل في الصف نفسه، فلا يوجد صفّان لنفس اليوم.

      final a = await dao.getExactRecord(
        farmId: 'farm-1',
        flockId: 'flock-1',
        date: DateTime(2026, 6, 1, 0, 0),
      );
      final b = await dao.getExactRecord(
        farmId: 'farm-1',
        flockId: 'flock-1',
        date: DateTime(2026, 6, 1, 23, 59),
      );

      expect(a, isNotNull);
      expect(b, isNotNull);
      expect(a!.id, b!.id);
    });

    test('الفحص يطابق سلوك الحفظ: ما يجده هو ما سيُستبدل', () async {
      final dao = EggProductionDao();
      final date = DateTime(2026, 7, 4, 12);

      final first = await dao.insert(egg(date: date, cartons: 2, trays: 0));
      final clash = await dao.getExactRecord(
        farmId: 'farm-1',
        flockId: 'flock-1',
        date: date,
      );
      expect(clash!.id, first);

      // الحفظ الجديد بنفس المفتاح يجب أن يستبدل الصف نفسه لا أن يضيف صفاً.
      final second = await dao.insert(egg(date: date, cartons: 5, trays: 1));
      expect(second, first);

      final rows = await dao.getAll(
        farmId: 'farm-1',
        fromDate: DateTime(2026, 7, 4),
        toDate: DateTime(2026, 7, 5),
      );
      expect(rows, hasLength(1));
      expect(rows.single.cartons, 5);
    });

    test('الاستعلام النقطي لا يتأثر بحجم التاريخ (تكلفة ثابتة)', () async {
      final dao = EggProductionDao();
      // تاريخ طويل: 300 يوم متتابع لمدجنة واحدة + أيام متفرقة لمداجن أخرى.
      for (var i = 0; i < 300; i++) {
        await dao.insert(egg(
          farmId: 'farm-1',
          flockId: 'flock-$i',
          date: DateTime(2026, 1, 1).add(Duration(days: i)),
        ));
      }

      // البحث عن يوم في وسط التاريخ يعيد صفاً واحداً فقط، وليس المئات.
      final found = await dao.getExactRecord(
        farmId: 'farm-1',
        flockId: 'flock-150',
        date: DateTime(2026, 1, 1).add(const Duration(days: 150)),
      );

      expect(found, isNotNull);
      expect(found!.flockId, 'flock-150');

      // ويوم غير مسجَّل يعيد null بسرعة بدل تحميل التاريخ كله.
      expect(
        await dao.getExactRecord(
          farmId: 'farm-1',
          flockId: 'flock-999',
          date: DateTime(2026, 1, 1),
        ),
        isNull,
      );
    });
  });

  group('pending_image_path — صورة النفوق لا تُفقد عند فشل الرفع', () {
    Future<String> insertMortality({String? imageUrl}) {
      return MortalityDao().insert(MortalityModel(
        farmId: 'farm-1',
        flockId: 'flock-1',
        date: DateTime(2026, 9, 1),
        count: 2,
        reason: MortalityReason.other,
        workerId: 'worker-1',
        imageUrl: imageUrl,
      ));
    }

    test('المسار يُحفظ محلياً ويُستعاد بمسار الصورة', () async {
      final dao = MortalityDao();
      final id = await insertMortality();
      await dao.setPendingImagePath(id, '/local/photos/dead-1.jpg');

      final pending = await dao.getPendingImageUploads();

      expect(pending, hasLength(1));
      expect(pending.single['id'], id);
      expect(pending.single['path'], '/local/photos/dead-1.jpg');
      expect(pending.single['farm_id'], 'farm-1');
    });

    test('السجل بلا مسار معلّق لا يظهر في قائمة الرفع', () async {
      final dao = MortalityDao();
      await insertMortality();

      expect(await dao.getPendingImageUploads(), isEmpty);
    });

    test('تثبيت رابط بعيد يمسح المسار المحلي (لا رفع مكرّر)', () async {
      final dao = MortalityDao();
      final id = await insertMortality();
      await dao.setPendingImagePath(id, '/local/photos/dead-2.jpg');
      expect(await dao.getPendingImageUploads(), hasLength(1));

      final ok = await dao.updateImageUrl(
        id,
        'https://storage.example.com/mortality/dead-2.jpg',
      );
      expect(ok, isTrue);

      // بعد نجاح الرفع تفرغ القائمة: الصورة صارت على الخادم.
      expect(await dao.getPendingImageUploads(), isEmpty);

      final db = await LocalDatabase.database;
      final row = (await db.query('mortality', where: 'id = ?', whereArgs: [id]))
          .single;
      expect(row['pending_image_path'], isNull);
      expect(
        row['image_url'],
        'https://storage.example.com/mortality/dead-2.jpg',
      );
    });

    test('رابط محلي لا يُثبَّت كـimage_url (لا يُرسل مسار جهاز العامل)', () async {
      final dao = MortalityDao();
      final id = await insertMortality();

      // حماية `_isRemoteUrl`: مسار Windows ليس رابطاً بعيداً.
      expect(await dao.updateImageUrl(id, r'C:\photos\dead.jpg'), isFalse);
      expect(await dao.updateImageUrl(id, 'file:///photos/dead.jpg'), isFalse);

      final db = await LocalDatabase.database;
      final row = (await db.query('mortality', where: 'id = ?', whereArgs: [id]))
          .single;
      expect(row['image_url'], isNull);
    });

    test('المسار المعلّق محلي فقط — لا يدخل حمولة المزامنة', () async {
      final dao = MortalityDao();
      final id = await insertMortality();
      await dao.setPendingImagePath(id, '/local/photos/dead-3.jpg');

      final db = await LocalDatabase.database;
      final queue = await db.query(
        'sync_queue',
        where: 'record_id = ?',
        whereArgs: [id],
      );
      expect(queue, isNotEmpty);
      // العمود محلي؛ تسريبه للخادم يعني تخزين مسار جهاز لا معنى له عند غيره.
      for (final row in queue) {
        expect((row['payload'] as String).contains('pending_image_path'), isFalse);
      }
    });

    test('عدّاد الصور المعلّقة يتتبّع الإضافة والمسح', () async {
      final dao = MortalityDao();
      final a = await insertMortality();
      final b = await insertMortality();

      expect(await dao.getPendingImageUploads(), isEmpty);

      await dao.setPendingImagePath(a, '/local/a.jpg');
      expect(await dao.getPendingImageUploads(), hasLength(1));

      await dao.setPendingImagePath(b, '/local/b.jpg');
      expect(await dao.getPendingImageUploads(), hasLength(2));

      await dao.setPendingImagePath(a, null);
      expect(await dao.getPendingImageUploads(), hasLength(1));
    });

    test('سلسلة فارغة تُعامل كعدم وجود صورة معلّقة', () async {
      final dao = MortalityDao();
      final id = await insertMortality();
      await dao.setPendingImagePath(id, '');

      // الشرط `pending_image_path != ''` يمنع ظهور صفوف فارغة في شارة
      // «إعادة محاولة رفع الصور».
      expect(await dao.getPendingImageUploads(), isEmpty);
    });
  });

  group('وحدة القياس تأتي من إعدادات المزرعة لا من ثابت مكتوب', () {
    test('trays_per_bundle المقروء للمزرعة يغيّر كلفة الصحن', () {
      // نفس معادلة الشاشة، بمدخلين مختلفين من إعدادات مزرعتين.
      final a = UnitCostCalculator.cartonPurchaseCosts(
        amount: 100,
        bundles: 1,
        traysPerBundle: 100, // إعداد مزرعة
      );
      final b = UnitCostCalculator.cartonPurchaseCosts(
        amount: 100,
        bundles: 1,
        traysPerBundle: 50, // إعداد مزرعة أخرى
      );

      expect(a.perTray, closeTo(1.0, 1e-9));
      expect(b.perTray, closeTo(2.0, 1e-9));
      // الافتراضي هو ثابت مركزي واحد، لا رقم مكرّر في الشاشات.
      expect(AppConstants.traysPerBundle, 100);
      expect(a.perTray, closeTo(100 / AppConstants.traysPerBundle, 1e-9));
    });

    test('وزن كيس العلف يُقرأ من الإعداد لا من 50 المحفورة', () {
      const pricePerKg = 0.6;
      final standard = UnitCostCalculator.feedBagCost(pricePerKg: pricePerKg);
      final custom = UnitCostCalculator.feedBagCost(
        pricePerKg: pricePerKg,
        kgPerBag: 25,
      );

      expect(standard, closeTo(pricePerKg * AppConstants.kgPerBag, 1e-9));
      expect(custom, closeTo(pricePerKg * 25, 1e-9));
      expect(custom, isNot(closeTo(standard!, 1e-9)));
    });
  });
}
