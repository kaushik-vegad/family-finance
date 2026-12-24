-- Verification for migration 20261229000100_india_dates_and_month_end.sql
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

DO $$
DECLARE
  a uuid := gen_random_uuid(); pa uuid; bank uuid := gen_random_uuid();
  v_missed text; v_tx uuid; v_rev uuid; v_id uuid; v_zone text;
  v_india date := (now() AT TIME ZONE 'Asia/Kolkata')::date;
  r public.recurring_transactions%ROWTYPE;
BEGIN
  -- Any function that uses today's date must say which today.
  SELECT string_agg(p.proname, ', ') INTO v_missed
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname IN ('public', 'private')
    AND p.prosrc ~* 'current_date'
    AND NOT coalesce(p.proconfig, '{}') @> ARRAY['TimeZone=Asia/Kolkata'];
  PERFORM ff_test.check_(v_missed IS NULL,
    'every function that uses today''s date uses India''s (' || coalesce(v_missed, 'none missed') || ')');
  SELECT string_agg(c.relname, ', ') INTO v_missed
  FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public' AND c.relkind = 'v' AND pg_get_viewdef(c.oid) ~* 'current_date';
  PERFORM ff_test.check_(v_missed IS NULL, 'no view uses the server''s own date');

  INSERT INTO auth.users (id, email) VALUES (a, 'dates@example.test');
  SELECT id INTO pa FROM public.households WHERE personal_owner_user_id = a;
  PERFORM set_config('request.jwt.claim.sub', a::text, true);
  SET LOCAL ROLE authenticated;
  INSERT INTO public.accounts (id, household_id, name, account_type, visibility,
    owner_user_id, currency_code, opening_balance_minor)
  VALUES (bank, pa, 'Bank', 'bank', 'personal', a, 'INR', 1000000);

  -- These two zones are 26 hours apart, so whatever the time now, at least
  -- one of them has a different date from India.
  FOREACH v_zone IN ARRAY ARRAY['Pacific/Kiritimati', 'Etc/GMT+12'] LOOP
    PERFORM set_config('TimeZone', v_zone, true);
    INSERT INTO public.transactions (household_id, transaction_type, account_id,
      amount_minor, currency_code, category_name, created_by)
    VALUES (pa, 'expense', bank, 100, 'INR', 'x', a) RETURNING id INTO v_tx;
    v_rev := public.reverse_transaction(v_tx, 'date check');
    PERFORM ff_test.check_((SELECT bool_and(transaction_date = v_india)
      FROM public.transactions WHERE id IN (v_tx, v_rev)),
      'entries and reversals get India''s date from ' || v_zone);
    INSERT INTO public.recurring_transactions (household_id, transaction_type,
      account_id, amount_minor, currency_code, category_name, frequency,
      start_date, auto_post, created_by)
    VALUES (pa, 'expense', bank, 100, 'INR', 'today', 'monthly', v_india, true, a);
    INSERT INTO public.recurring_transactions (household_id, transaction_type,
      account_id, amount_minor, currency_code, category_name, frequency,
      start_date, auto_post, created_by)
    VALUES (pa, 'expense', bank, 100, 'INR', 'tomorrow', 'monthly', v_india + 1, true, a);
    PERFORM ff_test.check_(public.post_due_recurring_transactions(pa) = 1,
      'what is due today in India posts, and tomorrow''s does not, from ' || v_zone);
    DELETE FROM public.recurring_transactions WHERE category_name = 'tomorrow';
  END LOOP;
  PERFORM set_config('TimeZone', 'UTC', true);

  -- Month ends
  INSERT INTO public.recurring_transactions (household_id, transaction_type,
    account_id, amount_minor, currency_code, category_name, frequency,
    start_date, anchor_day, auto_post, created_by)
  VALUES (pa, 'expense', bank, 100, 'INR', 'Rent', 'monthly', DATE '2027-02-28', 31, false, a)
  RETURNING * INTO r;
  PERFORM ff_test.check_(r.anchor_day = 31 AND r.next_due_date = DATE '2027-02-28',
    'a schedule for the 31st can start on 28 February');
  PERFORM public.skip_recurring_occurrence(r.id);
  SELECT * INTO r FROM public.recurring_transactions WHERE id = r.id;
  PERFORM ff_test.check_(r.next_due_date = DATE '2027-03-31', 'and is next due on 31 March');
  PERFORM public.skip_recurring_occurrence(r.id);
  SELECT * INTO r FROM public.recurring_transactions WHERE id = r.id;
  PERFORM ff_test.check_(r.next_due_date = DATE '2027-04-30', 'then on 30 April');

  INSERT INTO public.recurring_transactions (household_id, transaction_type,
    account_id, amount_minor, currency_code, category_name, frequency,
    start_date, anchor_day, auto_post, created_by)
  VALUES (pa, 'expense', bank, 100, 'INR', 'odd', 'monthly', DATE '2027-03-10', 31, false, a)
  RETURNING * INTO r;
  PERFORM ff_test.check_(r.anchor_day = 10, 'a day that does not fit the start date is ignored');
  INSERT INTO public.recurring_transactions (household_id, transaction_type,
    account_id, amount_minor, currency_code, category_name, frequency,
    start_date, auto_post, created_by)
  VALUES (pa, 'expense', bank, 100, 'INR', 'plain', 'monthly', DATE '2027-02-28', false, a)
  RETURNING * INTO r;
  PERFORM ff_test.check_(r.anchor_day = 28, 'without a day it follows the start date, as before');
  RESET ROLE;
END $$;

DO $$ BEGIN RAISE NOTICE 'ALL INDIA DATE CHECKS PASSED'; END $$;
ROLLBACK;
