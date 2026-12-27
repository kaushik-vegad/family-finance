import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../models/finance_category.dart' show categoryKey;
import '../models/money_format.dart';
import '../models/money_rule.dart';
import '../services/money_plan_service.dart';
import '../services/perf_log.dart';
import '../theme/app_theme.dart';
import '../widgets/skeleton.dart';

/// Where a month's income went against the 50-30-20 rule, and what to change.
/// It reads entries only; moving a category here changes this page, not the
/// category itself.
class MoneyRuleScreen extends StatefulWidget {
  const MoneyRuleScreen({
    super.key,
    required this.householdId,
    required this.accounts,
    required this.currency,
    this.onOpenDebtPlan,
  });

  final String householdId;
  final List<Map<String, dynamic>> accounts;
  final String currency;
  final VoidCallback? onOpenDebtPlan;

  @override
  State<MoneyRuleScreen> createState() => _MoneyRuleScreenState();
}

const _names = {
  MoneyBucket.needs: 'Needs',
  MoneyBucket.wants: 'Wants',
  MoneyBucket.kept: 'Savings and loans',
  MoneyBucket.unsorted: 'Not sorted yet',
};
const _colors = {
  MoneyBucket.needs: Color(0xFF0C7FB0),
  MoneyBucket.wants: Color(0xFFC026A3),
  MoneyBucket.kept: Color(0xFF15803D),
  MoneyBucket.unsorted: Color(0xFF7C7A9C),
};

class _MoneyRuleScreenState extends State<MoneyRuleScreen> {
  late final _choices = MoneyPlanChoices(widget.householdId, onNotShared: () {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Kept on this phone only: it could not be shared with '
            'your family.')));
  });

  bool _loading = true;
  String? _error;
  MoneyData? _data;

  /// Months before this one: 0 is the month now.
  int _back = 1;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _choices.close();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = _data == null;
      _error = null;
    });
    try {
      final (data, _) = await (
        MoneyPlanService().load(
          householdId: widget.householdId,
          accounts: widget.accounts,
          currency: widget.currency,
        ),
        _choices.load(),
      ).wait;
      if (!mounted) return;
      setState(() {
        final first = _data == null;
        _data = data;
        _loading = false;
        // The last full month says most; this one when there is none.
        if (first && _split(1).incomeMinor == 0) _back = 0;
      });
    } catch (failure) {
      noteProblem('50-30-20: load', failure);
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load your entries. Check the connection and try '
            'again.';
      });
    }
  }

  DateTime _month(int back) {
    final now = DateTime.now();
    return DateTime(now.year, now.month - back);
  }

  MoneySplit _split(int back) {
    final m = _month(back);
    return _data!.split(m, DateTime(m.year, m.month + 1), _choices.buckets);
  }

  String _money(int minor) => moneyFormat(widget.currency, decimalDigits: 0)
      .format((minor / 100).round());

  static const _soft = TextStyle(color: AppColors.inkSoft, fontSize: 13);

  Widget _card(List<Widget> children) => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(22),
          boxShadow: appCardShadow,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: children,
        ),
      );

  Widget _title(String text) => Text(text,
      style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16));

  @override
  Widget build(BuildContext context) {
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
    final split = _split(_back);
    return RefreshIndicator(
      onRefresh: _load,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 40),
            children: [
              const ScreenTitle(
                title: '50-30-20 rule',
                subtitle: 'Half for needs, 30% for wants, 20% to keep.',
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  IconButton(
                    tooltip: 'Earlier month',
                    onPressed:
                        _back >= 6 ? null : () => setState(() => _back++),
                    icon: const Icon(Icons.chevron_left_rounded),
                  ),
                  Expanded(
                    child: Text(
                      '${DateFormat('MMMM yyyy').format(_month(_back))}'
                      '${_back == 0 ? ' so far' : ''}',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                          fontWeight: FontWeight.w700, fontSize: 16),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Later month',
                    onPressed:
                        _back == 0 ? null : () => setState(() => _back--),
                    icon: const Icon(Icons.chevron_right_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              if (split.incomeMinor <= 0)
                _card([
                  _title('No income in this month'),
                  const SizedBox(height: 6),
                  Text(
                    '${_money(split.spentMinor)} was spent. Add the salary or '
                    'other income, or choose another month: the rule is a '
                    'share of what comes in.',
                    style: _soft,
                  ),
                ])
              else ...[
                _summary(split),
                const SizedBox(height: 14),
                _improve(split),
              ],
              for (final b in const [
                MoneyBucket.unsorted,
                MoneyBucket.needs,
                MoneyBucket.wants,
              ])
                if (split.categories.any((c) => c.$2 == b)) ...[
                  const SizedBox(height: 14),
                  _list(split, b),
                ],
              const SizedBox(height: 14),
              _kept(split),
              const SizedBox(height: 14),
              const Text(
                'A guide, not a test. With a home loan or in a big city, needs '
                'are often above half. A card purchase counts when it is '
                'bought, not when the bill is paid. EMIs are needs; only extra '
                'payments on a loan count as kept.',
                style: TextStyle(color: AppColors.inkSoft, fontSize: 12),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _summary(MoneySplit s) => _card([
        const Text('Came in', style: _soft),
        Text(_money(s.incomeMinor),
            style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 28)),
        const SizedBox(height: 12),
        _bar(MoneyBucket.needs, s.needsMinor, s.needsPercent, needsShare,
            s.needsOverMinor == 0),
        _bar(MoneyBucket.wants, s.wantsMinor, s.wantsPercent, wantsShare,
            s.wantsOverMinor == 0),
        _bar(MoneyBucket.kept, s.keptMinor, s.keptPercent, keptShare,
            s.keptShortMinor == 0),
        if (s.unsortedMinor > 0)
          _bar(MoneyBucket.unsorted, s.unsortedMinor, s.unsortedPercent, null,
              true),
      ]);

  Widget _bar(
      MoneyBucket bucket, int minor, int percent, int? rule, bool good) {
    final color = _colors[bucket]!;
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(_names[bucket]!,
                    style: const TextStyle(fontWeight: FontWeight.w700)),
              ),
              if (rule != null)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: Icon(
                    good ? Icons.check_circle_rounded : Icons.error_rounded,
                    size: 16,
                    color: good ? AppColors.positive : AppColors.negative,
                  ),
                ),
              Text('$percent%',
                  style: TextStyle(fontWeight: FontWeight.w800, color: color)),
            ],
          ),
          const SizedBox(height: 5),
          ClipRRect(
            borderRadius: BorderRadius.circular(5),
            child: LinearProgressIndicator(
              minHeight: 10,
              value: (percent / 100).clamp(0.0, 1.0),
              backgroundColor: AppColors.outline,
              color: color,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            [
              _money(minor),
              if (rule != null)
                bucket == MoneyBucket.kept
                    ? 'the rule: at least $rule%'
                    : 'the rule: up to $rule%',
            ].join(' · '),
            style: _soft,
          ),
        ],
      ),
    );
  }

  /// What to change, in plain words, with the amounts.
  List<String> _tips(MoneySplit s) {
    String names(MoneyBucket b) => [
          for (final (name, _, amount) in s.biggest(b)) '$name ${_money(amount)}',
        ].join(', ');
    return [
      if (s.keptMinor < 0)
        '${_money(-s.keptMinor)} more went out than came in. The rest came '
            'from savings or a card.',
      if (s.wantsOverMinor > 0)
        'Wants are ${_money(s.wantsOverMinor)} over. The biggest: '
            '${names(MoneyBucket.wants)}.',
      if (s.needsOverMinor > 0)
        'Needs are ${_money(s.needsOverMinor)} over. The biggest: '
            '${names(MoneyBucket.needs)}.'
            '${s.emiPercent >= 30 ? ' EMIs alone take ${s.emiPercent}% of income, so a lower rate or finishing a loan helps most. Avoid a new loan for now.' : ''}',
      if (s.keptShortMinor > 0 && s.keptMinor >= 0)
        'Keep ${_money(s.keptShortMinor)} more a month to reach '
            '$keptShare%. Moving it on salary day, before spending, is the '
            'easiest way.',
      if (s.leftMinor > 0 && s.keptShortMinor == 0)
        '${_money(s.leftMinor)} of what you kept is still in the bank. Once '
            'your safety money is full, it can go to a loan or a SIP.',
      if (s.unsortedMinor > 0)
        'Tap the entries under "${_names[MoneyBucket.unsorted]}" to say what '
            'they are: ${s.unsortedPercent}% of income is not placed yet.',
    ];
  }

  Widget _improve(MoneySplit s) {
    final tips = _tips(s);
    final good = s.needsOverMinor == 0 &&
        s.wantsOverMinor == 0 &&
        s.keptShortMinor == 0;
    return _card([
      _title(good ? 'You are within the rule' : 'What to improve'),
      for (final tip in tips)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.only(top: 1, right: 8),
                child: Icon(Icons.arrow_forward_rounded,
                    size: 16, color: AppColors.violet),
              ),
              Expanded(
                  child: Text(tip,
                      style: const TextStyle(fontSize: 13.5, height: 1.4))),
            ],
          ),
        ),
      if (_back == 0)
        const Padding(
          padding: EdgeInsets.only(top: 8),
          child: Text('This month is not over, so the shares will change.',
              style: _soft),
        ),
      if (widget.onOpenDebtPlan != null &&
          (_data?.loans.any((l) => l.isLiability && !l.isRepaid && !l.isClosed) ??
              false)) ...[
        const SizedBox(height: 10),
        OutlinedButton(
          onPressed: widget.onOpenDebtPlan,
          child: const Text('See the debt-free plan'),
        ),
      ],
    ]);
  }

  Widget _list(MoneySplit s, MoneyBucket bucket) => _card([
        _title(_names[bucket]!),
        const Text('Tap one to move it.', style: _soft),
        for (final (name, b, amount) in s.categories)
          if (b == bucket)
            InkWell(
              onTap: name == loanPrincipalLabel ? null : () => _move(name, b),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 9),
                child: Row(
                  children: [
                    Expanded(child: Text(name)),
                    Text(_money(amount),
                        style: const TextStyle(fontWeight: FontWeight.w700)),
                  ],
                ),
              ),
            ),
      ]);

  Widget _kept(MoneySplit s) {
    Widget line(String label, int minor) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(
            children: [
              Expanded(child: Text(label)),
              Text(_money(minor),
                  style: const TextStyle(fontWeight: FontWeight.w700)),
            ],
          ),
        );
    return _card([
      _title(_names[MoneyBucket.kept]!),
      line('Invested', s.investedMinor),
      line('Extra on loans', s.extraLoanMinor),
      line('Left in the bank', s.leftMinor),
      for (final (name, b, _) in s.categories)
        if (b == MoneyBucket.kept)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: () => _move(name, b),
              child: Text('$name is counted here'),
            ),
          ),
    ]);
  }

  Future<void> _move(String category, MoneyBucket now) async {
    final to = await showDialog<MoneyBucket>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: Text(category),
        children: [
          for (final (bucket, text) in const [
            (MoneyBucket.needs, 'A need: you could not do without it'),
            (MoneyBucket.wants, 'A want: nice to have'),
            (MoneyBucket.kept, 'Savings: the money is still yours'),
          ])
            SimpleDialogOption(
              onPressed: () => Navigator.of(dialogContext).pop(bucket),
              child: Row(
                children: [
                  Icon(
                    bucket == now
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                    size: 20,
                    color: _colors[bucket],
                  ),
                  const SizedBox(width: 12),
                  Expanded(child: Text(text)),
                ],
              ),
            ),
        ],
      ),
    );
    if (to == null || !mounted) return;
    setState(() => _choices.buckets[categoryKey(category)] = to);
    await _choices.save();
  }
}
