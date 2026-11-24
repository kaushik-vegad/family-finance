-- Read-only summary of the local Supabase data after migration 0008.
select 'Auth users' as item, count(*)::bigint as row_count from auth.users
union all select 'Personal workspaces', count(*)::bigint from public.households where workspace_type = 'personal'
union all select 'Family workspaces', count(*)::bigint from public.households where workspace_type = 'family'
union all select 'Membership rows', count(*)::bigint from public.household_members
union all select 'Personal accounts', count(*)::bigint from public.accounts where visibility = 'personal'
union all select 'Shared accounts', count(*)::bigint from public.accounts where visibility = 'shared'
union all select 'Transactions', count(*)::bigint from public.transactions
union all select 'Budgets', count(*)::bigint from public.budgets
union all select 'Personal budgets', count(*)::bigint from public.budgets where plan_scope = 'personal'
union all select 'Family budgets', count(*)::bigint from public.budgets where plan_scope = 'family'
union all select 'Savings goals', count(*)::bigint from public.savings_goals
union all select 'Personal savings goals', count(*)::bigint from public.savings_goals where plan_scope = 'personal'
union all select 'Family savings goals', count(*)::bigint from public.savings_goals where plan_scope = 'family'
union all select 'Goal milestones', count(*)::bigint from public.goal_milestones
union all select 'Goal contributions', count(*)::bigint from public.goal_contributions
union all select 'FIRE plans', count(*)::bigint from public.fire_plans
union all select 'Personal FIRE plans', count(*)::bigint from public.fire_plans where plan_scope = 'personal'
union all select 'Family FIRE plans', count(*)::bigint from public.fire_plans where plan_scope = 'family'
order by item;
