-- ---------------------------------------------------------------------------
-- Make reading transactions fast, without changing who can read what.
--
-- The rule in force until now asks, for every single transaction row, whether
-- you may see its account. Each of those questions looks up the account, the
-- household and your membership, and reads your sign-in token. The balances
-- view reads the transactions table three times, so a few hundred rows turn
-- into a few thousand of those questions, and it gets slower as the ledger
-- grows.
--
-- The new rule works out the set of accounts you may see once, and then
-- matches rows against that set. The accounts it returns are exactly those
-- the old check allowed, so the same rows are visible as before: see
-- tools/visibility_before_after.sql, which compares the two on real data.
--
-- Additive and reversible: it adds one function and replaces one SELECT
-- policy. Nothing is deleted, and no other policy is touched.
-- ---------------------------------------------------------------------------

-- The accounts you may see, with the household each belongs to. Matches
-- private.can_access_account, including the personal-workspace rules.
create or replace function private.visible_accounts()
returns table (account_id uuid, household_id uuid)
language sql
stable
security definer
set search_path = ''
as $$
  select a.id, a.household_id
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
    );
$$;

grant execute on function private.visible_accounts() to authenticated;

drop policy if exists "transactions_select_authorized" on public.transactions;

create policy "transactions_select_authorized" on public.transactions
for select to authenticated using (
  (account_id, household_id) in (select * from private.visible_accounts())
  and (
    transfer_account_id is null
    or (transfer_account_id, household_id)
         in (select * from private.visible_accounts())
  )
);

-- Note on inserting: this rule reads the accounts table, never the
-- transactions table, so a row being inserted with RETURNING is still
-- visible to its own check. That was the trap that once blocked creating an
-- account, and it is avoided here on purpose.
