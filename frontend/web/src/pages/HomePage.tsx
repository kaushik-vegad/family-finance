import {
  ArrowLeftRight,
  ArrowRight,
  Loader2,
  RotateCcw,
  UserRound,
  Users,
  Wallet,
} from 'lucide-react'
import { useMemo } from 'react'
import { Link } from 'react-router-dom'
import { useAuth } from '../contexts/AuthContext'
import { useWorkspace } from '../contexts/WorkspaceContext'
import { formatAccountType } from '../lib/accountRules'
import { formatMoney } from '../lib/moneyFormat'
import {
  resolveMemberLabel,
  useWorkspaceAccounts,
  useWorkspaceMemberNames,
  useWorkspaceTransactions,
} from '../lib/workspaceData'

const shortDateFormatter = new Intl.DateTimeFormat('en-IN', {
  day: '2-digit',
  month: 'short',
})

function formatShortDate(dateStr: string): string {
  const parsed = new Date(`${dateStr}T00:00:00`)
  return Number.isNaN(parsed.getTime()) ? dateStr : shortDateFormatter.format(parsed)
}

export function HomePage() {
  const { user } = useAuth()
  const { activeWorkspace, memberRole } = useWorkspace()
  const workspaceId = activeWorkspace?.id
  const baseCurrency = activeWorkspace?.base_currency ?? 'INR'

  const { data: accounts = [], isLoading: accountsLoading } = useWorkspaceAccounts(workspaceId)
  const { data: memberNames = {} } = useWorkspaceMemberNames(workspaceId)
  const { data: txData, isLoading: txLoading } = useWorkspaceTransactions(workspaceId)

  const transactions = txData?.transactions ?? []
  const reversedIds = txData?.reversedIds ?? new Set<string>()
  const accountsById = useMemo(() => new Map(accounts.map((a) => [a.id, a])), [accounts])

  const balances = useMemo(() => {
    let netMinor = 0
    let cashBankMinor = 0
    let owedMinor = 0
    for (const acct of accounts) {
      if (acct.currency_code !== baseCurrency) continue
      const bal = Number(acct.current_balance_minor ?? 0)
      netMinor += bal
      if (
        acct.account_type === 'bank' ||
        acct.account_type === 'cash' ||
        acct.account_type === 'wallet'
      ) {
        cashBankMinor += bal
      }
      if (bal < 0) owedMinor += Math.abs(bal)
    }
    return { netMinor, cashBankMinor, owedMinor }
  }, [accounts, baseCurrency])

  const monthSummary = useMemo(() => {
    const now = new Date()
    const prefix = `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, '0')}`
    let incomeMinor = 0
    let expenseMinor = 0
    for (const tx of transactions) {
      if (!tx.transaction_date.startsWith(prefix)) continue
      if (tx.currency_code !== baseCurrency) continue
      if (reversedIds.has(tx.id) || tx.reversal_of_id !== null) continue
      const amt = Math.abs(Number(tx.amount_minor ?? 0))
      if (tx.transaction_type === 'income') incomeMinor += amt
      else if (tx.transaction_type === 'expense') expenseMinor += amt
    }
    return { incomeMinor, expenseMinor }
  }, [baseCurrency, reversedIds, transactions])

  const recentEntries = transactions.slice(0, 6)
  const topAccounts = accounts.slice(0, 5)

  return (
    <section className="space-y-6">
      <div className="flex flex-wrap items-end justify-between gap-3">
        <div>
          <p className="text-xs font-extrabold tracking-[0.08em] text-violet-accent">SEE</p>
          <h1 className="mt-1 text-3xl font-normal tracking-tight text-ink">
            {activeWorkspace?.name ?? 'Home'}
          </h1>
          <p className="mt-1 text-sm text-ink-soft">
            Balances summary and recent activity
            {activeWorkspace
              ? ` · ${activeWorkspace.workspace_type === 'personal' ? 'Personal' : 'Family'} workspace`
              : ''}
            {memberRole ? ` · ${memberRole}` : ''}.
          </p>
        </div>

        <div className="flex flex-wrap items-center gap-2">
          <Link
            to="/accounts"
            className="inline-flex items-center gap-1.5 rounded-full border border-outline bg-white px-4 py-2 text-sm font-semibold text-ink transition hover:border-violet-300"
          >
            <Wallet className="h-4 w-4 text-violet-accent" />
            Accounts
          </Link>
          <Link
            to="/spend"
            className="btn-gradient inline-flex items-center gap-1.5 rounded-full px-4 py-2 text-sm font-semibold"
          >
            <ArrowLeftRight className="h-4 w-4" />
            Spend
          </Link>
        </div>
      </div>

      {/* 2-column desktop bento grid */}
      <div className="grid grid-cols-1 gap-5 lg:grid-cols-2">
        {/* Balances summary card (high contrast dark ink on white card) */}
        <div className="card-surface overflow-hidden">
          <div className="gradient-primary h-1.5" />
          <div className="p-6">
            <div className="flex items-center justify-between gap-2">
              <p className="text-xs font-bold tracking-[0.08em] text-ink-soft uppercase">
                Balances summary
              </p>
              <Link
                to="/accounts"
                className="inline-flex items-center gap-1 text-xs font-semibold text-violet-accent hover:underline"
              >
                View all
                <ArrowRight className="h-3.5 w-3.5" />
              </Link>
            </div>

            {accountsLoading ? (
              <div className="mt-6 flex items-center gap-2 text-sm text-ink-soft">
                <Loader2 className="h-4 w-4 animate-spin text-violet-accent" />
                Loading balances…
              </div>
            ) : (
              <>
                <p className="mt-3 text-4xl font-semibold tracking-tight text-ink tabular-nums">
                  {formatMoney(balances.netMinor, baseCurrency)}
                </p>
                <p className="mt-1 text-xs font-medium text-ink-soft">
                  Total net balance across {accounts.length}{' '}
                  {accounts.length === 1 ? 'account' : 'accounts'} ({baseCurrency})
                </p>

                <div className="mt-5 grid grid-cols-2 gap-3">
                  <div className="rounded-2xl border border-outline bg-canvas/70 p-3.5">
                    <p className="text-[11px] font-bold tracking-[0.06em] text-ink-soft uppercase">
                      Bank & cash
                    </p>
                    <p className="mt-1 text-base font-semibold text-ink tabular-nums">
                      {formatMoney(balances.cashBankMinor, baseCurrency)}
                    </p>
                  </div>
                  <div className="rounded-2xl border border-outline bg-canvas/70 p-3.5">
                    <p className="text-[11px] font-bold tracking-[0.06em] text-ink-soft uppercase">
                      Owed
                    </p>
                    <p className="mt-1 text-base font-semibold text-negative tabular-nums">
                      {formatMoney(balances.owedMinor, baseCurrency)}
                    </p>
                  </div>
                  <div className="rounded-2xl border border-emerald-200/80 bg-emerald-50/70 p-3.5">
                    <p className="text-[11px] font-bold tracking-[0.06em] text-emerald-900 uppercase">
                      This month in
                    </p>
                    <p className="mt-1 text-base font-semibold text-positive tabular-nums">
                      {formatMoney(monthSummary.incomeMinor, baseCurrency)}
                    </p>
                  </div>
                  <div className="rounded-2xl border border-rose-200/80 bg-rose-50/70 p-3.5">
                    <p className="text-[11px] font-bold tracking-[0.06em] text-rose-900 uppercase">
                      This month out
                    </p>
                    <p className="mt-1 text-base font-semibold text-negative tabular-nums">
                      {formatMoney(monthSummary.expenseMinor, baseCurrency)}
                    </p>
                  </div>
                </div>
              </>
            )}
          </div>
        </div>

        {/* Accounts snapshot card */}
        <div className="card-surface flex flex-col p-6">
          <div className="flex items-center justify-between gap-2">
            <p className="text-xs font-bold tracking-[0.08em] text-ink-soft uppercase">Accounts</p>
            <Link
              to="/accounts"
              className="inline-flex items-center gap-1 text-xs font-semibold text-violet-accent hover:underline"
            >
              Open Accounts
              <ArrowRight className="h-3.5 w-3.5" />
            </Link>
          </div>

          {accountsLoading ? (
            <div className="mt-6 flex items-center gap-2 text-sm text-ink-soft">
              <Loader2 className="h-4 w-4 animate-spin text-violet-accent" />
              Loading accounts…
            </div>
          ) : topAccounts.length === 0 ? (
            <p className="mt-6 text-sm text-ink-soft">No accounts added yet in this workspace.</p>
          ) : (
            <ul className="mt-4 divide-y divide-outline">
              {topAccounts.map((acct) => {
                const bal = Number(acct.current_balance_minor ?? 0)
                const isShared = acct.visibility === 'shared'
                return (
                  <li key={acct.id} className="flex items-center justify-between gap-3 py-3">
                    <div className="min-w-0">
                      <div className="flex flex-wrap items-center gap-2">
                        <span className="truncate text-sm font-semibold text-ink">{acct.name}</span>
                        <span
                          className={`inline-flex shrink-0 items-center gap-1 rounded-full px-2 py-0.5 text-[10px] font-semibold ${
                            isShared
                              ? 'bg-violet-100 text-violet-900'
                              : 'bg-sky-100 text-sky-900'
                          }`}
                        >
                          {isShared ? (
                            <Users className="h-2.5 w-2.5" />
                          ) : (
                            <UserRound className="h-2.5 w-2.5" />
                          )}
                          {isShared ? 'Shared' : 'Personal'}
                        </span>
                      </div>
                      <p className="mt-0.5 text-xs text-ink-soft">
                        {formatAccountType(acct.account_type)}
                      </p>
                    </div>
                    <span
                      className={`shrink-0 text-sm font-semibold tabular-nums ${
                        bal < 0 ? 'text-negative' : 'text-ink'
                      }`}
                    >
                      {formatMoney(bal, acct.currency_code)}
                    </span>
                  </li>
                )
              })}
            </ul>
          )}
        </div>

        {/* Recent entries card (spans both columns on desktop) */}
        <div className="card-surface p-6 lg:col-span-2">
          <div className="flex items-center justify-between gap-2">
            <p className="text-xs font-bold tracking-[0.08em] text-ink-soft uppercase">
              Recent entries
            </p>
            <Link
              to="/spend"
              className="inline-flex items-center gap-1 text-xs font-semibold text-violet-accent hover:underline"
            >
              Open Spend
              <ArrowRight className="h-3.5 w-3.5" />
            </Link>
          </div>

          {txLoading ? (
            <div className="mt-6 flex items-center gap-2 text-sm text-ink-soft">
              <Loader2 className="h-4 w-4 animate-spin text-violet-accent" />
              Loading recent entries…
            </div>
          ) : recentEntries.length === 0 ? (
            <p className="mt-6 text-sm text-ink-soft">
              No transactions yet. Entries recorded in this workspace will show up here.
            </p>
          ) : (
            <ul className="mt-4 divide-y divide-outline">
              {recentEntries.map((tx) => {
                const isReversed = reversedIds.has(tx.id)
                const isReversal = tx.reversal_of_id !== null
                const creator = resolveMemberLabel(tx.created_by, memberNames, user?.id)
                const accountName = accountsById.get(tx.account_id)?.name ?? 'Account'
                const absMinor = Math.abs(Number(tx.amount_minor ?? 0))
                const formattedAmount =
                  tx.transaction_type === 'income'
                    ? formatMoney(absMinor, tx.currency_code, { showSign: true })
                    : tx.transaction_type === 'expense'
                      ? formatMoney(-absMinor, tx.currency_code)
                      : formatMoney(absMinor, tx.currency_code)
                const amountColor = isReversed
                  ? 'text-ink-soft line-through'
                  : tx.transaction_type === 'income'
                    ? 'text-positive'
                    : tx.transaction_type === 'expense'
                      ? 'text-negative'
                      : 'text-ink'

                return (
                  <li
                    key={tx.id}
                    className="flex flex-wrap items-center justify-between gap-2 py-3 sm:flex-nowrap"
                  >
                    <div className="min-w-0 flex-1">
                      <div className="flex flex-wrap items-center gap-1.5">
                        <span
                          className={`text-sm font-semibold ${
                            isReversed ? 'text-ink-soft line-through' : 'text-ink'
                          }`}
                        >
                          {tx.category_name}
                        </span>
                        {isReversed && (
                          <span className="inline-flex items-center gap-1 rounded-full bg-amber-100 px-2 py-0.5 text-[10px] font-semibold text-amber-900">
                            <RotateCcw className="h-2.5 w-2.5" />
                            Reversed
                          </span>
                        )}
                        {isReversal && (
                          <span className="inline-flex items-center rounded-full bg-slate-100 px-2 py-0.5 text-[10px] font-semibold text-slate-700">
                            Reversal
                          </span>
                        )}
                      </div>
                      <p className="mt-0.5 text-xs text-ink-soft">
                        <span className="tabular-nums">
                          {formatShortDate(tx.transaction_date)}
                        </span>
                        {' · '}
                        <span>{accountName}</span>
                        {' · '}
                        <span className="font-medium text-ink">{creator}</span>
                      </p>
                    </div>
                    <span className={`shrink-0 text-sm font-semibold tabular-nums ${amountColor}`}>
                      {formattedAmount}
                    </span>
                  </li>
                )
              })}
            </ul>
          )}
        </div>
      </div>
    </section>
  )
}
