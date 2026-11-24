# Family Finance workspace patch v2

This patch supersedes the matching files from the first workspace patch.

Files:
- `supabase/migrations/0008_personal_workspace_security.sql`
- `frontend/app/lib/screens/budget_screen.dart`
- `frontend/app/lib/screens/dashboard_screen.dart`

Corrections included:
- Personal budgets and FIRE plans have owner-wide uniqueness across workspaces, preventing duplicate-key failures when personal plans move on Family Workspace member removal.
- The FIRE insert grant explicitly includes `annual_investment_step_up_percent`.
- Personal-scope budget spend is calculated from the user's Personal Workspace transactions, even when the plan is stored in a Family Workspace. Family-scope budgets continue using Family Workspace transactions.
- The dashboard passes the user's Personal Workspace ID into BudgetScreen.

Do not apply migration 0008 to hosted Supabase. It must be tested locally first.
