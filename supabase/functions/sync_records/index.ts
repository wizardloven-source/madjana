// Edge Function: sync_records
// -----------------------------------------------
// تستقبل دفعة من السجلات المعلقة من تطبيق الموبايل
// وترفعها إلى قاعدة البيانات عبر دالة sync_records_batch.
//
// المصادقة: JWT من Supabase (تلقائياً عبر Authorization header)
// -----------------------------------------------

import { createClient } from "jsr:@supabase/supabase-js@2";

// الخادم العام للتحقق من JWT فقط (لا يُستخدم لتنفيذ RPC)
const supabaseAdmin = createClient(
  Deno.env.get("SUPABASE_URL")!,
  Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
);

// العقد الموحد بين العميل والـ Edge Function والـ SQL
type SyncOperation = "insert" | "update" | "delete";

type SyncRecord = {
  table_name: string;
  operation: SyncOperation;
  operation_id?: string | null;
  record_id: string;
  payload: Record<string, unknown> | null;
  previous_version: number | null;
  device_id?: string | null;
  // The farm the record belonged to at local creation time. It reaches
  // sync_records_batch as v_rec->>'farm_id' and is checked there against
  // user_has_farm_access. The server does NOT guess a farm: for UPDATE/DELETE
  // with no farm_id it reads the farm off the row already on the server, and
  // for INSERT with no farm_id it refuses. That refusal is what replaced the old
  // fallback to the active farm, which misfiled records under the wrong farm.
  farm_id?: string | null;
};

// قائمة المصادر المسموح بها (CORS) — تُضاف هنا الزبائن المعتمدة فقط.
//
// فارغة عن قصد، وهذا تصميم fail-closed وليس سهواً:
//   • عملاء هذا النظام تطبيقات Flutter أصلية (Android/iOS/Windows) ولا ترسل
//     ترويسة Origin إطلاقاً، فلا تحتاج أي سماح CORS.
//   • المتصفح يمنع أي Web Origin غير مدرج، وغياب الترويسة لا يمنع العملاء
//     الأصليين. لو استُخدم "*" لصار أي موقع على الإنترنت قادراً على استدعاء
//     الدالة بـ access token مسروق من متصفح الضحية.
//   • عند إضافة عميل Web لاحقاً: أضف أصله الكامل هنا (scheme + host + port)
//     بلا مسار ولا شرطة مائلة أخيرة، لأن المطابقة أدناه حرفية.
const ALLOWED_ORIGINS: string[] = [
  // "https://app.madjana.example",
];

// ═══ M-12 FIX: حدود الكمية والحجم لحماية الخادم ═══
const MAX_BATCH_RECORDS = 200; // أقصى عدد سجلات في الدفعة الواحدة
const MAX_BODY_BYTES = 1_000_000; // 1 MB كحد أقصى للحمولة الكاملة

function getCorsHeaders(req: Request) {
  const origin = req.headers.get("Origin");
  const headers: Record<string, string> = {
    "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
    "Access-Control-Allow-Methods": "POST, OPTIONS",
    "Access-Control-Max-Age": "86400",
  };
  if (origin && ALLOWED_ORIGINS.includes(origin)) {
    headers["Access-Control-Allow-Origin"] = origin;
  }
  return headers;
}

// تحقق صريح (runtime) من صحة كل سجل قبل المتابعة
function validateRecord(r: Record<string, unknown>): { ok: true; value: SyncRecord } | { ok: false; error: string } {
  const ERR = (msg: string) => ({ ok: false as const, error: msg });

  if (typeof r !== "object" || r === null) return ERR("سجل غير صالح");
  if (typeof r["table_name"] !== "string" || r["table_name"] === "") return ERR("table_name ناقص");
  const op = r["operation"];
  if (op !== "insert" && op !== "update" && op !== "delete") return ERR("operation غير صالح");
  if (typeof r["record_id"] !== "string" || r["record_id"] === "") return ERR("record_id ناقص");
  const payload = r["data"] ?? r["payload"] ?? {};
  if (payload !== null && (typeof payload !== "object" || Array.isArray(payload))) {
    return ERR("payload غير صالح");
  }
  const pv = r["previous_version"];
  if (pv !== null && pv !== undefined && typeof pv !== "number") return ERR("previous_version غير صالح");
  const dev = r["device_id"];
  if (dev !== null && dev !== undefined && typeof dev !== "string") return ERR("device_id غير صالح");

  // farm_id validation.
  //
  // It is required for INSERT, because an INSERT has no prior row to read the
  // farm from, and guessing the caller's active farm is what filed records
  // under the wrong farm. For UPDATE/DELETE the SQL reads the farm off the row
  // that already exists on the server, which is authoritative rather than a
  // guess, so older clients that omit it keep working.
  //
  // Once the server-side counter shows no more 'existing_row' resolutions,
  // this becomes mandatory for all operations.
  const fid = r["farm_id"];
  if (fid !== null && fid !== undefined && fid !== "") {
    if (typeof fid !== "string") return ERR("farm_id غير صالح");
    if (!/^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$/.test(fid)) {
      return ERR("farm_id ليس UUID صالحاً");
    }
  } else if (op === "insert") {
    return ERR("farm_id مطلوب للإضافة: لا يمكن تحديد مزرعة السجل الجديد");
  }

  return {
    ok: true,
    value: {
      table_name: r["table_name"] as string,
      operation: op as SyncOperation,
      operation_id: (r["operation_id"] as string) ?? null,
      record_id: r["record_id"] as string,
      payload: payload as Record<string, unknown> | null,
      previous_version: (pv as number | null) ?? null,
      device_id: (dev as string | null) ?? null,
      farm_id: (typeof fid === "string" && fid !== "" ? fid : null),
    },
  };
}

Deno.serve(async (req) => {
  const corsHeaders = getCorsHeaders(req);

  // CORS preflight
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  if (req.method !== "POST") {
    return new Response(
      JSON.stringify({ error: "Method not allowed" }),
      { status: 405, headers: corsHeaders },
    );
  }

  try {
    // التحقق من JWT
    const authHeader = req.headers.get("Authorization") ?? "";
    const token = authHeader.replace("Bearer ", "");

    const {
      data: { user },
      error: authError,
    } = await supabaseAdmin.auth.getUser(token);

    if (authError || !user) {
      return new Response(
        JSON.stringify({ error: "Unauthorized" }),
        { status: 401, headers: corsHeaders },
      );
    }

    // ═══ M-12 FIX: رفض الطلبات الأكبر من الحد قبل القراءة الكاملة ═══
    const contentLengthStr = req.headers.get("Content-Length");
    if (contentLengthStr) {
      const contentLength = Number(contentLengthStr);
      if (Number.isFinite(contentLength) && contentLength > MAX_BODY_BYTES) {
        return new Response(
          JSON.stringify({ error: "Payload too large (max 1MB)" }),
          { status: 413, headers: corsHeaders },
        );
      }
    }

    // إنشاء client بمفتاح المستخدم (لضمان عمل auth.uid() داخل SQL)
    const supabaseUser = createClient(
      Deno.env.get("SUPABASE_URL")!,
      Deno.env.get("SUPABASE_ANON_KEY")!,
      { global: { headers: { Authorization: authHeader } } }
    );

    const body = await req.json();
    const rawRecords = body?.records ?? [];

    if (!Array.isArray(rawRecords) || rawRecords.length === 0) {
      return new Response(
        JSON.stringify({ error: "Invalid records" }),
        { status: 400, headers: corsHeaders },
      );
    }

    // ═══ M-12 FIX: رفض الدفعات الضخمة مبكراً ═══
    if (rawRecords.length > MAX_BATCH_RECORDS) {
      return new Response(
        JSON.stringify({
          error: `Batch too large (${rawRecords.length}), max is ${MAX_BATCH_RECORDS}. اقسم الدفعة إلى أجزاء أصغر`,
        }),
        { status: 413, headers: corsHeaders },
      );
    }

    // P0/16: مصفوفة رموز الحالة الموحدة:
    //   200 — نجاح (حتى مع نجاح جزئي؛ التفاصيل لكل سجل داخل details:
    //        ok/conflict/error/skipped) — لأن عميل Flutter (functions.invoke)
    //        يقذف استثناءً على أي رد غير 2xx، فـ 207/409 سيكسر معالجة التعارض.
    //   400 — حمولة غير صالحة، 401 — توكن غير صالح/منتهي،
    //   403 — رفض صلاحيات (RLS/دور) من دالة SQL،
    //   405 — طريقة خاطئة، 500 — خطأ خادم غير متوقع.
    //
    // تمييز 403 بشكل موثوق: نعتمد على بادئة رمز خطأ منظمة تُصدّرها دالة SQL
    // (AUTHORIZATION_DENIED:) بدلاً من تحليل النص العربي الهش.
    const AUTHZ_CODE_PREFIX = "AUTHORIZATION_DENIED:";

    // رموز SQLSTATE التي تعني "رفض صلاحية" وليس "عطل خادم":
    //   42501 = insufficient_privilege — يرفعها PostgreSQL تلقائياً عند انتهاك
    //           RLS أو سحب GRANT (وهي الحالة الأكثر شيوعاً في الإنتاج).
    //   P0001 = raise_exception — كل رفض صريح داخل دوالنا.
    const AUTHZ_SQLSTATES = new Set(["42501", "P0001"]);

    /**
     * هل الخطأ رفض صلاحيات (403) أم عطل خادم (500)؟
     *
     * الاعتماد على نص الرسالة العربية وحده هش: أي تغيير في صياغة RAISE داخل
     * الدالة يجعل الرفض يُصنّف 500، فيراه العميل عطلاً عابراً ويعيد المحاولة
     * بلا داعٍ بدل معالجة الرفض. لذلك نفحص أولاً رمز الحالة إن وُجد.
     */
    function isAuthzDenied(
      message: string,
      code?: string | null,
    ): boolean {
      // 1) رمز الحالة هو الإشارة الموثوقة متى توفّر
      const sqlState = (code ?? "").trim().toUpperCase();
      if (sqlState && AUTHZ_SQLSTATES.has(sqlState)) return true;

      const msg = message ?? "";
      // 2) بادئة منظمة تُصدّرها دالة SQL
      if (msg.includes(AUTHZ_CODE_PREFIX)) return true;

      // 3) سقوط احتياطي نصي لنسخ DB قديمة لا تصدّر البادئة.
      //    لا يُحذف لضمان التوافق مع خادم لم يُحدَّث بعد.
      return [
        "غير مصرح",
        "ممنوع",
        "الحذف للمدير",
        "لا يمكن تحديد المزرعة",
        "الدور الحالي غير معروف",
        "لا ينتمي",
        "ليست من مزرعتك",
      ].some((m) => msg.includes(m));
    }

    // إزالة السجلات غير الصالحة مع توليد استجابة مفصلة لكل سجل مرفوض
    const normalized: SyncRecord[] = [];
    const rejected: { record_id: string; message: string }[] = [];
    for (const raw of rawRecords) {
      const check = validateRecord(raw as Record<string, unknown>);
      if (check.ok) {
        normalized.push(check.value);
      } else {
        rejected.push({
          record_id: (raw as Record<string, unknown>)?.["record_id"] as string ?? "",
          message: check.error,
        });
      }
    }

    if (normalized.length === 0) {
      return new Response(
        JSON.stringify({ error: "No valid records", rejected }),
        { status: 400, headers: corsHeaders },
      );
    }

    // Use the caller's own client (not the service role) so that
    // auth.uid() resolves inside sync_records_batch and RLS applies.
    // Convert to the SQL contract: the field is `data`, not `payload`.
    const rpcInput = normalized.map((r) => ({
      table_name: r.table_name,
      operation: r.operation,
      operation_id: r.operation_id,
      record_id: r.record_id,
      data: r.payload ?? {},
      previous_version: r.previous_version,
      device_id: r.device_id,
      farm_id: r.farm_id,
    }));

    // FIX: تمرير المصفوفة كقيمة JSON مباشرة (لا JSON.stringify) —
    // parameter من نوع jsonb، والنص المُسلسل يصل scalar فتكسر
    // jsonb_array_elements بـ "cannot extract elements from a scalar".
    const { data, error } = await supabaseUser.rpc("sync_records_batch", {
      p_records: rpcInput,
    });

    if (error) {
      console.error('Sync error:', error);
      // P0/16: تمييز رفض الصلاحيات (403) عن أخطاء الخادم العامة (500).
      // نمرّر error.code أيضاً لأن 42501 (انتهاك RLS) لا يحمل بادئة عربية.
      const denied = isAuthzDenied(error.message ?? "", error.code);
      return new Response(
        JSON.stringify({ error: error.message }),
        { status: denied ? 403 : 500, headers: corsHeaders },
      );
    }

    // FIX #2: التحقق من صيغة الاستجابة المتوقعة
    if (!data || typeof data !== 'object') {
      throw new Error('Invalid response from sync function');
    }

    const typedData = data as {
      affected?: number;
      skipped?: number;
      errors?: number;
      details?: Array<{
        record_id: string;
        status: 'ok' | 'conflict' | 'error' | 'skipped';
        // operation_id إلزامي في العقد: العميل يطابق به ولا يعتمد على
        // record_id وحده (تعديلات متتالية على نفس السجل لها نفس record_id).
        operation_id?: string | null;
        new_version?: number;
        server_version?: number;
        client_version?: number;
        message?: string;
      }>;
    };

    // تحويل الصيغة الجديدة إلى الصيغة القديمة للتوافق
    const details = typedData.details || [];
    const successIds = details
      .filter(d => d.status === 'ok')
      .map(d => d.record_id);
    const failedIds = details
      .filter(d => d.status === 'error')
      .map(d => d.record_id);
    const conflictIds = details
      .filter(d => d.status === 'conflict')
      .map(d => d.record_id);

    return new Response(
      JSON.stringify({
        success: true,
        affected: typedData.affected ?? 0,
        skipped: typedData.skipped ?? 0,
        errors: typedData.errors ?? 0,
        success_ids: successIds,
        failed_ids: failedIds,
        conflict_ids: conflictIds,
        details: details,
      }),
      {
        status: 200,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      },
    );
  } catch (e) {
    return new Response(
      JSON.stringify({ error: (e as Error).message ?? "Internal error" }),
      { status: 500, headers: corsHeaders },
    );
  }
});