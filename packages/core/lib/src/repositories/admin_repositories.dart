import '../constants/enums.dart';
import '../models/farm_model.dart';
import '../models/flock_model.dart';
import '../models/sync_health_entry.dart';
import '../models/user_model.dart';

/// من أين جاءت قيم إعدادات المدجنة.
enum FarmFetchSource {
  /// الخادم أجاب، والقيم محدَّثة (والكاش المحلي حُدِّث معها).
  remote,

  /// تعذّر الوصول للخادم، والقيم من آخر لقطة محفوظة محلياً.
  cache,
}

/// نتيجة قراءة إعدادات المدجنة مع مصدرها وسببFallback إن وُجد.
class FarmFetchResult {
  final FarmModel farm;
  final FarmFetchSource source;

  /// الخط الأصلي الذي سبّب الرجوع للكاش، إن وُجد.
  final Object? error;

  const FarmFetchResult({
    required this.farm,
    required this.source,
    this.error,
  });

  bool get isStale => source == FarmFetchSource.cache;
}

/// مستودع القطعان - إدارة كاملة للمدير
abstract class FlockRepository {
  /// جلب قطعان المزرعة
  Future<List<FlockModel>> getFlocks(String farmId, {bool includeEnded});

  /// إنشاء قطيع جديد
  Future<void> createFlock(FlockModel flock);

  /// تعديل بيانات قطيع
  Future<void> updateFlock(FlockModel flock);

  /// إنهاء دورة قطيع
  Future<void> endFlock(String flockId);

  /// يتحقق أن [flockId] يخصّ [farmId] فعلاً.
  ///
  /// يُستخدم قبل حفظ أي سجل مرتبط بقطيع، لمنع ربط سجل قطيع بمزرعة أخرى
  /// (يحدث عند تبديل المزرعة في الواجهة مع بقاء قطيع محدد من المزرعة السابقة).
  /// يُرجع false إذا لم يوجد القطيع أو كان تابعاً لمزرعة أخرى.
  Future<bool> validateFarmFlockOwnership({
    required String farmId,
    required String flockId,
  });
}

/// إدارة المستخدمين
abstract class UserAdminRepository {
  Future<List<UserModel>> getUsers(String farmId);

  /// جلب كل المستخدمين (system_admin فقط)
  Future<List<UserModel>> getAllUsers();

  /// جلب كل المداجن (system_admin فقط)
  Future<List<FarmModel>> getAllFarms();

  /// إنشاء مدجنة جديدة مع مديرها (system_admin فقط)
  Future<FarmModel> createFarmWithManager({
    required String farmName,
    String? location,
    required String managerName,
    required String phone,
    required String pin,
  });

  /// إنشاء مدجنة فقط (بدون مدير) — يربط المستخدمون لاحقاً (system_admin فقط)
  Future<FarmModel> createFarm({
    required String farmName,
    String? location,
  });

  /// إضافة ربط مستخدم موجود بمدجنة (بدون تحويل) (system_admin فقط)
  Future<void> assignUserToFarm({
    required String uid,
    required String farmId,
  });

  /// فكّ ربط مستخدم بمدجنة محددة (system_admin فقط)
  Future<void> unassignUserFromFarm({
    required String uid,
    required String farmId,
  });

  /// المداجن المرتبط بها المستخدم الحالي مع أسمائها (مبدّل المداجن)
  Future<List<FarmModel>> getCurrentUserFarms();

  /// صحة المزامنة لكل المداجن (system_admin فقط) — يغذّي SYNC CENTER
  Future<List<SyncHealthEntry>> getSyncHealth({int onlineWindowMinutes = 5});

  Future<UserModel> createUser({
    required String farmId,
    required String name,
    required String phone,
    required String pin,
    required UserRole role,
  });

  Future<void> updateUser({
    required String uid,
    String? name,
    String? phone,
    UserRole? role,
    bool? isActive,
  });

  Future<void> resetPin({required String uid, required String newPin});

  Future<void> deleteUser(String uid);
}

/// إدارة بيانات المدجنة والإعدادات - للمدير
abstract class FarmRepository {
  Future<FarmModel> getFarm(String farmId);

  /// مثل [getFarm] لكنه يصرّح بمصدر القيم.
  ///
  /// `getFarm` يبتلع أخطاء الشبكة ويُعيد كاشاً قديماً بلا indication، فيُعرض
  /// رقم قديم كأنه حديث (مثل وزن كيس 50 بدل 24). هذه الدالة تُرجع
  /// [FarmFetchResult] ليعرف الـ provider أن القراءة جاءت من الكاش ويعرض تنبيهاً.
  Future<FarmFetchResult> getFarmWithSource(String farmId);

  Future<void> updateFarm(FarmModel farm);

  /// يحفظ إعدادات المدجنة (وزن الكيس، بيض/كرتون، بيض/صينية، معدل النفوق)
  /// في السحابة مع تحديث الكاش المحلي - المصدر: إعدادات سطح مكتب المدير.
  Future<void> updateSettings(FarmModel farm);

  /// يعيد رفع إعدادات المدجنة إن كانت لم تصل للخادم (فشل سابق/انقطاع).
  /// يُستدعى من المزامنة الدورية. يُعيد true إن لم يبقَ شيء معلّق.
  Future<bool> pushPendingSettings(String farmId);

  /// عملة الإدخال للقبض والمصروفات (دولار/ليرة) - الدولار أساسي للعرض
  Future<AppCurrency> getInputCurrency();

  Future<void> setInputCurrency(AppCurrency currency);

  /// إعدادات النظام
  Future<double> getFeedBagWeightKg();
  Future<void> setFeedBagWeightKg(double weightKg);

  Future<int> getEggsPerCarton();
  Future<void> setEggsPerCarton(int count);

  Future<int> getEggsPerTray();
  Future<void> setEggsPerTray(int count);

  Future<double> getDefaultMortalityRate();
  Future<void> setDefaultMortalityRate(double rate);

  /// حد التنبيه لمخزون صحون الكرتون (صحن)
  Future<int> getCartonLowThreshold();
  Future<void> setCartonLowThreshold(int trays);
}
