-- Verification for migration 20270104000100_card_emis.sql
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
  pa uuid; card uuid := gen_random_uuid(); bank uuid := gen_random_uuid(); emi uuid; emi2 uuid; emi3 uuid; st uuid;
  today date := (now() AT TIME ZONE 'Asia/Kolkata')::date;
  months jsonb; m jsonb; r record; n bigint;
BEGIN
  INSERT INTO auth.users (id, email, raw_user_meta_data) VALUES
    (a, 'ea@example.test', '{"full_name":"Asha"}'), (b, 'eb@example.test', '{"full_name":"Bharat"}');
  SELECT id INTO pa FROM public.households WHERE personal_owner_user_id = a;
  SET LOCAL ROLE authenticated;
  PERFORM ff_test.login(a);
  INSERT INTO public.accounts (id, household_id, name, account_type, visibility, owner_user_id, currency_code, opening_balance_minor) VALUES
    (card, pa, 'Card', 'credit_card', 'personal', a, 'INR', 0), (bank, pa, 'Bank', 'bank', 'personal', a, 'INR', 10000000);

  -- 5 months: 2 billed before the app, 2 due by now, 1 to come
  months := jsonb_build_array(
    jsonb_build_object('date', today + 20, 'principal', 21000, 'interest', 300, 'billed', false),
    jsonb_build_object('date', today - 100, 'principal', 19000, 'interest', 1500, 'billed', true),
    jsonb_build_object('date', today - 70, 'principal', 19300, 'interest', 1200, 'billed', true),
    jsonb_build_object('date', today - 40, 'principal', 19600, 'interest', 900, 'billed', false),
    jsonb_build_object('date', today - 10, 'principal', 19900, 'interest', 611, 'billed', false));
  emi := public.create_card_emi(pa, card, 'Course', 1800, 1800, months);
  PERFORM ff_test.check_(ff_test.bal(emi) = -60500 AND ff_test.bal(card) = 0, 'a running EMI starts from what is still owed; the card is untouched');
  SELECT * INTO r FROM public.loan_details WHERE account_id = emi;
  PERFORM ff_test.check_(r.principal_minor = 98800 AND r.tenure_months = 5 AND r.next_due_date = today - 40 AND r.emi_minor = 20500 AND r.emi_auto_bill = false, 'its terms come from the table');
  PERFORM ff_test.check_((SELECT gst_minor FROM public.card_emi_months WHERE account_id = emi AND number = 4) = 110, 'GST is rounded to the paisa');
  PERFORM ff_test.check_(public.bill_due_card_emis(pa) = 0, 'nothing is billed before the first month is checked');
  PERFORM ff_test.refused(format('SELECT public.set_card_emi_month(%L,4,19900,611,110)', emi), 'earlier month first', 'months go in order');
  PERFORM ff_test.refused(format('SELECT public.set_card_emi_month(%L,5,21000,300,54)', emi), 'not due yet', 'a coming month cannot be billed early');
  PERFORM ff_test.refused(format('SELECT public.set_card_emi_month(%L,1,1,1,1)', emi), 'cannot be changed', 'nor one from before the app');
  PERFORM public.set_card_emi_month(emi, 3, 19600, 900, 162);
  PERFORM ff_test.check_(ff_test.bal(card) = -20662 AND ff_test.bal(emi) = -40900, 'the card owes principal, interest and GST; the EMI drops by the principal');
  PERFORM ff_test.check_((SELECT sum(amount_minor) FROM public.transactions WHERE account_id = card AND transaction_type = 'expense') = 1062, 'only interest and GST are spending');
  PERFORM ff_test.check_((SELECT count(*) FROM public.transactions WHERE account_id = card AND transaction_date = today - 40) = 3, 'dated on the EMI date');
  PERFORM ff_test.check_(public.bill_due_card_emis(pa) = 1, 'then the next one bills itself');
  PERFORM ff_test.check_(public.bill_due_card_emis(pa) = 0 AND ff_test.bal(card) = -20662 - 20621, 'once');
  PERFORM ff_test.check_((SELECT next_due_date FROM public.loan_details WHERE account_id = emi) = today + 20, 'and the date moves on');

  -- Correcting a billed month
  PERFORM public.set_card_emi_month(emi, 4, 19900, 611, 0);
  PERFORM ff_test.check_(ff_test.bal(card) = -20662 - 20511 AND ff_test.bal(emi) = -21000, 'a billed month can be corrected');
  SELECT coalesce(sum(CASE WHEN transaction_type = 'income' OR (transaction_type = 'transfer' AND transfer_account_id = card) THEN amount_minor ELSE -amount_minor END), 0) INTO n
  FROM public.transactions WHERE (account_id = card OR transfer_account_id = card) AND transaction_date = today - 10;
  PERFORM ff_test.check_(n = -20511, 'within its own statement period');
  PERFORM ff_test.check_((SELECT gst_minor FROM public.card_emi_months WHERE account_id = emi AND number = 5) = 54, 'which leaves later months as they were');
  PERFORM public.set_card_emi_gst(emi, 0);
  PERFORM ff_test.check_((SELECT gst_minor FROM public.card_emi_months WHERE account_id = emi AND number = 5) = 0, 'the GST rate can be changed for later months');

  -- Paying the card bill does not touch the EMI
  INSERT INTO public.credit_card_statements (account_id, household_id, statement_period_start, statement_period_end, statement_date, payment_due_date, total_amount_minor, minimum_due_minor)
    VALUES (card, pa, today - 60, today - 5, today - 5, today + 15, 41173, 2000) RETURNING id INTO st;
  INSERT INTO public.transactions (household_id, transaction_type, account_id, transfer_account_id, amount_minor, currency_code, category_name, transaction_date, created_by)
    VALUES (pa, 'transfer', bank, card, 20000, 'INR', 'Transfer', today, a);
  PERFORM ff_test.check_((SELECT paid_minor FROM public.credit_card_statement_summary WHERE id = st) = 20000 AND ff_test.bal(emi) = -21000, 'paying the bill marks the statement, not the EMI');

  -- Converting a purchase is not a payment
  INSERT INTO public.transactions (household_id, transaction_type, account_id, amount_minor, currency_code, category_name, transaction_date, created_by)
    VALUES (pa, 'expense', card, 50000, 'INR', 'Shopping', today, a);
  emi2 := public.create_card_emi(pa, card, 'Phone', 1800, 1800, jsonb_build_array(
    jsonb_build_object('date', today, 'principal', 24000, 'interest', 750), jsonb_build_object('date', today + 30, 'principal', 26000, 'interest', 390)), true);
  PERFORM ff_test.check_(ff_test.bal(card) = -21173 AND ff_test.bal(emi2) = -50000, 'a purchase still on the card moves off it, so it is owed once');
  PERFORM ff_test.check_((SELECT paid_minor FROM public.credit_card_statement_summary WHERE id = st) = 20000, 'and the older statement is not marked paid by it');
  PERFORM ff_test.check_((SELECT count(*) FROM public.credit_card_unallocated_payments WHERE card_account_id = card) = 0, 'nor does it wait as an unlinked payment');
  INSERT INTO public.credit_card_statements (account_id, household_id, statement_period_start, statement_period_end, statement_date, payment_due_date, total_amount_minor, minimum_due_minor)
    VALUES (card, pa, today - 4, today - 1, today - 1, today + 25, 9000, 500) RETURNING id INTO st;
  PERFORM ff_test.check_((SELECT paid_minor FROM public.credit_card_statement_summary WHERE id = st) = 0, 'also when the statement is added later');

  -- No GST on the first month: none later
  PERFORM public.set_card_emi_month(emi2, 1, 24000, 750, 0);
  PERFORM ff_test.check_((SELECT gst_minor FROM public.card_emi_months WHERE account_id = emi2 AND number = 2) = 0, 'a bank that charges no GST is remembered');

  -- Last month closes it; correcting that keeps it right
  emi3 := public.create_card_emi(pa, card, 'Last one', 1800, 1800, jsonb_build_array(
    jsonb_build_object('date', today - 31, 'principal', 5000, 'interest', 100, 'billed', true), jsonb_build_object('date', today, 'principal', 5100, 'interest', 77)));
  PERFORM public.set_card_emi_month(emi3, 2, 5100, 77, 14);
  PERFORM ff_test.check_(ff_test.bal(emi3) = 0 AND (SELECT status FROM public.loan_details WHERE account_id = emi3) = 'closed', 'the last month closes the EMI');
  PERFORM public.set_card_emi_month(emi3, 2, 5100, 80, 14);
  PERFORM ff_test.check_(ff_test.bal(emi3) = 0 AND (SELECT status FROM public.loan_details WHERE account_id = emi3) = 'closed', 'and still does after a correction');

  -- What is not accepted
  m := jsonb_build_object('date', today, 'principal', 100, 'interest', 1);
  PERFORM ff_test.refused(format('SELECT public.create_card_emi(%L,%L,''X'',1800,1800,%L)', pa, bank, jsonb_build_array(m)), 'Choose a credit card', 'only a credit card');
  PERFORM ff_test.refused(format('SELECT public.create_card_emi(%L,%L,''X'',1800,1800,%L)', pa, card, jsonb_build_array(m, m)), 'duplicate key', 'one date twice is refused');
  PERFORM ff_test.refused(format('SELECT public.create_card_emi(%L,%L,''X'',1800,1800,%L)', pa, card, jsonb_build_array(m || '{"principal":-5}')), 'no date or amount', 'negative amounts are refused');
  PERFORM ff_test.refused(format('SELECT public.create_card_emi(%L,%L,''X'',1800,1800,%L)', pa, card, jsonb_build_array(m || '{"billed":true}')), 'already billed', 'a finished EMI is refused');
  PERFORM ff_test.refused(format('UPDATE public.card_emi_months SET gst_minor = 0 WHERE account_id = %L', emi), 'permission denied', 'months cannot be written directly');

  -- Someone else
  PERFORM ff_test.login(b);
  PERFORM ff_test.check_((SELECT count(*) FROM public.card_emi_months) = 0, 'another person sees none of it');
  PERFORM ff_test.refused(format('SELECT public.create_card_emi(%L,%L,''X'',1800,1800,%L)', pa, card, jsonb_build_array(m)), 'cannot add', 'and cannot add to your card');
  PERFORM ff_test.refused(format('SELECT public.set_card_emi_month(%L,4,1,1,1)', emi), 'cannot change', 'or change a month');
  PERFORM ff_test.refused(format('SELECT public.set_card_emi_gst(%L,0)', emi), 'cannot change', 'or the GST');
  PERFORM ff_test.check_(public.bill_due_card_emis(pa) = 0, 'or bill your EMIs');
  RESET ROLE;
END $$;

DO $$ BEGIN RAISE NOTICE 'ALL CARD EMI CHECKS PASSED'; END $$;
ROLLBACK;
