import 'dart:async';

/// حالة فشل عملية كتابة يجب أن تظهر للمستخدم بدل أن تُبتلع.
///
/// الخلفية (المرحلة 4): كثير من مستودعات الكتابة كانت تلتقط خطأ الشبكة ثم
/// تكتفي بـ`debugPrint`. النتيجة أن المستخدم يرى الشاشة تُغلق وكأن الحفظ نجح،
/// أو يرى «لا شيء تغيّر» بلا سبب مفهوم. [OperationFailure] تحمل **ماذا** فشل
/// ([code]) و**لماذا** ([message]) و**أصل الخطأ** ([cause]) كي تعرضه الواجهة
/// بنصّ عربي صريح دون أن تفقد خاصية العمل بلا اتصال.
///
/// لا تُرمى من مسارات القراءة ذات الهبوط المحلي المقصود (Offline-first) — تلك
/// تُبقي `debugPrint` وتعيد الكاش، كما في `docs/ERROR_HANDLING.md`.
class OperationFailure {
  /// رمز ثابت للتفريق البرمجي (لا يُعرض للمستخدم).
  final String code;

  /// نصّ عربي جاهز للعرض.
  final String message;

  /// الخطأ الأصلي، للطبع والتشخيص.
  final Object? cause;

  /// هل ما زال التغيير محفوظاً محلياً وينتظر المزامنة؟
  ///
  /// عند `true` فالعملية **لم تُفقد** — الواجهة تعرض «حُفظ محلياً وسيُزامَن»
  /// لا «فشل الحفظ».
  final bool savedLocally;

  const OperationFailure(
    this.code,
    this.message, [
    this.cause,
    this.savedLocally = false,
  ]);

  /// رمز: تعذّر الوصول إلى الخادم — العملية لم تُنفَّذ بعيداً.
  static const String codeOffline = 'OFFLINE';

  /// رمز: رفض الخادم العملية (بيانات أو صلاحيات).
  static const String codeRejected = 'REJECTED';

  /// رمز: فشل غير مصنَّف.
  static const String codeUnknown = 'UNKNOWN';

  /// هل سبب الفشل انقطاع الاتصال بالخادم؟
  ///
  /// الواجهة تستخدمه لاختيار لون/أيقونة الإشعار: الانقطاع حالة متوقّعة وقابلة
  /// للاستئناف، بخلاف رفض الخادم الذي يحتاج تدخّلاً.
  bool get isOffline => code == codeOffline;

  /// فشل بعيد بعد حفظ محلي ناجح — يبقى السجل `pending` وينتظر المزامنة.
  factory OperationFailure.offlineSaved(String action, Object error) =>
      OperationFailure(
        codeOffline,
        'تعذّر $action على الخادم — حُفظ محلياً وسيُزامَن عند عودة الشبكة.',
        error,
        true,
      );

  /// فشل بعيد بلا حفظ محلي (مثل حذف بعيد رفضه الخادم).
  factory OperationFailure.offlineOnly(String action, Object error) =>
      OperationFailure(
        codeOffline,
        'تعذّر $action — لا يوجد اتصال. سيُعاد عند عودة الشبكة.',
        error,
      );

  /// رفض الخادم العملية **قبل** حفظها بعيداً — وهذا ليس انقطاعاً.
  ///
  /// الفرق جوهري: [offlineSaved]/[offlineOnly] تقول للمستخدم «حُفظ محلياً
  /// وسيُزامَن»، وهي كذبة إن كان الخادم قد رفض الطلب فعلاً (كمية غير كافية،
  /// صلاحية منتهية، قيد تكامل). هنا يُقال له إنها **لم تُنفَّذ** مع سبب
  /// الخادم الحقيقي ([reason]) كي يصحّح وُيعيد المحاولة.
  factory OperationFailure.rejected(
    String action,
    String? reason, [
    Object? error,
  ]) {
    final why = (reason ?? '').trim();
    return OperationFailure(
      codeRejected,
      why.isEmpty
          ? 'رفض الخادم $action.'
          : 'رفض الخادم $action: $why',
      error,
    );
  }

  @override
  String toString() => 'OperationFailure($code): $message';
}

/// ناقل مركزي لحالات الفشل الصريحة من طبقة البيانات إلى الواجهة.
///
/// طبقة `packages/data` لا تعرف Riverpod ولا الواجهة؛ تُبلِّغ هنا، والواجهة
/// (سطح المكتب والموبايل) تستمع وتعرض. التصميم مقصود:
///
/// * **لا يرمي** شيئاً — الكتابة المحلية تبقى ناجحة ويبقى السجل `pending`،
///   فلا يُكسر العمل بلا اتصال (وهو سلوك مثبَّت باختبارات المصروفات).
/// * **متزامن الإبلاغ**: [report] يضيف إلى بثّ متزامن كي تراه الواجهة في نفس
///   الإطار دون انتظار دورة حدث.
/// * آخر فشل محفوظ في [last] كي تعرضه شاشة فُتحت بعد وقوع الفشل.
class FailureReporter {
  FailureReporter._();

  /// النسخة المشتركة — طبقة البيانات تكتب، والواجهة تقرأ.
  static final FailureReporter instance = FailureReporter._();

  /// نسخة مستقلة للاختبارات كي لا تتسرّب الحالات بين الاختبارات.
  factory FailureReporter.forTesting() => FailureReporter._();

  final StreamController<OperationFailure> _controller =
      StreamController<OperationFailure>.broadcast(sync: true);

  OperationFailure? _last;

  /// بثّ حالات الفشل — الواجهة تستمع مرة واحدة في الجذر.
  Stream<OperationFailure> get stream => _controller.stream;

  /// آخر فشل مُبلَّغ عنه، أو null إن لم يقع شيء (أو بعد [clear]).
  OperationFailure? get last => _last;

  /// يُبلِّغ عن فشل صريح. لا يرمي، ولا يوقف أي مسار.
  void report(OperationFailure failure) {
    _last = failure;
    if (!_controller.isClosed) _controller.add(failure);
  }

  /// يصفر آخر فشل (بعد عرضه للمستخدم).
  void clear() => _last = null;

  /// يغلق البثّ — للاختبارات فقط.
  Future<void> dispose() async {
    _last = null;
    await _controller.close();
  }
}
