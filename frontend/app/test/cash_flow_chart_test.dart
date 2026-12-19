import 'package:family_finance/models/cash_flow_chart.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the step follows the length of the period', () {
    expect(flowStepFor(DateTime(2026, 12, 1), DateTime(2026, 12, 31)),
        FlowStep.day);
    expect(flowStepFor(DateTime(2026, 10, 1), DateTime(2026, 12, 19)),
        FlowStep.week);
    expect(flowStepFor(DateTime(2026, 1, 1), DateTime(2026, 12, 19)),
        FlowStep.month);
  });

  test('this month so far shows the whole month, later days marked future',
      () {
    final buckets = flowBuckets(
      start: DateTime(2026, 12, 1),
      end: DateTime(2026, 12, 19),
      today: DateTime(2026, 12, 19, 21),
      rows: [
        (DateTime(2026, 12, 5), false, 2690000),
        (DateTime(2026, 12, 5), false, 10000),
        (DateTime(2026, 12, 1), true, 8500000),
        (DateTime(2026, 11, 30), false, 999), // outside
      ],
    );
    expect(buckets, hasLength(31));
    expect(buckets[4].expenses, 2700000);
    expect(buckets[0].income, 8500000);
    expect(buckets[18].future, isFalse);
    expect(buckets[19].future, isTrue);
    expect(busiestBucket(buckets)!.start, DateTime(2026, 12, 5));
  });

  test('last month is just that month', () {
    final buckets = flowBuckets(
      start: DateTime(2026, 11, 1),
      end: DateTime(2026, 11, 30),
      today: DateTime(2026, 12, 19),
      rows: const [],
    );
    expect(buckets, hasLength(30));
    expect(buckets.any((b) => b.future), isFalse);
    expect(busiestBucket(buckets), isNull);
  });

  test('weeks run Monday to Sunday and are cut at the ends', () {
    final buckets = flowBuckets(
      start: DateTime(2026, 10, 1), // a Thursday
      end: DateTime(2026, 12, 19), // a Saturday
      today: DateTime(2026, 12, 19),
      rows: [(DateTime(2026, 10, 4), false, 100), (DateTime(2026, 10, 5), false, 50)],
    );
    expect(buckets.first.start, DateTime(2026, 10, 1));
    expect(buckets.first.end, DateTime(2026, 10, 4));
    expect(buckets.first.expenses, 100);
    expect(buckets[1].start, DateTime(2026, 10, 5));
    expect(buckets[1].expenses, 50);
    expect(buckets.last.end, DateTime(2026, 12, 19));
    final days = buckets.fold<int>(
        0, (s, b) => s + b.end.difference(b.start).inDays + 1);
    expect(days, 80);
  });

  test('a year is twelve months, cut at today', () {
    final buckets = flowBuckets(
      start: DateTime(2026, 1, 1),
      end: DateTime(2026, 12, 19),
      today: DateTime(2026, 12, 19),
      rows: [(DateTime(2026, 12, 19), true, 5), (DateTime(2026, 2, 28), false, 7)],
    );
    expect(buckets, hasLength(12));
    expect(buckets.last.end, DateTime(2026, 12, 19));
    expect(buckets.last.income, 5);
    expect(buckets[1].expenses, 7);
  });
}
