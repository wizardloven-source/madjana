import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:core/core.dart';
import '../../../core/csv_exporter.dart';
import '../../../core/providers.dart';
import '../../../core/shell_state.dart';
import '../../../shared/widgets/farm_dropdown.dart';
import '../../../shared/widgets/period_filter.dart';
import '../../auth/providers/auth_provider.dart';

/// شاشة العلف (استهلاك + استلام) - للمدير
class FeedScreen extends ConsumerStatefulWidget {
  const FeedScreen({super.key});

  @override
  ConsumerState<FeedScreen> createState() => _FeedScreenState();
}

class _FeedScreenState extends ConsumerState<FeedScreen> {
  List<FeedConsumptionModel> _consumption = [];
  List<FeedReceivedModel> _received = [];
  List<FlockModel> _flocks = [];
  double _stock = 0;
  bool _loading = true;
  int _tab = 0;
  DateTime _fromDate = DateTime.now().subtract(const Duration(days: 30));
  DateTime _toDate = DateTime.now();
  String _farmName = '';
  double _bagWeightKg = AppConstants.kgPerBag;

  String get _farmId => ref.read(authProvider).currentUser?.farmId ?? '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final feedRepo = ref.read(feedRepositoryProvider);
      final flockRepo = ref.read(flockRepositoryProvider);
      final farmRepo = ref.read(farmRepositoryProvider);
      final consumption = await feedRepo.getAllConsumption(
        farmId: _farmId,
        fromDate: _fromDate,
        toDate: _toDate,
      );
      final received = await feedRepo.getAllReceived(
        farmId: _farmId,
        fromDate: _fromDate,
        toDate: _toDate,
      );
      final stock = await feedRepo.getCurrentFeedStock(_farmId);
      List<FlockModel> flocks = [];
      try {
        flocks = await flockRepo.getFlocks(_farmId, includeEnded: true);
      } catch (e) { debugPrint('madjana: flocks load skipped: $e'); }
      String farmName = '';
      double bagWeightKg = AppConstants.kgPerBag;
      try {
        final farm = await farmRepo.getFarm(_farmId);
        farmName = farm.name;
        bagWeightKg = farm.feedBagWeightKg;
      } catch (e) { debugPrint('madjana: farm load skipped: $e'); }

      if (!mounted) return;
      setState(() {
        _consumption = consumption;
        _received = received;
        _flocks = flocks;
        _stock = stock;
        _farmName = farmName;
        _bagWeightKg = bagWeightKg;
      });
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('تعذّر تحميل البيانات: $e')),
      );
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _showAddConsumptionDialog() async {
    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => _FeedConsumptionDialog(
        flocks: _flocks,
        farmName: _farmName,
        feedBagWeightKg: _bagWeightKg,
      ),
    );
    if (result != null && mounted) {
      final workerId = ref.read(authProvider).currentUser?.uid ?? 'manager';
      final mode = result['mode'] as FeedEntryMode;
      FeedConsumptionModel record;
      final sectionNo = result['section_no'] as int?;
      if (mode == FeedEntryMode.bags) {
        final bags = result['bags'] as int;
        record = FeedConsumptionModel(
          farmId: _farmId,
          flockId: result['flock_id'] as String?,
          date: result['date'] as DateTime,
          entryMode: FeedEntryMode.bags,
          bagsCount: bags,
          quantityKg: bags * _bagWeightKg,
          workerId: workerId,
          sectionNo: sectionNo,
        );
      } else {
        record = FeedConsumptionModel(
          farmId: _farmId,
          flockId: result['flock_id'] as String?,
          date: result['date'] as DateTime,
          entryMode: FeedEntryMode.kg,
          quantityKg: result['quantity_kg'] as double,
          workerId: workerId,
          sectionNo: sectionNo,
        );
      }
      await ref.read(feedRepositoryProvider).saveConsumptionLocal(record);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('تم حفظ استهلاك العلف بنجاح')),
        );
        _load();
      }
    }
  }

  Future<void> _showEditConsumptionDialog(FeedConsumptionModel record) async {
    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => _FeedConsumptionDialog(
        flocks: _flocks,
        farmName: _farmName,
        feedBagWeightKg: _bagWeightKg,
        existing: record,
      ),
    );
    if (result != null && mounted) {
      final mode = result['mode'] as FeedEntryMode;
      FeedConsumptionModel updated;
      final sectionNo = result['section_no'] as int?;
      if (mode == FeedEntryMode.bags) {
        final bags = result['bags'] as int;
        updated = FeedConsumptionModel(
          id: record.id,
          farmId: _farmId,
          flockId: result['flock_id'] as String?,
          date: result['date'] as DateTime,
          entryMode: FeedEntryMode.bags,
          bagsCount: bags,
          quantityKg: bags * _bagWeightKg,
          workerId: record.workerId,
          sectionNo: sectionNo,
          syncStatus: SyncStatus.pending,
        );
      } else {
        updated = FeedConsumptionModel(
          id: record.id,
          farmId: _farmId,
          flockId: result['flock_id'] as String?,
          date: result['date'] as DateTime,
          entryMode: FeedEntryMode.kg,
          quantityKg: result['quantity_kg'] as double,
          workerId: record.workerId,
          sectionNo: sectionNo,
          syncStatus: SyncStatus.pending,
        );
      }
      await ref.read(feedRepositoryProvider).saveConsumptionLocal(updated);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('تم تعديل الاستهلاك بنجاح')),
        );
        _load();
      }
    }
  }

  Future<void> _deleteConsumptionRecord(FeedConsumptionModel record) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('حذف سجل الاستهلاك'),
        content: Text('هل تريد حذف سجل ${Formatters.formatDate(record.date)}؟'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('إلغاء')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error),
            child: const Text('حذف'),
          ),
        ],
      ),
    );
    if (confirm == true && mounted) {
      if (record.id != null) {
        await ref.read(feedRepositoryProvider).deleteConsumptionRecord(record.id!);
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('تم حذف السجل')),
        );
        _load();
      }
    }
  }

  Future<void> _showAddReceivedDialog() async {
    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => _FeedReceivedDialog(
        flocks: _flocks,
        farmName: _farmName,
        feedBagWeightKg: _bagWeightKg,
      ),
    );
    if (result != null && mounted) {
      final farmId = _farmId;
      if (farmId.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('خطأ: لا توجد مدجنة مرتبطة بالحساب')),
        );
        return;
      }
      final record = FeedReceivedModel(
        id: null,
        farmId: farmId,
        flockId: result['flock_id'] as String?,
        date: result['date'] as DateTime,
        entryMode: result['mode'] as FeedEntryMode,
        quantity: result['quantity'] as double,
        quantityKg: result['quantity_kg'] as double,
        feedType: result['feed_type'] as FeedType,
        supplier: result['supplier'] as String?,
        invoiceNumber: result['invoice_number'] as String?,
        notes: result['notes'] as String?,
        sectionNo: result['section_no'] as int?,
        workerId: ref.read(authProvider).currentUser?.uid ?? 'manager',
      );
      await ref.read(feedRepositoryProvider).saveReceivedLocal(record);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('تم حفظ استلام العلف بنجاح')),
        );
        _load();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // إعادة التحميل عند وصول بيانات من أجهزة أخرى
    ref.listen(dataRefreshTickProvider, (_, __) => _load());
    final totalConsumed =
        _consumption.fold<double>(0, (s, r) => s + r.quantityKg);
    final totalReceived =
        _received.fold<double>(0, (s, r) => s + r.quantityKg);

    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          QuickPeriodBar(
            fromDate: _fromDate,
            toDate: _toDate,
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
              Chip(
                label: Text('المخزون الحالي: ${Formatters.formatNumber(_stock.toInt())} كغ'),
                avatar: const Icon(Icons.warehouse, size: 18),
              ),
              Chip(
                label: Text('المستهلك: ${Formatters.formatNumber(totalConsumed.toInt())} كغ'),
                avatar: const Icon(Icons.remove_circle_outline, size: 18),
              ),
              Chip(
                label: Text('المستلم: ${Formatters.formatNumber(totalReceived.toInt())} كغ'),
                avatar: const Icon(Icons.add_circle_outline, size: 18),
              ),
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
                onPressed: _exportCsv,
                icon: const Icon(Icons.file_download_outlined),
                label: const Text('تصدير CSV'),
              ),
              const SizedBox(width: 8),
              if (_tab == 0)
                FilledButton.icon(
                  onPressed: _showAddConsumptionDialog,
                  icon: const Icon(Icons.add),
                  label: const Text('إضافة استهلاك'),
                )
              else
                FilledButton.icon(
                  onPressed: _showAddReceivedDialog,
                  icon: const Icon(Icons.add),
                  label: const Text('إضافة استلام'),
                ),
            ],
          ),
          const SizedBox(height: 16),
          SegmentedButton<int>(
            segments: const [
              ButtonSegment(
                value: 0,
                label: Text('الاستهلاك'),
                icon: Icon(Icons.restaurant),
              ),
              ButtonSegment(
                value: 1,
                label: Text('الاستلام'),
                icon: Icon(Icons.local_shipping),
              ),
            ],
            selected: {_tab},
            onSelectionChanged: (s) => setState(() => _tab = s.first),
          ),
          const SizedBox(height: 16),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _tab == 0
                    ? _consumptionTable()
                    : _receivedTable(),
          ),
        ],
      ),
    );
  }

  Widget _consumptionTable() {
    if (_consumption.isEmpty) {
      return const Center(child: Text('لا توجد بيانات'));
    }
    return SingleChildScrollView(
      child: DataTable(
        headingRowColor: WidgetStatePropertyAll(
          Theme.of(context).colorScheme.surfaceContainerHighest,
        ),
        columns: const [
          DataColumn(label: Text('التاريخ')),
          DataColumn(label: Text('الكمية (كغ)')),
          DataColumn(label: Text('أكياس')),
          DataColumn(label: Text('إجراءات')),
        ],
        rows: [
          for (final r in _consumption)
            DataRow(
              cells: [
                DataCell(Text(Formatters.formatDate(r.date))),
                DataCell(
                  Text(
                    Formatters.formatNumber(r.quantityKg),
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
                DataCell(Text(r.bagsCount == 0 ? '-' : '${r.bagsCount}')),
                DataCell(
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        icon: const Icon(Icons.edit, size: 18),
                        tooltip: 'تعديل',
                        onPressed: () => _showEditConsumptionDialog(r),
                      ),
                      IconButton(
                        icon: Icon(Icons.delete, size: 18, color: Theme.of(context).colorScheme.error),
                        tooltip: 'حذف',
                        onPressed: () => _deleteConsumptionRecord(r),
                      ),
                    ],
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _receivedTable() {
    if (_received.isEmpty) {
      return const Center(child: Text('لا توجد بيانات'));
    }
    return SingleChildScrollView(
      child: DataTable(
        headingRowColor: WidgetStatePropertyAll(
          Theme.of(context).colorScheme.surfaceContainerHighest,
        ),
        columns: const [
          DataColumn(label: Text('التاريخ')),
          DataColumn(label: Text('الكمية (كغ)')),
          DataColumn(label: Text('النوع')),
          DataColumn(label: Text('المورد')),
          DataColumn(label: Text('رقم الفاتورة')),
          DataColumn(label: Text('السعر / كغ')),
        ],
        rows: [
          for (final r in _received)
            DataRow(
              onSelectChanged: (_) => _showPriceDialog(r),
              cells: [
                DataCell(Text(Formatters.formatDate(r.date))),
                DataCell(
                  Text(
                    Formatters.formatNumber(r.quantityKg),
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
                DataCell(Text(_feedTypeLabel(r.feedType))),
                DataCell(Text(r.supplier ?? '-')),
                DataCell(Text(r.invoiceNumber ?? '-')),
                DataCell(_priceCell(r)),
              ],
            ),
        ],
      ),
    );
  }

  Widget _priceCell(FeedReceivedModel r) {
    if (r.pricePerKg == null) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: Colors.orange.shade100,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Text(
          'بانتظار التسعير',
          style: TextStyle(fontSize: 11, color: Colors.orange.shade900),
        ),
      );
    }
    return Tooltip(
      message:
          'الإجمالي: ${Formatters.formatCurrency(r.totalPrice!)}',
              child: Text(' / كغ'),
    );
  }

  /// تسجيل سعر العلف المستلم — ينشئ فاتورة مصروف تلقائياً.
  ///
  /// يعتمد على عملة الإدخال المختارة: إن كانت الليرة يُفتح حقل سعر صرف
  /// وتحوَّل القيمة إلى الدولار (الأساسي للتخزين والعرض). يدعم التسعير
  /// بالكيلوغرام أو بالطن.
  Future<void> _showPriceDialog(FeedReceivedModel r) async {
    final farmId = ref.read(authProvider).currentUser?.farmId;
    AppCurrency currency = AppCurrency.dollar;
    if (farmId != null && farmId.isNotEmpty) {
      try {
        currency = await ref.read(farmRepositoryProvider).getInputCurrency();
      } catch (e) { debugPrint('madjana: input currency skipped: $e'); }
    }
    if (!mounted) return;

    final String feedFarmId =
        (farmId == null || farmId.isEmpty) ? '' : farmId;
    if (feedFarmId.isEmpty) return;

    final priceController = TextEditingController();
    final rateController = TextEditingController(text: '1');
    bool perTon = false;
    double exchangeRate = 1;
    double? totalUsd;

    void prefillPrice() {
      if (r.pricePerKg == null) return;
      final base = r.pricePerKg! *
          (currency == AppCurrency.lira ? exchangeRate : 1);
      priceController.text =
          (perTon ? base * AppConstants.kgPerTon : base)
              .toStringAsFixed(perTon ? 2 : 3);
    }

    prefillPrice();

    double? computeUsdPerKg() {
      final v = double.tryParse(priceController.text);
      if (v == null || v <= 0) return null;
      final perKg = perTon ? v / AppConstants.kgPerTon : v;
      return currency == AppCurrency.lira ? perKg / exchangeRate : perKg;
    }

    void refreshTotal() {
      exchangeRate = double.tryParse(rateController.text) ?? 1;
      if (exchangeRate <= 0) exchangeRate = 1;
      final usdPerKg = computeUsdPerKg();
      totalUsd = usdPerKg == null || usdPerKg <= 0
          ? null
          : usdPerKg * r.quantityKg;
    }

    await showDialog(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: const Text('تسجيل سعر العلف'),
          content: SizedBox(
            width: 380,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('الكمية: ${Formatters.formatNumber(r.quantityKg)} كغ'),
                  if (r.supplier != null && r.supplier!.isNotEmpty)
                    Text('المورد: ${r.supplier}'),
                  if (r.invoiceNumber != null && r.invoiceNumber!.isNotEmpty)
                    Text('فاتورة رقم: ${r.invoiceNumber}'),
                  const SizedBox(height: 16),
                  SegmentedButton<bool>(
                    segments: const [
                      ButtonSegment(
                        value: false,
                        label: Text('سعر الكيلوغرام'),
                      ),
                      ButtonSegment(value: true, label: Text('سعر الطن')),
                    ],
                    selected: {perTon},
                    onSelectionChanged: (s) => setDialogState(() {
                      perTon = s.first;
                      prefillPrice();
                    }),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: priceController,
                    autofocus: true,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(
                      labelText: perTon ? 'سعر الطن' : 'سعر الكيلوغرام',
                      suffixText:
                          '${currency.symbol} / ${perTon ? 'طن' : 'كغ'}',
                      border: const OutlineInputBorder(),
                    ),
                    onChanged: (_) => setDialogState(refreshTotal),
                  ),
                  if (currency == AppCurrency.lira) ...[
                    const SizedBox(height: 12),
                    TextField(
                      controller: rateController,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'سعر الصرف (ل.س مقابل الدولار)',
                        border: OutlineInputBorder(),
                      ),
                      onChanged: (_) => setDialogState(refreshTotal),
                    ),
                  ],
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Theme.of(context)
                          .colorScheme
                          .primaryContainer
                          .withValues(alpha: 0.4),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      children: [
                        const Text('إجمالي الفاتورة:'),
                        const Spacer(),
                        Text(
                          totalUsd == null
                              ? '-'
                              : Formatters.formatCurrency(totalUsd!),
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 16,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    currency == AppCurrency.lira
                        ? 'سيتم إنشاء فاتورة في المصروفات بقيمتها الدولارية '
                            '(بسعر الصرف المدخل) — العرض دائماً بالدولار'
                        : 'سيتم إنشاء فاتورة في المصروفات تلقائياً بالدولار',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () async {
                final usdPerKg = computeUsdPerKg();
                if (usdPerKg == null || usdPerKg <= 0) return;
                try {
                  await ref.read(feedRepositoryProvider).setReceivedPrice(
                        id: r.id!,
                        pricePerKg: usdPerKg,
                      );

                  // فاتورة المصروف — مع تحديث الفاتورة السابقة إن وُجدت
                  final amount = usdPerKg * r.quantityKg;
                  final marker = '[FR:${r.id}]';
                  final expenses = await ref
                      .read(expenseRepositoryProvider)
                      .getExpenses(farmId: feedFarmId);
                  ExpenseModel? existing;
                  for (final e in expenses) {
                    if ((e.description ?? '').contains(marker)) {
                      existing = e;
                      break;
                    }
                  }

                  final description =
                      'فاتورة علف ${r.supplier ?? ''} ${r.invoiceNumber ?? ''} $marker'
                          .trim();
                  if (existing != null) {
                    await ref.read(expenseRepositoryProvider).save(
                          existing.copyWith(
                            date: r.date,
                            amount: amount,
                            description: description,
                          ),
                        );
                  } else {
                    await ref.read(expenseRepositoryProvider).save(
                          ExpenseModel(
                            farmId: feedFarmId,
                            date: r.date,
                            category: ExpenseCategory.feed,
                            description: description,
                            amount: amount,
                            syncStatus: SyncStatus.synced,
                            createdAt: DateTime.now(),
                          ),
                        );
                  }

                  if (!mounted) return;
                  // حارس مستقل لسياق الحوار: `mounted` أعلاه يخصّ
                  // State.context لا dialogContext.
                  if (dialogContext.mounted) Navigator.pop(dialogContext);
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        'تم التسعير وإنشاء فاتورة بمبلغ ${Formatters.formatCurrency(amount)}',
                      ),
                    ),
                  );
                  _load();
                } catch (e) {
                  if (!mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text('فشل التسعير: $e')),
                  );
                }
              },
              child: const Text('حفظ التسعير'),
            ),
          ],
        ),
      ),
    );
  }

  String _feedTypeLabel(FeedType type) {
    switch (type) {
      case FeedType.starter:
        return 'بادئ';
      case FeedType.grower:
        return 'نامي';
      case FeedType.layer:
        return 'بياض';
      case FeedType.main:
        return 'علف رئيسي';
    }
  }

  Future<void> _exportCsv() async {
    try {
      final String fileName;
      final List<List<String>> rows;

      if (_tab == 0) {
        fileName =
            'feed_consumption_${DateTime.now().toIso8601String().split('T').first}';
        rows = [
          ['التاريخ', 'الكمية (كغ)', 'أكياس'],
          for (final r in _consumption)
            [
              Formatters.formatDate(r.date),
              '${r.quantityKg}',
              r.bagsCount == 0 ? '' : '${r.bagsCount}',
            ],
        ];
      } else {
        fileName =
            'feed_received_${DateTime.now().toIso8601String().split('T').first}';
        rows = [
          ['التاريخ', 'الكمية (كغ)', 'النوع', 'المورد', 'رقم الفاتورة', 'سعر الكغ', 'الإجمالي'],
          for (final r in _received)
            [
              Formatters.formatDate(r.date),
              '${r.quantityKg}',
              _feedTypeLabel(r.feedType),
              r.supplier ?? '',
              r.invoiceNumber ?? '',
              r.pricePerKg == null ? '' : Formatters.formatMoney(r.pricePerKg),
              r.totalPrice == null ? '' : Formatters.formatMoney(r.totalPrice),
            ],
        ];
      }

      final path = await CsvExporter.saveCsv(fileName: fileName, rows: rows);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('تم التصدير إلى: $path')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('فشل التصدير: $e')),
      );
    }
  }
}

/// نافذة إدخال استهلاك علف
class _FeedConsumptionDialog extends StatefulWidget {
  final List<FlockModel> flocks;
  final String farmName;
  final double feedBagWeightKg;
  final FeedConsumptionModel? existing;
  const _FeedConsumptionDialog({
    required this.flocks,
    required this.farmName,
    required this.feedBagWeightKg,
    this.existing,
  });
  @override
  State<_FeedConsumptionDialog> createState() => _FeedConsumptionDialogState();
}

class _FeedConsumptionDialogState extends State<_FeedConsumptionDialog> {
  FeedEntryMode _mode = FeedEntryMode.bags;
  DateTime _date = DateTime.now();
  String? _flockId;
  final _bagsCtrl = TextEditingController();
  final _kgCtrl = TextEditingController();
  int? _sectionNo;

  @override
  void initState() {
    super.initState();
    if (widget.existing != null) {
      final e = widget.existing!;
      _mode = e.entryMode;
      _date = e.date;
      _flockId = e.flockId;
      _bagsCtrl.text = e.bagsCount > 0 ? '${e.bagsCount}' : '';
      _kgCtrl.text = '${e.quantityKg}';
      _sectionNo = e.sectionNo;
    }
  }

  /// عدد أقسام القطيع المختار (1 إن لم يُحدَّد قطيع أو كان أحادي القسم).
  int get _sectionCount {
    final flock = widget.flocks.where((f) => f.id == _flockId).firstOrNull;
    final n = flock?.sectionsCount ?? 0;
    return n > 1 ? n : 1;
  }

  /// هل يستحق القطيع المختار إظهار محدِّد القسم؟
  bool get _hasMultipleSections => _sectionCount > 1;

  Widget _buildSectionPicker() {
    if (!_hasMultipleSections) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: DropdownButtonFormField<int>(
        value: _sectionNo,
        decoration: const InputDecoration(
          labelText: 'القسم',
          border: OutlineInputBorder(),
          prefixIcon: Icon(Icons.grid_view),
        ),
        items: [
          const DropdownMenuItem<int>(value: null, child: Text('— كل الأقسام —')),
          for (var i = 1; i <= _sectionCount; i++)
            DropdownMenuItem<int>(value: i, child: Text('قسم $i')),
        ],
        onChanged: (v) => setState(() => _sectionNo = v),
      ),
    );
  }

  double get _computedKg {
    final bags = int.tryParse(_bagsCtrl.text) ?? 0;
    return bags * widget.feedBagWeightKg;
  }

  @override
  void dispose() {
    _bagsCtrl.dispose();
    _kgCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.existing != null ? 'تعديل استهلاك علف' : 'إضافة استهلاك علف'),
      content: SizedBox(
        width: 380,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.primaryContainer.withValues(alpha: 0.4),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  'المدجنة: ${widget.farmName}',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                  textAlign: TextAlign.center,
                ),
              ),
              const SizedBox(height: 12),
              InkWell(
                onTap: () async {
                  final d = await showDatePicker(
                    context: context,
                    initialDate: _date,
                    firstDate: DateTime(2020),
                    lastDate: DateTime.now(),
                  );
                  if (d != null) setState(() => _date = d);
                },
                child: InputDecorator(
                  decoration: const InputDecoration(
                    labelText: 'التاريخ',
                    border: OutlineInputBorder(),
                    prefixIcon: Icon(Icons.calendar_today),
                  ),
                  child: Text(Formatters.formatDate(_date)),
                ),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                value: _flockId,
                decoration: const InputDecoration(
                  labelText: 'المدجنة (القطيع)',
                  border: OutlineInputBorder(),
                ),
                items: [
                  const DropdownMenuItem<String>(
                    value: '',
                    child: Text('— بدون تحديد —'),
                  ),
                  ...widget.flocks
                      .where((f) => f.status == FlockStatus.active)
                      .map((f) =>
                          DropdownMenuItem(value: f.id, child: Text(f.breed)))
                      .toList(),
                ],
                onChanged: (v) => setState(() {
                  _flockId = v;
                  // القسم يخص قطيعاً بعينه؛ تغييره يُبطل اختياراً سابقاً.
                  _sectionNo = null;
                }),
              ),
              const SizedBox(height: 12),
              _buildSectionPicker(),
              SegmentedButton<FeedEntryMode>(
                segments: const [
                  ButtonSegment(value: FeedEntryMode.bags, label: Text('أكياس')),
                  ButtonSegment(value: FeedEntryMode.kg, label: Text('كيلوغرام')),
                ],
                selected: {_mode},
                onSelectionChanged: (s) => setState(() => _mode = s.first),
              ),
              const SizedBox(height: 12),
              if (_mode == FeedEntryMode.bags)
                TextField(
                  controller: _bagsCtrl,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    labelText: 'عدد الأكياس',
                    border: const OutlineInputBorder(),
                    hintText:
                        'كل كيس ${widget.feedBagWeightKg.toStringAsFixed(0)} كجم',
                    suffixText: _computedKg > 0
                        ? '(${_computedKg.toStringAsFixed(0)} كغ)'
                        : null,
                  ),
                )
              else
                TextField(
                  controller: _kgCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'الكمية بالكيلوغرام',
                    border: OutlineInputBorder(),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('إلغاء'),
        ),
        FilledButton(
          onPressed: () {
            if (_mode == FeedEntryMode.bags) {
              final bags = int.tryParse(_bagsCtrl.text) ?? 0;
              if (bags <= 0) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('أدخل عدد الأكياس')),
                );
                return;
              }
              Navigator.pop(context, {
                'mode': FeedEntryMode.bags,
                'date': _date,
                'bags': bags,
                'flock_id': (_flockId ?? '').isEmpty ? null : _flockId,
                'section_no': _sectionNo,
              });
            } else {
              final kg = double.tryParse(_kgCtrl.text) ?? 0;
              if (kg <= 0) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('أدخل الكمية')),
                );
                return;
              }
              Navigator.pop(context, {
                'mode': FeedEntryMode.kg,
                'date': _date,
                'quantity_kg': kg,
                'flock_id': (_flockId ?? '').isEmpty ? null : _flockId,
                'section_no': _sectionNo,
              });
            }
          },
          child: const Text('حفظ'),
        ),
      ],
    );
  }
}
/// نافذة إدخال استلام علف
class _FeedReceivedDialog extends StatefulWidget {
  final List<FlockModel> flocks;
  final String farmName;
  final double feedBagWeightKg;
  const _FeedReceivedDialog({
    required this.flocks,
    required this.farmName,
    required this.feedBagWeightKg,
  });
  @override
  State<_FeedReceivedDialog> createState() => _FeedReceivedDialogState();
}

class _FeedReceivedDialogState extends State<_FeedReceivedDialog> {
  FeedEntryMode _mode = FeedEntryMode.bags;
  DateTime _date = DateTime.now();
  String? _flockId;
  final _quantityCtrl = TextEditingController();
  FeedType? _feedType;
  final _supplierCtrl = TextEditingController();
  final _invoiceCtrl = TextEditingController();
  final _notesCtrl = TextEditingController();
  int? _sectionNo;

  /// عدد أقسام القطيع المختار (1 إن لم يُحدَّد قطيع أو كان أحادي القسم).
  int get _sectionCount {
    final flock = widget.flocks.where((f) => f.id == _flockId).firstOrNull;
    final n = flock?.sectionsCount ?? 0;
    return n > 1 ? n : 1;
  }

  bool get _hasMultipleSections => _sectionCount > 1;

  Widget _buildSectionPicker() {
    if (!_hasMultipleSections) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: DropdownButtonFormField<int>(
        value: _sectionNo,
        decoration: const InputDecoration(
          labelText: 'القسم',
          border: OutlineInputBorder(),
          prefixIcon: Icon(Icons.grid_view),
        ),
        items: [
          const DropdownMenuItem<int>(value: null, child: Text('— كل الأقسام —')),
          for (var i = 1; i <= _sectionCount; i++)
            DropdownMenuItem<int>(value: i, child: Text('قسم $i')),
        ],
        onChanged: (v) => setState(() => _sectionNo = v),
      ),
    );
  }

  double get _quantityKg {
    final qty = double.tryParse(_quantityCtrl.text) ?? 0;
    return switch (_mode) {
      FeedEntryMode.bags => qty * widget.feedBagWeightKg,
      FeedEntryMode.kg => qty,
      FeedEntryMode.ton => qty * AppConstants.kgPerTon,
    };
  }

  @override
  void dispose() {
    _quantityCtrl.dispose();
    _supplierCtrl.dispose();
    _invoiceCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('إضافة استلام علف'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.primaryContainer.withValues(alpha: 0.4),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  'المدجنة: ${widget.farmName}',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                  textAlign: TextAlign.center,
                ),
              ),
              const SizedBox(height: 12),
              // التاريخ
              InkWell(
                onTap: () async {
                  final d = await showDatePicker(
                    context: context,
                    initialDate: _date,
                    firstDate: DateTime(2020),
                    lastDate: DateTime.now(),
                  );
                  if (d != null) setState(() => _date = d);
                },
                child: InputDecorator(
                  decoration: const InputDecoration(
                    labelText: 'التاريخ',
                    border: OutlineInputBorder(),
                    prefixIcon: Icon(Icons.calendar_today),
                  ),
                  child: Text(Formatters.formatDate(_date)),
                ),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                value: _flockId,
                decoration: const InputDecoration(
                  labelText: 'المدجنة (القطيع)',
                  border: OutlineInputBorder(),
                ),
                items: [
                  const DropdownMenuItem<String>(
                    value: '',
                    child: Text('— بدون تحديد —'),
                  ),
                  ...widget.flocks
                      .where((f) => f.status == FlockStatus.active)
                      .map((f) =>
                          DropdownMenuItem(value: f.id, child: Text(f.breed)))
                      .toList(),
                ],
                onChanged: (v) => setState(() {
                  _flockId = v;
                  _sectionNo = null;
                }),
              ),
              const SizedBox(height: 12),
              _buildSectionPicker(),
              // نوع الوحدة
              SegmentedButton<FeedEntryMode>(
                segments: const [
                  ButtonSegment(value: FeedEntryMode.bags, label: Text('أكياس')),
                  ButtonSegment(value: FeedEntryMode.kg, label: Text('كيلوغرام')),
                  ButtonSegment(value: FeedEntryMode.ton, label: Text('طن')),
                ],
                selected: {_mode},
                onSelectionChanged: (s) => setState(() => _mode = s.first),
              ),
              const SizedBox(height: 12),
              // الكمية
              TextField(
                controller: _quantityCtrl,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  labelText: 'الكمية (${switch (_mode) {
                    FeedEntryMode.bags => 'أكياس',
                    FeedEntryMode.kg => 'كغ',
                    FeedEntryMode.ton => 'طن',
                  }})',
                  border: const OutlineInputBorder(),
                  suffixText: _mode == FeedEntryMode.bags
                      ? '(${_quantityKg.toStringAsFixed(0)} كغ)'
                      : _mode == FeedEntryMode.ton
                          ? '(${_quantityKg.toStringAsFixed(0)} كغ)'
                          : null,
                ),
              ),
              const SizedBox(height: 12),
              // نوع العلف
              DropdownButtonFormField<FeedType>(
                value: _feedType,
                decoration: const InputDecoration(
                  labelText: 'نوع العلف',
                  border: OutlineInputBorder(),
                ),
                items: FeedType.values.map((type) {
                  final label = switch (type) {
                    FeedType.starter => 'بادئ',
                    FeedType.grower => 'نامي',
                    FeedType.layer => 'بيّاض',
                    FeedType.main => 'علف رئيسي',
                  };
                  return DropdownMenuItem(value: type, child: Text(label));
                }).toList(),
                onChanged: (v) => setState(() => _feedType = v),
              ),
              const SizedBox(height: 12),
              // المورد
              TextField(
                controller: _supplierCtrl,
                decoration: const InputDecoration(
                  labelText: 'اسم المورد (اختياري)',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              // رقم الفاتورة
              TextField(
                controller: _invoiceCtrl,
                decoration: const InputDecoration(
                  labelText: 'رقم الفاتورة (اختياري)',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              // ملاحظات
              TextField(
                controller: _notesCtrl,
                maxLines: 2,
                decoration: const InputDecoration(
                  labelText: 'ملاحظات (اختياري)',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('إلغاء'),
        ),
        FilledButton(
          onPressed: () {
            final quantity = double.tryParse(_quantityCtrl.text) ?? 0;
            if (quantity <= 0) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('أدخل الكمية')),
              );
              return;
            }
            if (_feedType == null) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('اختر نوع العلف')),
              );
              return;
            }
            Navigator.pop(context, {
              'mode': _mode,
              'date': _date,
              'quantity': quantity,
              'quantity_kg': _quantityKg,
              'feed_type': _feedType!,
              'flock_id': (_flockId ?? '').isEmpty ? null : _flockId,
              'supplier': _supplierCtrl.text.isEmpty ? null : _supplierCtrl.text,
              'invoice_number': _invoiceCtrl.text.isEmpty ? null : _invoiceCtrl.text,
              'notes': _notesCtrl.text.isEmpty ? null : _notesCtrl.text,
              'section_no': _sectionNo,
            });
          },
          child: const Text('حفظ'),
        ),
      ],
    );
  }
}
