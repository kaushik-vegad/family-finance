-- ---------------------------------------------------------------------------
-- Let the app read back an account it has just created.
--
-- accounts_select_authorized used private.can_access_account(id, household_id),
-- which looks the account up in public.accounts. When PostgREST inserts with
-- RETURNING (the app's .select('id') after an insert), PostgreSQL applies the
-- SELECT policy to the new row, but that row is not yet visible to a query
-- inside a function, so the lookup found nothing and the insert was refused
-- with "new row violates row-level security policy for table accounts".
--
-- The replacement checks the same conditions using the row's own columns, so
-- it works both for existing rows and for a row being inserted. The rules are
-- unchanged: shared accounts in a Family Workspace are visible to members;
-- personal accounts only to the owner of that Personal Workspace.
--
-- can_access_account stays as it is: other tables (transactions, audit and
-- change history) use it to check an account that already exists.
-- ---------------------------------------------------------------------------

create or replace function private.account_row_visible(
  p_household_id uuid,
  p_visibility text,
  p_owner_user_id uuid
)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select private.is_household_member(p_household_id)
    and exists (
      select 1
      from public.households h
      where h.id = p_household_id
        and (
          (p_visibility = 'shared' and h.workspace_type = 'family')
          or
          (
            p_visibility = 'personal'
            and h.workspace_type = 'personal'
            and h.personal_owner_user_id = auth.uid()
            and p_owner_user_id = auth.uid()
          )
        )
    );
$$;

revoke all on function private.account_row_visible(uuid, text, uuid)
  from public, anon;
grant execute on function private.account_row_visible(uuid, text, uuid)
  to authenticated;

drop policy if exists "accounts_select_authorized" on public.accounts;
create policy "accounts_select_authorized" on public.accounts
for select to authenticated
using (private.account_row_visible(household_id, visibility, owner_user_id));
