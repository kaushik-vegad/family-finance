-- ---------------------------------------------------------------------------
-- Floating-rate loans: remember each change of interest rate.
--
-- A home or car loan on a floating rate changes its rate from time to time.
-- When it does, the bank either keeps the EMI and changes how many months
-- are left, or keeps the end date and changes the EMI. This records each
-- change (from which date, the old and new rate, which was kept, and the
-- terms before and after) and updates the loan's terms in one step.
--
-- Additive: one new table, its access rules, and one function. Nothing that
-- exists is changed. Access follows the loan's own account, exactly as for
-- loan_details, so a personal loan's history stays private.
-- ---------------------------------------------------------------------------

begin;

create table if not exists public.loan_rate_changes (
  id uuid primary key default gen_random_uuid(),
  account_id uuid not null references public.accounts(id) on delete cascade,
  household_id uuid not null references public.households(id) on delete cascade,
  effective_date date not null,
  old_rate_bps integer not null check (old_rate_bps between 0 and 10000),
  new_rate_bps integer not null check (new_rate_bps between 0 and 10000),
  -- 'emi': the EMI stayed the same and the tenure changed.
  -- 'tenure': the end date stayed the same and the EMI changed.
  kept text not null check (kept in ('emi', 'tenure')),
  old_emi_minor bigint check (old_emi_minor is null or old_emi_minor > 0),
  new_emi_minor bigint check (new_emi_minor is null or new_emi_minor > 0),
  old_tenure_months smallint check (old_tenure_months is null or old_tenure_months between 1 and 600),
  new_tenure_months smallint check (new_tenure_months is null or new_tenure_months between 1 and 600),
  created_by uuid not null references auth.users(id),
  created_at timestamptz not null default now()
);

create index if not exists loan_rate_changes_account_idx
  on public.loan_rate_changes (account_id, effective_date desc);
create index if not exists loan_rate_changes_household_idx
  on public.loan_rate_changes (household_id);

-- A change must belong to a loan in the same workspace.
create or replace function private.validate_loan_rate_change()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not exists (
    select 1 from public.loan_details d
    where d.account_id = new.account_id
      and d.household_id = new.household_id
  ) then
    raise exception 'The rate change does not belong to a loan in this workspace.'
      using errcode = '23514';
  end if;
  return new;
end;
$$;

drop trigger if exists loan_rate_changes_validate on public.loan_rate_changes;
create trigger loan_rate_changes_validate
before insert on public.loan_rate_changes
for each row execute function private.validate_loan_rate_change();

alter table public.loan_rate_changes enable row level security;

drop policy if exists loan_rate_changes_select on public.loan_rate_changes;
create policy loan_rate_changes_select
on public.loan_rate_changes for select to authenticated
using (private.can_access_account(account_id, household_id));

drop policy if exists loan_rate_changes_insert on public.loan_rate_changes;
create policy loan_rate_changes_insert
on public.loan_rate_changes for insert to authenticated
with check (
  created_by = auth.uid()
  and private.can_write_household(household_id)
  and private.can_access_account(account_id, household_id)
);

-- History is kept as it was: no updates or deletes from the app.
revoke all on public.loan_rate_changes from anon, authenticated;
grant select on public.loan_rate_changes to authenticated;
grant insert (account_id, household_id, effective_date, old_rate_bps,
              new_rate_bps, kept, old_emi_minor, new_emi_minor,
              old_tenure_months, new_tenure_months, created_by)
  on public.loan_rate_changes to authenticated;

-- Record a change and update the loan's terms together. Runs with the
-- caller's own rights, so the access rules above and on loan_details apply.
create or replace function public.record_loan_rate_change(
  p_account_id uuid,
  p_effective_date date,
  p_new_rate_bps integer,
  p_kept text,
  p_new_emi_minor bigint,
  p_new_tenure_months integer
) returns uuid
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_loan public.loan_details%rowtype;
  v_id uuid;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;
  if p_kept not in ('emi', 'tenure') then
    raise exception 'Choose whether the EMI or the tenure stays the same.'
      using errcode = '22023';
  end if;

  select * into v_loan from public.loan_details where account_id = p_account_id;
  if not found then
    raise exception 'Loan not found' using errcode = '42501';
  end if;
  if v_loan.emi_minor is null then
    raise exception 'This loan has no EMI to change.' using errcode = '22023';
  end if;

  insert into public.loan_rate_changes (
    account_id, household_id, effective_date, old_rate_bps, new_rate_bps,
    kept, old_emi_minor, new_emi_minor, old_tenure_months, new_tenure_months,
    created_by
  ) values (
    p_account_id, v_loan.household_id, p_effective_date,
    v_loan.annual_rate_bps, p_new_rate_bps, p_kept,
    v_loan.emi_minor, coalesce(p_new_emi_minor, v_loan.emi_minor),
    v_loan.tenure_months, coalesce(p_new_tenure_months, v_loan.tenure_months),
    auth.uid()
  ) returning id into v_id;

  update public.loan_details
  set annual_rate_bps = p_new_rate_bps,
      emi_minor = coalesce(p_new_emi_minor, emi_minor),
      tenure_months = coalesce(p_new_tenure_months, tenure_months)
  where account_id = p_account_id;
  if not found then
    raise exception 'You do not have permission to change this loan.'
      using errcode = '42501';
  end if;

  return v_id;
end;
$$;

revoke all on function public.record_loan_rate_change(uuid, date, integer, text, bigint, integer)
  from public, anon;
grant execute on function public.record_loan_rate_change(uuid, date, integer, text, bigint, integer)
  to authenticated;

commit;
