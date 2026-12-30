import 'dart:async';

import '../services/perf_log.dart';
import '../models/money_format.dart';
import 'package:intl/intl.dart';
import '../theme/app_theme.dart';
import '../widgets/form_page.dart';
import 'package:material_ui/material_ui.dart';

import '../models/cash_forecast.dart' show daysBetween, forecastDate;
import '../models/credit_card_statement.dart'
    show minorToInputText, parseMinorUnits;
import '../models/investment.dart';
import '../models/investment_auto.dart';
import '../models/recurring_transaction.dart';
import '../models/sip_schedule.dart';
import '../services/investment_service.dart';
import '../services/recurring_transaction_service.dart';
import '../services/mutual_fund_service.dart';
import '../widgets/skeleton.dart';

part 'investments_dialogs.dart';

String _money(int minor, String currency) {
  final value = minor / 100;
  try {
    return moneyFormat(currency, decimalDigits: 0)
        .format(value);
  } catch (_) {
    return '$currency ${value.toStringAsFixed(0)}';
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
    this.onStartAddDone,
    this.openAccountId,
  });

  /// Opens the add form as soon as the screen shows (from Add account).
  /// After the form opened by [openAddOnStart] closes, saved or not: takes
  /// the person back to where they started (Accounts).
  final VoidCallback? onStartAddDone;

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
  String? _assetFilter;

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
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        await _add();
        if (mounted) widget.onStartAddDone?.call();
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
        } catch (failure) {
          noteProblem('investments: refreshNavs', failure);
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
    } catch (failure) {
      noteProblem('investments: loadSips', failure);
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
    final input = await showModalBottomSheet<_SipInput>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(26))),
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
        await _run(() => service.stop(id),
            success: 'SIP stopped. Its payments so far stay in the history.');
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

  /// True when the last save failed.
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
    String? createdId;
    await _run(
      () async {
        createdId = await _service.create(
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
    if (!mounted || createdId == null) return;
    final holding =
        _holdings().where((h) => h.id == createdId).firstOrNull;
    if (holding == null) return;
    if (result.moneyInNow) await _moveMoney(holding, moneyIn: true);
    if (!mounted) return;
    if (result.addSip) await _addSip(holding);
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

  /// The investment's own page. An action chosen there runs here as before,
  /// then the page opens again with the fresh figures, unless saving failed
  /// (so the message saying why stays in view).
  Future<void> _openDetails(_Holding holding) async {
    final outcome = await Navigator.of(context).push<_DetailsOutcome>(
      MaterialPageRoute<_DetailsOutcome>(
        builder: (_) => _DetailsDialog(
          holding: holding,
          canEdit: _canEdit,
          sips: _sipsOf(holding.id),
          accountName: _accountName,
          transfers: _transfers[holding.id] ?? const [],
        ),
      ),
    );
    if (outcome == null || !mounted) return;
    _lastRunFailed = false;
    await _runDetailAction(holding, outcome);
    if (!mounted || _lastRunFailed) return;
    final fresh = _holdings().where((h) => h.id == holding.id).firstOrNull;
    if (fresh != null) await _openDetails(fresh);
  }

  Future<void> _runDetailAction(
      _Holding holding, _DetailsOutcome outcome) async {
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
          ? FloatingActionButton(
              tooltip: 'Add investment',
              onPressed: _busy ? null : _add,
              child: const Icon(Icons.add),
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
    final assetTypes = <String>{for (final h in active) h.assetType}.toList()
      ..sort();
    final selectedType =
        assetTypes.contains(_assetFilter) ? _assetFilter : null;
    final visibleActive = selectedType == null
        ? active
        : [
            for (final h in active)
              if (h.assetType == selectedType) h,
          ];
    final hasMutualFunds = _canEdit &&
        _details.any(
            (row) => (row['mf_scheme_code']?.toString() ?? '').isNotEmpty);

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
                subtitle: 'What you have put in and what it is worth.',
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
                      onChanged: (value) => setState(() {
                        _currency = value;
                        _assetFilter = null;
                      }),
                    ),
                  ),
                ),
              if (all.isEmpty)
                _emptyCard()
              else ...[
                _summary(portfolio, currency),
                if (_canEdit || assetTypes.length > 1) ...[
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (_canEdit)
                        ActionChip(
                          avatar: const Icon(Icons.add_rounded,
                              size: 18, color: AppColors.violet),
                          label: const Text(
                            'Add investment',
                            style: TextStyle(
                              color: AppColors.violet,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          backgroundColor: const Color(0xFFF5F0FF),
                          side: const BorderSide(color: Color(0xFFD9D0F8)),
                          materialTapTargetSize:
                              MaterialTapTargetSize.padded,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 6),
                          onPressed: _busy ? null : _add,
                        ),
                      if (hasMutualFunds)
                        ActionChip(
                          avatar: Icon(
                            Icons.refresh_rounded,
                            size: 18,
                            color: _refreshing
                                ? AppColors.inkSoft
                                : AppColors.violet,
                          ),
                          label: Text(
                            _refreshing ? 'Updating NAVs...' : 'Update NAVs',
                            style: TextStyle(
                              color: _refreshing
                                  ? AppColors.inkSoft
                                  : AppColors.ink,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          backgroundColor: Colors.white,
                          side: BorderSide(
                              color:
                                  AppColors.outline.withValues(alpha: 0.9)),
                          materialTapTargetSize:
                              MaterialTapTargetSize.padded,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 6),
                          onPressed: _refreshing
                              ? null
                              : () => _refreshNavs(manual: true),
                        ),
                    ],
                  ),
                ],
                if (assetTypes.length > 1) ...[
                  const SizedBox(height: 10),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: ChoiceChip(
                            label: const Text('All'),
                            selected: selectedType == null,
                            showCheckmark: false,
                            selectedColor: AppColors.violet,
                            side: BorderSide(
                              color: selectedType == null
                                  ? AppColors.violet
                                  : AppColors.outline.withValues(alpha: 0.9),
                            ),
                            labelStyle: TextStyle(
                              color: selectedType == null
                                  ? Colors.white
                                  : AppColors.inkSoft,
                              fontWeight: FontWeight.w600,
                            ),
                            materialTapTargetSize:
                                MaterialTapTargetSize.padded,
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 6),
                            onSelected: (_) =>
                                setState(() => _assetFilter = null),
                          ),
                        ),
                        for (final type in assetTypes)
                          Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: ChoiceChip(
                              label: Text(assetTypeLabel(type)),
                              selected: selectedType == type,
                              showCheckmark: false,
                              selectedColor: AppColors.violet,
                              side: BorderSide(
                                color: selectedType == type
                                    ? AppColors.violet
                                    : AppColors.outline.withValues(alpha: 0.9),
                              ),
                              labelStyle: TextStyle(
                                color: selectedType == type
                                    ? Colors.white
                                    : AppColors.inkSoft,
                                fontWeight: FontWeight.w600,
                              ),
                              materialTapTargetSize:
                                  MaterialTapTargetSize.padded,
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 6),
                              onSelected: (_) => setState(() => _assetFilter =
                                  selectedType == type ? null : type),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 18),
                if (active.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                              selectedType == null
                                  ? 'Your investments'
                                  : assetTypeLabel(selectedType),
                              style: const TextStyle(
                                  fontWeight: FontWeight.w800, fontSize: 17)),
                        ),
                        Text('${visibleActive.length}',
                            style: const TextStyle(
                                color: AppColors.inkSoft,
                                fontSize: 13,
                                fontFeatures: [FontFeature.tabularFigures()])),
                      ],
                    ),
                  ),
                for (final h in visibleActive) _holdingCard(h),
                if (closed.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      minimumSize: const Size(0, 44),
                      tapTargetSize: MaterialTapTargetSize.padded,
                    ),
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
                if (active.length > 1) ...[
                  const SizedBox(height: 8),
                  _allocation(active, currency),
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
                        color: color ?? AppColors.ink,
                        fontFeatures: const [FontFeature.tabularFigures()])),
              ),
              if (note != null)
                Text(note,
                    style: const TextStyle(
                        color: AppColors.inkSoft, fontSize: 11.5)),
            ],
          ),
        );
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        gradient: AppGradients.heroSoft,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: AppColors.outline.withValues(alpha: 0.9)),
        boxShadow: appCardShadow,
      ),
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
                    const Text('Worth now',
                        style:
                            TextStyle(color: AppColors.inkSoft, fontSize: 13)),
                    const SizedBox(height: 2),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(_money(portfolio.currentMinor, currency),
                          style: const TextStyle(
                              fontSize: 30,
                              fontWeight: FontWeight.w800,
                              color: AppColors.ink,
                              fontFeatures: [FontFeature.tabularFigures()])),
                    ),
                    if (portfolio.unvaluedCount > 0)
                      Text('${portfolio.unvaluedCount} without a value yet',
                          style: const TextStyle(
                              color: AppColors.inkSoft, fontSize: 12)),
                  ],
                ),
              ),
              if (rate != null) ...[
                const SizedBox(width: 12),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.85),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                        color: AppColors.outline.withValues(alpha: 0.9)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      const Text(
                        'XIRR',
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.7,
                          color: AppColors.inkSoft,
                        ),
                      ),
                      Text(
                        percentLabel(rate),
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                          color: rate > 0
                              ? _goodColor
                              : rate < 0
                                  ? _badColor
                                  : AppColors.ink,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 14),
          Divider(
              height: 1,
              thickness: 1,
              color: Colors.white.withValues(alpha: 0.8)),
          const SizedBox(height: 14),
          Row(
            children: [
              figure('Put in', _money(portfolio.netInvestedMinor, currency)),
              figure(
                'Gain',
                _signedMoney(portfolio.gainMinor, currency),
                color: _gainColor(portfolio.gainMinor),
                note: fraction != null ? '${percentLabel(fraction)} total' : null,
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
                        style: const TextStyle(
                            fontSize: 13,
                            fontFeatures: [FontFeature.tabularFigures()]),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
    );
  }

  bool _isStale(_Holding h) {
    final date = h.stats.valueDate;
    if (date == null) return !h.isClosed;
    return h.stats.newerFlowsCount > 0 ||
        daysBetween(date, _today) > 30 && !h.isClosed;
  }

  /// "SIP ₹10,000 · 5th · next 5 Jan" or with its step-up; "No SIP".
  String _sipLine(_Holding h) {
    final running = _sipsOf(h.id).where((r) => r.isActive).toList();
    if (running.isEmpty) {
      return _sipsOf(h.id).isEmpty ? 'No SIP' : 'SIP paused';
    }
    if (running.length > 1) {
      final total = running.fold<int>(0, (t, r) => t + r.amountMinor);
      return '${running.length} SIPs · ${_money(total, h.currency)} a month';
    }
    final sip = running.single;
    final step = sip.stepUpBps != null
        ? 'step-up ${(sip.stepUpBps! / 100).toStringAsFixed(sip.stepUpBps! % 100 == 0 ? 0 : 1)}% yearly'
        : sip.stepUpMinor != null
            ? 'step-up ${_money(sip.stepUpMinor!, h.currency)} yearly'
            : 'next ${DateFormat('d MMM').format(sip.nextDueDate)}';
    return 'SIP ${_money(sip.amountMinor, h.currency)} · '
        '${ordinal(sip.nextDueDate.day)} · $step';
  }

  Widget _holdingCard(_Holding h) {
    final stats = h.stats;
    final gain = stats.gainMinor;
    final hasSip = _sipsOf(h.id).any((r) => r.isActive);
    final gainText = gain != null
        ? _signedMoney(gain, h.currency)
        : stats.hasValue
            ? '—'
            : 'No value yet';

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: SoftCard(
        padding: EdgeInsets.zero,
        child: InkWell(
          borderRadius: BorderRadius.circular(24),
          onTap: () => _openDetails(h),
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
                          Text(h.name,
                              style: const TextStyle(
                                  fontWeight: FontWeight.w700, fontSize: 15)),
                          const SizedBox(height: 2),
                          Text(
                            [
                              assetTypeLabel(h.assetType),
                              if (h.institution != null) h.institution!,
                            ].join(' · '),
                            style: const TextStyle(
                                color: AppColors.inkSoft, fontSize: 12.5),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(_money(stats.currentMinor, h.currency),
                            style: const TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 15,
                                fontFeatures: [FontFeature.tabularFigures()])),
                        const SizedBox(height: 2),
                        Text(gainText,
                            style: TextStyle(
                                fontSize: 12.5,
                                color: gain == null
                                    ? (_isStale(h)
                                        ? _badColor
                                        : AppColors.inkSoft)
                                    : _gainColor(gain),
                                fontFeatures: const [
                                  FontFeature.tabularFigures()
                                ])),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: hasSip
                        ? const Color(0xFFF3EEFF)
                        : const Color(0xFFF0EFFA),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.autorenew_rounded,
                          size: 14,
                          color: hasSip ? AppColors.violet : AppColors.inkSoft),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          _sipLine(h),
                          style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: hasSip
                                  ? AppColors.violet
                                  : AppColors.inkSoft),
                        ),
                      ),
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
}
