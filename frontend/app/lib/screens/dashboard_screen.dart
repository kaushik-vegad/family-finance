import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'transactions_screen.dart';
import 'credit_card_statements_screen.dart';
import 'recurring_screen.dart';
import 'categories_screen.dart';
import 'forecast_screen.dart';
import 'investments_screen.dart';
import 'loans_screen.dart';
import 'net_worth_screen.dart';
import 'reminders_screen.dart';
import '../models/cash_forecast.dart' show forecastDate;
import '../models/reminders.dart';
import '../services/reminder_service.dart';
import 'statement_import_screen.dart';
import '../models/bill_category.dart';
import '../models/bill_parser.dart' show ParsedBill;
import '../models/credit_card_statement.dart' show minorToInputText;
import '../models/finance_category.dart';
import '../services/bill_picker.dart';
import '../services/category_service.dart';
import '../services/statement_import_service.dart';
import '../widgets/add_transaction_chooser.dart';
import '../widgets/category_field.dart';
import '../models/credit_card_math.dart';
import '../services/investment_service.dart';
import '../services/recurring_transaction_service.dart';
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
  int _urgentReminders = 0;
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
  final RecurringTransactionService _recurringService =
      RecurringTransactionService();
  Map<String, dynamic>? get _household {
    for (final household in _households) {
      if (household['id'] == _selectedHouseholdId) return household;
    }
    return _households.isEmpty ? null : _households.first;
  }

  String? get _personalWorkspaceId {
    for (final workspace in _households) {
      if (workspace['workspace_type'] == 'personal') {
        return workspace['id']?.toString();
      }
    }
    return null;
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
        _households[index] = {
          ..._households[index],
          ...Map<String, dynamic>.from(updatedHousehold),
        };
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

    Map<String, dynamic>? personalWorkspace;
    for (final item in _households) {
      if (item['workspace_type'] == 'personal') {
        personalWorkspace = item;
        break;
      }
    }
    _selectedHouseholdId =
        (personalWorkspace ?? _households.first)['id'] as String;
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

    // Post recurring items that have become due, for this workspace and for
    // the personal one. This never fails the refresh: if the feature is not
    // installed on the database yet, nothing is posted.
    var postedRecurring = 0;
    final dueWorkspaceIds = <String>{household['id'] as String};
    final personalId = _personalWorkspaceId;
    if (personalId != null) dueWorkspaceIds.add(personalId);
    for (final id in dueWorkspaceIds) {
      postedRecurring += await _recurringService.postDue(id);
    }
    if (postedRecurring > 0) {
      _show('Posted $postedRecurring recurring '
          'transaction${postedRecurring == 1 ? '' : 's'}.');
    }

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
      final creditCardRows = await _client
          .from('credit_card_details')
          .select(
              'id, account_id, household_id, credit_limit_minor, statement_closing_day, payment_due_day, created_at, updated_at')
          .eq('household_id', household['id']);
      final creditCardDetailsByAccount = <String, Map<String, dynamic>>{
        for (final row in creditCardRows)
          row['account_id'].toString(): Map<String, dynamic>.from(row),
      };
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
      // What each investment is worth (typed-in values). Holdings with a value
      // show it as their balance, so net worth and totals use market value.
      // Without any values, or before the feature is installed, nothing
      // changes. The money actually put in stays as book_balance_minor.
      final marketValues =
          await InvestmentService().latestValues(household['id'] as String);
      if (!mounted) return;
      setState(() {
        _role = membership['role'] as String?;
        _accounts = List<Map<String, dynamic>>.from(accountRows).map((account) {
          final accountId = account['id'].toString();
          final market = account['account_type'] == 'investment'
              ? marketValues[accountId]
              : null;
          return {
            ...account,
            'book_balance_minor': account['current_balance_minor'],
            if (market != null) 'current_balance_minor': market,
            'credit_card_details': creditCardDetailsByAccount[accountId],
          };
        }).toList();
        _transactions = List<Map<String, dynamic>>.from(transactionRows);
        _monthlyTransactions = List<Map<String, dynamic>>.from(monthlyRows);
        _reversedTransactionIds
          ..clear()
          ..addAll(reversedIds);
        _loading = false;
      });
      // Not awaited: the bell fills in when it is ready, without slowing the
      // dashboard down.
      _loadReminderBadge(household['id'] as String);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.toString();
        _loading = false;
      });
    }
  }

  Future<void> _loadReminderBadge(String householdId) async {
    try {
      final data = await ReminderService().load(householdId, _accounts);
      final count = urgentCount(buildReminders(
        today: forecastDate(DateTime.now()),
        windowDays: 7,
        statements: data.statements,
        loans: data.loans,
        recurring: data.recurring,
        accountNames: data.accountNames,
      ));
      if (!mounted || _selectedHouseholdId != householdId) return;
      setState(() => _urgentReminders = count);
    } catch (_) {
      // The bell is a convenience; never let it break the dashboard.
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
    final isPersonalWorkspace = _household?['workspace_type'] == 'personal';
    final canCreate = isPersonalWorkspace
        ? _role == 'owner'
        : (_role == 'owner' || _role == 'admin');
    if (!canCreate) {
      _show(isPersonalWorkspace
          ? 'Only the Personal Workspace owner can create accounts.'
          : 'Only Family Workspace owners and admins can create shared accounts.');
      return;
    }
    final result = await showDialog<_AccountInput>(
      context: context,
      builder: (_) => _AccountDialog(
        workspaceType: isPersonalWorkspace ? 'personal' : 'family',
      ),
    );
    if (result == null) return;
    try {
      final user = _client.auth.currentUser!;
      final createdAccount = await _client
          .from('accounts')
          .insert({
            'household_id': _household!['id'],
            'name': result.name,
            'institution_name': result.institutionName,
            'last_four': result.lastFour,
            'account_type': result.type,
            'visibility': result.visibility,
            'owner_user_id': result.visibility == 'personal' ? user.id : null,
            'currency_code': result.currency,
            'opening_balance_minor': result.openingBalanceMinor,
          })
          .select('id')
          .single();

      if (result.type == 'credit_card') {
        try {
          await _client.from('credit_card_details').insert({
            'account_id': createdAccount['id'],
            'household_id': _household!['id'],
            'credit_limit_minor': result.creditLimitMinor!,
            'statement_closing_day': result.statementClosingDay!,
            'payment_due_day': result.paymentDueDay!,
          });
        } catch (error) {
          await _refresh();
          _show(
            'Credit card account created, but its settings could not be saved. '
            'Use Configure card on the account to finish setup. $error',
          );
          return;
        }
      }
      await _refresh();
    } on PostgrestException catch (error) {
      _show(error.message);
    } catch (error) {
      _show('Could not add account: $error');
    }
  }

  bool get _canManageCreditCardDetails {
    final isPersonalWorkspace = _household?['workspace_type'] == 'personal';
    return isPersonalWorkspace
        ? _role == 'owner'
        : (_role == 'owner' || _role == 'admin');
  }

  bool _canEditAccount(Map<String, dynamic> account) {
    final isPersonalWorkspace = _household?['workspace_type'] == 'personal';
    if (isPersonalWorkspace) {
      return _role == 'owner' && account['visibility'] == 'personal';
    }
    return (_role == 'owner' || _role == 'admin') &&
        account['visibility'] == 'shared';
  }

  Future<void> _editAccount(Map<String, dynamic> account) async {
    if (!_canEditAccount(account)) {
      _show('You do not have permission to edit this account.');
      return;
    }

    final result = await showDialog<_EditAccountInput>(
      context: context,
      builder: (_) => _EditAccountDialog(account: account),
    );
    if (result == null) return;

    try {
      await _client.rpc('update_account_details', params: {
        'p_account_id': account['id'],
        'p_name': result.name,
        'p_institution_name': result.institutionName,
        'p_last_four': result.lastFour,
        'p_opening_balance_minor': result.openingBalanceMinor,
      });
      await _refresh();
      _show('Account updated. The change was recorded in the audit history.');
    } on PostgrestException catch (error) {
      _show('Could not update account: ${error.message}');
    } catch (error) {
      _show('Could not update account: $error');
    }
  }

  Future<void> _manageCreditCardDetails(Map<String, dynamic> account) async {
    if (!_canManageCreditCardDetails) {
      _show(
          'Only the Personal Workspace owner or Family Workspace owners/admins can manage credit-card settings.');
      return;
    }

    final existing = account['credit_card_details'] is Map
        ? Map<String, dynamic>.from(account['credit_card_details'] as Map)
        : null;
    final result = await showDialog<_CreditCardSettingsInput>(
      context: context,
      builder: (_) => _CreditCardSettingsDialog(existing: existing),
    );
    if (result == null) return;

    try {
      final accountId = account['id'].toString();
      final householdId = _household!['id'].toString();
      final values = {
        'credit_limit_minor': result.creditLimitMinor,
        'statement_closing_day': result.statementClosingDay,
        'payment_due_day': result.paymentDueDay,
      };

      if (existing == null) {
        await _client.from('credit_card_details').insert({
          'account_id': accountId,
          'household_id': householdId,
          ...values,
        });
      } else {
        await _client
            .from('credit_card_details')
            .update(values)
            .eq('account_id', accountId)
            .eq('household_id', householdId);
      }
      await _refresh();
      _show('Credit-card settings saved.');
    } on PostgrestException catch (error) {
      _show('Could not save credit-card settings: ${error.message}');
    } catch (error) {
      _show('Could not save credit-card settings: $error');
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
    final householdId = _household!['id'].toString();
    final picker = BillPicker();
    final choice = await showAddTransactionChooser(context,
        canReadPhotos: picker.canReadPhotos);
    if (choice == null || !mounted) return;
    final categories = await CategoryService()
        .loadOrSeed(householdId, canWrite: _role != 'viewer');
    if (!mounted) return;

    _TransactionPrefill? prefill;
    if (choice != AddTransactionChoice.manual) {
      prefill = await _readBill(picker, choice, householdId, categories);
      if (prefill == null || !mounted) return;
    }

    final result = await showDialog<_TransactionInput>(
      context: context,
      builder: (_) => _TransactionDialog(
        accounts: _accounts,
        householdId: householdId,
        categories: categories,
        prefill: prefill,
      ),
    );
    if (result == null) return;
    if (prefill != null && !await _confirmNotDuplicate(householdId, result)) {
      return;
    }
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
        'transaction_date': DateFormat('yyyy-MM-dd').format(result.date),
        'created_by': _client.auth.currentUser!.id,
      });
      await _refresh();
    } on PostgrestException catch (error) {
      _show(error.message);
    } catch (error) {
      _show('Could not save transaction: $error');
    }
  }

  /// Picks a bill, reads it on the device and returns what was found, ready
  /// to fill the transaction form. Returns null if the person backed out or
  /// the bill could not be read (they are told why).
  Future<_TransactionPrefill?> _readBill(
    BillPicker picker,
    AddTransactionChoice choice,
    String householdId,
    List<FinanceCategory> categories,
  ) async {
    BillFile? file;
    try {
      file = await picker.choose(choice);
    } on BillReadException catch (error) {
      _show(error.message);
      return null;
    } catch (error) {
      _show('Could not open the bill: $error');
      return null;
    }
    if (file == null || !mounted) return null;

    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const PopScope(
        canPop: false,
        child: Center(child: CircularProgressIndicator()),
      ),
    );
    ParsedBill? bill;
    String? problem;
    try {
      bill = await picker.read(file);
    } on BillReadException catch (error) {
      problem = error.message;
    } catch (error) {
      problem = 'Could not read the bill: $error';
    }
    if (mounted) Navigator.of(context, rootNavigator: true).pop();
    if (bill == null) {
      _show(problem ?? 'Could not read the bill.');
      return null;
    }

    final rules = (await StatementImportService().loadRules(householdId)).rules;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final billDate = bill.date;
    return _TransactionPrefill(
      amountText:
          bill.totalMinor == null ? '' : minorToInputText(bill.totalMinor!),
      otherAmountsMinor: bill.candidatesMinor,
      date: billDate == null || billDate.isAfter(today) ? today : billDate,
      description: bill.suggestedDescription,
      category: suggestBillCategory(bill, rules: rules, categories: categories),
      notice: [
        'Filled in from the bill. Please check everything before saving.',
        if (bill.totalMinor == null) 'No amount was found: type the total.',
        if (bill.totalMinor != null && bill.totalIsGuess)
          'The bill has no "total" label, so the biggest amount was used.',
        if (billDate == null) 'No date was found, so today is used.',
      ].join(' '),
    );
  }

  /// Warns when an expense with the same amount and date is already in the
  /// account. Returns true to go ahead and save.
  Future<bool> _confirmNotDuplicate(
      String householdId, _TransactionInput result) async {
    if (result.type != 'expense') return true;
    try {
      final day = DateTime(result.date.year, result.date.month, result.date.day);
      final existing = await StatementImportService().loadExisting(
        householdId: householdId,
        accountId: result.accountId,
        from: day,
        to: day,
      );
      final duplicate = existing.any((e) =>
          e.moneyOut && e.amountMinor == result.amountMinor && e.date == day);
      if (!duplicate || !mounted) return true;
      final proceed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Already added?'),
          content: Text(
              'This account already has an expense of ${minorToInputText(result.amountMinor)} ${result.currency} on ${DateFormat('d MMM yyyy').format(day)}. Save this one as well?'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Go back')),
            FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('Save anyway')),
          ],
        ),
      );
      return proceed == true;
    } catch (_) {
      return true;
    }
  }

  Future<void> _inviteMember() async {
    if (_household?['workspace_type'] != 'family') {
      _show('Invitations can only be created from a Family Workspace.');
      return;
    }
    if (_role != 'owner' && _role != 'admin') {
      _show('Only Family Workspace owners and admins can invite members.');
      return;
    }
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

  Future<void> _reloadWorkspaces({String? selectWorkspaceId}) async {
    final user = _client.auth.currentUser;
    if (user == null) return;
    final memberships = await _client
        .from('household_members')
        .select('household_id')
        .eq('user_id', user.id);
    final ids =
        memberships.map((row) => row['household_id'] as String).toList();
    if (ids.isEmpty) return;
    final rows = await _client
        .from('households')
        .select('id, name, base_currency, workspace_type, created_at')
        .inFilter('id', ids)
        .order('created_at');
    if (!mounted) return;
    final workspaces = List<Map<String, dynamic>>.from(rows);
    setState(() {
      _households = workspaces;
      if (selectWorkspaceId != null &&
          workspaces.any((row) => row['id'] == selectWorkspaceId)) {
        _selectedHouseholdId = selectWorkspaceId;
      } else if (!workspaces.any((row) => row['id'] == _selectedHouseholdId)) {
        final personal =
            workspaces.where((row) => row['workspace_type'] == 'personal');
        _selectedHouseholdId = (personal.isNotEmpty
            ? personal.first
            : workspaces.first)['id'] as String;
      }
      _activeSection = FinanceSection.dashboard;
    });
    await _refresh();
  }

  Future<void> _createFamilyWorkspace() async {
    final nameController = TextEditingController();
    var currency = _household?['base_currency']?.toString() ?? 'INR';
    final result = await showDialog<Map<String, String>>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Create Family Workspace'),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: nameController,
                  autofocus: true,
                  maxLength: 80,
                  decoration: const InputDecoration(
                    labelText: 'Family Workspace name',
                    hintText: 'e.g. Patel Family',
                  ),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  value: currency,
                  decoration: const InputDecoration(labelText: 'Base currency'),
                  items: const [
                    'INR',
                    'USD',
                    'EUR',
                    'GBP',
                    'AED',
                    'CAD',
                    'AUD',
                    'SGD'
                  ]
                      .map((code) =>
                          DropdownMenuItem(value: code, child: Text(code)))
                      .toList(),
                  onChanged: (value) =>
                      setDialogState(() => currency = value ?? 'INR'),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Cancel')),
            FilledButton(
              onPressed: () {
                final name = nameController.text.trim();
                if (name.length < 2) return;
                Navigator.pop(
                    dialogContext, {'name': name, 'currency': currency});
              },
              child: const Text('Create'),
            ),
          ],
        ),
      ),
    );
    nameController.dispose();
    if (!mounted || result == null) return;
    try {
      final householdId = await _client.rpc('create_household', params: {
        'p_name': result['name'],
        'p_base_currency': result['currency'],
      });
      _show('Family Workspace created.');
      await _reloadWorkspaces(selectWorkspaceId: householdId.toString());
    } on PostgrestException catch (error) {
      _show(error.message);
    } catch (error) {
      _show('Could not create Family Workspace: $error');
    }
  }

  Future<void> _joinFamilyWorkspace() async {
    final codeController = TextEditingController();
    final code = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Join Family Workspace'),
        content: SizedBox(
          width: 420,
          child: TextField(
            controller: codeController,
            autofocus: true,
            decoration: const InputDecoration(
              labelText: 'Invitation code',
              hintText: 'Paste the one-time invitation code',
            ),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancel')),
          FilledButton(
            onPressed: () =>
                Navigator.pop(dialogContext, codeController.text.trim()),
            child: const Text('Join'),
          ),
        ],
      ),
    );
    codeController.dispose();
    if (!mounted || code == null) return;
    if (code.length < 32) {
      _show('Enter the complete invitation code.');
      return;
    }
    try {
      final householdId = await _client
          .rpc('accept_household_invite', params: {'p_token': code});
      _show('You joined the Family Workspace.');
      await _reloadWorkspaces(selectWorkspaceId: householdId.toString());
    } on PostgrestException catch (error) {
      _show(error.message);
    } catch (error) {
      _show('Could not join Family Workspace: $error');
    }
  }

  Future<void> _manageMembers() async {
    final household = _household;
    if (household == null ||
        household['workspace_type'] != 'family' ||
        (_role != 'owner' && _role != 'admin')) {
      _show('Only Family Workspace owners and admins can manage members.');
      return;
    }
    try {
      final memberRows = await _client
          .from('household_members')
          .select('user_id, role')
          .eq('household_id', household['id'])
          .order('role');
      final memberIds =
          memberRows.map((row) => row['user_id'].toString()).toList();
      final names = <String, String>{};
      try {
        if (memberIds.isNotEmpty) {
          final profileRows = await _client
              .from('profiles')
              .select('id, display_name')
              .inFilter('id', memberIds);
          for (final profile in profileRows) {
            final id = profile['id']?.toString();
            final name = profile['display_name']?.toString();
            if (id != null && name != null && name.trim().isNotEmpty)
              names[id] = name;
          }
        }
      } catch (_) {
        // Member IDs and roles remain available even if profile names are hidden by RLS.
      }
      if (!mounted) return;
      final targetId = await showDialog<String>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text('Members · ${household['name']}'),
          content: SizedBox(
            width: 460,
            height: 360,
            child: memberRows.isEmpty
                ? const Center(child: Text('No members found.'))
                : ListView.separated(
                    itemCount: memberRows.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final row = memberRows[index];
                      final id = row['user_id'].toString();
                      final role = row['role'].toString();
                      final isSelf = id == _client.auth.currentUser?.id;
                      final canRemove = !isSelf &&
                          (_role == 'owner' ||
                              (role == 'member' || role == 'viewer'));
                      return ListTile(
                        title: Text(names[id] ?? '${id.substring(0, 8)}…'),
                        subtitle: Text(
                            '${role[0].toUpperCase()}${role.substring(1)}${isSelf ? ' · You' : ''}'),
                        trailing: canRemove
                            ? IconButton(
                                tooltip: 'Remove member',
                                icon: const Icon(Icons.person_remove_outlined),
                                onPressed: () =>
                                    Navigator.pop(dialogContext, id),
                              )
                            : const Icon(Icons.lock_outline, size: 18),
                      );
                    },
                  ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Close'))
          ],
        ),
      );
      if (targetId == null || !mounted) return;
      final targetRow =
          memberRows.firstWhere((row) => row['user_id'].toString() == targetId);
      final displayName = names[targetId] ?? 'this member';
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Remove member?'),
          content: Text(
              'Remove $displayName from ${household['name']}? Their Personal Workspace and Personal plans remain theirs. Family data stays in this Family Workspace.'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Cancel')),
            FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('Remove')),
          ],
        ),
      );
      if (confirmed != true) return;
      await _client.rpc('remove_household_member', params: {
        'p_household_id': household['id'],
        'p_user_id': targetRow['user_id'],
      });
      _show('Member removed from the Family Workspace.');
      await _refresh();
    } on PostgrestException catch (error) {
      _show(error.message);
    } catch (error) {
      _show('Could not manage Family Workspace members: $error');
    }
  }

  Future<void> _openCreditCardStatements(Map<String, dynamic> account) async {
    final household = _household;
    if (household == null) return;

    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => CreditCardStatementsScreen(
          account: Map<String, dynamic>.from(account),
          householdId: household['id'] as String,
          role: _role ?? 'viewer',
          canManageStatements: _canManageCreditCardDetails,
          accountNamesById: {
            for (final item in _accounts)
              item['id'].toString(): item['name']?.toString() ?? 'Account',
          },
          onAddTransaction: _addTransaction,
        ),
      ),
    );

    // Balances may have changed if a transfer was recorded from the statement.
    if (mounted) await _refresh();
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

    if (_activeSection == FinanceSection.importStatement) {
      final household = _household;
      if (household == null) return const SizedBox.shrink();

      return StatementImportScreen(
        householdId: household['id'] as String,
        accounts: List<Map<String, dynamic>>.from(_accounts),
        role: _role ?? 'viewer',
        onImported: _refresh,
      );
    }

    if (_activeSection == FinanceSection.recurring) {
      final household = _household;
      if (household == null) return const SizedBox.shrink();

      return RecurringScreen(
        householdId: household['id'] as String,
        accounts: List<Map<String, dynamic>>.from(_accounts),
        role: _role ?? 'viewer',
        onChanged: _refresh,
      );
    }

    if (_activeSection == FinanceSection.categories) {
      final household = _household;
      if (household == null) return const SizedBox.shrink();

      return CategoriesScreen(
        householdId: household['id'] as String,
        role: _role ?? 'viewer',
      );
    }

    if (_activeSection == FinanceSection.reminders) {
      final household = _household;
      if (household == null) return const SizedBox.shrink();

      return RemindersScreen(
        householdId: household['id'] as String,
        accounts: _accounts,
      );
    }

    if (_activeSection == FinanceSection.netWorth) {
      final household = _household;
      if (household == null) return const SizedBox.shrink();

      return NetWorthScreen(householdId: household['id'] as String);
    }

    if (_activeSection == FinanceSection.investments) {
      final household = _household;
      if (household == null) return const SizedBox.shrink();

      return InvestmentsScreen(
        householdId: household['id'] as String,
        accounts: List<Map<String, dynamic>>.from(_accounts),
        role: _role ?? 'viewer',
        onChanged: _refresh,
      );
    }

    if (_activeSection == FinanceSection.loans) {
      final household = _household;
      if (household == null) return const SizedBox.shrink();

      return LoansScreen(
        householdId: household['id'] as String,
        accounts: List<Map<String, dynamic>>.from(_accounts),
        role: _role ?? 'viewer',
        onChanged: _refresh,
      );
    }

    if (_activeSection == FinanceSection.forecast) {
      final household = _household;
      if (household == null) return const SizedBox.shrink();

      return ForecastScreen(
        householdId: household['id'] as String,
        accounts: List<Map<String, dynamic>>.from(_accounts),
      );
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
        workspaceType: household['workspace_type']?.toString() ?? 'family',
        personalWorkspaceId: _personalWorkspaceId ?? household['id'] as String,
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
        workspaceType: household['workspace_type']?.toString() ?? 'family',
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
        workspaceType: household['workspace_type']?.toString() ?? 'family',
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
                                  value: 'loan', child: Text('Loan')),
                              DropdownMenuItem(
                                  value: 'receivable',
                                  child: Text('Money lent')),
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
    final isFamilyWorkspace = household?['workspace_type'] == 'family';
    final canManageFamily =
        isFamilyWorkspace && (_role == 'owner' || _role == 'admin');
    final canInvite = canManageFamily;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Family Finance',
            style: TextStyle(fontWeight: FontWeight.bold)),
        actions: [
          if (_households.length > 1)
            DropdownButtonHideUnderline(
              child: DropdownButton<String>(
                value: _households
                        .any((item) => item['id'] == _selectedHouseholdId)
                    ? _selectedHouseholdId
                    : null,
                hint: const Text('Workspace'),
                items: _households.map((item) {
                  final isPersonal = item['workspace_type'] == 'personal';
                  return DropdownMenuItem<String>(
                    value: item['id'] as String,
                    child: Text(
                        '${isPersonal ? 'Personal' : 'Family'} · ${item['name']}'),
                  );
                }).toList(),
                onChanged: (value) {
                  if (value == null) return;
                  setState(() {
                    _selectedHouseholdId = value;
                    _activeSection = FinanceSection.dashboard;
                  });
                  _refresh();
                },
              ),
            )
          else if (household != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
              child: Chip(
                avatar: Icon(
                    isFamilyWorkspace
                        ? Icons.family_restroom
                        : Icons.person_outline,
                    size: 17),
                label: Text(isFamilyWorkspace ? 'Family' : 'Personal'),
                visualDensity: VisualDensity.compact,
              ),
            ),
          IconButton(
              tooltip: _urgentReminders == 0
                  ? 'Reminders'
                  : '$_urgentReminders due now or within 2 days',
              onPressed: () => _selectSection(FinanceSection.reminders),
              icon: Badge(
                isLabelVisible: _urgentReminders > 0,
                label: Text('$_urgentReminders'),
                child: const Icon(Icons.notifications_none_rounded),
              )),
          IconButton(
              tooltip: 'Refresh',
              onPressed: _refresh,
              icon: const Icon(Icons.refresh)),
          PopupMenuButton<String>(
            tooltip: 'Account and workspace menu',
            onOpened: () => _loadProfileSummary(),
            onSelected: (value) async {
              if (value == 'invite') await _inviteMember();
              if (value == 'create_family') await _createFamilyWorkspace();
              if (value == 'join_family') await _joinFamilyWorkspace();
              if (value == 'members') await _manageMembers();
              if (value == 'settings') _selectSection(FinanceSection.settings);
              if (value == 'signout') await _client.auth.signOut();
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
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    Text(_client.auth.currentUser?.email ?? '',
                        style: TextStyle(
                            fontSize: 12, color: Colors.grey.shade600)),
                  ],
                ),
              ),
              const PopupMenuDivider(),
              const PopupMenuItem(
                value: 'create_family',
                child: ListTile(
                  leading: Icon(Icons.add_home_work_outlined),
                  title: Text('Create Family Workspace'),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
              const PopupMenuItem(
                value: 'join_family',
                child: ListTile(
                  leading: Icon(Icons.group_add_outlined),
                  title: Text('Join Family Workspace'),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
              if (canInvite)
                const PopupMenuItem(
                  value: 'invite',
                  child: ListTile(
                    leading: Icon(Icons.person_add_outlined),
                    title: Text('Invite family member'),
                    contentPadding: EdgeInsets.zero,
                  ),
                ),
              if (canManageFamily)
                const PopupMenuItem(
                  value: 'members',
                  child: ListTile(
                    leading: Icon(Icons.manage_accounts_outlined),
                    title: Text('Manage members'),
                    contentPadding: EdgeInsets.zero,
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
      childAspectRatio: isWide ? 1.30 : 1.15,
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

        final balanceValue = account['current_balance_minor'];
        final balanceMinor = balanceValue is num
            ? balanceValue.toInt()
            : int.tryParse(balanceValue?.toString() ?? '') ?? 0;
        final cardDetails = account['credit_card_details'] is Map
            ? Map<String, dynamic>.from(account['credit_card_details'] as Map)
            : null;
        final creditLimitValue = cardDetails?['credit_limit_minor'];
        final creditLimitMinor = creditLimitValue is num
            ? creditLimitValue.toInt()
            : int.tryParse(creditLimitValue?.toString() ?? '');
        final isCreditCard = type == 'credit_card';
        
final outstandingMinor =
    isCreditCard && balanceMinor < 0 ? -balanceMinor : 0;

final availableMinor = isCreditCard && creditLimitMinor != null
    ? creditCardAvailableMinor(creditLimitMinor, balanceMinor)
    : null;

final utilization = creditLimitMinor != null && creditLimitMinor > 0
    ? outstandingMinor / creditLimitMinor
    : null;

 debugPrint('--- CLAMP TEST ---');
debugPrint('Negative balance: ${-balanceMinor}');
debugPrint('Shift upper limit: ${1 << 62}');
debugPrint('Outstanding without clamp: ${balanceMinor < 0 ? -balanceMinor : 0}');
debugPrint(
  'Available without clamp: '
  '${creditLimitMinor != null && creditLimitMinor + balanceMinor > 0 ? creditLimitMinor + balanceMinor : 0}',
);    
if (isCreditCard) {
  debugPrint('--- CREDIT CARD DEBUG ---');
  debugPrint('Account: ${account['name']}');
  debugPrint('Account type: $type');
  debugPrint('Balance minor: $balanceMinor');
  debugPrint('Credit limit minor: $creditLimitMinor');
  debugPrint('Outstanding minor: $outstandingMinor');
  debugPrint('Available minor: $availableMinor');
  debugPrint('Utilization: $utilization');
  debugPrint('Card details: $cardDetails');
}

        final canManageCard = isCreditCard && _canManageCreditCardDetails;

        return Card(
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: const BorderSide(color: Color(0xFFE8ECF3)),
          ),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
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
                    if (_canEditAccount(account))
                      IconButton(
                        tooltip: 'Edit account',
                        visualDensity: VisualDensity.compact,
                        constraints: const BoxConstraints.tightFor(
                          width: 32,
                          height: 32,
                        ),
                        padding: EdgeInsets.zero,
                        icon: const Icon(Icons.edit_outlined, size: 17),
                        onPressed: () => _editAccount(account),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                if (accountDetails.isNotEmpty)
                  Text(
                    accountDetails,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: Colors.grey.shade600, fontSize: 12),
                  )
                else
                  Text(
                    _accountTypeLabel(type),
                    style: TextStyle(color: Colors.grey.shade600, fontSize: 12),
                  ),
                const SizedBox(height: 8),
                Text(
                  _money(balanceMinor, currency),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 21,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.3,
                  ),
                ),
                if (isCreditCard) ...[
                  const SizedBox(height: 7),
                  if (cardDetails == null || creditLimitMinor == null) ...[
                    Text(
                      'Credit-card settings not configured',
                      style: TextStyle(
                          color: Colors.orange.shade800, fontSize: 11),
                    ),
                  ] else ...[
                    _creditCardMetricRow(
                      'Outstanding',
                      _money(outstandingMinor, currency),
                    ),
                    _creditCardMetricRow(
                      'Available credit',
                      _money(availableMinor!, currency),
                    ),
                    if (creditCardCreditBalanceMinor(balanceMinor) > 0)
                      _creditCardMetricRow(
                        'Credit balance (overpaid)',
                        _money(creditCardCreditBalanceMinor(balanceMinor),
                            currency),
                      ),
                    _creditCardMetricRow(
                      'Credit limit',
                      _money(creditLimitMinor, currency),
                    ),
                    const SizedBox(height: 5),
                    Row(
                      children: [
                        Expanded(
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: LinearProgressIndicator(
                              value: utilization!.clamp(0.0, 1.0).toDouble(),
                              minHeight: 7,
                              backgroundColor: const Color(0xFFE9EDF3),
                              color: utilization > 1
                                  ? Colors.red
                                  : utilization >= 0.8
                                      ? Colors.orange
                                      : const Color(0xFF159C67),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '${(utilization * 100).toStringAsFixed(1)}%',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                            color: utilization > 1
                                ? Colors.red
                                : Colors.grey.shade700,
                          ),
                        ),
                      ],
                    ),
                    if (utilization > 1)
                      Padding(
                        padding: const EdgeInsets.only(top: 3),
                        child: Text(
                          'Over credit limit',
                          style: TextStyle(
                              color: Colors.red.shade700,
                              fontSize: 11,
                              fontWeight: FontWeight.w700),
                        ),
                      ),
                    Text(
                      'Statement day ${cardDetails['statement_closing_day']} · Due day ${cardDetails['payment_due_day']}',
                      style:
                          TextStyle(color: Colors.grey.shade600, fontSize: 11),
                    ),
                  ],
                  const Spacer(),
                  Align(
                    alignment: Alignment.centerRight,
                    child: Wrap(
                      alignment: WrapAlignment.end,
                      children: [
                        TextButton.icon(
                          onPressed: () => _openCreditCardStatements(account),
                          icon: const Icon(Icons.receipt_long_outlined,
                              size: 16),
                          label: const Text('Statements'),
                        ),
                        TextButton.icon(
                          onPressed: canManageCard
                              ? () => _manageCreditCardDetails(account)
                              : null,
                          icon: const Icon(Icons.tune, size: 16),
                          label: Text(cardDetails == null
                              ? 'Configure card'
                              : 'Manage card'),
                        ),
                      ],
                    ),
                  ),
                ] else ...[
                  const Spacer(),
                  Row(
                    children: [
                      Text(
                        _accountTypeLabel(type),
                        style: TextStyle(
                            color: Colors.grey.shade600, fontSize: 11),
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
              ],
            ),
          ),
        );
      }).toList(),
    );
  }

  Widget _creditCardMetricRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Row(
        children: [
          Expanded(
            child: Text(label,
                style: TextStyle(color: Colors.grey.shade600, fontSize: 11)),
          ),
          Text(value,
              style:
                  const TextStyle(fontSize: 11, fontWeight: FontWeight.w700)),
        ],
      ),
    );
  }

  String _accountTypeLabel(String type) => switch (type) {
        'bank' => 'Bank account',
        'cash' => 'Cash',
        'wallet' => 'Digital wallet',
        'credit_card' => 'Credit card',
        'investment' => 'Investment',
        'loan' => 'Loan',
        'receivable' => 'Money lent',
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
        'loan' => Icons.request_quote_outlined,
        'receivable' => Icons.handshake_outlined,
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
    required this.creditLimitMinor,
    required this.statementClosingDay,
    required this.paymentDueDay,
  });

  final String name, type, visibility, currency;
  final int openingBalanceMinor;
  final String? institutionName, lastFour;
  final int? creditLimitMinor, statementClosingDay, paymentDueDay;
}

class _AccountDialog extends StatefulWidget {
  const _AccountDialog({required this.workspaceType});

  final String workspaceType;

  @override
  State<_AccountDialog> createState() => _AccountDialogState();
}

class _AccountDialogState extends State<_AccountDialog> {
  final _name = TextEditingController();
  final _institution = TextEditingController();
  final _lastFour = TextEditingController();
  final _balance = TextEditingController(text: '0');
  final _creditLimit = TextEditingController();

  String _type = 'bank';
  int _statementClosingDay = 1;
  int _paymentDueDay = 15;
  String _visibility = 'personal';
  String _currency = 'INR';
  String? _validationError;

  @override
  void initState() {
    super.initState();
    if (widget.workspaceType == 'family') _visibility = 'shared';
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
      _AccountInput(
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
                          value: _statementClosingDay,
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
                          value: _paymentDueDay,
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

class _EditAccountInput {
  const _EditAccountInput({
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

class _EditAccountDialog extends StatefulWidget {
  const _EditAccountDialog({required this.account});

  final Map<String, dynamic> account;

  @override
  State<_EditAccountDialog> createState() => _EditAccountDialogState();
}

class _EditAccountDialogState extends State<_EditAccountDialog> {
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
      _EditAccountInput(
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
    return AlertDialog(
      title: const Text('Edit account'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: _name,
                maxLength: 80,
                textCapitalization: TextCapitalization.words,
                decoration:
                    const InputDecoration(labelText: 'Account nickname'),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _institution,
                maxLength: 100,
                textCapitalization: TextCapitalization.words,
                decoration:
                    const InputDecoration(labelText: 'Bank / institution name'),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _lastFour,
                keyboardType: TextInputType.number,
                maxLength: 4,
                decoration: const InputDecoration(
                  labelText: 'Last 4 digits',
                  helperText: 'Never enter the full account number.',
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _openingBalance,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                  signed: true,
                ),
                decoration: InputDecoration(
                  labelText: 'Opening balance ($currency)',
                  helperText: type == 'credit_card'
                      ? 'Use a negative amount for an outstanding card balance.'
                      : 'Changing this changes the calculated balance; transactions remain unchanged.',
                ),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'Account type: ${_accountTypeLabelForDialog(type)} · Currency: $currency',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(_error!,
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.error)),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel')),
        FilledButton(onPressed: _save, child: const Text('Save changes')),
      ],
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

class _CreditCardSettingsInput {
  const _CreditCardSettingsInput({
    required this.creditLimitMinor,
    required this.statementClosingDay,
    required this.paymentDueDay,
  });

  final int creditLimitMinor;
  final int statementClosingDay;
  final int paymentDueDay;
}

class _CreditCardSettingsDialog extends StatefulWidget {
  const _CreditCardSettingsDialog({required this.existing});

  final Map<String, dynamic>? existing;

  @override
  State<_CreditCardSettingsDialog> createState() =>
      _CreditCardSettingsDialogState();
}

class _CreditCardSettingsDialogState extends State<_CreditCardSettingsDialog> {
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
      _CreditCardSettingsInput(
        creditLimitMinor: (limit * 100).round(),
        statementClosingDay: _statementClosingDay,
        paymentDueDay: _paymentDueDay,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Credit-card settings'),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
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
                  value: _statementClosingDay,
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
                  value: _paymentDueDay,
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
                  Text(
                    _error!,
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
            onPressed: _save,
            child: const Text('Save settings'),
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
      required this.description,
      required this.date});
  final String type, accountId, currency, category, description;
  final String? transferAccountId;
  final int amountMinor;
  final DateTime date;
}

/// What was read from a bill, to fill the form with.
class _TransactionPrefill {
  const _TransactionPrefill({
    required this.amountText,
    required this.date,
    required this.description,
    required this.category,
    required this.notice,
    this.otherAmountsMinor = const [],
  });
  final String amountText, description, category, notice;
  final DateTime date;
  final List<int> otherAmountsMinor;
}

class _TransactionDialog extends StatefulWidget {
  const _TransactionDialog({
    required this.accounts,
    required this.householdId,
    this.categories = const [],
    this.prefill,
  });
  final List<Map<String, dynamic>> accounts;
  final String householdId;
  final List<FinanceCategory> categories;
  final _TransactionPrefill? prefill;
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
  late DateTime _date;
  String? _error;
  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _date = DateTime(now.year, now.month, now.day);
    _accountId = widget.accounts.first['id'] as String;
    final prefill = widget.prefill;
    if (prefill != null) {
      _amount.text = prefill.amountText;
      _description.text = prefill.description;
      _category.text = prefill.category;
      _date = DateTime(prefill.date.year, prefill.date.month, prefill.date.day);
    }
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
                if (widget.prefill != null) ...[
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0xFF246BFD).withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(Icons.document_scanner_outlined,
                            size: 20, color: Color(0xFF246BFD)),
                        const SizedBox(width: 10),
                        Expanded(child: Text(widget.prefill!.notice)),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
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
                if ((widget.prefill?.otherAmountsMinor.length ?? 0) > 1) ...[
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text('Other amounts on the bill:',
                        style: TextStyle(
                            color: Colors.grey.shade700, fontSize: 12)),
                  ),
                  const SizedBox(height: 4),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Wrap(spacing: 8, runSpacing: 4, children: [
                      for (final minor in widget.prefill!.otherAmountsMinor)
                        ActionChip(
                          label: Text(minorToInputText(minor)),
                          onPressed: () => setState(
                              () => _amount.text = minorToInputText(minor)),
                        ),
                    ]),
                  ),
                ],
                const SizedBox(height: 12),
                InkWell(
                    onTap: () async {
                      final now = DateTime.now();
                      final picked = await showDatePicker(
                          context: context,
                          initialDate: _date,
                          firstDate: DateTime(2000),
                          lastDate: DateTime(now.year, now.month, now.day));
                      if (picked != null) setState(() => _date = picked);
                    },
                    child: InputDecorator(
                        decoration: const InputDecoration(
                            labelText: 'Date',
                            suffixIcon:
                                Icon(Icons.calendar_today_outlined, size: 18)),
                        child: Text(DateFormat('d MMM yyyy').format(_date)))),
                if (!transfer) ...[
                  const SizedBox(height: 12),
                  CategoryField(
                      controller: _category,
                      householdId: widget.householdId,
                      categories: widget.categories,
                      kind: _type == 'income' ? 'income' : 'expense',
                      hint: 'e.g. Groceries, Salary, Rent'),
                ],
                const SizedBox(height: 12),
                TextField(
                    controller: _description,
                    decoration: const InputDecoration(
                        labelText: 'Description (optional)')),
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  Text(_error!,
                      style:
                          TextStyle(color: Theme.of(context).colorScheme.error)),
                ],
              ]))),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel')),
        FilledButton(
            onPressed: () {
              final amount = double.tryParse(_amount.text.trim());
              String? problem;
              if (source == null) {
                problem = 'Choose an account.';
              } else if (amount == null || amount <= 0) {
                problem = 'Enter an amount greater than zero.';
              } else if (transfer && _targetId == null) {
                problem = 'Choose the account to transfer to.';
              } else if (!transfer && _category.text.trim().isEmpty) {
                problem = 'Enter a category, for example Groceries.';
              }
              if (problem != null) {
                setState(() => _error = problem);
                return;
              }
              if (source == null || amount == null) return;
              Navigator.pop(
                  context,
                  _TransactionInput(
                      type: _type,
                      accountId: _accountId!,
                      transferAccountId: transfer ? _targetId : null,
                      amountMinor: (amount * 100).round(),
                      currency: source['currency_code'] as String,
                      category: transfer ? 'Transfer' : _category.text.trim(),
                      description: _description.text.trim(),
                      date: _date));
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
