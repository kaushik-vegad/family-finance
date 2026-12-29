import {
  AlertCircle,
  ArrowDownLeft,
  ArrowLeftRight,
  ArrowUpRight,
  Loader2,
  RotateCcw,
  Search,
} from 'lucide-react'
import { useMemo, useState } from 'react'
import { useAuth } from '../contexts/AuthContext'
import { useWorkspace } from '../contexts/WorkspaceContext'
import { transferLabel } from '../lib/accountRules'
import type { TransactionType } from '../lib/database.types'
import { formatMoney } from '../lib/moneyFormat'
import {
  resolveMemberLabel,
  useWorkspaceAccounts,
  useWorkspaceMemberNames,
  useWorkspaceTransactions,
  type TransactionRow,
} from '../lib/workspaceData'

const dateFormatter = new Intl.DateTimeFormat('en-IN', {
  day: '2-digit',
  month: 'short',
  year: 'numeric',
})

function formatTxDate(dateStr: string): string {
  const parsed = new Date(`${dateStr}T00:00:00`)
  return Number.isNaN(parsed.getTime()) ? dateStr : dateFormatter.format(parsed)
}

function TypeIcon({ type }: { type: TransactionType }) {
  if (type === 'income') {
    return (
      <span className="flex h-8 w-8 shrink-0 items-center justify-center rounded-xl bg-emerald-50 text-positive">
        <ArrowDownLeft className="h-4 w-4" />
      </span>
    )
  }
  if (type === 'transfer') {
    return (
      <span className="flex h-8 w-8 shrink-0 items-center justify-center rounded-xl bg-sky-50 text-sky-text">
        <ArrowLeftRight className="h-4 w-4" />
      </span>
    )
  }
  return (
    <span className="flex h-8 w-8 shrink-0 items-center justify-center rounded-xl bg-rose-50 text-negative">
      <ArrowUpRight className="h-4 w-4" />
    </span>
  )
}

function amountDisplay(tx: TransactionRow): { text: string; className: string } {
  const absMinor = Math.abs(Number(tx.amount_minor ?? 0))
  if (tx.transaction_type === 'income') {
    return {
      text: formatMoney(absMinor, tx.currency_code, { showSign: true }),
      className: 'text-positive',
    }
  }
  if (tx.transaction_type === 'expense') {
    return {
      text: formatMoney(-absMinor, tx.currency_code),
      className: 'text-negative',
    }
  }
  return {
    text: formatMoney(absMinor, tx.currency_code),
    className: 'text-ink',
  }
}

export function SpendPage() {
  const { user } = useAuth()
  const { activeWorkspace } = useWorkspace()
  const workspaceId = activeWorkspace?.id
  const isFamily = activeWorkspace?.workspace_type === 'family'
  const baseCurrency = activeWorkspace?.base_currency ?? 'INR'

  const [search, setSearch] = useState('')
  const [typeFilter, setTypeFilter] = useState<'all' | TransactionType>('all')
  const [memberFilter, setMemberFilter] = useState<string>('all')

  const { data: accounts = [] } = useWorkspaceAccounts(workspaceId)
  const { data: memberNames = {} } = useWorkspaceMemberNames(workspaceId)
  const {
    data: txData,
    isLoading,
    error,
    refetch,
  } = useWorkspaceTransactions(workspaceId)

  const transactions = txData?.transactions ?? []
  const reversedIds = txData?.reversedIds ?? new Set<string>()

  const accountsById = useMemo(
    () => new Map(accounts.map((a) => [a.id, a])),
    [accounts],
  )

  const memberOptions = useMemo(() => {
    const ids = new Set<string>(Object.keys(memberNames))
    for (const tx of transactions) {
      if (tx.created_by) ids.add(tx.created_by)
    }
    return Array.from(ids)
      .map((id) => ({
        id,
        label: resolveMemberLabel(id, memberNames, user?.id),
      }))
      .sort((a, b) => a.label.localeCompare(b.label))
  }, [memberNames, transactions, user?.id])

  const renderEntryTitle = (tx: TransactionRow) => {
    if (tx.transaction_type === 'transfer') {
      const from = accountsById.get(tx.account_id)
      const to = tx.transfer_account_id ? accountsById.get(tx.transfer_account_id) : undefined
      return transferLabel(from?.account_type, to?.account_type)
    }
    return tx.category_name
  }

  const filtered = useMemo(() => {
    const query = search.trim().toLowerCase()
    return transactions.filter((tx) => {
      if (typeFilter !== 'all' && tx.transaction_type !== typeFilter) return false
      if (isFamily && memberFilter !== 'all' && tx.created_by !== memberFilter) return false
      if (!query) return true
      const acctName = accountsById.get(tx.account_id)?.name ?? ''
      const toAcctName = tx.transfer_account_id
        ? (accountsById.get(tx.transfer_account_id)?.name ?? '')
        : ''
      const title = renderEntryTitle(tx)
      const creator = resolveMemberLabel(tx.created_by, memberNames, user?.id)
      const haystack = `${title} ${tx.category_name} ${tx.description ?? ''} ${acctName} ${toAcctName} ${creator}`.toLowerCase()
      return haystack.includes(query)
    })
  }, [accountsById, isFamily, memberFilter, memberNames, search, transactions, typeFilter, user?.id])

  const summary = useMemo(() => {
    let incomeMinor = 0
    let expenseMinor = 0
    for (const tx of filtered) {
      if (tx.currency_code !== baseCurrency) continue
      if (reversedIds.has(tx.id) || tx.reversal_of_id !== null) continue
      const amt = Math.abs(Number(tx.amount_minor ?? 0))
      if (tx.transaction_type === 'income') incomeMinor += amt
      else if (tx.transaction_type === 'expense') expenseMinor += amt
    }
    return { incomeMinor, expenseMinor }
  }, [baseCurrency, filtered, reversedIds])

  const renderAccountLabel = (tx: TransactionRow) => {
    const from = accountsById.get(tx.account_id)
    if (tx.transaction_type === 'transfer') {
      const to = tx.transfer_account_id ? accountsById.get(tx.transfer_account_id) : undefined
      return `${from?.name ?? 'Account'} → ${to?.name ?? 'Account'}`
    }
    return from?.name ?? 'Account'
  }

  return (
    <section className="space-y-5">
      <div className="flex flex-wrap items-end justify-between gap-3">
        <div>
          <p className="text-xs font-extrabold tracking-[0.08em] text-violet-accent">MONEY</p>
          <h1 className="mt-1 text-3xl font-normal tracking-tight text-ink">Spend</h1>
          <p className="mt-1 text-sm text-ink-soft">
            Transactions in {activeWorkspace?.name ?? 'your workspace'}, with creator attribution.
          </p>
        </div>
        <div className="flex flex-wrap items-center gap-2 text-xs font-semibold tabular-nums">
          <span className="rounded-full border border-emerald-200 bg-emerald-50 px-3 py-1 text-positive">
            In: {formatMoney(summary.incomeMinor, baseCurrency)}
          </span>
          <span className="rounded-full border border-rose-200 bg-rose-50 px-3 py-1 text-negative">
            Out: {formatMoney(summary.expenseMinor, baseCurrency)}
          </span>
        </div>
      </div>

      {/* Filters bar */}
      <div className="card-surface flex flex-col gap-3 p-4 sm:flex-row sm:flex-wrap sm:items-center">
        <div className="relative min-w-0 flex-1 sm:min-w-[200px]">
          <Search
            className="pointer-events-none absolute top-1/2 left-3 h-4 w-4 -translate-y-1/2 text-ink-soft"
            aria-hidden="true"
          />
          <input
            type="search"
            value={search}
            onChange={(e) => setSearch(e.target.value)}
            placeholder="Search category, note, account…"
            aria-label="Search transactions"
            className="input-surface py-2 pr-3 pl-10 text-sm"
          />
        </div>

        <select
          value={typeFilter}
          onChange={(e) => setTypeFilter(e.target.value as 'all' | TransactionType)}
          aria-label="Filter by type"
          className="input-surface w-full py-2 text-sm sm:w-auto sm:min-w-[140px]"
        >
          <option value="all">All types</option>
          <option value="expense">Expenses</option>
          <option value="income">Income</option>
          <option value="transfer">Transfers</option>
        </select>

        {isFamily && (
          <select
            value={memberFilter}
            onChange={(e) => setMemberFilter(e.target.value)}
            aria-label="Filter by member"
            className="input-surface w-full py-2 text-sm sm:w-auto sm:min-w-[160px]"
          >
            <option value="all">All members</option>
            {memberOptions.map((member) => (
              <option key={member.id} value={member.id}>
                {member.label}
              </option>
            ))}
          </select>
        )}

        <span className="text-xs font-medium text-ink-soft tabular-nums sm:ml-auto">
          {filtered.length} {filtered.length === 1 ? 'entry' : 'entries'}
        </span>
      </div>

      {isLoading ? (
        <div className="card-surface flex items-center gap-3 p-6 text-sm font-medium text-ink-soft">
          <Loader2 className="h-4 w-4 animate-spin text-violet-accent" />
          <span>Loading transactions…</span>
        </div>
      ) : error ? (
        <div className="card-surface p-6">
          <div className="flex items-start gap-2.5 text-sm font-medium text-negative">
            <AlertCircle className="mt-0.5 h-4 w-4 shrink-0" />
            <span>Could not load transactions: {error.message}</span>
          </div>
          <button
            type="button"
            onClick={() => void refetch()}
            className="btn-gradient mt-4 rounded-full px-4 py-2 text-sm font-semibold"
          >
            Try again
          </button>
        </div>
      ) : filtered.length === 0 ? (
        <div className="card-surface p-8 text-center">
          <p className="text-base font-semibold text-ink">No matching transactions</p>
          <p className="mt-1 text-sm text-ink-soft">
            {transactions.length === 0
              ? 'Transactions recorded in this workspace will appear here.'
              : 'Try adjusting your search or filters.'}
          </p>
        </div>
      ) : (
        <div className="card-surface overflow-hidden">
          {/* Desktop / tablet compact table (no fixed wide overflow) */}
          <div className="hidden md:block">
            <table className="w-full table-auto border-collapse text-left text-sm">
              <thead className="border-b border-outline bg-canvas/70 text-[11px] font-bold tracking-[0.06em] text-ink-soft uppercase">
                <tr>
                  <th className="px-4 py-3 whitespace-nowrap">Date</th>
                  <th className="px-4 py-3">Entry</th>
                  <th className="px-4 py-3">Account</th>
                  <th className="px-4 py-3 whitespace-nowrap">Added by</th>
                  <th className="px-4 py-3 text-right whitespace-nowrap">Amount</th>
                </tr>
              </thead>
              <tbody className="divide-y divide-outline">
                {filtered.map((tx) => {
                  const isReversed = reversedIds.has(tx.id)
                  const isReversal = tx.reversal_of_id !== null
                  const amount = amountDisplay(tx)
                  const creator = resolveMemberLabel(tx.created_by, memberNames, user?.id)

                  return (
                    <tr
                      key={tx.id}
                      className={`transition hover:bg-canvas/50 ${
                        isReversed ? 'bg-canvas/30' : ''
                      }`}
                    >
                      <td className="px-4 py-3 text-xs font-medium text-ink-soft tabular-nums whitespace-nowrap align-top">
                        {formatTxDate(tx.transaction_date)}
                      </td>
                      <td className="px-4 py-3 align-top">
                        <div className="flex items-start gap-2.5">
                          <TypeIcon type={tx.transaction_type} />
                          <div className="min-w-0">
                            <div className="flex flex-wrap items-center gap-1.5">
                              <span
                                className={`font-semibold ${
                                  isReversed ? 'text-ink-soft line-through' : 'text-ink'
                                }`}
                              >
                                {renderEntryTitle(tx)}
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
                            {tx.description && (
                              <p className="mt-0.5 text-xs text-ink-soft break-words">
                                {tx.description}
                              </p>
                            )}
                          </div>
                        </div>
                      </td>
                      <td className="px-4 py-3 text-xs font-medium text-ink-soft align-top">
                        {renderAccountLabel(tx)}
                      </td>
                      <td className="px-4 py-3 text-xs font-medium text-ink whitespace-nowrap align-top">
                        {creator}
                      </td>
                      <td className="px-4 py-3 text-right align-top whitespace-nowrap">
                        <span
                          className={`font-semibold tabular-nums ${
                            isReversed ? 'text-ink-soft line-through' : amount.className
                          }`}
                        >
                          {amount.text}
                        </span>
                      </td>
                    </tr>
                  )
                })}
              </tbody>
            </table>
          </div>

          {/* Mobile stacked list */}
          <ul className="divide-y divide-outline md:hidden">
            {filtered.map((tx) => {
              const isReversed = reversedIds.has(tx.id)
              const isReversal = tx.reversal_of_id !== null
              const amount = amountDisplay(tx)
              const creator = resolveMemberLabel(tx.created_by, memberNames, user?.id)

              return (
                <li
                  key={tx.id}
                  className={`flex items-start justify-between gap-3 p-4 ${
                    isReversed ? 'bg-canvas/30' : ''
                  }`}
                >
                  <div className="flex min-w-0 items-start gap-2.5">
                    <TypeIcon type={tx.transaction_type} />
                    <div className="min-w-0">
                      <div className="flex flex-wrap items-center gap-1.5">
                        <span
                          className={`text-sm font-semibold ${
                            isReversed ? 'text-ink-soft line-through' : 'text-ink'
                          }`}
                        >
                          {renderEntryTitle(tx)}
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
                      {tx.description && (
                        <p className="mt-0.5 text-xs text-ink-soft break-words">{tx.description}</p>
                      )}
                      <p className="mt-1 text-xs text-ink-soft">
                        <span className="tabular-nums">{formatTxDate(tx.transaction_date)}</span>
                        {' · '}
                        <span>{renderAccountLabel(tx)}</span>
                        {' · '}
                        <span className="font-medium text-ink">{creator}</span>
                      </p>
                    </div>
                  </div>
                  <span
                    className={`shrink-0 text-sm font-semibold tabular-nums whitespace-nowrap ${
                      isReversed ? 'text-ink-soft line-through' : amount.className
                    }`}
                  >
                    {amount.text}
                  </span>
                </li>
              )
            })}
          </ul>
        </div>
      )}
    </section>
  )
}
