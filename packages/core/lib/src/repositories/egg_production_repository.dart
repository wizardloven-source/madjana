import 'package:core/core.dart';

/// واجهة مستودع إنتاج البيض (Abstract)
abstract class EggProductionRepository {
  /// حفظ سجل محلياً (Offline-first)
  Future<void> saveLocal(EggProductionModel record);

  /// جلب سجلات اليوم
  Future<List<EggProductionModel>> getTodayRecords(String farmId);

  /// جلب سجل تاريخ معين (لزر "نسخ من أمس")
  Future<EggProductionModel?> getRecordByDate(String farmId, DateTime date);

  /// ═══ PHASE 4 ═══
  /// جلب السجل المطابق تماماً لـ (مدجنة + تاريخ + عنبر) بنقطة واحدة.
  ///
  /// يُستخدم لكشف تكرار الحفظ قبل الكتابة، بما في ذلك التواريخ السابقة — بلا
  /// تحميل تاريخ المزرعة كله. يعيد `null` إن لم يوجد سجل مطابق.
  Future<EggProductionModel?> getExactRecord({
    required String farmId,
    required String flockId,
    required DateTime date,
    int? sectionNo,
  });

  /// مزامنة السجلات المعلقة مع السحابة
  Future<void> syncPendingRecords();

  /// جلب كل السجلات (للتقارير)
  Future<List<EggProductionModel>> getAllRecords({
    String? farmId,
    DateTime? fromDate,
    DateTime? toDate,
  });

  /// حذف سجل
  Future<void> deleteRecord(String id);
}