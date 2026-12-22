import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:core/core.dart';
import '../../../core/providers.dart';
import '../../../core/shell_state.dart';
import '../../../shared/widgets/discard_changes_dialog.dart';
import '../../auth/providers/auth_provider.dart';
import 'package:data/data.dart';

/// شاشة إدارة المخزون (أدوية ومستلزمات) - للمدير
class InventoryScreen extends ConsumerStatefulWidget {
  const InventoryScreen({super.key});

  @override
  ConsumerState<InventoryScreen> createState() => _InventoryScreenState();
}

class _InventoryScreenState extends ConsumerState<InventoryScreen> {
  List<InventoryItemModel> _items = [];
  List<FlockModel> _flocks = [];
  String? _flockFilter;
  bool _loading = true;

  // الرصيد التلقائي (يحسب من السجلات: علف وبيض)
  double _feedStockKg = 0;
  double _feedReceivedKg = 0;
  double _feedConsumedKg = 0;
  double _bagWeightKg = 50;
  int _eggsProduced = 0;
  int _eggsDispatched = 0;
  int _eggSettlement = 0;
  int _eggStock = 0;

  // مخزون صحون الكرتون: يديره السيرفر عبر triggers الإنتاج/التخريج/الشراء
  // على عنصري النظام (صحون فارغة/معبئة) — لا اشتقاق محلي.
  int _cartonLowThreshold = 100;
  int _traysPerCarton = AppConstants.traysPerCarton;

  /// ═══ PHASE 3 ═══
  /// «الربطة» عدد صحون قابل للضبط لكل مزرعة (`farms.trays_per_bundle`)،
  /// وكان يُقرأ من ثابت عام (100) فيختلف العرض عن حساب الخادم الذي يقرأ
  /// القيمة من صفّ المزرعة. صار يُحمَّل من المزرعة أدناه.
  int _traysPerBundle = AppConstants.traysPerBundle;

  String get _farmId => ref.read(authProvider).currentUser?.farmId ?? '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  int get _lowStockCount => _visibleItems.where((i) => i.isLowStock).length;

  /// عناصر المستخدم فقط (بلا عنصري النظام: صحون فارغة/معبئة) — تلك يعرضها
  /// السيرفر في بطاقة مخزون الكرتون ولا يجوز تعديلها يدويًا.
  List<InventoryItemModel> get _userItems =>
      _items.where((i) => i.systemKey == null).toList();

  double _systemQty(String key) => _items
      .where((i) => i.systemKey == key)
      .fold<double>(0, (s, i) => s + i.quantity);

  double get _traysEmpty => _systemQty(AppConstants.systemKeyTraysEmpty);
  double get _traysFilled => _systemQty(AppConstants.systemKeyTraysFilled);

  /// الطبقات: كل العناصر، أو المسندة لقطيع بعينه.
  List<InventoryItemModel> get _visibleItems => _flockFilter == null
      ? _userItems
      : _userItems.where((i) => i.flockId == _flockFilter).toList();

  String _flockName(String? id) {
    if (id == null) return 'مشترك';
    for (final f in _flocks) {
      if (f.id == id) return f.displayName;
    }
    return 'قطيع محذوف';
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final items = await ref
          .read(inventoryRepositoryProvider)
          .getItems(_farmId);
      final flocks = await ref
          .read(flockRepositoryProvider)
          .getFlocks(_farmId, includeEnded: true);
      final feedRepo = ref.read(feedRepositoryProvider);
      final eggRepo = ref.read(eggProductionRepositoryProvider);
      final dispatchRepo = ref.read(dispatchRepositoryProvider);
      final farmRepo = ref.read(farmRepositoryProvider);

      // رصيد العلف: الوارد - المستهلك
      final received = await feedRepo.getAllReceived(farmId: _farmId);
      final consumed = await feedRepo.getAllConsumption(farmId: _farmId);
      final stockIl = await feedRepo.getCurrentFeedStock(_farmId);
      final receivedIl = received.fold<double>(0, (s, r) => s + r.quantityKg);
      final consumedIl = consumed.fold<double>(0, (s, r) => s + r.quantityKg);

      // رصيد البيض: الإنتاج (صالح للبيع) - التخريج
      final production = await eggRepo.getAllRecords(farmId: _farmId);
      final dispatches = await dispatchRepo.getAll(farmId: _farmId);
      final producedIl = production.fold<int>(
        0,
        (s, e) => s + (e.totalEggs - e.brokenEggs - e.dirtyEggs),
      );
      final dispatchedIl = dispatches.fold<int>(0, (s, d) => s + d.totalEggs);

      // صافي رصيد القطعان القديمة (opening balances) للإبقاء على اتساق لوحة التحكم
      final openings = await ref
          .read(openingBalanceRepositoryProvider)
          .getForFarm(_farmId);
      final openingProduced = openings.fold<int>(
        0,
        (s, b) => s + b.eggsProduced,
      );
      final openingDispatched = openings.fold<int>(
        0,
        (s, b) => s + b.eggsDispatched,
      );

      // كمية التسوية اليدوية (بيض فقط): إضافة (+) أو صرف (-)
      final eggSettlement =
          (await StockAdjustmentsDao().getAll(farmId: _farmId))
              .where((r) => r['stock_type'] == 'eggs')
              .fold<int>(
                0,
                (s, r) => s + ((r['delta_qty'] as num?) ?? 0).round(),
              );

      double bagWeight = 50;
      int cartonThreshold = 100;
      int traysPerCarton = AppConstants.traysPerCarton;
      int traysPerBundle = AppConstants.traysPerBundle;
      try {
        final farm = await farmRepo.getFarm(_farmId);
        bagWeight = farm.feedBagWeightKg;
        cartonThreshold = farm.cartonLowThreshold;
        if (farm.traysPerBundle > 0) traysPerBundle = farm.traysPerBundle;
        if (farm.eggsPerTray > 0) {
          traysPerCarton =
              (farm.eggsPerCarton / farm.eggsPerTray).round().clamp(1, 1000);
        }
      } catch (e) { debugPrint('madjana: farm thresholds skipped: $e'); }

      if (!mounted) return;
      setState(() {
        _items = items;
        _flocks = flocks;
        _feedStockKg = stockIl;
        _feedReceivedKg = receivedIl;
        _feedConsumedKg = consumedIl;
        _bagWeightKg = bagWeight;
        _eggsProduced = producedIl + openingProduced;
        _eggsDispatched = dispatchedIl + openingDispatched;
        _eggSettlement = eggSettlement;
        _eggStock =
            producedIl -
            dispatchedIl +
            (openingProduced - openingDispatched) +
            eggSettlement;
        _cartonLowThreshold = cartonThreshold;
        _traysPerCarton = traysPerCarton;
        _traysPerBundle = traysPerBundle;
      });
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _error(Object e) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          // FIX-3: رفض الخادم يصل كـ`StateError` برسالة عربية جاهزة؛ إزالة
          // بادئة «Bad state:» ضرورية كي يقرأ المستخدم السبب لا اسم الصنف.
          e
              .toString()
              .replaceFirst(RegExp(r'^(Bad state|Exception):\s*'), ''),
        ),
      ),
    );
  }

  /// حوار تسوية رصيد المخزون (إدخال أو إخراج يدوي للمدير)
  Future<void> _showStockAdjustmentDialog() async {
    final qtyCtrl = TextEditingController();
    final reasonCtrl = TextEditingController();
    var stockType = 'eggs';
    var deltaSign = 1;
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialog) => UnsavedChangesGuard(
          // يمنع Esc/الرجوع من إغلاق الحوار وفقدان تسوية غير محفوظة.
          isDirty: () =>
              qtyCtrl.text.trim().isNotEmpty ||
              reasonCtrl.text.trim().isNotEmpty,
          onDiscard: () => Navigator.pop(ctx, false),
          child: AlertDialog(
          title: const Text('تسوية رصيد المخزون'),
          content: SizedBox(
            width: 380,
            // تمرير رأسي: يمنع RenderFlex overflow في النوافذ القصيرة.
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment(value: true, label: Text('إضافة (+)')),
                    ButtonSegment(value: false, label: Text('صرف (-)')),
                  ],
                  selected: {deltaSign > 0},
                  onSelectionChanged: (s) =>
                      setDialog(() => deltaSign = s.first ? 1 : -1),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: stockType,
                  decoration: const InputDecoration(labelText: 'نوع المخزون'),
                  items: const [
                    DropdownMenuItem(value: 'eggs', child: Text('بيض')),
                    DropdownMenuItem(
                      value: 'cartons',
                      child: Text('صحون كرتون'),
                    ),
                    DropdownMenuItem(value: 'feed', child: Text('علف')),
                  ],
                  onChanged: (v) => setDialog(() => stockType = v ?? 'eggs'),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: qtyCtrl,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: const InputDecoration(labelText: 'الكمية'),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: reasonCtrl,
                  decoration: const InputDecoration(labelText: 'السبب'),
                ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () async {
                final qty = double.tryParse(qtyCtrl.text.trim());
                if (qty == null || qty <= 0) return;
                final dao = StockAdjustmentsDao();
                final managerId = ref.read(authProvider).currentUser?.uid ?? '';
                await dao.insert({
                  'farm_id': _farmId,
                  'stock_type': stockType,
                  'delta_qty': qty * deltaSign,
                  'reason': reasonCtrl.text.trim().isEmpty
                      ? 'تسوية يدوية'
                      : reasonCtrl.text.trim(),
                  'notes': '',
                  'date': DateTime.now().toIso8601String().split('T').first,
                  'manager_id': managerId,
                });
                if (ctx.mounted) Navigator.pop(ctx, true);
              },
              child: const Text('حفظ التسوية'),
            ),
          ],
        ),
        ),
      ),
    );
    if (saved == true) _load();
  }

  /// إنشاء أو تعديل عنصر
  Future<void> _showItemDialog({InventoryItemModel? item}) async {
    final nameCtrl = TextEditingController(text: item?.name ?? '');
    final qtyCtrl = TextEditingController(
      text: item?.quantity.toString() ?? '0',
    );
    final thresholdCtrl = TextEditingController(
      text: item?.lowStockThreshold.toString() ?? '5',
    );
    final notesCtrl = TextEditingController(text: item?.notes ?? '');
    var unit = item?.unit ?? InventoryUnit.piece;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialog) => UnsavedChangesGuard(
          // يمنع Esc/الرجوع من إغلاق الحوار وفقدان تعديلات غير محفوظة.
          // حقل الكمية يبدأ بقيمة (0/المخزّنة) فلا يُعدّ تعديلاً بذاته.
          isDirty: () =>
              nameCtrl.text.trim() != (item?.name ?? '') ||
              notesCtrl.text.trim() != (item?.notes ?? '') ||
              unit != (item?.unit ?? InventoryUnit.piece) ||
              qtyCtrl.text.trim() != (item?.quantity.toString() ?? '0') ||
              thresholdCtrl.text.trim() !=
                  (item?.lowStockThreshold.toString() ?? '5'),
          onDiscard: () => Navigator.pop(ctx, false),
          child: AlertDialog(
          title: Text(item == null ? 'عنصر جديد' : 'تعديل العنصر'),
          content: SizedBox(
            width: 380,
            // تمرير رأسي: يمنع RenderFlex overflow في النوافذ القصيرة.
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(labelText: 'اسم العنصر'),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<InventoryUnit>(
                  value: unit,
                  decoration: const InputDecoration(labelText: 'الوحدة'),
                  items: InventoryUnit.values
                      .map(
                        (u) => DropdownMenuItem(value: u, child: Text(u.label)),
                      )
                      .toList(),
                  onChanged: (v) {
                    if (v != null) setDialog(() => unit = v);
                  },
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: qtyCtrl,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        decoration: const InputDecoration(
                          labelText: 'الكمية الحالية',
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: TextField(
                        controller: thresholdCtrl,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        decoration: const InputDecoration(
                          labelText: 'حد التنبيه',
                        ),
                      ),
                    ),
                  ],
                ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: notesCtrl,
                    decoration: const InputDecoration(
                      labelText: 'ملاحظات (اختياري)',
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () {
                if (nameCtrl.text.trim().isEmpty ||
                    double.tryParse(qtyCtrl.text.trim()) == null ||
                    double.tryParse(thresholdCtrl.text.trim()) == null) {
                  return;
                }
                Navigator.pop(ctx, true);
              },
              child: const Text('حفظ'),
            ),
          ],
        ),
        ),
      ),
    );
    if (ok != true) return;

    try {
      await ref
          .read(inventoryRepositoryProvider)
          .saveItem(
            InventoryItemModel(
              id: item?.id,
              farmId: _farmId,
              name: nameCtrl.text.trim(),
              unit: unit,
              quantity: double.parse(qtyCtrl.text.trim()),
              lowStockThreshold: double.parse(thresholdCtrl.text.trim()),
              notes: notesCtrl.text.trim().isEmpty
                  ? null
                  : notesCtrl.text.trim(),
            ),
          );
      _load();
    } catch (e) {
      _error(e);
    }
  }

  /// حركة إدخال/إخراج
  Future<void> _adjust(InventoryItemModel item, {required bool isInput}) async {
    final qtyCtrl = TextEditingController();
    final noteCtrl = TextEditingController();
    // خارج الـbuilder: لو عُرّف داخله لأُعيدت تهيئته إلى null مع كل
    // إعادة بناء، فتُمحى رسالة الخطأ في اللحظة نفسها التي تُكتب فيها.
    String? err;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          return UnsavedChangesGuard(
            // يمنع Esc/الرجوع من إغلاق الحوار وفقدان كمية/ملاحظة غير محفوظة.
            isDirty: () =>
                qtyCtrl.text.trim().isNotEmpty ||
                noteCtrl.text.trim().isNotEmpty,
            onDiscard: () => Navigator.pop(ctx, false),
            child: AlertDialog(
            title: Text(isInput ? 'إدخال إلى المخزون' : 'إخراج من المخزون'),
            content: SizedBox(
              width: 340,
              // تمرير رأسي: يمنع RenderFlex overflow في النوافذ القصيرة.
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '${item.name} — المتوفر: ${item.quantity} ${item.unit.label}',
                    ),
                    const SizedBox(height: 16),
                    TextField(
                      controller: qtyCtrl,
                      autofocus: true,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: InputDecoration(
                        labelText: 'الكمية',
                        errorText: err,
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: noteCtrl,
                      decoration: const InputDecoration(
                        labelText: 'ملاحظة (اختياري)',
                      ),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('إلغاء'),
              ),
              FilledButton(
                onPressed: () {
                  final q = double.tryParse(qtyCtrl.text.trim());
                  // كان `return;` صامتاً: الزر لا يفعل شيئاً بلا أي رسالة.
                  if (q == null) {
                    setDialogState(() => err = 'أدخل رقماً صحيحاً');
                    return;
                  }
                  if (q <= 0) {
                    setDialogState(() => err = 'يجب أن تكون الكمية أكبر من صفر');
                    return;
                  }
                  // لا يوجد سقف للإخراج: المتوفر قد يتغيّر على الخادم بعد
                  // الفتح، والحكم النهائي هناك (apply_inventory_transaction)
                  // برسالة عربية واضحة. هنا ننبّه مبكراً فقط.
                  if (!isInput && q > item.quantity) {
                    setDialogState(
                      () => err =
                          'المطلوب أكبر من المتوفر (${item.quantity} ${item.unit.label})',
                    );
                    return;
                  }
                  Navigator.pop(ctx, true);
                },
                child: const Text('تسجيل'),
              ),
            ],
          ),
          );
        },
      ),
    );
    if (ok != true) return;

    try {
      await ref
          .read(inventoryRepositoryProvider)
          .adjustStock(
            itemId: item.id!,
            isInput: isInput,
            quantity: double.parse(qtyCtrl.text.trim()),
            note: noteCtrl.text.trim().isEmpty ? null : noteCtrl.text.trim(),
          );
      _load();
    } catch (e) {
      _error(e);
    }
  }

  Future<void> _delete(InventoryItemModel item) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('حذف العنصر'),
        content: Text('حذف "${item.name}" وكل حركاته؟'),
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
    if (ok != true || item.id == null) return;
    try {
      await ref.read(inventoryRepositoryProvider).deleteItem(item.id!);
      _load();
    } catch (e) {
      _error(e);
    }
  }

  /// مرشّح سريع: يعرض عدة قطيع واحد أو كل العناصر.
  Widget _buildFlockFilter() {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          FilterChip(
            label: const Text('كل العناصر'),
            selected: _flockFilter == null,
            onSelected: (_) => setState(() => _flockFilter = null),
          ),
          const SizedBox(width: 8),
          ..._flocks.map(
            (f) => Padding(
              padding: const EdgeInsets.only(left: 8),
              child: FilterChip(
                label: Text(f.displayName),
                selected: _flockFilter == f.id,
                onSelected: (sel) =>
                    setState(() => _flockFilter = sel ? f.id : null),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// إسناد صنف إلى قطيع، أو فكّه ليكون مشتركاً على المزرعة كلها.
  Future<void> _assignFlock(InventoryItemModel item) async {
    final picked = await showDialog<String?>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text('إسناد "${item.name}"'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, '__shared__'),
            child: const ListTile(
              leading: Icon(Icons.public),
              title: Text('مشترك — كل المزارع'),
            ),
          ),
          ..._flocks.map(
            (f) => SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, f.id),
              child: ListTile(
                leading: const Icon(Icons.egg_alt),
                title: Text(f.displayName),
              ),
            ),
          ),
        ],
      ),
    );
    if (picked == null) return;
    final target = picked == '__shared__' ? null : picked;
    await ref.read(inventoryRepositoryProvider).assignToFlock(item.id!, target);
    await _load();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          target == null
              ? 'أصبح "${item.name}" مشتركاً على المزرعة'
              : 'تم إسناد "${item.name}" إلى $_flockName(target)',
        ),
      ),
    );
  }

  Widget build(BuildContext context) {
    // إعادة تحميل المخزون تلقائياً عند وصول بيانات جديدة من المزامنة
    ref.listen(dataRefreshTickProvider, (_, __) => _load());
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            alignment: WrapAlignment.spaceBetween,
            children: [
              Wrap(
                spacing: 8,
                children: [
                  Chip(label: Text('عدد العناصر: ${_visibleItems.length}')),
                  if (_lowStockCount > 0)
                    Chip(
                      label: Text('تنبيه: $_lowStockCount عنصر منخفض!'),
                      backgroundColor: Colors.red.shade100,
                    ),
                ],
              ),
              FilledButton.icon(
                onPressed: () => _showItemDialog(),
                icon: const Icon(Icons.add),
                label: const Text('عنصر جديد'),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                onPressed: () => _showStockAdjustmentDialog(),
                icon: const Icon(Icons.balance),
                label: const Text('تسوية رصيد'),
              ),
            ],
          ),
          const SizedBox(height: 16),
          _buildFlockFilter(),
          const SizedBox(height: 16),
          _buildAutoStockSection(),
          const SizedBox(height: 16),
          if (_loading)
            const Expanded(child: Center(child: CircularProgressIndicator()))
          else if (_userItems.isEmpty)
            const Expanded(child: Center(child: Text('المخزون فارغ')))
          else if (_visibleItems.isEmpty)
            const Expanded(
              child: Center(child: Text('لا توجد عناصر لهذا القطيع')),
            )
          else
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.vertical,
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: DataTable(
                    columns: const [
                      DataColumn(label: Text('العنصر')),
                      DataColumn(label: Text('الكمية')),
                      DataColumn(label: Text('حد التنبيه')),
                      DataColumn(label: Text('القطيع')),
                      DataColumn(label: Text('الحالة')),
                      DataColumn(label: Text('آخر تحديث')),
                      DataColumn(label: Text('إجراءات')),
                    ],
                    rows: _visibleItems.map((i) {
                      return DataRow(
                        cells: [
                          DataCell(Text(i.name)),
                          DataCell(
                            Text(
                              '${NumberFormat('#,##0.##').format(i.quantity)} ${i.unit.label}',
                            ),
                          ),
                          DataCell(
                            Text(
                              NumberFormat(
                                '#,##0.##',
                              ).format(i.lowStockThreshold),
                            ),
                          ),
                          DataCell(
                            InkWell(
                              onTap: () => _assignFlock(i),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 4,
                                  vertical: 2,
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Flexible(
                                      child: Text(
                                        _flockName(i.flockId),
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: i.flockId == null
                                              ? Colors.grey
                                              : Colors.blueGrey,
                                        ),
                                      ),
                                    ),
                                    const Icon(Icons.arrow_drop_down, size: 18),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          DataCell(
                            i.isLowStock
                                ? Tooltip(
                                    message: 'الكمية منخفضة - أعد الطلب',
                                    child: Chip(
                                      label: const Text('منخفض'),
                                      backgroundColor: Colors.red.shade100,
                                    ),
                                  )
                                : const Chip(label: Text('جيد')),
                          ),
                          DataCell(
                            Text(
                              i.updatedAt != null
                                  ? DateFormat(
                                      'yyyy/MM/dd',
                                    ).format(i.updatedAt!)
                                  : '-',
                            ),
                          ),
                          DataCell(
                            Row(
                              children: [
                                IconButton(
                                  tooltip: 'إدخال',
                                  icon: const Icon(
                                    Icons.add_circle_outline,
                                    color: Colors.green,
                                  ),
                                  onPressed: () => _adjust(i, isInput: true),
                                ),
                                IconButton(
                                  tooltip: 'إخراج',
                                  icon: const Icon(
                                    Icons.remove_circle_outline,
                                    color: Colors.orange,
                                  ),
                                  onPressed: () => _adjust(i, isInput: false),
                                ),
                                IconButton(
                                  tooltip: 'تعديل',
                                  icon: const Icon(Icons.edit_outlined),
                                  onPressed: () => _showItemDialog(item: i),
                                ),
                                IconButton(
                                  tooltip: 'حذف',
                                  icon: const Icon(
                                    Icons.delete_outline,
                                    color: Colors.red,
                                  ),
                                  onPressed: () => _delete(i),
                                ),
                              ],
                            ),
                          ),
                        ],
                      );
                    }).toList(),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// قسم الرصيد التلقائي: رصيد العلف والبيض المحسوب من السجلات
  Widget _buildAutoStockSection() {
    final feedBags = _bagWeightKg > 0 ? _feedStockKg / _bagWeightKg : 0;
    final feedLow = _feedStockKg <= 0;

    // تحويل رصيد البيض إلى كراتين/أطباق/مفرد — م4: عبر `EggCalculator`
    // بدل قسمة موازية قد تنحرف عن صيغة الدومين.
    final eggBreakdown =
        EggCalculator.normalize(cartons: 0, trays: 0, looseEggs: _eggStock);
    final cartons = eggBreakdown.cartons;
    final trays = eggBreakdown.trays;
    final loose = eggBreakdown.looseEggs;

    String eggStockLabel;
    if (_eggStock <= 0) {
      eggStockLabel = 'لا يوجد رصيد';
    } else if (cartons > 0 && trays > 0) {
      eggStockLabel = '$cartons كرتون + $trays صحن';
    } else if (cartons > 0) {
      eggStockLabel = '$cartons كرتون';
    } else if (trays > 0) {
      eggStockLabel = '$trays صحن';
    } else {
      eggStockLabel = '$loose بيضة';
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Card(
            elevation: 0,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(
                color: feedLow ? Colors.red.shade200 : Colors.green.shade200,
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.grain_rounded,
                        color: Colors.orange.shade700,
                        size: 28,
                      ),
                      const SizedBox(width: 8),
                      const Text(
                        'رصيد العلف',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'الرصيد الحالي: ${NumberFormat('#,##0.#').format(_feedStockKg)} كغ '
                    '(≈ ${NumberFormat('#,##0.#').format(feedBags)} كيس)',
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.bold,
                      color: feedLow ? Colors.red : Colors.green.shade800,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'الوارد: ${NumberFormat('#,##0.#').format(_feedReceivedKg)} كغ  ·  '
                    'المستهلك: ${NumberFormat('#,##0.#').format(_feedConsumedKg)} كغ',
                    style: TextStyle(color: Colors.grey.shade700),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'وزن الكيس: ${NumberFormat('#,##0.#').format(_bagWeightKg)} كغ',
                    style: TextStyle(fontSize: 12, color: Colors.grey.shade500),
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(width: 16),
        Expanded(
          child: Card(
            elevation: 0,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(
                color: _eggStock <= 0
                    ? Colors.red.shade200
                    : Colors.amber.shade200,
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.egg_alt_rounded,
                        color: Colors.amber.shade800,
                        size: 28,
                      ),
                      const SizedBox(width: 8),
                      const Text(
                        'رصيد البيض',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Text(
                    eggStockLabel,
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.bold,
                      color: _eggStock <= 0
                          ? Colors.red
                          : Colors.amber.shade900,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'الإنتاج الكامل: ${NumberFormat('#,##0').format(_eggsProduced)} بيضة',
                    style: TextStyle(color: Colors.grey.shade700),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'التخريج الكامل: ${NumberFormat('#,##0').format(_eggsDispatched)} بيضة',
                    style: TextStyle(color: Colors.grey.shade700),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'كمية التسوية: ${NumberFormat('#,##0').format(_eggSettlement)} بيضة',
                    style: TextStyle(color: Colors.grey.shade700),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'الباقي: ${NumberFormat('#,##0').format(_eggStock)} بيضة',
                    style: TextStyle(fontSize: 12, color: Colors.grey.shade500),
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(width: 16),
        _buildCartonStockCard(),
      ],
    );
  }

  /// بطاقة مخزون صحون/كراتين الكرتون — من عنصري النظام (صحون فارغة/معبئة).
  ///
  /// الرصيد مصدره السيرفر عبر triggers:
  ///   • صحون فارغة: + شراء الكرتون  − إنتاج البيض
  ///   • صحون معبئة: + إنتاج البيض   − تخريج البيض
  /// كراتين البيض تُشتق من الصحون المعبئة ($_traysPerCarton صحن = كرتون).
  Widget _buildCartonStockCard() {
    final empty = _traysEmpty;
    final filled = _traysFilled;
    final emptyLow = empty < _cartonLowThreshold;

    // ═══ PHASE 3: قيمة المزرعة بدل الثابت العام (كانت تختلف عن حساب الخادم)
    final bundleSize = _traysPerBundle > 0
        ? _traysPerBundle
        : AppConstants.traysPerBundle;
    final emptyBundles = empty ~/ bundleSize;
    final emptyRem = empty % bundleSize;
    String emptyLabel;
    if (empty <= 0) {
      emptyLabel = 'لا يوجد رصيد';
    } else if (emptyBundles > 0 && emptyRem > 0) {
      emptyLabel = '$emptyBundles ربطة + $emptyRem صحن';
    } else if (emptyBundles > 0) {
      emptyLabel = '$emptyBundles ربطة';
    } else {
      emptyLabel = '${empty.toInt()} صحن';
    }

    final filledCartons = filled ~/ _traysPerCarton;
    final filledRem = filled % _traysPerCarton;
    String filledLabel;
    if (filled <= 0) {
      filledLabel = 'لا يوجد رصيد';
    } else if (filledCartons > 0) {
      filledLabel = '$filledCartons كرتون'
          '${filledRem > 0 ? ' + $filledRem صحن' : ''}';
    } else {
      filledLabel = '${filled.toInt()} صحن';
    }

    final nf = NumberFormat('#,##0');
    return Expanded(
      child: Card(
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(
            color: emptyLow ? Colors.red.shade200 : Colors.teal.shade200,
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.inventory_2_outlined,
                    color: Colors.teal.shade700,
                    size: 28,
                  ),
                  const SizedBox(width: 8),
                  const Text(
                    'مخزون صحون الكرتون',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                'فارغة: $emptyLabel',
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.bold,
                  color: emptyLow ? Colors.red : Colors.teal.shade800,
                ),
              ),
              if (emptyLow)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    '⚠ تحذير: الفارغة أقل من حد التنبيه ($_cartonLowThreshold صحن)',
                    style: TextStyle(color: Colors.red.shade700, fontSize: 12),
                  ),
                ),
              const SizedBox(height: 6),
              Text(
                'معبئة: $filledLabel',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  color: Colors.teal.shade700,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'فارغة: ${nf.format(empty)} صحن  ·  معبئة: ${nf.format(filled)} صحن',
                style: TextStyle(color: Colors.grey.shade700),
              ),
              const SizedBox(height: 4),
              Text(
                'يُدارة تلقائيًا بالشراء/الإنتاج/التخريج · كل ربطة = $bundleSize صحن',
                style: TextStyle(fontSize: 11, color: Colors.grey.shade500),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
