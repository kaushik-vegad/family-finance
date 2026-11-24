# Family Finance — Database Documentation

## 1. Database Platform

- Platform: Supabase
- Database engine: PostgreSQL
- Authentication: Supabase Auth
- Authorization: Row Level Security (RLS)
- Database migrations: `supabase/migrations/`

## 2. Workspace Model

The application uses the existing household tables for both workspace types.

Important tables:
- `households`
- `household_members`

Workspace concepts:
- Personal workspace: owned by one user.
- Family workspace: supports multiple members and roles.
- `workspace_type` distinguishes workspace types.
- `personal_owner_user_id` identifies the Personal workspace owner.

## 3. Financial Tables

Core financial tables include:

- `accounts`
- `transactions`
- `budgets`
- `savings_goals`
- `goal_milestones`
- `goal_contributions`
- `fire_plans`
- `audit_events`

Additional tables and relationships must be verified against the actual database migrations before being documented here.

## 4. Accounts

Accounts support these types:

- bank
- cash
- wallet
- credit_card
- investment
- other

Account visibility:
- personal
- shared

Personal accounts require an owner.
Shared accounts do not have an individual owner.

Additional account metadata includes:
- institution_name
- last_four

Account balances are calculated from the opening balance and transaction history. Avoid storing a second independently maintained balance.

## 5. Transactions

Supported transaction types:
- income
- expense
- transfer

Important fields include:
- household_id
- account_id
- transfer_account_id
- amount_minor
- currency_code
- category_name
- description
- transaction_date
- created_by

Amounts use integer minor units.

Transfers reference both the source and destination accounts. Database validation ensures the accounts belong to the same workspace and use the same currency.

Transactions are append-only for normal client access. Corrections use reversal functionality rather than editing historical transactions.

## 6. Account Balance Calculation

The account balance calculation uses:

- Income: increases the account balance.
- Expense: decreases the account balance.
- Transfer out: decreases the source account.
- Transfer in: increases the destination account.

For credit cards, purchases reduce the card balance, while payments transferred from a bank account increase the card balance.

## 7. Financial Audit History

The `audit_events` table records financial entity changes.

Important fields:
- household_id
- actor_user_id
- entity_table
- entity_id
- action
- occurred_at
- entity_scope
- entity_owner_user_id

Audit scope values:
- personal
- family
- legacy_unknown

Audit records are classified so that Personal and Family history can be protected according to workspace ownership and membership.

## 8. Migration Rules

1. Every database change must have a migration file.
2. Use timestamp-based migration filenames.
3. Review SQL before applying it to the hosted database.
4. Do not modify existing financial records during security testing.
5. Do not create dummy financial data.
6. Verify RLS, grants, constraints and triggers after schema changes.
7. Record migration execution and verification results in `database-migration-log.md`.

## 9. Planned Credit Card Tables

The following is a proposed design, not an implemented schema:

- `credit_card_details`
- `credit_card_statements`
- `credit_card_statement_payments`

The design must support multiple cards, statement snapshots, partial payments and allocation of existing bank-to-card transfers.

Do not create or apply these tables until the schema, RLS policies, constraints and reversal behavior have been reviewed and approved.
