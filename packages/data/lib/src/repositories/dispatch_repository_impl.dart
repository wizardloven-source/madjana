import 'package:core/core.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import '../datasources/local/daos/customer_dao.dart';
import '../datasources/local/daos/dispatch_dao.dart';
import '../datasources/remote/supabase_dispatch_datasource.dart';

/// تنفيذ مستودع التخريج والزبائن
class DispatchRepositoryImpl implements DispatchRepository {
  final DispatchDao _localDao;
  final CustomerDao _customerDao;
  final SupabaseDispatchDatasource _remoteDatasource;

  DispatchRepositoryImpl({
    required DispatchDao localDao,
    required CustomerDao customerDao,
    required SupabaseDispatchDatasource remoteDatasource,
  })  : _localDao = localDao,
        _customerDao = customerDao,
        _remoteDatasource = remoteDatasource;

  @override
  Future<String> saveLocal(DispatchModel record) async {
    return _localDao.insert(record);
  }

  @override
  Future<String> addCustomer(CustomerModel customer) async {
    final localId = await _customerDao.insert(customer);
    try {
      await _remoteDatasource.insertCustomer(localId, customer);
      await _customerDao.updateSyncStatus(localId, SyncStatus.synced);
    } catch (e) {
      debugPrint('madjana: addCustomer remote insert offline: $e');
      // Offline-first: يبقى pend في طابور المزامنة ويرتفع لاحقاً تلقائياً
    }
    return localId;
  }

  @override
  Future<List<CustomerModel>> getCustomers(String farmId) async {
    // دمج "الكاش البعيد" مع "الصفوف المحلية غير المزامنة": أي زبون
    // أُنشئ محلياً ولم يصل للسحابة بعد (أو حُذف منه) يبقى ظاهراً
    // بدل أن يختفي بمجرد نجاح قراءة REST ترجع قائمة ناقصة.
    final List<CustomerModel> remote;
    try {
      remote = await _remoteDatasource.getCustomers(farmId);
      for (final customer in remote) {
        await _customerDao.upsertFromRemote(customer);
      }
    } catch (e) {
      debugPrint('madjana: getCustomers offline fallback: $e');
      // انقطاع اتصال: نعرض النسخة المحلية
      return _customerDao.getByFarm(farmId);
    }
    final local = await _customerDao.getByFarm(farmId);
    final remoteIds = remote.map((c) => c.id).whereType<String>().toSet();
    final merged = <CustomerModel>[
      ...remote,
      ...local.where((c) => c.id == null || !remoteIds.contains(c.id)),
    ];
    merged.sort((a, b) => a.name.compareTo(b.name));
    return merged;
  }

  @override
  Future<List<CustomerModel>> syncCustomersFromRemote(String farmId) async {
    final remote = await _remoteDatasource.getCustomers(farmId);
    for (final customer in remote) {
      await _customerDao.upsertFromRemote(customer);
    }
    return _customerDao.getByFarm(farmId);
  }

  @override
  Future<void> updateCustomer(CustomerModel customer) async {
    await _customerDao.update(customer);
    try {
      await _remoteDatasource.updateCustomer(customer);
    } catch (e) {
      debugPrint('madjana: updateCustomer remote offline: $e');
      // يبقى محلياً وينتظر المزامنة القادمة
      FailureReporter.instance.report(
        OperationFailure.offlineSaved('تعديل بيانات العميل', e),
      );
    }
  }

  @override
  Future<void> deleteCustomer(String id) async {
    await _customerDao.deleteById(id);
    try {
      await _remoteDatasource.deleteCustomer(id);
    } catch (e) {
      debugPrint('madjana: deleteCustomer remote offline: $e');
      // يبقى محذوفاً محلياً على الأقل
      FailureReporter.instance.report(
        OperationFailure.offlineOnly('حذف العميل من الخادم', e),
      );
    }
  }

  @override
  Future<bool> deleteLocalOnly(String id) => _localDao.deleteLocalOnly(id);

  @override
  Future<List<DispatchModel>> getAll({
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
  Future<void> syncPendingRecords() async {
    final pending = await _localDao.getPendingRecords();
    if (pending.isEmpty) return;

    final successIds = await _remoteDatasource.insertBatch(pending);
    for (final record in pending) {
      if (record.id == null) continue;
      await _localDao.updateSyncStatus(
        record.id!,
        successIds.successIds.contains(record.id)
            ? SyncStatus.synced
            : SyncStatus.failed,
      );
    }
  }

  @override
  Future<int> getPendingCount() => _localDao.countPending();
}
