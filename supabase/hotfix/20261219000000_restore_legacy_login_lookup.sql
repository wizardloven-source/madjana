-- ============================================================================
-- HOTFIX: restore login for already-installed clients
-- ============================================================================
-- INCIDENT
--   Migration 20261220000000_lock_down_anon_surface.sql was applied to
--   production ahead of schedule by a dry run that did not actually roll back
--   (psql ran in autocommit). It revoked EXECUTE on public.find_user_by_phone
--   from anon. Every client currently installed in the field still calls that
--   function to resolve phone -> uid BEFORE a session exists, so login fails
--   with "permission denied for function find_user_by_phone".
--
-- WHY THIS FILE EXISTS INSTEAD OF A PLAIN GRANT
--   Simply re-granting the old function would restore the unguarded
--   enumeration oracle the security migration was meant to close. Instead this
--   replaces the BODY of find_user_by_phone with the same throttled logic as
--   public.login_lookup_user. Old clients keep working; the ceiling applies to
--   them too. New clients keep calling login_lookup_user. Both end up in
--   identical, throttled behaviour, so there is no regression against A2.
--
-- RESIDUAL RISK (unchanged from the design note in the main migration)
--   Both functions remain a "does this phone exist?" oracle by construction,
--   now bounded by a server-side per-phone attempt ceiling. Fully closing that
--   needs a server-side login endpoint that returns a session rather than a uid.
--
-- IDEMPOTENT. NO USER DATA IS MODIFIED.
-- ============================================================================

BEGIN;

CREATE OR REPLACE FUNCTION public.find_user_by_phone(p_phone text)
RETURNS TABLE(id uuid)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $hotfix$
DECLARE
    v_phone text;
BEGIN
    -- Kept byte-for-byte compatible with login_lookup_user so the two entry
    -- points cannot drift into different security postures.
    v_phone := NULLIF(regexp_replace(COALESCE(p_phone, ''), '[^0-9]', '', 'g'), '');

    IF v_phone IS NULL THEN
        RETURN;
    END IF;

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
$hotfix$;

-- Old clients call it as anon (pre-session).
REVOKE EXECUTE ON FUNCTION public.find_user_by_phone(text) FROM PUBLIC;
GRANT  EXECUTE ON FUNCTION public.find_user_by_phone(text) TO anon, authenticated;

COMMIT;

DO $hotfixv$
BEGIN
    IF NOT has_function_privilege('anon', 'public.find_user_by_phone(text)', 'EXECUTE') THEN
        RAISE EXCEPTION 'FAIL: anon still cannot call find_user_by_phone - login remains broken';
    END IF;
    IF NOT has_function_privilege('anon', 'public.login_lookup_user(text)', 'EXECUTE') THEN
        RAISE EXCEPTION 'FAIL: anon lost the wrapper';
    END IF;
    IF NOT (SELECT prosecdef FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
             WHERE n.nspname = 'public' AND p.proname = 'find_user_by_phone') THEN
        RAISE EXCEPTION 'FAIL: find_user_by_phone is no longer SECURITY DEFINER';
    END IF;
    -- Both entry points must be throttled now, and safely so.
    IF NOT (SELECT prosrc LIKE '%TOO_MANY_ATTEMPTS%' FROM pg_proc p
              JOIN pg_namespace n ON n.oid = p.pronamespace
             WHERE n.nspname = 'public' AND p.proname = 'find_user_by_phone') THEN
        RAISE EXCEPTION 'FAIL: find_user_by_phone body is not the throttled one';
    END IF;
    RAISE NOTICE 'OK hotfix: legacy login path restored and throttled';
END;
$hotfixv$;
