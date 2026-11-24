# Family Finance — Project Context and Handoff

> This is the primary handoff document for future development sessions.
> Read this document together with ARCHITECTURE.md, DATABASE.md,
> SECURITY.md and database-migration-log.md before making changes.

## 1. Project Objective

Build a secure Personal and Family Finance application using Flutter and Supabase.

Current development priority:
- Personal Finance first.
- Preserve existing Family Finance functionality and data.
- Family-specific enhancements are on hold.
- Do not create dummy financial records.

## 2. Technology and Repository

- Flutter: Android and Web.
- Backend: Supabase.
- Database: PostgreSQL.
- Authentication: Supabase Auth.
- Authorization: Row Level Security.
- Server-side functions: Supabase Edge Functions.
- Repository: GitHub.
- Development: GitHub Codespaces.

Repository structure:
- `frontend/app/` — Flutter application.
- `supabase/migrations/` — database migrations.
- `supabase/functions/` — Edge Functions.
- `backend/` — reserved for future APIs.
- `infrastructure/` — deployment configuration.
- `docs/` — project documentation.
- `.github/workflows/` — CI/CD.

## 3. Essential Development Rules

1. Do not create dummy financial data.
2. Preserve all existing financial records.
3. Never delete or modify existing records during security testing.
4. Do not remove Family workspace functionality.
5. Do not weaken RLS policies to fix frontend errors.
6. Never expose service-role or secret keys in Flutter.
7. Review migrations before applying them.
8. Do not execute production database changes without explaining them and obtaining approval.
9. Keep documentation updated after each major stage.
10. Test existing functionality after significant frontend or database changes.

## 4. Workspace Model

The application uses `households` and `household_members` for Personal and Family workspaces.

- Personal workspace has one owner.
- Family workspace supports multiple members.
- `workspace_type` identifies the workspace type.
- `personal_owner_user_id` identifies the Personal workspace owner.
- Family roles include owner, admin, member and viewer.

Personal data must remain isolated from other users.
Family data must follow membership and role permissions.

Existing Family data and security must be preserved.

## 5. Existing Application Features

The existing application includes:

- Login and authentication.
- Personal and Family workspace setup.
- Dashboard.
- Account management.
- Income, expense and transfer transactions.
- Transaction reversal and correction.
- Budgets.
- Savings goals.
- Goal milestones and contributions.
- FIRE planning.
- Reports and analytics.
- Cash flow.
- Balance sheet.
- Yearly trends.
- Settings.
- Currency conversion.
- Household invitations and member roles.

Important:
- Accounts already has an interface inside `dashboard_screen.dart`.
- Credit card is already an account type.
- Do not build duplicate screens or functionality without inspecting the existing implementation.

## 6. Security Work Completed

The following security areas have been reviewed:

- Personal workspace read isolation.
- Personal workspace update isolation.
- Personal workspace delete isolation.
- Cross-workspace insert protection.
- Family member invitation restrictions.
- Family member removal restrictions.
- Direct household membership update restrictions.
- Account and transaction database permissions.
- Financial audit event classification and visibility.

### Verified test outcomes

- User B could not read User A's Personal accounts or transactions.
- User B could not read User A's Personal savings goal, budget or FIRE plan.
- User B's attempted Personal record updates affected zero rows.
- User B's attempted Personal budget deletion affected zero rows.
- Cross-workspace insert attempts were rejected by RLS.
- Family member invitation and removal attempts were rejected.
- Direct membership role modification was denied.

These results cover the tested operations only, not every possible security scenario.

## 7. Audit Migration Status

Three audit migrations were executed successfully:

1. `20261124000000_audit_event_scope_classification.sql`
2. `20261124000100_audit_trigger_and_rls_policy.sql`
3. `20261124000200_preserve_personal_audit_history.sql`

Verification:
- 40 existing audit events checked.
- 18 Family events.
- 22 Personal events.
- Zero Personal events missing owner.
- Zero unclassified events.
- Seven financial audit triggers enabled.
- `remove_household_member()` permissions verified.

Remaining controlled tests:
- New Personal audit-event visibility inside a Family workspace.
- New Family audit-event visibility for authorized members.
- Personal audit-history preservation during actual member removal.

Do not remove actual Family members just for testing.

See `database-migration-log.md` for the detailed history.

## 8. Credit Card Management — Next Feature

The next development feature is Credit Card Management and Statement Tracking.

Confirmed requirements:
- Multiple credit cards in one Personal workspace.
- Credit limit for each card.
- Statement closing day.
- Payment due day.
- Outstanding balance.
- Available credit.
- Credit utilization.
- Statement date.
- Statement total due.
- Minimum amount due.
- Due date.
- Partial and full payments.
- Payment status: Unpaid, Partially Paid, Paid or Overdue, calculated from payment allocations.

### Accounting rules

- Card purchases count as expenses once.
- Bank-to-card payments are transfers, not additional expenses.
- Card refunds offset the card liability.
- Do not store duplicate derived balances.
- EMI management is a later development stage.

### Proposed database design — not implemented

- `credit_card_details`
- `credit_card_statements`
- `credit_card_statement_payments`

Payment allocations should link existing bank-to-card transfer transactions to statements.

The database design must prevent:
- Allocations exceeding the original transfer amount.
- Payments exceeding the statement amount due.
- Allocating a transfer to the wrong card or household.
- Invalid or unauthorized access to statement records.

The effect of reversing an allocated card payment must be designed before implementation.

No credit-card migration has been created or applied yet.

## 9. Immediate Next Development Steps

Before writing new code:

1. Inspect the current Git status.
2. Read the existing project documentation.
3. Inspect the current Flutter Accounts and Transactions implementation.
4. Inspect the existing database migrations and actual account/transaction schema.
5. Confirm the current credit-card functionality and identify missing capabilities.
6. Design the statement and payment allocation schema.
7. Review RLS, grants, constraints, triggers and reversal behavior.
8. Present the proposed migration for review before applying it.

Do not create dummy records or apply a migration without approval.

### Credit Card Development Phases

Phase 1 — Account enhancements:
- Credit limit.
- Statement closing day.
- Payment due day.
- Outstanding balance.
- Available credit.
- Utilization.

Phase 2 — Statement tracking:
- Create and view statements.
- Total due and minimum due.
- Due date.
- Calculated payment status.

Phase 3 — Payment allocation:
- Link existing bank-to-card transfers.
- Support partial payments.
- Support multiple payments against a statement.
- Prevent over-allocation.
- Handle payment reversals safely.

Phase 4 — Dashboard and reports:
- Credit card overview.
- Outstanding liabilities.
- Available credit.
- Utilization.
- Upcoming payment due dates.

EMI functionality is outside the first release.

## 10. Important Development Constraints

- Multiple credit cards per Personal workspace are required.
- Statement tracking is part of the first release.
- EMI is planned for a later stage.
- Preserve all existing dummy records and other existing financial records.
- Do not assume that a feature is missing before inspecting the current code.
- Do not duplicate existing screens.
- Do not claim a security test passed unless it was actually performed.

## 11. How to Resume in a New ChatGPT Conversation

Start by sharing this repository's documentation:

- `docs/PROJECT_CONTEXT.md`
- `docs/ARCHITECTURE.md`
- `docs/DATABASE.md`
- `docs/SECURITY.md`
- `docs/database-migration-log.md`

Use this instruction:

"Continue the Family Finance project from the current documented state. Read all project documentation first. Preserve existing functionality, data, security and Family workspace support. Do not create dummy data. Follow the documented next development steps and work one step at a time."

The GitHub repository documentation is the project handoff source of truth. Update it after every major development stage.
