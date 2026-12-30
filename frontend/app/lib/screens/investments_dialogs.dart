// The forms and other smaller pieces of investments_screen.dart.

part of 'investments_screen.dart';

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
    this.moneyInNow = false,
    this.addSip = false,
  });

  /// After saving, open Put money in (new money from an account today).
  final bool moneyInNow;

  /// After saving, open Add SIP.
  final bool addSip;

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
      moneyInNow: _moneyInNow,
      addSip: _addSipAfter && !_fixedRate,
    ));
  }

  bool _moneyInNow = false;
  bool _addSipAfter = false;

  bool get _fixedRate =>
      _type == 'fixed_deposit' || _type == 'recurring_deposit';

  Widget _label(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Text(text,
            style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: AppColors.inkSoft)),
      );

  Widget _box(String label, TextEditingController c,
          {bool number = false, String? hint, String? helper, int? maxLength}) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _label(label),
          TextField(
            controller: c,
            maxLength: maxLength,
            textCapitalization:
                number ? TextCapitalization.none : TextCapitalization.words,
            keyboardType: number
                ? const TextInputType.numberWithOptions(decimal: true)
                : TextInputType.text,
            decoration: InputDecoration(
              hintText: hint,
              helperText: helper,
              helperMaxLines: 2,
              counterText: '',
              prefixIcon: number ? moneyPrefix(_currency) : null,
              prefixIconConstraints: moneyPrefixConstraints,
            ),
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
          ),
        ],
      );

  Widget _toggle(String title, String subtitle, bool value,
          ValueChanged<bool> onChanged) =>
      Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    style: const TextStyle(
                        fontWeight: FontWeight.w700, fontSize: 14.5)),
                Text(subtitle,
                    style: const TextStyle(
                        color: AppColors.inkSoft, fontSize: 12.5)),
              ],
            ),
          ),
          Switch(value: value, onChanged: onChanged),
        ],
      );

  Widget _dateBox(String label, DateTime value, ValueChanged<DateTime> set) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _label(label),
          InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: () async {
              final picked = await _pickDate(context, value);
              if (picked != null) setState(() => set(picked));
            },
            child: InputDecorator(
              decoration: const InputDecoration(
                  suffixIcon: Icon(Icons.event_outlined, size: 18)),
              child: Text(DateFormat('MMM yyyy').format(value)),
            ),
          ),
        ],
      );

  @override
  Widget build(BuildContext context) {
    final currencies = <String>{
      for (final a in widget.accounts) a['currency_code']?.toString() ?? 'INR',
      'INR',
    }.toList()
      ..sort();
    final phone = MediaQuery.sizeOf(context).width < 600;
    const gap = SizedBox(height: 14);

    final body = Column(
      children: [
        FormPageHeader(title: 'New investment', onSave: _save),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _label('Type'),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final t in assetTypes)
                      ChoiceChip(
                        label: Text(assetTypeLabel(t)),
                        selected: _type == t,
                        showCheckmark: false,
                        selectedColor: AppColors.violet,
                        labelStyle: TextStyle(
                            color:
                                _type == t ? Colors.white : AppColors.ink,
                            fontWeight: FontWeight.w600),
                        onSelected: (_) => setState(() => _type = t),
                      ),
                  ],
                ),
                gap,
                _box('Name', _name,
                    hint: 'e.g. Parag Parikh Flexi Cap', maxLength: 80),
                gap,
                _box('Broker, bank or fund house (optional)', _institution,
                    hint: 'e.g. Zerodha', maxLength: 100),
                if (currencies.length > 1) ...[
                  gap,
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
                ],
                gap,
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                        child: _box('Put in so far', _invested,
                            number: true, hint: '0')),
                    const SizedBox(width: 10),
                    Expanded(
                        child: _box('Worth now', _value,
                            number: true,
                            hint: '0',
                            helper: 'Leave empty if unsure')),
                  ],
                ),
                gap,
                Row(
                  children: [
                    Expanded(
                        child: _dateBox('Investing since', _since,
                            (d) => _since = d)),
                    const SizedBox(width: 10),
                    Expanded(
                        child: _dateBox('Worth as of', _valueDate,
                            (d) => _valueDate = d)),
                  ],
                ),
                gap,
                _toggle(
                    'Paid from an account today',
                    'Next, record new money moving in from a bank',
                    _moneyInNow,
                    (v) => setState(() => _moneyInNow = v)),
                const SizedBox(height: 6),
                if (_fixedRate)
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF7F3FF),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: const Text(
                      'An FD or RD grows at its rate: after saving, open it '
                      'and choose Edit to set the rate and maturity date.',
                      style: TextStyle(fontSize: 13, height: 1.45),
                    ),
                  )
                else
                  _toggle(
                      'Add a SIP',
                      'Next, set the monthly amount, day, bank and step-up',
                      _addSipAfter,
                      (v) => setState(() => _addSipAfter = v)),
                gap,
                _box('Notes (optional)', _notes, maxLength: 500),
                if (_error != null) ...[
                  const SizedBox(height: 10),
                  Text(_error!,
                      style: const TextStyle(color: AppColors.negative)),
                ],
              ],
            ),
          ),
        ),
      ],
    );
    if (phone) {
      return Dialog.fullscreen(
          backgroundColor: AppColors.background, child: body);
    }
    return Dialog(
      backgroundColor: AppColors.background,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560, maxHeight: 820),
        child: body,
      ),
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
    this.transfers = const [],
  });

  final _Holding holding;
  final bool canEdit;
  final List<RecurringTransaction> sips;
  final String Function(String id) accountName;

  /// Money moved in (positive) and out (negative), for the history.
  final List<HoldingTransfer> transfers;

  String _ordinal(int day) {
    if (day >= 11 && day <= 13) return '${day}th';
    return switch (day % 10) {
      1 => '${day}st',
      2 => '${day}nd',
      3 => '${day}rd',
      _ => '${day}th',
    };
  }

  Widget _card({required Widget child}) => SoftCard(
        padding: const EdgeInsets.all(16),
        child: child,
      );

  Widget _badge(String text, Color fg, Color bg) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(
            color: bg, borderRadius: BorderRadius.circular(8)),
        child: Text(text,
            style: TextStyle(
                fontSize: 12, fontWeight: FontWeight.w700, color: fg)),
      );

  Widget _sipsCard(BuildContext context) {
    final currency = holding.currency;
    void pop(_DetailAction a, String id) =>
        Navigator.of(context).pop(_DetailsOutcome(a, null, id));
    Widget small(String label, VoidCallback onTap, {Color? color}) =>
        OutlinedButton(
          onPressed: onTap,
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(0, 40),
            tapTargetSize: MaterialTapTargetSize.padded,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            foregroundColor: color ?? AppColors.ink,
            side: BorderSide(color: AppColors.outline.withValues(alpha: 0.9)),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12)),
          ),
          child: Text(label, style: const TextStyle(fontSize: 12.5)),
        );
    return _card(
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
                'No SIP yet. Add one to invest a fixed amount every month '
                'from your bank.',
                style: TextStyle(color: AppColors.inkSoft, fontSize: 12.5)),
          for (final sip in sips)
            Container(
              margin: const EdgeInsets.only(top: 10),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                border: Border.all(color: AppColors.outline),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Text(
                            '${_money(sip.amountMinor, currency)} every month '
                            'on the ${_ordinal(sip.nextDueDate.day)}',
                            style:
                                const TextStyle(fontWeight: FontWeight.w700)),
                      ),
                      sip.isActive
                          ? _badge('Active', const Color(0xFF15803D),
                              const Color(0xFFDCFCE7))
                          : _badge('Paused', const Color(0xFF92400E),
                              const Color(0xFFFEF3C7)),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    [
                      'From ${accountName(sip.accountId)}',
                      'since ${DateFormat('d MMM yyyy').format(sip.startDate)}',
                      if (sip.stepUpBps != null)
                        'goes up ${(sip.stepUpBps! / 100).toStringAsFixed(sip.stepUpBps! % 100 == 0 ? 0 : 1)}% every '
                            '${DateFormat('MMMM').format(sip.stepUpFrom ?? sip.startDate)}',
                      if (sip.stepUpMinor != null)
                        'goes up ${_money(sip.stepUpMinor!, currency)} every '
                            '${DateFormat('MMMM').format(sip.stepUpFrom ?? sip.startDate)}',
                    ].join(' · '),
                    style: const TextStyle(
                        color: AppColors.inkSoft, fontSize: 12.5),
                  ),
                  if (canEdit) ...[
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        small(
                            sip.isActive ? 'Pause' : 'Resume',
                            () => pop(
                                sip.isActive
                                    ? _DetailAction.pauseSip
                                    : _DetailAction.resumeSip,
                                sip.id)),
                        small('Change amount',
                            () => pop(_DetailAction.changeSip, sip.id)),
                        small('Stop', () => pop(_DetailAction.stopSip, sip.id),
                            color: AppColors.negative),
                      ],
                    ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// The next four SIP payments, with a step-up marked where it happens.
  Widget _comingUpCard() {
    final coming = upcomingSipPayments(sips);
    if (coming.isEmpty) return const SizedBox.shrink();
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Coming up',
              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
          const SizedBox(height: 4),
          for (final (i, p) in coming.indexed)
            Container(
              padding: const EdgeInsets.symmetric(vertical: 9),
              decoration: BoxDecoration(
                border: i == coming.length - 1
                    ? null
                    : const Border(
                        bottom: BorderSide(color: AppColors.outline)),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text.rich(TextSpan(
                      style: const TextStyle(fontSize: 13.5),
                      children: [
                        TextSpan(
                            text: DateFormat('d MMM yyyy').format(p.date)),
                        TextSpan(
                          text: p.steppedUp
                              ? ' · step-up'
                              : ' · ${accountName(p.fromAccountId)}',
                          style: TextStyle(
                              color: p.steppedUp
                                  ? AppColors.violet
                                  : AppColors.inkSoft),
                        ),
                      ],
                    )),
                  ),
                  Text(_money(p.amountMinor, holding.currency),
                      style: const TextStyle(fontWeight: FontWeight.w700)),
                ],
              ),
            ),
          const SizedBox(height: 6),
          const Text(
            'Posted on the day from the bank. If the bank is short that '
            'month, it is skipped and you are told.',
            style: TextStyle(color: AppColors.inkSoft, fontSize: 12),
          ),
        ],
      ),
    );
  }

  /// Values typed in and money moved, newest first.
  Widget _historyCard(BuildContext context) {
    final h = holding;
    final openingMinor =
        (h.account['opening_balance_minor'] as num?)?.toInt() ?? 0;
    final openingDate = DateTime.tryParse(
        h.details?['opening_date']?.toString() ??
            h.account['created_at']?.toString() ??
            '');
    final rows = <(DateTime, String, int, Color, DateTime?)>[
      if (openingMinor > 0 && openingDate != null)
        (openingDate, 'Already in when added', openingMinor,
            AppColors.positive, null),
      for (final v in h.history)
        (v.date, 'Value updated', v.valueMinor, AppColors.ink, v.date),
      for (final t in transfers)
        (
          t.date,
          t.amountMinor >= 0 ? 'Put in' : 'Taken out',
          t.amountMinor,
          t.amountMinor >= 0 ? AppColors.positive : AppColors.negative,
          null,
        ),
    ]..sort((a, b) => b.$1.compareTo(a.$1));
    final shown = rows.take(15).toList();
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('History',
              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
          const SizedBox(height: 4),
          if (shown.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Text('Nothing yet.',
                  style: TextStyle(color: AppColors.inkSoft, fontSize: 13)),
            ),
          for (final (i, (date, label, amount, color, valueDate))
              in shown.indexed)
            Container(
              padding: const EdgeInsets.symmetric(vertical: 4),
              decoration: BoxDecoration(
                border: i == shown.length - 1
                    ? null
                    : const Border(
                        bottom: BorderSide(color: AppColors.outline)),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                        '${DateFormat('d MMM yyyy').format(date)} · $label',
                        style: const TextStyle(fontSize: 13.5)),
                  ),
                  Text(
                      label == 'Value updated'
                          ? _money(amount, h.currency)
                          : _signedMoney(amount, h.currency),
                      style: TextStyle(
                          fontWeight: FontWeight.w700, color: color)),
                  if (canEdit && valueDate != null)
                    IconButton(
                      tooltip: 'Remove this value',
                      constraints:
                          const BoxConstraints(minWidth: 40, minHeight: 40),
                      icon: const Icon(Icons.delete_outline, size: 18),
                      onPressed: () => Navigator.of(context).pop(
                          _DetailsOutcome(
                              _DetailAction.deleteValue, valueDate)),
                    )
                  else
                    const SizedBox(width: 12, height: 40),
                ],
              ),
            ),
        ],
      ),
    );
  }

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
    final valueDate = s.valueDate;
    Widget figure(String label, String value, {Color? color}) => Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label,
                  style:
                      const TextStyle(color: AppColors.inkSoft, fontSize: 12)),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(value,
                    style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 15.5,
                        color: color ?? AppColors.ink)),
              ),
            ],
          ),
        );

    return GradientBackdrop(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          title: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(h.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 18, fontWeight: FontWeight.w700)),
              Text(
                [
                  assetTypeLabel(h.assetType),
                  if (h.institution != null) h.institution!,
                ].join(' · '),
                style: const TextStyle(color: AppColors.inkSoft, fontSize: 12.5),
              ),
            ],
          ),
          actions: [
            if (canEdit)
              PopupMenuButton<_DetailAction>(
                tooltip: 'More',
                icon: const Icon(Icons.more_vert),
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
        bottomNavigationBar: canEdit && !h.isClosed && h.rateBps == null
            ? SafeArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                  child: SizedBox(
                    height: 50,
                    child: FilledButton(
                      onPressed: () => act(_DetailAction.update),
                      child: const Text('Update value'),
                    ),
                  ),
                ),
              )
            : null,
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
              children: [
                Container(
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    gradient: AppGradients.heroSoft,
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(
                      color: AppColors.outline.withValues(alpha: 0.9),
                    ),
                    boxShadow: appCardShadow,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                          h.rateBps != null
                              ? 'Worth now · worked out from the rate'
                              : valueDate == null
                                  ? 'Worth now · no value yet, so what you put in'
                                  : 'Worth now · updated ${DateFormat('d MMM').format(valueDate)}',
                          style: const TextStyle(
                              color: AppColors.inkSoft, fontSize: 13)),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(_money(s.currentMinor, h.currency),
                            style: const TextStyle(
                              fontSize: 30,
                              fontWeight: FontWeight.w800,
                              fontFeatures: [FontFeature.tabularFigures()],
                            )),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          figure('Put in',
                              _money(s.netInvestedMinor, h.currency)),
                          figure(
                              'Gain',
                              gain == null
                                  ? '—'
                                  : _signedMoney(gain, h.currency),
                              color: gain == null ? null : _gainColor(gain)),
                          figure('Yearly return',
                              s.xirr == null ? '—' : percentLabel(s.xirr!),
                              color: s.xirr == null
                                  ? null
                                  : _gainColor((s.xirr! * 1000).round())),
                        ],
                      ),
                      if (s.withdrawnMinor > 0) ...[
                        const SizedBox(height: 6),
                        Text(
                            'Taken out so far: ${_money(s.withdrawnMinor, h.currency)}',
                            style: const TextStyle(
                                color: AppColors.inkSoft, fontSize: 12)),
                      ],
                    ],
                  ),
                ),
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
                if (s.xirr == null && s.hasValue) ...[
                  const SizedBox(height: 8),
                  const Text(
                    'Yearly return needs money put in at least a month before '
                    'the value date.',
                    style: TextStyle(color: AppColors.inkSoft, fontSize: 12),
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
                const SizedBox(height: 14),
                _sipsCard(context),
                if (sips.any((r) => r.isActive)) ...[
                  const SizedBox(height: 14),
                  _comingUpCard(),
                ],
                const SizedBox(height: 14),
                _historyCard(context),
              ],
            ),
          ),
        ),
      ),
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
    _day.dispose();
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

  /// The day of the month the SIP is taken; changing it moves the first
  /// SIP to the next such day.
  late final _day = TextEditingController(text: '${_start.day}');

  void _setDay(String text) {
    final day = int.tryParse(text.trim());
    if (day == null || day < 1 || day > 28) {
      setState(() => _error = 'Pick a day from 1 to 28, so it falls in '
          'every month.');
      return;
    }
    final now = DateTime.now();
    final thisMonth = DateTime(now.year, now.month, day);
    setState(() {
      _error = null;
      _start = thisMonth.isAfter(DateTime(now.year, now.month, now.day))
          ? thisMonth
          : DateTime(now.year, now.month + 1, day);
    });
  }

  String _accountLabel(Map<String, dynamic> a) {
    final name = a['name']?.toString() ?? 'Account';
    final balance = (a['current_balance_minor'] as num?)?.toInt();
    return balance == null ? name : '$name · ${_money(balance, widget.currency)}';
  }

  /// "Each January: ₹10,000 → ₹11,000 → ₹12,100 …"
  String? get _stepPreview {
    final base = _amountMinor;
    if (!_stepUp || base == null) return null;
    final fixed = parseMinorUnits(_stepAmount.text.trim());
    if (_stepBps == null && (fixed == null || fixed <= 0)) return null;
    final amounts = <int>[base];
    for (var i = 0; i < 2; i++) {
      final last = amounts.last;
      amounts.add(_stepBps != null
          ? last + (last * _stepBps! + 5000) ~/ 10000
          : last + fixed!);
    }
    return 'Each ${DateFormat('MMMM').format(_start)}: '
        '${amounts.map((m) => _money(m, widget.currency)).join(' → ')} …';
  }

  @override
  Widget build(BuildContext context) {
    final five = _fiveYears;
    final fromName = widget.accounts
            .where((a) => a['id'].toString() == _from)
            .firstOrNull?['name']
            ?.toString() ??
        'the bank';
    const label = TextStyle(
        color: AppColors.inkSoft, fontSize: 12.5, fontWeight: FontWeight.w600);
    Widget labelled(String text, Widget field) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(text, style: label),
            const SizedBox(height: 6),
            field,
          ],
        );
    Widget stepButton(String text, bool selected, VoidCallback onTap) =>
        Expanded(
          child: SizedBox(
            height: 38,
            child: selected
                ? FilledButton(
                    onPressed: onTap,
                    style: FilledButton.styleFrom(
                        padding: EdgeInsets.zero,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10))),
                    child: Text(text,
                        style: const TextStyle(fontWeight: FontWeight.w700)),
                  )
                : OutlinedButton(
                    onPressed: onTap,
                    style: OutlinedButton.styleFrom(
                        padding: EdgeInsets.zero,
                        foregroundColor: AppColors.ink,
                        side: const BorderSide(color: AppColors.outline),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10))),
                    child: Text(text),
                  ),
          ),
        );

    return Padding(
      padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('Add SIP',
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
            Text('Into ${widget.fundName}',
                style:
                    const TextStyle(color: AppColors.inkSoft, fontSize: 13.5)),
            const SizedBox(height: 16),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  flex: 13,
                  child: labelled(
                    'Amount every month',
                    TextField(
                      controller: _amount,
                      autofocus: true,
                      keyboardType: const TextInputType.numberWithOptions(
                          decimal: true),
                      decoration: InputDecoration(
                        prefixText:
                            '${currencySymbol(widget.currency).trim()} ',
                      ),
                      onChanged: (_) => setState(() => _error = null),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  flex: 8,
                  child: labelled(
                    'On day',
                    TextField(
                      controller: _day,
                      keyboardType: TextInputType.number,
                      maxLength: 2,
                      decoration: const InputDecoration(counterText: ''),
                      onChanged: _setDay,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            labelled(
              'Paid from',
              widget.accounts.isEmpty
                  ? const Text('Add a bank account to pay the SIP from first.',
                      style: TextStyle(color: AppColors.negative))
                  : DropdownButtonFormField<String>(
                      initialValue: _from,
                      isExpanded: true,
                      items: [
                        for (final a in widget.accounts)
                          DropdownMenuItem(
                            value: a['id'].toString(),
                            child: Text(_accountLabel(a),
                                overflow: TextOverflow.ellipsis),
                          ),
                      ],
                      onChanged: (v) => setState(() => _from = v),
                    ),
            ),
            const SizedBox(height: 12),
            labelled(
              'First SIP on',
              InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: () async {
                  final now = DateTime.now();
                  final picked = await showDatePicker(
                    context: context,
                    initialDate: _start,
                    firstDate: DateTime(now.year - 1),
                    lastDate: DateTime(now.year + 2),
                    helpText: 'First SIP on',
                  );
                  if (picked == null) return;
                  setState(() {
                    // Kept to the 28th so it falls in every month.
                    _start = DateTime(picked.year, picked.month,
                        picked.day > 28 ? 28 : picked.day);
                    _day.text = '${_start.day}';
                    _error = null;
                  });
                },
                child: InputDecorator(
                  decoration: const InputDecoration(
                      suffixIcon: Icon(Icons.event_outlined)),
                  child: Text(DateFormat('d MMM yyyy').format(_start),
                      style: const TextStyle(fontSize: 15)),
                ),
              ),
            ),
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                border: Border.all(color: AppColors.outline),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Step up every year',
                                style: TextStyle(
                                    fontWeight: FontWeight.w800,
                                    fontSize: 15)),
                            Text('Raise the SIP each year',
                                style: TextStyle(
                                    color: AppColors.inkSoft,
                                    fontSize: 12.5)),
                          ],
                        ),
                      ),
                      Switch(
                        value: _stepUp,
                        onChanged: (v) => setState(() => _stepUp = v),
                      ),
                    ],
                  ),
                  if (_stepUp) ...[
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        stepButton('10%', _stepBps == 1000,
                            () => setState(() => _stepBps = 1000)),
                        const SizedBox(width: 6),
                        stepButton('5%', _stepBps == 500,
                            () => setState(() => _stepBps = 500)),
                        const SizedBox(width: 6),
                        stepButton('15%', _stepBps == 1500,
                            () => setState(() => _stepBps = 1500)),
                        const SizedBox(width: 6),
                        stepButton('₹ amount', _stepBps == null,
                            () => setState(() => _stepBps = null)),
                      ],
                    ),
                    if (_stepBps == null) ...[
                      const SizedBox(height: 10),
                      TextField(
                        controller: _stepAmount,
                        keyboardType: const TextInputType.numberWithOptions(
                            decimal: true),
                        decoration: InputDecoration(
                          labelText: 'Goes up by, each year',
                          prefixText:
                              '${currencySymbol(widget.currency).trim()} ',
                        ),
                        onChanged: (_) => setState(() => _error = null),
                      ),
                    ],
                    if (_stepPreview != null) ...[
                      const SizedBox(height: 8),
                      Text(_stepPreview!,
                          style: const TextStyle(
                              color: AppColors.inkSoft, fontSize: 12.5)),
                    ],
                  ],
                ],
              ),
            ),
            if (five != null) ...[
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFF7F3FF),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Text.rich(
                  TextSpan(
                    style: const TextStyle(fontSize: 13.5, height: 1.4),
                    children: [
                      const TextSpan(text: 'In 5 years you will have put in about '),
                      TextSpan(
                          text: _money(five, widget.currency),
                          style: const TextStyle(fontWeight: FontWeight.w800)),
                      TextSpan(
                          text: '. It is posted automatically on the '
                              '${ordinal(_start.day)}; if $fromName is short '
                              'that month, it is skipped and you are told.'),
                    ],
                  ),
                ),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(_error!, style: const TextStyle(color: AppColors.negative)),
            ],
            const SizedBox(height: 16),
            SizedBox(
              height: 50,
              child: FilledButton(
                onPressed: widget.accounts.isEmpty ? null : _save,
                style: FilledButton.styleFrom(
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16))),
                child: const Text('Start SIP',
                    style:
                        TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
