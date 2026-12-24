-- Verification for migration 20261228000100_code_review_fixes.sql
-- LOCAL / scratch database only (tools/verify_statements_local.sh). Rolled back.
-- Everything runs as signed-in users, with the same rights the app has.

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
  a uuid := gen_random_uuid(); b uuid := gen_random_uuid(); c uuid := gen_random_uuid();
  pa uuid; pb uuid; fam uuid; bank uuid := gen_random_uuid(); bank2 uuid := gen_random_uuid();
  fund uuid := gen_random_uuid(); bbank uuid := gen_random_uuid(); joint uuid := gen_random_uuid();
  tx uuid; tx2 uuid; bill uuid; sched uuid; goal uuid; due date;
  t_b uuid; tok text; tok_again text; tok_c text; n integer; bal bigint;
BEGIN
  INSERT INTO auth.users (id, email, raw_user_meta_data) VALUES
    (a, 'a@example.test', '{"full_name":"Asha"}'),
    (b, 'b@example.test', '{"full_name":"Bharat"}'),
    (c, 'c@example.test', '{"full_name":"Chitra"}');
  SELECT id INTO pa FROM public.households WHERE personal_owner_user_id = a;
  SELECT id INTO pb FROM public.households WHERE personal_owner_user_id = b;
  SET LOCAL ROLE authenticated;

  PERFORM ff_test.login(a);
  INSERT INTO public.accounts (id, household_id, name, account_type, visibility,
    owner_user_id, currency_code, opening_balance_minor) VALUES
    (bank, pa, 'Bank', 'bank', 'personal', a, 'INR', 1000000),
    (bank2, pa, 'Savings', 'bank', 'personal', a, 'INR', 0),
    (fund, pa, 'Fund', 'investment', 'personal', a, 'INR', 0);

  -- 1. Grants
  INSERT INTO public.transaction_bills (household_id, account_id, source, created_by)
  VALUES (pa, bank, 'pdf', a) RETURNING id INTO bill;
  INSERT INTO public.transactions (household_id, transaction_type, account_id,
    amount_minor, currency_code, category_name, created_by, bill_id)
  VALUES (pa, 'expense', bank, 10000, 'INR', 'Groceries', a, bill) RETURNING id INTO tx;
  INSERT INTO public.transaction_bill_items (bill_id, household_id, account_id,
    line_no, description, amount_minor, transaction_id)
  VALUES (bill, pa, bank, 1, 'Milk', 10000, tx);
  PERFORM ff_test.check_(true, 'an itemised bill can be saved');
  INSERT INTO public.recurring_transactions (household_id, transaction_type,
    account_id, transfer_account_id, amount_minor, currency_code, category_name,
    frequency, start_date, auto_post, created_by, step_up_bps)
  VALUES (pa, 'transfer', bank, fund, 100, 'INR', 'Transfer', 'monthly',
    current_date, true, a, 1000);
  PERFORM ff_test.check_(true, 'a SIP with a yearly step-up can be created');

  -- 4. Limits
  PERFORM ff_test.refused(format($q$INSERT INTO public.transactions (household_id,
    transaction_type, account_id, amount_minor, currency_code, category_name, created_by)
    VALUES (%L,'income',%L,9223372036854775807,'INR','x',%L)$q$, pa, bank, a),
    'transactions_sane_amount', 'an absurd amount is refused');
  PERFORM ff_test.refused(format($q$INSERT INTO public.transactions (household_id,
    transaction_type, account_id, amount_minor, currency_code, category_name, transaction_date, created_by)
    VALUES (%L,'income',%L,1,'INR','x','infinity',%L)$q$, pa, bank, a),
    'transactions_sane_date', 'an impossible date is refused');

  -- 5. Confirm once
  INSERT INTO public.recurring_transactions (household_id, transaction_type,
    account_id, amount_minor, currency_code, category_name, frequency,
    start_date, auto_post, created_by)
  VALUES (pa, 'expense', bank, 5000, 'INR', 'Rent', 'monthly', current_date, false, a)
  RETURNING id, next_due_date INTO sched, due;
  PERFORM public.confirm_recurring_occurrence(p_id => sched, p_expected_date => due);
  PERFORM ff_test.refused(format(
    'SELECT public.confirm_recurring_occurrence(p_id => %L, p_expected_date => %L)', sched, due),
    'already posted', 'the same due date cannot be confirmed twice');
  PERFORM public.confirm_recurring_occurrence(sched);
  PERFORM ff_test.check_((SELECT count(*) FROM public.recurring_transaction_runs
    WHERE recurring_id = sched) = 2, 'an older app can still confirm without a date');

  -- 6. Split
  INSERT INTO public.transactions (household_id, transaction_type, account_id,
    amount_minor, currency_code, category_name, description, created_by)
  VALUES (pa, 'expense', bank, 60000, 'INR', 'Shopping', 'DMart', a) RETURNING id INTO tx2;
  bal := ff_test.balance('Bank');
  PERFORM ff_test.refused(format($q$SELECT public.split_transaction(%L,
    '[{"category":"A","amount_minor":70000},{"category":"B","amount_minor":-10000}]')$q$, tx2),
    'above zero', 'a negative part is refused');
  PERFORM ff_test.refused(format($q$SELECT public.split_transaction(%L,
    '[{"category":"A","amount_minor":10000},{"category":"B","amount_minor":10000}]')$q$, tx2),
    'add up', 'parts that do not add up are refused');
  PERFORM ff_test.check_(ff_test.balance('Bank') = bal AND NOT EXISTS (
    SELECT 1 FROM public.transactions WHERE reversal_of_id = tx2),
    'a refused split leaves the entry and the balance alone');
  n := public.split_transaction(tx2,
    '[{"category":"Clothing","amount_minor":45000},{"category":"Toys","amount_minor":15000}]');
  PERFORM ff_test.check_(n = 2 AND ff_test.balance('Bank') = bal
    AND (SELECT count(*) FROM public.transactions WHERE description LIKE 'DMart · %') = 2,
    'a split writes every part and keeps the balance');
  PERFORM ff_test.refused(format($q$SELECT public.split_transaction(%L,
    '[{"category":"A","amount_minor":30000},{"category":"B","amount_minor":30000}]')$q$, tx2),
    'already been reversed', 'an entry cannot be split twice');

  -- 6. Goals
  INSERT INTO public.savings_goals (household_id, name, target_amount_minor,
    currency_code, created_by, plan_scope, owner_user_id)
  VALUES (pa, 'Trip', 500000, 'INR', a, 'personal', a) RETURNING id INTO goal;
  bal := ff_test.balance('Bank');
  PERFORM public.record_goal_contribution(goal, 20000, current_date, NULL, 'moved', bank, bank2);
  PERFORM ff_test.check_(ff_test.balance('Bank') = bal - 20000
    AND ff_test.balance('Savings') = 20000
    AND (SELECT current_amount_minor FROM public.savings_goals WHERE id = goal) = 20000
    AND (SELECT transaction_id IS NOT NULL AND account_id = bank2 FROM public.goal_contributions WHERE goal_id = goal),
    'moving money to a goal makes the transfer and credits the goal');
  PERFORM ff_test.refused(format(
    $q$SELECT public.record_goal_contribution(%L, 20000, current_date, NULL, 'invested', %L, %L)$q$, goal, bank, bank2),
    'investment', 'a wrong kind of account is refused');
  PERFORM ff_test.refused(format(
    $q$SELECT public.record_goal_contribution(%L, 90000000, current_date, NULL, 'moved', %L, %L)$q$, goal, bank, bank2),
    'Not enough money', 'more than the account holds is refused');
  PERFORM ff_test.check_(ff_test.balance('Bank') = bal - 20000
    AND (SELECT current_amount_minor FROM public.savings_goals WHERE id = goal) = 20000,
    'a refused contribution moves no money and credits nothing');
  PERFORM public.record_goal_contribution(goal, 1000, current_date, 'cash', NULL, NULL, NULL);
  PERFORM public.record_goal_contribution(goal, 1000, current_date, NULL, 'set_aside', bank, NULL);
  PERFORM ff_test.check_((SELECT current_amount_minor FROM public.savings_goals WHERE id = goal) = 22000,
    'set aside and unlinked contributions still work');

  -- 8. Bills belong together
  UPDATE public.transaction_bill_items SET category_name = 'Food', description = 'Milk 1L' WHERE bill_id = bill;
  PERFORM ff_test.check_(true, 'a bill line can be renamed and recategorised');
  PERFORM ff_test.refused('UPDATE public.transaction_bill_items SET amount_minor = 1',
    'permission denied', 'a bill line amount cannot be changed');
  PERFORM ff_test.login(b);
  INSERT INTO public.accounts (id, household_id, name, account_type, visibility,
    owner_user_id, currency_code, opening_balance_minor)
  VALUES (bbank, pb, 'B bank', 'bank', 'personal', b, 'INR', 1000);
  PERFORM ff_test.refused(format($q$INSERT INTO public.transaction_bills (household_id,
    transaction_id, account_id, source, created_by) VALUES (%L,%L,%L,'pdf',%L)$q$, pb, tx, bbank, b),
    'Entry not found', 'a stranger cannot attach a bill to someone''s entry');
  PERFORM ff_test.refused(format($q$INSERT INTO public.transaction_bill_items (bill_id,
    household_id, account_id, line_no, description, amount_minor) VALUES (%L,%L,%L,9,'x',1)$q$, bill, pb, bbank),
    'Bill not found', 'a stranger cannot add a line to someone''s bill');
  PERFORM ff_test.refused(format($q$INSERT INTO public.transactions (household_id, transaction_type,
    account_id, amount_minor, currency_code, category_name, created_by, bill_id)
    VALUES (%L,'expense',%L,1,'INR','x',%L,%L)$q$, pb, bbank, b, bill),
    'Bill not found', 'a stranger cannot point an entry at someone''s bill');
  PERFORM ff_test.refused(format($q$SELECT public.split_transaction(%L,
    '[{"category":"A","amount_minor":5000},{"category":"B","amount_minor":5000}]')$q$, tx),
    'not found', 'a stranger cannot split someone''s entry');
  PERFORM ff_test.refused(format(
    $q$SELECT public.record_goal_contribution(%L, 1, current_date)$q$, goal),
    'not found', 'a stranger cannot add to someone''s goal');

  -- 7 and 2. Names, removal and invites
  PERFORM ff_test.login(a);
  fam := public.create_household('Family');
  INSERT INTO public.accounts (id, household_id, name, account_type, visibility,
    currency_code, opening_balance_minor)
  VALUES (joint, fam, 'Joint', 'bank', 'shared', 'INR', 1000);
  tok := public.create_household_invite(fam, 'B@example.test', 'admin');
  tok_again := public.create_household_invite(fam, 'b@example.test', 'admin');
  PERFORM ff_test.login(b);
  PERFORM ff_test.check_((SELECT count(*) FROM public.household_member_names(fam)) = 0,
    'an outsider sees no names');
  PERFORM public.accept_household_invite(tok);
  tok_c := public.create_household_invite(fam, 'c@example.test', 'admin');
  PERFORM ff_test.check_((SELECT string_agg(display_name, ',' ORDER BY display_name)
    FROM public.household_member_names(fam)) = 'Asha,Bharat', 'members see each other''s names');
  INSERT INTO public.transactions (household_id, transaction_type, account_id,
    amount_minor, currency_code, category_name, created_by)
  VALUES (fam, 'expense', joint, 100, 'INR', 'x', b);
  INSERT INTO public.savings_goals (household_id, name, target_amount_minor,
    currency_code, created_by, plan_scope, owner_user_id)
  VALUES (fam, 'B own goal', 1000, 'INR', b, 'personal', b);
  INSERT INTO public.goal_milestones (goal_id, household_id, title, target_amount_minor, created_by)
  SELECT id, household_id, 'Half', 500, b FROM public.savings_goals WHERE name = 'B own goal';
  PERFORM ff_test.login(a);
  PERFORM public.remove_household_member(fam, b);
  SET CONSTRAINTS ALL IMMEDIATE;
  PERFORM ff_test.check_((SELECT count(*) FROM public.household_members
    WHERE household_id = fam) = 1, 'a member can be removed');
  PERFORM ff_test.check_(ff_test.balance('Joint') = 900, 'what they added to the family stays');
  PERFORM ff_test.login(b);
  PERFORM ff_test.check_((SELECT count(*) FROM public.savings_goals g
    JOIN public.goal_milestones m ON m.goal_id = g.id
    WHERE g.household_id = pb AND m.household_id = pb) = 1,
    'their own goal and its milestone move to their Personal Workspace');
  PERFORM ff_test.refused(format('SELECT public.accept_household_invite(%L)', tok_again),
    'invalid, expired', 'a removed member cannot rejoin with a spare invite');
  PERFORM ff_test.login(c);
  PERFORM ff_test.refused(format('SELECT public.accept_household_invite(%L)', tok_c),
    'invalid, expired', 'an invite made by a removed admin no longer works');
  PERFORM ff_test.login(a);
  tok := public.create_household_invite(fam, 'b@example.test', 'member');
  PERFORM ff_test.login(b);
  PERFORM public.accept_household_invite(tok);
  PERFORM ff_test.check_(true, 'a fresh invite lets them back in');
  RESET ROLE;

  -- 9. Balances match a plain sum of the ledger
  PERFORM ff_test.check_(NOT EXISTS (
    SELECT 1 FROM public.account_balances v
    WHERE v.current_balance_minor <> v.opening_balance_minor + coalesce((
      SELECT sum(d.x) FROM (
        SELECT CASE WHEN transaction_type = 'income' THEN amount_minor ELSE -amount_minor END AS x
        FROM public.transactions WHERE account_id = v.id
        UNION ALL
        SELECT amount_minor FROM public.transactions
        WHERE transfer_account_id = v.id) d), 0)),
    'balances agree with the ledger');
  PERFORM ff_test.check_(NOT has_table_privilege('anon', 'public.transaction_bills', 'SELECT')
    AND NOT has_table_privilege('authenticated', 'public.transaction_category_changes', 'INSERT'),
    'unused privileges are gone');
END $$;

DO $$ BEGIN RAISE NOTICE 'ALL CODE REVIEW FIX CHECKS PASSED'; END $$;
ROLLBACK;
