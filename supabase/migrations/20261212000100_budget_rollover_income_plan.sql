-- Budget rollover and monthly income plan.
-- Review this migration before applying it to Supabase.
--
-- ADDITIVE ONLY. No existing data is changed or removed.
--   * budgets.rollover_enabled (boolean, default false): when true, what is left
--     of that month's budget (or the overspend) carries into next month. Every
--     existing budget stays off. The carried amount is calculated by the app
--     from budgets and spending, so nothing is stored or can drift.
--   * public.income_plans: the income a person expects in a month, so the
--     Budget page can show how much is still unplanned. Family plans live in the
--     Family Workspace. Personal plans live ONLY in the owner's Personal
--     Workspace, so they never need moving when someone leaves a family.
--   * public.write_financial_audit_event() is re-created with the SAME body as
--     the recurring-transactions migration plus 'income_plans' in the existing
--     budgets/fire_plans/savings_goals branch.

-- 1. Rollover flag --------------------------------------------------------------

ALTER TABLE public.budgets
  ADD COLUMN IF NOT EXISTS rollover_enabled boolean NOT NULL DEFAULT false;

-- 2. Income plans ----------------------------------------------------------------

CREATE TABLE public.income_plans (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  household_id uuid NOT NULL REFERENCES public.households(id) ON DELETE CASCADE,
  month_start date NOT NULL
    CHECK (extract(day FROM month_start) = 1),
  currency_code text NOT NULL CHECK (currency_code ~ '^[A-Z]{3}$'),
  planned_minor bigint NOT NULL CHECK (planned_minor >= 0),
  plan_scope text NOT NULL DEFAULT 'family'
    CHECK (plan_scope IN ('family', 'personal')),
  owner_user_id uuid REFERENCES auth.users(id) ON DELETE RESTRICT,
  created_by uuid NOT NULL REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT income_plans_scope_owner_check CHECK (
    (plan_scope = 'family' AND owner_user_id IS NULL)
    OR (plan_scope = 'personal' AND owner_user_id IS NOT NULL)
  )
);

CREATE UNIQUE INDEX income_plans_family_unique_idx
  ON public.income_plans (household_id, currency_code, month_start)
  WHERE plan_scope = 'family';
CREATE UNIQUE INDEX income_plans_personal_unique_idx
  ON public.income_plans (owner_user_id, currency_code, month_start)
  WHERE plan_scope = 'personal';

ALTER TABLE public.income_plans ENABLE ROW LEVEL SECURITY;

CREATE POLICY income_plans_select
ON public.income_plans FOR SELECT TO authenticated
USING (private.can_access_plan(household_id, plan_scope, owner_user_id));

-- A personal plan must sit in the owner's own Personal Workspace.
CREATE POLICY income_plans_insert
ON public.income_plans FOR INSERT TO authenticated
WITH CHECK (
  created_by = auth.uid()
  AND private.can_write_plan(household_id, plan_scope, owner_user_id)
  AND (
    plan_scope = 'family'
    OR EXISTS (
      SELECT 1 FROM public.households AS h
      WHERE h.id = household_id
        AND h.workspace_type = 'personal'
        AND h.personal_owner_user_id = auth.uid()
    )
  )
);

CREATE POLICY income_plans_update
ON public.income_plans FOR UPDATE TO authenticated
USING (private.can_write_plan(household_id, plan_scope, owner_user_id))
WITH CHECK (private.can_write_plan(household_id, plan_scope, owner_user_id));

-- Household, scope, owner and creator cannot be changed by clients.
CREATE TRIGGER income_plans_guard_plan_owner_fields
BEFORE UPDATE ON public.income_plans
FOR EACH ROW EXECUTE FUNCTION private.guard_plan_owner_fields();

REVOKE ALL ON public.income_plans FROM anon, authenticated;
GRANT SELECT ON public.income_plans TO authenticated;
GRANT INSERT (household_id, month_start, currency_code, planned_minor,
              plan_scope, owner_user_id, created_by)
  ON public.income_plans TO authenticated;
GRANT UPDATE (planned_minor) ON public.income_plans TO authenticated;
-- No delete: set the planned amount to 0 instead.

-- 3. Audit ------------------------------------------------------------------------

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

    WHEN 'budgets', 'fire_plans', 'savings_goals', 'income_plans' THEN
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

CREATE TRIGGER income_plans_audit_event
AFTER INSERT OR UPDATE OR DELETE ON public.income_plans
FOR EACH ROW EXECUTE FUNCTION public.write_financial_audit_event();
