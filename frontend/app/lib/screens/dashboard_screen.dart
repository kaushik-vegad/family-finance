import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key, required this.households});
  final List<Map<String, dynamic>> households;

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  String? _selectedHouseholdId;
  String? _role;
  List<Map<String, dynamic>> _accounts = [];
  List<Map<String, dynamic>> _transactions = [];
  bool _loading = true;
  String? _error;

  SupabaseClient get _client => Supabase.instance.client;
  Map<String, dynamic>? get _household {
    for (final household in widget.households) {
      if (household['id'] == _selectedHouseholdId) return household;
    }
    return widget.households.isEmpty ? null : widget.households.first;
  }

  @override
  void initState() {
    super.initState();
    _selectedHouseholdId = widget.households.first['id'] as String;
    _refresh();
  }

  Future<void> _refresh() async {
    final household = _household;
    final user = _client.auth.currentUser;
    if (household == null || user == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final membership = await _client
          .from('household_members')
          .select('role')
          .eq('household_id', household['id'])
          .eq('user_id', user.id)
          .single();
      final accountRows = await _client
          .from('account_balances')
          .select(
              'id, household_id, name, account_type, visibility, owner_user_id, currency_code, opening_balance_minor, current_balance_minor, institution_name, last_four')
          .eq('household_id', household['id'])
          .order('name');
      final transactionRows = await _client
          .from('transactions')
          .select(
              'id, transaction_type, account_id, transfer_account_id, amount_minor, currency_code, category_name, description, transaction_date, created_by')
          .eq('household_id', household['id'])
          .order('transaction_date', ascending: false)
          .limit(100);
      if (!mounted) return;
      setState(() {
        _role = membership['role'] as String?;
        _accounts = List<Map<String, dynamic>>.from(accountRows);
        _transactions = List<Map<String, dynamic>>.from(transactionRows);
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.toString();
        _loading = false;
      });
    }
  }

  String _money(int minor, String currency) {
    final value = minor / 100;
    try {
      return NumberFormat.currency(name: currency, decimalDigits: 2)
          .format(value);
    } catch (_) {
      return '$currency ${value.toStringAsFixed(2)}';
    }
  }

  List<Map<String, dynamic>> get _currencyAccounts {
    if (_accounts.isEmpty) return [];
    final currentCurrency = _accounts.first['currency_code'];
    return _accounts
        .where((account) => account['currency_code'] == currentCurrency)
        .toList();
  }

  int _totalBalance(List<Map<String, dynamic>> accounts) => accounts.fold<int>(
        0,
        (sum, account) =>
            sum + ((account['current_balance_minor'] as num?)?.toInt() ?? 0),
      );

  int _monthTotal(String type, String currency) {
    final now = DateTime.now();
    final monthStart = DateTime(now.year, now.month, 1);
    return _transactions.where((row) {
      if (row['transaction_type'] != type || row['currency_code'] != currency)
        return false;
      final date = DateTime.tryParse(row['transaction_date']?.toString() ?? '');
      return date != null && !date.isBefore(monthStart);
    }).fold<int>(0, (sum, row) => sum + (row['amount_minor'] as num).toInt());
  }

  Future<void> _addAccount() async {
    if (_role == 'viewer') {
      _show('Viewers cannot create accounts.');
      return;
    }
    final result = await showDialog<_AccountInput>(
        context: context, builder: (_) => const _AccountDialog());
    if (result == null) return;
    try {
      final user = _client.auth.currentUser!;
      await _client.from('accounts').insert({
        'household_id': _household!['id'],
        'name': result.name,
        'institution_name': result.institutionName,
        'last_four': result.lastFour,
        'account_type': result.type,
        'visibility': result.visibility,
        'owner_user_id': result.visibility == 'personal' ? user.id : null,
        'currency_code': result.currency,
        'opening_balance_minor': result.openingBalanceMinor,
      });
      await _refresh();
    } on PostgrestException catch (error) {
      _show(error.message);
    } catch (error) {
      _show('Could not add account: $error');
    }
  }

  Future<void> _addTransaction() async {
    if (_role == 'viewer') {
      _show('Viewers cannot add transactions.');
      return;
    }
    if (_accounts.isEmpty) {
      _show('Create an account before adding a transaction.');
      return;
    }
    final result = await showDialog<_TransactionInput>(
      context: context,
      builder: (_) => _TransactionDialog(accounts: _accounts),
    );
    if (result == null) return;
    try {
      await _client.from('transactions').insert({
        'household_id': _household!['id'],
        'transaction_type': result.type,
        'account_id': result.accountId,
        'transfer_account_id': result.transferAccountId,
        'amount_minor': result.amountMinor,
        'currency_code': result.currency,
        'category_name': result.category,
        'description': result.description.isEmpty ? null : result.description,
        'transaction_date': DateFormat('yyyy-MM-dd').format(DateTime.now()),
        'created_by': _client.auth.currentUser!.id,
      });
      await _refresh();
    } on PostgrestException catch (error) {
      _show(error.message);
    } catch (error) {
      _show('Could not save transaction: $error');
    }
  }

  Future<void> _inviteMember() async {
    final result = await showDialog<_InviteInput>(
        context: context, builder: (_) => const _InviteDialog());
    if (result == null) return;
    try {
      final token = await _client.rpc('create_household_invite', params: {
        'p_household_id': _household!['id'],
        'p_email': result.email,
        'p_role': result.role,
      });
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Invitation created'),
          content: SelectableText(
              'Share this one-time invitation code with ${result.email}:\n\n$token\n\nIt expires in 7 days. The invited person must sign in using the invited email address.'),
          actions: [
            TextButton(
                onPressed: () async {
                  await Clipboard.setData(
                      ClipboardData(text: token.toString()));
                  if (dialogContext.mounted) Navigator.pop(dialogContext);
                },
                child: const Text('Copy code')),
            FilledButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Done')),
          ],
        ),
      );
    } on PostgrestException catch (error) {
      _show(error.message);
    } catch (error) {
      _show('Could not create invitation: $error');
    }
  }

  void _show(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final household = _household;
    final currency = _accounts.isNotEmpty
        ? _accounts.first['currency_code'] as String
        : household?['base_currency'] as String? ?? 'INR';
    final canInvite = _role == 'owner' || _role == 'admin';
    final isWide = MediaQuery.sizeOf(context).width > 850;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Family Finance',
            style: TextStyle(fontWeight: FontWeight.bold)),
        actions: [
          if (widget.households.length > 1)
            DropdownButtonHideUnderline(
              child: DropdownButton<String>(
                value: _selectedHouseholdId,
                items: widget.households
                    .map((item) => DropdownMenuItem<String>(
                        value: item['id'] as String,
                        child: Text(item['name'] as String)))
                    .toList(),
                onChanged: (value) {
                  if (value != null)
                    setState(() {
                      _selectedHouseholdId = value;
                    });
                  _refresh();
                },
              ),
            ),
          IconButton(
              tooltip: 'Refresh',
              onPressed: _refresh,
              icon: const Icon(Icons.refresh)),
          PopupMenuButton<String>(
            onSelected: (value) async {
              if (value == 'invite') await _inviteMember();
              if (value == 'signout') await _client.auth.signOut();
            },
            itemBuilder: (_) => [
              if (canInvite)
                const PopupMenuItem(
                    value: 'invite', child: Text('Invite household member')),
              const PopupMenuItem(value: 'signout', child: Text('Sign out')),
            ],
          ),
          const SizedBox(width: 8),
        ],
      ),
      floatingActionButton: _role == 'viewer'
          ? null
          : FloatingActionButton.extended(
              onPressed: _addTransaction,
              icon: const Icon(Icons.add),
              label: const Text('Add transaction'),
            ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? _ErrorPanel(message: _error!, onRetry: _refresh)
              : RefreshIndicator(
                  onRefresh: _refresh,
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 1180),
                      child: ListView(
                        padding: const EdgeInsets.fromLTRB(20, 18, 20, 100),
                        children: [
                          Text(household?['name'] as String? ?? 'My household',
                              style: Theme.of(context)
                                  .textTheme
                                  .headlineMedium
                                  ?.copyWith(fontWeight: FontWeight.w800)),
                          const SizedBox(height: 4),
                          Text(
                              'A shared view of the accounts you are allowed to access.',
                              style: TextStyle(color: Colors.grey.shade700)),
                          const SizedBox(height: 20),
                          _summarySection(currency),
                          const SizedBox(height: 22),
                          Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text('Accounts',
                                    style: Theme.of(context)
                                        .textTheme
                                        .titleLarge
                                        ?.copyWith(
                                            fontWeight: FontWeight.bold)),
                                if (_role != 'viewer')
                                  OutlinedButton.icon(
                                    onPressed: _addAccount,
                                    icon: const Icon(Icons.add, size: 18),
                                    label: const Text('Add account'),
                                  ),
                              ]),
                          const SizedBox(height: 10),
                          if (_accounts.isEmpty)
                            const _EmptyCard(
                                icon: Icons.account_balance_outlined,
                                title: 'No accounts yet',
                                message:
                                    'Add a bank, cash, wallet or other account to begin.')
                          else
                            _accountGrid(isWide),
                          const SizedBox(height: 22),
                          Text('Recent transactions',
                              style: Theme.of(context)
                                  .textTheme
                                  .titleLarge
                                  ?.copyWith(fontWeight: FontWeight.bold)),
                          const SizedBox(height: 10),
                          if (_transactions.isEmpty)
                            const _EmptyCard(
                                icon: Icons.receipt_long_outlined,
                                title: 'Nothing recorded yet',
                                message:
                                    'Your income, expenses and transfers will appear here.')
                          else
                            Card(
                                child: Column(
                                    children: _transactions
                                        .take(10)
                                        .map(_transactionTile)
                                        .toList())),
                        ],
                      ),
                    ),
                  ),
                ),
    );
  }

  Widget _summarySection(String currency) {
    final income = _monthTotal('income', currency);
    final expenses = _monthTotal('expense', currency);
    final accounts =
        _accounts.where((row) => row['currency_code'] == currency).toList();
    return LayoutBuilder(builder: (context, constraints) {
      final columns = constraints.maxWidth > 700 ? 3 : 1;
      final cards = [
        _MetricCard(
            label: 'Current balance · $currency',
            value: _money(_totalBalance(accounts), currency),
            icon: Icons.account_balance_wallet_outlined,
            tint: const Color(0xFF246BFD)),
        _MetricCard(
            label: 'Income this month',
            value: _money(income, currency),
            icon: Icons.trending_up,
            tint: const Color(0xFF159C67)),
        _MetricCard(
            label: 'Expenses this month',
            value: _money(expenses, currency),
            icon: Icons.trending_down,
            tint: const Color(0xFFE16A48)),
      ];
      if (columns == 1)
        return Column(
            children: cards
                .map((card) => Padding(
                    padding: const EdgeInsets.only(bottom: 10), child: card))
                .toList());
      return Row(
          children: cards
              .map((card) => Expanded(
                  child: Padding(
                      padding: const EdgeInsets.only(right: 10), child: card)))
              .toList());
    });
  }

  Widget _accountGrid(bool isWide) {
    final columns = isWide ? 3 : 1;

    return GridView.count(
      crossAxisCount: columns,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      mainAxisSpacing: 10,
      crossAxisSpacing: 10,
      childAspectRatio: isWide ? 2.25 : 3.0,
      children: _accounts.map((account) {
        final currency = account['currency_code'] as String;
        final isShared = account['visibility'] == 'shared';

        // Bank and account identification details
        final institution = account['institution_name']?.toString();
        final lastFour = account['last_four']?.toString();

        final accountDetails = <String>[
          if (institution != null && institution.isNotEmpty) institution,
          if (lastFour != null && lastFour.isNotEmpty) '•••• $lastFour',
        ].join(' · ');

        return Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Row(
                  children: [
                    Icon(
                      _accountIcon(account['account_type'] as String),
                      color: const Color(0xFF246BFD),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        account['name'] as String,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    Icon(
                      isShared ? Icons.groups_outlined : Icons.person_outline,
                      color: Colors.grey,
                    ),
                  ],
                ),

                // Bank name and masked account digits
                if (accountDetails.isNotEmpty)
                  Text(
                    accountDetails,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Colors.grey.shade600,
                      fontSize: 12,
                    ),
                  ),

                Text(
                  _money(
                    (account['current_balance_minor'] as num).toInt(),
                    currency,
                  ),
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                  ),
                ),

                Text(
                  '${account['account_type']} · '
                  '${isShared ? 'Shared' : 'Personal'} · $currency',
                  style: TextStyle(
                    color: Colors.grey.shade600,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
        );
      }).toList(),
    );
  }

  Widget _transactionTile(Map<String, dynamic> row) {
    final type = row['transaction_type'] as String;
    final currency = row['currency_code'] as String;
    final amount = (row['amount_minor'] as num).toInt();
    final positive = type == 'income';
    final account =
        _accounts.where((item) => item['id'] == row['account_id']).firstOrNull;
    final accountName = account?['name'] as String? ?? 'Account';
    final date = DateTime.tryParse(row['transaction_date']?.toString() ?? '');
    final sign = type == 'income'
        ? '+'
        : type == 'expense'
            ? '−'
            : '';
    return ListTile(
      leading: CircleAvatar(
        backgroundColor:
            (positive ? const Color(0xFF159C67) : const Color(0xFF68758A))
                .withValues(alpha: 0.12),
        child: Icon(
            type == 'income'
                ? Icons.south_west
                : type == 'expense'
                    ? Icons.north_east
                    : Icons.swap_horiz,
            color:
                positive ? const Color(0xFF159C67) : const Color(0xFF68758A)),
      ),
      title: Text(row['category_name'] as String,
          style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Text(
          '${row['description'] ?? accountName} · ${date == null ? '' : DateFormat('d MMM yyyy').format(date)}'),
      trailing: Text('$sign${_money(amount, currency)}',
          style: TextStyle(
              fontWeight: FontWeight.bold,
              color: positive ? const Color(0xFF159C67) : Colors.black87)),
    );
  }

  IconData _accountIcon(String type) => switch (type) {
        'bank' => Icons.account_balance_outlined,
        'cash' => Icons.payments_outlined,
        'wallet' => Icons.account_balance_wallet_outlined,
        'credit_card' => Icons.credit_card_outlined,
        'investment' => Icons.show_chart,
        _ => Icons.savings_outlined,
      };
}

class _MetricCard extends StatelessWidget {
  const _MetricCard(
      {required this.label,
      required this.value,
      required this.icon,
      required this.tint});
  final String label;
  final String value;
  final IconData icon;
  final Color tint;
  @override
  Widget build(BuildContext context) => Card(
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Row(children: [
            Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                    color: tint.withValues(alpha: 0.11),
                    borderRadius: BorderRadius.circular(14)),
                child: Icon(icon, color: tint)),
            const SizedBox(width: 14),
            Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  Text(label,
                      style:
                          TextStyle(color: Colors.grey.shade700, fontSize: 12)),
                  const SizedBox(height: 5),
                  Text(value,
                      style: const TextStyle(
                          fontSize: 19, fontWeight: FontWeight.w800),
                      overflow: TextOverflow.ellipsis)
                ])),
          ]),
        ),
      );
}

class _EmptyCard extends StatelessWidget {
  const _EmptyCard(
      {required this.icon, required this.title, required this.message});
  final IconData icon;
  final String title;
  final String message;
  @override
  Widget build(BuildContext context) => Card(
      child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(children: [
            Icon(icon, size: 34, color: Colors.grey),
            const SizedBox(height: 8),
            Text(title, style: const TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 4),
            Text(message,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.black54))
          ])));
}

class _ErrorPanel extends StatelessWidget {
  const _ErrorPanel({required this.message, required this.onRetry});
  final String message;
  final VoidCallback onRetry;
  @override
  Widget build(BuildContext context) => Center(
      child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.error_outline, size: 42),
            const SizedBox(height: 12),
            const Text('Unable to load finance data'),
            const SizedBox(height: 8),
            SelectableText(message, textAlign: TextAlign.center),
            const SizedBox(height: 16),
            FilledButton(onPressed: onRetry, child: const Text('Retry'))
          ])));
}

class _AccountInput {
  const _AccountInput({
    required this.name,
    required this.type,
    required this.visibility,
    required this.currency,
    required this.openingBalanceMinor,
    required this.institutionName,
    required this.lastFour,
  });

  final String name, type, visibility, currency;
  final int openingBalanceMinor;
  final String? institutionName, lastFour;
}

class _AccountDialog extends StatefulWidget {
  const _AccountDialog();

  @override
  State<_AccountDialog> createState() => _AccountDialogState();
}

class _AccountDialogState extends State<_AccountDialog> {
  final _name = TextEditingController();
  final _institution = TextEditingController();
  final _lastFour = TextEditingController();
  final _balance = TextEditingController(text: '0');

  String _type = 'bank';
  String _visibility = 'personal';
  String _currency = 'INR';
  String? _validationError;

  @override
  void dispose() {
    _name.dispose();
    _institution.dispose();
    _lastFour.dispose();
    _balance.dispose();
    super.dispose();
  }

  void _saveAccount() {
    final name = _name.text.trim();
    final institution = _institution.text.trim();
    final lastFour = _lastFour.text.trim();
    final amount = double.tryParse(_balance.text.trim());

    if (name.isEmpty || amount == null) {
      setState(() {
        _validationError = 'Enter an account name and valid opening balance.';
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
      _AccountInput(
        name: name,
        type: _type,
        visibility: _visibility,
        currency: _currency,
        openingBalanceMinor: (amount * 100).round(),
        institutionName: institution.isEmpty ? null : institution,
        lastFour: lastFour.isEmpty ? null : lastFour,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Add account'),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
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
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: _visibility,
                  decoration: const InputDecoration(
                    labelText: 'Who can see this account?',
                  ),
                  items: const [
                    DropdownMenuItem(
                      value: 'personal',
                      child: Text('Personal – only me'),
                    ),
                    DropdownMenuItem(
                      value: 'shared',
                      child: Text('Shared – household members'),
                    ),
                  ],
                  onChanged: (value) {
                    setState(() => _visibility = value ?? 'personal');
                  },
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: _currency,
                  decoration: const InputDecoration(labelText: 'Currency'),
                  items: _supportedCurrencies.map((code) {
                    return DropdownMenuItem(
                      value: code,
                      child: Text(code),
                    );
                  }).toList(),
                  onChanged: (value) {
                    setState(() => _currency = value ?? 'INR');
                  },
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
                  Text(
                    _validationError!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ],
              ],
            ),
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

class _TransactionInput {
  const _TransactionInput(
      {required this.type,
      required this.accountId,
      required this.transferAccountId,
      required this.amountMinor,
      required this.currency,
      required this.category,
      required this.description});
  final String type, accountId, currency, category, description;
  final String? transferAccountId;
  final int amountMinor;
}

class _TransactionDialog extends StatefulWidget {
  const _TransactionDialog({required this.accounts});
  final List<Map<String, dynamic>> accounts;
  @override
  State<_TransactionDialog> createState() => _TransactionDialogState();
}

class _TransactionDialogState extends State<_TransactionDialog> {
  final _amount = TextEditingController();
  final _category = TextEditingController();
  final _description = TextEditingController();
  String _type = 'expense';
  String? _accountId;
  String? _targetId;
  @override
  void initState() {
    super.initState();
    _accountId = widget.accounts.first['id'] as String;
    _syncTarget();
  }

  @override
  void dispose() {
    _amount.dispose();
    _category.dispose();
    _description.dispose();
    super.dispose();
  }

  List<Map<String, dynamic>> get _eligibleTargets => widget.accounts
      .where((account) =>
          account['id'] != _accountId &&
          account['currency_code'] == _source?['currency_code'] &&
          account['visibility'] == _source?['visibility'] &&
          (account['visibility'] == 'shared' ||
              account['owner_user_id'] == _source?['owner_user_id']))
      .toList();
  Map<String, dynamic>? get _source => widget.accounts
      .where((account) => account['id'] == _accountId)
      .firstOrNull;
  void _syncTarget() {
    final eligible = _eligibleTargets;
    if (!eligible.any((item) => item['id'] == _targetId))
      _targetId = eligible.isEmpty ? null : eligible.first['id'] as String;
  }

  @override
  Widget build(BuildContext context) {
    final source = _source;
    final transfer = _type == 'transfer';
    return AlertDialog(
      title: const Text('Add transaction'),
      content: SingleChildScrollView(
          child: SizedBox(
              width: 440,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                DropdownButtonFormField<String>(
                    value: _type,
                    decoration:
                        const InputDecoration(labelText: 'Transaction type'),
                    items: const [
                      DropdownMenuItem(
                          value: 'expense', child: Text('Expense')),
                      DropdownMenuItem(value: 'income', child: Text('Income')),
                      DropdownMenuItem(
                          value: 'transfer', child: Text('Transfer'))
                    ],
                    onChanged: (value) => setState(() {
                          _type = value ?? 'expense';
                          _syncTarget();
                        })),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                    value: _accountId,
                    decoration:
                        const InputDecoration(labelText: 'From account'),
                    items: widget.accounts
                        .map((account) => DropdownMenuItem(
                            value: account['id'] as String,
                            child: Text(
                                '${account['name']} · ${account['currency_code']}')))
                        .toList(),
                    onChanged: (value) => setState(() {
                          _accountId = value;
                          _syncTarget();
                        })),
                if (transfer) ...[
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                      value: _targetId,
                      decoration:
                          const InputDecoration(labelText: 'To account'),
                      items: _eligibleTargets
                          .map((account) => DropdownMenuItem(
                              value: account['id'] as String,
                              child: Text(account['name'] as String)))
                          .toList(),
                      onChanged: (value) => setState(() => _targetId = value)),
                ],
                const SizedBox(height: 12),
                TextField(
                    controller: _amount,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    decoration: InputDecoration(
                        labelText:
                            'Amount (${source?['currency_code'] ?? ''})')),
                if (!transfer) ...[
                  const SizedBox(height: 12),
                  TextField(
                      controller: _category,
                      decoration: const InputDecoration(
                          labelText: 'Category',
                          hintText: 'e.g. Groceries, Salary, Rent')),
                ],
                const SizedBox(height: 12),
                TextField(
                    controller: _description,
                    decoration: const InputDecoration(
                        labelText: 'Description (optional)')),
              ]))),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel')),
        FilledButton(
            onPressed: () {
              final amount = double.tryParse(_amount.text.trim());
              if (source == null ||
                  amount == null ||
                  amount <= 0 ||
                  (transfer && _targetId == null) ||
                  (!transfer && _category.text.trim().isEmpty)) return;
              Navigator.pop(
                  context,
                  _TransactionInput(
                      type: _type,
                      accountId: _accountId!,
                      transferAccountId: transfer ? _targetId : null,
                      amountMinor: (amount * 100).round(),
                      currency: source['currency_code'] as String,
                      category: transfer ? 'Transfer' : _category.text.trim(),
                      description: _description.text.trim()));
            },
            child: const Text('Save transaction'))
      ],
    );
  }
}

class _InviteInput {
  const _InviteInput({required this.email, required this.role});
  final String email, role;
}

class _InviteDialog extends StatefulWidget {
  const _InviteDialog();
  @override
  State<_InviteDialog> createState() => _InviteDialogState();
}

class _InviteDialogState extends State<_InviteDialog> {
  final _email = TextEditingController();
  String _role = 'member';
  @override
  void dispose() {
    _email.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Invite a household member'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
              controller: _email,
              keyboardType: TextInputType.emailAddress,
              decoration: const InputDecoration(labelText: 'Email address')),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
              value: _role,
              decoration: const InputDecoration(labelText: 'Role'),
              items: const [
                DropdownMenuItem(
                    value: 'member', child: Text('Member – add transactions')),
                DropdownMenuItem(
                    value: 'viewer',
                    child: Text('Viewer – view permitted records')),
                DropdownMenuItem(
                    value: 'admin', child: Text('Admin – manage household'))
              ],
              onChanged: (value) => setState(() => _role = value ?? 'member')),
        ]),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () {
                final email = _email.text.trim();
                if (!email.contains('@')) return;
                Navigator.pop(context, _InviteInput(email: email, role: _role));
              },
              child: const Text('Create invitation'))
        ],
      );
}

const _supportedCurrencies = [
  'INR',
  'USD',
  'EUR',
  'GBP',
  'AED',
  'CAD',
  'AUD',
  'SGD'
];

extension _FirstOrNull<E> on Iterable<E> {
  E? get firstOrNull => isEmpty ? null : first;
}
