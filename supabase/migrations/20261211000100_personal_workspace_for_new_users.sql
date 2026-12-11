-- ---------------------------------------------------------------------------
-- Give every new sign-up a Personal Workspace.
--
-- Migration 0008 created one Personal Workspace per user, but only for the
-- users that existed when it ran. Anyone signing up afterwards had none, so
-- their only workspace was a Family one, where a personal account is refused
-- by accounts_insert_authorized ("new row violates row-level security
-- policy for table accounts").
--
-- Additive only: adds a function and a trigger, and backfills users who are
-- missing a Personal Workspace. No existing row is changed or removed.
-- ---------------------------------------------------------------------------

create or replace function private.create_personal_workspace(p_user_id uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_household_id uuid;
begin
  if p_user_id is null then
    return null;
  end if;

  select h.id into v_household_id
  from public.households h
  where h.workspace_type = 'personal'
    and h.personal_owner_user_id = p_user_id
  limit 1;

  if v_household_id is not null then
    return v_household_id;
  end if;

  insert into public.households (
    name, base_currency, created_by, workspace_type, personal_owner_user_id
  )
  values ('Personal Workspace', 'INR', p_user_id, 'personal', p_user_id)
  returning id into v_household_id;

  insert into public.household_members (household_id, user_id, role)
  values (v_household_id, p_user_id, 'owner')
  on conflict (household_id, user_id) do update set role = 'owner';

  return v_household_id;
end;
$$;

revoke all on function private.create_personal_workspace(uuid)
  from public, anon, authenticated;

-- Runs with the profile trigger, on every new Auth user.
create or replace function public.handle_new_auth_user_workspace()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform private.create_personal_workspace(new.id);
  return new;
end;
$$;

drop trigger if exists on_auth_user_created_workspace on auth.users;
create trigger on_auth_user_created_workspace
  after insert on auth.users
  for each row execute function public.handle_new_auth_user_workspace();

-- Anyone who signed up after migration 0008 and has no Personal Workspace.
do $$
declare
  v_user record;
  v_count int := 0;
begin
  for v_user in
    select u.id
    from auth.users u
    where not exists (
      select 1 from public.households h
      where h.workspace_type = 'personal'
        and h.personal_owner_user_id = u.id
    )
  loop
    perform private.create_personal_workspace(v_user.id);
    v_count := v_count + 1;
  end loop;
  raise notice 'Personal Workspaces created for % user(s).', v_count;
end;
$$;
