Family Finance UI shell patch

Included files:
- frontend/app/lib/screens/dashboard_screen.dart
- frontend/app/lib/screens/transactions_screen.dart
- frontend/app/lib/widgets/finance_sidebar.dart (new)

No change is required to frontend/app/lib/app.dart or main.dart. The existing Supabase authentication and household gate remain unchanged.

Apply from the repository root (/workspaces/family-finance):
1. Back up dashboard_screen.dart and transactions_screen.dart.
2. Extract this ZIP into the repository root and allow it to replace those two screen files.
3. Run from frontend/app: dart format lib/screens/dashboard_screen.dart lib/screens/transactions_screen.dart lib/widgets/finance_sidebar.dart
4. Run flutter analyze and flutter test.

Dashboard, Accounts and Transactions navigation is functional. Budget, Cash Flow, Balance Sheet, Reports, Yearly Trends, Goals & Milestones, FIRE Planning and Settings appear in the sidebar as planned-module placeholders, not completed features.
