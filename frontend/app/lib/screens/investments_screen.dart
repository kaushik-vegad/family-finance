import 'dart:async';

import '../models/money_format.dart';
import 'package:intl/intl.dart';
import '../theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';

import '../models/cash_forecast.dart' show daysBetween, forecastDate;
import '../models/credit_card_statement.dart'
    show minorToInputText, parseMinorUnits;
import '../models/investment.dart';
import '../models/investment_auto.dart';
import '../models/recurring_transaction.dart';
import '../services/investment_service.dart';
import '../services/recurring_transaction_service.dart';
import '../services/mutual_fund_service.dart';
import '../widgets/skeleton.dart';

String _money(int minor, String currency) {
  final value = minor / 100;
  try {
    return moneyFormat(currency, decimalDigits: 2)
        .format(value);
  } catch (_) {
    return '$currency ${value.toStringAsFixed(2)}';
  }
}

String _signedMoney(int minor, String currency) =>
    minor > 0 ? '+${_money(minor, currency)}' : _money(minor, currency);

String _date(DateTime value) => DateFormat('d MMM yyyy').format(value);

const _goodColor = AppColors.positive;
const _badColor = AppColors.negative;
const _barColor = AppColors.violet;
const _holdingTypes = {'bank', 'cash', 'wallet'};

Color? _gainColor(int? gain) {
  if (gain == null || gain == 0) return null;
  return gain > 0 ? _goodColor : _badColor;
}

IconData _assetIcon(String type) {
  switch (type) {
    case 'stocks':
      return Icons.candlestick_chart_outlined;
    case 'mutual_funds':
      return Icons.pie_chart_outline_rounded;
    case 'fixed_deposit':
    case 'recurring_deposit':
      return Icons.lock_clock_outlined;
    case 'ppf_epf_nps':
      return Icons.elderly_outlined;
    case 'gold':
      return Icons.diamond_outlined;
    case 'bonds':
      return Icons.receipt_long_outlined;
    case 'real_estate':
      return Icons.home_work_outlined;
    case 'crypto':
      return Icons.currency_bitcoin;
    default:
      return Icons.savings_outlined;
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
  int maxLength = 0,
}) {
  return TextField(
    controller: controller,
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

Future<DateTime?> _pickDate(BuildContext context, DateTime initial) {
  final today = forecastDate(DateTime.now());
  return showDatePicker(
    context: context,
    initialDate: initial.isAfter(today) ? today : initial,
    firstDate: DateTime(today.year - 40, 1, 1),
    lastDate: today,
  );
}

/// One holding with everything worked out for display.
class _Holding {
  const _Holding({
    required this.account,
    required this.details,
    required this.stats,
    required this.latest,
    required this.history,
  });

  final Map<String, dynamic> account;
  final Map<String, dynamic>? details;
  final HoldingStats stats;
  final Valuation? latest;
  final List<Valuation> history;

  String get id => account['id'].toString();
  String get name => account['name']?.toString() ?? 'Investment';
  String get currency => account['currency_code']?.toString() ?? 'INR';
  String get assetType => details?['asset_type']?.toString() ?? 'other';
  String? get institution {
    final value = details?['institution']?.toString() ?? '';
    return value.isEmpty ? null : value;
  }

  String? get notes {
    final value = details?['notes']?.toString() ?? '';
    return value.isEmpty ? null : value;
  }

  bool get isClosed => details?['status']?.toString() == 'closed';

  /// Yearly interest rate in basis points, when the holding grows on its own.
  int? get rateBps => (details?['interest_rate_bps'] as num?)?.toInt();
  String? get compounding => details?['compounding']?.toString();
  DateTime? get maturityDate =>
      DateTime.tryParse(details?['maturity_date']?.toString() ?? '');
  String? get schemeCode {
    final value = details?['mf_scheme_code']?.toString() ?? '';
    return value.isEmpty ? null : value;
  }

  String? get schemeName => details?['mf_scheme_name']?.toString();
  double? get units => parseNumber(details?['units']);
}

/// Investments: what you hold, what it is worth and what it has earned.
class InvestmentsScreen extends StatefulWidget {
  const InvestmentsScreen({
    super.key,
    required this.householdId,
    required this.accounts,
    required this.role,
    required this.onChanged,
    this.openAddOnStart = false,
    this.openAccountId,
  });

  /// Opens the add form as soon as the screen shows (from Add account).
  final bool openAddOnStart;

  /// Opens this one's details once loaded (tapped on Accounts).
  final String? openAccountId;

  final String householdId;
  final List<Map<String, dynamic>> accounts;
  final String role;

  /// Called after something was saved, so balances elsewhere can refresh.
  final Future<void> Function() onChanged;

  @override
  State<InvestmentsScreen> createState() => _InvestmentsScreenState();
}

class _InvestmentsScreenState extends State<InvestmentsScreen> {
  final InvestmentService _service = InvestmentService();
  final MutualFundService _funds = MutualFundService();

  bool _loading = true;
  bool _busy = false;
  bool _refreshing = false;
  String? _error;
  List<Map<String, dynamic>> _details = [];
  List<Valuation> _valuations = [];
  Map<String, List<HoldingTransfer>> _transfers = {};
  String? _currency;
  bool _showClosed = false;

  bool get _canEdit => widget.role != 'viewer';
  DateTime get _today => forecastDate(DateTime.now());

  List<Map<String, dynamic>> get _investmentAccounts => [
        for (final account in widget.accounts)
          if (account['account_type'] == 'investment') account,
      ];

  @override
  void initState() {
    super.initState();
    _load().then((_) => _refreshNavs());
    if (widget.openAddOnStart && widget.role != 'viewer') {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _add();
      });
    }
  }

  /// Looks up the latest NAV of every mutual fund that has a scheme and units
  /// saved, and records units x NAV as that day's value. Quiet on failure.
  Future<void> _refreshNavs({bool manual = false}) async {
    if (!_canEdit || _refreshing || !mounted) return;
    final funds = [
      for (final row in _details)
        if ((row['mf_scheme_code']?.toString() ?? '').isNotEmpty &&
            (parseNumber(row['units']) ?? 0) > 0 &&
            row['status']?.toString() != 'closed')
          row,
    ];
    if (funds.isEmpty) {
      if (manual) _toast('No mutual funds with a scheme and units yet.');
      return;
    }
    setState(() => _refreshing = true);
    var updated = 0;
    var failed = 0;
    try {
      final latest = latestValuations(_valuations);
      for (final row in funds) {
        final accountId = row['account_id'].toString();
        final nav =
            await _funds.latestNav(row['mf_scheme_code'].toString());
        final value = mutualFundValueMinor(parseNumber(row['units']), nav?.nav);
        if (nav == null || value == null) {
          failed++;
          continue;
        }
        final current = latest[accountId];
        if (current != null &&
            current.valueMinor == value &&
            !current.date.isBefore(nav.date)) {
          continue;
        }
        try {
          await _service.saveValuation(
            householdId: widget.householdId,
            accountId: accountId,
            date: nav.date,
            valueMinor: value,
          );
          updated++;
        } catch (_) {
          failed++;
        }
      }
      if (updated > 0) {
        await widget.onChanged();
        await _load();
      }
      if (manual) {
        _toast(updated > 0
            ? 'Updated $updated ${updated == 1 ? 'fund' : 'funds'} to the latest NAV.'
            : failed > 0
                ? 'Could not reach the NAV service. Try again later.'
                : 'Already up to date.');
      }
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  /// Monthly transfers into investments: the SIPs.
  List<RecurringTransaction> _sips = const [];

  List<RecurringTransaction> _sipsOf(String accountId) => [
        for (final r in _sips)
          if (r.transferAccountId == accountId) r,
      ];

  Future<void> _loadSips() async {
    try {
      final all = await RecurringTransactionService().load(widget.householdId);
      final ids = {for (final a in _investmentAccounts) a['id'].toString()};
      if (!mounted) return;
      setState(() => _sips = [
            for (final r in all)
              if (r.type == 'transfer' &&
                  r.frequency == 'monthly' &&
                  ids.contains(r.transferAccountId) &&
                  (r.isActive || r.endDate == null))
                r,
          ]);
    } catch (_) {
      // SIPs are shown when they load; the rest works without them.
    }
  }

  String _accountName(String id) =>
      widget.accounts
          .where((a) => a['id']?.toString() == id)
          .firstOrNull?['name']
          ?.toString() ??
      'Account';

  Future<void> _addSip(_Holding holding) async {
    final input = await showDialog<_SipInput>(
      context: context,
      builder: (_) => _AddSipDialog(
        fundName: holding.name,
        currency: holding.currency,
        accounts: [
          for (final a in widget.accounts)
            if (const {'bank', 'cash', 'wallet'}
                .contains(a['account_type']?.toString()))
              a,
        ],
      ),
    );
    if (input == null) return;
    var stepUpSaved = true;
    await _run(() async {
      stepUpSaved = await RecurringTransactionService().createSip(
        householdId: widget.householdId,
        fromAccountId: input.fromAccountId,
        fundAccountId: holding.id,
        amountMinor: input.amountMinor,
        currencyCode: holding.currency,
        startDate: input.startDate,
        fundName: holding.name,
        stepUpBps: input.stepUpBps,
        stepUpMinor: input.stepUpMinor,
      );
    });
    await _loadSips();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(stepUpSaved
            ? 'SIP started. It posts on its day each month.'
            : 'SIP started, without the step-up: run the latest database '
                'update to turn step-ups on.')));
  }

  Future<void> _sipAction(_DetailAction action, String id) async {
    final service = RecurringTransactionService();
    switch (action) {
      case _DetailAction.pauseSip:
        await _run(() => service.setActive(id, false), success: 'SIP paused.');
      case _DetailAction.resumeSip:
        await _run(() => service.setActive(id, true), success: 'SIP resumed.');
      case _DetailAction.stopSip:
        await _run(() => service.delete(id), success: 'SIP stopped.');
      case _DetailAction.changeSip:
        final sip = _sips.where((r) => r.id == id).firstOrNull;
        if (sip == null) return;
        final controller =
            TextEditingController(text: minorToInputText(sip.amountMinor));
        final amount = await showDialog<int>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Change SIP amount'),
            content: TextField(
              controller: controller,
              autofocus: true,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'Every month'),
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Cancel')),
              FilledButton(
                onPressed: () {
                  final v = parseMinorUnits(controller.text.trim());
                  if (v != null && v > 0) Navigator.pop(context, v);
                },
                child: const Text('Save'),
              ),
            ],
          ),
        );
        controller.dispose();
        if (amount == null) return;
        await _run(() => service.setAmount(id, amount),
            success: 'SIP amount changed.');
      default:
        return;
    }
    await _loadSips();
  }

  Future<void> _load() async {
    unawaited(_loadSips());
    setState(() {
      _loading = _details.isEmpty && _valuations.isEmpty;
      _error = null;
    });
    try {
      final details = await _service.loadDetails(widget.householdId);
      final valuations = await _service.loadValuations(widget.householdId);
      final transfers = await _service.loadTransfers(
        householdId: widget.householdId,
        accountIds: [for (final a in _investmentAccounts) a['id'].toString()],
      );
      if (!mounted) return;
      setState(() {
        _details = details;
        _valuations = valuations;
        _transfers = transfers;
        _loading = false;
      });
      _openRequested();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = InvestmentService.describeError(error);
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
      _showProblem('Could not save: ${InvestmentService.describeError(error)}');
      await widget.onChanged();
      await _load();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  List<_Holding> _holdings() {
    final detailsByAccount = {
      for (final row in _details) row['account_id'].toString(): row,
    };
    final latest = latestValuations(_valuations);
    final historyByAccount = <String, List<Valuation>>{};
    for (final v in _valuations) {
      (historyByAccount[v.accountId] ??= []).add(v);
    }
    final result = <_Holding>[];
    for (final account in _investmentAccounts) {
      final id = account['id'].toString();
      final details = detailsByAccount[id];
      final openingDate = DateTime.tryParse(
          details?['opening_date']?.toString() ?? '');
      final openingMinor =
          (account['opening_balance_minor'] as num?)?.toInt() ?? 0;
      var current = latest[id];
      final rate = (details?['interest_rate_bps'] as num?)?.toInt();
      if (rate != null) {
        // Grows on its own: today's value comes from the rate, not from a
        // typed-in value.
        current = Valuation(
          accountId: id,
          date: _today,
          valueMinor: accruedValueMinor(
            AutoHolding(
              accountId: id,
              openingMinor: openingMinor,
              openingDate: openingDate,
              transfers: _transfers[id] ?? const [],
              rateBps: rate,
              compounding: details?['compounding']?.toString(),
              maturityDate: DateTime.tryParse(
                  details?['maturity_date']?.toString() ?? ''),
            ),
            _today,
          ),
        );
      }
      final stats = computeHoldingStats(
        openingMinor: openingMinor,
        openingDate: openingDate,
        transfers: _transfers[id] ?? const [],
        valuation: current,
      );
      result.add(_Holding(
        account: account,
        details: details,
        stats: stats,
        latest: current,
        history: historyByAccount[id] ?? const [],
      ));
    }
    return result;
  }

  // ---------------------------------------------------------------------
  // Actions
  // ---------------------------------------------------------------------

  Future<void> _add() async {
    final result = await showDialog<_NewInvestmentInput>(
      context: context,
      builder: (_) => _AddInvestmentDialog(accounts: widget.accounts),
    );
    if (result == null) return;
    await _run(
      () async {
        await _service.create(
          householdId: widget.householdId,
          name: result.name,
          assetType: result.assetType,
          currency: result.currency,
          investedMinor: result.investedMinor,
          openingDate: result.investedMinor > 0 ? result.since : null,
          institution: result.institution,
          notes: result.notes,
          valueMinor: result.valueMinor,
          valueDate: result.valueMinor == null ? null : result.valueDate,
        );
      },
      success: '${result.name} added.',
    );
  }

  Future<void> _updateValue(_Holding holding) async {
    final result = await showDialog<_ValueInput>(
      context: context,
      builder: (_) => _ValueDialog(holding: holding),
    );
    if (result == null) return;
    await _run(
      () => _service.saveValuation(
        householdId: widget.householdId,
        accountId: holding.id,
        date: result.date,
        valueMinor: result.valueMinor,
      ),
      success: 'Value updated.',
    );
  }

  Future<void> _moveMoney(_Holding holding, {required bool moneyIn}) async {
    final result = await showDialog<_MoveInput>(
      context: context,
      builder: (_) => _MoveMoneyDialog(
        holding: holding,
        moneyIn: moneyIn,
        accounts: widget.accounts,
      ),
    );
    if (result == null) return;
    await _run(
      () => _service.recordTransfer(
        householdId: widget.householdId,
        holdingAccountId: holding.id,
        otherAccountId: result.accountId,
        moneyIn: moneyIn,
        amountMinor: result.amountMinor,
        currency: holding.currency,
        date: result.date,
        description: moneyIn
            ? 'Invested in ${holding.name}'
            : 'Withdrawn from ${holding.name}',
      ),
      success: moneyIn ? 'Investment recorded.' : 'Withdrawal recorded.',
    );
  }

  Future<void> _edit(_Holding holding) async {
    final result = await showDialog<_EditInput>(
      context: context,
      builder: (_) => _EditDialog(holding: holding, funds: _funds),
    );
    if (result == null) return;
    await _run(
      () => _service.saveDetails(
        householdId: widget.householdId,
        accountId: holding.id,
        exists: holding.details != null,
        assetType: result.assetType,
        institution: result.institution,
        notes: result.notes,
        auto: result.auto,
      ),
      success: 'Saved.',
    );
  }

  bool _openedRequested = false;

  /// The investment tapped on Accounts, opened once it has loaded.
  void _openRequested() {
    final id = widget.openAccountId;
    if (id == null || _openedRequested) return;
    final holding = _holdings().where((h) => h.id == id).firstOrNull;
    if (holding == null) return;
    _openedRequested = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _openDetails(holding);
    });
  }

  Future<void> _openDetails(_Holding holding) async {
    final outcome = await showDialog<_DetailsOutcome>(
      context: context,
      builder: (_) => _DetailsDialog(
        holding: holding,
        canEdit: _canEdit,
        sips: _sipsOf(holding.id),
        accountName: _accountName,
      ),
    );
    if (outcome == null || !mounted) return;
    switch (outcome.action) {
      case _DetailAction.addSip:
        await _addSip(holding);
      case _DetailAction.pauseSip:
      case _DetailAction.resumeSip:
      case _DetailAction.stopSip:
      case _DetailAction.changeSip:
        await _sipAction(outcome.action, outcome.sipId ?? '');
      case _DetailAction.update:
        await _updateValue(holding);
      case _DetailAction.invest:
        await _moveMoney(holding, moneyIn: true);
      case _DetailAction.withdraw:
        await _moveMoney(holding, moneyIn: false);
      case _DetailAction.edit:
        await _edit(holding);
      case _DetailAction.close:
        if (holding.details == null) {
          await _run(
            () => _service.saveDetails(
              householdId: widget.householdId,
              accountId: holding.id,
              exists: false,
              assetType: holding.assetType,
              institution: null,
              notes: null,
            ),
          );
        }
        await _run(() => _service.setClosed(holding.id, true),
            success: 'Marked as closed.');
      case _DetailAction.reopen:
        await _run(() => _service.setClosed(holding.id, false),
            success: 'Reopened.');
      case _DetailAction.deleteValue:
        final date = outcome.date;
        if (date != null) {
          await _run(() => _service.deleteValuation(holding.id, date),
              success: 'Value removed.');
        }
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
              label: const Text('Add investment'),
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

    final all = _holdings();
    final currencies = <String>{for (final h in all) h.currency}.toList()
      ..sort();
    final currency = currencies.contains(_currency)
        ? _currency!
        : (currencies.isEmpty ? 'INR' : currencies.first);
    final inCurrency = [
      for (final h in all)
        if (h.currency == currency) h,
    ];
    final active = [
      for (final h in inCurrency)
        if (!h.isClosed) h,
    ]..sort((a, b) => b.stats.currentMinor.compareTo(a.stats.currentMinor));
    final closed = [
      for (final h in inCurrency)
        if (h.isClosed) h,
    ];
    final portfolio = combineStats([for (final h in active) h.stats]);

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 900),
        child: RefreshIndicator(
          onRefresh: _load,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
            children: [
              const ScreenTitle(
                title: 'Investments',
                subtitle: 'What you have put in, what it is worth, and your '
                    'SIPs.',
              ),
              const SizedBox(height: 14),
              if (_canEdit &&
                  _details.any((row) =>
                      (row['mf_scheme_code']?.toString() ?? '').isNotEmpty))
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton.icon(
                      onPressed:
                          _refreshing ? null : () => _refreshNavs(manual: true),
                      icon: const Icon(Icons.refresh, size: 18),
                      label: Text(_refreshing
                          ? 'Updating NAVs...'
                          : 'Update mutual fund NAVs'),
                    ),
                  ),
                ),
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
                _summary(portfolio, currency),
                const SizedBox(height: 14),
                if (active.isNotEmpty) _allocation(active, currency),
                const SizedBox(height: 14),
                for (final h in active) _holdingCard(h),
                if (closed.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  TextButton.icon(
                    onPressed: () => setState(() => _showClosed = !_showClosed),
                    icon: Icon(
                        _showClosed ? Icons.expand_less : Icons.expand_more),
                    label: Text(_showClosed
                        ? 'Hide closed'
                        : 'Show closed (${closed.length})'),
                  ),
                  if (_showClosed)
                    for (final h in closed) _holdingCard(h),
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
            const Text('No investments yet',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
            const SizedBox(height: 8),
            Text(
              'Add a mutual fund, stocks, FD, gold or PPF. You will see what '
              'it is worth, how much you have gained and your yearly return '
              '(XIRR).',
              style: TextStyle(color: AppColors.inkSoft),
            ),
          ],
        ),
      ),
    );
  }

  Widget _summary(PortfolioStats portfolio, String currency) {
    final fraction = portfolio.returnFraction;
    final rate = portfolio.xirr;
    final sipMonthly = _sips
        .where((r) => r.isActive)
        .fold<int>(0, (t, r) => t + r.amountMinor);
    final activeSips = _sips.where((r) => r.isActive).length;
    Widget figure(String label, String value, {Color? color, String? note}) =>
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label,
                  style: const TextStyle(
                      color: AppColors.inkSoft, fontSize: 12)),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(value,
                    style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 15.5,
                        color: color ?? AppColors.ink)),
              ),
              if (note != null)
                Text(note,
                    style: const TextStyle(
                        color: AppColors.inkSoft, fontSize: 11.5)),
            ],
          ),
        );
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        gradient: AppGradients.heroSoft,
        borderRadius: BorderRadius.circular(22),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Worth now',
              style: TextStyle(color: AppColors.inkSoft, fontSize: 13)),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(_money(portfolio.currentMinor, currency),
                style: const TextStyle(
                    fontSize: 30, fontWeight: FontWeight.w800)),
          ),
          if (portfolio.unvaluedCount > 0)
            Text('${portfolio.unvaluedCount} without a value yet',
                style:
                    const TextStyle(color: AppColors.inkSoft, fontSize: 12)),
          const SizedBox(height: 12),
          Row(
            children: [
              figure('Put in', _money(portfolio.netInvestedMinor, currency)),
              figure(
                'Gain',
                _signedMoney(portfolio.gainMinor, currency),
                color: _gainColor(portfolio.gainMinor),
                note: [
                  if (fraction != null) percentLabel(fraction),
                  if (rate != null) '${percentLabel(rate)} a year',
                ].join(' · '),
              ),
              figure('SIPs a month', _money(sipMonthly, currency),
                  note: activeSips == 0
                      ? 'None yet'
                      : '$activeSips running'),
            ],
          ),
        ],
      ),
    );
  }

  Widget _allocation(List<_Holding> active, String currency) {
    final byType = <String, int>{};
    for (final h in active) {
      byType[h.assetType] = (byType[h.assetType] ?? 0) + h.stats.currentMinor;
    }
    final total = byType.values.fold<int>(0, (a, b) => a + b);
    if (total <= 0) return const SizedBox.shrink();
    final entries = byType.entries.where((e) => e.value > 0).toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    if (entries.isEmpty) return const SizedBox.shrink();

    return SoftCard(
      child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const CardTitle('Where your money is'),
            const SizedBox(height: 10),
            for (final e in entries)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 7),
                child: Row(
                  children: [
                    SizedBox(
                      width: 130,
                      child: Text(assetTypeLabel(e.key),
                          style: const TextStyle(fontSize: 13)),
                    ),
                    Expanded(
                      child: LinearProgressIndicator(
                        value: e.value / total,
                        color: _barColor,
                        minHeight: 8,
                      ),
                    ),
                    SizedBox(
                      width: 56,
                      child: Text(
                        '${(e.value * 100 / total).round()}%',
                        textAlign: TextAlign.right,
                        style: const TextStyle(fontSize: 13),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
    );
  }

  String _valueNote(_Holding h) {
    final rate = h.rateBps;
    if (rate != null) {
      return 'Worked out automatically: ${(rate / 100).toStringAsFixed(2)}% a '
          'year, ${compoundingLabel(h.compounding).toLowerCase()}';
    }
    final date = h.stats.valueDate;
    if (date == null) return 'No value yet. Showing what you put in.';
    final age = daysBetween(date, _today);
    final parts = <String>['Value as of ${_date(date)}'];
    if (h.schemeCode != null && (h.units ?? 0) > 0) parts.add('NAV updates itself');
    if (h.stats.newerFlowsCount > 0) {
      parts.add('${h.stats.newerFlowsCount} money '
          '${h.stats.newerFlowsCount == 1 ? 'move' : 'moves'} since');
    } else if (age > 30) {
      parts.add('$age days old');
    }
    return parts.join(' · ');
  }

  bool _isStale(_Holding h) {
    final date = h.stats.valueDate;
    if (date == null) return !h.isClosed;
    return h.stats.newerFlowsCount > 0 ||
        daysBetween(date, _today) > 30 && !h.isClosed;
  }

  Widget _holdingCard(_Holding h) {
    final stats = h.stats;
    final gain = stats.gainMinor;
    final lines = <String>[
      if (gain != null) _signedMoney(gain, h.currency),
      if (stats.returnFraction != null) percentLabel(stats.returnFraction!),
      if (stats.xirr != null) '${percentLabel(stats.xirr!)} a year',
      if (_sipsOf(h.id).any((r) => r.isActive))
        'SIP ${_money(_sipsOf(h.id).where((r) => r.isActive).fold<int>(0, (t, r) => t + r.amountMinor), h.currency)} a month',
    ];

    Widget pill(String label, VoidCallback onTap) => OutlinedButton(
          onPressed: _busy ? null : onTap,
          style: OutlinedButton.styleFrom(
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            side: const BorderSide(color: AppColors.outline),
            shape: const StadiumBorder(),
          ),
          child: Text(label, style: const TextStyle(fontSize: 13)),
        );

    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: SoftCard(
        padding: EdgeInsets.zero,
        child: InkWell(
          borderRadius: BorderRadius.circular(24),
          onTap: () => _openDetails(h),
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(
                        color: AppColors.background,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Icon(_assetIcon(h.assetType),
                          size: 22, color: AppColors.violet),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(h.name,
                              style: const TextStyle(
                                  fontWeight: FontWeight.w700, fontSize: 15)),
                          const SizedBox(height: 3),
                          Text(
                            [
                              assetTypeLabel(h.assetType),
                              if (h.institution != null) h.institution!,
                            ].join(' · '),
                            style: const TextStyle(
                                color: AppColors.inkSoft, fontSize: 12),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      _money(stats.currentMinor, h.currency),
                      style: const TextStyle(
                          fontWeight: FontWeight.w700, fontSize: 17),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                if (lines.isNotEmpty)
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 6),
                    decoration: BoxDecoration(
                      color: AppColors.background,
                      borderRadius: BorderRadius.circular(99),
                    ),
                    child: Text(
                      lines.join(' · '),
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 13,
                        color: _gainColor(gain),
                      ),
                    ),
                  ),
                const SizedBox(height: 8),
                Text(
                  _valueNote(h),
                  style: TextStyle(
                    fontSize: 12,
                    color: _isStale(h) ? _badColor : AppColors.inkSoft,
                  ),
                ),
                if (_canEdit && !h.isClosed) ...[
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      if (h.rateBps == null)
                        pill('Update value', () => _updateValue(h)),
                      pill('Invest', () => _moveMoney(h, moneyIn: true)),
                      pill(
                          _sipsOf(h.id).isEmpty ? '+ Add SIP' : '+ Another SIP',
                          () => _addSip(h)),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ===========================================================================
// Add an investment
// ===========================================================================

class _NewInvestmentInput {
  const _NewInvestmentInput({
    required this.name,
    required this.assetType,
    required this.currency,
    required this.investedMinor,
    required this.since,
    required this.institution,
    required this.notes,
    required this.valueMinor,
    required this.valueDate,
  });

  final String name;
  final String assetType;
  final String currency;
  final int investedMinor;
  final DateTime since;
  final String? institution;
  final String? notes;
  final int? valueMinor;
  final DateTime valueDate;
}

class _AddInvestmentDialog extends StatefulWidget {
  const _AddInvestmentDialog({required this.accounts});

  final List<Map<String, dynamic>> accounts;

  @override
  State<_AddInvestmentDialog> createState() => _AddInvestmentDialogState();
}

class _AddInvestmentDialogState extends State<_AddInvestmentDialog> {
  final _name = TextEditingController();
  final _institution = TextEditingController();
  final _invested = TextEditingController();
  final _value = TextEditingController();
  final _notes = TextEditingController();
  String _type = 'mutual_funds';
  late DateTime _since;
  late DateTime _valueDate;
  String _currency = 'INR';
  String? _error;

  @override
  void initState() {
    super.initState();
    _valueDate = forecastDate(DateTime.now());
    _since = DateTime(_valueDate.year - 1, _valueDate.month, _valueDate.day);
    if (widget.accounts.isNotEmpty) {
      _currency =
          widget.accounts.first['currency_code']?.toString() ?? 'INR';
    }
  }

  @override
  void dispose() {
    for (final c in [_name, _institution, _invested, _value, _notes]) {
      c.dispose();
    }
    super.dispose();
  }

  void _save() {
    final name = _name.text.trim();
    final investedText = _invested.text.trim();
    final invested = investedText.isEmpty ? 0 : parseMinorUnits(investedText);
    final valueText = _value.text.trim();
    final value = valueText.isEmpty ? null : parseMinorUnits(valueText);
    String? fail;
    if (name.isEmpty) {
      fail = 'Give it a name, like "Nifty index fund".';
    } else if (invested == null) {
      fail = 'Enter the amount you have put in as a number.';
    } else if (valueText.isNotEmpty && value == null) {
      fail = 'Enter the current value as a number.';
    } else if (invested == 0 && value == null) {
      fail = 'Enter what you have put in so far, or its current value.';
    }
    if (fail != null) {
      setState(() => _error = fail);
      return;
    }
    Navigator.of(context).pop(_NewInvestmentInput(
      name: name,
      assetType: _type,
      currency: _currency,
      investedMinor: invested!,
      since: _since,
      institution:
          _institution.text.trim().isEmpty ? null : _institution.text.trim(),
      notes: _notes.text.trim().isEmpty ? null : _notes.text.trim(),
      valueMinor: value,
      valueDate: _valueDate,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final currencies = <String>{
      for (final a in widget.accounts) a['currency_code']?.toString() ?? 'INR',
      'INR',
    }.toList()
      ..sort();

    return AlertDialog(
      title: const Text('Add investment'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _textField(_name, 'Name', maxLength: 80),
              const SizedBox(height: 4),
              _dropdown<String>(
                label: 'Type',
                value: _type,
                items: [
                  for (final t in assetTypes)
                    DropdownMenuItem(value: t, child: Text(assetTypeLabel(t))),
                ],
                onChanged: (value) => setState(() => _type = value ?? _type),
              ),
              const SizedBox(height: 12),
              _textField(_institution, 'Broker, bank or fund house (optional)',
                  maxLength: 100),
              const SizedBox(height: 4),
              if (currencies.length > 1)
                _dropdown<String>(
                  label: 'Currency',
                  value: _currency,
                  items: [
                    for (final c in currencies)
                      DropdownMenuItem(value: c, child: Text(c)),
                  ],
                  onChanged: (value) =>
                      setState(() => _currency = value ?? _currency),
                ),
              if (currencies.length > 1) const SizedBox(height: 12),
              _textField(
                _invested,
                'Put in so far',
                number: true,
                helper:
                    'Total you have invested till now. Later money you move in or out is added on its own.',
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: () async {
                  final picked = await _pickDate(context, _since);
                  if (picked != null) setState(() => _since = picked);
                },
                icon: const Icon(Icons.event_outlined, size: 18),
                label: Text('First invested around: ${_date(_since)}'),
              ),
              const SizedBox(height: 12),
              _textField(_value, 'Worth today', number: true,
                  helper: 'From your app or statement. You can update it later.'),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: () async {
                  final picked = await _pickDate(context, _valueDate);
                  if (picked != null) setState(() => _valueDate = picked);
                },
                icon: const Icon(Icons.event_available_outlined, size: 18),
                label: Text('Value as of: ${_date(_valueDate)}'),
              ),
              const SizedBox(height: 12),
              _textField(_notes, 'Notes (optional)', maxLength: 500),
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
        FilledButton(onPressed: _save, child: const Text('Add')),
      ],
    );
  }
}

// ===========================================================================
// Update the value
// ===========================================================================

class _ValueInput {
  const _ValueInput(this.valueMinor, this.date);

  final int valueMinor;
  final DateTime date;
}

class _ValueDialog extends StatefulWidget {
  const _ValueDialog({required this.holding});

  final _Holding holding;

  @override
  State<_ValueDialog> createState() => _ValueDialogState();
}

class _ValueDialogState extends State<_ValueDialog> {
  final _value = TextEditingController();
  late DateTime _when;
  String? _error;

  @override
  void initState() {
    super.initState();
    _when = forecastDate(DateTime.now());
    final latest = widget.holding.latest;
    if (latest != null) _value.text = minorToInputText(latest.valueMinor);
  }

  @override
  void dispose() {
    _value.dispose();
    super.dispose();
  }

  void _save() {
    final value = parseMinorUnits(_value.text.trim());
    if (value == null) {
      setState(() => _error = 'Enter the value as a number.');
      return;
    }
    Navigator.of(context).pop(_ValueInput(value, _when));
  }

  @override
  Widget build(BuildContext context) {
    final h = widget.holding;
    return AlertDialog(
      title: Text('Update ${h.name}'),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'What is it worth right now? Use the figure from your app or '
                'statement.',
                style: TextStyle(color: AppColors.inkSoft, fontSize: 13),
              ),
              const SizedBox(height: 12),
              _textField(_value, 'Worth', number: true),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: () async {
                  final picked = await _pickDate(context, _when);
                  if (picked != null) setState(() => _when = picked);
                },
                icon: const Icon(Icons.event_outlined, size: 18),
                label: Text('As of: ${_date(_when)}'),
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
// Put money in or take it out
// ===========================================================================

class _MoveInput {
  const _MoveInput(this.accountId, this.amountMinor, this.date);

  final String accountId;
  final int amountMinor;
  final DateTime date;
}

class _MoveMoneyDialog extends StatefulWidget {
  const _MoveMoneyDialog({
    required this.holding,
    required this.moneyIn,
    required this.accounts,
  });

  final _Holding holding;
  final bool moneyIn;
  final List<Map<String, dynamic>> accounts;

  @override
  State<_MoveMoneyDialog> createState() => _MoveMoneyDialogState();
}

class _MoveMoneyDialogState extends State<_MoveMoneyDialog> {
  final _amount = TextEditingController();
  String? _accountId;
  late DateTime _when;
  String? _error;

  List<Map<String, dynamic>> get _eligible => [
        for (final account in widget.accounts)
          if (_holdingTypes.contains(account['account_type']) &&
              account['currency_code'] == widget.holding.currency)
            account,
      ];

  @override
  void initState() {
    super.initState();
    _when = forecastDate(DateTime.now());
    final eligible = _eligible;
    _accountId = eligible.isEmpty ? null : eligible.first['id'].toString();
  }

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  void _save() {
    final amount = parseMinorUnits(_amount.text.trim());
    String? fail;
    if (amount == null || amount <= 0) {
      fail = 'Enter the amount.';
    } else if (_accountId == null) {
      fail = 'Choose an account.';
    }
    if (fail != null) {
      setState(() => _error = fail);
      return;
    }
    Navigator.of(context).pop(_MoveInput(_accountId!, amount!, _when));
  }

  @override
  Widget build(BuildContext context) {
    final h = widget.holding;
    final eligible = _eligible;
    return AlertDialog(
      title: Text(widget.moneyIn ? 'Invest in ${h.name}' : 'Withdraw from ${h.name}'),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _textField(_amount, 'Amount', number: true),
              const SizedBox(height: 12),
              if (eligible.isEmpty)
                const Text('You need a bank, cash or wallet account first.',
                    style: TextStyle(color: _badColor))
              else
                _dropdown<String?>(
                  label: widget.moneyIn ? 'Paid from' : 'Received in',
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
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: () async {
                  final picked = await _pickDate(context, _when);
                  if (picked != null) setState(() => _when = picked);
                },
                icon: const Icon(Icons.event_outlined, size: 18),
                label: Text('Date: ${_date(_when)}'),
              ),
              const SizedBox(height: 8),
              Text(
                widget.moneyIn
                    ? 'This moves the money out of the account above, so its balance goes down.'
                    : 'This adds the money to the account above, so its balance goes up.',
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
// Edit
// ===========================================================================

class _EditInput {
  const _EditInput(this.assetType, this.institution, this.notes, this.auto);

  final String assetType;
  final String? institution;
  final String? notes;
  final AutoValueSettings auto;
}

class _EditDialog extends StatefulWidget {
  const _EditDialog({required this.holding, required this.funds});

  final _Holding holding;
  final MutualFundService funds;

  @override
  State<_EditDialog> createState() => _EditDialogState();
}

class _EditDialogState extends State<_EditDialog> {
  late String _type;
  late final TextEditingController _institution;
  late final TextEditingController _notes;
  late final TextEditingController _rate;
  late final TextEditingController _units;
  late final TextEditingController _search;
  late String _compounding;
  DateTime? _maturity;
  String? _schemeCode;
  String? _schemeName;
  List<FundScheme> _results = const [];
  bool _searching = false;
  String? _searchNote;
  String? _error;

  @override
  void initState() {
    super.initState();
    final h = widget.holding;
    _type = h.assetType;
    if (!assetTypes.contains(_type)) _type = 'other';
    _institution = TextEditingController(text: h.institution ?? '');
    _notes = TextEditingController(text: h.notes ?? '');
    _rate = TextEditingController(
        text: h.rateBps == null ? '' : (h.rateBps! / 100).toString());
    _compounding = compoundingOptions.contains(h.compounding)
        ? h.compounding!
        : 'quarterly';
    _maturity = h.maturityDate;
    _schemeCode = h.schemeCode;
    _schemeName = h.schemeName;
    _units = TextEditingController(
        text: h.units == null ? '' : h.units.toString());
    _search = TextEditingController();
  }

  @override
  void dispose() {
    _institution.dispose();
    _notes.dispose();
    _rate.dispose();
    _units.dispose();
    _search.dispose();
    super.dispose();
  }

  Future<void> _runSearch() async {
    setState(() {
      _searching = true;
      _searchNote = null;
    });
    final found = await widget.funds.search(_search.text);
    if (!mounted) return;
    setState(() {
      _searching = false;
      _results = found;
      _searchNote = found.isEmpty
          ? 'No funds found. Type at least 3 letters of the fund name, or check your connection.'
          : null;
    });
  }

  Future<void> _pickMaturity() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _maturity ?? DateTime(now.year + 1, now.month, now.day),
      firstDate: DateTime(now.year - 40, 1, 1),
      lastDate: DateTime(now.year + 40, 12, 31),
    );
    if (picked != null) setState(() => _maturity = picked);
  }

  void _save() {
    int? rateBps;
    String? schemeCode;
    String? schemeName;
    double? units;

    if (isInterestType(_type)) {
      final text = _rate.text.trim();
      if (text.isNotEmpty) {
        final percent = parseNumber(text);
        if (percent == null || percent < 0 || percent > 100) {
          setState(() => _error = 'Enter the yearly interest rate as a number between 0 and 100.');
          return;
        }
        rateBps = (percent * 100).round();
      }
    }
    if (_type == 'mutual_funds' && _schemeCode != null) {
      schemeCode = _schemeCode;
      schemeName = _schemeName;
      final text = _units.text.trim();
      if (text.isEmpty) {
        setState(() => _error = 'Enter how many units you hold, or remove the fund.');
        return;
      }
      units = parseNumber(text);
      if (units == null || units < 0) {
        setState(() => _error = 'Units must be a number, like 125.532.');
        return;
      }
    }

    Navigator.of(context).pop(_EditInput(
      _type,
      _institution.text.trim().isEmpty ? null : _institution.text.trim(),
      _notes.text.trim().isEmpty ? null : _notes.text.trim(),
      AutoValueSettings(
        rateBps: rateBps,
        compounding: rateBps == null ? null : _compounding,
        maturityDate: rateBps == null ? null : _maturity,
        schemeCode: schemeCode,
        schemeName: schemeName,
        units: units,
      ),
    ));
  }

  List<Widget> _interestFields() {
    return [
      const SizedBox(height: 16),
      const Text('Automatic value',
          style: TextStyle(fontWeight: FontWeight.w700)),
      const SizedBox(height: 4),
      Text(
        'Enter the yearly interest rate and the app works out the value from '
        'what you put in, so you do not have to update it. Leave it empty to '
        'type values in yourself.',
        style: TextStyle(color: AppColors.inkSoft, fontSize: 12),
      ),
      const SizedBox(height: 12),
      _textField(_rate, 'Interest rate, % a year (like 7.1)', number: true),
      const SizedBox(height: 12),
      _dropdown<String>(
        label: 'Interest is',
        value: _compounding,
        items: [
          for (final c in compoundingOptions)
            DropdownMenuItem(value: c, child: Text(compoundingLabel(c))),
        ],
        onChanged: (value) => setState(() => _compounding = value ?? _compounding),
      ),
      const SizedBox(height: 12),
      Row(
        children: [
          Expanded(
            child: Text(
              _maturity == null
                  ? 'No maturity date'
                  : 'Matures on ${_date(_maturity!)}',
            ),
          ),
          TextButton(
            onPressed: _pickMaturity,
            child: Text(_maturity == null ? 'Set date' : 'Change'),
          ),
          if (_maturity != null)
            TextButton(
              onPressed: () => setState(() => _maturity = null),
              child: const Text('Clear'),
            ),
        ],
      ),
    ];
  }

  List<Widget> _fundFields() {
    return [
      const SizedBox(height: 16),
      const Text('Automatic value',
          style: TextStyle(fontWeight: FontWeight.w700)),
      const SizedBox(height: 4),
      Text(
        'Pick the fund and enter the units you hold. The app looks up the '
        'latest NAV (from AMFI, through mfapi.in) and works out the value. '
        'Update the units after you buy or sell.',
        style: TextStyle(color: AppColors.inkSoft, fontSize: 12),
      ),
      const SizedBox(height: 12),
      if (_schemeCode != null)
        Row(
          children: [
            Expanded(
              child: Text(
                _schemeName ?? 'Scheme $_schemeCode',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
            TextButton(
              onPressed: () => setState(() {
                _schemeCode = null;
                _schemeName = null;
              }),
              child: const Text('Remove'),
            ),
          ],
        )
      else ...[
        Row(
          children: [
            Expanded(child: _textField(_search, 'Search fund name')),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: _searching ? null : _runSearch,
              child: Text(_searching ? '...' : 'Search'),
            ),
          ],
        ),
        if (_searchNote != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(_searchNote!,
                style: TextStyle(color: AppColors.inkSoft, fontSize: 12)),
          ),
        for (final scheme in _results)
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(scheme.name, style: const TextStyle(fontSize: 13)),
            onTap: () => setState(() {
              _schemeCode = scheme.code;
              _schemeName = scheme.name;
              _results = const [];
            }),
          ),
      ],
      if (_schemeCode != null) ...[
        const SizedBox(height: 12),
        _textField(_units, 'Units you hold (like 125.532)', number: true),
      ],
    ];
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('Edit ${widget.holding.name}'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _dropdown<String>(
                label: 'Type',
                value: _type,
                items: [
                  for (final t in assetTypes)
                    DropdownMenuItem(value: t, child: Text(assetTypeLabel(t))),
                ],
                onChanged: (value) => setState(() {
                  _type = value ?? _type;
                  _error = null;
                }),
              ),
              const SizedBox(height: 12),
              _textField(_institution, 'Broker, bank or fund house',
                  maxLength: 100),
              const SizedBox(height: 4),
              _textField(_notes, 'Notes', maxLength: 500),
              if (isInterestType(_type)) ..._interestFields(),
              if (_type == 'mutual_funds') ..._fundFields(),
              if (_error != null) ...[
                const SizedBox(height: 12),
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
// Details
// ===========================================================================

enum _DetailAction {
  addSip,
  pauseSip,
  resumeSip,
  stopSip,
  changeSip,
  update,
  invest,
  withdraw,
  edit,
  close,
  reopen,
  deleteValue,
}

class _DetailsOutcome {
  const _DetailsOutcome(this.action, [this.date, this.sipId]);

  final _DetailAction action;
  final DateTime? date;
  final String? sipId;
}

class _DetailsDialog extends StatelessWidget {
  const _DetailsDialog({
    required this.holding,
    required this.canEdit,
    required this.sips,
    required this.accountName,
  });

  final _Holding holding;
  final bool canEdit;
  final List<RecurringTransaction> sips;
  final String Function(String id) accountName;

  String _ordinal(int day) {
    if (day >= 11 && day <= 13) return '${day}th';
    return switch (day % 10) {
      1 => '${day}st',
      2 => '${day}nd',
      3 => '${day}rd',
      _ => '${day}th',
    };
  }

  Widget _sipsCard(BuildContext context) {
    final currency = holding.currency;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        border: Border.all(color: AppColors.outline),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text('SIPs',
                    style:
                        TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
              ),
              if (canEdit && !holding.isClosed)
                TextButton(
                  onPressed: () => Navigator.of(context)
                      .pop(const _DetailsOutcome(_DetailAction.addSip)),
                  child: const Text('+ Add SIP'),
                ),
            ],
          ),
          if (sips.isEmpty)
            const Text(
                'No SIP yet. Add one to invest a fixed amount every month.',
                style: TextStyle(color: AppColors.inkSoft, fontSize: 12.5)),
          for (final sip in sips)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                            '${_money(sip.amountMinor, currency)} every month '
                            'on the ${_ordinal(sip.nextDueDate.day)}',
                            style:
                                const TextStyle(fontWeight: FontWeight.w700)),
                      ),
                      Text(sip.isActive ? 'Active' : 'Paused',
                          style: TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 12,
                              color: sip.isActive
                                  ? AppColors.positive
                                  : const Color(0xFFB45309))),
                    ],
                  ),
                  Text(
                    [
                      'From ${accountName(sip.accountId)}',
                      'next ${DateFormat('d MMM').format(sip.nextDueDate)}',
                      if (sip.stepUpBps != null)
                        '+${(sip.stepUpBps! / 100).toStringAsFixed(sip.stepUpBps! % 100 == 0 ? 0 : 1)}% a year',
                      if (sip.stepUpMinor != null)
                        '+${_money(sip.stepUpMinor!, currency)} a year',
                    ].join(' · '),
                    style: const TextStyle(
                        color: AppColors.inkSoft, fontSize: 12.5),
                  ),
                  if (canEdit)
                    Wrap(
                      spacing: 4,
                      children: [
                        TextButton(
                          onPressed: () => Navigator.of(context).pop(
                              _DetailsOutcome(
                                  sip.isActive
                                      ? _DetailAction.pauseSip
                                      : _DetailAction.resumeSip,
                                  null,
                                  sip.id)),
                          child: Text(sip.isActive ? 'Pause' : 'Resume'),
                        ),
                        TextButton(
                          onPressed: () => Navigator.of(context).pop(
                              _DetailsOutcome(
                                  _DetailAction.changeSip, null, sip.id)),
                          child: const Text('Change'),
                        ),
                        TextButton(
                          onPressed: () => Navigator.of(context).pop(
                              _DetailsOutcome(
                                  _DetailAction.stopSip, null, sip.id)),
                          style: TextButton.styleFrom(
                              foregroundColor: AppColors.negative),
                          child: const Text('Stop'),
                        ),
                      ],
                    ),
                ],
              ),
            ),
          const SizedBox(height: 4),
          const Text(
            'Posted on the day from the bank. If the bank is short that '
            'month, it is skipped and you are told.',
            style: TextStyle(color: AppColors.inkSoft, fontSize: 11.5),
          ),
        ],
      ),
    );
  }

  Widget _fact(String label, String value, {Color? color}) {
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label,
              style: const TextStyle(color: AppColors.inkSoft, fontSize: 12)),
          const SizedBox(height: 4),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(value,
                style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                    color: color ?? AppColors.ink)),
          ),
        ],
      ),
    );
  }

  Widget _factRow(List<Widget> children) => Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0) const SizedBox(width: 12),
            children[i],
          ],
        ],
      );

  Widget _note(String text, {Color? color}) => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: AppColors.background,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Text(text,
            style: TextStyle(color: color ?? AppColors.inkSoft, fontSize: 12.5)),
      );

  @override
  Widget build(BuildContext context) {
    final h = holding;
    final s = h.stats;
    final gain = s.gainMinor;

    void act(_DetailAction a) => Navigator.of(context).pop(_DetailsOutcome(a));
    return AlertDialog(
      titlePadding: const EdgeInsets.fromLTRB(8, 12, 8, 0),
      title: Row(
        children: [
          IconButton(
            tooltip: 'Close',
            onPressed: () => Navigator.of(context).pop(),
            icon: const Icon(Icons.close),
          ),
          Expanded(
            child: Text(h.name,
                maxLines: 2,
                style: const TextStyle(
                    fontSize: 20, fontWeight: FontWeight.w700)),
          ),
          if (canEdit)
            PopupMenuButton<_DetailAction>(
              tooltip: 'More',
              onSelected: act,
              itemBuilder: (_) => [
                const PopupMenuItem(
                    value: _DetailAction.edit, child: Text('Edit')),
                if (!h.isClosed) ...[
                  const PopupMenuItem(
                      value: _DetailAction.invest,
                      child: Text('Put money in')),
                  const PopupMenuItem(
                      value: _DetailAction.withdraw,
                      child: Text('Take money out')),
                ],
                PopupMenuItem(
                  value: h.isClosed
                      ? _DetailAction.reopen
                      : _DetailAction.close,
                  child: Text(h.isClosed ? 'Reopen' : 'Mark closed'),
                ),
              ],
            ),
        ],
      ),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                [
                  assetTypeLabel(h.assetType),
                  if (h.institution != null) h.institution!,
                ].join(' · '),
                style: const TextStyle(color: AppColors.inkSoft, fontSize: 13),
              ),
              const SizedBox(height: 16),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  gradient: AppGradients.heroSoft,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Worth now',
                        style: TextStyle(
                            color: AppColors.inkSoft, fontSize: 13)),
                    const SizedBox(height: 4),
                    Text(_money(s.currentMinor, h.currency),
                        style: const TextStyle(
                            fontSize: 28,
                            fontWeight: FontWeight.w700,
                            color: AppColors.ink)),
                    if (gain != null) ...[
                      const SizedBox(height: 6),
                      Text(
                        [
                          _signedMoney(gain, h.currency),
                          if (s.returnFraction != null)
                            percentLabel(s.returnFraction!),
                        ].join(' · '),
                        style: TextStyle(
                            fontWeight: FontWeight.w700,
                            color: _gainColor(gain)),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  border: Border.all(color: AppColors.outline),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: _factRow([
                  _fact('Put in', _money(s.investedMinor, h.currency)),
                  _fact('Taken out', _money(s.withdrawnMinor, h.currency)),
                  _fact('Yearly return',
                      s.xirr == null ? '-' : percentLabel(s.xirr!),
                      color: s.xirr == null
                          ? null
                          : _gainColor((s.xirr! * 1000).round())),
                ]),
              ),
              if (s.xirr == null && s.hasValue) ...[
                const SizedBox(height: 8),
                const Text(
                  'Yearly return needs money put in at least a month before the value date.',
                  style: TextStyle(color: AppColors.inkSoft, fontSize: 12),
                ),
              ],
              if (s.newerFlowsCount > 0) ...[
                const SizedBox(height: 12),
                _note(
                  '${s.newerFlowsCount} money '
                  '${s.newerFlowsCount == 1 ? 'move' : 'moves'} since the '
                  'last value (net ${_signedMoney(s.newerNetMinor, h.currency)}). '
                  'Update the value to include '
                  '${s.newerFlowsCount == 1 ? 'it' : 'them'} in the returns.',
                  color: _badColor,
                ),
              ],
              if (h.rateBps != null) ...[
                const SizedBox(height: 12),
                _note(
                  'The value is worked out from what you put in, at '
                  '${(h.rateBps! / 100).toStringAsFixed(2)}% a year '
                  '(${compoundingLabel(h.compounding).toLowerCase()})'
                  '${h.maturityDate == null ? '' : ', until maturity on ${_date(h.maturityDate!)}'}. '
                  'It is an estimate; the bank\'s figure may differ slightly.',
                  color: AppColors.ink,
                ),
              ],
              if (h.schemeCode != null) ...[
                const SizedBox(height: 12),
                _note(
                  '${h.schemeName ?? 'Fund ${h.schemeCode}'}: '
                  '${h.units == null ? 'no units saved' : '${h.units} units'}. '
                  'The value is units times the latest NAV.',
                  color: AppColors.ink,
                ),
              ],
              if (h.notes != null) ...[
                const SizedBox(height: 12),
                _note(h.notes!, color: AppColors.ink),
              ],
              const SizedBox(height: 20),
              const CardTitle('Value history'),
              const SizedBox(height: 8),
              if (h.history.isEmpty)
                const Text('No values yet.',
                    style: TextStyle(color: AppColors.inkSoft, fontSize: 13))
              else
                ClipRRect(
                  borderRadius: BorderRadius.circular(16),
                  child: Container(
                    decoration: BoxDecoration(
                      border: Border.all(color: AppColors.outline),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Column(
                      children: [
                        for (final e in h.history.take(12).toList().asMap().entries)
                          Container(
                            color: e.key.isOdd
                                ? AppColors.background
                                : Colors.white,
                            padding: EdgeInsets.fromLTRB(
                                14, 4, canEdit ? 4 : 14, 4),
                            child: Row(
                              children: [
                                Expanded(child: Text(_date(e.value.date))),
                                Text(_money(e.value.valueMinor, h.currency),
                                    style: const TextStyle(
                                        fontWeight: FontWeight.w600)),
                                if (canEdit)
                                  IconButton(
                                    tooltip: 'Remove this value',
                                    visualDensity: VisualDensity.compact,
                                    icon: const Icon(Icons.delete_outline,
                                        size: 18),
                                    onPressed: () => Navigator.of(context)
                                        .pop(_DetailsOutcome(
                                            _DetailAction.deleteValue,
                                            e.value.date)),
                                  ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              const SizedBox(height: 16),
              _sipsCard(context),
            ],
          ),
        ),
      ),
      actionsPadding: const EdgeInsets.fromLTRB(24, 0, 24, 20),
      actions: [
        if (canEdit && !h.isClosed && h.rateBps == null)
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              style:
                  FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
              onPressed: () => act(_DetailAction.update),
              child: const Text('Update value'),
            ),
          ),
      ],
    );
  }
}

class _SipInput {
  const _SipInput({
    required this.fromAccountId,
    required this.amountMinor,
    required this.startDate,
    this.stepUpBps,
    this.stepUpMinor,
  });
  final String fromAccountId;
  final int amountMinor;
  final DateTime startDate;
  final int? stepUpBps;
  final int? stepUpMinor;
}

/// Starting a SIP: how much, from which account, from when, and an
/// optional yearly step-up (a percentage or a fixed amount).
class _AddSipDialog extends StatefulWidget {
  const _AddSipDialog({
    required this.fundName,
    required this.currency,
    required this.accounts,
  });

  final String fundName;
  final String currency;
  final List<Map<String, dynamic>> accounts;

  @override
  State<_AddSipDialog> createState() => _AddSipDialogState();
}

class _AddSipDialogState extends State<_AddSipDialog> {
  final _amount = TextEditingController();
  final _stepAmount = TextEditingController();
  String? _from;
  late DateTime _start;
  bool _stepUp = false;
  int? _stepBps = 1000; // null: a fixed amount instead
  String? _error;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _start = DateTime(now.year, now.month + 1, 5);
    _from = widget.accounts.isEmpty
        ? null
        : widget.accounts.first['id'].toString();
  }

  @override
  void dispose() {
    _amount.dispose();
    _stepAmount.dispose();
    super.dispose();
  }

  int? get _amountMinor {
    final v = parseMinorUnits(_amount.text.trim());
    return v == null || v <= 0 ? null : v;
  }

  /// What goes in over five years, step-ups included.
  int? get _fiveYears {
    final base = _amountMinor;
    if (base == null) return null;
    var monthly = base;
    var total = 0;
    final fixed = parseMinorUnits(_stepAmount.text.trim()) ?? 0;
    for (var year = 0; year < 5; year++) {
      total += monthly * 12;
      if (!_stepUp) continue;
      monthly = _stepBps != null
          ? monthly + (monthly * _stepBps! + 5000) ~/ 10000
          : monthly + fixed;
    }
    return total;
  }

  void _save() {
    final amount = _amountMinor;
    int? stepMinor;
    String? fail;
    if (amount == null) {
      fail = 'Enter the amount for each month.';
    } else if (_from == null) {
      fail = 'Choose the account it is paid from.';
    } else if (_stepUp && _stepBps == null) {
      stepMinor = parseMinorUnits(_stepAmount.text.trim());
      if (stepMinor == null || stepMinor <= 0) {
        fail = 'Enter how much it goes up each year.';
      }
    }
    if (fail != null) {
      setState(() => _error = fail);
      return;
    }
    Navigator.of(context).pop(_SipInput(
      fromAccountId: _from!,
      amountMinor: amount!,
      startDate: _start,
      stepUpBps: _stepUp ? _stepBps : null,
      stepUpMinor: _stepUp && _stepBps == null ? stepMinor : null,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final five = _fiveYears;
    return AlertDialog(
      title: Text('Add SIP · ${widget.fundName}'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _amount,
                autofocus: true,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(
                  labelText: 'Amount every month',
                  prefixText: '${currencySymbol(widget.currency).trim()} ',
                ),
                onChanged: (_) => setState(() => _error = null),
              ),
              const SizedBox(height: 12),
              if (widget.accounts.isEmpty)
                const Text('Add a bank account to pay the SIP from first.',
                    style: TextStyle(color: AppColors.negative))
              else
                DropdownButtonFormField<String>(
                  initialValue: _from,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Paid from'),
                  items: [
                    for (final a in widget.accounts)
                      DropdownMenuItem(
                        value: a['id'].toString(),
                        child: Text(a['name']?.toString() ?? 'Account',
                            overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  onChanged: (v) => setState(() => _from = v),
                ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: () async {
                  final now = DateTime.now();
                  final picked = await showDatePicker(
                    context: context,
                    initialDate: _start,
                    firstDate: DateTime(now.year - 1),
                    lastDate: DateTime(now.year + 2),
                    helpText: 'First SIP on',
                  );
                  if (picked != null) setState(() => _start = picked);
                },
                icon: const Icon(Icons.event_outlined, size: 18),
                label: Text(
                    'First SIP on ${DateFormat('d MMM yyyy').format(_start)} '
                    '(then every month)'),
              ),
              const SizedBox(height: 8),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Step up every year'),
                subtitle: const Text('Raise the SIP once a year'),
                value: _stepUp,
                onChanged: (v) => setState(() => _stepUp = v),
              ),
              if (_stepUp) ...[
                Wrap(
                  spacing: 6,
                  children: [
                    for (final (bps, label) in const [
                      (500, '5%'),
                      (1000, '10%'),
                      (1500, '15%'),
                    ])
                      ChoiceChip(
                        label: Text(label),
                        selected: _stepBps == bps,
                        onSelected: (_) => setState(() => _stepBps = bps),
                      ),
                    ChoiceChip(
                      label: const Text('₹ amount'),
                      selected: _stepBps == null,
                      onSelected: (_) => setState(() => _stepBps = null),
                    ),
                  ],
                ),
                if (_stepBps == null)
                  TextField(
                    controller: _stepAmount,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(
                        labelText: 'Goes up by, each year'),
                    onChanged: (_) => setState(() => _error = null),
                  ),
                const SizedBox(height: 4),
                Text(
                  'Each year from ${DateFormat('MMMM').format(_start)}.',
                  style:
                      const TextStyle(color: AppColors.inkSoft, fontSize: 12.5),
                ),
              ],
              if (five != null) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF7F3FF),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    'In 5 years you will have put in about '
                    '${_money(five, widget.currency)}. It posts '
                    'automatically; if the bank is short that month, it is '
                    'skipped and you are told.',
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(_error!,
                    style: const TextStyle(color: AppColors.negative)),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel')),
        FilledButton(
          onPressed: widget.accounts.isEmpty ? null : _save,
          child: const Text('Start SIP'),
        ),
      ],
    );
  }
}
