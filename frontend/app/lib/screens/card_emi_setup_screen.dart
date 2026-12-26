import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../models/card_emi.dart';
import '../models/loan.dart' show parseRateBps;
import '../models/money_format.dart';
import '../services/loan_service.dart';
import '../theme/app_theme.dart';

/// Adds credit card EMIs from the bank's own table, pasted as text. Several
/// can be pasted together, each for its own card. Pops with the number added.
class CardEmiSetupScreen extends StatefulWidget {
  const CardEmiSetupScreen({
    super.key,
    required this.householdId,
    required this.accounts,
  });

  final String householdId;
  final List<Map<String, dynamic>> accounts;

  @override
  State<CardEmiSetupScreen> createState() => _CardEmiSetupScreenState();
}

class _Draft {
  _Draft(this.emi) : name = TextEditingController(text: emi.name);

  final BankEmi emi;
  final TextEditingController name;
  final gst = TextEditingController(text: '18');
  String? cardId;
  bool takeOffCard = false;

  void dispose() {
    name.dispose();
    gst.dispose();
  }
}

class _CardEmiSetupScreenState extends State<CardEmiSetupScreen> {
  final _text = TextEditingController();
  List<_Draft> _drafts = [];
  bool _saving = false;
  int _added = 0;

  List<Map<String, dynamic>> get _cards => [
        for (final a in widget.accounts)
          if (a['account_type'] == 'credit_card') a,
      ];

  @override
  void dispose() {
    _text.dispose();
    for (final d in _drafts) {
      d.dispose();
    }
    super.dispose();
  }

  void _say(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  String _currencyOf(_Draft draft) =>
      _cards
          .where((c) => c['id'].toString() == draft.cardId)
          .firstOrNull?['currency_code']
          ?.toString() ??
      'INR';

  String _money(int minor, String currency) =>
      moneyFormat(currency, decimalDigits: 2).format(minor / 100);

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text ?? '';
    if (text.trim().isEmpty) {
      _say('Nothing is copied. Copy the table on the bank\'s page first.');
      return;
    }
    _text.text = text;
    _read();
  }

  void _read() {
    final old = _drafts;
    setState(() {
      _drafts = [for (final emi in parseBankEmis(_text.text)) _Draft(emi)];
      if (_cards.length == 1) {
        for (final d in _drafts) {
          d.cardId = _cards.first['id'].toString();
        }
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final d in old) {
        d.dispose();
      }
    });
  }

  Future<void> _save() async {
    final ready = [
      for (final d in _drafts)
        if (d.emi.problem == null) d,
    ];
    for (final d in ready) {
      if (d.name.text.trim().isEmpty) {
        _say('Give each EMI a name.');
        return;
      }
      if (d.cardId == null) {
        _say('Choose the card for ${d.name.text.trim()}.');
        return;
      }
      if (parseRateBps(d.gst.text) == null) {
        _say('Enter the GST as a percentage, such as 18.');
        return;
      }
    }
    setState(() => _saving = true);
    try {
      for (final d in ready) {
        await LoanService().createCardEmi(
          householdId: widget.householdId,
          cardAccountId: d.cardId!,
          name: d.name.text.trim(),
          emi: d.emi,
          gstBps: parseRateBps(d.gst.text)!,
          takeOffCard: d.takeOffCard,
        );
        _added++;
        // Gone from the page, so that trying again cannot add it twice.
        if (mounted) setState(() => _drafts.remove(d));
      }
      if (mounted) Navigator.of(context).pop(_added);
    } catch (error) {
      _say('Could not add it: ${LoanService.describeError(error)}');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _line(String label, String value, {bool strong = false}) => Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Row(
          children: [
            Expanded(
                child: Text(label,
                    style: const TextStyle(
                        color: AppColors.inkSoft, fontSize: 13))),
            Text(value,
                style: TextStyle(
                    fontWeight: strong ? FontWeight.w800 : FontWeight.w600,
                    fontSize: 13.5)),
          ],
        ),
      );

  Widget _draftCard(_Draft draft) {
    final emi = draft.emi;
    final problem = emi.problem;
    if (problem != null) {
      return SoftCard(
        padding: const EdgeInsets.all(16),
        child: Text(
            '${emi.name.isEmpty ? 'This text' : emi.name}: $problem',
            style: const TextStyle(color: AppColors.negative)),
      );
    }
    final currency = _currencyOf(draft);
    final next = emi.next!;
    final gst = emiGstMinor(next.interestMinor, parseRateBps(draft.gst.text) ?? 0);
    return SoftCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: draft.name,
            maxLength: 80,
            decoration:
                const InputDecoration(labelText: 'Name', counterText: ''),
          ),
          const SizedBox(height: 10),
          DropdownButtonFormField<String>(
            initialValue: draft.cardId,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Credit card'),
            items: [
              for (final c in _cards)
                DropdownMenuItem(
                  value: c['id'].toString(),
                  child: Text(c['name']?.toString() ?? 'Card',
                      overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: (v) => setState(() => draft.cardId = v),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: draft.gst,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(
                labelText: 'GST on interest', suffixText: '%'),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 10),
          _line('Billed so far', '${emi.billedCount} of ${emi.months.length}'),
          _line('Still owed (principal)', _money(emi.leftMinor, currency)),
          _line('Interest rate',
              '${(emi.annualRateBps / 100).toStringAsFixed(2)}% a year'),
          const Divider(height: 20),
          Text('Next, on ${DateFormat('d MMM yyyy').format(next.date)}',
              style: const TextStyle(fontWeight: FontWeight.w700)),
          _line('Principal', _money(next.principalMinor, currency)),
          _line('Interest', _money(next.interestMinor, currency)),
          _line('GST', _money(gst, currency)),
          _line('Added to the card',
              _money(next.principalMinor + next.interestMinor + gst, currency),
              strong: true),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: Text(
                  draft.takeOffCard
                      ? '${_money(emi.leftMinor, currency)} moves from the '
                          'card to this EMI, so it is not owed twice.'
                      : 'Is the full purchase still in this card\'s balance in '
                          'the app? Then turn this on.',
                  style: const TextStyle(
                      color: AppColors.inkSoft, fontSize: 12.5),
                ),
              ),
              Switch(
                value: draft.takeOffCard,
                onChanged: (v) => setState(() => draft.takeOffCard = v),
              ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final usable = _drafts.where((d) => d.emi.problem == null).length;
    return PopScope<int>(
      canPop: _added == 0 && !_saving,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_saving) Navigator.of(context).pop(_added);
      },
      child: GradientBackdrop(
        child: Scaffold(
          backgroundColor: Colors.transparent,
          appBar: AppBar(
              backgroundColor: Colors.transparent,
              title: const Text('Add card EMI')),
          body: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 680),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 40),
                children: [
                  if (_cards.isEmpty)
                    const Text('Add the credit card under Accounts first.')
                  else ...[
                    const Text(
                      'On your bank\'s website, open the EMI details, select '
                      'the whole table and copy it. You can paste more than '
                      'one EMI.',
                      style: TextStyle(color: AppColors.inkSoft, fontSize: 13),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _text,
                      minLines: 3,
                      maxLines: 6,
                      decoration: const InputDecoration(
                          labelText: 'The bank\'s EMI table'),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: _saving ? null : _paste,
                            icon: const Icon(Icons.content_paste_rounded,
                                size: 18),
                            label: const Text('Paste'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: OutlinedButton(
                            onPressed: _saving ? null : _read,
                            child: const Text('Read table'),
                          ),
                        ),
                      ],
                    ),
                    for (final draft in _drafts) ...[
                      const SizedBox(height: 14),
                      KeyedSubtree(
                          key: ObjectKey(draft), child: _draftCard(draft)),
                    ],
                    if (usable > 0) ...[
                      const SizedBox(height: 14),
                      const Text(
                        'Months the bank shows as paid are taken as already in '
                        'the card\'s balance. You check the first new month '
                        'against the statement; later ones are added by '
                        'themselves.',
                        style:
                            TextStyle(color: AppColors.inkSoft, fontSize: 12.5),
                      ),
                      const SizedBox(height: 12),
                      SizedBox(
                        height: 50,
                        child: FilledButton(
                          onPressed: _saving ? null : _save,
                          child: Text(_saving
                              ? 'Adding…'
                              : usable == 1
                                  ? 'Add EMI'
                                  : 'Add $usable EMIs'),
                        ),
                      ),
                    ],
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
