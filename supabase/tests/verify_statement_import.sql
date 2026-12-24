-- Verification for migration 20261213000100_statement_import_rules.sql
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
DECLARE v_fam uuid; v_pers_a uuid; v_bank uuid; v_pbank uuid;
BEGIN
  INSERT INTO public.households (name, base_currency, created_by)
  VALUES ('FF Import Family', 'INR', ff_test.id('A')) RETURNING id INTO v_fam;
  INSERT INTO public.household_members (household_id, user_id, role) VALUES
    (v_fam, ff_test.id('A'), 'owner'),
    (v_fam, ff_test.id('B'), 'member'),
    (v_fam, ff_test.id('C'), 'viewer');
  INSERT INTO public.accounts (household_id, name, account_type, visibility, currency_code)
  VALUES (v_fam, 'Shared bank', 'bank', 'shared', 'INR') RETURNING id INTO v_bank;
  SELECT id INTO v_pers_a FROM public.households
  WHERE workspace_type = 'personal' AND personal_owner_user_id = ff_test.id('A');
  INSERT INTO public.accounts (household_id, name, account_type, visibility, owner_user_id, currency_code)
  VALUES (v_pers_a, 'A personal bank', 'bank', 'personal', ff_test.id('A'), 'INR')
  RETURNING id INTO v_pbank;
  INSERT INTO ff_test.ids VALUES
    ('fam', v_fam), ('pers_a', v_pers_a), ('bank', v_bank), ('pbank', v_pbank);
END $$;

-- 1. Category rules -----------------------------------------------------------------
SELECT ff_test.login(ff_test.id('B'));
INSERT INTO public.category_rules (household_id, pattern, kind, category_name, created_by)
VALUES (ff_test.id('fam'), 'swiggy', 'expense', 'Food Delivery', ff_test.id('B'));
DO $$
BEGIN
  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.category_rules) = 1, 'a member can add a rule');
END $$;
SELECT ff_test.expect_error(
  format($f$INSERT INTO public.category_rules (household_id, pattern, kind, category_name, created_by)
            VALUES (%L, ' SWIGGY ', 'expense', 'Other', %L)$f$, ff_test.id('fam'), ff_test.id('B')),
  'category_rules_unique_pattern_idx', 'one rule per pattern and kind, ignoring case and spaces');
-- The same word can be a rule for income.
INSERT INTO public.category_rules (household_id, pattern, kind, category_name, created_by)
VALUES (ff_test.id('fam'), 'swiggy', 'income', 'Refunds & Cashback', ff_test.id('B'));
SELECT ff_test.expect_error(
  format($f$INSERT INTO public.category_rules (household_id, pattern, kind, category_name, created_by)
            VALUES (%L, 'x', 'expense', 'Other', %L)$f$, ff_test.id('fam'), ff_test.id('B')),
  'category_rules_pattern_check', 'a pattern needs at least 2 characters');
SELECT ff_test.expect_error(
  format($f$INSERT INTO public.category_rules (household_id, pattern, kind, category_name, created_by)
            VALUES (%L, 'abc', 'transfer', 'Other', %L)$f$, ff_test.id('fam'), ff_test.id('B')),
  'category_rules_kind_check', 'a rule is for expense or income only');
UPDATE public.category_rules SET category_name = 'Dining' WHERE pattern = 'swiggy' AND kind = 'expense';
DO $$
BEGIN
  PERFORM ff_test.check_(
    (SELECT category_name FROM public.category_rules WHERE pattern = 'swiggy' AND kind = 'expense') = 'Dining',
    'a rule can be pointed at another category');
END $$;
SELECT ff_test.expect_error(
  $f$UPDATE public.category_rules SET pattern = 'changed'$f$,
  'permission denied', 'the pattern itself cannot be edited');
RESET ROLE;

SELECT ff_test.login(ff_test.id('C'));
DO $$
DECLARE v_n integer;
BEGIN
  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.category_rules) = 2, 'a viewer can read rules');
  DELETE FROM public.category_rules;
  GET DIAGNOSTICS v_n = ROW_COUNT;
  PERFORM ff_test.check_(v_n = 0, 'a viewer cannot delete rules');
END $$;
SELECT ff_test.expect_error(
  format($f$INSERT INTO public.category_rules (household_id, pattern, kind, category_name, created_by)
            VALUES (%L, 'zomato', 'expense', 'Food Delivery', %L)$f$, ff_test.id('fam'), ff_test.id('C')),
  'row-level security', 'a viewer cannot add a rule');
RESET ROLE;

SELECT ff_test.login(ff_test.id('D'));
DO $$
BEGIN
  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.category_rules) = 0, 'an outsider sees no rules');
END $$;
RESET ROLE;

SELECT ff_test.login(ff_test.id('B'));
DO $$
DECLARE v_n integer;
BEGIN
  DELETE FROM public.category_rules WHERE kind = 'income';
  GET DIAGNOSTICS v_n = ROW_COUNT;
  PERFORM ff_test.check_(v_n = 1, 'a member can delete a rule');
END $$;
RESET ROLE;

-- 2. Import history -------------------------------------------------------------------
SELECT ff_test.login(ff_test.id('B'));
INSERT INTO public.statement_imports
  (household_id, account_id, file_name, rows_in_file, imported_count, duplicate_count,
   skipped_count, imported_expense_minor, imported_income_minor, created_by)
VALUES (ff_test.id('fam'), ff_test.id('bank'), 'dec.csv', 40, 30, 8, 2, 1500000, 8500000, ff_test.id('B'));
DO $$
BEGIN
  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.statement_imports) = 1, 'a member can record an import');
END $$;
SELECT ff_test.expect_error(
  format($f$INSERT INTO public.statement_imports
    (household_id, account_id, rows_in_file, imported_count, duplicate_count, skipped_count,
     imported_expense_minor, imported_income_minor, created_by)
    VALUES (%L, %L, 1, 1, 0, 0, 1, 0, %L)$f$, ff_test.id('fam'), ff_test.id('pbank'), ff_test.id('B')),
  'row-level security', 'an import cannot point at someone else''s personal account');
SELECT ff_test.expect_error(
  $f$UPDATE public.statement_imports SET imported_count = 0$f$,
  'permission denied', 'the history cannot be edited');
SELECT ff_test.expect_error(
  $f$DELETE FROM public.statement_imports$f$,
  'permission denied', 'the history cannot be deleted');
SELECT ff_test.expect_error(
  format($f$INSERT INTO public.statement_imports
    (household_id, account_id, rows_in_file, imported_count, duplicate_count, skipped_count,
     imported_expense_minor, imported_income_minor, created_by)
    VALUES (%L, %L, 1, 1, 0, 0, -5, 0, %L)$f$, ff_test.id('fam'), ff_test.id('bank'), ff_test.id('B')),
  'statement_imports_imported_expense_minor_check', 'totals cannot be negative');
RESET ROLE;

SELECT ff_test.login(ff_test.id('C'));
DO $$
BEGIN
  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.statement_imports) = 1, 'a viewer can read the history');
END $$;
SELECT ff_test.expect_error(
  format($f$INSERT INTO public.statement_imports
    (household_id, account_id, rows_in_file, imported_count, duplicate_count, skipped_count,
     imported_expense_minor, imported_income_minor, created_by)
    VALUES (%L, %L, 1, 1, 0, 0, 1, 0, %L)$f$, ff_test.id('fam'), ff_test.id('bank'), ff_test.id('C')),
  'row-level security', 'a viewer cannot record an import');
RESET ROLE;

-- A personal account: only its owner can record or see imports for it.
SELECT ff_test.login(ff_test.id('A'));
INSERT INTO public.statement_imports
  (household_id, account_id, rows_in_file, imported_count, duplicate_count, skipped_count,
   imported_expense_minor, imported_income_minor, created_by)
VALUES (ff_test.id('pers_a'), ff_test.id('pbank'), 5, 5, 0, 0, 100, 0, ff_test.id('A'));
DO $$
BEGIN
  PERFORM ff_test.check_(true, 'an owner can record an import for their personal account');
END $$;
RESET ROLE;

SELECT ff_test.login(ff_test.id('D'));
DO $$
BEGIN
  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.statement_imports) = 0, 'an outsider sees no imports');
END $$;
RESET ROLE;

DO $$ BEGIN RAISE NOTICE 'ALL STATEMENT IMPORT CHECKS PASSED'; END $$;

ROLLBACK;
