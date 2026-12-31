import 'dart:async';

import '../models/money_format.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'transactions_screen.dart';
import 'account_screen.dart';
import '../models/net_worth_history.dart';
import '../services/net_worth_service.dart';
import 'credit_card_statements_screen.dart';
import 'recurring_screen.dart';
import 'categories_screen.dart';
import 'forecast_screen.dart';
import 'investments_screen.dart';
import 'household_setup_screen.dart';
import 'loans_screen.dart';
import 'net_worth_screen.dart';
import 'reminders_screen.dart';
import '../models/cash_forecast.dart' show forecastDate;
import '../models/recurring_transaction.dart' show firstRepeatDate;
import '../models/reminders.dart';
import '../services/bill_service.dart';
import '../services/on_device_ai.dart';
import '../models/usage_ranking.dart';
import '../models/app_release.dart';
import '../services/app_release_service.dart';
import '../services/invite_service.dart';
import '../services/connection_trouble.dart';
import '../services/crash_notes.dart';
import '../services/live_updates.dart';
import '../services/loan_service.dart';
import '../services/local_snapshot.dart';
import '../widgets/skeleton.dart';
import '../services/outbox.dart';
import '../services/perf_log.dart';
import '../services/reminder_alert_service.dart';
import '../services/reminder_service.dart';
import 'statement_import_screen.dart';
import '../models/bill_ai.dart';
import '../models/bill_category.dart';
import '../models/bill_parser.dart'
    show BillItem, ParsedBill, billItemCategory;
import '../models/bill_review.dart';
import 'bill_review_screen.dart';
import '../models/credit_card_statement.dart' show minorToInputText;
import '../models/finance_category.dart';
import '../services/bill_picker.dart';
import '../services/category_service.dart';
import '../widgets/category_field.dart' show categoryIconForName;
import '../services/statement_import_service.dart';
import '../services/transaction_queries.dart';
import '../widgets/account_dialogs.dart';
import '../widgets/add_transaction_chooser.dart';
import '../widgets/dashboard_cards.dart';
import '../widgets/invite_cards.dart';
import '../widgets/invite_dialog.dart';
import '../widgets/transaction_dialog.dart';
import '../widgets/update_card.dart';
import '../models/credit_card_math.dart';
import '../services/investment_service.dart';
import '../services/recurring_transaction_service.dart';
import '../theme/app_theme.dart';
import '../widgets/finance_sidebar.dart';
import '../widgets/members_sheet.dart';
import '../widgets/pending_entries_card.dart';
import '../widgets/phone_nav_bar.dart';
import '../widgets/reminder_alert_card.dart';
import '../models/daily_totals.dart';
import 'cash_flow_screen.dart';
import 'budget_screen.dart';
import 'balance_sheet_screen.dart';
import 'yearly_trends_screen.dart';
import 'goals_screen.dart';
import 'fire_planning_screen.dart';
import 'money_rule_screen.dart';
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

  /// Family Workspaces this person has been invited to, shown on Home.
  List<WorkspaceInvite> _invites = const [];

  /// A newer version of the app, when there is one.
  AppRelease? _newVersion;

  /// What is due in the next two weeks, for Home's Needs attention and
  /// Coming up.
  List<Reminder> _upcoming = const [];

  /// This month's budgets added up, and what was spent in those categories:
  /// Home's budget line. Null when no budget is set for the month.
  int? _budgetLimitMinor;
  int _budgetSpentMinor = 0;

  /// Last month's spending per day, for Home's chart; and the day tapped.
  List<int> _lastMonthDaily = const [];
  int? _spendDay;

  /// Net worth's change since the end of last month, as on Net worth.
  int? _netWorthChange;

  /// A section whose add form should open as it shows (from Add account).
  FinanceSection? _openAddIn;

  /// "Money I lent" was picked: the loan form opens on I lent.
  bool _openAddLent = false;

  /// Where to go back to once a form opened from Add account closes.
  FinanceSection? _returnAfterAdd;

  void _backFromAdd() {
    final to = _returnAfterAdd;
    _returnAfterAdd = null;
    if (to != null && mounted) _selectSection(to);
  }

  /// Money set aside for goals, by account: still in the account, but not
  /// counted as money you can spend.
  Map<String, int> _setAside = const {};
  List<Map<String, dynamic>> _transactions = [];
  List<Map<String, dynamic>> _monthlyTransactions = [];
  final Set<String> _reversedTransactionIds = <String>{};
  final Map<String, int> _marketValues = <String, int>{};

  /// Searching and filtering accounts are both out of the way until wanted:
  /// the page should start with the accounts themselves.
  bool _accountSearchOpen = false;
  bool _categorySearchOpen = false;

  /// What was read from the bill being added, kept until the transaction it
  /// belongs to exists.
  ParsedBill? _pendingBill;
  String? _pendingBillSource;

  /// How the person chose to record that bill's lines, when it has several.
  BillReviewResult? _pendingBillReview;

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
    } catch (failure) {
      noteProblem('dashboard: loadProfileSummary', failure);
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
    _loadInvites();
    _loadNewVersion();
    _maybeShowWelcome();
    CrashNotes.last.addListener(_onCrashNote);
    WidgetsBinding.instance.addPostFrameCallback((_) => _onCrashNote());
    LiveUpdates.instance.changes.addListener(_onLiveChange);
    Outbox.instance.sent.addListener(_onWaitingSaved);
    Outbox.instance.load().then((_) => Outbox.instance.sync());
  }

  /// The app closed by itself last time. Said once; the details are under
  /// "Speed check".
  void _onCrashNote() {
    final note = CrashNotes.last.value;
    if (note == null || !mounted) return;
    CrashNotes.last.value = null;
    _show('${note.words} The details are under Speed check in the account '
        'menu.');
  }

  /// Entries added without a connection have been saved.
  void _onWaitingSaved() {
    if (!mounted) return;
    _show('Entries added without a connection are saved now.');
    _refresh();
  }

  /// Someone else in the family added or changed something.
  void _onLiveChange() {
    if (mounted) _refresh();
  }

  Future<void> _loadNewVersion() async {
    final release = await AppReleaseService().update();
    if (mounted) setState(() => _newVersion = release);
  }

  Future<void> _loadInvites() async {
    final invites = await InviteService().waitingForMe();
    if (mounted) setState(() => _invites = invites);
  }

  Future<void> _joined(String householdId) async {
    _show('You joined the Family Workspace.');
    await _reloadWorkspaces(selectWorkspaceId: householdId);
    await _loadInvites();
  }

  @override
  void dispose() {
    CrashNotes.last.removeListener(_onCrashNote);
    LiveUpdates.instance.changes.removeListener(_onLiveChange);
    LiveUpdates.instance.stop();
    Outbox.instance.sent.removeListener(_onWaitingSaved);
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
    var billed = 0;
    for (final id in ids) {
      billed += await timed('card EMIs: bill what is due',
          () => LoanService().billDueCardEmis(id));
    }
    if ((posted > 0 || billed > 0) && mounted) {
      _show([
        if (posted > 0)
          'Posted $posted recurring transaction${posted == 1 ? '' : 's'}.',
        if (billed > 0)
          'Added $billed card EMI${billed == 1 ? '' : 's'} to the card.',
      ].join(' '));
      await _refresh();
    }
  }

  Future<void> _refresh({bool postDueRecurring = false}) async {
    final household = _household;
    final user = _client.auth.currentUser;
    if (household == null || user == null) return;
    LiveUpdates.instance.watch(household['workspace_type'] == 'family'
        ? household['id'].toString()
        : null);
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
        timed('  this month', () => fetchAllPages((from, to) async =>
            List<Map<String, dynamic>>.from(await _client
                .from('transactions')
                .select(
                    'id, transaction_type, amount_minor, currency_code, category_name, transaction_date, reversal_of_id')
                .eq('household_id', householdId)
                .gte('transaction_date', monthStart)
                .order('transaction_date', ascending: false)
                .order('id')
                .range(from, to)))),
        timed('  reversals',
            () => fetchReversalRows(_client, householdId.toString())),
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
      // There is a connection: send what was waiting for one.
      unawaited(Outbox.instance.sync());
      // Neither of these is awaited: they take several round trips each, and
      // the dashboard is useful before they arrive. Each one updates what it
      // owns when it is ready.
      _loadReminderBadge(household['id'] as String);
      unawaited(_loadBudgetLine(household['id'] as String));
      unawaited(_loadSetAside(household['id'] as String));
      unawaited(_loadNetWorthChange(household['id'] as String));
      unawaited(_loadLastMonthSpend(household['id'] as String));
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
    // So that the form opens at the first tap.
    unawaited(CategoryService()
        .quick(householdId, canWrite: _role != null && _role != 'viewer'));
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
    } catch (failure) {
      noteProblem('dashboard: loadUsage', failure);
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
    // A new month has begun: last month's "this month" would mislead. The
    // accounts are still good, to add an entry without a connection.
    if (home['monthStart'] != _monthStart()) home['monthly'] = const [];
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
    } catch (failure) {
      noteProblem('dashboard: loadMarketValues', failure);
      // Values are a nicety: without them balances stay as they are.
    }
  }

  Future<void> _loadReminderBadge(String householdId) async {
    try {
      final data = await timed('reminders (several queries)',
          () => ReminderService().load(householdId, _accounts));
      final soon = buildReminders(
        today: forecastDate(DateTime.now()),
        windowDays: 14,
        statements: data.statements,
        loans: data.loans,
        recurring: data.recurring,
        accountNames: data.accountNames,
      );
      final count = urgentCount(
          [for (final r in soon) if (r.daysUntil <= 7) r]);
      if (!mounted || _selectedHouseholdId != householdId) return;
      setState(() {
        _urgentReminders = count;
        _upcoming = soon;
      });
      unawaited(ReminderAlertService.instance.update(householdId, data,
          [for (final h in _households) h['id'].toString()]));
      if (soon.isNotEmpty) unawaited(_offerReminders());
    } catch (failure) {
      noteProblem('dashboard: loadReminderBadge', failure);
      // The bell is a convenience; never let it break the dashboard.
    }
  }

  /// Offered once, when there is something to be reminded about.
  Future<void> _offerReminders() async {
    final alerts = ReminderAlertService.instance;
    if (!await alerts.shouldOffer() || !mounted) return;
    // Not on top of another page or dialog; the next refresh asks again.
    if (ModalRoute.of(context)?.isCurrent != true) return;
    await alerts.markOffered();
    if (!mounted) return;
    final yes = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Remind you about payments?'),
        content: const Text(
            'This phone can show a message at 9 am the day before a bill or '
            'EMI is due, and on the day. You can change this under '
            'Notifications.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Not now')),
          FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Remind me')),
        ],
      ),
    );
    if (yes == true && mounted) await turnOnReminders(context);
  }

  Future<void> _loadLastMonthSpend(String householdId) async {
    final now = DateTime.now();
    final start = DateTime(now.year, now.month - 1, 1);
    final end = DateTime(now.year, now.month, 0);
    try {
      final rows = await fetchAllPages((first, last) async =>
          List<Map<String, dynamic>>.from(await _client
              .from('transactions')
              .select('id, transaction_type, amount_minor, currency_code, '
                  'transaction_date, reversal_of_id')
              .eq('household_id', householdId)
              .eq('transaction_type', 'expense')
              .gte('transaction_date', DateFormat('yyyy-MM-dd').format(start))
              .lte('transaction_date', DateFormat('yyyy-MM-dd').format(end))
              .order('id')
              .range(first, last)));
      final daily = dailyTotalsMinor(
        rows: rows,
        month: start,
        type: 'expense',
        currency: _household?['base_currency']?.toString() ?? 'INR',
        reversedIds: _reversedTransactionIds,
      );
      if (!mounted || _selectedHouseholdId != householdId) return;
      setState(() => _lastMonthDaily = daily);
    } catch (failure) {
      noteProblem('dashboard: loadLastMonthSpend', failure);
      // Without last month the chart shows this month alone.
    }
  }

  Future<void> _loadNetWorthChange(String householdId) async {
    try {
      final data = await NetWorthService().load(householdId);
      final currency = _household?['base_currency']?.toString() ?? 'INR';
      final accounts = [
        for (final a in data.accounts)
          if (data.currencyOf[a.id] == currency) a,
      ];
      final ids = {for (final a in accounts) a.id};
      final points = computeNetWorthSeries(
        accounts: accounts,
        events: [
          for (final e in data.events)
            if (ids.contains(e.accountId)) e,
        ],
        valuations: [
          for (final v in data.valuations)
            if (ids.contains(v.accountId)) v,
        ],
        dates: historyDates(DateTime.now(), 2),
      );
      final change = summariseNetWorth(points)?.changeSinceLastMonthMinor;
      if (!mounted || _selectedHouseholdId != householdId) return;
      setState(() => _netWorthChange = change);
    } catch (failure) {
      noteProblem('dashboard: loadNetWorthChange', failure);
      // The change is a nicety; the tile works without it.
    }
  }

  Future<void> _loadSetAside(String householdId) async {
    try {
      final rows = await _client
          .from('goal_contributions')
          .select('account_id, amount_minor, savings_goals!inner(status)')
          .eq('household_id', householdId)
          .eq('method', 'set_aside')
          .neq('savings_goals.status', 'completed');
      final byAccount = <String, int>{};
      for (final row in rows) {
        final id = row['account_id']?.toString();
        if (id == null) continue;
        byAccount[id] =
            (byAccount[id] ?? 0) + ((row['amount_minor'] as num?)?.toInt() ?? 0);
      }
      if (!mounted || _selectedHouseholdId != householdId) return;
      setState(() => _setAside = byAccount);
    } catch (failure) {
      noteProblem('dashboard: loadSetAside', failure);
      // Before the database update there is nothing set aside.
    }
  }

  /// This month's budgets, for Home's budget line: the workspace's own ones,
  /// in its own currency. Personal budgets kept in a family workspace are
  /// about other spending.
  Future<void> _loadBudgetLine(String householdId) async {
    final scope =
        _household?['workspace_type'] == 'personal' ? 'personal' : 'family';
    final currency = _household?['base_currency']?.toString() ?? 'INR';
    try {
      final rows = await _client
          .from('budgets')
          .select('category_name, limit_minor')
          .eq('household_id', householdId)
          .eq('month_start', _monthStart())
          .eq('plan_scope', scope)
          .eq('currency_code', currency);
      if (!mounted || _selectedHouseholdId != householdId) return;
      final categories = <String>{};
      var limit = 0;
      for (final row in rows) {
        limit += (row['limit_minor'] as num?)?.toInt() ?? 0;
        final name = row['category_name']?.toString().trim().toLowerCase();
        if (name != null && name.isNotEmpty) categories.add(name);
      }
      var spent = 0;
      for (final row in _monthlyTransactions) {
        if (row['transaction_type'] != 'expense' ||
            row['currency_code'] != currency ||
            row['reversal_of_id'] != null ||
            _reversedTransactionIds.contains(row['id']?.toString())) {
          continue;
        }
        final name = row['category_name']?.toString().trim().toLowerCase();
        if (name != null && categories.contains(name)) {
          spent += (row['amount_minor'] as num?)?.toInt() ?? 0;
        }
      }
      setState(() {
        _budgetLimitMinor = rows.isEmpty || limit <= 0 ? null : limit;
        _budgetSpentMinor = spent;
      });
    } catch (failure) {
      noteProblem('dashboard: loadBudgetLine', failure);
      // The budget line is a nicety; Home works without it.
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
      if (_accountTypeFilter != 'all' &&
          _accountGroupTitle(type) != _accountTypeFilter) {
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

  /// What kind of account: the first question when adding one. Loans and
  /// investments have their own forms.
  Future<String?> _pickAccountType() {
    const types = [
      ('bank', Icons.account_balance_outlined, 'Bank account',
          'Savings, current, salary'),
      ('credit_card', Icons.credit_card, 'Credit card',
          'Bill and due date tracked'),
      ('cash', Icons.payments_outlined, 'Cash', 'Money in hand'),
      ('wallet', Icons.account_balance_wallet_outlined, 'Wallet',
          'Paytm, Amazon Pay, PhonePe'),
      ('loan', Icons.request_quote_outlined, 'Loan I took',
          'Home, car, personal, EMIs'),
      ('receivable', Icons.handshake_outlined, 'Money I lent',
          'Someone owes you'),
      ('investment', Icons.trending_up, 'Investment',
          'Fund, FD, stocks, gold'),
      ('other', Icons.more_horiz, 'Other', 'Anything else'),
    ];
    return showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('Add account',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
              const Text('What kind?',
                  style: TextStyle(color: AppColors.inkSoft)),
              const SizedBox(height: 12),
              GridView.count(
                crossAxisCount: 2,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                mainAxisSpacing: 10,
                crossAxisSpacing: 10,
                childAspectRatio: 1.6,
                children: [
                  for (final (value, icon, title, note) in types)
                    Material(
                      color: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                        side: const BorderSide(color: AppColors.outline),
                      ),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(16),
                        onTap: () => Navigator.pop(context, value),
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(icon, color: AppColors.violet, size: 22),
                              const SizedBox(height: 6),
                              Text(title,
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w700)),
                              Text(note,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      color: AppColors.inkSoft,
                                      fontSize: 12)),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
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
    final type = await _pickAccountType();
    if (type == null || !mounted) return;
    if (type == 'loan' ||
        type == 'receivable' ||
        type == 'investment') {
      // Their own forms, opened as their sections show.
      final section = type == 'investment'
          ? FinanceSection.investments
          : FinanceSection.loans;
      setState(() {
        _openAddIn = section;
        _openAddLent = type == 'receivable';
        _returnAfterAdd = _activeSection;
      });
      _selectSection(section);
      WidgetsBinding.instance
          .addPostFrameCallback((_) => _openAddIn = null);
      return;
    }
    final result = await showDialog<AccountInput>(
      context: context,
      builder: (_) => AccountDialog(
        currency: _household?['base_currency']?.toString() ?? 'INR',
        workspaceType: isPersonalWorkspace ? 'personal' : 'family',
        initialType: type,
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

  /// The form being opened ('expense', 'scan' and so on), while it has to wait.
  String? _opening;

  /// The + button: asks what to add, then opens the form for it.
  /// [chooser] false skips the question (Save & add another, or a screen
  /// that already knows), opening the form on [type] and [accountId].
  Future<void> _addTransaction(
      {bool chooser = true,
      String? type,
      String? accountId,
      String? targetId,
      int? amountMinor,
      String? notice,
      bool scan = false}) async {
    if (_role == 'viewer') {
      _show('Viewers cannot add transactions.');
      return;
    }
    if (_accounts.isEmpty) {
      _show('Create an account before adding a transaction.');
      return;
    }
    // Tapped again while the first tap is still opening the form.
    if (_opening != null) return;
    mark('new entry: tapped');
    final householdId = _household!['id'].toString();
    final picker = BillPicker();
    final service = CategoryService();
    final canWrite = _role != 'viewer';
    var categories = service.inHand(householdId);
    if (categories == null) {
      // Only the first time on this phone does this wait for the server.
      setState(() => _opening = scan ? 'scan' : type ?? 'add');
      try {
        categories = await service.quick(householdId, canWrite: canWrite);
      } finally {
        if (mounted) setState(() => _opening = null);
      }
      if (!mounted) return;
    } else {
      unawaited(service.quick(householdId, canWrite: canWrite));
    }

    TransactionPrefill? prefill;
    _pendingBill = null;
    var initialType = type;
    var initialAccount = accountId;
    if (amountMinor != null || notice != null) {
      prefill = TransactionPrefill(
        amountText: amountMinor == null ? '' : minorToInputText(amountMinor),
        date: DateTime.now(),
        description: '',
        category: '',
        notice: notice ?? '',
      );
    }
    if (chooser) {
      final choice = await showAddChooser(
        context,
        recent: recentForRepeat(_transactions, _reversedTransactionIds),
        accountName: (id) =>
            _accounts
                .where((a) => a['id']?.toString() == id)
                .firstOrNull?['name']
                ?.toString() ??
            '',
        money: (minor, code) => _money(minor, code),
        canImport: _role != 'viewer',
      );
      if (choice == null || !mounted) return;
      switch (choice.kind) {
        case 'import':
          Navigator.of(context).popUntil((route) => route.isFirst);
          setState(() => _activeSection = FinanceSection.importStatement);
          return;
        case 'scan':
          final source = await showBillSourceChooser(context,
              canReadPhotos: picker.canReadPhotos);
          if (source == null || !mounted) return;
          prefill = await _readBill(picker, source, householdId, categories);
          if (prefill == null || !mounted) return;
          initialType = 'expense';
        case 'repeat':
          final row = choice.repeat!;
          initialType = row['transaction_type']?.toString();
          initialAccount = row['account_id']?.toString();
          final amount = (row['amount_minor'] as num?)?.toInt() ?? 0;
          prefill = TransactionPrefill(
            amountText: minorToInputText(amount),
            date: DateTime.now(),
            description: (row['description'] ?? '').toString(),
            category: (row['category_name'] ?? '').toString(),
            notice: 'Filled in from an earlier entry, dated today. Check it '
                'and save.',
          );
        default:
          initialType = choice.kind;
      }
    } else if (scan) {
      final source = await showBillSourceChooser(context,
          canReadPhotos: picker.canReadPhotos);
      if (source == null || !mounted) return;
      prefill = await _readBill(picker, source, householdId, categories);
      if (prefill == null || !mounted) return;
      initialType = 'expense';
    }
    mark('new entry: form opens');
    final shown = categories;
    final result = await showDialog<TransactionInput>(
      context: context,
      builder: (_) => TransactionDialog(
        accounts: _accounts,
        householdId: householdId,
        categories: shown,
        prefill: prefill,
        usage: _usageFor == householdId ? _usage : UsageRanking.empty,
        initialType: initialType,
        initialAccountId: initialAccount,
        initialTargetId: targetId,
      ),
    );
    if (result == null || !mounted) return;
    final input = result;

    // A bill read from a photo may already be in (a statement import, say).
    if (_pendingBill != null &&
        !await _confirmNotDuplicate(householdId, result)) {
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
      final review = input.type == 'expense' ? _pendingBillReview : null;
      if (bill != null && review != null) {
        // The lines the person kept, under the categories they checked, all
        // pointing at the same bill.
        _pendingBill = null;
        _pendingBillReview = null;
        final entries = review.entries.length == 1
            ? [
                // One entry follows what is on the form.
                PlannedEntry(
                    input.category,
                    review.entries.first.amountMinor,
                    review.entries.first.description,
                    review.entries.first.lines),
              ]
            : review.entries;
        final written = await timed(
            'save reviewed bill',
            () => BillService().saveReviewed(
                  householdId: householdId,
                  accountId: input.accountId,
                  currency: input.currency,
                  date: input.date,
                  totalMinor: input.amountMinor,
                  description: input.description,
                  bill: bill,
                  source: _pendingBillSource ?? 'pdf',
                  lines: review.lines,
                  entries: entries,
                ));
        _show(written > 1
            ? 'Saved $written entries from this bill.'
            : written == 1
                ? 'Saved.'
                : 'Could not save the bill.');
      } else if (bill == null) {
        final outcome = await timed(
            'save transaction', () => Outbox.instance.save(row));
        if (outcome == SaveOutcome.waiting) {
          _show('No connection. Kept on this phone, and saved when you are '
              'online.${result.repeatMonthly ? ' Set up the monthly repeat under Recurring then.' : ''}');
          if (input.addAnother && mounted) {
            unawaited(_addTransaction(
                chooser: false, type: input.type, accountId: input.accountId));
          }
          return;
        }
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
      if (bill == null || review == null) _show('Saved.');
      if (result.repeatMonthly) {
        // The same entry, every month from a month on; each one waits for
        // the person to confirm it under Recurring.
        try {
          await RecurringTransactionService().create(
            householdId: householdId,
            type: result.type,
            accountId: result.accountId,
            transferAccountId: result.transferAccountId,
            amountMinor: result.amountMinor,
            currencyCode: result.currency,
            category: result.category,
            description: result.description,
            frequency: 'monthly',
            intervalCount: 1,
            startDate: firstRepeatDate(result.date, 'monthly'),
            dayOfMonth: result.date.day,
            endDate: null,
            autoPost: false,
          );
          _show('Saved. It repeats monthly: see Recurring.');
        } catch (error) {
          _show('Saved, but the monthly repeat could not be set up: $error');
        }
      }
      unawaited(_refresh());
      // The new entry counts towards what is used most.
      unawaited(_loadUsage(householdId));
      if (input.addAnother && mounted) {
        unawaited(_addTransaction(
            chooser: false, type: input.type, accountId: input.accountId));
      }
    } on EntryRefused catch (error) {
      _show(error.message);
    } on PostgrestException catch (error) {
      _show(error.message);
    } catch (error) {
      _show(isConnectionTrouble(error)
          ? 'The connection was lost. Check Transactions before saving this '
              'again.'
          : 'Could not save transaction: $error');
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
    final fromPhoto = file.photoPath != null;

    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: _ReadingBillCard(
          fromPhoto: fromPhoto,
        ),
      ),
    );
    ParsedBill? bill;
    String? problem;
    try {
      bill = await picker.read(file);
      // The app's own rules are not sure of the total: on phones with the
      // on-device model, it reads the bill as well. What it says is only used
      // when the bill bears it out (see withAiReading).
      if (billNeedsAi(bill) && await OnDeviceAi.instance.ready()) {
        final answer =
            await OnDeviceAi.instance.generate(billReadingPrompt(bill.text));
        if (answer != null) bill = withAiReading(bill, answer);
      }
      // The app's own rules could not read the lines: on phones with the
      // on-device model, it reads them instead. Its list is only used when
      // it adds up to the bill.
      if (bill.items.isEmpty &&
          bill.totalMinor != null &&
          await OnDeviceAi.instance.ready()) {
        final answer = await OnDeviceAi.instance
            .generate(billItemsPrompt(bill.text, totalMinor: bill.totalMinor));
        if (answer != null) {
          final items = aiItemsThatAddUp(
              parseBillItemsAnswer(answer, totalMinor: bill.totalMinor),
              text: bill.text,
              totalMinor: bill.totalMinor);
          if (items.isNotEmpty) {
            bill = bill.withItems([
              for (final item in items)
                BillItem(
                  description: item.description,
                  amountMinor: item.amountMinor,
                  category: billItemCategory(item.description),
                ),
            ]);
          }
        }
      }
    } on BillReadException catch (error) {
      problem = error.message;
    } catch (error) {
      problem = bill == null ? 'Could not read the bill: $error' : null;
    }
    if (mounted) Navigator.of(context, rootNavigator: true).pop();
    _pendingBill = bill;
    _pendingBillSource =
        fromPhoto ? 'photo' : 'pdf';
    if (bill == null) {
      _show(problem ?? 'Could not read the bill.');
      return null;
    }

    final rules = (await StatementImportService().loadRules(householdId)).rules;
    final billCategory =
        suggestBillCategory(bill, rules: rules, categories: categories);

    // A bill with several lines is reviewed line by line: which to keep, the
    // category of each and how to record them.
    _pendingBillReview = null;
    if (bill.items.isNotEmpty && mounted) {
      final memory = await BillService().loadItemMemory(householdId);
      final known = {
        for (final c in categoriesOfKind(categories, 'expense'))
          c.name.trim().toLowerCase(),
      };
      final lines = [
        for (final item in bill.items)
          () {
            final (category, source) = suggestLineCategory(
              description: item.description,
              memory: memory,
              rules: rules,
              knownCategories: known,
              billReaderGuess: item.category,
              billCategory: billCategory,
            );
            return ReviewLine(
              description: item.description,
              amountMinor: item.amountMinor,
              category: category,
              source: source,
            );
          }(),
      ];
      if (!mounted) return null;
      final review = await showBillReview(
        context,
        bill: bill,
        lines: lines,
        categories: categories,
        currency: _household?['base_currency']?.toString() ?? 'INR',
        householdId: householdId,
        canCreateCategories: _role != 'viewer',
        fallbackCategory: billCategory.isEmpty ? 'Uncategorised' : billCategory,
      );
      if (!mounted) return null;
      if (review == null) {
        // Backed out: the form opens again as it was.
        _pendingBill = null;
        return null;
      }
      _pendingBillReview = review;
    }
    final review = _pendingBillReview;

    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final billDate = bill.date;
    return TransactionPrefill(
      amountText: review != null
          ? minorToInputText(review.totalMinor)
          : bill.totalMinor == null
              ? ''
              : minorToInputText(bill.totalMinor!),
      otherAmountsMinor: bill.candidatesMinor,
      amountMissing: review == null && bill.totalMinor == null,
      date: billDate == null || billDate.isAfter(today) ? today : billDate,
      description: bill.suggestedDescription,
      category: review?.mainCategory ?? billCategory,
      notice: [
        'Filled in from the bill. Please check everything before saving.',
        if (review == null && bill.totalMinor == null)
          'The total could not be read: type it, or scan again with the bill '
              'straight and in good light.',
        if (bill.totalMinor != null && bill.totalIsGuess)
          'The bill has no "total" label, so the biggest amount was used.',
        if (bill.totalByAi)
          'The AI on your phone picked the total. Check it against the bill.',
        if (billDate == null) 'No date was found, so today is used.',
        if (bill.items.isNotEmpty && review == null)
          '${bill.items.length} lines were read and will be kept with it.',
        if (review != null && review.entries.length > 1)
          'Saving will write ${review.entries.length} entries from this '
              'bill, as reviewed. Changing the amount here shares the '
              'difference across them.',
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
    } catch (failure) {
      noteProblem('dashboard: confirmNotDuplicate', failure);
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
      final workspace = _household!['name']?.toString() ?? 'Family Workspace';
      final emailed = await InviteService().invite(
        householdId: _household!['id'].toString(),
        email: result.email,
        role: result.role,
      );
      if (!mounted) return;
      final share = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(emailed ? 'Invite emailed' : 'Invite ready'),
          content: Text('${result.email} will see a Join button when they sign '
              'in with that email. '
              '${emailed ? 'You can send a message as well.' : 'Send them a message so they know.'}\n\n'
              'The invite is open for 7 days.'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Done')),
            FilledButton.icon(
                onPressed: () => Navigator.pop(dialogContext, true),
                icon: const Icon(Icons.share_rounded, size: 18),
                label: const Text('Send message')),
          ],
        ),
      );
      if (share == true && mounted) {
        await shareInvite(context, workspace: workspace, email: result.email);
      }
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

  /// Create or join a Family Workspace on its own page. As a welcome it
  /// also offers to carry on with just the Personal Workspace.
  Future<void> _openWorkspaceSetup({bool welcome = false}) async {
    final name = _profileDisplayName?.trim() ?? '';
    var done = false;
    await _pushPage(
      welcome ? '' : 'Family Workspace',
      WorkspaceSetupView(
        title: welcome
            ? (name.isEmpty ? 'Welcome' : 'Welcome, ${name.split(' ').first}')
            : 'Share with family',
        subtitle: welcome
            ? 'Your Personal Workspace is ready. Want to share money with '
                'family too?'
            : 'Shared accounts, budget and goals. Your personal accounts '
                'stay private.',
        defaultCurrency: _household?['base_currency']?.toString() ?? 'INR',
        onStart: welcome ? () => Navigator.of(context).pop() : null,
        onReady: (householdId, {required created}) async {
          if (done) return;
          done = true;
          Navigator.of(context).pop();
          _show(created
              ? 'Family Workspace created.'
              : 'You joined the Family Workspace.');
          await _reloadWorkspaces(selectWorkspaceId: householdId);
          if (created && mounted) await _inviteMember();
        },
      ),
    );
    await _loadInvites();
  }

  /// New users see the welcome once: only a Personal Workspace, no accounts
  /// yet, and not shown before on this device.
  Future<void> _maybeShowWelcome() async {
    final user = _client.auth.currentUser;
    if (user == null ||
        _households.length != 1 ||
        _households.first['workspace_type'] != 'personal') {
      return;
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      final key = 'welcome_seen_${user.id}';
      if (prefs.getBool(key) == true) return;
      final any = await _client
          .from('accounts')
          .select('id')
          .eq('household_id', _households.first['id'])
          .limit(1);
      await prefs.setBool(key, true);
      if (any.isNotEmpty || !mounted) return;
      await _openWorkspaceSetup(welcome: true);
    } catch (failure) {
      noteProblem('dashboard: maybeShowWelcome', failure);
      // The welcome is a nicety; the app works without it.
    }
  }

  Future<void> _manageMembers() async {
    final household = _household;
    if (household == null || household['workspace_type'] != 'family') {
      _show('Members are for a Family Workspace.');
      return;
    }
    final canManage = _role == 'owner' || _role == 'admin';
    try {
      final memberRows = await _client
          .from('household_members')
          .select('user_id, role')
          .eq('household_id', household['id'])
          .order('role');
      final names =
          await fetchMemberNames(_client, household['id'].toString());
      if (!mounted) return;
      final me = _client.auth.currentUser?.id;
      final members = [
        for (final row in memberRows)
          MemberRow(
            userId: row['user_id'].toString(),
            name: names[row['user_id'].toString()] ??
                '${row['user_id'].toString().substring(0, 8)}…',
            role: row['role'].toString(),
            isSelf: row['user_id'].toString() == me,
            canRemove: canManage &&
                row['user_id'].toString() != me &&
                (_role == 'owner' ||
                    row['role'] == 'member' ||
                    row['role'] == 'viewer'),
            // The same rules the database applies. An owner steps down by
            // being switched by another owner.
            canBe: row['user_id'].toString() == me
                ? const []
                : _role == 'owner'
                    ? const ['owner', 'admin', 'member', 'viewer']
                    : _role == 'admin' &&
                            (row['role'] == 'member' ||
                                row['role'] == 'viewer')
                        ? const ['member', 'viewer']
                        : const [],
          ),
      ];
      var changed = false;
      var left = false;
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        showDragHandle: true,
        backgroundColor: AppColors.background,
        shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(top: Radius.circular(26))),
        builder: (sheetContext) => MembersSheet(
          householdId: household['id'].toString(),
          householdName: household['name']?.toString() ?? 'Family Workspace',
          currency: household['base_currency']?.toString() ?? 'INR',
          members: members,
          canManage: canManage,
          canInviteAdmins: canManage,
          onLeave: () async {
            final confirmed = await showDialog<bool>(
              context: sheetContext,
              builder: (dialogContext) => AlertDialog(
                title: const Text('Leave this workspace?'),
                content: Text(
                    'You will no longer see ${household['name']}. What you '
                    'added stays there for the others. Your Personal '
                    'Workspace and Personal plans stay yours. You need a new '
                    'invite to come back.'),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(dialogContext, false),
                      child: const Text('Stay')),
                  FilledButton(
                      onPressed: () => Navigator.pop(dialogContext, true),
                      child: const Text('Leave')),
                ],
              ),
            );
            if (confirmed != true) return;
            try {
              await _client.rpc('leave_household',
                  params: {'p_household_id': household['id']});
              left = true;
              _show('You left ${household['name']}.');
              if (sheetContext.mounted) Navigator.of(sheetContext).pop();
            } on PostgrestException catch (error) {
              _show(error.message);
            } catch (error) {
              _show('Could not leave: $error');
            }
          },
          onRemove: (member) async {
            final confirmed = await showDialog<bool>(
              context: sheetContext,
              builder: (dialogContext) => AlertDialog(
                title: const Text('Remove member?'),
                content: Text(
                    'Remove ${member.name} from ${household['name']}? Their Personal Workspace and Personal plans remain theirs. Family data stays in this Family Workspace.'),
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
            if (confirmed != true) return false;
            try {
              await _client.rpc('remove_household_member', params: {
                'p_household_id': household['id'],
                'p_user_id': member.userId,
              });
              changed = true;
              _show('${member.name} removed from the Family Workspace.');
              return true;
            } on PostgrestException catch (error) {
              _show(error.message);
              return false;
            }
          },
        ),
      );
      if (left) {
        if (mounted) await _reloadWorkspaces();
        return;
      }
      if (changed && mounted) await _refresh();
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

  Future<void> _openTransactions({String? category, String? type}) async {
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
          initialCategory: category,
          initialType: type,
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
        searchOpen: _categorySearchOpen,
      );
    }

    if (_activeSection == FinanceSection.reminders) {
      final household = _household;
      if (household == null) return const SizedBox.shrink();

      return RemindersScreen(
        householdId: household['id'] as String,
        accounts: _accounts,
        onPayCard: _role == 'viewer'
            ? null
            : (cardId, amount) => _addTransaction(
                chooser: false,
                type: 'transfer',
                targetId: cardId,
                amountMinor: amount,
                notice: 'Paying the card bill: a transfer from a bank.'),
        onOpenLoans: () => _selectSection(FinanceSection.loans),
        onOpenRecurring: () => _selectSection(FinanceSection.recurring),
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
        openAddOnStart: _openAddIn == FinanceSection.investments,
        onStartAddDone: _returnAfterAdd == null ? null : _backFromAdd,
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
        openAddOnStart: _openAddIn == FinanceSection.loans,
        onStartAddDone: _returnAfterAdd == null ? null : _backFromAdd,
        openAddLent: _openAddLent,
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

    // Cash flow and the old Reports are one screen now.
    if (_activeSection == FinanceSection.cashFlow ||
        _activeSection == FinanceSection.reports) {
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

    if (_activeSection == FinanceSection.yearlyTrends) {
      final household = _household;
      if (household == null) return const SizedBox.shrink();

      return YearlyTrendsScreen(
        householdId: household['id'] as String,
        householdName: household['name'] as String? ?? 'My household',
        accounts: List<Map<String, dynamic>>.from(_accounts),
        initialCurrency: currency,
        onOpenMonth: (month) {
          final now = DateTime.now();
          final last = DateTime(month.year, month.month + 1, 0);
          unawaited(_pushPage(
            DateFormat('MMMM yyyy').format(month),
            CashFlowScreen(
              householdId: household['id'] as String,
              householdName: household['name'] as String? ?? 'My household',
              accounts: List<Map<String, dynamic>>.from(_accounts),
              initialCurrency: currency,
              initialRange: DateTimeRange(
                start: month,
                end: last.isAfter(now)
                    ? DateTime(now.year, now.month, now.day)
                    : last,
              ),
            ),
          ));
        },
      );
    }

    if (_activeSection == FinanceSection.moneyRule) {
      final household = _household;
      if (household == null) return const SizedBox.shrink();

      return MoneyRuleScreen(
        householdId: household['id'] as String,
        accounts: List<Map<String, dynamic>>.from(_accounts),
        currency: currency,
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
        onOpenMembers: household['workspace_type'] == 'family'
            ? _manageMembers
            : null,
        onOpenNotifications: () => _selectSection(FinanceSection.reminders),
        onOpenBudget: () => _selectSection(FinanceSection.budget),
        onSpeedCheck: _showSpeedCheck,
      );
    }

    return _comingSoonContent(_activeSection);
  }

  Widget _dashboardContent({required String currency, required bool isWide}) {
    return RefreshIndicator(
      onRefresh: () async {
        _loadInvites();
        _loadNewVersion();
        await _refresh(postDueRecurring: true);
      },
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1180),
          child: ListView(
            key: const PageStorageKey<String>('dashboard-page-list'),
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 100),
            children: [
              const PendingEntriesCard(space: 14),
              if (_newVersion case final release?) ...[
                UpdateCard(
                  release: release,
                  onLater: () {
                    setState(() => _newVersion = null);
                    AppReleaseService().later(release);
                  },
                ),
                const SizedBox(height: 14),
              ],
              for (final invite in _invites) ...[
                InviteCard(
                  key: ValueKey(invite.id),
                  invite: invite,
                  onJoined: _joined,
                  onGone: _loadInvites,
                ),
                const SizedBox(height: 14),
              ],
              _summarySection(currency),
              ..._attentionAndComingUp(currency),
              const SizedBox(height: 14),
              _netWorthCard(currency),
              _homeHeading('Spending this month',
                  link: 'Cash flow',
                  onLink: () => _selectSection(FinanceSection.cashFlow)),
              _spendingCard(currency),
              ..._recentEntries(currency),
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
              const ScreenTitle(
                title: 'Accounts',
                subtitle: 'Everything you own and owe.',
              ),
              const SizedBox(height: 16),
              _accountTotals(accounts, currencies),
              const SizedBox(height: 18),
              if (_accountSearchOpen) ...[
                TextField(
                  controller: _accountSearchController,
                  autofocus: true,
                  onChanged: (value) => setState(() => _accountSearch = value),
                  decoration: InputDecoration(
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
                ),
                const SizedBox(height: 12),
              ],
              _accountChips(accounts),
              const SizedBox(height: 8),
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
                _accountGroups(visibleAccounts),
            ],
          ),
        ),
      ),
    );
  }

  /// Accounts, You have and You owe. Money is counted in the workspace's
  /// own currency (accounts in other currencies are left out of the two
  /// sums, and the tile says so). A positive balance is money you have; a
  /// negative one (a card, a loan) is money you owe, as on Net worth.
  Widget _accountTotals(
    List<Map<String, dynamic>> accounts,
    List<String> currencies,
  ) {
    final base = _household?['base_currency']?.toString() ?? 'INR';
    final counted = [
      for (final a in accounts)
        if ((a['currency_code']?.toString() ?? base) == base) a,
    ];
    var have = 0;
    var owe = 0;
    for (final account in counted) {
      final balance = _balanceOf(account);
      if (balance > 0) {
        have += balance;
      } else {
        owe -= balance;
      }
    }
    final shared =
        accounts.where((a) => a['visibility'] == 'shared').length;
    final otherCurrencies = currencies.where((c) => c != base).length;
    Widget figure(String label, int minor, Color color) => Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label,
                  style: const TextStyle(
                      color: AppColors.inkSoft, fontSize: 12.5)),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(_wholeMoney(minor, base),
                    style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 17,
                        color: color)),
              ),
            ],
          ),
        );
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        gradient: AppGradients.heroSoft,
        borderRadius: BorderRadius.circular(22),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              figure('You have', have, AppColors.positive),
              figure('You owe', owe,
                  owe > 0 ? AppColors.negative : AppColors.ink),
              figure('Net worth', have - owe,
                  have - owe < 0 ? AppColors.negative : AppColors.ink),
            ],
          ),
          if (otherCurrencies > 0 || shared > 0) ...[
            const SizedBox(height: 8),
            Text(
              [
                if (shared > 0) '$shared shared',
                if (otherCurrencies > 0) 'totals in $base only',
              ].join(' · '),
              style: const TextStyle(color: AppColors.inkSoft, fontSize: 12),
            ),
          ],
        ],
      ),
    );
  }

  int _balanceOf(Map<String, dynamic> account) {
    final value = account['current_balance_minor'];
    return value is num ? value.toInt() : int.tryParse('$value') ?? 0;
  }

  /// The group an account type is shown under.
  String _accountGroupTitle(String type) {
    for (final (title, types) in _accountGroupOrder) {
      if (types.contains(type)) return title;
    }
    return 'Other';
  }

  /// Chips for each group that has accounts, with how many; then Personal
  /// and Shared when the workspace has shared accounts.
  Widget _accountChips(List<Map<String, dynamic>> accounts) {
    final counts = <String, int>{};
    for (final a in accounts) {
      final title = _accountGroupTitle(a['account_type']?.toString() ?? 'other');
      counts[title] = (counts[title] ?? 0) + 1;
    }
    final titles = [
      for (final (title, _) in _accountGroupOrder)
        if ((counts[title] ?? 0) > 0) title,
      if ((counts['Other'] ?? 0) > 0) 'Other',
    ];
    final hasShared = accounts.any((a) => a['visibility'] == 'shared');
    Widget chip(String label, bool selected, VoidCallback onTap) => Padding(
          padding: const EdgeInsets.only(right: 6),
          child: ChoiceChip(
            label: Text(label),
            selected: selected,
            showCheckmark: false,
            selectedColor: AppColors.violet,
            labelStyle: TextStyle(
              color: selected ? Colors.white : AppColors.ink,
              fontWeight: FontWeight.w600,
              fontSize: 12.5,
            ),
            onSelected: (_) => onTap(),
          ),
        );
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          chip('All ${accounts.length}', _accountTypeFilter == 'all',
              () => setState(() => _accountTypeFilter = 'all')),
          for (final title in titles)
            chip('${_chipLabel(title)} ${counts[title]}',
                _accountTypeFilter == title,
                () => setState(() => _accountTypeFilter = title)),
          if (hasShared) ...[
            const SizedBox(width: 6),
            chip('Personal', _accountVisibilityFilter == 'personal', () {
              setState(() => _accountVisibilityFilter =
                  _accountVisibilityFilter == 'personal' ? 'all' : 'personal');
            }),
            chip('Shared', _accountVisibilityFilter == 'shared', () {
              setState(() => _accountVisibilityFilter =
                  _accountVisibilityFilter == 'shared' ? 'all' : 'shared');
            }),
          ],
        ],
      ),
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
              householdId: household?['id']?.toString(),
              accounts: _accounts,
              currency: currency,
              isFamily: isFamilyWorkspace,
              onOpenMembers: isFamilyWorkspace ? _manageMembers : null,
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
          if (_activeSection == FinanceSection.categories)
            IconButton(
              tooltip:
                  _categorySearchOpen ? 'Close search' : 'Search categories',
              onPressed: () =>
                  setState(() => _categorySearchOpen = !_categorySearchOpen),
              icon: Icon(
                  _categorySearchOpen ? Icons.search_off : Icons.search),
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
              if (value == 'create_family' || value == 'join_family') {
                await _openWorkspaceSetup();
              }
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
              if (isFamilyWorkspace)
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
      floatingActionButton: _role == 'viewer'
          ? null
          : _activeSection == FinanceSection.dashboard
              ? FloatingActionButton(
                  onPressed: _addTransaction,
                  tooltip: 'Add transaction',
                  child: const Icon(Icons.add, size: 28),
                )
              : _activeSection == FinanceSection.accounts
                  ? FloatingActionButton(
                      onPressed: _addAccount,
                      tooltip: 'Add account',
                      child: const Icon(Icons.add, size: 28),
                    )
                  : null,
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

    final hero = Container(
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        gradient: AppGradients.heroDeep,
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
          Text('Money you can spend',
              style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.92),
                  fontSize: 13.5)),
          const SizedBox(height: 4),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              _wholeMoney(
                  _spendableBalance(accounts) - _setAsideTotal(accounts),
                  currency),
              style: const TextStyle(
                  color: Colors.white,
                  fontSize: 34,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.4,
                  fontFeatures: [FontFeature.tabularFigures()]),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            _setAsideTotal(accounts) > 0
                ? 'After ${_money(_setAsideTotal(accounts), currency)} set aside for goals'
                : 'In bank, cash and wallets',
            style: TextStyle(
                color: Colors.white.withValues(alpha: 0.85), fontSize: 12),
          ),
          if (_budgetLimitMinor != null) ...[
            const SizedBox(height: 14),
            _budgetLine(currency),
          ],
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
                  _wholeMoney(minor, currency),
                  style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      color: color),
                ),
              ),
            ],
          ),
        );

    final monthCard = SoftCard(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              figure('Money in', income, AppColors.positive),
              const SizedBox(width: 12),
              figure('Money out', expenses, AppColors.pinkText),
              const SizedBox(width: 12),
              figure(net < 0 ? 'Short by' : 'Left over', net.abs(),
                  net < 0 ? AppColors.negative : AppColors.positive),
            ],
          ),
          const SizedBox(height: 10),
          const Divider(height: 1, color: AppColors.outline),
          const SizedBox(height: 8),
          Text(
              reversals != 0
                  ? 'This month · ${_wholeMoney(reversals, currency)} reversed, not counted'
                  : 'This month',
              style:
                  const TextStyle(color: AppColors.inkSoft, fontSize: 12)),
        ],
      ),
    );

    final greeting = Text(_greeting(),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(color: AppColors.inkSoft, fontSize: 15));
    final actions = _role != 'viewer' ? _quickActions() : null;

    return LayoutBuilder(builder: (context, constraints) {
      if (constraints.maxWidth > 700) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            greeting,
            const SizedBox(height: 10),
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(flex: 5, child: hero),
                  const SizedBox(width: 14),
                  Expanded(flex: 6, child: monthCard),
                ],
              ),
            ),
            if (actions != null) ...[const SizedBox(height: 14), actions],
          ],
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          greeting,
          const SizedBox(height: 10),
          hero,
          if (actions != null) ...[const SizedBox(height: 14), actions],
          const SizedBox(height: 14),
          monthCard,
        ],
      );
    });
  }

  /// "Good evening, Asha · Personal" above the top card.
  String _greeting() {
    final hour = DateTime.now().hour;
    final part = hour < 12
        ? 'Good morning'
        : hour < 17
            ? 'Good afternoon'
            : 'Good evening';
    final first = (_profileDisplayName ?? '').trim().split(' ').first;
    final where = _household?['workspace_type'] == 'family'
        ? (_household?['name']?.toString() ?? 'Family')
        : 'Personal';
    return '${first.isEmpty ? part : '$part, $first'} · $where';
  }

  /// 1st, 2nd, 3rd, 4th … 21st, 22nd.
  static String _ordinal(int n) {
    if (n % 100 >= 11 && n % 100 <= 13) return '${n}th';
    return switch (n % 10) {
      1 => '${n}st',
      2 => '${n}nd',
      3 => '${n}rd',
      _ => '${n}th',
    };
  }

  /// Rupees without paise, for the big figures on Home.
  String _wholeMoney(int minor, String currency) {
    try {
      return moneyFormat(currency, decimalDigits: 0).format(minor / 100);
    } catch (_) {
      return _money(minor, currency);
    }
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
      padding: EdgeInsets.zero,
      child: InkWell(
        borderRadius: BorderRadius.circular(24),
        onTap: () => _selectSection(FinanceSection.netWorth),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Expanded(child: CardTitle('Net worth')),
                  if (_netWorthChange != null && _netWorthChange != 0)
                    Text(
                      '${_netWorthChange! < 0 ? '−' : '+'}'
                      '${_wholeMoney(_netWorthChange!.abs(), currency)} this month',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: _netWorthChange! < 0
                            ? AppColors.negative
                            : AppColors.positive,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 4),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  _wholeMoney(netWorth, currency),
                  style: TextStyle(
                    fontSize: 28,
                    fontWeight: FontWeight.w800,
                    color:
                        netWorth < 0 ? AppColors.negative : AppColors.skyText,
                  ),
                ),
              ),
              const SizedBox(height: 10),
              ClipRRect(
                borderRadius: BorderRadius.circular(99),
                child: SizedBox(
                  height: 6,
                  child: Row(
                    children: [
                      Expanded(
                        flex: (assetShare * 1000).round().clamp(1, 1000),
                        child: const ColoredBox(color: Color(0xFF8B5CF6)),
                      ),
                      if (liabilities > 0)
                        Expanded(
                          flex:
                              ((1 - assetShare) * 1000).round().clamp(1, 1000),
                          child: const ColoredBox(color: Color(0xFFFBCFE8)),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: Text.rich(TextSpan(children: [
                      const TextSpan(
                          text: 'Own ',
                          style: TextStyle(color: AppColors.inkSoft)),
                      TextSpan(
                          text: _wholeMoney(assets, currency),
                          style: const TextStyle(fontWeight: FontWeight.w700)),
                    ]), style: const TextStyle(fontSize: 13)),
                  ),
                  Text.rich(TextSpan(children: [
                    const TextSpan(
                        text: 'Owe ',
                        style: TextStyle(color: AppColors.inkSoft)),
                    TextSpan(
                        text: _wholeMoney(liabilities, currency),
                        style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            color: AppColors.negative)),
                  ]), style: const TextStyle(fontSize: 13)),
                  const SizedBox(width: 6),
                  const Icon(Icons.chevron_right,
                      size: 18, color: AppColors.violet),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  int _setAsideTotal(List<Map<String, dynamic>> accounts) {
    var total = 0;
    for (final a in accounts) {
      total += _setAside[a['id']?.toString()] ?? 0;
    }
    return total;
  }

  /// The budget line in the top card: what is left, the days left, and a
  /// bar with a mark for where an even pace would be today.
  Widget _budgetLine(String currency) {
    final limit = _budgetLimitMinor ?? 0;
    final spent = _budgetSpentMinor;
    final left = limit - spent;
    final now = DateTime.now();
    final days = DateTime(now.year, now.month + 1, 0).day;
    final daysLeft = days - now.day + 1;
    final share = limit <= 0 ? 0.0 : (spent / limit).clamp(0.0, 1.0);
    final pace = now.day / days;
    final ahead = limit > 0 && spent / limit > pace + 0.05;
    final perDay = daysLeft <= 0 ? 0 : (left > 0 ? left ~/ daysLeft : 0);
    return Tappable(
      onTap: () => _selectSection(FinanceSection.budget),
      borderRadius: BorderRadius.circular(16),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.18),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text('${DateFormat('MMMM').format(now)} budget',
                      style:
                          const TextStyle(color: Colors.white, fontSize: 13)),
                ),
                Text(
                  left >= 0
                      ? '${_money(left, currency)} left · $daysLeft days'
                      : '${_wholeMoney(-left, currency)} over',
                  style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                      fontSize: 13),
                ),
              ],
            ),
            const SizedBox(height: 8),
            LayoutBuilder(builder: (context, c) {
              return Stack(
                clipBehavior: Clip.none,
                children: [
                  Container(
                    height: 8,
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.3),
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
                  Container(
                    height: 8,
                    width: c.maxWidth * share,
                    decoration: BoxDecoration(
                      // Over budget: a full rose bar, so it never reads as
                      // empty against the light track.
                      color: left < 0 ? const Color(0xFFFF4D8D) : Colors.white,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
                  Positioned(
                    left: (c.maxWidth * pace - 1).clamp(0.0, c.maxWidth - 2),
                    top: -3,
                    child: Container(
                      width: 2,
                      height: 14,
                      color: AppColors.ink.withValues(alpha: 0.6),
                    ),
                  ),
                ],
              );
            }),
            const SizedBox(height: 6),
            Text(
              left < 0
                  ? 'Over budget · ${_wholeMoney(spent, currency)} spent of ${_wholeMoney(limit, currency)}'
                  : '${ahead ? 'Ahead of pace' : 'On track'} · about '
                      '${_money(perDay, currency)} a day',
              style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.95), fontSize: 12.5),
            ),
          ],
        ),
      ),
    );
  }

  /// Expense, Scan bill, Income, Transfer: one tap to the form.
  Widget _quickActions() {
    Widget button(IconData icon, String label, String what,
            VoidCallback onTap) =>
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: SoftCard(
              padding: EdgeInsets.zero,
              child: InkWell(
                borderRadius: BorderRadius.circular(20),
                onTap: onTap,
                child: SizedBox(
                  height: 76,
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Container(
                        width: 34,
                        height: 34,
                        decoration: BoxDecoration(
                          color: AppColors.violet.withValues(alpha: 0.10),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: _opening == what
                            ? const Padding(
                                padding: EdgeInsets.all(9),
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              )
                            : Icon(icon, size: 19, color: AppColors.violet),
                      ),
                      const SizedBox(height: 6),
                      Text(label,
                          style: const TextStyle(
                              fontSize: 12.5, fontWeight: FontWeight.w600)),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
    return Row(
      children: [
        button(Icons.remove_circle_outline, 'Expense', 'expense',
            () => _addTransaction(chooser: false, type: 'expense')),
        button(Icons.document_scanner_outlined, 'Scan bill', 'scan',
            () => _addTransaction(chooser: false, scan: true)),
        button(Icons.add_circle_outline, 'Income', 'income',
            () => _addTransaction(chooser: false, type: 'income')),
        button(Icons.swap_horiz_rounded, 'Transfer', 'transfer',
            () => _addTransaction(chooser: false, type: 'transfer')),
      ],
    );
  }

  Widget _listCard(List<Widget> rows) => SoftCard(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
        child: Column(
          children: [
            for (var i = 0; i < rows.length; i++) ...[
              if (i > 0) const Divider(height: 1, color: AppColors.outline),
              rows[i],
            ],
          ],
        ),
      );

  Widget _homeRow({
    required IconData icon,
    required Color color,
    required String title,
    required String subtitle,
    required String trailing,
    Color? trailingColor,
    VoidCallback? onTap,
  }) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(13),
              ),
              child: Icon(icon, size: 19, color: color),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontWeight: FontWeight.w600, fontSize: 14.5)),
                  Text(subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          color: AppColors.inkSoft, fontSize: 12.5)),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Text(trailing,
                style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                    color: trailingColor ?? AppColors.ink)),
          ],
        ),
      ),
    );
  }

  Widget _homeHeading(String title, {String? link, VoidCallback? onLink}) =>
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 18, 4, 8),
        child: Row(
          children: [
            Expanded(
              child: Text(title,
                  style: const TextStyle(
                      fontSize: 17, fontWeight: FontWeight.w800)),
            ),
            if (link != null)
              TextButton(onPressed: onLink, child: Text(link)),
          ],
        ),
      );

  String _whenLabel(int days) => switch (days) {
        < -1 => '${-days} days late',
        -1 => 'Yesterday, late',
        0 => 'Today',
        1 => 'Tomorrow',
        _ => 'In $days days',
      };

  /// Card bills due within four days and anything late, plus entries left in
  /// Miscellaneous this month; then what else is due in the next two weeks.
  List<Widget> _attentionAndComingUp(String currency) {
    final attention = <Widget>[];
    final coming = <Widget>[];
    for (final r in _upcoming) {
      final (icon, color) = switch (r.kind) {
        ReminderKind.cardBill => (Icons.credit_card, const Color(0xFFB45309)),
        ReminderKind.loanEmi => (Icons.request_quote_outlined, AppColors.pinkText),
        ReminderKind.recurring => (Icons.event_repeat_outlined, AppColors.violet),
      };
      final urgent = r.isOverdue ||
          (r.kind == ReminderKind.cardBill && r.daysUntil <= 4);
      final row = _homeRow(
        icon: icon,
        color: color,
        title: r.title,
        subtitle: [
          _whenLabel(r.daysUntil),
          if ((r.detail ?? '').isNotEmpty) r.detail!,
        ].join(' · '),
        trailing: _wholeMoney(r.amountMinor, r.currencyCode),
        trailingColor: r.isOverdue ? AppColors.negative : null,
        onTap: () => _selectSection(FinanceSection.reminders),
      );
      if (urgent) {
        attention.add(row);
      } else if (coming.length < 3) {
        coming.add(row);
      }
    }
    var unsorted = 0;
    var unsortedMinor = 0;
    for (final row in _monthlyTransactions) {
      if (row['transaction_type'] != 'expense' ||
          row['reversal_of_id'] != null ||
          _reversedTransactionIds.contains(row['id']?.toString())) {
        continue;
      }
      final name =
          (row['category_name'] ?? '').toString().trim().toLowerCase();
      if (name.isEmpty ||
          name == 'miscellaneous' ||
          name == 'uncategorised' ||
          name == 'uncategorized') {
        unsorted++;
        unsortedMinor += (row['amount_minor'] as num?)?.toInt() ?? 0;
      }
    }
    if (unsorted >= 5) {
      attention.add(_homeRow(
        icon: Icons.sell_outlined,
        color: const Color(0xFFBE185D),
        title: '$unsorted entries in Miscellaneous',
        subtitle: '${_wholeMoney(unsortedMinor, currency)} this month · give them '
            'a category',
        trailing: 'Sort',
        trailingColor: AppColors.violet,
        onTap: () => _openTransactions(category: 'unsorted', type: 'expense'),
      ));
    }
    return [
      if (attention.isNotEmpty) ...[
        _homeHeading('Needs attention'),
        _listCard(attention.take(4).toList()),
      ],
      if (coming.isNotEmpty) ...[
        _homeHeading('Coming up',
            link: 'See all',
            onLink: () => _selectSection(FinanceSection.reminders)),
        _listCard(coming),
      ],
    ];
  }

  /// The three newest entries.
  List<Widget> _recentEntries(String currency) {
    final rows = [
      for (final row in _transactions)
        if (row['reversal_of_id'] == null) row,
    ].take(3).toList();
    if (rows.isEmpty) return const [];
    String accountName(String? id) =>
        _accounts
            .where((a) => a['id']?.toString() == id)
            .firstOrNull?['name']
            ?.toString() ??
        '';
    return [
      _homeHeading('Recent', link: 'All entries', onLink: _openTransactions),
      _listCard([
        for (final row in rows)
          () {
            final type = row['transaction_type']?.toString() ?? '';
            final reversed =
                _reversedTransactionIds.contains(row['id']?.toString());
            final description = (row['description'] ?? '').toString().trim();
            final category = (row['category_name'] ?? '').toString();
            final date =
                DateTime.tryParse(row['transaction_date']?.toString() ?? '');
            final amount = (row['amount_minor'] as num?)?.toInt() ?? 0;
            final code = row['currency_code']?.toString() ?? currency;
            final today = DateTime.now();
            final day = date == null
                ? null
                : DateTime(date.year, date.month, date.day)
                    .difference(DateTime(today.year, today.month, today.day))
                    .inDays;
            final when = date == null
                ? ''
                : day == 0
                    ? 'today'
                    : day == -1
                        ? 'yesterday'
                        : DateFormat('d MMM').format(date);
            final where = type == 'transfer'
                ? '${accountName(row['account_id']?.toString())} → '
                    '${accountName(row['transfer_account_id']?.toString())}'
                : '${category.isEmpty ? '' : '$category · '}'
                    '${accountName(row['account_id']?.toString())}';
            return _homeRow(
              icon: type == 'transfer'
                  ? Icons.swap_horiz_rounded
                  : category.isNotEmpty
                      ? categoryIconForName(category)
                      : type == 'income'
                          ? Icons.south_west
                          : Icons.north_east,
              color: type == 'income' ? AppColors.positive : AppColors.violet,
              title: description.isNotEmpty
                  ? description
                  : category.isNotEmpty
                      ? category
                      : 'Transfer',
              subtitle: [where, when].where((t) => t.isNotEmpty).join(' · '),
              trailing: reversed
                  ? 'Reversed'
                  : '${type == 'income' ? '+' : ''}${_wholeMoney(amount, code)}',
              trailingColor: reversed
                  ? AppColors.inkSoft
                  : type == 'income'
                      ? AppColors.positive
                      : null,
              onTap: _openTransactions,
            );
          }(),
      ]),
    ];
  }


  /// Spending so far this month, day by day, against last month's. Tapping
  /// the chart shows the figures for that day.
  Widget _spendingCard(String currency) {
    final now = DateTime.now();
    final daysInMonth = DateTime(now.year, now.month + 1, 0).day;
    final thisDaily = dailyTotalsMinor(
      rows: _monthlyTransactions,
      month: now,
      type: 'expense',
      currency: currency,
      reversedIds: _reversedTransactionIds,
    );
    List<int> running(List<int> daily) {
      var total = 0;
      return [for (final d in daily) total += d];
    }

    final thisRun = running(thisDaily).take(now.day).toList();
    final lastRun = running(_lastMonthDaily);
    final selected = (_spendDay ?? now.day).clamp(1, daysInMonth);
    final thisValue =
        selected <= thisRun.length ? thisRun[selected - 1] : null;
    final lastValue = lastRun.isEmpty
        ? null
        : lastRun[(selected - 1).clamp(0, lastRun.length - 1)];
    final lastName =
        DateFormat('MMMM').format(DateTime(now.year, now.month - 1));
    final diff = thisValue != null && lastValue != null
        ? thisValue - lastValue
        : null;

    return SoftCard(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 14,
            children: [
              Row(mainAxisSize: MainAxisSize.min, children: [
                Container(width: 14, height: 3, color: AppColors.pinkText),
                const SizedBox(width: 6),
                Text(DateFormat('MMMM').format(now),
                    style: const TextStyle(
                        fontSize: 12, color: AppColors.inkSoft)),
              ]),
              Row(mainAxisSize: MainAxisSize.min, children: [
                Container(
                    width: 14, height: 2, color: const Color(0xFFA5A3C8)),
                const SizedBox(width: 6),
                Text(lastName,
                    style: const TextStyle(
                        fontSize: 12, color: AppColors.inkSoft)),
              ]),
            ],
          ),
          const SizedBox(height: 8),
          LayoutBuilder(builder: (context, c) {
            void pick(Offset p) {
              final day = (p.dx / c.maxWidth * (daysInMonth - 1)).round() + 1;
              setState(() => _spendDay = day.clamp(1, daysInMonth));
            }

            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapDown: (d) => pick(d.localPosition),
              onHorizontalDragUpdate: (d) => pick(d.localPosition),
              child: SizedBox(
                width: c.maxWidth,
                height: 130,
                child: CustomPaint(
                  painter: _RunningSpendPainter(
                    thisMonth: thisRun,
                    lastMonth: lastRun,
                    days: daysInMonth,
                    selectedDay: selected,
                  ),
                ),
              ),
            );
          }),
          const SizedBox(height: 6),
          Text(
            thisValue == null
                ? '$selected ${DateFormat('MMM').format(now)}: still to come'
                    '${lastValue == null ? '' : ' · $lastName by then: ${_wholeMoney(lastValue, currency)}'}'
                : '${_wholeMoney(thisValue, currency)} by the ${_ordinal(selected)}'
                    '${diff == null ? '' : ' · ${_wholeMoney(diff.abs(), currency)} ${diff >= 0 ? 'more' : 'less'} than $lastName by then'}',
            style: const TextStyle(color: AppColors.inkSoft, fontSize: 12.5),
          ),
        ],
      ),
    );
  }

  static const _accountGroupOrder = <(String, Set<String>)>[
    ('Bank', {'bank'}),
    ('Cards', {'credit_card'}),
    ('Loans & lending', {'loan', 'receivable'}),
    ('Investments', {'investment'}),
    ('Cash & wallets', {'cash', 'wallet'}),
  ];

  /// Short names for the filter chips.
  static String _chipLabel(String group) => switch (group) {
        'Loans & lending' => 'Loans',
        'Investments' => 'Invest',
        'Cash & wallets' => 'Cash',
        _ => group,
      };

  /// Accounts as compact rows, grouped under Bank, Cash & wallets, Cards,
  /// Loans, Investments and Other.
  Widget _accountGroups(List<Map<String, dynamic>> accounts) {
    final known = {for (final g in _accountGroupOrder) ...g.$2};
    final groups = <(String, Set<String>?)>[
      for (final g in _accountGroupOrder) (g.$1, g.$2),
      ('Other', null),
    ];
    final children = <Widget>[];
    for (final (title, types) in groups) {
      final rows = [
        for (final a in accounts)
          if (types == null
              ? !known.contains(a['account_type']?.toString() ?? 'other')
              : types.contains(a['account_type']?.toString() ?? 'other'))
            a,
      ];
      if (rows.isEmpty) continue;
      final mixed = rows.map((a) => a['account_type']).toSet().length > 1;
      final (totalText, totalMinor) = _groupTotal(rows);
      children.add(Padding(
        padding: const EdgeInsets.only(top: 12),
        child: SoftCard(
          padding: const EdgeInsets.only(top: 6, bottom: 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 2),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(title,
                          style: const TextStyle(
                              fontWeight: FontWeight.w800, fontSize: 14.5)),
                    ),
                    Text(totalText,
                        style: TextStyle(
                            fontWeight: FontWeight.w800,
                            color: (totalMinor ?? 0) < 0
                                ? AppColors.negative
                                : AppColors.ink)),
                  ],
                ),
              ),
              for (var i = 0; i < rows.length; i++) ...[
                if (i > 0)
                  const Divider(
                      height: 1, indent: 64, color: AppColors.outline),
                _accountRow(rows[i], showType: mixed),
              ],
            ],
          ),
        ),
      ));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }

  /// A group's total (and its value) in the workspace currency; just the
  /// count when its accounts are in several currencies.
  (String, int?) _groupTotal(List<Map<String, dynamic>> rows) {
    final codes = rows.map((a) => a['currency_code']?.toString()).toSet();
    if (codes.length != 1) return ('${rows.length}', null);
    final total = rows.fold<int>(0, (sum, a) => sum + _balanceOf(a));
    final text = _wholeMoney(total.abs(), codes.first ?? 'INR');
    return (total < 0 ? '−$text' : text, total);
  }

  /// The next card bill or EMI for an account, from Coming up.
  Reminder? _nextReminderFor(String accountId, ReminderKind kind) {
    for (final r in _upcoming) {
      if (r.kind == kind && r.accountIds.contains(accountId)) return r;
    }
    return null;
  }

  Widget _accountRow(Map<String, dynamic> account, {required bool showType}) {
    final currency = account['currency_code']?.toString() ?? 'INR';
    final isShared = account['visibility'] == 'shared';
    final type = account['account_type']?.toString() ?? 'other';
    final institution = account['institution_name']?.toString() ?? '';
    final lastFour = account['last_four']?.toString() ?? '';
    final balanceMinor = _balanceOf(account);
    final isCreditCard = type == 'credit_card';
    final tint = isShared ? AppColors.violet : AppColors.skyText;

    final cardDetails = account['credit_card_details'] is Map
        ? Map<String, dynamic>.from(account['credit_card_details'] as Map)
        : null;
    final limitValue = cardDetails?['credit_limit_minor'];
    final creditLimitMinor = limitValue is num
        ? limitValue.toInt()
        : int.tryParse(limitValue?.toString() ?? '');

    // Card rules: outstanding is max(0, -balance); utilisation is not capped.
    final outstandingMinor =
        isCreditCard && balanceMinor < 0 ? -balanceMinor : 0;
    final creditBalanceMinor =
        isCreditCard ? creditCardCreditBalanceMinor(balanceMinor) : 0;
    final utilization = isCreditCard &&
            creditLimitMinor != null &&
            creditLimitMinor > 0
        ? outstandingMinor / creditLimitMinor
        : null;

    final details = <String>[
      if (showType) _accountTypeLabel(type),
      if (institution.isNotEmpty) institution,
      if (lastFour.isNotEmpty) '•••• $lastFour',
    ];
    final id = account['id']?.toString() ?? '';
    Widget? subtitle;
    Widget? usageBar;
    if (isCreditCard) {
      if (cardDetails == null || creditLimitMinor == null) {
        subtitle = Text('Card settings not set',
            style: TextStyle(color: Colors.orange.shade800, fontSize: 12));
      } else {
        final over = utilization! > 1;
        final bill = _nextReminderFor(id, ReminderKind.cardBill);
        subtitle = Text(
          over
              ? 'Over limit · ${(utilization * 100).toStringAsFixed(0)}% used'
              : bill != null
                  ? 'Due ${DateFormat('d MMM').format(bill.date)} · bill '
                      '${_wholeMoney(bill.amountMinor, currency)}'
                  : '${_wholeMoney(creditCardAvailableMinor(creditLimitMinor, balanceMinor), currency)} available · '
                      '${(utilization * 100).toStringAsFixed(0)}% used',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 12,
            color: over
                ? AppColors.negative
                : utilization >= 0.8
                    ? Colors.orange.shade800
                    : AppColors.inkSoft,
            fontWeight: over ? FontWeight.w700 : FontWeight.w400,
          ),
        );
        // The bar shows the share used, capped only in drawing.
        usageBar = Padding(
          padding: const EdgeInsets.only(top: 6, right: 24),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: LinearProgressIndicator(
              value: utilization.clamp(0.0, 1.0),
              minHeight: 5,
              backgroundColor: AppColors.outline,
              color: over || utilization >= 0.8
                  ? AppColors.negative
                  : const Color(0xFFB45309),
            ),
          ),
        );
      }
    } else if (type == 'loan') {
      final emi = _nextReminderFor(id, ReminderKind.loanEmi);
      subtitle = Text(
          emi != null
              ? 'Next EMI ${_wholeMoney(emi.amountMinor, currency)} · '
                  '${DateFormat('d MMM').format(emi.date)}'
              : balanceMinor == 0
                  ? 'Paid off'
                  : details.isEmpty
                      ? 'Loan'
                      : details.join(' · '),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(color: AppColors.inkSoft, fontSize: 12));
    } else if (type == 'receivable') {
      subtitle = Text(
          balanceMinor > 0 ? 'They owe you' : 'Settled',
          style: const TextStyle(color: AppColors.inkSoft, fontSize: 12));
    } else if (details.isNotEmpty) {
      subtitle = Text(details.join(' · '),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(color: AppColors.inkSoft, fontSize: 12));
    }

    final String amount;
    final String? amountNote;
    final Color amountColor;
    if (isCreditCard) {
      if (creditBalanceMinor > 0) {
        amount = _wholeMoney(creditBalanceMinor, currency);
        amountNote = 'in credit';
        amountColor = AppColors.positive;
      } else {
        amount = _wholeMoney(outstandingMinor, currency);
        amountNote = creditLimitMinor != null && creditLimitMinor > 0
            ? 'of ${_wholeMoney(creditLimitMinor, currency)}'
            : 'to pay';
        amountColor =
            outstandingMinor > 0 ? AppColors.negative : AppColors.ink;
      }
    } else if (type == 'loan') {
      amount = _wholeMoney(balanceMinor.abs(), currency);
      amountNote = 'to pay';
      amountColor = balanceMinor < 0 ? AppColors.negative : AppColors.ink;
    } else if (type == 'receivable') {
      amount = _wholeMoney(balanceMinor, currency);
      amountNote = null;
      amountColor = balanceMinor > 0 ? AppColors.positive : AppColors.ink;
    } else {
      amount = _wholeMoney(balanceMinor, currency);
      amountNote = null;
      amountColor = balanceMinor < 0 ? AppColors.negative : AppColors.ink;
    }

    return InkWell(
      onTap: () => _openAccount(account),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: tint.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(_accountIcon(type), color: tint, size: 20),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          account['name']?.toString() ?? 'Account',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontWeight: FontWeight.w700, fontSize: 14.5),
                        ),
                      ),
                      if (isShared) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: AppColors.violet.withValues(alpha: 0.10),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: const Text(
                            'SHARED',
                            style: TextStyle(
                              color: AppColors.violet,
                              fontSize: 9,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.3,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  if (subtitle != null) ...[
                    const SizedBox(height: 2),
                    subtitle,
                  ],
                  if (usageBar != null) usageBar,
                ],
              ),
            ),
            const SizedBox(width: 10),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 130),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerRight,
                    child: Text(
                      amount,
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 15,
                        color: amountColor,
                      ),
                    ),
                  ),
                  if (amountNote != null)
                    Text(amountNote,
                        style: const TextStyle(
                            color: AppColors.inkSoft, fontSize: 11)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// A section opened on top of the current screen, with a back arrow.
  Future<void> _pushPage(String title, Widget body) async {
    await Navigator.of(context).push<void>(MaterialPageRoute<void>(
      builder: (_) => GradientBackdrop(
        child: Scaffold(
          backgroundColor: Colors.transparent,
          appBar: AppBar(
            backgroundColor: Colors.transparent,
            title: Text(title),
          ),
          body: body,
        ),
      ),
    ));
    if (mounted) await _refresh();
  }

  Future<void> _openImportPage() {
    final household = _household!;
    return _pushPage(
      'Import statement',
      StatementImportScreen(
        householdId: household['id'] as String,
        accounts: List<Map<String, dynamic>>.from(_accounts),
        role: _role ?? 'viewer',
        onImported: _refresh,
      ),
    );
  }

  /// An account's own page. Loans and investments open their sections,
  /// which hold their details, EMIs and SIPs.
  Future<void> _openAccount(Map<String, dynamic> account) async {
    final type = account['account_type']?.toString() ?? 'other';
    final household = _household;
    if (household == null) return;
    if (type == 'loan' || type == 'receivable') {
      await _pushPage(
        'Loans & EMIs',
        LoansScreen(
          householdId: household['id'] as String,
          accounts: List<Map<String, dynamic>>.from(_accounts),
          role: _role ?? 'viewer',
          onChanged: _refresh,
          openLoanId: account['id']?.toString(),
        ),
      );
      return;
    }
    if (type == 'investment') {
      await _pushPage(
        'Investments',
        InvestmentsScreen(
          householdId: household['id'] as String,
          accounts: List<Map<String, dynamic>>.from(_accounts),
          role: _role ?? 'viewer',
          onChanged: _refresh,
          openAccountId: account['id']?.toString(),
        ),
      );
      return;
    }
    final isCreditCard = type == 'credit_card';
    await Navigator.of(context).push<void>(MaterialPageRoute<void>(
      builder: (_) => AccountScreen(
        account: Map<String, dynamic>.from(account),
        accounts: List<Map<String, dynamic>>.from(_accounts),
        householdId: household['id'] as String,
        role: _role ?? 'viewer',
        upcoming: _upcoming,
        actions: AccountActions(
          addEntry: ({
            required String type,
            String? accountId,
            String? targetId,
            int? amountMinor,
            String? notice,
          }) =>
              _addTransaction(
                  chooser: false,
                  type: type,
                  accountId: accountId,
                  targetId: targetId,
                  amountMinor: amountMinor,
                  notice: notice),
          edit: _canEditAccount(account) ? () => _editAccount(account) : null,
          statements: isCreditCard
              ? () => _openCreditCardStatements(account)
              : _role == 'viewer'
                  ? null
                  : () => _openImportPage(),
          manageCard: isCreditCard && _canManageCreditCardDetails
              ? () => _manageCreditCardDetails(account)
              : null,
        ),
      ),
    ));
    if (mounted) await _refresh();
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

/// Running totals: this month solid up to today, last month dashed, and a
/// mark on the day picked.
class _RunningSpendPainter extends CustomPainter {
  _RunningSpendPainter({
    required this.thisMonth,
    required this.lastMonth,
    required this.days,
    required this.selectedDay,
  });

  final List<int> thisMonth;
  final List<int> lastMonth;
  final int days;
  final int selectedDay;

  @override
  void paint(Canvas canvas, Size size) {
    final maxValue = [
      ...thisMonth,
      ...lastMonth,
      1,
    ].reduce((a, b) => a > b ? a : b);
    Offset at(int index, int value) => Offset(
          days <= 1 ? 0 : index / (days - 1) * size.width,
          size.height - 4 - value / maxValue * (size.height - 12),
        );
    final grid = Paint()
      ..color = const Color(0xFFEEEDF8)
      ..strokeWidth = 1;
    canvas.drawLine(Offset(0, size.height - 4),
        Offset(size.width, size.height - 4), grid);

    if (lastMonth.isNotEmpty) {
      final paint = Paint()
        ..color = const Color(0xFFA5A3C8)
        ..strokeWidth = 2
        ..style = PaintingStyle.stroke;
      for (var i = 1; i < lastMonth.length && i < days; i++) {
        if (i.isOdd) {
          canvas.drawLine(at(i - 1, lastMonth[i - 1]), at(i, lastMonth[i]),
              paint);
        }
      }
    }
    if (thisMonth.isNotEmpty) {
      final path = Path()..moveTo(at(0, thisMonth[0]).dx, at(0, thisMonth[0]).dy);
      for (var i = 1; i < thisMonth.length; i++) {
        final p = at(i, thisMonth[i]);
        path.lineTo(p.dx, p.dy);
      }
      canvas.drawPath(
          path,
          Paint()
            ..color = AppColors.pinkText
            ..strokeWidth = 2.6
            ..style = PaintingStyle.stroke);
    }
    final x = at(selectedDay - 1, 0).dx;
    canvas.drawLine(Offset(x, 0), Offset(x, size.height - 4),
        Paint()
          ..color = AppColors.violet.withValues(alpha: 0.35)
          ..strokeWidth = 1.5);
    if (selectedDay <= thisMonth.length) {
      canvas.drawCircle(at(selectedDay - 1, thisMonth[selectedDay - 1]), 4.5,
          Paint()..color = AppColors.pinkText);
    }
  }

  @override
  bool shouldRepaint(_RunningSpendPainter old) =>
      old.thisMonth != thisMonth ||
      old.lastMonth != lastMonth ||
      old.selectedDay != selectedDay;
}
