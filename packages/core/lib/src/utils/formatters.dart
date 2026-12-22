import 'package:intl/intl.dart';
import '../constants/app_constants.dart';

/// دوال التنسيق
class Formatters {
  /// تنسيق التاريخ: يوم/شهر/سنة
  static String formatDate(DateTime date) {
    return DateFormat('dd/MM/yyyy').format(date);
  }

  /// تنسيق التاريخ مع اسم اليوم
  static String formatDateWithDay(DateTime date) {
    final dayName = DateFormat('EEEE', 'ar').format(date);
    return '${formatDate(date)} - $dayName';
  }

  /// تنسيق الأرقام بفاصل الآلاف مع إبقاء الكسور العشرية
  /// (505.6 ← "505.6" وليس "505" أو "506") وصولاً إلى 3 خانات بعد الفاصلة.
  static String formatNumber(num value) {
    return NumberFormat('#,##0.###').format(value);
  }

  /// تنسيق الوزن
  static String formatWeight(double kg) {
    return '${kg.toStringAsFixed(2)} كغ';
  }

  /// تنسيق الكمية لكل طائر: بالغرام عندما تقل عن الكيلو، وإلا بالكيلو
  static String formatPerBird(double kg) {
    if (kg < 1) return '${(kg * 1000).round()} غ';
    return formatWeight(kg);
  }

  /// تنسيق المبالغ المالية: فاصل آلاف + خانتان عشريتان دائماً.
  /// يختلف عن [formatNumber] ذي الكسور المتغيّرة، وعن [formatCurrency]
  /// الذي يلحق الرمز ويكتفي بخانتين بدون فواصل عشرية ظاهرة.
  /// القيم غير الصالحة (null/NaN/Infinity) تُعرض '0.00' بدل رمي استثناء.
  static String formatMoney(num? value, {String? locale}) {
    final pattern = NumberFormat('#,##0.00', locale);
    if (value == null) return pattern.format(0);
    if (!value.isFinite) return pattern.format(0);
    return pattern.format(value);
  }

  /// تنسيق العملة (الدولار هو الأساسي)
  static String formatCurrency(double amount, {String symbol = '\$'}) {
    return '${formatNumber(amount)} $symbol';
  }
}

/// Extension Methods لتسهيل العمليات
extension IntEggExtensions on int {
  /// تحويل العدد إلى كراتين
  int get toCartons => this ~/ AppConstants.eggsPerCarton;

  /// الباقي بعد التحويل إلى كراتين (بالبيض)
  int get remainderAfterCartons => this % AppConstants.eggsPerCarton;
}
