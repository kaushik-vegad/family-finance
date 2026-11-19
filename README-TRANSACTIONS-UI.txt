Family Finance - Transactions UI patch

Replaces only:
frontend/app/lib/screens/transactions_screen.dart

Includes:
- Sortable transaction table with horizontal scrolling for smaller screens.
- Summary cards for income, expenses and net cash flow per currency, plus transaction count.
- Period presets, custom date range, account/currency/type/category/status filters and search.
- Existing detail dialog, reversal flow, role restrictions, CSV export and load-older pagination retained.

Note: Summary cards and CSV export use the loaded rows currently in the screen. The UI indicates when older rows are still available.
