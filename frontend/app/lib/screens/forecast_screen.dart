import '../models/money_format.dart';
import 'package:intl/intl.dart';
import '../theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';

import '../models/cash_forecast.dart';
import '../models/credit_card_statement.dart';
import '../models/loan.dart';
import '../models/recurring_transaction.dart';
import '../services/credit_card_statement_service.dart';
import '../services/loan_service.dart';
import '../services/recurring_transaction_service.dart';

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
  String _until = 'month';
  bool _includeIncome = true;

  DateTime get _today => forecastDate(DateTime.now());

  @override
  void initState() {
    super.initState();
    _load();
  }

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
      } catch (_) {
        missing = true;
      }
      var loanDetails = <Map<String, dynamic>>[];
      try {
        loanDetails = await _loanService.loadDetails(widget.householdId);
      } catch (_) {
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
      text = moneyFormat(currency, decimalDigits: 2)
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
    if (!_includeIncome) {
      events = [
        for (final e in events)
          if (e.kind != 'income') e,
      ];
    }

    final nextIncome = nextIncomeDate(events, today);
    final untilKey = (_until == 'income' && nextIncome == null) ? 'month' : _until;
    final DateTime untilDate;
    switch (untilKey) {
      case 'week':
        untilDate = DateTime(today.year, today.month, today.day + 6);
      case 'income':
        untilDate =
            DateTime(nextIncome!.year, nextIncome.month, nextIncome.day - 1);
      case '30':
        untilDate = DateTime(today.year, today.month, today.day + 29);
      default:
        untilDate = endOfMonth(today);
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
              ScreenTitle(
                title: 'Safe to spend',
                subtitle: 'What you can spend without running short, based on your '
                'bank, cash and wallet balances, recurring items and unpaid '
                'card bills.',
              ),
              const SizedBox(height: 14),
              _controls(nextIncome != null, untilKey),
              const SizedBox(height: 14),
              _safeCard(safe, forecast, spendable.length),
              const SizedBox(height: 14),
              _chartCard(forecast, safe),
              const SizedBox(height: 14),
              _upcomingCard(forecast),
              const SizedBox(height: 14),
              _notes(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _controls(bool hasNextIncome, String untilKey) {
    final currencies = _currencies;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (currencies.length > 1)
          DropdownButton<String>(
            value: _currency,
            items: [
              for (final c in currencies)
                DropdownMenuItem(value: c, child: Text(c)),
            ],
            onChanged: (value) => setState(() => _currency = value),
          ),
        for (final option in [
          ('week', 'Next 7 days'),
          ('month', 'Until month end'),
          ('30', 'Next 30 days'),
          if (hasNextIncome) ('income', 'Until next income'),
        ])
          ChoiceChip(
            label: Text(option.$2),
            selected: untilKey == option.$1,
            onSelected: (_) => setState(() => _until = option.$1),
          ),
        FilterChip(
          label: const Text('Count expected income'),
          selected: _includeIncome,
          onSelected: (value) => setState(() => _includeIncome = value),
        ),
      ],
    );
  }

  Widget _safeCard(SafeToSpend safe, CashForecast forecast, int accountCount) {
    final short = safe.isShortfall;
    final color = short ? _badColor : _goodColor;
    final days = safe.dayCount == 1 ? '1 day' : '${safe.dayCount} days';
    final perDay = safe.perDayMinor;

    return Container(
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        gradient: AppGradients.heroSoft,
        borderRadius: BorderRadius.circular(24),
        boxShadow: appCardShadow,
      ),
      child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              short ? 'Shortfall before ${_date(safe.untilDate)}' : 'Safe to spend',
              style: TextStyle(color: AppColors.inkSoft, fontSize: 13),
            ),
            const SizedBox(height: 4),
            Text(
              short ? _money(-safe.amountMinor) : _money(safe.amountMinor),
              style: TextStyle(
                fontSize: 34,
                fontWeight: FontWeight.w700,
                color: color,
              ),
            ),
            const SizedBox(height: 6),
            if (short) ...[
              Text(
                forecast.firstNegativeDate == null
                    ? 'Your bills in this period are more than your balance.'
                    : 'Your balance goes below zero on '
                        '${_dateLong(forecast.firstNegativeDate!)} unless money '
                        'comes in or a bill is moved.',
                style: const TextStyle(fontSize: 14),
              ),
            ] else ...[
              Text(
                perDay > 0
                    ? 'About ${_money(perDay)} a day for $days, until '
                        '${_dateLong(safe.untilDate)}.'
                    : 'Until ${_dateLong(safe.untilDate)}.',
                style: const TextStyle(fontSize: 14),
              ),
            ],
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.7),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Wrap(
                spacing: 28,
                runSpacing: 10,
                children: [
                  _figure(
                      'In your accounts now', _money(forecast.openingMinor)),
                  _figure('Bills and money out', _money(safe.committedMinor)),
                  if (_includeIncome)
                    _figure('Income expected', _money(safe.incomeMinor)),
                ],
              ),
            ),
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

  Widget _figure(String label, String value) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(label, style: TextStyle(color: AppColors.inkSoft, fontSize: 12)),
        const SizedBox(height: 2),
        Text(value, style: const TextStyle(fontWeight: FontWeight.w700)),
      ],
    );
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
                      onSelected: (_) => setState(() => _horizon = days),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            SizedBox(
              height: 200,
              width: double.infinity,
              child: CustomPaint(
                painter: _BalanceChartPainter(
                  balances: [for (final d in shown) d.balanceMinor],
                  lowestIndex: shown.indexOf(lowest),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(_date(shown.first.date),
                    style: TextStyle(color: AppColors.inkSoft, fontSize: 12)),
                Text(_date(shown.last.date),
                    style: TextStyle(color: AppColors.inkSoft, fontSize: 12)),
              ],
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

  Widget _upcomingCard(CashForecast forecast) {
    final lastDay = forecast.days.length > _horizon + 1
        ? forecast.days[_horizon].date
        : forecast.days.last.date;
    final start = forecast.days.first.date;
    final shown = [
      for (final e in forecast.events)
        if (!e.date.isAfter(lastDay)) e,
    ];
    // Balance after each event, using the day's end-of-day balances only as a
    // guide: show the running figure through the list itself.
    var running = forecast.openingMinor;
    final rows = <Widget>[];
    for (final event in shown) {
      running += event.amountMinor;
      rows.add(_eventRow(event, running, start));
    }

    return SoftCard(
      child: Padding(
        padding: EdgeInsets.zero,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Coming up',
              style: TextStyle(fontWeight: FontWeight.w700, fontSize: 18),
            ),
            const SizedBox(height: 10),
            if (rows.isEmpty)
              Text(
                'Nothing scheduled in this period. Add rent, EMIs, salary and '
                'subscriptions under Recurring to see them here.',
                style: TextStyle(color: AppColors.inkSoft, fontSize: 13),
              )
            else
              ...rows,
          ],
        ),
      ),
    );
  }

  Widget _eventRow(ForecastEvent event, int balanceAfter, DateTime today) {
    final inflow = event.isInflow;
    final icon = switch (event.kind) {
      'income' => Icons.south_west_rounded,
      'card' => Icons.credit_card_outlined,
      'transfer' => Icons.swap_horiz_rounded,
      _ => Icons.north_east_rounded,
    };
    final days = daysBetween(today, event.date);
    final when = days == 0
        ? 'Today'
        : days == 1
            ? 'Tomorrow'
            : _date(event.date);
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 10),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: AppColors.outline)),
      ),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: (inflow ? _goodColor : AppColors.inkSoft)
                  .withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(icon,
                size: 18, color: inflow ? _goodColor : AppColors.inkSoft),
          ),
          const SizedBox(width: 12),
          SizedBox(
            width: 74,
            child: Text(when, style: const TextStyle(fontSize: 13)),
          ),
          Expanded(
            child: Text(
              event.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                _money(event.amountMinor, sign: true),
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: inflow ? _goodColor : null,
                ),
              ),
              Text(
                'left ${_money(balanceAfter)}',
                style: TextStyle(
                  fontSize: 11,
                  color: balanceAfter < 0 ? _badColor : AppColors.inkSoft,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _notes() {
    final lines = <String>[
      'Counted: recurring income, expenses and transfers, loan EMIs paid from a bank, cash or wallet account, and unpaid credit-card statements on their due dates.',
      'Not counted: everyday spending that is not scheduled, and card spending until it is on a statement. Keep some room for those.',
      'A transfer between your own bank, cash and wallet accounts does not change the total. Transfers to a card, loan or investment count as money out.',
      if (_statementsMissing)
        'Card statements could not be loaded, so card bills are missing from this forecast.',
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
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
  _BalanceChartPainter({required this.balances, required this.lowestIndex});

  final List<int> balances;
  final int lowestIndex;

  @override
  void paint(Canvas canvas, Size size) {
    if (balances.length < 2 || size.width <= 0 || size.height <= 0) return;

    var minValue = balances.first;
    var maxValue = balances.first;
    for (final value in balances) {
      if (value < minValue) minValue = value;
      if (value > maxValue) maxValue = value;
    }
    // Zoom to the data so small moves are visible, with some headroom.
    if (maxValue == minValue) {
      final bump = maxValue.abs() ~/ 10 + 1;
      maxValue += bump;
      minValue -= bump;
    } else {
      final headroom = ((maxValue - minValue) * 0.15).round() + 1;
      maxValue += headroom;
      minValue -= headroom;
    }
    final span = (maxValue - minValue).toDouble();
    const pad = 12.0;
    final width = size.width;
    final height = size.height - pad * 2;

    double x(int i) => width * i / (balances.length - 1);
    double y(int value) => pad + height * (1 - (value - minValue) / span);

    final grid = Paint()
      ..color = const Color(0xFFE6E5F6)
      ..strokeWidth = 1;
    for (var g = 0; g < 4; g++) {
      final gy = pad + height * g / 3;
      canvas.drawLine(Offset(0, gy), Offset(width, gy), grid);
    }
    if (minValue < 0 && maxValue > 0) {
      final zeroPaint = Paint()
        ..color = _badColor.withValues(alpha: 0.5)
        ..strokeWidth = 1.2;
      canvas.drawLine(Offset(0, y(0)), Offset(width, y(0)), zeroPaint);
    }

    final path = Path()..moveTo(x(0), y(balances[0]));
    for (var i = 1; i < balances.length; i++) {
      // A step per day: the balance holds until the next change.
      path.lineTo(x(i), y(balances[i - 1]));
      path.lineTo(x(i), y(balances[i]));
    }

    final area = Path.from(path)
      ..lineTo(width, size.height - pad)
      ..lineTo(0, size.height - pad)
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
        ).createShader(Rect.fromLTWH(0, 0, width, size.height)),
    );

    final line = Paint()
      ..color = _lineColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(path, line);

    final marker = Paint()
      ..color = balances[lowestIndex] < 0 ? _badColor : _lineColor;
    canvas.drawCircle(
      Offset(x(lowestIndex), y(balances[lowestIndex])),
      7,
      Paint()..color = Colors.white,
    );
    canvas.drawCircle(
      Offset(x(lowestIndex), y(balances[lowestIndex])),
      5,
      marker,
    );
  }

  @override
  bool shouldRepaint(covariant _BalanceChartPainter oldDelegate) =>
      oldDelegate.balances != balances ||
      oldDelegate.lowestIndex != lowestIndex;
}
