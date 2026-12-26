// What has actually happened on a loan: payments made, money received,
// money lent and repayments, worked out from the transactions.
//
// A payment is saved as two entries: the principal as a transfer into (or,
// for money lent, out of) the loan account, and the interest as an expense
// (or income) named "Interest: <loan name>". Here they are put back together
// as one line per date and account, the way a bank statement shows an EMI.
//
// Pure Dart so it can be unit tested.

import 'loan.dart';

enum LoanMovementKind {
  /// An EMI or other payment towards a loan you owe.
  paid,

  /// The loan amount arriving in your account (a disbursal or money
  /// borrowed).
  received,

  /// Money you lent going out.
  lent,

  /// Someone paying back money you lent.
  repaid,

  /// The loan paid off in full, closing it.
  paidOff,

  /// Money lent that will not come back, written off.
  writtenOff,

  /// The lender settled for less than the app's figure: the gap.
  closingAdjustment,

  /// Anything else booked straight on the loan account.
  adjustment,
}

class LoanMovement {
  LoanMovement({
    required this.date,
    required this.kind,
    required this.otherAccountId,
  });

  final DateTime date;
  final LoanMovementKind kind;

  /// The bank, cash, wallet or card account on the other side.
  final String? otherAccountId;

  int principalMinor = 0;
  int interestMinor = 0;

  /// Closing or foreclosure charges paid with a pay-off, or the GST on a card
  /// EMI's interest.
  int chargesMinor = 0;

  /// The transactions behind this line, principal first.
  final List<Map<String, dynamic>> transactions = [];

  int get totalMinor => principalMinor + interestMinor + chargesMinor;
}

String loanMovementLabel(LoanMovementKind kind, Loan loan) {
  switch (kind) {
    case LoanMovementKind.paid:
      if (loan.hasMonths) return 'EMI billed on card';
      return loan.hasInstalments ? 'EMI paid' : 'Paid back';
    case LoanMovementKind.received:
      return loan.kind == LoanKind.borrowed ? 'Money borrowed' : 'Loan received';
    case LoanMovementKind.lent:
      return 'Money lent';
    case LoanMovementKind.repaid:
      return 'Repayment received';
    case LoanMovementKind.paidOff:
      return 'Paid off';
    case LoanMovementKind.writtenOff:
      return 'Written off';
    case LoanMovementKind.closingAdjustment:
      return 'Settled for less';
    case LoanMovementKind.adjustment:
      return 'Adjustment';
  }
}

/// The description the app gives the interest part of a payment.
String loanInterestDescription(Loan loan) => 'Interest: ${loan.name}';
String loanGstDescription(Loan loan) => 'GST on interest: ${loan.name}';

/// Descriptions of the entries made when a loan is closed.
String loanChargesDescription(Loan loan) => 'Closing charges: ${loan.name}';
String loanPaidOffDescription(Loan loan) => 'Paid off: ${loan.name}';
String loanSettledDescription(Loan loan) => 'Settled: ${loan.name}';
String loanWrittenOffDescription(Loan loan) => 'Written off: ${loan.name}';
String loanClosingAdjustmentDescription(Loan loan) =>
    'Closing adjustment: ${loan.name}';

int _int(Object? value) =>
    value is num ? value.toInt() : int.tryParse('${value ?? ''}') ?? 0;

DateTime? _date(Object? value) {
  final text = value?.toString() ?? '';
  if (text.length < 10) return null;
  return DateTime.tryParse(text.substring(0, 10));
}

/// The movements on [loan], newest first, from [rows]: every transaction on
/// the loan account plus the interest entries named for it. Entries that
/// were reversed, and the reversals themselves, are left out.
List<LoanMovement> loanHistory(Loan loan, List<Map<String, dynamic>> rows) {
  final reversed = {
    for (final row in rows)
      if (row['reversal_of_id'] != null) row['reversal_of_id'].toString(),
  };
  final live = [
    for (final row in rows)
      if (row['reversal_of_id'] == null &&
          !reversed.contains(row['id']?.toString()))
        row,
  ];
  final seen = <String>{};
  final byKey = <String, LoanMovement>{};
  final interestRows = <Map<String, dynamic>>[];

  LoanMovement line(DateTime date, LoanMovementKind kind, String? other) {
    final key = '${date.toIso8601String()}|${kind.name}|$other';
    return byKey.putIfAbsent(
        key,
        () => LoanMovement(date: date, kind: kind, otherAccountId: other));
  }

  for (final row in live) {
    final id = row['id']?.toString() ?? '';
    if (!seen.add(id)) continue;
    final date = _date(row['transaction_date']);
    if (date == null) continue;
    final type = row['transaction_type']?.toString();
    final from = row['account_id']?.toString();
    final to = row['transfer_account_id']?.toString();
    final amount = _int(row['amount_minor']);
    final onLoan = from == loan.accountId || to == loan.accountId;

    if (!onLoan) {
      final text = row['description']?.toString();
      if (text == loanInterestDescription(loan) ||
          text == loanGstDescription(loan) ||
          text == loanChargesDescription(loan) ||
          text == loanClosingAdjustmentDescription(loan)) {
        interestRows.add(row);
      }
      continue;
    }

    LoanMovementKind kind;
    String? other;
    final text = row['description']?.toString() ?? '';
    if (type == 'transfer' &&
        to == loan.accountId &&
        loan.isLiability &&
        text == loanPaidOffDescription(loan)) {
      kind = LoanMovementKind.paidOff;
      other = from;
    } else if (from == loan.accountId &&
        text == loanClosingAdjustmentDescription(loan)) {
      kind = LoanMovementKind.closingAdjustment;
      other = null;
    } else if (type == 'expense' &&
        from == loan.accountId &&
        text == loanWrittenOffDescription(loan)) {
      kind = LoanMovementKind.writtenOff;
      other = null;
    } else if (type == 'transfer' && to == loan.accountId) {
      kind = loan.isLiability ? LoanMovementKind.paid : LoanMovementKind.lent;
      other = from;
    } else if (type == 'transfer' && from == loan.accountId) {
      kind =
          loan.isLiability ? LoanMovementKind.received : LoanMovementKind.repaid;
      other = to;
    } else {
      kind = LoanMovementKind.adjustment;
      other = null;
    }
    final movement = line(date, kind, other);
    movement.principalMinor += amount;
    movement.transactions.add(row);
  }

  // Interest joins the payment (or repayment) made the same day from the same
  // account; on its own it is still a payment, just all interest.
  for (final row in interestRows) {
    final date = _date(row['transaction_date'])!;
    final other = row['account_id']?.toString();
    // A pay-off's interest and charges join the pay-off line.
    final payOffKey =
        '${date.toIso8601String()}|${LoanMovementKind.paidOff.name}|$other';
    final kind = byKey.containsKey(payOffKey)
        ? LoanMovementKind.paidOff
        : loan.isLiability
            ? LoanMovementKind.paid
            : LoanMovementKind.repaid;
    final movement = line(date, kind, other);
    final amount = _int(row['amount_minor']);
    final what = row['description']?.toString();
    if (what == loanChargesDescription(loan) ||
        what == loanGstDescription(loan) ||
        what == loanClosingAdjustmentDescription(loan)) {
      movement.chargesMinor += amount;
    } else {
      movement.interestMinor += amount;
    }
    movement.transactions.add(row);
  }

  final result = byKey.values.toList()
    ..sort((a, b) => b.date.compareTo(a.date));
  return result;
}
