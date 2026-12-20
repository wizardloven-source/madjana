import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:core/core.dart';
import '../../../core/csv_exporter.dart';
import '../../../core/providers.dart';
import '../../../core/shell_state.dart';
import '../../../shared/widgets/period_filter.dart';
import '../../auth/providers/auth_provider.dart';

/// شاشة التخريج والقبض - للمدير فقط
///
/// يرى المدير فواتير التخريج (الكميات التي أدخلها العامل)
/// ويسجل سعر الكرتون والمبالغ المقبوضة.
class DispatchScreen extends ConsumerStatefulWidget {
  const DispatchScreen({super.key});

  @override
  ConsumerState<DispatchScreen> createState() => _DispatchScreenState();
}

class _DispatchScreenState extends ConsumerState<DispatchScreen> {
  List<DispatchModel> _dispatches = [];
  List<FlockModel> _flocks = [];
  Map<String, CustomerModel> _customers = {};
  List<PaymentModel> _payments = [];
  bool _loading = true;
  int _currentStock = 0;
  DateTime _fromDate = DateTime(2020);
  DateTime _toDate = DateTime.now();
  String _search = '';
  String _farmName = '';

  String get _farmId => ref.read(authProvider).currentUser?.farmId ?? '';
  String get _managerId => ref.read(authProvider).currentUser?.uid ?? '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final dispatchRepo = ref.read(dispatchRepositoryProvider);
      final paymentRepo = ref.read(paymentRepositoryProvider);
      final eggRepo = ref.read(eggProductionRepositoryProvider);
      final farmRepo = ref.read(farmRepositoryProvider);
      final flockRepo = ref.read(flockRepositoryProvider);

      final dispatches = await dispatchRepo.getAll(farmId: _farmId);
      final customers = await dispatchRepo.getCustomers(_farmId);
      final payments = await paymentRepo.getAll(farmId: _farmId);
      String farmName = '';
      try {
        final farm = await farmRepo.getFarm(_farmId);
        farmName = farm.name;
      } catch (e) { debugPrint('madjana: farm name load skipped: $e'); }

      List<FlockModel> flocks = [];
      try {
        flocks = await flockRepo.getFlocks(_farmId, includeEnded: true);
      } catch (e) { debugPrint('madjana: flocks load skipped: $e'); }

      // المخزون الحي = كل الإنتاج - كل التخريج + صافي رصيد القطعان القديمة
      try {
        final produced =
            await eggRepo.getAllRecords(farmId: _farmId);
        var stock = produced.fold<int>(0, (s, e) => s + e.totalEggs) -
            dispatches.fold<int>(0, (s, d) => s + d.totalEggs);
        // تضمين رصيد القطعان القديمة (opening balances) كما في لوحة التحكم.
        // م4: صافي البيض من نقطة واحدة بدل صيغة موازية ثانية.
        final openingNet = OpeningBalanceTotals.sum(
          await ref.read(openingBalanceRepositoryProvider).getForFarm(_farmId),
        ).netEggs;
        stock += openingNet;
        if (stock < 0) stock = 0;
        _currentStock = stock;
      } catch (e) { debugPrint('madjana: stock calc skipped: $e'); }

      if (!mounted) return;
      setState(() {
        _dispatches = dispatches;
        _flocks = flocks;
        _customers = {for (final c in customers) c.id! : c};
        _payments = payments;
        _farmName = farmName;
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

  /// الفواتير بعد فلاتر الفترة والبحث
  List<DispatchModel> get _filtered {
    var list = _dispatches.where((d) {
      final inRange = !d.date.isBefore(DateTime(
              _fromDate.year, _fromDate.month, _fromDate.day)) &&
          !d.date.isAfter(DateTime(
              _toDate.year, _toDate.month, _toDate.day, 23, 59, 59));
      if (!inRange) return false;
      if (_search.isEmpty) return true;
      return _customerName(d.customerId).contains(_search);
    }).toList();

    list.sort((a, b) => b.date.compareTo(a.date));
    return list;
  }

  /// فتح نافذة تسجيل القبض / تعديل الفاتورة
  ///
  /// - أول مرة (لا توجد مدفوعات): إنشاء سجل جديد.
  /// - تعديل السعر/سعر الصرف مع ترك المقبوض فارغاً: UPDATE للسجلات
  ///   الموجودة فقط (لا سجل جديد) ويظهر الفرق زيادة/خصماً على ذمة الزبون.
  /// - تعديل السعر + مبلغ مقبوض جديد: تحديث الفاتورة أولاً ثم إضافة دفعة.
  /// - مبلغ جديد فقط: إضافة دفعة تقسيط جديدة.
  Future<void> _recordPayment(DispatchModel dispatch) async {
    final paymentRepo = ref.read(paymentRepositoryProvider);
    final existing = _payments.where((p) => p.dispatchId == dispatch.id).toList();
    final oldTotal = existing.isEmpty
        ? 0.0
        : existing.map((p) => p.totalDue).reduce((a, b) => a > b ? a : b);
    final paidSoFar =
        existing.fold<double>(0, (s, p) => s + p.amountPaid);
    final inputCurrency =
        await ref.read(farmRepositoryProvider).getInputCurrency();
    if (!mounted) return;

    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => _PaymentDialog(
        dispatch: dispatch,
        customer: _customers[dispatch.customerId],
        existingPayments: existing,
        defaultCurrency: inputCurrency,
      ),
    );

    if (result != null && mounted) {
      final newTotal = result['totalDue'] as double;
      final newPaid = result['amountPaid'] as double;
      final newPrice = result['price'] as double;
      final newCurrency = result['currency'] as AppCurrency;
      final newRate = result['exchangeRate'] as double?;
      final isPureEdit =
          existing.isNotEmpty && newPaid <= 0.001;
      // المرجع: سجل الفاتورة (أقصى إجمالي) — تُقارن بنوده مباشرة
      // (السعر/العملة/الصرف) لا الإجمالي فقط، حتى لا تبتلع عتبة التقريب
      // تصحيحات صغيرة مثل 389950 ← 390000.
      final refPay = existing.isNotEmpty
          ? existing.reduce((a, b) => a.totalDue >= b.totalDue ? a : b)
          : null;
      final priceChanged = refPay != null &&
          ((newPrice - refPay.pricePerCarton).abs() > 1e-9 ||
              newCurrency != refPay.currency ||
              (newCurrency == AppCurrency.lira &&
                  ((newRate ?? 0) - (refPay.exchangeRate ?? 0)).abs() >
                      1e-9) ||
              (newTotal - oldTotal).abs() > 0.001);

      if (isPureEdit) {
        // ─── تعديل فقط: لا سجل جديد ───
        if (!priceChanged) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('لا يوجد أي تغيير للحفظ')),
          );
          return;
        }
        await paymentRepo.updateInvoiceForDispatch(
          dispatchId: dispatch.id!,
          pricePerCarton: newPrice,
          totalDue: newTotal,
          currency: newCurrency,
          exchangeRate: newRate,
        );
        final diff = newTotal - oldTotal;
        ref.read(dataRefreshTickProvider.notifier).state++;
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                diff > 0
                    ? 'تم تعديل الفاتورة: +${Formatters.formatCurrency(diff)} تُضاف لذمة الزبون'
                    : 'تم تعديل الفاتورة: ${Formatters.formatCurrency(diff)} تُخصم من ذمة الزبون',
              ),
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
        _load();
        return;
      }

      if (priceChanged) {
        // ─── تعديل السعر + دفعة جديدة: حدّث الفاتورة أولاً ───
        await paymentRepo.updateInvoiceForDispatch(
          dispatchId: dispatch.id!,
          pricePerCarton: newPrice,
          totalDue: newTotal,
          currency: newCurrency,
          exchangeRate: newRate,
        );
      }

      final payment = PaymentModel(
        farmId: _farmId,
        dispatchId: dispatch.id,
        customerId: dispatch.customerId,
        date: DateTime.now(),
        pricePerCarton: newPrice,
        totalDue: newTotal,
        amountPaid: newPaid,
        paymentMethod: result['method'] as PaymentMethod,
        currency: newCurrency,
        exchangeRate: newRate,
        notes: result['notes'] as String?,
        managerId: _managerId,
      );

      await paymentRepo.save(payment);
      ref.read(dataRefreshTickProvider.notifier).state++;
      if (mounted) {
        final diff = priceChanged ? newTotal - oldTotal : 0.0;
        var msg = 'تم تسجيل القبض بنجاح';
        if (priceChanged) {
          msg += diff > 0
              ? ' (تعديل الفاتورة: +${Formatters.formatCurrency(diff)} على ذمة الزبون)'
              : ' (تعديل الفاتورة: ${Formatters.formatCurrency(diff)} خصم من الذمة)';
        } else if (existing.isNotEmpty) {
          final remaining = newTotal - (paidSoFar + newPaid);
          msg += remaining > 0.001
              ? ' (المتبقي: ${Formatters.formatCurrency(remaining)})'
              : ' (اكتمل السداد)';
        }
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(msg), behavior: SnackBarBehavior.floating),
        );
      }
      _load();
    }
  }

  String _customerName(String? id) =>
      id == null ? '-' : (_customers[id]?.name ?? '-');

  /// حذف تخريج لم يُزامن بعد (سجل محلي فقط لم يصل للقاعدة)
  Future<void> _deleteLocalDispatch(DispatchModel dispatch) async {
    if (dispatch.syncStatus == SyncStatus.synced) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('حذف سجل التخريج'),
        content: Text(
          'هذا التخريج (${Formatters.formatDate(dispatch.date)}، '
          '${_customerName(dispatch.customerId)}) لم يصل للقاعدة بعد.\n'
          'حذفه نهائياً من هذا الجهاز؟',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('حذف'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await ref.read(dispatchRepositoryProvider).deleteLocalOnly(dispatch.id!);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('تم حذف السجل المحلي بنجاح')),
    );
    _load();
  }

  Future<void> _showAddDispatchDialog() async {
    if (_customers.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('أضف زبائناً أولاً من شاشة الزبائن')),
      );
      return;
    }
    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => _DispatchEntryDialog(
        customers: _customers.values.toList(),
        flocks: _flocks,
        currentStock: _currentStock,
        farmName: _farmName,
      ),
    );
    if (result != null && mounted) {
      final workerId = ref.read(authProvider).currentUser?.uid ?? 'manager';
      final record = DispatchModel(
        farmId: _farmId,
        flockId: result['flock_id'] as String?,
        date: result['date'] as DateTime,
        customerId: result['customer_id'] as String,
        cartons: result['cartons'] as int,
        trays: result['trays'] as int,
        trayWeightKg: result['tray_weight_kg'] as double?,
        notes: result['notes'] as String?,
        workerId: workerId,
      );
      // P0-03: Check withdrawal period before dispatching
      final medications = await ref.read(medicationRepositoryProvider).getAll(
        farmId: _farmId,
      );
      final now = DateTime.now();
      for (final med in medications) {
        // withdrawalDays غير قابلة للعدم (الافتراضي 0 = لا فترة سحب).
        if (med.flockId == record.flockId && med.withdrawalDays > 0) {
          final withdrawalEndDate =
              med.date.add(Duration(days: med.withdrawalDays));
          if (now.isBefore(withdrawalEndDate)) {
            final daysRemaining = withdrawalEndDate.difference(now).inDays;
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    'فترة سحب الدواء "${med.medicineName}" لم تنته بعد '
                    '($daysRemaining يوم متبقي). '
                    'لا يمكن بيع البيض حتى ${withdrawalEndDate.day}/${withdrawalEndDate.month}/${withdrawalEndDate.year}',
                  ),
                  backgroundColor: Colors.red,
                  duration: const Duration(seconds: 5),
                ),
              );
            }
            return;
          }
        }
      }
      // الحفظ يمرّ على حالة الاستخدام ليُنشئ سجل الفاتورة (بقيمة صفر) الذي
      // تعتمد عليه تقارير الإيراد والربحية. الفحص أعلاه يبقى كطبقة أولى
      // ورسالته أدق للمستخدم.
      final saveResult =
          await ref.read(dispatchSaveUseCaseProvider).call(record);
      if (!mounted) return;
      if (!saveResult.success) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(saveResult.error ?? 'فشل الحفظ'),
            backgroundColor: Colors.red,
            duration: const Duration(seconds: 5),
          ),
        );
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('تم حفظ التخريج بنجاح')),
      );
      _load();
    }
  }

  Future<void> _exportCsv() async {
    try {
      final path = await CsvExporter.saveCsv(
        fileName:
            'dispatches_${DateTime.now().toIso8601String().split('T').first}',
        rows: [
          ['التاريخ', 'الزبون', 'كراتين', 'أطباق', 'إجمالي البيض', 'وزن الصحن (كغ)', 'وزن البيضة (غم)', 'الحالة'],
          for (final d in _filtered)
            [
              Formatters.formatDate(d.date),
              _customerName(d.customerId),
              '${d.cartons}',
              '${d.trays}',
              '${d.totalEggs}',
              d.trayWeightKg?.toStringAsFixed(2) ?? '',
              d.avgEggWeightGrams?.toStringAsFixed(1) ?? '',
              _statusLabel(d.paymentStatus),
            ],
        ],
      );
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

  String _statusLabel(PaymentStatus status) {
    switch (status) {
      case PaymentStatus.unpaid:
        return 'غير مدفوع';
      case PaymentStatus.partial:
        return 'مدفوع جزئياً';
      case PaymentStatus.paid:
        return 'مدفوع';
    }
  }

  Color _statusColor(PaymentStatus status) {
    switch (status) {
      case PaymentStatus.unpaid:
        return Colors.redAccent;
      case PaymentStatus.partial:
        return Colors.orangeAccent;
      case PaymentStatus.paid:
        return Colors.greenAccent;
    }
  }

  @override
  Widget build(BuildContext context) {
    // إعادة التحميل عند وصول بيانات من أجهزة أخرى
    ref.listen(dataRefreshTickProvider, (_, __) => _load());
    final filtered = _filtered;
    final totalEggs = filtered.fold<int>(0, (s, d) => s + d.totalEggs);
    final totalCartons = filtered.fold<int>(0, (s, d) => s + d.cartons);
    final unpaidCount = filtered
        .where((d) => d.paymentStatus != PaymentStatus.paid)
        .length;

    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // لوحة المخزون الحي + الإجماليات
          Wrap(
            spacing: 12,
            runSpacing: 12,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                decoration: BoxDecoration(
                  color: Colors.teal.withValues(alpha: 0.12),
                  border: Border.all(color: Colors.teal),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.egg, color: Colors.teal),
                    const SizedBox(width: 8),
                    Text(
                      'مخزون البيض الحي: ${Formatters.formatNumber(_currentStock)} بيضة',
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        color: Colors.teal,
                      ),
                    ),
                  ],
                ),
              ),
              Chip(
                label: Text('فواتير: ${filtered.length}'),
                avatar: const Icon(Icons.receipt_long, size: 18),
              ),
              Chip(
                label:
                    Text('كراتين: ${Formatters.formatNumber(totalCartons)}'),
                avatar: const Icon(Icons.inventory, size: 18),
              ),
              Chip(
                label: Text('إجمالي البيض: ${Formatters.formatNumber(totalEggs)}'),
                avatar: const Icon(Icons.egg_alt, size: 18),
              ),
              if (unpaidCount > 0)
                Chip(
                  label: Text('غير مدفوعة: $unpaidCount'),
                  avatar: const Icon(Icons.money_off, size: 18),
                  backgroundColor: Colors.redAccent.withValues(alpha: 0.12),
                ),
            ],
          ),
          const SizedBox(height: 12),

          // فلاتر الفترة والبحث
          Wrap(
            spacing: 12,
            runSpacing: 12,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              QuickPeriodBar(
                fromDate: _fromDate,
                toDate: _toDate,
                onChanged: (period) =>
                    setState(() {
                      _fromDate = period.from;
                      _toDate = period.to;
                    }),
              ),
              OutlinedButton.icon(
                onPressed: () async {
                  final d = await showDatePicker(
                    context: context,
                    initialDate: _fromDate,
                    firstDate: DateTime(2020),
                    lastDate: DateTime.now(),
                  );
                  if (d != null) setState(() => _fromDate = d);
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
                  if (d != null) setState(() => _toDate = d);
                },
                icon: const Icon(Icons.date_range),
                label: Text('إلى: ${Formatters.formatDate(_toDate)}'),
              ),
              SizedBox(
                width: 220,
                child: TextField(
                  onChanged: (v) => setState(() => _search = v.trim()),
                  decoration: InputDecoration(
                    hintText: 'بحث باسم الزبون...',
                    isDense: true,
                    prefixIcon: const Icon(Icons.search, size: 20),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                    contentPadding: const EdgeInsets.symmetric(vertical: 8),
                  ),
                ),
              ),
              FilledButton.tonalIcon(
                onPressed: filtered.isEmpty ? null : _exportCsv,
                icon: const Icon(Icons.file_download_outlined),
                label: const Text('تصدير CSV'),
              ),
              const SizedBox(width: 8),
              FilledButton.icon(
                onPressed: _showAddDispatchDialog,
                icon: const Icon(Icons.add),
                label: const Text('إضافة تخريج'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            'اضغط على أي فاتورة لتعيين سعر الكرتون وتسجيل المبلغ المقبوض',
            style: TextStyle(color: Colors.grey.shade400, fontSize: 13),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : filtered.isEmpty
                    ? const Center(child: Text('لا توجد فواتير تخريج مطابقة'))
                    : SingleChildScrollView(
                        child: DataTable(
                          headingRowColor: WidgetStatePropertyAll(
                            Theme.of(context).colorScheme.surfaceContainerHighest,
                          ),
                          columns: const [
                            DataColumn(label: Text('التاريخ')),
                            DataColumn(label: Text('الزبون')),
                            DataColumn(label: Text('كراتين')),
                            DataColumn(label: Text('أطباق')),
                            DataColumn(label: Text('إجمالي البيض')),
                            DataColumn(label: Text('وزن الصحن')),
                            DataColumn(label: Text('الحالة')),
                            DataColumn(label: Text('إجراء')),
                          ],
                          rows: [
                            for (final d in filtered)
                              DataRow(
                                onSelectChanged: (_) => _recordPayment(d),
                                cells: [
                                  DataCell(Text(Formatters.formatDate(d.date))),
                                  DataCell(Text(_customerName(d.customerId))),
                                  DataCell(Text('${d.cartons}')),
                                  DataCell(Text('${d.trays}')),
                                  DataCell(
                                    Text(
                                      Formatters.formatNumber(d.totalEggs),
                                      style: const TextStyle(
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ),
                                  DataCell(
                                    d.trayWeightKg == null
                                        ? const Text('-')
                                        : Tooltip(
                                            message:
                                                '~${d.avgEggWeightGrams!.toStringAsFixed(1)} غم للبيضة',
                                            child: Text(
                                              '${d.trayWeightKg!.toStringAsFixed(2)} كغ',
                                            ),
                                          ),
                                  ),
                                  DataCell(
                                    Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          _statusLabel(d.paymentStatus),
                                          style: TextStyle(
                                            color: _statusColor(d.paymentStatus),
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                        if (d.syncStatus != SyncStatus.synced)
                                          Padding(
                                            padding: const EdgeInsets.only(
                                                left: 6),
                                            child: Tooltip(
                                              message: d.syncStatus ==
                                                      SyncStatus.failed
                                                  ? 'فشل الرفع للقاعدة - احذفه وأعد إدخاله'
                                                  : 'بانتظار المزامنة',
                                              child: Icon(
                                                d.syncStatus ==
                                                        SyncStatus.failed
                                                    ? Icons.error_outline
                                                    : Icons.sync_problem,
                                                size: 16,
                                                color: Colors.orangeAccent,
                                              ),
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                  DataCell(
                                    d.syncStatus == SyncStatus.synced
                                        ? const Text('-')
                                        : Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              if (d.syncStatus != SyncStatus.synced)
                                                Tooltip(
                                                  message: 'لم يصل للقاعدة - حذف',
                                                  child: IconButton(
                                                    icon: const Icon(
                                                      Icons.delete_outline,
                                                      color: Colors.redAccent,
                                                      size: 20,
                                                    ),
                                                    onPressed: () =>
                                                        _deleteLocalDispatch(d),
                                                  ),
                                                ),
                                            ],
                                          ),
                                  ),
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

/// نافذة تسجيل القبض
class _PaymentDialog extends StatefulWidget {
  final DispatchModel dispatch;
  final CustomerModel? customer;
  final List<PaymentModel> existingPayments;
  final AppCurrency defaultCurrency;

  const _PaymentDialog({
    required this.dispatch,
    required this.customer,
    required this.existingPayments,
    required this.defaultCurrency,
  });

  @override
  State<_PaymentDialog> createState() => _PaymentDialogState();
}

class _PaymentDialogState extends State<_PaymentDialog> {
  final _priceController = TextEditingController();
  final _amountController = TextEditingController();
  final _rateController = TextEditingController();
  final _notesController = TextEditingController();
  PaymentMethod _method = PaymentMethod.cash;
  AppCurrency _currency = AppCurrency.dollar;
  double? _exchangeRate;

  /// تحويل مبلغ إلى الدولار (الأساسي): ليرة ÷ سعر الصرف
  double _toDollar(double value) =>
      _currency == AppCurrency.lira && (_exchangeRate ?? 0) > 0
          ? value / _exchangeRate!
          : value;

  /// رمز عملة الإدخال الحالية
  String get _inputSymbol => _currency.symbol;

  @override
  void initState() {
    super.initState();
    // تعبئة من قبض سابق إن وجد: استعادة العملة وسعر الصرف والسعر
    // حتى لا تظهر مبالغ الليرة خطأً وكأنها دولار عند إعادة الفتح
    // (السبب المُبلَّغ: "إجمالي المستحق 9750000 دولار" وهي ليرات).
    if (widget.existingPayments.isNotEmpty) {
      final last = widget.existingPayments.last;
      _currency = last.currency;
      _exchangeRate =
          last.currency == AppCurrency.lira ? last.exchangeRate : null;
      if (_currency == AppCurrency.lira && (_exchangeRate ?? 0) > 0) {
        _rateController.text = _trimZeros(last.exchangeRate!);
      }
      // القيمة المخزنة بالدولار تُحوَّل إلى عملة الإدخال الحالية حتى لا
      // يُعاد تطبيق التحويل عند الحفظ (تحويل مزدوج).
      final inInputCurrency =
          last.currency == AppCurrency.lira && (last.exchangeRate ?? 0) > 0
              ? last.pricePerCarton * last.exchangeRate!
              : last.pricePerCarton;
      // الليرة تُعرض بلا كسور (390000 لا 389999.99): أي بقايا عشرية هي
      // خطأ تقريب عائم/تخزين قديم، والليرة العملية بلا أجزاء.
      // حفظ الكسور العشرية للدولار كما هي (505.6 وليس 505/506)
      _priceController.text = last.currency == AppCurrency.lira
          ? inInputCurrency.round().toString()
          : _trimZeros(inInputCurrency);
    } else {
      _currency = widget.defaultCurrency;
    }
  }

  /// عرض رقم بلا قيود: يحذف الأصفار الزائدة بعد الفاصلة دون تقريب القيمة
  static String _trimZeros(double v) {
    if (v == v.roundToDouble()) return v.toStringAsFixed(0);
    return v.toStringAsFixed(3).replaceFirst(RegExp(r'0+$'), '');
  }

  @override
  void dispose() {
    _priceController.dispose();
    _amountController.dispose();
    _rateController.dispose();
    _notesController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final paidSoFar =
        widget.existingPayments.fold<double>(0, (s, p) => s + p.amountPaid);
    // الكراتين الفعلية = كراتين + كسر الأطباق (12 صحن = كرتون)
    final effectiveCartons = widget.dispatch.cartons +
        widget.dispatch.trays / AppConstants.traysPerCarton;
    final oldTotal = widget.existingPayments.isEmpty
        ? 0.0
        : widget.existingPayments
            .map((p) => p.totalDue)
            .reduce((a, b) => a > b ? a : b);
    final hasExisting = widget.existingPayments.isNotEmpty;
    final priceInput = _priceController.text.isNotEmpty
        ? double.tryParse(_priceController.text) ?? 0.0
        : 0.0;
    final newTotal = _toDollar(priceInput * effectiveCartons);
    final diff = hasExisting ? newTotal - oldTotal : 0.0;
    final priceChanged = hasExisting && diff.abs() > 0.001;
    final amountInput = double.tryParse(_amountController.text) ?? 0.0;
    final isPureEdit = hasExisting && amountInput <= 0.001;
    final remaining = newTotal - paidSoFar - (isPureEdit ? 0 : amountInput);

    return AlertDialog(
      title: Text('قبض فاتورة - ${widget.customer?.name ?? ''}'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('التاريخ: ${Formatters.formatDate(widget.dispatch.date)}'),
              Text('الكراتين: ${widget.dispatch.cartons} + ${widget.dispatch.trays} صحن'),
              const SizedBox(height: 8),
              // ─── عملة الإدخال ───
              Wrap(
                spacing: 8,
                children: [
                  for (final c in AppCurrency.values)
                    ChoiceChip(
                      label: Text('${c.label} (${c.symbol})'),
                      selected: _currency == c,
                      onSelected: (_) => setState(() => _currency = c),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _priceController,
                keyboardType: TextInputType.number,
                textDirection: TextDirection.ltr,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  labelText: 'سعر الكرتون ($_inputSymbol)',
                  prefixIcon: const Icon(Icons.attach_money),
                ),
              ),
              // ─── سعر الصرف عند الإدخال بالليرة ───
              if (_currency == AppCurrency.lira) ...[
                const SizedBox(height: 12),
                TextField(
                  controller: _rateController,
                  keyboardType: TextInputType.number,
                  textDirection: TextDirection.ltr,
                  onChanged: (v) => setState(() {
                    _exchangeRate = double.tryParse(v);
                  }),
                  decoration: const InputDecoration(
                    labelText: 'سعر صرف (ليرة لكل 1 دولار)',
                    prefixIcon: Icon(Icons.currency_exchange),
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Text(
                'إجمالي المستحق: ${Formatters.formatCurrency(newTotal)}',
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              if (_currency == AppCurrency.lira)
                Text(
                  '(${Formatters.formatNumber(priceInput * effectiveCartons)} ${_inputSymbol})',
                  style: const TextStyle(color: Colors.grey, fontSize: 12),
                ),
              // ─── أثر التعديل على ذمة الزبون ───
              if (priceChanged)
                Container(
                  margin: const EdgeInsets.only(top: 8),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: (diff > 0 ? Colors.redAccent : Colors.green)
                        .withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    diff > 0
                        ? 'التعديل: +${Formatters.formatCurrency(diff)} تُضاف لذمة الزبون'
                        : 'التعديل: ${Formatters.formatCurrency(diff)} تُخصم من ذمة الزبون',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: diff > 0
                          ? Colors.redAccent
                          : Colors.green,
                    ),
                  ),
                ),
              if (hasExisting)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    'الفاتورة الحالية: ${Formatters.formatCurrency(oldTotal)}',
                    style: const TextStyle(
                        color: Colors.grey, fontSize: 12),
                  ),
                ),
              Text(
                'المسدد سابقاً: ${Formatters.formatCurrency(paidSoFar)}',
                style: const TextStyle(color: Colors.orangeAccent),
              ),
              Text(
                'المتبقي: ${Formatters.formatCurrency(remaining < 0 ? 0 : remaining)}',
                style: const TextStyle(color: Colors.redAccent),
              ),
              if (hasExisting)
                const Padding(
                  padding: EdgeInsets.only(top: 8),
                  child: Text(
                    'لتعديل السعر/سعر الصرف فقط: عدّل السعر واترك المقبوض فارغاً ثم احفظ — لن يُضاف سجل جديد.',
                    style: TextStyle(color: Colors.grey, fontSize: 12),
                  ),
                ),
              const SizedBox(height: 12),
              TextField(
                controller: _amountController,
                keyboardType: TextInputType.number,
                textDirection: TextDirection.ltr,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  labelText: 'المبلغ المقبوض ($_inputSymbol)',
                  prefixIcon: const Icon(Icons.payments),
                ),
              ),
              if (_currency == AppCurrency.lira)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    'ما يقابلها بالدولار: ${Formatters.formatCurrency(_toDollar(double.tryParse(_amountController.text) ?? 0))}',
                    style: const TextStyle(color: Colors.grey, fontSize: 12),
                  ),
                ),
              const SizedBox(height: 12),
              DropdownButtonFormField<PaymentMethod>(
                value: _method,
                decoration: const InputDecoration(
                  labelText: 'طريقة الدفع',
                  prefixIcon: Icon(Icons.account_balance_wallet),
                ),
                items: const [
                  DropdownMenuItem(
                    value: PaymentMethod.cash,
                    child: Text('نقدي'),
                  ),
                  DropdownMenuItem(
                    value: PaymentMethod.transfer,
                    child: Text('تحويل'),
                  ),
                  DropdownMenuItem(
                    value: PaymentMethod.check,
                    child: Text('شيك'),
                  ),
                  DropdownMenuItem(
                    value: PaymentMethod.credit,
                    child: Text('آجل'),
                  ),
                ],
                onChanged: (v) => setState(() => _method = v ?? PaymentMethod.cash),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _notesController,
                decoration: const InputDecoration(
                  labelText: 'ملاحظات',
                  prefixIcon: Icon(Icons.notes),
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
            final price = double.tryParse(_priceController.text);
            final amount = double.tryParse(_amountController.text);
            if (price == null || price <= 0) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('أدخل سعراً صحيحاً')),
              );
              return;
            }
            if (_currency == AppCurrency.lira && (_exchangeRate ?? 0) <= 0) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('أدخل سعر صرف صحيحاً لليرة')),
              );
              return;
            }
            // تُخزَّن القيم بالدولار دائماً مع حفظ العملة وسعر الصرف
            // الكراتين الفعلية تشمل كسر الأطباق (12 صحن = كرتون)
            final effectiveCartons = widget.dispatch.cartons +
                widget.dispatch.trays / AppConstants.traysPerCarton;
            Navigator.pop(context, {
              'price': _toDollar(price),
              'totalDue': _toDollar(price * effectiveCartons),
              'amountPaid': _toDollar(amount ?? 0),
              'method': _method,
              'currency': _currency,
              'exchangeRate': _currency == AppCurrency.lira ? _exchangeRate : null,
              'notes': _notesController.text.isEmpty
                  ? null
                  : _notesController.text,
            });
          },
          child: Text(widget.existingPayments.isNotEmpty &&
                  (double.tryParse(_amountController.text) ?? 0) <= 0
              ? 'حفظ التعديل'
              : 'حفظ القبض'),
        ),
      ],
    );
  }
}

/// نافذة إدخال تخريج بيض
class _DispatchEntryDialog extends StatefulWidget {
  final List<CustomerModel> customers;
  final List<FlockModel> flocks;
  final int currentStock;
  final String farmName;
  const _DispatchEntryDialog({required this.customers, required this.flocks, required this.currentStock, required this.farmName});
  @override
  State<_DispatchEntryDialog> createState() => _DispatchEntryDialogState();
}

class _DispatchEntryDialogState extends State<_DispatchEntryDialog> {
  String? _customerId;
  String? _flockId;
  DateTime _date = DateTime.now();
  final _cartonsCtrl = TextEditingController();
  final _traysCtrl = TextEditingController();
  final _weightCtrl = TextEditingController();
  final _notesCtrl = TextEditingController();

  @override
  void dispose() {
    _cartonsCtrl.dispose();
    _traysCtrl.dispose();
    _weightCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  int get _totalEggs {
    final c = int.tryParse(_cartonsCtrl.text) ?? 0;
    final t = int.tryParse(_traysCtrl.text) ?? 0;
    return EggCalculator.calculateTotal(cartons: c, trays: t, looseEggs: 0);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('إضافة تخريج بيض'),
      content: SizedBox(
        width: 440,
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
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: widget.currentStock > 0
                      ? Colors.teal.withValues(alpha: 0.12)
                      : Colors.orange.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  'المخزون الحالي: ${Formatters.formatNumber(widget.currentStock)} بيضة',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: widget.currentStock > 0
                        ? Colors.teal
                        : Colors.orange.shade800,
                  ),
                  textAlign: TextAlign.center,
                ),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                value: _customerId,
                decoration: const InputDecoration(
                  labelText: 'الزبون',
                  border: OutlineInputBorder(),
                ),
                items: widget.customers
                    .map((c) => DropdownMenuItem(value: c.id, child: Text(c.name)))
                    .toList(),
                onChanged: (v) => setState(() => _customerId = v),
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
                onChanged: (v) => setState(() => _flockId = v),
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
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _cartonsCtrl,
                      keyboardType: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      decoration: const InputDecoration(
                        labelText: 'كراتين',
                        border: OutlineInputBorder(),
                      ),
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _traysCtrl,
                      keyboardType: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      decoration: const InputDecoration(
                        labelText: 'أطباق',
                        border: OutlineInputBorder(),
                      ),
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _weightCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'وزن الصحن كغ (اختياري)',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _notesCtrl,
                decoration: const InputDecoration(
                  labelText: 'ملاحظات',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.primaryContainer.withValues(alpha: 0.4),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  'إجمالي البيض: ${Formatters.formatNumber(_totalEggs)}',
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                  textAlign: TextAlign.center,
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
            if (_customerId == null) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('اختر الزبون')),
              );
              return;
            }
            final cartons = int.tryParse(_cartonsCtrl.text) ?? 0;
            final trays = int.tryParse(_traysCtrl.text) ?? 0;
            if (cartons == 0 && trays == 0) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('أدخل كمية التخريج')),
              );
              return;
            }
            if (_totalEggs > widget.currentStock) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('الكمية أكبر من المخزون المتاح')),
              );
              return;
            }
            Navigator.pop(context, {
              'customer_id': _customerId!,
              'flock_id': (_flockId ?? '').isEmpty ? null : _flockId,
              'date': _date,
              'cartons': cartons,
              'trays': trays,
              'tray_weight_kg': double.tryParse(_weightCtrl.text),
              'notes': _notesCtrl.text.isEmpty ? null : _notesCtrl.text,
            });
          },
          child: const Text('حفظ'),
        ),
      ],
    );
  }
}