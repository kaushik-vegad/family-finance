-- Family Finance MVP
-- Apply this migration in Supabase SQL Editor or with `supabase db push`.
-- All financial amounts are stored as integer minor units (e.g. paise/cents).
-- The client must never receive a Supabase service_role key.

create extension if not exists pgcrypto with schema extensions;

-- Keep authorization helpers outside Supabase's exposed API schemas.
create schema if not exists private;
revoke all on schema private from public, anon;
grant usage on schema private to authenticated;

-- ---------- Profiles and household tenancy ----------
create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  display_name text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.households (
  id uuid primary key default gen_random_uuid(),
  name text not null check (length(trim(name)) between 2 and 80),
  base_currency text not null default 'INR' check (base_currency ~ '^[A-Z]{3}$'),
  created_by uuid not null references auth.users(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.household_members (
  household_id uuid not null references public.households(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  role text not null check (role in ('owner', 'admin', 'member', 'viewer')),
  created_at timestamptz not null default now(),
  primary key (household_id, user_id)
);

create index if not exists household_members_user_idx on public.household_members(user_id);

create table if not exists public.household_invitations (
  id uuid primary key default gen_random_uuid(),
  household_id uuid not null references public.households(id) on delete cascade,
  invite_email text not null,
  invited_role text not null check (invited_role in ('admin', 'member', 'viewer')),
  token_hash text not null unique,
  invited_by uuid not null references auth.users(id),
  expires_at timestamptz not null default (now() + interval '7 days'),
  accepted_at timestamptz,
  created_at timestamptz not null default now()
);

create index if not exists household_invites_household_idx on public.household_invitations(household_id);

-- ---------- Financial accounts and records ----------
create table if not exists public.accounts (
  id uuid primary key default gen_random_uuid(),
  household_id uuid not null references public.households(id) on delete cascade,
  name text not null check (length(trim(name)) between 1 and 80),
  account_type text not null check (account_type in ('bank', 'cash', 'wallet', 'credit_card', 'investment', 'other')),
  visibility text not null check (visibility in ('personal', 'shared')),
  owner_user_id uuid references auth.users(id),
  currency_code text not null check (currency_code ~ '^[A-Z]{3}$'),
  opening_balance_minor bigint not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint accounts_visibility_owner_check check (
    (visibility = 'personal' and owner_user_id is not null)
    or (visibility = 'shared' and owner_user_id is null)
  )
);

create index if not exists accounts_household_idx on public.accounts(household_id);
create index if not exists accounts_owner_idx on public.accounts(owner_user_id);

create table if not exists public.transactions (
  id uuid primary key default gen_random_uuid(),
  household_id uuid not null references public.households(id) on delete cascade,
  transaction_type text not null check (transaction_type in ('income', 'expense', 'transfer')),
  account_id uuid not null references public.accounts(id),
  transfer_account_id uuid references public.accounts(id),
  amount_minor bigint not null check (amount_minor > 0),
  currency_code text not null check (currency_code ~ '^[A-Z]{3}$'),
  category_name text not null check (length(trim(category_name)) between 1 and 80),
  description text check (description is null or length(description) <= 500),
  transaction_date date not null default current_date,
  created_by uuid not null references auth.users(id),
  created_at timestamptz not null default now(),
  constraint transactions_transfer_target_check check (
    (transaction_type = 'transfer' and transfer_account_id is not null and transfer_account_id <> account_id)
    or (transaction_type <> 'transfer' and transfer_account_id is null)
  )
);

create index if not exists transactions_household_date_idx on public.transactions(household_id, transaction_date desc);
create index if not exists transactions_account_idx on public.transactions(account_id);
create index if not exists transactions_transfer_account_idx on public.transactions(transfer_account_id);

create table if not exists public.budgets (
  id uuid primary key default gen_random_uuid(),
  household_id uuid not null references public.households(id) on delete cascade,
  category_name text not null check (length(trim(category_name)) between 1 and 80),
  currency_code text not null check (currency_code ~ '^[A-Z]{3}$'),
  limit_minor bigint not null check (limit_minor > 0),
  month_start date not null,
  created_by uuid not null references auth.users(id),
  created_at timestamptz not null default now(),
  constraint budgets_month_start_check check (extract(day from month_start) = 1),
  constraint budgets_unique_month_category unique (household_id, category_name, currency_code, month_start)
);

create table if not exists public.audit_events (
  id bigint generated always as identity primary key,
  household_id uuid not null references public.households(id) on delete cascade,
  actor_user_id uuid references auth.users(id),
  entity_table text not null,
  entity_id uuid,
  action text not null check (action in ('INSERT', 'UPDATE', 'DELETE')),
  occurred_at timestamptz not null default now()
);

create index if not exists audit_events_household_date_idx on public.audit_events(household_id, occurred_at desc);

-- ---------- Authorization helpers (SECURITY DEFINER prevents RLS recursion) ----------
create or replace function private.is_household_member(p_household_id uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.household_members hm
    where hm.household_id = p_household_id and hm.user_id = auth.uid()
  );
$$;

create or replace function private.has_household_role(p_household_id uuid, p_roles text[])
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.household_members hm
    where hm.household_id = p_household_id
      and hm.user_id = auth.uid()
      and hm.role = any(p_roles)
  );
$$;

create or replace function private.can_access_account(p_account_id uuid, p_household_id uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.accounts a
    where a.id = p_account_id
      and a.household_id = p_household_id
      and (
        (a.visibility = 'shared' and private.is_household_member(a.household_id))
        or (a.visibility = 'personal' and a.owner_user_id = auth.uid())
      )
  );
$$;

create or replace function private.can_write_household(p_household_id uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select private.has_household_role(p_household_id, array['owner', 'admin', 'member']);
$$;

-- ---------- Household creation and invitation RPCs ----------
create or replace function public.create_household(p_name text, p_base_currency text default 'INR')
returns uuid
language plpgsql security definer
set search_path = ''
as $$
declare
  v_household_id uuid;
begin
  if auth.uid() is null then
    raise exception 'Authentication required';
  end if;
  if length(trim(coalesce(p_name, ''))) < 2 or length(trim(p_name)) > 80 then
    raise exception 'Household name must be 2 to 80 characters';
  end if;
  if upper(coalesce(p_base_currency, '')) !~ '^[A-Z]{3}$' then
    raise exception 'Currency must be a 3-letter ISO currency code';
  end if;

  insert into public.households(name, base_currency, created_by)
  values (trim(p_name), upper(p_base_currency), auth.uid())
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
language plpgsql security definer
set search_path = ''
as $$
declare
  v_token text;
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  if not private.has_household_role(p_household_id, array['owner', 'admin']) then
    raise exception 'Only household owners and admins can invite members';
  end if;
  if lower(trim(coalesce(p_email, ''))) !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' then
    raise exception 'Enter a valid email address';
  end if;
  if p_role not in ('admin', 'member', 'viewer') then
    raise exception 'Invalid invitation role';
  end if;

  v_token := encode(extensions.gen_random_bytes(24), 'hex');
  insert into public.household_invitations(household_id, invite_email, invited_role, token_hash, invited_by)
  values (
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
language plpgsql security definer
set search_path = ''
as $$
declare
  v_invite public.household_invitations%rowtype;
  v_email text;
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  if length(coalesce(p_token, '')) < 32 then raise exception 'Invalid invitation code'; end if;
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

  insert into public.household_members(household_id, user_id, role)
  values (v_invite.household_id, auth.uid(), v_invite.invited_role)
  on conflict (household_id, user_id) do nothing;

  update public.household_invitations set accepted_at = now() where id = v_invite.id;
  return v_invite.household_id;
end;
$$;

-- Keep transaction records internally consistent and prevent cross-household or cross-currency transfers.
create or replace function public.validate_transaction_accounts()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
declare
  v_source public.accounts%rowtype;
  v_target public.accounts%rowtype;
begin
  select * into v_source from public.accounts where id = new.account_id;
  if not found or v_source.household_id <> new.household_id or v_source.currency_code <> new.currency_code then
    raise exception 'Source account, household and currency must match the transaction';
  end if;
  if new.transaction_type = 'transfer' then
    select * into v_target from public.accounts where id = new.transfer_account_id;
    if not found or v_target.household_id <> new.household_id or v_target.currency_code <> new.currency_code then
      raise exception 'Transfers must use accounts in the same household and currency';
    end if;
    if v_source.visibility <> v_target.visibility
      or (v_source.visibility = 'personal' and v_source.owner_user_id <> v_target.owner_user_id) then
      raise exception 'Transfers must stay within shared accounts or the same persons personal accounts';
    end if;
  end if;
  return new;
end;
$$;

create trigger transactions_validate_accounts
before insert on public.transactions
for each row execute function public.validate_transaction_accounts();

-- Audit financial changes. Audit rows are not directly writable by client users.
create or replace function public.write_financial_audit_event()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
declare
  v_row jsonb;
begin
  if tg_op = 'DELETE' then v_row := to_jsonb(old); else v_row := to_jsonb(new); end if;
  insert into public.audit_events(household_id, actor_user_id, entity_table, entity_id, action)
  values ((v_row->>'household_id')::uuid, auth.uid(), tg_table_name, (v_row->>'id')::uuid, tg_op);
  if tg_op = 'DELETE' then return old; else return new; end if;
end;
$$;

create trigger accounts_audit_event after insert or update or delete on public.accounts
for each row execute function public.write_financial_audit_event();
create trigger transactions_audit_event after insert or update or delete on public.transactions
for each row execute function public.write_financial_audit_event();

-- Create a profile row automatically when a Supabase Auth user is created.
create or replace function public.handle_new_auth_user()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  insert into public.profiles(id, display_name)
  values (new.id, coalesce(new.raw_user_meta_data->>'full_name', split_part(new.email, '@', 1)))
  on conflict (id) do nothing;
  return new;
end;
$$;

create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_auth_user();

-- ---------- Row Level Security ----------
alter table public.profiles enable row level security;
alter table public.households enable row level security;
alter table public.household_members enable row level security;
alter table public.household_invitations enable row level security;
alter table public.accounts enable row level security;
alter table public.transactions enable row level security;
alter table public.budgets enable row level security;
alter table public.audit_events enable row level security;

create policy "profiles_select_self" on public.profiles
for select to authenticated using (id = auth.uid());
create policy "profiles_update_self" on public.profiles
for update to authenticated using (id = auth.uid()) with check (id = auth.uid());

create policy "households_select_member" on public.households
for select to authenticated using (private.is_household_member(id));
create policy "households_update_admin" on public.households
for update to authenticated using (private.has_household_role(id, array['owner', 'admin']))
with check (private.has_household_role(id, array['owner', 'admin']));

create policy "household_members_select_household" on public.household_members
for select to authenticated using (user_id = auth.uid() or private.is_household_member(household_id));

-- Invitation rows are deliberately inaccessible to direct client queries.
-- Create/accept invitations only through the SECURITY DEFINER RPCs above.

create policy "accounts_select_authorized" on public.accounts
for select to authenticated using (private.can_access_account(id, household_id));
create policy "accounts_insert_authorized" on public.accounts
for insert to authenticated with check (
  private.can_write_household(household_id)
  and (
    (visibility = 'personal' and owner_user_id = auth.uid())
    or (visibility = 'shared' and owner_user_id is null and private.has_household_role(household_id, array['owner', 'admin']))
  )
);
create policy "accounts_update_personal_or_admin" on public.accounts
for update to authenticated using (
  (visibility = 'personal' and owner_user_id = auth.uid())
  or (visibility = 'shared' and private.has_household_role(household_id, array['owner', 'admin']))
) with check (
  (visibility = 'personal' and owner_user_id = auth.uid())
  or (visibility = 'shared' and owner_user_id is null and private.has_household_role(household_id, array['owner', 'admin']))
);
create policy "accounts_delete_personal_or_admin" on public.accounts
for delete to authenticated using (
  (visibility = 'personal' and owner_user_id = auth.uid())
  or (visibility = 'shared' and private.has_household_role(household_id, array['owner', 'admin']))
);

create policy "transactions_select_authorized" on public.transactions
for select to authenticated using (
  private.can_access_account(account_id, household_id)
  and (transfer_account_id is null or private.can_access_account(transfer_account_id, household_id))
);
create policy "transactions_insert_authorized" on public.transactions
for insert to authenticated with check (
  created_by = auth.uid()
  and private.can_write_household(household_id)
  and private.can_access_account(account_id, household_id)
  and (transfer_account_id is null or private.can_access_account(transfer_account_id, household_id))
);
-- Financial transactions are append-only from the client in this MVP.
-- Future corrections should use a reversing transaction rather than deleting history.

create policy "budgets_select_member" on public.budgets
for select to authenticated using (private.is_household_member(household_id));
create policy "budgets_insert_writer" on public.budgets
for insert to authenticated with check (created_by = auth.uid() and private.can_write_household(household_id));
create policy "budgets_update_writer" on public.budgets
for update to authenticated using (private.can_write_household(household_id))
with check (private.can_write_household(household_id));
create policy "budgets_delete_admin" on public.budgets
for delete to authenticated using (private.has_household_role(household_id, array['owner', 'admin']));

create policy "audit_events_select_admin_or_actor" on public.audit_events
for select to authenticated using (
  actor_user_id = auth.uid()
  or private.has_household_role(household_id, array['owner', 'admin'])
);

-- Keep helper/trigger functions out of the exposed RPC surface.
revoke all on function private.is_household_member(uuid) from public, anon;
revoke all on function private.has_household_role(uuid, text[]) from public, anon;
revoke all on function private.can_access_account(uuid, uuid) from public, anon;
revoke all on function private.can_write_household(uuid) from public, anon;
grant execute on function private.is_household_member(uuid) to authenticated;
grant execute on function private.has_household_role(uuid, text[]) to authenticated;
grant execute on function private.can_access_account(uuid, uuid) to authenticated;
grant execute on function private.can_write_household(uuid) to authenticated;
revoke all on function public.validate_transaction_accounts() from public, anon, authenticated;
revoke all on function public.write_financial_audit_event() from public, anon, authenticated;
revoke all on function public.handle_new_auth_user() from public, anon, authenticated;

-- Remove default API grants from unauthenticated/public roles; grants and RLS work together.
revoke all on public.profiles, public.households, public.household_members,
  public.household_invitations, public.accounts, public.transactions,
  public.budgets, public.audit_events from public, anon;

-- Explicitly limit RPC execution to authenticated users.
revoke all on function public.create_household(text, text) from public, anon;
revoke all on function public.create_household_invite(uuid, text, text) from public, anon;
revoke all on function public.accept_household_invite(text) from public, anon;
grant execute on function public.create_household(text, text) to authenticated;
grant execute on function public.create_household_invite(uuid, text, text) to authenticated;
grant execute on function public.accept_household_invite(text) to authenticated;

-- No anonymous policies are defined. Authenticated access is filtered by RLS.

-- Read-only balance projection. Transfers reduce the source and increase the target account.
-- security_invoker keeps the calling user's accounts/transactions RLS in effect.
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
  a.opening_balance_minor + coalesce(sum(m.amount_delta_minor), 0)::bigint as current_balance_minor
from public.accounts a
left join (
  select
    t.account_id as account_id,
    case when t.transaction_type = 'income' then t.amount_minor else -t.amount_minor end as amount_delta_minor
  from public.transactions t
  where t.transaction_type in ('income', 'expense')
  union all
  select t.transfer_account_id as account_id, t.amount_minor as amount_delta_minor
  from public.transactions t
  where t.transaction_type = 'transfer'
  union all
  select t.account_id as account_id, -t.amount_minor as amount_delta_minor
  from public.transactions t
  where t.transaction_type = 'transfer'
) m on m.account_id = a.id
group by a.id;

revoke all on public.account_balances from public, anon;

-- Explicit grants for the Supabase authenticated API role. RLS remains the data boundary.
grant select on public.profiles to authenticated;
grant update (display_name, updated_at) on public.profiles to authenticated;
grant select on public.households to authenticated;
grant update (name, base_currency, updated_at) on public.households to authenticated;
grant select on public.household_members to authenticated;
grant select, insert, update, delete on public.accounts to authenticated;
grant select, insert on public.transactions to authenticated;
grant select, insert, update, delete on public.budgets to authenticated;
grant select on public.audit_events to authenticated;
grant select on public.account_balances to authenticated;
