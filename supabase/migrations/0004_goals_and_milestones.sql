-- Family Finance: savings goals, milestones and contribution history.
-- Apply after 0001_initial_schema.sql and 0003_transaction_reversals.sql.
-- All monetary amounts are integer minor units, matching the existing app.

create table if not exists public.savings_goals (
  id uuid primary key default gen_random_uuid(),
  household_id uuid not null references public.households(id) on delete cascade,
  name text not null check (length(trim(name)) between 2 and 100),
  description text check (description is null or length(description) <= 500),
  target_amount_minor bigint not null check (target_amount_minor > 0),
  current_amount_minor bigint not null default 0 check (current_amount_minor >= 0),
  currency_code text not null check (currency_code ~ '^[A-Z]{3}$'),
  target_date date,
  status text not null default 'active'
    check (status in ('active', 'paused', 'completed')),
  created_by uuid not null references auth.users(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint savings_goals_id_household_unique unique (id, household_id)
);

create index if not exists savings_goals_household_currency_idx
  on public.savings_goals(household_id, currency_code, created_at desc);

create table if not exists public.goal_milestones (
  id uuid primary key default gen_random_uuid(),
  goal_id uuid not null,
  household_id uuid not null,
  title text not null check (length(trim(title)) between 2 and 100),
  target_amount_minor bigint not null check (target_amount_minor > 0),
  target_date date,
  sort_order integer not null default 0,
  created_by uuid not null references auth.users(id),
  created_at timestamptz not null default now(),
  constraint goal_milestones_goal_household_fk
    foreign key (goal_id, household_id)
    references public.savings_goals(id, household_id) on delete cascade
);

create index if not exists goal_milestones_goal_order_idx
  on public.goal_milestones(goal_id, sort_order, created_at);

create table if not exists public.goal_contributions (
  id uuid primary key default gen_random_uuid(),
  goal_id uuid not null,
  household_id uuid not null,
  amount_minor bigint not null check (amount_minor > 0),
  contribution_date date not null default current_date,
  note text check (note is null or length(note) <= 500),
  created_by uuid not null references auth.users(id),
  created_at timestamptz not null default now(),
  constraint goal_contributions_goal_household_fk
    foreign key (goal_id, household_id)
    references public.savings_goals(id, household_id) on delete cascade
);

create index if not exists goal_contributions_goal_date_idx
  on public.goal_contributions(goal_id, contribution_date desc, created_at desc);

-- Goals can be read by household members. Owners, admins and members can create
-- and edit them. Only owners/admins can delete them, matching budget permissions.
alter table public.savings_goals enable row level security;
alter table public.goal_milestones enable row level security;
alter table public.goal_contributions enable row level security;

drop policy if exists "savings_goals_select_member" on public.savings_goals;
create policy "savings_goals_select_member" on public.savings_goals
for select to authenticated
using (private.is_household_member(household_id));

drop policy if exists "savings_goals_insert_writer" on public.savings_goals;
create policy "savings_goals_insert_writer" on public.savings_goals
for insert to authenticated
with check (
  created_by = auth.uid()
  and private.can_write_household(household_id)
);

drop policy if exists "savings_goals_update_writer" on public.savings_goals;
create policy "savings_goals_update_writer" on public.savings_goals
for update to authenticated
using (private.can_write_household(household_id))
with check (private.can_write_household(household_id));

drop policy if exists "savings_goals_delete_admin" on public.savings_goals;
create policy "savings_goals_delete_admin" on public.savings_goals
for delete to authenticated
using (private.has_household_role(household_id, array['owner', 'admin']));

drop policy if exists "goal_milestones_select_member" on public.goal_milestones;
create policy "goal_milestones_select_member" on public.goal_milestones
for select to authenticated
using (private.is_household_member(household_id));

drop policy if exists "goal_milestones_insert_writer" on public.goal_milestones;
create policy "goal_milestones_insert_writer" on public.goal_milestones
for insert to authenticated
with check (
  created_by = auth.uid()
  and private.can_write_household(household_id)
  and exists (
    select 1 from public.savings_goals g
    where g.id = goal_milestones.goal_id
      and g.household_id = goal_milestones.household_id
  )
);

drop policy if exists "goal_milestones_update_writer" on public.goal_milestones;
create policy "goal_milestones_update_writer" on public.goal_milestones
for update to authenticated
using (private.can_write_household(household_id))
with check (
  private.can_write_household(household_id)
  and exists (
    select 1 from public.savings_goals g
    where g.id = goal_milestones.goal_id
      and g.household_id = goal_milestones.household_id
  )
);

drop policy if exists "goal_milestones_delete_admin" on public.goal_milestones;
create policy "goal_milestones_delete_admin" on public.goal_milestones
for delete to authenticated
using (private.has_household_role(household_id, array['owner', 'admin']));

drop policy if exists "goal_contributions_select_member" on public.goal_contributions;
create policy "goal_contributions_select_member" on public.goal_contributions
for select to authenticated
using (private.is_household_member(household_id));

-- Contribution rows are immutable from the client. This RPC locks the goal row,
-- records the contribution and updates its saved amount atomically.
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
    raise exception 'Authentication required';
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
  if not private.can_write_household(v_goal.household_id) then
    raise exception 'You do not have permission to add to this goal';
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
      status = case
        when v_new_amount >= target_amount_minor then 'completed'
        else 'active'
      end,
      updated_at = now()
  where id = v_goal.id;

  return v_contribution_id;
end;
$$;

revoke all on function public.add_goal_contribution(uuid, bigint, date, text)
  from public, anon;
grant execute on function public.add_goal_contribution(uuid, bigint, date, text)
  to authenticated;

-- Add these entities to the existing household audit stream.
drop trigger if exists savings_goals_audit_event on public.savings_goals;
create trigger savings_goals_audit_event
after insert or update or delete on public.savings_goals
for each row execute function public.write_financial_audit_event();

drop trigger if exists goal_milestones_audit_event on public.goal_milestones;
create trigger goal_milestones_audit_event
after insert or update or delete on public.goal_milestones
for each row execute function public.write_financial_audit_event();

drop trigger if exists goal_contributions_audit_event on public.goal_contributions;
create trigger goal_contributions_audit_event
after insert on public.goal_contributions
for each row execute function public.write_financial_audit_event();

-- Keep current saved amount controlled by the RPC so contribution history and
-- the goal total cannot drift apart through a normal client update.
revoke all on public.savings_goals, public.goal_milestones, public.goal_contributions
  from public, anon, authenticated;
grant select on public.savings_goals to authenticated;
grant insert (
  household_id, name, description, target_amount_minor, currency_code,
  target_date, status, created_by
) on public.savings_goals to authenticated;
grant update (
  name, description, target_amount_minor, target_date, status, updated_at
) on public.savings_goals to authenticated;
grant delete on public.savings_goals to authenticated;

grant select, insert, delete on public.goal_milestones to authenticated;
grant select on public.goal_contributions to authenticated;
