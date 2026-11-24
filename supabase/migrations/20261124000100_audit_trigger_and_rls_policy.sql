
BEGIN;

-- 1. Replace the audit trigger function.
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
      FROM public.savings_goals g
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

      SELECT a.visibility, a.owner_user_id,
             d.visibility, d.owner_user_id
      INTO v_source_visibility, v_source_owner,
           v_destination_visibility, v_destination_owner
      FROM public.accounts a
      LEFT JOIN public.accounts d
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

-- 2. Replace the audit event read policy.
DROP POLICY IF EXISTS audit_events_select_admin_or_actor
  ON public.audit_events;

DROP POLICY IF EXISTS audit_events_select_workspace_access
  ON public.audit_events;

CREATE POLICY audit_events_select_workspace_access
ON public.audit_events
FOR SELECT
TO authenticated
USING (
  EXISTS (
    SELECT 1
    FROM public.households h
    WHERE h.id = audit_events.household_id
      AND (
        -- Personal workspace: only its owner.
        (
          h.workspace_type = 'personal'
          AND h.personal_owner_user_id = auth.uid()
        )

        OR

        -- Family workspace: authorized members.
        (
          h.workspace_type = 'family'
          AND private.is_household_member(h.id)
          AND (
            -- Family/shared records are visible to all members.
            audit_events.entity_scope = 'family'

            OR

            -- Personal records are visible only to their owner.
            (
              audit_events.entity_scope = 'personal'
              AND audit_events.entity_owner_user_id = auth.uid()
            )

            OR

            -- Unclassified historical events are actor-only.
            (
              audit_events.entity_scope = 'legacy_unknown'
              AND audit_events.actor_user_id = auth.uid()
            )
          )
        )
      )
  )
);

COMMIT;
