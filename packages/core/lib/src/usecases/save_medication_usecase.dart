import 'package:core/core.dart';
import 'package:core/src/models/domain_failure.dart';

/// حالة استخدام: حفظ سجل دوائي مع تنبيه فترة السحب
///
/// التحقق من:
/// 1. التاريخ ≤ اليوم
/// 2. عدم تطابق المزرعة-القطيع
class SaveMedicationUseCase {
  final MedicationRepository repository;
  final FlockRepository flockRepository;

  const SaveMedicationUseCase({
    required this.repository,
    required this.flockRepository,
  });

  Future<SaveMedicationResult> call(MedicationModel record) async {
    if (record.date.isAfter(DateTime.now())) {
      return SaveMedicationResult.failure('لا يمكن اختيار تاريخ مستقبلي');
    }

    // التحقق من عدم تطابق المزرعة-القطيع
    final flockId = record.flockId;
    if (flockId != null) {
      final isValidFlock = await flockRepository.validateFarmFlockOwnership(
        farmId: record.farmId,
        flockId: flockId,
      );
      if (!isValidFlock) {
        return SaveMedicationResult.failure(
          FarmFlockMismatchFailure(
            farmId: record.farmId,
            flockId: flockId,
          ).message,
        );
      }
    }

    try {
      await repository.saveLocal(record);
      return SaveMedicationResult.success(
        withdrawalDays: record.withdrawalDays,
      );
    } on Exception catch (e) {
      return SaveMedicationResult.failure('فشل الحفظ: $e');
    }
  }
}

class SaveMedicationResult {
  final bool success;
  final String? error;
  final int withdrawalDays;

  const SaveMedicationResult._({
    required this.success,
    this.error,
    this.withdrawalDays = 0,
  });

  factory SaveMedicationResult.success({int withdrawalDays = 0}) {
    return SaveMedicationResult._(
      success: true,
      withdrawalDays: withdrawalDays,
    );
  }

  factory SaveMedicationResult.failure(String error) {
    return SaveMedicationResult._(success: false, error: error);
  }
}