-- Family Finance: household FIRE planning assumptions and projections.
-- Stores planning inputs only. This table is separate from accounts,
-- transactions, savings goals and goal contributions.

create table if not exists public.fire_plans (
  id uuid primary key default gen_random_uuid(),
  household_id uuid not null references public.households(id) on delete cascade,
  currency_code text not null check (currency_code ~ '^[A-Z]{3}$'),
  monthly_expenses_minor bigint not null default 0
    check (monthly_expenses_minor >= 0),
  current_corpus_minor bigint not null default 0
    check (current_corpus_minor >= 0),
  monthly_investment_minor bigint not null default 0
    check (monthly_investment_minor >= 0),
  expected_return_percent numeric(6,3) not null default 8
    check (expected_return_percent >= 0 and expected_return_percent <= 50),
  inflation_percent numeric(6,3) not null default 6
    check (inflation_percent >= 0 and inflation_percent <= 30),
  withdrawal_rate_percent numeric(6,3) not null default 4
    check (withdrawal_rate_percent > 0 and withdrawal_rate_percent <= 20),
  created_by uuid not null references auth.users(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint fire_plans_household_currency_unique
    unique (household_id, currency_code)
);

create index if not exists fire_plans_household_idx
  on public.fire_plans(household_id, currency_code);

alter table public.fire_plans enable row level security;

drop policy if exists "fire_plans_select_member" on public.fire_plans;
create policy "fire_plans_select_member" on public.fire_plans
for select to authenticated
using (private.is_household_member(household_id));

drop policy if exists "fire_plans_insert_writer" on public.fire_plans;
create policy "fire_plans_insert_writer" on public.fire_plans
for insert to authenticated
with check (
  created_by = auth.uid()
  and private.can_write_household(household_id)
);

drop policy if exists "fire_plans_update_writer" on public.fire_plans;
create policy "fire_plans_update_writer" on public.fire_plans
for update to authenticated
using (private.can_write_household(household_id))
with check (private.can_write_household(household_id));

revoke all on public.fire_plans from public, anon, authenticated;
grant select on public.fire_plans to authenticated;
grant insert (
  household_id, currency_code, monthly_expenses_minor,
  current_corpus_minor, monthly_investment_minor,
  expected_return_percent, inflation_percent,
  withdrawal_rate_percent, created_by
) on public.fire_plans to authenticated;
grant update (
  monthly_expenses_minor, current_corpus_minor, monthly_investment_minor,
  expected_return_percent, inflation_percent,
  withdrawal_rate_percent, updated_at
) on public.fire_plans to authenticated;

-- Reuse the app's household audit stream, as the Goals module does.
drop trigger if exists fire_plans_audit_event on public.fire_plans;
create trigger fire_plans_audit_event
after insert or update or delete on public.fire_plans
for each row execute function public.write_financial_audit_event();
