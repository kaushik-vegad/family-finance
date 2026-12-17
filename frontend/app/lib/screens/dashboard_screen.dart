import 'dart:async';

import '../models/money_format.dart';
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
import '../services/bill_service.dart';
import '../models/usage_ranking.dart';
import '../services/local_snapshot.dart';
import '../widgets/skeleton.dart';
import '../services/perf_log.dart';
import '../services/reminder_service.dart';
import 'statement_import_screen.dart';
import '../models/bill_category.dart';
import '../models/bill_parser.dart' show ParsedBill;
import '../models/credit_card_statement.dart' show minorToInputText;
import '../models/finance_category.dart';
import '../services/bill_picker.dart';
import '../services/category_service.dart';
import '../services/statement_import_service.dart';
import '../widgets/account_dialogs.dart';
import '../widgets/add_transaction_chooser.dart';
import '../widgets/category_breakdown_card.dart';
import '../widgets/dashboard_cards.dart';
import '../widgets/invite_dialog.dart';
import '../widgets/transaction_dialog.dart';
import '../models/credit_card_math.dart';
import '../services/investment_service.dart';
import '../services/recurring_transaction_service.dart';
import '../theme/app_theme.dart';
import '../widgets/finance_sidebar.dart';
import '../widgets/phone_nav_bar.dart';
import '../widgets/striped_bar_chart.dart';
import '../models/daily_totals.dart';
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
  final Map<String, int> _marketValues = <String, int>{};

  /// Searching and filtering accounts are both out of the way until wanted:
  /// the page should start with the accounts themselves.
  bool _accountSearchOpen = false;
  bool _accountFiltersOpen = false;

  /// What was read from the bill being added, kept until the transaction it
  /// belongs to exists.
  ParsedBill? _pendingBill;
  String? _pendingBillSource;

  /// True when each line of that bill becomes an entry of its own.
  bool _pendingBillPerItem = false;
  /// The workspace whose figures are on screen, or null before any arrive.
  /// Figures stay on screen while newer ones load, so a refresh never blanks
  /// the page; but they are shown only under the workspace they belong to.
  String? _shownHouseholdId;

  /// A refresh is under way behind figures already on screen.
  bool _refreshing = false;

  /// The accounts and categories this person uses most, for the add form.
  UsageRanking _usage = UsageRanking.empty;
  String? _usageFor;

  bool get _hasData =>
      _shownHouseholdId != null && _shownHouseholdId == _selectedHouseholdId;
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

    _refresh(postDueRecurring: true);
  }

  /// One entry for the whole bill, or one for each line? Both keep the bill
  /// itself, with its invoice number, against what they write.
  Future<bool?> _askHowToSaveBill(ParsedBill bill) async {
    final money = moneyFormat(_household?['base_currency']?.toString() ?? 'INR');
    final lines = bill.items.length;
    return showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('$lines lines on this bill'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('How would you like it recorded?'),
            const SizedBox(height: 12),
            for (final item in bill.items.take(4))
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        item.description,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 12.5, color: AppColors.inkSoft),
                      ),
                    ),
                    Text(money.format(item.amountMinor / 100),
                        style: const TextStyle(
                            fontSize: 12.5, color: AppColors.inkSoft)),
                  ],
                ),
              ),
            if (lines > 4)
              Text('and ${lines - 4} more',
                  style: const TextStyle(
                      fontSize: 12.5, color: AppColors.inkSoft)),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('One entry'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text('$lines separate entries'),
          ),
        ],
      ),
    );
  }

  /// What the app has done since it started, and what each step cost. Here
  /// so a slow phone can be looked at without a computer attached.
  Future<void> _showSpeedCheck() async {
    final report = perfReport();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Speed check'),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: SelectableText(
              report,
              style: const TextStyle(fontSize: 11.5, height: 1.5),
            ),
          ),
        ),
        actions: [
          TextButton.icon(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: report));
              if (dialogContext.mounted) {
                ScaffoldMessenger.of(dialogContext).showSnackBar(
                  const SnackBar(content: Text('Copied.')),
                );
              }
            },
            icon: const Icon(Icons.copy_rounded, size: 18),
            label: const Text('Copy'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Future<void> _loadProfileSummary() async {
    final user = _client.auth.currentUser;
    if (user == null) return;

    try {
      final profile = await timed(
          'profile name',
          () => _client
              .from('profiles')
              .select('display_name')
              .eq('id', user.id)
              .maybeSingle());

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

  /// Posts recurring items that have become due. Worth doing when the app
  /// starts or the person pulls to refresh, but not after every saved
  /// transaction: it writes to the database and only adds waiting.
  Future<void> _postDueRecurring() async {
    final household = _household;
    if (household == null) return;
    final ids = <String>{household['id'] as String};
    final personalId = _personalWorkspaceId;
    if (personalId != null) ids.add(personalId);
    var posted = 0;
    for (final id in ids) {
      posted += await timed(
          'recurring: post what is due', () => _recurringService.postDue(id));
    }
    if (posted > 0 && mounted) {
      _show('Posted $posted recurring '
          'transaction${posted == 1 ? '' : 's'}.');
      await _refresh();
    }
  }

  Future<void> _refresh({bool postDueRecurring = false}) async {
    final household = _household;
    final user = _client.auth.currentUser;
    if (household == null || user == null) return;
    // Show the last figures kept on the phone straight away, if the ones on
    // screen are not this workspace's.
    if (!_hasData) await _restoreSnapshot();
    if (!mounted) return;
    setState(() {
      _refreshing = true;
      _error = null;
    });


    try {
      final householdId = household['id'];
      final monthStart = DateFormat('yyyy-MM-dd').format(
        DateTime(DateTime.now().year, DateTime.now().month, 1),
      );

      // None of these depend on each other, so they go out together. One
      // after another they cost seven round trips, which is what made saving
      // a transaction feel slow on mobile data.
      final results = await timed('dashboard: all six queries', () => Future.wait([
        timed('  membership', () => _client
            .from('household_members')
            .select('role')
            .eq('household_id', householdId)
            .eq('user_id', user.id)
            .single()),
        timed('  account balances', () => _client
            .from('account_balances')
            .select(
                'id, household_id, name, account_type, visibility, owner_user_id, currency_code, opening_balance_minor, current_balance_minor, institution_name, last_four')
            .eq('household_id', householdId)
            .order('name')),
        timed('  credit cards', () => _client
            .from('credit_card_details')
            .select(
                'id, account_id, household_id, credit_limit_minor, statement_closing_day, payment_due_day, created_at, updated_at')
            .eq('household_id', householdId)),
        timed('  latest 100 transactions', () => _client
            .from('transactions')
            .select(
                'id, transaction_type, account_id, transfer_account_id, amount_minor, currency_code, category_name, description, transaction_date, created_by, reversal_of_id')
            .eq('household_id', householdId)
            .order('transaction_date', ascending: false)
            .limit(100)),
        timed('  this month', () => _client
            .from('transactions')
            .select(
                'id, transaction_type, amount_minor, currency_code, category_name, transaction_date, reversal_of_id')
            .eq('household_id', householdId)
            .gte('transaction_date', monthStart)
            .order('transaction_date', ascending: false)),
        timed('  reversals', () => _client
            .from('transactions')
            .select('reversal_of_id')
            .eq('household_id', householdId)
            .not('reversal_of_id', 'is', null)),
      ]));

      mark('dashboard: data in hand');
      // The person may have switched workspace while this was loading.
      if (!mounted || householdId != _selectedHouseholdId) return;
      final home = <String, dynamic>{
        'monthStart': monthStart,
        'membership': results[0],
        'accounts': results[1],
        'creditCards': results[2],
        'transactions': results[3],
        'monthly': results[4],
        'reversals': results[5],
      };
      setState(() {
        _applyHome(home, householdId as String);
        _refreshing = false;
      });
      // Kept for the next start, so it opens on these figures at once.
      unawaited(const LocalSnapshot()
          .save(user.id, 'home.$householdId', home));
      if (_usageFor != householdId) {
        unawaited(_loadUsage(householdId.toString()));
      }
      if (postDueRecurring) {
        // Also in the background: it writes, and anything it posts triggers
        // its own refresh.
        _postDueRecurring();
      }
      // Neither of these is awaited: they take several round trips each, and
      // the dashboard is useful before they arrive. Each one updates what it
      // owns when it is ready.
      _loadReminderBadge(household['id'] as String);
      _loadMarketValues(householdId as String);
    } catch (error) {
      if (!mounted) return;
      if (_hasData) {
        // Keep the figures on screen; say they could not be brought up to
        // date rather than replacing the page with an error.
        setState(() => _refreshing = false);
        _show('Could not refresh. Showing what was last loaded.');
        return;
      }
      setState(() {
        _error = error.toString();
        _refreshing = false;
      });
    }
  }

  /// Learns which accounts and categories this person uses most, from their
  /// own entries over the last 90 days. What was learned last time is used
  /// at once, so the add form never waits for this.
  Future<void> _loadUsage(String householdId) async {
    final user = _client.auth.currentUser;
    if (user == null) return;
    final snapshotName = 'usage.$householdId';
    if (_usageFor != householdId) {
      final kept = await const LocalSnapshot().load(user.id, snapshotName);
      if (kept is Map && mounted && householdId == _selectedHouseholdId) {
        try {
          setState(() {
            _usage = UsageRanking.fromJson(Map<String, dynamic>.from(kept));
            _usageFor = householdId;
          });
        } catch (_) {}
      }
    }
    try {
      final since = DateFormat('yyyy-MM-dd')
          .format(DateTime.now().subtract(UsageRanking.window));
      final rows = await timed(
          'usage: what you use most',
          () => _client
              .from('transactions')
              .select('transaction_type, account_id, category_name, '
                  'transaction_date, reversal_of_id')
              .eq('household_id', householdId)
              .eq('created_by', user.id)
              .gte('transaction_date', since)
              .limit(2000));
      final usage = UsageRanking.fromRows(
          [for (final row in rows) Map<String, dynamic>.from(row)]);
      if (!mounted || householdId != _selectedHouseholdId) return;
      setState(() {
        _usage = usage;
        _usageFor = householdId;
      });
      unawaited(
          const LocalSnapshot().save(user.id, snapshotName, usage.toJson()));
    } catch (_) {
      // The form still works, with the accounts in their usual order.
    }
  }

  /// The outline to show while a section's first figures load.
  static SkeletonLayout _skeletonFor(FinanceSection section) {
    switch (section) {
      case FinanceSection.dashboard:
        return SkeletonLayout.home;
      case FinanceSection.transactions:
      case FinanceSection.accounts:
        return SkeletonLayout.list;
      case FinanceSection.budget:
        return SkeletonLayout.cards;
      default:
        return SkeletonLayout.report;
    }
  }

  String _monthStart() => DateFormat('yyyy-MM-dd')
      .format(DateTime(DateTime.now().year, DateTime.now().month, 1));

  /// Puts the Home figures on screen from what the six queries returned,
  /// whether they came from the network or were kept on the phone.
  void _applyHome(Map<String, dynamic> home, String householdId) {
    final membership = Map<String, dynamic>.from(home['membership'] as Map);
    final accountRows = home['accounts'] as List<dynamic>;
    final creditCardRows = home['creditCards'] as List<dynamic>;
    final transactionRows = home['transactions'] as List<dynamic>;
    final monthlyRows = home['monthly'] as List<dynamic>;
    final reversalRows = home['reversals'] as List<dynamic>;

    final creditCardDetailsByAccount = <String, Map<String, dynamic>>{
      for (final row in creditCardRows)
        (row as Map)['account_id'].toString(): Map<String, dynamic>.from(row),
    };
    final reversedIds = reversalRows
        .map((row) => (row as Map)['reversal_of_id']?.toString())
        .whereType<String>()
        .toSet();

    _role = membership['role'] as String?;
    _accounts = [
      for (final row in accountRows)
        () {
          final account = Map<String, dynamic>.from(row as Map);
          final accountId = account['id'].toString();
          final market = account['account_type'] == 'investment'
              ? _marketValues[accountId]
              : null;
          return <String, dynamic>{
            ...account,
            'book_balance_minor': account['current_balance_minor'],
            if (market != null) 'current_balance_minor': market,
            'credit_card_details': creditCardDetailsByAccount[accountId],
          };
        }(),
    ];
    _transactions = [
      for (final row in transactionRows) Map<String, dynamic>.from(row as Map)
    ];
    _monthlyTransactions = [
      for (final row in monthlyRows) Map<String, dynamic>.from(row as Map)
    ];
    _reversedTransactionIds
      ..clear()
      ..addAll(reversedIds);
    _shownHouseholdId = householdId;
  }

  /// The last Home figures kept on the phone for this person and workspace,
  /// put on screen while the fresh ones load.
  Future<void> _restoreSnapshot() async {
    final user = _client.auth.currentUser;
    final householdId = _selectedHouseholdId;
    if (user == null || householdId == null) return;
    final kept = await const LocalSnapshot().load(user.id, 'home.$householdId');
    if (kept is! Map || !mounted) return;
    // Arrived meanwhile, or the person moved on to another workspace.
    if (_hasData || householdId != _selectedHouseholdId) return;
    final home = Map<String, dynamic>.from(kept);
    // A new month has begun: last month's "this month" would mislead.
    if (home['monthStart'] != _monthStart()) return;
    try {
      setState(() {
        _applyHome(home, householdId);
      });
      mark('dashboard: last figures shown from the phone');
    } catch (_) {
      // A snapshot that cannot be read is simply not used.
    }
  }

  /// What investments are worth today. Several queries, so it runs after the
  /// dashboard is on screen and only refreshes the balances it affects.
  Future<void> _loadMarketValues(String householdId) async {
    if (!_accounts.any((account) => account['account_type'] == 'investment')) {
      return;
    }
    try {
      final values = await timed('investment values (several queries)',
          () => InvestmentService().latestValues(householdId));
      if (!mounted || values.isEmpty) return;
      setState(() {
        _marketValues
          ..clear()
          ..addAll(values);
        _accounts = [
          for (final account in _accounts)
            if (account['account_type'] == 'investment' &&
                values[account['id'].toString()] != null)
              {
                ...account,
                'current_balance_minor': values[account['id'].toString()],
              }
            else
              account,
        ];
      });
    } catch (_) {
      // Values are a nicety: without them balances stay as they are.
    }
  }

  Future<void> _loadReminderBadge(String householdId) async {
    try {
      final data = await timed('reminders (several queries)',
          () => ReminderService().load(householdId, _accounts));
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
      return moneyFormat(currency, decimalDigits: 2)
          .format(value);
    } catch (_) {
      return '$currency ${value.toStringAsFixed(2)}';
    }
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

  /// Accounts you can actually spend from: bank, cash and wallet.
  static const _spendableTypes = {'bank', 'cash', 'wallet'};

  int _spendableBalance(List<Map<String, dynamic>> accounts) =>
      accounts.fold<int>(
        0,
        (sum, account) =>
            _spendableTypes.contains(account['account_type']?.toString())
                ? sum + ((account['current_balance_minor'] as num?)?.toInt() ?? 0)
                : sum,
      );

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

  /// This month's totals per category, for income or expenses.
  List<BreakdownItem> _monthCategoryTotals(String type, String currency) {
    final now = DateTime.now();
    final monthStart = DateTime(now.year, now.month, 1);
    final totals = <String, int>{};
    for (final row in _monthlyTransactions) {
      if (row['transaction_type'] != type ||
          row['currency_code'] != currency ||
          row['reversal_of_id'] != null ||
          _reversedTransactionIds.contains(row['id']?.toString())) {
        continue;
      }
      final date = DateTime.tryParse(row['transaction_date']?.toString() ?? '');
      if (date == null || date.isBefore(monthStart)) continue;
      final raw = row['category_name']?.toString().trim();
      final name = raw == null || raw.isEmpty ? 'Uncategorised' : raw;
      totals[name] =
          (totals[name] ?? 0) + (row['amount_minor'] as num).toInt();
    }
    return [
      for (final entry in totals.entries) BreakdownItem(entry.key, entry.value),
    ];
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
    final result = await showDialog<AccountInput>(
      context: context,
      builder: (_) => AccountDialog(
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

    final result = await showDialog<EditAccountInput>(
      context: context,
      builder: (_) => EditAccountDialog(account: account),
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
    final result = await showDialog<CreditCardSettingsInput>(
      context: context,
      builder: (_) => CreditCardSettingsDialog(existing: existing),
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
    final categories = await CategoryService()
        .loadOrSeed(householdId, canWrite: _role != 'viewer');
    if (!mounted) return;

    // The form opens straight away. The camera button on it reads a bill and
    // opens the form again with everything filled in.
    TransactionPrefill? prefill;
    TransactionInput? result;
    _pendingBill = null;
    while (result == null) {
      final answer = await showDialog<Object>(
        context: context,
        builder: (_) => TransactionDialog(
          accounts: _accounts,
          householdId: householdId,
          categories: categories,
          prefill: prefill,
          canScanBill: true,
          usage: _usageFor == householdId ? _usage : UsageRanking.empty,
        ),
      );
      if (answer == null || !mounted) return;
      if (answer == kScanBillRequested) {
        final choice = await showBillSourceChooser(context,
            canReadPhotos: picker.canReadPhotos);
        if (choice == null || !mounted) continue;
        final scanned = await _readBill(picker, choice, householdId, categories);
        if (!mounted) return;
        // Nothing read: the form opens again with whatever was there before.
        if (scanned != null) prefill = scanned;
        continue;
      }
      result = answer as TransactionInput;
    }
    final input = result;

    if (prefill != null && !await _confirmNotDuplicate(householdId, result)) {
      return;
    }
    try {
      final row = <String, dynamic>{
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
      };
      final bill = _pendingBill;
      if (bill != null && _pendingBillPerItem) {
        // One entry for each line, all pointing at the same bill.
        _pendingBill = null;
        final written = await timed(
            'save bill as separate entries',
            () => BillService().saveAsSeparateEntries(
                  householdId: householdId,
                  accountId: input.accountId,
                  currency: input.currency,
                  date: input.date,
                  totalMinor: input.amountMinor,
                  fallbackCategory: input.category,
                  shopName: input.description.isEmpty
                      ? (bill.merchant ?? 'Bill')
                      : input.description,
                  bill: bill,
                  source: _pendingBillSource ?? 'pdf',
                ));
        if (written > 0) {
          _show('Saved $written entries from this bill.');
        } else {
          _show('Could not save the lines separately.');
        }
      } else if (bill == null) {
        await timed('save transaction',
            () => _client.from('transactions').insert(row));
      } else {
        // Keep the bill itself with the transaction: the shop, the invoice
        // number, the tax and what was bought.
        final saved = await _client
            .from('transactions')
            .insert(row)
            .select('id')
            .single();
        _pendingBill = null;
        await BillService().saveForTransaction(
          transactionId: saved['id'].toString(),
          householdId: householdId,
          accountId: result.accountId,
          bill: bill,
          source: _pendingBillSource ?? 'pdf',
        );
      }
      // The entry is stored: say so now, and let Home catch up in the
      // background rather than holding the person on a reload.
      if (bill == null || !_pendingBillPerItem) _show('Saved.');
      unawaited(_refresh());
      // The new entry counts towards what is used most.
      unawaited(_loadUsage(householdId));
    } on PostgrestException catch (error) {
      _show(error.message);
    } catch (error) {
      _show('Could not save transaction: $error');
    }
  }

  /// Picks a bill, reads it on the device and returns what was found, ready
  /// to fill the transaction form. Returns null if the person backed out or
  /// the bill could not be read (they are told why).
  Future<TransactionPrefill?> _readBill(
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
      builder: (_) => PopScope(
        canPop: false,
        child: _ReadingBillCard(
          fromPhoto: choice != AddTransactionChoice.uploadPdf,
        ),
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
    _pendingBill = bill;
    _pendingBillSource =
        choice == AddTransactionChoice.uploadPdf ? 'pdf' : 'photo';
    if (bill == null) {
      _show(problem ?? 'Could not read the bill.');
      return null;
    }

    // A bill with several lines can be kept as one entry or recorded line by
    // line. Asked once, here, rather than buried in the form.
    _pendingBillPerItem = false;
    if (bill.items.length >= 2 && mounted) {
      _pendingBillPerItem = await _askHowToSaveBill(bill) ?? false;
      if (!mounted) return null;
    }

    final rules = (await StatementImportService().loadRules(householdId)).rules;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final billDate = bill.date;
    return TransactionPrefill(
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
        if (bill.items.isNotEmpty && !_pendingBillPerItem)
          '${bill.items.length} lines were read and will be kept with it.',
        if (_pendingBillPerItem)
          'Saving will write ${bill.items.length} separate entries, one for '
              'each line, all from this bill.',
      ].join(' '),
    );
  }

  /// Warns when an expense with the same amount and date is already in the
  /// account. Returns true to go ahead and save.
  Future<bool> _confirmNotDuplicate(
      String householdId, TransactionInput result) async {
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
    final result = await showDialog<InviteInput>(
        context: context, builder: (_) => const InviteDialog());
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
                  initialValue: currency,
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
                          DropdownMenuItem(
                              value: code, child: Text(currencyLabel(code))))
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
            if (id != null && name != null && name.trim().isNotEmpty) {
              names[id] = name;
            }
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
      // Transactions may have been added or reversed while that screen was
      // open, so balances here are stale until we read them again.
      await _refresh();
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
        onRefresh: () => _refresh(postDueRecurring: true),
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
    return RefreshIndicator(
      onRefresh: () => _refresh(postDueRecurring: true),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1180),
          child: ListView(
            key: const PageStorageKey<String>('dashboard-page-list'),
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 100),
            children: [
              _summarySection(currency),
              const SizedBox(height: 14),
              _netWorthCard(currency),
              const SizedBox(height: 14),
              _spendingCard(currency),
              const SizedBox(height: 22),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('Where your money went',
                      style: Theme.of(context)
                          .textTheme
                          .titleLarge
                          ?.copyWith(fontWeight: FontWeight.bold)),
                  TextButton.icon(
                    onPressed: _openTransactions,
                    icon: const Icon(Icons.arrow_forward, size: 16),
                    label: const Text('All transactions'),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              if (_transactions.isEmpty)
                const EmptyCard(
                  icon: Icons.receipt_long_outlined,
                  title: 'Nothing recorded yet',
                  message:
                      'Your income, expenses and transfers will appear here.',
                )
              else
                CategoryBreakdownCard(
                  title: 'This month by category',
                  periodLabel: DateFormat('MMMM yyyy').format(DateTime.now()),
                  income: _monthCategoryTotals('income', currency),
                  expenses: _monthCategoryTotals('expense', currency),
                  money: (minor) => _money(minor, currency),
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
      onRefresh: () => _refresh(postDueRecurring: true),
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
                        ScreenTitle(title: 'Accounts', subtitle: 'Manage the personal and shared accounts in this household.'),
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
              _statRow([
                ('Total', '${accounts.length}',
                    Icons.account_balance_wallet_outlined, AppColors.violet),
                (
                  'Personal',
                  '${accounts.where((account) => account['visibility'] == 'personal').length}',
                  Icons.person_outline,
                  AppColors.positive
                ),
                (
                  'Shared',
                  '${accounts.where((account) => account['visibility'] == 'shared').length}',
                  Icons.groups_outlined,
                  AppColors.violet
                ),
              ]),
              if (currencies.isNotEmpty) ...[
                const SizedBox(height: 14),
                _statRow([
                  for (final currency in currencies)
                    (
                      'Balance · $currency',
                      _money(
                          _totalBalance(accounts
                              .where((account) =>
                                  account['currency_code'] == currency)
                              .toList()),
                          currency),
                      Icons.payments_outlined,
                      AppColors.violet
                    ),
                ]),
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
                    style: TextStyle(color: AppColors.inkSoft),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              SoftCard(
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
                    // The search box belongs to the magnifier in the bar; the
                    // rest of the filters stay folded away until wanted.
                    if (_accountSearchOpen) ...[
                      const SizedBox(height: 12),
                      TextField(
                        controller: _accountSearchController,
                        autofocus: true,
                        onChanged: (value) =>
                            setState(() => _accountSearch = value),
                        decoration: InputDecoration(
                          hintText:
                              'Name, bank, last 4 digits or currency',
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
                      ),
                    ],
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        style: TextButton.styleFrom(
                          padding: EdgeInsets.zero,
                          alignment: Alignment.centerLeft,
                        ),
                        onPressed: () => setState(() =>
                            _accountFiltersOpen = !_accountFiltersOpen),
                        icon: Icon(
                            _accountFiltersOpen
                                ? Icons.expand_less
                                : Icons.tune_rounded,
                            size: 18),
                        label: Text(_accountFiltersOpen
                            ? 'Hide filters'
                            : 'Filters'),
                      ),
                    ),
                    if (_accountFiltersOpen) ...[
                      const SizedBox(height: 10),
                      DropdownButtonFormField<String>(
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
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 16),
              if (accounts.isEmpty)
                const EmptyCard(
                  icon: Icons.account_balance_outlined,
                  title: 'No accounts yet',
                  message:
                      'Add a bank, cash, wallet or other account to begin.',
                )
              else if (visibleAccounts.isEmpty)
                const EmptyCard(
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

  /// Small tiles, as many to a line as fit: three on a phone, so the page
  /// starts with the accounts rather than with a screenful of counters.
  Widget _statRow(List<(String, String, IconData, Color)> tiles) {
    if (tiles.isEmpty) return const SizedBox.shrink();
    return LayoutBuilder(
      builder: (context, box) {
        const gap = 10.0;
        final columns = box.maxWidth >= 720
            ? tiles.length.clamp(1, 4)
            : (tiles.length >= 3 ? 3 : tiles.length);
        final width = (box.maxWidth - gap * (columns - 1)) / columns;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (final tile in tiles)
              SizedBox(
                width: width,
                child: _accountStatCard(
                    tile.$1, tile.$2, tile.$3, tile.$4),
              ),
          ],
        );
      },
    );
  }

  Widget _accountStatCard(
    String label,
    String value,
    IconData icon,
    Color tint,
  ) {
    return SoftCard(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 26,
                height: 26,
                decoration: BoxDecoration(
                  color: tint.withValues(alpha: 0.11),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(icon, color: tint, size: 15),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        color: AppColors.inkSoft, fontSize: 11.5)),
              ),
            ],
          ),
          const SizedBox(height: 7),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              maxLines: 1,
              style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  color: AppColors.ink),
            ),
          ),
        ],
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
        color: selected ? AppColors.violet : AppColors.inkSoft,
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
                    foregroundColor: AppColors.violet,
                    child: Icon(section.icon, size: 30),
                  ),
                  const SizedBox(height: 18),
                  Text(section.title,
                      style: Theme.of(context)
                          .textTheme
                          .headlineSmall
                          ?.copyWith(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 8),
                  Text(section.description,
                      textAlign: TextAlign.center,
                      style: TextStyle(color: AppColors.inkSoft)),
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

  String _avatarInitial() {
    final name = (_profileDisplayName?.isNotEmpty == true
            ? _profileDisplayName!
            : (_client.auth.currentUser?.email ?? 'U'))
        .trim();
    return name.isEmpty ? 'U' : name.substring(0, 1).toUpperCase();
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
    final isPhone = MediaQuery.sizeOf(context).width < 700;

    return GradientBackdrop(
        child: Scaffold(
      backgroundColor: Colors.transparent,
      bottomNavigationBar: isPhone
          ? PhoneNavBar(
              selectedSection: _activeSection,
              onSelected: _selectSection,
            )
          : null,
      appBar: AppBar(
        title: const Text('Family Finance',
            style: TextStyle(fontWeight: FontWeight.bold)),
        actions: [
          if (_households.length > 1)
            Container(
              margin: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
              padding: const EdgeInsets.only(left: 14, right: 8),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.85),
                borderRadius: BorderRadius.circular(99),
                border: Border.all(color: AppColors.outline),
              ),
              child: DropdownButtonHideUnderline(
              child: DropdownButton<String>(
                focusColor: Colors.transparent,
                borderRadius: BorderRadius.circular(18),
                dropdownColor: Colors.white,
                style: const TextStyle(
                    color: AppColors.ink,
                    fontSize: 14,
                    fontWeight: FontWeight.w600),
                value: _households
                        .any((item) => item['id'] == _selectedHouseholdId)
                    ? _selectedHouseholdId
                    : null,
                hint: const Text('Workspace'),
                items: _households.map((item) {
                  final isPersonal = item['workspace_type'] == 'personal';
                  return DropdownMenuItem<String>(
                    value: item['id'] as String,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 150),
                      child: Text(
                        '${isPersonal ? 'Personal' : 'Family'} · ${item['name']}',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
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
            ),
            )
          else if (household != null && !isPhone)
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
          if (_activeSection == FinanceSection.accounts)
            IconButton(
              tooltip: _accountSearchOpen ? 'Close search' : 'Search accounts',
              onPressed: () {
                setState(() {
                  _accountSearchOpen = !_accountSearchOpen;
                  if (!_accountSearchOpen) {
                    _accountSearchController.clear();
                    _accountSearch = '';
                  }
                });
              },
              icon: Icon(
                  _accountSearchOpen ? Icons.search_off : Icons.search),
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
          if (!isPhone)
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
              if (value == 'speed') await _showSpeedCheck();
              if (value == 'signout') await _client.auth.signOut();
            },
            itemBuilder: (_) => [
              PopupMenuItem<String>(
                enabled: false,
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                child: Row(
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      alignment: Alignment.center,
                      decoration: const BoxDecoration(
                        gradient: AppGradients.primary,
                        shape: BoxShape.circle,
                      ),
                      child: Text(
                        _avatarInitial(),
                        style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w700,
                            fontSize: 16),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Flexible(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            _profileDisplayName?.isNotEmpty == true
                                ? _profileDisplayName!
                                : 'My Account',
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 15,
                                color: AppColors.ink),
                          ),
                          Text(_client.auth.currentUser?.email ?? '',
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  fontSize: 12, color: AppColors.inkSoft)),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const PopupMenuDivider(height: 8),
              const PopupMenuItem(
                value: 'create_family',
                child: ListTile(
                  leading: Icon(Icons.add_home_work_outlined),
                  title: Text('Create Family Workspace'),
                  contentPadding: EdgeInsets.zero,
                  iconColor: AppColors.violet,
                ),
              ),
              const PopupMenuItem(
                value: 'join_family',
                child: ListTile(
                  leading: Icon(Icons.group_add_outlined),
                  title: Text('Join Family Workspace'),
                  contentPadding: EdgeInsets.zero,
                  iconColor: AppColors.violet,
                ),
              ),
              if (canInvite)
                const PopupMenuItem(
                  value: 'invite',
                  child: ListTile(
                    leading: Icon(Icons.person_add_outlined),
                    title: Text('Invite family member'),
                    contentPadding: EdgeInsets.zero,
                  iconColor: AppColors.violet,
                  ),
                ),
              if (canManageFamily)
                const PopupMenuItem(
                  value: 'members',
                  child: ListTile(
                    leading: Icon(Icons.manage_accounts_outlined),
                    title: Text('Manage members'),
                    contentPadding: EdgeInsets.zero,
                  iconColor: AppColors.violet,
                  ),
                ),
              const PopupMenuDivider(height: 8),
              const PopupMenuItem(
                value: 'settings',
                child: ListTile(
                  leading: Icon(Icons.settings_outlined),
                  title: Text('Settings'),
                  contentPadding: EdgeInsets.zero,
                  iconColor: AppColors.violet,
                ),
              ),
              const PopupMenuItem(
                value: 'speed',
                child: ListTile(
                  leading: Icon(Icons.speed_rounded),
                  title: Text('Speed check'),
                  contentPadding: EdgeInsets.zero,
                  iconColor: AppColors.violet,
                ),
              ),
              const PopupMenuDivider(height: 8),
              const PopupMenuItem(
                value: 'signout',
                child: ListTile(
                  leading: Icon(Icons.logout),
                  title: Text('Sign out'),
                  contentPadding: EdgeInsets.zero,
                  iconColor: AppColors.negative,
                  textColor: AppColors.negative,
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
              : FloatingActionButton(
                  onPressed: _addTransaction,
                  tooltip: 'Add transaction',
                  child: const Icon(Icons.add, size: 28),
                ),
      body: LayoutBuilder(
          builder: (context, constraints) {
            final compactSidebar = constraints.maxWidth < 1050;
            // A spinner only when there is nothing yet to show. Once figures
            // are on screen they stay there while newer ones load, under a
            // thin line along the top.
            final Widget content = !_hasData
                ? (_error != null
                    ? ErrorPanel(message: _error!, onRetry: _refresh)
                    : SkeletonPage(_skeletonFor(_activeSection)))
                : Stack(
                    children: [
                      Positioned.fill(
                        child: _sectionContent(
                          currency: currency,
                          isWide: constraints.maxWidth > 1050,
                        ),
                      ),
                      if (_refreshing)
                        const Positioned(
                          top: 0,
                          left: 0,
                          right: 0,
                          child: LinearProgressIndicator(minHeight: 2),
                        ),
                    ],
                  );
            if (isPhone) return content;
            return Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                FinanceSidebar(
                  selectedSection: _activeSection,
                  compact: compactSidebar,
                  onSelected: _selectSection,
                ),
                const VerticalDivider(
                    width: 1, thickness: 1, color: AppColors.outline),
                Expanded(child: content),
              ],
            );
          },
        ),
    ));
  }

  Widget _summarySection(String currency) {
    final income = _monthTotal('income', currency);
    final expenses = _monthTotal('expense', currency);
    final reversals = _monthReversalTotal(currency);
    final accounts =
        _accounts.where((row) => row['currency_code'] == currency).toList();
    final household = _household;
    final isFamily = household?['workspace_type'] == 'family';

    final hero = Container(
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        gradient: AppGradients.hero,
        borderRadius: BorderRadius.circular(28),
        boxShadow: const [
          BoxShadow(
            color: Color(0x406366F1),
            blurRadius: 30,
            offset: Offset(0, 14),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  household?['name'] as String? ?? 'My household',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      color: Colors.white,
                      fontSize: 14,
                      fontWeight: FontWeight.w600),
                ),
              ),
              Text(isFamily ? 'Family' : 'Personal',
                  style: const TextStyle(
                      color: Colors.white,
                      fontSize: 13,
                      fontWeight: FontWeight.w500)),
            ],
          ),
          const SizedBox(height: 18),
          Text('Money you can spend · ${currencyLabel(currency)}',
              style: const TextStyle(color: Colors.white, fontSize: 13)),
          const SizedBox(height: 4),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              _money(_spendableBalance(accounts), currency),
              style: const TextStyle(
                  color: Colors.white,
                  fontSize: 34,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.4),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'In your bank, cash and wallet accounts',
            style: TextStyle(
                color: Colors.white.withValues(alpha: 0.85), fontSize: 12),
          ),
        ],
      ),
    );

    final net = income - expenses;

    Widget figure(String label, int minor, Color color) => Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label,
                  style: const TextStyle(
                      color: AppColors.inkSoft, fontSize: 12)),
              const SizedBox(height: 4),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  _money(minor, currency),
                  style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                      color: color),
                ),
              ),
            ],
          ),
        );

    final monthCard = SoftCard(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const CardTitle('This month'),
          const SizedBox(height: 14),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              figure('Money in', income, AppColors.skyText),
              const SizedBox(width: 12),
              figure('Money out', expenses, AppColors.pinkText),
              const SizedBox(width: 12),
              figure(net < 0 ? 'Short by' : 'Left over', net.abs(),
                  net < 0 ? AppColors.negative : AppColors.positive),
            ],
          ),
          if (reversals != 0) ...[
            const SizedBox(height: 12),
            Text('Reversed this month: ${_money(reversals, currency)}',
                style: const TextStyle(
                    color: AppColors.inkSoft, fontSize: 12)),
          ],
        ],
      ),
    );

    return LayoutBuilder(builder: (context, constraints) {
      if (constraints.maxWidth > 700) {
        return IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(flex: 5, child: hero),
              const SizedBox(width: 14),
              Expanded(flex: 6, child: monthCard),
            ],
          ),
        );
      }
      return Column(
        children: [
          hero,
          const SizedBox(height: 14),
          monthCard,
        ],
      );
    });
  }

  Widget _netWorthCard(String currency) {
    final accounts =
        _accounts.where((row) => row['currency_code'] == currency).toList();
    var assets = 0;
    var liabilities = 0;
    for (final account in accounts) {
      final balance = (account['current_balance_minor'] as num?)?.toInt() ?? 0;
      if (balance >= 0) {
        assets += balance;
      } else {
        liabilities += -balance;
      }
    }
    final netWorth = assets - liabilities;
    final total = assets + liabilities;
    final assetShare = total == 0 ? 1.0 : assets / total;
    return SoftCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const CardTitle('Net worth'),
          const SizedBox(height: 8),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              _money(netWorth, currency),
              style: TextStyle(
                fontSize: 32,
                fontWeight: FontWeight.w700,
                color: netWorth < 0 ? AppColors.negative : AppColors.skyText,
              ),
            ),
          ),
          const SizedBox(height: 14),
          ClipRRect(
            borderRadius: BorderRadius.circular(99),
            child: SizedBox(
              height: 10,
              child: Row(
                children: [
                  Expanded(
                    flex: (assetShare * 1000).round().clamp(1, 1000),
                    child: const DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          colors: [AppColors.sky, AppColors.violetSoft],
                        ),
                      ),
                    ),
                  ),
                  if (liabilities > 0)
                    Expanded(
                      flex: ((1 - assetShare) * 1000).round().clamp(1, 1000),
                      child: const ColoredBox(color: AppColors.pink),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              _legend('Assets', _money(assets, currency), AppColors.violetSoft),
              _legend('Liabilities', _money(liabilities, currency),
                  AppColors.pink),
            ],
          ),
        ],
      ),
    );
  }

  Widget _legend(String label, String value, Color color) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6,
            height: 28,
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(3),
            ),
          ),
          const SizedBox(width: 8),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label,
                  style: const TextStyle(
                      fontSize: 12, color: AppColors.inkSoft)),
              Text(value,
                  style: const TextStyle(
                      fontSize: 14, fontWeight: FontWeight.w600)),
            ],
          ),
        ],
      );

  /// Short amount for a chart axis, e.g. ₹2.4K or ₹1.2 L.
  String _shortMoney(int minor, String currency) {
    final v = minor.abs() / 100;
    final sym = currencySymbol(currency);
    String n(double x) {
      final t = x.toStringAsFixed(x >= 100 ? 0 : (x >= 10 ? 1 : 2));
      return t.contains('.')
          ? t.replaceAll(RegExp(r'0+$'), '').replaceAll(RegExp(r'\.$'), '')
          : t;
    }

    if (currency == 'INR') {
      if (v >= 10000000) return '$sym${n(v / 10000000)} Cr';
      if (v >= 100000) return '$sym${n(v / 100000)} L';
    } else if (v >= 1000000) {
      return '$sym${n(v / 1000000)}M';
    }
    if (v >= 1000) return '$sym${n(v / 1000)}K';
    return '$sym${v.round()}';
  }

  Widget _spendingCard(String currency) {
    final now = DateTime.now();
    final daily = dailyTotalsMinor(
      rows: _monthlyTransactions,
      month: now,
      type: 'expense',
      currency: currency,
      reversedIds: _reversedTransactionIds,
    );
    final income = _monthTotal('income', currency);
    final expenses = _monthTotal('expense', currency);
    final String insight;
    if (expenses == 0) {
      insight = 'No spending recorded this month yet.';
    } else if (income > 0) {
      final percent = (expenses * 100 / income).round();
      insight = 'You have spent $percent% of this month\'s income so far.';
    } else {
      insight = 'No income recorded this month to compare with.';
    }
    return SoftCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const CardTitle('Spending this month'),
          const SizedBox(height: 14),
          StripedBarChart(
            values: daily,
            color: AppColors.pink,
            height: 170,
            semanticsLabel: 'Bar chart of spending for each day this month',
            amountLabel: (value) => _shortMoney(value.round(), currency),
            bottomLabels: [
              for (var day = 1; day <= daily.length; day++) '$day',
            ],
            tooltipBuilder: (index, value) {
              final date = DateTime(now.year, now.month, index + 1);
              final spent = _money(value.round(), currency);
              return '${DateFormat('EEE, d MMM').format(date)} · '
                  '${value <= 0 ? 'nothing spent' : spent}';
            },
          ),
          const Divider(height: 24),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.only(top: 2),
                child: Icon(Icons.auto_awesome,
                    size: 18, color: AppColors.violetSoft),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(insight,
                    style: const TextStyle(
                        fontSize: 14, color: AppColors.inkSoft)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _accountGrid(
    bool isWide, {
    List<Map<String, dynamic>>? accounts,
  }) {
    final columns = isWide ? 3 : 1;
    final visibleAccounts = accounts ?? _accounts;

    return LayoutBuilder(builder: (context, constraints) {
      const gap = 12.0;
      final tileWidth =
          (constraints.maxWidth - gap * (columns - 1)) / columns;
      return Wrap(
      spacing: gap,
      runSpacing: gap,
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
        final tint = isShared ? AppColors.violet : AppColors.skyText;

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


        final canManageCard = isCreditCard && _canManageCreditCardDetails;

        return SizedBox(
          width: tileWidth,
          child: Card(
          clipBehavior: Clip.antiAlias,
          elevation: 3,
          shadowColor: const Color(0x336366F1),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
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
                    style: TextStyle(color: AppColors.inkSoft, fontSize: 12),
                  )
                else
                  Text(
                    _accountTypeLabel(type),
                    style: TextStyle(color: AppColors.inkSoft, fontSize: 12),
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
                              backgroundColor: AppColors.outline,
                              color: utilization > 1
                                  ? Colors.red
                                  : utilization >= 0.8
                                      ? Colors.orange
                                      : AppColors.positive,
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
                                : AppColors.inkSoft,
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
                              color: AppColors.negative,
                              fontSize: 11,
                              fontWeight: FontWeight.w700),
                        ),
                      ),
                    Text(
                      'Statement day ${cardDetails['statement_closing_day']} · Due day ${cardDetails['payment_due_day']}',
                      style:
                          TextStyle(color: AppColors.inkSoft, fontSize: 11),
                    ),
                  ],
                  const SizedBox(height: 10),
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
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Text(
                        _accountTypeLabel(type),
                        style: TextStyle(
                            color: AppColors.inkSoft, fontSize: 11),
                      ),
                      const Spacer(),
                      Text(
                        currency,
                        style: TextStyle(
                          color: AppColors.inkSoft,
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
          ),
        );
      }).toList(),
      );
    });
  }

  Widget _creditCardMetricRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Row(
        children: [
          Expanded(
            child: Text(label,
                style: TextStyle(color: AppColors.inkSoft, fontSize: 11)),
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

/// Shown while a bill is read: what is happening and that it is still going,
/// rather than a bare spinner over a dimmed screen.
class _ReadingBillCard extends StatelessWidget {
  const _ReadingBillCard({required this.fromPhoto});

  final bool fromPhoto;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Material(
        color: Colors.transparent,
        child: Container(
          width: 300,
          padding: const EdgeInsets.fromLTRB(22, 24, 22, 22),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(24),
            boxShadow: appCardShadow,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 54,
                height: 54,
                decoration: const BoxDecoration(
                  gradient: AppGradients.primary,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  fromPhoto
                      ? Icons.document_scanner_outlined
                      : Icons.picture_as_pdf_outlined,
                  color: Colors.white,
                  size: 26,
                ),
              ),
              const SizedBox(height: 16),
              const Text(
                'Reading your bill',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  color: AppColors.ink,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                fromPhoto
                    ? 'Finding the shop, the date, the total and each line. '
                        'The photo stays on your phone.'
                    : 'Finding the shop, the date, the total and each line.',
                textAlign: TextAlign.center,
                style: const TextStyle(
                    color: AppColors.inkSoft, fontSize: 13, height: 1.4),
              ),
              const SizedBox(height: 18),
              ClipRRect(
                borderRadius: BorderRadius.circular(99),
                child: const LinearProgressIndicator(minHeight: 5),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
