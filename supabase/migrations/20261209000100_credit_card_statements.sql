-- Credit-card statement tracking (manual entry) and payment allocation.
-- Review this migration before applying it to Supabase.
--
-- ADDITIVE ONLY: this migration does not alter or delete any existing table,
-- row, policy or grant. It adds two tables, two read views, helper functions,
-- two RPCs, and re-creates public.write_financial_audit_event() with the SAME
-- body as 20261124000300 plus two new CASE branches.
--
-- Design notes:
-- * Statements are typed in from the bank statement; nothing is derived from
--   transactions.
-- * A payment is an EXISTING transfer transaction (account -> credit card)
--   linked to a statement through credit_card_statement_payments. No second
--   expense is created.
-- * Reversed transfers stop counting automatically: a transfer is reversed when
--   a transactions row exists with reversal_of_id = that transfer's id.
-- * Statement status (unpaid / partially_paid / paid / overdue) is computed in
--   a view, never stored, so it cannot go stale.

BEGIN;

-- =============================================================================
-- 1. Statements
-- =============================================================================
CREATE TABLE public.credit_card_statements (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  account_id uuid NOT NULL
    REFERENCES public.accounts(id) ON DELETE RESTRICT,
  household_id uuid NOT NULL
    REFERENCES public.households(id) ON DELETE CASCADE,
  statement_period_start date NOT NULL,
  statement_period_end date NOT NULL,
  statement_date date NOT NULL,
  payment_due_date date NOT NULL,
  total_amount_minor bigint NOT NULL
    CHECK (total_amount_minor >= 0),
  minimum_due_minor bigint NOT NULL
    CHECK (minimum_due_minor >= 0),
  -- Set from the card account by the validation trigger.
  currency_code text NOT NULL
    CHECK (currency_code ~ '^[A-Z]{3}$'),
  notes text
    CHECK (notes IS NULL OR length(notes) <= 500),
  -- Internal audit metadata, populated by the validation trigger.
  entity_scope text NOT NULL
    CHECK (entity_scope IN ('personal', 'family')),
  entity_owner_user_id uuid REFERENCES auth.users(id),
  created_by uuid NOT NULL REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT credit_card_statements_scope_owner_check CHECK (
    (entity_scope = 'personal' AND entity_owner_user_id IS NOT NULL)
    OR
    (entity_scope = 'family' AND entity_owner_user_id IS NULL)
  ),
  CONSTRAINT credit_card_statements_period_check
    CHECK (statement_period_end >= statement_period_start),
  CONSTRAINT credit_card_statements_date_check
    CHECK (statement_date >= statement_period_end),
  CONSTRAINT credit_card_statements_due_check
    CHECK (payment_due_date >= statement_date),
  CONSTRAINT credit_card_statements_minimum_check
    CHECK (minimum_due_minor <= total_amount_minor),
  CONSTRAINT credit_card_statements_unique_per_card
    UNIQUE (account_id, statement_date)
);

CREATE INDEX credit_card_statements_account_date_idx
  ON public.credit_card_statements(account_id, statement_date DESC);
CREATE INDEX credit_card_statements_household_idx
  ON public.credit_card_statements(household_id);

-- =============================================================================
-- 2. Payment allocations (link an existing transfer to a statement)
-- =============================================================================
-- Rows are written ONLY by the RPCs below (direct writes are revoked), so the
-- denormalised household_id / account_id always match the statement.
CREATE TABLE public.credit_card_statement_payments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  statement_id uuid NOT NULL
    REFERENCES public.credit_card_statements(id) ON DELETE RESTRICT,
  transaction_id uuid NOT NULL
    REFERENCES public.transactions(id) ON DELETE RESTRICT,
  account_id uuid NOT NULL REFERENCES public.accounts(id),
  household_id uuid NOT NULL
    REFERENCES public.households(id) ON DELETE CASCADE,
  allocated_amount_minor bigint NOT NULL
    CHECK (allocated_amount_minor > 0),
  created_by uuid NOT NULL REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT credit_card_statement_payments_unique_link
    UNIQUE (statement_id, transaction_id)
);

CREATE INDEX credit_card_statement_payments_statement_idx
  ON public.credit_card_statement_payments(statement_id);
CREATE INDEX credit_card_statement_payments_transaction_idx
  ON public.credit_card_statement_payments(transaction_id);

-- =============================================================================
-- 3. Helper: allocated amount that still counts (excludes reversed transfers)
-- =============================================================================
CREATE OR REPLACE FUNCTION private.statement_valid_paid_minor(p_statement_id uuid)
RETURNS bigint
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT COALESCE(SUM(p.allocated_amount_minor), 0)::bigint
  FROM public.credit_card_statement_payments AS p
  WHERE p.statement_id = p_statement_id
    AND NOT EXISTS (
      SELECT 1
      FROM public.transactions AS r
      WHERE r.reversal_of_id = p.transaction_id
    );
$$;

REVOKE ALL ON FUNCTION private.statement_valid_paid_minor(uuid)
  FROM PUBLIC, anon, authenticated;

-- =============================================================================
-- 4. Statement validation trigger (protected columns and consistency)
-- =============================================================================
CREATE OR REPLACE FUNCTION private.validate_credit_card_statement()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_account_type text;
  v_account_household_id uuid;
  v_account_currency text;
  v_visibility text;
  v_owner_user_id uuid;
  v_workspace_type text;
  v_personal_owner_user_id uuid;
BEGIN
  IF TG_OP = 'UPDATE' THEN
    IF OLD.account_id IS DISTINCT FROM NEW.account_id
       OR OLD.household_id IS DISTINCT FROM NEW.household_id THEN
      RAISE EXCEPTION 'A statement cannot be moved to another card or workspace.'
        USING ERRCODE = '42501';
    END IF;
    NEW.currency_code := OLD.currency_code;
    NEW.created_by := OLD.created_by;
    NEW.created_at := OLD.created_at;
    NEW.updated_at := now();
  ELSE
    NEW.created_by := auth.uid();
  END IF;

  SELECT
    a.account_type, a.household_id, a.currency_code, a.visibility,
    a.owner_user_id, h.workspace_type, h.personal_owner_user_id
  INTO
    v_account_type, v_account_household_id, v_account_currency, v_visibility,
    v_owner_user_id, v_workspace_type, v_personal_owner_user_id
  FROM public.accounts AS a
  JOIN public.households AS h ON h.id = a.household_id
  WHERE a.id = NEW.account_id;

  IF NOT FOUND
     OR v_account_household_id IS DISTINCT FROM NEW.household_id
     OR v_account_type IS DISTINCT FROM 'credit_card' THEN
    RAISE EXCEPTION 'The selected account is not a valid credit-card account.'
      USING ERRCODE = '23514';
  END IF;

  NEW.currency_code := v_account_currency;

  IF v_workspace_type = 'personal'
     AND v_visibility = 'personal'
     AND v_owner_user_id IS NOT NULL
     AND v_owner_user_id = v_personal_owner_user_id THEN
    NEW.entity_scope := 'personal';
    NEW.entity_owner_user_id := v_owner_user_id;
  ELSIF v_workspace_type = 'family'
        AND v_visibility = 'shared'
        AND v_owner_user_id IS NULL THEN
    NEW.entity_scope := 'family';
    NEW.entity_owner_user_id := NULL;
  ELSE
    RAISE EXCEPTION 'The credit-card account has an invalid workspace configuration.'
      USING ERRCODE = '23514';
  END IF;

  -- A statement total can never drop below payments that still count.
  IF TG_OP = 'UPDATE'
     AND NEW.total_amount_minor < private.statement_valid_paid_minor(OLD.id) THEN
    RAISE EXCEPTION 'The statement total cannot be less than the payments already allocated to it.'
      USING ERRCODE = '23514';
  END IF;

  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION private.validate_credit_card_statement()
  FROM PUBLIC, anon, authenticated;

CREATE TRIGGER credit_card_statements_validate
BEFORE INSERT OR UPDATE ON public.credit_card_statements
FOR EACH ROW
EXECUTE FUNCTION private.validate_credit_card_statement();

-- =============================================================================
-- 5. RLS and narrowly scoped grants
-- =============================================================================
-- Statements: readable by anyone who can access the card; managed by the same
-- people who manage card settings (personal owner, or family owner/admin).
ALTER TABLE public.credit_card_statements ENABLE ROW LEVEL SECURITY;

CREATE POLICY credit_card_statements_select_authorized
ON public.credit_card_statements
FOR SELECT TO authenticated
USING (private.can_access_account(account_id, household_id));

CREATE POLICY credit_card_statements_insert_authorized
ON public.credit_card_statements
FOR INSERT TO authenticated
WITH CHECK (private.can_manage_credit_card_details(account_id, household_id));

CREATE POLICY credit_card_statements_update_authorized
ON public.credit_card_statements
FOR UPDATE TO authenticated
USING (private.can_manage_credit_card_details(account_id, household_id))
WITH CHECK (private.can_manage_credit_card_details(account_id, household_id));

CREATE POLICY credit_card_statements_delete_authorized
ON public.credit_card_statements
FOR DELETE TO authenticated
USING (private.can_manage_credit_card_details(account_id, household_id));

REVOKE ALL ON public.credit_card_statements FROM PUBLIC, anon, authenticated;

GRANT SELECT (
  id, account_id, household_id, statement_period_start, statement_period_end,
  statement_date, payment_due_date, total_amount_minor, minimum_due_minor,
  currency_code, notes, created_by, created_at, updated_at
) ON public.credit_card_statements TO authenticated;

GRANT INSERT (
  account_id, household_id, statement_period_start, statement_period_end,
  statement_date, payment_due_date, total_amount_minor, minimum_due_minor, notes
) ON public.credit_card_statements TO authenticated;

GRANT UPDATE (
  statement_period_start, statement_period_end, statement_date,
  payment_due_date, total_amount_minor, minimum_due_minor, notes
) ON public.credit_card_statements TO authenticated;

-- DELETE is allowed by RLS but is blocked by the RESTRICT foreign key once any
-- payment is allocated to the statement.
GRANT DELETE ON public.credit_card_statements TO authenticated;

-- Allocations: read-only for clients; writes go through the RPCs in section 7.
ALTER TABLE public.credit_card_statement_payments ENABLE ROW LEVEL SECURITY;

CREATE POLICY credit_card_statement_payments_select_authorized
ON public.credit_card_statement_payments
FOR SELECT TO authenticated
USING (private.can_access_account(account_id, household_id));

REVOKE ALL ON public.credit_card_statement_payments FROM PUBLIC, anon, authenticated;

GRANT SELECT (
  id, statement_id, transaction_id, account_id, household_id,
  allocated_amount_minor, created_by, created_at
) ON public.credit_card_statement_payments TO authenticated;

-- =============================================================================
-- 6. Audit handling
-- =============================================================================
-- Same body as 20261124000300 plus branches for the two new tables.
CREATE OR REPLACE FUNCTION public.write_financial_audit_event()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_row jsonb;
  v_household_id uuid;
  v_entity_id uuid;
  v_scope text := 'legacy_unknown';
  v_owner_user_id uuid := NULL;
  v_transfer_account_id uuid;
  v_source_visibility text;
  v_source_owner uuid;
  v_destination_visibility text;
  v_destination_owner uuid;
  v_goal_scope text;
  v_goal_owner uuid;
  v_stmt_scope text;
  v_stmt_owner uuid;
BEGIN
  IF TG_OP = 'DELETE' THEN
    v_row := to_jsonb(OLD);
  ELSE
    v_row := to_jsonb(NEW);
  END IF;

  v_household_id := (v_row->>'household_id')::uuid;
  v_entity_id := (v_row->>'id')::uuid;

  CASE TG_TABLE_NAME

    WHEN 'accounts' THEN
      IF v_row->>'visibility' = 'personal' THEN
        v_scope := 'personal';
        v_owner_user_id := (v_row->>'owner_user_id')::uuid;
      ELSIF v_row->>'visibility' = 'shared' THEN
        v_scope := 'family';
      END IF;

    WHEN 'credit_card_details', 'credit_card_statements' THEN
      IF v_row->>'entity_scope' IN ('personal', 'family') THEN
        v_scope := v_row->>'entity_scope';
        v_owner_user_id :=
          NULLIF(v_row->>'entity_owner_user_id', '')::uuid;
      END IF;

    WHEN 'credit_card_statement_payments' THEN
      SELECT s.entity_scope, s.entity_owner_user_id
      INTO v_stmt_scope, v_stmt_owner
      FROM public.credit_card_statements AS s
      WHERE s.id = (v_row->>'statement_id')::uuid
        AND s.household_id = v_household_id;

      IF v_stmt_scope IN ('personal', 'family') THEN
        v_scope := v_stmt_scope;
        v_owner_user_id := v_stmt_owner;
      END IF;

    WHEN 'budgets', 'fire_plans', 'savings_goals' THEN
      IF v_row->>'plan_scope' = 'personal' THEN
        v_scope := 'personal';
        v_owner_user_id := (v_row->>'owner_user_id')::uuid;
      ELSIF v_row->>'plan_scope' = 'family' THEN
        v_scope := 'family';
      END IF;

    WHEN 'goal_milestones', 'goal_contributions' THEN
      SELECT g.plan_scope, g.owner_user_id
      INTO v_goal_scope, v_goal_owner
      FROM public.savings_goals AS g
      WHERE g.id = (v_row->>'goal_id')::uuid
        AND g.household_id = v_household_id;

      IF v_goal_scope = 'personal' THEN
        v_scope := 'personal';
        v_owner_user_id := v_goal_owner;
      ELSIF v_goal_scope = 'family' THEN
        v_scope := 'family';
      END IF;

    WHEN 'transactions' THEN
      v_transfer_account_id :=
        NULLIF(v_row->>'transfer_account_id', '')::uuid;

      SELECT
        a.visibility,
        a.owner_user_id,
        d.visibility,
        d.owner_user_id
      INTO
        v_source_visibility,
        v_source_owner,
        v_destination_visibility,
        v_destination_owner
      FROM public.accounts AS a
      LEFT JOIN public.accounts AS d
        ON d.id = v_transfer_account_id
       AND d.household_id = v_household_id
      WHERE a.id = (v_row->>'account_id')::uuid
        AND a.household_id = v_household_id;

      IF v_source_visibility = 'personal'
         AND (
           v_transfer_account_id IS NULL
           OR (
             v_destination_visibility = 'personal'
             AND v_destination_owner = v_source_owner
           )
         )
      THEN
        v_scope := 'personal';
        v_owner_user_id := v_source_owner;

      ELSIF v_source_visibility = 'shared'
         AND (
           v_transfer_account_id IS NULL
           OR (
             v_destination_visibility = 'shared'
             AND v_destination_owner IS NULL
           )
         )
      THEN
        v_scope := 'family';
      END IF;

  END CASE;

  INSERT INTO public.audit_events (
    household_id,
    actor_user_id,
    entity_table,
    entity_id,
    action,
    entity_scope,
    entity_owner_user_id
  )
  VALUES (
    v_household_id,
    auth.uid(),
    TG_TABLE_NAME,
    v_entity_id,
    TG_OP,
    v_scope,
    v_owner_user_id
  );

  IF TG_OP = 'DELETE' THEN
    RETURN OLD;
  END IF;

  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.write_financial_audit_event()
  FROM PUBLIC, anon, authenticated;

CREATE TRIGGER credit_card_statements_audit_event
AFTER INSERT OR UPDATE OR DELETE ON public.credit_card_statements
FOR EACH ROW
EXECUTE FUNCTION public.write_financial_audit_event();

CREATE TRIGGER credit_card_statement_payments_audit_event
AFTER INSERT OR UPDATE OR DELETE ON public.credit_card_statement_payments
FOR EACH ROW
EXECUTE FUNCTION public.write_financial_audit_event();

-- =============================================================================
-- 7. RPCs for payment allocation
-- =============================================================================
-- Link part (or all) of an existing transfer into the card to a statement.
-- Members, admins and owners may allocate (viewers may not). The caller must
-- have access to both accounts of the transfer.
CREATE OR REPLACE FUNCTION public.allocate_statement_payment(
  p_statement_id uuid,
  p_transaction_id uuid,
  p_amount_minor bigint
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_statement public.credit_card_statements%ROWTYPE;
  v_tx public.transactions%ROWTYPE;
  v_source_type text;
  v_tx_allocated bigint;
  v_statement_paid bigint;
  v_payment_id uuid;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;

  IF p_amount_minor IS NULL OR p_amount_minor <= 0 THEN
    RAISE EXCEPTION 'The allocated amount must be greater than zero.'
      USING ERRCODE = '22023';
  END IF;

  -- Lock the statement, then the transaction, so concurrent allocations are
  -- serialised and cannot jointly exceed either amount.
  SELECT * INTO v_statement
  FROM public.credit_card_statements
  WHERE id = p_statement_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Statement not found.' USING ERRCODE = 'P0002';
  END IF;

  IF NOT private.can_write_household(v_statement.household_id)
     OR NOT private.can_access_account(v_statement.account_id, v_statement.household_id) THEN
    RAISE EXCEPTION 'You do not have permission to record payments for this statement.'
      USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_tx
  FROM public.transactions
  WHERE id = p_transaction_id
  FOR UPDATE;

  IF NOT FOUND OR v_tx.household_id <> v_statement.household_id THEN
    RAISE EXCEPTION 'Transaction not found.' USING ERRCODE = 'P0002';
  END IF;

  IF NOT private.can_access_account(v_tx.account_id, v_tx.household_id) THEN
    RAISE EXCEPTION 'You cannot access the payment source account.'
      USING ERRCODE = '42501';
  END IF;

  IF v_tx.transaction_type <> 'transfer'
     OR v_tx.transfer_account_id IS DISTINCT FROM v_statement.account_id THEN
    RAISE EXCEPTION 'Only a transfer into this credit card can be allocated to its statement.'
      USING ERRCODE = '23514';
  END IF;

  IF v_tx.reversal_of_id IS NOT NULL THEN
    RAISE EXCEPTION 'A reversal transaction cannot be allocated as a payment.'
      USING ERRCODE = '23514';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.transactions r WHERE r.reversal_of_id = v_tx.id
  ) THEN
    RAISE EXCEPTION 'This payment has been reversed and cannot be allocated.'
      USING ERRCODE = '23514';
  END IF;

  IF v_tx.currency_code <> v_statement.currency_code THEN
    RAISE EXCEPTION 'The payment currency does not match the statement currency.'
      USING ERRCODE = '23514';
  END IF;

  -- Payments from any account other than another credit card.
  SELECT a.account_type INTO v_source_type
  FROM public.accounts a WHERE a.id = v_tx.account_id;
  IF v_source_type = 'credit_card' THEN
    RAISE EXCEPTION 'A payment cannot come from another credit card.'
      USING ERRCODE = '23514';
  END IF;

  SELECT COALESCE(SUM(p.allocated_amount_minor), 0)::bigint
  INTO v_tx_allocated
  FROM public.credit_card_statement_payments p
  WHERE p.transaction_id = v_tx.id;

  IF v_tx_allocated + p_amount_minor > v_tx.amount_minor THEN
    RAISE EXCEPTION 'This allocation exceeds the unallocated part of the payment.'
      USING ERRCODE = '23514';
  END IF;

  v_statement_paid := private.statement_valid_paid_minor(v_statement.id);

  IF v_statement_paid + p_amount_minor > v_statement.total_amount_minor THEN
    RAISE EXCEPTION 'This allocation exceeds the remaining balance of the statement.'
      USING ERRCODE = '23514';
  END IF;

  INSERT INTO public.credit_card_statement_payments (
    statement_id, transaction_id, account_id, household_id,
    allocated_amount_minor, created_by
  ) VALUES (
    v_statement.id, v_tx.id, v_statement.account_id, v_statement.household_id,
    p_amount_minor, auth.uid()
  )
  RETURNING id INTO v_payment_id;

  RETURN v_payment_id;
END;
$$;

-- Unlink a payment from a statement. The underlying transfer is untouched.
CREATE OR REPLACE FUNCTION public.remove_statement_payment(p_payment_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_payment public.credit_card_statement_payments%ROWTYPE;
  v_statement public.credit_card_statements%ROWTYPE;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_payment
  FROM public.credit_card_statement_payments
  WHERE id = p_payment_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Payment allocation not found.' USING ERRCODE = 'P0002';
  END IF;

  SELECT * INTO v_statement
  FROM public.credit_card_statements
  WHERE id = v_payment.statement_id
  FOR UPDATE;

  IF NOT private.can_write_household(v_statement.household_id)
     OR NOT private.can_access_account(v_statement.account_id, v_statement.household_id) THEN
    RAISE EXCEPTION 'You do not have permission to change payments for this statement.'
      USING ERRCODE = '42501';
  END IF;

  DELETE FROM public.credit_card_statement_payments WHERE id = p_payment_id;
END;
$$;

REVOKE ALL ON FUNCTION public.allocate_statement_payment(uuid, uuid, bigint)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.allocate_statement_payment(uuid, uuid, bigint)
  TO authenticated;

REVOKE ALL ON FUNCTION public.remove_statement_payment(uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.remove_statement_payment(uuid)
  TO authenticated;

-- =============================================================================
-- 8. Read views (security_invoker: the caller's RLS stays in effect)
-- =============================================================================
-- Status rules:
--   paid           remaining = 0
--   overdue        remaining > 0 and the due date has passed (even if the
--                  minimum was paid)
--   partially_paid remaining > 0, not overdue, some valid payment recorded
--   unpaid         no valid payment recorded
-- NOTE: "past due" uses the database date (UTC), so it can lag Indian local
-- time by up to 5.5 hours around midnight.
CREATE OR REPLACE VIEW public.credit_card_statement_summary
WITH (security_invoker = true)
AS
SELECT
  s.id,
  s.account_id,
  s.household_id,
  s.statement_period_start,
  s.statement_period_end,
  s.statement_date,
  s.payment_due_date,
  s.total_amount_minor,
  s.minimum_due_minor,
  s.currency_code,
  s.notes,
  s.created_at,
  s.updated_at,
  COALESCE(pay.paid_minor, 0)::bigint AS paid_minor,
  GREATEST(s.total_amount_minor - COALESCE(pay.paid_minor, 0), 0)::bigint
    AS remaining_minor,
  (COALESCE(pay.paid_minor, 0) >= s.minimum_due_minor) AS minimum_paid,
  pay.last_payment_date,
  CASE
    WHEN s.total_amount_minor - COALESCE(pay.paid_minor, 0) <= 0 THEN 'paid'
    WHEN s.payment_due_date < current_date THEN 'overdue'
    WHEN COALESCE(pay.paid_minor, 0) > 0 THEN 'partially_paid'
    ELSE 'unpaid'
  END AS status
FROM public.credit_card_statements AS s
LEFT JOIN LATERAL (
  SELECT
    SUM(p.allocated_amount_minor) AS paid_minor,
    MAX(t.transaction_date) AS last_payment_date
  FROM public.credit_card_statement_payments AS p
  JOIN public.transactions AS t ON t.id = p.transaction_id
  WHERE p.statement_id = s.id
    AND NOT EXISTS (
      SELECT 1 FROM public.transactions AS r WHERE r.reversal_of_id = p.transaction_id
    )
) AS pay ON true;

-- Transfers into a credit card that are not fully allocated to statements yet.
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
  AND t.reversal_of_id IS NULL
  AND NOT EXISTS (
    SELECT 1 FROM public.transactions AS r WHERE r.reversal_of_id = t.id
  )
  AND t.amount_minor - COALESCE(al.allocated_minor, 0) > 0;

REVOKE ALL ON public.credit_card_statement_summary FROM PUBLIC, anon, authenticated;
REVOKE ALL ON public.credit_card_unallocated_payments FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.credit_card_statement_summary TO authenticated;
GRANT SELECT ON public.credit_card_unallocated_payments TO authenticated;

COMMIT;
