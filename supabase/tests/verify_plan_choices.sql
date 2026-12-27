-- Verification for migration 20270106000100_plan_choices.sql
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
  a uuid := gen_random_uuid(); b uuid := gen_random_uuid(); v uuid := gen_random_uuid(); x uuid := gen_random_uuid();
  f uuid := gen_random_uuid(); n bigint;
BEGIN
  INSERT INTO auth.users (id, email, raw_user_meta_data) VALUES
    (a, 'pa@example.test', '{"full_name":"Asha"}'), (b, 'pb@example.test', '{"full_name":"Bharat"}'),
    (v, 'pv@example.test', '{"full_name":"Vina"}'), (x, 'px@example.test', '{"full_name":"Xen"}');
  INSERT INTO public.households (id, name, created_by, workspace_type) VALUES (f, 'Family', a, 'family');
  INSERT INTO public.household_members (household_id, user_id, role) VALUES (f, a, 'owner'), (f, b, 'member'), (f, v, 'viewer')
    ON CONFLICT DO NOTHING;
  SET LOCAL ROLE authenticated;
  PERFORM ff_test.login(a);
  INSERT INTO public.plan_choices VALUES (f, 'safety', '6'), (f, 'bucket:rent', 'needs');
  PERFORM ff_test.login(b);
  PERFORM ff_test.check_((SELECT value FROM public.plan_choices WHERE household_id = f AND choice = 'safety') = '6', 'the family sees the choice');
  INSERT INTO public.plan_choices VALUES (f, 'safety', '3'), (f, 'bucket:toys', 'wants')
    ON CONFLICT (household_id, choice) DO UPDATE SET household_id = excluded.household_id, choice = excluded.choice, value = excluded.value;
  PERFORM ff_test.check_((SELECT value FROM public.plan_choices WHERE household_id = f AND choice = 'safety') = '3', 'and can change it');
  PERFORM ff_test.check_((SELECT count(*) FROM public.plan_choices WHERE household_id = f) = 3, 'without undoing the others');
  DELETE FROM public.plan_choices WHERE household_id = f AND choice = 'bucket:toys';
  PERFORM ff_test.check_((SELECT count(*) FROM public.plan_choices WHERE household_id = f) = 2, 'or take one back');
  PERFORM ff_test.refused(format('INSERT INTO public.plan_choices VALUES (%L, ''other'', ''1'')', f), 'plan_choices_choice_check', 'only known choices');
  PERFORM ff_test.refused(format('INSERT INTO public.plan_choices VALUES (%L, ''extra'', %L)', f, repeat('9', 41)), 'check', 'and short values');

  PERFORM ff_test.login(v);
  PERFORM ff_test.check_((SELECT count(*) FROM public.plan_choices WHERE household_id = f) = 2, 'a viewer can look');
  PERFORM ff_test.refused(format('INSERT INTO public.plan_choices VALUES (%L, ''extra'', ''1'')', f), 'row-level security', 'but not add');
  UPDATE public.plan_choices SET value = '6' WHERE household_id = f;
  GET DIAGNOSTICS n = ROW_COUNT;
  PERFORM ff_test.check_(n = 0, 'or change');
  DELETE FROM public.plan_choices WHERE household_id = f;
  GET DIAGNOSTICS n = ROW_COUNT;
  PERFORM ff_test.check_(n = 0, 'or delete');

  PERFORM ff_test.login(x);
  PERFORM ff_test.check_((SELECT count(*) FROM public.plan_choices) = 0, 'a stranger sees nothing');
  PERFORM ff_test.refused(format('INSERT INTO public.plan_choices VALUES (%L, ''extra'', ''1'')', f), 'row-level security', 'and cannot add');
  RAISE NOTICE 'ALL PLAN CHOICE CHECKS PASSED';
END $$;

ROLLBACK;
