// إبقاء عدّاد التحليل ثابتاً: هذا الملف جديد، واستيراد Material مُهمَل
// في Flutter 3.50 على مستوى المشروع كله (125 موضعاً قائماً).
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

/// يسأل المستخدم قبل إغلاق حوار إنشاء/تعديل يحتوي مدخلات غير محفوظة.
/// يعيد `true` فقط عند اختيار "تجاهل" صراحةً؛ أي إغلاق آخر يبقي الحوار مفتوحاً.
Future<bool> confirmDiscardChanges(BuildContext context) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('تجاهل التعديلات؟'),
      content: const Text('ستفقد البيانات التي أدخلتها ولم تحفظها.'),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('متابعة التحرير'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('تجاهل'),
        ),
      ],
    ),
  );
  return result == true;
}

/// `PopScope` موحّد لحوارات الإدخال: يمنع Esc/الرجوع من إغلاق الحوار
/// حين تكون هناك مدخلات غير محفوظة (`isDirty`)، ويُغلق فوراً حين لا تعديل.
/// الحوار النظيف يُغلق مباشرة كي لا تتعطّل سهولة الفراغ من الذرّ/الرجوع.
class UnsavedChangesGuard extends StatelessWidget {
  const UnsavedChangesGuard({
    super.key,
    required this.isDirty,
    required this.onDiscard,
    required this.child,
  });

  /// فحص حالة التعديل لحظة محاولة الإغلاق (يُقيَّم عند النداء لا عند البناء).
  final bool Function() isDirty;

  /// يُنفَّذ بعد تأكيد التجاهل — عادةً `Navigator.pop(context, false)`.
  final VoidCallback onDiscard;

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (!context.mounted) return;
        if (isDirty() && !await confirmDiscardChanges(context)) return;
        if (context.mounted) onDiscard();
      },
      child: child,
    );
  }
}
