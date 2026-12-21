import 'package:family_finance/models/recurring_transaction.dart';
import 'package:family_finance/models/sip_schedule.dart';
import 'package:flutter_test/flutter_test.dart';

RecurringTransaction sip({
  String id = 'a',
  int amount = 1000000,
  DateTime? start,
  DateTime? next,
  int? bps,
  int? stepMinor,
  DateTime? stepFrom,
  bool active = true,
}) =>
    RecurringTransaction(
      id: id,
      householdId: 'h',
      type: 'transfer',
      accountId: 'bank',
      transferAccountId: 'fund',
      amountMinor: amount,
      currencyCode: 'INR',
      category: 'SIP',
      description: null,
      frequency: 'monthly',
      intervalCount: 1,
      startDate: start ?? DateTime(2025, 4, 5),
      endDate: null,
      nextDueDate: next ?? DateTime(2027, 1, 5),
      autoPost: true,
      isActive: active,
      stepUpBps: bps,
      stepUpMinor: stepMinor,
      stepUpFrom: stepFrom,
    );

void main() {
  test('monthly payments on the same day', () {
    final list = upcomingSipPayments([sip()]);
    expect(list.map((p) => p.date), [
      DateTime(2027, 1, 5),
      DateTime(2027, 2, 5),
      DateTime(2027, 3, 5),
      DateTime(2027, 4, 5),
    ]);
    expect(list.every((p) => p.amountMinor == 1000000), isTrue);
  });

  test('goes up 10% a year after the last step-up, like the database', () {
    // Started April 2025, last went up April 2026: next rise April 2027.
    final list = upcomingSipPayments(
        [sip(bps: 1000, stepFrom: DateTime(2026, 4, 5))]);
    expect(list.map((p) => p.amountMinor), [1000000, 1000000, 1000000, 1100000]);
    expect(list.last.steppedUp, isTrue);
    expect(list.first.steppedUp, isFalse);
  });

  test('a fixed step-up adds the amount', () {
    final list = upcomingSipPayments([
      sip(stepMinor: 50000, stepFrom: DateTime(2026, 2, 5)),
    ]);
    expect(list.map((p) => p.amountMinor), [1000000, 1050000, 1050000, 1050000]);
  });

  test('soonest first across SIPs; paused ones left out', () {
    final list = upcomingSipPayments([
      // Each SIP keeps the day it started on.
      sip(
          id: 'a',
          start: DateTime(2026, 1, 20),
          next: DateTime(2027, 1, 20),
          amount: 200000),
      sip(id: 'b', next: DateTime(2027, 1, 5)),
      sip(id: 'c', active: false, next: DateTime(2027, 1, 1)),
    ]);
    expect(list.map((p) => p.sipId), ['b', 'a', 'b', 'a']);
  });
}
