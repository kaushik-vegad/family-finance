// Reminders: what is due soon.
//
// Pure Dart (no Flutter or Supabase imports) so the rules can be unit tested.
// Amounts are integer minor units (paise/cents).
//
// Three things are reminded about:
//   * unpaid credit-card statements, on their due date,
//   * loan EMIs, on their next due date,
//   * recurring expenses and transfers that are due.
// A card or loan that already has an active recurring payment is reminded
// about through that payment only, so nothing shows up twice (the same rule
// the safe-to-spend forecast uses).

import 'cash_forecast.dart' show daysBetween, forecastDate;
import 'credit_card_statement.dart';
import 'loan.dart';
import 'recurring_transaction.dart';

enum ReminderKind { cardBill, loanEmi, recurring }

class Reminder {
  const Reminder({
    required this.kind,
    required this.title,
    required this.date,
    required this.daysUntil,
    required this.amountMinor,
    required this.currencyCode,
    this.detail,
    this.accountIds = const [],
    this.recurringId,
    this.autoPost = false,
    this.fromAccountId,
  });

  final ReminderKind kind;
  final String title;
  final DateTime date;

  /// Whole days from today; negative when overdue.
  final int daysUntil;
  final int amountMinor;
  final String currencyCode;
  final String? detail;

  /// The accounts it touches: the card, the loan, or a recurring payment's
  /// from and to accounts.
  final List<String> accountIds;

  /// For a recurring payment: its schedule, and whether it posts by itself.
  final String? recurringId;
  final bool autoPost;

  /// Where the money is paid from, when known.
  final String? fromAccountId;

  /// Stays the same for one occurrence, so "Later" can hide just that one.
  String get key =>
      '${kind.name}:${recurringId ?? accountIds.join(',')}:'
      '${date.year}-${date.month}-${date.day}';

  bool get isOverdue => daysUntil < 0;
  bool get isUrgent => daysUntil <= 2;
}

String _recurringTitle(RecurringTransaction item) {
  final description = item.description?.trim() ?? '';
  if (description.isNotEmpty) return description;
  if (item.category.trim().isNotEmpty) return item.category.trim();
  return item.isTransfer ? 'Transfer' : 'Payment';
}

/// Everything due from today (and anything overdue) up to [windowDays] ahead,
/// soonest first. Overdue items come first.
List<Reminder> buildReminders({
  required DateTime today,
  required int windowDays,
  required List<CreditCardStatement> statements,
  required List<Loan> loans,
  required List<RecurringTransaction> recurring,
  required Map<String, String> accountNames,
}) {
  final start = forecastDate(today);
  final end = DateTime(start.year, start.month, start.day + windowDays);

  final coveredAccounts = <String>{
    for (final item in recurring)
      if (item.isActive &&
          item.type == 'transfer' &&
          item.transferAccountId != null)
        item.transferAccountId!,
  };

  final result = <Reminder>[];

  for (final statement in statements) {
    if (statement.status == StatementStatus.paid) continue;
    if (statement.remainingMinor <= 0) continue;
    if (coveredAccounts.contains(statement.accountId)) continue;
    final due = forecastDate(statement.dueDate);
    if (due.isAfter(end)) continue;
    final name = accountNames[statement.accountId] ?? '';
    result.add(Reminder(
      kind: ReminderKind.cardBill,
      title: name.isEmpty ? 'Card bill' : '$name bill',
      date: due,
      daysUntil: daysBetween(start, due),
      amountMinor: statement.remainingMinor,
      currencyCode: statement.currencyCode,
      accountIds: [statement.accountId],
    ));
  }

  for (final loan in loans) {
    if (loan.isClosed || loan.isRepaid || !loan.isLiability) continue;
    if (!loan.hasInstalments || loan.nextDueDate == null) continue;
    if (coveredAccounts.contains(loan.accountId)) continue;
    final due = forecastDate(loan.nextDueDate!);
    if (due.isAfter(end)) continue;
    result.add(Reminder(
      kind: ReminderKind.loanEmi,
      title: '${loan.name} ${loan.interestOnly ? 'interest' : 'EMI'}',
      date: due,
      daysUntil: daysBetween(start, due),
      amountMinor: loan.emiMinor!,
      currencyCode: loan.currencyCode,
      detail: switch (loan.autoBill) {
        true => 'Goes on the card automatically',
        false => 'Check it with the statement and add it',
        null => null,
      },
      autoPost: loan.autoBill == true,
      accountIds: [loan.accountId],
      fromAccountId: loan.payFromAccountId,
    ));
  }

  for (final item in recurring) {
    if (!item.isActive || item.amountMinor <= 0) continue;
    if (item.type == 'income') continue;
    final due = forecastDate(item.nextDueDate);
    if (due.isAfter(end)) continue;
    result.add(Reminder(
      kind: ReminderKind.recurring,
      title: _recurringTitle(item),
      date: due,
      daysUntil: daysBetween(start, due),
      amountMinor: item.amountMinor,
      currencyCode: item.currencyCode,
      detail: item.autoPost ? 'Posts automatically' : 'You need to post this',
      recurringId: item.id,
      autoPost: item.autoPost,
      fromAccountId: item.accountId,
      accountIds: [
        item.accountId,
        if (item.transferAccountId != null) item.transferAccountId!,
      ],
    ));
  }

  result.sort((a, b) {
    final byDate = a.date.compareTo(b.date);
    if (byDate != 0) return byDate;
    return a.title.compareTo(b.title);
  });
  return result;
}

/// How many reminders are overdue or due within the next two days.
int urgentCount(List<Reminder> reminders) =>
    reminders.where((r) => r.isUrgent).length;
