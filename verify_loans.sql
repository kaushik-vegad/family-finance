-- Verification for migration 20261214000100_loans.sql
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
  VALUES ('FF Loans Family', 'INR', ff_test.id('A')) RETURNING id INTO v_fam;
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

-- 1. Creating loans ------------------------------------------------------------------
SELECT ff_test.login(ff_test.id('A'));
DO $$
DECLARE v_loan uuid; v_lent uuid;
BEGIN
  v_loan := public.create_loan(ff_test.id('fam'), 'Home loan', 'bank_loan', 'INR',
    50000000, 60000000, 850, 240, 5200000, DATE '2025-01-05', DATE '2026-12-05',
    ff_test.id('bank'), 'HDFC Bank', NULL);
  v_lent := public.create_loan(ff_test.id('fam'), 'Lent to Ravi', 'lent', 'INR',
    2500000, 2500000, 0, NULL, NULL, DATE '2026-11-01', NULL,
    ff_test.id('bank'), 'Ravi', 'Paying back in parts');
  INSERT INTO ff_test.ids VALUES ('loan', v_loan), ('lent', v_lent);

  PERFORM ff_test.check_(
    (SELECT account_type FROM public.accounts WHERE id = v_loan) = 'loan',
    'a loan is a loan account');
  PERFORM ff_test.check_(
    (SELECT account_type FROM public.accounts WHERE id = v_lent) = 'receivable',
    'money lent is a receivable account');
  PERFORM ff_test.check_(
    (SELECT current_balance_minor FROM public.account_balances WHERE id = v_loan) = -50000000,
    'the loan balance is minus what is outstanding');
  PERFORM ff_test.check_(
    (SELECT current_balance_minor FROM public.account_balances WHERE id = v_lent) = 2500000,
    'money lent is a positive balance');
  PERFORM ff_test.check_(
    (SELECT visibility FROM public.accounts WHERE id = v_loan) = 'shared',
    'a family workspace loan is shared');
  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.loan_details WHERE household_id = ff_test.id('fam')) = 2,
    'both loans have their terms saved');
END $$;

-- 2. Repayments are transfers plus interest -----------------------------------------
INSERT INTO public.transactions
  (household_id, transaction_type, account_id, transfer_account_id, amount_minor,
   currency_code, category_name, description, transaction_date, created_by)
VALUES
  (ff_test.id('fam'), 'transfer', ff_test.id('bank'), ff_test.id('loan'), 4500000,
   'INR', 'Transfer', 'EMI principal', DATE '2026-12-05', ff_test.id('A')),
  (ff_test.id('fam'), 'expense', ff_test.id('bank'), NULL, 700000,
   'INR', 'Loan Interest', 'EMI interest', DATE '2026-12-05', ff_test.id('A'));
INSERT INTO public.transactions
  (household_id, transaction_type, account_id, transfer_account_id, amount_minor,
   currency_code, category_name, description, transaction_date, created_by)
VALUES
  (ff_test.id('fam'), 'transfer', ff_test.id('lent'), ff_test.id('bank'), 1000000,
   'INR', 'Transfer', 'Ravi paid back', DATE '2026-12-06', ff_test.id('A'));
DO $$
BEGIN
  PERFORM ff_test.check_(
    (SELECT current_balance_minor FROM public.account_balances WHERE id = ff_test.id('loan')) = -45500000,
    'paying principal moves the loan balance towards zero');
  PERFORM ff_test.check_(
    (SELECT current_balance_minor FROM public.account_balances WHERE id = ff_test.id('lent')) = 1500000,
    'money received back lowers what is owed to you');
  PERFORM ff_test.check_(
    (SELECT current_balance_minor FROM public.account_balances WHERE id = ff_test.id('bank'))
      = -4500000 - 700000 + 1000000,
    'the bank went down by principal and interest and up by what was paid back');
END $$;

-- 3. Who can do what ----------------------------------------------------------------------
SELECT ff_test.login(ff_test.id('B'));
DO $$
BEGIN
  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.loan_details) = 2, 'a member can see the loans');
END $$;
SELECT ff_test.expect_error(
  format($f$SELECT public.create_loan(%L, 'Member loan', 'borrowed', 'INR', 100, 100, 0,
            NULL, NULL, CURRENT_DATE, NULL, NULL, NULL, NULL)$f$, ff_test.id('fam')),
  'row-level security', 'a member who cannot create accounts cannot create a loan');
UPDATE public.loan_details SET next_due_date = DATE '2027-01-05'
WHERE account_id = ff_test.id('loan');
DO $$
BEGIN
  PERFORM ff_test.check_(
    (SELECT next_due_date FROM public.loan_details WHERE account_id = ff_test.id('loan'))
      = DATE '2027-01-05',
    'a member can move the next due date');
END $$;
SELECT ff_test.expect_error(
  format($f$UPDATE public.loan_details SET principal_minor = 1 WHERE account_id = %L$f$, ff_test.id('loan')),
  'permission denied', 'the original principal cannot be edited');
SELECT ff_test.expect_error(
  format($f$UPDATE public.loan_details SET kind = 'lent' WHERE account_id = %L$f$, ff_test.id('loan')),
  'permission denied', 'the kind of loan cannot be edited');

SELECT ff_test.login(ff_test.id('C'));
DO $$
DECLARE v_n integer;
BEGIN
  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.loan_details) = 2, 'a viewer can see the loans');
  UPDATE public.loan_details SET notes = 'viewer note';
  GET DIAGNOSTICS v_n = ROW_COUNT;
  PERFORM ff_test.check_(v_n = 0, 'a viewer cannot change a loan');
END $$;

SELECT ff_test.login(ff_test.id('D'));
DO $$
BEGIN
  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.loan_details) = 0, 'an outsider sees no loans');
END $$;

-- 4. Safety rules ------------------------------------------------------------------------------
SELECT ff_test.login(ff_test.id('A'));
SELECT ff_test.expect_error(
  format($f$INSERT INTO public.loan_details
            (account_id, household_id, kind, principal_minor, start_date, created_by)
            VALUES (%L, %L, 'lent', 100, CURRENT_DATE, %L)$f$,
         ff_test.id('bank'), ff_test.id('fam'), ff_test.id('A')),
  'does not match', 'terms cannot be attached to an ordinary bank account');
SELECT ff_test.expect_error(
  format($f$SELECT public.create_loan(%L, 'Bad kind', 'gift', 'INR', 1, 1, 0,
            NULL, NULL, CURRENT_DATE, NULL, NULL, NULL, NULL)$f$, ff_test.id('fam')),
  'Unknown kind', 'an unknown kind is refused');
SELECT ff_test.expect_error(
  format($f$SELECT public.create_loan(%L, 'Negative', 'borrowed', 'INR', -5, 1, 0,
            NULL, NULL, CURRENT_DATE, NULL, NULL, NULL, NULL)$f$, ff_test.id('fam')),
  'cannot be negative', 'a negative amount is refused');
SELECT ff_test.expect_error(
  format($f$SELECT public.create_loan(%L, 'Wrong payer', 'borrowed', 'INR', 500, 500, 0,
            NULL, NULL, CURRENT_DATE, NULL, %L, NULL, NULL)$f$,
         ff_test.id('fam'), ff_test.id('pbank')),
  'same workspace', 'the payment account must be in the same workspace');
DO $$
BEGIN
  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.accounts WHERE name = 'Wrong payer') = 0,
    'a refused loan leaves no account behind');
  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.accounts WHERE name = 'Bad kind' OR name = 'Negative') = 0,
    'refused loans leave nothing behind');
END $$;

-- 5. Personal workspace ---------------------------------------------------------------------
DO $$
DECLARE v_p uuid;
BEGIN
  v_p := public.create_loan(ff_test.id('pers_a'), 'My personal loan', 'borrowed', 'INR',
    800000, 800000, 0, NULL, NULL, CURRENT_DATE, NULL, ff_test.id('pbank'), 'Dad', NULL);
  INSERT INTO ff_test.ids VALUES ('ploan', v_p);
  PERFORM ff_test.check_(
    (SELECT visibility FROM public.accounts WHERE id = v_p) = 'personal'
    AND (SELECT owner_user_id FROM public.accounts WHERE id = v_p) = ff_test.id('A'),
    'a personal workspace loan is personal and owned by the creator');
END $$;
SELECT ff_test.expect_error(
  format($f$INSERT INTO public.transactions
            (household_id, transaction_type, account_id, transfer_account_id, amount_minor,
             currency_code, category_name, transaction_date, created_by)
            VALUES (%L, 'transfer', %L, %L, 100, 'INR', 'Transfer', CURRENT_DATE, %L)$f$,
         ff_test.id('fam'), ff_test.id('bank'), ff_test.id('ploan'), ff_test.id('A')),
  'Transfers', 'a shared account cannot pay a personal loan');
SELECT ff_test.login(ff_test.id('B'));
DO $$
BEGIN
  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.loan_details WHERE account_id = ff_test.id('ploan')) = 0,
    'nobody else can see a personal loan');
END $$;

RESET ROLE;
DO $$ BEGIN RAISE NOTICE 'ALL LOAN CHECKS PASSED'; END $$;
ROLLBACK;
