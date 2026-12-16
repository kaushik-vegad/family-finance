-- ---------------------------------------------------------------------------
-- Why is loading slow?
--
-- Times each query the dashboard runs, twice: once as the owner (security
-- rules bypassed) and once as your signed-in user (security rules applied).
-- If the second column is much bigger than the first, the time is going into
-- the row-level security rules, not the data.
--
-- Read-only: it counts rows and writes nothing to your data.
-- Run the whole file in the Supabase SQL Editor and paste the result table.
-- ---------------------------------------------------------------------------

create temp table if not exists perf_result (
  step text,
  ms_without_rules numeric,
  ms_as_you numeric,
  rows_counted bigint
);

truncate perf_result;

do $$
declare
  v_user uuid;
  v_household uuid;
  v_templates text[] := array[
    '1. membership|select count(*) from public.household_members where household_id = :hid',
    '2. account_balances (the view)|select count(*) from public.account_balances where household_id = :hid',
    '3. credit card details|select count(*) from public.credit_card_details where household_id = :hid',
    '4. latest 100 transactions|select count(*) from (select id from public.transactions where household_id = :hid order by transaction_date desc limit 100) q',
    '5. this month|select count(*) from public.transactions where household_id = :hid and transaction_date >= date_trunc(''month'', current_date)',
    '6. reversals|select count(*) from public.transactions where household_id = :hid and reversal_of_id is not null',
    '7. accounts (no view)|select count(*) from public.accounts where household_id = :hid',
    '8. every transaction|select count(*) from public.transactions where household_id = :hid'
  ];
  v_entry text;
  v_name text;
  v_sql text;
  v_owner_ms numeric[] := '{}';
  v_auth_ms numeric[] := '{}';
  v_rows bigint[] := '{}';
  v_names text[] := '{}';
  t0 timestamptz;
  n bigint;
  i int;
begin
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

  -- Pass one: as the owner, so nothing is checked row by row.
  foreach v_entry in array v_templates loop
    v_name := split_part(v_entry, '|', 1);
    v_sql := replace(split_part(v_entry, '|', 2), ':hid', quote_literal(v_household));
    t0 := clock_timestamp();
    execute v_sql into n;
    v_names := v_names || v_name;
    v_owner_ms := v_owner_ms
      || round(extract(epoch from clock_timestamp() - t0) * 1000, 1);
    v_rows := v_rows || n;
  end loop;

  -- Pass two: as you, signed in, with every rule applied.
  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', v_user, 'role', 'authenticated')::text,
    true);
  set local role authenticated;

  foreach v_entry in array v_templates loop
    v_sql := replace(split_part(v_entry, '|', 2), ':hid', quote_literal(v_household));
    t0 := clock_timestamp();
    execute v_sql into n;
    v_auth_ms := v_auth_ms
      || round(extract(epoch from clock_timestamp() - t0) * 1000, 1);
  end loop;

  reset role;

  for i in 1 .. array_length(v_names, 1) loop
    insert into perf_result
    values (v_names[i], v_owner_ms[i], v_auth_ms[i], v_rows[i]);
  end loop;
end $$;

select * from perf_result order by step;
