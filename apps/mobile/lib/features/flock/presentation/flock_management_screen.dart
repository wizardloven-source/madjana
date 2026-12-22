import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:core/core.dart';
import 'package:uuid/uuid.dart';
import '../../../core/design_tokens.dart';
import '../../../core/providers.dart';
import '../../../shared/widgets/date_picker_field.dart';
import '../../../shared/widgets/discard_changes_dialog.dart';
import '../../auth/providers/auth_provider.dart';
import '../../reference_data/providers/reference_data_provider.dart';
import '../../analytics/providers/analytics_providers.dart';

/// شاشة إدارة القطعان من الموبايل
class FlockManagementScreen extends ConsumerStatefulWidget {
  const FlockManagementScreen({super.key});
  @override
  ConsumerState<FlockManagementScreen> createState() => _FlockManagementScreenState();
}

class _FlockManagementScreenState extends ConsumerState<FlockManagementScreen> {
  static const _uuid = Uuid();
  String? _selectedFarmId;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final user = ref.read(authProvider).currentUser;
      if (user?.farmId != null) setState(() => _selectedFarmId = user!.farmId);
    });
  }

  @override
  Widget build(BuildContext context) {
    final farmId = _selectedFarmId ?? '';
    final flocksAsync = ref.watch(flocksProvider(farmId));
    final counts = ref.watch(effectiveFlockCountsProvider(farmId));

    return Scaffold(
      appBar: AppBar(
        title: const Text('القطعان'),
        actions: [
          IconButton(
            icon: const Icon(Icons.add),
            onPressed: () => _showAddDialog(context, ref),
          ),
        ],
      ),
      body: flocksAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('خطأ: $e')),
        data: (flocks) {
          if (flocks.isEmpty) {
            return const Center(child: Text('لا توجد قطعان'));
          }
          return ListView.builder(
            padding: const EdgeInsets.all(16),
            itemCount: flocks.length,
            itemBuilder: (context, index) {
              final flock = flocks[index];
              final isActive = flock.status == FlockStatus.active;
              return Card(
                margin: const EdgeInsets.only(bottom: 12),
                child: ListTile(
                  leading: CircleAvatar(
                    backgroundColor: isActive
                        ? AppColors.success.withValues(alpha: 0.15)
                        : Colors.grey.withValues(alpha: 0.15),
                    child: Icon(Icons.pets, color: isActive ? AppColors.success : Colors.grey),
                  ),
                  title: Text(flock.breed, style: const TextStyle(fontWeight: FontWeight.bold)),
                  subtitle: Text(
                    '${counts.value?[flock.id] ?? flock.currentCount} طائر من أصل ${flock.initialCount}\n'
                    'العمر: ${flock.ageLabel} | '
                    '${flock.sectionsCount > 1 ? "${flock.sectionsCount} عنابر" : "عنبر واحد"}\n'
                    'تاريخ البداية: ${Formatters.formatDate(flock.startDate)}',
                  ),
                  isThreeLine: true,
                  trailing: PopupMenuButton(
                    itemBuilder: (context) => [
                      const PopupMenuItem(value: 'edit', child: Text('تعديل')),
                      if (isActive) const PopupMenuItem(value: 'end', child: Text('إنهاء الدورة')),
                    ],
                    onSelected: (value) {
                      if (value == 'edit') _showEditDialog(context, ref, flock);
                      if (value == 'end') _confirmEndFlock(context, ref, flock);
                    },
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }

  void _showAddDialog(BuildContext context, WidgetRef ref) {
    final breedCtrl = TextEditingController();
    final countCtrl = TextEditingController();
    final sectionsCtrl = TextEditingController(text: '1');
    DateTime startDate = DateTime.now();

    showDialog(
      context: context,
      builder: (ctx) {
        var saving = false;
        return StatefulBuilder(
          builder: (ctx, setDialogState) => UnsavedChangesGuard(
            // يمنع الرجوع من إغلاق حوار قطيع جديد قبل حفظه.
            isDirty: () =>
                !saving &&
                (breedCtrl.text.trim().isNotEmpty ||
                    countCtrl.text.trim().isNotEmpty ||
                    sectionsCtrl.text.trim().isNotEmpty),
            onDiscard: () {
              if (!saving) Navigator.pop(ctx);
            },
            child: AlertDialog(
            title: const Text('إضافة قطيع جديد'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(controller: breedCtrl, decoration: const InputDecoration(labelText: 'السلالة')),
                  const SizedBox(height: 12),
                  TextField(controller: countCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'عدد الطيور')),
                  const SizedBox(height: 12),
                  TextField(controller: sectionsCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'عدد العنابر')),
                  const SizedBox(height: 12),
                  DatePickerField(
                    value: startDate,
                    label: 'تاريخ البداية',
                    onChanged: (d) => startDate = d,
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: saving ? null : () => Navigator.pop(ctx),
                child: const Text('إلغاء'),
              ),
              FilledButton(
                onPressed: saving
                    ? null
                    : () async {
                        setDialogState(() => saving = true);
                        try {
                          final farmId = _selectedFarmId ?? '';
                          final breed = breedCtrl.text;
                          final count = int.tryParse(countCtrl.text) ?? 0;
                          final sections = int.tryParse(sectionsCtrl.text) ?? 1;
                          if (breed.isEmpty || count <= 0) {
                            setDialogState(() => saving = false);
                            return;
                          }
                          final repo = ref.read(flockRepositoryProvider);
                          await repo.createFlock(FlockModel(
                            id: _uuid.v4(),
                            farmId: farmId,
                            breed: breed,
                            startDate: startDate,
                            initialCount: count,
                            currentCount: count,
                            sectionsCount: sections,
                          ));
                          if (ctx.mounted) Navigator.pop(ctx);
                          ref.invalidate(flocksProvider(farmId));
                        } catch (e) {
                          debugPrint('createFlock failed: $e');
                          if (ctx.mounted) {
                            setDialogState(() => saving = false);
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('تعذّر حفظ القطيع')),
                            );
                          }
                        }
                      },
                child: saving
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text('حفظ'),
              ),
            ],
          ),
          ),
        );
      },
    );
  }

  void _showEditDialog(BuildContext context, WidgetRef ref, FlockModel flock) {
    final countCtrl = TextEditingController(text: '${flock.currentCount}');

    showDialog(
      context: context,
      builder: (ctx) {
        var saving = false;
        return StatefulBuilder(
          builder: (ctx, setDialogState) => UnsavedChangesGuard(
            // يمنع الرجوع من إغلاق الحوار وفقدان العدد المعدّل.
            // أثناء الحفظ لا يُغلق الحوار إطلاقاً (onDiscard يتجاهل النداء).
            isDirty: () =>
                !saving && countCtrl.text.trim() != '${flock.currentCount}',
            onDiscard: () {
              if (!saving) Navigator.pop(ctx);
            },
            child: AlertDialog(
            title: const Text('تعديل القطيع'),
            // تمرير رأسي: لوحة المفاتيح تقلّص المساحة المتاحة للحوار.
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('سلالة: ${flock.breed}', style: const TextStyle(fontWeight: FontWeight.bold)),
                  const SizedBox(height: 12),
                  TextField(controller: countCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'العدد الحالي')),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: saving ? null : () => Navigator.pop(ctx),
                child: const Text('إلغاء'),
              ),
              FilledButton(
                onPressed: saving
                    ? null
                    : () async {
                        setDialogState(() => saving = true);
                        final count = int.tryParse(countCtrl.text) ?? flock.currentCount;
                        try {
                          final repo = ref.read(flockRepositoryProvider);
                          await repo.updateFlock(FlockModel(
                            id: flock.id,
                            farmId: flock.farmId,
                            breed: flock.breed,
                            startDate: flock.startDate,
                            initialCount: flock.initialCount,
                            currentCount: count,
                            status: flock.status,
                            sectionsCount: flock.sectionsCount,
                          ));
                          if (ctx.mounted) Navigator.pop(ctx);
                          ref.invalidate(flocksProvider(_selectedFarmId ?? ''));
                        } catch (e) {
                          debugPrint('updateFlock failed: $e');
                          if (ctx.mounted) {
                            setDialogState(() => saving = false);
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('تعذّر حفظ التعديل')),
                            );
                          }
                        }
                      },
                child: saving
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text('حفظ'),
              ),
            ],
          ),
          ),
        );
      },
    );
  }

  void _confirmEndFlock(BuildContext context, WidgetRef ref, FlockModel flock) {
    showDialog(
      context: context,
      builder: (ctx) {
        var saving = false;
        return StatefulBuilder(
          builder: (ctx, setDialogState) => AlertDialog(
            title: const Text('إنهاء دورة القطيع'),
            content: Text('هل تريد إنهاء دورة "${flock.breed}"؟'),
            actions: [
              TextButton(
                onPressed: saving ? null : () => Navigator.pop(ctx),
                child: const Text('إلغاء'),
              ),
              FilledButton(
                onPressed: saving
                    ? null
                    : () async {
                        setDialogState(() => saving = true);
                        try {
                          await ref.read(flockRepositoryProvider).endFlock(flock.id);
                          if (ctx.mounted) Navigator.pop(ctx);
                          ref.invalidate(flocksProvider(_selectedFarmId ?? ''));
                        } catch (e) {
                          debugPrint('endFlock failed: $e');
                          if (ctx.mounted) {
                            setDialogState(() => saving = false);
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('تعذّر إنهاء الدورة')),
                            );
                          }
                        }
                      },
                style: FilledButton.styleFrom(backgroundColor: AppColors.warning),
                child: saving
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text('إنهاء'),
              ),
            ],
          ),
        );
      },
    );
  }
}
