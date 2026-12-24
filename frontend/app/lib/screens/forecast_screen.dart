import 'dart:async';
import 'dart:ui' as ui;
import '../services/perf_log.dart';
import '../models/money_format.dart';
import 'package:intl/intl.dart';
import '../theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/cash_forecast.dart';
import '../models/credit_card_statement.dart';
import '../models/loan.dart';
import '../models/recurring_transaction.dart';
import '../services/credit_card_statement_service.dart';
import '../services/loan_service.dart';
import '../services/recurring_transaction_service.dart';
import '../services/transaction_queries.dart';
import '../widgets/skeleton.dart';

const _spendableTypes = {'bank', 'cash', 'wallet'};
const _goodColor = AppColors.positive;
const _badColor = AppColors.negative;
const _lineColor = AppColors.violet;

String _date(DateTime value) => DateFormat('d MMM').format(value);
String _dateLong(DateTime value) => DateFormat('EEE, d MMM yyyy').format(value);

/// Safe to spend and a day-by-day forecast of the money in bank, cash and
/// wallet accounts, built from recurring transactions and unpaid card bills.
class ForecastScreen extends StatefulWidget {
  const ForecastScreen({
    super.key,
    required this.householdId,
    required this.accounts,
  });

  final String householdId;
  final List<Map<String, dynamic>> accounts;

  @override
  State<ForecastScreen> createState() => _ForecastScreenState();
}

class _ForecastScreenState extends State<ForecastScreen> {
  final _recurringService = RecurringTransactionService();
  final _statementService = CreditCardStatementService();
  final _loanService = LoanService();

  bool _loading = true;
  String? _error;
  bool _statementsMissing = false;
  List<RecurringTransaction> _recurring = [];
  List<CreditCardStatement> _statements = [];
  List<Map<String, dynamic>> _loanDetails = [];

  String? _currency;
  int _horizon = 60;
  int? _picked; // index of the day the user hovers or taps on the chart
  /// 'income' (till pay day), '30' or 'month'; null picks pay day when
  /// there is one.
  String? _until;
  bool _includeIncome = true;
  bool _showChart = false;
  bool _showAllComing = false;
  bool _showHow = false;

  /// Kept aside for spending that is not scheduled: 'none', 'half',
  /// 'month' or 'custom' (then [_bufferCustom]). Remembered on this phone.
  String _bufferMode = 'month';
  int _bufferCustom = 0;

  /// Average spending a month over the last three full months, or null
  /// while it loads or if it could not be worked out.
  int? _usualMonthly;

  static const _bufferModeKey = 'safe_to_spend_buffer_mode';
  static const _bufferCustomKey = 'safe_to_spend_buffer_custom';

  DateTime get _today => forecastDate(DateTime.now());

  @override
  void initState() {
    super.initState();
    _load();
    _loadBuffer();
  }

  Future<void> _loadBuffer() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final mode = prefs.getString(_bufferModeKey);
      final custom = prefs.getInt(_bufferCustomKey);
      if (mounted) {
        setState(() {
          if (mode != null) _bufferMode = mode;
          if (custom != null) _bufferCustom = custom;
        });
      }
    } catch (failure) {
      noteProblem('forecast: initState', failure);
      // Defaults stay.
    }
  }

  Future<void> _saveBuffer(String mode, int custom) async {
    setState(() {
      _bufferMode = mode;
      _bufferCustom = custom;
    });
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_bufferModeKey, mode);
      await prefs.setInt(_bufferCustomKey, custom);
    } catch (failure) {
      noteProblem('forecast: saveBuffer', failure);
      // Used for now even if it cannot be remembered.
    }
  }

  /// Spending a month, on average, over the last three full months.
  /// Reversed entries and their reversals are left out.
  Future<void> _loadUsualSpending(String currency) async {
    final now = DateTime.now();
    final from = DateTime(now.year, now.month - 3, 1);
    final to = DateTime(now.year, now.month, 1);
    String day(DateTime d) =>
        '${d.year}-${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')}';
    try {
      final client = Supabase.instance.client;
      final start = day(from);
      final end = day(to);
      final (rows, reversed) = await (
        fetchAllPages((first, last) async => List<Map<String, dynamic>>.from(
            await client
                .from('transactions')
                .select('id, amount_minor, reversal_of_id, transaction_date')
                .eq('household_id', widget.householdId)
                .eq('transaction_type', 'expense')
                .eq('currency_code', currency)
                .gte('transaction_date', start)
                .lt('transaction_date', end)
                .order('id')
                .range(first, last))),
        fetchReversedIds(client, widget.householdId),
      ).wait;
      var total = 0;
      final months = <int>{};
      for (final r in rows) {
        if (r['reversal_of_id'] != null) continue;
        if (reversed.contains(r['id']?.toString())) continue;
        total += (r['amount_minor'] as num?)?.toInt() ?? 0;
        final d = DateTime.tryParse(r['transaction_date'].toString());
        if (d != null) months.add(d.year * 12 + d.month);
      }
      final count = months.isEmpty ? 1 : months.length;
      if (mounted) setState(() => _usualMonthly = total ~/ count);
    } catch (failure) {
      noteProblem('forecast: loadUsualSpending', failure);
      if (mounted) setState(() => _usualMonthly = 0);
    }
  }

  /// What the buffer comes to now.
  int get _bufferMinor {
    final usual = _usualMonthly ?? 0;
    return switch (_bufferMode) {
      'none' => 0,
      'half' => usual ~/ 2,
      'custom' => _bufferCustom,
      _ => usual,
    };
  }

  String get _bufferWords => switch (_bufferMode) {
        'none' => 'No buffer kept aside',
        'half' => 'Buffer = half a month of your usual spending',
        'custom' => 'Buffer = an amount you chose',
        _ => 'Buffer = one month of your usual spending',
      };

  List<Map<String, dynamic>> get _spendableAccounts => [
        for (final account in widget.accounts)
          if (_spendableTypes.contains(account['account_type']?.toString()))
            account,
      ];

  List<String> get _currencies {
    final found = <String>{
      for (final account in _spendableAccounts)
        account['currency_code']?.toString() ?? 'INR',
    };
    final list = found.toList()..sort();
    if (list.remove('INR')) list.insert(0, 'INR');
    return list;
  }

  List<Map<String, dynamic>> _accountsOf(
    Iterable<String> types,
    String currency,
  ) =>
      [
        for (final account in widget.accounts)
          if (types.contains(account['account_type']?.toString()) &&
              (account['currency_code']?.toString() ?? 'INR') == currency)
            account,
      ];

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final recurring = await _recurringService.load(widget.householdId);
      var statements = <CreditCardStatement>[];
      var missing = false;
      final cardIds = [
        for (final account in widget.accounts)
          if (account['account_type']?.toString() == 'credit_card')
            account['id'].toString(),
      ];
      try {
        statements = await _statementService.loadOpenStatements(cardIds);
      } catch (failure) {
        noteProblem('forecast: load', failure);
        missing = true;
      }
      var loanDetails = <Map<String, dynamic>>[];
      try {
        loanDetails = await _loanService.loadDetails(widget.householdId);
      } catch (failure) {
        noteProblem('forecast: load', failure);
        // Loans may not be installed yet; the forecast works without them.
      }
      if (!mounted) return;
      final currencies = _currencies;
      setState(() {
        _recurring = recurring;
        _statements = statements;
        _loanDetails = loanDetails;
        _statementsMissing = missing;
        if (_currency == null || !currencies.contains(_currency)) {
          _currency = currencies.isEmpty ? null : currencies.first;
        }
        _loading = false;
      });
      final chosen = _currency;
      if (chosen != null) _loadUsualSpending(chosen);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = RecurringTransactionService.describeError(error);
        _loading = false;
      });
    }
  }

  String _money(int minor, {bool sign = false}) {
    final currency = _currency ?? 'INR';
    final value = minor.abs() / 100;
    String text;
    try {
      text = moneyFormat(currency, decimalDigits: minor % 100 == 0 ? 0 : 2)
          .format(value);
    } catch (_) {
      text = '$currency ${value.toStringAsFixed(2)}';
    }
    if (minor < 0) return '-$text';
    return sign && minor > 0 ? '+$text' : text;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_loading) return const SkeletonPage(SkeletonLayout.report);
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

    final currency = _currency;
    if (currency == null) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'Add a bank, cash or wallet account to see your forecast.',
            textAlign: TextAlign.center,
          ),
        ),
      );
    }

    final today = _today;
    final spendable = _accountsOf(_spendableTypes, currency);
    final spendableIds = {for (final a in spendable) a['id'].toString()};
    final cards = _accountsOf(const ['credit_card'], currency);
    final cardIds = {for (final a in cards) a['id'].toString()};
    final cardNames = {
      for (final a in cards) a['id'].toString(): a['name']?.toString() ?? '',
    };
    final opening = spendable.fold<int>(
      0,
      (sum, a) => sum + ((a['current_balance_minor'] as num?)?.toInt() ?? 0),
    );

    final scheduled = [
      for (final item in _recurring)
        if (item.currencyCode.isEmpty || item.currencyCode == currency) item,
    ];
    // A card that already has its own recurring payment is not counted again
    // from its statement.
    final cardsWithPayment = <String>{
      for (final item in scheduled)
        if (item.isActive &&
            item.type == 'transfer' &&
            item.transferAccountId != null &&
            cardIds.contains(item.transferAccountId))
          item.transferAccountId!,
    };

    // Look far enough ahead for the longest choice shown.
    final reach = _horizon > 31 ? _horizon : 31;
    final endDate = DateTime(today.year, today.month, today.day + reach);

    // Loan accounts that already have a recurring payment are not counted
    // again from the loan's own EMI.
    final loansWithPayment = <String>{
      for (final item in scheduled)
        if (item.isActive &&
            item.type == 'transfer' &&
            item.transferAccountId != null)
          item.transferAccountId!,
    };
    final loans = [
      for (final loan in LoanService.combine(widget.accounts, _loanDetails))
        if (loan.currencyCode == currency) loan,
    ];

    var events = <ForecastEvent>[
      ...recurringForecastEvents(
        scheduled,
        today: today,
        endDate: endDate,
        spendableAccountIds: spendableIds,
      ),
      ...cardBillEvents(
        [
          for (final s in _statements)
            if (cardIds.contains(s.accountId)) s,
        ],
        today: today,
        endDate: endDate,
        skipAccountIds: cardsWithPayment,
        accountNames: cardNames,
      ),
      ...loanForecastEvents(
        loans,
        today: today,
        endDate: endDate,
        spendableAccountIds: spendableIds,
        skipAccountIds: loansWithPayment,
      ),
    ];
    final nextIncome = nextIncomeDate(events, today);
    final untilKey = _until == null
        ? (nextIncome == null ? 'month' : 'income')
        : (_until == 'income' && nextIncome == null ? 'month' : _until!);
    final DateTime untilDate;
    switch (untilKey) {
      case 'income':
        untilDate =
            DateTime(nextIncome!.year, nextIncome.month, nextIncome.day - 1);
      case '30':
        untilDate = DateTime(today.year, today.month, today.day + 29);
      default:
        untilDate = endOfMonth(today);
    }

    // Income inside the period, which the switch can leave out.
    final periodIncome = [
      for (final e in events)
        if (e.kind == 'income' && !e.date.isAfter(untilDate)) e,
    ];
    if (!_includeIncome) {
      events = [
        for (final e in events)
          if (e.kind != 'income') e,
      ];
    }

    final needed = daysBetween(today, untilDate);
    final forecast = buildCashForecast(
      today: today,
      horizonDays: _horizon > needed ? _horizon : needed,
      openingMinor: opening,
      events: events,
    );
    final safe = computeSafeToSpend(forecast, untilDate);

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 900),
        child: RefreshIndicator(
          onRefresh: _load,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 48),
            children: [
              const ScreenTitle(
                title: 'Safe to spend',
                subtitle: 'What you can spend without running short.',
              ),
              const SizedBox(height: 14),
              _controls(nextIncome, untilKey),
              const SizedBox(height: 14),
              _safeCard(safe, forecast, spendable.length, periodIncome),
              const SizedBox(height: 14),
              _upcomingCard(forecast, untilDate),
              const SizedBox(height: 14),
              if (_showChart) ...[
                _chartCard(forecast, safe),
                const SizedBox(height: 6),
              ],
              Center(
                child: TextButton.icon(
                  onPressed: () => setState(() {
                    _showChart = !_showChart;
                    _picked = null;
                  }),
                  icon: Icon(_showChart
                      ? Icons.expand_less_rounded
                      : Icons.show_chart_rounded),
                  label: Text(_showChart
                      ? 'Hide projected balance'
                      : 'Show projected balance'),
                ),
              ),
              _notes(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _controls(DateTime? nextIncome, String untilKey) {
    final currencies = _currencies;
    final periods = <(String, String)>[
      if (nextIncome != null) ('income', 'Till pay day (${_date(nextIncome)})'),
      ('30', 'Next 30 days'),
      ('month', 'Month end'),
    ];
    Widget chip(String key, String label) {
      final on = key == untilKey;
      return Padding(
        padding: const EdgeInsets.only(right: 6),
        child: ChoiceChip(
          label: Text(label),
          selected: on,
          showCheckmark: false,
          selectedColor: AppColors.violet,
          labelStyle: TextStyle(
            color: on ? Colors.white : AppColors.ink,
            fontWeight: FontWeight.w600,
            fontSize: 13,
          ),
          onSelected: (_) => setState(() => _until = key),
        ),
      );
    }

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (final (key, label) in periods) chip(key, label),
          if (currencies.length > 1) ...[
            const SizedBox(width: 2),
            PopupMenuButton<String>(
              tooltip: 'Currency',
              initialValue: _currency,
              onSelected: (value) {
                setState(() {
                  _currency = value;
                  _usualMonthly = null;
                });
                _loadUsualSpending(value);
              },
              itemBuilder: (_) => [
                for (final c in currencies)
                  PopupMenuItem(value: c, child: Text(c)),
              ],
              child: _controlChip(Icons.currency_exchange, _currency ?? ''),
            ),
          ],
        ],
      ),
    );
  }

  Widget _controlChip(IconData icon, String label) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.outline),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 18, color: AppColors.violet),
          const SizedBox(width: 6),
          Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
          const Icon(Icons.arrow_drop_down, size: 20),
        ],
      ),
    );
  }

  Widget _safeCard(SafeToSpend safe, CashForecast forecast, int accountCount,
      List<ForecastEvent> periodIncome) {
    final buffer = safe.isShortfall ? 0 : _bufferMinor;
    final left = safe.amountMinor - buffer;
    final short = safe.isShortfall;
    final nothingLeft = !short && left <= 0;
    final color = short || nothingLeft ? _badColor : _goodColor;
    final days = safe.dayCount == 1 ? '1 day' : '${safe.dayCount} days';
    final perDay = left > 0 ? left ~/ safe.dayCount : 0;
    final incomeTotal =
        periodIncome.fold<int>(0, (t, e) => t + e.amountMinor);

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        gradient: AppGradients.heroSoft,
        borderRadius: BorderRadius.circular(24),
        boxShadow: appCardShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            short
                ? 'Shortfall before ${_date(safe.untilDate)}'
                : 'Safe to spend',
            style: TextStyle(color: AppColors.inkSoft, fontSize: 13),
          ),
          const SizedBox(height: 4),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              short
                  ? _money(-safe.amountMinor)
                  : _money(left > 0 ? left : 0),
              style: TextStyle(
                fontSize: 34,
                fontWeight: FontWeight.w700,
                color: color,
              ),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            short
                ? (forecast.firstNegativeDate == null
                    ? 'Your bills in this period are more than your balance.'
                    : 'Your balance goes below zero on '
                        '${_dateLong(forecast.firstNegativeDate!)} unless '
                        'money comes in or a bill is moved.')
                : nothingLeft
                    ? 'Keeping the buffer aside leaves nothing more to '
                        'spend until ${_date(safe.untilDate)}.'
                    : 'About ${_money(perDay)} a day for $days',
            style: const TextStyle(fontSize: 14),
          ),
          const SizedBox(height: 14),
          _breakdown(safe, forecast, buffer, left),
          if (incomeTotal > 0) ...[
            const SizedBox(height: 10),
            _incomeSwitch(periodIncome, incomeTotal),
          ],
          if (accountCount == 0)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                'No bank, cash or wallet account in this currency.',
                style: TextStyle(color: AppColors.inkSoft, fontSize: 12),
              ),
            ),
        ],
      ),
    );
  }

  /// "Count salary due 1 Jan · Adds ₹85,000 if it arrives on time".
  Widget _incomeSwitch(List<ForecastEvent> income, int total) {
    final first = income.first;
    final title = income.length == 1
        ? 'Count ${first.label.toLowerCase()} due ${_date(first.date)}'
        : 'Count income due in this period';
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.8),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    style: const TextStyle(
                        fontWeight: FontWeight.w700, fontSize: 13.5)),
                Text('Adds ${_money(total)} if it arrives on time',
                    style:
                        TextStyle(color: AppColors.inkSoft, fontSize: 12)),
              ],
            ),
          ),
          Switch(
            value: _includeIncome,
            onChanged: (v) => setState(() => _includeIncome = v),
          ),
        ],
      ),
    );
  }

  /// Which line of the breakdown a payment belongs on.
  String _groupOf(ForecastEvent e) {
    if (e.kind == 'card') return 'card';
    final to = e.toAccountId;
    if (to != null) {
      for (final a in widget.accounts) {
        if (a['id']?.toString() != to) continue;
        final type = a['account_type']?.toString();
        if (type == 'credit_card') return 'card';
        if (type == 'loan' || type == 'investment') return 'emi';
      }
    }
    final label = e.label.toLowerCase();
    if (label.contains('emi') || label.contains('sip')) return 'emi';
    return 'bill';
  }

  /// How the figure is worked out, line by line.
  Widget _breakdown(
      SafeToSpend safe, CashForecast forecast, int buffer, int left) {
    final income = _includeIncome ? safe.incomeMinor : 0;
    final start = forecast.days.first.date;
    var emis = 0, cards = 0;
    for (final e in forecast.events) {
      if (e.amountMinor >= 0) continue;
      if (daysBetween(start, e.date) > daysBetween(start, safe.untilDate)) {
        continue;
      }
      switch (_groupOf(e)) {
        case 'emi':
          emis += -e.amountMinor;
        case 'card':
          cards += -e.amountMinor;
      }
    }
    final bills = safe.committedMinor - emis - cards;
    // What the lowest day needs on top of the bills: money that arrives
    // after a bill is due cannot pay for it, so some is kept back.
    final kept = forecast.openingMinor +
        income -
        safe.committedMinor -
        safe.amountMinor;
    Widget line(String label, int minor,
            {String sign = '', Color? color, bool bold = false,
            VoidCallback? onTap}) =>
        InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(
              children: [
                Expanded(
                  child: Text(label,
                      style: TextStyle(
                          color: bold ? AppColors.ink : AppColors.inkSoft,
                          fontWeight:
                              bold ? FontWeight.w700 : FontWeight.w400,
                          fontSize: 13.5)),
                ),
                Text('$sign${_money(minor)}',
                    style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 13.5,
                        color: color ?? AppColors.ink)),
              ],
            ),
          ),
        );
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.8),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        children: [
          line('Money you can spend now', forecast.openingMinor),
          if (_includeIncome && income > 0)
            line('Income expected', income,
                sign: '+', color: AppColors.positive),
          if (emis > 0)
            line('EMIs and SIPs due', emis, sign: '−', color: _badColor),
          if (bills > 0)
            line('Bills due', bills, sign: '−', color: _badColor),
          if (cards > 0)
            line('Card to pay', cards, sign: '−', color: _badColor),
          if (safe.committedMinor == 0)
            line('Bills, EMIs and SIPs due', 0, color: AppColors.inkSoft),
          if (kept > 0)
            line('Kept back for days before income arrives', kept,
                sign: '−', color: _badColor),
          if (!safe.isShortfall && buffer > 0)
            line('Keep aside (buffer)', buffer,
                sign: '−', color: _badColor, onTap: _changeBuffer),
          const Divider(height: 14),
          line(safe.isShortfall ? 'Short by' : 'Safe to spend',
              safe.isShortfall
                  ? safe.amountMinor.abs()
                  : (left > 0 ? left : 0),
              color: safe.isShortfall || left <= 0 ? _badColor : _goodColor,
              bold: true),
        ],
      ),
    );
  }

  /// None, half a month, one month, or an amount of your own.
  Future<void> _changeBuffer() async {
    final usual = _usualMonthly ?? 0;
    final custom = TextEditingController(
        text: _bufferCustom > 0
            ? minorToInputText(_bufferCustom)
            : '');
    final picked = await showModalBottomSheet<(String, int)>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(26))),
      builder: (sheetContext) {
        var mode = _bufferMode;
        return StatefulBuilder(builder: (context, setSheet) {
          Widget option(String key, String title, String note) => ListTile(
                onTap: () => setSheet(() => mode = key),
                leading: Icon(
                  mode == key
                      ? Icons.radio_button_checked_rounded
                      : Icons.radio_button_off_rounded,
                  color: mode == key ? AppColors.violet : AppColors.inkSoft,
                ),
                title: Text(title,
                    style: const TextStyle(fontWeight: FontWeight.w600)),
                subtitle: Text(note),
              );
          return Padding(
            padding: EdgeInsets.only(
                bottom: MediaQuery.viewInsetsOf(context).bottom + 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Padding(
                  padding: EdgeInsets.fromLTRB(20, 0, 20, 4),
                  child: Text('Keep aside',
                      style: TextStyle(
                          fontWeight: FontWeight.w700, fontSize: 18)),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                  child: Text(
                    'Money held back for spending that is not scheduled: '
                    'food, fuel, shopping. Your usual spending is about '
                    '${_money(usual)} a month (last three months).',
                    style: TextStyle(color: AppColors.inkSoft, fontSize: 13),
                  ),
                ),
                option('none', 'None', 'Show everything as safe to spend'),
                option('half', 'Half a month', _money(usual ~/ 2)),
                option('month', 'One month', _money(usual)),
                option('custom', 'Your own amount', 'Type it below'),
                if (mode == 'custom')
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
                    child: TextField(
                      controller: custom,
                      autofocus: true,
                      keyboardType: const TextInputType.numberWithOptions(
                          decimal: true),
                      decoration: InputDecoration(
                        labelText: 'Amount',
                        prefixText: currencySymbol(_currency ?? 'INR'),
                      ),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
                  child: SizedBox(
                    width: double.infinity,
                    height: 50,
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(16))),
                      onPressed: () {
                        final amount = mode == 'custom'
                            ? parseMinorUnits(custom.text) ?? 0
                            : _bufferCustom;
                        Navigator.of(sheetContext).pop((mode, amount));
                      },
                      child: const Text('Save'),
                    ),
                  ),
                ),
              ],
            ),
          );
        });
      },
    );
    custom.dispose();
    if (picked != null) await _saveBuffer(picked.$1, picked.$2);
  }

  Widget _chartCard(CashForecast forecast, SafeToSpend safe) {
    final shown = forecast.days.length > _horizon + 1
        ? forecast.days.sublist(0, _horizon + 1)
        : forecast.days;
    var lowest = shown.first;
    for (final day in shown) {
      if (day.balanceMinor < lowest.balanceMinor) lowest = day;
    }

    return SoftCard(
      child: Padding(
        padding: EdgeInsets.zero,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'Projected balance',
                    style: TextStyle(fontWeight: FontWeight.w700, fontSize: 18),
                  ),
                ),
                for (final days in const [30, 60, 90])
                  Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: ChoiceChip(
                      label: Text('${days}d'),
                      selected: _horizon == days,
                      onSelected: (_) => setState(() {
                        _horizon = days;
                        _picked = null;
                      }),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            _readout(shown, lowest),
            const SizedBox(height: 10),
            SizedBox(
              height: 220,
              width: double.infinity,
              child: LayoutBuilder(builder: (context, c) {
                void pick(Offset p) {
                  const gutter = _BalanceChartPainter.gutter;
                  final w = c.maxWidth - gutter;
                  if (w <= 0 || shown.length < 2) return;
                  final i = (((p.dx - gutter) / w) * (shown.length - 1))
                      .round()
                      .clamp(0, shown.length - 1);
                  if (i != _picked) setState(() => _picked = i);
                }

                return MouseRegion(
                  onHover: (e) => pick(e.localPosition),
                  onExit: (_) => setState(() => _picked = null),
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTapDown: (d) => pick(d.localPosition),
                    onHorizontalDragUpdate: (d) => pick(d.localPosition),
                    child: CustomPaint(
                      painter: _BalanceChartPainter(
                        balances: [for (final d in shown) d.balanceMinor],
                        changed: [
                          for (final d in shown) d.changeMinor != 0,
                        ],
                        lowestIndex: shown.indexOf(lowest),
                        pickedIndex: _picked,
                        label: _compact,
                      ),
                    ),
                  ),
                );
              }),
            ),
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.only(left: _BalanceChartPainter.gutter),
              child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(_date(shown.first.date),
                    style: TextStyle(color: AppColors.inkSoft, fontSize: 12)),
                Text(_date(shown.last.date),
                    style: TextStyle(color: AppColors.inkSoft, fontSize: 12)),
              ],
            ),
            ),
            const SizedBox(height: 8),
            Text(
              'Lowest point: ${_money(lowest.balanceMinor)} on '
              '${_dateLong(lowest.date)}. '
              'At the end: ${_money(shown.last.balanceMinor)}.',
              style: TextStyle(
                fontSize: 13,
                color: lowest.balanceMinor < 0 ? _badColor : AppColors.ink,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Short amount for the chart axis, e.g. 5.4 L or 1.2 Cr.
  String _compact(int minor) {
    final v = minor.abs() / 100;
    final sign = minor < 0 ? '-' : '';
    final code = _currency ?? 'INR';
    final sym = currencySymbol(code);
    String n(double x) {
      final t = x.toStringAsFixed(x >= 100 ? 0 : (x >= 10 ? 1 : 2));
      return t.contains('.') ? t.replaceAll(RegExp(r'0+$'), '').replaceAll(RegExp(r'\.$'), '') : t;
    }
    if (code == 'INR') {
      if (v >= 10000000) return '$sign$sym${n(v / 10000000)} Cr';
      if (v >= 100000) return '$sign$sym${n(v / 100000)} L';
    } else {
      if (v >= 1000000) return '$sign$sym${n(v / 1000000)}M';
    }
    if (v >= 1000) return '$sign$sym${n(v / 1000)}K';
    return '$sign$sym${v.round()}';
  }

  /// Plain-words line above the chart: the day under the pointer, or a hint.
  Widget _readout(List<ForecastDay> shown, ForecastDay lowest) {
    final i = _picked;
    if (i == null || i >= shown.length) {
      return const Text(
        'Hover or tap the chart to see your balance on any day. '
        'Each dot is a day with money in or out.',
        style: TextStyle(color: AppColors.inkSoft, fontSize: 12.5),
      );
    }
    final d = shown[i];
    final change = d.changeMinor;
    return Wrap(
      spacing: 14,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(_dateLong(d.date),
            style: const TextStyle(
                fontWeight: FontWeight.w700, color: AppColors.ink)),
        Text('Balance ${_money(d.balanceMinor)}',
            style: TextStyle(
                fontWeight: FontWeight.w700,
                color: d.balanceMinor < 0 ? _badColor : _lineColor)),
        if (change != 0)
          Text(
            '${change > 0 ? 'In' : 'Out'} ${_money(change.abs())}',
            style: TextStyle(
                fontWeight: FontWeight.w600,
                color: change > 0 ? _goodColor : _badColor),
          ),
      ],
    );
  }

  /// Payments and income in the chosen period, soonest first.
  Widget _upcomingCard(CashForecast forecast, DateTime untilDate) {
    final today = forecast.days.first.date;
    final inPeriod = [
      for (final e in forecast.events)
        if (!e.date.isAfter(untilDate)) e,
    ];
    final shown = _showAllComing ? inPeriod : inPeriod.take(5).toList();
    return SoftCard(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 6, bottom: 2),
            child: Row(
              children: [
                const Expanded(
                  child: Text('What is coming',
                      style: TextStyle(
                          fontWeight: FontWeight.w700, fontSize: 15)),
                ),
                if (inPeriod.length > 5)
                  TextButton(
                    onPressed: () =>
                        setState(() => _showAllComing = !_showAllComing),
                    child: Text(_showAllComing
                        ? 'Less'
                        : 'All ${inPeriod.length}'),
                  )
                else
                  const SizedBox(height: 40),
              ],
            ),
          ),
          if (inPeriod.isEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(
                'Nothing scheduled in this period. Add rent, EMIs, salary '
                'and subscriptions under Recurring to see them here.',
                style: TextStyle(color: AppColors.inkSoft, fontSize: 13),
              ),
            ),
          for (final (i, e) in shown.indexed) ...[
            if (i > 0)
              const Divider(
                  height: 1, thickness: 1, color: Color(0xFFF0EFFA)),
            _eventRow(e, today),
          ],
        ],
      ),
    );
  }

  Widget _eventRow(ForecastEvent event, DateTime today) {
    final inflow = event.isInflow;
    final group = inflow ? 'income' : _groupOf(event);
    final (icon, background, color) = switch (group) {
      'income' => (Icons.south_west_rounded, const Color(0xFFDCFCE7),
          const Color(0xFF15803D)),
      'card' => (Icons.credit_card_rounded, const Color(0xFFFEF3C7),
          const Color(0xFFB45309)),
      'emi' => (Icons.request_quote_outlined, const Color(0xFFFCE7F3),
          const Color(0xFFBE185D)),
      _ => (Icons.receipt_long_outlined, const Color(0xFFF3EEFF),
          AppColors.violet),
    };
    final days = daysBetween(today, event.date);
    final when = days == 0
        ? 'Today'
        : days == 1
            ? 'Tomorrow'
            : _date(event.date);
    String? name(String? id) {
      if (id == null) return null;
      for (final a in widget.accounts) {
        if (a['id']?.toString() == id) return a['name']?.toString();
      }
      return null;
    }

    final where = inflow
        ? name(event.fromAccountId)
        : event.kind == 'card'
            ? 'pay by'
            : name(event.fromAccountId);
    final detail = where == null
        ? when
        : where == 'pay by'
            ? 'Pay by $when'
            : '$when · $where';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: background,
              borderRadius: BorderRadius.circular(13),
            ),
            child: Icon(icon, size: 19, color: color),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(event.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontWeight: FontWeight.w600, fontSize: 14.5)),
                Text(detail,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style:
                        TextStyle(color: AppColors.inkSoft, fontSize: 12.5)),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text(
            inflow
                ? '+${_money(event.amountMinor)}'
                : _money(-event.amountMinor),
            style: TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 14.5,
              color: inflow ? _goodColor : AppColors.ink,
            ),
          ),
        ],
      ),
    );
  }

  Widget _notes() {
    final lines = <String>[
      'Counted: recurring income, expenses and transfers, loan EMIs paid from a bank, cash or wallet account, and unpaid credit-card statements on their due dates.',
      'Not counted: everyday spending that is not scheduled, and card spending until it is on a statement. The buffer is kept aside for those.',
      'A transfer between your own bank, cash and wallet accounts does not change the total. Transfers to a card, loan or investment count as money out.',
    ];
    final usual = _usualMonthly;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  _bufferMode == 'month' && usual != null
                      ? '$_bufferWords (${_money(usual)}).'
                      : '$_bufferWords.',
                  style: TextStyle(color: AppColors.inkSoft, fontSize: 12.5),
                ),
              ),
              TextButton(
                onPressed: _changeBuffer,
                child: const Text('Change'),
              ),
            ],
          ),
          if (_statementsMissing)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                'Card statements could not be loaded, so card bills are '
                'missing from this.',
                style: TextStyle(color: _badColor, fontSize: 12),
              ),
            ),
          TextButton(
            style: TextButton.styleFrom(padding: EdgeInsets.zero),
            onPressed: () => setState(() => _showHow = !_showHow),
            child: Text(_showHow ? 'Hide how this is worked out'
                : 'How this is worked out'),
          ),
          if (_showHow)
            for (final line in lines)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(
                  line,
                  style: TextStyle(color: AppColors.inkSoft, fontSize: 12),
                ),
              ),
        ],
      ),
    );
  }
}

class _BalanceChartPainter extends CustomPainter {
  _BalanceChartPainter({
    required this.balances,
    required this.changed,
    required this.lowestIndex,
    required this.pickedIndex,
    required this.label,
  });

  /// Space on the left for the amount labels.
  static const double gutter = 58;

  final List<int> balances;
  final List<bool> changed;
  final int lowestIndex;
  final int? pickedIndex;
  final String Function(int minor) label;

  void _text(Canvas canvas, String text, Offset at,
      {Color color = AppColors.inkSoft, bool rightAlign = true}) {
    final tp = TextPainter(
      text: TextSpan(text: text, style: TextStyle(color: color, fontSize: 11)),
      textDirection: ui.TextDirection.ltr,
    )..layout();
    tp.paint(canvas, Offset(rightAlign ? at.dx - tp.width : at.dx, at.dy - tp.height / 2));
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (balances.length < 2 || size.width <= gutter || size.height <= 0) {
      return;
    }

    var minValue = balances.first;
    var maxValue = balances.first;
    for (final value in balances) {
      if (value < minValue) minValue = value;
      if (value > maxValue) maxValue = value;
    }
    if (maxValue == minValue) {
      final bump = maxValue.abs() ~/ 10 + 100;
      maxValue += bump;
      minValue -= bump;
    } else {
      final headroom = ((maxValue - minValue) * 0.15).round() + 1;
      maxValue += headroom;
      minValue -= headroom;
    }
    final span = (maxValue - minValue).toDouble();
    const pad = 12.0;
    final width = size.width - gutter;
    final height = size.height - pad * 2;

    double x(int i) => gutter + width * i / (balances.length - 1);
    double y(int value) => pad + height * (1 - (value - minValue) / span);

    // Grid lines with the amount at each.
    final grid = Paint()
      ..color = const Color(0xFFE6E5F6)
      ..strokeWidth = 1;
    for (var g = 0; g < 4; g++) {
      final gy = pad + height * g / 3;
      canvas.drawLine(Offset(gutter, gy), Offset(size.width, gy), grid);
      final value = (maxValue - span * g / 3).round();
      _text(canvas, label(value), Offset(gutter - 8, gy));
    }
    if (minValue < 0 && maxValue > 0) {
      canvas.drawLine(
        Offset(gutter, y(0)),
        Offset(size.width, y(0)),
        Paint()
          ..color = _badColor.withValues(alpha: 0.5)
          ..strokeWidth = 1.2,
      );
    }

    final path = Path()..moveTo(x(0), y(balances[0]));
    for (var i = 1; i < balances.length; i++) {
      // A step per day: the balance holds until the next change.
      path.lineTo(x(i), y(balances[i - 1]));
      path.lineTo(x(i), y(balances[i]));
    }

    final area = Path.from(path)
      ..lineTo(size.width, size.height - pad)
      ..lineTo(gutter, size.height - pad)
      ..close();
    canvas.drawPath(
      area,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            _lineColor.withValues(alpha: 0.22),
            _lineColor.withValues(alpha: 0.02),
          ],
        ).createShader(Rect.fromLTWH(gutter, 0, width, size.height)),
    );

    canvas.drawPath(
      path,
      Paint()
        ..color = _lineColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5
        ..strokeJoin = StrokeJoin.round,
    );

    // A dot on every day money moves.
    for (var i = 0; i < balances.length; i++) {
      if (i < changed.length && changed[i]) {
        final at = Offset(x(i), y(balances[i]));
        canvas.drawCircle(at, 4.5, Paint()..color = Colors.white);
        canvas.drawCircle(at, 3, Paint()..color = _lineColor);
      }
    }

    // The lowest point.
    final low = Offset(x(lowestIndex), y(balances[lowestIndex]));
    canvas.drawCircle(low, 7, Paint()..color = Colors.white);
    canvas.drawCircle(
      low,
      5,
      Paint()..color = balances[lowestIndex] < 0 ? _badColor : _lineColor,
    );

    // Pointer guide.
    final p = pickedIndex;
    if (p != null && p >= 0 && p < balances.length) {
      final at = Offset(x(p), y(balances[p]));
      canvas.drawLine(
        Offset(at.dx, pad),
        Offset(at.dx, size.height - pad),
        Paint()
          ..color = _lineColor.withValues(alpha: 0.35)
          ..strokeWidth = 1,
      );
      canvas.drawCircle(at, 7, Paint()..color = Colors.white);
      canvas.drawCircle(at, 5, Paint()..color = _lineColor);
    }
  }

  @override
  bool shouldRepaint(covariant _BalanceChartPainter old) =>
      old.balances != balances ||
      old.changed != changed ||
      old.lowestIndex != lowestIndex ||
      old.pickedIndex != pickedIndex;
}
