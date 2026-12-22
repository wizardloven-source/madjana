import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:core/core.dart';
import '../../../core/providers.dart';
import '../../../shared/widgets/discard_changes_dialog.dart';
import '../../auth/providers/auth_provider.dart';

/// شاشة إدارة المستخدمين (العاملين) - للمدير
///
/// نطاقها مدجنة واحدة: إن مُرّرت [farmId] تُستخدم مباشرةً (حالة مدير النظام
/// الذي يدير عدة مداجن)، وإلا تُؤخذ مدجنة المستخدم الحالي النشطة.
class UsersScreen extends ConsumerStatefulWidget {
  const UsersScreen({super.key, this.farmId, this.farmName});

  final String? farmId;
  final String? farmName;

  @override
  ConsumerState<UsersScreen> createState() => _UsersScreenState();
}

class _UsersScreenState extends ConsumerState<UsersScreen> {
  List<UserModel> _users = [];
  bool _loading = true;
  String _farmName = '';

  String get _farmId {
    final explicit = widget.farmId;
    if (explicit != null && explicit.isNotEmpty) return explicit;
    return ref.read(authProvider).currentUser?.farmId ?? '';
  }
  String get _currentUid => ref.read(authProvider).currentUser?.uid ?? '';
  UserRole get _currentRole =>
      ref.read(authProvider).currentUser?.role ?? UserRole.worker;
  bool get _isSystemAdmin => _currentRole == UserRole.system_admin;

  /// هل يحق للمستخدم الحالي إدارة (تعديل/إعادة أو PIN/حذف) هذا الحساب؟
  /// مدير النظام فقط من يملك التحكم بحسابات مديري النظام.
  bool _canManage(UserModel u) =>
      _isSystemAdmin || u.role != UserRole.system_admin;

  /// هل يحق للمستخدم الحالي تعيين الدور [role] لحساب [u]؟
  /// لا يُسمح لأي مستخدم برفع دوره الحالي (منع ترقية النفس).
  bool _canSetRole(UserModel u, UserRole role) {
    if (u.uid == _currentUid) return false;
    if (role == UserRole.system_admin) return _isSystemAdmin;
    return true;
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final users =
          await ref.read(userAdminRepositoryProvider).getUsers(_farmId);
      String farmName = widget.farmName ?? '';
      try {
        final farm = await ref.read(farmRepositoryProvider).getFarm(_farmId);
        farmName = farm.name;
      } catch (e) { debugPrint('madjana: farm name load skipped: $e'); }
      if (!mounted) return;
      setState(() {
        _users = users;
        _farmName = farmName;
      });
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('$e')));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _error(Object e) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
    );
  }

  Future<bool> _confirm(String title, String message) async {
    return await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(title),
            content: Text(message),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('إلغاء')),
              FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('تأكيد')),
            ],
          ),
        ) ??
        false;
  }

  /// إنشاء أو تعديل مستخدم
  Future<void> _showUserDialog({UserModel? user}) async {
    if (user != null && !_canManage(user)) {
      _error(Exception('لا يمكنك تعديل حساب مدير النظام'));
      return;
    }
    final nameCtrl = TextEditingController(text: user?.name ?? '');
    final phoneCtrl = TextEditingController(text: user?.phone ?? '');
    final pinCtrl = TextEditingController();
    UserRole role = user?.role ?? UserRole.worker;
    // لا يُسمح لغير مدير النظام بتعيين أو تعديل دور «مدير النظام»
    if (!_isSystemAdmin && role == UserRole.system_admin) {
      role = UserRole.worker;
    }
    final isSelf = user?.uid == _currentUid;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialog) => UnsavedChangesGuard(
          // يمنع Esc/الرجوع من إغلاق الحوار وفقدان مستخدم غير محفوظ
          // (يشمل الرمز السري الذي لا يُستعاد بعد الإغلاق).
          isDirty: () =>
              nameCtrl.text.trim() != (user?.name ?? '') ||
              phoneCtrl.text.trim() != (user?.phone ?? '') ||
              pinCtrl.text.trim().isNotEmpty ||
              role != (user == null ? UserRole.worker : user.role),
          onDiscard: () => Navigator.pop(ctx, false),
          child: AlertDialog(
          title: Text(user == null ? 'مستخدم جديد' : 'تعديل المستخدم'),
          content: SizedBox(
            width: 380,
            // تمرير رأسي: يمنع RenderFlex overflow في النوافذ القصيرة.
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.primaryContainer.withValues(alpha: 0.4),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    'المدجنة: $_farmName',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                    textAlign: TextAlign.center,
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: nameCtrl,
                  decoration:
                      const InputDecoration(labelText: 'الاسم الكامل'),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: phoneCtrl,
                  keyboardType: TextInputType.phone,
                  decoration:
                      const InputDecoration(labelText: 'رقم الهاتف'),
                ),
                if (user == null) ...[
                  const SizedBox(height: 12),
                  TextField(
                    controller: pinCtrl,
                    obscureText: true,
                    keyboardType: TextInputType.number,
                    maxLength: 4,
                    decoration: const InputDecoration(
                      labelText: 'الرمز السري (4 أرقام)',
                      counterText: '',
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                DropdownButtonFormField<UserRole>(
                  value: role,
                  decoration: const InputDecoration(labelText: 'الدور'),
                  items: [
                    const DropdownMenuItem(
                        value: UserRole.worker, child: Text('عامل')),
                    const DropdownMenuItem(
                        value: UserRole.manager, child: Text('مدير')),
                    // مدير النظام فقط من يملك صلاحية إنشاء/تعيين مدير نظام
                    if (_isSystemAdmin && !isSelf)
                      const DropdownMenuItem(
                          value: UserRole.system_admin,
                          child: Text('مدير النظام')),
                  ],
                  onChanged: (v) {
                    if (v == null) return;
                    if (user == null) {
                      if (v == UserRole.system_admin && !_isSystemAdmin) return;
                      setDialog(() => role = v);
                      return;
                    }
                    if (_canSetRole(user, v)) setDialog(() => role = v);
                  },
                ),
                  ],
                ),
              ),
            ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('إلغاء')),
            FilledButton(
              onPressed: () {
                if (nameCtrl.text.trim().isEmpty ||
                    phoneCtrl.text.trim().isEmpty) {
                  return;
                }
                if (user == null && pinCtrl.text.length != 4) {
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
      final repo = ref.read(userAdminRepositoryProvider);
      if (user == null) {
        await repo.createUser(
          farmId: _farmId,
          name: nameCtrl.text.trim(),
          phone: phoneCtrl.text.trim(),
          pin: pinCtrl.text,
          role: role,
        );
      } else {
        await repo.updateUser(
          uid: user.uid,
          name: nameCtrl.text.trim(),
          phone: phoneCtrl.text.trim(),
          role: role,
        );
      }
      _load();
    } catch (e) {
      _error(e);
    }
  }

  /// إعادة تعيين الرمز السري
  Future<void> _resetPin(UserModel user) async {
    if (!_canManage(user)) {
      _error(Exception('لا يمكنك إعادة تعيين رمز مدير النظام'));
      return;
    }
    final pinCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => UnsavedChangesGuard(
        // يمنع Esc/الرجوع من إغلاق حوار إعادة تعيين الرمز قبل حفظه.
        isDirty: () => pinCtrl.text.trim().isNotEmpty,
        onDiscard: () => Navigator.pop(ctx, false),
        child: AlertDialog(
        title: Text('إعادة تعيين PIN - ${user.name}'),
        content: TextField(
          controller: pinCtrl,
          obscureText: true,
          keyboardType: TextInputType.number,
          maxLength: 4,
          decoration: const InputDecoration(
            labelText: 'الرمز الجديد (4 أرقام)',
            counterText: '',
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء')),
          FilledButton(
            onPressed: () {
              if (pinCtrl.text.length == 4) {
                Navigator.pop(ctx, true);
              }
            },
            child: const Text('تعيين'),
          ),
        ],
      ),
      ),
    );
    if (ok != true) return;
    try {
      await ref
          .read(userAdminRepositoryProvider)
          .resetPin(uid: user.uid, newPin: pinCtrl.text);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('تم تعيين الرمز الجديد بنجاح')));
    } catch (e) {
      _error(e);
    }
  }

  Future<void> _deleteUser(UserModel user) async {
    if (!_canManage(user)) {
      _error(Exception('لا يمكنك حذف حساب مدير النظام'));
      return;
    }
    if (user.uid == _currentUid) {
      _error(Exception('لا يمكنك حذف حسابك الحالي'));
      return;
    }
    final ok = await _confirm(
        'حذف مستخدم', 'هل تريد حذف "${user.name}" نهائياً؟');
    if (!ok) return;
    try {
      await ref.read(userAdminRepositoryProvider).deleteUser(user.uid);
      _load();
    } catch (e) {
      _error(e);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            alignment: WrapAlignment.spaceBetween,
            children: [
              Material(
                type: MaterialType.transparency,
                child: Chip(label: Text('عدد المستخدمين: ${_users.length}')),
              ),
              Row(mainAxisSize: MainAxisSize.min, children: [
                IconButton(
                  tooltip: 'تحديث',
                  icon: const Icon(Icons.refresh),
                  onPressed: _load,
                ),
                FilledButton.icon(
                  onPressed: () => _showUserDialog(),
                  icon: const Icon(Icons.person_add_alt),
                  label: const Text('مستخدم جديد'),
                ),
              ]),
            ],
          ),
          const SizedBox(height: 16),
          if (_loading)
            const Expanded(
                child: Center(child: CircularProgressIndicator()))
          else if (_users.isEmpty)
            const Expanded(child: Center(child: Text('لا يوجد مستخدمون')))
          else
            Expanded(
              child: SingleChildScrollView(
                child: DataTable(
                  columns: const [
                    DataColumn(label: Text('الاسم')),
                    DataColumn(label: Text('الهاتف')),
                    DataColumn(label: Text('الدور')),
                    DataColumn(label: Text('إجراءات')),
                  ],
                  rows: _users.map((u) {
                    final isSelf = u.uid == _currentUid;
                    final canManage = _canManage(u);
                    return DataRow(cells: [
                      DataCell(Text(u.name)),
                      DataCell(Text(u.phone)),
                      DataCell(Chip(label: Text(u.role.label))),
                      DataCell(Row(children: [
                        if (canManage)
                          IconButton(
                            tooltip: 'تعديل',
                            icon: const Icon(Icons.edit_outlined),
                            onPressed: () => _showUserDialog(user: u),
                          ),
                        if (canManage)
                          IconButton(
                            tooltip: 'إعادة تعيين PIN',
                            icon: const Icon(Icons.pin_outlined),
                            onPressed: () => _resetPin(u),
                          ),
                        if (!isSelf && canManage)
                          IconButton(
                            tooltip: 'حذف',
                            icon: const Icon(Icons.delete_outline,
                                color: Colors.red),
                            onPressed: () => _deleteUser(u),
                          ),
                        if (!canManage)
                          const Tooltip(
                            message: 'يملكها مدير النظام فقط',
                            child: Icon(Icons.lock_outline,
                                color: Colors.grey),
                          ),
                      ])),
                    ]);
                  }).toList(),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
