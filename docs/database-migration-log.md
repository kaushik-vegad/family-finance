
# Database Migration Log

## Audit Event Scope Classification

- Date: 24 November 2026
- Migration: 20261124000000_audit_event_scope_classification.sql
- Status: Successfully executed manually in Supabase SQL Editor
- Result: Success. No rows returned.

### Changes
- Added entity_scope to audit_events.
- Added entity_owner_user_id to audit_events.
- Added entity scope validation constraint.
- Classified existing audit events using related financial records.
- Unclassified historical events remain legacy_unknown.

### Next steps
- Stage 2: Update audit trigger and SELECT policy.
- Stage 3: Update remove_household_member function.
- Verify Family and Personal audit privacy.

## Audit Trigger and RLS Policy

- Date: 24 November 2026
- Migration: 20261124000100_audit_trigger_and_rls_policy.sql
- Status: Successfully executed manually in Supabase SQL Editor
- Result: Success. No rows returned.

### Changes
- Updated write_financial_audit_event().
- Added Personal and Family scope classification for new audit events.
- Updated audit_events SELECT RLS policy.
- Family members can view Family events.
- Personal events are restricted to their owner.
- Unclassified historical events are visible only to their actor.

### Next step
- Stage 3: Update remove_household_member() to preserve Personal audit history.
## Preserve Personal Audit History

- Date: 24 November 2026
- Status: Pending execution
- Function: remove_household_member()
- Purpose: Move classified Personal audit history to the departing member's Personal workspace, including events for deleted entities.

## Preserve Personal Audit History

- Date: 24 November 2026
- Migration: 20261124000200_preserve_personal_audit_history.sql
- Status: Successfully executed manually in Supabase SQL Editor
- Result: Success. No rows returned.

### Changes
- Updated remove_household_member().
- Preserved existing authorization checks.
- Personal financial records continue moving to the departing member's Personal workspace.
- Classified Personal audit history moves with its owner.
- Historical events for deleted entities are also retained.
- Member-removal events are recorded as Family-scoped events.

### Next step
- Verify function definition and permissions.
- Perform read-only audit privacy checks.
## Audit Privacy Migration - Final Verification

- Stage 1: Completed
- Stage 2: Completed
- Stage 3: Completed
- Existing audit events checked: 40
- Family events: 18
- Personal events: 22
- Personal events missing owner: 0
- Unclassified events: 0
- Function permissions: Verified
- Audit triggers: 7/7 enabled

### Remaining tests
- Verify a new Personal audit event inside a Family workspace.
- Verify a new Family audit event is visible to authorized members.
- Verify member removal preserves Personal audit history.
- Do not remove actual members just for testing.
## Audit Privacy Implementation — Final Status

- Date: 24 November 2026
- Stage 1: Completed and verified.
- Stage 2: Completed and verified.
- Stage 3: Completed and verified.
- All three migration files are present in `supabase/migrations/`.
- All three migrations were successfully executed manually in Supabase SQL Editor.

### Final verification results

- Existing audit events checked: 40.
- Family events: 18.
- Personal events: 22.
- Personal events missing owner: 0.
- Unclassified events: 0.
- `remove_household_member()` permissions: verified.
- Financial audit triggers: 7/7 enabled.

### Remaining controlled verification

- Verify visibility of a new Personal audit event inside a Family workspace.
- Verify visibility of a new Family audit event to authorized members.
- Verify Personal audit-history preservation during member removal.
- Do not remove actual Family members just for testing.

These remaining checks are not represented as completed.

## Code Review Fixes

- Migration: `20261228000100_code_review_fixes.sql`
- Status: applied to Supabase on 24 December 2026.
- Verify with `bash tools/verify_statements_local.sh` (runs `verify_code_review_fixes.sql`).
- Back up first, apply this migration, then install the matching app version. The older app keeps working on the updated database; the newer app needs this migration.
- Actual member removal is now verified locally, including moving a Personal goal and cancelling unused invites.

## India Dates and Month Ends

- Migration: `20261229000100_india_dates_and_month_end.sql`
- Status: applied to Supabase on 24 December 2026.
- Verify with `bash tools/verify_statements_local.sh` (runs `verify_india_dates.sql`).
- Functions that use today's date now use India's. Any later CREATE OR REPLACE of them must repeat `SET timezone = 'Asia/Kolkata'`.
- The app version that goes with it keeps the PIN on each device, not in the account.

## Family Controls, Goal Undo and Faster Home

- Migration: `20261230000100_family_controls_and_goal_undo.sql`
- Status: applied to Supabase on 24 December 2026.
- Verify with `bash tools/verify_statements_local.sh` (runs `supabase/tests/verify_family_controls_and_goal_undo.sql`).
- The database checks (`verify_*.sql`) now live in `supabase/tests/`.

## Join Without a Code

- Migration: `20261231000100_join_without_code.sql`
- Status: applied to Supabase on 24 December 2026.
- Verify with `bash tools/verify_statements_local.sh` (runs `supabase/tests/verify_join_without_code.sql`).
- Invites are matched to the signed-in person's confirmed email. Keep "Confirm email" switched on in Supabase.
- Codes sent by the older app keep working in the older app, and show as a Join button in the new one.

## New Version Message, Live Updates and Invite Emails

- Migration: `20270101000100_release_live_and_invite_email.sql`
- Status: applied to Supabase on 24 December 2026.
- Verify with `bash tools/verify_statements_local.sh` (runs `supabase/tests/verify_release_live_and_invite_email.sql`).
- Adds `accounts` and `transactions` to the `supabase_realtime` publication; row rules still decide who hears about a row.
- Goes with the `send-invite` Edge Function (see `docs/RELEASE.md`). Without it, invites work and are sent by hand.

## Entries Without a Connection

- Migration: `20270102000100_offline_entries.sql`
- Status: written and verified on a local scratch database. Not yet applied to Supabase.
- Verify with `bash tools/verify_statements_local.sh` (runs `supabase/tests/verify_offline_entries.sql`).
- Every entry added by hand carries a `client_ref`; the unique index makes sending it again harmless.

## Category List v2

- Migration: `20270103000100_category_list_v2.sql`
- Status: written and verified on a local scratch database. Not yet applied to Supabase.
- Verify with `bash tools/verify_statements_local.sh` (runs `supabase/tests/verify_category_list_v2.sql`).
- New default list of 74: Milk & Dairy and Fruits & Vegetables replace Milk & Vegetables (hidden, not deleted); EMIs in Loans & EMIs; insurance in Insurance; Lifestyle split into Shopping, Fun & Travel and Personal & Giving; new Education group.
- Adds Meat, Fish & Eggs, Drinking Water, Household Supplies, Laundry & Ironing, Tuition & Coaching, Household Contribution, Pension, Reimbursements and Family Contribution.
- No category is renamed or deleted. Running it again changes nothing.

## Credit Card EMIs

- Migration: `20270104000100_card_emis.sql`
- Status: applied to Supabase on 26 December 2026.
- Verify with `bash tools/verify_statements_local.sh` (runs `supabase/tests/verify_card_emis.sql`).
- Money moved from a card EMI to a card (converting a purchase) no longer counts as a payment of an older statement. Statements already linked that way are not changed.

## Loans Paid Out in Parts

- Migration: `20270105000100_loan_disbursements.sql`
- Status: applied to Supabase on 27 Dec 2026.
- Verify with `bash tools/verify_statements_local.sh` (runs `supabase/tests/verify_loan_disbursements.sql`).
- `loan_details` gets `sanctioned_minor`, `daily_interest` and `interest_only`; `principal_minor` is what has been disbursed so far. New table `loan_disbursements`, written only by functions.
- A disbursement into an account is a transfer. One paid straight to the builder raises the loan's opening balance, which `account_change_history` records.
- Daily interest: balance x yearly rate x days / 365, or 366 when the instalment is due in a leap year, rounded to a rupee. Existing loans keep the monthly method.

## Shared Plan Choices

- Migration: `20270106000100_plan_choices.sql`
- Status: written and verified on a local scratch database. Not yet applied to Supabase.
- Verify with `bash tools/verify_statements_local.sh` (runs `supabase/tests/verify_plan_choices.sql`).
- One table, `plan_choices`: a row per choice on the Debt-free plan and 50-30-20 pages. Members read, people who can write change.
