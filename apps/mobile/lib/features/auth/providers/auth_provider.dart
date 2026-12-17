import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:core/core.dart';
import '../../../core/providers.dart';
import '../../sync/providers/sync_provider.dart';

/// حالة المصادقة
class AuthState {
  final UserModel? currentUser;
  final bool isLoading;
  final String? error;

  const AuthState({
    this.currentUser,
    this.isLoading = false,
    this.error,
  });

  bool get isLoggedIn => currentUser != null;

  // علم مميز: يسمح لإفراغ الحقول nullable (كإزالة المستخدم)
  static const _unset = Object();

  AuthState copyWith({
    Object? currentUser = _unset,
    bool? isLoading,
    Object? error = _unset,
    bool clearError = false,
  }) {
    return AuthState(
      currentUser: identical(currentUser, _unset) ? this.currentUser : currentUser as UserModel?,
      isLoading: isLoading ?? this.isLoading,
      error: clearError ? null : (identical(error, _unset) ? this.error : error as String?),
    );
  }
}

/// Provider للمصادقة
class AuthNotifier extends StateNotifier<AuthState> {
  final AuthRepository _repository;
  final Ref _ref;
  bool _sessionRestored = false;

  AuthNotifier(this._repository, this._ref)
      : super(const AuthState(isLoading: true)) {
    _restoreSession();
  }

  /// استرجاع الجلسة المحفوظة عند فتح التطبيق
  Future<void> _restoreSession() async {
    try {
      final hasSession = await _repository.hasActiveSession()
          .timeout(const Duration(seconds: 3), onTimeout: () => false);
      if (!hasSession) {
        if (!_sessionRestored && mounted) {
          _sessionRestored = true;
          state = const AuthState();
        }
        return;
      }

      final user = await _repository.getCurrentUser()
          .timeout(const Duration(seconds: 5), onTimeout: () => null);
      if (!_sessionRestored && mounted) {
        _sessionRestored = true;
        state = user != null
            ? AuthState(currentUser: user)
            : const AuthState(error: 'انتهت الجلسة، سجّل الدخول مجدداً');
      }
    } catch (e) {
      debugPrint('madjana: auth restoreSession: $e');
      if (!_sessionRestored && mounted) {
        _sessionRestored = true;
        state = const AuthState(error: 'تعذر استرجاع الجلسة، سجّل الدخول');
      }
    }
  }

  /// تسجيل الدخول
  Future<LoginResult> login({
    required String phone,
    required String pin,
    bool rememberMe = false,
  }) async {
    try {
      final result = await _repository.login(
        phone: phone,
        pin: pin,
        rememberMe: rememberMe,
      );

      if (!mounted) return result;

      if (result.success) {
        _sessionRestored = true;
        state = AuthState(currentUser: result.user);
      }
      // في حال الخطأ: لا نُغيّر الحالة هنا — الشاشة تُدير `_errorText` محلياً

      return result;
    } catch (e) {
      return LoginResult.failure('خطأ غير متوقع: $e');
    }
  }

  /// تحديد المدجنة النشطة للمستخدم الحالي (من قائمة مداجنه المرتبطة).
  ///
  /// يُرجع `true` فقط إذا **أكّد الخادم** التبديل. كان هذا التابع تفاؤلياً:
  /// يبتلع رفض الخادم بـ`debugPrint` ثم يُثبّت المدجنة المطلوبة في `state`
  /// على أي حال. النتيجة أن العامل كان يرى اسم مدجنة ليس عضواً فيها، بينما
  /// `users.farm_id` على الخادم لم يتغيّر، فتُحفظ سجلاته محلياً تحت مدجنة
  /// تُرفض كلها لاحقاً بـ`AUTHORIZATION_DENIED` — بلا أي مسار إصلاح من الجهاز.
  ///
  /// النمط الآن مطابق لسطح المكتب (`apps\desktop\...\auth_provider.dart:116–135`):
  /// لا يُمسّ `state` ولا `syncProvider.farmId` إلا بعد تأكيد الخادم، ونأخذ
  /// المدجنة التي أعادها الخادم لا المدجنة المطلوبة (قد تختلف).
  Future<bool> setActiveFarm(String farmId) async {
    final user = state.currentUser;
    if (user == null) return false;

    // حارس محلي: لا تُطلب مدجنة ليست ضمن عضويّات المستخدم المعروفة.
    // هذا يمنع النداء أصلاً في الحالة الشائعة (نقر على مدجنة غير مسموحة)
    // ويوفّر رحلة شبكة سترفض حتماً.
    if (user.farmIds.isNotEmpty && !user.farmIds.contains(farmId)) {
      debugPrint('madjana: setActiveFarm($farmId): not in user.farmIds');
      return false;
    }
    if (farmId == user.farmId) return true;

    UserModel? updated;
    try {
      updated = await _repository.setActiveFarm(farmId);
    } catch (e) {
      debugPrint('madjana: auth setActiveFarm($farmId) failed: $e');
      return false;
    }
    // `null` يعني أن الخادم لم يقبل التبديل (أو لا جلسة بعيدة).
    if (updated == null) return false;

    final confirmedFarmId = (updated.farmId ?? '').trim();
    if (confirmedFarmId.isEmpty) return false;

    if (!mounted) return false;
    // نأخذ قيمة الخادم، ونحفظ قائمة العضويّات كما كانت (الخادم لا يعيدها).
    state = AuthState(
      currentUser: updated.copyWith(farmIds: user.farmIds),
    );
    // لا تُحدَّث مزامنة السحابة إلا بعد التأكيد: `setFarmId` يُطلق سحباً
    // ورفعاً فورياً على المدجنة، فلو نُفّذ قبل التأكيد لرفع سجلات إلى مدجنة
    // لم يُقبل الانتقال إليها.
    _ref.read(syncProvider.notifier).setFarmId(confirmedFarmId);
    return confirmedFarmId == farmId;
  }

  /// تسجيل الخروج
  Future<void> logout() async {
    try {
      await _repository.logout();
    } catch (e) {
      debugPrint('madjana: auth logout: $e');
    }
    _sessionRestored = false;
    // أوقف المزامنة التلقائية ونظّف حالة المزامنة قبل إفراغ الجلسة
    _ref.read(syncProvider.notifier).handleLoggedOut();
    if (mounted) {
      state = const AuthState();
    }
  }
}

final authProvider = StateNotifierProvider<AuthNotifier, AuthState>(
  (ref) => AuthNotifier(ref.watch(authRepositoryProvider), ref),
);
