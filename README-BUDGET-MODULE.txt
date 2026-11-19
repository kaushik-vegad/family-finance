Family Finance – Budget module (first implementation)

This patch adds one new screen file:
frontend/app/lib/screens/budget_screen.dart

Database:
No SQL migration is required for the current project schema. The existing
public.budgets table and its RLS policies are used.

After extracting into the repository root, integrate the new screen:

1) In frontend/app/lib/screens/dashboard_screen.dart add:
   import 'budget_screen.dart';

2) In _sectionContent(...), preserve the current Dashboard, Accounts,
   Transactions and Cash Flow branches. Add a Budget branch before the
   coming-soon fallback:

   if (_activeSection == FinanceSection.budget) {
     final household = _household;
     if (household == null) return const SizedBox.shrink();
     return BudgetScreen(
       householdId: household['id'] as String,
       householdName: household['name'] as String? ?? 'My household',
       accounts: List<Map<String, dynamic>>.from(_accounts),
       initialCurrency: currency,
       role: _role ?? 'viewer',
     );
   }

3) In frontend/app/lib/widgets/finance_sidebar.dart, add
   `this == FinanceSection.budget ||` to the FinanceSectionDetails.isAvailable
   getter, next to the existing dashboard/accounts/transactions/cashFlow checks.

Then run:
   cd /workspaces/family-finance/frontend/app
   dart format lib/screens/budget_screen.dart
   flutter analyze
   flutter test

Behavior:
- Monthly category budgets; month navigation and currency selector.
- Create/edit for owner, admin and member; delete for owner/admin only.
- Actual spending excludes transfers, reversal entries and reversed originals.
- Near-limit warning starts at 80%; over-budget warning starts at 100%.
- Unbudgeted category spending is listed separately.
- Actuals follow existing transaction RLS: only transactions visible to the
  signed-in user contribute to that user's displayed actual totals.

No real financial data is changed by extracting the file.
