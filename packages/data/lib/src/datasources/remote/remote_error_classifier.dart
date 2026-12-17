import 'dart:async';
import 'dart:io';

/// تصنيف أخطاء الكتابة البعيدة إلى «انقطاع» أو «رفض خادم».
///
/// الخلفية (FIX-3): المستودعات كانت تلتقط **كل** استثناء بعيد وتُبلّغ عنه
/// كـ«حُفظ محلياً وسيُزامَن». لكن رفض الخادم (كمية غير كافية، صلاحية، قيد
/// تكامل) ليس انقطاعاً: العملية **لم تُنفَّذ** ولن تُنفَّذ بإعادة المحاولة
/// العمياء، فإبلاغ المستخدم بأنها محفوظة يمنعه من تصحيح الخطأ.
///
/// التصنيف محافظ: كل ما لا نعرف أنه رفض يُعدّ انقطاعاً (السلوك القديم)،
/// لأن الخطأ في هذا الاتجاه يُبقي العمل بلا اتصال يعمل.
class RemoteErrorClassifier {
  RemoteErrorClassifier._();

  /// رموز PostgREST/SQLSTATE التي تعني «الخادم رفض الطلب».
  ///
  /// * `42501` — insufficient_privilege (RLS أو فحص صلاحية صريح).
  /// * `P0001` — raise_exception (رسائل `RAISE EXCEPTION` في دوالنا).
  /// * `23514` — check_violation، `23503` — foreign_key_violation،
  ///   `23502` — not_null_violation، `23505` — unique_violation.
  /// * `PGRST301` — انتهت صلاحية JWT، `PGRST116` — لا صفوف.
  static const Set<String> _rejectionCodes = {
    '42501',
    'P0001',
    '23514',
    '23503',
    '23502',
    '23505',
    'PGRST301',
    'PGRST116',
  };

  /// هل الخطأ رفض خادم صريح (لا انقطاع)؟
  static bool isServerRejection(Object error) {
    if (_isConnectivityError(error)) return false;

    final code = _codeOf(error);
    if (code != null && _rejectionCodes.contains(code)) return true;

    // احتياط نصّي: بعض أغلفة PostgREST تُفقد الكود وتبقي الرسالة.
    final text = error.toString();
    final lower = text.toLowerCase();
    if (lower.contains('row-level security') ||
        lower.contains('permission denied') ||
        lower.contains('violates') ||
        lower.contains('jwt expired')) {
      return true;
    }
    // رسائل دوال المخزون العربية (RAISE EXCEPTION داخل apply_*).
    return text.contains('غير مصرّح') ||
        text.contains('لا تكفي') ||
        text.contains('غير موجود') ||
        text.contains('يجب أن تكون أكبر من صفر') ||
        text.contains('لا يمكن تعديل الرصيد');
  }

  /// هل الخطأ انقطاع اتصال (أو عميل غير مهيأ)؟
  ///
  /// `SupabaseClientApiAdapter.offline()` يرمي `StateError`، وسوء الشبكة يرمي
  /// `SocketException`/`TimeoutException`/`HandshakeException`/`HttpException`.
  static bool isConnectivityError(Object error) => _isConnectivityError(error);

  static bool _isConnectivityError(Object error) {
    if (error is SocketException ||
        error is TimeoutException ||
        error is HttpException ||
        error is HandshakeException) {
      return true;
    }
    if (error is StateError) {
      final text = error.toString().toLowerCase();
      return text.contains('offline') || text.contains('supabase');
    }
    final text = error.toString();
    final lower = text.toLowerCase();
    return lower.contains('socketexception') ||
        lower.contains('clientexception') ||
        lower.contains('failed host lookup') ||
        lower.contains('connection refused') ||
        lower.contains('connection closed') ||
        lower.contains('network is unreachable') ||
        lower.contains('timeoutexception') ||
        lower.contains('offline');
  }

  /// يستخرج كود الخطأ من `PostgrestException` أو `AuthException` بلا استيراد
  /// أنواع supabase كي يبقى هذا الملف صالحاً لأي غلاف.
  static String? _codeOf(Object error) {
    try {
      final dynamic d = error;
      final Object? code = d.code;
      if (code is String && code.trim().isNotEmpty) return code.trim();
    } on Object catch (_) {
      // الكائن لا يكشف `code` — نكمل إلى الاحتياط النصّي.
    }
    return null;
  }

  /// رسالة الخادم العربية كما هي، أو `null` إن تعذّر انتزاعها.
  ///
  /// تُستخدم في [OperationFailure.rejected] كي يرى المستخدم سبب الرفض
  /// الحقيقي («الكمية المتوفرة (10.00) لا تكفي…») لا كلاماً عاماً.
  static String? reasonOf(Object error) {
    // ملاحظة مهمّة: `Exception` في Dart يملك حقل `message` الذي يعيد النص
    // الخام كما مُرِّر — أي أن `Exception('PostgrestException(message: …)')`
    // يعطي الحقلَ نصَّ الالتفاف كاملاً. لذلك نُمرّر قيمة الحقل عبر نفس
    // خطّ الأنابيب النصّي أدناه بدل إرجاعها كما هي.
    final Object? rawField = _messageField(error);
    if (rawField is String) {
      final t = _clean(rawField);
      if (t != null && t.isNotEmpty) return t;
    }

    final t = _clean(error.toString());
    if (t == null || t.isEmpty) return null;
    return t;
  }

  /// يقرأ حقل `message` إن وُجد، وإلا `null`. لا يرمي على أي نوع.
  static Object? _messageField(Object error) {
    try {
      // `PostgrestException.message` و `Exception.message` كلاهما String.
      final dynamic d = error;
      return d.message as Object?;
    } on Object {
      return null;
    }
  }

  /// يستخرج سبباً مقروءاً من نصّ خام: يفضّل `message: …` داخل التفاف
  /// PostgREST، ثم يزيل البادئات، ثم يتجاهل الأوصاف المبهمة.
  static String? _clean(String text) {
    // PostgREST يلفّ رسالة الرفض على شكل:
    //   PostgrestException(message: <نص>, code: P0001, details: ...)
    final m = RegExp(r'message:\s*([^,)]+)').firstMatch(text);
    if (m != null) {
      final inner = _stripPrefixes(m.group(1)!).trim();
      if (inner.isNotEmpty) return inner;
    }

    // خطأ عادي: `Exception('نص عربي')` ⇒ «نص عربي».
    final stripped = _stripPrefixes(text).trim();
    if (stripped.isEmpty) return null;
    // نتجاهل أوصافاً مبهمة لا تحمل سبباً مفهوماً للمستخدم.
    const useless = {
      "Instance of 'Object'",
      "Instance of 'Exception'",
      'null',
    };
    return useless.contains(stripped) ? null : stripped;
  }

  static String _stripPrefixes(String s) =>
      s.replaceFirst(RegExp(r'^(Exception|StateError|PostgrestException):\s*'), '');
}
