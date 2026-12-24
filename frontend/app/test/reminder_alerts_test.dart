import 'package:family_finance/models/reminder_alerts.dart';
import 'package:family_finance/models/reminders.dart';
import 'package:flutter_test/flutter_test.dart';

Reminder due(String title, DateTime date,
        {bool autoPost = false, String? id}) =>
    Reminder(
      kind: ReminderKind.recurring,
      title: title,
      date: date,
      daysUntil: 0,
      amountMinor: 100000,
      currencyCode: 'INR',
      recurringId: id ?? title,
      autoPost: autoPost,
    );

List<ReminderAlert> alerts(List<Reminder> reminders, DateTime now) =>
    buildAlerts(
      reminders: reminders,
      now: now,
      hour: 9,
      money: (minor, currency) => 'Rs ${minor ~/ 100}',
    );

void main() {
  final evening = DateTime(2026, 12, 10, 20);

  test('the day before, on the day, and once after', () {
    final list = alerts([due('Rent', DateTime(2026, 12, 12))], evening);
    expect([for (final a in list) a.at], [
      DateTime(2026, 12, 11, 9),
      DateTime(2026, 12, 12, 9),
      DateTime(2026, 12, 13, 9),
    ]);
    expect(list[0].title, 'Rent is due tomorrow');
    expect(list[1].title, 'Rent is due today');
    expect(list[2].title, 'Rent was due yesterday');
    expect(list[0].body, 'Rs 1000');
  });

  test('nothing for an hour that has passed', () {
    final list = alerts([due('Rent', DateTime(2026, 12, 10))], evening);
    expect([for (final a in list) a.title], ['Rent was due yesterday']);
  });

  test('what posts by itself is not called missed', () {
    final list = alerts(
        [due('SIP', DateTime(2026, 12, 12), autoPost: true)], evening);
    expect(list.length, 2);
  });

  test('several on one morning make one message', () {
    final list = alerts([
      due('Rent', DateTime(2026, 12, 11)),
      due('Card bill', DateTime(2026, 12, 12)),
    ], evening);
    expect(list.first.title, '2 payments to look at');
    expect(list.first.body, 'Today: Rent Rs 1000\nTomorrow: Card bill Rs 1000');
  });

  test('the same payment from two workspaces is mentioned once', () {
    final list = alerts([
      due('Rent', DateTime(2026, 12, 12), id: 'x'),
      due('Rent', DateTime(2026, 12, 12), id: 'x'),
    ], evening);
    expect(list.first.title, 'Rent is due tomorrow');
  });

  test('works over the end of a month and a year', () {
    final list = alerts(
        [due('EMI', DateTime(2027, 1, 1))], DateTime(2026, 12, 30, 20));
    expect(list.first.at, DateTime(2026, 12, 31, 9));
    expect(list.first.title, 'EMI is due tomorrow');
  });

  test('hours read the way people say them', () {
    expect(alertHourLabel(9), '9 am');
    expect(alertHourLabel(12), '12 noon');
    expect(alertHourLabel(18), '6 pm');
  });
}
