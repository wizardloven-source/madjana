import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../sync/providers/sync_provider.dart';

/// إعداد «المزامنة التلقائية» — **مشتق** من محرك المزامنة، لا مالك ثانٍ له.
///
/// قبل م4 كان هذا الملف يملك نسخة مستقلة من الإعداد: يقرأ المفتاح
/// `auto_sync_enabled` من SharedPreferences ويكتبه بنفسه، بينما يقرأ المحرك
/// (`SyncNotifier`) المفتاح ذاته ويحتفظ بحقل داخلي خاص به. النتيجة: مصدران
/// لحقيقة واحدة — تعطيل المزامنة من الشاشة كان يُحدّث الواجهة ويُبقي المؤقت
/// الدوري يعمل حتى إعادة التشغيل، والعكس صحيح.
///
/// الآن الحالة الوحيدة هي `SyncState.autoSyncEnabled`، وهذا المزوّد يعرضها
/// للقراءة فقط؛ والكتابة تمرّ عبر [SyncNotifier.setAutoSync] الذي يحفظها.
final autoSyncProvider = Provider<bool>((ref) {
  return ref.watch(syncProvider.select((s) => s.autoSyncEnabled));
});

/// كتابة الإعداد (تفعيل/إيقاف) — نقطة الدخول الوحيدة للواجهة.
final autoSyncControllerProvider = Provider<AutoSyncController>((ref) {
  return AutoSyncController(ref);
});

class AutoSyncController {
  AutoSyncController(this._ref);

  final Ref _ref;

  Future<void> toggle(bool enabled) =>
      _ref.read(syncProvider.notifier).setAutoSync(enabled);
}
