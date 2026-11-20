-- Family Finance: annual investment contribution step-up for FIRE plans.
-- Existing plans receive 0% by default, preserving their current projections.
-- This migration adds no changes to accounts, transactions, budgets or goals.

alter table public.fire_plans
  add column if not exists annual_investment_step_up_percent numeric(6,3)
  not null default 0;

do $$
begin
  if not exists (
    select 1
    from pg_constraint
    where conname = 'fire_plans_annual_step_up_range_check'
      and conrelid = 'public.fire_plans'::regclass
  ) then
    alter table public.fire_plans
      add constraint fire_plans_annual_step_up_range_check
      check (
        annual_investment_step_up_percent >= 0
        and annual_investment_step_up_percent <= 50
      );
  end if;
end;
$$;

-- Keep the existing household RLS policies. Grant access only to this new
-- assumption column for the same authenticated users already permitted to
-- insert or update FIRE plans by the existing policies.
grant insert (annual_investment_step_up_percent)
  on public.fire_plans to authenticated;
grant update (annual_investment_step_up_percent)
  on public.fire_plans to authenticated;
