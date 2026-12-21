// The coming payments of SIPs, with their yearly step-ups, worked out the
// same way the database does when it moves a SIP on: once a payment date
// reaches a year after the last step-up (or the start), the amount goes up
// by the percentage or the fixed amount, and the next step-up is a year on.
//
// Pure Dart so it can be unit tested.

import 'cash_forecast.dart' show nextOccurrence;
import 'recurring_transaction.dart';

class SipPayment {
  const SipPayment({
    required this.sipId,
    required this.date,
    required this.amountMinor,
    required this.steppedUp,
    required this.fromAccountId,
  });

  final String sipId;
  final DateTime date;
  final int amountMinor;

  /// True on the first payment at a new, higher amount.
  final bool steppedUp;
  final String fromAccountId;
}

DateTime _yearLater(DateTime d) {
  final last = DateTime(d.year + 1, d.month + 1, 0).day;
  return DateTime(d.year + 1, d.month, d.day < last ? d.day : last);
}

/// The next [count] payments across the running [sips], soonest first.
List<SipPayment> upcomingSipPayments(
  List<RecurringTransaction> sips, {
  int count = 4,
}) {
  final all = <SipPayment>[];
  for (final sip in sips) {
    if (!sip.isActive || sip.amountMinor <= 0) continue;
    var date = sip.nextDueDate;
    var amount = sip.amountMinor;
    var nextStep = _yearLater(sip.stepUpFrom ?? sip.startDate);
    final steps = sip.stepUpBps != null || sip.stepUpMinor != null;
    for (var i = 0; i < count; i++) {
      final end = sip.endDate;
      if (end != null && date.isAfter(end)) break;
      var stepped = false;
      var guard = 0;
      while (steps && !date.isBefore(nextStep) && guard < 50) {
        amount = sip.stepUpBps != null
            ? amount + (amount * sip.stepUpBps! + 5000) ~/ 10000
            : amount + sip.stepUpMinor!;
        nextStep = _yearLater(nextStep);
        stepped = true;
        guard++;
      }
      all.add(SipPayment(
        sipId: sip.id,
        date: date,
        amountMinor: amount,
        steppedUp: stepped,
        fromAccountId: sip.accountId,
      ));
      date = nextOccurrence(
          date, sip.frequency, sip.intervalCount, sip.startDate.day);
    }
  }
  all.sort((a, b) => a.date.compareTo(b.date));
  return all.take(count).toList();
}
