import 'package:core/core.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:uuid/uuid.dart';
import '../datasources/local/daos/inventory_dao.dart';
import '../datasources/remote/remote_error_classifier.dart';
import '../datasources/remote/supabase_inventory_datasource.dart';

/// تنفيذ مستودع المخزون - للمدير فقط
///
/// القراءة: من الخادم مع تحديث الكاش المحلي، والرجوع للمحلي عند انقطاع الاتصال.
/// التعديل: يتطلب اتصالاً بالإنترنت.
class InventoryRepositoryImpl implements InventoryRepository {
  final InventoryDao _localDao;
  final SupabaseInventoryDatasource _remoteDatasource;
  static const _uuid = Uuid();

  InventoryRepositoryImpl({
    required InventoryDao localDao,
    required SupabaseInventoryDatasource remoteDatasource,
  })  : _localDao = localDao,
        _remoteDatasource = remoteDatasource;

  @override
  Future<List<InventoryItemModel>> getItems(String farmId) async {
    try {
      final items = await _remoteDatasource.getItems(farmId);
      for (final item in items) {
        if (item.id != null) {
          await _localDao.saveItem(item);
        }
      }
      return items;
    } catch (e) {
      debugPrint('madjana: inventory getItems fallback: $e');
      return _localDao.getItems(farmId);
    }
  }

  /// يُصنّف فشلاً بعيداً ويُبلّغ عنه بالنوع الصحيح.
  ///
  /// انقطاع ⇒ `offlineSaved`/`offlineOnly` (العملية باقية وتُزامَن لاحقاً).
  /// رفض خادم ⇒ `OperationFailure.rejected` بالسبب العربي الحقيقي، لأن
  /// إعادة المحاولة العمياء لن تنجح ويجب أن يعرف المستخدم ليصحّح.
  void _reportRemoteFailure(String action, Object e, {required bool savedLocally}) {
    if (RemoteErrorClassifier.isServerRejection(e)) {
      FailureReporter.instance.report(
        OperationFailure.rejected(action, RemoteErrorClassifier.reasonOf(e), e),
      );
      return;
    }
    FailureReporter.instance.report(
      savedLocally
          ? OperationFailure.offlineSaved(action, e)
          : OperationFailure.offlineOnly(action, e),
    );
  }

  @override
  Future<void> saveItem(InventoryItemModel item) async {
    final localId = item.id ?? _uuid.v4();
    final normalized = item.id == null ? item.copyWith(id: localId) : item;

    // تحديد insert/update حسب وجود العنصر محلياً (وليس حسب وجود id،
    // لأن العنصر الجديد المولَّد id يجب أن يُدرَج لا يُحدَّث).
    final exists = await _localDao.getById(normalized.id!) != null;

    await _localDao.saveItem(normalized);
    try {
      if (exists) {
        await _remoteDatasource.updateItem(normalized);
      } else {
        // يرسل نفس الـ ID إلى الخادم لمنع التكرار
        await _remoteDatasource.insertItem(normalized);
      }
    } catch (e) {
      debugPrint('madjana: inventory remote save failed: $e');
      // Offline: saved locally, will sync later. Rejection: surfaced as-is.
      _reportRemoteFailure('حفظ صنف المخزون', e, savedLocally: true);
    }
  }

  @override
  Future<void> deleteItem(String id) async {
    await _localDao.deleteItem(id);
    try {
      await _remoteDatasource.deleteItem(id);
    } catch (e) {
      debugPrint('madjana: inventory remote delete failed: $e');
      // Offline: deleted locally. Rejection: the server row still exists.
      _reportRemoteFailure('حذف صنف المخزون من الخادم', e, savedLocally: false);
    }
  }

  @override
  Future<InventoryItemModel> adjustStock({
    required String itemId,
    required bool isInput,
    required double quantity,
    String? note,
  }) async {
    final current = await _localDao.getById(itemId);
    if (current == null) {
      throw Exception('العنصر غير موجود');
    }

    final newQuantity =
        isInput ? current.quantity + quantity : current.quantity - quantity;
    if (!isInput && newQuantity < 0) {
      throw Exception('الكمية المطلوبة أكبر من المتوفر');
    }

    final tx = InventoryTransactionModel(
      id: _uuid.v4(),
      itemId: itemId,
      date: DateTime.now(),
      isInput: isInput,
      quantity: quantity,
      note: note,
    );

    final result =
        current.copyWith(quantity: newQuantity, notes: note ?? current.notes);
    await _localDao.saveItem(result);
    await _localDao.insertTransaction(tx);

    try {
      await _remoteDatasource.insertTransaction(tx);
    } catch (e) {
      debugPrint('madjana: inventory remote txn failed: $e');

      if (RemoteErrorClassifier.isServerRejection(e)) {
        // رفض الخادم: الرصيد لم يتغيّر عنده ولا الحركة سُجّلت. نتراجع عن
        // الكتابة المحلية المتفائلة كي لا يعرض العميل رصيداً غير موجود،
        // ثم نرمي الاستثناء كي تُظهره الشاشة (حوار المخزون يعرض `_error`).
        await _localDao.restoreQuantity(itemId, current.quantity);
        await _localDao.deleteTransaction(tx.id!);
        throw StateError(
          RemoteErrorClassifier.reasonOf(e) ?? 'رفض الخادم تسجيل حركة المخزون',
        );
      }

      // انقطاع: الكمية والحركة محفوظتان محلياً وتُزامَنان لاحقاً.
      FailureReporter.instance.report(
        OperationFailure.offlineSaved('تسجيل حركة المخزون', e),
      );
    }

    return result;
  }

  @override
  Future<List<InventoryTransactionModel>> getTransactions(String itemId) async {
    try {
      return await _remoteDatasource.getTransactions(itemId);
    } catch (e) {
      debugPrint('madjana: inventory getTransactions fallback: $e');
      return _localDao.getTransactions(itemId);
    }
  }

  @override
  Future<List<InventoryItemModel>> getEquipmentForFlock(String flockId) async {
    // الترشيح محلي فقط: `flock_id` عمود مرجع محلي، والمسار العادي
    // (sync) هو ما يجلب الأعمدة الجديدة من الخادم. الاستدعاء الفوري للسحابة
    // هنا كان سيُظهر قائمة فارغة على أي عميل لم تُطبَّق عليه الترحيلات بعد.
    return _localDao.getByFlock(flockId);
  }

  @override
  Future<void> assignToFlock(String itemId, String? flockId) async {
    await _localDao.setFlock(itemId, flockId);
  }
}
