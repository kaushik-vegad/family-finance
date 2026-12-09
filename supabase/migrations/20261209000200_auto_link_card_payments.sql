-- Automatically link card payments to credit-card statements.
-- Review this migration before applying it to Supabase.
--
-- ADDITIVE ONLY: adds helper functions and two AFTER INSERT triggers. No table,
-- policy or existing function is changed and no data is touched.
--
-- Rules:
-- * A transfer INTO a credit card (from any non-card account) is applied,
--   oldest statement first, to statements whose statement date is on or before
--   the payment date and that still have a balance remaining. Anything left over
--   stays unlinked (for example a pre-payment) and can be linked later.
-- * A payment dated BEFORE a statement's date is never applied to it: it was
--   already part of the balance the bank printed.
-- * When a new statement is added, existing unlinked payments dated on or after
--   its statement date are applied to it.
-- * Reversal rows are ignored, and a reversed transfer stops counting through
--   the existing reversal logic.
-- * Safety: both triggers swallow their own errors (they raise a WARNING). The
--   auto-link can never make a transfer or a statement fail to save.
-- * Users can still unlink or re-link payments by hand.

BEGIN;

-- 1. Apply one transfer to the card's open statements, oldest first.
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
  ) THEN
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

-- 2. Apply existing unlinked payments to a newly added statement.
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

-- 3. Trigger wrappers that can never block the original insert.
CREATE OR REPLACE FUNCTION private.trg_auto_link_payment()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  BEGIN
    PERFORM private.auto_link_payment(NEW.id);
  EXCEPTION WHEN OTHERS THEN
    RAISE WARNING 'Automatic statement payment link skipped: %', SQLERRM;
  END;
  RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION private.trg_auto_link_statement()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  BEGIN
    PERFORM private.auto_link_payments_to_statement(NEW.id);
  EXCEPTION WHEN OTHERS THEN
    RAISE WARNING 'Automatic statement payment link skipped: %', SQLERRM;
  END;
  RETURN NULL;
END;
$$;

REVOKE ALL ON FUNCTION private.auto_link_payment(uuid)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.auto_link_payments_to_statement(uuid)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.trg_auto_link_payment()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.trg_auto_link_statement()
  FROM PUBLIC, anon, authenticated;

CREATE TRIGGER transactions_auto_link_card_payment
AFTER INSERT ON public.transactions
FOR EACH ROW
WHEN (NEW.transaction_type = 'transfer' AND NEW.reversal_of_id IS NULL)
EXECUTE FUNCTION private.trg_auto_link_payment();

CREATE TRIGGER credit_card_statements_auto_link_payments
AFTER INSERT ON public.credit_card_statements
FOR EACH ROW
EXECUTE FUNCTION private.trg_auto_link_statement();

COMMIT;
