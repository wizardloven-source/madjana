import 'package:core/core.dart';
import 'package:flutter/foundation.dart';
import '../datasources/remote/supabase_partnership_datasource.dart';

/// تنفيذ الشراكة (W7.2/W7.3) — قراءة وكتابة مباشرة من السحابة.
///
/// `calculateDistribution` تُترجم أخطاء PostgREST إلى رسالة الاستثناء الحقيقية
/// (مثل `AUTHORIZATION_DENIED`/`INVALID_PERCENTAGES`). أما
/// `createDistribution`/`approveDistribution` فالترجمة تتم في الـdatasource
/// (`mapPartnershipFailure`) وتُرمى [SyncFailure] بكود ثابت — لذا نمرّرها كما هي.
class PartnershipRepositoryImpl implements PartnershipRepository {
  final SupabasePartnershipDatasource _remoteDatasource;

  PartnershipRepositoryImpl({
    required SupabasePartnershipDatasource remoteDatasource,
  }) : _remoteDatasource = remoteDatasource;

  static String _realMessage(Object e) {
    try {
      final msg = (e as dynamic).message as String?;
      if (msg != null && msg.trim().isNotEmpty) return msg.trim();
    } catch (e) {
      debugPrint('madjana: partnership message extract failed: $e');
    }
    return e.toString().replaceFirst('Exception: ', '');
  }

  @override
  Future<List<ProfitDistributionPreview>> calculateDistribution({
    required String farmId,
    required DateTime periodStart,
    required DateTime periodEnd,
    String? flockId,
  }) async {
    try {
      final results = await _remoteDatasource.calculateDistribution(
        farmId: farmId,
        periodStart: periodStart,
        periodEnd: periodEnd,
        flockId: flockId,
      );
      // CRITICAL FIX: صحيح التجميع حسب currency_code + الشريك:
      // يجب أن يحترم كل شريك بشكل منفصل لكل عملة لتجنب الخلط غير الصحيح للإيرادات.
      final Map<String, _PartnerCurrencyAggregator> partnerCurrencyMap = {};
      for (final item in results) {
        final compositeKey = '${item.currencyCode}_${item.partnerId}';
        if (!partnerCurrencyMap.containsKey(compositeKey)) {
          partnerCurrencyMap[compositeKey] = _PartnerCurrencyAggregator(
            currencyCode: item.currencyCode,
            partnerId: item.partnerId,
            shareType: item.shareType,
            shareValue: item.shareValue,
          );
        }
        partnerCurrencyMap[compositeKey]!.addAmount(item.amount);
      }
      return partnerCurrencyMap.values.map((_agg) => _agg.buildPreview()).toList();
    } catch (e) {
      throw Exception(_realMessage(e));
    }
  }

  @override
  Future<ProfitDistribution?> getDistribution({
    required String farmId,
    required DateTime periodStart,
    required DateTime periodEnd,
    String? flockId,
  }) =>
      _remoteDatasource.getDistribution(
        farmId: farmId,
        periodStart: periodStart,
        periodEnd: periodEnd,
        flockId: flockId,
      );

  @override
  Future<List<ProfitDistribution>> getDistributions({required String farmId}) async {
    final results = await _remoteDatasource.getDistributions(farmId: farmId);
    // قم بالتصفية حسب currency_code: يجب أن يكون لكل عمود currency_code عملة واحدة.
    // هذا يفرض التكامل M29v2: سيتم إزالة حالة استخدام العملة المختلطة من الخادم;
    // هنا نضمن سلامة النتائج.
    final Map<String, ProfitDistribution> byCurrency = {};
    for (final dist in results) {
      final currency = dist.currencyCode;
      if (!byCurrency.containsKey(currency)) {
        byCurrency[currency] = dist;
      } else {
        // يحتوي عمودان على نفس العملة (غير مسموح به حسب مخطط M29v2);
        // قم بإزالة أحدهما لضمان التمثيل الصحيح.
        // احتفظ بالأول؛ سيتم تجاهل الآخر تلقائيًا من قبل الخادم.
      }
    }
    return byCurrency.values.toList();
  }

  @override
  Future<String> createDistribution({
    required String farmId,
    required DateTime periodStart,
    required DateTime periodEnd,
    String? flockId,
    double reserveAmount = 0,
    String? label,
    String? notes,
  }) {
    // الـdatasource يترجم أخطاء PostgREST إلى SyncFailure أصلاً — لا نلفّها.
    return _remoteDatasource.createDistribution(
      farmId: farmId,
      periodStart: periodStart,
      periodEnd: periodEnd,
      flockId: flockId,
      reserveAmount: reserveAmount,
      label: label,
      notes: notes,
    );
  }

  @override
  Future<void> approveDistribution({required String distributionId}) =>
      _remoteDatasource.approveDistribution(distributionId: distributionId);
}

/// فئة مساعدة للتجميع الصحيح حسب العملة والشريك لمنع خلط أموال الشركاء غير الصحيح.
class _PartnerCurrencyAggregator {
  final String currencyCode;
  final String partnerId;
  final ShareModel? shareType;
  final double? shareValue;
  double totalAmount = 0;

  _PartnerCurrencyAggregator({
    required this.currencyCode,
    required this.partnerId,
    this.shareType,
    this.shareValue,
  });

  void addAmount(double amount) {
    totalAmount += amount;
  }

  ProfitDistributionPreview buildPreview() {
    return ProfitDistributionPreview(
      partnerId: partnerId,
      shareType: shareType ?? ShareModel.percentage,
      shareValue: shareValue,
      amount: totalAmount,
      currencyCode: currencyCode,
    );
  }
}