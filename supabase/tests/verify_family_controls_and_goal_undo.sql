-- Verification for migration 20261230000100_family_controls_and_goal_undo.sql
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
  a uuid := gen_random_uuid(); b uuid := gen_random_uuid(); c uuid := gen_random_uuid(); d uuid := gen_random_uuid();
  pa uuid; fam uuid; bank uuid := gen_random_uuid(); bank2 uuid := gen_random_uuid(); joint uuid := gen_random_uuid();
  goal uuid; fgoal uuid; c1 uuid; c2 uuid; c3 uuid; tx uuid; tok text; tok2 text; inv uuid; n integer;
  v_day date; v_bad integer;
BEGIN
  INSERT INTO auth.users (id, email) VALUES (a, 'fa@example.test'), (b, 'fb@example.test'),
    (c, 'fc@example.test'), (d, 'fd@example.test');
  SELECT id INTO pa FROM public.households WHERE personal_owner_user_id = a;
  SET LOCAL ROLE authenticated;
  PERFORM ff_test.login(a);
  INSERT INTO public.accounts (id, household_id, name, account_type, visibility,
    owner_user_id, currency_code, opening_balance_minor) VALUES
    (bank, pa, 'Bank', 'bank', 'personal', a, 'INR', 1000000),
    (bank2, pa, 'Savings', 'bank', 'personal', a, 'INR', 0);

  -- 1. Undo a contribution
  INSERT INTO public.savings_goals (household_id, name, target_amount_minor,
    currency_code, created_by, plan_scope, owner_user_id)
  VALUES (pa, 'Trip', 30000, 'INR', a, 'personal', a) RETURNING id INTO goal;
  c1 := public.record_goal_contribution(goal, 20000, current_date, NULL, 'moved', bank, bank2);
  c2 := public.record_goal_contribution(goal, 10000, current_date, NULL, 'set_aside', bank, NULL);
  PERFORM ff_test.check_((SELECT status FROM public.savings_goals WHERE id = goal) = 'completed', 'the goal is reached');
  PERFORM ff_test.login(b);
  PERFORM ff_test.refused(format('SELECT public.remove_goal_contribution(%L)', c1), 'not found', 'a stranger cannot undo it');
  PERFORM ff_test.login(a);
  PERFORM public.remove_goal_contribution(c1);
  PERFORM ff_test.check_(ff_test.balance('Bank') = 1000000 AND ff_test.balance('Savings') = 0
    AND (SELECT count(*) FROM public.transactions WHERE reversal_of_id IS NOT NULL) = 1,
    'undoing brings the money back with a reversal');
  PERFORM ff_test.check_((SELECT current_amount_minor = 10000 AND status = 'active'
    FROM public.savings_goals WHERE id = goal), 'and takes it off the goal, which is open again');
  PERFORM ff_test.refused(format('SELECT public.remove_goal_contribution(%L)', c1), 'not found', 'it cannot be undone twice');
  PERFORM public.remove_goal_contribution(c2);
  PERFORM ff_test.check_((SELECT current_amount_minor FROM public.savings_goals WHERE id = goal) = 0
    AND ff_test.balance('Bank') = 1000000, 'money only set aside needs no reversal');
  c3 := public.record_goal_contribution(goal, 5000, current_date, NULL, 'moved', bank, bank2);
  PERFORM public.reverse_transaction((SELECT transaction_id FROM public.goal_contributions WHERE id = c3), 'by hand');
  PERFORM public.remove_goal_contribution(c3);
  PERFORM ff_test.check_(ff_test.balance('Bank') = 1000000, 'a transfer already reversed is not reversed again');
  PERFORM ff_test.check_((SELECT count(*) FROM public.audit_events
    WHERE entity_table = 'goal_contributions' AND action = 'DELETE' AND entity_scope = 'personal') = 3, 'each undo is in the audit history');
  PERFORM public.record_goal_contribution(goal, 100, current_date);
  DELETE FROM public.savings_goals WHERE id = goal;
  PERFORM ff_test.check_(true, 'a goal with contributions can still be deleted');

  -- 2. Family
  fam := public.create_household('Family');
  INSERT INTO public.accounts (id, household_id, name, account_type, visibility, currency_code, opening_balance_minor)
  VALUES (joint, fam, 'Joint', 'bank', 'shared', 'INR', 50000);
  tok := public.create_household_invite(fam, 'fb@example.test', 'member');
  tok2 := public.create_household_invite(fam, 'fc@example.test', 'viewer');
  PERFORM ff_test.check_((SELECT count(*) FROM public.household_pending_invites(fam)) = 2, 'an owner sees waiting invites');
  PERFORM ff_test.login(b);
  PERFORM ff_test.check_((SELECT count(*) FROM public.household_pending_invites(fam)) = 0, 'an outsider sees none');
  PERFORM public.accept_household_invite(tok);
  PERFORM ff_test.check_((SELECT count(*) FROM public.household_pending_invites(fam)) = 0, 'nor does a member');
  PERFORM ff_test.login(a);
  SELECT id INTO inv FROM public.household_pending_invites(fam);
  PERFORM ff_test.login(b);
  PERFORM ff_test.refused(format('SELECT public.cancel_household_invite(%L)', inv), 'already used or cancelled', 'a member cannot cancel an invite');
  PERFORM ff_test.refused(format('SELECT public.set_household_member_role(%L,%L,%L)', fam, b, 'owner'), 'Only Family Workspace', 'a member cannot promote themselves');
  PERFORM ff_test.login(a);
  PERFORM public.cancel_household_invite(inv);
  PERFORM ff_test.login(c);
  PERFORM ff_test.refused(format('SELECT public.accept_household_invite(%L)', tok2), 'invalid, expired', 'a cancelled invite does not work');
  PERFORM ff_test.login(a);
  tok2 := public.create_household_invite(fam, 'fc@example.test', 'viewer');
  tok := public.create_household_invite(fam, 'fb@example.test', 'admin');
  PERFORM ff_test.login(c); PERFORM public.accept_household_invite(tok2);
  PERFORM ff_test.login(b);
  PERFORM ff_test.refused(format('SELECT public.accept_household_invite(%L)', tok), 'already in this workspace', 'an invite does not change a role');

  PERFORM ff_test.login(a);
  PERFORM ff_test.refused(format('SELECT public.set_household_member_role(%L,%L,%L)', fam, a, 'member'), 'needs an owner', 'the only owner cannot step down');
  PERFORM ff_test.refused(format('SELECT public.leave_household(%L)', fam), 'only owner', 'or leave');
  PERFORM ff_test.refused(format('SELECT public.leave_household(%L)', pa), 'only leave a Family', 'nobody can leave their Personal Workspace');
  PERFORM public.set_household_member_role(fam, b, 'admin');
  PERFORM ff_test.login(b);
  PERFORM ff_test.refused(format('SELECT public.set_household_member_role(%L,%L,%L)', fam, b, 'owner'), 'Admins can only', 'an admin cannot become an owner');
  PERFORM ff_test.refused(format('SELECT public.set_household_member_role(%L,%L,%L)', fam, a, 'viewer'), 'Admins can only', 'an admin cannot demote an owner');
  PERFORM ff_test.refused(format('SELECT public.set_household_member_role(%L,%L,%L)', fam, c, 'admin'), 'Admins can only', 'an admin cannot make another admin');
  PERFORM public.set_household_member_role(fam, c, 'member');
  tok := public.create_household_invite(fam, 'fd@example.test', 'admin');
  PERFORM ff_test.login(a);
  PERFORM public.set_household_member_role(fam, b, 'member');
  PERFORM ff_test.login(d);
  PERFORM ff_test.refused(format('SELECT public.accept_household_invite(%L)', tok), 'invalid, expired', 'an invite goes with the role of who made it');

  -- A family goal: who may undo what
  PERFORM ff_test.login(a);
  INSERT INTO public.savings_goals (household_id, name, target_amount_minor, currency_code, created_by)
  VALUES (fam, 'Car', 100000, 'INR', a) RETURNING id INTO fgoal;
  c1 := public.record_goal_contribution(fgoal, 100, current_date);
  PERFORM ff_test.login(b);
  c2 := public.record_goal_contribution(fgoal, 200, current_date);
  PERFORM ff_test.refused(format('SELECT public.remove_goal_contribution(%L)', c1), 'Only the person', 'a member cannot undo someone else''s');
  PERFORM ff_test.login(a);
  PERFORM public.remove_goal_contribution(c2);
  PERFORM ff_test.check_((SELECT current_amount_minor FROM public.savings_goals WHERE id = fgoal) = 100, 'an owner can undo a member''s');

  -- 3. Budgets
  PERFORM ff_test.login(b);
  INSERT INTO public.budgets (household_id, category_name, currency_code, limit_minor, month_start, created_by)
  VALUES (fam, 'Food', 'INR', 100, DATE '2026-12-01', b), (fam, 'Fuel', 'INR', 100, DATE '2026-12-01', b),
         (fam, 'food', 'INR', 100, DATE '2027-01-01', b);
  PERFORM ff_test.refused(format($q$INSERT INTO public.budgets (household_id, category_name, currency_code, limit_minor, month_start, created_by)
    VALUES (%L,' food','INR',5,'2026-12-01',%L)$q$, fam, b), 'already a budget', 'the same category in other letters is refused');
  PERFORM ff_test.refused(format($q$INSERT INTO public.budgets (household_id, category_name, currency_code, limit_minor, month_start, created_by)
    VALUES (%L,'Gym','INR',5,'2026-12-01',%L),(%L,'gym','INR',5,'2026-12-01',%L)$q$, fam, b, fam, b), 'already a budget', 'also within one save');
  PERFORM ff_test.refused($q$UPDATE public.budgets SET category_name = 'FOOD' WHERE category_name = 'Fuel'$q$, 'already a budget', 'or by renaming');
  UPDATE public.budgets SET limit_minor = 900, category_name = 'FOOD' WHERE category_name = 'Food';
  PERFORM ff_test.check_(true, 'a budget can change its own amount and spelling');

  -- Leaving
  PERFORM public.leave_household(fam);
  SET CONSTRAINTS ALL IMMEDIATE;
  PERFORM ff_test.check_((SELECT count(*) FROM public.households WHERE id = fam) = 0, 'after leaving, the workspace is out of sight');
  PERFORM ff_test.login(a);
  PERFORM ff_test.check_((SELECT count(*) FROM public.household_members WHERE household_id = fam) = 2, 'and the others stay');
  PERFORM public.set_household_member_role(fam, c, 'owner');
  PERFORM public.leave_household(fam);
  PERFORM ff_test.login(c);
  PERFORM ff_test.check_((SELECT role FROM public.household_members WHERE household_id = fam) = 'owner', 'an owner can leave once there is another');

  -- 4. Balances by month against the entries themselves
  PERFORM ff_test.login(a);
  INSERT INTO public.transactions (household_id, transaction_type, account_id, transfer_account_id,
    amount_minor, currency_code, category_name, transaction_date, created_by)
  SELECT pa, (ARRAY['income', 'income', 'expense', 'transfer'])[1 + g % 4], bank,
    CASE WHEN g % 4 = 3 THEN bank2 END, 100 + g * 7, 'INR', 'x', DATE '2025-01-03' + g * 2, a
  FROM generate_series(1, 400) g;
  SELECT count(*) INTO v_bad
  FROM (SELECT (date_trunc('month', DATE '2025-01-01') + make_interval(months => m, days => -1))::date AS day
        FROM generate_series(1, 23) m UNION SELECT DATE '2026-12-10') days
  CROSS JOIN (VALUES (bank), (bank2)) accounts(acc)
  WHERE (SELECT coalesce(sum((e->>2)::bigint), 0)
         FROM jsonb_array_elements(public.monthly_balance_changes(pa, DATE '2026-12-10')) e
         WHERE (e->>0)::uuid = acc AND (e->>1)::date <= days.day)
     <> (SELECT coalesce(sum(CASE WHEN t.transfer_account_id = acc THEN t.amount_minor
                                  WHEN t.transaction_type = 'income' THEN t.amount_minor
                                  ELSE -t.amount_minor END), 0)
         FROM public.transactions t
         WHERE acc IN (t.account_id, t.transfer_account_id) AND t.transaction_date <= days.day);
  PERFORM ff_test.check_(v_bad = 0, 'month-end and today''s balances match the entries, on every date');
  PERFORM ff_test.check_(jsonb_array_length(public.monthly_balance_changes(pa, DATE '2026-12-10')) < 120, 'and far fewer rows are sent');
  PERFORM ff_test.login(b);
  PERFORM ff_test.check_(public.monthly_balance_changes(pa, DATE '2026-12-10') = '[]'::jsonb, 'a stranger gets nothing');
  RESET ROLE;
END $$;

DO $$ BEGIN RAISE NOTICE 'ALL FAMILY AND GOAL UNDO CHECKS PASSED'; END $$;
ROLLBACK;
