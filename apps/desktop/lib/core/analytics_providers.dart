import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:core/core.dart';
import 'providers.dart';

/// ═══════════════════════════════════════════════════════════════
/// Phase 1 Analytics Providers — Desktop
/// ═══════════════════════════════════════════════════════════════

/// قائمة القطعان (مؤقَّتة لكل مزرعة) — بديل استدعاء getFlocks داخل
/// build() الذي كان يُنشئ Future جديداً في كل إعادة بناء فيتوقف
/// المؤشر أو تتكرر استدعاءات الشبكة. الانقطاع يقود إلى النسخة المحلية
/// تلقائياً (مع مهلة الشبكة في SupabaseApi).
final flocksListProvider = FutureProvider.autoDispose
    .family<List<FlockModel>, String>(
        (ref, farmId) => ref.read(flockRepositoryProvider).getFlocks(farmId));

/// مخزون العلف الحالي (كغ) — نفس المعالجة لمؤشرات تبويب العلف.
final feedStockProvider = FutureProvider.autoDispose.family<double, String>(
    (ref, farmId) => ref.read(feedRepositoryProvider).getCurrentFeedStock(farmId));

/// العدد "الفعلي" لكل قطيع = min(المخزَّن، الأولي − مجموع النفوق الكلي).
/// لا يُغيّر البيانات المخزنة؛ يُستخدم لعرض العدد الحقيقي في كل الشاشات.
final effectiveFlockCountsProvider = FutureProvider.autoDispose
    .family<Map<String, int>, String>((ref, farmId) async {
  final flocks = await ref.watch(flocksListProvider(farmId).future);
  final mortality = await ref
      .read(mortalityRepositoryProvider)
      .getAllRecords(farmId: farmId);
  final totals = <String, int>{};
  for (final m in mortality) {
    totals[m.flockId] = (totals[m.flockId] ?? 0) + m.count;
  }
  return {
    for (final f in flocks)
      f.id: f.effectiveCount(totals[f.id] ?? 0),
  };
});

final productionKpiProvider = FutureProvider.autoDispose
    .family<ProductionKpi, ({String farmId, DateRange range})>(
        (ref, params) async {
  final eggs = await ref.read(eggProductionRepositoryProvider).getAllRecords(
    farmId: params.farmId,
    fromDate: params.range.from,
    toDate: params.range.to,
  );
  final flocks =
      await ref.read(flockRepositoryProvider).getFlocks(params.farmId);
  final counts = await ref
      .watch(effectiveFlockCountsProvider(params.farmId).future);

  // عدد الطيور المنتجة فقط: القطعان النشطة التي لها سجلات إنتاج داخل
  // النطاق. إدراج قطعان بلا إنتاج (قطع صغير/مرحلة تربية) في المقام
  // يُخفض معدل الإنتاج ظلماً — مثال: 3217 بيضة ÷ 4861 طائر = 66% بينما
  // الواقع 3217 ÷ 3820 ≈ 84% لأن القطيع الآخر لم يضع بيضاً أصلاً.
  final producingFlockIds = eggs.map((e) => e.flockId).toSet();
  final producingFlocks = flocks.where(
    (f) =>
        f.status == FlockStatus.active &&
        producingFlockIds.contains(f.id),
  );
  final totalBirds = producingFlocks
      .fold<int>(0, (s, f) => s + (counts[f.id] ?? f.currentCount));
  final birdsForRate = totalBirds > 0 ? totalBirds : flocks
      .where((f) => f.status == FlockStatus.active)
      .fold<int>(0, (s, f) => s + (counts[f.id] ?? f.currentCount));

  // الأرصدة الافتتاحية (قطيعة قديمة قبل النظام) — بيض مُنتَج في الماضي.
  // تُضاف إلى الإجمالي فقط عندما يشمل النطاق المختار تاريخ "التجهيز"
  // (وإلا فاختيار "اليوم/البارحة/7 أيام" يجلب اليوم فقط ويكون الرقم
  // حقيقياً للأيام المحددة دون تلويثه برصيد قديم).
  // م11: وضع «فترة» يُصفِّر الأرصدة الافتتاحية؛ وضع «تراكمي» يحسبها
  // كاملة بلا ترشيح بتاريخ إنشائها (حُذف range.contains(b.createdAt)).
  final openingBalances =
      await ref.read(openingBalanceRepositoryProvider).getForFarm(params.farmId);
  // م4: التجميع من نقطة واحدة ([OpeningBalanceTotals.sum]) بدل طيّ محلي
  // ثالث يعيد تعريف «ما يدخل في الوضع التراكمي».
  final openingTotals = OpeningBalanceTotals.sum(
    openingBalances,
    mode: params.range.mode,
  );

  return ProductionKpi.calculate(
    records: eggs,
    range: params.range,
    totalBirds: birdsForRate,
    openingBalanceEggs: openingTotals.eggsProduced,
  );
});

final mortalityKpiProvider = FutureProvider.autoDispose
    .family<MortalityKpi, ({String farmId, DateRange range})>(
        (ref, params) async {
  final mortality = await ref
      .read(mortalityRepositoryProvider)
      .getAllRecords(
        farmId: params.farmId,
        fromDate: params.range.from,
        toDate: params.range.to,
      );
  final flocks =
      await ref.read(flockRepositoryProvider).getFlocks(params.farmId);
  final counts = await ref
      .watch(effectiveFlockCountsProvider(params.farmId).future);
  final totalBirds = flocks
      .where((f) => f.status == FlockStatus.active)
      .fold<int>(0, (s, f) => s + (counts[f.id] ?? f.currentCount));

  // م11: نفس قاعدة وضع الفترة/التراكمي — صفر عند «فترة»، كاملة عند «تراكمي».
  final openingBalances =
      await ref.read(openingBalanceRepositoryProvider).getForFarm(params.farmId);
  final openingTotals = OpeningBalanceTotals.sum(
    openingBalances,
    mode: params.range.mode,
  );

  return MortalityKpi.calculate(
    records: mortality,
    range: params.range,
    totalBirds: totalBirds,
    openingBalanceMortality: openingTotals.mortalityCount,
  );
});

final feedKpiProvider = FutureProvider.autoDispose
    .family<FeedKpi, ({String farmId, DateRange range, double stockKg})>(
        (ref, params) async {
  final consumption = await ref
      .read(feedRepositoryProvider)
      .getAllConsumption(
        farmId: params.farmId,
        fromDate: params.range.from,
        toDate: params.range.to,
      );
  final received = await ref
      .read(feedRepositoryProvider)
      .getAllReceived(
        farmId: params.farmId,
        fromDate: params.range.from,
        toDate: params.range.to,
      );
  final flocks =
      await ref.read(flockRepositoryProvider).getFlocks(params.farmId);
  final counts = await ref
      .watch(effectiveFlockCountsProvider(params.farmId).future);

  // عدد الطيور = القِطعان النشطة التي لها استهلاك في النطاق فقط،
  // وإلا تُضخَّم القيمة بقطيع لا يستهلك (مثل قطيع غير منتج).
  final activeFlocks =
      flocks.where((f) => f.status == FlockStatus.active).toList();
  final consumingFlocks = activeFlocks
      .where((f) => consumption
          .any((c) => c.flockId == f.id && params.range.contains(c.date)))
      .toList();
  final birdSource =
      consumingFlocks.isNotEmpty ? consumingFlocks : activeFlocks;
  final totalBirds = birdSource.fold<int>(
      0, (s, f) => s + (counts[f.id] ?? f.currentCount));

  return FeedKpi.calculate(
    consumption: consumption,
    received: received,
    range: params.range,
    totalBirds: totalBirds,
    currentStockKg: params.stockKg,
  );
});

final financialKpiProvider = FutureProvider.autoDispose
    .family<FinancialKpi, ({String farmId, DateRange range})>(
        (ref, params) async {
  final dispatches = await ref.read(dispatchRepositoryProvider).getAll(
    farmId: params.farmId,
    fromDate: params.range.from,
    toDate: params.range.to,
  );
  final payments = await ref.read(paymentRepositoryProvider).getAll(
    farmId: params.farmId,
    fromDate: params.range.from,
    toDate: params.range.to,
  );
  final expenses = await ref.read(expenseRepositoryProvider).getExpenses(
    farmId: params.farmId,
    fromDate: params.range.from,
    toDate: params.range.to,
  );
  final otherRevenue = await ref.read(revenueRepositoryProvider).getRevenues(
        farmId: params.farmId,
        fromDate: params.range.from,
        toDate: params.range.to,
      );

  return FinancialKpi.calculate(
    dispatches: dispatches,
    payments: payments,
    expenses: expenses,
    range: params.range,
    otherRevenue: otherRevenue,
  );
});

final stockAlertsProvider = FutureProvider.autoDispose
    .family<List<StockAlert>, String>((ref, farmId) async {
  final items = await ref.read(inventoryRepositoryProvider).getItems(farmId);
  return StockAlert.calculate(items: items);
});

final customerAnalyticsProvider = FutureProvider.autoDispose
    .family<List<CustomerAnalytics>, String>((ref, farmId) async {
  final customers =
      await ref.read(dispatchRepositoryProvider).getCustomers(farmId);
  final dispatches =
      await ref.read(dispatchRepositoryProvider).getAll(farmId: farmId);
  final payments =
      await ref.read(paymentRepositoryProvider).getAll(farmId: farmId);

  return customers.map((customer) {
    return CustomerAnalytics.calculate(
      customer: customer,
      dispatches: dispatches,
      payments: payments,
    );
  }).toList()
    ..sort((a, b) => b.totalSales.compareTo(a.totalSales));
});

final supplierAnalyticsProvider = FutureProvider.autoDispose
    .family<List<SupplierAnalytics>, ({String farmId, DateRange range})>(
        (ref, params) async {
  final received = await ref
      .read(feedRepositoryProvider)
      .getAllReceived(
        farmId: params.farmId,
        fromDate: params.range.from,
        toDate: params.range.to,
      );

  return SupplierAnalytics.calculateFromFeed(
    received: received,
    range: params.range,
  );
});

/// سعر بيع البيضة **الفعلي** من فواتير التخريج — بديل `pricePerEgg: 0`.
///
/// كان كل مكان يمرّر صفراً فيصير الإيراد التقديري صفراً، فتظهر كل القطعان
/// «خاسرة» بلا أي تنبيه. الحساب الآن في `EggPrice.calculate` داخل `core`
/// فلا يُعاد في أي مزوّد أو شاشة.
final eggPriceProvider = FutureProvider.autoDispose
    .family<EggPrice, ({String farmId, DateRange range})>(
        (ref, params) async {
  final dispatches = await ref.read(dispatchRepositoryProvider).getAll(
    farmId: params.farmId,
    fromDate: params.range.from,
    toDate: params.range.to,
  );
  final payments = await ref.read(paymentRepositoryProvider).getAll(
    farmId: params.farmId,
    fromDate: params.range.from,
    toDate: params.range.to,
  );

  return EggPrice.calculate(dispatches: dispatches, payments: payments);
});

final costPerEggProvider = FutureProvider.autoDispose
    .family<CostPerEgg, ({String farmId, DateRange range})>(
        (ref, params) async {
  final received = await ref
      .read(feedRepositoryProvider)
      .getAllReceived(
        farmId: params.farmId,
        fromDate: params.range.from,
        toDate: params.range.to,
      );
  final expenses = await ref.read(expenseRepositoryProvider).getExpenses(
    farmId: params.farmId,
    fromDate: params.range.from,
    toDate: params.range.to,
  );
  final eggs = await ref.read(eggProductionRepositoryProvider).getAllRecords(
    farmId: params.farmId,
    fromDate: params.range.from,
    toDate: params.range.to,
  );
  // م4: الأدوية كانت تُحسب صفراً هنا (`medicationCost: 0`) فكانت تكلفة
  // البيضة أقل من حقيقتها بصمت. الآن تُقرأ بسعرها الفعلي.
  final medications =
      await ref.read(medicationRepositoryProvider).getAll(farmId: params.farmId);

  return CostPerEgg.calculate(
    feedReceived: received,
    expenses: expenses,
    eggs: eggs,
    range: params.range,
    medications: medications,
  );
});

final dailyTrendProvider = FutureProvider.autoDispose
    .family<List<DailyTrend>, ({String farmId, DateRange range})>(
        (ref, params) async {
  final eggs = await ref.read(eggProductionRepositoryProvider).getAllRecords(
    farmId: params.farmId,
    fromDate: params.range.from,
    toDate: params.range.to,
  );
  final mortality = await ref
      .read(mortalityRepositoryProvider)
      .getAllRecords(
        farmId: params.farmId,
        fromDate: params.range.from,
        toDate: params.range.to,
      );
  final consumption = await ref
      .read(feedRepositoryProvider)
      .getAllConsumption(
        farmId: params.farmId,
        fromDate: params.range.from,
        toDate: params.range.to,
      );

  return buildDailyTrend(
    eggs: eggs,
    mortality: mortality,
    feed: consumption,
    range: params.range,
  );
});

final flockPerformanceProvider = FutureProvider.autoDispose
    .family<
        FlockPerformance,
        ({
          FlockModel flock,
          DateRange range,
          double pricePerEgg,
        })>((ref, params) async {
  final farmId = params.flock.farmId;
  final eggs =
      await ref.read(eggProductionRepositoryProvider).getAllRecords(farmId: farmId);
  final mortality = await ref
      .read(mortalityRepositoryProvider)
      .getAllRecords(farmId: farmId);
  final feedConsumption = await ref
      .read(feedRepositoryProvider)
      .getAllConsumption(farmId: farmId);
  final feedReceived = await ref
      .read(feedRepositoryProvider)
      .getAllReceived(farmId: farmId);
  final dispatches =
      await ref.read(dispatchRepositoryProvider).getAll(farmId: farmId);
  final payments =
      await ref.read(paymentRepositoryProvider).getAll(farmId: farmId);
  final expenses = await ref
      .read(expenseRepositoryProvider)
      .getExpenses(farmId: farmId);
  // م12: تكلفة الأدوية تصل إلى FlockPerformance عبر FlockCostCalculator.
  // (تسويات المخزون بلا مستودع/نموذج على مستوى التطبيق بعد — تنبيه موثّق
  // في docs/ACCOUNTING_RULES.md §6 FlockCostCalculator.)
  final medications = await ref
      .read(medicationRepositoryProvider)
      .getAll(farmId: farmId);

  // P0: Fetch opening balance for this flock
  final openingBalance = await ref
      .read(openingBalanceRepositoryProvider)
      .getForFlock(farmId, params.flock.id);

  return FlockPerformance.calculate(
    flock: params.flock,
    eggs: eggs,
    mortality: mortality,
    feedConsumption: feedConsumption,
    feedReceived: feedReceived,
    dispatches: dispatches,
    payments: payments,
    expenses: expenses,
    medications: medications,
    range: params.range,
    pricePerEgg: params.pricePerEgg,
    openingBalance: openingBalance,
  );
});

/// ربحية القطيع بالبيانات المالية الفعلية: إيرادات البيض، المقبوضات، المصاريف
final flockProfitabilityProvider = FutureProvider.autoDispose
    .family<FlockProfitability, ({FlockModel flock, DateRange range})>(
        (ref, params) async {
  final farmId = params.flock.farmId;
  final eggs = await ref.read(eggProductionRepositoryProvider).getAllRecords(
    farmId: farmId,
    fromDate: params.range.from,
    toDate: params.range.to,
  );
  final dispatches = await ref.read(dispatchRepositoryProvider).getAll(
    farmId: farmId,
    fromDate: params.range.from,
    toDate: params.range.to,
  );
  final payments = await ref.read(paymentRepositoryProvider).getAll(
    farmId: farmId,
    fromDate: params.range.from,
    toDate: params.range.to,
  );
  final feedReceived = await ref.read(feedRepositoryProvider).getAllReceived(
    farmId: farmId,
    fromDate: params.range.from,
    toDate: params.range.to,
  );
  final expenses = await ref.read(expenseRepositoryProvider).getExpenses(
    farmId: farmId,
    fromDate: params.range.from,
    toDate: params.range.to,
  );
  final medications =
      await ref.read(medicationRepositoryProvider).getAll(farmId: farmId);
  final openingBalance = await ref
      .read(openingBalanceRepositoryProvider)
      .getForFlock(farmId, params.flock.id);

  // إجمالي بيض المزرعة خلال الفترة — كان `eggs.length` (عدد السجلات لا
  // البيضات) فيصير نصيب القطيع من المصاريف المشتركة خاطئاً.
  final farmTotalEggs = eggs
      .where((e) => params.range.contains(e.date))
      .fold<int>(0, (s, e) => s + e.totalEggs);

  // سعر البيضة الحقيقي من الفواتير المسجّلة (كان صفراً دائماً ⇒ إيراد
  // تقديري صفر ⇒ كل قطيع «خاسر» بلا تنبيه). لا يُستعمل إلا عند غياب
  // الفواتير، والإيراد الفعلي يبقى المرجع.
  final eggPrice =
      EggPrice.calculate(dispatches: dispatches, payments: payments);

  return FlockProfitability.calculate(
    flock: params.flock,
    eggs: eggs,
    dispatches: dispatches,
    payments: payments,
    feedReceived: feedReceived,
    expenses: expenses,
    medications: medications,
    range: params.range,
    pricePerEgg: eggPrice.pricePerEgg,
    totalFarmEggs: farmTotalEggs,
    openingBalance: openingBalance,
  );
});

/// الربحية على مستوى المزرعة — إيرادات البيض تُحتسب من فواتير التخريج
/// (التخريج قد لا يحدد قطيعاً، لذا لا يمكن نسبها لقطيع واحد).
final farmProfitabilityProvider = FutureProvider.autoDispose
    .family<FarmProfitability, ({String farmId, DateRange range})>(
        (ref, params) async {
  final dispatches = await ref.read(dispatchRepositoryProvider).getAll(
    farmId: params.farmId,
    fromDate: params.range.from,
    toDate: params.range.to,
  );
  final payments = await ref.read(paymentRepositoryProvider).getAll(
    farmId: params.farmId,
    fromDate: params.range.from,
    toDate: params.range.to,
  );
  final feedReceived = await ref.read(feedRepositoryProvider).getAllReceived(
    farmId: params.farmId,
    fromDate: params.range.from,
    toDate: params.range.to,
  );
  final expenses = await ref.read(expenseRepositoryProvider).getExpenses(
    farmId: params.farmId,
    fromDate: params.range.from,
    toDate: params.range.to,
  );
  final otherRevenue = await ref.read(revenueRepositoryProvider).getRevenues(
        farmId: params.farmId,
        fromDate: params.range.from,
        toDate: params.range.to,
      );
  final medications =
      await ref.read(medicationRepositoryProvider).getAll(farmId: params.farmId);

  return FarmProfitability.calculate(
    dispatches: dispatches,
    payments: payments,
    feedReceived: feedReceived,
    expenses: expenses,
    range: params.range,
    otherRevenue: otherRevenue,
    medications: medications,
  );
});
