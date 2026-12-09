import 'package:flutter_test/flutter_test.dart';
import 'package:family_finance/models/credit_card_statement.dart';

void main() {
  group('parseMinorUnits', () {
    test('parses whole and decimal amounts without rounding errors', () {
      expect(parseMinorUnits('1234'), 123400);
      expect(parseMinorUnits('1234.5'), 123450);
      expect(parseMinorUnits('1,234.56'), 123456);
      expect(parseMinorUnits('0.07'), 7);
      expect(parseMinorUnits(' 10 '), 1000);
      expect(parseMinorUnits('19.99'), 1999);
    });

    test('rejects invalid input', () {
      expect(parseMinorUnits(''), isNull);
      expect(parseMinorUnits('abc'), isNull);
      expect(parseMinorUnits('-5'), isNull);
      expect(parseMinorUnits('1.234'), isNull);
      expect(parseMinorUnits('1.'), isNull);
    });
  });

  test('minorToInputText round-trips with parseMinorUnits', () {
    for (final minor in [0, 5, 100, 123456, 99999999]) {
      expect(parseMinorUnits(minorToInputText(minor)), minor);
    }
  });

  group('statement parsing', () {
    test('maps view columns and status', () {
      final statement = CreditCardStatement.fromJson({
        'id': 's1',
        'account_id': 'a1',
        'household_id': 'h1',
        'statement_period_start': '2026-11-01',
        'statement_period_end': '2026-11-30',
        'statement_date': '2026-11-30',
        'payment_due_date': '2026-12-20',
        'total_amount_minor': 100000,
        'minimum_due_minor': 5000,
        'currency_code': 'INR',
        'paid_minor': 30000,
        'remaining_minor': 70000,
        'minimum_paid': true,
        'status': 'partially_paid',
        'last_payment_date': '2026-12-05',
        'notes': null,
      });
      expect(statement.status, StatementStatus.partiallyPaid);
      expect(statement.minimumPaid, isTrue);
      expect(statement.dueDate, DateTime(2026, 12, 20));
      expect(statement.lastPaymentDate, DateTime(2026, 12, 5));
      expect(statement.paidFraction, closeTo(0.3, 1e-9));
    });

    test('unknown status falls back to unpaid; fraction is clamped', () {
      expect(statementStatusFromString('whatever'), StatementStatus.unpaid);
      expect(statementStatusFromString('overdue'), StatementStatus.overdue);
      expect(statementStatusFromString('paid'), StatementStatus.paid);
    });
  });

  test('toDbDate pads month and day', () {
    expect(toDbDate(DateTime(2026, 3, 7)), '2026-03-07');
  });

  group('suggestStatementDates', () {
    test('uses the most recent closing day and the next due day', () {
      final s = suggestStatementDates(DateTime(2026, 12, 9), 25, 15);
      expect(s.statementDate, DateTime(2026, 11, 25));
      expect(s.periodEnd, DateTime(2026, 11, 25));
      expect(s.periodStart, DateTime(2026, 10, 26));
      expect(s.dueDate, DateTime(2026, 12, 15));
    });

    test('closing day already passed this month', () {
      final s = suggestStatementDates(DateTime(2026, 12, 28), 25, 10);
      expect(s.statementDate, DateTime(2026, 12, 25));
      expect(s.dueDate, DateTime(2027, 1, 10));
    });

    test('handles short months and year boundaries', () {
      final s = suggestStatementDates(DateTime(2026, 3, 5), 31, 20);
      expect(s.statementDate, DateTime(2026, 2, 28));
      expect(s.periodStart, DateTime(2026, 2, 1));
      expect(s.dueDate, DateTime(2026, 3, 20));

      final y = suggestStatementDates(DateTime(2027, 1, 5), 25, 15);
      expect(y.statementDate, DateTime(2026, 12, 25));
      expect(y.dueDate, DateTime(2027, 1, 15));
    });
  });
}
