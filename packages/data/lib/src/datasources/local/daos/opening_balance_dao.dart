import 'dart:convert';
import 'package:core/core.dart';
import 'package:sqflite/sqflite.dart';
import '../local_database.dart';

/// DAO للأرصدة الافتتاحية للقطعان القديمة
class OpeningBalanceDao {
  static const String _table = 'opening_balances';

  Future<OpeningBalanceModel?> getForFlock(
      String farmId, String flockId) async {
    final db = await LocalDatabase.database;
    final maps = await db.query(
      _table,
      where: 'farm_id = ? AND flock_id = ?',
      whereArgs: [farmId, flockId],
      limit: 1,
    );
    if (maps.isEmpty) return null;
    return _fromMap(maps.first);
  }

  Future<List<OpeningBalanceModel>> getForFarm(String farmId) async {
    final db = await LocalDatabase.database;
    final maps = await db.query(
      _table,
      where: 'farm_id = ?',
      whereArgs: [farmId],
      orderBy: 'created_at DESC',
    );
    return maps.map(_fromMap).toList();
  }

  Future<void> save(OpeningBalanceModel balance) async {
    final db = await LocalDatabase.database;
    await db.insert(
        _table,
        {
          'id': balance.id,
          'farm_id': balance.farmId,
          'flock_id': balance.flockId,
          'created_at': balance.createdAt.toIso8601String(),
          'eggs_produced': balance.eggsProduced,
          'eggs_dispatched': balance.eggsDispatched,
          'feed_consumed_kg': balance.feedConsumedKg,
          'initial_birds': balance.initialBirds,
          'mortality_count': balance.mortalityCount,
          'total_payments': balance.totalPayments,
          'total_revenues': balance.totalRevenues,
          'sections':
              jsonEncode(balance.sections.map((s) => s.toJson()).toList()),
          'is_aggregated': balance.isAggregated ? 1 : 0,
          'as_of_date': balance.asOfDate?.toIso8601String(),
        },
        conflictAlgorithm: ConflictAlgorithm.replace);
    await LocalDatabase.enqueueChange(
      tableName: _table,
      recordId: balance.id,
      action: 'INSERT',
      farmId: balance.farmId,
      payload: _syncPayload(balance),
    );
  }

  Future<void> deleteForFlock(String farmId, String flockId) async {
    final db = await LocalDatabase.database;
    await db.delete(
      _table,
      where: 'farm_id = ? AND flock_id = ?',
      whereArgs: [farmId, flockId],
    );
  }

  OpeningBalanceModel _fromMap(Map<String, dynamic> map) {
    final sectionsRaw = map['sections'] as String?;
    List<OpeningSectionModel> sections = const [];
    if (sectionsRaw != null && sectionsRaw.isNotEmpty) {
      try {
        sections = (jsonDecode(sectionsRaw) as List)
            .map((e) => OpeningSectionModel.fromJson(
                Map<String, dynamic>.from(e as Map)))
            .toList();
      } on Exception {
        sections = const [];
      }
    }
    return OpeningBalanceModel(
      id: map['id'] as String,
      farmId: map['farm_id'] as String,
      flockId: map['flock_id'] as String,
      createdAt: DateTime.parse(map['created_at'] as String),
      eggsProduced: map['eggs_produced'] as int? ?? 0,
      eggsDispatched: map['eggs_dispatched'] as int? ?? 0,
      feedConsumedKg: (map['feed_consumed_kg'] as num?)?.toDouble() ?? 0,
      initialBirds: map['initial_birds'] as int? ?? 0,
      mortalityCount: map['mortality_count'] as int? ?? 0,
      totalPayments: (map['total_payments'] as num?)?.toDouble() ?? 0,
      totalRevenues: (map['total_revenues'] as num?)?.toDouble() ?? 0,
      sections: sections,
      isAggregated: _readFlag(map['is_aggregated']),
      asOfDate: _readDate(map['as_of_date']),
    );
  }

  /// SQLite يخزّن المنطقي كـ 0/1، وقد يصل من نسخة احتياطية نصاً أو bool.
  static bool _readFlag(Object? raw) {
    if (raw == null) return false;
    if (raw is bool) return raw;
    if (raw is num) return raw != 0;
    final text = raw.toString().trim().toLowerCase();
    return text == '1' || text == 'true';
  }

  static DateTime? _readDate(Object? raw) {
    if (raw == null) return null;
    final text = raw.toString();
    if (text.isEmpty) return null;
    return DateTime.tryParse(text);
  }

  /// حمولة المزامنة المرسلة للخادم.
  ///
  /// `is_aggregated` و`as_of_date` **محليان فقط** عمداً: جدول
  /// `opening_balances` على الخادم لا يملك هذين العمودين، وقائمة الأعمدة
  /// المسموح بها في دالة المزامنة تُسقط أي مفتاح غير معروف بصمت. إرسالهما
  /// الآن لا يفعل شيئاً، وإضافتهما تتطلب ترحيلاً على الخادم (خارج نطاق هذه
  /// المرحلة). الأثر المقبول: العلم لا ينتقل بين الأجهزة، لكن الرصيد نفسه
  /// ينتقل. الحسابات الحرجة (الوضع التراكمي) لا تعتمد على العلم أصلاً، بل
  /// على وضع التقرير، فيبقى إجمالي البيض والنفوق صحيحاً على كل جهاز.
  static Map<String, dynamic> _syncPayload(OpeningBalanceModel balance) {
    return {
      'flock_id': balance.flockId,
      'eggs_produced': balance.eggsProduced,
      'eggs_dispatched': balance.eggsDispatched,
      'feed_consumed_kg': balance.feedConsumedKg,
      'initial_birds': balance.initialBirds,
      'mortality_count': balance.mortalityCount,
      'total_payments': balance.totalPayments,
      'total_revenues': balance.totalRevenues,
      'sections':
          jsonEncode(balance.sections.map((s) => s.toJson()).toList()),
    };
  }
}
