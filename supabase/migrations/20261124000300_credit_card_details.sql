-- Credit card management foundation.
-- Review this migration before applying it to Supabase.
-- This migration does NOT modify accounts, transactions, or account_balances.

BEGIN;

-- 1. Credit-card configuration.
-- entity_scope/entity_owner_user_id are internal audit metadata. They are
-- populated by the validation trigger and are not writable by API clients.
CREATE TABLE public.credit_card_details (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  account_id uuid NOT NULL UNIQUE
    REFERENCES public.accounts(id) ON DELETE CASCADE,
  household_id uuid NOT NULL
    REFERENCES public.households(id) ON DELETE CASCADE,
  credit_limit_minor bigint NOT NULL
    CHECK (credit_limit_minor > 0),
  statement_closing_day smallint NOT NULL
    CHECK (statement_closing_day BETWEEN 1 AND 31),
  payment_due_day smallint NOT NULL
    CHECK (payment_due_day BETWEEN 1 AND 31),
  entity_scope text NOT NULL
    CHECK (entity_scope IN ('personal', 'family')),
  entity_owner_user_id uuid REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT credit_card_details_scope_owner_check CHECK (
    (entity_scope = 'personal' AND entity_owner_user_id IS NOT NULL)
    OR
    (entity_scope = 'family' AND entity_owner_user_id IS NULL)
  )
);

CREATE INDEX credit_card_details_household_idx
  ON public.credit_card_details(household_id);

-- 2. Validate the parent account and maintain protected audit metadata.
CREATE OR REPLACE FUNCTION private.validate_credit_card_details()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_account_type text;
  v_account_household_id uuid;
  v_visibility text;
  v_owner_user_id uuid;
  v_workspace_type text;
  v_personal_owner_user_id uuid;
BEGIN
  IF TG_OP = 'UPDATE' AND (
    OLD.account_id IS DISTINCT FROM NEW.account_id
    OR OLD.household_id IS DISTINCT FROM NEW.household_id
  ) THEN
    RAISE EXCEPTION 'Credit-card details cannot be moved to another account or workspace.'
      USING ERRCODE = '42501';
  END IF;

  SELECT
    a.account_type,
    a.household_id,
    a.visibility,
    a.owner_user_id,
    h.workspace_type,
    h.personal_owner_user_id
  INTO
    v_account_type,
    v_account_household_id,
    v_visibility,
    v_owner_user_id,
    v_workspace_type,
    v_personal_owner_user_id
  FROM public.accounts AS a
  JOIN public.households AS h ON h.id = a.household_id
  WHERE a.id = NEW.account_id;

  IF NOT FOUND
     OR v_account_household_id IS DISTINCT FROM NEW.household_id
     OR v_account_type IS DISTINCT FROM 'credit_card' THEN
    RAISE EXCEPTION 'The selected account is not a valid credit-card account.'
      USING ERRCODE = '23514';
  END IF;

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

  IF TG_OP = 'UPDATE' THEN
    NEW.created_at := OLD.created_at;
    NEW.updated_at := now();
  END IF;

  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION private.validate_credit_card_details()
  FROM PUBLIC, anon, authenticated;

CREATE TRIGGER credit_card_details_validate
BEFORE INSERT OR UPDATE ON public.credit_card_details
FOR EACH ROW
EXECUTE FUNCTION private.validate_credit_card_details();

-- 3. Authorization helper:
-- Personal owner can manage their own card settings.
-- In Family workspace, only owner/admin can manage shared-card settings.
CREATE OR REPLACE FUNCTION private.can_manage_credit_card_details(
  p_account_id uuid,
  p_household_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.accounts AS a
    JOIN public.households AS h ON h.id = a.household_id
    WHERE a.id = p_account_id
      AND a.household_id = p_household_id
      AND a.account_type = 'credit_card'
      AND private.can_access_account(a.id, a.household_id)
      AND (
        (
          h.workspace_type = 'personal'
          AND h.personal_owner_user_id = auth.uid()
          AND a.visibility = 'personal'
          AND a.owner_user_id = auth.uid()
        )
        OR
        (
          h.workspace_type = 'family'
          AND a.visibility = 'shared'
          AND a.owner_user_id IS NULL
          AND private.has_household_role(
            h.id,
            ARRAY['owner', 'admin']::text[]
          )
        )
      )
  );
$$;

REVOKE ALL ON FUNCTION private.can_manage_credit_card_details(uuid, uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION private.can_manage_credit_card_details(uuid, uuid)
  TO authenticated;

-- 4. RLS and narrowly scoped API permissions.
ALTER TABLE public.credit_card_details ENABLE ROW LEVEL SECURITY;

CREATE POLICY credit_card_details_select_authorized
ON public.credit_card_details
FOR SELECT
TO authenticated
USING (
  private.can_access_account(account_id, household_id)
);

CREATE POLICY credit_card_details_insert_authorized
ON public.credit_card_details
FOR INSERT
TO authenticated
WITH CHECK (
  private.can_manage_credit_card_details(account_id, household_id)
);

CREATE POLICY credit_card_details_update_authorized
ON public.credit_card_details
FOR UPDATE
TO authenticated
USING (
  private.can_manage_credit_card_details(account_id, household_id)
)
WITH CHECK (
  private.can_manage_credit_card_details(account_id, household_id)
);

CREATE POLICY credit_card_details_delete_authorized
ON public.credit_card_details
FOR DELETE
TO authenticated
USING (
  private.can_manage_credit_card_details(account_id, household_id)
);

REVOKE ALL ON public.credit_card_details FROM PUBLIC, anon, authenticated;

GRANT SELECT (
  id,
  account_id,
  household_id,
  credit_limit_minor,
  statement_closing_day,
  payment_due_day,
  created_at,
  updated_at
) ON public.credit_card_details TO authenticated;

GRANT INSERT (
  account_id,
  household_id,
  credit_limit_minor,
  statement_closing_day,
  payment_due_day
) ON public.credit_card_details TO authenticated;

GRANT UPDATE (
  credit_limit_minor,
  statement_closing_day,
  payment_due_day
) ON public.credit_card_details TO authenticated;

GRANT DELETE ON public.credit_card_details TO authenticated;

-- 5. Keep updated_at current for all updates.
CREATE OR REPLACE FUNCTION private.touch_credit_card_details_updated_at()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  NEW.updated_at := now();
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION private.touch_credit_card_details_updated_at()
  FROM PUBLIC, anon, authenticated;

CREATE TRIGGER credit_card_details_touch_updated_at
BEFORE UPDATE ON public.credit_card_details
FOR EACH ROW
EXECUTE FUNCTION private.touch_credit_card_details_updated_at();

-- 6. Extend the existing audit function so new card-setting events are
-- classified as Personal or Family using protected metadata on the row.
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

    WHEN 'credit_card_details' THEN
      IF v_row->>'entity_scope' IN ('personal', 'family') THEN
        v_scope := v_row->>'entity_scope';
        v_owner_user_id :=
          NULLIF(v_row->>'entity_owner_user_id', '')::uuid;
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

CREATE TRIGGER credit_card_details_audit_event
AFTER INSERT OR UPDATE OR DELETE ON public.credit_card_details
FOR EACH ROW
EXECUTE FUNCTION public.write_financial_audit_event();

COMMIT;
