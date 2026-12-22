import '../models/account_rules.dart';
import '../models/money_format.dart';
import 'package:intl/intl.dart';
import '../theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';

import '../models/cash_forecast.dart'
    show daysBetween, forecastDate, nextOccurrence;
import '../models/credit_card_statement.dart'
    show minorToInputText, parseMinorUnits;
import '../models/loan.dart';
import '../models/loan_math.dart';
import '../models/loan_prepayment.dart';
import '../models/loan_rate_change.dart';
import 'transaction_details_screen.dart';
import '../models/loan_history.dart';
import '../services/loan_service.dart';
import '../widgets/skeleton.dart';
import '../widgets/load_on_scroll.dart';

String _money(int minor, String currency) {
  final value = minor / 100;
  try {
    return moneyFormat(currency, decimalDigits: 0)
        .format(value);
  } catch (_) {
    return '$currency ${value.toStringAsFixed(0)}';
  }
}

String _date(DateTime value) => DateFormat('d MMM yyyy').format(value);

const _goodColor = AppColors.positive;
const _badColor = AppColors.negative;

Widget _dropdown<T>({
  required String label,
  required T value,
  required List<DropdownMenuItem<T>> items,
  required ValueChanged<T?>? onChanged,
}) {
  return InputDecorator(
    decoration: InputDecoration(
      labelText: label,
      border: const OutlineInputBorder(),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
    ),
    child: DropdownButtonHideUnderline(
      child: DropdownButton<T>(
        isExpanded: true,
        value: value,
        items: items,
        onChanged: onChanged,
      ),
    ),
  );
}

Widget _textField(
  TextEditingController controller,
  String label, {
  bool number = false,
  String? helper,
  ValueChanged<String>? onChanged,
  int maxLength = 0,
}) {
  return TextField(
    controller: controller,
    onChanged: onChanged,
    maxLength: maxLength > 0 ? maxLength : null,
    keyboardType: number
        ? const TextInputType.numberWithOptions(decimal: true)
        : TextInputType.text,
    textCapitalization:
        number ? TextCapitalization.none : TextCapitalization.sentences,
    decoration: InputDecoration(
      labelText: label,
      helperText: helper,
      border: const OutlineInputBorder(),
    ),
  );
}

/// The amount field of a payment sheet: large, with the currency sign.
Widget _bigAmount(
  TextEditingController controller,
  String label,
  String currency, {
  ValueChanged<String>? onChanged,
}) {
  return TextField(
    controller: controller,
    onChanged: onChanged,
    keyboardType: const TextInputType.numberWithOptions(decimal: true),
    style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800),
    decoration: InputDecoration(
      labelText: label,
      prefixText: '${currencySymbol(currency)} ',
    ),
  );
}

/// "₹85,790 available" for an account in [accounts].
String? _availableIn(List<Map<String, dynamic>> accounts, String? id) {
  for (final a in accounts) {
    if (a['id']?.toString() != id) continue;
    final balance = (a['current_balance_minor'] as num?)?.toInt();
    if (balance == null) return null;
    final currency = a['currency_code']?.toString() ?? 'INR';
    if (a['account_type'] == 'credit_card') {
      final limit = (a['credit_limit_minor'] as num?)?.toInt();
      return limit == null
          ? null
          : '${_money(limit + balance, currency)} limit left';
    }
    return '${_money(balance, currency)} available';
  }
  return null;
}

/// Loans, card EMIs, money borrowed and money lent.
class LoansScreen extends StatefulWidget {
  const LoansScreen({
    super.key,
    required this.householdId,
    required this.accounts,
    required this.role,
    required this.onChanged,
    this.openAddOnStart = false,
    this.openAddLent = false,
    this.openLoanId,
  });

  /// Opens the add form as soon as the screen shows (from Add account).
  final bool openAddOnStart;

  /// With [openAddOnStart]: the form starts on "I lent".
  final bool openAddLent;

  /// Opens this one's details once loaded (tapped on Accounts).
  final String? openLoanId;

  final String householdId;
  final List<Map<String, dynamic>> accounts;
  final String role;

  /// Called after something was saved, so balances elsewhere can refresh.
  final Future<void> Function() onChanged;

  @override
  State<LoansScreen> createState() => _LoansScreenState();
}

class _LoansScreenState extends State<LoansScreen> {
  final LoanService _service = LoanService();

  bool _loading = true;
  bool _busy = false;
  String? _error;
  List<Map<String, dynamic>> _details = [];
  String? _currency;
  bool _showRepaid = false;

  bool get _canEdit => widget.role != 'viewer';
  DateTime get _today => forecastDate(DateTime.now());

  List<Loan> get _loans => LoanService.combine(widget.accounts, _details);

  @override
  void initState() {
    super.initState();
    _load();
    if (widget.openAddOnStart && _canEdit) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _add(lent: widget.openAddLent);
      });
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = _details.isEmpty;
      _error = null;
    });
    try {
      final details = await _service.loadDetails(widget.householdId);
      if (!mounted) return;
      setState(() {
        _details = details;
        _loading = false;
      });
      _openRequested();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = LoanService.describeError(error);
        _loading = false;
      });
    }
  }

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  void _showProblem(String text) {
    if (!mounted) return;
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Something went wrong'),
        content: SelectableText(text),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  /// True when the last save failed, so the loan page is not opened over
  /// the message that says why.
  bool _lastRunFailed = false;

  Future<void> _run(Future<void> Function() action, {String? success}) async {
    if (_busy) return;
    setState(() => _busy = true);
    _lastRunFailed = false;
    try {
      await action();
      await widget.onChanged();
      await _load();
      if (success != null) _toast(success);
    } catch (error) {
      _lastRunFailed = true;
      _showProblem('Could not save: ${LoanService.describeError(error)}');
      await widget.onChanged();
      await _load();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // ---------------------------------------------------------------------
  // Actions
  // ---------------------------------------------------------------------

  Future<void> _add({bool lent = false}) async {
    final result = await showDialog<_NewLoanInput>(
      context: context,
      builder: (_) => _AddLoanDialog(accounts: widget.accounts, lent: lent),
    );
    if (result == null) return;

    await _run(() async {
      final outstanding = result.isNew ? 0 : result.outstandingMinor;
      final id = await _service.create(
        householdId: widget.householdId,
        name: result.name,
        kind: result.kind,
        currency: result.currency,
        outstandingMinor: outstanding,
        principalMinor: result.principalMinor,
        annualRateBps: result.rateBps,
        tenureMonths: result.months,
        emiMinor: result.emiMinor,
        startDate: result.startDate,
        nextDueDate: result.nextDue,
        payFromAccountId: result.accountId,
        counterparty: result.counterparty,
        notes: result.notes,
      );
      if (result.isNew) {
        final created = Loan(
          accountId: id,
          householdId: widget.householdId,
          name: result.name,
          currencyCode: result.currency,
          kind: result.kind,
          principalMinor: result.principalMinor,
          annualRateBps: result.rateBps,
          balanceMinor: 0,
          startDate: result.startDate,
          isClosed: false,
        );
        await _service.recordStart(
          loan: created,
          otherAccountId: result.accountId,
          date: result.startDate,
        );
      }
    }, success: '${result.name} added.');
  }

  Future<void> _pay(Loan loan) async {
    final result = await _showSheet<_PaymentInput>(
        context, _PaymentDialog(loan: loan, accounts: widget.accounts));
    if (result == null) return;
    await _run(
      () => _service.recordPayment(
        loan: loan,
        otherAccountId: result.accountId,
        date: result.date,
        principalMinor: result.principalMinor,
        interestMinor: result.interestMinor,
        newNextDue: result.advanceDue ? result.nextDue : null,
      ),
      success: loan.isLiability ? 'Payment recorded.' : 'Repayment recorded.',
    );
  }

  /// Closing a loan moves its money: what is left is paid off from an
  /// account (or, for money lent, comes back into one or is written off),
  /// so the loan ends at zero. Only a loan already at zero just closes.
  Future<void> _closeLoan(Loan loan) async {
    if (loan.outstandingMinor <= 0) {
      await _run(() => _service.setClosed(loan.accountId, true),
          success: 'Closed: nothing was left to pay.');
      return;
    }
    if (loan.isLiability) {
      final input = await showDialog<_PayOffInput>(
        context: context,
        builder: (_) => _PayOffDialog(loan: loan, accounts: widget.accounts),
      );
      if (input == null) return;
      await _run(
        () => _service.payOff(
          loan: loan,
          fromAccountId: input.accountId,
          date: input.date,
          amountMinor: input.amountMinor,
          interestMinor: input.interestMinor,
          chargesMinor: input.chargesMinor,
        ),
        success: 'Paid off and closed.',
      );
    } else {
      final input = await showDialog<_SettleInput>(
        context: context,
        builder: (_) => _SettleDialog(loan: loan, accounts: widget.accounts),
      );
      if (input == null) return;
      await _run(
        () => _service.settleLent(
          loan: loan,
          date: input.date,
          intoAccountId: input.accountId,
          writeOff: input.writeOff,
        ),
        success: input.writeOff ? 'Written off and closed.' : 'Settled.',
      );
    }
  }

  Future<void> _payExtra(Loan loan) async {
    final input = await _showSheet<_ExtraInput>(
        context, _PayExtraDialog(loan: loan, accounts: widget.accounts));
    if (input == null) return;
    await _run(
      () => _service.prepay(
        loan: loan,
        fromAccountId: input.accountId,
        date: input.date,
        amountMinor: input.amountMinor,
        chargesMinor: input.chargesMinor,
        newEmiMinor: input.newEmiMinor,
      ),
      success: input.newEmiMinor == null
          ? 'Extra payment saved. The EMI stays; the loan ends sooner.'
          : 'Extra payment saved. The EMI is now '
              '${_money(input.newEmiMinor!, loan.currencyCode)}.',
    );
  }

  Future<void> _changeRate(Loan loan) async {
    final result = await showDialog<_RateInput>(
      context: context,
      builder: (_) => _RateChangeDialog(loan: loan),
    );
    if (result == null) return;
    await _run(
      () => _service.recordRateChange(
        loan: loan,
        effectiveDate: result.effectiveDate,
        newRateBps: result.rateBps,
        keepEmi: result.keepEmi,
        newEmiMinor: result.emiMinor,
        newTenureMonths: result.tenureMonths,
      ),
      success: result.keepEmi
          ? 'New rate saved. The EMI stays the same.'
          : 'New rate saved. The EMI is now '
              '${_money(result.emiMinor!, loan.currencyCode)}.',
    );
  }

  Future<void> _edit(Loan loan) async {
    final result = await showDialog<_EditInput>(
      context: context,
      builder: (_) => _EditLoanDialog(loan: loan),
    );
    if (result == null) return;
    await _run(
      () => _service.updateTerms(
        accountId: loan.accountId,
        annualRateBps: result.rateBps,
        tenureMonths: result.months,
        emiMinor: result.emiMinor,
        nextDueDate: result.nextDue,
        counterparty: result.counterparty,
        notes: result.notes,
      ),
      success: 'Saved.',
    );
  }

  bool _openedRequested = false;

  /// The loan tapped on Accounts, opened once it has loaded.
  void _openRequested() {
    final id = widget.openLoanId;
    if (id == null || _openedRequested) return;
    final loan = _loans.where((l) => l.accountId == id).firstOrNull;
    if (loan == null) return;
    _openedRequested = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _openDetails(loan);
    });
  }

  /// The loan's own page. An action chosen there (record a payment, pay
  /// extra, edit…) runs here as before, then the page opens again with the
  /// fresh figures, so the person stays on the loan.
  Future<void> _openDetails(Loan loan) async {
    final action = await Navigator.of(context).push<_DetailAction>(
      MaterialPageRoute<_DetailAction>(
        builder: (_) => _LoanDetailsDialog(
          loan: loan,
          canEdit: _canEdit,
          accounts: widget.accounts,
          service: _service,
        ),
      ),
    );
    if (action == null || !mounted) return;
    _lastRunFailed = false;
    await _runDetailAction(loan, action);
    if (!mounted || _lastRunFailed) return;
    final fresh =
        _loans.where((l) => l.accountId == loan.accountId).firstOrNull;
    if (fresh != null) await _openDetails(fresh);
  }

  Future<void> _runDetailAction(Loan loan, _DetailAction action) async {
    switch (action) {
      case _DetailAction.pay:
        await _pay(loan);
      case _DetailAction.edit:
        await _edit(loan);
      case _DetailAction.extra:
        await _payExtra(loan);
      case _DetailAction.rate:
        await _changeRate(loan);
      case _DetailAction.close:
        await _closeLoan(loan);
      case _DetailAction.reopen:
        await _run(() => _service.setClosed(loan.accountId, false),
            success: 'Reopened.');
    }
  }

  // ---------------------------------------------------------------------
  // Screen
  // ---------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      floatingActionButton: _canEdit && !_loading && _error == null
          ? FloatingActionButton(
              onPressed: _busy ? null : _add,
              tooltip: 'Add loan or EMI',
              shape: const CircleBorder(),
              child: const Icon(Icons.add, size: 28),
            )
          : null,
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_loading) return const SkeletonPage(SkeletonLayout.cards);
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.cloud_off_outlined, size: 40),
              const SizedBox(height: 12),
              Text(_error!, textAlign: TextAlign.center),
              const SizedBox(height: 12),
              FilledButton(onPressed: _load, child: const Text('Try again')),
            ],
          ),
        ),
      );
    }

    final all = _loans;
    final currencies = <String>{for (final l in all) l.currencyCode}.toList()
      ..sort();
    final currency = currencies.contains(_currency)
        ? _currency!
        : (currencies.isEmpty ? 'INR' : currencies.first);
    final inCurrency = [
      for (final l in all)
        if (l.currencyCode == currency) l,
    ];
    final active = [
      for (final l in inCurrency)
        if (!l.isClosed && !l.isRepaid) l,
    ];
    final finished = [
      for (final l in inCurrency)
        if (l.isClosed || l.isRepaid) l,
    ];
    final totals = summariseLoans(active);
    final today = _today;

    int byDue(Loan a, Loan b) {
      final da = a.nextDueDate;
      final db = b.nextDueDate;
      if (da == null && db == null) return a.name.compareTo(b.name);
      if (da == null) return 1;
      if (db == null) return -1;
      return da.compareTo(db);
    }

    final owing = [
      for (final l in active)
        if (l.kind == LoanKind.bankLoan || l.kind == LoanKind.cardEmi) l,
    ]..sort(byDue);
    final borrowed = [
      for (final l in active)
        if (l.kind == LoanKind.borrowed) l,
    ]..sort(byDue);
    final lent = [
      for (final l in active)
        if (l.kind == LoanKind.lent) l,
    ]..sort(byDue);

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 900),
        child: RefreshIndicator(
          onRefresh: _load,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
            children: [
              const ScreenTitle(
                title: 'Loans & EMIs',
                subtitle: 'What you owe and what is owed to you.',
              ),
              const SizedBox(height: 14),
              if (currencies.length > 1)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: DropdownButton<String>(
                      value: currency,
                      items: [
                        for (final c in currencies)
                          DropdownMenuItem(value: c, child: Text(c)),
                      ],
                      onChanged: (value) => setState(() => _currency = value),
                    ),
                  ),
                ),
              if (all.isEmpty)
                _emptyCard()
              else ...[
                _totalsRow(totals, currency),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<bool>(
                    showSelectedIcon: false,
                    segments: [
                      ButtonSegment(
                          value: false,
                          label: Text('Running ${active.length}')),
                      ButtonSegment(
                          value: true,
                          label: Text('Closed ${finished.length}')),
                    ],
                    selected: {_showRepaid},
                    onSelectionChanged: (v) =>
                        setState(() => _showRepaid = v.first),
                  ),
                ),
                if (_showRepaid) ...[
                  const SizedBox(height: 12),
                  if (finished.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      child: Text('Nothing closed yet.',
                          style: TextStyle(color: AppColors.inkSoft)),
                    ),
                  for (final l in finished) _loanCard(l, today),
                ] else ...[
                if (owing.isNotEmpty || borrowed.isNotEmpty) ...[
                  _sectionTitle('You owe'),
                  for (final l in [...owing, ...borrowed]) _loanCard(l, today),
                ],
                if (lent.isNotEmpty) ...[
                  _sectionTitle('Owed to you'),
                  for (final l in lent) _loanCard(l, today),
                ],
                if (active.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      'Tap a loan for EMIs, history, pay extra or pay off.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                          color: AppColors.inkSoft, fontSize: 12.5),
                    ),
                  ),
                if (active.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    child: Text(
                      'Nothing outstanding right now.',
                      style: TextStyle(color: AppColors.inkSoft),
                    ),
                  ),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _emptyCard() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'No loans yet',
              style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
            ),
            const SizedBox(height: 8),
            Text(
              'Add a home, car or personal loan, a credit-card EMI, or money '
              'you borrowed from or lent to someone. You will see what is '
              'left to pay, a repayment schedule, and how much interest a '
              'part payment would save.',
              style: TextStyle(color: AppColors.inkSoft),
            ),
          ],
        ),
      ),
    );
  }

  Widget _totalsRow(LoanTotals totals, String currency) {
    Widget figure(String label, int minor, Color color) => Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label,
                  style: const TextStyle(
                      color: AppColors.inkSoft, fontSize: 12.5)),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(_money(minor, currency),
                    style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 17,
                        color: color)),
              ),
            ],
          ),
        );
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        gradient: AppGradients.heroSoft,
        borderRadius: BorderRadius.circular(22),
      ),
      child: Row(
        children: [
          figure('You owe', totals.owedMinor,
              totals.owedMinor > 0 ? _badColor : AppColors.ink),
          figure('Owed to you', totals.lentMinor,
              totals.lentMinor > 0 ? _goodColor : AppColors.ink),
          figure('EMIs a month', totals.monthlyEmiMinor, AppColors.ink),
        ],
      ),
    );
  }

  Widget _sectionTitle(String text) {
    return Padding(
      padding: const EdgeInsets.only(top: 18, bottom: 10, left: 4),
      child: Text(text,
          style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
    );
  }

  /// "14% reducing", "10.5%", "no interest".
  String _rateWords(Loan loan) {
    if (loan.annualRateBps <= 0) return 'no interest';
    final rate = (loan.annualRateBps / 100)
        .toStringAsFixed(2)
        .replaceAll(RegExp(r'0+$'), '')
        .replaceAll(RegExp(r'\.$'), '');
    return loan.hasInstalments ? '$rate% reducing' : '$rate%';
  }

  /// The line under the name: what kind, and the rate or when it began.
  String _loanSubtitle(Loan loan) {
    if (loan.isLiability) {
      final kind = loanKindLabel(loan.kind);
      final who = loan.counterparty?.trim() ?? '';
      return [
        who.isEmpty ? kind : who,
        _rateWords(loan),
      ].join(' · ');
    }
    return 'Lent on ${DateFormat('d MMM').format(loan.startDate)} · '
        '${_rateWords(loan)}';
  }

  /// The line under the bar: the next EMI, or what came back so far.
  (String, bool) _loanLine(Loan loan, DateTime today) {
    final currency = loan.currencyCode;
    if (loan.isClosed || loan.isRepaid) {
      return (
        loan.isRepaid
            ? '${loan.isLiability ? 'Paid off' : 'Paid back in full'} · '
                '${_money(loan.principalMinor, currency)}'
            : 'Closed',
        false
      );
    }
    if (!loan.isLiability) {
      final back = loan.principalMinor - loan.outstandingMinor;
      final due = loan.dueLabel(today);
      return (
        [
          back > 0
              ? 'Paid back ${_money(back, currency)} so far'
              : 'Nothing paid back yet',
          if (due != null) due.toLowerCase(),
        ].join(' · '),
        due != null && due.startsWith('Overdue')
      );
    }
    final next = loan.nextDueDate;
    if (!loan.hasInstalments || next == null) {
      final due = loan.dueLabel(today);
      return (due ?? 'No EMI set', due != null && due.startsWith('Overdue'));
    }
    final overdue = daysBetween(forecastDate(today), next) < 0;
    final schedule = loan.remainingSchedule(today);
    final end = schedule.payoffDate;
    return (
      [
        '${overdue ? 'EMI overdue' : 'Next EMI'} '
            '${_money(loan.emiMinor!, currency)} on '
            '${DateFormat('d MMM').format(next)}',
        if (schedule.paysOff) '${schedule.months} left',
        if (end != null) 'ends ${DateFormat('MMM yyyy').format(end)}',
      ].join(' · '),
      overdue
    );
  }

  Widget _loanCard(Loan loan, DateTime today) {
    final done = loan.isClosed || loan.isRepaid;
    final (line, warn) = _loanLine(loan, today);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Container(
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(20),
          boxShadow: appCardShadow,
        ),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(20),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => _openDetails(loan),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(loan.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 15)),
                            Text(_loanSubtitle(loan),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    color: AppColors.inkSoft,
                                    fontSize: 12.5)),
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(
                            done
                                ? (loan.isClosed && !loan.isRepaid
                                    ? 'Closed'
                                    : 'Repaid')
                                : _money(
                                    loan.outstandingMinor, loan.currencyCode),
                            style: const TextStyle(
                                fontWeight: FontWeight.w700, fontSize: 15),
                          ),
                          if (loan.principalMinor > 0)
                            Text(
                              'of ${_money(loan.principalMinor, loan.currencyCode)}',
                              style: const TextStyle(
                                  color: AppColors.inkSoft, fontSize: 12),
                            ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: loan.repaidFraction.clamp(0.0, 1.0),
                      minHeight: 8,
                      color: loan.isLiability
                          ? AppColors.positive
                          : const Color(0xFF0369A1),
                      backgroundColor: const Color(0xFFF0EFFA),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    line,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: warn ? FontWeight.w700 : FontWeight.w400,
                      color: warn ? _badColor : AppColors.inkSoft,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

}

// ===========================================================================
// Add a loan
// ===========================================================================

class _NewLoanInput {
  const _NewLoanInput({
    required this.kind,
    required this.name,
    required this.counterparty,
    required this.isNew,
    required this.outstandingMinor,
    required this.principalMinor,
    required this.rateBps,
    required this.months,
    required this.emiMinor,
    required this.startDate,
    required this.nextDue,
    required this.accountId,
    required this.currency,
    required this.notes,
  });

  final LoanKind kind;
  final String name;
  final String? counterparty;
  final bool isNew;
  final int outstandingMinor;
  final int principalMinor;
  final int rateBps;
  final int? months;
  final int? emiMinor;
  final DateTime startDate;
  final DateTime? nextDue;
  final String accountId;
  final String currency;
  final String? notes;
}

const _assetTypes = {'bank', 'cash', 'wallet'};

class _AddLoanDialog extends StatefulWidget {
  const _AddLoanDialog({required this.accounts, this.lent = false});

  final List<Map<String, dynamic>> accounts;

  /// Start on "I lent".
  final bool lent;

  @override
  State<_AddLoanDialog> createState() => _AddLoanDialogState();
}

class _AddLoanDialogState extends State<_AddLoanDialog> {
  final _name = TextEditingController();
  final _who = TextEditingController();
  final _amount = TextEditingController();
  final _original = TextEditingController();
  final _rate = TextEditingController();
  final _months = TextEditingController();
  final _emi = TextEditingController();
  final _notes = TextEditingController();

  LoanKind _kind = LoanKind.bankLoan;
  bool _isNew = false;
  bool _emiTouched = false;
  String? _accountId;
  late DateTime _start;
  late DateTime _next;
  String? _error;

  @override
  void initState() {
    super.initState();
    _start = forecastDate(DateTime.now());
    _next = nextOccurrence(_start, 'monthly', 1, _start.day);
    if (widget.lent) _kind = LoanKind.lent;
    _syncAccount();
  }

  @override
  void dispose() {
    for (final c in [_name, _who, _amount, _original, _rate, _months, _emi, _notes]) {
      c.dispose();
    }
    super.dispose();
  }

  bool get _hasInstalments =>
      _kind == LoanKind.bankLoan || _kind == LoanKind.cardEmi;

  List<Map<String, dynamic>> get _eligible => [
        for (final account in widget.accounts)
          if (_kind == LoanKind.cardEmi
              ? account['account_type'] == 'credit_card'
              : _assetTypes.contains(account['account_type']))
            account,
      ];

  void _syncAccount() {
    final ids = [for (final a in _eligible) a['id'].toString()];
    if (_accountId == null || !ids.contains(_accountId)) {
      _accountId = ids.isEmpty ? null : ids.first;
    }
  }

  String get _accountLabel {
    switch (_kind) {
      case LoanKind.cardEmi:
        return 'Credit card';
      case LoanKind.lent:
        return 'Lent from / repaid into';
      case LoanKind.borrowed:
        return 'Received in / repaid from';
      case LoanKind.bankLoan:
        return 'Received in / paid from';
    }
  }

  String get _whoLabel {
    switch (_kind) {
      case LoanKind.cardEmi:
        return 'Bank (optional)';
      case LoanKind.lent:
        return 'Lent to';
      case LoanKind.borrowed:
        return 'Borrowed from';
      case LoanKind.bankLoan:
        return 'Lender (optional)';
    }
  }

  void _recalcEmi() {
    if (_emiTouched || !_hasInstalments) return;
    final amount = parseMinorUnits(_amount.text.trim());
    final rate = parseRateBps(_rate.text);
    final months = int.tryParse(_months.text.trim());
    if (amount == null || amount <= 0 || rate == null || months == null) {
      return;
    }
    if (months < 1 || months > 600) return;
    _emi.text = minorToInputText(
      emiMinor(principalMinor: amount, annualRateBps: rate, months: months),
    );
  }

  Future<DateTime?> _pick(DateTime initial) {
    final today = forecastDate(DateTime.now());
    return showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(today.year - 30, 1, 1),
      lastDate: DateTime(today.year + 40, 12, 31),
    );
  }

  void _save() {
    final name = _name.text.trim();
    final amount = parseMinorUnits(_amount.text.trim());
    final rate = parseRateBps(_rate.text);
    final accountId = _accountId;
    String? fail;

    if (name.isEmpty) {
      fail = 'Give it a name, like "Home loan" or "Money to Ravi".';
    } else if (amount == null || amount <= 0) {
      fail = _isNew
          ? 'Enter the amount.'
          : 'Enter how much is still outstanding.';
    } else if (rate == null) {
      fail = 'Enter the interest rate as a number such as 9.5, or leave it empty.';
    } else if (accountId == null) {
      fail = _kind == LoanKind.cardEmi
          ? 'Add a credit card account first.'
          : 'Add a bank, cash or wallet account first.';
    }

    int? months;
    int? emi;
    var principal = amount ?? 0;
    if (fail == null && _hasInstalments) {
      final monthsText = _months.text.trim();
      if (monthsText.isNotEmpty) {
        months = int.tryParse(monthsText);
        if (months == null || months < 1 || months > 600) {
          fail = 'Months must be between 1 and 600.';
        }
      }
      final emiText = _emi.text.trim();
      if (fail == null && emiText.isNotEmpty) {
        emi = parseMinorUnits(emiText);
        if (emi == null || emi <= 0) fail = 'Enter the EMI as an amount.';
      }
    }
    if (fail == null && !_isNew) {
      final originalText = _original.text.trim();
      if (originalText.isNotEmpty) {
        final original = parseMinorUnits(originalText);
        if (original == null || original < (amount ?? 0)) {
          fail = 'The original amount cannot be less than what is outstanding.';
        } else {
          principal = original;
        }
      }
    }
    if (fail == null && emi != null && (amount ?? 0) > 0) {
      final interest = monthlyInterestMinor(amount!, rate ?? 0);
      if (emi <= interest) {
        fail = 'The EMI is not even enough to cover the monthly interest.';
      }
    }
    if (fail != null) {
      setState(() => _error = fail);
      return;
    }

    final account = widget.accounts
        .firstWhere((a) => a['id'].toString() == accountId);
    Navigator.of(context).pop(_NewLoanInput(
      kind: _kind,
      name: name,
      counterparty: _who.text.trim().isEmpty ? null : _who.text.trim(),
      isNew: _isNew,
      outstandingMinor: amount!,
      principalMinor: principal,
      rateBps: rate!,
      months: months,
      emiMinor: emi,
      startDate: _start,
      nextDue: emi != null ? _next : null,
      accountId: accountId!,
      currency: account['currency_code']?.toString() ?? 'INR',
      notes: _notes.text.trim().isEmpty ? null : _notes.text.trim(),
    ));
  }

  /// "EMI ₹12,601 · total interest ₹1,56,060 · ends Dec 2029", from what
  /// is typed so far; null until amount, months and EMI are known.
  String? get _summary {
    if (!_hasInstalments) return null;
    final amount = parseMinorUnits(_amount.text.trim());
    final months = int.tryParse(_months.text.trim());
    final emi = parseMinorUnits(_emi.text.trim());
    if (amount == null || amount <= 0 || months == null || months < 1) {
      return null;
    }
    if (emi == null || emi <= 0) return null;
    final interest = emi * months - amount;
    final end = DateTime(_next.year, _next.month + months - 1, _next.day);
    final currency = widget.accounts.isEmpty
        ? 'INR'
        : widget.accounts.first['currency_code']?.toString() ?? 'INR';
    return 'EMI ${_money(emi, currency)} · total interest '
        '${_money(interest < 0 ? 0 : interest, currency)} · ends '
        '${DateFormat('MMM yyyy').format(end)}';
  }

  Widget _label(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Text(text,
            style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: AppColors.inkSoft)),
      );

  Widget _box(String label, TextEditingController c,
          {bool number = false,
          String? hint,
          String? helper,
          int? maxLength,
          ValueChanged<String>? onChanged}) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _label(label),
          TextField(
            controller: c,
            maxLength: maxLength,
            textCapitalization:
                number ? TextCapitalization.none : TextCapitalization.words,
            keyboardType: number
                ? const TextInputType.numberWithOptions(decimal: true)
                : TextInputType.text,
            decoration: InputDecoration(
                hintText: hint,
                helperText: helper,
                helperMaxLines: 2,
                counterText: ''),
            onChanged: onChanged,
          ),
        ],
      );

  Widget _pair(Widget a, Widget b) => Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: a),
          const SizedBox(width: 10),
          Expanded(child: b),
        ],
      );

  Widget _dateBox(String label, DateTime value, ValueChanged<DateTime> set) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _label(label),
          InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: () async {
              final picked = await _pick(value);
              if (picked != null) setState(() => set(picked));
            },
            child: InputDecorator(
              decoration: const InputDecoration(
                  suffixIcon: Icon(Icons.event_outlined, size: 18)),
              child: Text(_date(value)),
            ),
          ),
        ],
      );

  @override
  Widget build(BuildContext context) {
    final eligible = _eligible;
    final lent = _kind == LoanKind.lent;
    final amountLabel = _isNew
        ? (lent ? 'Amount lent' : 'Amount')
        : (lent ? 'Still owed to you' : 'Outstanding now');
    final summary = _summary;
    final phone = MediaQuery.sizeOf(context).width < 600;
    void setKind(LoanKind kind) => setState(() {
          _kind = kind;
          _emiTouched = false;
          _error = null;
          _syncAccount();
        });

    final body = Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 8, 16, 0),
          child: Row(
            children: [
              IconButton(
                tooltip: 'Close',
                onPressed: () => Navigator.of(context).pop(),
                icon: const Icon(Icons.close),
              ),
              Expanded(
                child: Text(lent ? 'Money I lent' : 'New loan',
                    style: const TextStyle(
                        fontSize: 18, fontWeight: FontWeight.w700)),
              ),
            ],
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SegmentedButton<bool>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(value: false, label: Text('I borrowed')),
                    ButtonSegment(value: true, label: Text('I lent')),
                  ],
                  selected: {lent},
                  onSelectionChanged: (v) =>
                      setKind(v.first ? LoanKind.lent : LoanKind.bankLoan),
                ),
                if (!lent) ...[
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final k in const [
                        LoanKind.bankLoan,
                        LoanKind.cardEmi,
                        LoanKind.borrowed,
                      ])
                        _dayChip(loanKindLabel(k), _kind == k, () => setKind(k)),
                    ],
                  ),
                ],
                const SizedBox(height: 14),
                _pair(
                  _box('Name', _name,
                      hint: lent ? 'e.g. Loan to Rahul' : 'e.g. Car loan',
                      maxLength: 80),
                  _box(lent ? 'Who' : _whoLabel.replaceAll(' (optional)', ''),
                      _who,
                      hint: lent ? 'Rahul' : 'HDFC Bank', maxLength: 100),
                ),
                const SizedBox(height: 14),
                _pair(
                  _box(amountLabel, _amount,
                      number: true,
                      hint: '0',
                      onChanged: (_) => setState(_recalcEmi)),
                  _box('Interest a year', _rate,
                      number: true,
                      hint: '0',
                      helper: lent ? 'Leave 0 for a friend' : 'Reducing balance, %',
                      onChanged: (_) => setState(_recalcEmi)),
                ),
                if (_hasInstalments) ...[
                  const SizedBox(height: 14),
                  _pair(
                    _box(_isNew ? 'Months' : 'Months left', _months,
                        number: true,
                        hint: '60',
                        onChanged: (_) => setState(_recalcEmi)),
                    _box('EMI', _emi,
                        number: true,
                        hint: 'Worked out',
                        onChanged: (_) => setState(() => _emiTouched = true)),
                  ),
                  const SizedBox(height: 14),
                  _dateBox('Next EMI on', _next, (d) => _next = d),
                  if (summary != null) ...[
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF7F3FF),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Text(
                        '$summary\nThe EMI is worked out from amount, rate and '
                        'months; change it to match your bank.',
                        style: const TextStyle(fontSize: 13, height: 1.45),
                      ),
                    ),
                  ],
                ],
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(lent ? 'Already lent earlier' : 'Already running',
                              style: const TextStyle(
                                  fontWeight: FontWeight.w700, fontSize: 14.5)),
                          Text(
                            lent
                                ? 'Do not move money now; only record what is owed'
                                : 'Started earlier; some EMIs are already paid',
                            style: const TextStyle(
                                color: AppColors.inkSoft, fontSize: 12.5),
                          ),
                        ],
                      ),
                    ),
                    Switch(
                      value: !_isNew,
                      onChanged: (v) => setState(() => _isNew = !v),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                if (!_isNew)
                  _box('Original amount (optional)', _original,
                      number: true,
                      helper: 'Shows how much has been repaid so far.')
                else
                  _dateBox(lent ? 'Lent on' : 'Started on', _start,
                      (d) => _start = d),
                const SizedBox(height: 14),
                _label(_accountLabel),
                if (eligible.isEmpty)
                  Text(
                    _kind == LoanKind.cardEmi
                        ? 'You need a credit card account first.'
                        : 'You need a bank, cash or wallet account first.',
                    style: const TextStyle(color: _badColor, fontSize: 13),
                  )
                else
                  DropdownButtonFormField<String?>(
                    initialValue: _accountId,
                    isExpanded: true,
                    items: [
                      for (final a in eligible)
                        DropdownMenuItem(
                          value: a['id'].toString(),
                          child: Text(
                            '${a['name']} · ${_money((a['current_balance_minor'] as num?)?.toInt() ?? 0, a['currency_code']?.toString() ?? 'INR')} available',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: (value) => setState(() => _accountId = value),
                  ),
                const SizedBox(height: 6),
                Text(
                  _isNew
                      ? (lent
                          ? 'The money moves out of this account now. Lending '
                              'is a transfer, not spending.'
                          : _kind == LoanKind.cardEmi
                              ? 'The amount moves off your card into this EMI.'
                              : 'The money comes into this account now.')
                      : 'Only the loan is recorded; account balances do not '
                          'change. Payments come from this account.',
                  style:
                      const TextStyle(color: AppColors.inkSoft, fontSize: 12),
                ),
                const SizedBox(height: 14),
                _box('Notes (optional)', _notes, maxLength: 500),
                if (_error != null) ...[
                  const SizedBox(height: 8),
                  DialogErrorText(_error!),
                ],
              ],
            ),
          ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
            child: SizedBox(
              width: double.infinity,
              height: 50,
              child: FilledButton(
                onPressed: _save,
                style: FilledButton.styleFrom(
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16))),
                child: const Text('Save',
                    style:
                        TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
              ),
            ),
          ),
        ),
      ],
    );
    if (phone) {
      return Dialog.fullscreen(
          backgroundColor: AppColors.background, child: body);
    }
    return Dialog(
      backgroundColor: AppColors.background,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560, maxHeight: 820),
        child: body,
      ),
    );
  }
}

// ===========================================================================
// Record a payment
// ===========================================================================

class _PaymentInput {
  const _PaymentInput({
    required this.accountId,
    required this.date,
    required this.principalMinor,
    required this.interestMinor,
    required this.advanceDue,
    required this.nextDue,
  });

  final String accountId;
  final DateTime date;
  final int principalMinor;
  final int interestMinor;
  final bool advanceDue;
  final DateTime? nextDue;
}

class _PaymentDialog extends StatefulWidget {
  const _PaymentDialog({required this.loan, required this.accounts});

  final Loan loan;
  final List<Map<String, dynamic>> accounts;

  @override
  State<_PaymentDialog> createState() => _PaymentDialogState();
}

class _PaymentDialogState extends State<_PaymentDialog> {
  final _amount = TextEditingController();
  final _interest = TextEditingController();
  final _fee = TextEditingController();
  bool _interestTouched = false;
  bool _showSplit = false;
  bool _advance = true;
  String? _accountId;
  late DateTime _when;
  String? _error;

  Loan get _loan => widget.loan;

  @override
  void initState() {
    super.initState();
    _when = forecastDate(DateTime.now());
    final suggested = _loan.isLiability
        ? (_loan.emiMinor != null && _loan.emiMinor! < _loan.outstandingMinor
            ? _loan.emiMinor!
            : null)
        : null;
    if (suggested != null) _amount.text = minorToInputText(suggested);
    _recalcInterest();

    final ids = [for (final a in _eligible) a['id'].toString()];
    final preferred = _loan.payFromAccountId;
    _accountId = preferred != null && ids.contains(preferred)
        ? preferred
        : (ids.isEmpty ? null : ids.first);
  }

  @override
  void dispose() {
    _amount.dispose();
    _interest.dispose();
    _fee.dispose();
    super.dispose();
  }

  /// "EMI 10 of 12", when the loan's length is known.
  String? get _emiNumber {
    final tenure = _loan.tenureMonths;
    if (tenure == null || tenure <= 0 || !_loan.hasInstalments) return null;
    final schedule = _loan.remainingSchedule(DateTime.now());
    if (!schedule.paysOff) return null;
    final number = tenure - schedule.months + 1;
    if (number < 1 || number > tenure) return null;
    return 'EMI $number of $tenure';
  }

  List<Map<String, dynamic>> get _eligible => [
        for (final account in widget.accounts)
          if (_loan.kind == LoanKind.cardEmi
              ? account['account_type'] == 'credit_card'
              : _assetTypes.contains(account['account_type']))
            account,
      ];

  void _recalcInterest() {
    if (_interestTouched) return;
    final amount = parseMinorUnits(_amount.text.trim());
    if (amount == null || amount <= 0) {
      _interest.text = '';
      return;
    }
    final split = splitPayment(
      paymentMinor: amount,
      outstandingMinor: _loan.outstandingMinor,
      annualRateBps: _loan.annualRateBps,
    );
    _interest.text =
        split.interestMinor > 0 ? minorToInputText(split.interestMinor) : '';
  }

  DateTime? get _followingDue {
    final due = _loan.nextDueDate;
    if (due == null || !_loan.hasInstalments) return null;
    return nextOccurrence(due, 'monthly', 1, due.day);
  }

  void _save() {
    final total = parseMinorUnits(_amount.text.trim());
    final interestText = _interest.text.trim();
    final interest = interestText.isEmpty ? 0 : parseMinorUnits(interestText);
    final feeText = _fee.text.trim();
    final fee = feeText.isEmpty ? 0 : parseMinorUnits(feeText);
    String? fail;
    if (fee == null || fee < 0) {
      fail = 'The late fee must be an amount, or empty.';
    } else if (total == null || total <= 0) {
      fail = 'Enter the amount paid.';
    } else if (interest == null) {
      fail = 'Enter the interest part as an amount, or leave it empty.';
    } else if (interest > total) {
      fail = 'The interest part cannot be more than the amount.';
    } else if (total - interest > _loan.outstandingMinor) {
      fail = 'That is more than what is outstanding '
          '(${_money(_loan.outstandingMinor, _loan.currencyCode)}).';
    } else if (_accountId == null) {
      fail = 'Choose an account.';
    } else if (_loan.isLiability) {
      // The whole payment, principal and interest, leaves that account.
      final from = widget.accounts
          .where((a) => a['id'].toString() == _accountId)
          .firstOrNull;
      if (from != null) fail = overspendProblem(from, total + (fee ?? 0));
    }
    if (fail != null) {
      setState(() => _error = fail);
      return;
    }
    // A late fee or bounce charge is spending, like the interest, and is
    // paid on top of the EMI.
    Navigator.of(context).pop(_PaymentInput(
      accountId: _accountId!,
      date: _when,
      principalMinor: total! - interest!,
      interestMinor: interest + fee!,
      advanceDue: _advance && _followingDue != null,
      nextDue: _followingDue,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final liability = _loan.isLiability;
    final total = parseMinorUnits(_amount.text.trim());
    final interestText = _interest.text.trim();
    final interest = interestText.isEmpty ? 0 : parseMinorUnits(interestText);
    int? after;
    if (total != null && interest != null && interest <= total) {
      final principal = total - interest;
      after = _loan.outstandingMinor - principal;
    }
    final eligible = _eligible;

    final due = _loan.nextDueDate;
    return _SheetFrame(
      title: Text(liability
          ? '${_loan.hasInstalments ? 'Record EMI' : 'Record a payment'} · ${_loan.name}'
          : 'Record a repayment · ${_loan.name}'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          // Room for the first field's label, which sits above its box.
          padding: const EdgeInsets.only(top: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                [
                  if (_emiNumber != null) _emiNumber!,
                  if (_emiNumber == null)
                    '${_money(_loan.outstandingMinor, _loan.currencyCode)} '
                        '${liability ? 'left to pay' : 'left to receive'}',
                  if (due != null) 'due ${DateFormat('d MMM').format(due)}',
                ].join(' · '),
                style: const TextStyle(color: AppColors.inkSoft, fontSize: 13),
              ),
              const SizedBox(height: 12),
              _bigAmount(
                _amount,
                liability
                    ? (_loan.hasInstalments ? 'EMI paid' : 'Amount paid')
                    : 'Amount received',
                _loan.currencyCode,
                onChanged: (_) => setState(_recalcInterest),
              ),
              const SizedBox(height: 6),
              if (!_showSplit && total != null && interest != null)
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Principal ${_money(total - interest, _loan.currencyCode)}'
                        ' · interest ${_money(interest, _loan.currencyCode)}'
                        '${_interestTouched ? '' : ' (worked out for you)'}',
                        style: const TextStyle(
                            color: AppColors.inkSoft, fontSize: 12.5),
                      ),
                    ),
                    TextButton(
                      onPressed: () => setState(() => _showSplit = true),
                      child: const Text('Change'),
                    ),
                  ],
                ),
              if (_showSplit) ...[
                const SizedBox(height: 6),
                _textField(
                  _interest,
                  'Of which interest',
                  number: true,
                  helper: liability
                      ? 'Interest is an expense; the rest reduces the loan.'
                      : 'Interest is income; the rest reduces what is owed.',
                  onChanged: (_) => setState(() => _interestTouched = true),
                ),
              ],
              const SizedBox(height: 12),
              if (eligible.isEmpty)
                const Text('You need a suitable account first.',
                    style: TextStyle(color: _badColor))
              else
                _dropdown<String?>(
                  label: liability
                      ? (_loan.kind == LoanKind.cardEmi
                          ? 'Charged to card'
                          : 'Paid from')
                      : 'Received in',
                  value: _accountId,
                  items: [
                    for (final a in eligible)
                      DropdownMenuItem(
                        value: a['id'].toString(),
                        child: Text(a['name']?.toString() ?? 'Account'),
                      ),
                  ],
                  onChanged: (value) => setState(() => _accountId = value),
                ),
              if (_availableIn(widget.accounts, _accountId) != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4, left: 4),
                  child: Text(_availableIn(widget.accounts, _accountId)!,
                      style: const TextStyle(
                          color: AppColors.inkSoft, fontSize: 12)),
                ),
              const SizedBox(height: 12),
              const Text('Paid on',
                  style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: AppColors.inkSoft,
                      fontSize: 12.5)),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  if (due != null)
                    _dayChip('${DateFormat('d MMM').format(due)} (due date)',
                        _sameDay(_when, due), () => setState(() => _when = due)),
                  _dayChip(
                      'Today',
                      _sameDay(_when, forecastDate(DateTime.now())),
                      () => setState(
                          () => _when = forecastDate(DateTime.now()))),
                  _dayChip(
                      (due != null && _sameDay(_when, due)) ||
                              _sameDay(_when, forecastDate(DateTime.now()))
                          ? 'Pick date'
                          : _date(_when),
                      !((due != null && _sameDay(_when, due)) ||
                          _sameDay(_when, forecastDate(DateTime.now()))),
                      () async {
                    final picked = await showDatePicker(
                      context: context,
                      initialDate: _when,
                      firstDate: DateTime(_when.year - 10, 1, 1),
                      lastDate: DateTime(_when.year + 2, 12, 31),
                    );
                    if (picked != null) setState(() => _when = picked);
                  }),
                ],
              ),
              if (liability) ...[
                const SizedBox(height: 12),
                _textField(
                  _fee,
                  'Late fee or bounce charge (optional)',
                  number: true,
                  onChanged: (_) => setState(() => _error = null),
                ),
              ],
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFF7F3FF),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Text(
                  liability
                      ? 'Principal is a transfer (it lowers the loan); interest '
                          'and charges count as spending.'
                      : 'Principal comes back as a transfer; interest counts '
                          'as income.',
                  style: const TextStyle(fontSize: 13, height: 1.4),
                ),
              ),
              if (_followingDue != null)
                Row(
                  children: [
                    Expanded(
                      child: Text(
                          'Next EMI due ${_date(_followingDue!)}',
                          style: const TextStyle(fontSize: 13.5)),
                    ),
                    Switch(
                      value: _advance,
                      onChanged: (value) => setState(() => _advance = value),
                    ),
                  ],
                ),
              if (after != null) ...[
                const SizedBox(height: 8),
                Text(
                  after <= 0
                      ? 'This clears it completely.'
                      : 'Left after this: ${_money(after, _loan.currencyCode)}',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 8),
                DialogErrorText(_error!),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
            onPressed: _save,
            child: Text(total == null
                ? 'Record'
                : 'Record ${_money(total + (parseMinorUnits(_fee.text.trim()) ?? 0), _loan.currencyCode)}')),
      ],
    );
  }
}

// ===========================================================================
// Edit terms
// ===========================================================================

class _EditInput {
  const _EditInput({
    required this.rateBps,
    required this.months,
    required this.emiMinor,
    required this.nextDue,
    required this.counterparty,
    required this.notes,
  });

  final int rateBps;
  final int? months;
  final int? emiMinor;
  final DateTime? nextDue;
  final String? counterparty;
  final String? notes;
}

class _EditLoanDialog extends StatefulWidget {
  const _EditLoanDialog({required this.loan});

  final Loan loan;

  @override
  State<_EditLoanDialog> createState() => _EditLoanDialogState();
}

class _EditLoanDialogState extends State<_EditLoanDialog> {
  late final TextEditingController _who;
  late final TextEditingController _rate;
  late final TextEditingController _months;
  late final TextEditingController _emi;
  late final TextEditingController _notes;
  DateTime? _next;
  String? _error;

  @override
  void initState() {
    super.initState();
    final loan = widget.loan;
    _who = TextEditingController(text: loan.counterparty ?? '');
    _rate = TextEditingController(
        text: loan.annualRateBps > 0
            ? (loan.annualRateBps / 100).toStringAsFixed(2)
            : '');
    _months = TextEditingController(text: loan.tenureMonths?.toString() ?? '');
    _emi = TextEditingController(
        text: loan.emiMinor == null ? '' : minorToInputText(loan.emiMinor!));
    _notes = TextEditingController(text: loan.notes ?? '');
    _next = loan.nextDueDate;
  }

  @override
  void dispose() {
    for (final c in [_who, _rate, _months, _emi, _notes]) {
      c.dispose();
    }
    super.dispose();
  }

  void _save() {
    final rate = parseRateBps(_rate.text);
    final monthsText = _months.text.trim();
    final months = monthsText.isEmpty ? null : int.tryParse(monthsText);
    final emiText = _emi.text.trim();
    final emi = emiText.isEmpty ? null : parseMinorUnits(emiText);
    String? fail;
    if (rate == null) {
      fail = 'Enter the interest rate as a number such as 9.5, or leave it empty.';
    } else if (monthsText.isNotEmpty &&
        (months == null || months < 1 || months > 600)) {
      fail = 'Months must be between 1 and 600.';
    } else if (emiText.isNotEmpty && (emi == null || emi <= 0)) {
      fail = 'Enter the EMI as an amount.';
    } else if (emi != null && _next == null) {
      fail = 'Pick the next EMI date.';
    }
    if (fail != null) {
      setState(() => _error = fail);
      return;
    }
    Navigator.of(context).pop(_EditInput(
      rateBps: rate!,
      months: months,
      emiMinor: emi,
      nextDue: emi == null ? null : _next,
      counterparty: _who.text.trim().isEmpty ? null : _who.text.trim(),
      notes: _notes.text.trim().isEmpty ? null : _notes.text.trim(),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final loan = widget.loan;
    return AlertDialog(
      title: Text('Edit ${loan.name}'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          // Room for the first field's label, which sits above its box.
          padding: const EdgeInsets.only(top: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _textField(_who, 'Person or lender', maxLength: 100),
              const SizedBox(height: 4),
              _textField(_rate, 'Interest rate % per year', number: true),
              const SizedBox(height: 12),
              _textField(_months, 'Months', number: true),
              const SizedBox(height: 12),
              _textField(_emi, 'Monthly EMI (empty for none)', number: true),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: () async {
                  final today = forecastDate(DateTime.now());
                  final picked = await showDatePicker(
                    context: context,
                    initialDate: _next ?? today,
                    firstDate: DateTime(today.year - 5, 1, 1),
                    lastDate: DateTime(today.year + 40, 12, 31),
                  );
                  if (picked != null) setState(() => _next = picked);
                },
                icon: const Icon(Icons.event_outlined, size: 18),
                label: Text(_next == null
                    ? 'Pick next EMI date'
                    : 'Next EMI date: ${_date(_next!)}'),
              ),
              const SizedBox(height: 12),
              _textField(_notes, 'Notes', maxLength: 500),
              const SizedBox(height: 4),
              Text(
                'The amount outstanding comes from your payments and cannot be '
                'edited here.',
                style: TextStyle(color: AppColors.inkSoft, fontSize: 12),
              ),
              if (_error != null) ...[
                const SizedBox(height: 8),
                DialogErrorText(_error!),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}

// ===========================================================================
// Details, schedule and what-if
// ===========================================================================

enum _DetailAction { pay, extra, edit, rate, close, reopen }

class _LoanDetailsDialog extends StatefulWidget {
  const _LoanDetailsDialog({
    required this.loan,
    required this.canEdit,
    required this.accounts,
    required this.service,
  });

  final Loan loan;
  final bool canEdit;
  final List<Map<String, dynamic>> accounts;
  final LoanService service;

  @override
  State<_LoanDetailsDialog> createState() => _LoanDetailsDialogState();
}

class _LoanDetailsDialogState extends State<_LoanDetailsDialog> {
  final _lump = TextEditingController();
  final _extra = TextEditingController();
  // Upcoming EMIs shown so far: more appear as the list is scrolled.
  int _scheduleShown = 12;
  int _scheduleTotal = 0;
  bool _revealQueued = false;

  void _nearEnd(bool scrolling) {
    if (_revealQueued || _scheduleShown >= _scheduleTotal) return;
    _revealQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _revealQueued = false;
      if (mounted) setState(() => _scheduleShown += 12);
    });
  }
  List<LoanMovement>? _history;
  String? _historyError;
  List<LoanRateChangeRecord> _rates = const [];

  @override
  void initState() {
    super.initState();
    _loadHistory();
  }

  Future<void> _loadHistory() async {
    widget.service.rateChanges(widget.loan).then((rates) {
      if (mounted && rates.isNotEmpty) setState(() => _rates = rates);
    });
    try {
      final rows = await widget.service.transactionsFor(widget.loan);
      if (!mounted) return;
      setState(() => _history = loanHistory(widget.loan, rows));
    } catch (error) {
      if (!mounted) return;
      setState(() => _historyError = 'Could not load the history: $error');
    }
  }

  Map<String, dynamic>? _account(String? id) => id == null
      ? null
      : widget.accounts.where((a) => a['id'].toString() == id).firstOrNull;

  String _accountName(String? id) =>
      _account(id)?['name']?.toString() ?? 'Account';

  Future<void> _openMovement(LoanMovement movement) async {
    final row = movement.transactions.first;
    final to = row['transfer_account_id']?.toString();
    await Navigator.of(context).push<TransactionDetailsOutcome>(
      MaterialPageRoute(
        builder: (_) => TransactionDetailsScreen(
          transaction: row,
          accountName: _accountName(row['account_id']?.toString()),
          transferAccountName: to == null ? null : _accountName(to),
          accountType:
              _account(row['account_id']?.toString())?['account_type']?.toString(),
          transferAccountType: _account(to)?['account_type']?.toString(),
          householdId: widget.loan.householdId,
          canWrite: false,
          isReversed: false,
          isReversal: false,
        ),
      ),
    );
  }

  List<Widget> _rateHistorySection(Loan loan) {
    final currency = loan.currencyCode;
    return [
      const SizedBox(height: 16),
      const Text('Rate changes',
          style: TextStyle(fontWeight: FontWeight.w700)),
      const SizedBox(height: 6),
      for (final change in _rates)
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                change.newRateBps > change.oldRateBps
                    ? Icons.trending_up_rounded
                    : Icons.trending_down_rounded,
                size: 18,
                color: change.newRateBps > change.oldRateBps
                    ? _badColor
                    : _goodColor,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${rateBpsLabel(change.oldRateBps)} → '
                  '${rateBpsLabel(change.newRateBps)} from '
                  '${_date(change.effectiveDate)}. '
                  '${change.keptEmi ? 'EMI kept; tenure ${change.oldTenureMonths ?? '?'} → ${change.newTenureMonths ?? '?'} months.' : 'Tenure kept; EMI ${change.oldEmiMinor == null ? '?' : _money(change.oldEmiMinor!, currency)} → ${change.newEmiMinor == null ? '?' : _money(change.newEmiMinor!, currency)}.'}',
                  style: TextStyle(color: AppColors.ink, fontSize: 12.5),
                ),
              ),
            ],
          ),
        ),
    ];
  }

  List<Widget> _historySection(Loan loan) {
    final currency = loan.currencyCode;
    final history = _history;
    final header = <Widget>[
      const SizedBox(height: 16),
      Text(loan.isLiability ? 'History' : 'Money sent and received',
          style: const TextStyle(fontWeight: FontWeight.w700)),
      const SizedBox(height: 6),
    ];
    if (_historyError != null) {
      return [
        ...header,
        Text(_historyError!,
            style: const TextStyle(color: _badColor, fontSize: 12)),
      ];
    }
    if (history == null) {
      return [
        ...header,
        const LinearProgressIndicator(minHeight: 2),
      ];
    }
    if (history.isEmpty) {
      return [
        ...header,
        Text(
          loan.isLiability
              ? 'No payments recorded yet. Use Record payment after each EMI.'
              : 'Nothing recorded yet.',
          style: TextStyle(color: AppColors.inkSoft, fontSize: 12.5),
        ),
      ];
    }

    final out = loan.isLiability
        ? history.where((m) =>
            m.kind == LoanMovementKind.paid ||
            m.kind == LoanMovementKind.paidOff)
        : history.where((m) => m.kind == LoanMovementKind.repaid);
    final principal = out.fold<int>(0, (sum, m) => sum + m.principalMinor);
    final interest = out.fold<int>(0, (sum, m) => sum + m.interestMinor);
    final shown = history;

    return [
      ...header,
      if (out.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(
            '${loan.isLiability ? 'Paid so far' : 'Received back'}: '
            '${_money(principal + interest, currency)} '
            '(${_money(principal, currency)} principal'
            '${interest > 0 ? ', ${_money(interest, currency)} interest' : ''}) '
            'in ${out.length} ${out.length == 1 ? 'payment' : 'payments'}.',
            style: TextStyle(color: AppColors.ink, fontSize: 13),
          ),
        ),
      Container(
        decoration: BoxDecoration(
          border: Border.all(color: AppColors.outline),
          borderRadius: BorderRadius.circular(14),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            for (var i = 0; i < shown.length; i++) ...[
              if (i > 0) const Divider(height: 1, color: AppColors.outline),
              _movementRow(loan, shown[i]),
            ],
          ],
        ),
      ),
    ];
  }

  Widget _movementRow(Loan loan, LoanMovement movement) {
    final currency = loan.currencyCode;
    final incoming = movement.kind == LoanMovementKind.received ||
        movement.kind == LoanMovementKind.repaid;
    final colour = incoming ? _goodColor : AppColors.ink;
    final other = movement.otherAccountId;
    final where = other == null
        ? ''
        : ' · ${incoming ? 'into' : 'from'} ${_accountName(other)}';
    return InkWell(
      onTap: () => _openMovement(movement),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            Icon(
              incoming ? Icons.south_west_rounded : Icons.north_east_rounded,
              size: 18,
              color: incoming ? _goodColor : AppColors.violet,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(loanMovementLabel(movement.kind, loan),
                      style: const TextStyle(
                          fontWeight: FontWeight.w600, fontSize: 13.5)),
                  Text('${_date(movement.date)}$where',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style:
                          TextStyle(color: AppColors.inkSoft, fontSize: 12)),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  '${incoming ? '+' : ''}${_money(movement.totalMinor, currency)}',
                  style: TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 13.5,
                      color: colour),
                ),
                if (movement.principalMinor > 0 &&
                    (movement.interestMinor > 0 || movement.chargesMinor > 0))
                  Text(
                    [
                      _money(movement.principalMinor, currency),
                      if (movement.interestMinor > 0)
                        '${_money(movement.interestMinor, currency)} int.',
                      if (movement.chargesMinor > 0)
                        '${_money(movement.chargesMinor, currency)} charges',
                    ].join(' + '),
                    style: TextStyle(color: AppColors.inkSoft, fontSize: 11),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  void dispose() {
    _lump.dispose();
    _extra.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final loan = widget.loan;
    final currency = loan.currencyCode;
    final today = forecastDate(DateTime.now());
    final schedule = loan.remainingSchedule(today);
    final done = loan.isClosed || loan.isRepaid;

    final menu = <PopupMenuEntry<_DetailAction>>[
      if (widget.canEdit) ...[
        const PopupMenuItem(
          value: _DetailAction.edit,
          child: ListTile(
            leading: Icon(Icons.edit_outlined),
            title: Text('Edit'),
            contentPadding: EdgeInsets.zero,
          ),
        ),
        if (!done && loan.isLiability && loan.hasInstalments)
          const PopupMenuItem(
            value: _DetailAction.rate,
            child: ListTile(
              leading: Icon(Icons.percent_rounded),
              title: Text('Interest rate changed'),
              contentPadding: EdgeInsets.zero,
            ),
          ),
        if (!done)
          PopupMenuItem(
            value: _DetailAction.close,
            child: ListTile(
              leading: const Icon(Icons.task_alt_rounded),
              title: Text(
                  loan.isLiability ? 'Mark as paid off' : 'Mark as settled'),
              contentPadding: EdgeInsets.zero,
            ),
          ),
        if (loan.isClosed)
          const PopupMenuItem(
            value: _DetailAction.reopen,
            child: ListTile(
              leading: Icon(Icons.undo_rounded),
              title: Text('Reopen'),
              contentPadding: EdgeInsets.zero,
            ),
          ),
      ],
    ];

    final canPayExtra = !done && loan.isLiability && loan.hasInstalments;
    final interestPaid = (_history ?? const <LoanMovement>[])
        .fold<int>(0, (t, m) => t + m.interestMinor);
    final subline = [
      'of ${_money(loan.principalMinor, currency)} '
          '${loan.isLiability ? 'borrowed' : 'lent'}',
      if (loan.hasInstalments && !done && schedule.paysOff)
        '${schedule.months} EMI${schedule.months == 1 ? '' : 's'} left',
      if (!done && schedule.payoffDate != null && loan.hasInstalments)
        'ends ${DateFormat('MMM yyyy').format(schedule.payoffDate!)}',
      if (done) loan.isClosed ? 'closed' : 'fully repaid',
    ].join(' · ');
    final facts = <(String, String, Color)>[
      if (loan.hasInstalments && !done)
        ('Next EMI', _money(loan.emiMinor!, currency), AppColors.ink),
      if (loan.nextDueDate != null && !done)
        ('On', DateFormat('d MMM').format(loan.nextDueDate!), AppColors.ink),
      ('Interest', loan.rateLabel, AppColors.ink),
      if (interestPaid > 0)
        ('Interest paid', _money(interestPaid, currency),
            const Color(0xFFC026A3)),
    ];

    return GradientBackdrop(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          titleSpacing: 0,
          title: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(loan.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontWeight: FontWeight.w700, fontSize: 18)),
              Text(loan.subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      color: AppColors.inkSoft, fontSize: 12.5)),
            ],
          ),
          actions: [
            if (menu.isNotEmpty)
              PopupMenuButton<_DetailAction>(
                tooltip: 'More',
                icon: const Icon(Icons.more_vert),
                onSelected: (action) => Navigator.of(context).pop(action),
                itemBuilder: (_) => menu,
              ),
          ],
        ),
        // Top-aligned: a short page must not float in the middle.
        body: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: LoadOnScroll(
              onNearEnd: _nearEnd,
              ahead: 400,
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 32),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SizedBox(height: 4),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(18),
                      decoration: BoxDecoration(
                        gradient: AppGradients.heroSoft,
                        borderRadius: BorderRadius.circular(22),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                              loan.isLiability
                                  ? 'Left to pay'
                                  : 'Left to receive',
                              style: const TextStyle(
                                  color: AppColors.inkSoft, fontSize: 13)),
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerLeft,
                            child: Text(
                                _money(loan.outstandingMinor, currency),
                                style: const TextStyle(
                                    fontWeight: FontWeight.w800,
                                    fontSize: 32)),
                          ),
                          Text(subline,
                              style: const TextStyle(
                                  color: AppColors.inkSoft, fontSize: 12.5)),
                          const SizedBox(height: 12),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(4),
                            child: LinearProgressIndicator(
                              value: loan.repaidFraction.clamp(0.0, 1.0),
                              minHeight: 8,
                              backgroundColor:
                                  Colors.white.withValues(alpha: 0.8),
                              color: const Color(0xFF15803D),
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                              '${(loan.repaidFraction * 100).floor()}% '
                              '${loan.isLiability ? 'paid off' : 'received back'}',
                              style: const TextStyle(
                                  color: AppColors.inkSoft, fontSize: 12)),
                          const SizedBox(height: 14),
                          Wrap(
                            spacing: 12,
                            runSpacing: 12,
                            children: [
                              for (final (label, value, color) in facts)
                                Container(
                                  constraints:
                                      const BoxConstraints(minWidth: 96),
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 12, vertical: 9),
                                  decoration: BoxDecoration(
                                    color:
                                        Colors.white.withValues(alpha: 0.75),
                                    borderRadius: BorderRadius.circular(14),
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(label,
                                          style: const TextStyle(
                                              color: AppColors.inkSoft,
                                              fontSize: 11.5)),
                                      Text(value,
                                          style: TextStyle(
                                              fontWeight: FontWeight.w800,
                                              color: color)),
                                    ],
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    if (widget.canEdit && !done) ...[
                      const SizedBox(height: 14),
                      Row(
                        children: [
                          Expanded(
                            child: SizedBox(
                              height: 48,
                              child: FilledButton.icon(
                                onPressed: () => Navigator.of(context)
                                    .pop(_DetailAction.pay),
                                icon: const Icon(Icons.add_card_outlined),
                                label: Text(loan.isLiability
                                    ? (loan.hasInstalments
                                        ? 'Record EMI'
                                        : 'Record payment')
                                    : 'Record repayment'),
                              ),
                            ),
                          ),
                          if (canPayExtra) ...[
                            const SizedBox(width: 10),
                            Expanded(
                              child: SizedBox(
                                height: 48,
                                child: OutlinedButton.icon(
                                  style: OutlinedButton.styleFrom(
                                      backgroundColor: Colors.white),
                                  onPressed: () => Navigator.of(context)
                                      .pop(_DetailAction.extra),
                                  icon: const Icon(Icons.savings_outlined),
                                  label: const Text('Pay extra'),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ],
                    if (loan.notes != null && loan.notes!.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Text(loan.notes!,
                          style: TextStyle(color: AppColors.ink, fontSize: 13)),
                    ],
                    if (_rates.isNotEmpty) ..._rateHistorySection(loan),
                    ..._historySection(loan),
                    if (loan.hasInstalments && !done)
                      ..._scheduleSection(loan, schedule),
                    if (loan.hasInstalments && !done && schedule.paysOff)
                      ..._whatIfSection(loan, today),
                    if (!loan.hasInstalments &&
                        !done &&
                        loan.annualRateBps > 0) ...[
                      const SizedBox(height: 12),
                      Text(
                        'No EMI is set, so there is no schedule. Add an EMI '
                        'under Edit to see one.',
                        style:
                            TextStyle(color: AppColors.inkSoft, fontSize: 12),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _scheduleSection(Loan loan, LoanSchedule schedule) {
    final currency = loan.currencyCode;
    if (!schedule.paysOff) {
      return [
        const SizedBox(height: 16),
        const Text(
          'This EMI does not cover the monthly interest, so the loan would '
          'never reduce. Check the EMI and rate under Edit.',
          style: TextStyle(color: _badColor, fontSize: 13),
        ),
      ];
    }
    _scheduleTotal = schedule.rows.length;
    final rows = schedule.rows.length <= _scheduleShown
        ? schedule.rows
        : schedule.rows.sublist(0, _scheduleShown);

    return [
      const SizedBox(height: 16),
      const Text('Upcoming EMIs',
          style: TextStyle(fontWeight: FontWeight.w700)),
      const SizedBox(height: 4),
      Text(
        '${schedule.months} payments left, until ${_date(schedule.payoffDate!)}. '
        'Interest still to pay: ${_money(schedule.totalInterestMinor, currency)}.',
        style: TextStyle(color: AppColors.ink, fontSize: 13),
      ),
      const SizedBox(height: 8),
      Container(
        decoration: BoxDecoration(
          border: Border.all(color: AppColors.outline),
          borderRadius: BorderRadius.circular(14),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            _scheduleHeader(),
            for (var i = 0; i < rows.length; i++)
              _scheduleRow(rows[i], currency, shaded: i.isOdd, next: i == 0),
          ],
        ),
      ),
      if (rows.length < schedule.rows.length)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Text(
            'Showing ${rows.length} of ${schedule.rows.length}: more appear as you scroll.',
            style: TextStyle(color: AppColors.inkSoft, fontSize: 11),
          ),
        ),
      Text(
        'A guide worked out from the rate and balance. Your lender\'s own '
        'statement can differ by a little.',
        style: TextStyle(color: AppColors.inkSoft, fontSize: 11),
      ),
    ];
  }

  Widget _cell(String text, {bool bold = false, TextAlign align = TextAlign.right, int flex = 2}) {
    return Expanded(
      flex: flex,
      child: Text(
        text,
        textAlign: align,
        style: TextStyle(
          fontSize: 13,
          fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
        ),
      ),
    );
  }

  Widget _scheduleHeader() {
    return Container(
      color: const Color(0xFFEEEDFB),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(
        children: [
          _cell('Due', bold: true, align: TextAlign.left, flex: 3),
          _cell('Payment', bold: true),
          _cell('Interest', bold: true),
          _cell('Principal', bold: true),
          _cell('Left', bold: true),
        ],
      ),
    );
  }

  Widget _scheduleRow(ScheduleRow row, String currency,
      {bool shaded = false, bool next = false}) {
    String short(int minor) =>
        NumberFormat.decimalPattern().format((minor / 100).round());
    return Container(
      color: next
          ? AppColors.violet.withValues(alpha: 0.08)
          : shaded
              ? const Color(0xFFF9F8FF)
              : Colors.white,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      child: Row(
        children: [
          _cell(
              next
                  ? 'Next · ${DateFormat('d MMM').format(row.date)}'
                  : DateFormat('d MMM yy').format(row.date),
              align: TextAlign.left,
              flex: 3,
              bold: next),
          _cell(short(row.paymentMinor)),
          _cell(short(row.interestMinor)),
          _cell(short(row.principalMinor)),
          _cell(short(row.balanceMinor)),
        ],
      ),
    );
  }

  List<Widget> _whatIfSection(Loan loan, DateTime today) {
    final currency = loan.currencyCode;
    final lumpText = _lump.text.trim();
    final extraText = _extra.text.trim();
    final lump = lumpText.isEmpty ? 0 : parseMinorUnits(lumpText);
    final extra = extraText.isEmpty ? 0 : parseMinorUnits(extraText);

    Widget? result;
    if (lump == null || extra == null) {
      result = const Text('Enter amounts as numbers.',
          style: TextStyle(color: _badColor, fontSize: 13));
    } else if (lump > 0 || extra > 0) {
      final outcome = prepaymentWhatIf(
        outstandingMinor: loan.outstandingMinor,
        annualRateBps: loan.annualRateBps,
        emiMinor: loan.emiMinor!,
        firstDue: loan.nextDueDate ?? today,
        lumpSumMinor: lump,
        extraMonthlyMinor: extra,
      );
      if (outcome.after.paysOff) {
        final end = outcome.after.payoffDate;
        result = Text(
          outcome.after.rows.isEmpty
              ? 'That clears the loan completely. Interest saved: '
                  '${_money(outcome.interestSavedMinor, currency)}.'
              : 'You would save ${_money(outcome.interestSavedMinor, currency)} '
                  'in interest and finish ${outcome.monthsSaved} '
                  '${outcome.monthsSaved == 1 ? 'month' : 'months'} sooner'
                  '${end == null ? '' : ', by ${_date(end)}'}.',
          style: const TextStyle(
              color: _goodColor, fontWeight: FontWeight.w700, fontSize: 13),
        );
      }
    }

    return [
      const SizedBox(height: 16),
      const Text('What if you pay more?',
          style: TextStyle(fontWeight: FontWeight.w700)),
      const SizedBox(height: 8),
      _textField(_lump, 'One-time part payment now', number: true,
          onChanged: (_) => setState(() {})),
      const SizedBox(height: 10),
      _textField(_extra, 'Extra every month', number: true,
          onChanged: (_) => setState(() {})),
      if (result != null) ...[
        const SizedBox(height: 8),
        result,
      ],
    ];
  }
}

// ---------------------------------------------------------------------------
// A new interest rate on a floating-rate loan
// ---------------------------------------------------------------------------

class _RateInput {
  const _RateInput({
    required this.rateBps,
    required this.effectiveDate,
    required this.keepEmi,
    this.emiMinor,
    this.tenureMonths,
  });

  final int rateBps;
  final DateTime effectiveDate;
  final bool keepEmi;
  final int? emiMinor;
  final int? tenureMonths;
}

class _RateChangeDialog extends StatefulWidget {
  const _RateChangeDialog({required this.loan});

  final Loan loan;

  @override
  State<_RateChangeDialog> createState() => _RateChangeDialogState();
}

class _RateChangeDialogState extends State<_RateChangeDialog> {
  final _rate = TextEditingController();
  late DateTime _from;
  bool? _keepEmi;
  String? _error;

  Loan get _loan => widget.loan;

  @override
  void initState() {
    super.initState();
    _from = _loan.nextDueDate ?? forecastDate(DateTime.now());
  }

  @override
  void dispose() {
    _rate.dispose();
    super.dispose();
  }

  int? get _newRate {
    final text = _rate.text.trim();
    if (text.isEmpty) return null;
    return parseRateBps(text);
  }

  RateChangePreview? get _preview {
    final rate = _newRate;
    if (rate == null || rate == _loan.annualRateBps) return null;
    return previewRateChange(_loan, rate, forecastDate(DateTime.now()));
  }

  void _save() {
    final rate = _newRate;
    final preview = _preview;
    String? fail;
    if (rate == null) {
      fail = 'Enter the new rate, for example 8.75.';
    } else if (rate == _loan.annualRateBps) {
      fail = 'That is the rate the loan already has.';
    } else if (preview == null) {
      fail = 'This loan has no EMI to work from.';
    } else if (_keepEmi == null) {
      fail = 'Choose what your bank changed: the EMI or the tenure.';
    } else if (_keepEmi! && !preview.keepEmi.possible) {
      fail = preview.keepEmi.problem;
    } else if (!_keepEmi! && !preview.keepTenure.possible) {
      fail = preview.keepTenure.problem ?? 'That choice does not work here.';
    }
    if (fail != null) {
      setState(() => _error = fail);
      return;
    }
    Navigator.of(context).pop(_RateInput(
      rateBps: rate!,
      effectiveDate: _from,
      keepEmi: _keepEmi!,
      emiMinor: _keepEmi! ? null : preview!.keepTenure.emiMinor,
      tenureMonths: _keepEmi! ? preview!.tenureWhenKeepingEmi(_loan) : null,
    ));
  }

  Widget _option({
    required bool keepEmi,
    required String title,
    required RateChangeOption option,
    required RateChangePreview preview,
  }) {
    final currency = _loan.currencyCode;
    final selected = _keepEmi == keepEmi;
    final interestChange =
        option.totalInterestMinor - preview.oldInterestMinor;
    final String main;
    final String change;
    if (!option.possible) {
      main = option.problem ?? 'Not possible.';
      change = '';
    } else if (keepEmi) {
      final months = option.monthsLeft - preview.oldMonthsLeft;
      main = 'EMI stays ${_money(option.emiMinor, currency)}. '
          '${durationLabel(option.monthsLeft)} left'
          '${option.payoffDate == null ? '' : ', until ${_date(option.payoffDate!)}'}.';
      change = months == 0
          ? 'Same end date.'
          : '${months > 0 ? '${durationLabel(months)} longer' : '${durationLabel(-months)} shorter'}.';
    } else {
      final diff = option.emiMinor - preview.oldEmiMinor;
      main = 'EMI becomes ${_money(option.emiMinor, currency)} '
          '(${diff >= 0 ? '+' : '−'}${_money(diff.abs(), currency)} a month). '
          'Ends as planned'
          '${option.payoffDate == null ? '' : ', ${_date(option.payoffDate!)}'}.';
      change = '';
    }
    final interestLine = option.possible && interestChange != 0
        ? 'Interest still to pay: ${interestChange > 0 ? '+' : '−'}'
            '${_money(interestChange.abs(), currency)}'
        : '';
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: option.possible
          ? () => setState(() {
                _keepEmi = keepEmi;
                _error = null;
              })
          : null,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: selected ? AppColors.violet : AppColors.outline,
            width: selected ? 2 : 1,
          ),
          color: selected ? AppColors.violet.withValues(alpha: 0.05) : null,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              selected
                  ? Icons.radio_button_checked
                  : Icons.radio_button_unchecked,
              size: 20,
              color: option.possible ? AppColors.violet : AppColors.inkSoft,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: option.possible
                              ? AppColors.ink
                              : AppColors.inkSoft)),
                  const SizedBox(height: 4),
                  Text(main,
                      style: TextStyle(
                          fontSize: 12.5,
                          color: option.possible
                              ? AppColors.ink
                              : AppColors.inkSoft)),
                  if (change.isNotEmpty || interestLine.isNotEmpty)
                    Text(
                      [change, interestLine]
                          .where((t) => t.isNotEmpty)
                          .join(' '),
                      style:
                          TextStyle(fontSize: 12, color: AppColors.inkSoft),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final preview = _preview;
    final rate = _newRate;
    return AlertDialog(
      title: const Text('Interest rate changed'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          // Room for the first field's label, which sits above its box.
          padding: const EdgeInsets.only(top: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${_loan.name} · now ${_loan.rateLabel} · EMI '
                '${_money(_loan.emiMinor!, _loan.currencyCode)}',
                style: TextStyle(color: AppColors.inkSoft, fontSize: 13),
              ),
              const SizedBox(height: 14),
              _textField(
                _rate,
                'New rate (% a year)',
                number: true,
                onChanged: (_) => setState(() => _error = null),
              ),
              const SizedBox(height: 12),
              InkWell(
                onTap: () async {
                  final picked = await showDatePicker(
                    context: context,
                    initialDate: _from,
                    firstDate: DateTime(2000),
                    lastDate: DateTime(DateTime.now().year + 2, 12, 31),
                  );
                  if (picked != null) setState(() => _from = picked);
                },
                child: InputDecorator(
                  decoration: const InputDecoration(
                    labelText: 'From',
                    helperText: 'Usually the date of the next EMI',
                    border: OutlineInputBorder(),
                    suffixIcon: Icon(Icons.calendar_today_outlined, size: 18),
                  ),
                  child: Text(_date(_from)),
                ),
              ),
              if (rate != null && rate == _loan.annualRateBps) ...[
                const SizedBox(height: 12),
                Text('That is the rate the loan already has.',
                    style: TextStyle(color: AppColors.inkSoft, fontSize: 12)),
              ],
              if (preview != null) ...[
                const SizedBox(height: 16),
                const Text('What did your bank change?',
                    style: TextStyle(fontWeight: FontWeight.w700)),
                const SizedBox(height: 8),
                _option(
                  keepEmi: true,
                  title: 'Kept the EMI, changed the tenure',
                  option: preview.keepEmi,
                  preview: preview,
                ),
                const SizedBox(height: 8),
                _option(
                  keepEmi: false,
                  title: 'Kept the tenure, changed the EMI',
                  option: preview.keepTenure,
                  preview: preview,
                ),
                const SizedBox(height: 8),
                Text(
                  'Worked out from what is outstanding today. Your bank\'s '
                  'letter is the final word: if its figures differ, use '
                  'Edit to match them.',
                  style: TextStyle(color: AppColors.inkSoft, fontSize: 11),
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(_error!,
                    style: const TextStyle(color: _badColor, fontSize: 13)),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _save, child: const Text('Save new rate')),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Closing a loan: pay it off, or settle money lent
// ---------------------------------------------------------------------------

class _PayOffInput {
  const _PayOffInput({
    required this.accountId,
    required this.date,
    required this.amountMinor,
    required this.interestMinor,
    required this.chargesMinor,
  });

  final String accountId;
  final DateTime date;
  final int amountMinor;
  final int interestMinor;
  final int chargesMinor;
}

class _SettleInput {
  const _SettleInput({
    required this.date,
    required this.writeOff,
    this.accountId,
  });

  final DateTime date;
  final bool writeOff;
  final String? accountId;
}

/// Interest from the last EMI date to [date] on what is outstanding: a
/// guide for "interest up to today" when paying a loan off early.
int _interestSinceLastDue(Loan loan, DateTime date) {
  final next = loan.nextDueDate;
  if (next == null || loan.annualRateBps <= 0) return 0;
  final last = DateTime(next.year, next.month - 1, next.day);
  final days = date.difference(last).inDays;
  if (days <= 0) return 0;
  return (loan.outstandingMinor * loan.annualRateBps * days / (365 * 10000))
      .round();
}

Widget _dateButton(
    BuildContext context, DateTime value, ValueChanged<DateTime> onPicked) {
  return OutlinedButton.icon(
    onPressed: () async {
      final picked = await showDatePicker(
        context: context,
        initialDate: value,
        firstDate: DateTime(value.year - 10, 1, 1),
        lastDate: DateTime(value.year + 2, 12, 31),
      );
      if (picked != null) onPicked(picked);
    },
    icon: const Icon(Icons.event_outlined, size: 18),
    label: Text('Date: ${_date(value)}'),
  );
}

class _PayOffDialog extends StatefulWidget {
  const _PayOffDialog({required this.loan, required this.accounts});

  final Loan loan;
  final List<Map<String, dynamic>> accounts;

  @override
  State<_PayOffDialog> createState() => _PayOffDialogState();
}

class _PayOffDialogState extends State<_PayOffDialog> {
  final _amount = TextEditingController();
  final _interest = TextEditingController();
  final _charges = TextEditingController();
  String? _accountId;
  late DateTime _when;
  String? _error;

  Loan get _loan => widget.loan;

  List<Map<String, dynamic>> get _eligible => [
        for (final account in widget.accounts)
          if (_loan.kind == LoanKind.cardEmi
              ? account['account_type'] == 'credit_card'
              : _assetTypes.contains(account['account_type']))
            account,
      ];

  @override
  void initState() {
    super.initState();
    _when = forecastDate(DateTime.now());
    _amount.text = minorToInputText(_loan.outstandingMinor);
    final interest = _interestSinceLastDue(_loan, _when);
    if (interest > 0) _interest.text = minorToInputText(interest);
    final ids = [for (final a in _eligible) a['id'].toString()];
    final preferred = _loan.payFromAccountId;
    _accountId = preferred != null && ids.contains(preferred)
        ? preferred
        : (ids.isEmpty ? null : ids.first);
  }

  @override
  void dispose() {
    _amount.dispose();
    _interest.dispose();
    _charges.dispose();
    super.dispose();
  }

  int? _parse(TextEditingController c) {
    final text = c.text.trim();
    if (text.isEmpty) return 0;
    final value = parseMinorUnits(text);
    return value == null || value < 0 ? null : value;
  }

  int? get _principal {
    final value = parseMinorUnits(_amount.text.trim());
    return value == null || value <= 0 ? null : value;
  }

  int get _total =>
      (_principal ?? 0) + (_parse(_interest) ?? 0) + (_parse(_charges) ?? 0);

  void _save() {
    final principal = _principal;
    final interest = _parse(_interest);
    final charges = _parse(_charges);
    String? fail;
    if (principal == null) {
      fail = 'Enter the amount the lender asked for to close the loan.';
    } else if (_accountId == null) {
      fail = 'Choose the account the money is paid from.';
    } else if (interest == null) {
      fail = 'Interest must be an amount, or empty.';
    } else if (charges == null) {
      fail = 'Charges must be an amount, or empty.';
    } else {
      final from = _eligible
          .where((a) => a['id'].toString() == _accountId)
          .firstOrNull;
      if (from != null) fail = overspendProblem(from, _total);
    }
    if (fail != null) {
      setState(() => _error = fail);
      return;
    }
    Navigator.of(context).pop(_PayOffInput(
      accountId: _accountId!,
      date: _when,
      amountMinor: principal!,
      interestMinor: interest!,
      chargesMinor: charges!,
    ));
  }

  /// Says what happens to a difference from the app's own figure.
  String _gapNote(String currency) {
    final principal = _principal;
    if (principal == null || principal == _loan.outstandingMinor) {
      return 'Change it to match your lender\'s closure letter.';
    }
    final gap = (principal - _loan.outstandingMinor).abs();
    return principal > _loan.outstandingMinor
        ? '${_money(gap, currency)} more than the app\'s figure: saved as a '
            'closing adjustment expense.'
        : '${_money(gap, currency)} less than the app\'s figure: the loan is '
            'adjusted by the gap, so it still ends at zero.';
  }

  @override
  Widget build(BuildContext context) {
    final currency = _loan.currencyCode;
    final eligible = _eligible;
    return AlertDialog(
      title: Text('Pay off ${_loan.name}'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          padding: const EdgeInsets.only(top: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: const Color(0xFFF6F5FF),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Row(
                  children: [
                    const Expanded(
                      child: Text('Left to pay, by the app',
                          style: TextStyle(color: AppColors.inkSoft)),
                    ),
                    Text(_money(_loan.outstandingMinor, currency),
                        style: const TextStyle(
                            fontWeight: FontWeight.w800, fontSize: 16)),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              _textField(
                _amount,
                'Amount to close the loan',
                number: true,
                helper: _gapNote(currency),
                onChanged: (_) => setState(() => _error = null),
              ),
              const SizedBox(height: 12),
              if (eligible.isEmpty)
                Text(
                  _loan.kind == LoanKind.cardEmi
                      ? 'Add the credit card this EMI is on first.'
                      : 'Add a bank, cash or wallet account to pay from first.',
                  style: const TextStyle(color: _badColor, fontSize: 13),
                )
              else
                _dropdown<String>(
                  label: 'Paid from',
                  value: _accountId ?? eligible.first['id'].toString(),
                  items: [
                    for (final a in eligible)
                      DropdownMenuItem(
                        value: a['id'].toString(),
                        child: Text(a['name']?.toString() ?? 'Account',
                            overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  onChanged: (value) => setState(() {
                    _accountId = value;
                    _error = null;
                  }),
                ),
              const SizedBox(height: 12),
              _textField(
                _interest,
                'Interest up to today (optional)',
                number: true,
                helper: 'Since the last EMI. Use the figure in your '
                    'lender\'s closure letter if you have one.',
                onChanged: (_) => setState(() => _error = null),
              ),
              const SizedBox(height: 12),
              _textField(
                _charges,
                'Foreclosure / closing charges (optional)',
                number: true,
                onChanged: (_) => setState(() => _error = null),
              ),
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerLeft,
                child: _dateButton(
                    context, _when, (d) => setState(() => _when = d)),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  const Expanded(
                    child: Text('Total going out',
                        style: TextStyle(fontWeight: FontWeight.w700)),
                  ),
                  Text(_money(_total, currency),
                      style: const TextStyle(
                          fontWeight: FontWeight.w800, fontSize: 16)),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                'The amount is moved into the loan so it ends at zero; '
                'interest and charges are saved as expenses. Then the loan '
                'is closed.',
                style: TextStyle(color: AppColors.inkSoft, fontSize: 11.5),
              ),
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(_error!,
                    style: const TextStyle(color: _badColor, fontSize: 13)),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: eligible.isEmpty ? null : _save,
          child: const Text('Pay off and close'),
        ),
      ],
    );
  }
}

class _SettleDialog extends StatefulWidget {
  const _SettleDialog({required this.loan, required this.accounts});

  final Loan loan;
  final List<Map<String, dynamic>> accounts;

  @override
  State<_SettleDialog> createState() => _SettleDialogState();
}

class _SettleDialogState extends State<_SettleDialog> {
  bool _writeOff = false;
  String? _accountId;
  late DateTime _when;
  String? _error;

  Loan get _loan => widget.loan;

  List<Map<String, dynamic>> get _eligible => [
        for (final account in widget.accounts)
          if (_assetTypes.contains(account['account_type'])) account,
      ];

  @override
  void initState() {
    super.initState();
    _when = forecastDate(DateTime.now());
    final ids = [for (final a in _eligible) a['id'].toString()];
    final preferred = _loan.payFromAccountId;
    _accountId = preferred != null && ids.contains(preferred)
        ? preferred
        : (ids.isEmpty ? null : ids.first);
  }

  void _save() {
    if (!_writeOff && _accountId == null) {
      setState(() => _error = 'Choose the account the money came into.');
      return;
    }
    Navigator.of(context).pop(_SettleInput(
      date: _when,
      writeOff: _writeOff,
      accountId: _writeOff ? null : _accountId,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final currency = _loan.currencyCode;
    final eligible = _eligible;
    final left = _money(_loan.outstandingMinor, currency);
    return AlertDialog(
      title: Text('Settle ${_loan.name}'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          padding: const EdgeInsets.only(top: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('$left is still owed to you.',
                  style: const TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 12),
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(
                    value: false,
                    icon: Icon(Icons.south_west_rounded),
                    label: Text('Paid back'),
                  ),
                  ButtonSegment(
                    value: true,
                    icon: Icon(Icons.money_off_rounded),
                    label: Text('Write off'),
                  ),
                ],
                selected: {_writeOff},
                onSelectionChanged: (value) => setState(() {
                  _writeOff = value.first;
                  _error = null;
                }),
              ),
              const SizedBox(height: 14),
              if (!_writeOff) ...[
                if (eligible.isEmpty)
                  const Text(
                    'Add a bank, cash or wallet account for the money first.',
                    style: TextStyle(color: _badColor, fontSize: 13),
                  )
                else
                  _dropdown<String>(
                    label: 'Received into',
                    value: _accountId ?? eligible.first['id'].toString(),
                    items: [
                      for (final a in eligible)
                        DropdownMenuItem(
                          value: a['id'].toString(),
                          child: Text(a['name']?.toString() ?? 'Account',
                              overflow: TextOverflow.ellipsis),
                        ),
                    ],
                    onChanged: (value) => setState(() {
                      _accountId = value;
                      _error = null;
                    }),
                  ),
                const SizedBox(height: 8),
                Text(
                  '$left is added to that account and the loan ends at zero.',
                  style: TextStyle(color: AppColors.inkSoft, fontSize: 12),
                ),
              ] else
                Text(
                  '$left is written off as an expense ("Written Off"), so it '
                  'no longer counts as money owed to you. No account changes.',
                  style: TextStyle(color: AppColors.inkSoft, fontSize: 12),
                ),
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerLeft,
                child: _dateButton(
                    context, _when, (d) => setState(() => _when = d)),
              ),
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(_error!,
                    style: const TextStyle(color: _badColor, fontSize: 13)),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: !_writeOff && eligible.isEmpty ? null : _save,
          child: Text(_writeOff ? 'Write off and close' : 'Settle and close'),
        ),
      ],
    );
  }
}


class _ExtraInput {
  const _ExtraInput({
    required this.accountId,
    required this.date,
    required this.amountMinor,
    required this.chargesMinor,
    required this.newEmiMinor,
  });
  final String accountId;
  final DateTime date;
  final int amountMinor;
  final int chargesMinor;

  /// Null keeps the EMI (the loan ends sooner).
  final int? newEmiMinor;
}

/// Paying extra off a loan: how much, from where, and whether to keep the
/// EMI (end sooner) or keep the end date (lower EMI).
class _PayExtraDialog extends StatefulWidget {
  const _PayExtraDialog({required this.loan, required this.accounts});

  final Loan loan;
  final List<Map<String, dynamic>> accounts;

  @override
  State<_PayExtraDialog> createState() => _PayExtraDialogState();
}

class _PayExtraDialogState extends State<_PayExtraDialog> {
  final _amount = TextEditingController();
  final _charges = TextEditingController();
  String? _accountId;
  late DateTime _when;
  bool _keepEmi = true;
  String? _error;

  Loan get _loan => widget.loan;

  List<Map<String, dynamic>> get _eligible => [
        for (final account in widget.accounts)
          if (_assetTypes.contains(account['account_type'])) account,
      ];

  @override
  void initState() {
    super.initState();
    _when = forecastDate(DateTime.now());
    final ids = [for (final a in _eligible) a['id'].toString()];
    final preferred = _loan.payFromAccountId;
    _accountId = preferred != null && ids.contains(preferred)
        ? preferred
        : (ids.isEmpty ? null : ids.first);
  }

  @override
  void dispose() {
    _amount.dispose();
    _charges.dispose();
    super.dispose();
  }

  int? get _extra {
    final value = parseMinorUnits(_amount.text.trim());
    return value == null || value <= 0 ? null : value;
  }

  int? get _chargesValue {
    final text = _charges.text.trim();
    if (text.isEmpty) return 0;
    final value = parseMinorUnits(text);
    return value == null || value < 0 ? null : value;
  }

  void _save() {
    final extra = _extra;
    final charges = _chargesValue;
    String? fail;
    PrepaymentPreview? preview;
    if (extra == null) {
      fail = 'Enter the extra amount.';
    } else if (extra >= _loan.outstandingMinor) {
      fail = 'That clears the loan: use Mark as paid off instead.';
    } else if (charges == null) {
      fail = 'Charges must be an amount, or empty.';
    } else if (_accountId == null) {
      fail = 'Choose the account the money is paid from.';
    } else {
      preview = previewPrepayment(_loan, extra, _when);
      final from =
          _eligible.where((a) => a['id'].toString() == _accountId).firstOrNull;
      if (from != null) fail = overspendProblem(from, extra + charges);
    }
    if (fail != null) {
      setState(() => _error = fail);
      return;
    }
    Navigator.of(context).pop(_ExtraInput(
      accountId: _accountId!,
      date: _when,
      amountMinor: extra!,
      chargesMinor: charges!,
      newEmiMinor: _keepEmi || preview == null ? null : preview.lowerEmi.emiMinor,
    ));
  }

  Widget _option({
    required bool keepEmi,
    required String title,
    required String detail,
  }) {
    final selected = _keepEmi == keepEmi;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: selected ? const Color(0xFFF7F3FF) : Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(
              color: selected ? AppColors.violet : AppColors.outline,
              width: selected ? 2 : 1),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () => setState(() => _keepEmi = keepEmi),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Icon(
                    selected
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                    color: AppColors.violet,
                    size: 20),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title,
                          style: const TextStyle(fontWeight: FontWeight.w700)),
                      Text(detail,
                          style: const TextStyle(
                              color: AppColors.inkSoft, fontSize: 12.5)),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final currency = _loan.currencyCode;
    final eligible = _eligible;
    final extra = _extra;
    final preview = extra == null || extra >= _loan.outstandingMinor
        ? null
        : previewPrepayment(_loan, extra, _when);
    String when(DateTime? d) => d == null ? '' : DateFormat('MMM yyyy').format(d);
    return _SheetFrame(
      title: Text('Pay extra · ${_loan.name}'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          padding: const EdgeInsets.only(top: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Left to pay ${_money(_loan.outstandingMinor, currency)}'
                '${_loan.emiMinor == null ? '' : (preview != null ? ' · ${preview.now.monthsLeft} EMIs of ${_money(_loan.emiMinor!, currency)}' : ' · EMI ${_money(_loan.emiMinor!, currency)}')}',
                style: const TextStyle(color: AppColors.inkSoft),
              ),
              const SizedBox(height: 12),
              _bigAmount(
                _amount,
                'Extra amount',
                currency,
                onChanged: (_) => setState(() => _error = null),
              ),
              const SizedBox(height: 12),
              if (eligible.isEmpty)
                const Text('Add a bank, cash or wallet account to pay from.',
                    style: TextStyle(color: _badColor, fontSize: 13))
              else
                _dropdown<String>(
                  label: 'Paid from',
                  value: _accountId ?? eligible.first['id'].toString(),
                  items: [
                    for (final a in eligible)
                      DropdownMenuItem(
                        value: a['id'].toString(),
                        child: Text(a['name']?.toString() ?? 'Account',
                            overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  onChanged: (value) => setState(() {
                    _accountId = value;
                    _error = null;
                  }),
                ),
              if (_availableIn(widget.accounts,
                      _accountId ?? (eligible.isEmpty ? null : eligible.first['id'].toString())) !=
                  null)
                Padding(
                  padding: const EdgeInsets.only(top: 4, left: 4),
                  child: Text(
                      _availableIn(widget.accounts,
                          _accountId ?? eligible.first['id'].toString())!,
                      style: const TextStyle(
                          color: AppColors.inkSoft, fontSize: 12)),
                ),
              const SizedBox(height: 14),
              const Text('After this payment',
                  style: TextStyle(
                      fontWeight: FontWeight.w700, color: AppColors.inkSoft)),
              const SizedBox(height: 8),
              _option(
                keepEmi: true,
                title: 'Same EMI, finish sooner',
                detail: preview == null
                    ? 'The loan ends earlier.'
                    : '${preview.sameEmi.monthsLeft} '
                        '${preview.sameEmi.monthsLeft == 1 ? 'EMI' : 'EMIs'} left'
                        ' · ends ${when(preview.sameEmi.payoffDate)}'
                        '${preview.interestSavedSameEmi > 0 ? ' · saves ${_money(preview.interestSavedSameEmi, currency)} interest' : ''}',
              ),
              _option(
                keepEmi: false,
                title: 'Lower EMI, same end date',
                detail: preview == null
                    ? 'The EMI drops.'
                    : '${preview.lowerEmi.monthsLeft} EMIs of about '
                        '${_money(preview.lowerEmi.emiMinor, currency)}'
                        ' · ends ${when(preview.lowerEmi.payoffDate)}',
              ),
              const SizedBox(height: 4),
              _textField(
                _charges,
                'Prepayment charges (optional)',
                number: true,
                onChanged: (_) => setState(() => _error = null),
              ),
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerLeft,
                child: _dateButton(
                    context, _when, (d) => setState(() => _when = d)),
              ),
              const SizedBox(height: 6),
              const Text(
                'The extra is moved into the loan (a transfer, not '
                'spending); charges are saved as an expense.',
                style: TextStyle(color: AppColors.inkSoft, fontSize: 11.5),
              ),
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(_error!,
                    style: const TextStyle(color: _badColor, fontSize: 13)),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: eligible.isEmpty ? null : _save,
          child: Text(extra == null ? 'Pay extra' : 'Pay ${_money(extra, currency)}'),
        ),
      ],
    );
  }
}


/// A loan form as a sheet from the bottom, as in the mockups: the title,
/// what was the dialog's content, and the main button across the width
/// (Cancel is dropped: the sheet closes by dragging it down or tapping
/// outside).
Future<T?> _showSheet<T>(BuildContext context, Widget child) =>
    showModalBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(26))),
      builder: (_) => child,
    );

class _SheetFrame extends StatelessWidget {
  const _SheetFrame({
    required this.title,
    required this.content,
    required this.actions,
  });

  final Widget title;
  final Widget content;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final main = [
      for (final a in actions)
        if (a is! TextButton) a,
    ];
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
            child: DefaultTextStyle.merge(
              style: const TextStyle(
                  fontSize: 21,
                  fontWeight: FontWeight.w800,
                  color: AppColors.ink),
              child: title,
            ),
          ),
          Flexible(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: content,
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
              child: Row(
                children: [
                  for (final (i, a) in main.indexed) ...[
                    if (i > 0) const SizedBox(width: 8),
                    Expanded(child: SizedBox(height: 50, child: a)),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

bool _sameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

Widget _dayChip(String label, bool selected, VoidCallback onTap) => ChoiceChip(
      label: Text(label),
      selected: selected,
      showCheckmark: false,
      selectedColor: AppColors.violet,
      labelStyle: TextStyle(
          color: selected ? Colors.white : AppColors.ink,
          fontWeight: FontWeight.w600),
      onSelected: (_) => onTap(),
    );
