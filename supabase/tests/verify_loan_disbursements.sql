-- Verification for migration 20270105000100_loan_disbursements.sql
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

CREATE FUNCTION ff_test.bal(p uuid) RETURNS bigint LANGUAGE sql AS
$$ SELECT current_balance_minor FROM public.account_balances WHERE id = p $$;
GRANT EXECUTE ON FUNCTION ff_test.bal(uuid) TO authenticated;

DO $$
DECLARE
  a uuid := gen_random_uuid(); b uuid := gen_random_uuid();
  pa uuid; bank uuid := gen_random_uuid(); card uuid := gen_random_uuid();
  l uuid; old uuid; d uuid; d2 uuid; r record; n bigint;
  today date := (now() AT TIME ZONE 'Asia/Kolkata')::date;
  make text;
BEGIN
  INSERT INTO auth.users (id, email, raw_user_meta_data) VALUES
    (a, 'la@example.test', '{"full_name":"Asha"}'), (b, 'lb@example.test', '{"full_name":"Bharat"}');
  SELECT id INTO pa FROM public.households WHERE personal_owner_user_id = a;
  SET LOCAL ROLE authenticated;
  PERFORM ff_test.login(a);
  INSERT INTO public.accounts (id, household_id, name, account_type, visibility, owner_user_id, currency_code, opening_balance_minor) VALUES
    (bank, pa, 'Bank', 'bank', 'personal', a, 'INR', 1000000), (card, pa, 'Card', 'credit_card', 'personal', a, 'INR', 0);

  -- Approved 35 lakh, 25 lakh paid out in two parts, one new rate
  l := public.create_part_loan(pa, 'Home', 'INR', 250000000, 250000000, 350000000, 850, NULL, NULL,
    today - 200, today + 5, bank, 'A Bank', NULL, true, true,
    jsonb_build_array(jsonb_build_object('date', today - 200, 'amount', 200000000),
                      jsonb_build_object('date', today - 100, 'amount', 50000000)),
    jsonb_build_array(jsonb_build_object('date', today - 50, 'rate', 850),
                      jsonb_build_object('date', today - 200, 'rate', 870)));
  SELECT * INTO r FROM public.loan_details WHERE account_id = l;
  PERFORM ff_test.check_(ff_test.bal(l) = -250000000 AND ff_test.bal(bank) = 1000000, 'only what was paid out is owed');
  PERFORM ff_test.check_(r.sanctioned_minor = 350000000 AND r.principal_minor = 250000000 AND r.daily_interest AND r.interest_only AND r.kind = 'bank_loan', 'the terms are saved');
  PERFORM ff_test.check_((SELECT count(*) FROM public.loan_disbursements WHERE account_id = l AND before_app) = 2, 'both payouts are kept');
  SELECT * INTO r FROM public.loan_rate_changes WHERE account_id = l;
  PERFORM ff_test.check_(r.old_rate_bps = 870 AND r.new_rate_bps = 850 AND r.effective_date = today - 50, 'and the rate change, in date order');

  make := 'SELECT public.create_part_loan(%L,''X'',''INR'',100,%s,%s,850,NULL,NULL,%L,%L,%L,NULL,NULL,true,true,%L,''[]'')';
  PERFORM ff_test.refused(format(make, pa, 200, 100, today, today, bank, jsonb_build_array(jsonb_build_object('date', today, 'amount', 200))), 'approved amount', 'more than approved is refused');
  PERFORM ff_test.refused(format(make, pa, 200, 300, today, today, bank, jsonb_build_array(jsonb_build_object('date', today, 'amount', 150))), 'add up', 'payouts must add up');
  PERFORM ff_test.refused(format(make, pa, 200, 300, today, today, bank, '{}'), 'not a list', 'and be a list');

  -- The bank pays the builder: owed goes up, no account changes, nothing is spent
  SELECT count(*) INTO n FROM public.transactions WHERE household_id = pa;
  d := public.add_loan_disbursement(l, today - 10, 60000000, NULL);
  PERFORM ff_test.check_(ff_test.bal(l) = -310000000 AND ff_test.bal(bank) = 1000000
    AND (SELECT count(*) FROM public.transactions WHERE household_id = pa) = n, 'a payout to the builder only raises what is owed');
  PERFORM ff_test.check_((SELECT principal_minor FROM public.loan_details WHERE account_id = l) = 310000000, 'and the amount paid out');
  PERFORM ff_test.check_((SELECT count(*) FROM public.account_change_history WHERE account_id = l) = 1, 'it is in the change history');
  -- Into the bank account
  d2 := public.add_loan_disbursement(l, today, 30000000, bank, 3100000);
  PERFORM ff_test.check_(ff_test.bal(l) = -340000000 AND ff_test.bal(bank) = 31000000, 'a payout into an account is a transfer');
  PERFORM ff_test.check_((SELECT emi_minor FROM public.loan_details WHERE account_id = l) = 3100000, 'the EMI can change with it');
  PERFORM ff_test.refused(format('SELECT public.add_loan_disbursement(%L,%L,10000001,NULL)', l, today), 'approved amount', 'never past the approved amount');
  PERFORM ff_test.refused(format('SELECT public.add_loan_disbursement(%L,%L,100,NULL)', l, today + 1), 'date must be', 'not in the future');
  PERFORM ff_test.refused(format('SELECT public.add_loan_disbursement(%L,%L,100,NULL)', l, today - 201), 'date must be', 'not before the loan');
  PERFORM ff_test.refused(format('SELECT public.add_loan_disbursement(%L,%L,0,NULL)', l, today), 'Enter the amount', 'not zero');
  PERFORM ff_test.refused(format('SELECT public.add_loan_disbursement(%L,%L,100,%L)', l, today, card), 'Choose a bank', 'not into a card');

  -- Mistakes
  PERFORM public.remove_loan_disbursement(d2);
  PERFORM ff_test.check_(ff_test.bal(l) = -310000000 AND ff_test.bal(bank) = 1000000, 'a payout into an account can be taken back');
  PERFORM public.remove_loan_disbursement(d);
  PERFORM ff_test.check_(ff_test.bal(l) = -250000000 AND (SELECT principal_minor FROM public.loan_details WHERE account_id = l) = 250000000, 'and one to the builder');
  PERFORM ff_test.refused(format('SELECT public.remove_loan_disbursement(%L)', d), 'cannot change', 'once');
  PERFORM ff_test.refused(format('SELECT public.remove_loan_disbursement(%L)', (SELECT id FROM public.loan_disbursements WHERE account_id = l LIMIT 1)), 'cannot be removed', 'not one from before the app');
  d2 := public.add_loan_disbursement(l, today, 1000, bank);
  PERFORM public.reverse_transaction((SELECT transaction_id FROM public.loan_disbursements WHERE id = d2), 'by hand');
  PERFORM public.remove_loan_disbursement(d2);
  PERFORM ff_test.check_(ff_test.bal(l) = -250000000 AND ff_test.bal(bank) = 1000000, 'one already reversed is not reversed twice');

  -- Rates and the full EMI
  PERFORM public.record_loan_rate_change(l, today, 875, 'emi', NULL, NULL);
  PERFORM ff_test.check_((SELECT annual_rate_bps FROM public.loan_details WHERE account_id = l) = 875, 'the rate can change while only interest is paid');
  UPDATE public.loan_details SET interest_only = false, emi_minor = 2400000, tenure_months = 250 WHERE account_id = l;
  PERFORM ff_test.check_((SELECT NOT interest_only FROM public.loan_details WHERE account_id = l), 'the full EMI can start');
  PERFORM ff_test.refused(format('UPDATE public.loan_details SET sanctioned_minor = 100 WHERE account_id = %L', l), 'loan_details_sanctioned_check', 'the approved amount stays above what was paid out');
  PERFORM ff_test.refused(format('UPDATE public.loan_details SET principal_minor = 1 WHERE account_id = %L', l), 'permission denied', 'the amount paid out only changes with a payout');
  PERFORM ff_test.refused(format('INSERT INTO public.loan_disbursements (account_id,household_id,paid_on,amount_minor,created_by) VALUES (%L,%L,%L,1,%L)', l, pa, today, a), 'permission denied', 'payouts are only written by the functions');
  PERFORM ff_test.refused(format('DELETE FROM public.loan_disbursements WHERE account_id = %L', l), 'permission denied', 'or removed by them');

  -- Loans from before this change
  old := public.create_loan(pa, 'Car', 'bank_loan', 'INR', 100, 100, 900, NULL, NULL, today, NULL, bank, NULL, NULL);
  SELECT * INTO r FROM public.loan_details WHERE account_id = old;
  PERFORM ff_test.check_(r.sanctioned_minor IS NULL AND NOT r.daily_interest AND NOT r.interest_only, 'an ordinary loan is as before');
  PERFORM ff_test.refused(format('SELECT public.record_loan_rate_change(%L,%L,950,''emi'',NULL,NULL)', old, today), 'no EMI', 'and still needs an EMI for a new rate');

  -- Someone else
  PERFORM ff_test.login(b);
  PERFORM ff_test.check_((SELECT count(*) FROM public.loan_disbursements) = 0, 'other people see nothing');
  PERFORM ff_test.refused(format('SELECT public.add_loan_disbursement(%L,%L,100,NULL)', l, today), 'cannot change', 'and cannot add');
  PERFORM ff_test.refused(format(make, pa, 200, 300, today, today, bank, jsonb_build_array(jsonb_build_object('date', today, 'amount', 200))), 'cannot add', 'or create');
  PERFORM ff_test.login(a);
  PERFORM ff_test.check_((SELECT count(*) FROM public.loan_disbursements WHERE account_id = l) = 2, 'the owner still sees both');
  RAISE NOTICE 'ALL LOAN DISBURSEMENT CHECKS PASSED';
END $$;

ROLLBACK;
