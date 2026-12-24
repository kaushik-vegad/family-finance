-- Verification for migration 20261231000100_join_without_code.sql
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
  a uuid := gen_random_uuid(); b uuid := gen_random_uuid(); c uuid := gen_random_uuid(); u uuid := gen_random_uuid();
  fam uuid; pa uuid; inv uuid; inv2 uuid; tok text; r record;
BEGIN
  INSERT INTO auth.users (id, email, raw_user_meta_data, email_confirmed_at) VALUES
    (a, 'ja@example.test', '{"full_name":"Asha"}', now()),
    (b, 'JB@example.test', '{"full_name":"Bharat"}', now()),
    (c, 'jc@example.test', '{"full_name":"Chitra"}', now()),
    (u, 'ju@example.test', '{"full_name":"Unconfirmed"}', NULL);
  SELECT id INTO pa FROM public.households WHERE personal_owner_user_id = a;
  SET LOCAL ROLE authenticated;
  PERFORM ff_test.login(a);
  fam := public.create_household('Vegad Family');
  PERFORM ff_test.refused(format('SELECT public.invite_household_member(%L,%L)', pa, 'jb@example.test'), 'Family Workspace', 'nobody can be invited to a Personal Workspace');
  PERFORM public.invite_household_member(fam, ' jb@Example.test ', 'viewer');
  PERFORM public.invite_household_member(fam, 'jb@example.test', 'member');
  PERFORM ff_test.check_((SELECT count(*) = 1 AND max(invited_role) = 'member' FROM public.household_pending_invites(fam)), 'inviting again replaces the first invite');
  PERFORM public.invite_household_member(fam, 'ju@example.test', 'member');
  PERFORM ff_test.refused(format('SELECT public.invite_household_member(%L,%L)', fam, 'ja@example.test'), 'already in this workspace', 'someone already in cannot be invited');
  PERFORM ff_test.check_((SELECT count(*) FROM public.household_pending_invites(fam)) = 2, 'and no invite is left behind');

  PERFORM ff_test.login(b);
  SELECT * INTO r FROM public.my_household_invites();
  inv := r.id;
  PERFORM ff_test.check_(r.household_name = 'Vegad Family' AND r.invited_by_name = 'Asha' AND r.invited_role = 'member', 'the invited person sees who, where and as what');
  PERFORM ff_test.refused(format('SELECT public.invite_household_member(%L,%L)', fam, 'jc@example.test'), 'Only household owners', 'but cannot invite others');

  PERFORM ff_test.login(c);
  PERFORM ff_test.check_((SELECT count(*) FROM public.my_household_invites()) = 0, 'someone else sees nothing');
  PERFORM ff_test.refused(format('SELECT public.answer_household_invite(%L, true)', inv), 'no longer open', 'and cannot join with its id');
  PERFORM ff_test.refused(format('SELECT public.answer_household_invite(%L, false)', inv), 'no longer open', 'or decline it');
  RESET ROLE;
  SELECT id INTO inv2 FROM public.household_invitations WHERE invite_email = 'ju@example.test';
  SET LOCAL ROLE authenticated;
  PERFORM ff_test.login(u);
  PERFORM ff_test.check_((SELECT count(*) FROM public.my_household_invites()) = 0, 'an unconfirmed address sees nothing');
  PERFORM ff_test.refused(format('SELECT public.answer_household_invite(%L, true)', inv2), 'no longer open', 'and cannot join');

  PERFORM ff_test.login(b);
  PERFORM ff_test.check_(public.answer_household_invite(inv, true) = fam, 'the invited person joins with one tap');
  PERFORM ff_test.check_((SELECT role FROM public.household_members WHERE household_id = fam AND user_id = b) = 'member', 'with the role they were given');
  PERFORM ff_test.check_((SELECT count(*) FROM public.my_household_invites()) = 0, 'and the invite is gone');
  PERFORM ff_test.refused(format('SELECT public.answer_household_invite(%L, true)', inv), 'no longer open', 'it cannot be used twice');

  -- An invite sent as a code by the older app
  PERFORM ff_test.login(a);
  tok := public.create_household_invite(fam, 'jc@example.test', 'viewer');
  PERFORM ff_test.login(c);
  SELECT id INTO inv FROM public.my_household_invites();
  PERFORM ff_test.check_(inv IS NOT NULL, 'an invite sent as a code shows a Join button too');
  PERFORM ff_test.check_(public.answer_household_invite(inv, false) IS NULL
    AND (SELECT count(*) FROM public.households WHERE id = fam) = 0, 'declining does not join');
  PERFORM ff_test.refused(format('SELECT public.accept_household_invite(%L)', tok), 'invalid, expired', 'and ends the code as well');

  -- Expired and cancelled
  PERFORM ff_test.login(a);
  PERFORM public.invite_household_member(fam, 'jc@example.test', 'viewer');
  RESET ROLE;
  UPDATE public.household_invitations SET expires_at = now() - interval '1 minute' WHERE invite_email = 'jc@example.test' RETURNING id INTO inv;
  SET LOCAL ROLE authenticated;
  PERFORM ff_test.login(c);
  PERFORM ff_test.check_((SELECT count(*) FROM public.my_household_invites()) = 0, 'an expired invite is not shown');
  PERFORM ff_test.refused(format('SELECT public.answer_household_invite(%L, true)', inv), 'no longer open', 'or accepted');
  RESET ROLE;
END $$;

DO $$ BEGIN RAISE NOTICE 'ALL JOIN WITHOUT CODE CHECKS PASSED'; END $$;
ROLLBACK;
