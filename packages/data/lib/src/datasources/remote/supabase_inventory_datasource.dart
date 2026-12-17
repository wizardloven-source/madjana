import 'package:core/core.dart';
import 'supabase_api.dart';

/// ظ…طµط¯ط± ط¨ظٹط§ظ†ط§طھ ط§ظ„ظ…ط®ط²ظˆظ† ط¹ط¨ط± Supabase
class SupabaseInventoryDatasource {
  final SupabaseApi _api;

  SupabaseInventoryDatasource(this._api);

  Future<List<InventoryItemModel>> getItems(String farmId) async {
    final data = await _api
        .from('inventory_items')
        .select()
        .eq('farm_id', farmId)
        .order('name')
        .get();
    return (data)
        .map((e) =>
            InventoryItemModel.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  Future<Map<String, dynamic>> insertItem(InventoryItemModel item) async {
    return _api
        .from('inventory_items')
        .insert(item.toJson())
        .select()
        .single();
  }

  Future<void> updateItem(InventoryItemModel item) async {
    // الكمية لا تُرسَل هنا: غيّرها حارس `protect_inventory_quantity` على
    // الخادم (تتغيّر عبر triggers الإنتاج/التخريج/الشراء أو معاملات المخزون).
    // و`system_key` يديره الخادم. نحدّث فقط الحقول الوصفية.
    final json = item.toJson()
      ..remove('id')
      ..remove('quantity')
      ..remove('system_key');
    await _api.from('inventory_items').update(json).eq('id', item.id!).run();
  }

  Future<void> deleteItem(String id) async {
    await _api.from('inventory_items').delete().eq('id', id).run();
  }

  /// تسجيل حركة مخزون ذرّية: تعديل الرصيد + صفّ الدفتر في معاملة واحدة.
  ///
  /// كان التنفيذ السابق استدعاءين منفصلين عبر PostgREST: إدراج في
  /// `inventory_transactions` ثم `UPDATE inventory_items SET quantity`.
  /// والثاني **لا يمكن أن ينجح أبداً** لأن trigger `protect_inventory_quantity`
  /// يرفض تغيير `quantity` ما لم يُضبط `app.allow_inventory_update='on'`،
  /// وهو ما لا يملك العميل صلاحية فعله. النتيجة كانت صفّ دفتر بلا مقابل في
  /// الرصيد ⇒ انحراف دائم بين الدفتر والكمية، فوق انعدام الذرّية.
  ///
  /// الآن كلاهما داخل `apply_inventory_transaction` بصلاحية SECURITY DEFINER:
  /// تقفل الصف، تتحقّق من صلاحية المزرعة، ترفض الرصيد السالب برسالة عربية،
  /// تضبط الـGUC محلياً، تحدّث الكمية، ثم تكتب الحركة — أو تفشل الكل.
  ///
  /// لا تُقبل الكمية الجديدة من العميل: كانت تُمرَّر سابقاً كـ`newQuantity`
  /// محسوبة من كاش محلي قد يكون قديماً، فيمكن أن تدهس رصيداً أحدث على الخادم
  /// (سباق تحديث). الخادم يحسبها الآن من القيمة المقيَّدة داخل المعاملة.
  Future<void> insertTransaction(InventoryTransactionModel tx) async {
    await _api.rpc('apply_inventory_transaction', params: {
      'p_item_id': tx.itemId,
      'p_is_input': tx.isInput,
      'p_quantity': tx.quantity,
      'p_note': tx.note,
      'p_user_id': tx.userId,
    });
  }

  Future<List<InventoryTransactionModel>> getTransactions(String itemId) async {
    final data = await _api
        .from('inventory_transactions')
        .select()
        .eq('item_id', itemId)
        .order('date')
        .get();
    return (data)
        .map((e) => InventoryTransactionModel.fromJson(
            Map<String, dynamic>.from(e as Map)))
        .toList();
  }
}