import 'package:flutter_test/flutter_test.dart';
import 'package:family_finance/models/recurring_transaction.dart';

RecurringTransaction make({
  String frequency = 'monthly',
  int interval = 1,
  DateTime? start,
  DateTime? end,
  DateTime? next,
  bool active = true,
}) {
  final s = start ?? DateTime(2026, 1, 5);
  return RecurringTransaction(
    id: 'r1',
    householdId: 'h1',
    type: 'expense',
    accountId: 'a1',
    transferAccountId: null,
    amountMinor: 120000,
    currencyCode: 'INR',
    category: 'Rent',
    description: null,
    frequency: frequency,
    intervalCount: interval,
    startDate: s,
    endDate: end,
    nextDueDate: next ?? s,
    autoPost: true,
    isActive: active,
  );
}

void main() {
  group('ordinal', () {
    test('handles the usual suffixes', () {
      expect(ordinal(1), '1st');
      expect(ordinal(2), '2nd');
      expect(ordinal(3), '3rd');
      expect(ordinal(4), '4th');
      expect(ordinal(21), '21st');
      expect(ordinal(22), '22nd');
      expect(ordinal(31), '31st');
    });

    test('11, 12 and 13 use th', () {
      expect(ordinal(11), '11th');
      expect(ordinal(12), '12th');
      expect(ordinal(13), '13th');
    });
  });

  group('scheduleLabel', () {
    test('monthly', () {
      expect(make().scheduleLabel, 'Every month on the 5th');
      expect(make(interval: 3).scheduleLabel, 'Every 3 months on the 5th');
    });

    test('weekly', () {
      expect(make(frequency: 'weekly').scheduleLabel, 'Every week');
      expect(make(frequency: 'weekly', interval: 2).scheduleLabel,
          'Every 2 weeks');
    });

    test('yearly', () {
      expect(make(frequency: 'yearly', start: DateTime(2026, 3, 5))
              .scheduleLabel,
          'Every year on 5 March');
    });
  });

  group('due dates', () {
    final today = DateTime(2026, 12, 10);

    test('due today or earlier while active', () {
      expect(make(next: DateTime(2026, 12, 10)).isDue(today), isTrue);
      expect(make(next: DateTime(2026, 12, 1)).isDue(today), isTrue);
      expect(make(next: DateTime(2026, 12, 11)).isDue(today), isFalse);
    });

    test('a stopped schedule is never due', () {
      expect(make(next: DateTime(2026, 12, 1), active: false).isDue(today),
          isFalse);
    });

    test('labels', () {
      expect(make(next: DateTime(2026, 12, 10)).dueLabel(today), 'Due today');
      expect(make(next: DateTime(2026, 12, 11)).dueLabel(today),
          'Due tomorrow');
      expect(make(next: DateTime(2026, 12, 15)).dueLabel(today),
          'Due in 5 days');
      expect(make(next: DateTime(2026, 12, 9)).dueLabel(today),
          'Overdue by 1 day');
      expect(make(next: DateTime(2026, 12, 7)).dueLabel(today),
          'Overdue by 3 days');
    });

    test('finished means stopped after passing the end date', () {
      expect(
          make(
                  end: DateTime(2026, 6, 5),
                  next: DateTime(2026, 7, 5),
                  active: false)
              .isFinished,
          isTrue);
      expect(make(active: false).isFinished, isFalse);
    });
  });

  test('fromJson reads the database columns', () {
    final item = RecurringTransaction.fromJson({
      'id': 'x',
      'household_id': 'h',
      'transaction_type': 'transfer',
      'account_id': 'a',
      'transfer_account_id': 'b',
      'amount_minor': 50000,
      'currency_code': 'INR',
      'category_name': 'Transfer',
      'description': null,
      'frequency': 'weekly',
      'interval_count': 2,
      'start_date': '2026-12-01',
      'end_date': null,
      'next_due_date': '2026-12-15',
      'auto_post': false,
      'is_active': true,
    });
    expect(item.isTransfer, isTrue);
    expect(item.amountMinor, 50000);
    expect(item.nextDueDate, DateTime(2026, 12, 15));
    expect(item.autoPost, isFalse);
    expect(item.endDate, isNull);
  });

  test('scheduleDescription matches the label on a schedule', () {
    expect(
      scheduleDescription(
          frequency: 'monthly', intervalCount: 1, startDate: DateTime(2027, 1, 10)),
      'Every month on the 10th',
    );
    expect(
      scheduleDescription(
          frequency: 'monthly', intervalCount: 11, startDate: DateTime(2026, 12, 10)),
      'Every 11 months on the 10th',
    );
  });

  group('month ends', () {
    test('the first repeat is shortened to fit its month', () {
      expect(firstRepeatDate(DateTime(2027, 1, 31), 'monthly'),
          DateTime(2027, 2, 28));
      expect(firstRepeatDate(DateTime(2027, 1, 15), 'monthly'),
          DateTime(2027, 2, 15));
      expect(firstRepeatDate(DateTime(2027, 12, 31), 'monthly'),
          DateTime(2028, 1, 31));
      expect(firstRepeatDate(DateTime(2028, 2, 29), 'yearly'),
          DateTime(2029, 2, 28));
      expect(firstRepeatDate(DateTime(2026, 12, 28), 'weekly'),
          DateTime(2027, 1, 4));
    });

    test('the day it is meant for is kept and shown', () {
      final item = RecurringTransaction.fromJson({
        'id': 'r',
        'household_id': 'h',
        'account_id': 'a',
        'amount_minor': 100,
        'frequency': 'monthly',
        'interval_count': 1,
        'start_date': '2027-02-28',
        'next_due_date': '2027-02-28',
        'anchor_day': 31,
      });
      expect(item.dueDay, 31);
      expect(item.scheduleLabel, 'Every month on the 31st');
    });
  });
}
