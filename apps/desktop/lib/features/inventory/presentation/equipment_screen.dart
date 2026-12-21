import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:core/core.dart';
import '../../../core/providers.dart';
import '../../auth/providers/auth_provider.dart';

/// شاشة العدة والأجهزة مجمّعة حسب القطيع.
///
/// مجموعتان: «مشترك» (صنف واحد لكل المزارع) ولكل قطيع ما سُند إليه.
/// الكمية المعروضة هي رصيد المخزون العام للصنف، وليست حصة القطيع: `flock_id`
/// مرجع للعرض لا توزيع، فمجموع عمود الكمية قد يفوق المخزون.
class EquipmentScreen extends ConsumerStatefulWidget {
  const EquipmentScreen({super.key});

  @override
  ConsumerState<EquipmentScreen> createState() => _EquipmentScreenState();
}

class _EquipmentScreenState extends ConsumerState<EquipmentScreen> {
  List<InventoryItemModel> _items = [];
  List<FlockModel> _flocks = [];
  bool _loading = true;

  /// رسالة فشل التحميل. `null` يعني نجاح آخر محاولة.
  ///
  /// كان الفشل يُبتلع في `catch` مع `debugPrint` فقط، فتظهر للمستخدم شاشة
  /// «لا توجد عناصر» — وهي كذب: العناصر موجودة لكن القراءة فشلت. الآن
  /// يُعرض الخطأ مع زر إعادة محاولة، وتُفرَّق الحالة الفارغة الحقيقية عن
  /// فشل القراءة.
  String? _error;

  String get _farmId => ref.read(authProvider).currentUser?.farmId ?? '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final items = await ref
          .read(inventoryRepositoryProvider)
          .getItems(_farmId);
      final flocks = await ref
          .read(flockRepositoryProvider)
          .getFlocks(_farmId, includeEnded: true);
      if (!mounted) return;
      setState(() {
        _items = items;
        _flocks = flocks;
      });
    } catch (e) {
      debugPrint('madjana: equipment load skipped: $e');
      if (!mounted) return;
      setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  List<InventoryItemModel> get _shared =>
      _items.where((i) => i.flockId == null).toList();

  List<InventoryItemModel> _ofFlock(String flockId) =>
      _items.where((i) => i.flockId == flockId).toList();

  /// القطعان التي سُند إليها عدة فعلاً. القطعان الفارغة لا تظهر حتى لا
  /// تتحول القائمة إلى صفحات فارغة.
  List<FlockModel> get _flocksWithEquipment =>
      _flocks.where((f) => _ofFlock(f.id).isNotEmpty).toList();

  FlockModel? _flockById(String? id) {
    if (id == null) return null;
    for (final f in _flocks) {
      if (f.id == id) return f;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return _errorState();
    }
    if (_items.isEmpty) {
      return _emptyState();
    }

    final groups = <Widget>[];
    if (_shared.isNotEmpty) {
      groups.add(
        _group(
          'مشترك — كل المزارع',
          Icons.public,
          _shared,
          subtitle: 'صنف واحد يخدم أكثر من قطيع',
        ),
      );
    }
    for (final f in _flocksWithEquipment) {
      groups.add(
        _group(
          f.displayName,
          Icons.egg_alt,
          _ofFlock(f.id),
          subtitle: '${f.sectionsCount} قسيم',
        ),
      );
    }

    // أصناف مُسنَدة إلى قطعان محذوفة: لا نخفيها صامتة.
    final orphans = _items
        .where((i) => i.flockId != null && _flockById(i.flockId) == null)
        .toList();
    if (orphans.isNotEmpty) {
      groups.add(
        _group(
          'قطيع غير موجود',
          Icons.help_outline,
          orphans,
          subtitle: 'مُسنَد إلى قطيع حُذف — أعد الإسناد لتظهر صحّة',
        ),
      );
    }

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        // الترويسة داخل بطاقة لتفصلها بصرياً عن مجموعات العدة، وإلا فهي
        // تبدو كعنوان عائم لا يخصّ القائمة التي تحته.
        Card(
          margin: const EdgeInsets.only(bottom: 12),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                const Icon(Icons.handyman_outlined, size: 28),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('العدة والأجهزة',
                          style: Theme.of(context).textTheme.titleLarge),
                      const SizedBox(height: 4),
                      Text(
                        'الكمية رصيد المخزون العام، وإسناد القطيع للعرض فقط — '
                        'لا تُحسب كحصة له.',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'تحديث',
                  icon: const Icon(Icons.refresh),
                  onPressed: _load,
                ),
              ],
            ),
          ),
        ),
        ...groups,
      ],
    );
  }

  /// حالة فشل القراءة: تُسمّي السبب وتُقدّم إعادة المحاولة.
  Widget _errorState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.cloud_off,
                size: 56, color: Theme.of(context).colorScheme.error),
            const SizedBox(height: 12),
            Text('تعذّر تحميل العدة',
                style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 6),
            Text(
              'لم تُقرأ بيانات المخزون أو القطعان. لا تُعرض قائمة فارغة هنا '
              'لأنها ستوهمك بفقدان العدة.',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            // التفصيل التقني مطويّ افتراضياً: ينفع للدعم، ولا يُشوّش المستخدم.
            ExpansionTile(
              title: const Text('تفاصيل الخطأ', style: TextStyle(fontSize: 13)),
              tilePadding: EdgeInsets.zero,
              childrenPadding: const EdgeInsets.only(bottom: 8),
              children: [
                SelectableText(
                  _error ?? '',
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 12),
                ),
              ],
            ),
            const SizedBox(height: 8),
            FilledButton.icon(
              onPressed: _load,
              icon: const Icon(Icons.refresh),
              label: const Text('إعادة المحاولة'),
            ),
          ],
        ),
      ),
    );
  }

  /// حالة فارغة حقيقية (قراءة ناجحة بلا بيانات): تُرشد إلى مكان الإضافة.
  Widget _emptyState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.handyman_outlined,
                size: 56, color: Theme.of(context).disabledColor),
            const SizedBox(height: 12),
            Text('لا توجد عدة أو أجهزة مسجَّلة',
                style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 6),
            Text(
              'أضف العناصر من شاشة المخزون، ثم أسنِد القطيع لتراها مجمَّعة هنا.',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: _load,
              icon: const Icon(Icons.refresh),
              label: const Text('تحديث'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _group(
    String title,
    IconData icon,
    List<InventoryItemModel> items, {
    String? subtitle,
  }) {
    final countLabel = '${items.length} عنصر';
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: ExpansionTile(
        initiallyExpanded: true,
        leading: Icon(icon),
        // العدد في العنوان لا في `trailing`: وضع `Chip` في `trailing` كان
        // يحجب سهم الطي الذي يضعه `ExpansionTile` هناك، فيفقد المستخدم
        // الإشارة الوحيدة إلى أن القسم قابل للفتح والطي.
        title: Row(
          children: [
            Flexible(child: Text(title)),
            const SizedBox(width: 8),
            Chip(
              label: Text(countLabel),
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
          ],
        ),
        subtitle: Text(
          subtitle ?? countLabel,
          style: Theme.of(context).textTheme.bodySmall,
        ),
        children: [
          for (final i in items)
            ListTile(
              dense: true,
              title: Text(i.name),
              subtitle: Text(
                i.isLowStock
                    ? 'الكمية منخفضة'
                    : 'حد التنبيه: ${NumberFormat('#,##0.##').format(i.lowStockThreshold)}',
                style: TextStyle(color: i.isLowStock ? Colors.red : null),
              ),
              trailing: Semantics(
                label: '${i.name}: '
                    '${NumberFormat('#,##0.##').format(i.quantity)} ${i.unit.label}',
                child: Tooltip(
                  message: i.isLowStock
                      ? 'الكمية تحت حد التنبيه '
                          '(${NumberFormat('#,##0.##').format(i.lowStockThreshold)} '
                          '${i.unit.label})'
                      : 'الرصيد الحالي: '
                          '${NumberFormat('#,##0.##').format(i.quantity)} '
                          '${i.unit.label}',
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (i.isLowStock)
                        const Padding(
                          padding: EdgeInsets.only(left: 4),
                          child: Icon(Icons.warning_amber_rounded,
                              size: 16, color: Colors.red),
                        ),
                      Text(
                        '${NumberFormat('#,##0.##').format(i.quantity)} '
                        '${i.unit.label}',
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
