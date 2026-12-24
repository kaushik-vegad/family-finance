-- Verification for migration 20261211000100_categories.sql
-- Run against a LOCAL / scratch database ONLY (tools/verify_statements_local.sh).
-- Everything happens in one transaction that is ROLLED BACK. Run as a superuser.

BEGIN;

-- These checks use accounts that start with no money in them. The rule
-- that refuses spending beyond a balance is tested on its own in
-- verify_spend_within_balance.sql, so it is switched off here (inside
-- this transaction only; everything is rolled back at the end).
DO $$ BEGIN
  IF EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = 'transactions_spend_within_balance') THEN
    ALTER TABLE public.transactions DISABLE TRIGGER transactions_spend_within_balance;
  END IF;
END $$;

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
DECLARE v_fam uuid; v_bank uuid;
BEGIN
  INSERT INTO public.households (name, base_currency, created_by)
  VALUES ('FF Categories Family', 'INR', ff_test.id('A')) RETURNING id INTO v_fam;
  INSERT INTO public.household_members (household_id, user_id, role) VALUES
    (v_fam, ff_test.id('A'), 'owner'),
    (v_fam, ff_test.id('B'), 'member'),
    (v_fam, ff_test.id('C'), 'viewer');
  INSERT INTO public.accounts (household_id, name, account_type, visibility, currency_code)
  VALUES (v_fam, 'Shared bank', 'bank', 'shared', 'INR') RETURNING id INTO v_bank;
  -- Existing free-text categories, including odd spacing/case and a transfer.
  INSERT INTO public.transactions
    (household_id, account_id, transaction_type, amount_minor, currency_code,
     category_name, transaction_date, created_by)
  VALUES
    (v_fam, v_bank, 'expense', 1000, 'INR', 'groceries', current_date, ff_test.id('A')),
    (v_fam, v_bank, 'expense', 500, 'INR', ' Chai Stall ', current_date, ff_test.id('A')),
    (v_fam, v_bank, 'income', 90000, 'INR', 'Salary', current_date, ff_test.id('A'));
  INSERT INTO public.budgets
    (household_id, category_name, currency_code, limit_minor, month_start, created_by)
  VALUES (v_fam, 'Pet Food', 'INR', 100000, date_trunc('month', current_date)::date, ff_test.id('A'));
  INSERT INTO ff_test.ids VALUES ('fam', v_fam), ('bank', v_bank);
END $$;

-- 1. Permissions --------------------------------------------------------------------
SELECT ff_test.login(ff_test.id('C'));
SELECT ff_test.expect_error(
  format('SELECT public.ensure_categories(%L)', ff_test.id('fam')),
  'cannot change', 'a viewer cannot seed categories');
RESET ROLE;

SELECT ff_test.login(ff_test.id('D'));
SELECT ff_test.expect_error(
  format('SELECT public.ensure_categories(%L)', ff_test.id('fam')),
  'cannot change', 'an outsider cannot seed categories');
RESET ROLE;

-- 2. Seeding + import -------------------------------------------------------------------
SELECT ff_test.login(ff_test.id('B'));
DO $$
DECLARE v_added integer;
BEGIN
  SELECT public.ensure_categories(ff_test.id('fam')) INTO v_added;
  PERFORM ff_test.check_(v_added > 60, 'defaults were added (' || v_added || ')');
  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.categories
     WHERE household_id = ff_test.id('fam') AND lower(name) = 'groceries') = 1,
    'existing "groceries" matches the default Groceries (no duplicate)');
  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.categories
     WHERE household_id = ff_test.id('fam') AND kind = 'income'
       AND lower(name) = 'salary') = 1,
    'Salary exists once as income');
  PERFORM ff_test.check_(
    EXISTS (SELECT 1 FROM public.categories
            WHERE household_id = ff_test.id('fam') AND name = 'Chai Stall'
              AND kind = 'expense' AND group_name = 'My categories'),
    'an unknown transaction category is imported, trimmed');
  PERFORM ff_test.check_(
    EXISTS (SELECT 1 FROM public.categories
            WHERE household_id = ff_test.id('fam') AND name = 'Pet Food'
              AND kind = 'expense'),
    'a budget-only category is imported');
  PERFORM ff_test.check_(
    NOT EXISTS (SELECT 1 FROM public.categories
                WHERE household_id = ff_test.id('fam') AND lower(name) = 'transfer'),
    'transfers are not imported as a category');
END $$;

-- Idempotent
DO $$
BEGIN
  PERFORM ff_test.check_(
    public.ensure_categories(ff_test.id('fam')) = 0,
    'running ensure_categories again adds nothing');
END $$;
RESET ROLE;

-- 3. Existing data untouched ---------------------------------------------------------------
DO $$
BEGIN
  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.transactions
     WHERE household_id = ff_test.id('fam') AND category_name = 'groceries') = 1
    AND (SELECT count(*) FROM public.transactions
         WHERE household_id = ff_test.id('fam') AND category_name = ' Chai Stall ') = 1,
    'transaction category text is unchanged');
END $$;

-- 4. Client access --------------------------------------------------------------------------
SELECT ff_test.login(ff_test.id('C'));
DO $$
BEGIN
  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.categories) > 60, 'a viewer can read categories');
END $$;
SELECT ff_test.expect_error(
  format($f$INSERT INTO public.categories (household_id, name, kind, created_by)
            VALUES (%L, 'Viewer Cat', 'expense', %L)$f$, ff_test.id('fam'), ff_test.id('C')),
  'row-level security', 'a viewer cannot add a category');
RESET ROLE;

SELECT ff_test.login(ff_test.id('D'));
DO $$
BEGIN
  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.categories) = 0, 'an outsider sees no categories');
END $$;
RESET ROLE;

SELECT ff_test.login(ff_test.id('B'));
INSERT INTO public.categories (household_id, name, kind, group_name, created_by)
VALUES (ff_test.id('fam'), 'Chess Club', 'expense', 'Hobbies', ff_test.id('B'));
SELECT ff_test.expect_error(
  format($f$INSERT INTO public.categories (household_id, name, kind, created_by)
            VALUES (%L, ' CHESS club', 'expense', %L)$f$, ff_test.id('fam'), ff_test.id('B')),
  'categories_unique_name_idx', 'duplicate names differing by case/space are rejected');
SELECT ff_test.expect_error(
  format($f$INSERT INTO public.categories (household_id, name, kind, created_by, is_default)
            VALUES (%L, 'Sneaky', 'expense', %L, true)$f$, ff_test.id('fam'), ff_test.id('B')),
  'permission denied', 'clients cannot set the default flag');
SELECT ff_test.expect_error(
  format($f$UPDATE public.categories SET name = 'Renamed' WHERE household_id = %L$f$, ff_test.id('fam')),
  'permission denied', 'names cannot be edited by clients');
SELECT ff_test.expect_error(
  format($f$DELETE FROM public.categories WHERE household_id = %L$f$, ff_test.id('fam')),
  'permission denied', 'clients cannot delete categories');
UPDATE public.categories SET is_active = false
WHERE household_id = ff_test.id('fam') AND name = 'Chess Club';
DO $$
BEGIN
  PERFORM ff_test.check_(
    EXISTS (SELECT 1 FROM public.categories WHERE name = 'Chess Club' AND is_active = false),
    'a category can be hidden');
END $$;
RESET ROLE;

DO $$ BEGIN RAISE NOTICE 'ALL CATEGORY CHECKS PASSED'; END $$;

ROLLBACK;
