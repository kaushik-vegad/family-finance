import '../models/money_format.dart';
import 'package:intl/intl.dart';
import '../theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';

/// Balance sheet for the accounts visible to the signed-in household member.
///
/// Positive account balances are shown as assets. Negative balances are shown
/// as liabilities using their absolute value. Each currency is calculated
/// independently; values in different currencies are never combined.
class BalanceSheetScreen extends StatefulWidget {
  const BalanceSheetScreen({
    super.key,
    required this.householdName,
    required this.accounts,
    required this.initialCurrency,
    required this.onRefresh,
  });

  final String householdName;
  final List<Map<String, dynamic>> accounts;
  final String initialCurrency;
  final Future<void> Function() onRefresh;

  @override
  State<BalanceSheetScreen> createState() => _BalanceSheetScreenState();
}

class _BalanceSheetScreenState extends State<BalanceSheetScreen> {
  static const _assetColor = AppColors.positive;
  static const _liabilityColor = AppColors.pinkText;
  static const _netWorthColor = AppColors.positive;

  late String _currency;

  @override
  void initState() {
    super.initState();
    final currencies = _availableCurrencies;
    _currency = currencies.contains(widget.initialCurrency)
        ? widget.initialCurrency
        : currencies.first;
  }

  @override
  @override
  void didUpdateWidget(covariant BalanceSheetScreen oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (oldWidget.initialCurrency != widget.initialCurrency) {
      _currency = widget.initialCurrency;
    }
  }

  List<String> get _availableCurrencies {
    final values = widget.accounts
        .map((account) => account['currency_code']?.toString() ?? '')
        .where((value) => value.isNotEmpty)
        .toSet();

    values.add(widget.initialCurrency);

    final currencies = values.toList()..sort();
    return currencies;
  }

  List<Map<String, dynamic>> get _currencyAccounts => widget.accounts
      .where((account) => account['currency_code'] == _currency)
      .toList();

  int _balanceOf(Map<String, dynamic> account) =>
      (account['current_balance_minor'] as num?)?.toInt() ?? 0;

  List<Map<String, dynamic>> get _assetAccounts =>
      _currencyAccounts.where((account) => _balanceOf(account) >= 0).toList()
        ..sort((a, b) => a['name']
            .toString()
            .toLowerCase()
            .compareTo(b['name'].toString().toLowerCase()));

  List<Map<String, dynamic>> get _liabilityAccounts =>
      _currencyAccounts.where((account) => _balanceOf(account) < 0).toList()
        ..sort((a, b) => a['name']
            .toString()
            .toLowerCase()
            .compareTo(b['name'].toString().toLowerCase()));

  int get _totalAssets => _assetAccounts.fold<int>(
        0,
        (total, account) => total + _balanceOf(account),
      );

  int get _totalLiabilities => _liabilityAccounts.fold<int>(
        0,
        (total, account) => total + _balanceOf(account).abs(),
      );

  int get _netWorth => _totalAssets - _totalLiabilities;

  String _money(int minor, {bool absolute = false}) {
    final value = absolute ? minor.abs() : minor;
    try {
      return moneyFormat(_currency, decimalDigits: 2)
          .format(value / 100);
    } catch (_) {
      return '$_currency ${(value / 100).toStringAsFixed(2)}';
    }
  }

  String _accountTypeLabel(Object? type) => switch (type?.toString()) {
        'bank' => 'Bank account',
        'cash' => 'Cash',
        'wallet' => 'Wallet',
        'credit_card' => 'Credit card',
        'investment' => 'Investment',
        'loan' => 'Loan',
        'receivable' => 'Money lent',
        _ => 'Other account',
      };

  IconData _accountIcon(Object? type) => switch (type?.toString()) {
        'bank' => Icons.account_balance_outlined,
        'cash' => Icons.payments_outlined,
        'wallet' => Icons.account_balance_wallet_outlined,
        'credit_card' => Icons.credit_card_outlined,
        'investment' => Icons.show_chart,
        'loan' => Icons.request_quote_outlined,
        'receivable' => Icons.handshake_outlined,
        _ => Icons.savings_outlined,
      };

  Widget _metricCard({
    required String label,
    required String value,
    required IconData icon,
    required Color color,
    String? footnote,
    bool highlight = false,
  }) {
    final content = Row(
      children: [
        Container(
          width: 46,
          height: 46,
          decoration: BoxDecoration(
            color: highlight
                ? Colors.white.withValues(alpha: 0.7)
                : color.withValues(alpha: 0.11),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Icon(icon, color: color),
        ),
        const SizedBox(width: 12),
        Expanded(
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
                  value,
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: 21,
                    fontWeight: FontWeight.w700,
                    color: highlight ? color : AppColors.ink,
                  ),
                ),
              ),
              if (footnote != null) ...[
                const SizedBox(height: 2),
                Text(footnote,
                    style: const TextStyle(
                        color: AppColors.inkSoft, fontSize: 11)),
              ],
            ],
          ),
        ),
      ],
    );
    if (!highlight) {
      return SoftCard(padding: const EdgeInsets.all(18), child: content);
    }
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        gradient: AppGradients.heroSoft,
        borderRadius: BorderRadius.circular(24),
        boxShadow: appCardShadow,
      ),
      child: content,
    );
  }

  Widget _metricRow(List<Widget> cards) {
    return LayoutBuilder(builder: (context, c) {
      const gap = 14.0;
      final cols = c.maxWidth >= 820 ? cards.length : 1;
      final w = (c.maxWidth - gap * (cols - 1)) / cols;
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        children: [for (final card in cards) SizedBox(width: w, child: card)],
      );
    });
  }

  Widget _sectionCard({
    required String title,
    required IconData icon,
    required Color color,
    required List<Map<String, dynamic>> accounts,
    required bool isLiability,
    required String emptyMessage,
  }) {
    final total = isLiability ? _totalLiabilities : _totalAssets;
    return SoftCard(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.11),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Icon(icon, color: color, size: 19),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                      fontSize: 17, fontWeight: FontWeight.w700),
                ),
              ),
              Text(
                '${accounts.length} ${accounts.length == 1 ? 'account' : 'accounts'}',
                style:
                    const TextStyle(color: AppColors.inkSoft, fontSize: 12),
              ),
            ],
          ),
          const SizedBox(height: 14),
          if (accounts.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 18),
              child: Center(
                child: Text(emptyMessage,
                    style: const TextStyle(color: AppColors.inkSoft)),
              ),
            )
          else
            Column(
              children: accounts.map((account) {
                final balance = _balanceOf(account);
                final isShared = account['visibility'] == 'shared';
                final name = account['name']?.toString() ?? 'Account';
                final subtitle =
                    '${_accountTypeLabel(account['account_type'])} · '
                    '${isShared ? 'Shared' : 'Personal'}';
                final share = total == 0
                    ? 0.0
                    : (balance.abs() / total.abs()).clamp(0.0, 1.0);

                return Container(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  decoration: const BoxDecoration(
                    border:
                        Border(bottom: BorderSide(color: AppColors.outline)),
                  ),
                  child: Column(
                    children: [
                      Row(
                        children: [
                          Container(
                            width: 42,
                            height: 42,
                            decoration: BoxDecoration(
                              color: color.withValues(alpha: 0.10),
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: Icon(_accountIcon(account['account_type']),
                                color: color, size: 20),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                        fontWeight: FontWeight.w600,
                                        fontSize: 15)),
                                const SizedBox(height: 3),
                                Text(subtitle,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                        color: AppColors.inkSoft,
                                        fontSize: 12)),
                              ],
                            ),
                          ),
                          const SizedBox(width: 12),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Text(
                                _money(balance, absolute: isLiability),
                                style: TextStyle(
                                    color: color,
                                    fontWeight: FontWeight.w700,
                                    fontSize: 15),
                              ),
                              const SizedBox(height: 3),
                              Text('${(share * 100).round()}% of total',
                                  style: const TextStyle(
                                      color: AppColors.inkSoft,
                                      fontSize: 11)),
                            ],
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(99),
                        child: LinearProgressIndicator(
                          value: share,
                          minHeight: 6,
                          color: color,
                          backgroundColor: AppColors.outline,
                        ),
                      ),
                    ],
                  ),
                );
              }).toList(),
            ),
          if (accounts.isNotEmpty) ...[
            const SizedBox(height: 14),
            Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(
                color: AppColors.background,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text('Total $title',
                        style: const TextStyle(fontWeight: FontWeight.w700)),
                  ),
                  Text(
                    _money(total),
                    style: TextStyle(
                        color: color,
                        fontWeight: FontWeight.w700,
                        fontSize: 16),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _emptyState() {
    return SoftCard(
      padding: const EdgeInsets.all(28),
      child: Padding(
        padding: EdgeInsets.zero,
        child: Column(
          children: [
            Icon(
              Icons.account_balance_wallet_outlined,
              size: 42,
              color: AppColors.inkSoft,
            ),
            const SizedBox(height: 12),
            const Text(
              'No accounts available yet',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 6),
            Text(
              'Add an account to start building your balance sheet.',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppColors.inkSoft),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final assets = _assetAccounts;
    final liabilities = _liabilityAccounts;
    final netWorthColor = _netWorth >= 0 ? _netWorthColor : _liabilityColor;

    return RefreshIndicator(
      onRefresh: widget.onRefresh,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1250),
          child: ListView(
            key: const PageStorageKey<String>('balance-sheet-page-list'),
            padding: const EdgeInsets.fromLTRB(20, 28, 20, 40),
            children: [
              ScreenTitle(title: 'Balance Sheet', subtitle: '${widget.householdName} · Assets, liabilities and household net worth.'),
              const SizedBox(height: 18),
              Wrap(
                spacing: 12,
                runSpacing: 10,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SizedBox(
                    width: 155,
                    child: DropdownButtonFormField<String>(
                      initialValue: _currency,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Currency',
                        prefixIcon: Icon(Icons.currency_exchange),
                      ),
                      items: _availableCurrencies
                          .map(
                            (currency) => DropdownMenuItem(
                              value: currency,
                              child: Text(currency),
                            ),
                          )
                          .toList(),
                      onChanged: (value) {
                        if (value != null) {
                          setState(() => _currency = value);
                        }
                      },
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      'As of ${DateFormat('d MMM yyyy').format(DateTime.now())}',
                      style: TextStyle(
                        color: AppColors.inkSoft,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              if (widget.accounts.isEmpty)
                _emptyState()
              else ...[
                _metricRow([
                    _metricCard(
                      label: 'Total assets',
                      value: _money(_totalAssets),
                      icon: Icons.account_balance_wallet_outlined,
                      color: _assetColor,
                      footnote: '${assets.length} asset accounts',
                    ),
                    _metricCard(
                      label: 'Total liabilities',
                      value: _money(_totalLiabilities),
                      icon: Icons.credit_card_outlined,
                      color: _liabilityColor,
                      footnote: '${liabilities.length} liability accounts',
                    ),
                    _metricCard(
                      label: 'Net worth',
                      value: _money(_netWorth),
                      icon: Icons.account_balance_outlined,
                      color: netWorthColor,
                      footnote: 'Assets minus liabilities',
                      highlight: true,
                    ),
                ]),
                const SizedBox(height: 18),
                LayoutBuilder(builder: (context, c) {
                  final assetsCard = _sectionCard(
                  title: 'Assets',
                  icon: Icons.trending_up_rounded,
                  color: _assetColor,
                  accounts: assets,
                  isLiability: false,
                  emptyMessage:
                      'No positive account balances in this currency.',
                );
                  final liabilitiesCard = _sectionCard(
                  title: 'Liabilities',
                  icon: Icons.trending_down_rounded,
                  color: _liabilityColor,
                  accounts: liabilities,
                  isLiability: true,
                  emptyMessage:
                      'No negative account balances in this currency.',
                );
                  if (c.maxWidth < 900) {
                    return Column(children: [
                      assetsCard,
                      const SizedBox(height: 14),
                      liabilitiesCard,
                    ]);
                  }
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: assetsCard),
                      const SizedBox(width: 14),
                      Expanded(child: liabilitiesCard),
                    ],
                  );
                }),
                const SizedBox(height: 12),
                Text(
                  'Reporting note: this view uses the current balances of accounts visible to your household role. Positive balances are classified as assets; negative balances are classified as liabilities. Record amounts owed on credit cards as negative balances. Currency totals are kept separate and are not converted using exchange rates.',
                  style: TextStyle(
                    color: AppColors.inkSoft,
                    fontSize: 11,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
