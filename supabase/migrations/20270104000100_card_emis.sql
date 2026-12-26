-- Credit card EMIs that add themselves to the card, month by month.
-- Review this migration before applying it to Supabase, and back up first.
-- Run it BEFORE installing the app version that goes with it. The older app
-- keeps working. No existing row is changed.
--
-- * card_emi_months holds the bank's own table: principal and interest of each
--   month, to the paisa, plus GST on the interest.
-- * On each EMI date a month is billed: the principal as a transfer from the
--   card to the EMI (not spending: the purchase was), and the interest and GST
--   as expenses on the card. So the card's statement holds what the bank's does.
-- * The first month is confirmed by a person; later ones bill themselves when
--   someone opens the app.
-- * Turning a purchase into an EMI moves its amount off the card. That was
--   taken for a payment of an older statement; it no longer is.

BEGIN;

-- 1. Settings and months -----------------------------------------------------
ALTER TABLE public.loan_details
  ADD COLUMN IF NOT EXISTS emi_gst_bps integer
    CHECK (emi_gst_bps BETWEEN 0 AND 10000),
  -- NULL: no monthly table. false: waiting for the first month to be checked.
  ADD COLUMN IF NOT EXISTS emi_auto_bill boolean;

CREATE TABLE IF NOT EXISTS public.card_emi_months (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  account_id uuid NOT NULL REFERENCES public.accounts(id) ON DELETE CASCADE,
  household_id uuid NOT NULL REFERENCES public.households(id) ON DELETE CASCADE,
  number smallint NOT NULL CHECK (number BETWEEN 1 AND 120),
  due_date date NOT NULL,
  principal_minor bigint NOT NULL CHECK (principal_minor >= 0),
  interest_minor bigint NOT NULL CHECK (interest_minor >= 0),
  gst_minor bigint NOT NULL DEFAULT 0 CHECK (gst_minor >= 0),
  -- Billed by the bank before this EMI was added to the app: no entries.
  before_app boolean NOT NULL DEFAULT false,
  billed_at timestamptz,
  principal_tx uuid REFERENCES public.transactions(id) ON DELETE SET NULL,
  interest_tx uuid REFERENCES public.transactions(id) ON DELETE SET NULL,
  gst_tx uuid REFERENCES public.transactions(id) ON DELETE SET NULL,
  UNIQUE (account_id, number),
  UNIQUE (account_id, due_date)
);
CREATE INDEX IF NOT EXISTS card_emi_months_household_idx
  ON public.card_emi_months (household_id, due_date);
ALTER TABLE public.card_emi_months ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.card_emi_months FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.card_emi_months TO authenticated;
DROP POLICY IF EXISTS card_emi_months_select ON public.card_emi_months;
-- Written only by the functions below.
CREATE POLICY card_emi_months_select ON public.card_emi_months
  FOR SELECT TO authenticated
  USING (private.can_access_account(account_id, household_id));

CREATE OR REPLACE FUNCTION private.is_card_emi_account(p_account_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM public.loan_details d
                 WHERE d.account_id = p_account_id AND d.kind = 'card_emi');
$$;
REVOKE ALL ON FUNCTION private.is_card_emi_account(uuid) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION private.emi_gst(p_interest bigint, p_bps integer)
RETURNS bigint LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$ SELECT round(p_interest * coalesce(p_bps, 0) / 10000.0)::bigint; $$;
REVOKE ALL ON FUNCTION private.emi_gst(bigint, integer) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION private.emi_rows(p_months jsonb)
RETURNS TABLE (number integer, due date, principal bigint, interest bigint, billed boolean)
LANGUAGE sql STABLE SET search_path = ''
AS $$
  SELECT (row_number() OVER (ORDER BY (m->>'date')::date))::integer,
         (m->>'date')::date, (m->>'principal')::bigint,
         (m->>'interest')::bigint, coalesce((m->>'billed')::boolean, false)
  FROM jsonb_array_elements(p_months) m;
$$;
REVOKE ALL ON FUNCTION private.emi_rows(jsonb) FROM PUBLIC, anon, authenticated;

-- 2. Adding an EMI from the bank's table --------------------------------------
-- p_months: [{"date":"2026-01-09","principal":261928,"interest":112499,"billed":true}, ...]
CREATE OR REPLACE FUNCTION public.create_card_emi(
  p_household_id uuid,
  p_card_account_id uuid,
  p_name text,
  p_annual_rate_bps integer,
  p_gst_bps integer,
  p_months jsonb,
  p_take_off_card boolean DEFAULT false
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
SET timezone = 'Asia/Kolkata'
AS $$
DECLARE
  v_card public.accounts%ROWTYPE;
  v_id uuid;
  v_count integer;
  v_total bigint;
  v_left bigint;
  v_emi bigint;
  v_start date;
  v_next date;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO v_card FROM public.accounts a WHERE a.id = p_card_account_id;
  IF NOT FOUND
     OR v_card.household_id IS DISTINCT FROM p_household_id
     OR NOT private.can_write_household(p_household_id)
     OR NOT private.can_access_account(p_card_account_id, p_household_id) THEN
    RAISE EXCEPTION 'You cannot add an EMI to this card.' USING ERRCODE = '42501';
  END IF;
  IF v_card.account_type <> 'credit_card' THEN
    RAISE EXCEPTION 'Choose a credit card.' USING ERRCODE = '22023';
  END IF;
  IF p_gst_bps IS NULL OR p_gst_bps NOT BETWEEN 0 AND 10000 THEN
    RAISE EXCEPTION 'The GST rate must be from 0 to 100 percent.' USING ERRCODE = '22023';
  END IF;
  IF jsonb_typeof(p_months) IS DISTINCT FROM 'array'
     OR jsonb_array_length(p_months) NOT BETWEEN 1 AND 120 THEN
    RAISE EXCEPTION 'An EMI has 1 to 120 months.' USING ERRCODE = '22023';
  END IF;

  IF EXISTS (SELECT 1 FROM private.emi_rows(p_months)
             WHERE due IS NULL OR principal IS NULL OR interest IS NULL
                OR principal < 0 OR interest < 0) THEN
    RAISE EXCEPTION 'A month has no date or amount.' USING ERRCODE = '22023';
  END IF;
  IF EXISTS (SELECT 1 FROM private.emi_rows(p_months) x JOIN private.emi_rows(p_months) y
             ON y.number > x.number AND y.billed AND NOT x.billed) THEN
    RAISE EXCEPTION 'A later month is billed while an earlier one is not.' USING ERRCODE = '22023';
  END IF;

  SELECT count(*), sum(principal), coalesce(sum(principal) FILTER (WHERE NOT billed), 0),
         min(due), min(due) FILTER (WHERE NOT billed)
  INTO v_count, v_total, v_left, v_start, v_next FROM private.emi_rows(p_months);
  IF v_left <= 0 THEN
    RAISE EXCEPTION 'Every month of this EMI is already billed.' USING ERRCODE = '22023';
  END IF;
  -- The usual instalment: the first and last month can differ by a few paise.
  SELECT principal + interest INTO v_emi FROM private.emi_rows(p_months)
  GROUP BY 1 ORDER BY count(*) DESC, 1 DESC LIMIT 1;

  v_id := public.create_loan(
    p_household_id, p_name, 'card_emi', v_card.currency_code,
    CASE WHEN p_take_off_card THEN 0 ELSE v_left END, v_total,
    p_annual_rate_bps, v_count, v_emi, v_start, v_next, p_card_account_id,
    NULL, NULL);
  UPDATE public.loan_details
  SET emi_gst_bps = p_gst_bps, emi_auto_bill = false
  WHERE account_id = v_id;

  INSERT INTO public.card_emi_months (
    account_id, household_id, number, due_date, principal_minor,
    interest_minor, gst_minor, before_app)
  SELECT v_id, p_household_id, number, due, principal, interest,
         private.emi_gst(interest, p_gst_bps), billed
  FROM private.emi_rows(p_months);

  -- The whole purchase is still in the card's balance: what is not billed yet
  -- moves to the EMI, or it would be owed twice.
  IF p_take_off_card THEN
    INSERT INTO public.transactions (
      household_id, transaction_type, account_id, transfer_account_id,
      amount_minor, currency_code, category_name, description,
      transaction_date, created_by)
    VALUES (p_household_id, 'transfer', v_id, p_card_account_id, v_left,
      v_card.currency_code, 'Transfer',
      left('Converted to EMI: ' || btrim(p_name), 500), current_date, auth.uid());
  END IF;
  RETURN v_id;
END;
$$;
REVOKE ALL ON FUNCTION public.create_card_emi(uuid, uuid, text, integer, integer, jsonb, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_card_emi(uuid, uuid, text, integer, integer, jsonb, boolean) TO authenticated;

-- 3. Billing one month -----------------------------------------------------------
-- The caller has locked the loan_details row and checked permissions.
CREATE OR REPLACE FUNCTION private.bill_card_emi_month(
  p_loan public.loan_details,
  p_month_id uuid,
  p_principal bigint,
  p_interest bigint,
  p_gst bigint
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
SET timezone = 'Asia/Kolkata'
AS $$
DECLARE
  v_month public.card_emi_months%ROWTYPE;
  v_name text;
  v_currency text;
  v_owed bigint;
  v_principal_tx uuid;
  v_interest_tx uuid;
  v_gst_tx uuid;
  v_category constant text := 'Credit Card Interest & Fees';
  v_next date;
BEGIN
  SELECT * INTO v_month FROM public.card_emi_months WHERE id = p_month_id FOR UPDATE;
  SELECT a.name, a.currency_code INTO v_name, v_currency
  FROM public.accounts a WHERE a.id = p_loan.account_id;
  SELECT -(a.opening_balance_minor
    + coalesce((SELECT sum(CASE WHEN t.transaction_type = 'income' THEN t.amount_minor
                                ELSE -t.amount_minor END)
                FROM public.transactions t WHERE t.account_id = a.id), 0)
    + coalesce((SELECT sum(t.amount_minor) FROM public.transactions t
                WHERE t.transaction_type = 'transfer' AND t.transfer_account_id = a.id), 0))
  INTO v_owed FROM public.accounts a WHERE a.id = p_loan.account_id;
  -- Part of it may have been paid early: never bill more than is owed.
  p_principal := least(p_principal, greatest(v_owed, 0));

  IF p_interest + p_gst > 0 THEN
    INSERT INTO public.categories (household_id, name, kind, group_name, icon, created_by)
    VALUES (p_loan.household_id, v_category, 'expense', 'Loans & EMIs', 'credit_card', auth.uid())
    ON CONFLICT DO NOTHING;
  END IF;

  IF p_principal > 0 THEN
    INSERT INTO public.transactions (
      household_id, transaction_type, account_id, transfer_account_id, amount_minor,
      currency_code, category_name, description, transaction_date, created_by)
    VALUES (p_loan.household_id, 'transfer', p_loan.pay_from_account_id, p_loan.account_id,
      p_principal, v_currency, 'Transfer',
      left('EMI ' || v_month.number || ' of ' || coalesce(p_loan.tenure_months::text, '?')
           || ': ' || v_name, 500),
      v_month.due_date, auth.uid())
    RETURNING id INTO v_principal_tx;
  END IF;
  IF p_interest > 0 THEN
    INSERT INTO public.transactions (
      household_id, transaction_type, account_id, amount_minor, currency_code,
      category_name, description, transaction_date, created_by)
    VALUES (p_loan.household_id, 'expense', p_loan.pay_from_account_id, p_interest,
      v_currency, v_category, 'Interest: ' || v_name, v_month.due_date, auth.uid())
    RETURNING id INTO v_interest_tx;
  END IF;
  IF p_gst > 0 THEN
    INSERT INTO public.transactions (
      household_id, transaction_type, account_id, amount_minor, currency_code,
      category_name, description, transaction_date, created_by)
    VALUES (p_loan.household_id, 'expense', p_loan.pay_from_account_id, p_gst,
      v_currency, v_category, 'GST on interest: ' || v_name, v_month.due_date, auth.uid())
    RETURNING id INTO v_gst_tx;
  END IF;

  UPDATE public.card_emi_months
  SET principal_minor = p_principal, interest_minor = p_interest, gst_minor = p_gst,
      billed_at = now(), principal_tx = v_principal_tx, interest_tx = v_interest_tx, gst_tx = v_gst_tx
  WHERE id = p_month_id;

  SELECT min(m.due_date) INTO v_next FROM public.card_emi_months m
  WHERE m.account_id = p_loan.account_id AND NOT m.before_app AND m.billed_at IS NULL;
  UPDATE public.loan_details
  SET next_due_date = v_next,
      status = CASE WHEN v_next IS NULL OR p_principal >= v_owed THEN 'closed' ELSE status END
  WHERE account_id = p_loan.account_id;
END;
$$;
REVOKE ALL ON FUNCTION private.bill_card_emi_month(public.loan_details, uuid, bigint, bigint, bigint)
  FROM PUBLIC, anon, authenticated;

-- 4. By itself, on or after each EMI date ------------------------------------------
CREATE OR REPLACE FUNCTION public.bill_due_card_emis(p_household_id uuid)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
SET timezone = 'Asia/Kolkata'
AS $$
DECLARE
  v_loan public.loan_details%ROWTYPE;
  v_id uuid;
  v_month public.card_emi_months%ROWTYPE;
  v_count integer := 0;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;
  IF NOT private.can_write_household(p_household_id) THEN
    RETURN 0;
  END IF;
  FOR v_id IN
    SELECT d.account_id FROM public.loan_details d
    WHERE d.household_id = p_household_id AND d.emi_auto_bill
      AND d.status = 'active' AND d.pay_from_account_id IS NOT NULL
      AND d.next_due_date <= current_date
  LOOP
    LOOP
      -- Read again under the lock: another phone may just have billed it.
      SELECT * INTO v_loan FROM public.loan_details WHERE account_id = v_id FOR UPDATE;
      EXIT WHEN NOT v_loan.emi_auto_bill OR v_loan.status <> 'active'
        OR v_loan.pay_from_account_id IS NULL
        OR NOT private.can_access_account(v_id, p_household_id)
        OR NOT private.can_access_account(v_loan.pay_from_account_id, p_household_id);
      SELECT * INTO v_month FROM public.card_emi_months m
      WHERE m.account_id = v_id AND NOT m.before_app AND m.billed_at IS NULL
        AND m.due_date <= current_date
      ORDER BY m.due_date LIMIT 1;
      EXIT WHEN NOT FOUND;
      BEGIN
        PERFORM private.bill_card_emi_month(v_loan, v_month.id,
          v_month.principal_minor, v_month.interest_minor, v_month.gst_minor);
      EXCEPTION WHEN check_violation THEN
        -- Over the card's limit in the app, say: it stays due.
        EXIT;
      END;
      v_count := v_count + 1;
    END LOOP;
  END LOOP;
  RETURN v_count;
END;
$$;
REVOKE ALL ON FUNCTION public.bill_due_card_emis(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.bill_due_card_emis(uuid) TO authenticated;

-- 5. By hand: the first month, or correcting one already billed -----------------------
-- Billing a month by hand turns on the automatic billing of the later ones.
CREATE OR REPLACE FUNCTION public.set_card_emi_month(
  p_account_id uuid,
  p_number integer,
  p_principal_minor bigint,
  p_interest_minor bigint,
  p_gst_minor bigint
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
SET timezone = 'Asia/Kolkata'
AS $$
DECLARE
  v_loan public.loan_details%ROWTYPE;
  v_month public.card_emi_months%ROWTYPE;
  v_tx public.transactions%ROWTYPE;
  v_first boolean;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO v_loan FROM public.loan_details WHERE account_id = p_account_id FOR UPDATE;
  IF NOT FOUND OR v_loan.pay_from_account_id IS NULL
     OR NOT private.can_write_household(v_loan.household_id)
     OR NOT private.can_access_account(p_account_id, v_loan.household_id)
     OR NOT private.can_access_account(v_loan.pay_from_account_id, v_loan.household_id) THEN
    RAISE EXCEPTION 'You cannot change this EMI.' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO v_month FROM public.card_emi_months
  WHERE account_id = p_account_id AND number = p_number FOR UPDATE;
  IF NOT FOUND OR v_month.before_app THEN
    RAISE EXCEPTION 'This month cannot be changed.' USING ERRCODE = '22023';
  END IF;
  IF p_principal_minor IS NULL OR p_interest_minor IS NULL OR p_gst_minor IS NULL
     OR least(p_principal_minor, p_interest_minor, p_gst_minor) < 0
     OR p_principal_minor + p_interest_minor + p_gst_minor = 0 THEN
    RAISE EXCEPTION 'Enter the amounts from the statement.' USING ERRCODE = '22023';
  END IF;
  IF v_month.due_date > current_date THEN
    RAISE EXCEPTION 'This month is not due yet.' USING ERRCODE = '22023';
  END IF;

  v_first := v_month.billed_at IS NULL;
  IF v_first THEN
    IF v_loan.status <> 'active' THEN
      RAISE EXCEPTION 'This EMI is closed.' USING ERRCODE = '22023';
    END IF;
    IF EXISTS (SELECT 1 FROM public.card_emi_months m
               WHERE m.account_id = p_account_id AND NOT m.before_app
                 AND m.billed_at IS NULL AND m.due_date < v_month.due_date) THEN
      RAISE EXCEPTION 'Add the earlier month first.' USING ERRCODE = '22023';
    END IF;
  ELSE
    -- Undo the old entries on their own date, so that the statement of that
    -- period comes out right. One reversed by hand already is left alone.
    FOR v_tx IN
      SELECT * FROM public.transactions t
      WHERE t.id IN (v_month.principal_tx, v_month.interest_tx, v_month.gst_tx)
        AND NOT EXISTS (SELECT 1 FROM public.transactions r WHERE r.reversal_of_id = t.id)
      FOR UPDATE
    LOOP
      INSERT INTO public.transactions (
        household_id, transaction_type, account_id, transfer_account_id, amount_minor,
        currency_code, category_name, description, transaction_date, created_by,
        reversal_of_id, reversal_reason)
      VALUES (
        v_tx.household_id,
        CASE WHEN v_tx.transaction_type = 'transfer' THEN 'transfer' ELSE 'income' END,
        CASE WHEN v_tx.transaction_type = 'transfer' THEN v_tx.transfer_account_id ELSE v_tx.account_id END,
        CASE WHEN v_tx.transaction_type = 'transfer' THEN v_tx.account_id END,
        v_tx.amount_minor, v_tx.currency_code, v_tx.category_name,
        left('Corrected: ' || v_tx.description, 500), v_tx.transaction_date, auth.uid(),
        v_tx.id, 'EMI month corrected');
    END LOOP;
    -- It may have been closed by the last month: this one is open again.
    UPDATE public.loan_details SET status = 'active' WHERE account_id = p_account_id;
    v_loan.status := 'active';
  END IF;

  PERFORM private.bill_card_emi_month(v_loan, v_month.id,
    p_principal_minor, p_interest_minor, p_gst_minor);

  IF v_first AND NOT coalesce(v_loan.emi_auto_bill, false) THEN
    UPDATE public.loan_details SET emi_auto_bill = true WHERE account_id = p_account_id;
    -- The bank charges no GST on it: none later either.
    IF p_gst_minor = 0 AND p_interest_minor > 0 AND v_loan.emi_gst_bps > 0 THEN
      PERFORM public.set_card_emi_gst(p_account_id, 0);
    END IF;
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.set_card_emi_month(uuid, integer, bigint, bigint, bigint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_card_emi_month(uuid, integer, bigint, bigint, bigint) TO authenticated;

-- A new GST rate, for the months not billed yet.
CREATE OR REPLACE FUNCTION public.set_card_emi_gst(p_account_id uuid, p_gst_bps integer)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_loan public.loan_details%ROWTYPE;
BEGIN
  SELECT * INTO v_loan FROM public.loan_details WHERE account_id = p_account_id FOR UPDATE;
  IF auth.uid() IS NULL OR v_loan.account_id IS NULL
     OR v_loan.emi_auto_bill IS NULL
     OR NOT private.can_write_household(v_loan.household_id)
     OR NOT private.can_access_account(p_account_id, v_loan.household_id) THEN
    RAISE EXCEPTION 'You cannot change this EMI.' USING ERRCODE = '42501';
  END IF;
  IF p_gst_bps IS NULL OR p_gst_bps NOT BETWEEN 0 AND 10000 THEN
    RAISE EXCEPTION 'The GST rate must be from 0 to 100 percent.' USING ERRCODE = '22023';
  END IF;
  UPDATE public.loan_details SET emi_gst_bps = p_gst_bps WHERE account_id = p_account_id;
  UPDATE public.card_emi_months
  SET gst_minor = private.emi_gst(interest_minor, p_gst_bps)
  WHERE account_id = p_account_id AND NOT before_app AND billed_at IS NULL;
END;
$$;
REVOKE ALL ON FUNCTION public.set_card_emi_gst(uuid, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_card_emi_gst(uuid, integer) TO authenticated;

-- 6. Converting to an EMI is not a payment of an older bill ----------------------------
-- As in 20261209000200, leaving out money that comes from a card EMI.
CREATE OR REPLACE FUNCTION private.auto_link_payment(p_transaction_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_tx public.transactions%ROWTYPE;
  v_stmt record;
  v_unallocated bigint;
  v_remaining bigint;
  v_apply bigint;
BEGIN
  SELECT * INTO v_tx FROM public.transactions WHERE id = p_transaction_id;
  IF NOT FOUND
     OR v_tx.transaction_type <> 'transfer'
     OR v_tx.reversal_of_id IS NOT NULL THEN
    RETURN;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.accounts a
    WHERE a.id = v_tx.transfer_account_id AND a.account_type = 'credit_card'
  ) OR EXISTS (
    SELECT 1 FROM public.accounts a
    WHERE a.id = v_tx.account_id AND a.account_type = 'credit_card'
  ) OR private.is_card_emi_account(v_tx.account_id) THEN
    RETURN;
  END IF;

  -- One writer at a time per card.
  PERFORM pg_advisory_xact_lock(hashtextextended(v_tx.transfer_account_id::text, 0));

  v_unallocated := v_tx.amount_minor - COALESCE((
    SELECT SUM(p.allocated_amount_minor)
    FROM public.credit_card_statement_payments p
    WHERE p.transaction_id = v_tx.id
  ), 0);

  FOR v_stmt IN
    SELECT s.id, s.account_id, s.household_id, s.total_amount_minor
    FROM public.credit_card_statements s
    WHERE s.account_id = v_tx.transfer_account_id
      AND s.currency_code = v_tx.currency_code
      AND s.statement_date <= v_tx.transaction_date
    ORDER BY s.statement_date, s.created_at
    FOR UPDATE
  LOOP
    EXIT WHEN v_unallocated <= 0;
    v_remaining := v_stmt.total_amount_minor
                   - private.statement_valid_paid_minor(v_stmt.id);
    CONTINUE WHEN v_remaining <= 0;
    v_apply := LEAST(v_unallocated, v_remaining);

    INSERT INTO public.credit_card_statement_payments (
      statement_id, transaction_id, account_id, household_id,
      allocated_amount_minor, created_by
    ) VALUES (
      v_stmt.id, v_tx.id, v_stmt.account_id, v_stmt.household_id,
      v_apply, v_tx.created_by
    )
    ON CONFLICT (statement_id, transaction_id) DO NOTHING;

    v_unallocated := v_unallocated - v_apply;
  END LOOP;
END;
$$;

CREATE OR REPLACE FUNCTION private.auto_link_payments_to_statement(p_statement_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_stmt public.credit_card_statements%ROWTYPE;
  v_pay record;
  v_remaining bigint;
  v_apply bigint;
BEGIN
  SELECT * INTO v_stmt FROM public.credit_card_statements WHERE id = p_statement_id;
  IF NOT FOUND THEN
    RETURN;
  END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended(v_stmt.account_id::text, 0));

  v_remaining := v_stmt.total_amount_minor
                 - private.statement_valid_paid_minor(v_stmt.id);

  FOR v_pay IN
    SELECT t.id AS transaction_id,
           t.created_by,
           t.amount_minor - COALESCE(al.allocated_minor, 0) AS unallocated_minor
    FROM public.transactions t
    JOIN public.accounts src
      ON src.id = t.account_id AND src.account_type <> 'credit_card'
    LEFT JOIN (
      SELECT p.transaction_id, SUM(p.allocated_amount_minor) AS allocated_minor
      FROM public.credit_card_statement_payments p
      GROUP BY p.transaction_id
    ) al ON al.transaction_id = t.id
    WHERE t.transfer_account_id = v_stmt.account_id
      AND NOT private.is_card_emi_account(t.account_id)
      AND t.transaction_type = 'transfer'
      AND t.reversal_of_id IS NULL
      AND t.currency_code = v_stmt.currency_code
      AND t.transaction_date >= v_stmt.statement_date
      AND NOT EXISTS (
        SELECT 1 FROM public.transactions r WHERE r.reversal_of_id = t.id
      )
      AND t.amount_minor - COALESCE(al.allocated_minor, 0) > 0
    ORDER BY t.transaction_date, t.created_at
  LOOP
    EXIT WHEN v_remaining <= 0;
    v_apply := LEAST(v_pay.unallocated_minor, v_remaining);

    INSERT INTO public.credit_card_statement_payments (
      statement_id, transaction_id, account_id, household_id,
      allocated_amount_minor, created_by
    ) VALUES (
      v_stmt.id, v_pay.transaction_id, v_stmt.account_id, v_stmt.household_id,
      v_apply, v_pay.created_by
    )
    ON CONFLICT (statement_id, transaction_id) DO NOTHING;

    v_remaining := v_remaining - v_apply;
  END LOOP;
END;
$$;

-- As in 20261209000100, with the same exception.
CREATE OR REPLACE VIEW public.credit_card_unallocated_payments
WITH (security_invoker = true)
AS
SELECT
  t.id AS transaction_id,
  t.household_id,
  t.transfer_account_id AS card_account_id,
  t.account_id AS source_account_id,
  t.amount_minor,
  t.currency_code,
  t.transaction_date,
  t.description,
  (t.amount_minor - COALESCE(al.allocated_minor, 0))::bigint AS unallocated_minor
FROM public.transactions AS t
JOIN public.accounts AS card
  ON card.id = t.transfer_account_id
 AND card.account_type = 'credit_card'
JOIN public.accounts AS src
  ON src.id = t.account_id
 AND src.account_type <> 'credit_card'
LEFT JOIN (
  SELECT p.transaction_id, SUM(p.allocated_amount_minor) AS allocated_minor
  FROM public.credit_card_statement_payments AS p
  GROUP BY p.transaction_id
) AS al ON al.transaction_id = t.id
WHERE t.transaction_type = 'transfer'
  AND NOT EXISTS (
    SELECT 1 FROM public.loan_details AS emi
    WHERE emi.account_id = t.account_id AND emi.kind = 'card_emi'
  )
  AND t.reversal_of_id IS NULL
  AND NOT EXISTS (
    SELECT 1 FROM public.transactions AS r WHERE r.reversal_of_id = t.id
  )
  AND t.amount_minor - COALESCE(al.allocated_minor, 0) > 0;

COMMIT;
