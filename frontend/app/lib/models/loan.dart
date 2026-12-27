// Loans, card EMIs, borrowing and lending.
//
// Each loan is an account (type 'loan' or 'receivable') plus a row of terms.
// The account balance is the truth for how much is outstanding: a loan has a
// negative balance, money lent has a positive one.
//
// Pure Dart (no Flutter or Supabase imports) so it can be unit tested.

import 'cash_forecast.dart';
import 'loan_math.dart';

enum LoanKind { bankLoan, cardEmi, borrowed, lent }

LoanKind loanKindFromString(String? value) {
  switch (value) {
    case 'card_emi':
      return LoanKind.cardEmi;
    case 'borrowed':
      return LoanKind.borrowed;
    case 'lent':
      return LoanKind.lent;
    default:
      return LoanKind.bankLoan;
  }
}

String loanKindToString(LoanKind kind) {
  switch (kind) {
    case LoanKind.cardEmi:
      return 'card_emi';
    case LoanKind.borrowed:
      return 'borrowed';
    case LoanKind.lent:
      return 'lent';
    case LoanKind.bankLoan:
      return 'bank_loan';
  }
}

String loanKindLabel(LoanKind kind) {
  switch (kind) {
    case LoanKind.cardEmi:
      return 'Credit card EMI';
    case LoanKind.borrowed:
      return 'Borrowed from someone';
    case LoanKind.lent:
      return 'Lent to someone';
    case LoanKind.bankLoan:
      return 'Bank or finance loan';
  }
}

int _asInt(Object? value) {
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString() ?? '') ?? 0;
}

DateTime? _asDate(Object? value) {
  final text = value?.toString() ?? '';
  if (text.length < 10) return null;
  final parsed = DateTime.tryParse(text.substring(0, 10));
  return parsed == null ? null : forecastDate(parsed);
}

/// One payout of a loan that the bank releases in parts.
class LoanDisbursement {
  const LoanDisbursement({
    required this.id,
    required this.date,
    required this.amountMinor,
    this.beforeApp = false,
  });

  factory LoanDisbursement.fromJson(Map<String, dynamic> row) =>
      LoanDisbursement(
        id: row['id'].toString(),
        date: _asDate(row['paid_on']) ?? forecastDate(DateTime.now()),
        amountMinor: _asInt(row['amount_minor']),
        beforeApp: row['before_app'] == true,
      );

  final String id;
  final DateTime date;
  final int amountMinor;

  /// Entered with the loan, not added later: it cannot be taken back.
  final bool beforeApp;
}

class Loan {
  const Loan({
    required this.accountId,
    required this.householdId,
    required this.name,
    required this.currencyCode,
    required this.kind,
    required this.principalMinor,
    required this.annualRateBps,
    required this.balanceMinor,
    required this.startDate,
    required this.isClosed,
    this.counterparty,
    this.tenureMonths,
    int? emiMinor,
    this.nextDueDate,
    this.payFromAccountId,
    this.notes,
    this.autoBill,
    this.gstBps = 0,
    this.sanctionedMinor,
    this.dailyInterest = false,
    this.interestOnly = false,
    this.disbursements = const [],
    this.rateEvents = const [],
  }) : plannedEmiMinor = emiMinor;

  /// [account] is a row from the accounts list (with `current_balance_minor`);
  /// [details] is the matching `loan_details` row.
  factory Loan.fromJson(
    Map<String, dynamic> account,
    Map<String, dynamic> details,
  ) {
    final tenure = details['tenure_months'];
    final emi = details['emi_minor'];
    return Loan(
      accountId: account['id'].toString(),
      householdId: account['household_id']?.toString() ??
          details['household_id'].toString(),
      name: account['name']?.toString() ?? 'Loan',
      currencyCode: account['currency_code']?.toString() ?? 'INR',
      kind: loanKindFromString(details['kind']?.toString()),
      principalMinor: _asInt(details['principal_minor']),
      annualRateBps: _asInt(details['annual_rate_bps']),
      balanceMinor: _asInt(account['current_balance_minor']),
      startDate: _asDate(details['start_date']) ?? forecastDate(DateTime.now()),
      isClosed: details['status']?.toString() == 'closed',
      counterparty: details['counterparty']?.toString(),
      tenureMonths: tenure == null ? null : _asInt(tenure),
      emiMinor: emi == null ? null : _asInt(emi),
      nextDueDate: _asDate(details['next_due_date']),
      payFromAccountId: details['pay_from_account_id']?.toString(),
      notes: details['notes']?.toString(),
      autoBill: details['emi_auto_bill'] as bool?,
      gstBps: _asInt(details['emi_gst_bps']),
      sanctionedMinor: details['sanctioned_minor'] == null
          ? null
          : _asInt(details['sanctioned_minor']),
      dailyInterest: details['daily_interest'] == true,
      interestOnly: details['interest_only'] == true,
      disbursements: [
        for (final row in (details['disbursements'] as List?) ?? const [])
          LoanDisbursement.fromJson(Map<String, dynamic>.from(row as Map)),
      ],
      rateEvents: [
        for (final row in (details['rate_events'] as List?) ?? const [])
          if (_asDate((row as Map)['effective_date']) case final date?)
            LoanEvent.rate(
                date, _asInt(row['old_rate_bps']), _asInt(row['new_rate_bps'])),
      ],
    );
  }

  final String accountId;
  final String householdId;
  final String name;
  final String currencyCode;
  final LoanKind kind;
  final int principalMinor;
  final int annualRateBps;

  /// The account balance: negative for what you owe, positive for what is
  /// owed to you.
  final int balanceMinor;
  final DateTime startDate;
  final bool isClosed;
  final String? counterparty;
  final int? tenureMonths;

  /// The full EMI. While only interest is paid it is the one to come, if known.
  final int? plannedEmiMinor;
  final DateTime? nextDueDate;
  final String? payFromAccountId;
  final String? notes;

  /// For a card EMI with the bank's monthly table: whether each month goes on
  /// the card by itself. False until the first one has been checked; null for
  /// every other loan.
  final bool? autoBill;

  /// GST on the interest of a card EMI, in basis points.
  final int gstBps;

  /// The amount the bank approved, when it pays the loan out in parts.
  /// [principalMinor] is what it has paid out so far.
  final int? sanctionedMinor;

  /// Interest is counted by the day, as home loans are.
  final bool dailyInterest;

  /// Only interest is paid for now (pre-EMI), until the loan is fully paid out.
  final bool interestOnly;

  /// Payouts and rate changes, for the interest of a month they fall in.
  final List<LoanDisbursement> disbursements;
  final List<LoanEvent> rateEvents;

  /// Approved but not paid out yet.
  int get leftToDrawMinor {
    final left = (sanctionedMinor ?? 0) - principalMinor;
    return left > 0 ? left : 0;
  }

  /// The interest in the next instalment.
  int get nextInterestMinor {
    final due = nextDueDate;
    if (!dailyInterest || due == null) {
      return monthlyInterestMinor(outstandingMinor, annualRateBps);
    }
    final before = monthBefore(due);
    return interestBetween(
      from: startDate.isAfter(before) ? startDate : before,
      to: due,
      owedMinor: outstandingMinor,
      rateBps: annualRateBps,
      events: [
        for (final d in disbursements)
          if (d.date.isAfter(startDate))
            LoanEvent.disbursed(d.date, d.amountMinor),
        ...rateEvents,
      ],
      wholeRupees: plannedEmiMinor == null || plannedEmiMinor! % 100 == 0,
    );
  }

  /// What the next instalment is: the EMI, or only the interest.
  int? get emiMinor => interestOnly ? nextInterestMinor : plannedEmiMinor;

  /// Follows the bank's own monthly table.
  bool get hasMonths => autoBill != null;

  /// Money you owe (a loan, card EMI or borrowing), as opposed to money lent.
  bool get isLiability => kind != LoanKind.lent;

  /// How much is still outstanding, never negative.
  int get outstandingMinor {
    final value = isLiability ? -balanceMinor : balanceMinor;
    return value < 0 ? 0 : value;
  }

  bool get isRepaid => outstandingMinor == 0;

  /// Share repaid, 0.0 to 1.0.
  double get repaidFraction {
    if (principalMinor <= 0) return isRepaid ? 1.0 : 0.0;
    final fraction = 1 - outstandingMinor / principalMinor;
    if (fraction < 0) return 0.0;
    if (fraction > 1) return 1.0;
    return fraction;
  }

  bool get hasInstalments => emiMinor != null && emiMinor! > 0;

  /// The name shown with the amount: the person or bank, when known.
  String get subtitle {
    final who = counterparty?.trim() ?? '';
    final label = loanKindLabel(kind);
    return who.isEmpty ? label : '$label · $who';
  }

  /// Rate as text, "10.50%" or "No interest".
  String get rateLabel {
    if (annualRateBps <= 0) return 'No interest';
    final whole = annualRateBps ~/ 100;
    final part = (annualRateBps % 100).toString().padLeft(2, '0');
    return '$whole.$part%';
  }

  /// The schedule still ahead, from the next due date.
  LoanSchedule remainingSchedule(DateTime today) {
    // While only interest is paid, there is no end to work out.
    if (!hasInstalments || interestOnly) {
      return const LoanSchedule(
        rows: [],
        totalInterestMinor: 0,
        totalPaidMinor: 0,
        paysOff: false,
      );
    }
    final due = nextDueDate ?? forecastDate(today);
    return buildLoanSchedule(
      outstandingMinor: outstandingMinor,
      annualRateBps: annualRateBps,
      emiMinor: emiMinor!,
      firstDue: due,
      daily: dailyInterest,
      firstInterestMinor: dailyInterest ? nextInterestMinor : null,
    );
  }

  /// "Due today", "Due in 5 days", "Overdue by 3 days", or null with no date.
  String? dueLabel(DateTime today) {
    final due = nextDueDate;
    if (due == null || isClosed || isRepaid) return null;
    final days = daysBetween(forecastDate(today), due);
    if (days == 0) return 'Due today';
    if (days == 1) return 'Due tomorrow';
    if (days > 1) return 'Due in $days days';
    return days == -1 ? 'Overdue by 1 day' : 'Overdue by ${-days} days';
  }
}

/// Totals for a list of loans in one currency.
class LoanTotals {
  const LoanTotals({
    required this.owedMinor,
    required this.lentMinor,
    required this.monthlyEmiMinor,
  });

  final int owedMinor;
  final int lentMinor;

  /// Sum of the monthly instalments of loans you are still paying.
  final int monthlyEmiMinor;
}

LoanTotals summariseLoans(Iterable<Loan> loans) {
  var owed = 0;
  var lent = 0;
  var emi = 0;
  for (final loan in loans) {
    if (loan.isClosed) continue;
    if (loan.isLiability) {
      owed += loan.outstandingMinor;
      if (!loan.isRepaid && loan.hasInstalments) emi += loan.emiMinor!;
    } else {
      lent += loan.outstandingMinor;
    }
  }
  return LoanTotals(owedMinor: owed, lentMinor: lent, monthlyEmiMinor: emi);
}

/// Instalments that come out of spendable money, as forecast events, for the
/// next [endDate]. A loan paid from a credit card is left out (it shows up in
/// the card's statement). [spendableAccountIds] are the accounts counted as
/// spendable; [skipAccountIds] are loan accounts already covered by a
/// recurring payment.
List<ForecastEvent> loanForecastEvents(
  List<Loan> loans, {
  required DateTime today,
  required DateTime endDate,
  required Set<String> spendableAccountIds,
  Set<String> skipAccountIds = const {},
}) {
  final start = forecastDate(today);
  final end = forecastDate(endDate);
  final events = <ForecastEvent>[];

  for (final loan in loans) {
    if (loan.isClosed || loan.isRepaid || !loan.isLiability) continue;
    if (!loan.hasInstalments || loan.nextDueDate == null) continue;
    if (skipAccountIds.contains(loan.accountId)) continue;
    final payer = loan.payFromAccountId;
    if (payer == null || !spendableAccountIds.contains(payer)) continue;

    final payments = <(DateTime, int)>[];
    if (loan.interestOnly) {
      var date = loan.nextDueDate!;
      while (!forecastDate(date).isAfter(end) && payments.length < 120) {
        payments.add((date, loan.emiMinor!));
        date = nextOccurrence(date, 'monthly', 1, loan.nextDueDate!.day);
      }
    } else {
      final schedule = buildLoanSchedule(
        outstandingMinor: loan.outstandingMinor,
        annualRateBps: loan.annualRateBps,
        emiMinor: loan.emiMinor!,
        firstDue: loan.nextDueDate!,
        maxMonths: 120,
        daily: loan.dailyInterest,
      );
      for (final row in schedule.rows) {
        payments.add((row.date, row.paymentMinor));
      }
    }
    var first = true;
    for (final (day, amount) in payments) {
      final date = forecastDate(day);
      if (date.isAfter(end)) break;
      if (date.isBefore(start)) {
        // Overdue: waiting to be paid, counted once, today.
        if (first) {
          events.add(ForecastEvent(
            date: start,
            amountMinor: -amount,
            label: '${loan.name} EMI',
            kind: 'transfer',
            fromAccountId: payer,
            toAccountId: loan.accountId,
          ));
        }
      } else {
        events.add(ForecastEvent(
          date: date,
          amountMinor: -amount,
          label: '${loan.name} EMI',
          kind: 'transfer',
          fromAccountId: payer,
          toAccountId: loan.accountId,
        ));
      }
      first = false;
    }
  }
  return events;
}

/// Parses a typed yearly rate ("10.5", "8.75%") into basis points (1050, 875).
/// Empty text means no interest. Returns null for anything else that is not a
/// rate from 0 to 100 with at most two decimals.
int? parseRateBps(String input) {
  final text = input.trim().replaceAll('%', '').trim();
  if (text.isEmpty) return 0;
  final match = RegExp(r'^(\d{1,3})(?:\.(\d{1,2}))?$').firstMatch(text);
  if (match == null) return null;
  final whole = int.parse(match.group(1)!);
  final fraction = int.parse((match.group(2) ?? '').padRight(2, '0'));
  final bps = whole * 100 + fraction;
  return bps > 10000 ? null : bps;
}
