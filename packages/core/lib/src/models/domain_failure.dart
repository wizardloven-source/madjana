/// نوع الفشل للواجهات نطاقات الدومين (Business Logic)
enum DomainFailureType {
  // الأخطاء التحقق من الصحة الأساسية
  validation,
  notFound,

  // أخطاء خاصة بالأدوار والأذونات
  insufficientPermissions,
  farmFlockMismatch, // انتقام بمزرعة لا تنتمي لها

  // أخطاء خاصة بالتنسيق
  conflict,
  alreadyExists,

  // أخطاء خارجية
  networkError,
  remoteServiceUnavailable,

  // أخطاء عامة
  unknown,
}

/// فئة أساسية لجميع أخطاء النطاق
abstract class DomainFailure {
  final DomainFailureType type;
  final String message;

  const DomainFailure(this.type, this.message);
}

/// فشل عدم تطابق المزرعة-القطيع
class FarmFlockMismatchFailure extends DomainFailure {
  final String farmId;
  final String flockId;

  const FarmFlockMismatchFailure({
    required this.farmId,
    required this.flockId,
  }) : super(
    DomainFailureType.farmFlockMismatch,
    'الفخذ (${flockId}) لا ينتمي للمزرعة المحددة (${farmId}). الرجاء اختيار مزرعة صالحة أو اختيار قطيع ينتمي لتلك المزرعة.',
  );
}

/// فشل عدم وجود الصلاحيات
class InsufficientPermissionsFailure extends DomainFailure {
  final String requiredPermission;

  const InsufficientPermissionsFailure({
    required this.requiredPermission,
  }) : super(
    DomainFailureType.insufficientPermissions,
    'ليس لديك الصلاحيات الكافية: $requiredPermission',
  );
}

/// فشل التحقق من الصحة
class ValidationFailure extends DomainFailure {
  const ValidationFailure(String message)
      : super(DomainFailureType.validation, message);
}

/// فشل عدم العثور على مورد
class NotFoundFailure extends DomainFailure {
  const NotFoundFailure(String message)
      : super(DomainFailureType.notFound, message);
}