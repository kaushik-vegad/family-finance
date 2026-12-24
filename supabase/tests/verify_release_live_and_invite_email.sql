-- Verification for migration 20270101000100_release_live_and_invite_email.sql
-- LOCAL / scratch database only (tools/verify_statements_local.sh). Rolled back.

BEGIN;

CREATE SCHEMA ff_test;
GRANT USAGE ON SCHEMA ff_test TO PUBLIC;
CREATE FUNCTION ff_test.check_(p_ok boolean, p_msg text) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
  IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'FAIL: %', p_msg; END IF;
  RAISE NOTICE 'PASS: %', p_msg;
END $$;
-- Runs p_sql, which must fail with p_expected somewhere in its message.
CREATE FUNCTION ff_test.refused(p_sql text, p_expected text, p_msg text) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE v_err text;
BEGIN
  BEGIN EXECUTE p_sql; EXCEPTION WHEN OTHERS THEN v_err := sqlerrm; END;
  IF v_err IS NULL OR v_err NOT ILIKE '%' || p_expected || '%' THEN
    RAISE EXCEPTION 'FAIL: % (got: %)', p_msg, coalesce(v_err, 'no error');
  END IF;
  RAISE NOTICE 'PASS: %', p_msg;
END $$;
CREATE FUNCTION ff_test.login(p_user uuid) RETURNS void
LANGUAGE sql AS $$ SELECT set_config('request.jwt.claim.sub', p_user::text, true) $$;
CREATE FUNCTION ff_test.balance(p_name text) RETURNS bigint
LANGUAGE sql AS $$ SELECT current_balance_minor FROM public.account_balances WHERE name = p_name $$;

DO $$
DECLARE
  a uuid := gen_random_uuid(); b uuid := gen_random_uuid(); fam uuid; fam2 uuid; r record; i integer;
BEGIN
  INSERT INTO auth.users (id, email, raw_user_meta_data) VALUES
    (a, 'ra@example.test', '{"full_name":"Asha"}'), (b, 'rb@example.test', '{"full_name":"Bharat"}');

  -- New version
  INSERT INTO public.app_release (version_code, version_name, download_url) VALUES (15, '0.2.13', 'https://example.test/app');
  PERFORM ff_test.refused($q$INSERT INTO public.app_release (only_row, version_code, version_name, download_url) VALUES (false, 1, 'x', 'https://example.test')$q$, 'check constraint', 'there is only one newest version');
  PERFORM ff_test.refused($q$UPDATE public.app_release SET download_url = 'javascript:alert(1)'$q$, 'check constraint', 'only a secure web address can be the link');
  SET LOCAL ROLE authenticated;
  PERFORM ff_test.login(a);
  PERFORM ff_test.check_((SELECT version_code FROM public.app_release) = 15, 'a signed-in person can read the newest version');
  PERFORM ff_test.refused($q$UPDATE public.app_release SET version_code = 99$q$, 'permission denied', 'but not change it');
  PERFORM ff_test.refused($q$DELETE FROM public.app_release$q$, 'permission denied', 'or remove it');
  RESET ROLE;
  SET LOCAL ROLE anon;
  PERFORM ff_test.refused($q$SELECT * FROM public.app_release$q$, 'permission denied', 'a stranger cannot read it');
  RESET ROLE;

  -- Live updates
  PERFORM ff_test.check_((SELECT array_agg(tablename::text ORDER BY tablename) FROM pg_publication_tables WHERE pubname = 'supabase_realtime') = ARRAY['accounts','transactions'], 'only accounts and transactions are live');
  PERFORM ff_test.check_((SELECT bool_and(relrowsecurity) FROM pg_class WHERE oid IN ('public.accounts'::regclass, 'public.transactions'::regclass)), 'and both have row rules');

  -- Invite emails
  SET LOCAL ROLE authenticated;
  PERFORM ff_test.login(a);
  fam := public.create_household('Vegad Family');
  PERFORM ff_test.refused(format('SELECT public.prepare_invite_email(%L,%L)', fam, 'rx@example.test'), 'no open invite', 'no email without an invite');
  PERFORM public.invite_household_member(fam, 'rx@example.test', 'member');
  SELECT * INTO r FROM public.prepare_invite_email(fam, ' RX@example.test ');
  PERFORM ff_test.check_(r.household_name = 'Vegad Family' AND r.invited_by_name = 'Asha' AND r.app_link = 'https://example.test/app', 'the email gets who, where and the app link');
  PERFORM ff_test.refused('SELECT * FROM private.invite_email_log', 'permission denied', 'the list of emails is private');
  PERFORM ff_test.login(b);
  PERFORM ff_test.refused(format('SELECT public.prepare_invite_email(%L,%L)', fam, 'rx@example.test'), 'no open invite', 'someone outside cannot send for it');
  PERFORM ff_test.login(a);
  PERFORM public.invite_household_member(fam, 'rb@example.test', 'member');
  PERFORM ff_test.login(b);
  PERFORM public.answer_household_invite((SELECT id FROM public.my_household_invites()), true);
  PERFORM ff_test.refused(format('SELECT public.prepare_invite_email(%L,%L)', fam, 'rx@example.test'), 'no open invite', 'nor can an ordinary member');
  PERFORM ff_test.login(a);
  PERFORM public.prepare_invite_email(fam, 'rx@example.test');
  PERFORM public.prepare_invite_email(fam, 'rx@example.test');
  PERFORM ff_test.refused(format('SELECT public.prepare_invite_email(%L,%L)', fam, 'rx@example.test'), 'Too many', 'one address gets at most 3 a day');
  PERFORM ff_test.login(b);
  fam2 := public.create_household('Other');
  PERFORM public.invite_household_member(fam2, 'rx@example.test', 'member');
  PERFORM ff_test.refused(format('SELECT public.prepare_invite_email(%L,%L)', fam2, 'rx@example.test'), 'Too many', 'also from different people');
  PERFORM ff_test.login(a);
  FOR i IN 1..7 LOOP
    PERFORM public.invite_household_member(fam, 'r' || i || '@example.test', 'member');
    PERFORM public.prepare_invite_email(fam, 'r' || i || '@example.test');
  END LOOP;
  PERFORM public.invite_household_member(fam, 'r8@example.test', 'member');
  PERFORM ff_test.refused(format('SELECT public.prepare_invite_email(%L,%L)', fam, 'r8@example.test'), 'Too many', 'one person sends at most 10 a day');
  RESET ROLE;
  SET LOCAL ROLE anon;
  PERFORM ff_test.refused(format('SELECT public.prepare_invite_email(%L,%L)', fam, 'rx@example.test'), 'permission denied', 'a stranger cannot call it');
  RESET ROLE;
END $$;

DO $$ BEGIN RAISE NOTICE 'ALL RELEASE, LIVE AND EMAIL CHECKS PASSED'; END $$;
ROLLBACK;
