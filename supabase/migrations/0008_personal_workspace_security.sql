-- Family Finance migration 0008
-- Personal and Family workspaces, plan ownership scopes, invitation restrictions,
-- and secure member removal.
--
-- IMPORTANT:
-- 1. Test this migration against a fresh local Supabase database first.
-- 2. Do not apply to hosted Supabase until the local migration and app tests pass
--    and a hosted database backup has been verified.
-- 3. Existing household data is preserved. Existing plans default to Family scope.

begin;

-- -----------------------------------------------------------------------------
-- 1. Workspace classification
-- Existing households are Family Workspaces. Every Auth user receives one
-- separate Personal Workspace; membership in a Family Workspace is independent.
-- -----------------------------------------------------------------------------
alter table public.households
  add column if not exists workspace_type text not null default 'family',
  add column if not exists personal_owner_user_id uuid
    references auth.users(id) on delete restrict;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'households_workspace_type_check'
      and conrelid = 'public.households'::regclass
  ) then
    alter table public.households
      add constraint households_workspace_type_check
      check (
        (workspace_type = 'family' and personal_owner_user_id is null)
        or
        (workspace_type = 'personal' and personal_owner_user_id is not null)
      );
  end if;
end;
$$;

create unique index if not exists households_one_personal_workspace_per_user_idx
  on public.households(personal_owner_user_id)
  where workspace_type = 'personal';
create index if not exists households_workspace_type_idx
  on public.households(workspace_type);

-- Prevent a client from converting a Personal Workspace into a Family Workspace
-- or changing which Auth user owns it. Only privileged server-side operations
-- may alter these classification fields.
create or replace function private.guard_household_workspace_fields()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if current_user not in ('postgres', 'service_role', 'supabase_admin')
     and (
       old.workspace_type is distinct from new.workspace_type
       or old.personal_owner_user_id is distinct from new.personal_owner_user_id
     ) then
    raise exception 'Workspace type and Personal Workspace owner cannot be changed directly.'
      using errcode = '42501';
  end if;
  return new;
end;
$$;

drop trigger if exists households_guard_workspace_fields on public.households;
create trigger households_guard_workspace_fields
before update on public.households
for each row execute function private.guard_household_workspace_fields();
revoke all on function private.guard_household_workspace_fields() from public, anon, authenticated;

-- Backfill one Personal Workspace for every existing Auth user.
insert into public.households (
  name, base_currency, created_by, workspace_type, personal_owner_user_id
)
select
  'Personal Workspace', 'INR', u.id, 'personal', u.id
from auth.users u
where not exists (
  select 1 from public.households h
  where h.workspace_type = 'personal'
    and h.personal_owner_user_id = u.id
);

insert into public.household_members (household_id, user_id, role)
select h.id, h.personal_owner_user_id, 'owner'
from public.households h
where h.workspace_type = 'personal'
  and h.personal_owner_user_id is not null
on conflict (household_id, user_id) do update set role = 'owner';

-- -----------------------------------------------------------------------------
-- 2. Validate existing personal transfers, then move financial data.
-- Accounts move first. Transaction household IDs are then updated to match.
-- The transaction validation trigger in migration 0001 is BEFORE INSERT, not
-- BEFORE UPDATE; this order also avoids an intermediate account/transaction
-- mismatch for any future UPDATE validation added to the schema.
-- -----------------------------------------------------------------------------
do $$
begin
  if exists (
    select 1
    from public.transactions t
    join public.accounts source_account on source_account.id = t.account_id
    left join public.accounts target_account on target_account.id = t.transfer_account_id
    where t.transaction_type = 'transfer'
      and (
        (source_account.visibility = 'personal')
        or (target_account.visibility = 'personal')
      )
      and not (
        source_account.visibility = 'personal'
        and target_account.visibility = 'personal'
        and source_account.owner_user_id = target_account.owner_user_id
        and source_account.household_id = t.household_id
        and target_account.household_id = t.household_id
      )
  ) then
    raise exception
      'Migration stopped: a transfer involving a personal account does not have two personal accounts owned by the same user.';
  end if;
end;
$$;

-- Stop before moving anything if an existing personal account has no valid
-- owner workspace. This is safer than leaving an inaccessible row in a Family
-- Workspace after the account-access policy is tightened.
do $$
begin
  if exists (
    select 1
    from public.accounts a
    where a.visibility = 'personal'
      and (a.owner_user_id is null or not exists (
        select 1 from public.households h
        where h.workspace_type = 'personal'
          and h.personal_owner_user_id = a.owner_user_id
      ))
  ) then
    raise exception 'Migration stopped: a personal account has no matching Personal Workspace owner.';
  end if;
end;
$$;

-- Move personal accounts to their owner's Personal Workspace.
update public.accounts a
set household_id = personal_workspace.id
from public.households personal_workspace
where a.visibility = 'personal'
  and personal_workspace.workspace_type = 'personal'
  and personal_workspace.personal_owner_user_id = a.owner_user_id
  and a.household_id <> personal_workspace.id;

-- Move every transaction attached to the moved personal account. Any transfer
-- involving a personal account was validated above to be personal-to-personal.
update public.transactions t
set household_id = personal_workspace.id
from public.accounts a
join public.households personal_workspace
  on personal_workspace.workspace_type = 'personal'
 and personal_workspace.personal_owner_user_id = a.owner_user_id
where t.account_id = a.id
  and a.visibility = 'personal'
  and t.household_id <> personal_workspace.id;

-- Keep historical audit events with the account/transaction they describe.
update public.audit_events ae
set household_id = a.household_id
from public.accounts a
where ae.entity_table = 'accounts'
  and ae.entity_id = a.id
  and a.visibility = 'personal'
  and ae.household_id <> a.household_id;

update public.audit_events ae
set household_id = t.household_id
from public.transactions t
join public.accounts a on a.id = t.account_id
where ae.entity_table = 'transactions'
  and ae.entity_id = t.id
  and a.visibility = 'personal'
  and ae.household_id <> t.household_id;

-- -----------------------------------------------------------------------------
-- 3. Give plans an explicit Personal/Family scope.
-- Existing rows remain Family. Personal plans inside a Family Workspace belong
-- to one user and move to that user's Personal Workspace when they leave.
-- Milestones and contributions inherit their scope from their parent goal.
-- -----------------------------------------------------------------------------
alter table public.budgets
  add column if not exists plan_scope text not null default 'family',
  add column if not exists owner_user_id uuid references auth.users(id) on delete restrict;

alter table public.savings_goals
  add column if not exists plan_scope text not null default 'family',
  add column if not exists owner_user_id uuid references auth.users(id) on delete restrict;

alter table public.fire_plans
  add column if not exists plan_scope text not null default 'family',
  add column if not exists owner_user_id uuid references auth.users(id) on delete restrict;

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'budgets_plan_scope_check' and conrelid = 'public.budgets'::regclass) then
    alter table public.budgets add constraint budgets_plan_scope_check
      check ((plan_scope = 'family' and owner_user_id is null) or (plan_scope = 'personal' and owner_user_id is not null));
  end if;
  if not exists (select 1 from pg_constraint where conname = 'savings_goals_plan_scope_check' and conrelid = 'public.savings_goals'::regclass) then
    alter table public.savings_goals add constraint savings_goals_plan_scope_check
      check ((plan_scope = 'family' and owner_user_id is null) or (plan_scope = 'personal' and owner_user_id is not null));
  end if;
  if not exists (select 1 from pg_constraint where conname = 'fire_plans_plan_scope_check' and conrelid = 'public.fire_plans'::regclass) then
    alter table public.fire_plans add constraint fire_plans_plan_scope_check
      check ((plan_scope = 'family' and owner_user_id is null) or (plan_scope = 'personal' and owner_user_id is not null));
  end if;
end;
$$;

-- Preserve the original uniqueness rules independently for Family and Personal
-- plans. A normal UNIQUE constraint with a nullable owner would allow duplicate
-- Family rows, so use partial unique indexes instead.
alter table public.budgets drop constraint if exists budgets_unique_month_category;
create unique index if not exists budgets_family_unique_month_category_idx
  on public.budgets(household_id, category_name, currency_code, month_start)
  where plan_scope = 'family';
-- A Personal budget belongs to the user, not to the Family Workspace where
-- it was first drafted. Enforce uniqueness across all workspaces so it can be
-- moved to the Personal Workspace without a duplicate-category collision.
create unique index if not exists budgets_personal_unique_month_category_idx
  on public.budgets(owner_user_id, lower(category_name), currency_code, month_start)
  where plan_scope = 'personal';

alter table public.fire_plans drop constraint if exists fire_plans_household_currency_unique;
create unique index if not exists fire_plans_family_household_currency_idx
  on public.fire_plans(household_id, currency_code)
  where plan_scope = 'family';
-- A Personal FIRE plan is unique per owner and currency across workspaces.
-- This avoids collisions when a Family Workspace member leaves.
create unique index if not exists fire_plans_personal_owner_currency_idx
  on public.fire_plans(owner_user_id, currency_code)
  where plan_scope = 'personal';

-- Goal children use (goal_id, household_id) foreign keys. Make them deferred so
-- the parent and its child rows can be moved together within one transaction.
alter table public.goal_milestones
  drop constraint if exists goal_milestones_goal_household_fk;
alter table public.goal_milestones
  add constraint goal_milestones_goal_household_fk
  foreign key (goal_id, household_id)
  references public.savings_goals(id, household_id)
  on delete cascade deferrable initially deferred;

alter table public.goal_contributions
  drop constraint if exists goal_contributions_goal_household_fk;
alter table public.goal_contributions
  add constraint goal_contributions_goal_household_fk
  foreign key (goal_id, household_id)
  references public.savings_goals(id, household_id)
  on delete cascade deferrable initially deferred;

-- Prevent authenticated clients from changing the plan's household, scope,
-- owner, or creator after insertion. The explicit removal RPC runs as its owner
-- and can re-home Personal plans safely.
create or replace function private.guard_plan_owner_fields()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if current_user not in ('postgres', 'service_role', 'supabase_admin')
     and (
       old.household_id is distinct from new.household_id
       or old.plan_scope is distinct from new.plan_scope
       or old.owner_user_id is distinct from new.owner_user_id
       or old.created_by is distinct from new.created_by
     ) then
    raise exception 'Plan workspace, scope, owner and creator cannot be changed directly.'
      using errcode = '42501';
  end if;
  return new;
end;
$$;

drop trigger if exists budgets_guard_plan_owner_fields on public.budgets;
create trigger budgets_guard_plan_owner_fields
before update on public.budgets
for each row execute function private.guard_plan_owner_fields();

drop trigger if exists savings_goals_guard_plan_owner_fields on public.savings_goals;
create trigger savings_goals_guard_plan_owner_fields
before update on public.savings_goals
for each row execute function private.guard_plan_owner_fields();

drop trigger if exists fire_plans_guard_plan_owner_fields on public.fire_plans;
create trigger fire_plans_guard_plan_owner_fields
before update on public.fire_plans
for each row execute function private.guard_plan_owner_fields();
revoke all on function private.guard_plan_owner_fields() from public, anon, authenticated;

-- -----------------------------------------------------------------------------
-- 4. Central plan-scope authorization helpers.
-- Personal Workspace plans must be personal and owned by its one user.
-- Family Workspace plans may be Family (visible to members) or Personal
-- (visible only to the named owner).
-- -----------------------------------------------------------------------------
create or replace function private.can_access_plan(
  p_household_id uuid,
  p_plan_scope text,
  p_owner_user_id uuid
)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.households h
    where h.id = p_household_id
      and private.is_household_member(h.id)
      and (
        (
          h.workspace_type = 'personal'
          and h.personal_owner_user_id = auth.uid()
          and p_plan_scope = 'personal'
          and p_owner_user_id = auth.uid()
        )
        or
        (
          h.workspace_type = 'family'
          and (
            (p_plan_scope = 'family' and p_owner_user_id is null)
            or (p_plan_scope = 'personal' and p_owner_user_id = auth.uid())
          )
        )
      )
  );
$$;

create or replace function private.can_write_plan(
  p_household_id uuid,
  p_plan_scope text,
  p_owner_user_id uuid
)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select private.can_access_plan(p_household_id, p_plan_scope, p_owner_user_id)
     and private.can_write_household(p_household_id);
$$;

revoke all on function private.can_access_plan(uuid, text, uuid) from public, anon;
revoke all on function private.can_write_plan(uuid, text, uuid) from public, anon;
grant execute on function private.can_access_plan(uuid, text, uuid) to authenticated;
grant execute on function private.can_write_plan(uuid, text, uuid) to authenticated;

-- -----------------------------------------------------------------------------
-- 5. Account access and account workspace protections.
-- Accounts in Family Workspaces are shared. Personal accounts live in the
-- owner's Personal Workspace. This keeps account and transaction visibility
-- consistent with the approved workspace model.
-- -----------------------------------------------------------------------------
create or replace function private.can_access_account(
  p_account_id uuid,
  p_household_id uuid
)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.accounts a
    join public.households h on h.id = a.household_id
    where a.id = p_account_id
      and a.household_id = p_household_id
      and private.is_household_member(a.household_id)
      and (
        (a.visibility = 'shared' and h.workspace_type = 'family')
        or
        (
          a.visibility = 'personal'
          and h.workspace_type = 'personal'
          and h.personal_owner_user_id = auth.uid()
          and a.owner_user_id = auth.uid()
        )
      )
  );
$$;

revoke all on function private.can_access_account(uuid, uuid) from public, anon;
grant execute on function private.can_access_account(uuid, uuid) to authenticated;

create or replace function private.guard_account_workspace_fields()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if current_user not in ('postgres', 'service_role', 'supabase_admin')
     and (
       old.household_id is distinct from new.household_id
       or old.visibility is distinct from new.visibility
       or old.owner_user_id is distinct from new.owner_user_id
     ) then
    raise exception 'Account workspace and ownership fields cannot be changed directly.'
      using errcode = '42501';
  end if;
  return new;
end;
$$;

drop trigger if exists accounts_guard_workspace_fields on public.accounts;
create trigger accounts_guard_workspace_fields
before update on public.accounts
for each row execute function private.guard_account_workspace_fields();
revoke all on function private.guard_account_workspace_fields() from public, anon, authenticated;

-- Remove any earlier account policies first. PostgreSQL combines permissive
-- policies with OR, so leaving an old policy in place could bypass this model.
do $$
declare
  v_policy record;
begin
  for v_policy in
    select policyname from pg_policies
    where schemaname = 'public' and tablename = 'accounts'
  loop
    execute format('drop policy if exists %I on public.accounts', v_policy.policyname);
  end loop;
end;
$$;

-- Use the workspace-aware account policy for reads and inserts.
create policy "accounts_select_authorized" on public.accounts
for select to authenticated
using (private.can_access_account(id, household_id));

drop policy if exists "accounts_insert_authorized" on public.accounts;
create policy "accounts_insert_authorized" on public.accounts
for insert to authenticated
with check (
  private.can_write_household(household_id)
  and exists (
    select 1 from public.households h
    where h.id = accounts.household_id
      and (
        (
          h.workspace_type = 'personal'
          and h.personal_owner_user_id = auth.uid()
          and visibility = 'personal'
          and owner_user_id = auth.uid()
        )
        or
        (
          h.workspace_type = 'family'
          and visibility = 'shared'
          and owner_user_id is null
          and private.has_household_role(household_id, array['owner', 'admin']::text[])
        )
      )
  )
);

-- The current Flutter app has no account-edit operation. Block direct UPDATE
-- until a narrowly scoped account-edit RPC/UI is deliberately implemented.
revoke update on public.accounts from authenticated;
drop policy if exists "accounts_update_personal_or_admin" on public.accounts;

drop policy if exists "accounts_delete_personal_or_admin" on public.accounts;
create policy "accounts_delete_personal_or_admin" on public.accounts
for delete to authenticated
using (
  private.can_access_account(id, household_id)
  and private.can_write_household(household_id)
  and (
    (visibility = 'personal' and owner_user_id = auth.uid())
    or
    (visibility = 'shared' and private.has_household_role(household_id, array['owner', 'admin']::text[]))
  )
);

-- -----------------------------------------------------------------------------
-- 6. Plan RLS: personal plans are private to their owner; Family plans are
-- available to workspace members. Child rows inherit the parent goal's scope.
-- -----------------------------------------------------------------------------
do $$
declare
  v_policy record;
begin
  for v_policy in
    select schemaname, tablename, policyname
    from pg_policies
    where schemaname = 'public'
      and tablename in ('budgets', 'savings_goals', 'goal_milestones', 'goal_contributions', 'fire_plans')
  loop
    execute format('drop policy if exists %I on public.%I', v_policy.policyname, v_policy.tablename);
  end loop;
end;
$$;

drop policy if exists "budgets_select_member" on public.budgets;
create policy "budgets_select_member" on public.budgets
for select to authenticated
using (private.can_access_plan(household_id, plan_scope, owner_user_id));

drop policy if exists "budgets_insert_writer" on public.budgets;
create policy "budgets_insert_writer" on public.budgets
for insert to authenticated
with check (
  created_by = auth.uid()
  and private.can_write_plan(household_id, plan_scope, owner_user_id)
);

drop policy if exists "budgets_update_writer" on public.budgets;
create policy "budgets_update_writer" on public.budgets
for update to authenticated
using (private.can_write_plan(household_id, plan_scope, owner_user_id))
with check (private.can_write_plan(household_id, plan_scope, owner_user_id));

-- A Personal plan owner can delete their own plan. Family-plan deletion remains
-- limited to workspace owners/admins, preserving the existing family permission.
drop policy if exists "budgets_delete_admin" on public.budgets;
create policy "budgets_delete_admin" on public.budgets
for delete to authenticated
using (
  private.can_access_plan(household_id, plan_scope, owner_user_id)
  and (
    (plan_scope = 'personal' and owner_user_id = auth.uid())
    or private.has_household_role(household_id, array['owner', 'admin']::text[])
  )
);

drop policy if exists "savings_goals_select_member" on public.savings_goals;
create policy "savings_goals_select_member" on public.savings_goals
for select to authenticated
using (private.can_access_plan(household_id, plan_scope, owner_user_id));

drop policy if exists "savings_goals_insert_writer" on public.savings_goals;
create policy "savings_goals_insert_writer" on public.savings_goals
for insert to authenticated
with check (
  created_by = auth.uid()
  and private.can_write_plan(household_id, plan_scope, owner_user_id)
);

drop policy if exists "savings_goals_update_writer" on public.savings_goals;
create policy "savings_goals_update_writer" on public.savings_goals
for update to authenticated
using (private.can_write_plan(household_id, plan_scope, owner_user_id))
with check (private.can_write_plan(household_id, plan_scope, owner_user_id));

drop policy if exists "savings_goals_delete_admin" on public.savings_goals;
create policy "savings_goals_delete_admin" on public.savings_goals
for delete to authenticated
using (
  private.can_access_plan(household_id, plan_scope, owner_user_id)
  and (
    (plan_scope = 'personal' and owner_user_id = auth.uid())
    or private.has_household_role(household_id, array['owner', 'admin']::text[])
  )
);

-- migration 0004 uses column-level INSERT grants for savings_goals. Add the
-- two new classification columns while retaining the original editable fields.
grant insert (
  household_id, name, description, target_amount_minor,
  current_amount_minor, currency_code, target_date, status,
  created_by, plan_scope, owner_user_id
) on public.savings_goals to authenticated;

drop policy if exists "goal_milestones_select_member" on public.goal_milestones;
create policy "goal_milestones_select_member" on public.goal_milestones
for select to authenticated
using (
  private.is_household_member(household_id)
  and exists (
    select 1 from public.savings_goals g
    where g.id = goal_milestones.goal_id
      and g.household_id = goal_milestones.household_id
      and private.can_access_plan(g.household_id, g.plan_scope, g.owner_user_id)
  )
);

drop policy if exists "goal_milestones_insert_writer" on public.goal_milestones;
create policy "goal_milestones_insert_writer" on public.goal_milestones
for insert to authenticated
with check (
  created_by = auth.uid()
  and exists (
    select 1 from public.savings_goals g
    where g.id = goal_milestones.goal_id
      and g.household_id = goal_milestones.household_id
      and private.can_write_plan(g.household_id, g.plan_scope, g.owner_user_id)
  )
);

drop policy if exists "goal_milestones_update_writer" on public.goal_milestones;
create policy "goal_milestones_update_writer" on public.goal_milestones
for update to authenticated
using (
  exists (
    select 1 from public.savings_goals g
    where g.id = goal_milestones.goal_id
      and g.household_id = goal_milestones.household_id
      and private.can_write_plan(g.household_id, g.plan_scope, g.owner_user_id)
  )
)
with check (
  exists (
    select 1 from public.savings_goals g
    where g.id = goal_milestones.goal_id
      and g.household_id = goal_milestones.household_id
      and private.can_write_plan(g.household_id, g.plan_scope, g.owner_user_id)
  )
);

drop policy if exists "goal_milestones_delete_admin" on public.goal_milestones;
create policy "goal_milestones_delete_admin" on public.goal_milestones
for delete to authenticated
using (
  exists (
    select 1 from public.savings_goals g
    where g.id = goal_milestones.goal_id
      and g.household_id = goal_milestones.household_id
      and private.can_access_plan(g.household_id, g.plan_scope, g.owner_user_id)
      and (
        (g.plan_scope = 'personal' and g.owner_user_id = auth.uid())
        or private.has_household_role(g.household_id, array['owner', 'admin']::text[])
      )
  )
);

drop policy if exists "goal_contributions_select_member" on public.goal_contributions;
create policy "goal_contributions_select_member" on public.goal_contributions
for select to authenticated
using (
  private.is_household_member(household_id)
  and exists (
    select 1 from public.savings_goals g
    where g.id = goal_contributions.goal_id
      and g.household_id = goal_contributions.household_id
      and private.can_access_plan(g.household_id, g.plan_scope, g.owner_user_id)
  )
);

-- Contributions are added only through add_goal_contribution(), which validates
-- parent-goal visibility and write access below. Keep direct client INSERT out.

-- Ensure the existing contribution RPC also honours the plan owner scope.
create or replace function public.add_goal_contribution(
  p_goal_id uuid,
  p_amount_minor bigint,
  p_contribution_date date default current_date,
  p_note text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_goal public.savings_goals%rowtype;
  v_new_amount bigint;
  v_contribution_id uuid;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;
  if coalesce(p_amount_minor, 0) <= 0 then
    raise exception 'Contribution amount must be greater than zero';
  end if;
  if p_note is not null and length(p_note) > 500 then
    raise exception 'Contribution note cannot exceed 500 characters';
  end if;

  select * into v_goal
  from public.savings_goals g
  where g.id = p_goal_id
  for update;

  if not found then
    raise exception 'Savings goal not found';
  end if;
  if not private.can_write_plan(v_goal.household_id, v_goal.plan_scope, v_goal.owner_user_id) then
    raise exception 'You do not have permission to add to this goal' using errcode = '42501';
  end if;
  if v_goal.status = 'paused' then
    raise exception 'Resume this goal before adding a contribution';
  end if;

  v_new_amount := v_goal.current_amount_minor + p_amount_minor;

  insert into public.goal_contributions (
    goal_id, household_id, amount_minor, contribution_date, note, created_by
  ) values (
    v_goal.id,
    v_goal.household_id,
    p_amount_minor,
    coalesce(p_contribution_date, current_date),
    nullif(trim(coalesce(p_note, '')), ''),
    auth.uid()
  ) returning id into v_contribution_id;

  update public.savings_goals
  set current_amount_minor = v_new_amount,
      status = case when v_new_amount >= target_amount_minor then 'completed' else 'active' end,
      updated_at = now()
  where id = v_goal.id;

  return v_contribution_id;
end;
$$;
revoke all on function public.add_goal_contribution(uuid, bigint, date, text) from public, anon;
grant execute on function public.add_goal_contribution(uuid, bigint, date, text) to authenticated;

-- FIRE planning uses the same Personal/Family scope rules.
drop policy if exists "fire_plans_select_member" on public.fire_plans;
create policy "fire_plans_select_member" on public.fire_plans
for select to authenticated
using (private.can_access_plan(household_id, plan_scope, owner_user_id));

drop policy if exists "fire_plans_insert_writer" on public.fire_plans;
create policy "fire_plans_insert_writer" on public.fire_plans
for insert to authenticated
with check (
  created_by = auth.uid()
  and private.can_write_plan(household_id, plan_scope, owner_user_id)
);

drop policy if exists "fire_plans_update_writer" on public.fire_plans;
create policy "fire_plans_update_writer" on public.fire_plans
for update to authenticated
using (private.can_write_plan(household_id, plan_scope, owner_user_id))
with check (private.can_write_plan(household_id, plan_scope, owner_user_id));

-- Re-state the narrow FIRE grants, adding plan_scope and owner_user_id only to
-- INSERT. Clients cannot change a plan's scope/owner after creation.
revoke insert on public.fire_plans from authenticated;
grant insert (
  household_id, plan_scope, owner_user_id, currency_code,
  monthly_expenses_minor, current_corpus_minor, monthly_investment_minor,
  expected_return_percent, inflation_percent, withdrawal_rate_percent,
  annual_investment_step_up_percent, created_by
) on public.fire_plans to authenticated;

-- -----------------------------------------------------------------------------
-- 7. Audit-event visibility.
-- A current workspace member must be present. Personal-plan audit metadata is
-- visible only to the plan owner; Family-plan metadata remains visible under
-- the existing actor/admin rule.
-- -----------------------------------------------------------------------------
create or replace function private.can_view_audit_entity(
  p_household_id uuid,
  p_entity_table text,
  p_entity_id uuid
)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if p_entity_table = 'budgets' then
    return exists (
      select 1 from public.budgets b
      where b.id = p_entity_id and b.household_id = p_household_id
        and private.can_access_plan(b.household_id, b.plan_scope, b.owner_user_id)
    ) or not exists (select 1 from public.budgets b where b.id = p_entity_id);
  elsif p_entity_table = 'savings_goals' then
    return exists (
      select 1 from public.savings_goals g
      where g.id = p_entity_id and g.household_id = p_household_id
        and private.can_access_plan(g.household_id, g.plan_scope, g.owner_user_id)
    ) or not exists (select 1 from public.savings_goals g where g.id = p_entity_id);
  elsif p_entity_table = 'goal_milestones' then
    return exists (
      select 1 from public.goal_milestones m
      join public.savings_goals g on g.id = m.goal_id and g.household_id = m.household_id
      where m.id = p_entity_id and m.household_id = p_household_id
        and private.can_access_plan(g.household_id, g.plan_scope, g.owner_user_id)
    ) or not exists (select 1 from public.goal_milestones m where m.id = p_entity_id);
  elsif p_entity_table = 'goal_contributions' then
    return exists (
      select 1 from public.goal_contributions c
      join public.savings_goals g on g.id = c.goal_id and g.household_id = c.household_id
      where c.id = p_entity_id and c.household_id = p_household_id
        and private.can_access_plan(g.household_id, g.plan_scope, g.owner_user_id)
    ) or not exists (select 1 from public.goal_contributions c where c.id = p_entity_id);
  elsif p_entity_table = 'fire_plans' then
    return exists (
      select 1 from public.fire_plans f
      where f.id = p_entity_id and f.household_id = p_household_id
        and private.can_access_plan(f.household_id, f.plan_scope, f.owner_user_id)
    ) or not exists (select 1 from public.fire_plans f where f.id = p_entity_id);
  end if;
  return true;
end;
$$;
revoke all on function private.can_view_audit_entity(uuid, text, uuid) from public, anon;
grant execute on function private.can_view_audit_entity(uuid, text, uuid) to authenticated;

drop policy if exists "audit_events_select_admin_or_actor" on public.audit_events;
create policy "audit_events_select_admin_or_actor" on public.audit_events
for select to authenticated
using (
  private.is_household_member(household_id)
  and (
    actor_user_id = auth.uid()
    or private.has_household_role(household_id, array['owner', 'admin']::text[])
    or exists (
      select 1 from public.households h
      where h.id = audit_events.household_id
        and h.workspace_type = 'personal'
        and h.personal_owner_user_id = auth.uid()
    )
  )
  and private.can_view_audit_entity(household_id, entity_table, entity_id)
);

-- -----------------------------------------------------------------------------
-- 8. Family-only invitation workflow.
-- Personal Workspaces cannot issue or accept Family invitations.
-- -----------------------------------------------------------------------------
create or replace function public.create_household(
  p_name text,
  p_base_currency text default 'INR'
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_household_id uuid;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;
  if length(trim(coalesce(p_name, ''))) < 2 or length(trim(p_name)) > 80 then
    raise exception 'Household name must be 2 to 80 characters';
  end if;
  if upper(coalesce(p_base_currency, '')) !~ '^[A-Z]{3}$' then
    raise exception 'Currency must be a 3-letter ISO currency code';
  end if;

  insert into public.households(name, base_currency, created_by, workspace_type, personal_owner_user_id)
  values (trim(p_name), upper(p_base_currency), auth.uid(), 'family', null)
  returning id into v_household_id;

  insert into public.household_members(household_id, user_id, role)
  values (v_household_id, auth.uid(), 'owner');

  return v_household_id;
end;
$$;

create or replace function public.create_household_invite(
  p_household_id uuid,
  p_email text,
  p_role text default 'member'
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_token text;
  v_workspace_type text;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;
  select h.workspace_type into v_workspace_type
  from public.households h
  where h.id = p_household_id;
  if v_workspace_type is distinct from 'family' then
    raise exception 'Invitations can only be created from a Family Workspace.' using errcode = '42501';
  end if;
  if not private.has_household_role(p_household_id, array['owner', 'admin']::text[]) then
    raise exception 'Only household owners and admins can invite members' using errcode = '42501';
  end if;
  if lower(trim(coalesce(p_email, ''))) !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' then
    raise exception 'Enter a valid email address';
  end if;
  if p_role not in ('admin', 'member', 'viewer') then
    raise exception 'Invalid invitation role';
  end if;

  v_token := encode(extensions.gen_random_bytes(24), 'hex');
  insert into public.household_invitations(
    household_id, invite_email, invited_role, token_hash, invited_by
  ) values (
    p_household_id,
    lower(trim(p_email)),
    p_role,
    encode(extensions.digest(convert_to(v_token, 'UTF8'), 'sha256'), 'hex'),
    auth.uid()
  );
  return v_token;
end;
$$;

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

  insert into public.household_members(household_id, user_id, role)
  values (v_invite.household_id, auth.uid(), v_invite.invited_role)
  on conflict (household_id, user_id) do nothing;

  update public.household_invitations set accepted_at = now() where id = v_invite.id;
  return v_invite.household_id;
end;
$$;

-- Preserve intended RPC exposure: authenticated users can create/accept family
-- invitations and create a Family Workspace; anonymous users cannot.
revoke all on function public.create_household(text, text) from public, anon;
revoke all on function public.create_household_invite(uuid, text, text) from public, anon;
revoke all on function public.accept_household_invite(text) from public, anon;
grant execute on function public.create_household(text, text) to authenticated;
grant execute on function public.create_household_invite(uuid, text, text) to authenticated;
grant execute on function public.accept_household_invite(text) to authenticated;

-- -----------------------------------------------------------------------------
-- 9. Safe member removal.
-- Only Family Workspace owners/admins can use this RPC. Admins can remove
-- members/viewers; owners can also remove admins and other owners, but never the
-- last owner. Self-removal is deliberately a separate future workflow.
-- Before deleting membership, personal accounts, transactions, Personal plans
-- and their history move to the target user's Personal Workspace.
-- -----------------------------------------------------------------------------
create or replace function public.remove_household_member(
  p_household_id uuid,
  p_user_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor_id uuid := auth.uid();
  v_actor_role text;
  v_target_role text;
  v_personal_workspace_id uuid;
  v_workspace_type text;
begin
  if v_actor_id is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;
  if p_user_id is null or p_user_id = v_actor_id then
    raise exception 'You cannot remove yourself using this operation.' using errcode = '22023';
  end if;

  -- Serialize removals in one workspace and protect the last-owner check.
  select h.workspace_type into v_workspace_type
  from public.households h
  where h.id = p_household_id
  for update;
  if v_workspace_type is distinct from 'family' then
    raise exception 'Members can only be removed from a Family Workspace.' using errcode = '42501';
  end if;

  select hm.role into v_actor_role
  from public.household_members hm
  where hm.household_id = p_household_id and hm.user_id = v_actor_id;
  if v_actor_role not in ('owner', 'admin') or v_actor_role is null then
    raise exception 'Only household owners and admins can remove members.' using errcode = '42501';
  end if;

  select hm.role into v_target_role
  from public.household_members hm
  where hm.household_id = p_household_id and hm.user_id = p_user_id
  for update;
  if v_target_role is null then
    raise exception 'The user is not a member of this household.';
  end if;
  if v_actor_role = 'admin' and v_target_role not in ('member', 'viewer') then
    raise exception 'Admins can remove members and viewers, but not owners or admins.' using errcode = '42501';
  end if;
  if v_target_role = 'owner' then
    if v_actor_role <> 'owner' then
      raise exception 'Only an owner can remove another owner.' using errcode = '42501';
    end if;
    if (
      select count(*) from public.household_members hm
      where hm.household_id = p_household_id and hm.role = 'owner'
    ) <= 1 then
      raise exception 'The last household owner cannot be removed.';
    end if;
  end if;

  select h.id into v_personal_workspace_id
  from public.households h
  where h.workspace_type = 'personal'
    and h.personal_owner_user_id = p_user_id
  for update;
  if v_personal_workspace_id is null then
    raise exception 'The member does not have a Personal Workspace.';
  end if;

  -- Stop rather than split any transfer between this user's personal account
  -- and a Family/shared or another user's account.
  if exists (
    select 1
    from public.transactions t
    join public.accounts source_account on source_account.id = t.account_id
    left join public.accounts target_account on target_account.id = t.transfer_account_id
    where t.household_id = p_household_id
      and t.transaction_type = 'transfer'
      and (
        (source_account.visibility = 'personal' and source_account.owner_user_id = p_user_id)
        or (target_account.visibility = 'personal' and target_account.owner_user_id = p_user_id)
      )
      and not (
        source_account.visibility = 'personal'
        and source_account.owner_user_id = p_user_id
        and target_account.visibility = 'personal'
        and target_account.owner_user_id = p_user_id
      )
  ) then
    raise exception 'Member removal stopped: a transfer crosses personal/shared ownership.';
  end if;

  -- Move accounts first, then transactions. This RPC runs as its owner and is
  -- the only supported way for a client to transfer account workspace ownership.
  update public.accounts a
  set household_id = v_personal_workspace_id
  where a.household_id = p_household_id
    and a.visibility = 'personal'
    and a.owner_user_id = p_user_id;

  update public.transactions t
  set household_id = v_personal_workspace_id
  where t.household_id = p_household_id
    and (
      exists (
        select 1 from public.accounts a
        where a.id = t.account_id
          and a.household_id = v_personal_workspace_id
          and a.visibility = 'personal'
          and a.owner_user_id = p_user_id
      )
      or exists (
        select 1 from public.accounts a
        where a.id = t.transfer_account_id
          and a.household_id = v_personal_workspace_id
          and a.visibility = 'personal'
          and a.owner_user_id = p_user_id
      )
    );

  -- The goal child FKs are deferred so the parent and its children can be
  -- re-parented atomically inside this function's transaction.
  set constraints goal_milestones_goal_household_fk, goal_contributions_goal_household_fk deferred;

  update public.savings_goals g
  set household_id = v_personal_workspace_id
  where g.household_id = p_household_id
    and g.plan_scope = 'personal'
    and g.owner_user_id = p_user_id;

  update public.goal_milestones m
  set household_id = v_personal_workspace_id
  where m.household_id = p_household_id
    and exists (
      select 1 from public.savings_goals g
      where g.id = m.goal_id
        and g.household_id = v_personal_workspace_id
        and g.plan_scope = 'personal'
        and g.owner_user_id = p_user_id
    );

  update public.goal_contributions c
  set household_id = v_personal_workspace_id
  where c.household_id = p_household_id
    and exists (
      select 1 from public.savings_goals g
      where g.id = c.goal_id
        and g.household_id = v_personal_workspace_id
        and g.plan_scope = 'personal'
        and g.owner_user_id = p_user_id
    );

  update public.budgets b
  set household_id = v_personal_workspace_id
  where b.household_id = p_household_id
    and b.plan_scope = 'personal'
    and b.owner_user_id = p_user_id;

  update public.fire_plans f
  set household_id = v_personal_workspace_id
  where f.household_id = p_household_id
    and f.plan_scope = 'personal'
    and f.owner_user_id = p_user_id;

  -- Move the complete earlier audit history for every rehomed entity.
  update public.audit_events ae
  set household_id = v_personal_workspace_id
  where ae.household_id = p_household_id
    and (
      (ae.entity_table = 'accounts' and exists (
        select 1 from public.accounts a where a.id = ae.entity_id
          and a.household_id = v_personal_workspace_id and a.visibility = 'personal'
          and a.owner_user_id = p_user_id
      ))
      or (ae.entity_table = 'transactions' and exists (
        select 1 from public.transactions t where t.id = ae.entity_id
          and t.household_id = v_personal_workspace_id
      ))
      or (ae.entity_table = 'budgets' and exists (
        select 1 from public.budgets b where b.id = ae.entity_id
          and b.household_id = v_personal_workspace_id and b.plan_scope = 'personal'
          and b.owner_user_id = p_user_id
      ))
      or (ae.entity_table = 'savings_goals' and exists (
        select 1 from public.savings_goals g where g.id = ae.entity_id
          and g.household_id = v_personal_workspace_id and g.plan_scope = 'personal'
          and g.owner_user_id = p_user_id
      ))
      or (ae.entity_table = 'goal_milestones' and exists (
        select 1 from public.goal_milestones m where m.id = ae.entity_id
          and m.household_id = v_personal_workspace_id
      ))
      or (ae.entity_table = 'goal_contributions' and exists (
        select 1 from public.goal_contributions c where c.id = ae.entity_id
          and c.household_id = v_personal_workspace_id
      ))
      or (ae.entity_table = 'fire_plans' and exists (
        select 1 from public.fire_plans f where f.id = ae.entity_id
          and f.household_id = v_personal_workspace_id and f.plan_scope = 'personal'
          and f.owner_user_id = p_user_id
      ))
    );

  -- Record the removal in the Family Workspace's audit history.
  insert into public.audit_events(
    household_id, actor_user_id, entity_table, entity_id, action
  ) values (
    p_household_id, v_actor_id, 'household_members', p_user_id, 'DELETE'
  );

  delete from public.household_members
  where household_id = p_household_id and user_id = p_user_id;
end;
$$;

revoke insert, update, delete on public.household_members from authenticated;
revoke all on function public.remove_household_member(uuid, uuid) from public, anon;
grant execute on function public.remove_household_member(uuid, uuid) to authenticated;

-- -----------------------------------------------------------------------------
-- 10. Create Personal Workspaces automatically for future Auth users while
-- preserving the existing profile creation behaviour.
-- -----------------------------------------------------------------------------
create or replace function public.handle_new_auth_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_personal_workspace_id uuid;
begin
  insert into public.profiles(id, display_name)
  values (
    new.id,
    coalesce(new.raw_user_meta_data->>'full_name', split_part(new.email, '@', 1))
  )
  on conflict (id) do nothing;

  insert into public.households(
    name, base_currency, created_by, workspace_type, personal_owner_user_id
  ) values (
    'Personal Workspace', 'INR', new.id, 'personal', new.id
  )
  on conflict (personal_owner_user_id) where workspace_type = 'personal'
  do nothing
  returning id into v_personal_workspace_id;

  if v_personal_workspace_id is null then
    select h.id into v_personal_workspace_id
    from public.households h
    where h.workspace_type = 'personal'
      and h.personal_owner_user_id = new.id;
  end if;

  insert into public.household_members(household_id, user_id, role)
  values (v_personal_workspace_id, new.id, 'owner')
  on conflict (household_id, user_id) do update set role = 'owner';

  return new;
end;
$$;
revoke all on function public.handle_new_auth_user() from public, anon, authenticated;

-- Keep goal-milestone direct UPDATE unavailable until the app has an explicit,
-- tested milestone-edit feature. The RPC and RLS do not grant this implicitly.
revoke update on public.goal_milestones from authenticated;

commit;

-- Expected effects:
-- * Existing Auth users receive one Personal Workspace each.
-- * Existing Family Workspace rows and memberships remain in place.
-- * Existing personal accounts and their transactions move to the owner's
--   Personal Workspace; IDs and financial values are unchanged.
-- * Existing budgets, goals, milestones, contributions and FIRE plans default
--   to Family scope and stay where they are.
-- * New Personal plans can be created in Personal Workspaces or with personal
--   scope inside a Family Workspace; their owner is recorded explicitly.
