Family Finance - Transactions screen patch

1. Extract this ZIP in the repository root. It creates:
   frontend/app/lib/screens/transactions_screen.dart

2. In the Codespaces terminal, run:
   cd /workspaces/family-finance/frontend/app
   flutter pub add file_saver
   flutter pub get
   dart format lib/screens/transactions_screen.dart

3. In dashboard_screen.dart:
   - Add: import 'transactions_screen.dart';
   - Add the _openTransactions() method shown in the ChatGPT instructions.
   - Replace the Recent transactions heading with the View all row shown in the ChatGPT instructions.

4. Run:
   flutter analyze
   flutter test

Notes:
- The screen queries the existing public.transactions table and relies on existing Supabase RLS.
- Transactions are paginated 50 at a time.
- Search and filters apply to rows loaded so far. Load older transactions before exporting if you need older history.
- CSV export includes only the currently loaded, filtered rows.
- This patch does not add direct editing or deletion. A reversal workflow is a separate next step.
