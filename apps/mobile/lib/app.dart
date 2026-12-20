import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'core/theme.dart';
import 'features/auth/presentation/login_screen.dart';
import 'features/auth/providers/auth_provider.dart';
import 'features/customers/presentation/customers_screen.dart';
import 'features/dispatch/presentation/dispatch_screen.dart';
import 'features/flock/presentation/flock_management_screen.dart';
import 'features/egg_production/presentation/egg_production_screen.dart';
import 'features/feed_consumption/presentation/feed_consumption_screen.dart';
import 'features/feed_received/presentation/feed_received_screen.dart';
import 'features/home/presentation/home_screen.dart';
import 'features/medications/presentation/medications_screen.dart';
import 'features/mortality/presentation/mortality_screen.dart';
import 'features/my_day/presentation/my_day_screen.dart';
import 'features/notes/presentation/notes_screen.dart';
import 'features/notifications/presentation/notifications_screen.dart';
import 'features/payments/presentation/payments_screen.dart';
import 'features/reports/presentation/reports_screen.dart';
import 'features/settings/presentation/settings_screen.dart';
import 'features/settings/providers/theme_provider.dart';
import 'features/emergency/emergency_screen.dart';
import 'features/inventory/presentation/inventory_readonly_screen.dart';
import 'features/splash/presentation/splash_screen.dart';
import 'features/sync_center/sync_center_screen.dart';
import 'features/analytics/presentation/analytics_screen.dart';
import 'shared/widgets/role_gate.dart';
import 'shared/widgets/failure_listener.dart';

/// التطبيق الرئيسي
class PoultryApp extends ConsumerWidget {
  const PoultryApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isDarkMode = ref.watch(themeProvider);

    return MaterialApp(
      // الاسم المرئي للمنتج موحَّد على `madjana` — مطابقاً لـandroid:label في
      // AndroidManifest.xml ولسطح المكتب. كان ثلاثة أسماء لبرنامج واحد:
      // «YAseen Farm» هنا، و«إدارة المداجن» في main.dart، و«madjana» في الـmanifest.
      title: 'madjana',
      debugShowCheckedModeBanner: false,
      scaffoldMessengerKey: appScaffoldMessengerKey,
      theme: AppTheme.lightTheme(),
      darkTheme: AppTheme.darkTheme(),
      themeMode: isDarkMode ? ThemeMode.dark : ThemeMode.light,
      locale: const Locale('ar', 'SA'),
      supportedLocales: const [Locale('ar', 'SA')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      // يستهلك حالات الفشل الصريحة من طبقة البيانات ويعرضها للمستخدم
      // بدل أن تبقى في سجل التصحيح فقط (م4).
      builder: (context, child) =>
          FailureListener(child: child ?? const SizedBox.shrink()),
      // بوابة الجذر: شاشة انتظار أثناء استرجاع الجلسة ثم التوجيه
      home: const _SplashThenRootGate(),
      routes: {
        '/login': (_) => const LoginScreen(),
        '/home': (_) => const HomeScreen(),
        // «يوميّاتي»: عرض مجمّع ليوم العامل — متاح للعامل والمدير معاً،
        // فلا يُغلَّف بـ ManagerGate.
        '/my-day': (_) => const MyDayScreen(),
        '/notes': (_) => const NotesScreen(),
        '/notifications': (_) => const NotificationsScreen(),
        '/egg-production': (_) => const EggProductionScreen(),
        '/mortality': (_) => const MortalityScreen(),
        '/feed-consumption': (_) => const FeedConsumptionScreen(),
        '/dispatch': (_) => const DispatchScreen(),
        '/medications': (_) => const MedicationsScreen(),
        '/feed-received': (_) => const FeedReceivedScreen(),
        '/settings': (_) => const SettingsScreen(),
        '/payments': (_) => const ManagerGate(child: PaymentsScreen()),
        '/reports': (_) => const ManagerGate(child: ReportsScreen()),
        '/flock-management': (_) => const ManagerGate(child: FlockManagementScreen()),
        '/customers': (_) => const ManagerGate(child: CustomersScreen()),
        '/emergency': (_) => const EmergencyScreen(),
        '/inventory': (_) => const InventoryReadonlyScreen(),
        '/sync-center': (_) => const SyncCenterScreen(),
        '/analytics': (_) => const ManagerGate(child: AnalyticsScreen()),
      },
    );
  }
}

/// يعرض السبلاش أولاً (~6 ثوانٍ) ثم بوابة الجذر.
class _SplashThenRootGate extends StatefulWidget {
  const _SplashThenRootGate();

  @override
  State<_SplashThenRootGate> createState() => _SplashThenRootGateState();
}

class _SplashThenRootGateState extends State<_SplashThenRootGate> {
  bool _showSplash = true;

  @override
  Widget build(BuildContext context) {
    if (_showSplash) {
      return SplashScreen(
        onFinished: () => setState(() => _showSplash = false),
      );
    }
    return const _RootGate();
  }
}

/// يقرر الشاشة الأولى حسب حالة المصادقة
/// - أثناء استرجاع الجلسة المحفوظة 뿯↽ شاشة انتظار (بدون وميض تسجيل الدخول)
/// - جلسة صالحة (حتى بدون إنترنت) 뿯↽ الرئيسية مباشرة
/// - لا جلسة 뿯↽ تسجيل الدخول
class _RootGate extends ConsumerWidget {
  const _RootGate();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final authState = ref.watch(authProvider);
    final theme = Theme.of(context);

    if (authState.isLoading) {
      return Scaffold(
        body: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: theme.colorScheme.primary.withValues(alpha: 0.12),
                ),
                child: Icon(
                  Icons.egg_alt,
                  size: 56,
                  color: theme.colorScheme.primary,
                ),
              ),
              const SizedBox(height: 24),
              Text(
                'نظام إدارة المداجن',
                style: theme.textTheme.titleLarge?.copyWith(
                  fontSize: 20,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 32),
              const SizedBox(
                width: 28,
                height: 28,
                child: CircularProgressIndicator(strokeWidth: 2.5),
              ),
            ],
          ),
        ),
      );
    }

    if (authState.isLoggedIn) {
      return const HomeScreen();
    }
    return const LoginScreen();
  }
}
