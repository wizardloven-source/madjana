import 'package:core/core.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:uuid/uuid.dart';
import '../local_database.dart';

/// DAO للمخزون (عناصر + حركات) - للمدير فقط
class InventoryDao {
  static const String _itemsTable = 'inventory_items';
  static const String _transactionsTable = 'inventory_transactions';
  static const _uuid = Uuid();

  /// حفظ عنصر مخزون (إدخال أو تحديث)
  Future<void> saveItem(InventoryItemModel item) async {
    final db = await LocalDatabase.database;
    final id = item.id ?? _uuid.v4();
    final now = DateTime.now().toIso8601String();

    final values = <String, dynamic>{
      'id': id,
      'farm_id': item.farmId,
      'name': item.name,
      'unit': item.unit.name,
      'quantity': item.quantity,
      'low_stock_threshold': item.lowStockThreshold,
      'notes': item.notes,
      'flock_id': item.flockId,
      'system_key': item.systemKey,
      'updated_at': now,
    };

    final exists = await db.query(
      _itemsTable,
      columns: ['id'],
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (exists.isEmpty) {
      await db.insert(_itemsTable, values);
      await LocalDatabase.enqueueChange(
        tableName: _itemsTable,
        recordId: id,
        action: 'INSERT',
        farmId: item.farmId,
        payload: {
          'name': item.name,
          'unit': item.unit.name,
          'quantity': item.quantity,
          'low_stock_threshold': item.lowStockThreshold,
          'notes': item.notes,
          'flock_id': item.flockId,
        },
      );
    } else {
      final existingRow = await db.query(
        _itemsTable,
        columns: ['version'],
        where: 'id = ?',
        whereArgs: [id],
        limit: 1,
      );
      final ver = existingRow.isNotEmpty
          ? (existingRow.first['version'] as int?) ?? 1
          : 1;
      await db.update(_itemsTable, values, where: 'id = ?', whereArgs: [id]);
      await LocalDatabase.enqueueChange(
        tableName: _itemsTable,
        recordId: id,
        action: 'UPDATE',
        previousVersion: ver,
        farmId: item.farmId,
        payload: {
          'name': item.name,
          'unit': item.unit.name,
          'quantity': item.quantity,
          'low_stock_threshold': item.lowStockThreshold,
          'notes': item.notes,
          'flock_id': item.flockId,
        },
      );
    }
  }

  /// الحصول على عناصر المخزون لمزرعة معينة
  Future<List<InventoryItemModel>> getItems(String farmId) async {
    final db = await LocalDatabase.database;
    final maps = await db.query(
      _itemsTable,
      where: 'farm_id = ?',
      whereArgs: [farmId],
      orderBy: 'name ASC',
    );
    return maps.map(_fromMap).toList();
  }

  /// عدة قطيع معيّن. مرجع فقط — الكمية في [getItems] تبقى إجمالية للمزرعة،
  /// فمجموع ما هنا قد يفوق المخزون إن أُسند الصنف لأكثر من قطيع.
  Future<List<InventoryItemModel>> getByFlock(String flockId) async {
    final db = await LocalDatabase.database;
    final maps = await db.query(
      _itemsTable,
      where: 'flock_id = ?',
      whereArgs: [flockId],
      orderBy: 'name ASC',
    );
    return maps.map(_fromMap).toList();
  }

  /// الصنف مرتبط بقطيع واحد على الأكثر. تُستخدم للربط والفك.
  Future<void> setFlock(String itemId, String? flockId) async {
    final db = await LocalDatabase.database;
    final rows = await db.query(
      _itemsTable,
      columns: ['version'],
      where: 'id = ?',
      whereArgs: [itemId],
      limit: 1,
    );
    if (rows.isEmpty) return;
    final ver = (rows.first['version'] as int?) ?? 1;
    await db.update(
      _itemsTable,
      {
        'flock_id': flockId,
        'updated_at': DateTime.now().toIso8601String(),
      },
      where: 'id = ?',
      whereArgs: [itemId],
    );
    await LocalDatabase.enqueueChange(
      tableName: _itemsTable,
      recordId: itemId,
      action: 'UPDATE',
      previousVersion: ver,
      payload: {'flock_id': flockId},
    );
  }

  /// الحصول على عنصر حسب المعرّف
  Future<InventoryItemModel?> getById(String id) async {
    final db = await LocalDatabase.database;
    final maps = await db.query(
      _itemsTable,
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (maps.isEmpty) return null;
    return _fromMap(maps.first);
  }

  /// حذف عنصر مخزون
  Future<void> deleteItem(String id) async {
    final db = await LocalDatabase.database;
    final existing = await db.query(
      _itemsTable,
      columns: ['version'],
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    final ver =
        existing.isNotEmpty ? (existing.first['version'] as int?) ?? 1 : 1;
    await db.delete(_itemsTable, where: 'id = ?', whereArgs: [id]);
    await LocalDatabase.enqueueChange(
      tableName: _itemsTable,
      recordId: id,
      action: 'DELETE',
      previousVersion: ver,
      payload: {'id': id},
    );
  }

  /// حركات عنصر مخزون معيّن
  Future<List<InventoryTransactionModel>> getTransactions(String itemId) async {
    final db = await LocalDatabase.database;
    final maps = await db.query(
      _transactionsTable,
      where: 'item_id = ?',
      whereArgs: [itemId],
      orderBy: 'date ASC',
    );
    return maps
        .map((m) => InventoryTransactionModel.fromJson({
              'id': m['id'],
              'item_id': m['item_id'],
              'date': m['date'],
              'type': m['type'],
              'quantity': m['quantity'],
              'note': m['note'],
              'user_id': m['user_id'],
            }))
        .toList();
  }

  /// إضافة حركة مخزون محلياً
  Future<void> insertTransaction(InventoryTransactionModel transaction) async {
    final db = await LocalDatabase.database;
    final id = transaction.id ?? _uuid.v4();
    await db.insert(_transactionsTable, {
      'id': id,
      'item_id': transaction.itemId,
      'date': transaction.date.toIso8601String(),
      'type': transaction.isInput ? 'in' : 'out',
      'quantity': transaction.quantity,
      'note': transaction.note,
      'user_id': transaction.userId,
    });
    await LocalDatabase.enqueueChange(
      tableName: _transactionsTable,
      recordId: id,
      action: 'INSERT',
      payload: {
        'item_id': transaction.itemId,
        'date': transaction.date.toIso8601String(),
        'type': transaction.isInput ? 'in' : 'out',
        'quantity': transaction.quantity,
        'note': transaction.note,
        'user_id': transaction.userId,
      },
    );
  }

  /// تراجع عن حركة أُدرجت محلياً ثم رفضها الخادم.
  ///
  /// يُستخدم في مسار الرفض فقط (FIX-3): الكمية رُجِّعت إلى قيمتها السابقة
  /// عبر [restoreQuantity]، فيجب إزالة الحركة وصفّها من طابور المزامنة كي
  /// لا يُرسَل INSERT لدَفتر لم يتغيّر رصيده على الخادم.
  ///
  /// لا يرمي: فشل التنظيف لا يجوز أن يحجب رسالة الرفض الأصلية.
  Future<void> deleteTransaction(String transactionId) async {
    try {
      final db = await LocalDatabase.database;
      await db.delete(
        _transactionsTable,
        where: 'id = ?',
        whereArgs: [transactionId],
      );
      await db.delete(
        'sync_queue',
        where: "table_name = ? AND record_id = ? AND status = 'pending'",
        whereArgs: [_transactionsTable, transactionId],
      );
    } on Object catch (e) {
      // تجاهل: الحركة المحلية بقيت، لكن رسالة الرفض ستظهر للمستخدم.
      debugPrint('madjana: inventory txn rollback failed: $e');
    }
  }

  /// يُرجع كمية صنف إلى قيمتها السابقة بلا تسجيل تغيير للمزامنة.
  ///
  /// يُستخدم للتراجع عن كتابة متفائلة رفضها الخادم (FIX-3). لا يجوز أن
  /// يمرّ عبر [saveItem] لأن ذاك يُدرج UPDATE في `sync_queue`، فيُرسَل
  /// للخادم رصيد قديم لا معنى له ويعود تحدياً لاحقاً.
  ///
  /// لا يرمي: التراجع أفضل جهد، وفشله لا يجوز أن يحجب رسالة الرفض.
  Future<void> restoreQuantity(String itemId, double quantity) async {
    try {
      final db = await LocalDatabase.database;
      await db.update(
        _itemsTable,
        {'quantity': quantity},
        where: 'id = ?',
        whereArgs: [itemId],
      );
    } on Object catch (e) {
      // تجاهل: الشاشة ستُعيد القراءة من الخادم عند أول مزامنة ناجحة.
      debugPrint('madjana: inventory quantity restore failed: $e');
    }
  }

  InventoryItemModel _fromMap(Map<String, dynamic> map) {
    return InventoryItemModel(
      id: map['id'] as String,
      farmId: map['farm_id'] as String,
      name: map['name'] as String,
      unit: InventoryUnit.values.firstWhere(
        (e) => e.name == map['unit'],
        orElse: () => InventoryUnit.piece,
      ),
      quantity: (map['quantity'] as num?)?.toDouble() ?? 0,
      lowStockThreshold: (map['low_stock_threshold'] as num?)?.toDouble() ?? 5,
      notes: map['notes'] as String?,
      flockId: map['flock_id'] as String?,
      systemKey: map['system_key'] as String?,
      updatedAt: map['updated_at'] != null
          ? DateTime.tryParse(map['updated_at'] as String)
          : null,
    );
  }
}
