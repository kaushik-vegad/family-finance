import '../models/money_format.dart';
import 'package:intl/intl.dart';
import '../theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';

import '../models/cash_forecast.dart' show forecastDate, nextOccurrence;
import '../models/credit_card_statement.dart'
    show minorToInputText, parseMinorUnits;
import '../models/loan.dart';
import '../models/loan_math.dart';
import '../services/loan_service.dart';

String _money(int minor, String currency) {
  final value = minor / 100;
  try {
    return moneyFormat(currency, decimalDigits: 2)
        .format(value);
  } catch (_) {
    return '$currency ${value.toStringAsFixed(2)}';
  }
}

String _date(DateTime value) => DateFormat('d MMM yyyy').format(value);

const _goodColor = AppColors.positive;
const _badColor = AppColors.negative;

IconData _kindIcon(LoanKind kind) {
  switch (kind) {
    case LoanKind.cardEmi:
      return Icons.credit_card_outlined;
    case LoanKind.borrowed:
      return Icons.south_west_rounded;
    case LoanKind.lent:
      return Icons.north_east_rounded;
    case LoanKind.bankLoan:
      return Icons.account_balance_outlined;
  }
}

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

/// Loans, card EMIs, money borrowed and money lent.
class LoansScreen extends StatefulWidget {
  const LoansScreen({
    super.key,
    required this.householdId,
    required this.accounts,
    required this.role,
    required this.onChanged,
  });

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

  Future<void> _run(Future<void> Function() action, {String? success}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
      await widget.onChanged();
      await _load();
      if (success != null) _toast(success);
    } catch (error) {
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

  Future<void> _add() async {
    final result = await showDialog<_NewLoanInput>(
      context: context,
      builder: (_) => _AddLoanDialog(accounts: widget.accounts),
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
    final result = await showDialog<_PaymentInput>(
      context: context,
      builder: (_) => _PaymentDialog(loan: loan, accounts: widget.accounts),
    );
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

  Future<void> _openDetails(Loan loan) async {
    final action = await showDialog<_DetailAction>(
      context: context,
      builder: (_) => _LoanDetailsDialog(loan: loan, canEdit: _canEdit),
    );
    if (action == null || !mounted) return;
    switch (action) {
      case _DetailAction.pay:
        await _pay(loan);
      case _DetailAction.edit:
        await _edit(loan);
      case _DetailAction.close:
        await _run(() => _service.setClosed(loan.accountId, true),
            success: 'Marked as closed.');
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
          ? FloatingActionButton.extended(
              onPressed: _busy ? null : _add,
              icon: const Icon(Icons.add),
              label: const Text('Add loan or EMI'),
            )
          : null,
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_loading) return const Center(child: CircularProgressIndicator());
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
              ScreenTitle(
                title: 'Loans & EMIs',
                subtitle: 'Home and car loans, personal loans, credit-card EMIs, and '
                'money you borrowed from or lent to friends and family. Each '
                'one is kept as its own account, so your balances and net '
                'worth stay correct.',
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
                const SizedBox(height: 8),
                if (owing.isNotEmpty) ...[
                  _sectionTitle('Loans and EMIs'),
                  for (final l in owing) _loanCard(l, today),
                ],
                if (borrowed.isNotEmpty) ...[
                  _sectionTitle('Borrowed from people'),
                  for (final l in borrowed) _loanCard(l, today),
                ],
                if (lent.isNotEmpty) ...[
                  _sectionTitle('Lent to people'),
                  for (final l in lent) _loanCard(l, today),
                ],
                if (active.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    child: Text(
                      'Nothing outstanding right now.',
                      style: TextStyle(color: AppColors.inkSoft),
                    ),
                  ),
                if (finished.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  TextButton.icon(
                    onPressed: () =>
                        setState(() => _showRepaid = !_showRepaid),
                    icon: Icon(_showRepaid
                        ? Icons.expand_less
                        : Icons.expand_more),
                    label: Text(_showRepaid
                        ? 'Hide repaid and closed'
                        : 'Show repaid and closed (${finished.length})'),
                  ),
                  if (_showRepaid)
                    for (final l in finished) _loanCard(l, today),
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
    Widget tile(String label, String value,
        {Color? color, bool highlight = false}) {
      final content = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label,
              style: const TextStyle(color: AppColors.inkSoft, fontSize: 13)),
          const SizedBox(height: 6),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w700,
                color: color ?? AppColors.ink,
              ),
            ),
          ),
        ],
      );
      if (!highlight) return SoftCard(child: content);
      return Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          gradient: AppGradients.heroSoft,
          borderRadius: BorderRadius.circular(24),
          boxShadow: appCardShadow,
        ),
        child: content,
      );
    }

    final owe = tile('You owe', _money(totals.owedMinor, currency),
        color: totals.owedMinor > 0 ? _badColor : null, highlight: true);
    final lent = tile('Owed to you', _money(totals.lentMinor, currency),
        color: totals.lentMinor > 0 ? _goodColor : null);
    final emi = tile('Monthly EMIs', _money(totals.monthlyEmiMinor, currency));

    return LayoutBuilder(builder: (context, constraints) {
      if (constraints.maxWidth >= 640) {
        return IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: owe),
              const SizedBox(width: 14),
              Expanded(child: lent),
              const SizedBox(width: 14),
              Expanded(child: emi),
            ],
          ),
        );
      }
      return Column(
        children: [
          owe,
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: lent),
              const SizedBox(width: 12),
              Expanded(child: emi),
            ],
          ),
        ],
      );
    });
  }

  Widget _sectionTitle(String text) {
    return Padding(
      padding: const EdgeInsets.only(top: 26, bottom: 12, left: 4),
      child: CardTitle(text),
    );
  }

  Widget _loanCard(Loan loan, DateTime today) {
    final due = loan.dueLabel(today);
    final overdue = due != null && due.startsWith('Overdue');
    final facts = <String>[
      if (loan.annualRateBps > 0) loan.rateLabel,
      if (loan.hasInstalments) 'EMI ${_money(loan.emiMinor!, loan.currencyCode)}',
    ];
    final amountColor = loan.isLiability ? null : _goodColor;
    final done = loan.isClosed || loan.isRepaid;

    final accent = loan.isLiability ? _badColor : _goodColor;
    final chips = <Widget>[
      for (final fact in facts) _factChip(fact),
      if (due != null) _factChip(due, bad: overdue),
    ];

    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Container(
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(24),
          boxShadow: appCardShadow,
        ),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(24),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => _openDetails(loan),
            child: Padding(
              padding: const EdgeInsets.all(18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          color: accent.withValues(alpha: 0.10),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Icon(_kindIcon(loan.kind),
                            size: 22, color: accent),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(loan.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                    fontSize: 16)),
                            const SizedBox(height: 2),
                            Text(
                              loan.subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  color: AppColors.inkSoft, fontSize: 13),
                            ),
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
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 18,
                              color: amountColor,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            loan.isLiability
                                ? 'left to pay'
                                : 'left to receive',
                            style: const TextStyle(
                                color: AppColors.inkSoft, fontSize: 12),
                          ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  LinearProgressIndicator(value: loan.repaidFraction),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Text(
                        '${(loan.repaidFraction * 100).floor()}% repaid',
                        style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: AppColors.inkSoft),
                      ),
                    ],
                  ),
                  if (chips.isNotEmpty || (_canEdit && !done)) ...[
                    const SizedBox(height: 12),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Expanded(
                          child: Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: chips,
                          ),
                        ),
                        if (_canEdit && !done) ...[
                          const SizedBox(width: 8),
                          OutlinedButton(
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size(0, 40),
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 16),
                            ),
                            onPressed: _busy ? null : () => _pay(loan),
                            child: Text(loan.isLiability
                                ? 'Record payment'
                                : 'Record repayment'),
                          ),
                        ],
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _factChip(String text, {bool bad = false}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: bad ? const Color(0xFFFEE9E9) : const Color(0xFFF1EFFF),
        borderRadius: BorderRadius.circular(99),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: bad ? _badColor : AppColors.inkSoft,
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
  const _AddLoanDialog({required this.accounts});

  final List<Map<String, dynamic>> accounts;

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

  @override
  Widget build(BuildContext context) {
    final eligible = _eligible;
    final amountLabel = _isNew
        ? (_kind == LoanKind.lent ? 'Amount lent' : 'Amount')
        : (_kind == LoanKind.lent
            ? 'Still owed to you'
            : 'Outstanding now');

    return AlertDialog(
      title: const Text('Add loan or EMI'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _dropdown<LoanKind>(
                label: 'What is it?',
                value: _kind,
                items: [
                  for (final kind in LoanKind.values)
                    DropdownMenuItem(
                        value: kind, child: Text(loanKindLabel(kind))),
                ],
                onChanged: (value) => setState(() {
                  _kind = value ?? LoanKind.bankLoan;
                  _emiTouched = false;
                  _syncAccount();
                }),
              ),
              const SizedBox(height: 12),
              _textField(_name, 'Name', maxLength: 80),
              const SizedBox(height: 4),
              _textField(_who, _whoLabel, maxLength: 100),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: [
                  ChoiceChip(
                    label: const Text('Already running'),
                    selected: !_isNew,
                    onSelected: (_) => setState(() => _isNew = false),
                  ),
                  ChoiceChip(
                    label: Text(_kind == LoanKind.cardEmi
                        ? 'Converting a purchase now'
                        : 'Starting now'),
                    selected: _isNew,
                    onSelected: (_) => setState(() => _isNew = true),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                _isNew
                    ? (_kind == LoanKind.lent
                        ? 'The money will be moved out of the account below.'
                        : _kind == LoanKind.cardEmi
                            ? 'The amount moves off your card and into this EMI, so your card balance drops by that much.'
                            : 'The money will be added to the account below.')
                    : 'Only the loan itself is recorded; your account balances are not changed.',
                style: TextStyle(color: AppColors.inkSoft, fontSize: 12),
              ),
              const SizedBox(height: 12),
              _textField(_amount, amountLabel, number: true,
                  onChanged: (_) => setState(_recalcEmi)),
              if (!_isNew) ...[
                const SizedBox(height: 12),
                _textField(_original, 'Original amount (optional)',
                    number: true,
                    helper: 'Used to show how much you have repaid so far.'),
              ],
              const SizedBox(height: 12),
              _textField(_rate, 'Interest rate % per year (optional)',
                  number: true, onChanged: (_) => setState(_recalcEmi)),
              if (_hasInstalments) ...[
                const SizedBox(height: 12),
                _textField(
                  _months,
                  _isNew ? 'Tenure in months' : 'Months left',
                  number: true,
                  onChanged: (_) => setState(_recalcEmi),
                ),
                const SizedBox(height: 12),
                _textField(
                  _emi,
                  'Monthly EMI',
                  number: true,
                  helper:
                      'Worked out from the amount, rate and months. Change it to match your bank.',
                  onChanged: (_) => setState(() => _emiTouched = true),
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: () async {
                    final picked = await _pick(_next);
                    if (picked != null) setState(() => _next = picked);
                  },
                  icon: const Icon(Icons.event_outlined, size: 18),
                  label: Text('Next EMI date: ${_date(_next)}'),
                ),
              ],
              if (_isNew) ...[
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: () async {
                    final picked = await _pick(_start);
                    if (picked != null) setState(() => _start = picked);
                  },
                  icon: const Icon(Icons.event_available_outlined, size: 18),
                  label: Text('Start date: ${_date(_start)}'),
                ),
              ],
              const SizedBox(height: 12),
              if (eligible.isEmpty)
                Text(
                  _kind == LoanKind.cardEmi
                      ? 'You need a credit card account first.'
                      : 'You need a bank, cash or wallet account first.',
                  style: const TextStyle(color: _badColor, fontSize: 13),
                )
              else
                _dropdown<String?>(
                  label: _accountLabel,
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
              const SizedBox(height: 12),
              _textField(_notes, 'Notes (optional)', maxLength: 500),
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(_error!, style: const TextStyle(color: _badColor)),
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
        FilledButton(onPressed: _save, child: const Text('Add')),
      ],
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
  bool _interestTouched = false;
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
    super.dispose();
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
    String? fail;
    if (total == null || total <= 0) {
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
    }
    if (fail != null) {
      setState(() => _error = fail);
      return;
    }
    Navigator.of(context).pop(_PaymentInput(
      accountId: _accountId!,
      date: _when,
      principalMinor: total! - interest!,
      interestMinor: interest,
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

    return AlertDialog(
      title: Text(liability ? 'Record a payment' : 'Record a repayment'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${_loan.name} · ${_money(_loan.outstandingMinor, _loan.currencyCode)} '
                '${liability ? 'left to pay' : 'left to receive'}',
                style: TextStyle(color: AppColors.inkSoft, fontSize: 13),
              ),
              const SizedBox(height: 12),
              _textField(
                _amount,
                liability ? 'Amount paid' : 'Amount received',
                number: true,
                onChanged: (_) => setState(_recalcInterest),
              ),
              const SizedBox(height: 12),
              _textField(
                _interest,
                'Of which interest',
                number: true,
                helper: liability
                    ? 'Interest is an expense; the rest reduces the loan.'
                    : 'Interest is income; the rest reduces what is owed.',
                onChanged: (_) => setState(() => _interestTouched = true),
              ),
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
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: () async {
                  final picked = await showDatePicker(
                    context: context,
                    initialDate: _when,
                    firstDate: DateTime(_when.year - 10, 1, 1),
                    lastDate: DateTime(_when.year + 2, 12, 31),
                  );
                  if (picked != null) setState(() => _when = picked);
                },
                icon: const Icon(Icons.event_outlined, size: 18),
                label: Text('Date: ${_date(_when)}'),
              ),
              if (_followingDue != null)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  value: _advance,
                  onChanged: (value) => setState(() => _advance = value ?? true),
                  title: Text('Move next due date to ${_date(_followingDue!)}'),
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
                Text(_error!, style: const TextStyle(color: _badColor)),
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
                Text(_error!, style: const TextStyle(color: _badColor)),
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

enum _DetailAction { pay, edit, close, reopen }

class _LoanDetailsDialog extends StatefulWidget {
  const _LoanDetailsDialog({required this.loan, required this.canEdit});

  final Loan loan;
  final bool canEdit;

  @override
  State<_LoanDetailsDialog> createState() => _LoanDetailsDialogState();
}

class _LoanDetailsDialogState extends State<_LoanDetailsDialog> {
  final _lump = TextEditingController();
  final _extra = TextEditingController();
  bool _showAll = false;

  @override
  void dispose() {
    _lump.dispose();
    _extra.dispose();
    super.dispose();
  }

  Widget _fact(String label, String value) {
    return SizedBox(
      width: 150,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label,
              style: TextStyle(color: AppColors.inkSoft, fontSize: 12)),
          const SizedBox(height: 2),
          Text(value, style: const TextStyle(fontWeight: FontWeight.w700)),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final loan = widget.loan;
    final currency = loan.currencyCode;
    final today = forecastDate(DateTime.now());
    final schedule = loan.remainingSchedule(today);
    final done = loan.isClosed || loan.isRepaid;

    return AlertDialog(
      title: Text(loan.name),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(loan.subtitle,
                  style: const TextStyle(
                      color: AppColors.inkSoft, fontSize: 14)),
              const SizedBox(height: 14),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: const Color(0xFFF6F5FF),
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Wrap(
                spacing: 12,
                runSpacing: 16,
                children: [
                  _fact(loan.isLiability ? 'Left to pay' : 'Left to receive',
                      _money(loan.outstandingMinor, currency)),
                  _fact('Original amount',
                      _money(loan.principalMinor, currency)),
                  _fact('Repaid', '${(loan.repaidFraction * 100).floor()}%'),
                  _fact('Interest', loan.rateLabel),
                  if (loan.hasInstalments)
                    _fact('Monthly EMI', _money(loan.emiMinor!, currency)),
                  if (loan.nextDueDate != null && !done)
                    _fact('Next due', _date(loan.nextDueDate!)),
                ],
              )),
              if (loan.notes != null && loan.notes!.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(loan.notes!,
                    style: TextStyle(color: AppColors.ink, fontSize: 13)),
              ],
              if (loan.hasInstalments && !done) ..._scheduleSection(loan, schedule),
              if (loan.hasInstalments && !done && schedule.paysOff)
                ..._whatIfSection(loan, today),
              if (!loan.hasInstalments && !done && loan.annualRateBps > 0) ...[
                const SizedBox(height: 12),
                Text(
                  'No EMI is set, so there is no schedule. Add an EMI under '
                  'Edit to see one.',
                  style: TextStyle(color: AppColors.inkSoft, fontSize: 12),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Close'),
        ),
        if (widget.canEdit) ...[
          if (done)
            if (loan.isClosed)
              TextButton(
                onPressed: () => Navigator.of(context).pop(_DetailAction.reopen),
                child: const Text('Reopen'),
              ),
          if (!done)
            TextButton(
              onPressed: () => Navigator.of(context).pop(_DetailAction.close),
              child: const Text('Mark closed'),
            ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(_DetailAction.edit),
            child: const Text('Edit'),
          ),
          if (!done)
            FilledButton(
              onPressed: () => Navigator.of(context).pop(_DetailAction.pay),
              child:
                  Text(loan.isLiability ? 'Record payment' : 'Record repayment'),
            ),
        ],
      ],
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
    final rows = _showAll || schedule.rows.length <= 12
        ? schedule.rows
        : schedule.rows.sublist(0, 12);

    return [
      const SizedBox(height: 16),
      const Text('Repayment schedule',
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
              _scheduleRow(rows[i], currency, shaded: i.isOdd),
          ],
        ),
      ),
      if (schedule.rows.length > 12)
        TextButton(
          onPressed: () => setState(() => _showAll = !_showAll),
          child: Text(_showAll
              ? 'Show fewer'
              : 'Show all ${schedule.rows.length} payments'),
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
      {bool shaded = false}) {
    String short(int minor) =>
        NumberFormat.decimalPattern().format((minor / 100).round());
    return Container(
      color: shaded ? const Color(0xFFF9F8FF) : Colors.white,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      child: Row(
        children: [
          _cell(DateFormat('d MMM yy').format(row.date),
              align: TextAlign.left, flex: 3),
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
