Family Finance — Accounts UI improvement patch

Included:
- Updated frontend/app/lib/screens/dashboard_screen.dart

Changes:
- Accounts overview cards: total, personal and shared account counts.
- Currency balances shown separately; amounts in different currencies are never added together.
- All / Personal / Shared filter chips.
- Account search and account-type filter.
- More informative personal/shared account cards with masked bank details.
- The floating Add transaction button is hidden while the Accounts page is open.

Apply from /workspaces/family-finance. Back up dashboard_screen.dart first, then extract this ZIP to the repository root.
Run dart format, flutter analyze and flutter test from frontend/app.
