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

  /// The month-by-month table is there on request; the chart shows the same.
  bool _showTable = false;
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
    final series = computeNetWorthSeries(
      accounts: accounts,
      events: events,
      valuations: valuations,
      dates: historyDates(DateTime.now(), _months),
    );
    // Start at the first month with anything in it: months before your
    // first entry are not a net worth of zero.
    var first = series.indexWhere(
        (q) => q.assetsMinor != 0 || q.liabilitiesMinor != 0);
    if (first < 0) first = series.length - 1;
    if (series.length - first < 2 && series.length >= 2) {
      first = series.length - 2;
    }
    final trimmed = first > 0;
    final points = series.isEmpty ? series : series.sublist(first);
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
                subtitle: 'Everything you own minus everything you owe.',
              ),
              const SizedBox(height: 14),
              _controls(currencies, currency),
              const SizedBox(height: 14),
              if (summary != null) ...[
                _summaryTiles(summary, points.last, currency, byAccount),
                const SizedBox(height: 14),
                _chartCard(points, summary, currency, trimmed: trimmed),
                const SizedBox(height: 16),
                _makeUpCard(byAccount, currency),
                const SizedBox(height: 10),
                Center(
                  child: TextButton.icon(
                    onPressed: () => setState(() => _showTable = !_showTable),
                    icon: Icon(_showTable
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded),
                    label: Text(_showTable
                        ? 'Hide month by month'
                        : 'Show month by month'),
                  ),
                ),
                if (_showTable) ...[
                  const SizedBox(height: 6),
                  _tableCard(points, currency, trimmed: trimmed),
                ],
              ],
              const SizedBox(height: 10),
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
          // Trimmed to the first entry, so "All" is everything there is.
          (120, 'All'),
        ])
          ChoiceChip(
            label: Text(option.$2),
            showCheckmark: false,
            selected: _months == option.$1,
            onSelected: (_) => setState(() {
              _months = option.$1;
              _picked = null;
            }),
          ),
      ],
    );
  }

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
        border: Border.all(color: AppColors.outline.withValues(alpha: 0.9)),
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
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
          if (month != null || (period != null && fraction != null)) ...[
            const SizedBox(height: 4),
            // One small line. Only when the period starts from a real
            // figure: from (nearly) zero, the whole net worth would read as
            // growth, so the percentage is left out then.
            Text.rich(
              TextSpan(
                style: const TextStyle(fontSize: 12.5),
                children: [
                  if (month != null) ...[
                    TextSpan(
                        text: _money(month, currency, sign: true),
                        style: TextStyle(
                            fontWeight: FontWeight.w700,
                            color: _color(month) ?? AppColors.ink)),
                    const TextSpan(
                        text: ' this month',
                        style: TextStyle(color: AppColors.inkSoft)),
                  ],
                  if (month != null && period != null && fraction != null)
                    const TextSpan(
                        text: '  ·  ',
                        style: TextStyle(color: AppColors.inkSoft)),
                  if (period != null && fraction != null) ...[
                    TextSpan(
                        text: _money(period, currency, sign: true),
                        style: TextStyle(
                            fontWeight: FontWeight.w700,
                            color: _color(period) ?? AppColors.ink)),
                    TextSpan(
                        text: fraction.abs() < 10
                            ? ' (${fraction >= 0 ? '+' : ''}${(fraction * 100).toStringAsFixed(1)}%) in this period'
                            : ' in this period',
                        style: const TextStyle(color: AppColors.inkSoft)),
                  ],
                ],
              ),
            ),
          ],
          const SizedBox(height: 14),
          Row(
            children: [
              for (final (i, (label, value, color, owned)) in [
                ('You own', own, _goodColor, true),
                ('You owe', owe, owe > 0 ? _badColor : AppColors.ink, false),
              ].indexed) ...[
                if (i > 0) const SizedBox(width: 10),
                Expanded(
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.8),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Row(children: [side(label, value, color, owned)]),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: SizedBox(
              height: 8,
              child: Row(
                children: [
                  Expanded(
                    flex: (ownShare * 1000).round().clamp(1, 999),
                    child: Container(color: _goodColor),
                  ),
                  Expanded(
                    flex: ((1 - ownShare) * 1000).round().clamp(1, 999),
                    child: Container(color: const Color(0xFFFECACA)),
                  ),
                ],
              ),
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
    rows.sort((a, b) => b.$2.compareTo(a.$2));
    final net = rows.fold<int>(0, (t, r) => t + r.$2);
    final owned = rows.where((r) => r.$2 > 0).fold<int>(0, (t, r) => t + r.$2);
    const head = TextStyle(color: AppColors.inkSoft, fontSize: 12);
    Widget line({
      required Widget kind,
      required String count,
      required String amount,
      required String share,
      Color amountColor = AppColors.ink,
      bool bold = false,
      bool border = true,
      VoidCallback? onTap,
    }) =>
        InkWell(
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 12),
            decoration: BoxDecoration(
              border: border
                  ? const Border(bottom: BorderSide(color: AppColors.outline))
                  : null,
            ),
            child: Row(
              children: [
                Expanded(flex: 14, child: kind),
                Expanded(
                  flex: 5,
                  child: Text(count,
                      textAlign: TextAlign.right,
                      style: const TextStyle(
                          fontSize: 13, color: AppColors.inkSoft)),
                ),
                Expanded(
                  flex: 12,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerRight,
                    child: Text(amount,
                        style: TextStyle(
                            fontSize: 13.5,
                            color: amountColor,
                            fontWeight:
                                bold ? FontWeight.w800 : FontWeight.w600)),
                  ),
                ),
                Expanded(
                  flex: 7,
                  child: Text(share,
                      textAlign: TextAlign.right,
                      style: const TextStyle(
                          fontSize: 12.5, color: AppColors.inkSoft)),
                ),
                SizedBox(
                  width: 20,
                  child: onTap == null
                      ? null
                      : const Icon(Icons.chevron_right,
                          size: 18, color: AppColors.inkSoft),
                ),
              ],
            ),
          ),
        );
    return SoftCard(
      padding: const EdgeInsets.fromLTRB(16, 12, 10, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('What makes it up',
              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.only(bottom: 8),
            decoration: const BoxDecoration(
                border: Border(bottom: BorderSide(color: AppColors.outline))),
            child: const Row(
              children: [
                Expanded(flex: 14, child: Text('Kind', style: head)),
                Expanded(
                    flex: 5,
                    child: Text('Accts', textAlign: TextAlign.right, style: head)),
                Expanded(
                    flex: 12,
                    child:
                        Text('Amount', textAlign: TextAlign.right, style: head)),
                Expanded(
                    flex: 7,
                    child: Text('Share', textAlign: TextAlign.right, style: head)),
                SizedBox(width: 20),
              ],
            ),
          ),
          for (final (title, total, items) in rows)
            line(
              kind: Text(title,
                  style: const TextStyle(
                      fontWeight: FontWeight.w700, fontSize: 13.5)),
              count: '${items.length}',
              amount: _money(total, currency),
              amountColor: total < 0 ? _badColor : AppColors.ink,
              share: total > 0 && owned > 0
                  ? '${(total * 100 / owned).round()}%'
                  : '–',
              onTap: () => _showBreakdown(title, items, currency,
                  total < 0 ? _badColor : _goodColor),
            ),
          line(
            kind: const Text('Net worth',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5)),
            count: '${rows.fold<int>(0, (t, r) => t + r.$3.length)}',
            amount: _money(net, currency),
            amountColor: net < 0 ? _badColor : AppColors.ink,
            bold: true,
            share: '',
            border: false,
          ),
          const Padding(
            padding: EdgeInsets.only(bottom: 6),
            child: Text('Share is of what you own. Tap a row for its accounts.',
                style: TextStyle(color: AppColors.inkSoft, fontSize: 12)),
          ),
        ],
      ),
    );
  }

  Widget _chartCard(
    List<NetWorthPoint> points,
    NetWorthSummary summary,
    String currency, {
    bool trimmed = false,
  }) {
    final monthFormat = DateFormat('MMM yyyy');
    final picked = _picked;
    final p = (picked != null && picked < points.length) ? points[picked] : null;

    return SoftCard(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              const Expanded(
                child: Text('Over time',
                    style:
                        TextStyle(fontWeight: FontWeight.w800, fontSize: 17)),
              ),
              if (trimmed)
                const Text('since your first entry',
                    style: TextStyle(color: AppColors.inkSoft, fontSize: 12)),
            ],
          ),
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

  Widget _tableCard(List<NetWorthPoint> points, String currency,
      {bool trimmed = false}) {
    return LayoutBuilder(
      builder: (context, box) => _table(points, currency,
          narrow: box.maxWidth < 560, trimmed: trimmed),
    );
  }

  /// Month by month in the same style as Yearly trends: newest first, a
  /// line between rows, whole rupees. On a phone only the change is
  /// shortened (₹2.4K) so the columns fit.
  Widget _table(List<NetWorthPoint> points, String currency,
      {required bool narrow, bool trimmed = false}) {
    const head = TextStyle(color: AppColors.inkSoft, fontSize: 12);
    Widget amount(String text,
            {Color color = AppColors.ink, bool bold = false, int flex = 10}) =>
        Expanded(
          flex: flex,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerRight,
            child: Text(text,
                style: TextStyle(
                    fontSize: 13.5,
                    color: color,
                    fontWeight: bold ? FontWeight.w700 : FontWeight.w500)),
          ),
        );
    String change(int minor) {
      final text = narrow
          ? _compact(minor.abs(), currency)
          : _money(minor.abs(), currency);
      return minor == 0 ? text : '${minor < 0 ? '−' : '+'}$text';
    }

    final rows = <Widget>[];
    for (var i = points.length - 1; i >= 0; i--) {
      final point = points[i];
      final diff = i == 0 ? null : point.netMinor - points[i - 1].netMinor;
      final isLast = i == points.length - 1;
      rows.add(Container(
        padding: const EdgeInsets.symmetric(vertical: 12),
        decoration: BoxDecoration(
          border: i == 0
              ? null
              : const Border(bottom: BorderSide(color: AppColors.outline)),
        ),
        child: Row(
          children: [
            Expanded(
              flex: 8,
              child: Text(
                  isLast
                      ? 'Today'
                      : DateFormat(narrow ? 'MMM' : 'MMM yyyy')
                          .format(point.date),
                  style: const TextStyle(fontWeight: FontWeight.w800)),
            ),
            amount(_money(point.assetsMinor, currency),
                color: _goodColor, flex: 11),
            amount(_money(point.liabilitiesMinor, currency),
                color: point.liabilitiesMinor > 0 ? _badColor : AppColors.inkSoft),
            amount(_money(point.netMinor, currency),
                bold: true,
                color: point.netMinor < 0 ? _badColor : AppColors.ink,
                flex: 11),
            amount(diff == null ? '–' : change(diff),
                color: diff == null || diff == 0
                    ? AppColors.inkSoft
                    : _color(diff) ?? AppColors.ink,
                flex: 9),
          ],
        ),
      ));
    }

    final firstDate = points.isEmpty ? null : points.first.date;
    return SoftCard(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(0, 10, 0, 8),
            decoration: const BoxDecoration(
                border: Border(bottom: BorderSide(color: AppColors.outline))),
            child: const Row(
              children: [
                Expanded(flex: 8, child: Text('Month', style: head)),
                Expanded(
                    flex: 11,
                    child: Text('Own', textAlign: TextAlign.right, style: head)),
                Expanded(
                    flex: 10,
                    child: Text('Owe', textAlign: TextAlign.right, style: head)),
                Expanded(
                    flex: 11,
                    child: Text('Net', textAlign: TextAlign.right, style: head)),
                Expanded(
                    flex: 9,
                    child:
                        Text('Change', textAlign: TextAlign.right, style: head)),
              ],
            ),
          ),
          ...rows,
          if (trimmed && firstDate != null)
            Padding(
              padding: const EdgeInsets.only(top: 4, bottom: 6),
              child: Text(
                'Before ${DateFormat('MMM yyyy').format(firstDate)}: nothing yet.',
                style:
                    const TextStyle(color: AppColors.inkSoft, fontSize: 12.5),
              ),
            ),
        ],
      ),
    );
  }

  Widget _notes() {
    return const Padding(
      padding: EdgeInsets.symmetric(horizontal: 4),
      child: Text(
        'Each month is its last day; the latest is today. Investments count at '
        'the value you last entered, or what you put in.',
        style: TextStyle(color: AppColors.inkSoft, fontSize: 11.5),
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
