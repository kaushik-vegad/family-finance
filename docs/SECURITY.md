# Family Finance — Security Status

## 1. Security Principles

- Supabase Auth identifies users.
- PostgreSQL RLS enforces workspace-level data isolation.
- Personal workspace records must only be accessible to their owner.
- Family workspace access follows membership and role permissions.
- Financial records must not be exposed through client-side secrets.
- Database functions must validate authorization independently.

## 2. Credentials and API Keys

- Flutter must use the Supabase project URL and publishable key.
- Never include a service-role or secret key in Flutter, browser code or GitHub.
- Previously exposed secret keys should be rotated if this has not already been done.
- Never commit credentials, access tokens or passwords.

## 3. Workspace Access Controls

Personal workspace:
- Only the Personal workspace owner should access its financial records.
- Other authenticated users must not read, insert, update or delete those records.

Family workspace:
- Access is based on membership and role.
- Owners and admins have administrative permissions.
- Members can perform permitted financial operations.
- Viewers must not write financial records.

## 4. Row Level Security

RLS is enabled on the reviewed public financial tables.

Important reviewed access controls include:
- Account visibility and ownership checks.
- Transaction source and destination account access checks.
- Workspace-aware budget, savings goal and FIRE plan access.
- Audit-event visibility based on workspace and record ownership.

Normal client access to financial transactions is append-only. Corrections use controlled reversal functionality.

## 5. Database Functions

Reviewed SECURITY DEFINER functions include:
- accept_household_invite
- answer_household_invite, my_household_invites (only for the invited, confirmed email; keep "Confirm email" on in Supabase)
- invite_household_member
- prepare_invite_email (called by the send-invite function as the person inviting; needs an open invite; daily limits: 10 per person, 3 per address, 100 in all)
- create_household
- create_household_invite
- remove_household_member
- private.is_household_member
- private.has_household_role
- private.can_write_household
- private.can_access_account
- add_goal_contribution
- write_financial_audit_event

Reviewed functions use a controlled empty search_path where applicable. Function execution permissions are restricted according to their intended use.

The function `remove_household_member` preserves the removed user's Personal financial records and associated Personal audit history when moving them out of a Family workspace.

## 6. Security Tests Performed

### Personal read isolation
- User B could not read User A's Personal accounts.
- User B could not read User A's Personal transactions.
- User B could not read User A's Personal savings goal, budget or FIRE plan.
- User B could still read permitted shared Family records.

### Personal update isolation
- Attempts by User B to update User A's Personal savings goal, budget and FIRE plan affected zero rows.

### Personal delete isolation
- User B's attempted deletion of a User A Personal budget affected zero rows.
- User A subsequently confirmed that the budget still existed.

### Cross-workspace insert protection
- Attempts to insert records into User A's Personal workspace as User B were rejected by RLS.
- Attempts to impersonate User A through ownership fields were rejected.

### Family role protection
- A Family member could not create invitations.
- A Family member could not remove the Family owner.
- Direct modification of household membership roles was denied.

## 7. Audit History

Audit improvements completed:
- Added Personal, Family and legacy_unknown audit scopes.
- Classified existing audit events.
- Added workspace-aware audit visibility.
- Preserved Personal audit history when a Family member is removed.

The reviewed audit classification query reported:
- Family workspace: 18 Family events.
- Personal workspace: 22 Personal events.
- Personal events missing owner: 0.
- Unclassified events: 0.

Seven financial audit triggers were verified as enabled.

## 8. Known Verification Limitations

The tests above cover specific access paths and database operations. They do not constitute a complete penetration test or security certification.

Not yet verified end-to-end:
- Personal audit-event visibility from within a Family workspace.
- Actual Family member removal and Personal data transfer.
- All possible combinations of RLS policies and database operations.
- Complete application security testing on Android and Web.
- Security testing of future credit-card statement and payment features.

Do not describe the application as fully security-certified.

## 9. Security Change Rules

1. Never weaken RLS to make a frontend operation work.
2. Never grant broad database permissions merely to bypass an authorization error.
3. Review SECURITY DEFINER functions carefully.
4. Keep service-role credentials server-side only.
5. Review every migration before applying it.
6. Preserve existing Personal and Family financial data.
7. Record new security tests and their exact outcomes here.
