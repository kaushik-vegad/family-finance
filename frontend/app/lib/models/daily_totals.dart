/// Money per day for one month, used by the dashboard spending chart.
///
/// Counts only rows of [type] and [currency] that fall in [month]. Reversal
/// rows and rows that were reversed are skipped, the same as the monthly
/// totals on the dashboard. Index 0 is day 1.
List<int> dailyTotalsMinor({
  required List<Map<String, dynamic>> rows,
  required DateTime month,
  required String type,
  required String currency,
  Set<String> reversedIds = const {},
}) {
  final days = DateTime(month.year, month.month + 1, 0).day;
  final totals = List<int>.filled(days, 0);
  for (final row in rows) {
    if (row['transaction_type'] != type ||
        row['currency_code'] != currency ||
        row['reversal_of_id'] != null ||
        reversedIds.contains(row['id']?.toString())) {
      continue;
    }
    final date = DateTime.tryParse(row['transaction_date']?.toString() ?? '');
    if (date == null || date.year != month.year || date.month != month.month) {
      continue;
    }
    final amount = (row['amount_minor'] as num?)?.toInt() ?? 0;
    totals[date.day - 1] += amount;
  }
  return totals;
}
