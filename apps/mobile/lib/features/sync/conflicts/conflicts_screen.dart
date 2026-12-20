import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:core/core.dart';
import '../../../core/design_tokens.dart';
import '../../../core/providers.dart';
import '../providers/sync_provider.dart';

/// مزوّد التعارضات المعلّقة — يُقرأ من `conflicts` عبر مستودع التعارضات.
///
/// كانت شاشة التعارضات التفصيلية على سطح المكتب فقط، فيرى العامل على الهاتف
/// عدّاد «تعارضات» في مركز المزامنة ولا يملك أي وسيلة لمعرفة السجل المتعارض
/// أو البتّ فيه. هذا المزوّد هو مصدر القائمة على الهاتف.
final pendingConflictsProvider =
    FutureProvider.autoDispose<List<ConflictModel>>((ref) async {
  final repo = ref.watch(conflictRepositoryProvider);
  return repo.getAllConflicts(status: 'pending');
});

/// شاشة التعارضات على الهاتف: يعرض كل تعارض معلّق ويترك القرار للعامل.
///
/// ═══ لماذا طرفان فقط ═══
/// الخيارات المعروضة «الاحتفاظ ببياناتي» (client_wins) و«اعتماد بيانات
/// الخادم» (server_wins). لا يوجد «دمج»: الدمج حقلاً بحقل غير منفّذ في طبقة
/// البيانات، وزرٌّ لا يعمل أسوأ من غيابه. ولا يوجد «تجاهل» كخيار أساسي لأن
/// تجاهل صراع يعني بقاء نسختين مختلفتين بلا حسم — يُتاح فقط بإجراء ثانوي
/// صريح كي لا يكون أسهل من القرار الحقيقي.
class ConflictsScreen extends ConsumerStatefulWidget {
  const ConflictsScreen({super.key});

  @override
  ConsumerState<ConflictsScreen> createState() => _ConflictsScreenState();
}

class _ConflictsScreenState extends ConsumerState<ConflictsScreen> {
  /// معرّف التعارض الجاري حلّه — يمنع النقر المزدوج على صفّ واحد.
  String? _resolvingId;

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(pendingConflictsProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('التعارضات'),
        actions: [
          IconButton(
            tooltip: 'تحديث',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: () => ref.invalidate(pendingConflictsProvider),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () async => ref.invalidate(pendingConflictsProvider),
        child: async.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (e, _) => ListView(
            padding: const EdgeInsets.all(16),
            children: [
              _EmptyState(
                icon: Icons.error_outline,
                color: AppStatusColors.danger(context),
                title: 'تعذّر تحميل التعارضات',
                message: '$e',
              ),
            ],
          ),
          data: (conflicts) {
            if (conflicts.isEmpty) {
              return ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  _EmptyState(
                    icon: Icons.check_circle_outline,
                    color: AppStatusColors.success(context),
                    title: 'لا توجد تعارضات',
                    message:
                        'كل سجلاتك متوافقة مع الخادم. تُعرض هنا السجلات التي '
                        'تغيّرت في مكانين مختلفين وتحتاج قرارك.',
                  ),
                ],
              );
            }
            return ListView.separated(
              padding: const EdgeInsets.all(16),
              itemCount: conflicts.length,
              separatorBuilder: (_, __) => const SizedBox(height: 12),
              itemBuilder: (context, index) => _buildConflictCard(
                conflicts[index],
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildConflictCard(ConflictModel conflict) {
    final busy = _resolvingId == conflict.id;
    final server = conflict.serverData ?? const <String, dynamic>{};
    final warning = AppStatusColors.warning(context);

    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.sync_problem, color: warning, size: 22),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _tableLabel(conflict.tableName),
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 15,
                    ),
                  ),
                ),
                Text(
                  _formatDate(conflict.createdAt),
                  style: TextStyle(fontSize: 11, color: Colors.grey[600]),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              'سُجّل هذا السجل عندك بنسخة أقدم من نسخة الخادم.'
              '${server.isEmpty ? ' ولا تتوفر نسخة خادم للمقارنة في هذا الجهاز.' : ''}',
              style: TextStyle(fontSize: 12, color: Colors.grey[700]),
            ),
            const SizedBox(height: 12),
            _buildDataSection(
              title: 'بياناتك على هذا الجهاز',
              data: conflict.clientData,
              color: AppStatusColors.info(context),
            ),
            if (server.isNotEmpty) ...[
              const SizedBox(height: 8),
              _buildDataSection(
                title: 'بيانات الخادم',
                data: server,
                color: AppStatusColors.success(context),
              ),
            ],
            const SizedBox(height: 14),
            if (busy)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Center(
                  child: SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(strokeWidth: 2.5),
                  ),
                ),
              )
            else
              Column(
                children: [
                  FilledButton.icon(
                    onPressed: () => _resolve(conflict, 'client_wins'),
                    icon: const Icon(Icons.phone_android, size: 18),
                    label: const Text('الاحتفاظ ببياناتي'),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(double.infinity, 44),
                      backgroundColor: AppStatusColors.info(context),
                    ),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: server.isEmpty
                        ? null
                        : () => _resolve(conflict, 'server_wins'),
                    icon: const Icon(Icons.cloud_done_outlined, size: 18),
                    label: const Text('اعتماد بيانات الخادم'),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(double.infinity, 44),
                      foregroundColor: AppStatusColors.success(context),
                      side: BorderSide(
                        color: AppStatusColors.success(context),
                      ),
                    ),
                  ),
                  const SizedBox(height: 4),
                  TextButton(
                    onPressed: () => _confirmIgnore(conflict),
                    style: TextButton.styleFrom(
                      foregroundColor: Colors.grey[700],
                      minimumSize: const Size(double.infinity, 40),
                    ),
                    child: const Text(
                      'تجاهل هذا التعارض',
                      style: TextStyle(fontSize: 13),
                    ),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildDataSection({
    required String title,
    required Map<String, dynamic> data,
    required Color color,
  }) {
    // الأعمدة النظامية لا تُعرض: الحمولة القادمة من الطابور تحمل `version`
    // و`previous_version` وهي تفاصيل تقنية لا تُقارَن بقيمة المستخدم.
    final shown = data.entries
        .where((e) =>
            !const {
              'id',
              'farm_id',
              'version',
              'previous_version',
              'sync_status',
              'deleted_at',
              'created_at',
              'updated_at',
            }.contains(e.key))
        .toList();

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: color.withOpacity(0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withOpacity(0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.bold,
              color: color,
            ),
          ),
          const SizedBox(height: 4),
          if (shown.isEmpty)
            Text(
              'لا تفاصيل قابلة للعرض',
              style: TextStyle(fontSize: 12, color: Colors.grey[600]),
            )
          else
            ...shown.take(6).map(
                  (e) => Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      '${_fieldLabel(e.key)}: ${_fieldValue(e.value)}',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                ),
        ],
      ),
    );
  }

  Future<void> _resolve(ConflictModel conflict, String resolution) async {
    setState(() => _resolvingId = conflict.id);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref
          .read(conflictRepositoryProvider)
          .resolveConflict(conflict.id, resolution: resolution);
      if (!mounted) return;
      ref.invalidate(pendingConflictsProvider);
      // عدّاد التعارضات يأتي من syncProvider، وبلا إبطاله يبقى الشعار
      // البرتقالي على الشاشة الرئيسية رغم أن التعارض حُلّ فعلاً.
      ref.invalidate(syncProvider);
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            resolution == 'client_wins'
                ? 'حُفظ قرارك — ستُرفع بياناتك في المزامنة القادمة'
                : 'اعتُمدت بيانات الخادم على هذا الجهاز',
          ),
          backgroundColor: AppStatusColors.success(context),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(
          content: Text('تعذّر حل التعارض: $e'),
          backgroundColor: AppStatusColors.danger(context),
        ),
      );
    } finally {
      if (mounted) setState(() => _resolvingId = null);
    }
  }

  Future<void> _confirmIgnore(ConflictModel conflict) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('تجاهل التعارض؟'),
        content: const Text(
          'لن تُرفع بياناتك لهذا السجل ولن تُطبَّق نسخة الخادم عليه. '
          'يبقى ما هو عندك الآن، ويختفي التنبيه من مركز المزامنة.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('رجوع'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('تجاهل'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    // بعد `await` للحوار لا يجوز لمس `context` قبل التحقق من البقاء.
    if (!mounted) return;

    setState(() => _resolvingId = conflict.id);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref.read(conflictRepositoryProvider).ignoreConflict(conflict.id);
      if (!mounted) return;
      ref.invalidate(pendingConflictsProvider);
      ref.invalidate(syncProvider);
      messenger.showSnackBar(
        const SnackBar(content: Text('تم تجاهل التعارض')),
      );
    } catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(
          content: Text('تعذّر تجاهل التعارض: $e'),
          backgroundColor: AppStatusColors.danger(context),
        ),
      );
    } finally {
      if (mounted) setState(() => _resolvingId = null);
    }
  }

  /// اسم عربي مقروء للجدول — أسماء الجداول إنجليزية تقنية.
  String _tableLabel(String tableName) {
    const labels = <String, String>{
      'egg_production': 'إنتاج البيض',
      'mortality': 'النفوق',
      'feed_consumption': 'استهلاك العلف',
      'feed_received': 'استلام العلف',
      'egg_dispatch': 'تخريج البيض',
      'medications': 'الأدوية',
      'customers': 'الزبائن',
      'flocks': 'الأفواج',
      'expenses': 'المصروفات',
      'payments': 'المقبوضات',
      'inventory_items': 'المخزون',
      'inventory_transactions': 'حركات المخزون',
      'stock_adjustments': 'تسويات المخزون',
      'dispatch_requests': 'طلبات التخريج',
      'notes': 'الملاحظات',
    };
    return labels[tableName] ?? tableName;
  }

  /// اسم عربي مقروء للحقل داخل الحمولة.
  String _fieldLabel(String key) {
    const labels = <String, String>{
      'flock_id': 'الفوج',
      'customer_id': 'الزبون',
      'quantity': 'الكمية',
      'count': 'العدد',
      'weight': 'الوزن',
      'date': 'التاريخ',
      'note': 'ملاحظة',
      'amount': 'المبلغ',
      'price': 'السعر',
      'worker_id': 'العامل',
      'created_by': 'أنشأه',
      'record_id': 'السجل',
    };
    return labels[key] ?? key;
  }

  String _fieldValue(dynamic value) {
    if (value == null) return '—';
    if (value is bool) return value ? 'نعم' : 'لا';
    final text = value.toString();
    return text.isEmpty ? '—' : text;
  }

  /// تاريخ مختصر بلا حزمة intl — التطبيق يعتمد العربية فقط.
  String _formatDate(DateTime date) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(date.day)}/${two(date.month)}/${date.year} '
        '${two(date.hour)}:${two(date.minute)}';
  }
}

/// حالة فارغة أو خطأ — بنفس نمط بقية شاشات الهاتف.
class _EmptyState extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String title;
  final String message;

  const _EmptyState({
    required this.icon,
    required this.color,
    required this.title,
    required this.message,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 40, horizontal: 20),
        child: Column(
          children: [
            Icon(icon, size: 48, color: color),
            const SizedBox(height: 12),
            Text(
              title,
              style: const TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 16,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12, color: Colors.grey[700]),
            ),
          ],
        ),
      ),
    );
  }
}
