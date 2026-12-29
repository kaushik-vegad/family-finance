import {
  AlertCircle,
  Banknote,
  Building2,
  CreditCard,
  HandCoins,
  Landmark,
  Loader2,
  PiggyBank,
  Plus,
  TrendingUp,
  UserRound,
  Users,
  Wallet,
} from 'lucide-react'
import { useMemo, useState } from 'react'
import { AddAccountDrawer } from '../components/AddAccountDrawer'
import { useAuth } from '../contexts/AuthContext'
import { useWorkspace } from '../contexts/WorkspaceContext'
import { formatAccountType } from '../lib/accountRules'
import { formatMoney } from '../lib/moneyFormat'
import {
  resolveMemberLabel,
  useWorkspaceAccounts,
  useWorkspaceMemberNames,
  type AccountBalanceRow,
} from '../lib/workspaceData'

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
  const { activeWorkspace } = useWorkspace()
  const workspaceId = activeWorkspace?.id
  const baseCurrency = activeWorkspace?.base_currency ?? 'INR'

  const [addAccountOpen, setAddAccountOpen] = useState(false)

  const {
    data: accounts = [],
    isLoading,
    error,
    refetch,
  } = useWorkspaceAccounts(workspaceId)
  const { data: memberNames = {} } = useWorkspaceMemberNames(workspaceId)

  const totals = useMemo(() => {
    const inBase = accounts.filter((a) => a.currency_code === baseCurrency)
    let assetsMinor = 0
    let liabilitiesMinor = 0
    for (const account of inBase) {
      const bal = Number(account.current_balance_minor ?? 0)
      if (bal >= 0) assetsMinor += bal
      else liabilitiesMinor += Math.abs(bal)
    }
    return {
      assetsMinor,
      liabilitiesMinor,
      netMinor: assetsMinor - liabilitiesMinor,
      otherCurrencyCount: accounts.length - inBase.length,
    }
  }, [accounts, baseCurrency])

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
        <div className="flex items-center gap-2.5">
          <span className="rounded-full border border-outline bg-white px-3 py-1 text-xs font-semibold text-ink-soft tabular-nums">
            {accounts.length} {accounts.length === 1 ? 'account' : 'accounts'}
          </span>
          <button
            type="button"
            onClick={() => setAddAccountOpen(true)}
            className="btn-gradient inline-flex shrink-0 items-center gap-1.5 rounded-full px-4 py-2 text-sm font-semibold whitespace-nowrap"
          >
            <Plus className="h-4 w-4" />
            <span>Add Account</span>
          </button>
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
            Add a bank account, cash wallet, or credit card to start tracking balances.
          </p>
          <button
            type="button"
            onClick={() => setAddAccountOpen(true)}
            className="btn-gradient mt-5 inline-flex items-center gap-1.5 rounded-full px-5 py-2.5 text-sm font-semibold"
          >
            <Plus className="h-4 w-4" />
            <span>Add Account</span>
          </button>
        </div>
      ) : (
        <div className="card-surface overflow-hidden">
          <ul className="divide-y divide-outline">
            {accounts.map((account) => {
              const balance = Number(account.current_balance_minor ?? 0)
              const ownerLabel =
                account.visibility === 'shared'
                  ? 'Shared with household'
                  : resolveMemberLabel(account.owner_user_id, memberNames, user?.id)

              return (
                <li
                  key={account.id}
                  className="flex flex-col gap-3 p-4 transition hover:bg-canvas/60 sm:flex-row sm:items-center sm:justify-between sm:px-6"
                >
                  <div className="flex min-w-0 items-start gap-3.5 sm:items-center">
                    <div className="flex h-10 w-10 shrink-0 items-center justify-center rounded-2xl bg-violet-50">
                      <AccountIcon type={account.account_type} />
                    </div>
                    <div className="min-w-0">
                      <div className="flex flex-wrap items-center gap-2">
                        <span className="text-sm font-semibold text-ink">{account.name}</span>
                        <VisibilityBadge visibility={account.visibility} />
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
                    </div>
                  </div>

                  <div className="flex items-baseline justify-between gap-3 pl-13.5 sm:flex-col sm:items-end sm:justify-center sm:gap-0.5 sm:pl-0">
                    <span
                      className={`text-base font-semibold tabular-nums ${
                        balance < 0 ? 'text-negative' : 'text-ink'
                      }`}
                    >
                      {formatMoney(balance, account.currency_code)}
                    </span>
                    <span className="text-[11px] font-medium text-ink-soft">
                      {account.currency_code}
                    </span>
                  </div>
                </li>
              )
            })}
          </ul>
        </div>
      )}

      <AddAccountDrawer open={addAccountOpen} onClose={() => setAddAccountOpen(false)} />
    </section>
  )
}
