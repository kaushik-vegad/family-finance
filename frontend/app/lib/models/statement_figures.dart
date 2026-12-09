/// Works out statement figures from recorded transactions.
///
/// Sign convention (same as the account_balances view): for a credit card a
/// NEGATIVE balance means money is owed.
///   expense on the card      balance goes down  (purchase, fee, interest)
///   income on the card       balance goes up    (refund or credit)
///   transfer INTO the card   balance goes up    (a payment)
///   transfer OUT of the card balance goes down  (e.g. a reversed payment)
///
/// The result is a starting point. A bank can add items this app does not
/// know about, so users can always overwrite the figures.
library;

DateTime _dateOnly(DateTime value) =>
    DateTime(value.year, value.month, value.day);

/// One transaction that touches the card.
class CardLedgerEntry {
  const CardLedgerEntry({
    required this.type,
    required this.accountId,
    required this.transferAccountId,
    required this.amountMinor,
    required this.date,
    this.category,
    this.description,
  });

  factory CardLedgerEntry.fromJson(Map<String, dynamic> json) {
    final amount = json['amount_minor'];
    final dateText = json['transaction_date']?.toString() ?? '';
    return CardLedgerEntry(
      type: json['transaction_type']?.toString() ?? '',
      accountId: json['account_id']?.toString() ?? '',
      transferAccountId: json['transfer_account_id']?.toString(),
      amountMinor: amount is num ? amount.toInt() : 0,
      date: _dateOnly(DateTime.parse(
          dateText.length >= 10 ? dateText.substring(0, 10) : dateText)),
      category: json['category_name']?.toString(),
      description: json['description']?.toString(),
    );
  }

  final String type; // income | expense | transfer
  final String accountId;
  final String? transferAccountId;
  final int amountMinor;
  final DateTime date;
  final String? category;
  final String? description;

  /// Effect on the card balance: negative when it adds to what is owed.
  /// Zero when the entry does not touch [cardAccountId].
  int deltaFor(String cardAccountId) {
    if (type == 'expense' && accountId == cardAccountId) return -amountMinor;
    if (type == 'income' && accountId == cardAccountId) return amountMinor;
    if (type == 'transfer' && transferAccountId == cardAccountId) {
      return amountMinor;
    }
    if (type == 'transfer' && accountId == cardAccountId) return -amountMinor;
    return 0;
  }
}

/// The entries that touch the card within [periodStart]..[periodEnd]
/// (inclusive), newest first.
List<CardLedgerEntry> statementEntries({
  required List<CardLedgerEntry> entries,
  required String cardAccountId,
  required DateTime periodStart,
  required DateTime periodEnd,
}) {
  final start = _dateOnly(periodStart);
  final end = _dateOnly(periodEnd);
  final result = entries
      .where((e) =>
          e.deltaFor(cardAccountId) != 0 &&
          !e.date.isBefore(start) &&
          !e.date.isAfter(end))
      .toList();
  result.sort((a, b) => b.date.compareTo(a.date));
  return result;
}

class StatementFigures {
  const StatementFigures({
    required this.previousOwedMinor,
    required this.purchasesMinor,
    required this.creditsMinor,
    required this.paymentsMinor,
    required this.transfersOutMinor,
    required this.closingOwedMinor,
    required this.totalDueMinor,
    required this.entryCount,
  });

  /// Owed just before the period (negative means the card was in credit).
  final int previousOwedMinor;

  /// Purchases, fees and interest recorded as expenses on the card.
  final int purchasesMinor;

  /// Refunds and other credits recorded as income on the card.
  final int creditsMinor;

  /// Transfers into the card during the period.
  final int paymentsMinor;

  /// Transfers out of the card during the period.
  final int transfersOutMinor;

  /// Owed at the end of the period (negative means in credit).
  final int closingOwedMinor;

  /// What the statement would ask for: never below zero.
  final int totalDueMinor;

  /// Number of transactions inside the period.
  final int entryCount;
}

/// Computes the figures for [periodStart]..[periodEnd] (both inclusive).
StatementFigures computeStatementFigures({
  required int openingBalanceMinor,
  required List<CardLedgerEntry> entries,
  required String cardAccountId,
  required DateTime periodStart,
  required DateTime periodEnd,
}) {
  final start = _dateOnly(periodStart);
  final end = _dateOnly(periodEnd);

  var balanceBeforeStart = openingBalanceMinor;
  var balanceAtEnd = openingBalanceMinor;
  var purchases = 0;
  var credits = 0;
  var payments = 0;
  var transfersOut = 0;
  var count = 0;

  for (final entry in entries) {
    int delta;
    if (entry.type == 'expense' && entry.accountId == cardAccountId) {
      delta = -entry.amountMinor;
    } else if (entry.type == 'income' && entry.accountId == cardAccountId) {
      delta = entry.amountMinor;
    } else if (entry.type == 'transfer' &&
        entry.transferAccountId == cardAccountId) {
      delta = entry.amountMinor;
    } else if (entry.type == 'transfer' && entry.accountId == cardAccountId) {
      delta = -entry.amountMinor;
    } else {
      continue;
    }

    if (entry.date.isAfter(end)) continue;
    balanceAtEnd += delta;

    if (entry.date.isBefore(start)) {
      balanceBeforeStart += delta;
      continue;
    }

    count += 1;
    if (entry.type == 'expense') {
      purchases += entry.amountMinor;
    } else if (entry.type == 'income') {
      credits += entry.amountMinor;
    } else if (entry.transferAccountId == cardAccountId) {
      payments += entry.amountMinor;
    } else {
      transfersOut += entry.amountMinor;
    }
  }

  final closingOwed = -balanceAtEnd;
  return StatementFigures(
    previousOwedMinor: -balanceBeforeStart,
    purchasesMinor: purchases,
    creditsMinor: credits,
    paymentsMinor: payments,
    transfersOutMinor: transfersOut,
    closingOwedMinor: closingOwed,
    totalDueMinor: closingOwed > 0 ? closingOwed : 0,
    entryCount: count,
  );
}

/// A common minimum-due rule of thumb: 5% of the total, rounded up to the
/// next minor unit. Banks differ, so this is only a starting estimate.
int estimateMinimumDueMinor(int totalDueMinor) {
  if (totalDueMinor <= 0) return 0;
  final estimate = (totalDueMinor * 5 + 99) ~/ 100;
  return estimate > totalDueMinor ? totalDueMinor : estimate;
}
