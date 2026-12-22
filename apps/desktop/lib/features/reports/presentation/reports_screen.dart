import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:core/core.dart';
import '../../../core/csv_exporter.dart';
import '../../../core/providers.dart';
import '../../../core/analytics_providers.dart';
import '../../../shared/widgets/farm_dropdown.dart';
import '../../../shared/widgets/period_filter.dart';
import '../../auth/providers/auth_provider.dart';

/// شاشة التقارير - ملخص شامل للمدير
class ReportsScreen extends ConsumerStatefulWidget {
  const ReportsScreen({super.key});

  @override
  ConsumerState<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends ConsumerState<ReportsScreen> {
  List<EggProductionModel> _eggs = [];
  List<MortalityModel> _mortality = [];
  List<FeedConsumptionModel> _consumption = [];
  List<PaymentModel> _payments = [];
  List<OpeningBalanceModel> _openingBalances = [];
  List<FlockModel> _flocks = [];
  int _birds = 0;
  double _feedStock = 0;
  bool _loading = true;

  /// نصّ سبب فشل آخر تحميل، أو null عند النجاح. (م4)
  ///
  /// قبل م4 كان `_load()` بلا `try`: أي استثناء من `Future.wait` يهرب من
  /// الدالة ويترك `_loading == true` للأبد، فيرى المستخدم دائرة تحميل لا
  /// تنتهي بلا رسالة ولا زر تصدير. الآن يُطفأ التحميل وتُعرض البانر.
  String? _loadError;

  DateTime _fromDate = DateTime.now().subtract(const Duration(days: 30));
  DateTime _toDate = DateTime.now();
  ReportMode _mode = ReportMode.period;

  String get _farmId => ref.read(authProvider).currentUser?.farmId ?? '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    final eggRepo = ref.read(eggProductionRepositoryProvider);
    final mortRepo = ref.read(mortalityRepositoryProvider);
    final feedRepo = ref.read(feedRepositoryProvider);
    final paymentRepo = ref.read(paymentRepositoryProvider);

    try {
      final results = await Future.wait([
        eggRepo.getAllRecords(
          farmId: _farmId,
          fromDate: _fromDate,
          toDate: _toDate,
        ),
        mortRepo.getAllRecords(
          farmId: _farmId,
          fromDate: _fromDate,
          toDate: _toDate,
        ),
        feedRepo.getAllConsumption(
          farmId: _farmId,
          fromDate: _fromDate,
          toDate: _toDate,
        ),
        paymentRepo.getAll(
          farmId: _farmId,
          fromDate: _fromDate,
          toDate: _toDate,
        ),
        ref.read(flockRepositoryProvider).getFlocks(_farmId, includeEnded: true),
        feedRepo.getCurrentFeedStock(_farmId),
        ref.read(openingBalanceRepositoryProvider).getForFarm(_farmId),
      ]);

      final flocks = results[4] as List<FlockModel>;
      if (!mounted) return;
      setState(() {
        _eggs = results[0] as List<EggProductionModel>;
        _mortality = results[1] as List<MortalityModel>;
        _consumption = results[2] as List<FeedConsumptionModel>;
        _payments = results[3] as List<PaymentModel>;
        _flocks = flocks;
        _birds = flocks
            .where((f) => f.status == FlockStatus.active)
            .fold<int>(0, (s, f) => s + f.currentCount);
        _feedStock = results[5] as double;
        _openingBalances =
            (results[6] as List<OpeningBalanceModel>? ?? const []);
        _loading = false;
      });
    } catch (e) {
      debugPrint('madjana: reports load failed: $e');
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadError = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final totalEggs = _eggs.fold<int>(0, (s, r) => s + r.totalEggs);
    final totalCartons = _eggs.fold<int>(0, (s, r) => s + r.cartons);
    final totalMortality = _mortality.fold<int>(0, (s, r) => s + r.count);
    final totalFeed = _consumption.fold<double>(0, (s, r) => s + r.quantityKg);
    // قيمة البيع مرة واحدة لكل تخريج (أقصى totalDue) — لا مجموع أقساط
    // الدفعة، وإلا تضاعفت المبيعات بعدد الدفعات على نفس الفاتورة.
    final invoiceByDispatch = <String, double>{};
    var dueWithoutDispatch = 0.0;
    for (final p in _payments) {
      final did = p.dispatchId;
      if (did == null) {
        dueWithoutDispatch += p.totalDue;
        continue;
      }
      if (p.totalDue > (invoiceByDispatch[did] ?? 0)) {
        invoiceByDispatch[did] = p.totalDue;
      }
    }
    final totalDue = invoiceByDispatch.values.fold<double>(0, (s, v) => s + v) +
        dueWithoutDispatch;
    final totalCollected = _payments.fold<double>(0, (s, p) => s + p.amountPaid);
    final outstanding = totalDue - totalCollected;
    final avgPerDay = _eggs.isEmpty
        ? 0.0
        : totalEggs / (_toDate.difference(_fromDate).inDays + 1);

    // الأرصدة الافتتاحية للقطعان القديمة (تُضاف إلى المجاميع في وضع
    // «تراكمي» فقط؛ وضع «فترة» يعرض نشاط النطاق وحده — م11).
    // م4: الجمع من نقطة واحدة (`OpeningBalanceTotals`) لا بـ`fold` مكرر هنا.
    final openingTotals = OpeningBalanceTotals.sum(_openingBalances, mode: _mode);
    final openingEggs = openingTotals.eggsProduced;
    final openingFeed = openingTotals.feedConsumedKg;
    final openingMortality = openingTotals.mortalityCount;
    final openingRevenues = openingTotals.totalRevenues;
    final openingPayments = openingTotals.totalPayments;

    final grandEggs = totalEggs + openingEggs;
    final grandMortality = totalMortality + openingMortality;
    final grandFeed = totalFeed + openingFeed;

    // المؤشرات التحليلية
    final days = _toDate.difference(_fromDate).inDays + 1;
    final counts = ref.watch(effectiveFlockCountsProvider(_farmId));
    // عدد الطيور المنتجة فقط ضمن النطاق — إدراج قطيع بلا إنتاج في المقام
    // يُنزّل معدل الإنتاج ظلماً.
    final activeFlocks =
        _flocks.where((f) => f.status == FlockStatus.active).toList();
    final producingIds = _eggs.map((e) => e.flockId).toSet();
    final producingFlocks =
        activeFlocks.where((f) => producingIds.contains(f.id)).toList();
    final allBirds = activeFlocks.fold<int>(
        0,
        (s, f) => s + (counts.value?[f.id] ?? f.currentCount));
    final birds = counts.value == null
        ? _birds
        : (producingFlocks.isNotEmpty
            ? producingFlocks.fold<int>(
                0, (s, f) => s + (counts.value![f.id] ?? f.currentCount))
            : allBirds);
    final prodRate = FarmAnalytics.avgProductionRate(
        totalEggs: totalEggs, birdCount: birds, days: days);
final mortDailyRate = FarmAnalytics.dailyMortalityRate(
    // نفوق الفترة فقط — لا الأرصدة التراكمية (المقام أيام الفترة)
    totalDeaths: totalMortality, birdCount: birds, days: days);
    final feedPerDay = totalFeed / days;
    final feedDaysLeft = FarmAnalytics.feedDaysLeft(
      stockKg: _feedStock,
      avgDailyConsumptionKg: feedPerDay,
    );

    Future<void> exportCsv() async {
      try {
        final path = await CsvExporter.saveCsv(
          fileName:
              'report_${Formatters.formatDate(_fromDate).replaceAll('/', '-')}_${Formatters.formatDate(_toDate).replaceAll('/', '-')}',
          rows: [
            ['التقرير', 'القيمة'],
            ['الوضع', _mode == ReportMode.cumulative ? 'تراكمي' : 'فترة'],
            ['الفترة', '${Formatters.formatDate(_fromDate)} - ${Formatters.formatDate(_toDate)}'],
            ['إجمالي البيض', '$grandEggs'],
            ['إجمالي الكراتين', '$totalCartons'],
            ['المعدل اليومي', avgPerDay.toStringAsFixed(0)],
            ['معدل الإنتاج %', '${prodRate.toStringAsFixed(2)}%'],
            ['الطيور الحية', '$birds'],
            ['إجمالي النفوق', '$grandMortality'],
            ['معدل النفوق اليومي %', '${mortDailyRate.toStringAsFixed(3)}%'],
            ['استهلاك العلف (كغ)', totalFeed.toStringAsFixed(0)],
            ['متوسط استهلاك العلف اليومي (كغ)', feedPerDay.toStringAsFixed(0)],
            [
              'المخزون الحالي يكفي (يوم)',
              feedDaysLeft == null ? 'غير معروف' : feedDaysLeft.toStringAsFixed(1)
            ],
            ['إجمالي المبيعات (المستحق)', Formatters.formatMoney(totalDue)],
            ['المقبوضات', Formatters.formatMoney(totalCollected)],
            ['المبالغ المستحقة', Formatters.formatMoney(outstanding)],
          ],
        );
        if (!context.mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('تم حفظ التقرير: $path')),
        );
      } catch (e) {
        if (!context.mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('فشل التصدير: $e')),
        );
      }
    }

    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          QuickPeriodBar(
            fromDate: _fromDate,
            toDate: _toDate,
            mode: _mode,
            onModeChanged: (mode) => setState(() => _mode = mode),
            onChanged: (period) {
              setState(() {
                _fromDate = period.from;
                _toDate = period.to;
              });
              _load();
            },
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              // مبدّل المدجنة (عند الربط المتعدد)
              const FarmDropdown(),
              OutlinedButton.icon(
                onPressed: () async {
                  final d = await showDatePicker(
                    context: context,
                    initialDate: _fromDate,
                    firstDate: DateTime(2020),
                    lastDate: DateTime.now(),
                  );
                  if (d != null) {
                    setState(() => _fromDate = d);
                    _load();
                  }
                },
                icon: const Icon(Icons.date_range),
                label: Text('من: ${Formatters.formatDate(_fromDate)}'),
              ),
              OutlinedButton.icon(
                onPressed: () async {
                  final d = await showDatePicker(
                    context: context,
                    initialDate: _toDate,
                    firstDate: DateTime(2020),
                    lastDate: DateTime.now(),
                  );
                  if (d != null) {
                    setState(() => _toDate = d);
                    _load();
                  }
                },
                 icon: const Icon(Icons.date_range),
                label: Text('إلى: ${Formatters.formatDate(_toDate)}'),
              ),
              FilledButton.tonalIcon(
                onPressed: _loading ? null : exportCsv,
                icon: const Icon(Icons.file_download_outlined),
                label: const Text('تصدير CSV'),
              ),
            ],
          ),
          const SizedBox(height: 16),
          // م4: فشل التحميل يُعرض صريحاً مع زر إعادة محاولة، بدل دائرة
          // تحميل أبدية أو أرقام صفرية تُقرأ كأنها الحقيقة.
          if (_loadError != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(
                  color: Colors.red.withValues(alpha: 0.08),
                  border: Border.all(color: Colors.red.withValues(alpha: 0.35)),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.error_outline_rounded,
                        color: Colors.red, size: 20),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'تعذّر تحميل بيانات التقرير.\n$_loadError',
                        style: const TextStyle(fontSize: 13, height: 1.5),
                      ),
                    ),
                    TextButton.icon(
                      onPressed: _load,
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      label: const Text('إعادة المحاولة'),
                    ),
                  ],
                ),
              ),
            ),
          // م4: تنبيه ظاهر لوجود أرصدة مجمّعة بلا تواريخ — تُحتسب كرقم
          // تراكمي واحد ولا تُوزَّع، ولا تدخل تقارير الفترات.
          if (openingTotals.hasAggregated || openingTotals.excludedForPeriod)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.orange.withValues(alpha: 0.10),
                  border: Border.all(color: Colors.orange.withValues(alpha: 0.4)),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.info_outline, color: Colors.orange, size: 20),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        openingTotals.excludedForPeriod
                            ? 'أرصدة التجهيز غير محتسبة في وضع «فترة» — '
                                'حوِّل إلى «تراكمي» لتشملها.'
                            : 'تنبيه: أرصدة القطيع القديم إجمالية بلا تواريخ — '
                                'تُحتسب تراكمياً ولا تُوزَّع على أيام.',
                        style: const TextStyle(fontSize: 12.5),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // ملخص الإنتاج
                        _SectionCard(
                          title: 'ملخص الإنتاج',
                          icon: Icons.egg_alt,
                          rows: [
                            ('إجمالي البيض', '${Formatters.formatNumber(grandEggs)} بيضة', null),
                            if (openingEggs > 0)
                              ('منها أرصدة التجهيز', Formatters.formatNumber(openingEggs), Theme.of(context).colorScheme.primary),
                            ('إجمالي الكراتين', Formatters.formatNumber(totalCartons), null),
                            ('المعدل اليومي', '${avgPerDay.toStringAsFixed(0)} بيضة/يوم', null),
                            (
                              'معدل الإنتاج',
                              '${prodRate.toStringAsFixed(1)}%',
                              prodRate >= 80
                                  ? Colors.green
                                  : (prodRate >= 60 ? Colors.orange : Colors.redAccent),
                            ),
                            ('الطيور الحية', Formatters.formatNumber(birds), null),
                          ],
                        ),
                        const SizedBox(height: 16),
                        // ملخص النفوق
                        _SectionCard(
                          title: 'ملخص النفوق',
                          icon: Icons.heart_broken,
                          rows: [
                            ('إجمالي النفوق', Formatters.formatNumber(grandMortality), null),
                            if (openingMortality > 0)
                              ('منها أرصدة التجهيز', Formatters.formatNumber(openingMortality), Theme.of(context).colorScheme.primary),
                            (
                              'معدل النفوق اليومي',
                              '${mortDailyRate.toStringAsFixed(3)}% / يوم',
                              FarmAnalytics.mortalityLevel(mortDailyRate) == 'danger'
                                  ? Colors.redAccent
                                  : (FarmAnalytics.mortalityLevel(mortDailyRate) == 'warning'
                                      ? Colors.orange
                                      : Colors.green),
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),
                        // ملخص العلف
                        _SectionCard(
                          title: 'ملخص العلف',
                          icon: Icons.inventory_2,
                          rows: [
                            ('إجمالي الاستهلاك', '${Formatters.formatNumber(grandFeed.toInt())} كغ', null),
                            if (openingFeed > 0)
                              ('منها أرصدة التجهيز', '${Formatters.formatNumber(openingFeed.toInt())} كغ', Theme.of(context).colorScheme.primary),
                            ('متوسط الاستهلاك اليومي', '${feedPerDay.toStringAsFixed(0)} كغ/يوم', null),
                            (
                              'المخزون الحالي (${Formatters.formatNumber(_feedStock.toInt())} كغ) يكفي',
                              feedDaysLeft == null
                                  ? 'غير معروف'
                                  : '~${feedDaysLeft.toStringAsFixed(1)} يوم',
                              FarmAnalytics.feedLevel(feedDaysLeft) == 'danger'
                                  ? Colors.redAccent
                                  : (FarmAnalytics.feedLevel(feedDaysLeft) == 'warning'
                                      ? Colors.orange
                                      : Colors.green),
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),
                        // الملخص المالي
                        _SectionCard(
                          title: 'الملخص المالي',
                          icon: Icons.payments,
                          financial: true,
                          rows: [
                            ('إجمالي المبيعات (المستحق)', Formatters.formatCurrency(totalDue), null),
                            if (openingRevenues > 0)
                              ('منها إيرادات التجهيز المحصّلة', Formatters.formatCurrency(openingRevenues), Colors.amber),
                            if (openingPayments > 0)
                              ('مدفوعات التجهيز المصروفة', Formatters.formatCurrency(openingPayments), Colors.orange),
                            ('المقبوضات', Formatters.formatCurrency(totalCollected), null),
                            ('المبالغ المستحقة', Formatters.formatCurrency(outstanding),
                                outstanding > 0 ? Colors.deepOrangeAccent : Colors.greenAccent),
                          ],
                        ),
                      ],
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

class _SectionCard extends StatelessWidget {
  final String title;
  final IconData icon;
  final List<(String, String, Color?)> rows;
  final bool financial;

  const _SectionCard({
    required this.title,
    required this.icon,
    required this.rows,
    this.financial = false,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  icon,
                  color: financial ? Colors.greenAccent : Colors.amber,
                ),
                const SizedBox(width: 8),
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
            const Divider(),
            for (final (label, value, colorOverride) in rows)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(label,
                          style: const TextStyle(color: Colors.grey),
                          overflow: TextOverflow.ellipsis),
                    ),
                    const SizedBox(width: 12),
                    Text(
                      value,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                        color: colorOverride ??
                            (financial
                                ? Colors.greenAccent
                                : Theme.of(context).colorScheme.onSurface),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
