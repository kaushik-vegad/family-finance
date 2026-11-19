-- Add optional bank / institution details to financial accounts.
begin;

alter table public.accounts
  add column if not exists institution_name text,
  add column if not exists last_four text;

-- Institution name must be between 1 and 100 characters when supplied.
do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'accounts_institution_name_length_check'
      and conrelid = 'public.accounts'::regclass
  ) then
    alter table public.accounts
      add constraint accounts_institution_name_length_check
      check (
        institution_name is null
        or length(trim(institution_name)) between 1 and 100
      );
  end if;

  if not exists (
    select 1 from pg_constraint
    where conname = 'accounts_last_four_format_check'
      and conrelid = 'public.accounts'::regclass
  ) then
    alter table public.accounts
      add constraint accounts_last_four_format_check
      check (
        last_four is null
        or last_four ~ '^[0-9]{4}$'
      );
  end if;
end
$$;

-- Preserve the existing security-invoker balance view and append new fields.
create or replace view public.account_balances
with (security_invoker = true)
as
select
  a.id,
  a.household_id,
  a.name,
  a.account_type,
  a.visibility,
  a.owner_user_id,
  a.currency_code,
  a.opening_balance_minor,
  a.created_at,
  a.updated_at,
  a.opening_balance_minor
    + coalesce(sum(m.amount_delta_minor), 0)::bigint
    as current_balance_minor,
  a.institution_name,
  a.last_four
from public.accounts a
left join (
  select
    t.account_id as account_id,
    case
      when t.transaction_type = 'income'
      then t.amount_minor
      else -t.amount_minor
    end as amount_delta_minor
  from public.transactions t
  where t.transaction_type in ('income', 'expense')

  union all

  select
    t.transfer_account_id as account_id,
    t.amount_minor as amount_delta_minor
  from public.transactions t
  where t.transaction_type = 'transfer'

  union all

  select
    t.account_id as account_id,
    -t.amount_minor as amount_delta_minor
  from public.transactions t
  where t.transaction_type = 'transfer'
) m on m.account_id = a.id
group by a.id;

commit;
