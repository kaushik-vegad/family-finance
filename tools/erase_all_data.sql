-- ---------------------------------------------------------------------------
-- Family Finance · erase EVERYTHING
--
-- Removes every row of app data AND every login account. The tables, policies
-- and functions stay, so the app works exactly as before: you sign up again
-- and start with an empty workspace.
--
-- THIS CANNOT BE UNDONE. There is no recycle bin in Postgres.
--
-- To run it: Supabase dashboard -> SQL Editor -> paste -> change the confirm
-- line below -> Run.
-- ---------------------------------------------------------------------------

do $$
declare
  -- Safety catch. Change 'no' to: ERASE EVERYTHING
  confirm text := 'no';
begin
  if confirm <> 'ERASE EVERYTHING' then
    raise exception
      'Nothing was deleted. Edit the confirm line at the top of the script.';
  end if;

  -- All app data. CASCADE follows the foreign keys, so order does not matter.
  truncate table
    public.account_change_history,
    public.accounts,
    public.audit_events,
    public.budgets,
    public.categories,
    public.category_rules,
    public.credit_card_details,
    public.credit_card_statement_payments,
    public.credit_card_statements,
    public.fire_plans,
    public.goal_contributions,
    public.goal_milestones,
    public.household_invitations,
    public.household_members,
    public.households,
    public.income_plans,
    public.investment_details,
    public.investment_valuations,
    public.loan_details,
    public.profiles,
    public.recurring_transaction_runs,
    public.recurring_transactions,
    public.savings_goals,
    public.statement_imports,
    public.transactions
  restart identity cascade;

  -- Login accounts, including yours. Sessions and identities go with them.
  delete from auth.users;

  raise notice 'Everything erased. Sign up again in the app to start over.';
end $$;

-- Exchange rates are reference data, not yours: they are left alone. To clear
-- them too, run this on its own:
--     truncate table public.fx_rates;

-- Check it is empty (every count should be 0):
select 'transactions' as table_name, count(*) from public.transactions
union all select 'accounts', count(*) from public.accounts
union all select 'households', count(*) from public.households
union all select 'categories', count(*) from public.categories
union all select 'budgets', count(*) from public.budgets
union all select 'savings_goals', count(*) from public.savings_goals
union all select 'recurring_transactions', count(*) from public.recurring_transactions
union all select 'auth users', count(*) from auth.users
order by 1;
