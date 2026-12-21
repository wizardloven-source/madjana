# مراجعة ترحيل إصلاح `customers.total_debt` — تقرير قراءة فقط

**الملف المراجَع:** `docs/production_audit/proposed_migrations/20261221000000_fix_customer_debt_guard_AND_formula.sql` (176 سطراً، مُلتزم في `2c6ba73`)
**المراجعة:** قراءة ساكنة مقابل المخطط والكود. **لم يُطبَّق شيء على أي قاعدة بيانات.**
**التاريخ:** 2026-12-21

---

## الحكم

> **جاهز للتطبيق اليدوي بعد نسخة احتياطية — بشرطين مُلزِمين** (أحدهما ليس في الملف ويجب أن يُضاف قبله).

| # | البند | الحكم |
|---|---|---|
| **B1** | الحارس `guard_customers_total_debt()` | ✅ **صحيح** — يُغلق الثقب فعلاً |
| **B2** | معادلة `recalc_customer_debt()` | ✅ **صحيح** ومطابق للمرجع في Dart |
| **البنية** | `BEGIN/COMMIT`، `SECURITY DEFINER`، التراجع | ✅ سليم، مع ملاحظتان |
| **البند 3** | التصحيح الجماعي للأرصدة | ⚠️ **يحتاج شرطاً مسبقاً** (انظر الشرط 2) |

---

## 1. [B1] الحارس — مؤكَّد بالدليل

**العيب الحالي** (`UNIFIED_schema.sql:1217-1230`):

```sql
IF current_setting('app.allow_debt_update', true) IS NULL THEN
    NEW.total_debt := OLD.total_debt;
END IF;
```

`recalc_customer_debt()` يترك القيمة `'off'` عند `:1262`، و`'off'` **ليست** `NULL` ⇒ بعد أول إعادة حساب يبقى الحارس **معطَّلاً لبقية المعاملة**، وأي كتابة على `total_debt` تمرّ بلا اعتراض. الثقب حقيقي.

**الإصلاح المقترح** (`:42`): `IF COALESCE(current_setting(...), '') <> 'on'` — يقبل `'on'` وحدها، و`'off'` و`''` و`NULL` كلها مُقفِلة. ✅ صحيح.

**دلالة `set_config(..., true)`:** المعامل `true` = نطاق `LOCAL` للمعاملة، فهو يُصفَّر تلقائياً عند `COMMIT/ROLLBACK` — وهذا سبب إضافي لعدم بقاء أثر بعد المعاملة. لا مشكلة.

**أثر جانبي مقبول:** `recalc_customer_debt` هو **الكاتب الوحيد** لـ`total_debt` على الخادم (تحقّقت من كل `SET total_debt` في `packages/` و`apps/` و`supabase/`)، وهو يضبط `'on'` صراحةً قبل الكتابة ⇒ لن يُقفَل على نفسه.

**أثر جانبي على المزامنة — غير مُشكِل:** `CustomerDao` (المحلي) يحفظ `total_debt` في SQLite، لكن **حِزمة المزامنة تُسقطه عمداً** (`customer_dao.dart:39-44` للإدراج و`:144-149` للتحديث تُرسل `name/phone/notes/is_global` فقط)، ويؤكّده اختبار قائم: `daos_rest_test.dart:68` يشترط `payload.containsKey('total_debt') == false`. ⇒ تشديد الحارس **لا يكسر المزامنة**.

---

## 2. [B2] المعادلة — مؤكَّدة ومطابقة للمرجع

**العيب الحالي** (`:1254-1258`): `SUM(total_due - amount_paid)` على كل صفوف الدفع. و`total_due` **مكرَّر** في كل صف قسط (كل قسط يحمل قيمة الفاتورة كاملة، والتمييز بينهما في `amount_paid`) ⇒ فاتورة مليون على 3 أقساط تُخزَّن 3 ملايين. تأكيد بنيوي: قيد `CHECK (amount_paid <= total_due)` في `:314` — أي أن `total_due` لكل قسط هو سقف الفاتورة لا حصته، وهو ما يجعل `MAX` هو الصحيح.

**الإصلاح المقترح** (`:73-96`): `GROUP BY p.dispatch_id` مع `MAX(p.total_due) - SUM(p.amount_paid)`، وفرع `dispatch_id IS NULL` صفاً بصفاً، و`WHERE t.due > 0`. ✅ صحيح.

**مطابق للمرجع في Dart** — `packages/core/lib/src/services/phase1_analytics.dart:878-888`:

```dart
for (final e in invoiceByDispatch.entries) {
  final due = e.value - (paidByDispatch[e.key] ?? 0);   // MAX(totalDue) - Σ amountPaid
  if (due > 0) outstanding += due;
}
for (final p in custPayments.where((p) => p.dispatchId == null)) {
  final due = p.totalDue - p.amountPaid;                 // صفاً بصفاً
  if (due > 0) outstanding += due;
}
```

المعادلة SQL تكرار أمين للمنطق. أثرها: الأرقام المخزَّنة ستطابق ما تعرضه الشاشات، فيختفي فرق «المخزَّن مقابل المحسوب».

**ملاحظة توافق حسّاسة (ليست خطأً):** في Dart، `totalSales` لصفوف بلا `dispatch_id` يجمع `p.totalDue` **بلا شرط** (`:846`)، لكن المستحق يجمع الصف **فقط إن كان `due > 0`** (`:886-887`). المعادلة SQL تُسقط الصفوف ذات `due ≤ 0` من المستحق — وهو **مطابق** لسلوك Dart في المستحق. لا انحراف.

---

## 3. التحقق النحوي والبنيوي

| الفحص | النتيجة |
|---|---|
| أعمدة `payments` المستخدمة (`customer_id`, `dispatch_id`, `total_due`, `amount_paid`, `deleted_at`) | ✅ كلها موجودة (`UNIFIED_schema.sql:293-315`) |
| `customers.total_debt` نوعه `NUMERIC(12,2)` | ✅ (`:136`) — `SUM`/`MAX` متوافقان |
| `UNION ALL` + `GROUP BY` + alias `t` ثم `WHERE t.due > 0` | ✅ صحيح نحوياً؛ الفلتر على الغلاف يعمل للفرعين |
| `HAVING` في فرع `dispatch_id IS NULL` | ✅ صحيح (لا `GROUP BY` ⇒ مجمَّع واحد، `HAVING` صالح) |
| `SECURITY DEFINER SET search_path = public, pg_temp` | ✅ محفوظ كما في الأصل (`:105` مقابل `:1265`) |
| `PERFORM` ← `SELECT` في السياق الخارجي (`:115`, `:141`) | ✅ صحيح — `PERFORM` صالحة داخل PL/pgSQL فقط |
| `RETURN COALESCE(NEW, OLD)` | ✅ يحفظ سلوك الأصل لكل أنواع `TG_OP` |

---

## 4. الشرطان المُقفِلان للتطبيق

### الشرط 1 — النسخ الاحتياطي (مذكور في الملف)

إلزامي: `pg_dump` كامل قبل التنفيذ، مع تركيز على `customers` و`payments`.

### الشرط 2 — 🔴 يجب إضافة مُشغِّل الحارس إلى البند 3 (غير مذكور في الملف)

**المشكلة:** ملف الترحيل يفترض ضمنياً أن الحارس يُقفل بمجرّد `set_config('off')`، لكن البند 3 (`:117-139`) هو `UPDATE public.customers` **جماعي**. في `UNIFIED_schema.sql` الحارس مُعرَّف على `BEFORE UPDATE ON customers` (`:1227-1230`) ⇒ البند 3 **يمرّ عبر الحارس** وهو يعمل بـ`'on'` صراحةً (`:115`) ⇒ ✅ **يمرّ سليماً**.

**لكن** في النسخة المنشورة فعلياً (`supabase/schema_production.sql:3989-3992`) يوجد مُشغِّل **ثانٍ** على نفس الجدول:

```sql
CREATE TRIGGER trg_customers_scope_guard
    BEFORE INSERT OR UPDATE ON customers      -- ← UPDATE أيضاً، لا INSERT فقط!
    FOR EACH ROW EXECUTE FUNCTION public.customers_scope_guard();
```

بينما `UNIFIED_schema.sql:157` يعرّفه على `BEFORE INSERT` **فقط**، و`init.sql:169` و`init.sql:5071` كذلك. أي **تباعد بين الملفات**: النسخة المنشورة (التي أنشأها `UPGRADE_global_customers_across_farms.sql:510`) تعمل على UPDATE، والمخطط الموحَّد لا يعرض ذلك.

**الأثر على البند 3:** الدالة المنشورة (`schema_production.sql:3975-3987`) تبدأ بـ:

```sql
v_is_privileged boolean :=
    auth.uid() IS NULL
    OR COALESCE(current_user_role() IN ('manager', 'system_admin'), false);
```

- **تنفيذ من محرر SQL كمستخدم `postgres`** ⇒ `auth.uid() IS NULL` ⇒ `v_is_privileged = true` ⇒ الفرع `ELSIF NOT v_is_privileged` **لا يُنفَّذ** ⇒ `is_global` لا يُمسّ. ✅ آمن.
- **تنفيذ عبر اتصال PostgREST/التطبيق بهوية مستخدم** ⇒ `auth.uid()` قد لا يكون `NULL`؛ لو كان المستخدم عاملاً (worker) فإن `ELSIF NOT v_is_privileged` يُنفَّذ ويضبط `NEW.is_global := OLD.is_global` — وهو **بلا أثر عملي** لأن القيمة لم تتغيّر. ✅ آمن أيضاً.

**⇒ الإجراء الإلزامي:** الترحيل **يجب أن يُنفَّذ كمستخدم `postgres` من محرر SQL**، لا من اتصال تطبيق. هذا **غير مكتوب في الملف** ويجب إضافته إلى الترويسة، لأنه يحدد نجاح البند 3 وحده. لا حاجة لتعديل كود SQL.

**الشرط 2 (مُعاد صياغته):** أضف إلى ترويسة الملف سطراً صريحاً:
> «نُفِّذ هذا الترحيل كمستخدم `postgres` من محرر SQL. البند 3 يُحدِّث كل صفوف `customers`، وفي النسخة المنشورة يعمل `trg_customers_scope_guard` على UPDATE أيضاً؛ التنفيذ بهوية مستخدم تطبيق غير إداري معرَّض لتقييد غير مقصود.»

**سبب إضافي مهم:** `20261005000000` طبّق `FORCE ROW LEVEL SECURITY` على 6 جداول (`:247-250`)، لكن **`customers` ليس منها** ⇒ لا تصفية RLS على البند 3 عندما يكون المالك هو المنفِّذ. ✅ يقلّل الخطر أكثر.

---

## 5. ⚠️ تنبيه: نسخ أخرى من الدوال تحمل B2 المعطوب

الترحيل المقترح يُصلح **`UNIFIED_schema.sql` فقط** (هو مصدر التعريف التسلسلي). النسخ التالية **ستبقى معطوبة** ما لم تُحدَّث يدوياً، وهي **خارج نطاق الترحيل المقترح عمداً**:

| الملف | الأسطر | الحالة |
|---|---|---|
| `supabase/migrations/UPGRADE_fix_recalc_customer_debt.sql` | `:30-34` | ❌ **يحمل B2 المعطوب** (`SUM(total_due - amount_paid)` بلا `GROUP BY`). ملف إضافي بلا طابع زمني، ولا يُطبَّق تلقائياً — لكن لو شغّله أحد بعد الترحيل **سيعيد العيب** |
| `supabase/init.sql` | `:1268` | ❌ يحمل B2 المعطوب (نسخة بناء أولي) |
| `supabase/schema_production.sql` | `:1267` و`:4026` | ❌ يحمل B2 المعطوب مرتين |

**الأثر العملي:** لا أثر على قاعدة بيانات قائمة (هذه ملفات مصدر لا ترحيلات مؤرَّخة). **لكن** أي إعادة بناء قاعدة من `init.sql` أو `schema_production.sql` **ستعيد عيب B**. التوصية: بعد نجاح الترحيل يدوياً، انقل المعادلة المصحَّحة إلى هذه الملفات الثلاثة في جولة منفصلة.

**لاحظ أيضاً:** `UPGRADE_fix_recalc_customer_debt.sql` يحتوي `'on'`/`'off'` (`:23`, `:38`) كما الترحيل المقترح ⇒ لا يخالف B1، لكنه **يخالف B2**.

---

## 6. التحقق بعد التنفيذ (الملف يوفّره في `:145-171`)

الاستعلامات الثلاثة في الذيل سليمة، مع ملاحظة على الأول:

- استعلام «المخزَّن = المحسوب» يستخدم `LEFT JOIN LATERAL ... ON t.due > 0` مع `GROUP BY c.id, c.total_debt`. صحيح، لكن `c.total_debt` في قائمة `GROUP BY` لا في `SELECT` وحده ⇒ يعمل. صفر صفوف = تطابق كامل. ✅
- الاستعلام الثاني (`UPDATE ... = 999999`) يجب أن يُنفَّذ **في معاملة ثم `ROLLBACK`**. الملف يذكره كتحقق قراءة-فقط لكنه كتابة فعلية — يجب تأكيد أنه ليس على قاعدة إنتاج حيّة، أو تنفيذه في معاملة مع تراجع.
- الاستعلام الثالث (إدراج قسط تجريبي) — داخل معاملة مع `ROLLBACK`. ✅

---

## 7. خلاصة الإجراءات المطلوبة قبل التطبيق

1. **`pg_dump`** كامل لـ`customers` و`payments`. *(مذكور)*
2. **إضافة سطر الترويسة** الذي يشترط التنفيذ كمستخدم `postgres` من محرر SQL. *(غير مذكور — يجب إضافته)*
3. تنفيذ الملف **دفعة واحدة** (يحتوي `BEGIN/COMMIT` أصلاً).
4. تشغيل استعلامات التحقق الثلاثة من الذيل، مع إجراء الثاني داخل معاملة و`ROLLBACK`.
5. **جولة منفصلة لاحقة:** نقل المعادلة المصحَّحة إلى `init.sql` و`schema_production.sql` (٣ مواضع) وإلى `UPGRADE_fix_recalc_customer_debt.sql` — وإلا فإعادة البناء تُعيد العيب.
