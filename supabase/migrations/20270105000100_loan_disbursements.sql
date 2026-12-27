-- ---------------------------------------------------------------------------
-- Loans the bank pays out in parts (home loans).
--
-- The bank approves an amount (sanctioned) and pays it out in stages. Interest
-- is charged only on what has been paid out, usually by the day. Until the
-- loan is fully paid out many borrowers pay only that interest (pre-EMI); the
-- full EMI starts later.
--
-- loan_details.principal_minor is what has been paid out so far. New here:
-- the sanctioned amount, whether interest is counted by the day, whether only
-- interest is paid for now, and a list of the payouts.
--
-- Additive: three columns, one table, three functions. Loans that exist keep
-- working exactly as before.
-- ---------------------------------------------------------------------------

BEGIN;

ALTER TABLE public.loan_details
  ADD COLUMN IF NOT EXISTS sanctioned_minor bigint,
  ADD COLUMN IF NOT EXISTS daily_interest boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS interest_only boolean NOT NULL DEFAULT false;

ALTER TABLE public.loan_details
  DROP CONSTRAINT IF EXISTS loan_details_sanctioned_check;
ALTER TABLE public.loan_details
  ADD CONSTRAINT loan_details_sanctioned_check
  CHECK (sanctioned_minor IS NULL OR sanctioned_minor >= principal_minor);

GRANT UPDATE (sanctioned_minor, daily_interest, interest_only)
  ON public.loan_details TO authenticated;

CREATE TABLE IF NOT EXISTS public.loan_disbursements (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  account_id uuid NOT NULL REFERENCES public.loan_details(account_id) ON DELETE CASCADE,
  household_id uuid NOT NULL REFERENCES public.households(id) ON DELETE CASCADE,
  paid_on date NOT NULL,
  amount_minor bigint NOT NULL CHECK (amount_minor > 0),
  -- Entered together with the loan, so it is already in its balance.
  before_app boolean NOT NULL DEFAULT false,
  -- The transfer into one of your accounts. Empty when the bank paid the
  -- builder or seller directly.
  transaction_id uuid REFERENCES public.transactions(id) ON DELETE SET NULL,
  created_by uuid NOT NULL REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS loan_disbursements_account_idx
  ON public.loan_disbursements (account_id, paid_on);
CREATE INDEX IF NOT EXISTS loan_disbursements_household_idx
  ON public.loan_disbursements (household_id);

-- Read like the loan itself; written only by the functions below.
ALTER TABLE public.loan_disbursements ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS loan_disbursements_select ON public.loan_disbursements;
CREATE POLICY loan_disbursements_select
  ON public.loan_disbursements FOR SELECT TO authenticated
  USING (private.can_access_account(account_id, household_id));
REVOKE ALL ON public.loan_disbursements FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.loan_disbursements TO authenticated;

-- 1. Add a loan with its history ------------------------------------------------
-- p_payouts: [{"date":"2024-06-01","amount":200000000}, ...], adding up to
-- p_principal_minor. p_rates: [{"date":"2024-06-01","rate":870}, ...]
CREATE OR REPLACE FUNCTION public.create_part_loan(
  p_household_id uuid,
  p_name text,
  p_currency text,
  p_outstanding_minor bigint,
  p_principal_minor bigint,
  p_sanctioned_minor bigint,
  p_annual_rate_bps integer,
  p_tenure_months integer,
  p_emi_minor bigint,
  p_start_date date,
  p_next_due_date date,
  p_pay_from_account_id uuid,
  p_counterparty text,
  p_notes text,
  p_daily_interest boolean,
  p_interest_only boolean,
  p_payouts jsonb,
  p_rates jsonb
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_id uuid;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'You must be signed in.' USING ERRCODE = '42501';
  END IF;
  IF NOT coalesce(private.can_write_household(p_household_id), false)
     OR (p_pay_from_account_id IS NOT NULL
         AND NOT coalesce(private.can_access_account(p_pay_from_account_id, p_household_id), false)) THEN
    RAISE EXCEPTION 'You cannot add a loan here.' USING ERRCODE = '42501';
  END IF;
  IF p_sanctioned_minor < p_principal_minor THEN
    RAISE EXCEPTION 'The approved amount cannot be less than what was paid out.'
      USING ERRCODE = '22023';
  END IF;
  IF jsonb_typeof(p_payouts) IS DISTINCT FROM 'array'
     OR jsonb_array_length(p_payouts) NOT BETWEEN 1 AND 60
     OR jsonb_typeof(p_rates) IS DISTINCT FROM 'array'
     OR jsonb_array_length(p_rates) > 120 THEN
    RAISE EXCEPTION 'The payouts or rates are not a list.' USING ERRCODE = '22023';
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_payouts) x
             WHERE (x->>'date') IS NULL OR coalesce((x->>'amount')::bigint, 0) <= 0)
     OR (SELECT sum((x->>'amount')::bigint) FROM jsonb_array_elements(p_payouts) x)
        IS DISTINCT FROM p_principal_minor THEN
    RAISE EXCEPTION 'The payouts must add up to the amount paid out so far.'
      USING ERRCODE = '22023';
  END IF;

  v_id := public.create_loan(
    p_household_id, p_name, 'bank_loan', p_currency, p_outstanding_minor,
    p_principal_minor, p_annual_rate_bps, p_tenure_months, p_emi_minor,
    p_start_date, p_next_due_date, p_pay_from_account_id, p_counterparty, p_notes);

  UPDATE public.loan_details
  SET sanctioned_minor = p_sanctioned_minor,
      daily_interest = coalesce(p_daily_interest, false),
      interest_only = coalesce(p_interest_only, false)
  WHERE account_id = v_id;

  INSERT INTO public.loan_disbursements
    (account_id, household_id, paid_on, amount_minor, before_app, created_by)
  SELECT v_id, p_household_id, (x->>'date')::date, (x->>'amount')::bigint, true, auth.uid()
  FROM jsonb_array_elements(p_payouts) x;

  -- Each rate after the first is a change from the one before it. What the
  -- EMI and the months were then is not known, so they stay empty.
  INSERT INTO public.loan_rate_changes
    (account_id, household_id, effective_date, old_rate_bps, new_rate_bps, kept, created_by)
  SELECT v_id, p_household_id, r.day, r.old_rate, r.rate, 'emi', auth.uid()
  FROM (
    SELECT (x->>'date')::date AS day, (x->>'rate')::integer AS rate,
           lag((x->>'rate')::integer) OVER (ORDER BY (x->>'date')::date) AS old_rate
    FROM jsonb_array_elements(p_rates) x
  ) r
  WHERE r.old_rate IS NOT NULL AND r.old_rate <> r.rate
  ORDER BY r.day;

  RETURN v_id;
END;
$$;
REVOKE ALL ON FUNCTION public.create_part_loan(uuid, text, text, bigint, bigint, bigint,
  integer, integer, bigint, date, date, uuid, text, text, boolean, boolean, jsonb, jsonb)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_part_loan(uuid, text, text, bigint, bigint, bigint,
  integer, integer, bigint, date, date, uuid, text, text, boolean, boolean, jsonb, jsonb)
  TO authenticated;

-- 2. The bank pays out some more ------------------------------------------------
-- p_into_account_id: the account the money came into. Empty when the bank paid
-- the builder or seller: then only what you owe goes up, by raising the loan's
-- opening balance (kept in account_change_history like any such change).
CREATE OR REPLACE FUNCTION public.add_loan_disbursement(
  p_account_id uuid,
  p_paid_on date,
  p_amount_minor bigint,
  p_into_account_id uuid,
  p_new_emi_minor bigint DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
SET timezone = 'Asia/Kolkata'
AS $$
DECLARE
  v_loan public.loan_details%ROWTYPE;
  v_account public.accounts%ROWTYPE;
  v_into public.accounts%ROWTYPE;
  v_tx uuid;
  v_id uuid;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'You must be signed in.' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO v_loan FROM public.loan_details WHERE account_id = p_account_id FOR UPDATE;
  IF NOT FOUND
     OR NOT coalesce(private.can_write_household(v_loan.household_id), false)
     OR NOT coalesce(private.can_access_account(p_account_id, v_loan.household_id), false) THEN
    RAISE EXCEPTION 'You cannot change this loan.' USING ERRCODE = '42501';
  END IF;
  IF v_loan.kind <> 'bank_loan' OR v_loan.status <> 'active' THEN
    RAISE EXCEPTION 'Only a running bank loan can be paid out in parts.' USING ERRCODE = '22023';
  END IF;
  IF p_amount_minor IS NULL OR p_amount_minor <= 0 THEN
    RAISE EXCEPTION 'Enter the amount the bank paid out.' USING ERRCODE = '22023';
  END IF;
  IF p_new_emi_minor IS NOT NULL AND p_new_emi_minor <= 0 THEN
    RAISE EXCEPTION 'Enter the EMI as an amount.' USING ERRCODE = '22023';
  END IF;
  IF p_paid_on IS NULL OR p_paid_on > current_date OR p_paid_on < v_loan.start_date THEN
    RAISE EXCEPTION 'The date must be between the start of the loan and today.' USING ERRCODE = '22023';
  END IF;
  IF v_loan.sanctioned_minor IS NOT NULL
     AND v_loan.principal_minor + p_amount_minor > v_loan.sanctioned_minor THEN
    RAISE EXCEPTION 'That is more than what is left of the approved amount.' USING ERRCODE = '22023';
  END IF;
  SELECT * INTO v_account FROM public.accounts WHERE id = p_account_id;

  IF p_into_account_id IS NOT NULL THEN
    SELECT * INTO v_into FROM public.accounts WHERE id = p_into_account_id;
    IF NOT FOUND
       OR v_into.household_id IS DISTINCT FROM v_loan.household_id
       OR NOT coalesce(private.can_access_account(p_into_account_id, v_loan.household_id), false) THEN
      RAISE EXCEPTION 'You cannot use that account.' USING ERRCODE = '42501';
    END IF;
    IF v_into.account_type NOT IN ('bank', 'cash', 'wallet')
       OR v_into.currency_code <> v_account.currency_code THEN
      RAISE EXCEPTION 'Choose a bank, cash or wallet account in the loan''s currency.'
        USING ERRCODE = '22023';
    END IF;
    INSERT INTO public.transactions (
      household_id, transaction_type, account_id, transfer_account_id,
      amount_minor, currency_code, category_name, description,
      transaction_date, created_by)
    VALUES (v_loan.household_id, 'transfer', p_account_id, p_into_account_id,
      p_amount_minor, v_account.currency_code, 'Transfer',
      left('Loan received: ' || v_account.name, 500), p_paid_on, auth.uid())
    RETURNING id INTO v_tx;
  ELSE
    UPDATE public.accounts
    SET opening_balance_minor = opening_balance_minor - p_amount_minor
    WHERE id = p_account_id;
  END IF;

  INSERT INTO public.loan_disbursements
    (account_id, household_id, paid_on, amount_minor, transaction_id, created_by)
  VALUES (p_account_id, v_loan.household_id, p_paid_on, p_amount_minor, v_tx, auth.uid())
  RETURNING id INTO v_id;

  UPDATE public.loan_details
  SET principal_minor = principal_minor + p_amount_minor,
      emi_minor = coalesce(p_new_emi_minor, emi_minor)
  WHERE account_id = p_account_id;
  RETURN v_id;
END;
$$;
REVOKE ALL ON FUNCTION public.add_loan_disbursement(uuid, date, bigint, uuid, bigint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.add_loan_disbursement(uuid, date, bigint, uuid, bigint) TO authenticated;

-- 3. Take back a payout entered by mistake --------------------------------------
CREATE OR REPLACE FUNCTION public.remove_loan_disbursement(p_disbursement_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_row public.loan_disbursements%ROWTYPE;
  v_loan public.loan_details%ROWTYPE;
  v_owed bigint;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'You must be signed in.' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO v_row FROM public.loan_disbursements WHERE id = p_disbursement_id;
  IF NOT FOUND
     OR NOT coalesce(private.can_write_household(v_row.household_id), false)
     OR NOT coalesce(private.can_access_account(v_row.account_id, v_row.household_id), false) THEN
    RAISE EXCEPTION 'You cannot change this loan.' USING ERRCODE = '42501';
  END IF;
  -- One at a time: the loan is locked first, then the row is read again.
  SELECT * INTO v_loan FROM public.loan_details WHERE account_id = v_row.account_id FOR UPDATE;
  SELECT * INTO v_row FROM public.loan_disbursements WHERE id = p_disbursement_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'That payout was already removed.' USING ERRCODE = '22023';
  END IF;
  IF v_row.before_app OR v_loan.status <> 'active' THEN
    RAISE EXCEPTION 'This payout cannot be removed.' USING ERRCODE = '22023';
  END IF;

  IF v_row.transaction_id IS NOT NULL THEN
    -- Already undone from Transactions: only the loan's terms are left.
    IF NOT EXISTS (SELECT 1 FROM public.transactions
                   WHERE reversal_of_id = v_row.transaction_id) THEN
      PERFORM public.reverse_transaction(v_row.transaction_id, 'Loan payout removed');
    END IF;
  ELSE
    SELECT -current_balance_minor INTO v_owed
    FROM public.account_balances WHERE id = v_row.account_id;
    IF v_owed < v_row.amount_minor THEN
      RAISE EXCEPTION 'Part of this payout is already repaid, so it cannot be removed.'
        USING ERRCODE = '22023';
    END IF;
    UPDATE public.accounts
    SET opening_balance_minor = opening_balance_minor + v_row.amount_minor
    WHERE id = v_row.account_id;
  END IF;

  UPDATE public.loan_details
  SET principal_minor = principal_minor - v_row.amount_minor
  WHERE account_id = v_row.account_id;
  DELETE FROM public.loan_disbursements WHERE id = p_disbursement_id;
END;
$$;
REVOKE ALL ON FUNCTION public.remove_loan_disbursement(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.remove_loan_disbursement(uuid) TO authenticated;

-- 4. A new rate while only interest is paid -------------------------------------
-- As before, except that such a loan needs no EMI yet.
CREATE OR REPLACE FUNCTION public.record_loan_rate_change(
  p_account_id uuid,
  p_effective_date date,
  p_new_rate_bps integer,
  p_kept text,
  p_new_emi_minor bigint,
  p_new_tenure_months integer
) RETURNS uuid
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_loan public.loan_details%ROWTYPE;
  v_id uuid;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;
  IF p_kept NOT IN ('emi', 'tenure') THEN
    RAISE EXCEPTION 'Choose whether the EMI or the tenure stays the same.'
      USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_loan FROM public.loan_details WHERE account_id = p_account_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Loan not found' USING ERRCODE = '42501';
  END IF;
  IF v_loan.emi_minor IS NULL AND NOT v_loan.interest_only THEN
    RAISE EXCEPTION 'This loan has no EMI to change.' USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.loan_rate_changes (
    account_id, household_id, effective_date, old_rate_bps, new_rate_bps,
    kept, old_emi_minor, new_emi_minor, old_tenure_months, new_tenure_months,
    created_by
  ) VALUES (
    p_account_id, v_loan.household_id, p_effective_date,
    v_loan.annual_rate_bps, p_new_rate_bps, p_kept,
    v_loan.emi_minor, coalesce(p_new_emi_minor, v_loan.emi_minor),
    v_loan.tenure_months, coalesce(p_new_tenure_months, v_loan.tenure_months),
    auth.uid()
  ) RETURNING id INTO v_id;

  UPDATE public.loan_details
  SET annual_rate_bps = p_new_rate_bps,
      emi_minor = coalesce(p_new_emi_minor, emi_minor),
      tenure_months = coalesce(p_new_tenure_months, tenure_months)
  WHERE account_id = p_account_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'You do not have permission to change this loan.'
      USING ERRCODE = '42501';
  END IF;
  RETURN v_id;
END;
$$;

COMMIT;
