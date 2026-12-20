import 'package:core/core.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import '../datasources/local/daos/egg_production_dao.dart';
import '../datasources/remote/supabase_egg_datasource.dart';

/// تنفيذ مستودع إنتاج البيض
/// 
/// الآلية (Offline-first):
/// 1. الحفظ دائماً في SQLite أولاً
/// 2. وضع sync_status = pending
/// 3. SyncEngine يرفعها لاحقاً
///
/// **قيد معروف — رصيد الصحون:**
/// حفظ الإنتاج هنا لا يحرّك `trays_filled`/`trays_empty` في `inventory_items`
/// المحلي، رغم أن الإنتاج يستهلك صحوناً فارغة ويملأ أخرى. السبب أن هذه
/// الحركة يملكها الخادم عبر مشغّل
/// `trays_on_production_change` في
/// `supabase/migrations/20261003002900_inventory_trays_tracking.sql`،
/// والعميل لا يرسل `quantity` لعناصر النظام إطلاقاً.
///
/// محاكاة الحركة محلياً كانت ستُطبَّق مرتين عند المزامنة (مرة من هنا ومرة
/// من المشغّل)، فيختلف رصيد الصحون بين الأجهزة بلا أي رسالة خطأ. التفصيل
/// الكامل في تعليق `local_database.dart` عند ترحيل v31.
class EggProductionRepositoryImpl implements EggProductionRepository {
  final EggProductionDao _localDao;
  final SupabaseEggDatasource _remoteDatasource;

  EggProductionRepositoryImpl({
    required EggProductionDao localDao,
    required SupabaseEggDatasource remoteDatasource,
  })  : _localDao = localDao,
        _remoteDatasource = remoteDatasource;

  @override
  Future<void> saveLocal(EggProductionModel record) async {
    // الحفظ محلياً فقط (المزامنة تتم عبر SyncEngine).
    // لا مسّ لرصيد الصحون هنا — الخادم مصدر الحقيقة (انظر تعليق الصنف).
    await _localDao.insert(record);
  }

  @override
  Future<List<EggProductionModel>> getTodayRecords(String farmId) {
    return _localDao.getTodayRecords(farmId);
  }

  @override
  Future<EggProductionModel?> getRecordByDate(String farmId, DateTime date) {
    return _localDao.getByDate(farmId, date);
  }

  @override
  Future<EggProductionModel?> getExactRecord({
    required String farmId,
    required String flockId,
    required DateTime date,
    int? sectionNo,
  }) {
    return _localDao.getExactRecord(
      farmId: farmId,
      flockId: flockId,
      date: date,
      sectionNo: sectionNo,
    );
  }

  @override
  Future<void> syncPendingRecords() async {
    final pending = await _localDao.getPendingRecords();
    if (pending.isEmpty) return;

    final result = await _remoteDatasource.insertBatch(pending);

    // تحديث حالة كل سجل
    for (final record in pending) {
      if (record.id == null) continue;
      if (result.successIds.contains(record.id)) {
        await _localDao.updateSyncStatus(record.id!, SyncStatus.synced);
      } else {
        await _localDao.updateSyncStatus(record.id!, SyncStatus.failed);
      }
    }
  }

  @override
  Future<List<EggProductionModel>> getAllRecords({
    String? farmId,
    DateTime? fromDate,
    DateTime? toDate,
  }) {
    return _localDao.getAll(
      farmId: farmId,
      fromDate: fromDate,
      toDate: toDate,
    );
  }

  @override
  Future<void> deleteRecord(String id) async {
    await _localDao.delete(id);
    try {
      await _remoteDatasource.delete(id);
    } catch (e) {
      debugPrint('madjana: egg delete remote offline: $e');
      // سيتم مزامنتها لاحقاً — لكن المستخدم يجب أن يعرف أن الحذف لم يصل بعد.
      FailureReporter.instance.report(
        OperationFailure.offlineOnly('حذف سجل إنتاج البيض من الخادم', e),
      );
    }
  }

  /// عدد السجلات المعلقة (لـ UI)
  Future<int> getPendingCount() => _localDao.countPending();
}
