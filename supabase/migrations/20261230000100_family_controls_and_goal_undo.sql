-- Undo a goal contribution, family controls, no duplicate budgets, faster Home.
-- Review this migration before applying it to Supabase, and back up first.
-- Run it BEFORE installing the app version that goes with it. The older app
-- keeps working on the updated database. No row is changed or deleted when it
-- runs.

BEGIN;

-- 1. Undo a goal contribution ---------------------------------------------------------
-- Takes it off the goal and, when it moved money, reverses that transfer, so
-- the ledger keeps both entries. All of it happens or none of it does.
CREATE OR REPLACE FUNCTION public.remove_goal_contribution(p_contribution_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_row public.goal_contributions%ROWTYPE;
  v_goal public.savings_goals%ROWTYPE;
  v_left bigint;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;

  SELECT g.* INTO v_goal
  FROM public.savings_goals g
  WHERE g.id = (SELECT c.goal_id FROM public.goal_contributions c
                WHERE c.id = p_contribution_id)
  FOR UPDATE;
  -- Read again under the lock: another phone may have just undone it.
  SELECT * INTO v_row FROM public.goal_contributions
  WHERE id = p_contribution_id FOR UPDATE;
  IF v_row.id IS NULL OR v_goal.id IS NULL
     OR NOT private.can_access_plan(
       v_goal.household_id, v_goal.plan_scope, v_goal.owner_user_id) THEN
    RAISE EXCEPTION 'Contribution not found' USING ERRCODE = 'P0002';
  END IF;
  IF NOT private.can_write_plan(
       v_goal.household_id, v_goal.plan_scope, v_goal.owner_user_id)
     OR (v_row.created_by <> auth.uid()
         AND NOT private.has_household_role(
           v_goal.household_id, ARRAY['owner', 'admin']::text[])) THEN
    RAISE EXCEPTION 'Only the person who added this, or an owner or admin, can undo it'
      USING ERRCODE = '42501';
  END IF;

  IF v_row.transaction_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.transactions r
    WHERE r.reversal_of_id = v_row.transaction_id
  ) THEN
    PERFORM public.reverse_transaction(
      v_row.transaction_id, 'Goal contribution undone');
  END IF;

  DELETE FROM public.goal_contributions WHERE id = v_row.id;

  v_left := greatest(v_goal.current_amount_minor - v_row.amount_minor, 0);
  UPDATE public.savings_goals
  SET current_amount_minor = v_left,
      status = CASE
        WHEN status = 'paused' THEN 'paused'
        WHEN v_left >= target_amount_minor THEN 'completed'
        ELSE 'active' END,
      updated_at = now()
  WHERE id = v_goal.id;
END;
$$;
REVOKE ALL ON FUNCTION public.remove_goal_contribution(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.remove_goal_contribution(uuid) TO authenticated;

-- Undoing one is part of the record too.
DROP TRIGGER IF EXISTS goal_contributions_audit_delete ON public.goal_contributions;
CREATE TRIGGER goal_contributions_audit_delete
AFTER DELETE ON public.goal_contributions
FOR EACH ROW EXECUTE FUNCTION public.write_financial_audit_event();

-- 2. Family controls ------------------------------------------------------------------------
-- The part of remove_household_member that moves a person's own records out
-- and ends the membership, so that leaving does exactly the same. The caller
-- has already locked the workspace and checked who may do this.
CREATE OR REPLACE FUNCTION private.detach_household_member(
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
  v_personal_workspace_id uuid;
BEGIN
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
REVOKE ALL ON FUNCTION private.detach_household_member(uuid, uuid)
  FROM PUBLIC, anon, authenticated;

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

  PERFORM private.detach_household_member(p_household_id, p_user_id);
END;
$function$;

CREATE OR REPLACE FUNCTION public.leave_household(p_household_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_type text;
  v_role text;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;
  SELECT h.workspace_type INTO v_type
  FROM public.households h WHERE h.id = p_household_id FOR UPDATE;
  SELECT hm.role INTO v_role FROM public.household_members hm
  WHERE hm.household_id = p_household_id AND hm.user_id = auth.uid();
  IF v_role IS NULL THEN
    RAISE EXCEPTION 'You are not in this workspace' USING ERRCODE = '42501';
  END IF;
  IF v_type IS DISTINCT FROM 'family' THEN
    RAISE EXCEPTION 'You can only leave a Family Workspace.' USING ERRCODE = '42501';
  END IF;
  IF v_role = 'owner' AND NOT EXISTS (
    SELECT 1 FROM public.household_members hm
    WHERE hm.household_id = p_household_id AND hm.role = 'owner'
      AND hm.user_id <> auth.uid()
  ) THEN
    RAISE EXCEPTION 'You are the only owner. Make someone else an owner first.';
  END IF;
  PERFORM private.detach_household_member(p_household_id, auth.uid());
END;
$$;
REVOKE ALL ON FUNCTION public.leave_household(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.leave_household(uuid) TO authenticated;

-- Owners can give any role. Admins can only switch people between member and
-- viewer. There is always at least one owner.
CREATE OR REPLACE FUNCTION public.set_household_member_role(
  p_household_id uuid,
  p_user_id uuid,
  p_role text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_type text;
  v_actor text;
  v_target text;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;
  IF p_role IS NULL OR p_role NOT IN ('owner', 'admin', 'member', 'viewer') THEN
    RAISE EXCEPTION 'Unknown role' USING ERRCODE = '22023';
  END IF;
  SELECT h.workspace_type INTO v_type
  FROM public.households h WHERE h.id = p_household_id FOR UPDATE;
  SELECT hm.role INTO v_actor FROM public.household_members hm
  WHERE hm.household_id = p_household_id AND hm.user_id = auth.uid();
  IF v_actor IS NULL OR v_actor NOT IN ('owner', 'admin')
     OR v_type IS DISTINCT FROM 'family' THEN
    RAISE EXCEPTION 'Only Family Workspace owners and admins can change roles.'
      USING ERRCODE = '42501';
  END IF;
  SELECT hm.role INTO v_target FROM public.household_members hm
  WHERE hm.household_id = p_household_id AND hm.user_id = p_user_id
  FOR UPDATE;
  IF v_target IS NULL THEN
    RAISE EXCEPTION 'The user is not a member of this household.';
  END IF;
  IF v_actor = 'admin' AND (v_target NOT IN ('member', 'viewer')
                            OR p_role NOT IN ('member', 'viewer')) THEN
    RAISE EXCEPTION 'Admins can only switch people between member and viewer.'
      USING ERRCODE = '42501';
  END IF;
  IF v_target = p_role THEN
    RETURN;
  END IF;
  IF v_target = 'owner' AND (
    SELECT count(*) FROM public.household_members hm
    WHERE hm.household_id = p_household_id AND hm.role = 'owner'
  ) <= 1 THEN
    RAISE EXCEPTION 'A workspace needs an owner. Make someone else an owner first.';
  END IF;

  UPDATE public.household_members SET role = p_role
  WHERE household_id = p_household_id AND user_id = p_user_id;

  -- Someone who may no longer invite people has no invites waiting either.
  IF p_role NOT IN ('owner', 'admin') THEN
    DELETE FROM public.household_invitations i
    WHERE i.household_id = p_household_id
      AND i.invited_by = p_user_id AND i.accepted_at IS NULL;
  END IF;

  INSERT INTO public.audit_events (
    household_id, actor_user_id, entity_table, entity_id, action, entity_scope
  ) VALUES (
    p_household_id, auth.uid(), 'household_members', p_user_id, 'UPDATE', 'family'
  );
END;
$$;
REVOKE ALL ON FUNCTION public.set_household_member_role(uuid, uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_household_member_role(uuid, uuid, text) TO authenticated;

-- Invites still waiting. The code itself is never stored, so never shown.
CREATE OR REPLACE FUNCTION public.household_pending_invites(p_household_id uuid)
RETURNS TABLE (id uuid, invite_email text, invited_role text, expires_at timestamptz)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT i.id, i.invite_email, i.invited_role, i.expires_at
  FROM public.household_invitations i
  WHERE i.household_id = p_household_id
    AND i.accepted_at IS NULL
    AND i.expires_at > now()
    AND private.has_household_role(p_household_id, ARRAY['owner', 'admin']::text[])
  ORDER BY i.expires_at DESC;
$$;
REVOKE ALL ON FUNCTION public.household_pending_invites(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.household_pending_invites(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.cancel_household_invite(p_invite_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;
  DELETE FROM public.household_invitations i
  WHERE i.id = p_invite_id
    AND i.accepted_at IS NULL
    AND private.has_household_role(i.household_id, ARRAY['owner', 'admin']::text[]);
  IF NOT FOUND THEN
    RAISE EXCEPTION 'This invite was already used or cancelled';
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.cancel_household_invite(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.cancel_household_invite(uuid) TO authenticated;

-- Same body as 0008 except for someone who is already in.
create or replace function public.accept_household_invite(p_token text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_invite public.household_invitations%rowtype;
  v_email text;
  v_workspace_type text;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;
  if length(coalesce(p_token, '')) < 32 then
    raise exception 'Invalid invitation code';
  end if;
  select lower(u.email) into v_email from auth.users u where u.id = auth.uid();

  select * into v_invite
  from public.household_invitations i
  where i.token_hash = encode(extensions.digest(convert_to(p_token, 'UTF8'), 'sha256'), 'hex')
  for update;

  if not found or v_invite.accepted_at is not null or v_invite.expires_at <= now() then
    raise exception 'Invitation is invalid, expired or already used';
  end if;
  if v_email is null or v_email <> lower(v_invite.invite_email) then
    raise exception 'Sign in with the email address this invitation was sent to';
  end if;

  select h.workspace_type into v_workspace_type
  from public.households h
  where h.id = v_invite.household_id;
  if v_workspace_type is distinct from 'family' then
    raise exception 'This invitation is not for a Family Workspace.' using errcode = '42501';
  end if;

  -- Refused rather than used up: accepting never changes a role.
  if exists (
    select 1 from public.household_members hm
    where hm.household_id = v_invite.household_id and hm.user_id = auth.uid()
  ) then
    raise exception 'You are already in this workspace. An owner can change your role under Members.';
  end if;

  insert into public.household_members(household_id, user_id, role)
  values (v_invite.household_id, auth.uid(), v_invite.invited_role)
  on conflict (household_id, user_id) do nothing;

  update public.household_invitations set accepted_at = now() where id = v_invite.id;
  return v_invite.household_id;
end;
$$;

-- 3. One family budget for a category and month, however it is typed -----------------------------
-- A trigger rather than a unique index, so this also installs where "Food"
-- and "food" both exist already. Those stay until one is deleted in the app.
CREATE OR REPLACE FUNCTION private.refuse_duplicate_budget()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  PERFORM pg_advisory_xact_lock(hashtextextended(
    'budget:' || NEW.household_id::text || NEW.month_start::text
      || NEW.currency_code || lower(btrim(NEW.category_name)), 0));
  IF EXISTS (
    SELECT 1 FROM public.budgets b
    WHERE b.household_id = NEW.household_id
      AND b.plan_scope = 'family'
      AND b.month_start = NEW.month_start
      AND b.currency_code = NEW.currency_code
      AND lower(btrim(b.category_name)) = lower(btrim(NEW.category_name))
      AND b.id <> NEW.id
  ) THEN
    RAISE EXCEPTION 'There is already a budget for % this month',
      btrim(NEW.category_name) USING ERRCODE = '23505';
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION private.refuse_duplicate_budget()
  FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS budgets_refuse_duplicate_insert ON public.budgets;
CREATE TRIGGER budgets_refuse_duplicate_insert
BEFORE INSERT ON public.budgets
FOR EACH ROW WHEN (NEW.plan_scope = 'family')
EXECUTE FUNCTION private.refuse_duplicate_budget();

-- Only when it is renamed or moved: the amount of an old duplicate can still
-- be changed.
DROP TRIGGER IF EXISTS budgets_refuse_duplicate_update ON public.budgets;
CREATE TRIGGER budgets_refuse_duplicate_update
BEFORE UPDATE ON public.budgets
FOR EACH ROW WHEN (
  NEW.plan_scope = 'family' AND (
    lower(btrim(NEW.category_name)) <> lower(btrim(OLD.category_name))
    OR NEW.month_start <> OLD.month_start
    OR NEW.currency_code <> OLD.currency_code))
EXECUTE FUNCTION private.refuse_duplicate_budget();

-- 4. Net worth without downloading every entry ----------------------------------------------------
-- How much each account's balance moved in each month, as
-- [account id, date, change]. The date is the month's last day; for the month
-- of p_today, p_today itself. Balances at month ends and on p_today come out
-- the same as from the entries themselves. One JSON value, so the limit of
-- 1000 rows does not apply. Runs with the caller's own rights.
CREATE OR REPLACE FUNCTION public.monthly_balance_changes(
  p_household_id uuid,
  p_today date
)
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $$
  WITH moves AS (
    SELECT t.account_id AS account, t.transaction_date AS day,
           CASE WHEN t.transaction_type = 'income'
                THEN t.amount_minor ELSE -t.amount_minor END AS delta
    FROM public.transactions t
    WHERE t.household_id = p_household_id
    UNION ALL
    SELECT t.transfer_account_id, t.transaction_date, t.amount_minor
    FROM public.transactions t
    WHERE t.household_id = p_household_id
      AND t.transaction_type = 'transfer'
  ), dated AS (
    SELECT account, delta,
           CASE WHEN day <= p_today
                THEN least((date_trunc('month', day::timestamp)
                            + interval '1 month - 1 day')::date, p_today)
                ELSE day END AS day
    FROM moves
  ), summed AS (
    SELECT account, day, sum(delta) AS delta
    FROM dated GROUP BY account, day
  )
  SELECT coalesce(
    jsonb_agg(jsonb_build_array(account, day, delta) ORDER BY day, account),
    '[]'::jsonb)
  FROM summed;
$$;
REVOKE ALL ON FUNCTION public.monthly_balance_changes(uuid, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.monthly_balance_changes(uuid, date) TO authenticated;

COMMIT;
