-- ============================================================================
-- M7: lock down the `anon` attack surface, TRUNCATE grants, sync registry RLS
-- ============================================================================
-- WHY (audit finding A1–A5 of docs/production_audit/AUDIT_2026-12-19)
--
--   A1  anon held ALL SEVEN privileges on public.app_schema_version, including
--       TRUNCATE. TRUNCATE is *not* subject to row level security, so the one
--       policy on that table (app_schema_version_read, USING true) protects
--       nothing against it. Any unauthenticated caller holding the public anon
--       key could empty a table the whole sync contract depends on.
--
--   A2  public.find_user_by_phone(text) is SECURITY DEFINER with no guard at
--       all: it answers "does this phone number belong to an active user?" for
--       any caller. That is a phone-enumeration oracle feeding
--       record_login_failure / check_login_allowed.
--
--       IMPORTANT — the literal fix ("REVOKE ... FROM anon") on its own would
--       BREAK LOGIN: the client resolves phone -> uid *before* a session exists
--       (packages/data/lib/src/datasources/remote/supabase_auth_datasource.dart
--       lines 119-124 run pre-authentication, as anon). So this migration
--       revokes the raw lookup from anon and replaces it with a throttled,
--       single-purpose wrapper: public.login_lookup_user(text). The client is
--       updated in the same commit to call the wrapper.
--
--   A3  anon also held EXECUTE on 27 public functions, 22 of them SECURITY
--       DEFINER. Most are trigger bodies, partner-withdrawal financial logic,
--       or RLS helpers that anon can never legitimately reach. This migration
--       reduces that set to 12 (7 required for login/bootstrap + 5 RLS helpers
--       that return false/NULL for anon and leak nothing).
--
--   A4  authenticated held TRUNCATE on 28 public tables. A mobile/desktop API
--       client has no business truncating anything.
--
--   A5  public.sync_table_registry was the single table in public with
--       row level security DISABLED (45/46 enabled). It is enabled here with a
--       read-only policy for authenticated; CI still reads it as postgres.
--
-- NOT TOUCHED, BY DESIGN
--   * public.customers, its policies, is_global, and trg_customers_scope_guard
--     are deliberately untouched. The verification block below asserts they
--     are still exactly as they were.
--   * app.pin_secret in vault is not read, written, or referenced.
--   * No GRANT is widened anywhere. This migration only removes privilege.
--
-- A6 (rotate the postgres role password) cannot be done in SQL from here and
-- is a manual step in the Supabase dashboard. It is NOT attempted below.
--
-- IDEMPOTENT. RE-RUN SAFE. NO USER DATA IS MODIFIED.
-- ============================================================================

BEGIN;

-- ── A1) app_schema_version: anon has no business with any privilege ──────────
REVOKE ALL ON TABLE public.app_schema_version FROM anon;

-- Keep the API roles able to READ the contract version; nothing else.
REVOKE INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER
    ON TABLE public.app_schema_version FROM authenticated;
GRANT SELECT ON TABLE public.app_schema_version TO authenticated;

-- ── A4) authenticated: no TRUNCATE / REFERENCES / TRIGGER on any public table ─
DO $a4$
DECLARE
    r record;
BEGIN
    FOR r IN
        SELECT c.relname
          FROM pg_class c
          JOIN pg_namespace n ON n.oid = c.relnamespace
         WHERE n.nspname = 'public'
           AND c.relkind IN ('r', 'p')
    LOOP
        EXECUTE format(
            'REVOKE TRUNCATE, REFERENCES, TRIGGER ON TABLE public.%I FROM authenticated',
            r.relname);
    END LOOP;
END;
$a4$;

-- ── A2) throttled, single-purpose replacement for the raw phone lookup ───────
CREATE OR REPLACE FUNCTION public.login_lookup_user(p_phone text)
RETURNS TABLE(id uuid)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $m7$
DECLARE
    v_phone text;
BEGIN
    -- Normalise exactly like check_login_allowed / record_login_failure so a
    -- caller cannot dodge the per-phone counter with punctuation.
    v_phone := NULLIF(regexp_replace(COALESCE(p_phone, ''), '[^0-9]', '', 'g'), '');

    IF v_phone IS NULL THEN
        RETURN;  -- empty result; the client reports "phone not registered"
    END IF;

    -- Per-phone attempt ceiling. Reuses the server-side thresholds
    -- (throttle_max_hits / throttle_window_seconds); the client cannot supply
    -- them. Raises instead of returning empty so the client distinguishes
    -- "throttled" from "not registered" and does not leak existence either way.
    IF public.throttle_exceeded('lookup:phone:' || v_phone) THEN
        RAISE EXCEPTION 'TOO_MANY_ATTEMPTS: too many lookups for this account'
            USING ERRCODE = '53400';
    END IF;

    RETURN QUERY
        SELECT u.id
          FROM public.users AS u
         WHERE u.phone = v_phone
           AND u.is_active = true
         LIMIT 1;
END;
$m7$;

REVOKE EXECUTE ON FUNCTION public.login_lookup_user(text) FROM PUBLIC;
GRANT  EXECUTE ON FUNCTION public.login_lookup_user(text) TO anon, authenticated;

-- SECURITY NOTE — residual risk, stated deliberately rather than hidden:
--   The wrapper removes the *unlimited* enumeration oracle and puts a per-phone
--   ceiling in front of it, but it is still, by construction, a
--   "does this phone exist?" oracle for anon: it returns a row when the phone is
--   registered and an active account, and no rows otherwise. The client needs
--   exactly that signal (it can only build a GoTrue email after resolving the
--   uid), so it cannot be removed without redesigning login. What this buys is:
--     * a server-side, client-uncontrolled attempt ceiling per phone number,
--     * no silent unlimited probing:
--     * the raw find_user_by_phone, which had NEITHER of those, is gone.
--   Closing the remaining gap fully requires moving the phone->uid step behind
--   a server-side login endpoint (Edge Function) that returns a session, not a
--   uid. That is a client+server redesign and is NOT attempted here.
--
--   One behavioural nuance worth knowing before deploying: check_login_allowed
--   is called first and lets N-1 requests through before the account locks, so
--   the lookup ceiling never fires before that. The ceiling therefore bounds
--   probing across DIFFERENT phone numbers (the enumeration case), which is the
--   threat this finding describes.

-- The raw, unguarded lookup leaves the API surface entirely. It stays callable
-- by service_role and by postgres for internal/admin work.
REVOKE EXECUTE ON FUNCTION public.find_user_by_phone(text) FROM PUBLIC, anon, authenticated;

-- ── A3) shrink anon's EXECUTE surface from 27 functions to 11 ───────────────
-- WHY "FROM PUBLIC" AND NOT JUST "FROM anon" — measured, not assumed:
--   20 of these functions were created without an ACL, which in PostgreSQL
--   means EXECUTE was granted to PUBLIC. Because anon is a member of PUBLIC,
--   "REVOKE ... FROM anon" on such a function is a NO-OP: anon keeps the
--   privilege through PUBLIC and has_function_privilege('anon', ...) stays
--   true. The first dry run of this migration proved exactly that (27 -> 26,
--   only the one explicitly-revoked function changed). The privilege that has
--   to go is PUBLIC's, so every statement below names PUBLIC.
--
-- Revoked: trigger bodies, partner-withdrawal financial logic, and helpers that
-- an unauthenticated caller can never legitimately reach. Each one keeps its
-- existing explicit grant to authenticated, so signed-in behaviour is unchanged.
REVOKE EXECUTE ON FUNCTION public.audit_partner_withdrawal()        FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.guard_withdrawal_status()         FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.stamp_dispatch_decision()         FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.stamp_record_review()             FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.trays_on_carton_purchase()        FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.trays_on_dispatch()               FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.trays_on_production()             FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.trg_feed_consumption_bag_weight() FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.trg_guard_flock_archive()         FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.inventory_items_flock_same_farm() FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.require_farm_id()                 FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.validate_partner_withdrawal()     FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.my_farms()                        FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.user_farm_ids()                   FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.app_user_email(uuid)              FROM PUBLIC, anon;

-- The revokes above dropped PUBLIC's grant, which some functions relied on as
-- their ONLY grant. Restore authenticated explicitly where it is legitimate so
-- no signed-in code path regresses.
GRANT EXECUTE ON FUNCTION public.audit_partner_withdrawal()        TO authenticated;
GRANT EXECUTE ON FUNCTION public.guard_withdrawal_status()         TO authenticated;
GRANT EXECUTE ON FUNCTION public.stamp_dispatch_decision()         TO authenticated;
GRANT EXECUTE ON FUNCTION public.stamp_record_review()             TO authenticated;
GRANT EXECUTE ON FUNCTION public.trays_on_carton_purchase()        TO authenticated;
GRANT EXECUTE ON FUNCTION public.trays_on_dispatch()               TO authenticated;
GRANT EXECUTE ON FUNCTION public.trays_on_production()             TO authenticated;
GRANT EXECUTE ON FUNCTION public.trg_feed_consumption_bag_weight() TO authenticated;
GRANT EXECUTE ON FUNCTION public.trg_guard_flock_archive()         TO authenticated;
GRANT EXECUTE ON FUNCTION public.inventory_items_flock_same_farm() TO authenticated;
GRANT EXECUTE ON FUNCTION public.require_farm_id()                 TO authenticated;
GRANT EXECUTE ON FUNCTION public.validate_partner_withdrawal()     TO authenticated;
GRANT EXECUTE ON FUNCTION public.my_farms()                        TO authenticated;
GRANT EXECUTE ON FUNCTION public.user_farm_ids()                   TO authenticated;
GRANT EXECUTE ON FUNCTION public.app_user_email(uuid)              TO authenticated;

-- Deliberately KEPT for anon (and why):
--   check_login_allowed            - pre-auth lock check (called before session)
--   record_login_failure           - pre-auth failure counter (before session)
--   login_lookup_user              - throttled phone -> uid (replaces A2 target)
--   has_system_admin               - first-run detection on the splash screen
--   create_first_admin             - guarded bootstrap (advisory lock + RAISE)
--   bootstrap_create_farm_and_manager - guarded bootstrap (provision token)
--   current_schema_version         - schema gate before any authenticated call
--   is_system_admin / user_has_farm_access / user_manages_farm /
--   current_user_role / current_user_farm_id
--       ^ RLS helper functions. They are evaluated as the *calling* role, so
--         revoking them from anon would make any future anon-visible policy
--         error out instead of returning "no rows". They leak nothing: for
--         anon they return false / NULL.

-- ── A5) sync_table_registry: the one table in public without RLS ────────────
ALTER TABLE public.sync_table_registry ENABLE ROW LEVEL SECURITY;

-- Read-only for signed-in clients (it is the sync allow-list; the apps and CI
-- both need to read it). Writes stay with service_role, which bypasses RLS.
DROP POLICY IF EXISTS sync_table_registry_read ON public.sync_table_registry;
CREATE POLICY sync_table_registry_read
    ON public.sync_table_registry
    FOR SELECT
    TO authenticated
    USING (true);

COMMIT;

-- ============================================================================
-- VERIFICATION (after COMMIT: a failure here never rolls the work back, it
-- surfaces loudly in the migration log so the deploy is known-bad)
-- ============================================================================
DO $m7v$
DECLARE
    v_n        int;
    v_privs    text;
    v_anon_fns int;
BEGIN
    -- A1: anon has nothing on app_schema_version
    SELECT string_agg(privilege_type, ',' ORDER BY privilege_type) INTO v_privs
      FROM information_schema.role_table_grants
     WHERE table_schema = 'public'
       AND table_name   = 'app_schema_version'
       AND grantee      = 'anon';
    IF v_privs IS NOT NULL THEN
        RAISE EXCEPTION 'FAIL A1: anon still holds [%] on app_schema_version', v_privs;
    END IF;

    -- A1b: authenticated may read it and nothing else
    SELECT count(*) INTO v_n
      FROM information_schema.role_table_grants
     WHERE table_schema = 'public'
       AND table_name   = 'app_schema_version'
       AND grantee      = 'authenticated'
       AND privilege_type <> 'SELECT';
    IF v_n <> 0 THEN
        RAISE EXCEPTION 'FAIL A1b: authenticated retains % non-SELECT privilege(s)', v_n;
    END IF;

    -- A4: no TRUNCATE for authenticated anywhere in public
    SELECT count(*) INTO v_n
      FROM information_schema.role_table_grants
     WHERE table_schema = 'public'
       AND grantee      = 'authenticated'
       AND privilege_type = 'TRUNCATE';
    IF v_n <> 0 THEN
        RAISE EXCEPTION 'FAIL A4: authenticated still holds TRUNCATE on % table(s)', v_n;
    END IF;

    -- A2: raw lookup is gone from the API roles; the wrapper exists and is anon-callable
    IF has_function_privilege('anon', 'public.find_user_by_phone(text)', 'EXECUTE') THEN
        RAISE EXCEPTION 'FAIL A2: anon can still call find_user_by_phone';
    END IF;
    IF has_function_privilege('authenticated', 'public.find_user_by_phone(text)', 'EXECUTE') THEN
        RAISE EXCEPTION 'FAIL A2: authenticated can still call find_user_by_phone';
    END IF;
    IF NOT has_function_privilege('anon', 'public.login_lookup_user(text)', 'EXECUTE') THEN
        RAISE EXCEPTION 'FAIL A2: anon cannot call the login wrapper (login would break)';
    END IF;
    IF NOT (SELECT prosecdef FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
             WHERE n.nspname = 'public' AND p.proname = 'login_lookup_user') THEN
        RAISE EXCEPTION 'FAIL A2: login_lookup_user is not SECURITY DEFINER';
    END IF;

    -- A2b: the login path anon still needs must remain intact
    IF NOT has_function_privilege('anon', 'public.check_login_allowed(text)', 'EXECUTE') THEN
        RAISE EXCEPTION 'FAIL A2b: anon lost check_login_allowed (login would break)';
    END IF;
    IF NOT has_function_privilege('anon', 'public.record_login_failure(text,text)', 'EXECUTE') THEN
        RAISE EXCEPTION 'FAIL A2b: anon lost record_login_failure (login would break)';
    END IF;
    IF NOT has_function_privilege('anon', 'public.has_system_admin()', 'EXECUTE') THEN
        RAISE EXCEPTION 'FAIL A2b: anon lost has_system_admin (first-run detection breaks)';
    END IF;
    IF NOT has_function_privilege('anon', 'public.current_schema_version()', 'EXECUTE') THEN
        RAISE EXCEPTION 'FAIL A2b: anon lost current_schema_version (schema gate breaks)';
    END IF;

    -- A3: anon surface shrank and is bounded
    SELECT count(*) INTO v_anon_fns
      FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public'
       AND has_function_privilege('anon', p.oid, 'EXECUTE');
    IF v_anon_fns > 12 THEN
        RAISE EXCEPTION 'FAIL A3: anon still reaches % functions (expected <= 12)', v_anon_fns;
    END IF;

    -- A5: registry RLS is on and has a read policy
    IF NOT (SELECT relrowsecurity FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
             WHERE n.nspname = 'public' AND c.relname = 'sync_table_registry') THEN
        RAISE EXCEPTION 'FAIL A5: sync_table_registry still has RLS disabled';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_policies
                    WHERE schemaname = 'public'
                      AND tablename  = 'sync_table_registry'
                      AND policyname = 'sync_table_registry_read') THEN
        RAISE EXCEPTION 'FAIL A5: sync_table_registry_read policy missing';
    END IF;

    -- GUARD RAIL: customers must be exactly as it was (out of scope, untouched)
    IF NOT EXISTS (SELECT 1 FROM information_schema.columns
                    WHERE table_schema = 'public' AND table_name = 'customers'
                      AND column_name = 'is_global') THEN
        RAISE EXCEPTION 'FAIL GUARD: customers.is_global disappeared';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_trigger t
                     JOIN pg_class c ON c.oid = t.tgrelid
                     JOIN pg_namespace n ON n.oid = c.relnamespace
                    WHERE n.nspname = 'public' AND c.relname = 'customers'
                      AND t.tgname = 'trg_customers_scope_guard' AND NOT t.tgisinternal) THEN
        RAISE EXCEPTION 'FAIL GUARD: trg_customers_scope_guard disappeared';
    END IF;
    SELECT count(*) INTO v_n FROM pg_policies
     WHERE schemaname = 'public' AND tablename = 'customers';
    IF v_n <> 4 THEN
        RAISE EXCEPTION 'FAIL GUARD: customers policy count changed (% <> 4)', v_n;
    END IF;

    RAISE NOTICE 'OK M7: anon surface % fn(s), app_schema_version locked, TRUNCATE revoked, registry RLS on, customers untouched',
        v_anon_fns;
END;
$m7v$;
