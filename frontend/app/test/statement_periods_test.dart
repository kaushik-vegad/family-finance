import 'package:flutter_test/flutter_test.dart';
import 'package:family_finance/models/credit_card_statement.dart';

void main() {
  group('buildMonthlyPeriods', () {
    test('calendar months when no closing day', () {
      final p = buildMonthlyPeriods(DateTime(2026, 12, 9), null, count: 3);
      expect(p[0].start, DateTime(2026, 12, 1));
      expect(p[0].end, DateTime(2026, 12, 31));
      expect(p[1].start, DateTime(2026, 11, 1));
      expect(p[1].end, DateTime(2026, 11, 30));
      expect(p[2].end, DateTime(2026, 10, 31));
      expect(p[0].label, 'Dec 2026');
    });

    test('billing cycle before the closing day', () {
      final p = buildMonthlyPeriods(DateTime(2026, 12, 9), 25, count: 3);
      expect(p[0].start, DateTime(2026, 11, 26));
      expect(p[0].end, DateTime(2026, 12, 25));
      expect(p[1].start, DateTime(2026, 10, 26));
      expect(p[1].end, DateTime(2026, 11, 25));
    });

    test('billing cycle after the closing day moves to the next cycle', () {
      final p = buildMonthlyPeriods(DateTime(2026, 12, 28), 25, count: 2);
      expect(p[0].start, DateTime(2026, 12, 26));
      expect(p[0].end, DateTime(2027, 1, 25));
      expect(p[1].end, DateTime(2026, 12, 25));
    });

    test('periods are contiguous with no gaps or overlaps', () {
      final p = buildMonthlyPeriods(DateTime(2026, 3, 31), 31, count: 6);
      for (var i = 0; i < p.length - 1; i++) {
        final next = DateTime(p[i + 1].end.year, p[i + 1].end.month,
            p[i + 1].end.day + 1);
        expect(p[i].start, next);
      }
    });
  });

  group('buildAnnualPeriods', () {
    test('financial year runs April to March', () {
      final p = buildAnnualPeriods(DateTime(2026, 12, 9), count: 2);
      expect(p[0].label, 'Financial year 2026-27');
      expect(p[0].start, DateTime(2026, 4, 1));
      expect(p[0].end, DateTime(2027, 3, 31));
    });

    test('before April the current financial year started last year', () {
      final p = buildAnnualPeriods(DateTime(2026, 2, 1), count: 1);
      expect(p[0].label, 'Financial year 2025-26');
    });

    test('calendar years follow the financial years', () {
      final p = buildAnnualPeriods(DateTime(2026, 12, 9), count: 2);
      expect(p[2].label, 'Calendar year 2026');
      expect(p[2].end, DateTime(2026, 12, 31));
    });
  });
}
