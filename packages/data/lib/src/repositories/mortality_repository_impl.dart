import 'dart:io';
import 'package:core/core.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import '../datasources/local/daos/mortality_dao.dart';
import '../datasources/remote/supabase_mortality_datasource.dart';

/// تنفيذ مستودع النفوق
class MortalityRepositoryImpl implements MortalityRepository {
  final MortalityDao _localDao;
  final SupabaseMortalityDatasource _remoteDatasource;

  MortalityRepositoryImpl({
    required MortalityDao localDao,
    required SupabaseMortalityDatasource remoteDatasource,
  })  : _localDao = localDao,
        _remoteDatasource = remoteDatasource;

  @override
  Future<void> saveLocal(MortalityModel record) async {
    await _localDao.insert(record);
  }

  /// ═══ PHASE 3 ═══
  /// مثل `saveLocal` لكنه يُعيد معرّف الصفّ المحلي.
  ///
  /// لماذا دالة منفصلة بدل تعديل `saveLocal`؟ لأن `MortalityRepository`
  /// واجهة مجرّدة مثبّتة في `mortality_regression_test.dart` التي تعرّف
  /// تنفيذاً وهمياً بتوقيع `Future<void> saveLocal(...)`. تغيير التوقيع
  /// يكسر ذلك الملف، وهو خارج نطاق التعديل. فالمعرّف يُتاح عبر دالة إضافية
  /// على التنفيذ الملموس فقط (مثل `uploadImage` و`syncPendingRecords`
  /// تماماً — كلتاهما بلا `@override`).
  Future<String> saveLocalWithId(MortalityModel record) {
    return _localDao.insert(record);
  }

  @override
  Future<int> getFlockCurrentCount(String flockId) {
    return _localDao.getFlockCurrentCount(flockId);
  }

  @override
  Future<List<MortalityModel>> getTodayRecords(String farmId) {
    return _localDao.getTodayRecords(farmId);
  }

  @override
  Future<List<MortalityModel>> getAllRecords({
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

  /// رفع صورة إلى السحابة
  Future<String?> uploadImage(File imageFile, String recordId,
      {required String farmId}) async {
    try {
      return await _remoteDatasource.uploadImage(imageFile, recordId, farmId);
    } catch (e) {
      debugPrint('madjana: mortality uploadImage failed: $e');
      // في حالة فشل الرفع، نكمل بدون صورة (Offline-first)
      // لكن الصورة تُفقد فعلاً (لا طابور رفع لها)، فيجب أن يعرف المستخدم ذلك
      // بدل أن يظنّ أن الصورة محفوظة.
      FailureReporter.instance.report(
        OperationFailure(
          OperationFailure.codeOffline,
          'تعذّر رفع صورة النافق — حُفظ السجل بدون صورة.',
          e,
        ),
      );
      return null;
    }
  }

  /// ═══ PHASE 3 ═══
  /// تسجيل رابط صورة رُفع بنجاح على سجل محفوظ مسبقاً (إعادة محاولة لاحقة).
  /// يحدّث الصفّ محلياً ويُدرج عملية UPDATE في طابور المزامنة.
  Future<bool> attachImageUrl(String recordId, String imageUrl) {
    return _localDao.updateImageUrl(recordId, imageUrl);
  }

  /// ═══ PHASE 3 ═══
  /// يحفظ مسار الصورة المحلية عند فشل الرفع، فتُعاد المحاولة لاحقاً بدل
  /// فقدان الصورة. مسار محلي فقط — لا يُرسل إلى الخادم.
  Future<void> markImagePending(String recordId, String localPath) {
    return _localDao.setPendingImagePath(recordId, localPath);
  }

  /// ═══ PHASE 3 ═══
  /// الصور التي فشل رفعها وتنتظر إعادة المحاولة.
  Future<List<Map<String, String>>> getPendingImageUploads() {
    return _localDao.getPendingImageUploads();
  }

  /// مزامنة السجلات المعلقة
  Future<void> syncPendingRecords() async {
    final pending = await _localDao.getPendingRecords();
    if (pending.isEmpty) return;

    final successIds = await _remoteDatasource.insertBatch(pending);

    for (final record in pending) {
      if (record.id == null) continue;
      if (successIds.successIds.contains(record.id)) {
        await _localDao.updateSyncStatus(record.id!, SyncStatus.synced);
      } else {
        await _localDao.updateSyncStatus(record.id!, SyncStatus.failed);
      }
    }
  }

  @override
  Future<void> deleteRecord(String id) async {
    await _localDao.delete(id);
    try {
      await _remoteDatasource.delete(id);
    } catch (e) {
      debugPrint('madjana: mortality delete remote offline: $e');
      // سيتم مزامنتها لاحقاً
      FailureReporter.instance.report(
        OperationFailure.offlineOnly('حذف سجل النافق من الخادم', e),
      );
    }
  }
}
