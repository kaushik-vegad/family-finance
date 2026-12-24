-- Black-box security verification: who can read or change what.
-- Run against a LOCAL / scratch database ONLY (tools/verify_statements_local.sh).
-- Everything happens in one transaction that is ROLLED BACK. Run as a superuser.

BEGIN;

-- These checks use accounts that start with no money in them. The rule
-- that refuses spending beyond a balance is tested on its own in
-- verify_spend_within_balance.sql, so it is switched off here (inside
-- this transaction only; everything is rolled back at the end).
DO $$ BEGIN
  IF EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = 'transactions_spend_within_balance') THEN
    ALTER TABLE public.transactions DISABLE TRIGGER transactions_spend_within_balance;
  END IF;
END $$;

CREATE SCHEMA ff_test;
GRANT USAGE ON SCHEMA ff_test TO PUBLIC;
CREATE TABLE ff_test.ids (k text PRIMARY KEY, v uuid NOT NULL);
GRANT ALL ON ff_test.ids TO PUBLIC;
CREATE FUNCTION ff_test.id(p_k text) RETURNS uuid LANGUAGE sql STABLE AS
$$ SELECT v FROM ff_test.ids WHERE k = p_k $$;
GRANT EXECUTE ON FUNCTION ff_test.id(text) TO PUBLIC;
CREATE FUNCTION ff_test.login(p_user uuid) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE 'SET LOCAL ROLE authenticated';
  PERFORM set_config('request.jwt.claim.sub', p_user::text, true);
END $$;
GRANT EXECUTE ON FUNCTION ff_test.login(uuid) TO PUBLIC;
CREATE FUNCTION ff_test.check_(p_ok boolean, p_msg text) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
  IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'FAIL: %', p_msg; END IF;
  RAISE NOTICE 'PASS: %', p_msg;
END $$;
GRANT EXECUTE ON FUNCTION ff_test.check_(boolean, text) TO PUBLIC;
CREATE FUNCTION ff_test.expect_error(p_sql text, p_needle text, p_msg text)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  BEGIN
    EXECUTE p_sql;
  EXCEPTION WHEN OTHERS THEN
    IF sqlerrm ILIKE '%' || p_needle || '%' THEN
      RAISE NOTICE 'PASS: % (%)', p_msg, sqlerrm;
      RETURN;
    END IF;
    RAISE EXCEPTION 'FAIL: % - wrong error: %', p_msg, sqlerrm;
  END;
  RAISE EXCEPTION 'FAIL: % - expected an error containing [%] but none was raised', p_msg, p_needle;
END $$;
GRANT EXECUTE ON FUNCTION ff_test.expect_error(text, text, text) TO PUBLIC;


-- Extra helpers ---------------------------------------------------------------------------
CREATE FUNCTION ff_test.login_anon() RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE 'SET LOCAL ROLE anon';
  PERFORM set_config('request.jwt.claim.sub', '', true);
END $$;
GRANT EXECUTE ON FUNCTION ff_test.login_anon() TO PUBLIC;

-- Passes when the statement is refused (any error) or changes no rows. Fails if
-- it changes at least one row.
CREATE FUNCTION ff_test.cannot(p_sql text, p_msg text) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE v_rows bigint;
BEGIN
  BEGIN
    EXECUTE p_sql;
    GET DIAGNOSTICS v_rows = ROW_COUNT;
  EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE 'PASS: % (refused: %)', p_msg, left(sqlerrm, 70);
    RETURN;
  END;
  IF v_rows > 0 THEN RAISE EXCEPTION 'FAIL: % - changed % row(s)', p_msg, v_rows; END IF;
  RAISE NOTICE 'PASS: % (no rows changed)', p_msg;
END $$;
GRANT EXECUTE ON FUNCTION ff_test.cannot(text, text) TO PUBLIC;

-- A = owner, B = member, C = viewer, D = outsider, E = invited later.
INSERT INTO ff_test.ids VALUES
  ('A', gen_random_uuid()), ('B', gen_random_uuid()),
  ('C', gen_random_uuid()), ('D', gen_random_uuid()), ('E', gen_random_uuid());
INSERT INTO auth.users (id, email)
SELECT v, lower(k) || '@example.test' FROM ff_test.ids;

DO $$
DECLARE v_fam uuid; v_pers_a uuid; v_bank uuid; v_pbank uuid; v_tx uuid;
BEGIN
  INSERT INTO public.households (name, base_currency, created_by)
  VALUES ('FF Security Family', 'INR', ff_test.id('A')) RETURNING id INTO v_fam;
  INSERT INTO public.household_members (household_id, user_id, role) VALUES
    (v_fam, ff_test.id('A'), 'owner'),
    (v_fam, ff_test.id('B'), 'member'),
    (v_fam, ff_test.id('C'), 'viewer');
  INSERT INTO public.accounts (household_id, name, account_type, visibility, currency_code)
  VALUES (v_fam, 'Shared bank', 'bank', 'shared', 'INR') RETURNING id INTO v_bank;
  SELECT id INTO v_pers_a FROM public.households
  WHERE workspace_type = 'personal' AND personal_owner_user_id = ff_test.id('A');
  INSERT INTO public.accounts (household_id, name, account_type, visibility, owner_user_id, currency_code)
  VALUES (v_pers_a, 'A personal bank', 'bank', 'personal', ff_test.id('A'), 'INR')
  RETURNING id INTO v_pbank;
  INSERT INTO public.transactions
    (household_id, transaction_type, account_id, amount_minor, currency_code,
     category_name, description, transaction_date, created_by)
  VALUES (v_fam, 'income', v_bank, 100000, 'INR', 'Salary', 'Seed', CURRENT_DATE, ff_test.id('A'))
  RETURNING id INTO v_tx;
  INSERT INTO ff_test.ids VALUES
    ('fam', v_fam), ('pers_a', v_pers_a), ('bank', v_bank), ('pbank', v_pbank), ('tx', v_tx);
END $$;

-- 1. Signed-out visitors get nothing ---------------------------------------------------------
SELECT ff_test.login_anon();
SELECT ff_test.expect_error('SELECT count(*) FROM public.households', 'permission denied', 'anon cannot read households');
SELECT ff_test.expect_error('SELECT count(*) FROM public.accounts', 'permission denied', 'anon cannot read accounts');
SELECT ff_test.expect_error('SELECT count(*) FROM public.transactions', 'permission denied', 'anon cannot read transactions');
SELECT ff_test.expect_error('SELECT count(*) FROM public.household_members', 'permission denied', 'anon cannot read members');
SELECT ff_test.expect_error('SELECT count(*) FROM public.household_invitations', 'permission denied', 'anon cannot read invitations');
SELECT ff_test.expect_error('SELECT count(*) FROM public.audit_events', 'permission denied', 'anon cannot read the audit log');
SELECT ff_test.expect_error('SELECT count(*) FROM public.profiles', 'permission denied', 'anon cannot read profiles');
SELECT ff_test.expect_error('SELECT count(*) FROM public.account_balances', 'permission denied', 'anon cannot read balances');
SELECT ff_test.expect_error($f$SELECT public.create_household('x', 'INR')$f$, 'permission denied', 'anon cannot create a household');
SELECT ff_test.expect_error($f$SELECT public.reverse_transaction(gen_random_uuid(), 'a long enough reason')$f$, 'permission denied', 'anon cannot reverse a transaction');
RESET ROLE;

-- 2. An outsider sees nothing of the family's data -----------------------------------------------
SELECT ff_test.login(ff_test.id('D'));
DO $$
BEGIN
  PERFORM ff_test.check_((SELECT count(*) FROM public.households WHERE id = ff_test.id('fam')) = 0, 'outsider cannot see the family workspace');
  PERFORM ff_test.check_((SELECT count(*) FROM public.households WHERE id = ff_test.id('pers_a')) = 0, 'outsider cannot see another personal workspace');
  PERFORM ff_test.check_((SELECT count(*) FROM public.accounts WHERE id IN (ff_test.id('bank'), ff_test.id('pbank'))) = 0, 'outsider cannot see accounts');
  PERFORM ff_test.check_((SELECT count(*) FROM public.account_balances WHERE id IN (ff_test.id('bank'), ff_test.id('pbank'))) = 0, 'outsider cannot see balances');
  PERFORM ff_test.check_((SELECT count(*) FROM public.transactions WHERE household_id = ff_test.id('fam')) = 0, 'outsider cannot see transactions');
  PERFORM ff_test.check_((SELECT count(*) FROM public.household_members WHERE household_id = ff_test.id('fam')) = 0, 'outsider cannot see members');
  PERFORM ff_test.check_((SELECT count(*) FROM public.audit_events WHERE household_id = ff_test.id('fam')) = 0, 'outsider cannot see the audit log');
  PERFORM ff_test.check_((SELECT count(*) FROM public.profiles WHERE id <> ff_test.id('D')) = 0, 'outsider cannot see other profiles');
END $$;
SELECT ff_test.expect_error(
  format($f$SELECT public.reverse_transaction(%L, 'trying to reverse it')$f$, ff_test.id('tx')),
  'permission', 'outsider cannot reverse a family transaction');
SELECT ff_test.expect_error(
  format($f$SELECT public.ensure_categories(%L)$f$, ff_test.id('fam')),
  'cannot change', 'outsider cannot touch family categories');
SELECT ff_test.expect_error(
  format($f$SELECT public.update_account_details(%L, 'Hacked', NULL, NULL, 0)$f$, ff_test.id('bank')),
  'cannot access', 'outsider cannot edit an account');
SELECT ff_test.expect_error(
  format($f$SELECT public.create_household_invite(%L, 'x@example.test', 'admin')$f$, ff_test.id('fam')),
  'Only household owners', 'outsider cannot invite');
SELECT ff_test.expect_error(
  format($f$SELECT public.remove_household_member(%L, %L)$f$, ff_test.id('fam'), ff_test.id('B')),
  'Only household owners', 'outsider cannot remove members');
SELECT ff_test.cannot(
  format($f$INSERT INTO public.household_members (household_id, user_id, role) VALUES (%L, %L, 'owner')$f$, ff_test.id('fam'), ff_test.id('D')),
  'outsider cannot add themselves as an owner');
SELECT ff_test.cannot(
  format($f$INSERT INTO public.transactions (household_id, transaction_type, account_id, amount_minor, currency_code, category_name, transaction_date, created_by)
            VALUES (%L, 'expense', %L, 100, 'INR', 'Misc', CURRENT_DATE, %L)$f$, ff_test.id('fam'), ff_test.id('bank'), ff_test.id('D')),
  'outsider cannot post a transaction to the family');
RESET ROLE;

-- 3. A viewer can read but not write ----------------------------------------------------------------
SELECT ff_test.login(ff_test.id('C'));
DO $$
BEGIN
  PERFORM ff_test.check_((SELECT count(*) FROM public.transactions WHERE household_id = ff_test.id('fam')) = 1, 'viewer can read family transactions');
  PERFORM ff_test.check_((SELECT count(*) FROM public.accounts WHERE id = ff_test.id('pbank')) = 0, 'viewer cannot see another member''s personal account');
END $$;
SELECT ff_test.cannot(
  format($f$INSERT INTO public.transactions (household_id, transaction_type, account_id, amount_minor, currency_code, category_name, transaction_date, created_by)
            VALUES (%L, 'expense', %L, 100, 'INR', 'Misc', CURRENT_DATE, %L)$f$, ff_test.id('fam'), ff_test.id('bank'), ff_test.id('C')),
  'viewer cannot post a transaction');
SELECT ff_test.expect_error(
  format($f$SELECT public.reverse_transaction(%L, 'viewer reversing it')$f$, ff_test.id('tx')),
  'permission', 'viewer cannot reverse a transaction');
SELECT ff_test.expect_error(
  format($f$SELECT public.update_account_details(%L, 'Renamed', NULL, NULL, 0)$f$, ff_test.id('bank')),
  'Only Family Workspace owners', 'viewer cannot edit a shared account');
SELECT ff_test.expect_error(
  format($f$SELECT public.remove_household_member(%L, %L)$f$, ff_test.id('fam'), ff_test.id('B')),
  'Only household owners', 'viewer cannot remove members');
SELECT ff_test.cannot(
  format($f$UPDATE public.accounts SET name = 'Renamed' WHERE id = %L$f$, ff_test.id('bank')),
  'viewer cannot rename an account directly');
RESET ROLE;

-- 4. A member can post but cannot change history or administer ------------------------------------
SELECT ff_test.login(ff_test.id('B'));
DO $$
DECLARE v_new uuid;
BEGIN
  INSERT INTO public.transactions (household_id, transaction_type, account_id, amount_minor, currency_code, category_name, transaction_date, created_by)
  VALUES (ff_test.id('fam'), 'expense', ff_test.id('bank'), 2500, 'INR', 'Misc', CURRENT_DATE, ff_test.id('B'))
  RETURNING id INTO v_new;
  INSERT INTO ff_test.ids VALUES ('btx', v_new);
  PERFORM ff_test.check_(true, 'member can post a transaction');
END $$;
SELECT ff_test.cannot(
  format($f$UPDATE public.transactions SET amount_minor = 1 WHERE id = %L$f$, ff_test.id('btx')),
  'member cannot edit their own transaction');
SELECT ff_test.cannot(
  format($f$UPDATE public.transactions SET amount_minor = 1 WHERE id = %L$f$, ff_test.id('tx')),
  'member cannot edit someone else''s transaction');
SELECT ff_test.cannot(
  format($f$DELETE FROM public.transactions WHERE id = %L$f$, ff_test.id('btx')),
  'member cannot delete a transaction');
SELECT ff_test.cannot($f$DELETE FROM public.audit_events$f$, 'member cannot delete audit events');
SELECT ff_test.cannot($f$UPDATE public.audit_events SET action = 'x'$f$, 'member cannot edit audit events');
SELECT ff_test.cannot(
  format($f$INSERT INTO public.household_members (household_id, user_id, role) VALUES (%L, %L, 'owner')$f$, ff_test.id('fam'), ff_test.id('D')),
  'member cannot add members directly');
SELECT ff_test.cannot(
  format($f$UPDATE public.household_members SET role = 'owner' WHERE household_id = %L AND user_id = %L$f$, ff_test.id('fam'), ff_test.id('B')),
  'member cannot promote themselves');
SELECT ff_test.cannot(
  format($f$DELETE FROM public.household_members WHERE household_id = %L AND user_id = %L$f$, ff_test.id('fam'), ff_test.id('C')),
  'member cannot delete members directly');
SELECT ff_test.cannot(
  format($f$UPDATE public.households SET name = 'Mine now' WHERE id = %L$f$, ff_test.id('fam')),
  'member cannot rename the household');
SELECT ff_test.cannot(
  format($f$UPDATE public.profiles SET display_name = 'Hacked' WHERE id = %L$f$, ff_test.id('A')),
  'member cannot edit someone else''s profile');
SELECT ff_test.expect_error(
  format($f$SELECT public.create_household_invite(%L, 'x@example.test', 'admin')$f$, ff_test.id('fam')),
  'Only household owners', 'member cannot invite');
SELECT ff_test.expect_error(
  format($f$SELECT public.remove_household_member(%L, %L)$f$, ff_test.id('fam'), ff_test.id('C')),
  'Only household owners', 'member cannot remove members');
SELECT ff_test.expect_error(
  format($f$SELECT public.update_account_details(%L, 'Renamed', NULL, NULL, 0)$f$, ff_test.id('bank')),
  'Only Family Workspace owners', 'member cannot edit a shared account');
SELECT ff_test.cannot(
  format($f$INSERT INTO public.transactions (household_id, transaction_type, account_id, amount_minor, currency_code, category_name, transaction_date, created_by)
            VALUES (%L, 'expense', %L, 100, 'INR', 'Misc', CURRENT_DATE, %L)$f$, ff_test.id('fam'), ff_test.id('pbank'), ff_test.id('B')),
  'member cannot spend from another member''s personal account');
DO $$
BEGIN
  PERFORM ff_test.check_((SELECT count(*) FROM public.household_invitations) = 0, 'member cannot read invitations');
END $$;
RESET ROLE;

-- 5. History is only ever corrected by a new reversing row --------------------------------------------
SELECT ff_test.login(ff_test.id('B'));
DO $$
DECLARE v_rev uuid;
BEGIN
  v_rev := public.reverse_transaction(ff_test.id('btx'), 'Entered by mistake');
  PERFORM ff_test.check_((SELECT count(*) FROM public.transactions WHERE id = ff_test.id('btx')) = 1, 'the original row is still there');
  PERFORM ff_test.check_((SELECT reversal_of_id FROM public.transactions WHERE id = v_rev) = ff_test.id('btx'), 'the reversal points at the original');
  PERFORM ff_test.check_((SELECT current_balance_minor FROM public.account_balances WHERE id = ff_test.id('bank')) = 100000, 'balance is back to where it was');
END $$;
SELECT ff_test.expect_error(
  format($f$SELECT public.reverse_transaction(%L, 'second attempt here')$f$, ff_test.id('btx')),
  'already been reversed', 'a transaction cannot be reversed twice');
RESET ROLE;

-- 6. The owner is bound by the same rules --------------------------------------------------------------------
SELECT ff_test.login(ff_test.id('A'));
SELECT ff_test.cannot(format($f$DELETE FROM public.transactions WHERE id = %L$f$, ff_test.id('tx')), 'owner cannot delete a transaction');
SELECT ff_test.cannot(format($f$UPDATE public.transactions SET amount_minor = 1 WHERE id = %L$f$, ff_test.id('tx')), 'owner cannot edit a transaction');
SELECT ff_test.cannot($f$DELETE FROM public.audit_events$f$, 'owner cannot delete audit events');
SELECT ff_test.cannot($f$UPDATE public.audit_events SET action = 'x'$f$, 'owner cannot edit audit events');
SELECT ff_test.cannot(
  format($f$UPDATE public.accounts SET opening_balance_minor = 999999999 WHERE id = %L$f$, ff_test.id('bank')),
  'owner cannot change an opening balance behind the audit trail');
SELECT ff_test.cannot(
  format($f$UPDATE public.households SET workspace_type = 'personal' WHERE id = %L$f$, ff_test.id('fam')),
  'owner cannot turn a family workspace into a personal one');
SELECT ff_test.cannot(
  format($f$UPDATE public.households SET personal_owner_user_id = %L WHERE id = %L$f$, ff_test.id('A'), ff_test.id('fam')),
  'owner cannot give a family workspace a personal owner');
SELECT ff_test.expect_error(
  format($f$SELECT public.remove_household_member(%L, %L)$f$, ff_test.id('fam'), ff_test.id('A')),
  'cannot remove yourself', 'an owner cannot remove themselves (last owner stays)');
RESET ROLE;

-- 7. Invitations ---------------------------------------------------------------------------------------------------
SELECT ff_test.login(ff_test.id('A'));
DO $$
DECLARE v_token text;
BEGIN
  v_token := public.create_household_invite(ff_test.id('fam'), 'e@example.test', 'viewer');
  INSERT INTO ff_test.ids (k, v) VALUES ('tok', gen_random_uuid());
  PERFORM set_config('ff.token', v_token, false);
  PERFORM ff_test.check_(length(v_token) >= 32, 'an invitation returns a long secret code');
  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.household_invitations WHERE token_hash = v_token) = 0,
    'the code itself is not stored (only its hash)');
END $$;
RESET ROLE;
SELECT ff_test.login(ff_test.id('D'));
SELECT ff_test.expect_error($f$SELECT public.accept_household_invite('not-a-real-code-not-a-real-code-1234')$f$, 'invalid', 'a wrong code is refused');
SELECT ff_test.expect_error(format($f$SELECT public.accept_household_invite(%L)$f$, current_setting('ff.token')), 'email address', 'a stolen code does not work for a different email');
RESET ROLE;
SELECT ff_test.login(ff_test.id('E'));
DO $$
BEGIN
  PERFORM public.accept_household_invite(current_setting('ff.token'));
  PERFORM ff_test.check_((SELECT role FROM public.household_members WHERE household_id = ff_test.id('fam') AND user_id = ff_test.id('E')) = 'viewer', 'the invited person joins with the invited role only');
END $$;
SELECT ff_test.expect_error(format($f$SELECT public.accept_household_invite(%L)$f$, current_setting('ff.token')), 'already used', 'a code cannot be used twice');
RESET ROLE;

-- 8. Personal workspaces stay personal ----------------------------------------------------------------------------------
SELECT ff_test.login(ff_test.id('B'));
DO $$
BEGIN
  PERFORM ff_test.check_((SELECT count(*) FROM public.households WHERE id = ff_test.id('pers_a')) = 0, 'a family member cannot see another member''s personal workspace');
  PERFORM ff_test.check_((SELECT count(*) FROM public.transactions WHERE household_id = ff_test.id('pers_a')) = 0, 'nor its transactions');
END $$;
SELECT ff_test.expect_error(
  format($f$SELECT public.create_household_invite(%L, 'x@example.test', 'member')$f$, ff_test.id('pers_a')),
  'Family Workspace', 'nobody can invite into a personal workspace');
RESET ROLE;

DO $$ BEGIN RAISE NOTICE 'ALL SECURITY CHECKS PASSED'; END $$;
ROLLBACK;
