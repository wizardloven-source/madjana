import 'package:core/core.dart';
import 'package:core/src/models/domain_failure.dart';

/// حالة استخدام: حفظ مصروف
///
/// التحقق من:
/// 1. التاريخ ≤ اليوم
/// 2. المبلغ > 0
/// 3. عدم تطابق المزرعة-القطيع
class SaveExpenseUseCase {
  final ExpenseRepository repository;
  final FlockRepository flockRepository;

  const SaveExpenseUseCase({
    required this.repository,
    required this.flockRepository,
  });

  Future<SaveExpenseResult> call(ExpenseModel record) async {
    if (record.date.isAfter(DateTime.now())) {
      return SaveExpenseResult.failure('لا يمكن اختيار تاريخ مستقبلي');
    }
    if (record.amount <= 0) {
      return SaveExpenseResult.failure('المبلغ يجب أن يكون أكبر من صفر');
    }

    // التحقق من عدم تطابق المزرعة-القطيع
    final flockId = record.flockId;
    if (flockId != null) {
      final isValidFlock = await flockRepository.validateFarmFlockOwnership(
        farmId: record.farmId,
        flockId: flockId,
      );
      if (!isValidFlock) {
        return SaveExpenseResult.failure(
          FarmFlockMismatchFailure(
            farmId: record.farmId,
            flockId: flockId,
          ).message,
        );
      }
    }

    try {
      await repository.save(record);
      return SaveExpenseResult.success();
    } on Exception catch (e) {
      return SaveExpenseResult.failure('فشل الحفظ: $e');
    }
  }
}

class SaveExpenseResult {
  final bool success;
  final String? error;

  const SaveExpenseResult._({required this.success, this.error});

  factory SaveExpenseResult.success() {
    return const SaveExpenseResult._(success: true);
  }

  factory SaveExpenseResult.failure(String error) {
    return SaveExpenseResult._(success: false, error: error);
  }
}