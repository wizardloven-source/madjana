import 'dart:io';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';
import 'package:core/core.dart';
import 'package:data/data.dart';
import '../../../core/providers.dart';

/// نتيجة حفظ النفوق
class MortalitySaveResult {
  final bool success;
  final String? error;
  final bool highMortalityWarning;
  final double mortalityPercentage;

  /// ═══ PHASE 3 ═══
  /// `true` عندما كانت هناك صورة ولم يُرفع منها شيء.
  /// الحفظ حينها **نجح** (السجل محفوظ محلياً) لكن بلا صورة على الخادم،
  /// وكانت الشاشة تُظهر «تم الحفظ بنجاح» فقط فيظنّ العامل أن الصورة وصلت.
  final bool imageUploadFailed;

  /// رابط الصورة البعيد إن نجح رفعها — ليتيح إعادة المحاولة أو العرض.
  final String? imageUrl;

  const MortalitySaveResult._({
    required this.success,
    this.error,
    this.highMortalityWarning = false,
    this.mortalityPercentage = 0,
    this.imageUploadFailed = false,
    this.imageUrl,
  });

  /// عدد الصور التي فشل رفعها في نتائج متعددة.
  static int failedImageCount(Iterable<MortalitySaveResult> results) =>
      results.where((r) => r.imageUploadFailed).length;

  factory MortalitySaveResult.success({
    bool highMortalityWarning = false,
    double mortalityPercentage = 0,
    bool imageUploadFailed = false,
    String? imageUrl,
  }) {
    return MortalitySaveResult._(
      success: true,
      highMortalityWarning: highMortalityWarning,
      mortalityPercentage: mortalityPercentage,
      imageUploadFailed: imageUploadFailed,
      imageUrl: imageUrl,
    );
  }

  const MortalitySaveResult.failure(String error)
      : this._(success: false, error: error);
}

/// Provider للنفوق
class MortalityNotifier extends StateNotifier<bool> {
  final MortalityRepository _repository;
  final SaveMortalityUseCase _saveUseCase;

  MortalityNotifier({
    required MortalityRepository repository,
    required SaveMortalityUseCase saveUseCase,
  })  : _repository = repository,
        _saveUseCase = saveUseCase,
        super(false);

  /// ═══ PHASE 3 — حفظ سجل نفوق مع صورته ═══
  ///
  /// ما كان يحدث قبل الإصلاح:
  /// 1. الشاشة تضع `_imageFile.path` في `imageUrl` (مسار ملف على الجهاز).
  /// 2. `uploadImage` يُستدعى بمعرّف فارغ (`record.id ?? ''`) لأن المعرّف
  ///    يُولَّد داخل DAO بعد الرفع ⇒ مسار تخزين فيه فجوة
  ///    (`farms/<farm>/mortality//<file>`).
  /// 3. `copyWith(imageUrl: null)` لا يمسح شيئاً (كل الحقول `?? this.x`)،
  ///    فيبقى مسار الجهاز في السجل عند فشل الرفع.
  /// 4. الحمولة المرسلة للخادم لا تحتوي `image_url` أصلاً.
  /// 5. فشل الرفع يُبلَّغ عنه في السجلات فقط، والشاشة تقول «تم الحفظ بنجاح».
  ///
  /// بعد الإصلاح: معرّف السجل يُولَّد **قبل** الرفع، فمسار التخزين يحمل
  /// المعرّف الصحيح، والرابط يصل في نفس حمولة INSERT. وإن فشل الرفع يُحفظ
  /// السجل بلا صورة **ويُسجَّل المسار المحلي** لإعادة المحاولة لاحقاً.
  Future<MortalitySaveResult> save(
    MortalityModel record, {
    File? imageFile,
  }) async {
    // المعرّف قبل الرفع: يوحّد مسار التخزين مع معرّف الصفّ.
    var toSave = record.id == null
        ? record.copyWith(id: const Uuid().v4())
        : record;

    // مسار ملف محلي في `imageUrl` (كانت الشاشة تضعه) لا يُرسل للخادم.
    final preexistingUrl = toSave.imageUrl;
    if (preexistingUrl != null && !_looksRemote(preexistingUrl)) {
      toSave = toSave.copyWith(clearImage: true);
    }

    String? uploadedUrl;
    var imageUploadFailed = false;
    if (imageFile != null) {
      uploadedUrl = await _repository.uploadImage(
        imageFile,
        toSave.id!,
        farmId: toSave.farmId,
      );
      if (uploadedUrl == null) {
        imageUploadFailed = true;
      } else {
        toSave = toSave.copyWith(imageUrl: uploadedUrl);
      }
    }

    final result = await _saveUseCase.call(toSave);
    if (!result.success) {
      return MortalitySaveResult.failure(result.error ?? 'فشل الحفظ');
    }

    // فشل الرفع: نحفظ مسار الملف محلياً كي لا تُفقد الصورة نهائياً،
    // فيمكن إعادة المحاولة عندما تعود الشبكة أو من زر في الشاشة.
    if (imageUploadFailed && imageFile != null) {
      final repo = _repository;
      if (repo is MortalityRepositoryImpl) {
        try {
          await repo.markImagePending(toSave.id!, imageFile.path);
        } catch (e) {
          debugPrint('madjana: mortality markImagePending failed: $e');
        }
      }
    }

    return MortalitySaveResult.success(
      highMortalityWarning: result.highMortalityWarning,
      mortalityPercentage: result.mortalityPercentage,
      imageUploadFailed: imageUploadFailed,
      imageUrl: uploadedUrl,
    );
  }

  /// ═══ PHASE 3 ═══
  /// إعادة محاولة رفع الصور التي فشل رفعها سابقاً.
  ///
  /// لكل سجل مسار محلي محفوظ، نحاول الرفع مرة أخرى؛ عند النجاح يُثبَّت
  /// الرابط في الصفّ المحلي وتُدرج عملية UPDATE في طابور المزامنة، فيصل
  /// الرابط إلى الخادم بدل أن يبقى `image_url` فارغاً للأبد.
  ///
  /// تُعيد عدد الصور التي نجح رفعها.
  Future<int> retryPendingImages() async {
    final repo = _repository;
    if (repo is! MortalityRepositoryImpl) return 0;

    List<Map<String, String>> pending;
    try {
      pending = await repo.getPendingImageUploads();
    } catch (e) {
      debugPrint('madjana: mortality pending images read failed: $e');
      return 0;
    }
    if (pending.isEmpty) return 0;

    var recovered = 0;
    for (final row in pending) {
      final id = row['id'];
      final path = row['path'];
      final farmId = row['farm_id'];
      if (id == null || path == null || farmId == null) continue;
      try {
        final url = await repo.uploadImage(File(path), id, farmId: farmId);
        if (url == null) continue;
        final attached = await repo.attachImageUrl(id, url);
        if (attached) recovered++;
      } catch (e) {
        debugPrint('madjana: mortality image retry failed for $id: $e');
      }
    }
    return recovered;
  }

  /// عدد الصور المعلّقة (فشل رفعها ولم تُستَرجع بعد).
  Future<int> pendingImageCount() async {
    final repo = _repository;
    if (repo is! MortalityRepositoryImpl) return 0;
    try {
      final rows = await repo.getPendingImageUploads();
      return rows.length;
    } catch (e) {
      debugPrint('madjana: mortality pending image count failed: $e');
      return 0;
    }
  }

  static bool _looksRemote(String value) =>
      value.startsWith('http://') || value.startsWith('https://');

  Future<List<MortalityModel>> getRecords({
    String? farmId,
    DateTime? fromDate,
    DateTime? toDate,
  }) {
    return _repository.getAllRecords(
      farmId: farmId,
      fromDate: fromDate,
      toDate: toDate,
    );
  }

  Future<void> deleteRecord(String id) {
    return _repository.deleteRecord(id);
  }
}

final mortalityProvider = StateNotifierProvider<MortalityNotifier, bool>((ref) {
  return MortalityNotifier(
    repository: ref.watch(mortalityRepositoryProvider),
    saveUseCase: SaveMortalityUseCase(ref.watch(mortalityRepositoryProvider)),
  );
});
