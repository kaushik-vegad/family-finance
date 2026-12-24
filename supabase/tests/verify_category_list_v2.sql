-- Verification for migration 20270103000100_category_list_v2.sql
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

-- A = owner of an old workspace and of a new one, B = viewer.
INSERT INTO ff_test.ids VALUES ('A', gen_random_uuid()), ('B', gen_random_uuid());
INSERT INTO auth.users (id, email)
SELECT v, lower(k) || '@example.test' FROM ff_test.ids;

DO $$
DECLARE v_old uuid; v_new uuid;
BEGIN
  INSERT INTO public.households (name, base_currency, created_by)
  VALUES ('FF Old list', 'INR', ff_test.id('A')) RETURNING id INTO v_old;
  INSERT INTO public.households (name, base_currency, created_by)
  VALUES ('FF New list', 'INR', ff_test.id('A')) RETURNING id INTO v_new;
  INSERT INTO public.household_members (household_id, user_id, role) VALUES
    (v_old, ff_test.id('A'), 'owner'), (v_new, ff_test.id('A'), 'owner'),
    (v_new, ff_test.id('B'), 'viewer');
  -- A workspace as the old list left it, plus one category of the person's own.
  INSERT INTO public.categories
    (household_id, name, kind, group_name, icon, sort_order, is_default, created_by)
  VALUES
    (v_old, 'Milk & Vegetables', 'expense', 'Food', 'eco', 14, true, ff_test.id('A')),
    (v_old, 'Home Loan EMI', 'expense', 'Home', 'account_balance', 25, true, ff_test.id('A')),
    (v_old, 'Health Insurance', 'expense', 'Health', 'health_and_safety', 43, true, ff_test.id('A')),
    (v_old, 'Hobbies', 'expense', 'Lifestyle', 'palette', 66, true, ff_test.id('A')),
    (v_old, 'Groceries', 'expense', 'Food', 'shopping_basket', 10, true, ff_test.id('A')),
    (v_old, 'Chai Stall', 'expense', 'My categories', NULL, 1000, false, ff_test.id('A'));
  INSERT INTO ff_test.ids VALUES ('old', v_old), ('new', v_new);
END $$;

-- 1. The list itself ------------------------------------------------------------------
DO $$
BEGIN
  PERFORM ff_test.check_(
    (SELECT count(*) FROM private.default_categories()) = 74, 'the list has 74 categories');
  PERFORM ff_test.check_(
    (SELECT count(DISTINCT (kind, lower(name))) FROM private.default_categories()) = 74,
    'no name appears twice');
  PERFORM ff_test.check_(
    NOT EXISTS (SELECT 1 FROM private.default_categories() WHERE lower(name) = 'milk & vegetables'),
    'Milk & Vegetables is no longer a default');
  PERFORM ff_test.check_(
    (SELECT count(*) FROM private.default_categories() WHERE grp = 'Loans & EMIs') = 4
    AND (SELECT count(*) FROM private.default_categories() WHERE grp = 'Insurance') = 3,
    'EMIs and insurance each sit in one group');
  PERFORM ff_test.check_(
    NOT EXISTS (SELECT 1 FROM private.default_categories() WHERE grp = 'Lifestyle'),
    'Lifestyle is split up');
END $$;

-- 2. A new workspace gets the whole list ------------------------------------------------
SELECT ff_test.login(ff_test.id('B'));
SELECT ff_test.expect_error(
  format('SELECT public.ensure_categories(%L)', ff_test.id('new')),
  'cannot change', 'a viewer still cannot seed categories');
RESET ROLE;
SELECT ff_test.login(ff_test.id('A'));
SELECT ff_test.expect_error(
  'SELECT * FROM private.apply_default_categories()', 'permission denied',
  'the app cannot run the update itself');
RESET ROLE;

SELECT ff_test.login(ff_test.id('A'));
DO $$
DECLARE v_added integer;
BEGIN
  SELECT public.ensure_categories(ff_test.id('new')) INTO v_added;
  PERFORM ff_test.check_(v_added = 74, 'a new workspace gets all 74 (' || v_added || ')');
  PERFORM ff_test.check_(
    EXISTS (SELECT 1 FROM public.categories WHERE household_id = ff_test.id('new')
            AND name = 'Milk & Dairy' AND group_name = 'Food' AND icon = 'local_drink'),
    'Milk & Dairy is in Food');
  PERFORM ff_test.check_(
    EXISTS (SELECT 1 FROM public.categories WHERE household_id = ff_test.id('new')
            AND name = 'Household Contribution' AND group_name = 'Family'),
    'Household Contribution is in Family');
  PERFORM ff_test.check_(
    EXISTS (SELECT 1 FROM public.categories WHERE household_id = ff_test.id('new')
            AND name = 'Family Contribution' AND kind = 'income'),
    'Family Contribution is an income');
END $$;
RESET ROLE;

-- 3. An old workspace is brought up to the list ----------------------------------------
DO $$
DECLARE r record; r2 record;
BEGIN
  SELECT * INTO r FROM private.apply_default_categories();
  PERFORM ff_test.check_(r.added = 74 - 4, 'the old workspace gets the 70 it was missing (' || r.added || ')');
  PERFORM ff_test.check_(r.hidden = 1, 'one category hidden');
  PERFORM ff_test.check_(
    (SELECT group_name FROM public.categories WHERE household_id = ff_test.id('old')
     AND name = 'Home Loan EMI') = 'Loans & EMIs', 'Home Loan EMI moved to Loans & EMIs');
  PERFORM ff_test.check_(
    (SELECT group_name FROM public.categories WHERE household_id = ff_test.id('old')
     AND name = 'Health Insurance') = 'Insurance', 'Health Insurance moved to Insurance');
  PERFORM ff_test.check_(
    (SELECT group_name FROM public.categories WHERE household_id = ff_test.id('old')
     AND name = 'Hobbies') = 'Fun & Travel', 'Hobbies moved to Fun & Travel');
  PERFORM ff_test.check_(
    (SELECT is_active FROM public.categories WHERE household_id = ff_test.id('old')
     AND name = 'Milk & Vegetables') = false, 'Milk & Vegetables is hidden, not deleted');
  PERFORM ff_test.check_(
    (SELECT group_name FROM public.categories WHERE household_id = ff_test.id('old')
     AND name = 'Chai Stall') = 'My categories', 'the person''s own category is left alone');
  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.categories WHERE household_id = ff_test.id('old')
     AND lower(name) = 'groceries') = 1, 'Groceries is not added twice');

  SELECT * INTO r2 FROM private.apply_default_categories();
  PERFORM ff_test.check_(r2.added = 0 AND r2.moved = 0 AND r2.hidden = 0,
    'running it again changes nothing');
END $$;

DO $$ BEGIN RAISE NOTICE 'ALL CATEGORY LIST V2 CHECKS PASSED'; END $$;

ROLLBACK;
