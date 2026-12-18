-- Verification for migration 20261223000200_loan_rate_changes.sql
--
-- Run against a LOCAL / scratch database ONLY, never the hosted project (see
-- tools/verify_statements_local.sh, which applies every migration and runs this).
-- Everything happens inside one transaction and is ROLLED BACK at the end.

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

-- Setup: A = owner, B = member, C = viewer, D = not in the workspace.
INSERT INTO ff_test.ids VALUES
  ('A', gen_random_uuid()), ('B', gen_random_uuid()),
  ('C', gen_random_uuid()), ('D', gen_random_uuid());
INSERT INTO auth.users (id, email)
SELECT v, lower(k) || '@example.test' FROM ff_test.ids;

DO $$
DECLARE v_fam uuid; v_bank uuid;
BEGIN
  INSERT INTO public.households (name, base_currency, created_by)
  VALUES ('FF Rate Family', 'INR', ff_test.id('A')) RETURNING id INTO v_fam;
  INSERT INTO public.household_members (household_id, user_id, role) VALUES
    (v_fam, ff_test.id('A'), 'owner'),
    (v_fam, ff_test.id('B'), 'member'),
    (v_fam, ff_test.id('C'), 'viewer');
  INSERT INTO public.accounts (household_id, name, account_type, visibility, currency_code, opening_balance_minor)
  VALUES (v_fam, 'Shared bank', 'bank', 'shared', 'INR', 100000000) RETURNING id INTO v_bank;
  INSERT INTO ff_test.ids VALUES ('fam', v_fam), ('bank', v_bank);
END $$;

SELECT ff_test.login(ff_test.id('A'));
DO $$
DECLARE v_loan uuid; v_lent uuid;
BEGIN
  v_loan := public.create_loan(ff_test.id('fam'), 'Home loan', 'bank_loan', 'INR',
    300000000, 300000000, 850, 240, 2603000, DATE '2026-12-01', DATE '2027-01-05',
    ff_test.id('bank'), 'HDFC Bank', NULL);
  v_lent := public.create_loan(ff_test.id('fam'), 'Lent to Ravi', 'lent', 'INR',
    2500000, 2500000, 0, NULL, NULL, DATE '2026-11-01', NULL,
    ff_test.id('bank'), 'Ravi', NULL);
  INSERT INTO ff_test.ids VALUES ('loan', v_loan), ('lent', v_lent);
END $$;

-- 1. The owner records a rise, keeping the tenure ------------------------------
DO $$
DECLARE v_id uuid; v_d public.loan_details%ROWTYPE;
BEGIN
  v_id := public.record_loan_rate_change(ff_test.id('loan'), DATE '2027-01-05',
    900, 'tenure', 2699000, NULL);
  PERFORM ff_test.check_(v_id IS NOT NULL, 'owner records a rate change');
  SELECT * INTO v_d FROM public.loan_details WHERE account_id = ff_test.id('loan');
  PERFORM ff_test.check_(v_d.annual_rate_bps = 900, 'the loan now has the new rate');
  PERFORM ff_test.check_(v_d.emi_minor = 2699000, 'and the new EMI');
  PERFORM ff_test.check_(v_d.tenure_months = 240, 'and the same tenure');
  PERFORM ff_test.check_(
    (SELECT old_rate_bps = 850 AND new_rate_bps = 900 AND kept = 'tenure'
            AND old_emi_minor = 2603000 AND new_emi_minor = 2699000
            AND old_tenure_months = 240 AND new_tenure_months = 240
            AND effective_date = DATE '2027-01-05'
     FROM public.loan_rate_changes WHERE id = v_id),
    'the change is remembered with the terms before and after');
END $$;
RESET ROLE;

-- 2. A member records a cut, keeping the EMI ----------------------------------
SELECT ff_test.login(ff_test.id('B'));
DO $$
DECLARE v_d public.loan_details%ROWTYPE;
BEGIN
  PERFORM public.record_loan_rate_change(ff_test.id('loan'), DATE '2027-06-05',
    875, 'emi', NULL, 228);
  SELECT * INTO v_d FROM public.loan_details WHERE account_id = ff_test.id('loan');
  PERFORM ff_test.check_(v_d.annual_rate_bps = 875 AND v_d.emi_minor = 2699000
    AND v_d.tenure_months = 228, 'member: rate cut keeping the EMI shortens the tenure');
  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.loan_rate_changes WHERE account_id = ff_test.id('loan')) = 2,
    'member sees both changes');
END $$;
SELECT ff_test.expect_error($q$
  SELECT public.record_loan_rate_change(ff_test.id('loan'), current_date, 900, 'both', NULL, NULL)
$q$, 'Choose whether', 'an unknown choice is refused');
SELECT ff_test.expect_error($q$
  SELECT public.record_loan_rate_change(ff_test.id('lent'), current_date, 900, 'emi', NULL, NULL)
$q$, 'no EMI', 'a loan without an EMI is refused');
SELECT ff_test.expect_error($q$
  SELECT public.record_loan_rate_change(ff_test.id('loan'), current_date, 20000, 'emi', NULL, NULL)
$q$, 'check', 'a rate over 100% is refused');
SELECT ff_test.expect_error($q$
  UPDATE public.loan_rate_changes SET new_rate_bps = 100
$q$, 'permission denied', 'history cannot be edited');
SELECT ff_test.expect_error($q$
  DELETE FROM public.loan_rate_changes
$q$, 'permission denied', 'history cannot be deleted');
RESET ROLE;

-- 3. The viewer can read but not record -----------------------------------------
SELECT ff_test.login(ff_test.id('C'));
SELECT ff_test.check_(
  (SELECT count(*) FROM public.loan_rate_changes) = 2, 'viewer can see the history');
SELECT ff_test.expect_error($q$
  SELECT public.record_loan_rate_change(ff_test.id('loan'), current_date, 950, 'emi', NULL, 250)
$q$, 'row-level security', 'viewer cannot record a change');
RESET ROLE;
SELECT ff_test.check_(
  (SELECT annual_rate_bps FROM public.loan_details WHERE account_id = ff_test.id('loan')) = 875,
  'and the loan was left as it was');

-- 4. Someone outside the workspace sees nothing and changes nothing -----------
SELECT ff_test.login(ff_test.id('D'));
SELECT ff_test.check_(
  (SELECT count(*) FROM public.loan_rate_changes) = 0, 'outsider sees no history');
SELECT ff_test.expect_error($q$
  SELECT public.record_loan_rate_change(ff_test.id('loan'), current_date, 950, 'emi', NULL, 250)
$q$, 'Loan not found', 'outsider cannot record a change');
SELECT ff_test.expect_error($q$
  INSERT INTO public.loan_rate_changes (account_id, household_id, effective_date,
    old_rate_bps, new_rate_bps, kept, created_by)
  VALUES (ff_test.id('loan'), ff_test.id('fam'), current_date, 1, 2, 'emi', ff_test.id('D'))
$q$, 'row-level security', 'outsider cannot write history directly');
RESET ROLE;

DO $$ BEGIN RAISE NOTICE 'ALL LOAN RATE CHANGE CHECKS PASSED'; END $$;

ROLLBACK;
