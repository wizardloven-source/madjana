import 'package:flutter/material.dart';
import '../../../core/design_tokens.dart';

/// ═══════════════════════════════════════════════
/// مكونات واجهة موحدة حديثة لكل شاشات التطبيق
/// ═══════════════════════════════════════════════

/// تنبيهات موحدة بأيقونات وألوان دلالية
class AppSnack {
  AppSnack._();

  static void success(BuildContext context, String message) =>
      _show(context, message, Icons.check_circle_rounded,
          Theme.of(context).colorScheme.primary);

  static void error(BuildContext context, String message) =>
      _show(context, message, Icons.error_rounded,
          Theme.of(context).colorScheme.error);

  static void info(BuildContext context, String message) => _show(
      context, message, Icons.info_rounded, AppColors.info);

  static void warning(BuildContext context, String message) =>
      _show(context, message, Icons.warning_amber_rounded, AppColors.warning);

  static void _show(
      BuildContext context, String message, IconData icon, Color color) {
    final theme = Theme.of(context);
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Row(
          children: [
            Icon(icon, color: Colors.white, size: 20),
            const SizedBox(width: 10),
            Expanded(child: Text(message)),
          ],
        ),
        backgroundColor: color.withValues(alpha: theme.brightness == Brightness.dark ? 1 : 0.92),
        duration: const Duration(seconds: 3),
      ),
    );
  }
}

/// بطاقة حقل رقمي للحقل النشط في لوحة الأرقام
///
/// `onTap` اختياري عن قصد. أغلب الاستخدامات تُبدّل الحقل النشط فتمرّره، لكن
/// بعض الشاشات فيها حقل رقمي واحد فقط لا تُبدَّل إليه حقول أخرى، فلا يوجد
/// إجراء صحيح لتمريره. في هذه الحالة نتركه `null` كي يُصبح `InkWell` غير
/// تفاعلي: لا تموّج ولا ردّ فعل على اللمس. تمرير `() {}` بدلاً من ذلك يجعل
/// البطاقة تبدو قابلة للضغط ثم لا تفعل شيئاً — وهو أسوأ من عدم التفاعل.
class NumberTile extends StatelessWidget {
  final String label;
  final String value;
  final bool active;
  final VoidCallback? onTap;
  final String? hint;

  const NumberTile({
    super.key,
    required this.label,
    required this.value,
    required this.active,
    this.onTap,
    this.hint,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return AnimatedContainer(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOut,
      decoration: BoxDecoration(
        color: active
            ? theme.colorScheme.primary.withValues(alpha: 0.07)
            : theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: active
              ? theme.colorScheme.primary
              : theme.colorScheme.outlineVariant.withValues(alpha: 0.6),
          width: active ? 2 : 1,
        ),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(16),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        label,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: active
                              ? theme.colorScheme.primary
                              : theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      if (hint != null)
                        Text(
                          hint!,
                          style: TextStyle(
                            fontSize: 11,
                            color:
                                theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.8),
                          ),
                        ),
                    ],
                  ),
                ),
                AnimatedDefaultTextStyle(
                  duration: const Duration(milliseconds: 150),
                  style: TextStyle(
                    fontSize: active ? 30 : 26,
                    fontWeight: FontWeight.bold,
                    color: active
                        ? theme.colorScheme.primary
                        : theme.colorScheme.onSurfaceVariant,
                  ),
                  child: Text(value),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// زر الحفظ الرئيسي الموحد
/// يدير حالة التحميل داخلياً: يعطَّل أثناء التنفيذ ويمنع النقر المزدوج.
class PrimaryActionButton extends StatefulWidget {
  final String label;
  final IconData icon;
  final Future<void> Function()? onPressed;
  final Color? color;

  const PrimaryActionButton({
    super.key,
    required this.label,
    this.icon = Icons.save_outlined,
    this.onPressed,
    this.color,
  });

  @override
  State<PrimaryActionButton> createState() => _PrimaryActionButtonState();
}

class _PrimaryActionButtonState extends State<PrimaryActionButton> {
  bool _busy = false;

  Future<void> _handlePressed() async {
    final callback = widget.onPressed;
    if (callback == null || _busy) return;
    setState(() => _busy = true);
    try {
      await callback();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return SizedBox(
      width: double.infinity,
      height: 56,
      child: FilledButton.icon(
        onPressed: widget.onPressed == null || _busy
            ? null
            : _handlePressed,
        style: FilledButton.styleFrom(
          backgroundColor: widget.color ?? theme.colorScheme.primary,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
        ),
        icon: _busy
            ? const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2.5),
              )
            : Icon(widget.icon, size: 22),
        label: Text(
          widget.label,
          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
        ),
      ),
    );
  }
}

/// ═══ PHASE 3 ═══
/// شارة «بانتظار المزامنة» موحّدة لشريط التطبيق.
///
/// كانت مؤشّر الانتظار موجوداً في الشاشة الرئيسية وحدها، فالعامل الذي يدخل
/// مباشرة إلى شاشة إدخال (اختصار أو إشعار) لا يرى أن سجلاته لم تصل الخادم
/// بعد. هذا الودجت يعرض العدد المعلّق في أي شاشة، ويختفي تماماً عند الصفر
/// كي لا يزدحم الشريط.
///
/// لا يقرأ Riverpod بنفسه: يستقبل القيم من الشاشة كي يبقى قابلاً للاستخدام
/// في أي سياق (اختبار/سطح مكتب/شاشة بلا مزوّد).
class PendingSyncBadge extends StatelessWidget {
  final int pendingCount;
  final bool isSyncing;
  final VoidCallback? onTap;
  final String tooltip;

  const PendingSyncBadge({
    super.key,
    required this.pendingCount,
    this.isSyncing = false,
    this.onTap,
    this.tooltip = 'سجلات بانتظار المزامنة',
  });

  @override
  Widget build(BuildContext context) {
    if (pendingCount <= 0 && !isSyncing) return const SizedBox.shrink();

    final theme = Theme.of(context);
    final color =
        isSyncing ? AppColors.info : AppColors.warning;
    final label = isSyncing
        ? 'جارٍ الإرسال'
        : (pendingCount == 1
            ? 'سجل بانتظار المزامنة'
            : '$pendingCount سجلات بانتظار المزامنة');

    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: AppRadius.radiusFull,
          child: Container(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.sm,
              vertical: AppSpacing.xxs + 2,
            ),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.12),
              borderRadius: AppRadius.radiusFull,
              border: Border.all(color: color.withValues(alpha: 0.45)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (isSyncing)
                  SizedBox(
                    width: 12,
                    height: 12,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      valueColor: AlwaysStoppedAnimation<Color>(color),
                    ),
                  )
                else
                  Icon(Icons.cloud_upload_outlined, size: 14, color: color),
                const SizedBox(width: 6),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: AppTypography.caption,
                    fontWeight: FontWeight.w600,
                    color: theme.brightness == Brightness.dark
                        ? AppColors.textPrimary
                        : color,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
