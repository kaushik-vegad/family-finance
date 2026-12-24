# Family Finance — workspace implementation patch

This patch replaces the six Dart files supplied for review and includes the revised `0008_personal_workspace_security.sql` migration.

## Included files

- `frontend/app/lib/app.dart`
- `frontend/app/lib/screens/household_setup_screen.dart`
- `frontend/app/lib/screens/dashboard_screen.dart`
- `frontend/app/lib/screens/budget_screen.dart`
- `frontend/app/lib/screens/goals_screen.dart`
- `frontend/app/lib/screens/fire_planning_screen.dart`
- `supabase/migrations/0008_personal_workspace_security.sql`

## Implemented in the Flutter screens

- Load and list all workspaces the signed-in user belongs to.
- Default the dashboard to the user's Personal Workspace.
- Switch between Personal and Family Workspaces.
- Create a new Family Workspace without converting the Personal Workspace.
- Join an existing Family Workspace with the Join button shown to the invited email address.
- Show Family invitation and member-management actions only in a Family Workspace for owners/admins.
- Present Personal accounts only inside the Personal Workspace; Family accounts are shared accounts.
- Allow a new budget, savings goal or FIRE plan in a Family Workspace to be marked Personal or Family.
- Show the selected plan scope separately and keep the existing scope when editing a plan.
- Allow an owner to delete their own Personal budgets/goals/milestones even when they are a regular Family member; Family-plan deletion remains restricted to Family owners/admins.

## Important: migration has not been executed

The SQL migration is a working candidate for local validation, not a hosted deployment instruction. Do not run it against hosted Supabase yet. The database migration must first be tested against your local Supabase project and checked against the existing baseline counts and RLS behaviour.

## Apply the Dart files in Codespaces

From `/workspaces/family-finance`, extract this ZIP so the paths above overwrite the matching project files. Keep a backup or Git checkpoint of the current files before replacing them.

Then run:

```bash
cd /workspaces/family-finance/frontend/app
dart format lib/app.dart lib/screens/household_setup_screen.dart lib/screens/dashboard_screen.dart lib/screens/budget_screen.dart lib/screens/goals_screen.dart lib/screens/fire_planning_screen.dart
flutter analyze
flutter test
```

Do not skip or ignore analyzer errors. Share the complete output if any errors appear; the files in this patch have not been compiled in your Codespaces environment.

## Next database test

After the Flutter formatting/analyzer check, inspect local migration state first:

```bash
cd /workspaces/family-finance
supabase status
supabase migration list --local
```

Do not use `supabase db reset` for this step because it can erase local test data. We will decide the safest local apply command from the migration-list output. Never use `supabase db push` for the hosted project as part of this test.

## Local behaviour checks after the migration is applied successfully

1. Sign in as five separate test users. Each must have exactly one Personal Workspace and an independent owner membership.
2. Add a Personal account and transaction for each user. They must be visible only in that user's Personal Workspace.
3. User 1 creates a new Family Workspace and invites users 2–5. All five must see both their own Personal Workspace and the Family Workspace in the selector.
4. Confirm invitations cannot be generated from a Personal Workspace (the database RPC must reject it even if called outside the UI).
5. In the Family Workspace, create both Family and Personal budgets, goals and FIRE plans. A member must see their own Personal plans and Family plans, but not another member's Personal plans.
6. Remove one member from the Family Workspace. Their Personal accounts, transactions, Personal plans, goal milestones, contributions and related audit history must appear in their Personal Workspace; Family plans and shared accounts/transactions must remain with the Family. The removed user must no longer be able to read Family Workspace data.
7. Confirm the last Family owner cannot be removed, admins cannot remove owners/admins, viewers cannot write, and ordinary members cannot create/delete shared accounts.
