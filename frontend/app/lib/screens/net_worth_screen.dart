import 'dart:ui' show Canvas, Offset, Paint, PaintingStyle, Path, Size, StrokeJoin;

import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../models/net_worth_history.dart';
import '../services/net_worth_service.dart';

const _goodColor = Color(0xFF159C67);
const _badColor = Color(0xFFD64545);
const _lineColor = Color(0xFF246BFD);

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
      text = NumberFormat.currency(name: currency, decimalDigits: 0)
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
    if (_loading) return const Center(child: CircularProgressIndicator());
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
    final points = computeNetWorthSeries(
      accounts: accounts,
      events: [
        for (final e in data.events)
          if (ids.contains(e.accountId)) e,
      ],
      valuations: [
        for (final v in data.valuations)
          if (ids.contains(v.accountId)) v,
      ],
      dates: historyDates(DateTime.now(), _months),
    );
    final summary = summariseNetWorth(points);

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 900),
        child: RefreshIndicator(
          onRefresh: _load,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 48),
            children: [
              Text(
                'How much you are worth, month by month: everything you own '
                'minus everything you owe. Worked out from your accounts, '
                'transactions and investment values.',
                style: TextStyle(color: Colors.grey.shade700, fontSize: 13),
              ),
              const SizedBox(height: 14),
              _controls(currencies, currency),
              const SizedBox(height: 14),
              if (summary != null) ...[
                _summaryTiles(summary, points.last, currency),
                const SizedBox(height: 14),
                _chartCard(points, summary, currency),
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
            onSelected: (_) => setState(() => _months = option.$1),
          ),
      ],
    );
  }

  Widget _tile(String label, String value, {String? note, Color? color}) {
    return SizedBox(
      width: 205,
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label,
                  style: TextStyle(color: Colors.grey.shade700, fontSize: 12)),
              const SizedBox(height: 4),
              Text(value,
                  style: TextStyle(
                      fontSize: 19, fontWeight: FontWeight.w800, color: color)),
              if (note != null)
                Text(note,
                    style: TextStyle(color: Colors.grey.shade600, fontSize: 11)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _summaryTiles(
    NetWorthSummary summary,
    NetWorthPoint latest,
    String currency,
  ) {
    final month = summary.changeSinceLastMonthMinor;
    final period = summary.changeOverPeriodMinor;
    final fraction = summary.changeOverPeriodFraction;
    return Wrap(
      spacing: 12,
      runSpacing: 4,
      children: [
        _tile('Net worth now', _money(summary.currentMinor, currency),
            color: summary.currentMinor < 0 ? _badColor : null),
        if (month != null)
          _tile('Since last month', _money(month, currency, sign: true),
              color: _color(month)),
        if (period != null)
          _tile('Over this period', _money(period, currency, sign: true),
              color: _color(period),
              note: fraction == null
                  ? null
                  : '${fraction >= 0 ? '+' : ''}${(fraction * 100).toStringAsFixed(1)}%'),
        _tile('You own', _money(latest.assetsMinor, currency)),
        _tile('You owe', _money(latest.liabilitiesMinor, currency),
            color: latest.liabilitiesMinor > 0 ? _badColor : null),
      ],
    );
  }

  Widget _chartCard(
    List<NetWorthPoint> points,
    NetWorthSummary summary,
    String currency,
  ) {
    final monthFormat = DateFormat('MMM yyyy');
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Net worth over time',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
            const SizedBox(height: 12),
            SizedBox(
              height: 200,
              width: double.infinity,
              child: CustomPaint(
                painter: _LinePainter(
                  values: [for (final p in points) p.netMinor],
                ),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(monthFormat.format(points.first.date),
                    style:
                        TextStyle(color: Colors.grey.shade700, fontSize: 12)),
                Text(monthFormat.format(points.last.date),
                    style:
                        TextStyle(color: Colors.grey.shade700, fontSize: 12)),
              ],
            ),
            if (points.length > 1) ...[
              const SizedBox(height: 8),
              Text(
                'Highest: ${_money(summary.highest.netMinor, currency)} '
                '(${monthFormat.format(summary.highest.date)}). '
                'Lowest: ${_money(summary.lowest.netMinor, currency)} '
                '(${monthFormat.format(summary.lowest.date)}).',
                style: TextStyle(color: Colors.grey.shade800, fontSize: 13),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _tableCard(List<NetWorthPoint> points, String currency) {
    final monthFormat = DateFormat('MMM yyyy');
    Widget cell(String text,
        {bool bold = false, TextAlign align = TextAlign.right, int flex = 2, Color? color}) {
      return Expanded(
        flex: flex,
        child: Text(
          text,
          textAlign: align,
          style: TextStyle(
            fontSize: 12,
            fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
            color: color,
          ),
        ),
      );
    }

    final rows = <Widget>[
      Row(
        children: [
          cell('Month', bold: true, align: TextAlign.left, flex: 3),
          cell('You own', bold: true),
          cell('You owe', bold: true),
          cell('Net worth', bold: true),
          cell('Change', bold: true),
        ],
      ),
    ];
    for (var i = points.length - 1; i >= 0; i--) {
      final point = points[i];
      final change = i == 0 ? null : point.netMinor - points[i - 1].netMinor;
      final isLast = i == points.length - 1;
      rows.add(Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            cell(isLast ? 'Today' : monthFormat.format(point.date),
                align: TextAlign.left, flex: 3),
            cell(_money(point.assetsMinor, currency)),
            cell(_money(point.liabilitiesMinor, currency)),
            cell(_money(point.netMinor, currency), bold: true),
            cell(change == null ? '-' : _money(change, currency, sign: true),
                color: change == null ? null : _color(change)),
          ],
        ),
      ));
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Month by month',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
            const SizedBox(height: 8),
            ...rows,
          ],
        ),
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
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final line in lines)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(line,
                  style: TextStyle(color: Colors.grey.shade700, fontSize: 12)),
            ),
        ],
      ),
    );
  }
}

class _LinePainter extends CustomPainter {
  _LinePainter({required this.values});

  final List<int> values;

  @override
  void paint(Canvas canvas, Size size) {
    if (values.isEmpty || size.width <= 0 || size.height <= 0) return;

    var minValue = 0;
    var maxValue = 0;
    for (final value in values) {
      if (value < minValue) minValue = value;
      if (value > maxValue) maxValue = value;
    }
    if (maxValue == minValue) maxValue = minValue + 1;
    final span = (maxValue - minValue).toDouble();
    const pad = 10.0;
    final width = size.width;
    final height = size.height - pad * 2;

    double x(int i) =>
        values.length == 1 ? width / 2 : width * i / (values.length - 1);
    double y(int value) => pad + height * (1 - (value - minValue) / span);

    final grid = Paint()
      ..color = const Color(0xFFD0D5DD)
      ..strokeWidth = 1;
    canvas.drawLine(Offset(0, y(0)), Offset(width, y(0)), grid);

    final line = Paint()
      ..color = _lineColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5
      ..strokeJoin = StrokeJoin.round;
    final path = Path()..moveTo(x(0), y(values[0]));
    for (var i = 1; i < values.length; i++) {
      path.lineTo(x(i), y(values[i]));
    }
    canvas.drawPath(path, line);

    final dot = Paint()..color = _lineColor;
    for (var i = 0; i < values.length; i++) {
      canvas.drawCircle(Offset(x(i), y(values[i])), 3.5, dot);
    }
  }

  @override
  bool shouldRepaint(covariant _LinePainter oldDelegate) =>
      oldDelegate.values != values;
}
