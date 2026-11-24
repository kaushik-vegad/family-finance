# Family Finance — Architecture

## 1. Project Overview

Family Finance is a personal finance application built with Flutter and Supabase.

Current priority:
- Personal Finance features first.
- Family Finance features remain available but are on hold for new development.
- Preserve existing Family workspace data, functionality and security.

## 2. Technology Stack

- Frontend: Flutter (Android and Web)
- Backend/database: Supabase and PostgreSQL
- Authentication: Supabase Auth
- Authorization: PostgreSQL Row Level Security (RLS)
- Server-side functions: Supabase Edge Functions
- Repository: GitHub
- Development environment: GitHub Codespaces

## 3. Repository Structure

```text
family-finance/
├── frontend/app/          # Flutter application
├── supabase/              # Migrations, functions and configuration
├── backend/               # Reserved for future custom APIs
├── infrastructure/        # Deployment configuration
├── docs/                  # Project documentation
└── .github/workflows/      # CI/CD workflows
```

## 4. Workspace Architecture

Personal and Family workspaces use the existing households and household_members architecture.

- workspace_type distinguishes Personal and Family workspaces.
- personal_owner_user_id identifies the Personal workspace owner.
- household_members stores workspace membership and roles.
- Personal records must remain isolated from other users.
- Family records follow membership and role permissions.

Do not remove or redesign existing Family workspace tables as part of Personal Finance development.

## 5. Frontend Architecture

Flutter source code is located in:

`frontend/app/lib/`

Existing screens include:
- Dashboard
- Transactions
- Budgets
- Savings goals
- FIRE planning
- Reports
- Cash flow
- Balance sheet
- Yearly trends
- Settings
- Login and workspace setup

The Accounts interface already exists inside `dashboard_screen.dart`.
Do not create a duplicate Accounts page.

Preserve existing authentication, navigation, backend integrations and permissions when extending the application.

## 6. Database Architecture

Supabase migrations are maintained in:

`supabase/migrations/`

Important database principles:
- Store monetary values in integer minor units.
- Store currency codes with financial records.
- Enforce workspace access through RLS.
- Use database constraints and functions for financial validation.
- Prefer derived balances instead of storing duplicate balance values.
- Preserve financial audit history.

All database changes must be maintained as version-controlled migration files.

## 7. Security Architecture

- Supabase Auth identifies the authenticated user.
- PostgreSQL RLS enforces record-level access.
- SECURITY DEFINER functions must use a controlled search_path.
- Never expose Supabase service-role or secret keys in Flutter.
- Financial transactions must follow approved database permissions.
- Corrections should use transaction reversal functionality.
- Audit history must remain protected and accessible only to authorized users.

## 8. Development Rules

1. Do not create dummy financial records.
2. Do not modify or delete existing financial records during testing.
3. Do not remove Family workspace functionality.
4. Do not weaken existing RLS policies or database grants.
5. Review destructive migrations before applying them.
6. Keep database changes in version-controlled migration files.
7. Update documentation after significant development stages.
8. Report exactly which security and functionality tests have passed.

## 9. Current Development Focus

The next planned feature is Credit Card Management and Statement Tracking.

Planned capabilities:
- Multiple credit cards per Personal workspace.
- Credit limit.
- Statement closing day.
- Payment due day.
- Outstanding balance.
- Available credit.
- Credit utilization.
- Statement total due and minimum due.
- Partial and full statement payments.

EMI management is planned for a later stage.

Credit card payments must use existing bank-to-card transfer transactions and must not be counted as a second expense.
