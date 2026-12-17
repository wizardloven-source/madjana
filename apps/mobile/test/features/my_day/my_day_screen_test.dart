import 'dart:async';

import 'package:core/core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poultry_mobile/features/auth/providers/auth_provider.dart';
import 'package:poultry_mobile/features/my_day/presentation/my_day_screen.dart';
import 'package:poultry_mobile/features/reference_data/providers/reference_data_provider.dart';
import 'package:poultry_mobile/features/sync/data/connectivity_service.dart';
import 'package:poultry_mobile/features/sync/providers/sync_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// اختبارات شاشة «يوميّاتي» — الشاشة التي تجمع يوم العامل في صفحة واحدة.
///
/// قبلها كان العامل يفتح ست شاشات ليتأكد أن يومه مسجّل. الاختبار يثبّت
/// العقود التي تخصّه مباشرة:
///   • كل قسم يظهر ولو كان فارغاً — اختفاء القسم يوهمه بأنه سجّل ما لم
///     يسجّله.
///   • فشل الأقسام يُعلَن بدل يومٍ ناقص بلا سبب.
///   • ما لم يُزامَن بعد يبقى مرئياً في الشريط العلوي.
///
/// كل الاعتماديات مُستبدلة: لا قاعدة بيانات، لا شبكة، لا تخزين حقيقي.

const _farmId = 'farm-1';

UserModel _worker() => UserModel(
      uid: 'u-1',
      name: 'عامل الاختبار',
      phone: '0900000000',
      role: UserRole.worker,
      farmId: _farmId,
      farmIds: const [_farmId],
      createdAt: DateTime(2026, 1, 1),
    );

// ───────────────────────── بدائل المصادقة ─────────────────────────

/// يعيد الجلسة ذاتها دائماً، فلا يستطيع `_restoreSession` أن يُفرغ الحالة
/// التي ثبّتها الاختبار.
class _SessionAuthRepository implements AuthRepository {
  const _SessionAuthRepository(this.user);

  final UserModel user;

  @override
  Future<bool> hasActiveSession() async => true;

  @override
  Future<UserModel?> getCurrentUser() async => user;

  @override
  Future<UserModel?> fetchUserById(String uid) async => user;

  @override
  Future<UserModel?> setActiveFarm(String farmId) async => user;

  @override
  Future<bool?> hasSystemAdmin() async => true;

  @override
  Future<LoginResult> login({
    required String phone,
    required String pin,
    bool rememberMe = false,
  }) async =>
      LoginResult.success(user);

  @override
  Future<LoginResult> createFirstAdmin({
    required String farmName,
    String? location,
    required String managerName,
    required String phone,
    required String pin,
  }) async =>
      LoginResult.success(user);

  @override
  Future<void> logout() async {}
}

/// يبدأ بحالة «مسجّل دخول» جاهزة بدل انتظار استرجاع الجلسة.
class _LoggedInAuthNotifier extends AuthNotifier {
  _LoggedInAuthNotifier(UserModel user, Ref ref)
      : super(_SessionAuthRepository(user), ref) {
    state = AuthState(currentUser: user);
  }
}

// ───────────────────────── بدائل المزامنة ─────────────────────────

/// مستودع مزامنة بلا أثر جانبي. [pending] هو ما يظهر في الشارة.
class _FakeSyncRepository implements SyncRepository {
  const _FakeSyncRepository({this.pending = 0});

  final int pending;

  @override
  Future<int> getPendingCount() async => pending;
  @override
  Future<int> getSyncedCount() async => 0;
  @override
  Future<int> getFailedCount() async => 0;
  @override
  Future<int> getConflictCount() async => 0;

  @override
  Future<List<SyncChangeModel>> getPendingChanges({
    int limit = 50,
    String? farmId,
  }) async =>
      const [];
  @override
  Future<List<SyncChangeModel>> getQueueItems({int limit = 100}) async =>
      const [];
  @override
  Future<List<SyncHistoryEntry>> getSyncHistory({int limit = 20}) async =>
      const [];
  @override
  Future<void> queueChange(SyncChangeModel change) async {}
  @override
  Future<void> markAsSynced(List<String> ids) async {}
  @override
  Future<void> markAsFailed(String id, String errorMessage) async {}
  @override
  Future<void> markAsConflict(
    String id, {
    String? tableName,
    String? recordId,
    Map<String, dynamic>? clientPayload,
    Map<String, dynamic>? serverPayload,
    String? message,
  }) async {}
  @override
  Future<void> cleanupOldSyncedRecords({int daysToKeep = 30}) async {}
  @override
  Future<void> clearAllPending() async {}
  @override
  Future<int> retryAllFailed() async => 0;
  @override
  Future<BatchSyncResult> uploadBatch(List<SyncChangeModel> records) async =>
      BatchSyncResult(successIds: const [], failedIds: const []);
  @override
  Future<PullResult> pullAndMerge(String farmId) async =>
      const PullResult(downloadedCount: 0, appliedCount: 0, conflictCount: 0);
  @override
  Future<FullSyncResult> syncNow(String farmId) async => FullSyncResult(
        uploadedCount: 0,
        downloadedCount: 0,
        failedCount: 0,
        completedAt: DateTime.now(),
      );
}

/// «غير متصل» بقصد: يمنع تشغيل مؤقّت المزامنة الدوري فيبقى الاختبار بلا
/// مؤقتات معلّقة. الشارة تقرأ العدّاد لا حالة الاتصال.
class _OfflineConnectivity implements ConnectivityService {
  const _OfflineConnectivity();

  @override
  Stream<bool> get onConnectivityChanged => const Stream<bool>.empty();
  @override
  Future<bool> isConnected() async => false;
}

class _StubSyncNotifier extends SyncNotifier {
  _StubSyncNotifier(int pending)
      : super(
          repository: _FakeSyncRepository(pending: pending),
          connectivity: const _OfflineConnectivity(),
        ) {
    // تُثبَّت قبل انتهاء `_init` غير المتزامن، ثم يُعيد `_refreshCounts`
    // القيمة نفسها من المستودع البديل — فلا تتغيّر الحالة.
    state = SyncState(pendingCount: pending);
  }
}

// ───────────────────────── بيانات الاختبار ─────────────────────────

EggProductionModel _egg({
  String id = 'egg-1',
  int cartons = 2,
  SyncStatus sync = SyncStatus.pending,
}) =>
    EggProductionModel(
      id: id,
      farmId: _farmId,
      flockId: 'flock-1',
      date: DateTime(2026, 12, 17),
      cartons: cartons,
      trays: 0,
      looseEggs: 0,
      workerId: 'u-1',
      syncStatus: sync,
    );

MortalityModel _death({int count = 3}) => MortalityModel(
      id: 'mort-1',
      farmId: _farmId,
      flockId: 'flock-1',
      date: DateTime(2026, 12, 17),
      count: count,
      reason: MortalityReason.unknown,
      workerId: 'u-1',
    );

/// الشجرة كاملة مع التجاوزات. مُفوّضو الترجمة مطلوبون فعلاً: الشاشة تنادي
/// `Formatters.formatDateWithDay` الذي يستخدم `DateFormat('EEEE', 'ar')`،
/// وبيانات اللغة العربية تصل عبر `GlobalMaterialLocalizations` — كما في
/// `app.dart` الإنتاجي تماماً.
Widget _app({
  MyDayBundle? bundle,
  int pending = 0,
  Future<MyDayBundle> Function()? bundleOverride,
}) {
  return ProviderScope(
    overrides: [
      authProvider.overrideWith((ref) => _LoggedInAuthNotifier(_worker(), ref)),
      syncProvider.overrideWith((ref) => _StubSyncNotifier(pending)),
      myDayProvider(_farmId).overrideWith((ref) {
        if (bundleOverride != null) return bundleOverride();
        return bundle ?? const MyDayBundle();
      }),
      flocksProvider(_farmId).overrideWith((ref) async => const <FlockModel>[]),
    ],
    child: const MaterialApp(
      locale: Locale('ar', 'SA'),
      supportedLocales: [Locale('ar', 'SA')],
      localizationsDelegates: [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: MyDayScreen(),
    ),
  );
}

/// الشاشة قائمة `ListView` كسولة: الأقسام السفلية لا تُبنى أصلاً على شاشة
/// الهاتف الافتراضية (800×600). نافذة عالية تجعل اليوم كله مرئياً، وإلا صار
/// «القسم مفقود» نتيجةً لحجم النافذة لا لخلل في الشاشة.
void _tallView(WidgetTester tester) {
  tester.view.physicalSize = const Size(1080, 3600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
}

void main() {
  setUp(() {
    // `SyncNotifier` يقرأ إعداد المزامنة التلقائية عند الإنشاء.
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('my day — الهيكل', () {
    testWidgets('العنوان والأقسام الستة تُعرض ولو كانت فارغة', (tester) async {
      _tallView(tester);
      await tester.pumpWidget(_app());
      await tester.pumpAndSettle();

      expect(find.text('يوميّاتي'), findsOneWidget);

      // اختفاء أي قسم يوهم العامل بأنه سجّل ما لم يسجّله.
      expect(find.text('إنتاج البيض'), findsOneWidget);
      expect(find.text('النفوق'), findsOneWidget);
      expect(find.text('استهلاك العلف'), findsOneWidget);
      expect(find.text('استلام العلف'), findsOneWidget);
      expect(find.text('تخريج البيض'), findsOneWidget);
      expect(find.text('الأدوية'), findsOneWidget);
    });

    testWidgets('القسم الفارغ يُوسم ولا يُحذف', (tester) async {
      _tallView(tester);
      await tester.pumpWidget(_app());
      await tester.pumpAndSettle();

      expect(find.text('لم تُسجّل إنتاجاً اليوم'), findsOneWidget);
      expect(find.text('لا نفوق مسجّل اليوم'), findsOneWidget);
      expect(find.text('لا تخريج اليوم'), findsOneWidget);
    });
  });

  group('my day — عرض السجلات', () {
    testWidgets('سجل البيض والنفوق يظهران بأرقامهما', (tester) async {
      _tallView(tester);
      await tester.pumpWidget(_app(
        bundle: MyDayBundle(
          eggs: [_egg(cartons: 2)],
          mortality: [_death(count: 3)],
        ),
      ));
      await tester.pumpAndSettle();

      // 2 كرتون × 12 صحن × 30 بيضة = 720
      expect(find.text('720 بيضة'), findsOneWidget);
      expect(find.text('3 طير'), findsOneWidget);
      expect(find.text('لم تُسجّل إنتاجاً اليوم'), findsNothing);
    });
  });

  group('my day — شارة المزامنة', () {
    testWidgets('تظهر عند وجود سجلات معلّقة', (tester) async {
      await tester.pumpWidget(_app(pending: 2));
      await tester.pumpAndSettle();

      expect(find.text('2 سجلات بانتظار المزامنة'), findsOneWidget);
    });

    testWidgets('تختفي عند عدم وجود معلّق', (tester) async {
      await tester.pumpWidget(_app());
      await tester.pumpAndSettle();

      expect(find.textContaining('بانتظار المزامنة'), findsNothing);
    });

    testWidgets('النقر عليها لا يُسقط الشاشة', (tester) async {
      await tester.pumpWidget(_app(pending: 1));
      await tester.pumpAndSettle();

      expect(find.text('سجل بانتظار المزامنة'), findsOneWidget);

      // لا مزرعة نشطة في المحرّك، فتعود المزامنة null بهدوء.
      await tester.tap(find.text('سجل بانتظار المزامنة'));
      await tester.pumpAndSettle();

      expect(find.text('يوميّاتي'), findsOneWidget);
    });
  });

  group('my day — حالات غير سعيدة', () {
    testWidgets('أثناء التحميل يُعرض مؤشر تقدّم', (tester) async {
      final never = Completer<MyDayBundle>();

      await tester.pumpWidget(_app(bundleOverride: () => never.future));
      await tester.pump();

      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      never.complete(const MyDayBundle());
      await tester.pumpAndSettle();
    });

    testWidgets('فشل المصدر كلياً يُعلَن برسالة صريحة', (tester) async {
      await tester.pumpWidget(_app(
        bundleOverride: () async => throw Exception('boom'),
      ));
      await tester.pumpAndSettle();

      expect(find.text('تعذّر تحميل سجلات اليوم'), findsOneWidget);
      // رسالة تنفع المستخدم، لا نصّ الاستثناء الخام («Exception: boom»).
      expect(find.textContaining('اسحب للأسفل للتحديث'), findsOneWidget);
      expect(find.textContaining('Exception: boom'), findsNothing);
    });

    testWidgets('فشل قسم واحد يُعلَن ولا يُسقط بقية الأقسام', (tester) async {
      // هذا هو السلوك المحوري: `_guard` يبتلع فشل القسم ويعيد قائمة فارغة،
      // فيبدو اليوم ناقصاً بلا سبب. بلا هذا الإعلان لا يعرف العامل — ولا من
      // يدعمه — أن قسماً سقط.
      _tallView(tester);
      await tester.pumpWidget(_app(
        bundle: const MyDayBundle(failedSections: ['النفوق', 'الأدوية']),
      ));
      await tester.pumpAndSettle();

      expect(find.textContaining('تعذّر قراءة:'), findsOneWidget);
      expect(
        find.text('بقية الأقسام معروضة. اسحب للتحديث عند عودة الشبكة.'),
        findsOneWidget,
      );

      // وبقية الأقسام باقية.
      expect(find.text('إنتاج البيض'), findsOneWidget);
      expect(find.text('تخريج البيض'), findsOneWidget);
    });

    testWidgets('زر التحديث موجود ويُعيد القراءة بلا كسر', (tester) async {
      await tester.pumpWidget(_app());
      await tester.pumpAndSettle();

      final refresh = find.widgetWithIcon(IconButton, Icons.refresh_rounded);
      expect(refresh, findsOneWidget);

      await tester.tap(refresh);
      await tester.pumpAndSettle();

      expect(find.text('يوميّاتي'), findsOneWidget);
    });
  });
}
