import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../models/credit_card_math.dart';
import '../models/credit_card_statement.dart' show parseMinorUnits;
import '../models/debt_plan.dart';
import '../models/loan.dart';
import '../models/money_format.dart';
import '../services/money_plan_service.dart';
import '../services/perf_log.dart';
import '../theme/app_theme.dart';
import '../widgets/skeleton.dart';

/// All loans and carried card balances together: when they are gone, which one
/// to pay extra on, and how much extra is safe. It only plans; it moves no
/// money and changes no loan.
class DebtPlanScreen extends StatefulWidget {
  const DebtPlanScreen({
    super.key,
    required this.householdId,
    required this.accounts,
    required this.currency,
    this.onOpenLoans,
  });

  final String householdId;
  final List<Map<String, dynamic>> accounts;
  final String currency;
  final VoidCallback? onOpenLoans;

  @override
  State<DebtPlanScreen> createState() => _DebtPlanScreenState();
}

class _DebtPlanScreenState extends State<DebtPlanScreen> {
  late final _choices = MoneyPlanChoices(widget.householdId, onNotShared: () {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Kept on this phone only: it could not be shared with '
            'your family.')));
  });

  /// Extra payments made on each loan, as (amount, months ago).
  Map<String, List<(int, int)>> _extras = const {};
  final _extra = TextEditingController();

  bool _loading = true;
  String? _error;
  MoneyData? _data;

  /// A common card rate, 3.5% a month, until the person puts their own.
  static const _usualCardRateBps = 4200;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _choices.close();
    _extra.dispose();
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
          months: 3,
        ),
        _choices.load(),
      ).wait;
      Map<String, List<(int, int)>> extras = const {};
      try {
        extras = await extraPayments(widget.householdId, data.loanIds);
      } catch (failure) {
        noteProblem('debt plan: extra payments', failure);
      }
      if (!mounted) return;
      setState(() {
        _extras = extras;
        _data = data;
        _loading = false;
        _showExtra();
      });
    } catch (failure) {
      noteProblem('debt plan: load', failure);
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load your loans. Check the connection and try '
            'again.';
      });
    }
  }

  String _money(int minor) => moneyFormat(widget.currency, decimalDigits: 0)
      .format((minor / 100).round());

  // ---- figures --------------------------------------------------------------

  int _balance(Map<String, dynamic> a) =>
      (a['current_balance_minor'] as num?)?.toInt() ?? 0;

  Iterable<Map<String, dynamic>> get _accounts => widget.accounts
      .where((a) => (a['currency_code'] ?? widget.currency) == widget.currency);

  List<Map<String, dynamic>> get _cards => [
        for (final a in _accounts)
          if (a['account_type'] == 'credit_card' &&
              creditCardOutstandingMinor(_balance(a)) > 0)
            a,
      ];

  List<Loan> get _owed => [
        for (final l in _data?.loans ?? const <Loan>[])
          if (l.isLiability && !l.isClosed && !l.isRepaid) l,
      ];

  /// Interest-only loans have no end until the full EMI starts.
  List<Loan> get _waiting => [
        for (final l in _owed)
          if (l.interestOnly) l,
      ];

  /// The plan's first month: this one, or the next when all is paid already.
  DateTime get _start {
    final now = DateTime.now();
    final here = DateTime(now.year, now.month);
    DateTime? first;
    for (final l in _owed) {
      if (l.interestOnly || l.nextDueDate == null) continue;
      final due = DateTime(l.nextDueDate!.year, l.nextDueDate!.month);
      final at = due.isBefore(here) ? here : due;
      if (first == null || at.isBefore(first)) first = at;
    }
    return first ?? DateTime(now.year, now.month + 1);
  }

  DateTime _month(int index) => DateTime(_start.year, _start.month + index);
  String _when(int index) => DateFormat('MMM yyyy').format(_month(index));

  List<Debt> get _debts {
    final start = _start;
    return [
      for (final l in _owed)
        if (!l.interestOnly)
          Debt(
            id: l.accountId,
            name: l.name,
            balanceMinor: l.outstandingMinor,
            rateBps: l.annualRateBps,
            emiMinor: l.plannedEmiMinor ?? 0,
            startsIn: l.nextDueDate == null
                ? 0
                : ((l.nextDueDate!.year - start.year) * 12 +
                        l.nextDueDate!.month -
                        start.month)
                    .clamp(0, 600),
            takesExtra: l.kind != LoanKind.cardEmi,
          ),
      for (final a in _cards)
        if (_choices.cardRates[a['id'].toString()] case final rate?)
          Debt(
            id: a['id'].toString(),
            name: a['name']?.toString() ?? 'Card',
            balanceMinor: creditCardOutstandingMinor(_balance(a)),
            rateBps: rate,
            // Close to a card's minimum due, kept up as the balance falls.
            emiMinor: creditCardOutstandingMinor(_balance(a)) ~/ 20,
          ),
    ];
  }

  SafeExtra? get _safe {
    final data = _data;
    if (data == null) return null;
    final now = DateTime.now();
    final months = fullMonthsWithIncome(data, now);
    if (months.isEmpty) return null;
    var surplus = 0;
    var needs = 0;
    for (final m in months) {
      final s =
          data.split(m, DateTime(m.year, m.month + 1), _choices.buckets);
      surplus += s.keptMinor - (s.investedMinor > 0 ? s.investedMinor : 0);
      needs += s.needsMinor;
    }
    var spendable = 0;
    var cards = 0;
    var cardPayments = 0;
    for (final a in _accounts) {
      switch (a['account_type']) {
        case 'bank' || 'cash' || 'wallet':
          spendable += _balance(a);
        case 'credit_card':
          // A carried balance is in the plan as a loan already.
          final owed = creditCardOutstandingMinor(_balance(a));
          if (_choices.cardRates.containsKey(a['id'].toString())) {
            cardPayments += owed ~/ 20;
          } else {
            cards += owed;
          }
      }
    }
    return safeExtra(
      surplusMinor: surplus ~/ months.length - cardPayments,
      needsMinor: needs ~/ months.length,
      spendableMinor: spendable,
      cardOwedMinor: cards,
      safetyMonths: _choices.safetyMonths,
    );
  }

  int get _extraMinor => _choices.extraMinor ?? _safe?.monthlyMinor ?? 0;

  void _showExtra() => _extra.text =
      _extraMinor == 0 ? '' : (_extraMinor ~/ 100).toString();

  void _setExtra(int? minor, {bool write = true}) {
    setState(() {
      _choices.extraMinor = minor;
      if (write) _showExtra();
    });
    _choices.save();
  }

  // ---- page -----------------------------------------------------------------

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
    final debts = _debts;
    return RefreshIndicator(
      onRefresh: _load,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 40),
            children: [
              const ScreenTitle(
                title: 'Debt-free plan',
                subtitle: 'When every loan ends, and how to get there sooner.',
              ),
              const SizedBox(height: 14),
              if (debts.isEmpty)
                _nothing()
              else
                ..._plan(debts),
              ..._progress(),
              if (_waiting.isNotEmpty) ...[
                const SizedBox(height: 14),
                _card([
                  const _Title('Not in the date yet'),
                  for (final l in _waiting)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        '${l.name}: ${_money(l.outstandingMinor)}. Only '
                        'interest is paid now, so it has no end date until '
                        'the full EMI starts.',
                        style: _soft,
                      ),
                    ),
                ]),
              ],
              if (_cards.isNotEmpty) ...[
                const SizedBox(height: 14),
                _cardsCard(),
              ],
              const SizedBox(height: 14),
              const Text(
                'A guide from your own entries, with today\'s rates and no new '
                'loans. It moves no money. Before a big extra payment, ask the '
                'lender about charges and check the effect on your tax.',
                style: TextStyle(color: AppColors.inkSoft, fontSize: 12),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// How far things have come: loans closed, what is paid back, and what the
  /// extra payments save.
  List<Widget> _progress() {
    final all = [
      for (final l in _data?.loans ?? const <Loan>[])
        if (l.isLiability && l.principalMinor > 0) l,
    ];
    if (all.isEmpty) return const [];
    final closed = all.where((l) => l.isClosed || l.isRepaid).length;
    var borrowed = 0;
    var back = 0;
    for (final l in all) {
      borrowed += l.principalMinor;
      final paid = l.isClosed
          ? l.principalMinor
          : l.principalMinor - l.outstandingMinor;
      back += paid < 0 ? 0 : paid;
    }
    var extra = 0;
    var saved = 0;
    final sooner = <String>[];
    for (final l in _owed) {
      final extras = _extras[l.accountId];
      if (extras == null) continue;
      extra += extras.fold<int>(0, (s, e) => s + e.$1);
      if (l.interestOnly) continue;
      final effect = effectOfExtras(
        owedMinor: l.outstandingMinor,
        rateBps: l.annualRateBps,
        emiMinor: l.plannedEmiMinor ?? 0,
        extras: extras,
      );
      if (effect == null) continue;
      saved += effect.interestSavedMinor;
      if (effect.monthsSooner > 0) {
        sooner.add('${l.name} ends ${_duration(effect.monthsSooner)} sooner');
      }
    }
    final share = borrowed <= 0 ? 0.0 : (back / borrowed).clamp(0.0, 1.0);
    Widget line(String label, String value) => Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Row(
            children: [
              Expanded(child: Text(label, style: _soft)),
              Text(value, style: const TextStyle(fontWeight: FontWeight.w700)),
            ],
          ),
        );
    return [
      const SizedBox(height: 14),
      _card([
        const _Title('Your progress'),
        const SizedBox(height: 10),
        ClipRRect(
          borderRadius: BorderRadius.circular(5),
          child: LinearProgressIndicator(
            minHeight: 10,
            value: share,
            backgroundColor: AppColors.outline,
            color: AppColors.positive,
          ),
        ),
        const SizedBox(height: 6),
        Text(
            '${_money(back)} of ${_money(borrowed)} paid back '
            '(${(share * 100).toStringAsFixed(share < 0.1 ? 1 : 0)}%)',
            style: const TextStyle(fontWeight: FontWeight.w700)),
        line('Loans finished', '$closed of ${all.length}'),
        if (extra > 0) line('Extra paid on running loans', _money(extra)),
        if (saved > 0) line('Interest that saves, about', _money(saved)),
        for (final s in sooner)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(s,
                style: const TextStyle(
                    color: AppColors.positive, fontWeight: FontWeight.w700)),
          ),
        if (extra == 0)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text(
                'After your first extra payment (open the loan, then Pay '
                'extra), the interest it saves shows here.',
                style: _soft),
          ),
      ]),
    ];
  }

  static const _soft = TextStyle(color: AppColors.inkSoft, fontSize: 13);

  Widget _card(List<Widget> children, {Gradient? gradient}) => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: gradient == null ? Colors.white : null,
          gradient: gradient,
          borderRadius: BorderRadius.circular(22),
          boxShadow: gradient == null ? appCardShadow : null,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: children,
        ),
      );

  Widget _nothing() => _card([
        Text(
          _waiting.isEmpty && _cards.isEmpty
              ? 'You owe nothing. Well done.'
              : 'No loan with an end date yet.',
          style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
        ),
        const SizedBox(height: 6),
        const Text(
          'Loans you add under Loans & EMIs show up here by themselves.',
          style: _soft,
        ),
        if (widget.onOpenLoans != null) ...[
          const SizedBox(height: 12),
          OutlinedButton(
            onPressed: widget.onOpenLoans,
            child: const Text('Open Loans & EMIs'),
          ),
        ],
      ]);

  List<Widget> _plan(List<Debt> debts) {
    final extra = _extraMinor;
    final now = planDebts(debts,
        order: _choices.order, rollOver: false); // EMIs alone
    final plans = {
      for (final o in DebtOrder.values)
        o: planDebts(debts, order: o, extraMinor: extra),
    };
    final plan = plans[_choices.order]!;
    final target = extraGoesTo(debts, _choices.order);
    final owed = debts.fold<int>(0, (s, d) => s + d.balanceMinor);
    final sooner = now.lastMonth == null || plan.lastMonth == null
        ? null
        : now.lastMonth! - plan.lastMonth!;
    final saved = now.finishes ? now.interestMinor - plan.interestMinor : null;

    return [
      _card(gradient: AppGradients.heroSoft, [
        Text(plan.finishes ? 'Debt-free by' : 'Debt-free date', style: _soft),
        Text(
          plan.finishes ? _when(plan.lastMonth!) : 'Not yet',
          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 32),
        ),
        Text(
          plan.finishes
              ? [
                  '${_money(owed)} owed on ${debts.length} '
                      '${debts.length == 1 ? 'loan' : 'loans'}',
                  if (sooner != null && sooner > 0)
                    '${_duration(sooner)} sooner than the EMIs alone',
                ].join(' · ')
              : 'With these payments some loans never end. Add an extra '
                  'amount below, or check their EMI.',
          style: _soft,
        ),
        if (saved != null && saved > 0) ...[
          const SizedBox(height: 10),
          Text('Interest saved: ${_money(saved)}',
              style: const TextStyle(
                  fontWeight: FontWeight.w800,
                  color: AppColors.positive,
                  fontSize: 16)),
        ],
      ]),
      const SizedBox(height: 14),
      _extraCard(target),
      const SizedBox(height: 14),
      _safetyCard(),
      const SizedBox(height: 14),
      _card([
        const _Title('Which loan first?'),
        const SizedBox(height: 10),
        SizedBox(
          width: double.infinity,
          child: SegmentedButton<DebtOrder>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(
                  value: DebtOrder.highestInterest,
                  label: Text('Highest interest')),
              ButtonSegment(
                  value: DebtOrder.smallestLoan, label: Text('Smallest loan')),
            ],
            selected: {_choices.order},
            onSelectionChanged: (v) {
              setState(() => _choices.order = v.first);
              _choices.save();
            },
          ),
        ),
        const SizedBox(height: 10),
        Text(
          _choices.order == DebtOrder.highestInterest
              ? 'Costs the least interest.'
              : 'The first loan is gone soonest, which keeps you going.',
          style: _soft,
        ),
        if (debts.where((d) => d.takesExtra).length > 1) ...[
          const SizedBox(height: 10),
          _compare('Highest interest', plans[DebtOrder.highestInterest]!),
          _compare('Smallest loan', plans[DebtOrder.smallestLoan]!),
        ],
      ]),
      const SizedBox(height: 14),
      _card([
        const _Title('The order'),
        const SizedBox(height: 4),
        const Text(
          'Keep paying every EMI. When a loan ends, its EMI goes to the next '
          'one.',
          style: _soft,
        ),
        const SizedBox(height: 8),
        for (var i = 0; i < plan.order.length; i++)
          _row(i + 1, plan.order[i], plan.paidOffIn[plan.order[i].id],
              target?.id == plan.order[i].id),
      ]),
    ];
  }

  Widget _compare(String label, DebtPlan plan) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          children: [
            Expanded(child: Text(label, style: const TextStyle(fontSize: 13))),
            Text(
              plan.finishes
                  ? '${_when(plan.lastMonth!)} · ${_money(plan.interestMinor)} '
                      'interest'
                  : 'Never ends',
              style:
                  const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
            ),
          ],
        ),
      );

  Widget _row(int number, Debt d, int? ends, bool now) => Container(
        margin: const EdgeInsets.only(top: 8),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: now ? const Color(0xFFF3EEFF) : null,
          border: Border.all(
              color: now ? AppColors.violet : AppColors.outline),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          children: [
            Text('$number',
                style: const TextStyle(
                    fontWeight: FontWeight.w800, fontSize: 16)),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(d.name,
                      style: const TextStyle(fontWeight: FontWeight.w700)),
                  Text(
                    [
                      _money(d.balanceMinor),
                      d.rateBps == 0
                          ? 'no interest'
                          : '${(d.rateBps / 100).toStringAsFixed(2)}%',
                      if (d.emiMinor > 0) '${_money(d.emiMinor)} a month',
                    ].join(' · '),
                    style: _soft,
                  ),
                  if (now)
                    const Text('Pay the extra here now',
                        style: TextStyle(
                            color: AppColors.violet,
                            fontWeight: FontWeight.w700,
                            fontSize: 13)),
                  if (!d.takesExtra)
                    const Text(
                        'Runs out by itself: closing a card EMI early usually '
                        'has a charge.',
                        style: _soft),
                  if (d.growing)
                    const Text(
                        'What is paid does not cover the interest.',
                        style: TextStyle(
                            color: AppColors.negative, fontSize: 13)),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Text(ends == null ? 'No end' : _when(ends),
                style: const TextStyle(fontWeight: FontWeight.w700)),
          ],
        ),
      );

  Widget _extraCard(Debt? target) {
    final safe = _safe?.monthlyMinor;
    return _card([
      const _Title('Extra each month'),
      const SizedBox(height: 8),
      TextField(
        controller: _extra,
        keyboardType: TextInputType.number,
        style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800),
        decoration: InputDecoration(
          hintText: '0',
          prefixText: currencySymbol(widget.currency),
        ),
        onChanged: (text) => _setExtra(
            text.trim().isEmpty ? 0 : parseMinorUnits(text.trim()) ?? 0,
            write: false),
      ),
      const SizedBox(height: 10),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final add in const [100000, 200000, 500000])
            ActionChip(
              label: Text('+${_money(add)}'),
              onPressed: () => _setExtra(_extraMinor + add),
            ),
          if (safe != null && safe != _extraMinor)
            ActionChip(
              label: Text('Safe amount ${_money(safe)}'),
              onPressed: () => _setExtra(null),
            ),
        ],
      ),
      if (target != null && _extraMinor > 0) ...[
        const SizedBox(height: 10),
        Text('Goes to ${target.name}, besides its EMI.', style: _soft),
      ],
      if (safe != null && _extraMinor > safe) ...[
        const SizedBox(height: 6),
        Text(
          'That is more than your entries show is safe (${_money(safe)}).',
          style: const TextStyle(color: AppColors.negative, fontSize: 13),
        ),
      ],
    ]);
  }

  Widget _safetyCard() {
    final safe = _safe;
    return _card([
      const _Title('Safety money first'),
      const SizedBox(height: 10),
      SizedBox(
        width: double.infinity,
        child: SegmentedButton<int>(
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(value: 3, label: Text('3 months')),
            ButtonSegment(value: 6, label: Text('6 months')),
          ],
          selected: {_choices.safetyMonths},
          onSelectionChanged: (v) {
            setState(() {
              _choices.safetyMonths = v.first;
              if (_choices.extraMinor == null) _showExtra();
            });
            _choices.save();
          },
        ),
      ),
      const SizedBox(height: 10),
      if (safe == null)
        const Text(
          'Once there is one full month with income in the app, this shows how '
          'much extra is safe to pay.',
          style: _soft,
        )
      else ...[
        Text(
          '${_money(safe.haveMinor)} of ${_money(safe.targetMinor)}',
          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 18),
        ),
        const SizedBox(height: 6),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            minHeight: 8,
            value: safe.targetMinor <= 0
                ? 1
                : (safe.haveMinor / safe.targetMinor).clamp(0.0, 1.0),
            backgroundColor: AppColors.outline,
            color: AppColors.positive,
          ),
        ),
        const SizedBox(height: 8),
        Text(_safetyWords(safe), style: _soft),
        const SizedBox(height: 6),
        const Text(
          'Counts bank, cash and wallets, less card bills. Money kept there '
          'for a goal is included. Your needs are the average of the last full '
          'months.',
          style: TextStyle(color: AppColors.inkSoft, fontSize: 12),
        ),
      ],
    ]);
  }

  String _safetyWords(SafeExtra safe) {
    if (safe.surplusMinor <= 0) {
      return 'In an average month nothing is left over, so there is no safe '
          'extra yet. The 50-30-20 page shows where the money goes.';
    }
    final left = 'About ${_money(safe.surplusMinor)} is left over in an '
        'average month. ';
    if (safe.safetyFull) {
      return '${left}Your safety money is full, so '
          '${_money(safe.monthlyMinor)} can go to a loan'
          '${safe.onceMinor > 0 ? ', and up to ${_money(safe.onceMinor)} once, now' : ''}.';
    }
    if (safe.monthlyMinor > 0) {
      return '${left}Half to safety money and half, '
          '${_money(safe.monthlyMinor)}, to a loan.';
    }
    return '${left}Keep all of it until you have at least one month of needs '
        'in hand.';
  }

  Widget _cardsCard() => _card([
        const _Title('Credit cards'),
        const SizedBox(height: 4),
        const Text(
          'A card you pay in full every month is not a loan. Turn it on only if '
          'part of the bill is left unpaid.',
          style: _soft,
        ),
        for (final a in _cards) _cardRow(a),
      ]);

  Widget _cardRow(Map<String, dynamic> a) {
    final id = a['id'].toString();
    final rate = _choices.cardRates[id];
    return Row(
      children: [
        Expanded(
          child: InkWell(
            onTap: rate == null ? null : () => _askRate(id, rate),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(a['name']?.toString() ?? 'Card',
                      style: const TextStyle(fontWeight: FontWeight.w700)),
                  Text(
                    '${_money(creditCardOutstandingMinor(_balance(a)))} owed'
                    '${rate == null ? '' : ' · ${(rate / 100).toStringAsFixed(1)}% a year, tap to change'}',
                    style: _soft,
                  ),
                ],
              ),
            ),
          ),
        ),
        Switch(
          value: rate != null,
          onChanged: (on) {
            setState(() {
              if (on) {
                _choices.cardRates[id] = _usualCardRateBps;
              } else {
                _choices.cardRates.remove(id);
              }
              if (_choices.extraMinor == null) _showExtra();
            });
            _choices.save();
          },
        ),
      ],
    );
  }

  Future<void> _askRate(String id, int now) async {
    final field = TextEditingController(text: (now / 100).toString());
    final typed = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Card interest a year'),
        content: TextField(
          controller: field,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(
            suffixText: '%',
            helperText: 'It is on your card statement. 3.5% a month is 42.',
            helperMaxLines: 2,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(field.text),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    final rate = typed == null || typed.trim().isEmpty
        ? null
        : parseRateBps(typed);
    if (rate == null || !mounted) return;
    setState(() => _choices.cardRates[id] = rate);
    await _choices.save();
  }

  String _duration(int months) {
    final years = months ~/ 12;
    final rest = months % 12;
    return [
      if (years > 0) '$years ${years == 1 ? 'year' : 'years'}',
      if (rest > 0) '$rest ${rest == 1 ? 'month' : 'months'}',
    ].join(' ');
  }
}

class _Title extends StatelessWidget {
  const _Title(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Text(text,
      style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16));
}
