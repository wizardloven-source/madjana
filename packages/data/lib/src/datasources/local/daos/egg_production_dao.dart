import 'package:core/core.dart';
import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';
import '../local_database.dart';

/// DAO لإنتاج البيض - التعامل مع SQLite
class EggProductionDao {
  static const String _table = 'egg_production';
  static const _uuid = Uuid();

  /// حفظ سجل:
  /// - إذا كان (id) معروفاً => تعديل: استبدال القيم بالكامل (لا دمج)
  /// - إذا كان id == null => إدخال جديد: إن وُجد سجل لنفس (مدجنة+تاريخ+عنبر)
  ///   فهو **تحرير له**، فتُستبدل قيمه بالكامل بدل جمعها (انظر التعليق داخل الفرع).
  Future<String> insert(EggProductionModel record) async {
    final db = await LocalDatabase.database;
    final dateStr = record.date.toIso8601String().split('T').first;
    final now = DateTime.now().toIso8601String();

    // ═══ تعديل سجل موجود — استبدال القيم بالكامل ═══
    if (record.id != null) {
      final existing = await db.query(
        _table,
        columns: ['version'],
        where: 'id = ?',
        whereArgs: [record.id],
        limit: 1,
      );
      final oldVer =
          existing.isNotEmpty ? (existing.first['version'] as int?) ?? 1 : 1;
      final newVer = oldVer + 1;

      await db.update(
        _table,
        {
          'cartons': record.cartons,
          'trays': record.trays,
          'loose_eggs': record.looseEggs,
          'total_eggs': record.totalEggs,
          'broken_eggs': record.brokenEggs,
          'dirty_eggs': record.dirtyEggs,
          'tray_weight_kg': record.trayWeightKg,
          'section_no': record.sectionNo,
          'worker_id': record.workerId,
          'sync_status': SyncStatus.pending.name,
          'version': newVer,
          'updated_at': now,
        },
        where: 'id = ?',
        whereArgs: [record.id],
      );

      await LocalDatabase.enqueueChange(
        tableName: _table,
        recordId: record.id!,
        action: 'UPDATE',
        previousVersion: oldVer,
        payload: {
          'cartons': record.cartons,
          'trays': record.trays,
          'loose_eggs': record.looseEggs,
          'broken_eggs': record.brokenEggs,
          'dirty_eggs': record.dirtyEggs,
          'tray_weight_kg': record.trayWeightKg,
          'section_no': record.sectionNo,
          'worker_id': record.workerId,
        },
      );

      return record.id!;
    }

    // ═══ إدخال جديد — التحقق من وجود سجل بنفس (مدجنة+تاريخ+عنبر) ═══
    final existing = await db.query(
      _table,
      where:
          'flock_id = ? AND date = ? AND ${record.sectionNo != null ? 'section_no = ?' : 'section_no IS NULL'}',
      whereArgs: record.sectionNo != null
          ? [record.flockId, dateStr, record.sectionNo]
          : [record.flockId, dateStr],
      limit: 1,
    );

    if (existing.isNotEmpty) {
      // سجل نفس (مدجنة+تاريخ+عنبر) موجود => استبدال قيمه لا جمعها.
      //
      // الخلفية (إصلاح حرج): كان هذا الفرع يجمع الكميات الجديدة على القديمة
      // (`old + record`)، بينما الشاشة تحفظ دائماً بـ`id == null` — فكل حفظ
      // يمرّ من هنا. النتيجة أن تصحيح الرقم (كتابة 2 كرتونة بدل 12) كان
      // يضاعفه بدل أن يصحّحه: 2 ثم 24.
      //
      // والخادم يفرض صفاً واحداً لكل (flock_id, date, section_no) عبر الفهرس
      // الفريد الجزئي `idx_egg_production_flock_date_section`، فدلالة هذا
      // الفرع يجب أن تكون «تحرير السجل القائم»، والتحرير استبدال.
      final old = existing.first;
      final oldId = old['id'] as String;
      final oldVersion = (old['version'] as int?) ?? 1;

      final newCartons = record.cartons;
      final newTrays = record.trays;
      final newLoose = record.looseEggs;
      final newBroken = record.brokenEggs;
      final newDirty = record.dirtyEggs;
      final newTotal = EggCalculator.calculateTotal(
        cartons: newCartons,
        trays: newTrays,
        looseEggs: newLoose,
      );

      await db.update(
        _table,
        {
          'cartons': newCartons,
          'trays': newTrays,
          'loose_eggs': newLoose,
          'total_eggs': newTotal,
          'broken_eggs': newBroken,
          'dirty_eggs': newDirty,
          'tray_weight_kg': record.trayWeightKg,
          'section_no': record.sectionNo,
          'worker_id': record.workerId,
          'sync_status': SyncStatus.pending.name,
          'version': oldVersion + 1,
          'updated_at': DateTime.now().toIso8601String(),
        },
        where: 'id = ?',
        whereArgs: [oldId],
      );

      await LocalDatabase.enqueueChange(
        tableName: _table,
        recordId: oldId,
        action: 'UPDATE',
        previousVersion: oldVersion,
        payload: {
          'cartons': newCartons,
          'trays': newTrays,
          'loose_eggs': newLoose,
          'broken_eggs': newBroken,
          'dirty_eggs': newDirty,
          'tray_weight_kg': record.trayWeightKg,
          'section_no': record.sectionNo,
          'worker_id': record.workerId,
        },
      );

      return oldId;
    }

    // إنشاء سجل جديد
    final id = _uuid.v4();
    final nowStr = DateTime.now().toIso8601String();

    await db.insert(_table, {
      'id': id,
      'farm_id': record.farmId,
      'flock_id': record.flockId,
      'date': record.date.toIso8601String().split('T').first,
      'cartons': record.cartons,
      'trays': record.trays,
      'loose_eggs': record.looseEggs,
      'total_eggs': record.totalEggs,
      'broken_eggs': record.brokenEggs,
      'dirty_eggs': record.dirtyEggs,
      'tray_weight_kg': record.trayWeightKg,
      'section_no': record.sectionNo,
      'worker_id': record.workerId,
      'sync_status': SyncStatus.pending.name,
      'version': record.version,
      'created_at': nowStr,
      'updated_at': nowStr,
    });

    await LocalDatabase.enqueueChange(
      tableName: _table,
      recordId: id,
      action: 'INSERT',
      farmId: record.farmId,
      payload: {
        'flock_id': record.flockId,
        'date': record.date.toIso8601String().split('T').first,
        'cartons': record.cartons,
        'trays': record.trays,
        'loose_eggs': record.looseEggs,
        'broken_eggs': record.brokenEggs,
        'dirty_eggs': record.dirtyEggs,
        'tray_weight_kg': record.trayWeightKg,
        'section_no': record.sectionNo,
        'worker_id': record.workerId,
      },
    );

    return id;
  }

  /// جلب سجلات اليوم
  Future<List<EggProductionModel>> getTodayRecords(String farmId) async {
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

  /// ═══ PHASE 4 ═══
  /// جلب السجل المطابق تماماً لـ (مدجنة + تاريخ + عنبر) — استعلام بنقطة واحدة.
  ///
  /// **لماذا لا يُستخدم [getAll] للتواريخ السابقة:** كشف التكرار في الشاشة كان
  /// يقرأ سجلات *اليوم* فقط، فمن يُدخل بتاريخ سابق لا يُنبَّه إلى أن الحفظ
  /// سيستبدل سجلاً قائماً. البديل الساذج — جلب كل التاريخ — يجعل شاشة إدخال
  /// يومية تقرأ جدولاً غير محدود عند كل فتح، وهو أسوأ من الخطر الذي يمنعه.
  ///
  /// هذا الاستعلام يستخدم الفهرس `idx_egg_production_farm_date` ثم يفلتر
  /// المدجنة/العنبر، فيعيد **صفاً واحداً على الأكثر** بدل N صفاً. التكلفة ثابتة
  /// عملياً مهما كبر تاريخ المزرعة، فيمكن تشغيلها عند الحفظ بلا كلفة محسوسة.
  ///
  /// `sectionNo == null` يُطابَق بـ `IS NULL` (لا `= NULL` التي لا تطابق شيئاً)،
  /// وهو نفس منطق [insert] حتى لا يختلف ما يراه المستخدم عمّا سيحدث فعلاً.
  Future<EggProductionModel?> getExactRecord({
    required String farmId,
    required String flockId,
    required DateTime date,
    int? sectionNo,
  }) async {
    final db = await LocalDatabase.database;
    final dateStr = date.toIso8601String().split('T').first;

    final maps = await db.query(
      _table,
      where: 'farm_id = ? AND flock_id = ? AND date = ? AND '
          '${sectionNo != null ? 'section_no = ?' : 'section_no IS NULL'}',
      whereArgs: [
        farmId,
        flockId,
        dateStr,
        if (sectionNo != null) sectionNo,
      ],
      limit: 1,
    );

    return maps.isEmpty ? null : _fromMap(maps.first);
  }

  /// جلب سجل حسب التاريخ (لزر "نسخ من أمس")
  Future<EggProductionModel?> getByDate(String farmId, DateTime date) async {
    final db = await LocalDatabase.database;
    final dateStr = date.toIso8601String().split('T').first;

    final maps = await db.query(
      _table,
      where: 'farm_id = ? AND date = ?',
      whereArgs: [farmId, dateStr],
      limit: 1,
    );

    return maps.isEmpty ? null : _fromMap(maps.first);
  }

  /// جلب السجلات المعلقة للمزامنة
  Future<List<EggProductionModel>> getPendingRecords({int limit = 50}) async {
    final db = await LocalDatabase.database;
    final maps = await db.query(
      _table,
      where: 'sync_status = ?',
      whereArgs: [SyncStatus.pending.name],
      orderBy: 'created_at ASC',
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
        'updated_at': DateTime.now().toIso8601String()
      },
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  /// استبدال السجل المحلي بالنسخة السحابية (حل التعارض)
  Future<void> replaceWithRemote(EggProductionModel model) async {
    final db = await LocalDatabase.database;
    await db.update(
      _table,
      {
        'farm_id': model.farmId,
        'flock_id': model.flockId,
        'date': model.date.toIso8601String().split('T').first,
        'cartons': model.cartons,
        'trays': model.trays,
        'loose_eggs': model.looseEggs,
        'broken_eggs': model.brokenEggs,
        'dirty_eggs': model.dirtyEggs,
        'total_eggs': model.totalEggs,
        'tray_weight_kg': model.trayWeightKg,
        'section_no': model.sectionNo,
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

  /// عد السجلات المعلقة
  Future<int> countPending() async {
    final db = await LocalDatabase.database;
    final result = await db.rawQuery(
      'SELECT COUNT(*) as count FROM $_table WHERE sync_status = ?',
      [SyncStatus.pending.name],
    );
    return Sqflite.firstIntValue(result) ?? 0;
  }

  /// جلب كل السجلات (مع فلاتر)
  Future<List<EggProductionModel>> getAll({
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

  /// حذف سجل
  Future<void> delete(String id) async {
    final db = await LocalDatabase.database;
    final existing = await db.query(_table,
        columns: ['version'], where: 'id = ?', whereArgs: [id], limit: 1);
    final ver =
        existing.isNotEmpty ? (existing.first['version'] as int?) ?? 1 : 1;
    await db.delete(_table, where: 'id = ?', whereArgs: [id]);
    await LocalDatabase.enqueueChange(
      tableName: _table,
      recordId: id,
      action: 'DELETE',
      previousVersion: ver,
      payload: {'id': id},
    );
  }

  /// تحويل Map إلى Model
  EggProductionModel _fromMap(Map<String, dynamic> map) {
    return EggProductionModel(
      id: map['id'] as String,
      farmId: map['farm_id'] as String,
      flockId: map['flock_id'] as String,
      date: DateTime.parse(map['date'] as String),
      cartons: map['cartons'] as int,
      trays: map['trays'] as int,
      looseEggs: map['loose_eggs'] as int,
      brokenEggs: map['broken_eggs'] as int? ?? 0,
      dirtyEggs: map['dirty_eggs'] as int? ?? 0,
      trayWeightKg: (map['tray_weight_kg'] as num?)?.toDouble(),
      sectionNo: map['section_no'] as int?,
      workerId: map['worker_id'] as String,
      syncStatus: SyncStatus.values.firstWhere(
        (e) => e.name == map['sync_status'],
        orElse: () => SyncStatus.pending,
      ),
      createdAt: DateTime.parse(map['created_at'] as String),
      updatedAt: map['updated_at'] != null
          ? DateTime.tryParse(map['updated_at'] as String)
          : null,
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
