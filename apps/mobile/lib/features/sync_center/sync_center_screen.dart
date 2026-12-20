import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:core/core.dart';
import '../../../core/design_tokens.dart';
import '../../core/providers.dart';
import '../sync/conflicts/conflicts_screen.dart';
import '../sync/providers/sync_provider.dart';

/// مركز المزامنة للعامل
/// يعرض حالة المزامنة الحقيقية وسجل العمليات وإمكانية المزامنة اليدوية
class SyncCenterScreen extends ConsumerStatefulWidget {
  const SyncCenterScreen({Key? key}) : super(key: key);

  @override
  ConsumerState<SyncCenterScreen> createState() => _SyncCenterScreenState();
}

class _SyncCenterScreenState extends ConsumerState<SyncCenterScreen> {
  /// يمنع الضغط المزدوج على «إعادة المحاولة» أثناء تنفيذها.
  bool _retrying = false;

  @override
  Widget build(BuildContext context) {
    final syncState = ref.watch(syncProvider);
    final history = ref.watch(syncHistoryProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('مركز المزامنة'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: syncState.isSyncing ? null : () => _performSync(),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          ref.invalidate(syncHistoryProvider);
          await _performSync();
        },
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // بطاقة الحالة العامة
              _buildStatusCard(syncState),
              const SizedBox(height: 24),

              // بطاقة إصدار المخطط (M9): الخادم مقابل المحلي
              _buildVersionCard(),
              const SizedBox(height: 24),

              // إحصائيات مفصلة
              _buildStatsGrid(syncState),
              const SizedBox(height: 24),

              // إجراء مُتاح عند وجود تعارضات أو فشل: بلا زرّ هنا يرى العامل
              // رقماً في الشبكة ولا يملك أي فعل (لا شاشة تعارضات على الهاتف).
              if (syncState.conflictCount > 0 || syncState.failedCount > 0) ...[
                _buildRetryCard(syncState),
                const SizedBox(height: 24),
              ],

              // سجل المزامنة
              _buildSyncLog(history),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStatusCard(SyncState syncState) {
    final failed = syncState.failedCount > 0;
    // التعارض يحتاج قراراً بشرياً، فهو أهم من «فشل» في ترتيب الأولوية: خطأ
    // الشبكة يُصلَح بمحاولة أخرى، أما صراع الإصدار فلا يُصلَح بالانتظار.
    final conflicted = syncState.conflictCount > 0;
    final pending = syncState.pendingCount > 0;
    // الألوان مطابقة لشبكة البطاقات أدناه: التعارض برتقالي (يحتاج قراراً)،
    // الفشل أحمر. تناقض اللونين بين البطاقة والشبكة كان يجعل الرقم نفسه
    // يبدو حالتين مختلفتين.
    final statusColor = conflicted
        ? AppColors.warning
        : (failed
            ? AppColors.danger
            : (pending ? AppColors.info : AppColors.success));
    final statusText = conflicted
        ? 'توجد تعارضات تحتاج تدخلك'
        : (failed
            ? 'توجد أخطاء'
            : (pending ? 'قيد الانتظار' : 'محدث'));

    return Card(
      elevation: 4,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: [
              statusColor.withOpacity(0.1),
              statusColor.withOpacity(0.3),
            ],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          borderRadius: BorderRadius.circular(16),
        ),
        padding: const EdgeInsets.all(24),
        child: Column(
          children: [
            Stack(
              alignment: Alignment.center,
              children: [
                SizedBox(
                  width: 120,
                  height: 120,
                  child: CircularProgressIndicator(
                    value: syncState.isSyncing ? null : 1.0,
                    strokeWidth: 8,
                    backgroundColor: Colors.grey[200],
                    color: statusColor,
                  ),
                ),
                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      syncState.isSyncing ? Icons.sync : Icons.cloud_done,
                      size: 48,
                      color: statusColor,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      syncState.isSyncing
                          ? 'جاري...'
                          : '${syncState.pendingCount}',
                      style: TextStyle(
                        fontSize: 32,
                        fontWeight: FontWeight.bold,
                        color: statusColor,
                      ),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 16),
            Text(
              statusText,
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: statusColor,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              syncState.lastSyncAt != null
                  ? 'آخر مزامنة: ${_formatDateTime(syncState.lastSyncAt!)}'
                  : 'لم تتم مزامنة بعد',
              style: TextStyle(color: Colors.grey[600]),
            ),
            // سبب آخر فشل: بدونه لا يعرف المستخدم (ولا نحن) لماذا توقفت
            // المزامنة، لأن الواجهة كانت تعرض «في الانتظار» بلا تفسير.
            if (syncState.lastError != null) ...[
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.red.shade50,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.red.shade300),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.error_outline,
                          size: 16,
                          color: Colors.red.shade800,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          'سبب آخر فشل',
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            color: Colors.red.shade800,
                            fontSize: 13,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      syncState.lastError!,
                      style: TextStyle(
                        color: Colors.red.shade900,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 16),
            ElevatedButton.icon(
              onPressed: syncState.isSyncing ? null : () => _performSync(),
              icon: Icon(syncState.isSyncing ? Icons.sync : Icons.cloud_upload),
              label: Text(
                syncState.isSyncing ? 'جاري المزامنة...' : 'مزامنة الآن',
              ),
              style: ElevatedButton.styleFrom(
                backgroundColor: statusColor,
                foregroundColor: Colors.white,
                minimumSize: const Size(double.infinity, 48),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildVersionCard() {
    final server = ref.watch(serverSchemaVersionProvider);
    final local = ref.watch(localSchemaVersionProvider);

    final serverValue = server.value;
    final localValue = local.value;

    // الحالة تُبنى على **عقد المزامنة** (kSyncContractVersion) مقابل الخادم —
    // لا على `_dbVersion` المحلي (مقياس مختلف). انظر docs/SYNC.md.
    final state = evaluateSyncContract(
      contractVersion: kSyncContractVersion,
      serverVersion: server.hasError ? null : serverValue,
    );

    String status;
    Color color;
    IconData icon;
    switch (state) {
      case SyncContractState.match:
        status = 'العقد متطابق — المزامنة مسموحة';
        color = AppColors.success;
        icon = Icons.check_circle;
      case SyncContractState.serverAhead:
        status = 'الخادم أحدث من التطبيق — حدّث التطبيق (حظر)';
        color = AppColors.danger;
        icon = Icons.system_update_alt;
      case SyncContractState.clientAhead:
        status = 'التطبيق أحدث من الخادم — تحذير فقط (لا حظر)';
        color = AppColors.warning;
        icon = Icons.hourglass_empty;
      case SyncContractState.unknown:
        status = 'الخادم غير متاح — تُحفظ التغييرات وتُرفع عند الاتصال';
        color = AppColors.info;
        icon = Icons.cloud_off;
    }

    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: ListTile(
        leading: Icon(icon, color: color, size: 32),
        title: const Text(
          'عقد المزامنة (M9)',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        subtitle: Text(status),
        trailing: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text(
              'عقد العميل: $kSyncContractVersion',
              style: TextStyle(fontSize: 12, color: Colors.grey[700]),
            ),
            Text(
              'عقد الخادم: ${serverValue?.toString() ?? '…'}',
              style: TextStyle(fontSize: 12, color: Colors.grey[700]),
            ),
            Text(
              'ترحيل محلي: ${localValue?.toString() ?? '…'}',
              style: TextStyle(fontSize: 12, color: Colors.grey[700]),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStatsGrid(SyncState syncState) {
    // أربع بطاقات في شبكة ٢×٢ بدل ثلاث في صفّ واحد: إضافة «تعارضات» كبطاقة
    // رابعة في شبكة ثلاثية الأعمدة كانت ستترك صفّاً ثانياً فيه بطاقة يتيمة،
    // وشبكة عمودين تحافظ على تناظر بصري وتُبقي `childAspectRatio` كما هو بلا
    // احتمال تجاوز (overflow) على الشاشات الصغيرة.
    return GridView.count(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      crossAxisCount: 2,
      mainAxisSpacing: 12,
      crossAxisSpacing: 12,
      childAspectRatio: 1.35,
      children: [
        _buildStatItem(
          'قيد الانتظار',
          syncState.pendingCount,
          AppColors.info,
          Icons.pending,
        ),
        _buildStatItem(
          'تم المزامنة',
          syncState.syncedCount,
          AppColors.success,
          Icons.check_circle,
        ),
        _buildStatItem(
          'فشل',
          syncState.failedCount,
          AppColors.danger,
          Icons.error,
        ),
        // بطاقة «تعارضات» تفتح الشاشة التفصيلية: بلا هذا المسار كان الرقم
        // يُعرض بلا أي فعل ممكن، فيعرف العامل أن لديه تعارضاً ولا يملك قراره.
        _buildStatItem(
          'تعارضات',
          syncState.conflictCount,
          AppColors.warning,
          Icons.sync_problem,
          onTap: () => _openConflicts(),
        ),
      ],
    );
  }

  Widget _buildStatItem(
    String label,
    int count,
    Color color,
    IconData icon, {
    VoidCallback? onTap,
  }) {
    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, color: color, size: 32),
              const SizedBox(height: 8),
              Text(
                count.toString(),
                style: TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.bold,
                  color: color,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                label,
                style: TextStyle(fontSize: 12, color: Colors.grey[600]),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// يفتح شاشة التعارضات ثم يُحدّث العدّادات بعد الرجوع، لأن حَلّ تعارض
  /// يغيّر `conflictCount` وقد يقلب شارة الحالة في أعلى الشاشة.
  Future<void> _openConflicts() async {
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const ConflictsScreen()),
    );
    if (!mounted) return;
    ref.invalidate(pendingConflictsProvider);
    ref.invalidate(syncProvider);
  }

  /// إعادة إرسال السجلات العالقة (فاشلة + متعارضة) من الهاتف.
  ///
  /// شاشة التعارضات التفصيلية موجودة على سطح المكتب فقط، وعليها يعرض المدير
  /// الحمولتين ويختار. أما العامل على الهاتف فلا يملك إلا فعلين: إعادة محاولة
  /// واعية بعد أن يرى أن هناك تعارضاً، أو الانتظار. إعادة المحاولة هنا آمنة
  /// لأنها إرسالٌ جديد للمحتوى المحلي وليس «تجاهل» — فإن كان سبب الرفض
  /// إصداراً قديماً سيرفضه الخادم مرة أخرى ويبقى الصراع مسجّلاً بلا فقدان أي
  /// بيانات، وإن كان السبب عارضاً (قطع شبكة، جلسة منتهية) فسينجح.
  Widget _buildRetryCard(SyncState syncState) {
    final hasConflict = syncState.conflictCount > 0;
    final color = hasConflict ? AppColors.warning : AppColors.danger;

    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  hasConflict ? Icons.sync_problem : Icons.error_outline,
                  color: color,
                  size: 20,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    hasConflict
                        ? '${syncState.conflictCount} سجل بتعارض إصدار'
                        : '${syncState.failedCount} سجل تعذّر رفعه',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: color,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              hasConflict
                  ? 'سُجّل هذا السجل عندك بنسخة أقدم من نسخة الخادم. رقم الإصدار '
                      'لا يُصلَح بالانتظار: أرسله الآن، فإن رُفض مرة أخرى يبقى '
                      'لدى المدير على سطح المكتب لحلّه دون فقدان بياناتك.'
                  : 'قد يكون السبب انقطاع شبكة أو انتهاء جلسة. أعد الإرسال '
                      'بعد التأكد من الاتصال.',
              style: TextStyle(fontSize: 12, color: Colors.grey[700]),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: _retrying ? null : _retryAll,
              icon: Icon(
                _retrying ? Icons.hourglass_empty : Icons.refresh,
                size: 18,
              ),
              label: Text(_retrying ? 'جاري الإرسال...' : 'إعادة المحاولة الآن'),
              style: OutlinedButton.styleFrom(
                foregroundColor: color,
                side: BorderSide(color: color),
                minimumSize: const Size(double.infinity, 44),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _retryAll() async {
    setState(() => _retrying = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final repo = ref.read(syncRepositoryProvider);
      final requeued = await repo.retryAllFailed();
      // إرسال فوري بعد إعادة الجدولة: بلا هذا يبقى السجل «معلّقاً» حتى دورة
      // المزامنة التالية (٣٠ ثانية) فيظن المستخدم أن الزر لم يفعل شيئاً.
      await ref.read(syncProvider.notifier).syncNow();
      if (!mounted) return;
      ref.invalidate(syncHistoryProvider);
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            requeued > 0
                ? 'أُعيد إرسال $requeued سجل — راجع العدّادات أعلاه'
                : 'لا توجد سجلات عالقة لإعادة إرسالها',
          ),
          backgroundColor:
              requeued > 0 ? AppColors.info : AppColors.success,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(
          content: Text('تعذّر إعادة المحاولة: $e'),
          backgroundColor: AppColors.danger,
        ),
      );
    } finally {
      if (mounted) setState(() => _retrying = false);
    }
  }

  Widget _buildSyncLog(AsyncValue<List<SyncHistoryEntry>> history) {
    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'سجل المزامنة',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
            const Divider(),
            ...history.when(
              data: (entries) => entries.isEmpty
                  ? [
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: Text(
                          'لا توجد عمليات مزامنة بعد',
                          style: TextStyle(color: Colors.grey[600]),
                        ),
                      ),
                    ]
                  : entries.map(_buildHistoryTile).toList(),
              loading: () => const [
                Padding(
                  padding: EdgeInsets.symmetric(vertical: 20),
                  child: Center(child: CircularProgressIndicator()),
                ),
              ],
              error: (e, _) => [
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Text(
                    'تعذر تحميل سجل المزامنة',
                    style: TextStyle(color: AppColors.danger),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHistoryTile(SyncHistoryEntry entry) {
    final isError =
        entry.failed > 0 || (entry.errorMessage?.isNotEmpty ?? false);
    final color = isError ? AppColors.warning : AppColors.success;
    final message = isError
        ? (entry.errorMessage ?? 'فشل في ${entry.failed} عملية')
        : 'تمت المزامنة بنجاح';

    return ListTile(
      leading: CircleAvatar(
        backgroundColor: color.withOpacity(0.1),
        child: Icon(
          isError ? Icons.error : Icons.check,
          color: color,
          size: 20,
        ),
      ),
      title: Text(
        'رفع ${entry.uploaded} · سحب ${entry.downloaded}',
        style: const TextStyle(fontWeight: FontWeight.bold),
      ),
      subtitle: Text(
        message,
        style: TextStyle(fontSize: 12, color: Colors.grey[600]),
      ),
      trailing: Text(
        _formatRelativeTime(entry.createdAt),
        style: TextStyle(fontSize: 11, color: Colors.grey[500]),
      ),
    );
  }

  Future<void> _performSync() async {
    final result = await ref.read(syncProvider.notifier).syncNow();
    if (!mounted) return;
    ref.invalidate(syncHistoryProvider);
    final messenger = ScaffoldMessenger.of(context);
    if (result == null) {
      messenger.showSnackBar(
        const SnackBar(
          content: Text('فشل المزامنة، تحقق من الاتصال'),
          backgroundColor: AppColors.danger,
        ),
      );
    } else if (result.isSuccess) {
      final hasChanges = result.uploadedCount > 0 || result.downloadedCount > 0;
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            hasChanges
                ? 'تمت المزامنة: رفع ${result.uploadedCount} · سحب ${result.downloadedCount}'
                : 'تتم المزامنة (لا توجد تغييرات)',
          ),
          backgroundColor: AppColors.success,
        ),
      );
    } else {
      messenger.showSnackBar(
        SnackBar(
          content: Text('اكتملت المزامنة مع ${result.failedCount} سجل فاشل'),
          backgroundColor: AppColors.warning,
        ),
      );
    }
  }

  String _formatDateTime(DateTime dt) {
    return '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')} - ${dt.day}/${dt.month}';
  }

  String _formatRelativeTime(DateTime dt) {
    final diff = DateTime.now().difference(dt);
    if (diff.inMinutes < 1) return 'الآن';
    if (diff.inMinutes < 60) return 'منذ ${diff.inMinutes} دقيقة';
    if (diff.inHours < 24) return 'منذ ${diff.inHours} ساعة';
    return 'منذ ${diff.inDays} يوم';
  }
}

/// جلب سجل عمليات المزامنة الحقيقية من طبقة البيانات
final syncHistoryProvider = FutureProvider.autoDispose<List<SyncHistoryEntry>>((
  ref,
) {
  final repo = ref.watch(syncRepositoryProvider);
  return repo.getSyncHistory(limit: 20);
});
