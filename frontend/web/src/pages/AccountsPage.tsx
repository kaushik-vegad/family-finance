import {
  AlertCircle,
  Banknote,
  Building2,
  ChevronRight,
  CreditCard,
  HandCoins,
  Landmark,
  Loader2,
  Pencil,
  PiggyBank,
  Plus,
  TrendingUp,
  UserRound,
  Users,
  Wallet,
} from 'lucide-react'
import { useMemo, useState } from 'react'
import { AccountDetailDrawer } from '../components/AccountDetailDrawer'
import { AddAccountDrawer } from '../components/AddAccountDrawer'
import { useAuth } from '../contexts/AuthContext'
import { useWorkspace } from '../contexts/WorkspaceContext'
import { formatAccountType } from '../lib/accountRules'
import { todayIstIso } from '../lib/dateUtils'
import {
  accruedValueMinor,
  latestValuations,
  useWorkspaceInvestments,
} from '../lib/investmentRules'
import { formatMoney } from '../lib/moneyFormat'
import {
  resolveMemberLabel,
  useWorkspaceAccounts,
  useWorkspaceMemberNames,
  type AccountBalanceRow,
} from '../lib/workspaceData'

function formatOrdinalDay(day: number): string {
  if (day >= 11 && day <= 13) return `${day}th`
  switch (day % 10) {
    case 1:
      return `${day}st`
    case 2:
      return `${day}nd`
    case 3:
      return `${day}rd`
    default:
      return `${day}th`
  }
}

function AccountIcon({ type }: { type: AccountBalanceRow['account_type'] }) {
  const iconClass = 'h-5 w-5 text-violet-accent'
  switch (type) {
    case 'bank':
      return <Landmark className={iconClass} />
    case 'cash':
      return <Banknote className={iconClass} />
    case 'wallet':
      return <Wallet className={iconClass} />
    case 'credit_card':
      return <CreditCard className={iconClass} />
    case 'investment':
      return <TrendingUp className={iconClass} />
    case 'loan':
      return <Building2 className={iconClass} />
    case 'receivable':
      return <HandCoins className={iconClass} />
    default:
      return <PiggyBank className={iconClass} />
  }
}

function VisibilityBadge({ visibility }: { visibility: AccountBalanceRow['visibility'] }) {
  const isShared = visibility === 'shared'
  return (
    <span
      className={`inline-flex shrink-0 items-center gap-1 rounded-full px-2.5 py-0.5 text-[11px] font-semibold whitespace-nowrap ${
        isShared
          ? 'bg-violet-100 text-violet-900 ring-1 ring-violet-300/80'
          : 'bg-sky-100 text-sky-900 ring-1 ring-sky-300/80'
      }`}
    >
      {isShared ? <Users className="h-3 w-3" /> : <UserRound className="h-3 w-3" />}
      {isShared ? 'Shared' : 'Personal'}
    </span>
  )
}

export function AccountsPage() {
  const { user } = useAuth()
  const { activeWorkspace, memberRole } = useWorkspace()
  const workspaceId = activeWorkspace?.id
  const baseCurrency = activeWorkspace?.base_currency ?? 'INR'
  const isPersonalWorkspace = activeWorkspace?.workspace_type === 'personal'

  const [drawerOpen, setDrawerOpen] = useState(false)
  const [editingAccount, setEditingAccount] = useState<AccountBalanceRow | null>(null)
  const [selectedAccountId, setSelectedAccountId] = useState<string | null>(null)
  const [useMarketValue, setUseMarketValue] = useState(true)

  const canCreateAccount =
    Boolean(activeWorkspace) &&
    (isPersonalWorkspace
      ? memberRole === 'owner'
      : memberRole === 'owner' || memberRole === 'admin')

  const canEditAccount = (account: AccountBalanceRow): boolean => {
    if (isPersonalWorkspace) {
      return memberRole === 'owner' && account.owner_user_id === user?.id
    }
    return (memberRole === 'owner' || memberRole === 'admin') && account.visibility === 'shared'
  }

  const openAddDrawer = () => {
    setEditingAccount(null)
    setDrawerOpen(true)
  }

  const openEditDrawer = (account: AccountBalanceRow) => {
    setEditingAccount(account)
    setDrawerOpen(true)
  }

  const closeDrawer = () => {
    setDrawerOpen(false)
    setEditingAccount(null)
  }

  const {
    data: accounts = [],
    isLoading,
    error,
    refetch,
  } = useWorkspaceAccounts(workspaceId)
  const { data: memberNames = {} } = useWorkspaceMemberNames(workspaceId)

  const investmentAccountIds = useMemo(
    () => accounts.filter((a) => a.account_type === 'investment').map((a) => a.id),
    [accounts],
  )
  const { data: investmentsData } = useWorkspaceInvestments(workspaceId, investmentAccountIds)

  const marketValueByAccountId = useMemo(() => {
    const map = new Map<string, number>()
    if (!investmentsData || investmentAccountIds.length === 0) return map
    const latest = latestValuations(investmentsData.valuations)
    for (const [accountId, val] of latest.entries()) {
      map.set(accountId, val.valueMinor)
    }
    const todayIso = todayIstIso()
    for (const detail of investmentsData.details) {
      if (detail.interest_rate_bps === null || detail.interest_rate_bps <= 0) continue
      const acc = accounts.find((a) => a.id === detail.account_id)
      const accrued = accruedValueMinor({
        openingMinor: Number(acc?.opening_balance_minor ?? 0),
        openingDate: detail.opening_date,
        transfers: investmentsData.transfers[detail.account_id] ?? [],
        rateBps: Number(detail.interest_rate_bps),
        compounding: detail.compounding,
        maturityDate: detail.maturity_date,
        asOfIso: todayIso,
      })
      map.set(detail.account_id, accrued)
    }
    return map
  }, [investmentsData, investmentAccountIds.length, accounts])

  const hasMarketOverrides = marketValueByAccountId.size > 0

  const getEffectiveBalance = (account: AccountBalanceRow): number => {
    const book = Number(account.current_balance_minor ?? 0)
    if (useMarketValue && account.account_type === 'investment') {
      const market = marketValueByAccountId.get(account.id)
      if (market !== undefined) return market
    }
    return book
  }

  const selectedAccount = useMemo(
    () => accounts.find((a) => a.id === selectedAccountId) ?? null,
    [accounts, selectedAccountId],
  )

  const totals = useMemo(() => {
    const inBase = accounts.filter((a) => a.currency_code === baseCurrency)
    let assetsMinor = 0
    let liabilitiesMinor = 0
    for (const account of inBase) {
      const book = Number(account.current_balance_minor ?? 0)
      const bal =
        useMarketValue && account.account_type === 'investment'
          ? (marketValueByAccountId.get(account.id) ?? book)
          : book
      if (bal >= 0) assetsMinor += bal
      else liabilitiesMinor += Math.abs(bal)
    }
    return {
      assetsMinor,
      liabilitiesMinor,
      netMinor: assetsMinor - liabilitiesMinor,
      otherCurrencyCount: accounts.length - inBase.length,
    }
  }, [accounts, baseCurrency, useMarketValue, marketValueByAccountId])

  return (
    <section className="space-y-6">
      <div className="flex flex-wrap items-end justify-between gap-3">
        <div>
          <p className="text-xs font-extrabold tracking-[0.08em] text-violet-accent">MONEY</p>
          <h1 className="mt-1 text-3xl font-normal tracking-tight text-ink">Accounts</h1>
          <p className="mt-1 text-sm text-ink-soft">
            Personal and shared balances in {activeWorkspace?.name ?? 'your workspace'}.
          </p>
        </div>
        <div className="flex flex-wrap items-center gap-2.5">
          {hasMarketOverrides && (
            <button
              type="button"
              onClick={() => setUseMarketValue((v) => !v)}
              aria-pressed={useMarketValue}
              className={`inline-flex shrink-0 items-center gap-1.5 rounded-full border px-3 py-1 text-xs font-semibold transition ${
                useMarketValue
                  ? 'border-violet-300 bg-violet-50 text-violet-accent'
                  : 'border-outline bg-white text-ink-soft hover:bg-canvas'
              }`}
            >
              <TrendingUp className="h-3.5 w-3.5" />
              <span>{useMarketValue ? 'Investments: Market value' : 'Investments: Book value'}</span>
            </button>
          )}
          <span className="rounded-full border border-outline bg-white px-3 py-1 text-xs font-semibold text-ink-soft tabular-nums">
            {accounts.length} {accounts.length === 1 ? 'account' : 'accounts'}
          </span>
          {canCreateAccount && (
            <button
              type="button"
              onClick={openAddDrawer}
              className="btn-gradient inline-flex shrink-0 items-center gap-1.5 rounded-full px-4 py-2 text-sm font-semibold whitespace-nowrap"
            >
              <Plus className="h-4 w-4" />
              <span>Add Account</span>
            </button>
          )}
        </div>
      </div>

      {/* High-contrast summary row */}
      <div className="grid grid-cols-1 gap-4 sm:grid-cols-3">
        <div className="card-surface overflow-hidden">
          <div className="gradient-primary h-1" />
          <div className="p-5">
            <p className="text-xs font-bold tracking-[0.08em] text-ink-soft uppercase">
              Net balance
            </p>
            <p className="mt-2 text-2xl font-semibold text-ink tabular-nums">
              {formatMoney(totals.netMinor, baseCurrency)}
            </p>
            {totals.otherCurrencyCount > 0 && (
              <p className="mt-1 text-xs text-ink-soft">
                Excludes {totals.otherCurrencyCount} non-{baseCurrency} account
                {totals.otherCurrencyCount === 1 ? '' : 's'}
              </p>
            )}
          </div>
        </div>
        <div className="card-surface p-5">
          <p className="text-xs font-bold tracking-[0.08em] text-ink-soft uppercase">Assets</p>
          <p className="mt-2 text-2xl font-semibold text-positive tabular-nums">
            {formatMoney(totals.assetsMinor, baseCurrency)}
          </p>
        </div>
        <div className="card-surface p-5">
          <p className="text-xs font-bold tracking-[0.08em] text-ink-soft uppercase">
            Owed / credit used
          </p>
          <p className="mt-2 text-2xl font-semibold text-negative tabular-nums">
            {formatMoney(totals.liabilitiesMinor, baseCurrency)}
          </p>
        </div>
      </div>

      {/* Accounts list */}
      {isLoading ? (
        <div className="card-surface flex items-center gap-3 p-6 text-sm font-medium text-ink-soft">
          <Loader2 className="h-4 w-4 animate-spin text-violet-accent" />
          <span>Loading accounts…</span>
        </div>
      ) : error ? (
        <div className="card-surface p-6">
          <div className="flex items-start gap-2.5 text-sm font-medium text-negative">
            <AlertCircle className="mt-0.5 h-4 w-4 shrink-0" />
            <span>Could not load accounts: {error.message}</span>
          </div>
          <button
            type="button"
            onClick={() => void refetch()}
            className="btn-gradient mt-4 rounded-full px-4 py-2 text-sm font-semibold"
          >
            Try again
          </button>
        </div>
      ) : accounts.length === 0 ? (
        <div className="card-surface p-8 text-center">
          <div className="mx-auto flex h-12 w-12 items-center justify-center rounded-2xl bg-violet-50 text-violet-accent">
            <Wallet className="h-6 w-6" />
          </div>
          <h2 className="mt-3 text-base font-semibold text-ink">No accounts yet</h2>
          <p className="mt-1 text-sm text-ink-soft">
            {canCreateAccount
              ? 'Add a bank account, cash wallet, or credit card to start tracking balances.'
              : 'Ask a workspace owner or admin to add shared accounts.'}
          </p>
          {canCreateAccount && (
            <button
              type="button"
              onClick={openAddDrawer}
              className="btn-gradient mt-5 inline-flex items-center gap-1.5 rounded-full px-5 py-2.5 text-sm font-semibold"
            >
              <Plus className="h-4 w-4" />
              <span>Add Account</span>
            </button>
          )}
        </div>
      ) : (
        <div className="card-surface overflow-hidden">
          <ul className="divide-y divide-outline">
            {accounts.map((account) => {
              const bookBalance = Number(account.current_balance_minor ?? 0)
              const marketValue =
                account.account_type === 'investment'
                  ? marketValueByAccountId.get(account.id)
                  : undefined
              const marketActive = useMarketValue && marketValue !== undefined
              const balance = marketActive ? marketValue : bookBalance
              const ownerLabel =
                account.visibility === 'shared'
                  ? 'Shared with household'
                  : resolveMemberLabel(account.owner_user_id, memberNames, user?.id)
              const cardDetails =
                account.account_type === 'credit_card' ? account.credit_card_details : null
              const editable = canEditAccount(account)

              return (
                <li
                  key={account.id}
                  onClick={() => setSelectedAccountId(account.id)}
                  role="button"
                  tabIndex={0}
                  onKeyDown={(e) => {
                    if (e.key === 'Enter' || e.key === ' ') {
                      e.preventDefault()
                      setSelectedAccountId(account.id)
                    }
                  }}
                  className="flex cursor-pointer flex-col gap-3 p-4 transition hover:bg-canvas/70 focus-visible:bg-canvas/70 focus-visible:outline-none sm:flex-row sm:items-center sm:justify-between sm:px-6"
                >
                  <div className="flex min-w-0 items-start gap-3.5 sm:items-center">
                    <div className="flex h-10 w-10 shrink-0 items-center justify-center rounded-2xl bg-violet-50">
                      <AccountIcon type={account.account_type} />
                    </div>
                    <div className="min-w-0">
                      <div className="flex flex-wrap items-center gap-2">
                        <span className="text-sm font-semibold text-ink">{account.name}</span>
                        <VisibilityBadge visibility={account.visibility} />
                        {marketActive && (
                          <span className="rounded-full bg-violet-100 px-2 py-0.5 text-[10px] font-semibold text-violet-900">
                            Market value
                          </span>
                        )}
                      </div>
                      <p className="mt-0.5 flex flex-wrap items-center gap-x-2 gap-y-0.5 text-xs text-ink-soft">
                        <span>{formatAccountType(account.account_type)}</span>
                        {account.institution_name && (
                          <>
                            <span aria-hidden="true">·</span>
                            <span>{account.institution_name}</span>
                          </>
                        )}
                        {account.last_four && (
                          <>
                            <span aria-hidden="true">·</span>
                            <span className="tabular-nums">•••• {account.last_four}</span>
                          </>
                        )}
                        <span aria-hidden="true">·</span>
                        <span className="font-medium text-ink">
                          {account.visibility === 'shared' ? ownerLabel : `Owner: ${ownerLabel}`}
                        </span>
                      </p>
                      {cardDetails && (
                        <p className="mt-0.5 flex flex-wrap items-center gap-x-2 gap-y-0.5 text-xs text-ink-soft tabular-nums">
                          <span>
                            Limit:{' '}
                            <span className="font-medium text-ink">
                              {formatMoney(
                                Number(cardDetails.credit_limit_minor),
                                account.currency_code,
                                { decimalDigits: 0 },
                              )}
                            </span>
                          </span>
                          <span aria-hidden="true">·</span>
                          <span>Closes {formatOrdinalDay(cardDetails.statement_closing_day)}</span>
                          <span aria-hidden="true">·</span>
                          <span>Due {formatOrdinalDay(cardDetails.payment_due_day)}</span>
                        </p>
                      )}
                    </div>
                  </div>

                  <div className="flex items-center justify-between gap-3 pl-13.5 sm:justify-end sm:gap-3 sm:pl-0">
                    <div className="flex items-baseline gap-2 sm:flex-col sm:items-end sm:gap-0.5">
                      <span
                        className={`text-base font-semibold tabular-nums ${
                          balance < 0 ? 'text-negative' : 'text-ink'
                        }`}
                      >
                        {formatMoney(balance, account.currency_code)}
                      </span>
                      <span className="text-[11px] font-medium text-ink-soft tabular-nums">
                        {marketActive
                          ? `Book ${formatMoney(bookBalance, account.currency_code, { decimalDigits: 0 })}`
                          : account.currency_code}
                      </span>
                    </div>

                    {editable && (
                      <button
                        type="button"
                        onClick={(e) => {
                          e.stopPropagation()
                          openEditDrawer(account)
                        }}
                        aria-label={`Edit ${account.name}`}
                        className="inline-flex shrink-0 items-center gap-1.5 rounded-full border border-outline bg-white px-3 py-1.5 text-xs font-semibold text-ink-soft transition hover:border-violet-300 hover:bg-violet-50 hover:text-violet-accent"
                      >
                        <Pencil className="h-3.5 w-3.5" aria-hidden="true" />
                        <span>Edit</span>
                      </button>
                    )}
                    <ChevronRight className="hidden h-4 w-4 shrink-0 text-ink-soft/60 sm:block" />
                  </div>
                </li>
              )
            })}
          </ul>
        </div>
      )}

      <AccountDetailDrawer
        open={Boolean(selectedAccount)}
        account={selectedAccount}
        displayBalanceMinor={selectedAccount ? getEffectiveBalance(selectedAccount) : undefined}
        marketValueActive={Boolean(
          selectedAccount &&
            useMarketValue &&
            selectedAccount.account_type === 'investment' &&
            marketValueByAccountId.has(selectedAccount.id),
        )}
        onClose={() => setSelectedAccountId(null)}
        onEdit={(acc) => openEditDrawer(acc)}
      />

      <AddAccountDrawer
        open={drawerOpen}
        account={editingAccount}
        onClose={closeDrawer}
      />
    </section>
  )
}
