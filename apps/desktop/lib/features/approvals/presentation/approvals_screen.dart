import 'dart:async';

import 'package:core/core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import '../../../core/providers.dart';
import '../../../core/shell_state.dart';
import '../../auth/providers/auth_provider.dart';

/// شاشة طلبات الموافقة (approvals):
/// - العامل عندما يحاول تخريج كمية أكبر من المخزون يرسل طلباً من الموبايل
/// - الطلب يُحفظ محلياً في جهازه ثم يُرفع إلى `dispatch_requests` عبر المزامنة
/// - المدير هنا يقرأ من **قاعدة البيانات المحلية** (بعد السحب) لا من Supabase
///   مباشرة، فيعمل الاعتماد حتى مع انقطاع الشبكة، ويُسجَّل القرار في
///   `sync_queue` ليُرفع في الدورة التالية.
class ApprovalsScreen extends ConsumerStatefulWidget {
  const ApprovalsScreen({super.key});

  @override
  ConsumerState<ApprovalsScreen> createState() => _ApprovalsScreenState();
}

class _ApprovalsScreenState extends ConsumerState<ApprovalsScreen> {
  bool _loading = true;
  bool _syncing = false;
  List<DispatchRequestModel> _requests = const [];
  bool _showAll = false;
  Timer? _autoRefresh;

  /// لم تُقرأ الطلبات لغياب مزرعة محددة (حالة إعداد، لا عطل).
  bool _noFarm = false;

  /// فشلت قراءة الطلبات رغم وجود مزرعة (حالة عطل).
  bool _readFailed = false;

  @override
  void initState() {
    super.initState();
    _load(sync: true);
    // سحب دوري لالتقاط طلبات العمال الجديدة من الأجهزة الأخرى
    _autoRefresh = Timer.periodic(
      const Duration(seconds: 30),
      (_) => _load(silent: true, sync: true),
    );
  }

  @override
  void dispose() {
    _autoRefresh?.cancel();
    super.dispose();
  }

  /// المزرعة النشطة: من الجلسة أولاً، ثم بيانات المستخدم في Supabase
  String _resolveFarmId() {
    final fromSession = ref.read(authProvider).currentUser?.farmId ?? '';
    if (fromSession.isNotEmpty) return fromSession;
    try {
      return ref
              .read(supabaseClientProvider)
              .auth
              .currentUser
              ?.userMetadata?['farm_id']
              ?.toString() ??
          '';
    } catch (e) {
      debugPrint('madjana: approvals farm id skipped: $e');
      return '';
    }
  }

  /// معرّف المدير الذي يتخذ القرار (يُكتب في `decided_by`)
  String? _currentUserId() {
    final uid = ref.read(authProvider).currentUser?.uid;
    if (uid != null && uid.isNotEmpty) return uid;
    try {
      return ref.read(supabaseClientProvider).auth.currentUser?.id;
    } catch (e) {
      debugPrint('madjana: approvals user id skipped: $e');
      return null;
    }
  }

  Future<void> _load({bool silent = false, bool sync = false}) async {
    if (!mounted) return;
    if (!silent) setState(() => _loading = true);

    final farmId = _resolveFarmId();
    final hasFarm = farmId.trim().isNotEmpty;

    // سحب + رفع قبل القراءة: يجلب طلبات بقية الأجهزة ويرفع قرارات معلّقة
    if (sync && hasFarm) {
      try {
        if (mounted) setState(() => _syncing = true);
        await ref.read(syncRepositoryProvider).syncNow(farmId);
      } catch (e) {
        // المزامنة قد تفشل بلا شبكة — القراءة المحلية أدناه تبقى صالحة
        debugPrint('madjana: approvals sync skipped: $e');
      } finally {
        if (mounted) setState(() => _syncing = false);
      }
    }

    // عزل المزرعة إلزامي: `farmId == null` تعني «كل المزارع» في الـ DAO،
    // فتمريرها عند غياب المزرعة كان يخلط طلبات مزارع لا تخص هذا المدير.
    if (!hasFarm) {
      _noFarm = true;
      _readFailed = false;
      _requests = const [];
      ref.read(pendingApprovalsProvider.notifier).state = 0;
      if (mounted) setState(() => _loading = false);
      return;
    }

    _noFarm = false;

    try {
      final dao = ref.read(dispatchRequestDaoProvider);
      final rows = await dao.getAll(farmId: farmId);
      _requests = _showAll
          ? rows
          : rows.where((r) => r.isPending).toList(growable: false);
      _readFailed = false;
    } catch (e) {
      // لا نُفرغ القائمة القديمة ولا نُصفّر العدّاد: نعلن الفشل صراحةً
      debugPrint('madjana: approvals read failed: $e');
      _readFailed = true;
    }

    // شارة العدّاد في شريط التنقل (دائماً بعدّاد المعلقة)
    try {
      final pending = await ref
          .read(dispatchRequestDaoProvider)
          .countPending(farmId: farmId);
      ref.read(pendingApprovalsProvider.notifier).state = pending;
    } catch (e) {
      debugPrint('madjana: pending count skipped: $e');
      _readFailed = true;
    }

    if (mounted) setState(() => _loading = false);
  }

  Future<void> _decide(DispatchRequestModel request, String status) async {
    final id = request.id;
    if (id == null) return;

    try {
      final dao = ref.read(dispatchRequestDaoProvider);
      final decidedBy = _currentUserId();
      final decidedAt = DateTime.now();

      // 1) كتابة محلية + تسجيل العملية في sync_queue (status فقط في الحمولة)
      await dao.decide(
        id: id,
        status: status,
        decidedBy: decidedBy,
        decidedAt: decidedAt,
      );

      // 2) محاولة دفع فورية — لا تُفشل القرار إن لم تتوفر الشبكة
      final farmId = request.farmId.isNotEmpty ? request.farmId : _resolveFarmId();
      if (farmId.isNotEmpty) {
        try {
          await ref.read(syncRepositoryProvider).syncNow(farmId);
        } catch (e) {
          debugPrint('madjana: approvals decision push skipped: $e');
        }
      }

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(status == DispatchRequestModel.statusApproved
              ? 'تمت الموافقة — يمكن للعامل التخريج الآن'
              : 'تم رفض الطلب'),
        ));
      }
      await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('فشل التحديث: $e')),
        );
      }
    }
  }

  Color _statusColor(String? status) {
    switch (status) {
      case DispatchRequestModel.statusApproved:
        return Colors.green.shade700;
      case DispatchRequestModel.statusRejected:
        return Theme.of(context).colorScheme.error;
      default:
        return Colors.orange.shade800;
    }
  }

  String _statusLabel(String? status) {
    switch (status) {
      case DispatchRequestModel.statusApproved:
        return 'معتمد';
      case DispatchRequestModel.statusRejected:
        return 'مرفوض';
      default:
        return 'بانتظار المراجعة';
    }
  }

  /// حالة غير قابلة للعرض (لا مزرعة / فشل قراءة) — تُعلن صراحةً مع إمكانية
  /// إعادة المحاولة، بدل شاشة فارغة توهم بأنه «لا توجد طلبات».
  Widget _buildNotice(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String detail,
    required Color color,
    required VoidCallback onRetry,
  }) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Card(
          elevation: 0,
          color: color.withValues(alpha: 0.06),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: color.withValues(alpha: 0.3)),
          ),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 48, color: color),
                const SizedBox(height: 12),
                Text(
                  title,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: color,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  detail,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.5,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 16),
                TextButton.icon(
                  onPressed: onRetry,
                  icon: const Icon(Icons.refresh, size: 18),
                  label: const Text('إعادة المحاولة'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }

    final dateFormat = DateFormat('yyyy/MM/dd HH:mm');
    final pendingCount = _requests.where((r) => r.isPending).length;

    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.approval,
                  color: Theme.of(context).colorScheme.primary),
              const SizedBox(width: 8),
              Text(
                pendingCount > 0
                    ? 'طلبات التخريج ($pendingCount بانتظارك)'
                    : 'طلبات التخريج',
                style: const TextStyle(
                    fontSize: 16, fontWeight: FontWeight.bold),
              ),
              const Spacer(),
              FilterChip(
                label: const Text('عرض الكل'),
                selected: _showAll,
                onSelected: (v) {
                  setState(() => _showAll = v);
                  _load();
                },
              ),
              IconButton(
                tooltip: 'تحديث ومزامنة',
                icon: _syncing
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh),
                onPressed: _syncing ? null : () => _load(sync: true),
              ),
            ],
          ),
          const SizedBox(height: 12),

          Expanded(
            // ثلاث حالات صريحة، ولا واحدة منها تُظهر «لا توجد طلبات» كذباً:
            //   لا مزرعة / تعذّر القراءة / فارغ فعلاً
            child: _noFarm
                ? _buildNotice(
                    context,
                    icon: Icons.agriculture_outlined,
                    title: 'لا توجد مزرعة محددة',
                    detail:
                        'هذا الحساب غير مرتبط بمزرعة، ولا يمكن عرض طلبات الموافقة '
                        'قبل تحديد المزرعة. اختر المزرعة من إعدادات الحساب.',
                    color: Theme.of(context).colorScheme.tertiary,
                    onRetry: () => _load(sync: true),
                  )
                : _readFailed
                    ? _buildNotice(
                        context,
                        icon: Icons.cloud_off,
                        title: 'تعذّر قراءة الطلبات',
                        detail:
                            'لم نتمكن من قراءة طلبات التخريج لهذه المزرعة. '
                            'الطلبات المعروضة قد تكون ناقصة، والعدّاد غير محدَّث. '
                            'تحقّق من الاتصال ثم أعد المحاولة.',
                        color: Theme.of(context).colorScheme.error,
                        onRetry: () => _load(sync: true),
                      )
                    : _requests.isEmpty
                        ? Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.check_circle_outline,
                                    size: 56, color: Colors.grey[400]),
                                const SizedBox(height: 12),
                                Text(_showAll
                                    ? 'لا توجد طلبات'
                                    : 'لا توجد طلبات معلقة'),
                              ],
                            ),
                          )
                : Card(
                    elevation: 2,
                    child: SingleChildScrollView(
                      scrollDirection: Axis.vertical,
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: DataTable(
                          columns: const [
                            DataColumn(label: Text('التاريخ')),
                            DataColumn(label: Text('الكمية المطلوبة')),
                            DataColumn(label: Text('المخزون وقت الطلب')),
                            DataColumn(label: Text('الفرق')),
                            DataColumn(label: Text('الحالة')),
                            DataColumn(label: Text('إجراء')),
                          ],
                          rows: _requests.map((request) {
                            final totalEggs = request.totalEggs;
                            final stockEggs = request.stockEggs;

                            // عرض الفرق بإشارة صحيحة (مطلوب التخريج − المخزون وقت الطلب)
                            final diff = totalEggs - stockEggs;
                            final diffText = '${diff >= 0 ? '+' : ''}$diff';

                            return DataRow(
                              cells: [
                                DataCell(
                                    Text(dateFormat.format(request.createdAt))),
                                DataCell(Text('$totalEggs بيضة')),
                                DataCell(Text('$stockEggs بيضة')),
                                DataCell(Text(
                                  diffText,
                                  style: TextStyle(
                                    color: diff < 0
                                        ? Theme.of(context).colorScheme.error
                                        : Colors.green,
                                    fontWeight: FontWeight.bold,
                                  ),
                                )),
                                DataCell(Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 10, vertical: 4),
                                  decoration: BoxDecoration(
                                    color: _statusColor(request.status)
                                        .withValues(alpha: 0.15),
                                    borderRadius: BorderRadius.circular(20),
                                  ),
                                  child: Text(
                                    _statusLabel(request.status),
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.bold,
                                      color: _statusColor(request.status),
                                    ),
                                  ),
                                )),
                                DataCell(
                                  request.isPending
                                      ? Row(
                                          children: [
                                            FilledButton.icon(
                                              style: FilledButton.styleFrom(
                                                backgroundColor:
                                                    Colors.green.shade700,
                                              ),
                                              icon: const Icon(Icons.check,
                                                  size: 18),
                                              label: const Text('اعتماد'),
                                              onPressed: () => _decide(
                                                  request,
                                                  DispatchRequestModel
                                                      .statusApproved),
                                            ),
                                            const SizedBox(width: 8),
                                            OutlinedButton.icon(
                                              style: OutlinedButton.styleFrom(
                                                foregroundColor: Theme.of(
                                                        context)
                                                    .colorScheme
                                                    .error,
                                              ),
                                              icon: const Icon(Icons.close,
                                                  size: 18),
                                              label: const Text('رفض'),
                                              onPressed: () => _decide(
                                                  request,
                                                  DispatchRequestModel
                                                      .statusRejected),
                                            ),
                                          ],
                                        )
                                      : const SizedBox.shrink(),
                                ),
                              ],
                            );
                          }).toList(),
                        ),
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}
