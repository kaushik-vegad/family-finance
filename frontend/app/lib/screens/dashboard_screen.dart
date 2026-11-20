import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'transactions_screen.dart';
import '../widgets/finance_sidebar.dart';
import 'cash_flow_screen.dart';
import 'budget_screen.dart';
import 'balance_sheet_screen.dart';
import 'reports_screen.dart';
import 'yearly_trends_screen.dart';
import 'goals_screen.dart';
import 'fire_planning_screen.dart';
import 'settings_screen.dart';

class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key, required this.households});
  final List<Map<String, dynamic>> households;

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  late List<Map<String, dynamic>> _households;
  String? _selectedHouseholdId;
  String? _role;
  String? _profileDisplayName;
  FinanceSection _activeSection = FinanceSection.dashboard;
  List<Map<String, dynamic>> _accounts = [];
  List<Map<String, dynamic>> _transactions = [];
  List<Map<String, dynamic>> _monthlyTransactions = [];
  final Set<String> _reversedTransactionIds = <String>{};
  bool _loading = true;
  String? _error;
  final TextEditingController _accountSearchController =
      TextEditingController();
  String _accountVisibilityFilter = 'all';
  String _accountTypeFilter = 'all';
  String _accountSearch = '';

  SupabaseClient get _client => Supabase.instance.client;
  Map<String, dynamic>? get _household {
    for (final household in _households) {
      if (household['id'] == _selectedHouseholdId) return household;
    }
    return _households.isEmpty ? null : _households.first;
  }

  void _updateProfileDisplayName(String name) {
    setState(() {
      _profileDisplayName = name;
    });
  }

  void _updateHousehold(Map<String, dynamic> updatedHousehold) {
    setState(() {
      final index = _households.indexWhere(
        (item) => item['id'] == updatedHousehold['id'],
      );

      if (index != -1) {
        _households[index] = Map<String, dynamic>.from(updatedHousehold);
      }
    });

    _refresh();
  }

  Future<void> _loadProfileSummary() async {
    final user = _client.auth.currentUser;
    if (user == null) return;

    try {
      final profile = await _client
          .from('profiles')
          .select('display_name')
          .eq('id', user.id)
          .maybeSingle();

      if (!mounted) return;

      setState(() {
        _profileDisplayName = profile?['display_name']?.toString();
      });
    } catch (_) {
      // Keep the account menu usable if profile loading fails.
    }
  }

  @override
  void initState() {
    super.initState();
    _households = widget.households
        .map((item) => Map<String, dynamic>.from(item))
        .toList();

    _selectedHouseholdId = _households.first['id'] as String;
    _refresh();
    _loadProfileSummary();
  }

  @override
  void dispose() {
    _accountSearchController.dispose();
    super.dispose();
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
              'id, transaction_type, account_id, transfer_account_id, amount_minor, currency_code, category_name, description, transaction_date, created_by, reversal_of_id')
          .eq('household_id', household['id'])
          .order('transaction_date', ascending: false)
          .limit(100);
      final monthStart = DateFormat('yyyy-MM-dd').format(
        DateTime(DateTime.now().year, DateTime.now().month, 1),
      );
      final monthlyRows = await _client
          .from('transactions')
          .select(
              'id, transaction_type, amount_minor, currency_code, transaction_date, reversal_of_id')
          .eq('household_id', household['id'])
          .gte('transaction_date', monthStart)
          .order('transaction_date', ascending: false);
      final reversalRows = await _client
          .from('transactions')
          .select('reversal_of_id')
          .eq('household_id', household['id'])
          .not('reversal_of_id', 'is', null);
      final reversedIds = reversalRows
          .map((row) => row['reversal_of_id']?.toString())
          .whereType<String>()
          .toSet();
      if (!mounted) return;
      setState(() {
        _role = membership['role'] as String?;
        _accounts = List<Map<String, dynamic>>.from(accountRows);
        _transactions = List<Map<String, dynamic>>.from(transactionRows);
        _monthlyTransactions = List<Map<String, dynamic>>.from(monthlyRows);
        _reversedTransactionIds
          ..clear()
          ..addAll(reversedIds);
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

  List<Map<String, dynamic>> get _filteredAccounts {
    final query = _accountSearch.trim().toLowerCase();
    return _accounts.where((account) {
      final visibility = account['visibility']?.toString() ?? 'personal';
      final type = account['account_type']?.toString() ?? 'other';
      if (_accountVisibilityFilter != 'all' &&
          visibility != _accountVisibilityFilter) {
        return false;
      }
      if (_accountTypeFilter != 'all' && type != _accountTypeFilter) {
        return false;
      }
      if (query.isEmpty) return true;
      final searchable = [
        account['name'],
        account['institution_name'],
        account['last_four'],
        account['currency_code'],
        type,
        visibility,
      ].whereType<Object>().join(' ').toLowerCase();
      return searchable.contains(query);
    }).toList();
  }

  int _totalBalance(List<Map<String, dynamic>> accounts) => accounts.fold<int>(
        0,
        (sum, account) =>
            sum + ((account['current_balance_minor'] as num?)?.toInt() ?? 0),
      );

  int _monthTotal(String type, String currency) {
    final now = DateTime.now();
    final monthStart = DateTime(now.year, now.month, 1);
    return _monthlyTransactions.where((row) {
      if (row['transaction_type'] != type ||
          row['currency_code'] != currency ||
          row['reversal_of_id'] != null ||
          _reversedTransactionIds.contains(row['id']?.toString())) {
        return false;
      }
      final date = DateTime.tryParse(row['transaction_date']?.toString() ?? '');
      return date != null && !date.isBefore(monthStart);
    }).fold<int>(0, (sum, row) => sum + (row['amount_minor'] as num).toInt());
  }

  int _monthReversalTotal(String currency) {
    final now = DateTime.now();
    final monthStart = DateTime(now.year, now.month, 1);
    return _monthlyTransactions.where((row) {
      if (row['reversal_of_id'] == null || row['currency_code'] != currency) {
        return false;
      }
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

  Future<void> _openTransactions() async {
    final household = _household;
    if (household == null) return;

    final selectedSection = await Navigator.of(context).push<FinanceSection>(
      MaterialPageRoute<FinanceSection>(
        builder: (_) => TransactionsScreen(
          householdId: household['id'] as String,
          householdName: household['name'] as String? ?? 'My household',
          accounts: List<Map<String, dynamic>>.from(_accounts),
          role: _role ?? 'viewer',
          onAddTransaction: _addTransaction,
        ),
      ),
    );

    if (mounted) {
      setState(() {
        _activeSection = selectedSection ?? FinanceSection.dashboard;
      });
    }
  }

  void _selectSection(FinanceSection section) {
    if (section == FinanceSection.transactions) {
      _openTransactions();
      return;
    }
    setState(() => _activeSection = section);
  }

  Widget _sectionContent({
    required String currency,
    required bool isWide,
  }) {
    if (_activeSection == FinanceSection.dashboard) {
      return _dashboardContent(
        currency: currency,
        isWide: isWide,
      );
    }

    if (_activeSection == FinanceSection.accounts) {
      return _accountsContent(isWide: isWide);
    }

    if (_activeSection == FinanceSection.budget) {
      final household = _household;
      if (household == null) return const SizedBox.shrink();

      return BudgetScreen(
        householdId: household['id'] as String,
        householdName: household['name'] as String? ?? 'My household',
        accounts: List<Map<String, dynamic>>.from(_accounts),
        initialCurrency: currency,
        role: _role ?? 'viewer',
      );
    }

    if (_activeSection == FinanceSection.cashFlow) {
      final household = _household;
      if (household == null) return const SizedBox.shrink();

      return CashFlowScreen(
        householdId: household['id'] as String,
        householdName: household['name'] as String? ?? 'My household',
        accounts: List<Map<String, dynamic>>.from(_accounts),
        initialCurrency: currency,
      );
    }

    if (_activeSection == FinanceSection.balanceSheet) {
      final household = _household;
      if (household == null) return const SizedBox.shrink();

      return BalanceSheetScreen(
        householdName: household['name'] as String? ?? 'My household',
        accounts: List<Map<String, dynamic>>.from(_accounts),
        initialCurrency: currency,
        onRefresh: _refresh,
      );
    }

    if (_activeSection == FinanceSection.reports) {
      final household = _household;
      if (household == null) return const SizedBox.shrink();

      return ReportsScreen(
        householdId: household['id'] as String,
        householdName: household['name'] as String? ?? 'My household',
        accounts: List<Map<String, dynamic>>.from(_accounts),
        initialCurrency: currency,
      );
    }

    if (_activeSection == FinanceSection.yearlyTrends) {
      final household = _household;
      if (household == null) return const SizedBox.shrink();

      return YearlyTrendsScreen(
        householdId: household['id'] as String,
        householdName: household['name'] as String? ?? 'My household',
        accounts: List<Map<String, dynamic>>.from(_accounts),
        initialCurrency: currency,
      );
    }

    if (_activeSection == FinanceSection.firePlanning) {
      final household = _household;
      if (household == null) return const SizedBox.shrink();

      return FirePlanningScreen(
        householdId: household['id'] as String,
        householdName: household['name'] as String? ?? 'My household',
        accounts: List<Map<String, dynamic>>.from(_accounts),
        initialCurrency: currency,
        role: _role ?? 'viewer',
      );
    }

    if (_activeSection == FinanceSection.goals) {
      final household = _household;

      if (household == null) {
        return const SizedBox.shrink();
      }

      return GoalsScreen(
        householdId: household['id'] as String,
        householdName: household['name'] as String? ?? 'My household',
        accounts: List<Map<String, dynamic>>.from(_accounts),
        initialCurrency: currency,
        role: _role ?? 'viewer',
      );
    }

    if (_activeSection == FinanceSection.settings) {
      final household = _household;
      if (household == null) return const SizedBox.shrink();

      return SettingsScreen(
        household: household,
        role: _role ?? 'viewer',
        onHouseholdUpdated: _updateHousehold,
        onProfileUpdated: _updateProfileDisplayName,
      );
    }

    return _comingSoonContent(_activeSection);
  }

  Widget _dashboardContent({required String currency, required bool isWide}) {
    final household = _household;
    return RefreshIndicator(
      onRefresh: _refresh,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1180),
          child: ListView(
            key: const PageStorageKey<String>('dashboard-page-list'),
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
                style: TextStyle(color: Colors.grey.shade700),
              ),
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
                          ?.copyWith(fontWeight: FontWeight.bold)),
                  TextButton.icon(
                    onPressed: () => _selectSection(FinanceSection.accounts),
                    icon: const Icon(Icons.arrow_forward, size: 16),
                    label: const Text('View all'),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              if (_accounts.isEmpty)
                const _EmptyCard(
                  icon: Icons.account_balance_outlined,
                  title: 'No accounts yet',
                  message:
                      'Add a bank, cash, wallet or other account to begin.',
                )
              else
                _accountGrid(isWide),
              const SizedBox(height: 22),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('Recent transactions',
                      style: Theme.of(context)
                          .textTheme
                          .titleLarge
                          ?.copyWith(fontWeight: FontWeight.bold)),
                  TextButton.icon(
                    onPressed: _openTransactions,
                    icon: const Icon(Icons.arrow_forward, size: 16),
                    label: const Text('View all'),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              if (_transactions.isEmpty)
                const _EmptyCard(
                  icon: Icons.receipt_long_outlined,
                  title: 'Nothing recorded yet',
                  message:
                      'Your income, expenses and transfers will appear here.',
                )
              else
                Card(
                  child: Column(
                    children:
                        _transactions.take(10).map(_transactionTile).toList(),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _accountsContent({required bool isWide}) {
    final accounts = _accounts;
    final visibleAccounts = _filteredAccounts;
    final currencies = accounts
        .map((account) => account['currency_code']?.toString() ?? '')
        .where((currency) => currency.isNotEmpty)
        .toSet()
        .toList()
      ..sort();

    return RefreshIndicator(
      onRefresh: _refresh,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1180),
          child: ListView(
            key: const PageStorageKey<String>('accounts-page-list'),
            padding: const EdgeInsets.fromLTRB(20, 28, 20, 40),
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Accounts',
                          style: Theme.of(context)
                              .textTheme
                              .headlineMedium
                              ?.copyWith(fontWeight: FontWeight.w800),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Manage the personal and shared accounts in this household.',
                          style: TextStyle(color: Colors.grey.shade700),
                        ),
                      ],
                    ),
                  ),
                  if (_role != 'viewer')
                    FilledButton.icon(
                      onPressed: _addAccount,
                      icon: const Icon(Icons.add, size: 18),
                      label: const Text('Add account'),
                    ),
                ],
              ),
              const SizedBox(height: 20),
              Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [
                  _accountStatCard(
                    'Total accounts',
                    '${accounts.length}',
                    Icons.account_balance_wallet_outlined,
                    const Color(0xFF246BFD),
                  ),
                  _accountStatCard(
                    'Personal accounts',
                    '${accounts.where((account) => account['visibility'] == 'personal').length}',
                    Icons.person_outline,
                    const Color(0xFF159C67),
                  ),
                  _accountStatCard(
                    'Shared accounts',
                    '${accounts.where((account) => account['visibility'] == 'shared').length}',
                    Icons.groups_outlined,
                    const Color(0xFF7B61A8),
                  ),
                ],
              ),
              if (currencies.isNotEmpty) ...[
                const SizedBox(height: 22),
                Text(
                  'Balances by currency',
                  style: Theme.of(context)
                      .textTheme
                      .titleMedium
                      ?.copyWith(fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: currencies.map((currency) {
                    final currencyAccounts = accounts
                        .where(
                            (account) => account['currency_code'] == currency)
                        .toList();
                    return _accountStatCard(
                      currency,
                      _money(_totalBalance(currencyAccounts), currency),
                      Icons.payments_outlined,
                      const Color(0xFF246BFD),
                    );
                  }).toList(),
                ),
              ],
              const SizedBox(height: 24),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Your accounts',
                      style: Theme.of(context)
                          .textTheme
                          .titleLarge
                          ?.copyWith(fontWeight: FontWeight.w800),
                    ),
                  ),
                  Text(
                    '${visibleAccounts.length} of ${accounts.length}',
                    style: TextStyle(color: Colors.grey.shade600),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          _accountFilterChip('All accounts', 'all'),
                          _accountFilterChip('Personal', 'personal'),
                          _accountFilterChip('Shared', 'shared'),
                        ],
                      ),
                      const SizedBox(height: 12),
                      LayoutBuilder(
                        builder: (context, constraints) {
                          final search = TextField(
                            controller: _accountSearchController,
                            onChanged: (value) =>
                                setState(() => _accountSearch = value),
                            decoration: InputDecoration(
                              labelText: 'Search accounts',
                              hintText: 'Name, bank, last 4 digits or currency',
                              prefixIcon: const Icon(Icons.search),
                              suffixIcon: _accountSearch.isEmpty
                                  ? null
                                  : IconButton(
                                      tooltip: 'Clear search',
                                      onPressed: () {
                                        _accountSearchController.clear();
                                        setState(() => _accountSearch = '');
                                      },
                                      icon: const Icon(Icons.close),
                                    ),
                            ),
                          );
                          final typeFilter = DropdownButtonFormField<String>(
                            initialValue: _accountTypeFilter,
                            isExpanded: true,
                            decoration: const InputDecoration(
                              labelText: 'Account type',
                              prefixIcon: Icon(Icons.filter_list),
                            ),
                            items: const [
                              DropdownMenuItem(
                                  value: 'all', child: Text('All types')),
                              DropdownMenuItem(
                                  value: 'bank', child: Text('Bank')),
                              DropdownMenuItem(
                                  value: 'cash', child: Text('Cash')),
                              DropdownMenuItem(
                                  value: 'wallet', child: Text('Wallet')),
                              DropdownMenuItem(
                                  value: 'credit_card',
                                  child: Text('Credit card')),
                              DropdownMenuItem(
                                  value: 'investment',
                                  child: Text('Investment')),
                              DropdownMenuItem(
                                  value: 'other', child: Text('Other')),
                            ],
                            onChanged: (value) => setState(
                                () => _accountTypeFilter = value ?? 'all'),
                          );
                          if (constraints.maxWidth < 620) {
                            return Column(
                              children: [
                                search,
                                const SizedBox(height: 10),
                                typeFilter,
                              ],
                            );
                          }
                          return Row(
                            children: [
                              Expanded(flex: 3, child: search),
                              const SizedBox(width: 12),
                              Expanded(flex: 2, child: typeFilter),
                            ],
                          );
                        },
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              if (accounts.isEmpty)
                const _EmptyCard(
                  icon: Icons.account_balance_outlined,
                  title: 'No accounts yet',
                  message:
                      'Add a bank, cash, wallet or other account to begin.',
                )
              else if (visibleAccounts.isEmpty)
                const _EmptyCard(
                  icon: Icons.search_off_outlined,
                  title: 'No matching accounts',
                  message: 'Try another search or clear the account filters.',
                )
              else
                _accountGrid(isWide, accounts: visibleAccounts),
            ],
          ),
        ),
      ),
    );
  }

  Widget _accountStatCard(
    String label,
    String value,
    IconData icon,
    Color tint,
  ) {
    return SizedBox(
      width: 250,
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: tint.withValues(alpha: 0.11),
                  borderRadius: BorderRadius.circular(13),
                ),
                child: Icon(icon, color: tint),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(label,
                        style: TextStyle(
                            color: Colors.grey.shade700, fontSize: 12)),
                    const SizedBox(height: 4),
                    Text(
                      value,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 17, fontWeight: FontWeight.w800),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _accountFilterChip(String label, String value) {
    final selected = _accountVisibilityFilter == value;
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      onSelected: (_) => setState(() => _accountVisibilityFilter = value),
      selectedColor: const Color(0xFFE8F0FF),
      labelStyle: TextStyle(
        color: selected ? const Color(0xFF246BFD) : Colors.grey.shade700,
        fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
      ),
      side: BorderSide(
        color: selected ? const Color(0xFFB9CEFF) : const Color(0xFFE5E9F0),
      ),
      showCheckmark: false,
    );
  }

  Widget _comingSoonContent(FinanceSection section) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(28),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CircleAvatar(
                    radius: 32,
                    backgroundColor: const Color(0xFFEAF1FF),
                    foregroundColor: const Color(0xFF246BFD),
                    child: Icon(section.icon, size: 30),
                  ),
                  const SizedBox(height: 18),
                  Text(section.title,
                      style: Theme.of(context)
                          .textTheme
                          .headlineSmall
                          ?.copyWith(fontWeight: FontWeight.w800)),
                  const SizedBox(height: 8),
                  Text(section.description,
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.grey.shade700)),
                  const SizedBox(height: 18),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF1F3F7),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: const Text(
                      'Planned module · Not available yet',
                      style: TextStyle(
                        color: Color(0xFF687385),
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(height: 18),
                  OutlinedButton.icon(
                    onPressed: () => _selectSection(FinanceSection.dashboard),
                    icon: const Icon(Icons.dashboard_outlined),
                    label: const Text('Back to dashboard'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _show(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final household = _household;
    final currency = household?['base_currency'] as String? ?? 'INR';
    final canInvite = _role == 'owner' || _role == 'admin';

    return Scaffold(
      appBar: AppBar(
        title: const Text('Family Finance',
            style: TextStyle(fontWeight: FontWeight.bold)),
        actions: [
          if (_households.length > 1)
            DropdownButtonHideUnderline(
              child: DropdownButton<String>(
                value: _selectedHouseholdId,
                items: _households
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
            tooltip: 'Account menu',
            onOpened: () => _loadProfileSummary(),
            onSelected: (value) async {
              if (value == 'invite') await _inviteMember();
              if (value == 'settings') {
                _selectSection(FinanceSection.settings);
              }
              if (value == 'signout') {
                await _client.auth.signOut();
              }
            },
            itemBuilder: (_) => [
              PopupMenuItem<String>(
                enabled: false,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _profileDisplayName?.isNotEmpty == true
                          ? _profileDisplayName!
                          : 'My Account',
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    Text(
                      _client.auth.currentUser?.email ?? '',
                      style: TextStyle(
                        fontSize: 12,
                        color: Colors.grey.shade600,
                      ),
                    ),
                  ],
                ),
              ),
              const PopupMenuDivider(),
              const PopupMenuItem(
                value: 'settings',
                child: ListTile(
                  leading: Icon(Icons.settings_outlined),
                  title: Text('Settings'),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
              if (canInvite)
                const PopupMenuItem(
                  value: 'invite',
                  child: ListTile(
                    leading: Icon(Icons.person_add_outlined),
                    title: Text('Invite household member'),
                    contentPadding: EdgeInsets.zero,
                  ),
                ),
              const PopupMenuDivider(),
              const PopupMenuItem(
                value: 'signout',
                child: ListTile(
                  leading: Icon(Icons.logout),
                  title: Text('Sign out'),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
            ],
          ),
          const SizedBox(width: 8),
        ],
      ),
      floatingActionButton:
          _role == 'viewer' || _activeSection != FinanceSection.dashboard
              ? null
              : FloatingActionButton.extended(
                  onPressed: _addTransaction,
                  icon: const Icon(Icons.add),
                  label: const Text('Add transaction'),
                ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final compactSidebar = constraints.maxWidth < 1050;
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              FinanceSidebar(
                selectedSection: _activeSection,
                compact: compactSidebar,
                onSelected: _selectSection,
              ),
              const VerticalDivider(
                  width: 1, thickness: 1, color: Color(0xFFE8ECF3)),
              Expanded(
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : _error != null
                        ? _ErrorPanel(message: _error!, onRetry: _refresh)
                        : _sectionContent(
                            currency: currency,
                            isWide: constraints.maxWidth > 1050,
                          ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _summarySection(String currency) {
    final income = _monthTotal('income', currency);
    final expenses = _monthTotal('expense', currency);
    final reversals = _monthReversalTotal(currency);
    final accounts =
        _accounts.where((row) => row['currency_code'] == currency).toList();
    return LayoutBuilder(builder: (context, constraints) {
      final columns = constraints.maxWidth > 700 ? 4 : 1;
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
        _MetricCard(
            label: 'Reversed this month',
            value: _money(reversals, currency),
            icon: Icons.undo,
            tint: const Color(0xFF7B61A8)),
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

  Widget _accountGrid(
    bool isWide, {
    List<Map<String, dynamic>>? accounts,
  }) {
    final columns = isWide ? 3 : 1;
    final visibleAccounts = accounts ?? _accounts;

    return GridView.count(
      crossAxisCount: columns,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      mainAxisSpacing: 12,
      crossAxisSpacing: 12,
      childAspectRatio: isWide ? 2.15 : 1.9,
      children: visibleAccounts.map((account) {
        final currency = account['currency_code'] as String;
        final isShared = account['visibility'] == 'shared';
        final type = account['account_type']?.toString() ?? 'other';
        final institution = account['institution_name']?.toString() ?? '';
        final lastFour = account['last_four']?.toString() ?? '';
        final accountDetails = <String>[
          if (institution.isNotEmpty) institution,
          if (lastFour.isNotEmpty) '•••• $lastFour',
        ].join(' · ');
        final tint =
            isShared ? const Color(0xFF7B61A8) : const Color(0xFF246BFD);

        return Card(
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: const BorderSide(color: Color(0xFFE8ECF3)),
          ),
          child: Padding(
            padding: const EdgeInsets.all(17),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Row(
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: tint.withValues(alpha: 0.10),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(_accountIcon(type), color: tint, size: 21),
                    ),
                    const SizedBox(width: 11),
                    Expanded(
                      child: Text(
                        account['name']?.toString() ?? 'Account',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 14,
                        ),
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 5),
                      decoration: BoxDecoration(
                        color: tint.withValues(alpha: 0.10),
                        borderRadius: BorderRadius.circular(7),
                      ),
                      child: Text(
                        isShared ? 'SHARED' : 'PERSONAL',
                        style: TextStyle(
                          color: tint,
                          fontSize: 9,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.35,
                        ),
                      ),
                    ),
                  ],
                ),
                if (accountDetails.isNotEmpty)
                  Row(
                    children: [
                      Icon(Icons.account_balance_outlined,
                          size: 15, color: Colors.grey.shade600),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          accountDetails,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              color: Colors.grey.shade600, fontSize: 12),
                        ),
                      ),
                    ],
                  )
                else
                  Text(
                    _accountTypeLabel(type),
                    style: TextStyle(color: Colors.grey.shade600, fontSize: 12),
                  ),
                Text(
                  _money(
                    (account['current_balance_minor'] as num?)?.toInt() ?? 0,
                    currency,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 21,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.3,
                  ),
                ),
                Row(
                  children: [
                    Text(
                      _accountTypeLabel(type),
                      style:
                          TextStyle(color: Colors.grey.shade600, fontSize: 11),
                    ),
                    const Spacer(),
                    Text(
                      currency,
                      style: TextStyle(
                        color: Colors.grey.shade600,
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      }).toList(),
    );
  }

  String _accountTypeLabel(String type) => switch (type) {
        'bank' => 'Bank account',
        'cash' => 'Cash',
        'wallet' => 'Digital wallet',
        'credit_card' => 'Credit card',
        'investment' => 'Investment',
        _ => 'Other account',
      };

  Widget _transactionTile(Map<String, dynamic> row) {
    final type = row['transaction_type'] as String;
    final isReversal = row['reversal_of_id'] != null;
    final isReversed = _reversedTransactionIds.contains(row['id']?.toString());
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
      title: Wrap(
        spacing: 8,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(row['category_name'] as String,
              style: const TextStyle(fontWeight: FontWeight.w600)),
          if (isReversal)
            _transactionStatusBadge('REVERSAL', const Color(0xFF7B61A8))
          else if (isReversed)
            _transactionStatusBadge('REVERSED', const Color(0xFF68758A)),
        ],
      ),
      subtitle: Text(
          '${row['description'] ?? accountName} · ${date == null ? '' : DateFormat('d MMM yyyy').format(date)}'),
      trailing: Text('$sign${_money(amount, currency)}',
          style: TextStyle(
              fontWeight: FontWeight.bold,
              color: positive ? const Color(0xFF159C67) : Colors.black87)),
    );
  }

  Widget _transactionStatusBadge(String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(7),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 10,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.3,
        ),
      ),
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
