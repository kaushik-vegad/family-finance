-- ---------------------------------------------------------------------------
-- Why is loading slow? Times the queries the dashboard runs, as your own user,
-- with your row-level security rules applied.
--
-- Read-only: it selects and counts, and writes nothing to your data.
-- Run the whole file in the Supabase SQL Editor and paste the result table.
-- ---------------------------------------------------------------------------

create temp table if not exists perf_result (
  step text,
  milliseconds numeric,
  rows_returned bigint
) on commit drop;

do $$
declare
  v_user uuid;
  v_household uuid;
  t0 timestamptz;
  n bigint;
begin
  -- Whoever signed in most recently, and the household they belong to.
  select u.id into v_user
  from auth.users u
  order by u.last_sign_in_at desc nulls last, u.created_at desc
  limit 1;

  select m.household_id into v_household
  from public.household_members m
  where m.user_id = v_user
  order by m.created_at
  limit 1;

  if v_user is null or v_household is null then
    raise exception 'No user or household found to test with.';
  end if;

  -- Become that signed-in user, so the security rules apply exactly as they
  -- do from the app.
  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', v_user, 'role', 'authenticated')::text,
    true);
  set local role authenticated;

  t0 := clock_timestamp();
  select count(*) into n from public.household_members
   where household_id = v_household and user_id = v_user;
  insert into perf_result values ('1. membership',
    round(extract(epoch from clock_timestamp() - t0) * 1000, 1), n);

  t0 := clock_timestamp();
  select count(*) into n from public.account_balances
   where household_id = v_household;
  insert into perf_result values ('2. account_balances (the view)',
    round(extract(epoch from clock_timestamp() - t0) * 1000, 1), n);

  t0 := clock_timestamp();
  select count(*) into n from public.credit_card_details
   where household_id = v_household;
  insert into perf_result values ('3. credit card details',
    round(extract(epoch from clock_timestamp() - t0) * 1000, 1), n);

  t0 := clock_timestamp();
  select count(*) into n from (
    select id from public.transactions
     where household_id = v_household
     order by transaction_date desc
     limit 100) q;
  insert into perf_result values ('4. latest 100 transactions',
    round(extract(epoch from clock_timestamp() - t0) * 1000, 1), n);

  t0 := clock_timestamp();
  select count(*) into n from public.transactions
   where household_id = v_household
     and transaction_date >= date_trunc('month', current_date);
  insert into perf_result values ('5. this month''s transactions',
    round(extract(epoch from clock_timestamp() - t0) * 1000, 1), n);

  t0 := clock_timestamp();
  select count(*) into n from public.transactions
   where household_id = v_household and reversal_of_id is not null;
  insert into perf_result values ('6. reversals',
    round(extract(epoch from clock_timestamp() - t0) * 1000, 1), n);

  t0 := clock_timestamp();
  select count(*) into n from public.accounts where household_id = v_household;
  insert into perf_result values ('7. accounts (no view)',
    round(extract(epoch from clock_timestamp() - t0) * 1000, 1), n);

  t0 := clock_timestamp();
  select count(*) into n from public.transactions
   where household_id = v_household;
  insert into perf_result values ('8. every transaction',
    round(extract(epoch from clock_timestamp() - t0) * 1000, 1), n);

  reset role;
end $$;

select * from perf_result order by step;
