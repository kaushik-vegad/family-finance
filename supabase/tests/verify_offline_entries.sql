-- Verification for migration 20270102000100_offline_entries.sql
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
  a uuid := gen_random_uuid(); b uuid := gen_random_uuid(); fam uuid; acc uuid; ref uuid := gen_random_uuid(); ins text;
BEGIN
  INSERT INTO auth.users (id, email, raw_user_meta_data) VALUES
    (a, 'oa@example.test', '{"full_name":"Asha"}'), (b, 'ob@example.test', '{"full_name":"Bharat"}');
  SET LOCAL ROLE authenticated;
  PERFORM ff_test.login(a);
  fam := public.create_household('Vegad Family');
  PERFORM public.invite_household_member(fam, 'ob@example.test', 'member');
  INSERT INTO public.accounts (household_id, name, account_type, visibility, currency_code, opening_balance_minor)
    VALUES (fam, 'Bank', 'bank', 'shared', 'INR', 100000) RETURNING id INTO acc;
  PERFORM ff_test.login(b);
  PERFORM public.answer_household_invite((SELECT id FROM public.my_household_invites()), true);
  PERFORM ff_test.login(a);
  ins := 'INSERT INTO public.transactions (household_id, transaction_type, account_id, amount_minor, currency_code, category_name, transaction_date, created_by, client_ref) VALUES (%L, ''expense'', %L, 60000, ''INR'', ''Food'', current_date, %L, %L)';
  EXECUTE format(ins, fam, acc, a, ref);
  PERFORM ff_test.refused(format(ins, fam, acc, a, ref), 'transactions_client_ref_key', 'the same entry cannot be saved twice');
  PERFORM ff_test.check_((SELECT current_balance_minor FROM public.account_balances WHERE id = acc) = 40000, 'and the balance counts it once');
  PERFORM ff_test.check_((SELECT count(*) FROM public.transactions WHERE created_by = a AND client_ref = ref) = 1, 'the app can look up whether it arrived');
  PERFORM ff_test.refused(format(ins, fam, acc, a, gen_random_uuid()), 'Not enough money', 'a late entry cannot take more than is there');
  PERFORM ff_test.refused(format('UPDATE public.transactions SET client_ref = NULL WHERE client_ref = %L', ref), 'permission denied', 'the reference cannot be changed');
  INSERT INTO public.transactions (household_id, transaction_type, account_id, amount_minor, currency_code, category_name, transaction_date, created_by)
    VALUES (fam, 'expense', acc, 100, 'INR', 'Food', current_date, a), (fam, 'expense', acc, 100, 'INR', 'Food', current_date, a);
  PERFORM ff_test.check_((SELECT count(*) FROM public.transactions WHERE account_id = acc AND amount_minor = 100) = 2, 'entries without a reference work as before');
  PERFORM ff_test.login(b);
  EXECUTE replace(format(ins, fam, acc, b, ref), '60000', '200');
  PERFORM ff_test.check_(true, 'another person is not blocked by the same reference');
  PERFORM ff_test.refused(replace(format(ins, fam, acc, a, gen_random_uuid()), '60000', '200'), 'row-level security', 'nobody can save as someone else');
  RESET ROLE;
END $$;

DO $$ BEGIN RAISE NOTICE 'ALL OFFLINE ENTRY CHECKS PASSED'; END $$;
ROLLBACK;
