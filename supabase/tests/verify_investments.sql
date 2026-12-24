-- Verification for migration 20261215000100_investments.sql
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
DECLARE v_fam uuid; v_pers_a uuid; v_bank uuid; v_pbank uuid;
BEGIN
  INSERT INTO public.households (name, base_currency, created_by)
  VALUES ('FF Investments Family', 'INR', ff_test.id('A')) RETURNING id INTO v_fam;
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

-- 1. Creating investments ------------------------------------------------------------
SELECT ff_test.login(ff_test.id('A'));
DO $$
DECLARE v_mf uuid; v_gold uuid;
BEGIN
  v_mf := public.create_investment(ff_test.id('fam'), 'Index fund', 'mutual_funds', 'INR',
    10000000, DATE '2025-06-01', 'Zerodha', NULL, 12500000, DATE '2026-12-01');
  v_gold := public.create_investment(ff_test.id('fam'), 'Gold coins', 'gold', 'INR',
    0, NULL, NULL, 'Bought later', NULL, NULL);
  INSERT INTO ff_test.ids VALUES ('mf', v_mf), ('gold', v_gold);

  PERFORM ff_test.check_(
    (SELECT account_type FROM public.accounts WHERE id = v_mf) = 'investment',
    'an investment is an investment account');
  PERFORM ff_test.check_(
    (SELECT current_balance_minor FROM public.account_balances WHERE id = v_mf) = 10000000,
    'the account balance is what was put in');
  PERFORM ff_test.check_(
    (SELECT value_minor FROM public.investment_valuations WHERE account_id = v_mf) = 12500000,
    'a first value is saved with it');
  PERFORM ff_test.check_(
    (SELECT opening_date FROM public.investment_details WHERE account_id = v_mf) = DATE '2025-06-01',
    'the opening date is kept');
  PERFORM ff_test.check_(
    (SELECT opening_date FROM public.investment_details WHERE account_id = v_gold) IS NULL,
    'no opening date when nothing was in at the start');
  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.investment_valuations WHERE account_id = v_gold) = 0,
    'no value is saved when none is given');
END $$;

-- 2. Money in and out are ordinary transfers ---------------------------------------------
INSERT INTO public.transactions
  (household_id, transaction_type, account_id, transfer_account_id, amount_minor,
   currency_code, category_name, description, transaction_date, created_by)
VALUES
  (ff_test.id('fam'), 'transfer', ff_test.id('bank'), ff_test.id('mf'), 500000,
   'INR', 'Transfer', 'SIP', DATE '2026-12-05', ff_test.id('A')),
  (ff_test.id('fam'), 'transfer', ff_test.id('mf'), ff_test.id('bank'), 200000,
   'INR', 'Transfer', 'Part sale', DATE '2026-12-08', ff_test.id('A'));
DO $$
BEGIN
  PERFORM ff_test.check_(
    (SELECT current_balance_minor FROM public.account_balances WHERE id = ff_test.id('mf'))
      = 10000000 + 500000 - 200000,
    'buying adds to the account and selling takes from it');
END $$;

-- 3. Values ---------------------------------------------------------------------------------
INSERT INTO public.investment_valuations (account_id, household_id, as_of_date, value_minor, created_by)
VALUES (ff_test.id('mf'), ff_test.id('fam'), DATE '2026-12-09', 12900000, ff_test.id('A'));
SELECT ff_test.expect_error(
  format($f$INSERT INTO public.investment_valuations (account_id, household_id, as_of_date, value_minor, created_by)
            VALUES (%L, %L, DATE '2026-12-09', 1, %L)$f$, ff_test.id('mf'), ff_test.id('fam'), ff_test.id('A')),
  'investment_valuations_one_per_day', 'one value per day');
UPDATE public.investment_valuations SET value_minor = 13000000
WHERE account_id = ff_test.id('mf') AND as_of_date = DATE '2026-12-09';
DO $$
BEGIN
  PERFORM ff_test.check_(
    (SELECT value_minor FROM public.investment_valuations
     WHERE account_id = ff_test.id('mf') AND as_of_date = DATE '2026-12-09') = 13000000,
    'a value can be corrected');
END $$;
SELECT ff_test.expect_error(
  format($f$INSERT INTO public.investment_valuations (account_id, household_id, as_of_date, value_minor, created_by)
            VALUES (%L, %L, CURRENT_DATE + 30, 1, %L)$f$, ff_test.id('mf'), ff_test.id('fam'), ff_test.id('A')),
  'future', 'a value cannot be dated in the future');
SELECT ff_test.expect_error(
  format($f$INSERT INTO public.investment_valuations (account_id, household_id, as_of_date, value_minor, created_by)
            VALUES (%L, %L, CURRENT_DATE, -5, %L)$f$, ff_test.id('mf'), ff_test.id('fam'), ff_test.id('A')),
  'investment_valuations_value_minor_check', 'a value cannot be negative');
SELECT ff_test.expect_error(
  format($f$INSERT INTO public.investment_valuations (account_id, household_id, as_of_date, value_minor, created_by)
            VALUES (%L, %L, CURRENT_DATE, 100, %L)$f$, ff_test.id('bank'), ff_test.id('fam'), ff_test.id('A')),
  'only applies to investment accounts', 'a bank account cannot be given a value');
SELECT ff_test.expect_error(
  format($f$UPDATE public.investment_valuations SET as_of_date = DATE '2026-01-01' WHERE account_id = %L$f$, ff_test.id('mf')),
  'permission denied', 'the date of a value cannot be edited');
SELECT ff_test.expect_error(
  format($f$UPDATE public.investment_details SET account_id = %L WHERE account_id = %L$f$, ff_test.id('gold'), ff_test.id('mf')),
  'permission denied', 'a holding cannot be moved to another account');
DELETE FROM public.investment_valuations
WHERE account_id = ff_test.id('mf') AND as_of_date = DATE '2026-12-09';
DO $$
BEGIN
  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.investment_valuations WHERE account_id = ff_test.id('mf')) = 1,
    'a wrong value can be removed');
END $$;

-- 4. Details on an account created the ordinary way -------------------------------------
RESET ROLE;
DO $$
DECLARE v_old uuid;
BEGIN
  INSERT INTO public.accounts (household_id, name, account_type, visibility, currency_code)
  VALUES (ff_test.id('fam'), 'Old broker account', 'investment', 'shared', 'INR')
  RETURNING id INTO v_old;
  INSERT INTO ff_test.ids VALUES ('old', v_old);
END $$;
SELECT ff_test.login(ff_test.id('A'));
INSERT INTO public.investment_details (account_id, household_id, asset_type, created_by)
VALUES (ff_test.id('old'), ff_test.id('fam'), 'stocks', ff_test.id('A'));
UPDATE public.investment_details SET asset_type = 'bonds', institution = 'RBI'
WHERE account_id = ff_test.id('old');
DO $$
BEGIN
  PERFORM ff_test.check_(
    (SELECT asset_type FROM public.investment_details WHERE account_id = ff_test.id('old')) = 'bonds',
    'details can be added to an existing investment account and edited');
END $$;
SELECT ff_test.expect_error(
  format($f$INSERT INTO public.investment_details (account_id, household_id, asset_type, created_by)
            VALUES (%L, %L, 'stocks', %L)$f$, ff_test.id('bank'), ff_test.id('fam'), ff_test.id('A')),
  'only applies to investment accounts', 'details cannot be added to a bank account');
SELECT ff_test.expect_error(
  format($f$INSERT INTO public.investment_details (account_id, household_id, asset_type, created_by)
            VALUES (%L, %L, 'lottery', %L)$f$, ff_test.id('gold'), ff_test.id('fam'), ff_test.id('A')),
  'asset_type_check', 'an unknown kind of asset is refused');

-- 5. Who can do what ----------------------------------------------------------------------------
SELECT ff_test.login(ff_test.id('B'));
DO $$
BEGIN
  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.investment_details) = 3, 'a member can see the holdings');
END $$;
SELECT ff_test.expect_error(
  format($f$SELECT public.create_investment(%L, 'Member fund', 'stocks', 'INR', 100,
            NULL, NULL, NULL, NULL, NULL)$f$, ff_test.id('fam')),
  'row-level security', 'a member who cannot create accounts cannot create an investment');
INSERT INTO public.investment_valuations (account_id, household_id, as_of_date, value_minor, created_by)
VALUES (ff_test.id('gold'), ff_test.id('fam'), CURRENT_DATE, 700000, ff_test.id('B'));
DO $$
BEGIN
  PERFORM ff_test.check_(
    (SELECT value_minor FROM public.investment_valuations WHERE account_id = ff_test.id('gold')) = 700000,
    'a member can update values');
END $$;

SELECT ff_test.login(ff_test.id('C'));
DO $$
DECLARE v_n integer;
BEGIN
  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.investment_valuations) >= 2, 'a viewer can see values');
  UPDATE public.investment_valuations SET value_minor = 1;
  GET DIAGNOSTICS v_n = ROW_COUNT;
  PERFORM ff_test.check_(v_n = 0, 'a viewer cannot change a value');
  DELETE FROM public.investment_valuations;
  GET DIAGNOSTICS v_n = ROW_COUNT;
  PERFORM ff_test.check_(v_n = 0, 'a viewer cannot delete a value');
END $$;
SELECT ff_test.expect_error(
  format($f$INSERT INTO public.investment_valuations (account_id, household_id, as_of_date, value_minor, created_by)
            VALUES (%L, %L, CURRENT_DATE - 1, 5, %L)$f$, ff_test.id('gold'), ff_test.id('fam'), ff_test.id('C')),
  'row-level security', 'a viewer cannot add a value');

SELECT ff_test.login(ff_test.id('D'));
DO $$
BEGIN
  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.investment_details) = 0
    AND (SELECT count(*) FROM public.investment_valuations) = 0,
    'an outsider sees nothing');
END $$;

-- 6. Personal workspace --------------------------------------------------------------------------
SELECT ff_test.login(ff_test.id('A'));
DO $$
DECLARE v_p uuid;
BEGIN
  v_p := public.create_investment(ff_test.id('pers_a'), 'My PPF', 'ppf_epf_nps', 'INR',
    5000000, DATE '2020-04-01', 'SBI', NULL, 7000000, CURRENT_DATE);
  INSERT INTO ff_test.ids VALUES ('ppf', v_p);
  PERFORM ff_test.check_(
    (SELECT visibility FROM public.accounts WHERE id = v_p) = 'personal'
    AND (SELECT owner_user_id FROM public.accounts WHERE id = v_p) = ff_test.id('A'),
    'a personal workspace investment is personal and owned by the creator');
END $$;
SELECT ff_test.login(ff_test.id('B'));
DO $$
BEGIN
  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.investment_details WHERE account_id = ff_test.id('ppf')) = 0
    AND (SELECT count(*) FROM public.investment_valuations WHERE account_id = ff_test.id('ppf')) = 0,
    'nobody else can see a personal investment');
END $$;

-- 7. A refused creation leaves nothing behind ---------------------------------------------------
SELECT ff_test.login(ff_test.id('A'));
SELECT ff_test.expect_error(
  format($f$SELECT public.create_investment(%L, 'Bad kind', 'lottery', 'INR', 100,
            NULL, NULL, NULL, NULL, NULL)$f$, ff_test.id('fam')),
  'asset_type_check', 'an unknown kind is refused');
SELECT ff_test.expect_error(
  format($f$SELECT public.create_investment(%L, 'Negative', 'stocks', 'INR', -1,
            NULL, NULL, NULL, NULL, NULL)$f$, ff_test.id('fam')),
  'cannot be negative', 'a negative amount is refused');
DO $$
BEGIN
  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.accounts WHERE name IN ('Bad kind', 'Negative')) = 0,
    'refused creations leave no account behind');
END $$;

-- 8. Automatic value settings (migration 20261216000100) ------------------------------------------
SELECT ff_test.login(ff_test.id('A'));
UPDATE public.investment_details
   SET mf_scheme_code = '118954', mf_scheme_name = 'Some Fund - Direct Plan - Growth',
       units = 125.5320
 WHERE account_id = ff_test.id('mf');
UPDATE public.investment_details
   SET interest_rate_bps = 710, compounding = 'quarterly', maturity_date = DATE '2030-01-01'
 WHERE account_id = ff_test.id('gold');
DO $$
BEGIN
  PERFORM ff_test.check_(
    (SELECT units FROM public.investment_details WHERE account_id = ff_test.id('mf')) = 125.5320
    AND (SELECT interest_rate_bps FROM public.investment_details WHERE account_id = ff_test.id('gold')) = 710,
    'an owner can save units, a scheme and an interest rate');
END $$;
SELECT ff_test.expect_error(
  format($f$UPDATE public.investment_details SET interest_rate_bps = 20000 WHERE account_id = %L$f$, ff_test.id('gold')),
  'interest_rate_bps', 'a rate above 100% is refused');
SELECT ff_test.expect_error(
  format($f$UPDATE public.investment_details SET compounding = 'daily' WHERE account_id = %L$f$, ff_test.id('gold')),
  'compounding', 'an unknown compounding is refused');
SELECT ff_test.expect_error(
  format($f$UPDATE public.investment_details SET mf_scheme_code = 'abc' WHERE account_id = %L$f$, ff_test.id('mf')),
  'mf_scheme_code', 'a scheme code must be digits');
SELECT ff_test.expect_error(
  format($f$UPDATE public.investment_details SET units = -1 WHERE account_id = %L$f$, ff_test.id('mf')),
  'units', 'negative units are refused');

SELECT ff_test.login(ff_test.id('C'));
DO $$
DECLARE v_rows integer;
BEGIN
  UPDATE public.investment_details SET units = 999 WHERE account_id = ff_test.id('mf');
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  PERFORM ff_test.check_(v_rows = 0, 'a viewer cannot change units');
END $$;

RESET ROLE;
DO $$ BEGIN RAISE NOTICE 'ALL INVESTMENT CHECKS PASSED'; END $$;
ROLLBACK;
