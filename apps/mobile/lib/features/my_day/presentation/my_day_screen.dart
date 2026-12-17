import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:core/core.dart';
import '../../../core/design_tokens.dart';
import '../../../core/providers.dart';
import '../../../shared/widgets/modern_ui.dart';
import '../../../shared/widgets/record_review_badge.dart';
import '../../auth/providers/auth_provider.dart';
import '../../reference_data/providers/reference_data_provider.dart';
import '../../sync/providers/sync_provider.dart';

/// ═══════════════════════════════════════════════════════════════════════
/// «يوميّاتي» — شاشة واحدة تجمع كل ما سجّله العامل اليوم.
///
/// قبل هذه الشاشة كان العامل يفتح ست شاشات (بيض، نفوق، استهلاك علف، استلام
/// علف، تخريج، أدوية) ليتأكد أن يومه مسجّل كاملاً، ولا يرى في أيّ منها ما حلّ
/// بسجلاته: هل وصلت الخادم؟ هل اعتمدها المدير؟ هل أُرجعت بملاحظة؟ هذا النقص
/// مذكور في المراجعة §6.3.
///
/// مبادئ التصميم:
///   • قراءة فقط — لا حفظ ولا تعديل من هنا، كي لا تتكرر منطقية الإدخال
///     وتبقى لكل شاشة إدخال مسؤولية واحدة.
///   • فشل قسم واحد لا يُسقط الشاشة: كل مصدر يُقرأ داخل حارسه، والأقسام
///     الفاشلة تُعلَن صراحةً في تنبيه أعلى القائمة.
///   • القسم الفارغ يبقى ظاهراً بوسم «لا توجد سجلات» بدل أن يُحذف، لأن
///     اختفاء القسم يجعل العامل يظن أنه سجّل ما لم يسجّله.
/// ═══════════════════════════════════════════════════════════════════════

/// حزمة سجلات اليوم كما تُقرأ من الطبقة المحلية.
class MyDayBundle {
  final List<EggProductionModel> eggs;
  final List<MortalityModel> mortality;
  final List<FeedConsumptionModel> feedConsumption;
  final List<FeedReceivedModel> feedReceived;
  final List<DispatchModel> dispatches;
  final List<MedicationModel> medications;

  /// أسماء الأقسام التي تعذّرت قراءتها (لا التي كانت فارغة).
  final List<String> failedSections;

  const MyDayBundle({
    this.eggs = const [],
    this.mortality = const [],
    this.feedConsumption = const [],
    this.feedReceived = const [],
    this.dispatches = const [],
    this.medications = const [],
    this.failedSections = const [],
  });

  int get totalEggs => eggs.fold(0, (total, e) => total + e.totalEggs);

  int get totalDeaths => mortality.fold(0, (total, e) => total + e.count);

  double get totalFeedKg =>
      feedConsumption.fold(0.0, (total, e) => total + e.quantityKg);

  /// عدد السجلات التي لم تُزامن بعد (تشمل الفاشل والمتعارض).
  ///
  /// [FeedReceivedModel] لا يحمل `syncStatus` في هذا الإصدار، فهو خارج العدّ
  /// بدل أن نحسبه «مُزامناً» بلا دليل.
  int get pendingCount =>
      eggs.where((e) => e.syncStatus != SyncStatus.synced).length +
      mortality.where((e) => e.syncStatus != SyncStatus.synced).length +
      feedConsumption.where((e) => e.syncStatus != SyncStatus.synced).length +
      dispatches.where((e) => e.syncStatus != SyncStatus.synced).length +
      medications.where((e) => e.syncStatus != SyncStatus.synced).length;
}

/// قراءة موحّدة ليوم واحد. كل مصدر داخل حارسه الخاص.
final myDayProvider =
    FutureProvider.autoDispose.family<MyDayBundle, String>((ref, farmId) async {
  if (farmId.isEmpty) return const MyDayBundle();

  final now = DateTime.now();
  final from = DateTime(now.year, now.month, now.day);

  final eggRepo = ref.read(eggProductionRepositoryProvider);
  final mortalityRepo = ref.read(mortalityRepositoryProvider);
  final feedRepo = ref.read(feedRepositoryProvider);
  final dispatchRepo = ref.read(dispatchRepositoryProvider);
  final medicationRepo = ref.read(medicationRepositoryProvider);

  final failed = <String>[];

  // الستة تُطلق معاً ثم تُنتظر: يوم كامل من ستة مصادر شبكةً واحداً بعد الآخر
  // يُطيل زمن الفتح بلا داعٍ. كل واحد يحمل حارسه، فلا يُفشل الآخرين.
  final eggsFuture = _guard('البيض', failed, () => eggRepo.getTodayRecords(farmId));
  final mortalityFuture =
      _guard('النفوق', failed, () => mortalityRepo.getTodayRecords(farmId));
  final consumptionFuture = _guard(
    'استهلاك العلف',
    failed,
    () => feedRepo.getTodayConsumption(farmId),
  );
  final receivedFuture = _guard(
    'استلام العلف',
    failed,
    () => feedRepo.getAllReceived(farmId: farmId, fromDate: from, toDate: now),
  );
  final dispatchFuture = _guard(
    'التخريج',
    failed,
    () => dispatchRepo.getAll(farmId: farmId, fromDate: from, toDate: now),
  );
  final medicationFuture = _guard(
    'الأدوية',
    failed,
    () => medicationRepo.getAll(farmId: farmId, fromDate: from, toDate: now),
  );

  return MyDayBundle(
    eggs: await eggsFuture,
    mortality: await mortalityFuture,
    feedConsumption: await consumptionFuture,
    feedReceived: await receivedFuture,
    dispatches: await dispatchFuture,
    medications: await medicationFuture,
    failedSections: List<String>.unmodifiable(failed),
  );
});

Future<List<T>> _guard<T>(
  String label,
  List<String> failed,
  Future<List<T>> Function() run,
) async {
  try {
    return await run();
  } catch (e) {
    // التفصيل يُسجّله `FailureListener` في الجذر؛ تكراره هنا ضجيج. المهم أن
    // يُعلَن القسم الفاشل للعامل بدل أن يبدو اليوم ناقصاً بلا سبب.
    // M10: الالتقاط صاخب — نطبع السبب قبل صبّ الصفّ الفارغ.
    debugPrint('madjana: my_day section "$label" failed: $e');
    failed.add(label);
    return <T>[];
  }
}

class MyDayScreen extends ConsumerWidget {
  const MyDayScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final user = ref.watch(authProvider).currentUser;
    final farmId = user?.farmId ?? '';
    final syncState = ref.watch(syncProvider);
    final bundleAsync = ref.watch(myDayProvider(farmId));
    final flockList =
        ref.watch(flocksProvider(farmId)).value ?? const <FlockModel>[];

    String flockName(String? id) {
      if (id == null || id.isEmpty) return '';
      for (final f in flockList) {
        if (f.id == id) return f.breed;
      }
      return 'قطيع';
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('يوميّاتي'),
        actions: [
          // ═══ PHASE 3: الشارة الموحّدة بدل تكرار نسخة في كل شاشة ═══
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
            child: Center(
              child: PendingSyncBadge(
                pendingCount: syncState.pendingCount,
                isSyncing: syncState.isSyncing,
                tooltip: 'انقر للمزامنة الآن',
                onTap: syncState.isSyncing
                    ? null
                    : () => ref.read(syncProvider.notifier).syncNow(),
              ),
            ),
          ),
          IconButton(
            tooltip: 'تحديث',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: () => ref.invalidate(myDayProvider(farmId)),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          ref.invalidate(myDayProvider(farmId));
          try {
            await ref.read(myDayProvider(farmId).future);
          } catch (e) {
            // الخطأ يظهر داخل الشاشة؛ لا داعي لإسقاط سحب التحديث.
            // M10: نطبع السبب كي لا يمرّ الفشل صامتاً أثناء التحديث اليدوي.
            debugPrint('madjana: my_day refresh failed: $e');
          }
        },
        child: bundleAsync.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (e, _) {
            // السبب الخام يبقى في السجل (وفي `FailureListener` بالجذر) لأن
            // المستخدم لا يستفيد من «database is locked» في واجهته؛ ما
            // يفيده هو ما يفعله الآن.
            debugPrint('madjana: my_day load failed: $e');
            return ListView(
              padding: const EdgeInsets.all(AppSpacing.md),
              children: [
                _Notice(
                  icon: Icons.error_outline_rounded,
                  text: 'تعذّر تحميل سجلات اليوم',
                  detail:
                      'تحقّق من الاتصال ثم اسحب للأسفل للتحديث. '
                      'إن تكرّر الخطأ فأعد فتح الشاشة.',
                  color: scheme.error,
                ),
              ],
            );
          },
          data: (bundle) => _Body(bundle: bundle, flockName: flockName),
        ),
      ),
    );
  }
}

class _Body extends StatelessWidget {
  final MyDayBundle bundle;
  final String Function(String?) flockName;

  const _Body({required this.bundle, required this.flockName});

  static const _sectionGap = SizedBox(height: AppSpacing.sm);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final now = DateTime.now();

    return ListView(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.md,
        AppSpacing.md,
        AppSpacing.xxl,
      ),
      children: [
        _DayHeader(now: now, bundle: bundle),

        if (bundle.failedSections.isNotEmpty) ...[
          _sectionGap,
          _Notice(
            icon: Icons.wifi_off_rounded,
            text: 'تعذّر قراءة: ${bundle.failedSections.join('، ')}',
            detail: 'بقية الأقسام معروضة. اسحب للتحديث عند عودة الشبكة.',
            color: scheme.tertiary,
          ),
        ],

        _sectionGap,

        // ───── إنتاج البيض ─────
        _Section(
          icon: Icons.egg_rounded,
          title: 'إنتاج البيض',
          count: bundle.eggs.length,
          color: scheme.primary,
          emptyHint: 'لم تُسجّل إنتاجاً اليوم',
          rows: [
            for (final e in bundle.eggs)
              _RecordCard(
                title: '${Formatters.formatNumber(e.totalEggs)} بيضة',
                subtitle: _eggSubtitle(e, flockName(e.flockId)),
                syncStatus: e.syncStatus,
                reviewStatus: e.reviewStatus,
                reviewNote: e.reviewNote,
              ),
          ],
        ),

        // ───── النفوق ─────
        _Section(
          icon: Icons.heart_broken_rounded,
          title: 'النفوق',
          count: bundle.mortality.length,
          color: scheme.error,
          emptyHint: 'لا نفوق مسجّل اليوم',
          rows: [
            for (final m in bundle.mortality)
              _RecordCard(
                title: '${Formatters.formatNumber(m.count)} طير',
                subtitle: _mortalitySubtitle(m, flockName(m.flockId)),
                syncStatus: m.syncStatus,
                reviewStatus: m.reviewStatus,
                reviewNote: m.reviewNote,
              ),
          ],
        ),

        // ───── استهلاك العلف ─────
        _Section(
          icon: Icons.grain_rounded,
          title: 'استهلاك العلف',
          count: bundle.feedConsumption.length,
          color: scheme.secondary,
          emptyHint: 'لم يُسجّل استهلاك علف اليوم',
          rows: [
            for (final f in bundle.feedConsumption)
              _RecordCard(
                title: '${Formatters.formatNumber(f.quantityKg)} كغ',
                subtitle: _consumptionSubtitle(f, flockName(f.flockId)),
                syncStatus: f.syncStatus,
                reviewStatus: f.reviewStatus,
                reviewNote: f.reviewNote,
              ),
          ],
        ),

        // ───── استلام العلف ─────
        // لا `syncStatus` على هذا النموذج في هذا الإصدار، فلا شارة مزامنة له.
        _Section(
          icon: Icons.inventory_2_rounded,
          title: 'استلام العلف',
          count: bundle.feedReceived.length,
          color: scheme.tertiary,
          emptyHint: 'لا شحنة علف مستلمة اليوم',
          rows: [
            for (final r in bundle.feedReceived)
              _RecordCard(
                title: '${Formatters.formatNumber(r.quantityKg)} كغ',
                subtitle: _receivedSubtitle(r),
              ),
          ],
        ),

        // ───── تخريج البيض ─────
        _Section(
          icon: Icons.local_shipping_rounded,
          title: 'تخريج البيض',
          count: bundle.dispatches.length,
          color: scheme.primary,
          emptyHint: 'لا تخريج اليوم',
          rows: [
            for (final d in bundle.dispatches)
              _RecordCard(
                title: '${Formatters.formatNumber(d.cartons)} كرتون'
                    '${d.trays > 0 ? ' + ${d.trays} صحن' : ''}',
                subtitle: 'حالة الدفع: ${_paymentLabel(d.paymentStatus)}',
                syncStatus: d.syncStatus,
              ),
          ],
        ),

        // ───── الأدوية ─────
        _Section(
          icon: Icons.medical_services_rounded,
          title: 'الأدوية',
          count: bundle.medications.length,
          color: scheme.tertiary,
          emptyHint: 'لا دواء مسجّل اليوم',
          rows: [
            for (final m in bundle.medications)
              _RecordCard(
                title: m.medicineName,
                subtitle: _medicationSubtitle(m),
                syncStatus: m.syncStatus,
              ),
          ],
        ),

        _sectionGap,

        // تصريح صريح بدل صمت: هذه الشاشة قراءة فقط.
        Text(
          'هذه الشاشة للعرض فقط. لتعديل أي سجل افتح شاشته من الرئيسية.',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: AppTypography.caption,
            color: scheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }

  // ─── بناء التفصيل: يُخفى الحقل الصفري بدل طباعة أصفار لا تعني شيئاً ───

  static String _eggSubtitle(EggProductionModel e, String flock) {
    final parts = <String>[
      if (flock.isNotEmpty) flock,
      if (e.cartons > 0) '${e.cartons} كرتون',
      if (e.trays > 0) '${e.trays} صحن',
      if (e.looseEggs > 0) '${e.looseEggs} بيضة',
      if (e.brokenEggs > 0) 'مكسور ${e.brokenEggs}',
      if (e.dirtyEggs > 0) 'وسخ ${e.dirtyEggs}',
      if (e.sectionNo != null) 'عنبر ${e.sectionNo}',
    ];
    return parts.join(' · ');
  }

  static String _mortalitySubtitle(MortalityModel m, String flock) {
    final parts = <String>[
      m.reason.label,
      if (flock.isNotEmpty) flock,
      if (m.sectionNo != null) 'عنبر ${m.sectionNo}',
      if ((m.imageUrl ?? '').isNotEmpty) 'مع صورة',
    ];
    return parts.join(' · ');
  }

  static String _consumptionSubtitle(
    FeedConsumptionModel f,
    String flock,
  ) {
    final parts = <String>[
      _entryModeLabel(f.entryMode),
      if (flock.isNotEmpty) flock,
      if (f.bagsCount > 0) '${f.bagsCount} كيس',
      if (f.sectionNo != null) 'عنبر ${f.sectionNo}',
    ];
    return parts.join(' · ');
  }

  static String _receivedSubtitle(FeedReceivedModel r) {
    final parts = <String>[
      _feedTypeLabel(r.feedType),
      if ((r.supplier ?? '').isNotEmpty) r.supplier!,
      if ((r.invoiceNumber ?? '').isNotEmpty) 'فاتورة ${r.invoiceNumber}',
      if (r.sectionNo != null) 'عنبر ${r.sectionNo}',
    ];
    return parts.join(' · ');
  }

  static String _medicationSubtitle(MedicationModel m) {
    final parts = <String>[
      _medicationTypeLabel(m.type),
      m.dosage,
      if (m.withdrawalDays > 0) 'سحب ${m.withdrawalDays} يوم',
    ];
    return parts.join(' · ');
  }

  // ─── تسميات عربية: هذه الأنواع لا تحمل `label` في `core` ───

  static String _entryModeLabel(FeedEntryMode mode) {
    switch (mode) {
      case FeedEntryMode.bags:
        return 'أكياس';
      case FeedEntryMode.kg:
        return 'كيلوغرام';
      case FeedEntryMode.ton:
        return 'طن';
    }
  }

  static String _feedTypeLabel(FeedType type) {
    switch (type) {
      case FeedType.main:
        return 'علف أساسي';
      case FeedType.starter:
        return 'بادئ';
      case FeedType.grower:
        return 'نامي';
      case FeedType.layer:
        return 'بياض';
    }
  }

  static String _medicationTypeLabel(MedicationType type) {
    switch (type) {
      case MedicationType.drug:
        return 'دواء';
      case MedicationType.vaccine:
        return 'لقاح';
      case MedicationType.vitamin:
        return 'فيتامين';
    }
  }

  static String _paymentLabel(PaymentStatus status) {
    switch (status) {
      case PaymentStatus.unpaid:
        return 'غير مدفوع';
      case PaymentStatus.partial:
        return 'مدفوع جزئياً';
      case PaymentStatus.paid:
        return 'مدفوع';
    }
  }
}

/// رأس اليوم: التاريخ + ثلاثة أرقام تجمع اليوم في سطر واحد.
class _DayHeader extends StatelessWidget {
  final DateTime now;
  final MyDayBundle bundle;

  const _DayHeader({required this.now, required this.bundle});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.35),
        borderRadius: AppRadius.radiusLg,
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.6),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            Formatters.formatDateWithDay(now),
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Row(
            children: [
              Expanded(
                child: _MiniStat(
                  label: 'بيض',
                  value: Formatters.formatNumber(bundle.totalEggs),
                ),
              ),
              Expanded(
                child: _MiniStat(
                  label: 'نفوق',
                  value: Formatters.formatNumber(bundle.totalDeaths),
                ),
              ),
              Expanded(
                child: _MiniStat(
                  label: 'علف (كغ)',
                  value: Formatters.formatNumber(bundle.totalFeedKg),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _MiniStat extends StatelessWidget {
  final String label;
  final String value;

  const _MiniStat({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          value,
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.bold,
          ),
        ),
        Text(
          label,
          style: TextStyle(
            fontSize: AppTypography.caption,
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

class _Section extends StatelessWidget {
  final IconData icon;
  final String title;
  final int count;
  final Color color;
  final String emptyHint;
  final List<Widget> rows;

  const _Section({
    required this.icon,
    required this.title,
    required this.count,
    required this.color,
    required this.emptyHint,
    required this.rows,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Container(
      margin: const EdgeInsets.only(bottom: AppSpacing.sm),
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.35),
        borderRadius: AppRadius.radiusLg,
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.6),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 18, color: color),
              const SizedBox(width: AppSpacing.xs),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: AppTypography.label,
                    fontWeight: FontWeight.bold,
                    color: scheme.onSurface,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.xs,
                  vertical: 2,
                ),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.14),
                  borderRadius: AppRadius.radiusFull,
                ),
                child: Text(
                  '$count',
                  style: TextStyle(
                    fontSize: AppTypography.caption,
                    fontWeight: FontWeight.bold,
                    color: color,
                  ),
                ),
              ),
            ],
          ),
          if (rows.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.xs),
              child: Text(
                emptyHint,
                style: TextStyle(
                  fontSize: AppTypography.bodySm,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            )
          else
            ...rows,
        ],
      ),
    );
  }
}

/// بطاقة سجل واحد: العنوان + التفصيل + شارتا المزامنة والمراجعة.
class _RecordCard extends StatelessWidget {
  final String title;
  final String subtitle;
  final SyncStatus? syncStatus;
  final String? reviewStatus;
  final String? reviewNote;

  const _RecordCard({
    required this.title,
    required this.subtitle,
    this.syncStatus,
    this.reviewStatus,
    this.reviewNote,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final hasBadges = syncStatus != null || reviewStatus != null;

    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: AppTypography.bodyMd,
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurface,
                  ),
                ),
              ),
              if (hasBadges)
                Wrap(
                  spacing: AppSpacing.xxs,
                  children: [
                    if (syncStatus != null) _SyncChip(status: syncStatus!),
                    if (reviewStatus != null)
                      RecordReviewBadge(
                        status: reviewStatus!,
                        note: reviewNote,
                      ),
                  ],
                ),
            ],
          ),
          if (subtitle.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                subtitle,
                style: TextStyle(
                  fontSize: AppTypography.bodySm,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// حالة مزامنة سجل واحد.
///
/// «مُزامن» لا يُعرض: شارة هادئة على كل سطر تُفقد العين حساسيتها، والمطلوب
/// أن يلفت الانتباه السجل العالق فقط.
class _SyncChip extends StatelessWidget {
  final SyncStatus status;

  const _SyncChip({required this.status});

  @override
  Widget build(BuildContext context) {
    if (status == SyncStatus.synced) return const SizedBox.shrink();

    final scheme = Theme.of(context).colorScheme;
    final label = switch (status) {
      SyncStatus.pending => 'بانتظار المزامنة',
      SyncStatus.processing => 'جارٍ الإرسال',
      SyncStatus.failed => 'فشل الإرسال',
      SyncStatus.conflict => 'تعارض يحتاج قراراً',
      SyncStatus.synced => '',
    };
    final color = switch (status) {
      SyncStatus.pending => scheme.tertiary,
      SyncStatus.processing => scheme.primary,
      SyncStatus.failed => scheme.error,
      SyncStatus.conflict => scheme.error,
      SyncStatus.synced => scheme.primary,
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: AppRadius.radiusSm,
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }
}

/// شريط تحذير/معلومة صغير.
class _Notice extends StatelessWidget {
  final IconData icon;
  final String text;
  final String detail;
  final Color color;

  const _Notice({
    required this.icon,
    required this.text,
    required this.detail,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Container(
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: AppRadius.radiusMd,
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: AppSpacing.xs),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  text,
                  style: TextStyle(
                    fontSize: AppTypography.bodySm,
                    fontWeight: FontWeight.w600,
                    color: color,
                  ),
                ),
                if (detail.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      detail,
                      style: TextStyle(
                        fontSize: AppTypography.caption,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
