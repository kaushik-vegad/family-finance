Family Finance — Transactions UI refinements

Included file:
  frontend/app/lib/screens/transactions_screen.dart

Changes:
- Reversal rows use the stored reversal reason in the table description instead of the generated UUID-heavy description.
- Ordinary transactions with an empty description display their category; only truly uncategorised blank records fall back to a transaction-type label.
- Description sorting uses the visible description text.
- The transaction table is constrained to fill the available content width while retaining horizontal scrolling on narrower screens.
- The date, description, category, account, amount and status columns remain sortable.

The change does not modify the database, RPCs, reversal workflow, permissions, pagination or CSV export.
