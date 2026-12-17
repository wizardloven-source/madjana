import 'package:flutter/material.dart';

/// شارة حالة المراجعة لسجل يومي (إنتاج / نفوق / استهلاك علف).
///
/// قراءة فقط بالكامل: الحالة تأتي من الخادم عبر السحب (`pull`) ولا يملك
/// العامل أي مسار لكتابتها — لا هنا ولا في أي شاشة إدخال. الشارة تُخبر العامل
/// بما حدث لسجله بعد إرساله (نمط decided_at/decided_by في dispatch_requests).
///
/// القيم الثلاث الممكنة:
///   pending  → بانتظار المراجعة (الافتراضي، ويشمل السجل المحلي غير المُرسل)
///   approved → مُعتمد
///   returned → مُرجع بملاحظة (الملاحظة تظهر في Tooltip)
class RecordReviewBadge extends StatelessWidget {
  final String status;
  final String? note;
  final bool dense;

  const RecordReviewBadge({
    super.key,
    required this.status,
    this.note,
    this.dense = true,
  });

  bool get _isApproved => status == 'approved';
  bool get _isReturned => status == 'returned';

  String get _label {
    if (_isApproved) return 'مُعتمد';
    if (_isReturned) return 'مُرجع بملاحظة';
    return 'بانتظار المراجعة';
  }

  IconData get _icon {
    if (_isApproved) return Icons.verified;
    if (_isReturned) return Icons.undo;
    return Icons.hourglass_empty;
  }

  /// الأخضر للاعتماد، والكهرماني للإرجاع (لون تحذيري لا خطأ: السجل مقبول
  /// تصحيحه)، والرمادي للانتظار.
  Color get _foreground {
    if (_isApproved) return const Color(0xFF1B7F3B);
    if (_isReturned) return const Color(0xFFB26A00);
    return const Color(0xFF6B6B6B);
  }

  Color get _background {
    if (_isApproved) return const Color(0x1A1B7F3B);
    if (_isReturned) return const Color(0x1AB26A00);
    return const Color(0x146B6B6B);
  }

  @override
  Widget build(BuildContext context) {
    final chip = Container(
      padding: EdgeInsets.symmetric(
        horizontal: dense ? 6 : 8,
        vertical: dense ? 3 : 4,
      ),
      decoration: BoxDecoration(
        color: _background,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(_icon, size: dense ? 12 : 14, color: _foreground),
          const SizedBox(width: 4),
          Text(
            _label,
            style: TextStyle(
              fontSize: dense ? 11 : 12,
              color: _foreground,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );

    // الملاحظة لا تُخفي: الإرجاع بلا سبب غير قابل للتصحيح
    if (note != null && note!.trim().isNotEmpty) {
      return Tooltip(message: note!, child: chip);
    }
    return chip;
  }
}
