-- ---------------------------------------------------------------------------
-- Does the faster rule show exactly the same transactions as the current one?
--
-- For every person who has signed in, this counts the transactions visible
-- under the rule in force today and under the proposed faster rule, and times
-- both. Nothing is changed: it only reads.
--
-- Run it before the migration. Every row must say 'same'. If any row says
-- 'DIFFERENT', do not run the migration — send me the output.
-- ---------------------------------------------------------------------------

create temp table if not exists visibility_result (
  person text,
  visible_now bigint,
  visible_with_new_rule bigint,
  verdict text,
  ms_now numeric,
  ms_new numeric
);

truncate visibility_result;

do $$
declare
  r record;
  c_now bigint;
  c_new bigint;
  t0 timestamptz;
  ms_now numeric;
  ms_new numeric;
begin
  for r in
    select u.id, coalesce(u.email, u.id::text) as label
    from auth.users u
    order by u.created_at
  loop
    perform set_config(
      'request.jwt.claims',
      json_build_object('sub', r.id, 'role', 'authenticated')::text,
      true);

    -- The rule in force today: checked once for every transaction row.
    t0 := clock_timestamp();
    select count(*) into c_now
    from public.transactions t
    where private.can_access_account(t.account_id, t.household_id)
      and (t.transfer_account_id is null
           or private.can_access_account(t.transfer_account_id, t.household_id));
    ms_now := round(extract(epoch from clock_timestamp() - t0) * 1000, 1);

    -- The proposed rule: the visible accounts are worked out once, then the
    -- rows are matched against that set.
    t0 := clock_timestamp();
    with visible as (
      select a.id as account_id, a.household_id
      from public.accounts a
      join public.households h on h.id = a.household_id
      where private.is_household_member(a.household_id)
        and (
          (a.visibility = 'shared' and h.workspace_type = 'family')
          or (
            a.visibility = 'personal'
            and h.workspace_type = 'personal'
            and h.personal_owner_user_id = (select auth.uid())
            and a.owner_user_id = (select auth.uid())
          )
        )
    )
    select count(*) into c_new
    from public.transactions t
    where (t.account_id, t.household_id) in (select * from visible)
      and (t.transfer_account_id is null
           or (t.transfer_account_id, t.household_id) in (select * from visible));
    ms_new := round(extract(epoch from clock_timestamp() - t0) * 1000, 1);

    insert into visibility_result
    values (r.label, c_now, c_new,
            case when c_now = c_new then 'same' else 'DIFFERENT' end,
            ms_now, ms_new);
  end loop;
end $$;

select * from visibility_result order by person;
