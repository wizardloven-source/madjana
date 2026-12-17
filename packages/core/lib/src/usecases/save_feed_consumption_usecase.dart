import 'package:core/core.dart';
import 'package:core/src/models/domain_failure.dart';

/// حالة استخدام: حفظ استهلاك العلف
///
/// التحقق من:
/// 1. التاريخ ≤ اليوم
/// 2. الكمية > 0
/// 3. عدم تطابق المزرعة-القطيع
class SaveFeedConsumptionUseCase {
  final FeedRepository repository;
  final FlockRepository flockRepository;

  const SaveFeedConsumptionUseCase({
    required this.repository,
    required this.flockRepository,
  });

  Future<SaveFeedResult> call(FeedConsumptionModel record) async {
    if (record.date.isAfter(DateTime.now())) {
      return SaveFeedResult.failure('لا يمكن اختيار تاريخ مستقبلي');
    }
    if (record.quantityKg <= 0) {
      return SaveFeedResult.failure('الكمية يجب أن تكون أكبر من صفر');
    }

    // التحقق من عدم تطابق المزرعة-القطيع
    final flockId = record.flockId;
    if (flockId != null) {
      final isValidFlock = await flockRepository.validateFarmFlockOwnership(
        farmId: record.farmId,
        flockId: flockId,
      );
      if (!isValidFlock) {
        return SaveFeedResult.failure(
          FarmFlockMismatchFailure(
            farmId: record.farmId,
            flockId: flockId,
          ).message,
        );
      }
    }

    try {
      await repository.saveConsumptionLocal(record);
      return SaveFeedResult.success();
    } on Exception catch (e) {
      return SaveFeedResult.failure('فشل الحفظ: $e');
    }
  }
}

class SaveFeedResult {
  final bool success;
  final String? error;

  const SaveFeedResult._({required this.success, this.error});

  factory SaveFeedResult.success() {
    return const SaveFeedResult._(success: true);
  }

  factory SaveFeedResult.failure(String error) {
    return SaveFeedResult._(success: false, error: error);
  }
}