import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:core/core.dart';
import '../../../core/design_tokens.dart';
import '../../../core/providers.dart';
import '../../../shared/widgets/custom_numpad.dart';
import '../../../shared/widgets/date_picker_field.dart';
import '../../../shared/widgets/farm_selector.dart';
import '../../../shared/widgets/modern_ui.dart';
import '../../../shared/widgets/record_review_badge.dart';
import '../../auth/providers/auth_provider.dart';
import '../../reference_data/providers/reference_data_provider.dart';
import '../../sync/providers/sync_provider.dart';
import '../providers/feed_consumption_provider.dart';

/// شاشة استهلاك العلف
///
/// المميزات:
/// - Toggle بين أكياس / كيلو
/// - حساب quantity_kg = bags × 24 تلقائياً
class FeedConsumptionScreen extends ConsumerStatefulWidget {
  const FeedConsumptionScreen({super.key});

  @override
  ConsumerState<FeedConsumptionScreen> createState() =>
      _FeedConsumptionScreenState();
}

class _FeedConsumptionScreenState extends ConsumerState<FeedConsumptionScreen> {
  DateTime _selectedDate = DateTime.now();
  String? _selectedFarmId;
  String? _selectedFlockId;
  FeedEntryMode _entryMode = FeedEntryMode.bags;
  int _bagsCount = 0;
  double _quantityKg = 0;
  double _kgPerBag = AppConstants.kgPerBag;

  // الكمية المتوفرة بالمخزون (مستلم - مستهلك)
  double _stockKg = 0;
  bool _stockLoading = true;

  // سجلات اليوم
  List<FeedConsumptionModel> _todayRecords = [];

  @override
  void initState() {
    super.initState();
    // تعيين المدجنة تلقائياً من المستخدم
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final user = ref.read(authProvider).currentUser;
      if (user?.farmId != null) {
        setState(() => _selectedFarmId = user!.farmId);
      }
      _loadStock();
      _loadTodayRecords();
    });
  }

  Future<void> _loadStock() async {
    final user = ref.read(authProvider).currentUser;
    final farmId = user?.farmId ?? '';
    if (farmId.isEmpty) return;
    setState(() => _stockLoading = true);
    try {
      final stock = await ref
          .read(feedRepositoryProvider)
          .getCurrentFeedStock(farmId);
      if (mounted) setState(() => _stockKg = stock);
    } catch (e) {
      debugPrint('madjana: feed loadStock: $e');
      if (mounted) setState(() => _stockKg = 0);
    } finally {
      if (mounted) setState(() => _stockLoading = false);
    }
  }

  Future<void> _loadTodayRecords() async {
    final user = ref.read(authProvider).currentUser;
    final farmId = user?.farmId ?? '';
    final now = DateTime.now();
    final todayStart = DateTime(now.year, now.month, now.day);
    final records = await ref
        .read(feedConsumptionProvider.notifier)
        .getAll(farmId: farmId, fromDate: todayStart, toDate: now);
    if (mounted) setState(() => _todayRecords = records);
  }

  /// القيمة الحالية في الحقل النشط
  num get _currentValue =>
      _entryMode == FeedEntryMode.bags ? _bagsCount : _quantityKg;

  set _currentValue(num v) {
    if (_entryMode == FeedEntryMode.bags) {
      _bagsCount = v.toInt();
      _quantityKg = _bagsCount * _kgPerBag;
    } else {
      _quantityKg = v.toDouble();
      _bagsCount = (_quantityKg / _kgPerBag).round();
    }
  }

  void _onNumpadKey(String key) {
    setState(() {
      // ═══ H-9 FIX: إدخال الكسور العشرية سليماً عبر سلسلة نصية ═══
      var str = _currentValue.toString();

      if (key == 'clear') {
        str = '0';
      } else if (key == 'backspace') {
        if (str.length <= 1) {
          str = '0';
        } else {
          str = str.substring(0, str.length - 1);
          if (str.endsWith('.') || str == '-0')
            str = str.substring(0, str.length - 1);
          if (str.isEmpty || str == '-') str = '0';
        }
      } else if (key == '.') {
        if (_entryMode == FeedEntryMode.kg && !str.contains('.')) {
          str = '$str.';
        }
      } else if (_entryMode == FeedEntryMode.bags) {
        final digits = str.replaceAll('.', '');
        str = digits == '0' ? key : '$digits$key';
      } else {
        // وضع الكيلو: نبسط الأشكال "0" و"0.0" إلى "0" لبدء الرقم من أول ضغطة
        final buff = str.endsWith('.0')
            ? str.substring(0, str.length - 2)
            : str;
        if (buff == '0' || buff == '-0') {
          str = key;
        } else {
          str = '$str$key';
        }
      }

      _currentValue = double.tryParse(str) ?? 0;
    });
  }

  Future<void> _save() async {
    if (_selectedFarmId == null) {
      _showError('اختر المدجنة');
      return;
    }
    if (_currentValue <= 0) {
      _showError('الكمية يجب أن تكون أكبر من صفر');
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

    final record = FeedConsumptionModel(
      farmId: farmId,
      flockId: _selectedFlockId,
      date: _selectedDate,
      entryMode: _entryMode,
      bagsCount: _bagsCount,
      quantityKg: _quantityKg,
      workerId: user.uid,
    );

    final result = await ref
        .read(feedConsumptionProvider.notifier)
        .save(record);

    if (result.success) {
      _showSuccess('تم الحفظ بنجاح');
      setState(() {
        _bagsCount = 0;
        _quantityKg = 0;
      });
      _loadTodayRecords();
      // رفع فوري بعد الحفظ — بدونه يبقى السجل «في الانتظار» حتى 30 ثانية.
      unawaited(ref.read(syncProvider.notifier).syncAfterWrite());
    } else {
      _showError(result.error ?? 'فشل الحفظ');
    }
  }

  void _showError(String message) => AppSnack.error(context, message);

  void _showSuccess(String message) => AppSnack.success(context, message);

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(authProvider).currentUser;
    final farmId = user?.farmId ?? '';
    final flocksAsync = ref.watch(flocksProvider(farmId));
    final flocks = flocksAsync.value ?? const <FlockModel>[];
    final farmSettingsAsync = ref.watch(farmSettingsProvider(farmId));
    // .farm لأن الـ provider صار يُرجع FarmFetchResult (قيمة + مصدرها).
    final farmSettings = farmSettingsAsync.value?.farm;
    final kgPerBag = farmSettings?.feedBagWeightKg ?? AppConstants.kgPerBag;
    if (_kgPerBag != kgPerBag) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _kgPerBag = kgPerBag);
      });
    }

    return Scaffold(
      appBar: AppBar(title: const Text('استهلاك العلف')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // مبدّل المدجنة (عند الربط المتعدد)
            Align(
              alignment: Alignment.centerRight,
              child: FarmSelector(
                onChanged: () {
                  final fid = ref.read(authProvider).currentUser?.farmId;
                  if (fid != null) setState(() => _selectedFarmId = fid);
                  _loadStock();
                  _loadTodayRecords();
                },
              ),
            ),
            const SizedBox(height: 12),

            // الكمية المتوفرة بالمخزون
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [
                    const Color(
                      AppConstants.colorWarning,
                    ).withValues(alpha: 0.15),
                    const Color(
                      AppConstants.colorWarning,
                    ).withValues(alpha: 0.05),
                  ],
                ),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: const Color(
                    AppConstants.colorWarning,
                  ).withValues(alpha: 0.3),
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.inventory_2_rounded,
                    color: const Color(AppConstants.colorWarning),
                  ),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text(
                      'الكمية المتوفرة بالمخزون',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  if (_stockLoading)
                    const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  else
                    Text(
                      _stockKg >= 1000
                          ? '${(_stockKg / 1000).toStringAsFixed(1)} طن'
                          : '${_stockKg.toStringAsFixed(0)} كغ',
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                        color: Color(AppConstants.colorWarning),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 12),

            // اختيار القطيع
            if (flocks.isNotEmpty) ...[
              DropdownButtonFormField<String>(
                initialValue: _selectedFlockId,
                decoration: const InputDecoration(labelText: 'القطيع'),
                items: flocks.map((flock) {
                  return DropdownMenuItem(
                    value: flock.id,
                    child: Text(flock.displayName),
                  );
                }).toList(),
                onChanged: (v) => setState(() => _selectedFlockId = v),
              ),
              const SizedBox(height: 12),
            ],

            // التاريخ
            DatePickerField(
              value: _selectedDate,
              label: 'التاريخ',
              onChanged: (date) => setState(() => _selectedDate = date),
            ),
            const SizedBox(height: 16),

            // Toggle أكياس / كيلو
            Container(
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: Colors.grey.withValues(alpha: 0.2),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: _buildToggleButton(
                      label: 'أكياس',
                      isActive: _entryMode == FeedEntryMode.bags,
                      onTap: () => setState(() {
                        _entryMode = FeedEntryMode.bags;
                        _quantityKg = _bagsCount * _kgPerBag;
                      }),
                    ),
                  ),
                  Expanded(
                    child: _buildToggleButton(
                      label: 'كيلو',
                      isActive: _entryMode == FeedEntryMode.kg,
                      onTap: () => setState(() {
                        _entryMode = FeedEntryMode.kg;
                        _bagsCount = (_quantityKg / _kgPerBag).round();
                      }),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 24),

            // الحقل النشط
            NumberTile(
              label: _entryMode == FeedEntryMode.bags
                  ? 'عدد الأكياس'
                  : 'الكمية (كغ)',
              value: _entryMode == FeedEntryMode.bags
                  ? '$_bagsCount'
                  : _quantityKg.toStringAsFixed(2),
              active: true,
              onTap: () {},
            ),
            const SizedBox(height: 16),

            // التحويل التلقائي
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.grey.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Column(
                children: [
                  _buildConversionRow('عدد الأكياس', '$_bagsCount كيس'),
                  const Divider(height: 24),
                  _buildConversionRow(
                    'الكمية بالكيلو',
                    '${_quantityKg.toStringAsFixed(2)} كغ',
                    isPrimary: true,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '(الكيس = ${_kgPerBag.toInt()} كغ)',
                    style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 24),

            // لوحة الأرقام
            CustomNumpad(
              onKeyTap: _onNumpadKey,
              showDecimal: _entryMode == FeedEntryMode.kg,
            ),
            const SizedBox(height: 24),

            // زر الحفظ
            SizedBox(
              height: AppConstants.buttonMinHeight,
              child: ElevatedButton(
                onPressed: _save,
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(AppConstants.colorWarning),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                child: const Text(
                  'حفظ',
                  style: TextStyle(fontSize: 18, color: Colors.white),
                ),
              ),
            ),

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
                    color: AppColors.danger,
                    child: const Icon(Icons.delete, color: Colors.white),
                  ),
                  confirmDismiss: (direction) async {
                    return await showDialog<bool>(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        title: const Text('حذف السجل'),
                        content: const Text('هل تريد حذف سجل استهلاك العلف؟'),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(ctx, false),
                            child: const Text('إلغاء'),
                          ),
                          FilledButton(
                            onPressed: () => Navigator.pop(ctx, true),
                            child: const Text('حذف'),
                            style: FilledButton.styleFrom(
                              backgroundColor: AppColors.danger,
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                  onDismissed: (direction) async {
                    if (record.id != null) {
                      await ref
                          .read(feedConsumptionProvider.notifier)
                          .deleteRecord(record.id!);
                      _loadTodayRecords();
                    }
                  },
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    margin: const EdgeInsets.only(bottom: 8),
                    decoration: BoxDecoration(
                      color: AppColors.warning.withValues(alpha: 0.05),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: AppColors.warning.withValues(alpha: 0.2),
                      ),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.grain, color: AppColors.warning),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                Formatters.formatWeight(record.quantityKg),
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              Text(
                                'أكياس: ${record.bagsCount}',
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

  Widget _buildToggleButton({
    required String label,
    required bool isActive,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 12),
        decoration: BoxDecoration(
          color: isActive
              ? const Color(AppConstants.colorWarning)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Center(
          child: Text(
            label,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.bold,
              color: isActive ? Colors.white : Colors.black87,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildConversionRow(
    String label,
    String value, {
    bool isPrimary = false,
  }) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 16,
            fontWeight: isPrimary ? FontWeight.bold : FontWeight.normal,
          ),
        ),
        Text(
          value,
          style: TextStyle(
            fontSize: isPrimary ? 20 : 16,
            fontWeight: FontWeight.bold,
            color: isPrimary ? const Color(AppConstants.colorWarning) : null,
          ),
        ),
      ],
    );
  }
}
