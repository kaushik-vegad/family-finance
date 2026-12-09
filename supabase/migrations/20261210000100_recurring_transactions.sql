-- Recurring transactions (rent, EMIs, SIPs, subscriptions, salary, bills).
-- Review this migration before applying it to Supabase.
--
-- ADDITIVE ONLY: two new tables, helper functions, three RPCs, RLS policies and
-- an audit trigger. The existing transactions table is NOT altered. No existing
-- data is changed or removed. public.write_financial_audit_event() is
-- re-created with the SAME body as the credit-card statements migration plus
-- one extra table name in the existing 'transactions' branch.
--
-- Model
--   recurring_transactions      the schedule (amount, accounts, frequency, next date)
--   recurring_transaction_runs  one row per occurrence that was posted or skipped
--                               (UNIQUE per occurrence date, so nothing posts twice)
-- Posted occurrences are ordinary rows in public.transactions, created by the
-- RPCs under the same account and household rules as a manual entry.

-- 1. Tables ------------------------------------------------------------------

CREATE TABLE public.recurring_transactions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  household_id uuid NOT NULL REFERENCES public.households(id) ON DELETE CASCADE,
  transaction_type text NOT NULL
    CHECK (transaction_type IN ('income', 'expense', 'transfer')),
  account_id uuid NOT NULL REFERENCES public.accounts(id),
  transfer_account_id uuid REFERENCES public.accounts(id),
  amount_minor bigint NOT NULL CHECK (amount_minor > 0),
  currency_code text NOT NULL CHECK (currency_code ~ '^[A-Z]{3}$'),
  category_name text NOT NULL
    CHECK (length(trim(category_name)) BETWEEN 1 AND 80),
  description text CHECK (description IS NULL OR length(description) <= 500),
  frequency text NOT NULL CHECK (frequency IN ('weekly', 'monthly', 'yearly')),
  interval_count integer NOT NULL DEFAULT 1
    CHECK (interval_count BETWEEN 1 AND 52),
  start_date date NOT NULL,
  end_date date,
  next_due_date date NOT NULL,
  anchor_day smallint NOT NULL CHECK (anchor_day BETWEEN 1 AND 31),
  -- true: posted automatically when due. false: waits for the user to confirm
  -- (useful for bills whose amount changes).
  auto_post boolean NOT NULL DEFAULT true,
  is_active boolean NOT NULL DEFAULT true,
  created_by uuid NOT NULL REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT recurring_transfer_target_check CHECK (
    (transaction_type = 'transfer'
       AND transfer_account_id IS NOT NULL
       AND transfer_account_id <> account_id)
    OR (transaction_type <> 'transfer' AND transfer_account_id IS NULL)
  ),
  CONSTRAINT recurring_end_after_start_check
    CHECK (end_date IS NULL OR end_date >= start_date)
);

CREATE INDEX recurring_transactions_household_due_idx
  ON public.recurring_transactions (household_id, is_active, next_due_date);
CREATE INDEX recurring_transactions_account_idx
  ON public.recurring_transactions (account_id);

CREATE TABLE public.recurring_transaction_runs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  recurring_id uuid NOT NULL
    REFERENCES public.recurring_transactions(id),
  household_id uuid NOT NULL REFERENCES public.households(id) ON DELETE CASCADE,
  occurrence_date date NOT NULL,
  status text NOT NULL CHECK (status IN ('posted', 'skipped')),
  transaction_id uuid REFERENCES public.transactions(id),
  created_by uuid REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT recurring_runs_status_transaction_check CHECK (
    (status = 'posted' AND transaction_id IS NOT NULL)
    OR (status = 'skipped' AND transaction_id IS NULL)
  ),
  -- Each occurrence can be posted or skipped only once.
  CONSTRAINT recurring_runs_unique_occurrence UNIQUE (recurring_id, occurrence_date)
);

CREATE UNIQUE INDEX recurring_runs_transaction_unique_idx
  ON public.recurring_transaction_runs (transaction_id)
  WHERE transaction_id IS NOT NULL;
CREATE INDEX recurring_runs_household_idx
  ON public.recurring_transaction_runs (household_id, occurrence_date DESC);

-- 2. Date maths ----------------------------------------------------------------

-- The occurrence after p_current. Monthly and yearly schedules keep their
-- anchor day and clamp to the end of shorter months (31st -> 30th/28th).
CREATE FUNCTION private.recurring_next_date(
  p_current date,
  p_frequency text,
  p_interval integer,
  p_anchor_day integer
) RETURNS date
LANGUAGE plpgsql
IMMUTABLE
SET search_path = ''
AS $$
DECLARE
  v_first date;
  v_last_day integer;
BEGIN
  IF p_frequency = 'weekly' THEN
    RETURN p_current + (7 * p_interval);
  END IF;

  IF p_frequency = 'monthly' THEN
    v_first := (date_trunc('month', p_current)::date
                + make_interval(months => p_interval))::date;
  ELSIF p_frequency = 'yearly' THEN
    v_first := (date_trunc('month', p_current)::date
                + make_interval(months => 12 * p_interval))::date;
  ELSE
    RAISE EXCEPTION 'Unsupported frequency %', p_frequency;
  END IF;

  v_last_day := extract(day FROM
    (v_first + interval '1 month' - interval '1 day'))::integer;
  RETURN v_first + (least(p_anchor_day, v_last_day) - 1);
END;
$$;

-- 3. Validation trigger ----------------------------------------------------------

CREATE FUNCTION private.validate_recurring_transaction()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_source public.accounts%ROWTYPE;
  v_target public.accounts%ROWTYPE;
  v_guard integer := 0;
BEGIN
  IF TG_OP = 'INSERT' THEN
    NEW.next_due_date := NEW.start_date;
    NEW.anchor_day := extract(day FROM NEW.start_date)::smallint;
    NEW.is_active := true;
  ELSE
    -- Fields that define what the schedule is can never change after creation.
    IF NEW.household_id IS DISTINCT FROM OLD.household_id
       OR NEW.account_id IS DISTINCT FROM OLD.account_id
       OR NEW.transfer_account_id IS DISTINCT FROM OLD.transfer_account_id
       OR NEW.transaction_type IS DISTINCT FROM OLD.transaction_type
       OR NEW.currency_code IS DISTINCT FROM OLD.currency_code
       OR NEW.start_date IS DISTINCT FROM OLD.start_date
       OR NEW.created_by IS DISTINCT FROM OLD.created_by THEN
      RAISE EXCEPTION 'The accounts, type, currency and start date of a recurring transaction cannot be changed';
    END IF;
    NEW.updated_at := now();

    -- Switching a stopped schedule back on resumes from the next upcoming
    -- date; it never back-posts the time it was stopped.
    IF NOT OLD.is_active AND NEW.is_active THEN
      WHILE NEW.next_due_date < current_date AND v_guard < 2000 LOOP
        NEW.next_due_date := private.recurring_next_date(
          NEW.next_due_date, NEW.frequency, NEW.interval_count, NEW.anchor_day);
        v_guard := v_guard + 1;
      END LOOP;
    END IF;
  END IF;

  SELECT * INTO v_source FROM public.accounts WHERE id = NEW.account_id;
  IF NOT FOUND
     OR v_source.household_id <> NEW.household_id
     OR v_source.currency_code <> NEW.currency_code THEN
    RAISE EXCEPTION 'Source account, household and currency must match the recurring transaction';
  END IF;

  IF NEW.transaction_type = 'transfer' THEN
    SELECT * INTO v_target FROM public.accounts WHERE id = NEW.transfer_account_id;
    IF NOT FOUND
       OR v_target.household_id <> NEW.household_id
       OR v_target.currency_code <> NEW.currency_code THEN
      RAISE EXCEPTION 'Transfers must use accounts in the same household and currency';
    END IF;
    IF v_source.visibility <> v_target.visibility
       OR (v_source.visibility = 'personal'
           AND v_source.owner_user_id <> v_target.owner_user_id) THEN
      RAISE EXCEPTION 'Transfers must stay within shared accounts or the same person''s personal accounts';
    END IF;
  END IF;

  IF NEW.end_date IS NOT NULL AND NEW.next_due_date > NEW.end_date THEN
    NEW.is_active := false;
  END IF;

  RETURN NEW;
END;
$$;

CREATE TRIGGER recurring_transactions_validate
BEFORE INSERT OR UPDATE ON public.recurring_transactions
FOR EACH ROW EXECUTE FUNCTION private.validate_recurring_transaction();

REVOKE ALL ON FUNCTION private.validate_recurring_transaction()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.recurring_next_date(date, text, integer, integer)
  FROM PUBLIC, anon, authenticated;

-- 4. Row level security and client permissions ----------------------------------------

ALTER TABLE public.recurring_transactions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.recurring_transaction_runs ENABLE ROW LEVEL SECURITY;

-- Same visibility as transactions: you see a schedule only if you can see the
-- accounts it uses.
CREATE POLICY recurring_transactions_select_authorized
ON public.recurring_transactions FOR SELECT TO authenticated
USING (
  private.can_access_account(account_id, household_id)
  AND (transfer_account_id IS NULL
       OR private.can_access_account(transfer_account_id, household_id))
);

CREATE POLICY recurring_transactions_insert_authorized
ON public.recurring_transactions FOR INSERT TO authenticated
WITH CHECK (
  created_by = auth.uid()
  AND private.can_write_household(household_id)
  AND private.can_access_account(account_id, household_id)
  AND (transfer_account_id IS NULL
       OR private.can_access_account(transfer_account_id, household_id))
);

CREATE POLICY recurring_transactions_update_authorized
ON public.recurring_transactions FOR UPDATE TO authenticated
USING (
  private.can_write_household(household_id)
  AND private.can_access_account(account_id, household_id)
  AND (transfer_account_id IS NULL
       OR private.can_access_account(transfer_account_id, household_id))
)
WITH CHECK (
  private.can_write_household(household_id)
  AND private.can_access_account(account_id, household_id)
  AND (transfer_account_id IS NULL
       OR private.can_access_account(transfer_account_id, household_id))
);

-- Deleting is only possible while nothing has been posted or skipped (the
-- runs table restricts it); otherwise stop the schedule instead.
CREATE POLICY recurring_transactions_delete_authorized
ON public.recurring_transactions FOR DELETE TO authenticated
USING (
  private.can_write_household(household_id)
  AND private.can_access_account(account_id, household_id)
  AND (transfer_account_id IS NULL
       OR private.can_access_account(transfer_account_id, household_id))
);

CREATE POLICY recurring_runs_select_authorized
ON public.recurring_transaction_runs FOR SELECT TO authenticated
USING (
  EXISTS (
    SELECT 1 FROM public.recurring_transactions AS r
    WHERE r.id = recurring_id
  )
);

REVOKE ALL ON public.recurring_transactions FROM anon, authenticated;
REVOKE ALL ON public.recurring_transaction_runs FROM anon, authenticated;

GRANT SELECT ON public.recurring_transactions TO authenticated;
GRANT INSERT (
  household_id, transaction_type, account_id, transfer_account_id,
  amount_minor, currency_code, category_name, description, frequency,
  interval_count, start_date, end_date, auto_post, created_by
) ON public.recurring_transactions TO authenticated;
GRANT UPDATE (
  amount_minor, category_name, description, frequency, interval_count,
  end_date, auto_post, is_active
) ON public.recurring_transactions TO authenticated;
GRANT DELETE ON public.recurring_transactions TO authenticated;

-- Runs are written only by the RPCs below.
GRANT SELECT ON public.recurring_transaction_runs TO authenticated;

-- 5. Audit ---------------------------------------------------------------------------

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

    WHEN 'transactions', 'recurring_transactions' THEN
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

CREATE TRIGGER recurring_transactions_audit_event
AFTER INSERT OR UPDATE OR DELETE ON public.recurring_transactions
FOR EACH ROW EXECUTE FUNCTION public.write_financial_audit_event();

-- 6. Posting ---------------------------------------------------------------------------

-- Posts one occurrence of a (locked) schedule as a normal transaction and
-- records it. The caller has already checked permissions.
CREATE FUNCTION private.post_recurring_occurrence(
  p_rec public.recurring_transactions,
  p_amount_minor bigint DEFAULT NULL
) RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_tx_id uuid;
BEGIN
  INSERT INTO public.transactions (
    household_id, transaction_type, account_id, transfer_account_id,
    amount_minor, currency_code, category_name, description,
    transaction_date, created_by
  ) VALUES (
    p_rec.household_id, p_rec.transaction_type, p_rec.account_id,
    p_rec.transfer_account_id,
    coalesce(p_amount_minor, p_rec.amount_minor), p_rec.currency_code,
    p_rec.category_name, p_rec.description,
    least(p_rec.next_due_date, current_date), auth.uid()
  ) RETURNING id INTO v_tx_id;

  INSERT INTO public.recurring_transaction_runs (
    recurring_id, household_id, occurrence_date, status, transaction_id, created_by
  ) VALUES (
    p_rec.id, p_rec.household_id, p_rec.next_due_date, 'posted', v_tx_id, auth.uid()
  );

  RETURN v_tx_id;
END;
$$;

CREATE FUNCTION private.can_use_recurring(p_rec public.recurring_transactions)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT private.can_write_household(p_rec.household_id)
    AND private.can_access_account(p_rec.account_id, p_rec.household_id)
    AND (p_rec.transfer_account_id IS NULL
         OR private.can_access_account(p_rec.transfer_account_id, p_rec.household_id));
$$;

-- Moves a (locked) schedule to its next occurrence and closes it when it has
-- run past its end date.
CREATE FUNCTION private.advance_recurring(p_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_rec public.recurring_transactions%ROWTYPE;
  v_next date;
BEGIN
  SELECT * INTO v_rec FROM public.recurring_transactions WHERE id = p_id;
  v_next := private.recurring_next_date(
    v_rec.next_due_date, v_rec.frequency, v_rec.interval_count, v_rec.anchor_day);
  UPDATE public.recurring_transactions
  SET next_due_date = v_next,
      is_active = CASE WHEN v_rec.end_date IS NOT NULL AND v_next > v_rec.end_date
                       THEN false ELSE is_active END,
      updated_at = now()
  WHERE id = p_id;
END;
$$;

REVOKE ALL ON FUNCTION private.post_recurring_occurrence(public.recurring_transactions, bigint)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.can_use_recurring(public.recurring_transactions)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.advance_recurring(uuid)
  FROM PUBLIC, anon, authenticated;

-- Posts every automatic occurrence that is due (up to today) for one
-- workspace. Safe to call repeatedly and from several devices: each schedule is
-- locked, and an occurrence can only be recorded once. At most 60 occurrences
-- per schedule are posted per call; the rest follow on the next call.
CREATE FUNCTION public.post_due_recurring_transactions(
  p_household_id uuid
) RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_rec public.recurring_transactions%ROWTYPE;
  v_id uuid;
  v_posted integer := 0;
  v_count integer;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;
  IF NOT private.can_write_household(p_household_id) THEN
    RETURN 0;
  END IF;

  FOR v_id IN
    SELECT id FROM public.recurring_transactions
    WHERE household_id = p_household_id
      AND is_active AND auto_post
      AND next_due_date <= current_date
    ORDER BY next_due_date, created_at
  LOOP
    SELECT * INTO v_rec FROM public.recurring_transactions
    WHERE id = v_id FOR UPDATE SKIP LOCKED;
    CONTINUE WHEN NOT FOUND;
    CONTINUE WHEN NOT private.can_use_recurring(v_rec);

    v_count := 0;
    WHILE v_rec.is_active
          AND v_rec.next_due_date <= current_date
          AND v_count < 60 LOOP
      PERFORM private.post_recurring_occurrence(v_rec);
      PERFORM private.advance_recurring(v_rec.id);
      v_posted := v_posted + 1;
      v_count := v_count + 1;
      SELECT * INTO v_rec FROM public.recurring_transactions WHERE id = v_id;
    END LOOP;
  END LOOP;

  RETURN v_posted;
END;
$$;

-- Posts the next occurrence of one schedule now (for items that wait for
-- confirmation). An amount can be given when the bill differs this time.
CREATE FUNCTION public.confirm_recurring_occurrence(
  p_id uuid,
  p_amount_minor bigint DEFAULT NULL
) RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_rec public.recurring_transactions%ROWTYPE;
  v_tx_id uuid;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;
  IF p_amount_minor IS NOT NULL AND p_amount_minor <= 0 THEN
    RAISE EXCEPTION 'Amount must be greater than zero' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_rec FROM public.recurring_transactions
  WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Recurring transaction not found';
  END IF;
  IF NOT private.can_use_recurring(v_rec) THEN
    RAISE EXCEPTION 'You do not have permission to post this recurring transaction'
      USING ERRCODE = '42501';
  END IF;
  IF NOT v_rec.is_active THEN
    RAISE EXCEPTION 'This recurring transaction is stopped';
  END IF;

  v_tx_id := private.post_recurring_occurrence(v_rec, p_amount_minor);
  PERFORM private.advance_recurring(v_rec.id);
  RETURN v_tx_id;
END;
$$;

-- Skips the next occurrence without posting anything.
CREATE FUNCTION public.skip_recurring_occurrence(p_id uuid)
RETURNS date
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_rec public.recurring_transactions%ROWTYPE;
  v_next date;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_rec FROM public.recurring_transactions
  WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Recurring transaction not found';
  END IF;
  IF NOT private.can_use_recurring(v_rec) THEN
    RAISE EXCEPTION 'You do not have permission to change this recurring transaction'
      USING ERRCODE = '42501';
  END IF;
  IF NOT v_rec.is_active THEN
    RAISE EXCEPTION 'This recurring transaction is stopped';
  END IF;

  INSERT INTO public.recurring_transaction_runs (
    recurring_id, household_id, occurrence_date, status, created_by
  ) VALUES (v_rec.id, v_rec.household_id, v_rec.next_due_date, 'skipped', auth.uid());

  PERFORM private.advance_recurring(v_rec.id);
  SELECT next_due_date INTO v_next FROM public.recurring_transactions WHERE id = p_id;
  RETURN v_next;
END;
$$;

REVOKE ALL ON FUNCTION public.post_due_recurring_transactions(uuid)
  FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.confirm_recurring_occurrence(uuid, bigint)
  FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.skip_recurring_occurrence(uuid)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.post_due_recurring_transactions(uuid)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.confirm_recurring_occurrence(uuid, bigint)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.skip_recurring_occurrence(uuid)
  TO authenticated;
