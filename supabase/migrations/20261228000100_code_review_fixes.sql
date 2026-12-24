-- Fixes from the December 2026 code review.
-- Review this migration before applying it to Supabase, and back up first.
-- Run it BEFORE installing the app version that goes with it. The older app
-- keeps working on the updated database.
--
-- No row is changed or deleted when it runs. It:
--   1. grants the columns that scanned bills and SIP step-ups need;
--   2. repairs remove_household_member, and cancels that person's unused invites;
--   3. makes two expenses saved at the same moment respect the balance rule;
--   4. sets sensible limits on new amounts and dates;
--   5. stops one due item being confirmed twice from two devices;
--   6. adds split_transaction and record_goal_contribution, which save
--      everything or nothing;
--   7. adds household_member_names, so a family sees names and not ids;
--   8. checks that a bill, its lines and its entries belong together, and
--      removes privileges nothing uses;
--   9. reads only an account's own entries when working out its balance.

BEGIN;

-- 1. Missing column permissions ---------------------------------------------------
GRANT INSERT (bill_id) ON public.transactions TO authenticated;
GRANT INSERT (step_up_bps, step_up_minor, step_up_from)
  ON public.recurring_transactions TO authenticated;

-- 2. Removing a member ------------------------------------------------------------
-- Same body as 20261124000200, with the constraint names qualified (the
-- function has an empty search_path, so they were never found) and the
-- person's unused invites cancelled.
CREATE OR REPLACE FUNCTION public.remove_household_member(
  p_household_id uuid,
  p_user_id uuid
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor_id uuid := auth.uid();
  v_actor_role text;
  v_target_role text;
  v_personal_workspace_id uuid;
  v_workspace_type text;
BEGIN
  IF v_actor_id IS NULL THEN
    RAISE EXCEPTION 'Authentication required'
      USING errcode = '42501';
  END IF;

  IF p_user_id IS NULL OR p_user_id = v_actor_id THEN
    RAISE EXCEPTION 'You cannot remove yourself using this operation.'
      USING errcode = '22023';
  END IF;

  -- Serialize removals and protect the last-owner check.
  SELECT h.workspace_type
  INTO v_workspace_type
  FROM public.households h
  WHERE h.id = p_household_id
  FOR UPDATE;

  IF v_workspace_type IS DISTINCT FROM 'family' THEN
    RAISE EXCEPTION 'Members can only be removed from a Family Workspace.'
      USING errcode = '42501';
  END IF;

  SELECT hm.role
  INTO v_actor_role
  FROM public.household_members hm
  WHERE hm.household_id = p_household_id
    AND hm.user_id = v_actor_id;

  IF v_actor_role NOT IN ('owner', 'admin') OR v_actor_role IS NULL THEN
    RAISE EXCEPTION 'Only household owners and admins can remove members.'
      USING errcode = '42501';
  END IF;

  SELECT hm.role
  INTO v_target_role
  FROM public.household_members hm
  WHERE hm.household_id = p_household_id
    AND hm.user_id = p_user_id
  FOR UPDATE;

  IF v_target_role IS NULL THEN
    RAISE EXCEPTION 'The user is not a member of this household.';
  END IF;

  IF v_actor_role = 'admin'
     AND v_target_role NOT IN ('member', 'viewer') THEN
    RAISE EXCEPTION
      'Admins can remove members and viewers, but not owners or admins.'
      USING errcode = '42501';
  END IF;

  IF v_target_role = 'owner' THEN
    IF v_actor_role <> 'owner' THEN
      RAISE EXCEPTION 'Only an owner can remove another owner.'
        USING errcode = '42501';
    END IF;

    IF (
      SELECT count(*)
      FROM public.household_members hm
      WHERE hm.household_id = p_household_id
        AND hm.role = 'owner'
    ) <= 1 THEN
      RAISE EXCEPTION 'The last household owner cannot be removed.';
    END IF;
  END IF;

  SELECT h.id
  INTO v_personal_workspace_id
  FROM public.households h
  WHERE h.workspace_type = 'personal'
    AND h.personal_owner_user_id = p_user_id
  FOR UPDATE;

  IF v_personal_workspace_id IS NULL THEN
    RAISE EXCEPTION 'The member does not have a Personal Workspace.';
  END IF;

  -- Prevent transfers between personal and shared/other-user accounts.
  IF EXISTS (
    SELECT 1
    FROM public.transactions t
    JOIN public.accounts source_account
      ON source_account.id = t.account_id
    LEFT JOIN public.accounts target_account
      ON target_account.id = t.transfer_account_id
    WHERE t.household_id = p_household_id
      AND t.transaction_type = 'transfer'
      AND (
        (
          source_account.visibility = 'personal'
          AND source_account.owner_user_id = p_user_id
        )
        OR (
          target_account.visibility = 'personal'
          AND target_account.owner_user_id = p_user_id
        )
      )
      AND NOT (
        source_account.visibility = 'personal'
        AND source_account.owner_user_id = p_user_id
        AND target_account.visibility = 'personal'
        AND target_account.owner_user_id = p_user_id
      )
  ) THEN
    RAISE EXCEPTION
      'Member removal stopped: a transfer crosses personal/shared ownership.';
  END IF;

  -- Move personal accounts first.
  UPDATE public.accounts a
  SET household_id = v_personal_workspace_id
  WHERE a.household_id = p_household_id
    AND a.visibility = 'personal'
    AND a.owner_user_id = p_user_id;

  -- Move transactions belonging to the member's personal accounts.
  UPDATE public.transactions t
  SET household_id = v_personal_workspace_id
  WHERE t.household_id = p_household_id
    AND (
      EXISTS (
        SELECT 1
        FROM public.accounts a
        WHERE a.id = t.account_id
          AND a.household_id = v_personal_workspace_id
          AND a.visibility = 'personal'
          AND a.owner_user_id = p_user_id
      )
      OR EXISTS (
        SELECT 1
        FROM public.accounts a
        WHERE a.id = t.transfer_account_id
          AND a.household_id = v_personal_workspace_id
          AND a.visibility = 'personal'
          AND a.owner_user_id = p_user_id
      )
    );

  -- Defer child foreign keys while moving goals and their children.
  SET CONSTRAINTS
    public.goal_milestones_goal_household_fk,
    public.goal_contributions_goal_household_fk
  DEFERRED;

  UPDATE public.savings_goals g
  SET household_id = v_personal_workspace_id
  WHERE g.household_id = p_household_id
    AND g.plan_scope = 'personal'
    AND g.owner_user_id = p_user_id;

  UPDATE public.goal_milestones m
  SET household_id = v_personal_workspace_id
  WHERE m.household_id = p_household_id
    AND EXISTS (
      SELECT 1
      FROM public.savings_goals g
      WHERE g.id = m.goal_id
        AND g.household_id = v_personal_workspace_id
        AND g.plan_scope = 'personal'
        AND g.owner_user_id = p_user_id
    );

  UPDATE public.goal_contributions c
  SET household_id = v_personal_workspace_id
  WHERE c.household_id = p_household_id
    AND EXISTS (
      SELECT 1
      FROM public.savings_goals g
      WHERE g.id = c.goal_id
        AND g.household_id = v_personal_workspace_id
        AND g.plan_scope = 'personal'
        AND g.owner_user_id = p_user_id
    );

  UPDATE public.budgets b
  SET household_id = v_personal_workspace_id
  WHERE b.household_id = p_household_id
    AND b.plan_scope = 'personal'
    AND b.owner_user_id = p_user_id;

  UPDATE public.fire_plans f
  SET household_id = v_personal_workspace_id
  WHERE f.household_id = p_household_id
    AND f.plan_scope = 'personal'
    AND f.owner_user_id = p_user_id;

  -- Move ALL classified Personal audit history for this member.
  -- This includes events for entities that have since been deleted.
  UPDATE public.audit_events ae
  SET household_id = v_personal_workspace_id
  WHERE ae.household_id = p_household_id
    AND ae.entity_scope = 'personal'
    AND ae.entity_owner_user_id = p_user_id;

  -- Record the removal as a Family-scoped event.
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
    p_household_id,
    v_actor_id,
    'household_members',
    p_user_id,
    'DELETE',
    'family',
    NULL
  );

  -- Unused invites would let the person straight back in: those sent to their
  -- address, and those they made for others while they were an admin.
  DELETE FROM public.household_invitations i
  USING auth.users u
  WHERE u.id = p_user_id
    AND i.household_id = p_household_id
    AND i.accepted_at IS NULL
    AND (i.invited_by = p_user_id
         OR lower(i.invite_email) = lower(u.email));

  DELETE FROM public.household_members
  WHERE household_id = p_household_id
    AND user_id = p_user_id;

END;
$function$;

-- 3. Two expenses at the same moment ------------------------------------------------
-- Without this each one checks the balance before it can see the other.
CREATE OR REPLACE FUNCTION private.lock_spending_account()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF NEW.reversal_of_id IS NULL AND NEW.transaction_type <> 'income' THEN
    PERFORM pg_advisory_xact_lock(
      hashtextextended('spend:' || NEW.account_id::text, 0));
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION private.lock_spending_account()
  FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS aaa_lock_spending_account ON public.transactions;
CREATE TRIGGER aaa_lock_spending_account
BEFORE INSERT ON public.transactions
FOR EACH ROW EXECUTE FUNCTION private.lock_spending_account();

-- 4. Limits ---------------------------------------------------------------------------
-- NOT VALID: rows already saved are not checked, only new and changed ones.
ALTER TABLE public.transactions
  DROP CONSTRAINT IF EXISTS transactions_sane_amount,
  DROP CONSTRAINT IF EXISTS transactions_sane_date;
ALTER TABLE public.transactions
  ADD CONSTRAINT transactions_sane_amount
    CHECK (amount_minor <= 1000000000000000) NOT VALID,
  ADD CONSTRAINT transactions_sane_date
    CHECK (transaction_date BETWEEN DATE '1950-01-01' AND DATE '2100-12-31') NOT VALID;

-- 5. Confirming a due item once ----------------------------------------------------------
-- The app now says which date it is confirming. The old two-argument version
-- goes, so that a call is never ambiguous; older apps match the new one.
DROP FUNCTION IF EXISTS public.confirm_recurring_occurrence(uuid, bigint);
DROP FUNCTION IF EXISTS public.confirm_recurring_occurrence(uuid, bigint, date);
CREATE FUNCTION public.confirm_recurring_occurrence(
  p_id uuid,
  p_amount_minor bigint DEFAULT NULL,
  p_expected_date date DEFAULT NULL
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
  -- The row is locked here, so a second confirm of the same date waits, then
  -- sees that the schedule has already moved on.
  IF p_expected_date IS NOT NULL
     AND v_rec.next_due_date IS DISTINCT FROM p_expected_date THEN
    RAISE EXCEPTION 'This one was already posted or skipped. Refresh to see the next one.';
  END IF;

  v_tx_id := private.post_recurring_occurrence(v_rec, p_amount_minor);
  PERFORM private.advance_recurring(v_rec.id);
  RETURN v_tx_id;
END;
$$;
REVOKE ALL ON FUNCTION public.confirm_recurring_occurrence(uuid, bigint, date)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.confirm_recurring_occurrence(uuid, bigint, date)
  TO authenticated;

-- 6. All or nothing -------------------------------------------------------------------------
-- Both run with the caller's own rights, so every existing rule still applies.

-- Reverses an entry and writes it again as several, one per category.
-- p_entries: [{"category": "Groceries", "amount_minor": 12300}, ...]
CREATE OR REPLACE FUNCTION public.split_transaction(
  p_transaction_id uuid,
  p_entries jsonb
)
RETURNS integer
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_row public.transactions%ROWTYPE;
  v_count integer;
  v_sum numeric;
  v_bad integer;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;
  IF p_entries IS NULL OR jsonb_typeof(p_entries) <> 'array' THEN
    RAISE EXCEPTION 'Nothing to split' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_row FROM public.transactions WHERE id = p_transaction_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Transaction not found' USING ERRCODE = 'P0002';
  END IF;
  IF v_row.transaction_type NOT IN ('expense', 'income') THEN
    RAISE EXCEPTION 'Only expenses and income can be split' USING ERRCODE = '22023';
  END IF;

  SELECT count(*), sum(e.amount_minor),
         count(*) FILTER (WHERE e.amount_minor IS NULL OR e.amount_minor <= 0
           OR length(btrim(coalesce(e.category, ''))) NOT BETWEEN 1 AND 80)
  INTO v_count, v_sum, v_bad
  FROM jsonb_to_recordset(p_entries) AS e(category text, amount_minor bigint);

  IF v_count < 2 OR v_bad > 0 THEN
    RAISE EXCEPTION 'A split needs at least two entries, each with a category and an amount above zero'
      USING ERRCODE = '22023';
  END IF;
  IF v_sum <> v_row.amount_minor THEN
    RAISE EXCEPTION 'The split entries do not add up to the original amount'
      USING ERRCODE = '22023';
  END IF;

  PERFORM public.reverse_transaction(
    v_row.id, 'Split into categories from the bill');

  INSERT INTO public.transactions (
    household_id, transaction_type, account_id, amount_minor, currency_code,
    category_name, description, transaction_date, created_by
  )
  SELECT v_row.household_id, v_row.transaction_type, v_row.account_id,
         e.amount_minor, v_row.currency_code, btrim(e.category),
         left(CASE WHEN btrim(coalesce(v_row.description, '')) = ''
                   THEN btrim(e.category)
                   ELSE btrim(v_row.description) || ' · ' || btrim(e.category)
              END, 500),
         v_row.transaction_date, auth.uid()
  FROM jsonb_to_recordset(p_entries) AS e(category text, amount_minor bigint);

  RETURN v_count;
END;
$$;
REVOKE ALL ON FUNCTION public.split_transaction(uuid, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.split_transaction(uuid, jsonb) TO authenticated;

-- Adds to a goal and, when the money moves, makes the transfer with it.
CREATE OR REPLACE FUNCTION public.record_goal_contribution(
  p_goal_id uuid,
  p_amount_minor bigint,
  p_contribution_date date,
  p_note text DEFAULT NULL,
  p_method text DEFAULT NULL,
  p_from_account_id uuid DEFAULT NULL,
  p_to_account_id uuid DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_goal public.savings_goals%ROWTYPE;
  v_transfer_id uuid;
  v_id uuid;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO v_goal FROM public.savings_goals WHERE id = p_goal_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Savings goal not found' USING ERRCODE = 'P0002';
  END IF;

  v_id := public.add_goal_contribution(
    p_goal_id, p_amount_minor, p_contribution_date, p_note);

  IF p_method IN ('moved', 'invested') THEN
    INSERT INTO public.transactions (
      household_id, transaction_type, account_id, transfer_account_id,
      amount_minor, currency_code, category_name, description,
      transaction_date, created_by
    ) VALUES (
      v_goal.household_id, 'transfer', p_from_account_id, p_to_account_id,
      p_amount_minor, v_goal.currency_code, 'Transfer',
      left('Goal: ' || v_goal.name, 500),
      coalesce(p_contribution_date, current_date), auth.uid()
    ) RETURNING id INTO v_transfer_id;
  END IF;

  IF p_method IS NOT NULL THEN
    PERFORM public.link_goal_contribution(
      v_id,
      CASE WHEN p_method = 'set_aside' THEN p_from_account_id
           ELSE p_to_account_id END,
      p_method,
      v_transfer_id);
  END IF;
  RETURN v_id;
END;
$$;
REVOKE ALL ON FUNCTION public.record_goal_contribution(
  uuid, bigint, date, text, text, uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_goal_contribution(
  uuid, bigint, date, text, text, uuid, uuid) TO authenticated;

-- 7. Names of the people in a workspace -----------------------------------------------------
-- Profiles stay readable only by their owner. This gives members of the same
-- workspace each other's display name and nothing else.
CREATE OR REPLACE FUNCTION public.household_member_names(p_household_id uuid)
RETURNS TABLE (user_id uuid, display_name text)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT hm.user_id, p.display_name
  FROM public.household_members hm
  JOIN public.profiles p ON p.id = hm.user_id
  WHERE hm.household_id = p_household_id
    AND private.is_household_member(p_household_id);
$$;
REVOKE ALL ON FUNCTION public.household_member_names(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.household_member_names(uuid) TO authenticated;

-- 8. Bills ------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.validate_bill_links()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF TG_TABLE_NAME = 'transactions' THEN
    IF NEW.bill_id IS NOT NULL AND NOT EXISTS (
      SELECT 1 FROM public.transaction_bills b
      WHERE b.id = NEW.bill_id AND b.household_id = NEW.household_id
        AND b.account_id = NEW.account_id
    ) THEN
      RAISE EXCEPTION 'Bill not found' USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
  END IF;

  IF NEW.transaction_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.transactions t
    WHERE t.id = NEW.transaction_id AND t.household_id = NEW.household_id
      AND t.account_id = NEW.account_id
  ) THEN
    RAISE EXCEPTION 'Entry not found' USING ERRCODE = '23514';
  END IF;

  IF TG_TABLE_NAME = 'transaction_bill_items' THEN
    IF NOT EXISTS (
      SELECT 1 FROM public.transaction_bills b
      WHERE b.id = NEW.bill_id AND b.household_id = NEW.household_id
        AND b.account_id = NEW.account_id
    ) THEN
      RAISE EXCEPTION 'Bill not found' USING ERRCODE = '23514';
    END IF;
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION private.validate_bill_links()
  FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS transactions_validate_bill ON public.transactions;
CREATE TRIGGER transactions_validate_bill
BEFORE INSERT ON public.transactions
FOR EACH ROW WHEN (NEW.bill_id IS NOT NULL)
EXECUTE FUNCTION private.validate_bill_links();

DROP TRIGGER IF EXISTS transaction_bills_validate ON public.transaction_bills;
CREATE TRIGGER transaction_bills_validate
BEFORE INSERT ON public.transaction_bills
FOR EACH ROW EXECUTE FUNCTION private.validate_bill_links();

DROP TRIGGER IF EXISTS transaction_bill_items_validate ON public.transaction_bill_items;
CREATE TRIGGER transaction_bill_items_validate
BEFORE INSERT ON public.transaction_bill_items
FOR EACH ROW EXECUTE FUNCTION private.validate_bill_links();

-- Amounts on a saved bill stay as printed: only wording and category change.
REVOKE UPDATE ON public.transaction_bill_items FROM authenticated;
GRANT UPDATE (description, category_name)
  ON public.transaction_bill_items TO authenticated;

-- Never used, and stopped only by row level security until now.
REVOKE ALL ON public.transaction_bills, public.transaction_bill_items,
  public.transaction_category_changes FROM anon;
REVOKE UPDATE ON public.transaction_bills FROM authenticated;
REVOKE INSERT, UPDATE, DELETE ON public.transaction_category_changes
  FROM authenticated;

-- 9. Balances ------------------------------------------------------------------------------------
-- Same columns and figures as before. It looks up each account's entries by
-- index, where the old one read the whole transactions table three times.
CREATE OR REPLACE VIEW public.account_balances
WITH (security_invoker = true)
AS
SELECT
  a.id,
  a.household_id,
  a.name,
  a.account_type,
  a.visibility,
  a.owner_user_id,
  a.currency_code,
  a.opening_balance_minor,
  a.created_at,
  a.updated_at,
  (a.opening_balance_minor
    + coalesce((
        SELECT sum(CASE WHEN t.transaction_type = 'income'
                        THEN t.amount_minor ELSE -t.amount_minor END)
        FROM public.transactions t
        WHERE t.account_id = a.id), 0)
    + coalesce((
        SELECT sum(t.amount_minor)
        FROM public.transactions t
        WHERE t.transfer_account_id = a.id
          AND t.transaction_type = 'transfer'), 0)
  )::bigint AS current_balance_minor,
  a.institution_name,
  a.last_four
FROM public.accounts a;

COMMIT;
