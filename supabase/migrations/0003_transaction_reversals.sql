begin;

-- 1. Add reversal metadata.
alter table public.transactions
  add column if not exists reversal_of_id uuid,
  add column if not exists reversal_reason text;

-- 2. Ensure every original transaction can be reversed only once.
do $$
begin
  if not exists (
    select 1
    from pg_constraint
    where conname = 'transactions_reversal_of_fkey'
      and conrelid = 'public.transactions'::regclass
  ) then
    alter table public.transactions
      add constraint transactions_reversal_of_fkey
      foreign key (reversal_of_id)
      references public.transactions(id)
      on delete restrict;
  end if;

  if not exists (
    select 1
    from pg_constraint
    where conname = 'transactions_reversal_fields_check'
      and conrelid = 'public.transactions'::regclass
  ) then
    alter table public.transactions
      add constraint transactions_reversal_fields_check
      check (
        (
          reversal_of_id is null
          and reversal_reason is null
        )
        or
        (
          reversal_of_id is not null
          and reversal_reason is not null
          and length(trim(reversal_reason)) between 5 and 500
          and reversal_of_id <> id
        )
      );
  end if;
end
$$;

create unique index if not exists
  transactions_one_reversal_per_original_idx
  on public.transactions(reversal_of_id)
  where reversal_of_id is not null;

-- 3. Secure reversal operation.
create or replace function public.reverse_transaction(
  p_transaction_id uuid,
  p_reason text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_original public.transactions%rowtype;
  v_reversal_type text;
  v_reversal_account_id uuid;
  v_reversal_target_id uuid;
  v_reversal_id uuid;
  v_reason text;
begin
  if auth.uid() is null then
    raise exception 'Authentication required'
      using errcode = '42501';
  end if;

  v_reason := trim(coalesce(p_reason, ''));

  if length(v_reason) < 5 or length(v_reason) > 500 then
    raise exception 'Reversal reason must be between 5 and 500 characters'
      using errcode = '22023';
  end if;

  -- Lock the original to prevent simultaneous duplicate reversals.
  select *
  into v_original
  from public.transactions
  where id = p_transaction_id
  for update;

  if not found then
    raise exception 'Transaction not found';
  end if;

  -- Only household writers may reverse transactions.
  if not private.has_household_role(
    v_original.household_id,
    array['owner', 'admin', 'member']::text[]
  ) then
    raise exception 'You do not have permission to reverse this transaction'
      using errcode = '42501';
  end if;

  -- The user must have access to the original account.
  if not private.can_access_account(
    v_original.account_id,
    v_original.household_id
  ) then
    raise exception 'You cannot access this transaction account'
      using errcode = '42501';
  end if;

  -- Both sides of a transfer must be accessible.
  if v_original.transfer_account_id is not null
     and not private.can_access_account(
       v_original.transfer_account_id,
       v_original.household_id
     ) then
    raise exception 'You cannot access the transfer destination'
      using errcode = '42501';
  end if;

  -- A reversal cannot itself be reversed.
  if v_original.reversal_of_id is not null then
    raise exception 'A reversal transaction cannot be reversed';
  end if;

  -- Prevent multiple reversals of the same transaction.
  if exists (
    select 1
    from public.transactions
    where reversal_of_id = p_transaction_id
  ) then
    raise exception 'This transaction has already been reversed';
  end if;

  -- Calculate the opposite transaction.
  if v_original.transaction_type = 'income' then
    v_reversal_type := 'expense';
    v_reversal_account_id := v_original.account_id;
    v_reversal_target_id := null;

  elsif v_original.transaction_type = 'expense' then
    v_reversal_type := 'income';
    v_reversal_account_id := v_original.account_id;
    v_reversal_target_id := null;

  elsif v_original.transaction_type = 'transfer' then
    v_reversal_type := 'transfer';
    v_reversal_account_id := v_original.transfer_account_id;
    v_reversal_target_id := v_original.account_id;

  else
    raise exception 'Unsupported transaction type';
  end if;

  -- Create the compensating transaction.
  insert into public.transactions (
    household_id,
    transaction_type,
    account_id,
    transfer_account_id,
    amount_minor,
    currency_code,
    category_name,
    description,
    transaction_date,
    created_by,
    reversal_of_id,
    reversal_reason
  )
  values (
    v_original.household_id,
    v_reversal_type,
    v_reversal_account_id,
    v_reversal_target_id,
    v_original.amount_minor,
    v_original.currency_code,
    v_original.category_name,
    left(
      'Reversal of transaction ' || p_transaction_id::text
      || ': ' || v_reason,
      500
    ),
    current_date,
    auth.uid(),
    v_original.id,
    v_reason
  )
  returning id into v_reversal_id;

  return v_reversal_id;
end;
$$;

-- 4. Do not allow clients to forge reversal metadata.
-- Normal transaction inserts retain their existing fields.
revoke insert on public.transactions from authenticated;

grant insert (
  household_id,
  transaction_type,
  account_id,
  transfer_account_id,
  amount_minor,
  currency_code,
  category_name,
  description,
  transaction_date,
  created_by
)
on public.transactions to authenticated;

-- Only authenticated users can call the reversal function.
revoke all on function public.reverse_transaction(uuid, text)
  from public, anon, authenticated;

grant execute on function public.reverse_transaction(uuid, text)
  to authenticated;

commit;
