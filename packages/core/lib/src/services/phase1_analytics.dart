import '../models/egg_production_model.dart';
import '../models/mortality_model.dart';
import '../models/feed_consumption_model.dart';
import '../models/feed_received_model.dart';
import '../models/dispatch_model.dart';
import '../models/payment_model.dart';
import '../models/expense_model.dart';
import '../models/flock_model.dart';
import '../models/customer_model.dart';
import '../models/inventory_model.dart';
import '../models/medication_model.dart';
import '../models/opening_balance_model.dart';
import '../models/revenue_model.dart';
import '../constants/enums.dart';
import '../utils/farm_analytics.dart';
import 'flock_cost_calculator.dart';


/// ═══════════════════════════════════════════════════════════════
/// Phase 1 — Operational Intelligence Analytics Service
///
/// طبقة الحسابات التحليلية为核心的 for all Phase 1 features.
/// All functions are pure: input data → output metrics.
/// No database access, no network, no side effects.
///
/// All metrics are documented in docs/production/PHASE_1_METRICS.md
/// ═══════════════════════════════════════════════════════════════

// ─── Feed cost helper ───

/// تكلفة العلف.unknown-priced shipments
///
/// `[FeedReceivedModel.pricePerKg]` اختياري: قد تسجَّل شحنة علف بلا سعر.
/// جمع `pricePerKg ?? 0` يعطي تكلفة صفر لتلك الشحنة، فتظهر الربحية
/// أعلى من حقيقتها دون أي تنبيه. لذلك نُرجع الكمية غير المسعّرة صراحةً
/// لتُعرض على المستخدم كتحذير بدل أن تضيع بصمت.
class FeedCost {
  /// تكلفة الشحنات التي يوجد سعر لها.
  final double cost;

  /// عدد الشحنات التي بلا سعر (لم تُحتسب في [cost]).
  final int unpricedShipments;

  /// كمية العلف (كغ) التي بلا سعر — لم تُحتسب في [cost].
  final double unpricedKg;

  const FeedCost(this.cost, this.unpricedShipments, this.unpricedKg);

  bool get hasUnpriced => unpricedShipments > 0;
}

FeedCost feedCostOf(Iterable<FeedReceivedModel> shipments) {
  var cost = 0.0;
  var unpricedShipments = 0;
  var unpricedKg = 0.0;
  for (final r in shipments) {
    final price = r.pricePerKg;
    if (price == null) {
      unpricedShipments++;
      unpricedKg += r.quantityKg;
    } else {
      cost += price * r.quantityKg;
    }
  }
  return FeedCost(cost, unpricedShipments, unpricedKg);
}

// ─── Date Range Utilities ───

// ─── Real egg price ───

/// متوسط سعر بيع البيضة **الفعلي** مستخرجاً من فواتير التخريج.
///
/// لم يكن هناك سعر بيضة في أي موديل: `DispatchModel` بلا حقول مالية، والسعر
/// موجود فقط في `PaymentModel.pricePerCarton/totalDue` لكل فاتورة. لذلك كان
/// كل مزوّد يمرّر `pricePerEgg: 0` فيصير الإيراد التقديري صفراً والتكلفة
/// «بلا إيراد» — رقم مضلّل بلا أي تنبيه.
///
/// هنا تُحسب القيمة من الواقع: مجموع قيم الفواتير المسعّرة ÷ مجموع بيض
/// تخريجاتها. تُستخدم كسعر بيع مرجعي عند تقدير إيراد قطيع لم تُسجَّل فواتيره
/// بعد، ولا تُستخدم أبداً بدلاً من الإيراد الفعلي عندما توجد فواتير.
class EggPrice {
  /// سعر البيضة الواحدة (0 عند غياب أي فاتورة مسعّرة).
  final double pricePerEgg;

  /// عدد التخريجات المسعّرة التي دخلت الحساب.
  final int pricedDispatches;

  /// عدد البيض المُخرَّج في تلك التخريجات.
  final int dispatchedEggs;

  const EggPrice({
    required this.pricePerEgg,
    required this.pricedDispatches,
    required this.dispatchedEggs,
  });

  static const empty = EggPrice(
    pricePerEgg: 0,
    pricedDispatches: 0,
    dispatchedEggs: 0,
  );

  /// هل يوجد سعر حقيقي يمكن الاعتماد عليه؟
  bool get hasData => pricePerEgg > 0;

  /// يُحتسب لكل تخريج أقصى `totalDue` بين مدفوعاته (الدفع بالتقسيط يُسجّل
  /// عدة دفعات لنفس الفاتورة، وجمعها يضاعف السعر).
  static EggPrice calculate({
    required List<DispatchModel> dispatches,
    required List<PaymentModel> payments,
  }) {
    if (dispatches.isEmpty) return empty;

    final invoiceByDispatch = <String, double>{};
    for (final p in payments) {
      final dispatchId = p.dispatchId;
      if (dispatchId == null) continue;
      if (p.totalDue > (invoiceByDispatch[dispatchId] ?? 0)) {
        invoiceByDispatch[dispatchId] = p.totalDue;
      }
    }

    var revenue = 0.0;
    var eggs = 0;
    var priced = 0;
    for (final d in dispatches) {
      final id = d.id;
      if (id == null) continue;
      final due = invoiceByDispatch[id] ?? 0;
      if (due <= 0) continue;
      final dispatchEggs = d.totalEggs;
      if (dispatchEggs <= 0) continue;
      revenue += due;
      eggs += dispatchEggs;
      priced++;
    }

    if (eggs <= 0) return empty;
    return EggPrice(
      pricePerEgg: revenue / eggs,
      pricedDispatches: priced,
      dispatchedEggs: eggs,
    );
  }
}

/// وضع التقرير (م11): «فترة» تعرض نشاط النطاق المحدد فقط، و«تراكمي»
/// تضيف الأرصدة الافتتاحية كاملة بلا ترشيح بتاريخ إنشائها.
enum ReportMode { period, cumulative }

/// Represents a date range with a label
class DateRange {
  final DateTime from;
  final DateTime to;
  final String label;

  /// وضع التقرير لهذا النطاق — [ReportMode.period] افتراضياً؛ و[DateRange.all]
  /// يأتي [ReportMode.cumulative] لأن «كامل» يحسب كل التاريخ.
  final ReportMode mode;

  const DateRange({
    required this.from,
    required this.to,
    required this.label,
    this.mode = ReportMode.period,
  });

  int get days => to.difference(from).inDays + 1;

  bool contains(DateTime date) =>
      !date.isBefore(from) && !date.isAfter(to);

  /// Standard filter presets
  static DateRange today() {
    final now = DateTime.now();
    final start = DateTime(now.year, now.month, now.day);
    return DateRange(from: start, to: now, label: 'اليوم');
  }

  static DateRange yesterday() {
    final now = DateTime.now();
    final start = DateTime(now.year, now.month, now.day - 1);
    final end = DateTime(now.year, now.month, now.day - 1, 23, 59, 59);
    return DateRange(from: start, to: end, label: 'الأمس');
  }

  static DateRange last7Days() {
    final now = DateTime.now();
    final start = DateTime(now.year, now.month, now.day)
        .subtract(const Duration(days: 6));
    return DateRange(from: start, to: now, label: 'آخر 7 أيام');
  }

  static DateRange last30Days() {
    final now = DateTime.now();
    final start = DateTime(now.year, now.month, now.day)
        .subtract(const Duration(days: 29));
    return DateRange(from: start, to: now, label: 'آخر 30 يوم');
  }

  static DateRange thisMonth() {
    final now = DateTime.now();
    final start = DateTime(now.year, now.month, 1);
    return DateRange(from: start, to: now, label: 'هذا الشهر');
  }

  static DateRange previousMonth() {
    final now = DateTime.now();
    // ═══ C4 FIX: كانت DateTime(now.year, now.month - 1, 1) تتعطل في يناير ═══
    final start = DateTime(now.year, now.month - 1, 1); // Dart يlaps تلقائياً (يناير → ديسمبر)
    final end = DateTime(now.year, now.month, 0);
    return DateRange(from: start, to: end, label: 'الشهر السابق');
  }

  /// النطاق الكامل من بداية السجلات حتى الآن
  static DateRange all() {
    return DateRange(
      from: DateTime(2020, 1, 1),
      to: DateTime.now(),
      label: 'كامل',
      mode: ReportMode.cumulative,
    );
  }
}

// ─── Comparison Result ───

/// Result of comparing current vs previous period
class ComparisonResult<T> {
  final T current;
  final T previous;
  final double percentChange;
  final String trend; // 'up', 'down', 'stable'

  const ComparisonResult({
    required this.current,
    required this.previous,
    required this.percentChange,
    required this.trend,
  });

  factory ComparisonResult.fromValues({
    required T current,
    required T previous,
    required double Function(T a, T b) diff,
  }) {
    final d = diff(current, previous);
    return ComparisonResult(
      current: current,
      previous: previous,
      percentChange: d,
      trend: d > 0.5 ? 'up' : (d < -0.5 ? 'down' : 'stable'),
    );
  }

  bool get isUp => trend == 'up';
  bool get isDown => trend == 'down';
  bool get isStable => trend == 'stable';
}

// ═══════════════════════════════════════════════════════════════
// 1. PRODUCTION KPIs
// ═══════════════════════════════════════════════════════════════

class ProductionKpi {
  final int totalEggs;
  final int brokenEggs;
  final int dirtyEggs;
  final int sellableEggs;
  final double productionRate;
  final int daysWithData;

  const ProductionKpi({
    required this.totalEggs,
    required this.brokenEggs,
    required this.dirtyEggs,
    required this.sellableEggs,
    required this.productionRate,
    required this.daysWithData,
  });

  factory ProductionKpi.empty() => const ProductionKpi(
        totalEggs: 0,
        brokenEggs: 0,
        dirtyEggs: 0,
        sellableEggs: 0,
        productionRate: 0,
        daysWithData: 0,
      );

  /// نسبة الهدر = (المكسور + الوسخ) ÷ الإجمالي — عبر معادلة موحّدة.
  double get wasteRate => FarmAnalytics.wasteRate(
        totalEggs: totalEggs,
        brokenEggs: brokenEggs,
        dirtyEggs: dirtyEggs,
      );

  /// متوسط البيض اليومي — عبر معادلة موحّدة ( صفر عند غياب الأيام ).
  double get avgDailyEggs =>
      FarmAnalytics.perDay(total: totalEggs, days: daysWithData);

  /// Calculate production KPIs for a given set of records
  static ProductionKpi calculate({
    required List<EggProductionModel> records,
    required DateRange range,
    required int totalBirds,
    int openingBalanceEggs = 0,
  }) {
    // م11: وضع «فترة» يُصفِّر رصيد الافتتاح (لا ينتمي للنطاق المحدد)؛
    // وضع «تراكمي» يحسبه كاملاً.
    final effectiveOpening =
        range.mode == ReportMode.cumulative ? openingBalanceEggs : 0;

    final inRange = records.where((r) => range.contains(r.date)).toList();
    if (inRange.isEmpty && effectiveOpening <= 0) {
      return ProductionKpi.empty();
    }
    if (totalBirds <= 0) return ProductionKpi.empty();

    final dailyTotal = inRange.fold<int>(0, (s, r) => s + r.totalEggs);
    final broken = inRange.fold<int>(0, (s, r) => s + r.brokenEggs);
    final dirty = inRange.fold<int>(0, (s, r) => s + r.dirtyEggs);
    final total = dailyTotal + effectiveOpening;

    return ProductionKpi(
      totalEggs: total,
      brokenEggs: broken,
      dirtyEggs: dirty,
      sellableEggs: total - broken - dirty,
      productionRate: FarmAnalytics.avgProductionRate(
        // نسبة الإنتاج تُحسب من البيض اليومي فقط: رصيد الافتتاح مبلغ
        // لمرةٍ واحدة بلا يومِ إنتاجٍ يقابله، فدخوله في البسط يرفع
        // النسبة فوق 100% (مثل 110.5%) دون أن يضيف للمقام.
        totalEggs: dailyTotal,
        birdCount: totalBirds,
        days: range.days,
      ),
      daysWithData: inRange.length,
    );
  }

  /// Compare two production KPIs
  static ComparisonResult<ProductionKpi> compare({
    required ProductionKpi current,
    required ProductionKpi previous,
  }) {
    return ComparisonResult.fromValues(
      current: current,
      previous: previous,
      diff: (a, b) {
        return FarmAnalytics.percentChange(
          current: a.totalEggs.toDouble(),
          previous: b.totalEggs.toDouble(),
        );
      },
    );
  }
}

// ═══════════════════════════════════════════════════════════════
// 2. MORTALITY KPIs
// ═══════════════════════════════════════════════════════════════

class MortalityKpi {
  final int totalDeaths;
  final double dailyRate;
  final String level; // 'ok', 'warning', 'danger'
  final int daysWithData;
  final Map<String, int> deathsByReason;

  const MortalityKpi({
    required this.totalDeaths,
    required this.dailyRate,
    required this.level,
    required this.daysWithData,
    required this.deathsByReason,
  });

  factory MortalityKpi.empty() => const MortalityKpi(
        totalDeaths: 0,
        dailyRate: 0,
        level: 'ok',
        daysWithData: 0,
        deathsByReason: {},
      );

  /// Calculate mortality KPIs
  static MortalityKpi calculate({
    required List<MortalityModel> records,
    required DateRange range,
    required int totalBirds,
    int openingBalanceMortality = 0,
  }) {
    final inRange = records.where((r) => range.contains(r.date)).toList();

    // م11: وضع «فترة» يُصفِّر رصيد الافتتاح؛ وضع «تراكمي» يحسبه كاملاً.
    final effectiveOpening =
        range.mode == ReportMode.cumulative ? openingBalanceMortality : 0;

    // Include opening balance mortality in total deaths
    final totalDeaths =
        inRange.fold<int>(0, (s, r) => s + r.count) + effectiveOpening;

    if (totalDeaths == 0) return MortalityKpi.empty();

    final rate = FarmAnalytics.dailyMortalityRate(
      totalDeaths: totalDeaths,
      birdCount: totalBirds,
      days: range.days,
    );

    // Group by reason
    final byReason = <String, int>{};
    for (final r in inRange) {
      final reason = r.reason.name;
      byReason[reason] = (byReason[reason] ?? 0) + r.count;
    }
    if (effectiveOpening > 0) {
      byReason['opening_balance'] =
          (byReason['opening_balance'] ?? 0) + effectiveOpening;
    }

    return MortalityKpi(
      totalDeaths: totalDeaths,
      dailyRate: rate,
      level: FarmAnalytics.mortalityLevel(rate),
      daysWithData: inRange.length,
      deathsByReason: byReason,
    );
  }

  static ComparisonResult<MortalityKpi> compare({
    required MortalityKpi current,
    required MortalityKpi previous,
  }) {
    return ComparisonResult.fromValues(
      current: current,
      previous: previous,
      diff: (a, b) {
        return FarmAnalytics.percentChange(
          current: a.totalDeaths.toDouble(),
          previous: b.totalDeaths.toDouble(),
        );
      },
    );
  }
}

// ═══════════════════════════════════════════════════════════════
// 3. FEED KPIs
// ═══════════════════════════════════════════════════════════════

class FeedKpi {
  final double consumedKg;
  final double receivedKg;
  final double stockKg;
  final double avgDailyConsumptionKg;
  final double? daysRemaining;
  final String level; // 'ok', 'warning', 'danger', 'unknown'
  final double feedPerBird;

  const FeedKpi({
    required this.consumedKg,
    required this.receivedKg,
    required this.stockKg,
    required this.avgDailyConsumptionKg,
    required this.daysRemaining,
    required this.level,
    required this.feedPerBird,
  });

  factory FeedKpi.empty() => const FeedKpi(
        consumedKg: 0,
        receivedKg: 0,
        stockKg: 0,
        avgDailyConsumptionKg: 0,
        daysRemaining: null,
        level: 'unknown',
        feedPerBird: 0,
      );

  /// Calculate feed KPIs
  static FeedKpi calculate({
    required List<FeedConsumptionModel> consumption,
    required List<FeedReceivedModel> received,
    required DateRange range,
    required int totalBirds,
    required double currentStockKg,
  }) {
    final consumedInRange = consumption
        .where((r) => range.contains(r.date))
        .fold<double>(0, (s, r) => s + r.quantityKg);

    final receivedInRange = received
        .where((r) => range.contains(r.date))
        .fold<double>(0, (s, r) => s + r.quantityKg);

    final avgDaily =
        FarmAnalytics.perDay(total: consumedInRange, days: range.days);
    final daysLeft = FarmAnalytics.feedDaysLeft(
      stockKg: currentStockKg,
      avgDailyConsumptionKg: avgDaily,
    );

    return FeedKpi(
      consumedKg: consumedInRange,
      receivedKg: receivedInRange,
      stockKg: currentStockKg,
      avgDailyConsumptionKg: avgDaily,
      daysRemaining: daysLeft,
      level: FarmAnalytics.feedLevel(daysLeft),
      feedPerBird: FarmAnalytics.perBird(
        total: consumedInRange,
        birds: totalBirds,
      ),
    );
  }

  static ComparisonResult<FeedKpi> compare({
    required FeedKpi current,
    required FeedKpi previous,
  }) {
    return ComparisonResult.fromValues(
      current: current,
      previous: previous,
      diff: (a, b) {
        return FarmAnalytics.percentChange(
          current: a.consumedKg,
          previous: b.consumedKg,
        );
      },
    );
  }
}

// ═══════════════════════════════════════════════════════════════
// 4. FINANCIAL KPIs
// ═══════════════════════════════════════════════════════════════

class FinancialKpi {
  final double totalSales; // فواتير البيض من payments
  final double otherRevenue; // إيراد غير البيض من جدول revenue
  final double totalCollected; // amountPaid from payments
  final double totalExpenses;
  final double outstanding; // totalDue - totalPaid
  final double estimatedMargin; // collected - expenses (estimate)

  const FinancialKpi({
    required this.totalSales,
    this.otherRevenue = 0,
    required this.totalCollected,
    required this.totalExpenses,
    required this.outstanding,
    required this.estimatedMargin,
  });

  factory FinancialKpi.empty() => const FinancialKpi(
        totalSales: 0,
        otherRevenue: 0,
        totalCollected: 0,
        totalExpenses: 0,
        outstanding: 0,
        estimatedMargin: 0,
      );

  static FinancialKpi calculate({
    required List<DispatchModel> dispatches,
    required List<PaymentModel> payments,
    required List<ExpenseModel> expenses,
    required DateRange range,
    List<RevenueModel> otherRevenue = const [],
  }) {
    // كل فاتورة تُحتسب مرة واحدة (أقصى totalDue) حتى لا يتضاعف الإيراد
    // عند الدفع بالتقسيط أو عند تعديل السعر/سعر الصرف.
    final invoiceByDispatch = <String, double>{};
    var salesNoDispatch = 0.0;
    for (final p in payments.where((p) => range.contains(p.date))) {
      final did = p.dispatchId;
      if (did == null) {
        salesNoDispatch += p.totalDue;
        continue;
      }
      if (p.totalDue > (invoiceByDispatch[did] ?? 0)) {
        invoiceByDispatch[did] = p.totalDue;
      }
    }
    final sales =
        invoiceByDispatch.values.fold<double>(0, (s, v) => s + v) +
            salesNoDispatch;

    // إيراد غير البيض (دجاج حي، أبنية، معدات) — `eggSales` مستثناة لأن مال
    // البيض في `payments` أعلاه، ولو جمعناه لأُعيد أكبر سطر مرتين.
    final nonEgg = otherRevenue
        .where((r) =>
            range.contains(r.date) && r.category != RevenueCategory.eggSales)
        .fold<double>(0, (s, r) => s + r.amount);

    final collected = payments
        .where((p) => range.contains(p.date))
        .fold<double>(0, (s, p) => s + p.amountPaid);

    final exp = expenses
        .where((e) => range.contains(e.date))
        .fold<double>(0, (s, e) => s + e.amount);

    // المستحق = مجموع (أقصى فاتورة − مجموع مدفوعاتها) لكل فاتورة.
    // يجب أن يطابق ترشيح الفترة نفسه المستخدَم في المبيعات والمقبوضات،
    // وإلا ظهر مستحق كل التاريخ بجانب مبيعات شهر واحد.
    final paidByDispatch = <String, double>{};
    for (final p in payments.where((p) => range.contains(p.date))) {
      final did = p.dispatchId;
      if (did == null) continue;
      paidByDispatch[did] = (paidByDispatch[did] ?? 0) + p.amountPaid;
    }
    final invoiceAll = <String, double>{};
    for (final p in payments.where((p) => range.contains(p.date))) {
      final did = p.dispatchId;
      if (did == null) continue;
      if (p.totalDue > (invoiceAll[did] ?? 0)) invoiceAll[did] = p.totalDue;
    }
    var outstanding = 0.0;
    for (final entry in invoiceAll.entries) {
      final due = entry.value - (paidByDispatch[entry.key] ?? 0);
      if (due > 0) outstanding += due;
    }
    for (final p
        in payments.where((p) => range.contains(p.date) && p.dispatchId == null)) {
      final due = p.totalDue - p.amountPaid;
      if (due > 0) outstanding += due;
    }

    return FinancialKpi(
      totalSales: sales + nonEgg,
      otherRevenue: nonEgg,
      totalCollected: collected,
      totalExpenses: exp,
      outstanding: outstanding,
      estimatedMargin: collected + nonEgg - exp,
    );
  }
}

// ═══════════════════════════════════════════════════════════════
// 5. FLOCK PERFORMANCE
// ═══════════════════════════════════════════════════════════════

class FlockPerformance {
  final String flockId;
  final String breed;
  final int initialCount;
  final int currentCount;
  final int ageDays;
  final String status;
  final ProductionKpi production;
  final MortalityKpi mortality;
  final FeedKpi feed;
  final double eggsPerBird;
  final double feedPerBird;
  final double estimatedRevenue;
  final FlockCost costBreakdown;
  final double estimatedMargin;
  final double costPerEgg;
  final double marginPerEgg;

  const FlockPerformance({
    required this.flockId,
    required this.breed,
    required this.initialCount,
    required this.currentCount,
    required this.ageDays,
    required this.status,
    required this.production,
    required this.mortality,
    required this.feed,
    required this.eggsPerBird,
    required this.feedPerBird,
    required this.estimatedRevenue,
    required this.costBreakdown,
    required this.estimatedMargin,
    required this.costPerEgg,
    required this.marginPerEgg,
  });

  /// Calculate full flock performance
  static FlockPerformance calculate({
    required FlockModel flock,
    required List<EggProductionModel> eggs,
    required List<MortalityModel> mortality,
    required List<FeedConsumptionModel> feedConsumption,
    required List<FeedReceivedModel> feedReceived,
    required List<DispatchModel> dispatches,
    required List<PaymentModel> payments,
    required List<ExpenseModel> expenses,
    List<MedicationModel> medications = const [],
    List<StockAdjustment> stockAdjustments = const [],
    required DateRange range,
    double pricePerEgg = 0,
    OpeningBalanceModel? openingBalance,
  }) {
    final flockEggs = eggs.where((e) => e.flockId == flock.id).toList();
    final flockMortality =
        mortality.where((m) => m.flockId == flock.id).toList();
    final flockFeed =
        feedConsumption.where((f) => f.flockId == flock.id).toList();
    final flockFeedReceived =
        feedReceived.where((f) => f.flockId == flock.id).toList();
    final flockDispatches =
        dispatches.where((d) => d.flockId == flock.id).toList();
    final flockPayments = payments.where((p) {
      return flockDispatches.any((d) => d.id == p.dispatchId);
    }).toList();

    final production = ProductionKpi.calculate(
      records: flockEggs,
      range: range,
      totalBirds: flock.currentCount,
      openingBalanceEggs: openingBalance?.eggsProduced ?? 0,
    );

    final mortalityKpi = MortalityKpi.calculate(
      records: flockMortality,
      range: range,
      totalBirds: flock.currentCount,
      openingBalanceMortality: openingBalance?.mortalityCount ?? 0,
    );

    final feedKpi = FeedKpi.calculate(
      consumption: flockFeed,
      received: flockFeedReceived,
      range: range,
      totalBirds: flock.currentCount,
      currentStockKg: 0,
    );

    // قيمة الفاتورة تُحتسب مرة واحدة لكل تخريج — الدفع بالتقسيط يُسجّل عدة
    // دفعات لنفس الفاتورة، وجمع totalDue المباشر يضاعف الإيراد.
    final invoiceByDispatch = <String, double>{};
    for (final p in flockPayments) {
      final dispatchId = p.dispatchId;
      if (dispatchId == null) continue;
      if (p.totalDue > (invoiceByDispatch[dispatchId] ?? 0)) {
        invoiceByDispatch[dispatchId] = p.totalDue;
      }
    }
    final revenue =
        invoiceByDispatch.values.fold<double>(0, (s, v) => s + v);
    // م11/م12: التكلفة الحقيقية عبر FlockCostCalculator — لا «تقدير علف ×
    // سعر بيضة» (كان مضللاً). المصروفات تُنسب للقطيع بالاسم فقط (§1)،
    // والمصروفات على مستوى المزرعة (flock_id NULL كالرواتب) تُستبعد (§2).
    final cost = FlockCostCalculator.calculate(
      flockId: flock.id,
      feedReceived: flockFeedReceived,
      expenses: expenses,
      medications: medications,
      stockAdjustments: stockAdjustments,
    );
    final totalEggs = production.totalEggs;

    return FlockPerformance(
      flockId: flock.id,
      breed: flock.breed,
      initialCount: flock.initialCount,
      currentCount: flock.currentCount,
      ageDays: DateTime.now().difference(flock.startDate).inDays,
      status: flock.status.name,
      production: production,
      mortality: mortalityKpi,
      feed: feedKpi,
      eggsPerBird: FarmAnalytics.perBird(
        total: production.totalEggs,
        birds: flock.currentCount,
      ),
      feedPerBird: FarmAnalytics.perBird(
        total: feedKpi.consumedKg,
        birds: flock.currentCount,
      ),
      estimatedRevenue: revenue,
      costBreakdown: cost,
      estimatedMargin: revenue - cost.totalCost,
      // م4: المعادلتان المركزيتان بدل قسمتين محليتين ثانيتين.
      costPerEgg: FarmAnalytics.costPerEgg(
        totalCost: cost.totalCost,
        totalEggs: totalEggs,
      ),
      marginPerEgg: FarmAnalytics.marginPerEgg(
        revenue: revenue,
        totalCost: cost.totalCost,
        totalEggs: totalEggs,
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════
// 6. CUSTOMER 360
// ═══════════════════════════════════════════════════════════════

class CustomerAnalytics {
  final String customerId;
  final String name;
  final String phone;
  final int totalDispatches;
  final int totalEggs;
  final double totalSales;
  final double totalPaid;
  final double outstanding;
  final DateTime? lastTransaction;
  final double avgTransaction;
  final String classification; // 'good', 'normal', 'attention'

  const CustomerAnalytics({
    required this.customerId,
    required this.name,
    required this.phone,
    required this.totalDispatches,
    required this.totalEggs,
    required this.totalSales,
    required this.totalPaid,
    required this.outstanding,
    required this.lastTransaction,
    required this.avgTransaction,
    required this.classification,
  });

  static CustomerAnalytics calculate({
    required CustomerModel customer,
    required List<DispatchModel> dispatches,
    required List<PaymentModel> payments,
  }) {
    final custDispatches = dispatches
        .where((d) => d.customerId == customer.id)
        .toList();
    final custPayments = payments
        .where((p) => p.customerId == customer.id)
        .toList();

    // كل فاتورة مرة واحدة (أقصى totalDue) — وإلا يتضاعف إجمالي المبيعات
    // عند التقسيط أو تعديل السعر/سعر الصرف.
    final invoiceByDispatch = <String, double>{};
    final paidByDispatch = <String, double>{};
    var salesNoDispatch = 0.0;
    for (final p in custPayments) {
      final did = p.dispatchId;
      if (did == null) {
        salesNoDispatch += p.totalDue;
        continue;
      }
      if (p.totalDue > (invoiceByDispatch[did] ?? 0)) {
        invoiceByDispatch[did] = p.totalDue;
      }
      paidByDispatch[did] = (paidByDispatch[did] ?? 0) + p.amountPaid;
    }
    final totalSales =
        invoiceByDispatch.values.fold<double>(0, (s, v) => s + v) +
            salesNoDispatch;
    final totalPaid =
        custPayments.fold<double>(0, (s, p) => s + p.amountPaid);
    final totalEggs =
        custDispatches.fold<int>(0, (s, d) => s + d.totalEggs);

    DateTime? lastTx;
    for (final d in custDispatches) {
      if (lastTx == null || d.date.isAfter(lastTx)) lastTx = d.date;
    }
    for (final p in custPayments) {
      if (lastTx == null || p.date.isAfter(lastTx)) lastTx = p.date;
    }

    // متوسط قيمة العملية = إجمالي المبيعات ÷ عدد الفواتير، لا ÷ عدد
    // التخريجات: المبيعات مصدرها الفواتير، فتقسيمها على عدد آخر يقلّل
    // المتوسط بلا سبب (بقض واحد مقابل ثلاث تخريجات ⇒ متوسط thirds).
    final invoiceCount = invoiceByDispatch.length + custPayments
        .where((p) => p.dispatchId == null)
        .length;
    final avgTx = invoiceCount > 0 ? totalSales / invoiceCount : 0.0;

    // المستحق: قيمة كل فاتورة ناقص ما دُفع لها — يُحسب ديناميكياً من
    // المدفوعات ولا يُعتمد على customers.total_debt المخزّن (قد يكون قديماً).
    var outstanding = 0.0;
    for (final e in invoiceByDispatch.entries) {
      final due = e.value - (paidByDispatch[e.key] ?? 0);
      if (due > 0) outstanding += due;
    }
    for (final p in custPayments.where((p) => p.dispatchId == null)) {
      final due = p.totalDue - p.amountPaid;
      if (due > 0) outstanding += due;
    }
    final classification = outstanding > 1000
        ? 'attention'
        : (totalPaid > 0 ? 'good' : 'normal');

    return CustomerAnalytics(
      customerId: customer.id ?? '',
      name: customer.name ?? '',
      phone: customer.phone ?? '',
      totalDispatches: custDispatches.length,
      totalEggs: totalEggs,
      totalSales: totalSales,
      totalPaid: totalPaid,
      outstanding: outstanding,
      lastTransaction: lastTx,
      avgTransaction: avgTx,
      classification: classification,
    );
  }
}

// ═══════════════════════════════════════════════════════════════
// 7. SUPPLIER INTELLIGENCE
// ═══════════════════════════════════════════════════════════════

class SupplierAnalytics {
  final String supplierName;
  final int totalShipments;
  final double totalKg;
  final double totalCost;
  final double avgPricePerKg;
  final DateTime? lastShipment;
  final String feedType;

  /// شحنات بلا سعر — لم تُحتسب في [totalCost].
  final FeedCost feed;

  const SupplierAnalytics({
    required this.supplierName,
    required this.totalShipments,
    required this.totalKg,
    required this.totalCost,
    required this.avgPricePerKg,
    required this.lastShipment,
    required this.feedType,
    this.feed = const FeedCost(0, 0, 0),
  });

  /// Aggregate feed_received by supplier
  static List<SupplierAnalytics> calculateFromFeed({
    required List<FeedReceivedModel> received,
    required DateRange range,
  }) {
    final inRange = received.where((r) => range.contains(r.date)).toList();

    // Group by supplier
    final grouped = <String, List<FeedReceivedModel>>{};
    for (final r in inRange) {
      final supplier = r.supplier ?? 'غير محدد';
      grouped.putIfAbsent(supplier, () => []).add(r);
    }

    return grouped.entries.map((entry) {
      final shipments = entry.value;
      final totalKg =
          shipments.fold<double>(0, (s, r) => s + r.quantityKg);
      final feed = feedCostOf(shipments);
      final totalCost = feed.cost;
      final pricesWithValues =
          shipments.where((r) => r.pricePerKg != null).toList();
      final avgPrice = pricesWithValues.isNotEmpty
          ? pricesWithValues.fold<double>(
                  0, (s, r) => s + r.pricePerKg!) /
              pricesWithValues.length
          : 0.0;

      DateTime? last;
      for (final s in shipments) {
        if (last == null || s.date.isAfter(last)) last = s.date;
      }

      return SupplierAnalytics(
        supplierName: entry.key,
        totalShipments: shipments.length,
        totalKg: totalKg,
        totalCost: totalCost,
        avgPricePerKg: avgPrice,
        lastShipment: last,
        feedType: shipments.first.feedType.name,
        feed: feed,
      );
    }).toList()
      ..sort((a, b) => b.totalCost.compareTo(a.totalCost));
  }
}

// ═══════════════════════════════════════════════════════════════
// 8. COST PER EGG
// ═══════════════════════════════════════════════════════════════

class CostPerEgg {
  final double feedCost;
  final double medicationCost;
  final double expensesCost;
  final double totalCost;
  final int totalEggs;
  final double costPerEgg;

  /// شحنات علف بلا سعر — لم تُحتسب في [totalCost] ولا [costPerEgg].
  final FeedCost feed;

  const CostPerEgg({
    required this.feedCost,
    required this.medicationCost,
    required this.expensesCost,
    required this.totalCost,
    required this.totalEggs,
    required this.costPerEgg,
    this.feed = const FeedCost(0, 0, 0),
  });

  factory CostPerEgg.empty() => const CostPerEgg(
        feedCost: 0,
        medicationCost: 0,
        expensesCost: 0,
        totalCost: 0,
        totalEggs: 0,
        costPerEgg: 0,
      );

  /// Calculate cost per egg for a farm
  ///
  /// Only includes costs that can be attributed to the farm:
  /// - Feed received (price * quantity)
  /// - Medications (سعر الوحدة من المخزون أو `MedicationModel.cost`)
  /// - Expenses (all categories)
  ///
  /// If totalEggs is 0, costPerEgg is 0 (no division by zero).
  ///
  /// م4: التكلفة تُحسب عبر [FlockCostCalculator] — الجهة الوحيدة التي تعرف
  /// أولويات تسعير الأدوية (سعر المخزون ثم `m.cost` ثم «بلا سعر»). كان هنا
  /// `medicationCost: 0` مع تعليق «لا يوجد حقل سعر»، وهو غير صحيح بعد
  /// إضافة `MedicationModel.cost`، فكانت التكلفة الكلية للبيضة أقل من
  /// حقيقتها بصمت.
  static CostPerEgg calculate({
    required List<FeedReceivedModel> feedReceived,
    required List<ExpenseModel> expenses,
    required List<EggProductionModel> eggs,
    required DateRange range,
    List<MedicationModel> medications = const [],
    List<StockAdjustment> stockAdjustments = const [],
    Map<String, double> inventoryUnitPrices = const {},
  }) {
    final feed =
        feedCostOf(feedReceived.where((r) => range.contains(r.date)));

    final totalEggs = eggs
        .where((e) => range.contains(e.date))
        .fold<int>(0, (s, e) => s + e.totalEggs);

    // مستوى المزرعة: كل الشحنات وكل الأدوية والمصروفات العامة (كالرواتب)
    // تدخل، بخلاف تكلفة القطيع التي تستبعد `flock_id == null`.
    final cost = FlockCostCalculator.calculateFarm(
      feedReceived: feedReceived.where((r) => range.contains(r.date)),
      expenses: expenses.where((e) => range.contains(e.date)),
      medications: medications.where((m) => range.contains(m.date)),
      stockAdjustments: stockAdjustments,
      inventoryUnitPrices: inventoryUnitPrices,
    );

    return CostPerEgg(
      feedCost: cost.feedCost,
      medicationCost: cost.medicationCost,
      expensesCost: cost.expensesCost,
      totalCost: cost.totalCost,
      totalEggs: totalEggs,
      costPerEgg:
          FarmAnalytics.costPerEgg(totalCost: cost.totalCost, totalEggs: totalEggs),
      feed: feed,
    );
  }

  /// Calculate cost per egg for a specific flock
  static CostPerEgg calculateForFlock({
    required List<FeedReceivedModel> feedReceived,
    required List<ExpenseModel> expenses,
    required List<EggProductionModel> eggs,
    required DateRange range,
    required String flockId,
    required double flockShareRatio,
    List<MedicationModel> medications = const [],
    List<StockAdjustment> stockAdjustments = const [],
    Map<String, double> inventoryUnitPrices = const {},
  }) {
    final feed = feedCostOf(feedReceived
        .where((r) => range.contains(r.date) && r.flockId == flockId));

    // Shared expenses proportional to flock's egg production
    final totalFarmEggs = eggs
        .where((e) => range.contains(e.date))
        .fold<int>(0, (s, e) => s + e.totalEggs);
    final sharedExpenses = expenses
        .where((e) => range.contains(e.date))
        .fold<double>(0, (s, e) => s + e.amount);
    final flockExpenses = totalFarmEggs > 0
        ? sharedExpenses * flockShareRatio
        : 0.0;

    final flockEggs = eggs
        .where((e) => range.contains(e.date) && e.flockId == flockId)
        .fold<int>(0, (s, e) => s + e.totalEggs);

    // مصروفات القطيع المباشرة + نصيبه من المشتركة؛ الأدوية بسعرها الحقيقي.
    final cost = FlockCostCalculator.calculate(
      flockId: flockId,
      feedReceived: feedReceived
          .where((r) => range.contains(r.date) && r.flockId == flockId),
      expenses: const [],
      medications: medications
          .where((m) => range.contains(m.date) && m.flockId == flockId),
      // التسويات بلا قطيع (`flockId == null`) لا تُنسب لقطيع بعينه: نسبتها
      // لكل قطيع تُضاعف التكلفة بعدد القطعان. تُحتسب في مستوى المزرعة فقط.
      stockAdjustments: stockAdjustments.where((s) => s.flockId == flockId),
      inventoryUnitPrices: inventoryUnitPrices,
    );
    final totalCost = cost.totalCost + flockExpenses;

    return CostPerEgg(
      feedCost: cost.feedCost,
      medicationCost: cost.medicationCost,
      expensesCost: flockExpenses,
      totalCost: totalCost,
      totalEggs: flockEggs,
      costPerEgg:
          FarmAnalytics.costPerEgg(totalCost: totalCost, totalEggs: flockEggs),
      feed: feed,
    );
  }
}

// ═══════════════════════════════════════════════════════════════
// 9. PROFITABILITY PER FLOCK
// ═══════════════════════════════════════════════════════════════

class FlockProfitability {
  final String flockId;
  final String breed;
  final double revenue; // إيرادات البيض: قيمة الفواتير (كل فاتورة مرة واحدة)
  final double collected; // المقبوضات (المحصّل نقداً)
  final double outstanding; // المستحق = revenue - collected
  final double feedCost;
  final double expensesCost;

  /// تكلفة الأدوية بسعرها الحقيقي (`MedicationModel.cost` أو سعر المخزون).
  final double medicationCost;

  final double totalCost;
  final double estimatedMargin;
  final double marginPerEgg;
  final double marginPercent;
  final int totalEggs;
  final String classification; // 'profitable', 'breakeven', 'loss'

  /// هل [revenue] **تقديري** (سعر بيضة × بيض) لأن الفواتير لم تُسجَّل بعد؟
  ///
  /// الفرق مهم للمدير: الإيراد الفعلي يجب أن يبقى من الفواتير؛ التقدير
  /// يجعل الشاشة تتحدث بالبيانات المتاحة، لكن يجب أن يظهر أنه تقدير.
  final bool revenueIsEstimated;

  /// شحنات علف بلا سعر — لم تُحتسب في [feedCost]/[totalCost]، فـ
  /// [estimatedMargin] و[marginPercent] أعلى من الواقع عند وجودها.
  final FeedCost feed;

  const FlockProfitability({
    required this.flockId,
    required this.breed,
    required this.revenue,
    required this.collected,
    required this.outstanding,
    required this.feedCost,
    required this.expensesCost,
    required this.totalCost,
    required this.estimatedMargin,
    required this.marginPerEgg,
    required this.marginPercent,
    required this.totalEggs,
    required this.classification,
    this.medicationCost = 0,
    this.revenueIsEstimated = false,
    this.feed = const FeedCost(0, 0, 0),
  });

  factory FlockProfitability.empty() => const FlockProfitability(
        flockId: '',
        breed: '',
        revenue: 0,
        collected: 0,
        outstanding: 0,
        feedCost: 0,
        expensesCost: 0,
        totalCost: 0,
        estimatedMargin: 0,
        marginPerEgg: 0,
        marginPercent: 0,
        totalEggs: 0,
        classification: 'breakeven',
      );

  /// Calculate profitability for a single flock
  static FlockProfitability calculate({
    required FlockModel flock,
    required List<EggProductionModel> eggs,
    required List<DispatchModel> dispatches,
    required List<PaymentModel> payments,
    required List<FeedReceivedModel> feedReceived,
    required List<ExpenseModel> expenses,
    required DateRange range,
    List<MedicationModel> medications = const [],
    List<StockAdjustment> stockAdjustments = const [],
    Map<String, double> inventoryUnitPrices = const {},
    double pricePerEgg = 0,
    int totalFarmEggs = 0,
    OpeningBalanceModel? openingBalance,
  }) {
    // Revenue: قيمة فواتير البيض — كل فاتورة تُحتسب مرة واحدة
    // حتى لو قُسّط الدفع على عدة سجلات قبض (تُأخذ أقصى totalDue لكل فاتورة).
    final flockDispatches =
        dispatches.where((d) => d.flockId == flock.id).toList();
    final dispatchIds =
        flockDispatches.map((d) => d.id).whereType<String>().toSet();
    // ملاحظة: يجب أن تُرشَّح المدفوعات بنفس `range` الذي تُرشَّح به التكاليف،
    // وإلا قُسِم إيرادٌ تراكمي على تكاليف شهر واحد فظهرت الهامشوة ضخمة.
    // FarmProfitability.calculate يطبّق هذا الترشيح أصلاً.
    final flockPayments = payments
        .where((p) =>
            p.dispatchId != null &&
            dispatchIds.contains(p.dispatchId) &&
            range.contains(p.date))
        .toList();

    final invoiceByDispatch = <String, double>{};
    var collectedTotal = 0.0;
    for (final p in flockPayments) {
      final did = p.dispatchId!;
      if (p.totalDue > (invoiceByDispatch[did] ?? 0)) {
        invoiceByDispatch[did] = p.totalDue;
      }
      collectedTotal += p.amountPaid;
    }
    final invoicedRevenue =
        invoiceByDispatch.values.fold<double>(0, (s, v) => s + v);

    // البيض: حركات الفترة + رصيد الافتتاح في الوضع التراكمي فقط (م11) —
    // نفس قاعدة ProductionKpi حتى لا يختلف «عدد البيض» بين شاشتين.
    final openingEggs = range.mode == ReportMode.cumulative
        ? (openingBalance?.eggsProduced ?? 0)
        : 0;
    final flockEggs = eggs
            .where((e) => range.contains(e.date) && e.flockId == flock.id)
            .fold<int>(0, (s, e) => s + e.totalEggs) +
        openingEggs;
    final farmTotalEggs = totalFarmEggs > 0
        ? totalFarmEggs
        : eggs
            .where((e) => range.contains(e.date))
            .fold<int>(0, (s, e) => s + e.totalEggs);
    final farmExpenses = expenses
        .where((e) => range.contains(e.date))
        .fold<double>(0, (s, e) => s + e.amount);
    final sharedExpenses = farmTotalEggs > 0
        ? farmExpenses * (flockEggs / farmTotalEggs)
        : 0.0;

    // التكلفة الحقيقية: العلف بالسعر الفعلي + الأدوية بسعرها + التسويات.
    final cost = FlockCostCalculator.calculate(
      flockId: flock.id,
      feedReceived: feedReceived.where((r) => range.contains(r.date)),
      expenses: const [],
      medications:
          medications.where((m) => range.contains(m.date) && m.flockId == flock.id),
      // التسويات بلا قطيع تُحتسب على مستوى المزرعة فقط، وإلا تكرّرت في
      // تكلفة كل قطيع بعدد القطعان.
      stockAdjustments: stockAdjustments.where((s) => s.flockId == flock.id),
      inventoryUnitPrices: inventoryUnitPrices,
    );
    // المصروفات المتنوعة تُنسب بالحصّة (قد تكون مشتركة بين القطعان).
    final totalCost = cost.totalCost + sharedExpenses;

    // الإيراد من الفواتير؛ وإن لم تُسجَّل فاتورة بعد يُقدَّر بقيمة البيض
    // بسعر البيع ([pricePerEgg]) مع تعليمه «تقديري» بدل ادّعاء دقة.
    final estimatedRevenue = pricePerEgg > 0 ? flockEggs * pricePerEgg : 0.0;
    final revenueIsEstimated = invoicedRevenue == 0 && estimatedRevenue > 0;
    final revenue = revenueIsEstimated ? estimatedRevenue : invoicedRevenue;
    final outstanding =
        revenueIsEstimated ? 0.0 : invoicedRevenue - collectedTotal;

    final margin = revenue - totalCost;
    final marginPercent = FarmAnalytics.percentOf(part: margin, whole: revenue);

    String classification;
    if (margin > 0) {
      classification = 'profitable';
    } else if (margin.abs() < revenue * 0.05) {
      classification = 'breakeven';
    } else {
      classification = 'loss';
    }

    return FlockProfitability(
      flockId: flock.id,
      breed: flock.breed,
      revenue: revenue,
      collected: collectedTotal,
      outstanding: outstanding,
      feedCost: cost.feedCost,
      expensesCost: sharedExpenses,
      medicationCost: cost.medicationCost,
      totalCost: totalCost,
      estimatedMargin: margin,
      marginPerEgg: FarmAnalytics.marginPerEgg(
        revenue: revenue,
        totalCost: totalCost,
        totalEggs: flockEggs,
      ),
      marginPercent: marginPercent,
      totalEggs: flockEggs,
      classification: classification,
      revenueIsEstimated: revenueIsEstimated,
      feed: feedCostOf(
          feedReceived.where((r) => range.contains(r.date) && r.flockId == flock.id)),
    );
  }

  /// Rank all flocks by profitability
  static List<FlockProfitability> rankAll({
    required List<FlockModel> flocks,
    required List<EggProductionModel> eggs,
    required List<DispatchModel> dispatches,
    required List<PaymentModel> payments,
    required List<FeedReceivedModel> feedReceived,
    required List<ExpenseModel> expenses,
    required DateRange range,
    List<MedicationModel> medications = const [],
    List<StockAdjustment> stockAdjustments = const [],
    Map<String, double> inventoryUnitPrices = const {},
    double pricePerEgg = 0,
    Map<String, OpeningBalanceModel> openingBalances = const {},
  }) {
    final totalFarmEggs = eggs
        .where((e) => range.contains(e.date))
        .fold<int>(0, (s, e) => s + e.totalEggs);

    return flocks.map((flock) {
      return calculate(
        flock: flock,
        eggs: eggs,
        dispatches: dispatches,
        payments: payments,
        feedReceived: feedReceived,
        expenses: expenses,
        medications: medications,
        stockAdjustments: stockAdjustments,
        inventoryUnitPrices: inventoryUnitPrices,
        range: range,
        pricePerEgg: pricePerEgg,
        totalFarmEggs: totalFarmEggs,
        // م11: الرصيد الافتتاحي لكل قطيع على حدة، وإلا صار الرقم التراكمي
        // لقطيع واحد يظهر في كل القطعان.
        openingBalance: openingBalances[flock.id],
      );
    }).toList()
      ..sort((a, b) => b.estimatedMargin.compareTo(a.estimatedMargin));
  }
}

// ═══════════════════════════════════════════════════════════════
// 9b. FARM PROFITABILITY — قائمة دخل على مستوى المزرعة
// ═══════════════════════════════════════════════════════════════

class FarmProfitability {
  final double revenue; // إيراد البيض (قيمة فواتير التخريج، كل فاتورة مرة واحدة)
  final double otherRevenue; // إيراد غير البيض من جدول `revenue` (دجاج حي، أبنية، معدات…)
  final int invoicedDispatches; // عدد الفواتير المسعّرة
  final double collected; // المقبوضات
  final double outstanding; // المستحق
  final double feedCost; // تكلفة العلف (السعر × الكمية)
  final double expensesCost; // المصروفات المتنوعة

  /// تكلفة الأدوية بسعرها الحقيقي (`MedicationModel.cost` أو سعر المخزون).
  /// كانت صفراً في كل تقارير المزرعة قبل م4.
  final double medicationCost;

  final double totalCost;
  final double margin; // الربح = الإيرادات − المصاريف
  final double marginPercent;

  /// شحنات علف بلا سعر — لم تُحتسب في [feedCost]/[totalCost]، فـ
  /// [margin] و[marginPercent] أعلى من الواقع عند وجودها.
  final FeedCost feed;

  const FarmProfitability({
    required this.revenue,
    this.otherRevenue = 0,
    required this.invoicedDispatches,
    required this.collected,
    required this.outstanding,
    required this.feedCost,
    required this.expensesCost,
    required this.totalCost,
    required this.margin,
    required this.marginPercent,
    this.medicationCost = 0,
    this.feed = const FeedCost(0, 0, 0),
  });

  factory FarmProfitability.empty() => const FarmProfitability(
        revenue: 0,
        invoicedDispatches: 0,
        collected: 0,
        outstanding: 0,
        feedCost: 0,
        expensesCost: 0,
        totalCost: 0,
        margin: 0,
        marginPercent: 0,
      );

  /// ملاحظة: التخريج على الويب/الموبايل قد لا يحدد قطيعاً (flock_id فارغ)،
  /// لذا تُحسب إيرادات البيض وإجماليات النقود على مستوى المزرعة لا على مستوى القطيع.
  static FarmProfitability calculate({
    required List<DispatchModel> dispatches,
    required List<PaymentModel> payments,
    required List<FeedReceivedModel> feedReceived,
    required List<ExpenseModel> expenses,
    required DateRange range,
    List<RevenueModel> otherRevenue = const [],
    List<MedicationModel> medications = const [],
    List<StockAdjustment> stockAdjustments = const [],
    Map<String, double> inventoryUnitPrices = const {},
  }) {
    final invoiceByDispatch = <String, double>{};
    var collected = 0.0;
    for (final p in payments.where((p) => range.contains(p.date))) {
      final did = p.dispatchId;
      if (did == null) continue;
      if (p.totalDue > (invoiceByDispatch[did] ?? 0)) {
        invoiceByDispatch[did] = p.totalDue;
      }
      collected += p.amountPaid;
    }
    final eggRevenue =
        invoiceByDispatch.values.fold<double>(0, (s, v) => s + v);
    final outstanding = eggRevenue - collected;

    // إيراد غير البيض يأتي من جدول `revenue` (دجاج حي، أبنية، معدات).
    // `eggSales` تُتجاهل عمداً: مال البيض موجود أصلاً في `payments`، وحساب
    // الاثنين معاً يضاعف أكبر سطر إيراد.
    final nonEgg = otherRevenue
        .where((r) =>
            range.contains(r.date) && r.category != RevenueCategory.eggSales)
        .fold<double>(0, (s, r) => s + r.amount);
    final revenue = eggRevenue + nonEgg;

    final feed =
        feedCostOf(feedReceived.where((r) => range.contains(r.date)));

    // م4: محرّك التكلفة الموحّد — نفس الأرقام التي تعرضها شاشة القطيع،
    // فلا يظهر «ربح المزرعة» أكبر من مجموع أرباح قطعانها بلا تفسير.
    final cost = FlockCostCalculator.calculateFarm(
      feedReceived: feedReceived.where((r) => range.contains(r.date)),
      expenses: expenses.where((e) => range.contains(e.date)),
      medications: medications.where((m) => range.contains(m.date)),
      stockAdjustments: stockAdjustments,
      inventoryUnitPrices: inventoryUnitPrices,
    );

    final totalCost = cost.totalCost;
    final margin = revenue - totalCost;
    final marginPercent = FarmAnalytics.percentOf(part: margin, whole: revenue);

    return FarmProfitability(
      revenue: revenue,
      otherRevenue: nonEgg,
      invoicedDispatches: invoiceByDispatch.length,
      collected: collected,
      outstanding: outstanding,
      feedCost: cost.feedCost,
      expensesCost: cost.expensesCost,
      medicationCost: cost.medicationCost,
      totalCost: totalCost,
      margin: margin,
      feed: feed,
      marginPercent: marginPercent,
    );
  }
}

// ═══════════════════════════════════════════════════════════════
// 10. LOW STOCK ALERTS
// ═══════════════════════════════════════════════════════════════

class StockAlert {
  final String itemId;
  final String itemName;
  final double currentQuantity;
  final double threshold;
  final String unit;
  final String status; // 'normal', 'low', 'critical'
  final double? avgDailyUsage;
  final double? daysRemaining;

  const StockAlert({
    required this.itemId,
    required this.itemName,
    required this.currentQuantity,
    required this.threshold,
    required this.unit,
    required this.status,
    this.avgDailyUsage,
    this.daysRemaining,
  });

  static String classify(double quantity, double threshold) {
    if (quantity <= 0) return 'critical';
    if (quantity <= threshold * 0.5) return 'critical';
    if (quantity <= threshold) return 'low';
    return 'normal';
  }

  static List<StockAlert> calculate({
    required List<InventoryItemModel> items,
    List<InventoryTransactionModel>? transactions,
  }) {
    return items.map((item) {
      final qty = item.quantity ?? 0;
      final threshold = item.lowStockThreshold ?? 0;
      final status = classify(qty, threshold);

      return StockAlert(
        itemId: item.id ?? '',
        itemName: item.name ?? '',
        currentQuantity: qty,
        threshold: threshold,
        unit: item.unit?.name ?? '',
        status: status,
      );
    }).toList()
      ..sort((a, b) {
        const order = {'critical': 0, 'low': 1, 'normal': 2};
        return (order[a.status] ?? 2).compareTo(order[b.status] ?? 2);
      });
  }
}

// ═══════════════════════════════════════════════════════════════
// 11. DAILY TREND DATA (for charts)
// ═══════════════════════════════════════════════════════════════

class DailyTrend {
  final DateTime date;
  final int eggs;
  final int mortality;
  final double feedKg;

  const DailyTrend({
    required this.date,
    required this.eggs,
    required this.mortality,
    required this.feedKg,
  });
}

/// Build daily trend from raw records
List<DailyTrend> buildDailyTrend({
  required List<EggProductionModel> eggs,
  required List<MortalityModel> mortality,
  required List<FeedConsumptionModel> feed,
  required DateRange range,
}) {
  final trends = <String, DailyTrend>{};

  for (final e in eggs.where((r) => range.contains(r.date))) {
    final key = '${e.date.year}-${e.date.month}-${e.date.day}';
    final existing = trends[key];
    trends[key] = DailyTrend(
      date: DateTime(e.date.year, e.date.month, e.date.day),
      eggs: (existing?.eggs ?? 0) + e.totalEggs,
      mortality: existing?.mortality ?? 0,
      feedKg: existing?.feedKg ?? 0,
    );
  }

  for (final m in mortality.where((r) => range.contains(r.date))) {
    final key = '${m.date.year}-${m.date.month}-${m.date.day}';
    final existing = trends[key];
    trends[key] = DailyTrend(
      date: DateTime(m.date.year, m.date.month, m.date.day),
      eggs: existing?.eggs ?? 0,
      mortality: (existing?.mortality ?? 0) + m.count,
      feedKg: existing?.feedKg ?? 0,
    );
  }

  for (final f in feed.where((r) => range.contains(r.date))) {
    final key = '${f.date.year}-${f.date.month}-${f.date.day}';
    final existing = trends[key];
    trends[key] = DailyTrend(
      date: DateTime(f.date.year, f.date.month, f.date.day),
      eggs: existing?.eggs ?? 0,
      mortality: existing?.mortality ?? 0,
      feedKg: (existing?.feedKg ?? 0) + f.quantityKg,
    );
  }

  final sorted = trends.values.toList()
    ..sort((a, b) => a.date.compareTo(b.date));
  return sorted;
}

// ═══════════════════════════════════════════════════════════════
// 12. ANOMALY DETECTION
// ═══════════════════════════════════════════════════════════════

class ProductionAnomaly {
  final DateTime date;
  final int actualEggs;
  final double averageEggs;
  final double dropPercent;
  final String severity; // 'warning', 'critical'

  const ProductionAnomaly({
    required this.date,
    required this.actualEggs,
    required this.averageEggs,
    required this.dropPercent,
    required this.severity,
  });
}

/// Detect production anomalies using 7-day moving average
List<ProductionAnomaly> detectProductionAnomalies({
  required List<EggProductionModel> eggs,
  required int birdCount,
  double warningThreshold = 15,
  double criticalThreshold = 25,
}) {
  if (eggs.length < 7) return [];

  final sorted = List<EggProductionModel>.from(eggs)
    ..sort((a, b) => a.date.compareTo(b.date));

  final anomalies = <ProductionAnomaly>[];

  for (int i = 7; i < sorted.length; i++) {
    // 7-day average before this day
    final window = sorted.sublist(i - 7, i);
    final avg7Day = FarmAnalytics.perDay(
      total: window.fold<int>(0, (s, e) => s + e.totalEggs),
      days: 7,
    );
    final today = sorted[i];

    if (avg7Day <= 0 || birdCount <= 0) continue;

    // m4: نفس معادلة نسبة الإنتاج المستخدمة في كل الشاشات (مصدر واحد).
    final avgRate =
        FarmAnalytics.productionRate(eggs: avg7Day.round(), birdCount: birdCount);
    final todayRate = FarmAnalytics.productionRate(
        eggs: today.totalEggs, birdCount: birdCount);
    final drop = avgRate - todayRate;

    if (drop >= criticalThreshold) {
      anomalies.add(ProductionAnomaly(
        date: today.date,
        actualEggs: today.totalEggs,
        averageEggs: avg7Day,
        dropPercent: drop,
        severity: 'critical',
      ));
    } else if (drop >= warningThreshold) {
      anomalies.add(ProductionAnomaly(
        date: today.date,
        actualEggs: today.totalEggs,
        averageEggs: avg7Day,
        dropPercent: drop,
        severity: 'warning',
      ));
    }
  }

  return anomalies;
}
