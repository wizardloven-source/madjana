import 'package:core/core.dart';
import 'supabase_api.dart';

/// مصدر بيانات التخريج عبر Supabase
class SupabaseDispatchDatasource {
  final SupabaseApi _api;

  SupabaseDispatchDatasource(this._api);

  Future<String> insert(DispatchModel record) async {
    final data = await _api
        .from('egg_dispatch')
        .insert(record.toJson())
        .select(['id'])
        .single();

    return data['id'] as String;
  }

  /// رفع مجموعة سجلات
  Future<BatchUploadResult> insertBatch(List<DispatchModel> records) async {
    final successIds = <String>[];
    final failedIds = <String>[];
    for (final r in records) {
      try {
        final id = await insert(r);
        successIds.add(r.id ?? id);
      } on Exception {
        failedIds.add(r.id ?? '');
      }
    }
    return BatchUploadResult(successIds: successIds, failedIds: failedIds);
  }

  /// إضافة/تحديث زبون (UPSERT بنفس المعرّف المحلي حتى تتطابق المزامنة)
  Future<void> insertCustomer(String id, CustomerModel customer) async {
    final payload = customer.toJson()..['id'] = id;
    await _api
        .from('customers')
        .upsert(payload, onConflict: 'id')
        .run();
  }

  /// تعديل بيانات زبون في السحابة
  Future<void> updateCustomer(CustomerModel customer) async {
    final id = customer.id;
    if (id == null) return;
    await _api
        .from('customers')
        .update({
          'name': customer.name,
          'phone': customer.phone,
          'notes': customer.notes,
          'is_global': customer.isGlobal,
        })
        .eq('id', id)
        .run();
  }

  /// حذف زبون من السحابة
  Future<void> deleteCustomer(String id) async {
    await _api.from('customers').delete().eq('id', id).run();
  }

  /// جلب الزبائن
  ///
  /// نطبق فلتراً ذكياً: نجلب زبائن المزرعة المحددة + الزبائن العامة (is_global).
  /// هذا يمنع تسريب بيانات المزارع الأخرى حتى لو سمحت سياسات RLS بذلك.
  Future<List<CustomerModel>> getCustomers(String farmId) async {
    final data = await _api
        .from('customers')
        .select()
        .or('farm_id.eq.$farmId,is_global.eq.true') // ✅ الفلتر الذكي
        .order('name')
        .get();

    return (data)
        .map((e) => CustomerModel.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }
}