import 'dart:async';

import 'package:core/core.dart';
import 'package:flutter/material.dart';

/// مفتاح موحّد لـ[ScaffoldMessenger] كي يعرض [FailureListener] بلا حاجة إلى
/// [BuildContext] داخل شجرة الشاشات. يُمرَّر إلى `MaterialApp.scaffoldMessengerKey`.
final GlobalKey<ScaffoldMessengerState> appScaffoldMessengerKey =
    GlobalKey<ScaffoldMessengerState>();

/// يستمع لِـ[FailureReporter] ويعرض كل فشل صريح للمستخدم.
///
/// الخلفية (المرحلة 4): عمليات الكتابة المحفوظة محلياً (Offline-first) كانت
/// تفشل على الخادم بصمت، فيظنّ المستخدم أن التغيير وصل. هنا يُعرض الفشل
/// كإشعار واضح، **دون** أن يفقد السجل المحفوظ — الرسالة تقول صراحةً إنّ
/// الحفظ المحلي تمّ وأن المزامنة ستحدث لاحقاً حين يكون `savedLocally` صحيحاً.
///
/// السلوك:
/// * لا يعرض شيئاً عند عدم وجود فشل.
/// * يُخفي تكرار نفس الرسالة خلال [dedupeWindow] (موجة انقطاع واحدة تُنتج
///   عشرات الأخطاء المتشابهة).
/// * يُوقف مؤقّتاته في `dispose` كي لا يبقى أي مؤقّت معلّقاً.
class FailureListener extends StatefulWidget {
  const FailureListener({super.key, required this.child});

  final Widget child;

  @override
  State<FailureListener> createState() => _FailureListenerState();
}

class _FailureListenerState extends State<FailureListener> {
  static const Duration dedupeWindow = Duration(seconds: 4);

  StreamSubscription<OperationFailure>? _sub;
  String? _lastMessage;
  DateTime? _lastShownAt;
  bool _isShowing = false;

  @override
  void initState() {
    super.initState();
    _sub = FailureReporter.instance.stream.listen(_onFailure);
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  void _onFailure(OperationFailure failure) {
    if (!mounted) return;

    final now = DateTime.now();
    final sameAsLast = _lastMessage == failure.message &&
        _lastShownAt != null &&
        now.difference(_lastShownAt!) < dedupeWindow;
    if (sameAsLast) return;
    _lastMessage = failure.message;
    _lastShownAt = now;

    final messenger = appScaffoldMessengerKey.currentState;
    if (messenger == null) return;

    // لا نُراكم إشعارات: واحد معلّق يكفي، وإلا غطّى الازدحام على الشاشة.
    if (_isShowing) messenger.hideCurrentSnackBar();
    _isShowing = true;

    final isWarning = failure.savedLocally || failure.isOffline;
    messenger
        .showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 6),
        backgroundColor: isWarning ? const Color(0xFF8A6D1F) : null,
        behavior: SnackBarBehavior.floating,
        content: Row(
          children: [
            Icon(
              isWarning ? Icons.cloud_off : Icons.error_outline,
              color: Colors.white,
              size: 18,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                failure.message,
                style: const TextStyle(color: Colors.white, fontSize: 13),
              ),
            ),
          ],
        ),
        action: SnackBarAction(
          label: 'إغلاق',
          textColor: Colors.white,
          onPressed: () => messenger.hideCurrentSnackBar(),
        ),
      ),
    ).closed.then((_) {
      if (mounted) _isShowing = false;
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
