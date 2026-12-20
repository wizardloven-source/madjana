import 'package:core/core.dart';
import 'supabase_api.dart';

/// مصدر بيانات المزرعة عبر Supabase
class SupabaseFarmDatasource {
  final SupabaseApi _api;

  SupabaseFarmDatasource(this._api);

  Future<FarmModel> getFarm(String farmId) async {
    final data = await _api.from('farms').select().eq('id', farmId).maybeSingle();
    if (data == null) throw StateError('المزرعة غير موجودة');
    return FarmModel.fromJson(Map<String, dynamic>.from(data as Map));
  }

  Future<void> update(FarmModel farm) async {
    final json = farm.toJson()..remove('id');
    await _api.from('farms').update(json).eq('id', farm.id).run();
  }
}