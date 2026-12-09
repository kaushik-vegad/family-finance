-- Verification for migration 20261212000100_budget_rollover_income_plan.sql
-- Run against a LOCAL / scratch database ONLY (tools/verify_statements_local.sh).
-- Everything happens in one transaction that is ROLLED BACK. Run as a superuser.

BEGIN;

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

-- A = owner, B = member, C = viewer, D = outsider.
INSERT INTO ff_test.ids VALUES
  ('A', gen_random_uuid()), ('B', gen_random_uuid()),
  ('C', gen_random_uuid()), ('D', gen_random_uuid());
INSERT INTO auth.users (id, email)
SELECT v, lower(k) || '@example.test' FROM ff_test.ids;

DO $$
DECLARE v_fam uuid; v_pers_a uuid; v_b uuid;
BEGIN
  INSERT INTO public.households (name, base_currency, created_by)
  VALUES ('FF Rollover Family', 'INR', ff_test.id('A')) RETURNING id INTO v_fam;
  INSERT INTO public.household_members (household_id, user_id, role) VALUES
    (v_fam, ff_test.id('A'), 'owner'),
    (v_fam, ff_test.id('B'), 'member'),
    (v_fam, ff_test.id('C'), 'viewer');
  SELECT id INTO v_pers_a FROM public.households
  WHERE workspace_type = 'personal' AND personal_owner_user_id = ff_test.id('A');
  INSERT INTO public.budgets
    (household_id, category_name, currency_code, limit_minor, month_start, created_by)
  VALUES (v_fam, 'Groceries', 'INR', 500000, date_trunc('month', current_date)::date, ff_test.id('A'))
  RETURNING id INTO v_b;
  INSERT INTO ff_test.ids VALUES ('fam', v_fam), ('pers_a', v_pers_a), ('bud', v_b);
END $$;

-- 1. Rollover flag -----------------------------------------------------------------
DO $$
BEGIN
  PERFORM ff_test.check_(
    (SELECT rollover_enabled FROM public.budgets WHERE id = ff_test.id('bud')) = false,
    'existing budgets default to rollover off');
END $$;

SELECT ff_test.login(ff_test.id('B'));
UPDATE public.budgets SET rollover_enabled = true WHERE id = ff_test.id('bud');
DO $$
BEGIN
  PERFORM ff_test.check_(
    (SELECT rollover_enabled FROM public.budgets WHERE id = ff_test.id('bud')) = true,
    'a member can turn rollover on');
END $$;
RESET ROLE;

SELECT ff_test.login(ff_test.id('C'));
DO $$
DECLARE v_n integer;
BEGIN
  UPDATE public.budgets SET rollover_enabled = false WHERE id = ff_test.id('bud');
  GET DIAGNOSTICS v_n = ROW_COUNT;
  PERFORM ff_test.check_(v_n = 0, 'a viewer cannot change rollover');
END $$;
RESET ROLE;

-- 2. Family income plans ----------------------------------------------------------------
SELECT ff_test.login(ff_test.id('B'));
INSERT INTO public.income_plans
  (household_id, month_start, currency_code, planned_minor, created_by)
VALUES (ff_test.id('fam'), date_trunc('month', current_date)::date, 'INR', 9000000, ff_test.id('B'));
DO $$
BEGIN
  PERFORM ff_test.check_(
    (SELECT planned_minor FROM public.income_plans
     WHERE household_id = ff_test.id('fam')) = 9000000,
    'a member can create a family income plan');
END $$;
SELECT ff_test.expect_error(
  format($f$INSERT INTO public.income_plans
    (household_id, month_start, currency_code, planned_minor, created_by)
    VALUES (%L, date_trunc('month', current_date)::date, 'INR', 1, %L)$f$,
    ff_test.id('fam'), ff_test.id('B')),
  'income_plans_family_unique_idx', 'one family plan per month and currency');
SELECT ff_test.expect_error(
  format($f$INSERT INTO public.income_plans
    (household_id, month_start, currency_code, planned_minor, created_by)
    VALUES (%L, (date_trunc('month', current_date) + interval '3 days')::date, 'INR', 1, %L)$f$,
    ff_test.id('fam'), ff_test.id('B')),
  'income_plans_month_start_check', 'the plan month must start on day 1');
SELECT ff_test.expect_error(
  format($f$INSERT INTO public.income_plans
    (household_id, month_start, currency_code, planned_minor, created_by)
    VALUES (%L, date_trunc('month', current_date - 40)::date, 'INR', -5, %L)$f$,
    ff_test.id('fam'), ff_test.id('B')),
  'income_plans_planned_minor_check', 'a plan cannot be negative');
UPDATE public.income_plans SET planned_minor = 9500000
WHERE household_id = ff_test.id('fam');
DO $$
BEGIN
  PERFORM ff_test.check_(
    (SELECT planned_minor FROM public.income_plans
     WHERE household_id = ff_test.id('fam')) = 9500000,
    'the planned amount can be edited');
END $$;
SELECT ff_test.expect_error(
  format($f$UPDATE public.income_plans SET household_id = %L$f$, ff_test.id('pers_a')),
  'permission denied', 'the workspace cannot be changed');
SELECT ff_test.expect_error(
  format($f$UPDATE public.income_plans SET plan_scope = 'personal', owner_user_id = %L$f$, ff_test.id('B')),
  'permission denied', 'the scope and owner cannot be changed');
SELECT ff_test.expect_error(
  $f$DELETE FROM public.income_plans$f$,
  'permission denied', 'income plans cannot be deleted');
RESET ROLE;

SELECT ff_test.login(ff_test.id('C'));
DO $$
BEGIN
  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.income_plans) = 1, 'a viewer can read the family plan');
END $$;
SELECT ff_test.expect_error(
  format($f$INSERT INTO public.income_plans
    (household_id, month_start, currency_code, planned_minor, created_by)
    VALUES (%L, date_trunc('month', current_date - 40)::date, 'INR', 100, %L)$f$,
    ff_test.id('fam'), ff_test.id('C')),
  'row-level security', 'a viewer cannot create a plan');
RESET ROLE;

SELECT ff_test.login(ff_test.id('D'));
DO $$
BEGIN
  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.income_plans) = 0, 'an outsider sees no income plans');
END $$;
RESET ROLE;

-- 3. Personal income plans -----------------------------------------------------------------
SELECT ff_test.login(ff_test.id('A'));
INSERT INTO public.income_plans
  (household_id, month_start, currency_code, planned_minor, plan_scope, owner_user_id, created_by)
VALUES (ff_test.id('pers_a'), date_trunc('month', current_date)::date, 'INR', 7000000,
        'personal', ff_test.id('A'), ff_test.id('A'));
DO $$
BEGIN
  PERFORM ff_test.check_(true, 'an owner can create a personal plan in their Personal Workspace');
END $$;
SELECT ff_test.expect_error(
  format($f$INSERT INTO public.income_plans
    (household_id, month_start, currency_code, planned_minor, plan_scope, owner_user_id, created_by)
    VALUES (%L, date_trunc('month', current_date - 40)::date, 'INR', 1, 'personal', %L, %L)$f$,
    ff_test.id('fam'), ff_test.id('A'), ff_test.id('A')),
  'row-level security', 'a personal plan cannot be stored in a family workspace');
RESET ROLE;

SELECT ff_test.login(ff_test.id('B'));
DO $$
BEGIN
  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.income_plans WHERE plan_scope = 'personal') = 0,
    'another member cannot see a personal plan');
END $$;
RESET ROLE;

-- 4. Audit -----------------------------------------------------------------------------------
DO $$
BEGIN
  PERFORM ff_test.check_(
    EXISTS (SELECT 1 FROM public.audit_events
            WHERE entity_table = 'income_plans' AND entity_scope = 'family'
              AND action = 'INSERT' AND actor_user_id = ff_test.id('B')),
    'a family income plan is audited as family');
  PERFORM ff_test.check_(
    EXISTS (SELECT 1 FROM public.audit_events
            WHERE entity_table = 'income_plans' AND entity_scope = 'personal'
              AND entity_owner_user_id = ff_test.id('A')),
    'a personal income plan is audited as personal for its owner');
END $$;

DO $$ BEGIN RAISE NOTICE 'ALL ROLLOVER AND INCOME PLAN CHECKS PASSED'; END $$;

ROLLBACK;
