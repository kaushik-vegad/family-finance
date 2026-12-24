-- Verification for migration 20261225000100_sip_step_up_and_goal_accounts.sql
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
GRANT EXECUTE ON FUNCTION ff_test.check_(boolean, text) TO PUBLIC;

DO $$
DECLARE
  v_user uuid := gen_random_uuid();
  v_fam uuid; v_bank uuid; v_fund uuid; v_sip uuid; v_flat uuid; v_plain uuid;
  v_goal uuid; v_c uuid;
BEGIN
  INSERT INTO auth.users (id, email) VALUES (v_user, 'sip@example.test');
  INSERT INTO public.households (name, base_currency, created_by)
  VALUES ('FF SIP', 'INR', v_user) RETURNING id INTO v_fam;
  INSERT INTO public.household_members (household_id, user_id, role)
  VALUES (v_fam, v_user, 'owner');
  INSERT INTO public.accounts (household_id, name, account_type, visibility,
    owner_user_id, currency_code)
  VALUES (v_fam, 'HDFC', 'bank', 'shared', NULL, 'INR')
  RETURNING id INTO v_bank;
  INSERT INTO public.accounts (household_id, name, account_type, visibility,
    owner_user_id, currency_code)
  VALUES (v_fam, 'Flexi Cap', 'investment', 'shared', NULL, 'INR')
  RETURNING id INTO v_fund;

  INSERT INTO public.recurring_transactions (household_id, transaction_type,
    account_id, transfer_account_id, amount_minor, currency_code, category_name,
    frequency, start_date, next_due_date, anchor_day, created_by, step_up_bps)
  VALUES (v_fam, 'transfer', v_bank, v_fund, 1000000, 'INR', 'Transfer',
    'monthly', DATE '2025-04-05', DATE '2026-03-05', 5, v_user, 1000)
  RETURNING id INTO v_sip;

  UPDATE public.recurring_transactions SET next_due_date = DATE '2026-04-05'
  WHERE id = v_sip;
  PERFORM ff_test.check_((SELECT amount_minor FROM public.recurring_transactions
    WHERE id = v_sip) = 1100000, 'a 10% SIP steps up on its anniversary');

  UPDATE public.recurring_transactions SET next_due_date = DATE '2026-05-05'
  WHERE id = v_sip;
  PERFORM ff_test.check_((SELECT amount_minor FROM public.recurring_transactions
    WHERE id = v_sip) = 1100000, 'and not again in the same year');

  UPDATE public.recurring_transactions SET next_due_date = DATE '2028-04-05'
  WHERE id = v_sip;
  PERFORM ff_test.check_((SELECT amount_minor FROM public.recurring_transactions
    WHERE id = v_sip) = 1331000, 'two years skipped: two step-ups');

  INSERT INTO public.recurring_transactions (household_id, transaction_type,
    account_id, transfer_account_id, amount_minor, currency_code, category_name,
    frequency, start_date, next_due_date, anchor_day, created_by, step_up_minor)
  VALUES (v_fam, 'transfer', v_bank, v_fund, 500000, 'INR', 'Transfer',
    'monthly', DATE '2026-01-10', DATE '2026-12-10', 10, v_user, 100000)
  RETURNING id INTO v_flat;
  UPDATE public.recurring_transactions SET next_due_date = DATE '2027-01-10'
  WHERE id = v_flat;
  PERFORM ff_test.check_((SELECT amount_minor FROM public.recurring_transactions
    WHERE id = v_flat) = 600000, 'a fixed step-up adds its amount');

  UPDATE public.recurring_transactions SET next_due_date = DATE '2028-02-10',
    amount_minor = 700000 WHERE id = v_flat;
  PERFORM ff_test.check_((SELECT amount_minor FROM public.recurring_transactions
    WHERE id = v_flat) = 700000, 'an amount changed by hand is kept');

  INSERT INTO public.recurring_transactions (household_id, transaction_type,
    account_id, amount_minor, currency_code, category_name,
    frequency, start_date, next_due_date, anchor_day, created_by)
  VALUES (v_fam, 'expense', v_bank, 230000, 'INR', 'Electricity',
    'monthly', DATE '2025-01-07', DATE '2025-12-07', 7, v_user)
  RETURNING id INTO v_plain;
  UPDATE public.recurring_transactions SET next_due_date = DATE '2026-02-07'
  WHERE id = v_plain;
  PERFORM ff_test.check_((SELECT amount_minor FROM public.recurring_transactions
    WHERE id = v_plain) = 230000, 'a schedule without a step-up never changes');

  BEGIN
    UPDATE public.recurring_transactions SET step_up_minor = 100
    WHERE id = v_sip;
    RAISE EXCEPTION 'FAIL: both kinds of step-up were allowed';
  EXCEPTION WHEN check_violation THEN
    RAISE NOTICE 'PASS: a percentage and an amount together are refused';
  END;

  INSERT INTO public.savings_goals (household_id, name, target_amount_minor,
    currency_code, created_by, investment_account_id)
  SELECT v_fam, 'Car', 80000000, 'INR', v_user, v_fund
  RETURNING id INTO v_goal;
  INSERT INTO public.goal_contributions (goal_id, household_id, amount_minor,
    created_by, account_id, method)
  VALUES (v_goal, v_fam, 1000000, v_user, v_bank, 'set_aside')
  RETURNING id INTO v_c;
  PERFORM ff_test.check_((SELECT method FROM public.goal_contributions
    WHERE id = v_c) = 'set_aside', 'a contribution remembers its account');
  INSERT INTO public.goal_contributions (goal_id, household_id, amount_minor,
    created_by) VALUES (v_goal, v_fam, 50000, v_user);
  PERFORM ff_test.check_(true, 'an old-style contribution still saves');
  BEGIN
    INSERT INTO public.goal_contributions (goal_id, household_id, amount_minor,
      created_by, method) VALUES (v_goal, v_fam, 100, v_user, 'gift');
    RAISE EXCEPTION 'FAIL: an unknown method was allowed';
  EXCEPTION WHEN check_violation THEN
    RAISE NOTICE 'PASS: an unknown method is refused';
  END;
END $$;

-- link_goal_contribution, as the person who added it.
DO $$
DECLARE v_user uuid; v_c uuid; v_bank uuid; v_fund uuid;
BEGIN
  SELECT id INTO v_user FROM auth.users WHERE email = 'sip@example.test';
  SELECT id INTO v_bank FROM public.accounts WHERE name = 'HDFC';
  SELECT id INTO v_fund FROM public.accounts WHERE name = 'Flexi Cap';
  SELECT id INTO v_c FROM public.goal_contributions
  WHERE amount_minor = 50000;
  EXECUTE 'SET LOCAL ROLE authenticated';
  PERFORM set_config('request.jwt.claim.sub', v_user::text, true);
  PERFORM public.link_goal_contribution(v_c, v_bank, 'moved', NULL);
  PERFORM ff_test.check_((SELECT method = 'moved' AND account_id = v_bank
    FROM public.goal_contributions WHERE id = v_c),
    'the person who added it can link it to a bank account');
  BEGIN
    PERFORM public.link_goal_contribution(v_c, v_bank, 'invested', NULL);
    RAISE EXCEPTION 'FAIL: investing into a bank account was allowed';
  EXCEPTION WHEN raise_exception THEN
    IF sqlerrm LIKE 'FAIL%' THEN RAISE; END IF;
    RAISE NOTICE 'PASS: invested must name an investment (%)', sqlerrm;
  END;
  PERFORM public.link_goal_contribution(v_c, v_fund, 'invested', NULL);
  PERFORM ff_test.check_(true, 'invested into an investment is accepted');
  PERFORM set_config('request.jwt.claim.sub', gen_random_uuid()::text, true);
  BEGIN
    PERFORM public.link_goal_contribution(v_c, v_bank, 'moved', NULL);
    RAISE EXCEPTION 'FAIL: a stranger could change it';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: nobody else can change it';
  END;
  RESET ROLE;
END $$;

DO $$ BEGIN RAISE NOTICE 'ALL SIP AND GOAL ACCOUNT CHECKS PASSED'; END $$;
ROLLBACK;
