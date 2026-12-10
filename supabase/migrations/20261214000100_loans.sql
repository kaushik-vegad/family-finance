-- Loans, card EMIs, borrowing and lending.
-- Review this migration before applying it to Supabase.
--
-- How it works: every loan is its own ACCOUNT, so balances, net worth,
-- reversals and the audit trail all keep working as they do today.
--   * 'loan'       = money you owe (bank loan, card EMI, borrowed from someone).
--                    The balance is negative: -outstanding.
--   * 'receivable' = money others owe you (you lent it). The balance is positive.
-- Repayments are ordinary transfers (the principal part), plus an ordinary
-- expense or income for the interest part. Nothing in transactions changes.
--
-- ADDITIVE, with one small change to an existing rule: the list of allowed
-- account types gets two more values. No row is touched.

-- 1. Two more account types ---------------------------------------------------
ALTER TABLE public.accounts DROP CONSTRAINT IF EXISTS accounts_account_type_check;
ALTER TABLE public.accounts ADD CONSTRAINT accounts_account_type_check
  CHECK (account_type IN
    ('bank', 'cash', 'wallet', 'credit_card', 'investment', 'other',
     'loan', 'receivable'));

-- 2. Loan terms ------------------------------------------------------------------
CREATE TABLE public.loan_details (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  account_id uuid NOT NULL UNIQUE REFERENCES public.accounts(id) ON DELETE CASCADE,
  household_id uuid NOT NULL REFERENCES public.households(id) ON DELETE CASCADE,
  kind text NOT NULL
    CHECK (kind IN ('bank_loan', 'card_emi', 'borrowed', 'lent')),
  counterparty text CHECK (counterparty IS NULL OR length(btrim(counterparty)) BETWEEN 1 AND 100),
  principal_minor bigint NOT NULL CHECK (principal_minor > 0),
  -- Yearly interest in basis points: 10.5% is 1050. Zero for interest-free.
  annual_rate_bps integer NOT NULL DEFAULT 0 CHECK (annual_rate_bps BETWEEN 0 AND 10000),
  tenure_months smallint CHECK (tenure_months IS NULL OR tenure_months BETWEEN 1 AND 600),
  emi_minor bigint CHECK (emi_minor IS NULL OR emi_minor > 0),
  start_date date NOT NULL,
  next_due_date date,
  -- The account the instalments come out of (or, for money lent, go into).
  pay_from_account_id uuid REFERENCES public.accounts(id) ON DELETE SET NULL,
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'closed')),
  notes text CHECK (notes IS NULL OR length(notes) <= 500),
  created_by uuid NOT NULL REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX loan_details_household_idx ON public.loan_details (household_id);

CREATE OR REPLACE FUNCTION private.validate_loan_details()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_type text;
  v_household uuid;
  v_pay_household uuid;
BEGIN
  IF TG_OP = 'UPDATE' AND (
    OLD.account_id IS DISTINCT FROM NEW.account_id
    OR OLD.household_id IS DISTINCT FROM NEW.household_id
    OR OLD.kind IS DISTINCT FROM NEW.kind
  ) THEN
    RAISE EXCEPTION 'A loan cannot be moved to another account, workspace or kind.'
      USING ERRCODE = '42501';
  END IF;

  SELECT a.account_type, a.household_id INTO v_type, v_household
  FROM public.accounts a WHERE a.id = NEW.account_id;

  IF NOT FOUND OR v_household IS DISTINCT FROM NEW.household_id THEN
    RAISE EXCEPTION 'The loan account does not belong to this workspace.'
      USING ERRCODE = '23514';
  END IF;
  IF (NEW.kind = 'lent' AND v_type IS DISTINCT FROM 'receivable')
     OR (NEW.kind <> 'lent' AND v_type IS DISTINCT FROM 'loan') THEN
    RAISE EXCEPTION 'The account type does not match the kind of loan.'
      USING ERRCODE = '23514';
  END IF;

  IF NEW.pay_from_account_id IS NOT NULL THEN
    SELECT a.household_id INTO v_pay_household
    FROM public.accounts a WHERE a.id = NEW.pay_from_account_id;
    IF v_pay_household IS DISTINCT FROM NEW.household_id THEN
      RAISE EXCEPTION 'The payment account must be in the same workspace.'
        USING ERRCODE = '23514';
    END IF;
  END IF;

  IF TG_OP = 'UPDATE' THEN NEW.updated_at := now(); END IF;
  RETURN NEW;
END;
$$;

CREATE TRIGGER loan_details_validate
BEFORE INSERT OR UPDATE ON public.loan_details
FOR EACH ROW EXECUTE FUNCTION private.validate_loan_details();

ALTER TABLE public.loan_details ENABLE ROW LEVEL SECURITY;

-- Access follows the loan's own account, so personal loans stay private.
CREATE POLICY loan_details_select
ON public.loan_details FOR SELECT TO authenticated
USING (private.can_access_account(account_id, household_id));

CREATE POLICY loan_details_insert
ON public.loan_details FOR INSERT TO authenticated
WITH CHECK (
  created_by = auth.uid()
  AND private.can_write_household(household_id)
  AND private.can_access_account(account_id, household_id)
);

CREATE POLICY loan_details_update
ON public.loan_details FOR UPDATE TO authenticated
USING (
  private.can_write_household(household_id)
  AND private.can_access_account(account_id, household_id)
)
WITH CHECK (
  private.can_write_household(household_id)
  AND private.can_access_account(account_id, household_id)
);

REVOKE ALL ON public.loan_details FROM anon, authenticated;
GRANT SELECT ON public.loan_details TO authenticated;
GRANT INSERT (account_id, household_id, kind, counterparty, principal_minor,
              annual_rate_bps, tenure_months, emi_minor, start_date,
              next_due_date, pay_from_account_id, notes, created_by)
  ON public.loan_details TO authenticated;
GRANT UPDATE (counterparty, annual_rate_bps, tenure_months, emi_minor,
              next_due_date, pay_from_account_id, status, notes)
  ON public.loan_details TO authenticated;

-- 3. Create the account and its terms together --------------------------------
-- SECURITY INVOKER: it runs with the caller's own permissions, so the existing
-- account and loan policies decide whether it is allowed. If any step is
-- refused, nothing is saved.
CREATE OR REPLACE FUNCTION public.create_loan(
  p_household_id uuid,
  p_name text,
  p_kind text,
  p_currency text,
  p_outstanding_minor bigint,
  p_principal_minor bigint,
  p_annual_rate_bps integer,
  p_tenure_months integer,
  p_emi_minor bigint,
  p_start_date date,
  p_next_due_date date,
  p_pay_from_account_id uuid,
  p_counterparty text,
  p_notes text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_workspace text;
  v_account_id uuid;
  v_visibility text;
  v_owner uuid;
  v_type text;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'You must be signed in.' USING ERRCODE = '42501';
  END IF;
  IF p_kind NOT IN ('bank_loan', 'card_emi', 'borrowed', 'lent') THEN
    RAISE EXCEPTION 'Unknown kind of loan.' USING ERRCODE = '22023';
  END IF;
  IF p_outstanding_minor IS NULL OR p_outstanding_minor < 0 THEN
    RAISE EXCEPTION 'The amount outstanding cannot be negative.' USING ERRCODE = '22023';
  END IF;

  SELECT h.workspace_type INTO v_workspace
  FROM public.households h WHERE h.id = p_household_id;
  IF v_workspace IS NULL THEN
    RAISE EXCEPTION 'Workspace not found.' USING ERRCODE = '42501';
  END IF;

  IF v_workspace = 'personal' THEN
    v_visibility := 'personal';
    v_owner := auth.uid();
  ELSE
    v_visibility := 'shared';
    v_owner := NULL;
  END IF;
  v_type := CASE WHEN p_kind = 'lent' THEN 'receivable' ELSE 'loan' END;

  -- The id is chosen here instead of read back with RETURNING: the account
  -- read policy cannot see a row that is still being inserted.
  v_account_id := gen_random_uuid();
  INSERT INTO public.accounts (
    id, household_id, name, account_type, visibility, owner_user_id,
    currency_code, opening_balance_minor
  ) VALUES (
    v_account_id, p_household_id, btrim(p_name), v_type, v_visibility, v_owner,
    p_currency,
    CASE WHEN p_kind = 'lent' THEN p_outstanding_minor ELSE -p_outstanding_minor END
  );

  INSERT INTO public.loan_details (
    account_id, household_id, kind, counterparty, principal_minor,
    annual_rate_bps, tenure_months, emi_minor, start_date, next_due_date,
    pay_from_account_id, notes, created_by
  ) VALUES (
    v_account_id, p_household_id, p_kind, NULLIF(btrim(p_counterparty), ''),
    p_principal_minor, COALESCE(p_annual_rate_bps, 0), p_tenure_months,
    p_emi_minor, p_start_date, p_next_due_date, p_pay_from_account_id,
    NULLIF(btrim(p_notes), ''), auth.uid()
  );

  RETURN v_account_id;
END;
$$;

REVOKE ALL ON FUNCTION public.create_loan(uuid, text, text, text, bigint, bigint,
  integer, integer, bigint, date, date, uuid, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_loan(uuid, text, text, text, bigint, bigint,
  integer, integer, bigint, date, date, uuid, text, text) TO authenticated;
