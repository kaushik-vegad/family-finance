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
  final _balance = TextEditingController(text: '0');
  final _creditLimit = TextEditingController();

  String _type = 'bank';
  int _statementClosingDay = 1;
  int _paymentDueDay = 15;
  String _visibility = 'personal';
  late final String _currency = widget.currency;
  String? _validationError;

  @override
  void initState() {
    super.initState();
    if (widget.workspaceType == 'family') _visibility = 'shared';
    final initial = widget.initialType;
    if (initial != null) _type = initial;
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

  void _saveAccount() {
    final name = _name.text.trim();
    final institution = _institution.text.trim();
    final lastFour = _lastFour.text.trim();
    final amount = double.tryParse(_balance.text.trim());
    final creditLimit = double.tryParse(_creditLimit.text.trim());

    if (name.isEmpty || amount == null) {
      setState(() {
        _validationError = 'Enter an account name and valid opening balance.';
      });
      return;
    }

    if (_type == 'credit_card' && (creditLimit == null || creditLimit <= 0)) {
      setState(() {
        _validationError = 'Enter a valid credit limit greater than zero.';
      });
      return;
    }

    if (lastFour.isNotEmpty && !RegExp(r'^[0-9]{4}$').hasMatch(lastFour)) {
      setState(() {
        _validationError = 'Last four digits must contain exactly 4 numbers.';
      });
      return;
    }

    Navigator.pop(
      context,
      AccountInput(
        name: name,
        type: _type,
        visibility: _visibility,
        currency: _currency,
        openingBalanceMinor: (amount * 100).round(),
        institutionName: institution.isEmpty ? null : institution,
        lastFour: lastFour.isEmpty ? null : lastFour,
        creditLimitMinor:
            _type == 'credit_card' ? (creditLimit! * 100).round() : null,
        statementClosingDay:
            _type == 'credit_card' ? _statementClosingDay : null,
        paymentDueDay: _type == 'credit_card' ? _paymentDueDay : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        scrollable: true,
        title: const Text('Add account'),
        content: SizedBox(
          width: 440,
          child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: _name,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(
                    labelText: 'Account nickname',
                    hintText: 'e.g. Personal Savings',
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _institution,
                  textCapitalization: TextCapitalization.words,
                  maxLength: 100,
                  decoration: const InputDecoration(
                    labelText: 'Bank / institution name',
                    hintText: 'e.g. HDFC Bank',
                    helperText: 'Optional for cash and wallet accounts.',
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _lastFour,
                  keyboardType: TextInputType.number,
                  maxLength: 4,
                  decoration: const InputDecoration(
                    labelText: 'Last 4 digits',
                    hintText: 'e.g. 1234',
                    helperText: 'Never enter your full account number.',
                  ),
                ),
                const SizedBox(height: 8),
                DropdownButtonFormField<String>(
                  initialValue: _type,
                  decoration: const InputDecoration(
                    labelText: 'Account type',
                  ),
                  items: const [
                    DropdownMenuItem(
                      value: 'bank',
                      child: Text('Bank account'),
                    ),
                    DropdownMenuItem(value: 'cash', child: Text('Cash')),
                    DropdownMenuItem(value: 'wallet', child: Text('Wallet')),
                    DropdownMenuItem(
                      value: 'credit_card',
                      child: Text('Credit card'),
                    ),
                    DropdownMenuItem(
                      value: 'investment',
                      child: Text('Investment'),
                    ),
                    DropdownMenuItem(value: 'other', child: Text('Other')),
                  ],
                  onChanged: (value) {
                    setState(() => _type = value ?? 'bank');
                  },
                ),
                if (_type == 'credit_card') ...[
                  const SizedBox(height: 12),
                  TextField(
                    controller: _creditLimit,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(
                      labelText: 'Credit limit',
                      helperText: 'Enter the total approved card limit.',
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<int>(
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
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: DropdownButtonFormField<int>(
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
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: _visibility,
                  decoration: const InputDecoration(
                    labelText: 'Who can see this account?',
                  ),
                  items: widget.workspaceType == 'personal'
                      ? const [
                          DropdownMenuItem(
                            value: 'personal',
                            child: Text('Personal – only me'),
                          ),
                        ]
                      : const [
                          DropdownMenuItem(
                            value: 'shared',
                            child: Text('Shared – Family Workspace members'),
                          ),
                        ],
                  onChanged: null,
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _balance,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                    signed: true,
                  ),
                  decoration: const InputDecoration(
                    labelText: 'Opening balance',
                    helperText:
                        'Use a negative amount for a credit-card balance owed.',
                  ),
                ),
                if (_validationError != null) ...[
                  const SizedBox(height: 12),
                  DialogErrorText(_validationError!),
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
            onPressed: _saveAccount,
            child: const Text('Save account'),
          ),
        ],
      );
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
