# 09 — Fix Log

> Applied during PHASE 10 on 2026-09-11.
> Verified during PHASE 11 (regression tests) and PHASE 12 (staging verification).

## Format

| ID | Blocker | File Changed | Before | After | Test | Result |
|----|---------|-------------|--------|-------|------|--------|
| P0-001 | Self-role escalation | `supabase/migrations/UPGRADE_security_hardening.sql` | No trigger on `users.role` | BEFORE UPDATE + BEFORE INSERT triggers block non-admin role changes | SQL-only (requires Supabase) | NOT VERIFIED (no staging) |
| P0-002 | Bootstrap token dead code | `supabase/migrations/UPGRADE_security_hardening.sql` | Token param unused | Token verified against `app_settings('secure.bootstrap_token')` | SQL-only (requires Supabase) | NOT VERIFIED (no staging) |
| P0-003 | device_id never populated | `local_database.dart`, `sync_repository_impl.dart`, `UPGRADE_security_hardening.sql` | device_id always NULL | UUID v4 generated, persisted, sent in payload, stored in sync_changes | `device_id_regression_test.dart` (4 tests) | ✅ PASS |
| P0-004 | Approvals cross-farm leak | `apps/desktop/.../approvals_screen.dart` | No farm_id filter | `.eq('farm_id', farmId)` on both queries | Integration test required | NOT VERIFIED (no staging) |
| P0-005 | Emergency screen stub | `apps/mobile/.../emergency_screen.dart` | `Future.delayed(2s)` stub | Real `Supabase.from('app_notifications').insert(...)` with error handling | Integration test required | NOT VERIFIED (no staging) |
| P1-007 | Role dropdown offers system_admin to managers | `apps/desktop/.../users_screen.dart` | Static list includes system_admin | Dynamic list, system_admin only for admins, coercion guard | Widget test required | NOT VERIFIED (no widget tests) |
| P1-008 | resyncRequired dead end | `packages/data/.../sync_repository_impl.dart` | Returns `resyncRequired: true`, device stuck | Resets `last_pulled_version` to 0, re-pulls immediately | Integration test required | NOT VERIFIED (no staging) |
| P1-009 | Sync dies after 5 errors | `apps/mobile/.../sync_provider.dart` | `_stopPeriodicSync()` permanent | Exponential backoff retry (2→30min), cancels on success | Integration test required | NOT VERIFIED (no staging) |
| P1-010 | Mortality image upload loses fields | `packages/core/.../mortality_model.dart`, `mortality_provider.dart` | Manual constructor discards fields | `copyWith(imageUrl: imageUrl)` preserves all fields | `mortality_regression_test.dart` (5 tests) | ✅ PASS |
| P1-011 | Division-by-zero in mortality % | `packages/core/.../save_mortality_usecase.dart` | `(count/0)*100` → Infinity/NaN | Zero-guard: `flockCount > 0 ? ... : 0.0` | `mortality_regression_test.dart` (3 tests) | ✅ PASS |
| P2-01 | Offline creds survive logout | `packages/data/.../auth_repository_impl.dart` | `logout()` clears session only | `logout()` also clears `offline_phone`, `offline_pin_hash`, `offline_user_json`, `offline_farm_id` | Unit test required | NOT VERIFIED |
| P2-07 | Chinese text in onboarding | `apps/mobile/.../new_flock_wizard_screen.dart`, `old_flock_wizard_screen.dart` | `基本信息` (Chinese) | `البيانات الأساسية` (Arabic) | Visual inspection | ✅ PASS (text replacement verified) |
| P2-12 | `flock.productionRate` formula incorrect (1/currentCount * 100) | `packages/core/lib/src/models/flock_model.dart` | `double get productionRate => currentCount == 0 ? 0 : (1 / currentCount) * 100;` | Property removed; correct calculation via `FarmAnalytics.productionRate(eggs:, birdCount:)` / `avgProductionRate(...)` | `dart analyze` + all core tests pass | ✅ PASS |
| P2-13 | Mortality thresholds inconsistent (1.0% vs 0.10%/0.20%) | `packages/core/lib/src/usecases/save_mortality_usecase.dart` | `mortalityPercentage > 1.0` hardcoded | `FarmAnalytics.dailyMortalityRate(days: 1)` + `FarmAnalytics.mortalityLevel(...)` | `mortality_regression_test.dart` (8 tests) | ✅ PASS |

## Summary

- **Total fixes applied:** 14
- **Verified by automated tests:** 6 (P0-003: 4 tests, P1-010: 5 tests, P1-011: 3 tests, P2-13: 3 tests)
- **Requires staging verification:** 5 (P0-001, P0-002, P0-004, P0-005, P1-008)
- **Requires widget/integration test:** 2 (P1-007, P1-009)
- **Visual/manual verification:** 1 (P2-07)
- **Unit test needed:** 1 (P2-01)

---

## PHASE 4 (الجزء 1) — 2026-12-09

> نفّذت داخل `E:\madjana` بلا اختبارات `4a`/`4r`/`4w` وبلا أي رفع إلى Supabase.
> **لم يُشغَّل `flutter analyze` ولا `flutter test`** — SDK غير مثبَّت على الجهاز
> (لا `flutter` ولا `dart` ولا `git` على PATH). كل ما يلي مُتحقَّق منه بالقراءة
> والتفتيش الساكن (تطابق الأقواس، فحص الاستيرادات، إعادة تمثيل قواعد الاختبار
> `static_catch_rules_test.dart`)، لا بتنفيذ.

| ID | Blocker | File Changed | Before | After | Test | Result |
|----|---------|-------------|--------|-------|------|--------|
| P2-06 | `autoSyncProvider` wired but never consumed | `apps/mobile/.../settings/providers/auto_sync_provider.dart`, `sync/providers/sync_provider.dart`, `settings/presentation/settings_screen.dart` | مزوّدان لحقيقة واحدة: المزوّد يقرأ/يكتب `auto_sync_enabled` بنفسه، والمحرك يحتفظ بحقل داخلي ⇒ التعطيل لا يوقف المؤقت | `autoSyncProvider` صار `Provider<bool>` مشتقاً من `SyncState.autoSyncEnabled` (قراءة فقط)؛ الكتابة عبر `SyncNotifier.setAutoSync()` وحدها (تحفظ + تشغّل/توقف المؤقت + تُظهر فشل الحفظ في `lastError`) | فحص ساكن: لا كاتب ثانٍ للمفتاح | NOT VERIFIED (no SDK) |
| P2-17 | Reports screen swallows all errors — spinner stuck forever | `apps/desktop/.../reports/presentation/reports_screen.dart`, `apps/mobile/.../reports/presentation/reports_screen.dart` | `_load()` في desktop بلا `try` ⇒ أي استثناء يترك `_loading == true` أبداً؛ mobile يبتلع السبب | desktop: `try/catch` + `_loadError` + بانر أحمر مع زر «إعادة المحاولة»؛ mobile: `debugPrint` + SnackBar + إطفاء التحميل | فحص ساكن | NOT VERIFIED (no SDK) |
| م4-01 | صيغ الحساب مكرّرة بين شاشات وأماكن | `packages/core/.../utils/farm_analytics.dart` (مصدر وحيد) + 9 مواضع مستهلكة | كل شاشة تعيد كتابة معدل الإنتاج/النفوق التراكمي/مخزون البيض/تكلفة البيضة | كلها تُفوَّض إلى `FarmAnalytics`؛ `FarmAnalytics.percentOf`/`percentChange`/`eggInventory`/`costPerEgg` تُستدعى من مكان واحد | `report_mode_test.dart`, `profitability_revenue_merge_test.dart`, `flock_cost_calculator_test.dart` (قائمة، لم تُشغَّل) | NOT VERIFIED (no SDK) |
| م4-02 | سعر البيضة مُصفَّر ⇒ ربحية القطيع صفر | `packages/core/.../services/phase1_analytics.dart` (`EggPrice`), `apps/desktop/lib/core/analytics_providers.dart` (`eggPriceProvider`), `analytics_hub_screen.dart` | `pricePerEgg: 0` في الشاشتين ⇒ إيراد وهامش صفر | `EggPrice.calculate` يشتق السعر من فواتير التخريج الفعلية (أقصى `totalDue` لكل `dispatchId`) ويُستخدم فقط عند غياب فواتير القطيع (`revenueIsEstimated`) | لا اختبار | NOT VERIFIED (no SDK) |
| م4-03 | تكلفة الدواء غير محسوبة في تكلفة البيضة | `apps/desktop/lib/core/analytics_providers.dart` | `costPerEggProvider` و`flockPerformanceProvider` لا يقرآن `medicationRepository` | كلاهما يجلب الأدوية ويضيف تكلفتها الفعلية | لا اختبار | NOT VERIFIED (no SDK) |
| م4-04 | أرصدة التجهيز المجمّعة تُوزَّع على أيام بلا دليل | `packages/core/.../services/opening_balance_audit.dart` (جديد), `packages/core/.../models/opening_balance_model.dart`, `packages/data/.../local_database.dart` (v33), `opening_balance_dao.dart`, `supabase_opening_balance_datasource.dart`, `old_flock_wizard_screen.dart`, `dashboard_screen.dart`, `reports_screen.dart` (both apps) | رصيد قديم بلا تواريخ يُنسب ليوم الإنشاء | `isAggregated`/`asOfDate` محليّان فقط (لا يُرسلان للخادم)؛ `OpeningBalanceTotals.sum` يحترم وضع التقرير، ويُظهر تحذيراً صريحاً «لا تُوزَّع على أيام» | لا اختبار | NOT VERIFIED (no SDK) |
| م4-05 | فشل الكتابة الصامت (debugPrint وحده) | `packages/core/.../errors/operation_failure.dart` (جديد), `failure_listener.dart` (both apps), 11 ملف repository | المستخدم لا يرى أن الحفظ ذهب محلياً فقط أو أن الحذف لم يصل | `OperationFailure` + `FailureReporter.instance.report()` (لا يرمي أبداً) + `FailureListener` يُظهر SnackBar عربياً (كهرماني عند الحفظ المحلي) و`debugPrint` يبقى في مكانه | `repositories_impl_rest_test.dart` يُثبِّت أن الكتابة offline لا ترمي | NOT VERIFIED (no SDK) |
| م4-06 | `_FarmDetailView` يُخفي فشل التحميل | `apps/desktop/.../system_admin_shell.dart` | `catch` يكتفي بـ`debugPrint` ⇒ بطاقات فارغة بلا سبب | `_loadError` + بانر أحمر داخل الشاشة مع زر إعادة محاولة | لا اختبار | NOT VERIFIED (no SDK) |

### ما لم يُنفَّذ في الجزء 1 (مقصود)

- **لم تُشغَّل** `flutter analyze` / `flutter test` على `packages/core`, `packages/data`,
  `apps/desktop`, `apps/mobile` — SDK غائب. لا يُدَّعى نجاحها.
- **لم تُلمس** `supabase/tests/*` (ومنها `4a`, `4r`, `4w`) ولا `run_all.py`، ولم تُرفع أي
  migration إلى Supabase. `kSyncContractVersion` لم يُرفع (بقي 1)؛ التغيير الوحيد في
  `_dbVersion` المحلي (32 → 33).
- **لم تُحوَّل** مسارات القراءة الاحتياطية إلى `throw`، ولم تُمسّ `auth_repository_impl`
  ولا `sync_repository_impl` ولا `user_admin_repository_impl` (تحقّق أنها ترمي أصلاً).
- **لم يُبلَّغ عن** رفض مزامنة السجلات المعلّقة: التقارير تُغطّي كتابات المستخدم المباشرة
  فقط؛ وإلا لغرق المستخدم بإشعارات لا فعل له فيها.

