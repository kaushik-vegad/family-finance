import 'package:flutter_test/flutter_test.dart';
import 'package:family_finance/models/credit_card_statement.dart';
import 'package:family_finance/models/loan.dart';
import 'package:family_finance/models/recurring_transaction.dart';
import 'package:family_finance/models/reminders.dart';

final today = DateTime(2026, 12, 10);

CreditCardStatement statement({
  String account = 'card',
  DateTime? due,
  int remaining = 500000,
  StatementStatus status = StatementStatus.unpaid,
}) =>
    CreditCardStatement(
      id: 's',
      accountId: account,
      householdId: 'h',
      periodStart: DateTime(2026, 11, 1),
      periodEnd: DateTime(2026, 11, 30),
      statementDate: DateTime(2026, 11, 30),
      dueDate: due ?? DateTime(2026, 12, 12),
      totalMinor: 500000,
      minimumDueMinor: 25000,
      currencyCode: 'INR',
      paidMinor: 0,
      remainingMinor: remaining,
      minimumPaid: false,
      status: status,
    );

Loan loan({
  String account = 'loan',
  DateTime? due,
  int? emi = 1000000,
  bool closed = false,
  int balance = -5000000,
}) =>
    Loan(
      accountId: account,
      householdId: 'h',
      name: 'Car loan',
      currencyCode: 'INR',
      kind: LoanKind.values.firstWhere((k) => k != LoanKind.lent),
      principalMinor: 10000000,
      annualRateBps: 900,
      balanceMinor: balance,
      startDate: DateTime(2025, 1, 1),
      isClosed: closed,
      emiMinor: emi,
      nextDueDate: due ?? DateTime(2026, 12, 15),
    );

RecurringTransaction recurring({
  String type = 'expense',
  String account = 'bank',
  String? transferTo,
  DateTime? next,
  bool active = true,
  bool autoPost = true,
  String? description = 'Rent',
}) =>
    RecurringTransaction(
      id: 'r',
      householdId: 'h',
      type: type,
      accountId: account,
      transferAccountId: transferTo,
      amountMinor: 2000000,
      currencyCode: 'INR',
      category: 'Housing',
      description: description,
      frequency: 'monthly',
      intervalCount: 1,
      startDate: DateTime(2026, 1, 1),
      endDate: null,
      nextDueDate: next ?? DateTime(2026, 12, 11),
      autoPost: autoPost,
      isActive: active,
    );

List<Reminder> build({
  int window = 7,
  List<CreditCardStatement> statements = const [],
  List<Loan> loans = const [],
  List<RecurringTransaction> items = const [],
}) =>
    buildReminders(
      today: today,
      windowDays: window,
      statements: statements,
      loans: loans,
      recurring: items,
      accountNames: const {'card': 'HDFC card'},
    );

void main() {
  test('a card bill due soon is reminded, in days', () {
    final result = build(statements: [statement()]);
    expect(result.length, 1);
    expect(result.first.title, 'HDFC card bill');
    expect(result.first.daysUntil, 2);
    expect(result.first.kind, ReminderKind.cardBill);
    expect(result.first.isUrgent, isTrue);
  });

  test('paid or empty statements and far-off dues are left out', () {
    expect(build(statements: [statement(status: StatementStatus.paid)]), isEmpty);
    expect(build(statements: [statement(remaining: 0)]), isEmpty);
    expect(build(statements: [statement(due: DateTime(2026, 12, 30))]), isEmpty);
  });

  test('an overdue statement shows as overdue, first', () {
    final result = build(statements: [
      statement(due: DateTime(2026, 12, 8)),
    ], items: [
      recurring(),
    ]);
    expect(result.first.isOverdue, isTrue);
    expect(result.first.daysUntil, -2);
  });

  test('loan EMIs are reminded unless closed, repaid or without an EMI', () {
    expect(build(loans: [loan()]).single.title, 'Car loan EMI');
    expect(build(loans: [loan(closed: true)]), isEmpty);
    expect(build(loans: [loan(balance: 0)]), isEmpty);
    expect(build(loans: [loan(emi: null)]), isEmpty);
    expect(build(loans: [loan(due: DateTime(2027, 1, 20))]), isEmpty);
  });

  test('recurring expenses are reminded, income is not', () {
    final result = build(items: [
      recurring(),
      recurring(type: 'income', description: 'Salary'),
      recurring(active: false, description: 'Old'),
    ]);
    expect(result.map((r) => r.title), ['Rent']);
    expect(result.single.detail, 'Posts automatically');
    expect(
      build(items: [recurring(autoPost: false)]).single.detail,
      'You need to post this',
    );
  });

  test('a card or loan paid by a recurring transfer is not reminded twice', () {
    final result = build(
      statements: [statement()],
      loans: [loan()],
      items: [
        recurring(type: 'transfer', transferTo: 'card', description: 'Card pay'),
        recurring(type: 'transfer', transferTo: 'loan', description: 'EMI pay'),
      ],
    );
    expect(result.map((r) => r.title).toSet(), {'Card pay', 'EMI pay'});
  });

  test('sorted by date and counted when urgent', () {
    final result = build(
      window: 30,
      statements: [statement(due: DateTime(2026, 12, 25))],
      loans: [loan()],
      items: [recurring()],
    );
    expect(result.map((r) => r.daysUntil), [1, 5, 15]);
    expect(urgentCount(result), 1);
  });
}
