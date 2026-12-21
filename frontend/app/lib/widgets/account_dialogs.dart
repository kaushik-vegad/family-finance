import '../models/money_format.dart';
import 'package:material_ui/material_ui.dart';
import '../theme/app_theme.dart';

class AccountInput {
  const AccountInput({
    required this.name,
    required this.type,
    required this.visibility,
    required this.currency,
    required this.openingBalanceMinor,
    required this.institutionName,
    required this.lastFour,
    required this.creditLimitMinor,
    required this.statementClosingDay,
    required this.paymentDueDay,
  });

  final String name, type, visibility, currency;
  final int openingBalanceMinor;
  final String? institutionName, lastFour;
  final int? creditLimitMinor, statementClosingDay, paymentDueDay;
}

class AccountDialog extends StatefulWidget {
  const AccountDialog({
    super.key,
    required this.workspaceType,
    this.currency = 'INR',
    this.initialType,
  });

  final String workspaceType;

  /// The kind chosen on the type picker ('bank', 'credit_card', ...).
  final String? initialType;

  /// The workspace's currency, chosen when it was created. Every account in
  /// a workspace uses it, so there is nothing to choose here.
  final String currency;

  @override
  State<AccountDialog> createState() => _AccountDialogState();
}

class _AccountDialogState extends State<AccountDialog> {
  final _name = TextEditingController();
  final _institution = TextEditingController();
  final _lastFour = TextEditingController();
  final _balance = TextEditingController();
  final _creditLimit = TextEditingController();

  String _type = 'bank';
  int _statementClosingDay = 1;
  int _paymentDueDay = 15;
  String _visibility = 'personal';
  String? _wallet;
  late final String _currency = widget.currency;
  String? _validationError;

  static const _types = [
    ('bank', 'Bank', Icons.account_balance_outlined),
    ('credit_card', 'Credit card', Icons.credit_card_outlined),
    ('cash', 'Cash', Icons.payments_outlined),
    ('wallet', 'Wallet', Icons.account_balance_wallet_outlined),
    ('other', 'Other', Icons.more_horiz_rounded),
  ];
  static const _wallets = ['Paytm', 'Amazon Pay', 'PhonePe', 'Mobikwik', 'Other'];

  @override
  void initState() {
    super.initState();
    if (widget.workspaceType == 'family') _visibility = 'shared';
    final initial = widget.initialType;
    if (initial != null && _types.any((t) => t.$1 == initial)) _type = initial;
  }

  @override
  void dispose() {
    _name.dispose();
    _institution.dispose();
    _lastFour.dispose();
    _balance.dispose();
    _creditLimit.dispose();
    super.dispose();
  }

  String get _title => switch (_type) {
        'bank' => 'New bank account',
        'credit_card' => 'New credit card',
        'cash' => 'New cash',
        'wallet' => 'New wallet',
        _ => 'New account',
      };

  void _saveAccount() {
    final name = _name.text.trim();
    final institution = _institution.text.trim();
    final lastFour = _lastFour.text.trim();
    final balanceText = _balance.text.trim().replaceAll(',', '');
    final amount = balanceText.isEmpty ? 0.0 : double.tryParse(balanceText);
    final creditLimit =
        double.tryParse(_creditLimit.text.trim().replaceAll(',', ''));

    String? fail;
    if (name.isEmpty) {
      fail = 'Give the account a name.';
    } else if (amount == null) {
      fail = _type == 'credit_card'
          ? 'Enter what is owed right now, or 0.'
          : 'Enter the balance as a number, or leave it empty for 0.';
    } else if (_type == 'credit_card' &&
        (creditLimit == null || creditLimit <= 0)) {
      fail = 'Enter the credit limit.';
    } else if (_type == 'credit_card' && amount < 0) {
      fail = 'Enter what is owed as a positive amount.';
    } else if (lastFour.isNotEmpty && !RegExp(r'^[0-9]{4}$').hasMatch(lastFour)) {
      fail = 'Last 4 digits must be exactly 4 numbers.';
    }
    if (fail != null) {
      setState(() => _validationError = fail);
      return;
    }

    // A card's "owed right now" is money owed, so its balance is negative.
    final balanceMinor = (amount! * 100).round();
    final opening = _type == 'credit_card' ? -balanceMinor : balanceMinor;
    final usesInstitution = _type != 'cash';
    Navigator.pop(
      context,
      AccountInput(
        name: name,
        type: _type,
        visibility: _visibility,
        currency: _currency,
        openingBalanceMinor: opening,
        institutionName: !usesInstitution
            ? null
            : _type == 'wallet'
                ? (_wallet == null || _wallet == 'Other' ? null : _wallet)
                : institution.isEmpty
                    ? null
                    : institution,
        lastFour: lastFour.isEmpty ? null : lastFour,
        creditLimitMinor:
            _type == 'credit_card' ? (creditLimit! * 100).round() : null,
        statementClosingDay:
            _type == 'credit_card' ? _statementClosingDay : null,
        paymentDueDay: _type == 'credit_card' ? _paymentDueDay : null,
      ),
    );
  }

  static String _ordinal(int day) {
    if (day >= 11 && day <= 13) return '${day}th';
    return switch (day % 10) {
      1 => '${day}st',
      2 => '${day}nd',
      3 => '${day}rd',
      _ => '${day}th',
    };
  }

  Widget _label(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Text(text,
            style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: AppColors.inkSoft)),
      );

  Widget _field(String label, TextEditingController controller,
          {String? hint,
          String? helper,
          bool number = false,
          bool signed = false,
          int? maxLength,
          bool words = false}) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _label(label),
          TextField(
            controller: controller,
            maxLength: maxLength,
            textCapitalization:
                words ? TextCapitalization.words : TextCapitalization.none,
            keyboardType: number
                ? TextInputType.numberWithOptions(decimal: true, signed: signed)
                : TextInputType.text,
            decoration: InputDecoration(
              hintText: hint,
              helperText: helper,
              helperMaxLines: 2,
              counterText: '',
              prefixText: number ? '${currencySymbol(_currency).trim()} ' : null,
            ),
            onChanged: (_) {
              if (_validationError != null) {
                setState(() => _validationError = null);
              }
            },
          ),
        ],
      );

  Widget _pair(Widget a, Widget b) => Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: a),
          const SizedBox(width: 10),
          Expanded(child: b),
        ],
      );

  Widget _dayPicker(String label, int value, ValueChanged<int> onChanged) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _label(label),
          DropdownButtonFormField<int>(
            initialValue: value,
            isExpanded: true,
            items: [
              for (var d = 1; d <= 31; d++)
                DropdownMenuItem(value: d, child: Text(_ordinal(d))),
            ],
            onChanged: (v) => onChanged(v ?? value),
          ),
        ],
      );

  Widget _chips(List<String> options, String? selected,
          ValueChanged<String> onPick) =>
      Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final o in options)
            ChoiceChip(
              label: Text(o),
              selected: selected == o,
              showCheckmark: false,
              selectedColor: AppColors.violet,
              labelStyle: TextStyle(
                  color: selected == o ? Colors.white : AppColors.ink,
                  fontWeight: FontWeight.w600),
              onSelected: (_) => onPick(o),
            ),
        ],
      );

  Widget _note(String text) => Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: const Color(0xFFF7F3FF),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Text(text, style: const TextStyle(fontSize: 13, height: 1.45)),
      );

  List<Widget> _fields() {
    const gap = SizedBox(height: 14);
    switch (_type) {
      case 'credit_card':
        return [
          _field('Name', _name, hint: 'e.g. Amazon Pay ICICI', words: true),
          gap,
          _pair(
            _field('Bank', _institution,
                hint: 'e.g. ICICI Bank', words: true, maxLength: 100),
            _field('Last 4 digits', _lastFour,
                hint: '4021', number: true, maxLength: 4),
          ),
          gap,
          _pair(
            _field('Credit limit', _creditLimit, hint: '1,00,000', number: true),
            _field('Owed right now', _balance,
                hint: '0', helper: 'Leave 0 if paid off', number: true),
          ),
          gap,
          _pair(
            _dayPicker('Bill closes on', _statementClosingDay,
                (v) => setState(() => _statementClosingDay = v)),
            _dayPicker('Pay by', _paymentDueDay,
                (v) => setState(() => _paymentDueDay = v)),
          ),
          gap,
          _note('Reminder 4 days before the due date. Card spends count in '
              'the month you spend; paying the bill is a transfer.'),
        ];
      case 'cash':
        return [
          _field('Name', _name, hint: 'e.g. Cash at home', words: true),
          gap,
          _field('Cash in hand now', _balance,
              hint: '0',
              helper: 'Count it once; later, Count cash fixes small gaps.',
              number: true),
          gap,
          _note('Money comes in from a bank page (Transfer → Cash '
              'withdrawal). Spending from it is Spent cash.'),
        ];
      case 'wallet':
        return [
          _label('Which wallet'),
          _chips(_wallets, _wallet, (w) {
            setState(() {
              _wallet = w;
              if (_name.text.trim().isEmpty ||
                  _wallets.any((x) => _name.text.trim() == '$x wallet')) {
                _name.text = w == 'Other' ? '' : '$w wallet';
              }
            });
          }),
          gap,
          _field('Name', _name, hint: 'e.g. Paytm wallet', words: true),
          gap,
          _field('Balance now', _balance,
              hint: '0', helper: 'Shown in the wallet app.', number: true),
          gap,
          _note('Top up from a bank is a transfer, not spending. Spending '
              'from the wallet counts as usual.'),
        ];
      case 'other':
        return [
          _field('Name', _name, hint: 'e.g. Office petty cash', words: true),
          gap,
          _field('What is it (optional)', _institution,
              hint: 'Gift card, prepaid card, deposit…', maxLength: 100),
          gap,
          _field('Balance now', _balance,
              hint: '0',
              helper: 'Negative if it is money you owe.',
              number: true,
              signed: true),
          gap,
          _note('For anything that holds money but is not a bank, card, '
              'cash, wallet, loan or investment.'),
        ];
      default:
        return [
          _field('Name', _name, hint: 'e.g. HDFC Savings', words: true),
          gap,
          _pair(
            _field('Bank', _institution,
                hint: 'e.g. HDFC Bank', words: true, maxLength: 100),
            _field('Last 4 digits', _lastFour,
                hint: '0804',
                helper: 'Never the full number.',
                number: true,
                maxLength: 4),
          ),
          gap,
          _field('Balance today', _balance,
              hint: '0',
              helper:
                  'From your bank app. Everything from today on is added to it.',
              number: true,
              signed: true),
          gap,
          _note('Next: add entries by hand, or import a statement from net '
              'banking to fill in the past.'),
        ];
    }
  }

  @override
  Widget build(BuildContext context) {
    final phone = MediaQuery.sizeOf(context).width < 600;
    final body = Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 8, 16, 0),
          child: Row(
            children: [
              IconButton(
                tooltip: 'Close',
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.close),
              ),
              Expanded(
                child: Text(_title,
                    style: const TextStyle(
                        fontSize: 18, fontWeight: FontWeight.w700)),
              ),
            ],
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (widget.initialType == null) ...[
                  _label('Kind'),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final (value, label, icon) in _types)
                        ChoiceChip(
                          avatar: Icon(icon,
                              size: 16,
                              color: _type == value
                                  ? Colors.white
                                  : AppColors.violet),
                          label: Text(label),
                          selected: _type == value,
                          showCheckmark: false,
                          selectedColor: AppColors.violet,
                          labelStyle: TextStyle(
                              color: _type == value
                                  ? Colors.white
                                  : AppColors.ink,
                              fontWeight: FontWeight.w600),
                          onSelected: (_) => setState(() {
                            _type = value;
                            _validationError = null;
                          }),
                        ),
                    ],
                  ),
                  const SizedBox(height: 16),
                ],
                ..._fields(),
                const SizedBox(height: 14),
                _label('Who can see it'),
                SegmentedButton<String>(
                  showSelectedIcon: false,
                  segments: [
                    ButtonSegment(
                        value: 'personal',
                        label: const Text('Only me'),
                        enabled: widget.workspaceType == 'personal'),
                    ButtonSegment(
                        value: 'shared',
                        label: const Text('Family workspace'),
                        enabled: widget.workspaceType == 'family'),
                  ],
                  selected: {_visibility},
                  onSelectionChanged: (_) {},
                ),
                const SizedBox(height: 4),
                Text(
                  widget.workspaceType == 'personal'
                      ? 'Accounts in your Personal Workspace are only yours.'
                      : 'Everyone in this Family Workspace can see it.',
                  style:
                      const TextStyle(color: AppColors.inkSoft, fontSize: 12),
                ),
                if (_validationError != null) ...[
                  const SizedBox(height: 12),
                  DialogErrorText(_validationError!),
                ],
              ],
            ),
          ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
            child: SizedBox(
              width: double.infinity,
              height: 50,
              child: FilledButton(
                onPressed: _saveAccount,
                style: FilledButton.styleFrom(
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16))),
                child: const Text('Save',
                    style:
                        TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
              ),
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
        constraints: const BoxConstraints(maxWidth: 520, maxHeight: 760),
        child: body,
      ),
    );
  }
}

class EditAccountInput {
  const EditAccountInput({
    required this.name,
    required this.institutionName,
    required this.lastFour,
    required this.openingBalanceMinor,
  });

  final String name;
  final String? institutionName;
  final String? lastFour;
  final int openingBalanceMinor;
}

class EditAccountDialog extends StatefulWidget {
  const EditAccountDialog({super.key, required this.account});

  final Map<String, dynamic> account;

  @override
  State<EditAccountDialog> createState() => _EditAccountDialogState();
}

class _EditAccountDialogState extends State<EditAccountDialog> {
  late final TextEditingController _name;
  late final TextEditingController _institution;
  late final TextEditingController _lastFour;
  late final TextEditingController _openingBalance;
  String? _error;

  @override
  void initState() {
    super.initState();
    final account = widget.account;
    final openingBalance =
        (account['opening_balance_minor'] as num?)?.toInt() ?? 0;
    _name = TextEditingController(text: account['name']?.toString() ?? '');
    _institution = TextEditingController(
      text: account['institution_name']?.toString() ?? '',
    );
    _lastFour = TextEditingController(
      text: account['last_four']?.toString() ?? '',
    );
    _openingBalance = TextEditingController(
      text: (openingBalance / 100).toStringAsFixed(2),
    );
  }

  @override
  void dispose() {
    _name.dispose();
    _institution.dispose();
    _lastFour.dispose();
    _openingBalance.dispose();
    super.dispose();
  }

  void _save() {
    final name = _name.text.trim();
    final institution = _institution.text.trim();
    final lastFour = _lastFour.text.trim();
    final openingBalance = double.tryParse(_openingBalance.text.trim());

    if (name.isEmpty || name.length > 80 || openingBalance == null) {
      setState(() => _error =
          'Enter an account name (1–80 characters) and a valid opening balance.');
      return;
    }
    if (institution.length > 100) {
      setState(
          () => _error = 'Institution name must be 100 characters or fewer.');
      return;
    }
    if (lastFour.isNotEmpty && !RegExp(r'^[0-9]{4}$').hasMatch(lastFour)) {
      setState(
          () => _error = 'Last four digits must contain exactly 4 numbers.');
      return;
    }

    Navigator.pop(
      context,
      EditAccountInput(
        name: name,
        institutionName: institution.isEmpty ? null : institution,
        lastFour: lastFour.isEmpty ? null : lastFour,
        openingBalanceMinor: (openingBalance * 100).round(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final account = widget.account;
    final currency = account['currency_code']?.toString() ?? '';
    final type = account['account_type']?.toString() ?? 'other';
    final phone = MediaQuery.sizeOf(context).width < 700;
    final form = ListView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
      children: [
        Row(
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: AppColors.violet.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Icon(
                switch (type) {
                  'credit_card' => Icons.credit_card,
                  'cash' => Icons.payments_outlined,
                  'wallet' => Icons.account_balance_wallet_outlined,
                  'investment' => Icons.trending_up,
                  _ => Icons.account_balance_outlined,
                },
                color: AppColors.violet,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                '${_accountTypeLabelForDialog(type)} · ${currencyLabel(currency)}',
                style: const TextStyle(color: AppColors.inkSoft),
              ),
            ),
          ],
        ),
        const SizedBox(height: 18),
        TextField(
          controller: _name,
          maxLength: 80,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(labelText: 'Name'),
        ),
        const SizedBox(height: 4),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              flex: 3,
              child: TextField(
                controller: _institution,
                maxLength: 100,
                textCapitalization: TextCapitalization.words,
                decoration: InputDecoration(
                    labelText: type == 'credit_card' || type == 'bank'
                        ? 'Bank'
                        : 'Provider'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              flex: 2,
              child: TextField(
                controller: _lastFour,
                keyboardType: TextInputType.number,
                maxLength: 4,
                decoration: const InputDecoration(labelText: 'Last 4 digits'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        TextField(
          controller: _openingBalance,
          keyboardType: const TextInputType.numberWithOptions(
            decimal: true,
            signed: true,
          ),
          decoration: InputDecoration(
            labelText: 'Opening balance',
            prefixText: '${currencySymbol(currency).trim()} ',
          ),
        ),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: const Color(0xFFF7F3FF),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(
            type == 'credit_card'
                ? 'What the card owed when you started using the app, as a '
                    'negative amount. Card limit and bill dates are under '
                    'Card settings on the card’s page.'
                : 'What the account held when you started using the app. '
                    'Changing it moves the balance; your entries stay as '
                    'they are.',
            style: const TextStyle(fontSize: 13),
          ),
        ),
        const SizedBox(height: 8),
        const Text('Only the last 4 digits are kept, never the full number.',
            style: TextStyle(color: AppColors.inkSoft, fontSize: 12)),
        if (_error != null) ...[
          const SizedBox(height: 12),
          DialogErrorText(_error!),
        ],
      ],
    );
    final body = Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 8, 12, 0),
          child: Row(
            children: [
              IconButton(
                tooltip: 'Close',
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.close),
              ),
              const Expanded(
                child: Text('Edit account',
                    style:
                        TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
              ),
              FilledButton(onPressed: _save, child: const Text('Save')),
            ],
          ),
        ),
        Expanded(child: form),
      ],
    );
    if (phone) {
      return Dialog.fullscreen(
          backgroundColor: AppColors.background, child: body);
    }
    return Dialog(
      backgroundColor: AppColors.background,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480, maxHeight: 640),
        child: body,
      ),
    );
  }
}

String _accountTypeLabelForDialog(String type) => switch (type) {
      'bank' => 'Bank account',
      'cash' => 'Cash',
      'wallet' => 'Digital wallet',
      'credit_card' => 'Credit card',
      'investment' => 'Investment',
      'loan' => 'Loan',
      'receivable' => 'Money lent',
      _ => 'Other account',
    };

class CreditCardSettingsInput {
  const CreditCardSettingsInput({
    required this.creditLimitMinor,
    required this.statementClosingDay,
    required this.paymentDueDay,
  });

  final int creditLimitMinor;
  final int statementClosingDay;
  final int paymentDueDay;
}

class CreditCardSettingsDialog extends StatefulWidget {
  const CreditCardSettingsDialog({super.key, required this.existing});

  final Map<String, dynamic>? existing;

  @override
  State<CreditCardSettingsDialog> createState() =>
      _CreditCardSettingsDialogState();
}

class _CreditCardSettingsDialogState extends State<CreditCardSettingsDialog> {
  late final TextEditingController _creditLimit;
  late int _statementClosingDay;
  late int _paymentDueDay;
  String? _error;

  @override
  void initState() {
    super.initState();
    final existingLimit =
        (widget.existing?['credit_limit_minor'] as num?)?.toInt();
    _creditLimit = TextEditingController(
      text:
          existingLimit == null ? '' : (existingLimit / 100).toStringAsFixed(2),
    );
    _statementClosingDay =
        (widget.existing?['statement_closing_day'] as num?)?.toInt() ?? 1;
    _paymentDueDay =
        (widget.existing?['payment_due_day'] as num?)?.toInt() ?? 15;
  }

  @override
  void dispose() {
    _creditLimit.dispose();
    super.dispose();
  }

  void _save() {
    final limit = double.tryParse(_creditLimit.text.trim());
    if (limit == null || limit <= 0) {
      setState(() => _error = 'Enter a valid credit limit greater than zero.');
      return;
    }
    Navigator.pop(
      context,
      CreditCardSettingsInput(
        creditLimitMinor: (limit * 100).round(),
        statementClosingDay: _statementClosingDay,
        paymentDueDay: _paymentDueDay,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        scrollable: true,
        title: const Text('Credit-card settings'),
        content: SizedBox(
          width: 440,
          child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: _creditLimit,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(
                    labelText: 'Credit limit',
                  ),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<int>(
                  initialValue: _statementClosingDay,
                  decoration: const InputDecoration(
                    labelText: 'Statement closing day',
                  ),
                  items: List.generate(
                    31,
                    (index) => DropdownMenuItem(
                      value: index + 1,
                      child: Text('${index + 1}'),
                    ),
                  ),
                  onChanged: (value) => setState(
                    () => _statementClosingDay = value ?? 1,
                  ),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<int>(
                  initialValue: _paymentDueDay,
                  decoration: const InputDecoration(
                    labelText: 'Payment due day',
                  ),
                  items: List.generate(
                    31,
                    (index) => DropdownMenuItem(
                      value: index + 1,
                      child: Text('${index + 1}'),
                    ),
                  ),
                  onChanged: (value) => setState(
                    () => _paymentDueDay = value ?? 15,
                  ),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  DialogErrorText(_error!),
                ],
              ],
            ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: _save,
            child: const Text('Save settings'),
          ),
        ],
      );
}
