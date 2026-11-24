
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
    goal_milestones_goal_household_fk,
    goal_contributions_goal_household_fk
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

  DELETE FROM public.household_members
  WHERE household_id = p_household_id
    AND user_id = p_user_id;

END;
$function$;
