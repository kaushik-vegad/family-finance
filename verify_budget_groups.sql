-- Verification for migration 20261224000100_budget_groups.sql
-- LOCAL / scratch database only (tools/verify_statements_local.sh). Rolled back.

BEGIN;

CREATE SCHEMA ff_test;
GRANT USAGE ON SCHEMA ff_test TO PUBLIC;
CREATE TABLE ff_test.ids (k text PRIMARY KEY, v uuid NOT NULL);
CREATE TABLE ff_test.nums (k text PRIMARY KEY, n integer NOT NULL);
GRANT ALL ON ff_test.ids, ff_test.nums TO PUBLIC;

CREATE FUNCTION ff_test.id(p_k text) RETURNS uuid LANGUAGE sql STABLE AS
$$ SELECT v FROM ff_test.ids WHERE k = p_k $$;
GRANT EXECUTE ON FUNCTION ff_test.id(text) TO PUBLIC;
CREATE FUNCTION ff_test.num(p_k text) RETURNS integer LANGUAGE sql STABLE AS
$$ SELECT n FROM ff_test.nums WHERE k = p_k $$;
GRANT EXECUTE ON FUNCTION ff_test.num(text) TO PUBLIC;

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

INSERT INTO ff_test.ids VALUES ('A', gen_random_uuid()), ('C', gen_random_uuid());
INSERT INTO auth.users (id, email) SELECT v, lower(k) || '@example.test' FROM ff_test.ids;
DO $$
DECLARE v_fam uuid;
BEGIN
  INSERT INTO public.households (name, base_currency, created_by)
  VALUES ('FF Budget Family', 'INR', ff_test.id('A')) RETURNING id INTO v_fam;
  INSERT INTO public.household_members (household_id, user_id, role) VALUES
    (v_fam, ff_test.id('A'), 'owner'), (v_fam, ff_test.id('C'), 'viewer');
  INSERT INTO ff_test.ids VALUES ('fam', v_fam);
END $$;

SELECT ff_test.login(ff_test.id('A'));
DO $$
DECLARE v_id uuid; v_old uuid;
BEGIN
  INSERT INTO public.budgets (household_id, category_name, currency_code, limit_minor,
    month_start, created_by, plan_scope)
  VALUES (ff_test.id('fam'), 'Groceries', 'INR', 100000, date_trunc('month', current_date)::date,
    ff_test.id('A'), 'family') RETURNING id INTO v_old;
  PERFORM ff_test.check_((SELECT budget_group FROM public.budgets WHERE id = v_old) = 'flexible',
    'a budget saved without a group is flexible');

  INSERT INTO public.budgets (household_id, category_name, currency_code, limit_minor,
    month_start, created_by, plan_scope, budget_group, target_minor, target_date, rollover_enabled)
  VALUES (ff_test.id('fam'), 'Health insurance', 'INR', 150000, date_trunc('month', current_date)::date,
    ff_test.id('A'), 'family', 'occasional', 1800000, DATE '2027-03-01', true) RETURNING id INTO v_id;
  PERFORM ff_test.check_((SELECT budget_group = 'occasional' AND target_minor = 1800000
    AND target_date = DATE '2027-03-01' FROM public.budgets WHERE id = v_id),
    'an occasional budget keeps its target and date');

  UPDATE public.budgets SET budget_group = 'fixed' WHERE id = v_old;
  PERFORM ff_test.check_((SELECT budget_group FROM public.budgets WHERE id = v_old) = 'fixed',
    'the owner can move a budget to another group');
END $$;
SELECT ff_test.expect_error($q$
  UPDATE public.budgets SET budget_group = 'weekly' WHERE category_name = 'Groceries'
$q$, 'budgets_budget_group_check', 'an unknown group is refused');
SELECT ff_test.expect_error($q$
  UPDATE public.budgets SET target_minor = 0 WHERE category_name = 'Health insurance'
$q$, 'budgets_target_check', 'a zero target is refused');
RESET ROLE;

SELECT ff_test.login(ff_test.id('C'));
DO $$
DECLARE v_count integer;
BEGIN
  UPDATE public.budgets SET budget_group = 'occasional' WHERE category_name = 'Groceries';
  GET DIAGNOSTICS v_count = ROW_COUNT;
  PERFORM ff_test.check_(v_count = 0, 'a viewer cannot change a group');
END $$;
RESET ROLE;

DO $$ BEGIN RAISE NOTICE 'ALL BUDGET GROUP CHECKS PASSED'; END $$;
ROLLBACK;
