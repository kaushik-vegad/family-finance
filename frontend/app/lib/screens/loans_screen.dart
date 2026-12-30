
import '../models/account_rules.dart';
import '../models/money_format.dart';
import 'package:intl/intl.dart';
import '../theme/app_theme.dart';
import '../widgets/form_page.dart';
import 'package:material_ui/material_ui.dart';

import '../models/cash_forecast.dart'
    show daysBetween, forecastDate, nextOccurrence;
import '../models/credit_card_statement.dart'
    show minorToInputText, parseMinorUnits;
import '../models/card_emi.dart' show BankEmi;
import '../models/loan.dart';
import '../models/loan_math.dart';
import '../models/loan_prepayment.dart';
import '../models/loan_rate_change.dart';
import 'card_emi_setup_screen.dart';
import 'transaction_details_screen.dart';
import '../models/loan_history.dart';
import '../services/document_picker.dart' show canReadDocumentPhotos;
import '../services/loan_file_picker.dart';
import '../services/money_plan_service.dart' show averageMonthlyIncome;
import '../services/loan_service.dart';
import '../services/perf_log.dart';
import '../widgets/card_emi_months_section.dart';
import '../widgets/skeleton.dart';
import '../widgets/load_on_scroll.dart';

part 'loans_dialogs.dart';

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
    this.onStartAddDone,
  });

  /// After the form opened by [openAddOnStart] closes, saved or not: takes
  /// the person back to where they started (Accounts).
  final VoidCallback? onStartAddDone;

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
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        await _add(lent: widget.openAddLent);
        if (mounted) widget.onStartAddDone?.call();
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

  /// The currency of the first account: the one the add form uses.
  String get _homeCurrency => widget.accounts.isEmpty
      ? 'INR'
      : widget.accounts.first['currency_code']?.toString() ?? 'INR';

  Future<void> _add({bool lent = false}) async {
    final result = await showDialog<_NewLoanInput>(
      context: context,
      builder: (_) => _AddLoanDialog(
        accounts: widget.accounts,
        lent: lent,
        addCardEmis: _addCardEmis,
        emisNow: summariseLoans([
          for (final l in _loans)
            if (!l.isClosed && !l.isRepaid && l.currencyCode == _homeCurrency) l,
        ]).monthlyEmiMinor,
        income: averageMonthlyIncome(widget.householdId, _homeCurrency),
      ),
    );
    if (result == null) return;

    await _run(() async {
      final outstanding = result.isNew ? 0 : result.outstandingMinor;
      final parts = result.parts;
      final id = parts != null
          ? await _service.createInParts(
              householdId: widget.householdId,
              name: result.name,
              currency: result.currency,
              outstandingMinor: outstanding,
              principalMinor: result.principalMinor,
              sanctionedMinor: parts.sanctionedMinor,
              annualRateBps: result.rateBps,
              tenureMonths: result.months,
              emiMinor: result.emiMinor,
              startDate: result.startDate,
              nextDueDate: result.nextDue,
              payFromAccountId: result.accountId,
              counterparty: result.counterparty,
              notes: result.notes,
              dailyInterest: parts.dailyInterest,
              interestOnly: parts.interestOnly,
              disbursements: result.disbursements,
              rates: result.rates,
            )
          : await _service.create(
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

  /// Shows card EMIs read from a file, to check and add. True when added.
  Future<bool> _addCardEmis(List<BankEmi> emis) async {
    final added = await Navigator.of(context).push<int>(
      MaterialPageRoute<int>(
        builder: (_) => CardEmiSetupScreen(
          householdId: widget.householdId,
          accounts: widget.accounts,
          emis: emis,
        ),
      ),
    );
    if (added == null || added == 0 || !mounted) return false;
    await _run(() async {},
        success: added == 1 ? 'EMI added.' : '$added EMIs added.');
    return true;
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
      success: loan.interestOnly
          ? 'New rate saved.'
          : result.keepEmi
          ? 'New rate saved. The EMI stays the same.'
          : 'New rate saved. The EMI is now '
              '${_money(result.emiMinor!, loan.currencyCode)}.',
    );
  }

  Future<void> _disburse(Loan loan) async {
    final result = await _showSheet<_DisburseInput>(
        context, _DisburseDialog(loan: loan, accounts: widget.accounts));
    if (result == null) return;
    await _run(
      () => _service.addDisbursement(
        accountId: loan.accountId,
        date: result.date,
        amountMinor: result.amountMinor,
        intoAccountId: result.intoAccountId,
        newEmiMinor: result.newEmiMinor,
      ),
      success: 'Disbursement added. Interest now counts on the new amount.',
    );
  }

  Future<void> _startFullEmi(Loan loan) async {
    final result =
        await _showSheet<_FullEmiInput>(context, _FullEmiDialog(loan: loan));
    if (result == null) return;
    await _run(
      () => _service.startFullEmi(
        accountId: loan.accountId,
        emiMinor: result.emiMinor,
        months: result.months,
        firstDue: result.firstDue,
      ),
      success: 'The full EMI is '
          '${_money(result.emiMinor, loan.currencyCode)} from '
          '${DateFormat('d MMM').format(result.firstDue)}.',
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
        parts: result.parts,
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
      case _DetailAction.disburse:
        await _disburse(loan);
      case _DetailAction.fullEmi:
        await _startFullEmi(loan);
      case _DetailAction.close:
        await _closeLoan(loan);
      case _DetailAction.changed:
        await _run(() async {}, success: 'Saved.');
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

    final bankLoans = [
      for (final l in active)
        if (l.kind == LoanKind.bankLoan) l,
    ]..sort(byDue);
    final cardEmis = [
      for (final l in active)
        if (l.kind == LoanKind.cardEmi) l,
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
                      itemHeight: 48,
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
                const SizedBox(height: 14),
                SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<bool>(
                    showSelectedIcon: false,
                    style: SegmentedButton.styleFrom(
                      minimumSize: const Size(0, 44),
                      tapTargetSize: MaterialTapTargetSize.padded,
                    ),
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
                if (bankLoans.isNotEmpty) ...[
                  _sectionTitle(
                    'Bank loans',
                    count: bankLoans.length,
                    icon: Icons.account_balance_outlined,
                    iconBackground: const Color(0xFFF3EEFF),
                    iconColor: AppColors.violet,
                  ),
                  for (final l in bankLoans) _loanCard(l, today),
                ],
                if (cardEmis.isNotEmpty) ...[
                  _sectionTitle(
                    'Credit card EMIs',
                    count: cardEmis.length,
                    icon: Icons.credit_card_rounded,
                    iconBackground: const Color(0xFFFCE7F3),
                    iconColor: AppColors.pinkText,
                  ),
                  for (final l in cardEmis) _loanCard(l, today),
                ],
                if (borrowed.isNotEmpty) ...[
                  _sectionTitle(
                    'Borrowed',
                    count: borrowed.length,
                    icon: Icons.person_outline_rounded,
                    iconBackground: const Color(0xFFFEF3C7),
                    iconColor: const Color(0xFFB45309),
                  ),
                  for (final l in borrowed) _loanCard(l, today),
                ],
                if (lent.isNotEmpty) ...[
                  _sectionTitle(
                    'Owed to you',
                    count: lent.length,
                    icon: Icons.south_west_rounded,
                    iconBackground: const Color(0xFFE0F2FE),
                    iconColor: AppColors.skyText,
                  ),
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
                        color: color,
                        fontFeatures: const [FontFeature.tabularFigures()])),
              ),
            ],
          ),
        );
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        gradient: AppGradients.heroSoft,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: AppColors.outline.withValues(alpha: 0.9)),
        boxShadow: appCardShadow,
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

  Widget _sectionTitle(
    String text, {
    int? count,
    IconData? icon,
    Color? iconBackground,
    Color? iconColor,
  }) {
    return Padding(
      padding: const EdgeInsets.only(top: 18, bottom: 10, left: 2, right: 2),
      child: Row(
        children: [
          if (icon != null) ...[
            Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(
                color: iconBackground ?? const Color(0xFFF3EEFF),
                borderRadius: BorderRadius.circular(9),
              ),
              child: Icon(
                icon,
                size: 16,
                color: iconColor ?? AppColors.violet,
              ),
            ),
            const SizedBox(width: 8),
          ],
          Expanded(
            child: Text(
              text,
              style: const TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 15.5,
                color: AppColors.ink,
              ),
            ),
          ),
          if (count != null)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
              decoration: BoxDecoration(
                color: const Color(0xFFF3EEFF),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                    color: AppColors.outline.withValues(alpha: 0.9)),
              ),
              child: Text(
                '$count',
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: AppColors.violet,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ),
        ],
      ),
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
    if (loan.autoBill == false && daysBetween(forecastDate(today), next) <= 0) {
      return (
        'Check and add the EMI of ${DateFormat('d MMM').format(next)}',
        true
      );
    }
    final overdue = daysBetween(forecastDate(today), next) < 0;
    final schedule = loan.remainingSchedule(today);
    final end = schedule.payoffDate;
    return (
      [
        '${loan.interestOnly ? (overdue ? 'Interest overdue' : 'Next interest') : (overdue ? 'EMI overdue' : 'Next EMI')} '
            '${_money(loan.emiMinor!, currency)} on '
            '${DateFormat('d MMM').format(next)}',
        if (loan.interestOnly && loan.leftToDrawMinor > 0)
          '${_money(loan.leftToDrawMinor, currency)} not disbursed yet',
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
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: AppColors.outline.withValues(alpha: 0.9)),
          boxShadow: appCardShadow,
        ),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(24),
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
                                fontWeight: FontWeight.w700,
                                fontSize: 15,
                                fontFeatures: [FontFeature.tabularFigures()]),
                          ),
                          if (loan.principalMinor > 0)
                            Text(
                              'of ${_money(loan.principalMinor, loan.currencyCode)}',
                              style: const TextStyle(
                                  color: AppColors.inkSoft,
                                  fontSize: 12,
                                  fontFeatures: [FontFeature.tabularFigures()]),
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
