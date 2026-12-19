-- ---------------------------------------------------------------------------
-- Budget groups: Fixed, Flexible and Occasional.
--
-- The Budget page groups budgets the way people think about them:
--   * fixed       bills and EMIs that are the same every month (rent, SIP);
--   * flexible    day-to-day spending (groceries, food, shopping): what is
--                 left here is the page's "free to spend";
--   * occasional  costs that come once or twice a year (insurance, school
--                 fees, Diwali): a monthly amount set aside towards a target,
--                 due by a date.
--
-- Additive only: three new columns on budgets. Every existing budget becomes
-- 'flexible' with no target, which is how the page treated them before. No row
-- is changed otherwise, no permission or rule is changed: budgets keep the
-- access rules and audit trail they already have, and the new columns are
-- written the same way as the others.
-- ---------------------------------------------------------------------------

begin;

alter table public.budgets
  add column if not exists budget_group text not null default 'flexible';

alter table public.budgets
  add column if not exists target_minor bigint;

alter table public.budgets
  add column if not exists target_date date;

do $$
begin
  if not exists (select 1 from pg_constraint
                 where conname = 'budgets_budget_group_check') then
    alter table public.budgets add constraint budgets_budget_group_check
      check (budget_group in ('fixed', 'flexible', 'occasional'));
  end if;
  if not exists (select 1 from pg_constraint
                 where conname = 'budgets_target_check') then
    alter table public.budgets add constraint budgets_target_check
      check (target_minor is null or target_minor > 0);
  end if;
end $$;

commit;
