import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:core/core.dart';
import '../../../core/design_tokens.dart';
import '../../../shared/widgets/custom_numpad.dart';
import '../../../shared/widgets/date_picker_field.dart';
import '../../../shared/widgets/farm_selector.dart';
import '../../../shared/widgets/modern_ui.dart';
import '../../../shared/widgets/record_review_badge.dart';
import '../../../shared/widgets/tray_stock_banner.dart';
import '../../auth/providers/auth_provider.dart';
import '../../reference_data/providers/reference_data_provider.dart';
import '../../sync/providers/sync_provider.dart';
import '../providers/egg_production_provider.dart';

/// شاشة إدخال البيض
/// - Numpad مخصص
/// - تحويل تلقائي (صحون←كراتين، بيضات←صحون)
/// - حساب total_eggs في الوقت الفعلي
/// - زر "نسخ من أمس"
class EggProductionScreen extends ConsumerStatefulWidget {
  const EggProductionScreen({super.key});

  @override
  ConsumerState<EggProductionScreen> createState() =>
      _EggProductionScreenState();
}

class _EggProductionScreenState extends ConsumerState<EggProductionScreen> {
  DateTime _selectedDate = DateTime.now();
  String? _selectedFlockId;
  int? _selectedSection;
  int _cartons = 0;
  int _trays = 0;
  int _looseEggs = 0;
  int _brokenEggs = 0;
  int _dirtyEggs = 0;
  double? _trayWeight;

  // الحقل النشط حالياً للـ Numpad
  String _activeField = 'cartons';

  // سجلات اليوم
  List<EggProductionModel> _todayRecords = [];

  int get _totalEggs => EggCalculator.calculateTotal(
    cartons: _cartons,
    trays: _trays,
    looseEggs: _looseEggs,
  );

  void _onNumpadKey(String key) {
    setState(() {
      int currentValue;
      switch (_activeField) {
        case 'cartons':
          currentValue = _cartons;
          break;
        case 'trays':
          currentValue = _trays;
          break;
        case 'loose':
          currentValue = _looseEggs;
          break;
        case 'broken':
          currentValue = _brokenEggs;
          break;
        case 'dirty':
          currentValue = _dirtyEggs;
          break;
        default:
          return;
      }

      if (key == 'clear') {
        currentValue = 0;
      } else if (key == 'backspace') {
        currentValue = currentValue ~/ 10;
      } else {
        currentValue = currentValue * 10 + int.parse(key);
      }

      switch (_activeField) {
        case 'cartons':
          _cartons = currentValue;
          break;
        case 'trays':
          _trays = currentValue;
          break;
        case 'loose':
          _looseEggs = currentValue;
          break;
        case 'broken':
          _brokenEggs = currentValue;
          break;
        case 'dirty':
          _dirtyEggs = currentValue;
          break;
      }
    });
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadTodayRecords());
  }

  Future<void> _loadTodayRecords() async {
    try {
      final user = ref.read(authProvider).currentUser;
      final farmId = user?.farmId ?? '';
      final now = DateTime.now();
      final todayStart = DateTime(now.year, now.month, now.day);
      final records = await ref
          .read(eggProductionProvider.notifier)
          .getRecords(farmId: farmId, fromDate: todayStart, toDate: now);
      if (mounted) setState(() => _todayRecords = records);
    } catch (e) {
      debugPrint('_loadTodayRecords failed: $e');
      if (!mounted) return;
      AppSnack.error(context, 'تعذّر تحميل سجلات اليوم');
    }
  }

  Future<void> _save() async {
    if (_selectedFlockId == null) {
      _showError('اختر المدجنة');
      return;
    }
    if (_totalEggs == 0) {
      _showError('الإجمالي لا يمكن أن يكون صفراً');
      return;
    }

    final user = ref.read(authProvider).currentUser;
    if (user == null || user.farmId == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('خطأ في بيانات المستخدم'),
            backgroundColor: AppColors.danger,
          ),
        );
      }
      return;
    }
    final farmId = user.farmId!;

    final flocks =
        ref.read(flocksProvider(farmId)).value ?? const <FlockModel>[];
    final flock = flocks.where((f) => f.id == _selectedFlockId).firstOrNull;
    final needsSection = (flock?.sectionsCount ?? 1) > 1;

    if (needsSection && _selectedSection == null) {
      _showError('اختر العنبر');
      return;
    }

    // ═══ PHASE 3 (3c): تأكيدان قبل الحفظ — لا منع ═══
    //
    // (أ) فحص المعقولية: تحذير ويُسمح بالحفظ، لأن الرقم قد يكون صحيحاً فعلاً
    //     (يوم جمع مزدوج، خطأ سابق يُصحّح). نفس صياغة `TrayStockBanner`
    //     حتى يتعلّم العامل لغة واحدة.
    final warning = _sanityWarning(flock?.currentCount ?? 0);
    if (warning != null) {
      final proceed = await _confirm(
        'تحقّق من الأرقام',
        '$warning\n\nسيُسمح بالحفظ ويُسجَّل الرقم كما هو.',
        'الرقم صحيح، تابع',
      );
      if (!proceed) return;
    }

    // (ب) السجل نفسه موجود بالفعل لنفس (مدجنة + تاريخ + عنبر): الحفظ سيستبدل
    //     قيمه ويُصدر إصداراً جديداً. الطريقة الوحيدة التي يجوز بها أن يحدث
    //     هذا عن غير قصد هي إدخال ثانٍ في اليوم نفسه، فنسأل صراحةً.
    //
    //     ═══ PHASE 4 ═══
    //     كان الفحص يقرأ `_todayRecords` المحمَّلة عند فتح الشاشة (سجلات اليوم
    //     فقط)، فمن يُدخل **تاريخاً سابقاً** كان يستبدل سجلاً قائماً بلا تنبيه.
    //     البديل الساذج (جلب كل التاريخ) يجعل شاشة يومية تقرأ جدولاً غير محدود
    //     عند كل فتح. الحل: استعلام نقطي بسجل واحد عند الحفظ فقط — تكلفة ثابتة
    //     مهما كبر التاريخ، ومطابقة تامة لِما سيفعله `EggProductionDao.insert`.
    //
    //     يستخدم الاستعلام المباشر لا `_todayRecords`، فحالة اليوم المشحونة عند
    //     الفتح تبقى للعرض فقط. وإذا فشل الفحص لا نمنع الحفظ: Offline-first
    //     يعني أن تعذّر التحقق ليس سبباً لإسقاط إدخال العامل.
    final dateStr = _formatDateOnly(_selectedDate);
    final sectionNo = needsSection ? _selectedSection : null;
    final clash = await ref.read(eggProductionProvider.notifier).getExactRecord(
          farmId: farmId,
          flockId: _selectedFlockId!,
          date: _selectedDate,
          sectionNo: sectionNo,
        );

    if (!mounted) return;

    if (clash != null) {
      final previous = 'كراتين ${clash.cartons} · صحون ${clash.trays} · '
          'منفردة ${clash.looseEggs}';
      final nowValue = 'كراتين $_cartons · صحون $_trays · منفردة $_looseEggs';
      // التاريخ يظهر في النص لأنه لم يعد «اليوم» بالضرورة: إدخال بتاريخ سابق
      // يجب أن يقرأ صراحةً أي يوم سيُستبدل، وإلا بدا التنبيه عن اليوم الحالي.
      final proceed = await _confirm(
        'سجل هذا اليوم موجود',
        'يوجد سجل لهذا القطيع في $dateStr بقيم:\n$previous\n\n'
            'الحفظ سيستبدلها بـ:\n$nowValue\n\n'
            'لن تُجمع الكميتان، ويُرفع إصدار السجل للمراجعة.',
        'استبدال',
      );
      if (!proceed) return;
    }

    final record = EggProductionModel(
      farmId: farmId,
      flockId: _selectedFlockId!,
      date: _selectedDate,
      cartons: _cartons,
      trays: _trays,
      looseEggs: _looseEggs,
      brokenEggs: _brokenEggs,
      dirtyEggs: _dirtyEggs,
      trayWeightKg: _trayWeight,
      workerId: user.uid,
      sectionNo: needsSection ? _selectedSection : null,
    );

    final result = await ref.read(eggProductionProvider.notifier).save(record);

    if (result.success) {
      if (mounted) {
        _showSuccess('تم الحفظ بنجاح');
        _clearFields();
        _loadTodayRecords();
      }
      // الرفع الفوري بعد الحفظ: الاعتماد على المؤقت الدوري وحده يترك
      // السجل «في الانتظار» حتى 30 ثانية، فيقرأه العامل على أنه فشل.
      // التخريج كان يفعل هذا (_syncNow) بينما الإنتاج لم يكن.
      unawaited(ref.read(syncProvider.notifier).syncAfterWrite());
    } else {
      _showError(result.error ?? 'فشل الحفظ');
    }
  }

  Future<void> _copyFromYesterday() async {
    final user = ref.read(authProvider).currentUser;
    if (user == null || user.farmId == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('خطأ في بيانات المستخدم'),
            backgroundColor: AppColors.danger,
          ),
        );
      }
      return;
    }
    final farmId = user.farmId!;

    final yesterday = DateTime.now().subtract(const Duration(days: 1));
    final record = await ref
        .read(eggProductionProvider.notifier)
        .getRecordByDate(farmId, yesterday);

    if (record != null) {
      setState(() {
        _cartons = record.cartons;
        _trays = record.trays;
        _looseEggs = record.looseEggs;
        _brokenEggs = record.brokenEggs;
        _dirtyEggs = record.dirtyEggs;
      });
    } else {
      _showError('لا توجد بيانات ليوم أمس');
    }
  }

  void _clearFields() {
    setState(() {
      _cartons = 0;
      _trays = 0;
      _looseEggs = 0;
      _brokenEggs = 0;
      _dirtyEggs = 0;
      _trayWeight = null;
    });
  }

  void _showError(String message) => AppSnack.error(context, message);

  void _showSuccess(String message) => AppSnack.success(context, message);

  // ═══════════════════════════════════════════════════════════════════
  // PHASE 3 (3c) — تأكيدان قبل الحفظ
  //
  // الشاشة كانت تحفظ أي رقم يُدخل بلا سؤال. في الميدان هذا يعني أن خطأ
  // إصبع واحد (12 بدل 2 كرتونة) يصبح سجلاً يُبنى عليه تقرير، ثم يُكتشف
  // بعد أسبوع. لا نمنع — لأن المنع يدفع العامل إلى تكييف الأرقام لينجح
  // الحفظ، وهو أسوأ من رقم شاذّ معروف — بل نُظهر ما فهمناه ونطلب تأكيداً.
  // ═══════════════════════════════════════════════════════════════════

  /// فحص معقولية (3c-أ): يعيد نص التحذير، أو null إن كان الإدخال طبيعياً.
  ///
  /// الحدود مستعارة من `AppConstants` لا مكتوبة يدوياً، حتى لا تتباعد عن
  /// قواعد التحويل التي يعرفها العامل: 30 بيضة = صحن، 12 صحناً = كرتون.
  String? _sanityWarning(int flockCurrentCount) {
    final issues = <String>[];

    if (_trays >= AppConstants.traysPerCarton) {
      issues.add(
        'الصحون بلغت $_trays — ما يعادل كرتونة كاملة أو أكثر. '
        'لكل كرتونة ${AppConstants.traysPerCarton} صحناً.',
      );
    }
    if (_looseEggs >= AppConstants.eggsPerTray) {
      issues.add(
        'البيضات المنفردة بلغت $_looseEggs — ما يعادل صحناً كاملاً أو أكثر. '
        'لكل صحن ${AppConstants.eggsPerTray} بيضة.',
      );
    }
    if (flockCurrentCount > 0 && _totalEggs > flockCurrentCount) {
      issues.add(
        'الإجمالي $_totalEggs بيضة مقابل $flockCurrentCount طائراً في القطيع. '
        'الطيور لا تبيض أكثر من بيضة في اليوم.',
      );
    }
    if (_brokenEggs + _dirtyEggs > _totalEggs) {
      issues.add(
        'المكسور والأرضي (${_brokenEggs + _dirtyEggs}) أكثر من صافي الإنتاج '
        '($_totalEggs).',
      );
    }

    return issues.isEmpty ? null : issues.join('\n');
  }

  /// حوار تأكيد واحد يستخدمه الفحصان.
  Future<bool> _confirm(
    String title,
    String message,
    String confirmLabel,
  ) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('رجوع للتعديل'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(confirmLabel),
          ),
        ],
      ),
    );
    return ok ?? false;
  }

  /// مفتاح تاريخ يومي (بلا وقت) للمقارنة بين نماذج اليوم والسجل المحفوظ.
  static String _formatDateOnly(DateTime d) => d.toIso8601String().split('T').first;


  /// كلمة الوحدة العربية لعداد (كرتونة / صحن / بيضة ...) حسب قواعد اللغة
  String _unitWord(int count, String kind) {
    if (count >= 3 && count <= 10) {
      if (kind == 'tray') return 'صحون';
      if (kind == 'loose') return 'بيضات';
      return 'كراتين';
    }
    switch (count) {
      case 0:
        return kind == 'loose' ? 'بيضات' : 'كرتونة';
      case 1:
        return kind == 'loose' ? 'بيضة' : (kind == 'tray' ? 'صحن' : 'كرتونة');
      case 2:
        return kind == 'loose' ? 'بيضتان' : (kind == 'tray' ? 'صحفان' : 'كرتونتان');
      default:
        return kind == 'loose' ? 'بيضة' : (kind == 'tray' ? 'صحن' : 'كرتونة');
    }
  }

  /// التحويل المكافئ لإجمالي البيض (كربونة + صحون + بيضات)
  String _formatEquivalent(int totalEggs) {
    if (totalEggs <= 0) return '';
    final breakdown = EggCalculator.normalize(
      cartons: 0,
      trays: 0,
      looseEggs: totalEggs,
    );
    final cartonsPart =
        '${Formatters.formatNumber(breakdown.cartons)} ${_unitWord(breakdown.cartons, "carton")}';
    final traysPart =
        '${Formatters.formatNumber(breakdown.trays)} ${_unitWord(breakdown.trays, "tray")}';
    final loosePart =
        '${Formatters.formatNumber(breakdown.looseEggs)} ${_unitWord(breakdown.looseEggs, "loose")}';
    return '≈ $cartonsPart + $traysPart + $loosePart';
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(authProvider).currentUser;
    final farmId = user?.farmId ?? '';
    final flocksAsync = ref.watch(flocksProvider(farmId));
    final flocks = flocksAsync.value ?? const <FlockModel>[];

    // ═══ PHASE 3: نفس فحص `_save()` لكن مضمّناً في الشاشة ═══
    // الحارس قبل الحفظ يبقى هو الفاصل الأخير؛ هذا عرض مبكّر ليُصحَّح الخطأ
    // أثناء الكتابة لا بعد نافذة منبثقة. النص يقول صراحةً إن الحفظ مسموح،
    // لأن التحذير الذي يُقرأ كحظر يدفع العامل إلى تزييف الرقم (المراجعة §2.5).
    final selectedFlock =
        flocks.where((f) => f.id == _selectedFlockId).firstOrNull;
    final sanityWarning = _sanityWarning(selectedFlock?.currentCount ?? 0);

    return Scaffold(
      appBar: AppBar(title: const Text('إدخال البيض')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // مبدّل المدجنة (عند الربط المتعدد)
            const Align(
              alignment: Alignment.centerRight,
              child: FarmSelector(),
            ),
            const SizedBox(height: 12),
            // التاريخ
            DatePickerField(
              value: _selectedDate,
              label: 'التاريخ',
              onChanged: (date) => setState(() => _selectedDate = date),
            ),
            const SizedBox(height: 16),

            // اختيار القطيع
            DropdownButtonFormField<String>(
              // ═══ H-10 FIX: قيمة آمنة بعد تبديل المزرعة ═══
              initialValue: flocks.any((f) => f.id == _selectedFlockId)
                  ? _selectedFlockId
                  : null,
              decoration: const InputDecoration(labelText: 'المدجنة / القطيع'),
              items: flocks.map((flock) {
                return DropdownMenuItem(
                  value: flock.id,
                  child: Text(flock.displayName),
                );
              }).toList(),
              onChanged: (v) => setState(() {
                _selectedFlockId = v;
                _selectedSection = null;
              }),
            ),
            const SizedBox(height: 16),

            // اختيار العنبر (يظهر إذا كانت المدجنة بها أكثر من عنبر)
            if (_selectedFlockId != null &&
                (flocks
                            .where((f) => f.id == _selectedFlockId)
                            .firstOrNull
                            ?.sectionsCount ??
                        1) >
                    1) ...[
              DropdownButtonFormField<int>(
                initialValue: _selectedSection,
                decoration: const InputDecoration(labelText: 'العنبر *'),
                items: List.generate(
                  flocks
                      .where((f) => f.id == _selectedFlockId)
                      .firstOrNull!
                      .sectionsCount,
                  (i) => DropdownMenuItem(
                    value: i + 1,
                    child: Text('عنبر ${i + 1}'),
                  ),
                ),
                onChanged: (v) => setState(() => _selectedSection = v),
              ),
            ],
            const SizedBox(height: 24),

            // حقول الإدخال
            _buildNumberField(
              label: 'كراتين',
              value: _cartons,
              fieldKey: 'cartons',
            ),
            const SizedBox(height: 12),
            _buildNumberField(
              label: 'صحون (0-11)',
              value: _trays,
              fieldKey: 'trays',
            ),
            const SizedBox(height: 12),
            _buildNumberField(
              label: 'بيضات منفردة (0-29)',
              value: _looseEggs,
              fieldKey: 'loose',
            ),
            const SizedBox(height: 16),

            // الإجمالي
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: const Color(
                  AppConstants.colorInfo,
                ).withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'الإجمالي:',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                  Text(
                    Formatters.formatNumber(_totalEggs),
                    style: const TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.bold,
                      color: Color(AppConstants.colorInfo),
                    ),
                  ),
                ],
              ),
            ),
// التحويل المكافئ (كربونة / صحون / بيضات)
            Container(
              padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 14),
              decoration: BoxDecoration(
                color: AppColors.accentSoft.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: AppColors.accentSoft.withValues(alpha: 0.15)),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Text(
                    'الإجمالي: ${Formatters.formatNumber(_totalEggs)} بيضة',
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                      color: AppColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _formatEquivalent(_totalEggs),
                    style: const TextStyle(
                      fontSize: 10,
                      color: AppColors.textTertiary,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),

            // مخزون صحون الكرتون (قراءة فقط) — الإنتاج يستهلك الفارغ
            TrayStockBanner(pendingEggs: _totalEggs, consumeFilled: false),
            const SizedBox(height: 16),

            // ═══ PHASE 3: تحذير منطقي مضمّن — يُقنع ولا يمنع ═══
            // نفس بنية رسالة مخزون الصحون في `tray_stock_banner.dart`، لأن
            // العامل رآها مراراً فعرف معناها: تنبيه لا حظر.
            if (sanityWarning != null) ...[
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: Color(AppConstants.colorWarning).withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(
                      Icons.warning_amber_rounded,
                      size: 16,
                      color: AppColors.warning,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        '$sanityWarning\n'
                        'سيُسمح بالحفظ ويُسجَّل الرقم كما هو.',
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppColors.warning,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
            ],

            _buildNumberField(
              label: 'بيض مكسور',
              value: _brokenEggs,
              fieldKey: 'broken',
              optional: true,
            ),
            const SizedBox(height: 12),
            _buildNumberField(
              label: 'بيض أرضي',
              value: _dirtyEggs,
              fieldKey: 'dirty',
              optional: true,
            ),
            const SizedBox(height: 24),

            // لوحة الأرقام
            CustomNumpad(onKeyTap: _onNumpadKey),
            const SizedBox(height: 24),

            // أزرار الإجراءات
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: _copyFromYesterday,
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, AppConstants.buttonMinHeight),
                    ),
                    child: const Text('نسخ من أمس'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: OutlinedButton(
                    onPressed: _clearFields,
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, AppConstants.buttonMinHeight),
                    ),
                    child: const Text('مسح'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),

            // زر الحفظ
            PrimaryActionButton(label: 'حفظ', onPressed: _save),

            // سجلات اليوم
            if (_todayRecords.isNotEmpty) ...[
              const SizedBox(height: 24),
              const Text(
                'سجلات اليوم',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              ..._todayRecords.map(
                (record) => Dismissible(
                  key: ValueKey(record.id),
                  direction: DismissDirection.endToStart,
                  background: Container(
                    alignment: Alignment.centerRight,
                    padding: const EdgeInsets.only(left: 20),
                    color: Colors.red,
                    child: const Icon(Icons.delete, color: Colors.white),
                  ),
                  confirmDismiss: (direction) async {
                    return await showDialog<bool>(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        title: const Text('حذف السجل'),
                        content: const Text('هل تريد حذف سجل إنتاج البيض؟'),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(ctx, false),
                            child: const Text('إلغاء'),
                          ),
                          FilledButton(
                            onPressed: () => Navigator.pop(ctx, true),
                            style: FilledButton.styleFrom(
                              backgroundColor: AppColors.danger,
                            ),
                            child: const Text('حذف'),
                          ),
                        ],
                      ),
                    );
                  },
                  onDismissed: (direction) async {
                    if (record.id != null) {
                      await ref
                          .read(eggProductionProvider.notifier)
                          .deleteRecord(record.id!);
                      _loadTodayRecords();
                    }
                  },
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    margin: const EdgeInsets.only(bottom: 8),
                    decoration: BoxDecoration(
                      color: AppStatusColors.info(
                        context,
                      ).withValues(alpha: 0.06),
                      borderRadius: BorderRadius.circular(AppRadius.lg),
                      border: Border.all(
                        color: AppStatusColors.info(
                          context,
                        ).withValues(alpha: 0.2),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.egg_alt,
                          color: AppStatusColors.info(context),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${Formatters.formatNumber(record.totalEggs)} بيضة',
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              Text(
                                'كراتين: ${record.cartons} | صحون: ${record.trays} | منفردة: ${record.looseEggs}',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: Colors.grey.shade600,
                                ),
                              ),
                              const SizedBox(height: 6),
                              // حالة المراجعة من الخادم (قراءة فقط)
                              RecordReviewBadge(
                                status: record.reviewStatus,
                                note: record.reviewNote,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildNumberField({
    required String label,
    required int value,
    required String fieldKey,
    bool optional = false,
  }) {
    return NumberTile(
      label: label + (optional ? ' (اختياري)' : ''),
      value: '$value',
      active: _activeField == fieldKey,
      onTap: () => setState(() => _activeField = fieldKey),
    );
  }
}
