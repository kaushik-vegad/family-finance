import 'dart:ui' as ui;
import '../models/money_format.dart';
import 'package:intl/intl.dart';
import '../theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';

import '../models/net_worth_history.dart';
import '../services/net_worth_service.dart';
import '../widgets/skeleton.dart';

const _goodColor = AppColors.positive;
const _badColor = AppColors.negative;
const _lineColor = AppColors.violet;

/// Net worth month by month, worked out from your accounts, transactions and
/// investment values.
class NetWorthScreen extends StatefulWidget {
  const NetWorthScreen({super.key, required this.householdId});

  final String householdId;

  @override
  State<NetWorthScreen> createState() => _NetWorthScreenState();
}

class _NetWorthScreenState extends State<NetWorthScreen> {
  final NetWorthService _service = NetWorthService();

  bool _loading = true;
  String? _error;
  NetWorthData? _data;
  String? _currency;
  int _months = 12;
  int? _picked;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = _data == null;
      _error = null;
    });
    try {
      final data = await _service.load(widget.householdId);
      if (!mounted) return;
      setState(() {
        _data = data;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = 'Could not load your history: $error';
        _loading = false;
      });
    }
  }

  String _money(int minor, String currency, {bool sign = false}) {
    final value = minor.abs() / 100;
    String text;
    try {
      text = moneyFormat(currency, decimalDigits: 0)
          .format(value);
    } catch (_) {
      text = '$currency ${value.toStringAsFixed(0)}';
    }
    if (minor < 0) return '-$text';
    return sign && minor > 0 ? '+$text' : text;
  }

  Color? _color(int minor) {
    if (minor == 0) return null;
    return minor > 0 ? _goodColor : _badColor;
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
    final data = _data;
    if (_error != null || data == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.cloud_off_outlined, size: 40),
              const SizedBox(height: 12),
              Text(_error ?? 'Nothing to show.', textAlign: TextAlign.center),
              const SizedBox(height: 12),
              FilledButton(onPressed: _load, child: const Text('Try again')),
            ],
          ),
        ),
      );
    }

    final currencies = <String>{...data.currencyOf.values}.toList()..sort();
    if (currencies.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text('Add an account to see your net worth over time.',
              textAlign: TextAlign.center),
        ),
      );
    }
    final currency =
        currencies.contains(_currency) ? _currency! : currencies.first;

    final accounts = [
      for (final a in data.accounts)
        if (data.currencyOf[a.id] == currency) a,
    ];
    final ids = {for (final a in accounts) a.id};
    final events = [
      for (final e in data.events)
        if (ids.contains(e.accountId)) e,
    ];
    final valuations = [
      for (final v in data.valuations)
        if (ids.contains(v.accountId)) v,
    ];
    final points = computeNetWorthSeries(
      accounts: accounts,
      events: events,
      valuations: valuations,
      dates: historyDates(DateTime.now(), _months),
    );
    final summary = summariseNetWorth(points);
    final byAccount = points.isEmpty
        ? const <(HistoryAccount, int)>[]
        : accountValuesOn(
            accounts: accounts,
            events: events,
            valuations: valuations,
            date: points.last.date,
          );

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 900),
        child: RefreshIndicator(
          onRefresh: _load,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 48),
            children: [
              ScreenTitle(
                title: 'Net Worth',
                subtitle: 'How much you are worth, month by month: everything you own '
                'minus everything you owe. Worked out from your accounts, '
                'transactions and investment values.',
              ),
              const SizedBox(height: 14),
              _controls(currencies, currency),
              const SizedBox(height: 14),
              if (summary != null) ...[
                _summaryTiles(summary, points.last, currency, byAccount),
                const SizedBox(height: 14),
                _chartCard(points, summary, currency),
                const SizedBox(height: 16),
                _makeUpCard(byAccount, currency),
                const SizedBox(height: 14),
                _tableCard(points, currency),
              ],
              const SizedBox(height: 14),
              _notes(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _controls(List<String> currencies, String currency) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (currencies.length > 1)
          DropdownButton<String>(
            value: currency,
            items: [
              for (final c in currencies)
                DropdownMenuItem(value: c, child: Text(c)),
            ],
            onChanged: (value) => setState(() => _currency = value),
          ),
        for (final option in const [
          (6, '6 months'),
          (12, '1 year'),
          (24, '2 years'),
          (36, '3 years'),
        ])
          ChoiceChip(
            label: Text(option.$2),
            selected: _months == option.$1,
            onSelected: (_) => setState(() {
              _months = option.$1;
              _picked = null;
            }),
          ),
      ],
    );
  }

  Widget _chip(String text, Color? color) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.75),
          borderRadius: BorderRadius.circular(99),
        ),
        child: Text(text,
            style: TextStyle(
                color: color ?? AppColors.ink,
                fontWeight: FontWeight.w700,
                fontSize: 13)),
      );

  Widget _summaryTiles(
    NetWorthSummary summary,
    NetWorthPoint latest,
    String currency,
    List<(HistoryAccount, int)> byAccount,
  ) {
    final month = summary.changeSinceLastMonthMinor;
    final period = summary.changeOverPeriodMinor;
    final fraction = summary.changeOverPeriodFraction;
    final own = latest.assetsMinor;
    final owe = latest.liabilitiesMinor;
    final totalBoth = own + owe;
    final ownShare = totalBoth == 0 ? 0.5 : own / totalBoth;

    Widget side(String label, int value, Color color, bool owned) => Expanded(
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => _showBreakdown(
              owned ? 'What you own' : 'What you owe',
              [
                for (final entry in byAccount)
                  if (owned ? entry.$2 > 0 : entry.$2 < 0) entry,
              ],
              currency,
              color,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(label,
                          style: const TextStyle(
                              color: AppColors.inkSoft, fontSize: 12)),
                      const Icon(Icons.chevron_right,
                          size: 16, color: AppColors.inkSoft),
                    ],
                  ),
                  const SizedBox(height: 4),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(_money(value, currency),
                        style: TextStyle(
                            color: color,
                            fontWeight: FontWeight.w700,
                            fontSize: 18)),
                  ),
                ],
              ),
            ),
          ),
        );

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
          const Text('Net worth now',
              style: TextStyle(color: AppColors.inkSoft, fontSize: 13)),
          const SizedBox(height: 4),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              _money(summary.currentMinor, currency),
              style: TextStyle(
                fontSize: 34,
                fontWeight: FontWeight.w700,
                color: summary.currentMinor < 0 ? _badColor : AppColors.ink,
              ),
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (month != null)
                _chip('${_money(month, currency, sign: true)} since last month',
                    _color(month)),
              // Only when the period starts from a real figure: from zero,
              // the whole net worth would read as growth.
              if (period != null && fraction != null)
                _chip(
                  '${_money(period, currency, sign: true)} over this period'
                  ' (${fraction >= 0 ? '+' : ''}${(fraction * 100).toStringAsFixed(1)}%)',
                  _color(period),
                ),
            ],
          ),
          const SizedBox(height: 18),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.7),
              borderRadius: BorderRadius.circular(18),
            ),
            child: Column(
              children: [
                Row(
                  children: [
                    side('You own', own, _goodColor, true),
                    const SizedBox(width: 12),
                    side('You owe', owe, owe > 0 ? _badColor : AppColors.ink,
                        false),
                  ],
                ),
                const SizedBox(height: 12),
                ClipRRect(
                  borderRadius: BorderRadius.circular(99),
                  child: SizedBox(
                    height: 9,
                    child: Row(
                      children: [
                        Expanded(
                          flex: (ownShare * 1000).round().clamp(1, 999),
                          child: Container(color: _goodColor),
                        ),
                        Expanded(
                          flex: ((1 - ownShare) * 1000).round().clamp(1, 999),
                          child: Container(color: _badColor),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  static String _typeLabel(String type) => switch (type) {
        'bank' => 'Bank account',
        'cash' => 'Cash',
        'wallet' => 'Wallet',
        'credit_card' => 'Credit card',
        'investment' => 'Investment',
        'loan' => 'Loan',
        'receivable' => 'Money lent',
        _ => 'Other',
      };

  static IconData _typeIcon(String type) => switch (type) {
        'bank' => Icons.account_balance_outlined,
        'cash' => Icons.payments_outlined,
        'wallet' => Icons.account_balance_wallet_outlined,
        'credit_card' => Icons.credit_card_outlined,
        'investment' => Icons.show_chart,
        'loan' => Icons.request_quote_outlined,
        'receivable' => Icons.handshake_outlined,
        _ => Icons.savings_outlined,
      };

  /// The accounts behind "You own" or "You owe", largest first.
  void _showBreakdown(
    String title,
    List<(HistoryAccount, int)> entries,
    String currency,
    Color color,
  ) {
    final total = entries.fold<int>(0, (sum, e) => sum + e.$2.abs());
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.75),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(title,
                          style: const TextStyle(
                              fontWeight: FontWeight.w700, fontSize: 18)),
                    ),
                    Text(_money(total, currency),
                        style: TextStyle(
                            color: color,
                            fontWeight: FontWeight.w800,
                            fontSize: 18)),
                  ],
                ),
              ),
              if (entries.isEmpty)
                const Padding(
                  padding: EdgeInsets.fromLTRB(20, 8, 20, 24),
                  child: Text('Nothing here today.',
                      style: TextStyle(color: AppColors.inkSoft)),
                )
              else
                Flexible(
                  child: ListView.separated(
                    shrinkWrap: true,
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                    itemCount: entries.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, i) {
                      final (account, value) = entries[i];
                      final share = total == 0 ? 0.0 : value.abs() / total;
                      return ListTile(
                        dense: true,
                        leading: Icon(_typeIcon(account.type), color: color),
                        title: Text(
                          account.name.isEmpty ? 'Account' : account.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        subtitle: Text(
                            '${_typeLabel(account.type)} · '
                            '${(share * 100).toStringAsFixed(share < 0.1 ? 1 : 0)}%'),
                        trailing: Text(
                          _money(value.abs(), currency),
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// Short amount for the chart axis, e.g. 5.4 L or 1.2 Cr.
  String _compact(int minor, String currency) {
    final v = minor.abs() / 100;
    final sign = minor < 0 ? '-' : '';
    final sym = currencySymbol(currency);
    String n(double x) {
      final t = x.toStringAsFixed(x >= 100 ? 0 : (x >= 10 ? 1 : 2));
      return t.contains('.')
          ? t.replaceAll(RegExp(r'0+$'), '').replaceAll(RegExp(r'\.$'), '')
          : t;
    }

    if (currency == 'INR') {
      if (v >= 10000000) return '$sign$sym${n(v / 10000000)} Cr';
      if (v >= 100000) return '$sign$sym${n(v / 100000)} L';
    } else if (v >= 1000000) {
      return '$sign$sym${n(v / 1000000)}M';
    }
    if (v >= 1000) return '$sign$sym${n(v / 1000)}K';
    return '$sign$sym${v.round()}';
  }

  /// Totals by kind of account: bank, cash and wallets, investments, money
  /// lent, cards, loans. Tapping one lists its accounts.
  Widget _makeUpCard(List<(HistoryAccount, int)> byAccount, String currency) {
    const groups = [
      ('Bank', {'bank'}),
      ('Cash & wallets', {'cash', 'wallet'}),
      ('Investments', {'investment'}),
      ('Lent to others', {'receivable'}),
      ('Cards', {'credit_card'}),
      ('Loans', {'loan'}),
    ];
    final known = {for (final g in groups) ...g.$2};
    final rows = <(String, int, List<(HistoryAccount, int)>)>[];
    for (final (title, types) in [
      ...groups,
      ('Other', <String>{}),
    ]) {
      final items = [
        for (final e in byAccount)
          if (types.isEmpty ? !known.contains(e.$1.type) : types.contains(e.$1.type))
            e,
      ];
      if (items.isEmpty) continue;
      rows.add((title, items.fold<int>(0, (t, e) => t + e.$2), items));
    }
    if (rows.isEmpty) return const SizedBox.shrink();
    return SoftCard(
      padding: const EdgeInsets.fromLTRB(18, 14, 18, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('What makes it up',
              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
          const SizedBox(height: 4),
          for (final (title, total, items) in rows)
            InkWell(
              onTap: () => _showBreakdown(title, items, currency,
                  total < 0 ? _badColor : _goodColor),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Row(
                  children: [
                    Expanded(
                      child: Text('$title  ·  ${items.length}',
                          style: const TextStyle(fontSize: 14.5)),
                    ),
                    Text(_money(total, currency),
                        style: TextStyle(
                            fontWeight: FontWeight.w700,
                            color: total < 0 ? _badColor : AppColors.ink)),
                    const Icon(Icons.chevron_right,
                        size: 18, color: AppColors.inkSoft),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _chartCard(
    List<NetWorthPoint> points,
    NetWorthSummary summary,
    String currency,
  ) {
    final monthFormat = DateFormat('MMM yyyy');
    final picked = _picked;
    final p = (picked != null && picked < points.length) ? points[picked] : null;

    return SoftCard(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Net worth over time',
              style: TextStyle(fontWeight: FontWeight.w700, fontSize: 18)),
          const SizedBox(height: 8),
          if (p == null)
            const Text(
              'Hover or tap the chart to see a month.',
              style: TextStyle(color: AppColors.inkSoft, fontSize: 12.5),
            )
          else
            Wrap(
              spacing: 14,
              runSpacing: 4,
              children: [
                Text(monthFormat.format(p.date),
                    style: const TextStyle(fontWeight: FontWeight.w700)),
                Text('Net worth ${_money(p.netMinor, currency)}',
                    style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: p.netMinor < 0 ? _badColor : _lineColor)),
                Text('Own ${_money(p.assetsMinor, currency)}',
                    style: const TextStyle(color: AppColors.inkSoft)),
                Text('Owe ${_money(p.liabilitiesMinor, currency)}',
                    style: const TextStyle(color: AppColors.inkSoft)),
              ],
            ),
          const SizedBox(height: 12),
          SizedBox(
            height: 230,
            width: double.infinity,
            child: LayoutBuilder(builder: (context, c) {
              void pick(Offset o) {
                const gutter = _LinePainter.gutter;
                final w = c.maxWidth - gutter;
                if (w <= 0 || points.length < 2) return;
                final i = (((o.dx - gutter) / w) * (points.length - 1))
                    .round()
                    .clamp(0, points.length - 1);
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
                    painter: _LinePainter(
                      values: [for (final q in points) q.netMinor],
                      labels: [
                        for (final q in points) DateFormat('MMM').format(q.date),
                      ],
                      pickedIndex: _picked,
                      amount: (v) => _compact(v, currency),
                    ),
                  ),
                ),
              );
            }),
          ),
          if (points.length > 1) ...[
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppColors.background,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Text(
                'Highest: ${_money(summary.highest.netMinor, currency)} '
                '(${monthFormat.format(summary.highest.date)}). '
                'Lowest: ${_money(summary.lowest.netMinor, currency)} '
                '(${monthFormat.format(summary.lowest.date)}).',
                style: const TextStyle(color: AppColors.ink, fontSize: 13),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _tableCard(List<NetWorthPoint> points, String currency) {
    return LayoutBuilder(
      builder: (context, box) =>
          _table(points, currency, narrow: box.maxWidth < 560),
    );
  }

  /// On a phone the amounts are shortened (₹5.4 L) so every column fits.
  Widget _table(List<NetWorthPoint> points, String currency,
      {required bool narrow}) {
    final monthFormat = DateFormat(narrow ? 'MMM yy' : 'MMM yyyy');
    String amount(int minor, {bool sign = false}) {
      if (!narrow) return _money(minor, currency, sign: sign);
      final text = _compact(minor, currency);
      return sign && minor > 0 ? '+$text' : text;
    }

    Widget cell(String text,
        {bool bold = false,
        TextAlign align = TextAlign.right,
        int flex = 2,
        Color? color}) {
      return Expanded(
        flex: flex,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          alignment:
              align == TextAlign.left ? Alignment.centerLeft : Alignment.centerRight,
          child: Text(
            text,
            textAlign: align,
            maxLines: 1,
            style: TextStyle(
              fontSize: narrow ? 12 : 13,
              fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
              color: color ?? AppColors.ink,
            ),
          ),
        ),
      );
    }

    final pad = EdgeInsets.symmetric(horizontal: narrow ? 10 : 14, vertical: 10);
    final rows = <Widget>[
      Container(
        padding: pad,
        decoration: const BoxDecoration(
          color: AppColors.background,
          borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
        ),
        child: Row(
          children: [
            cell('Month', bold: true, align: TextAlign.left, flex: narrow ? 2 : 3),
            cell(narrow ? 'Own' : 'You own', bold: true),
            cell(narrow ? 'Owe' : 'You owe', bold: true),
            cell(narrow ? 'Net' : 'Net worth', bold: true),
            cell('Change', bold: true),
          ],
        ),
      ),
    ];
    var shade = false;
    for (var i = points.length - 1; i >= 0; i--) {
      final point = points[i];
      final change = i == 0 ? null : point.netMinor - points[i - 1].netMinor;
      final isLast = i == points.length - 1;
      rows.add(Container(
        color: shade ? AppColors.background.withValues(alpha: 0.5) : Colors.white,
        padding: pad,
        child: Row(
          children: [
            cell(isLast ? 'Today' : monthFormat.format(point.date),
                align: TextAlign.left, flex: narrow ? 2 : 3, bold: isLast),
            cell(amount(point.assetsMinor)),
            cell(amount(point.liabilitiesMinor)),
            cell(amount(point.netMinor),
                bold: true,
                color: point.netMinor < 0 ? _badColor : null),
            cell(change == null ? '-' : amount(change, sign: true),
                color: change == null ? null : _color(change)),
          ],
        ),
      ));
      shade = !shade;
    }

    return SoftCard(
      padding: EdgeInsets.all(narrow ? 14 : 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Month by month',
              style: TextStyle(fontWeight: FontWeight.w700, fontSize: 18)),
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: Container(
              decoration: BoxDecoration(
                border: Border.all(color: AppColors.outline),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Column(children: rows),
            ),
          ),
        ],
      ),
    );
  }

  Widget _notes() {
    const lines = [
      'Each month shows the last day of that month; the latest row is today.',
      'An account counts from the day it was created, or from its earliest transaction if that is older, so a new account does not change earlier months.',
      'An investment counts at the value you typed in for that date, or at what you put in if there is no value yet.',
      'The balance of an account is its opening balance plus everything recorded on it up to that date.',
    ];
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final line in lines)
            Padding(
              padding: const EdgeInsets.only(bottom: 5),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Padding(
                    padding: EdgeInsets.only(top: 1),
                    child: Icon(Icons.info_outline,
                        size: 14, color: AppColors.inkSoft),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(line,
                        style: const TextStyle(
                            color: AppColors.inkSoft, fontSize: 12)),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _LinePainter extends CustomPainter {
  _LinePainter({
    required this.values,
    required this.labels,
    required this.pickedIndex,
    required this.amount,
  });

  static const double gutter = 58;

  final List<int> values;
  final List<String> labels;
  final int? pickedIndex;
  final String Function(int minor) amount;

  void _text(Canvas canvas, String text, Offset at,
      {bool right = true, bool center = false}) {
    final tp = TextPainter(
      text: TextSpan(
          text: text,
          style: const TextStyle(color: AppColors.inkSoft, fontSize: 11)),
      textDirection: ui.TextDirection.ltr,
    )..layout();
    final dx = center ? at.dx - tp.width / 2 : (right ? at.dx - tp.width : at.dx);
    tp.paint(canvas, Offset(dx, at.dy - tp.height / 2));
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (values.isEmpty || size.width <= gutter || size.height <= 0) return;

    var minValue = values.first;
    var maxValue = values.first;
    for (final value in values) {
      if (value < minValue) minValue = value;
      if (value > maxValue) maxValue = value;
    }
    // Always include zero so "below zero" is easy to see.
    if (minValue > 0) minValue = 0;
    if (maxValue < 0) maxValue = 0;
    if (maxValue == minValue) {
      maxValue += 100;
    } else {
      maxValue += ((maxValue - minValue) * 0.1).round();
      if (minValue < 0) minValue -= ((maxValue - minValue) * 0.05).round();
    }
    final span = (maxValue - minValue).toDouble();
    const padTop = 10.0;
    const bottom = 24.0; // room for month labels
    final width = size.width - gutter;
    final height = size.height - padTop - bottom;

    double x(int i) => values.length == 1
        ? gutter + width / 2
        : gutter + width * i / (values.length - 1);
    double y(int value) => padTop + height * (1 - (value - minValue) / span);

    final grid = Paint()
      ..color = const Color(0xFFE6E5F6)
      ..strokeWidth = 1;
    for (var g = 0; g < 4; g++) {
      final gy = padTop + height * g / 3;
      canvas.drawLine(Offset(gutter, gy), Offset(size.width, gy), grid);
      _text(canvas, amount((maxValue - span * g / 3).round()),
          Offset(gutter - 8, gy));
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

    // Month labels, thinned so they never overlap.
    final every = (values.length / 8).ceil().clamp(1, 12);
    for (var i = 0; i < values.length; i++) {
      if (i % every == 0 || i == values.length - 1) {
        _text(canvas, labels[i], Offset(x(i), size.height - bottom / 2 + 2),
            center: true);
      }
    }

    final path = Path()..moveTo(x(0), y(values[0]));
    for (var i = 1; i < values.length; i++) {
      path.lineTo(x(i), y(values[i]));
    }
    if (values.length > 1) {
      final base = y(0).clamp(padTop, padTop + height);
      final area = Path.from(path)
        ..lineTo(x(values.length - 1), base)
        ..lineTo(x(0), base)
        ..close();
      canvas.drawPath(
        area,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              _lineColor.withValues(alpha: 0.2),
              _lineColor.withValues(alpha: 0.02),
            ],
          ).createShader(Rect.fromLTWH(gutter, 0, width, size.height)),
      );
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = _lineColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5
        ..strokeJoin = StrokeJoin.round,
    );

    for (var i = 0; i < values.length; i++) {
      final at = Offset(x(i), y(values[i]));
      canvas.drawCircle(at, 4.5, Paint()..color = Colors.white);
      canvas.drawCircle(at, 3, Paint()..color = _lineColor);
    }

    final p = pickedIndex;
    if (p != null && p >= 0 && p < values.length) {
      final at = Offset(x(p), y(values[p]));
      canvas.drawLine(
        Offset(at.dx, padTop),
        Offset(at.dx, padTop + height),
        Paint()
          ..color = _lineColor.withValues(alpha: 0.35)
          ..strokeWidth = 1,
      );
      canvas.drawCircle(at, 8, Paint()..color = Colors.white);
      canvas.drawCircle(at, 5.5, Paint()..color = _lineColor);
    }
  }

  @override
  bool shouldRepaint(covariant _LinePainter old) =>
      old.values != values || old.pickedIndex != pickedIndex;
}
