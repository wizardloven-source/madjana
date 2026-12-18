# تقرير المرحلة 5 — تنظيف الشجرة، التحقق، والالتزام المنضبط

**المستودع:** `E:\madjana`
**الفرع:** `hotfix/rls-financial-restore-2026-11-02`
**الالتزام الجديد:** `2ba6fef` (الأب: `befe4b6`)
**التاريخ:** 2026-12-17

---

## 1. الملخّص التنفيذي

| البند | النتيجة |
|---|---|
| الالتزام | ✅ `2ba6fefc6385452f7d0a392fc3250e64d6b197b0` |
| الملفات في الالتزام | **114** ملفاً (9055 إضافة، 1005 حذف) |
| أخطاء التحليل المانعة | **0** في الأربع حِزم |
| الاختبارات | **414** ناجحة، **0** فاشلة |
| ضجيج الأدوات في الالتزام | **صفر** |
| ملفات `supabase/` في الالتزام | **صفر** |
| المتبقي في `git status` | 42 مدخلاً، **لا يحتوي أي ملف `.dart`** |

---

## 2. ما استُعيد (ضجيج الأدوات) ولماذا

هذه الملفات تُعيد كتابتها أوامر `flutter` تلقائياً عند كل تشغيل، فليست تغييرات مقصودة:

| الملف | سبب الاستعادة | الدليل |
|---|---|---|
| `apps/mobile/analysis_options.yaml` | `flutter` يضيف `android/**` و`windows/**` عند كل تشغيل | مقارنة SHA256: المحتوى المُعاد توليده مطابق تماماً للنسخة الاحتياطية |
| `packages/data/pubspec.lock` | `pub get` يعيد توليده بفروق إصدارات (Dart SDK، `vector_math`، `matcher`، `test_api`، `clock`، `listen`) | `current == backup` بعد كل تشغيل |
| `apps/mobile/pubspec.lock` | نفسه | نفسه |
| `apps/desktop/pubspec.lock` | نفسه | نفسه |

**الترتيب المهم:** استُعيدت **بعد** انتهاء كل فحوص `analyze` و`test`، ولم يُشغَّل `flutter` بعدها إطلاقاً. لهذا بقيت الشجرة نظيفة حتى الالتزام، وأُكِّد بـ`git status` أن العدّاد عاد إلى الصفر.

> **ملاحظة صيانة:** هذا الضجيج سيعود في أول تشغيل قادم لـ`flutter`. الحلّ المستدام إمّا إضافة هذه الملفات إلى `.gitignore` أو تثبيت محتواها صراحةً — والقرار للمستخدم.

---

## 3. اكتشاف مسار وهمي: `apps/mobile/packages/**`

كان في الفهرس حذف مُرحَّل مسبقاً لثلاثة ملفات تحت مسار متداخل غير موجود فعلياً على القرص:

```
apps/mobile/packages/core/lib/src/models/farm_model.dart
apps/mobile/packages/data/lib/src/datasources/local/daos/farm_dao.dart
apps/mobile/packages/data/lib/src/datasources/local/local_database.dart
```

**التحقّق:**
- النسخ في هذا المسار **ليست** مكرّرة حرفياً للأصول: `local_database.dart` هناك ملف SQL خام بطول 304 بايت، بينما الأصل في `packages/data/` بطول 49767 بايت. وكذلك `farm_dao.dart` يستورد مساراً نسبياً معطوباً (`../dart/farm_model.dart`) وحزمة غير موجودة (`sqflite_common_arguments`).
- **لا يوجد أي مستورد** لهذه المسارات في الشيفرة (بحث في كل `lib`/`test` أعطى: NONE).
- `apps/mobile/pubspec.yaml` يعتمد `path: ../../packages/core` و`../../packages/data` فقط — أي المسار الصحيح، لا المتداخل.
- `packages/data/lib/src/datasources/local/daos/` لا يحتوي أي ملف `farm*`، فالحذف لا يُفقد أصلاً قائماً.

**النتيجة:** الحذف **مقصود وصحيح** وأُبقي في الالتزام. وقد حُذفت الشجرة الفارغة من القرص أيضاً حتى لا تبقى آثارها.

---

## 4. ما استُبعد من الالتزام صراحةً

### 4.1 غير متعلّق بالمهمة (معدَّل، لكن لا علاقة له بالمرحلة 4)
- `docs/production_audit/08_PRODUCTION_BLOCKERS.md` و`09_FIX_LOG.md`
- `supabase/functions/sync_records/index.ts`، `supabase/tests/p0_isolation_and_sync_test.sql`، `supabase/tests/revenue_sync_regression_test.sql`، `supabase/tests/run_all.py`

### 4.2 `supabase/` بالكامل
خمسة ترحيلات جديدة واختباران غير متعقّبين (بتواريخ 12-09 و12-15) — **لم تُطبَّق ولم تُلمس**، وهي خارج نطاق هذه المهمة.

### 4.3 ملفات مؤقتة/مشكوك فيها في الجذر
`DOMAIN_3_IMPLEMENTATION_SUMMARY.md`، `IMPLEMENTATION_STATUS.md`، `QA_REPORT_2026-12-17.md`، `FIX_REPORT_2026-12-17.md`، `build_desktop.bat`

### 4.4 تقارير المراحل الأخرى
كل `docs/production_audit/*` **عدا** `PHASE4_EXECUTION_REPORT_AR.md` (12 تقريراً).

### 4.5 حذف سكربتات بناء قديمة (8 ملفات)
`_build_desktop*.bat`، `_run_desktop_build.*`، `_run_mobile_build.bat`، `_test_desktop_app.bat` — حذفها كان قائماً قبل هذه المرحلة ولم أُقرّه في الالتزام.

---

## 5. نتائج التحقق (بعد التنظيف، قبل الالتزام)

| الهدف | analyze (أخطاء/تحذيرات/معلومات) | اختبارات | exit |
|---|---|---|---|
| `packages/core` | **0** / 9 / 0 | **92** — `All tests passed!` | **0** |
| `packages/data` | **0** / 0 / 45 | **289** — `All tests passed!` | **0** |
| `apps/desktop` | **0** / 0 / 127 | **13** — `All tests passed!` | **0** |
| `apps/mobile` | **0** / 0 / 92 | **20** — `All tests passed!` | **0** |
| **المجموع** | **0 خطأ مانع** | **414** | **0 للجميع** |

لا تراجع عن خط الأساس. التحذيرات التسعة في `packages/core` موجودة سابقاً، ومعلومات الـlints في التطبيقين تطابق خط الأساس.

**إصلاح إجرائي مهم:** `dart analyze` **لا يقبل** `--no-pub` (خيار خاص بـ`flutter`) ويعطي `exit 64`. استُخدم `dart analyze` مجرَّداً.

---

## 6. الالتزام

```
2ba6fef  fix(egg-production,my-day): exact duplicate check,
         mortality pending_image_path, phase-4 hardening
         114 files changed, 9055 insertions(+), 1005 deletions(-)
```

### الهوية
`git config user.name` و`user.email` **فارغان** في هذا المستودع، فكان لا بدّ من تمريرهما على أمر الالتزام فقط:

```
-c user.name='wizardloven-source' -c user.email='wizard.love.n@gmail.com'
```

القيمة مأخوذة من مؤلّف الالتزام السابق `befe4b6`، **ولم تُكتب في الإعدادات** (لا `--global` ولا `--local`). إن رغبت في هوية مختلفة فالإعداد لم يتغيّر.

### محتوى الالتزام بالأقسام

| القسم | المضمون |
|---|---|
| **طبقة البيانات** | `getExactRecord` باستعلام نقطي واعٍ بـ`section`/`section_no` بدل مسح نطاق؛ إضافة `pending_image_path` إلى `CREATE TABLE mortality` (كانت في مسار الترقية فقط، فتُنقص الأجهزة الجديدة العمود)؛ `remote_error_classifier` مع اختباراته |
| **النواة** | `unit_cost_calculator` و`opening_balance_audit` بخدماتهما و24 اختباراً؛ عقد `getExactRecord` المجرّد |
| **الموبايل** | مزوّد إنتاج البيض يُعيد `null` بدل الرمي؛ الشاشة تؤكّد «سجل هذا اليوم موجود» وتعرض «استبدال» صريحاً؛ شاشة `my_day` الجديدة مع مسار `/my-day` و`FailureListener` و`scaffoldMessengerKey`؛ `failure_listener` و`record_review_badge` |
| **الصيانة** | حذف شجرة `apps/mobile/packages/**` اليتيمة؛ فكّ تثبيت `intl` إلى `^0.20.2` في `packages/core` و`apps/desktop` لأن التثبيت الحرفي `0.20.2` كان **يمنع** حلّ اعتماديات `flutter_localizations` في Flutter 3.50.3 كلياً |

---

## 7. حالة الشجرة بعد الالتزام

`git status --porcelain --untracked-files=all` ⇒ **42 مدخلاً**، موزّعة:

| النوع | العدد | التوصيف |
|---|---|---|
| `D` (غير مُرحَّل) | 8 | سكربتات بناء قديمة حُذفت قبل المرحلة |
| `M` (غير مُرحَّل) | 6 | تقريران + أربعة ملفات `supabase/` |
| `??` | 28 | ترحيلات/اختبارات `supabase/`، تقارير مراحل أخرى، أدوات `retention` |

**تأكيد حاسم: لا يوجد أي ملف `.dart` ضمن المتبقي.** كل الشيفرة إمّا مُلتزَمة أو لم تُمسّ. سكربتات `flutter` لم تُشغَّل بعد الالتزام، فلا ضجيج عائد.

---

## 8. ما لم يُمسّ (تأكيد التوقف)

- ❌ **RLS على `customers`** — لم تُعدَّل.
- ❌ **`20261003000000_restore_customers_rls.sql`** — لم تُلمس.
- ❌ **`trg_customers_scope_guard`** — لم يُلمس.
- ❌ **سلوك `is_global`** واختباراته القديمة — لم يتغيّرا.
- ❌ **قاعدة البيانات** — لا `supabase db push`، لا `migration repair`، لا كتابة في `schema_migrations`، لا اتصال، لا طلب/تغيير كلمات مرور (`PG_env=0` مُتحقَّق).
- ❌ **أي ملف اختبار سابق** — لم يُحذف (وحُفظت اختبارات المرحلة 2 الناجحة).
- ❌ **`E:\madjana_backups\`** وما حولها — لم تُمسّ.

**المراحل 2 و3 و4 مغلقة ولم تُعَد.**

---

## 9. توصيات للمستخدم (بلا إجراء منّي)

1. **ضجيج `analysis_options.yaml`** سيعود في أول `flutter` قادم. اقترح إضافته إلى `.gitignore`.
2. **`pubspec.lock` الثلاثة** تحتاج تحديثاً **مقصوداً** ومُلتزَماً (Dart SDK `>=3.13.0-0`، `vector_math` 2.4.4، `matcher` 0.12.20، `test_api` 0.7.14، `clock` 1.1.3، `listen` 1.0.1)، لأن `pub get` يعيد توليدها بخلاف `befe4b6`.
3. **أربع رسائل `deprecated_member_use`** في ملفَّي الاختبار الجديدين (`GlobalMaterialLocalizations`/`GlobalCupertinoLocalizations`) ستتحوّل أخطاءً عند ترقية Flutter تُهجّر الواجهات.
4. **فئة العيب نفسها:** `pending_image_path` أُصلح في جدول `mortality` فقط. يستحقّ الأمر تدقيق تطابق `_onCreate` مع `_onUpgrade` في بقية جداول `local_database.dart`.
5. **`supabase/`** فيه 5 ترحيلات غير مطبَّقة واختباران فاشلان أصلاً (`customers.is_global` في `p0_isolation_and_sync_test.sql` و`revenue_sync_regression_test.sql`) — قديم وغير متعلّق بهذه المهمة.
6. **الالتزامات غير المتعقّبة في الجذر** (4 تقارير + `build_desktop.bat`) تُنظَّف أو تُهمَل حسب رغبتك.

---

## 10. الخلاصة

نُفِّذت الخطوات الأربع كاملة: تشخيص الفروقات، تنظيف الضجيج، تحقق شامل (414 اختباراً بصفر أخطاء)، ثم التزام انتقائي بمسارات محددة **دون `git add .`** وبتأكيد أن الفهرس خالٍ من أي قفل أو ملف تهيئة متولَّد أو ملف `supabase/`.

**الآن: توقّف — بانتظار توجيهك التالي.**
