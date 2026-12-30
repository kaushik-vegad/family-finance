import { useQuery } from '@tanstack/react-query'
import {
  AlertCircle,
  ArrowDownRight,
  ArrowUpRight,
  BarChart3,
  Calendar,
  Download,
  LineChart,
  TrendingUp,
} from 'lucide-react'
import { useMemo, useState } from 'react'
import { useWorkspace, workspaceQueryKeys } from '../contexts/WorkspaceContext'
import {
  accountValuesOn,
  accruedValuations,
  balanceEventsFor,
  buildCashForecast,
  busiestBucket,
  cardBillEvents,
  computeNetWorthSeries,
  computeSafeToSpend,
  computeYearlyMonthlyRows,
  endOfMonthIso,
  flowBuckets,
  flowStepFor,
  historyDates,
  nextIncomeDateIso,
  recurringForecastEvents,
  summariseNetWorth,
  type AutoHoldingInput,
  type BalanceEvent,
  type CardStatementSummaryRow,
  type HistoryAccount,
  type RecurringRow,
} from '../lib/analyticsRules'
import type { InvestmentDetailsRow, InvestmentValuationRow } from '../lib/investmentRules'
import {
  daysInMonth,
  formatIsoDate,
  parseIsoDateParts,
  shiftIsoDate,
  todayIstIso,
} from '../lib/dateUtils'
import { formatMoney } from '../lib/moneyFormat'
import { supabase } from '../lib/supabase'
import {
  useWorkspaceAccounts,
  useWorkspaceTransactions,
  type AccountBalanceRow,
  type TransactionRow,
} from '../lib/workspaceData'

type AnalyticsTab = 'net-worth' | 'cash-flow' | 'forecast' | 'yearly'
type CashFlowPeriod =
  | 'This month'
  | 'Last month'
  | 'Last 3 months'
  | 'This year'
  | 'Last 12 months'
  | 'Custom range'
type BufferMode = 'none' | 'half' | 'month' | 'custom'

const SPENDABLE_TYPES = new Set(['bank', 'cash', 'wallet'])
const BUFFER_MODE_KEY = 'safe_to_spend_buffer_mode'
const BUFFER_CUSTOM_KEY = 'safe_to_spend_buffer_custom'

function toInt(value: unknown): number {
  if (typeof value === 'number' && Number.isFinite(value)) return Math.trunc(value)
  const parsed = Number.parseInt(String(value ?? ''), 10)
  return Number.isNaN(parsed) ? 0 : parsed
}

function readStoredBuffer(): { mode: BufferMode; customMinor: number } {
  try {
    const rawMode = window.localStorage.getItem(BUFFER_MODE_KEY)
    const rawCustom = window.localStorage.getItem(BUFFER_CUSTOM_KEY)
    const mode: BufferMode =
      rawMode === 'none' || rawMode === 'half' || rawMode === 'month' || rawMode === 'custom'
        ? rawMode
        : 'month'
    const customMinor = rawCustom ? Math.max(0, Number.parseInt(rawCustom, 10) || 0) : 0
    return { mode, customMinor }
  } catch {
    return { mode: 'month', customMinor: 0 }
  }
}

function writeStoredBuffer(mode: BufferMode, customMinor: number): void {
  try {
    window.localStorage.setItem(BUFFER_MODE_KEY, mode)
    window.localStorage.setItem(BUFFER_CUSTOM_KEY, String(customMinor))
  } catch {
    // Ignore storage errors in private mode.
  }
}

function monthShortLabel(isoDate: string): string {
  const { year, month } = parseIsoDateParts(isoDate)
  const labels = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec']
  return `${labels[(month - 1) % 12] ?? ''} '${String(year).slice(-2)}`
}

function compactMoney(minor: number, currency: string): string {
  const abs = Math.abs(minor) / 100
  const sign = minor < 0 ? '-' : ''
  const sym = currency.toUpperCase() === 'INR' ? '₹' : `${currency.toUpperCase()} `
  if (currency.toUpperCase() === 'INR') {
    if (abs >= 1e7) return `${sign}${sym}${(abs / 1e7).toFixed(2)}Cr`
    if (abs >= 1e5) return `${sign}${sym}${(abs / 1e5).toFixed(1)}L`
    if (abs >= 1e3) return `${sign}${sym}${(abs / 1e3).toFixed(0)}k`
  } else {
    if (abs >= 1e6) return `${sign}${sym}${(abs / 1e6).toFixed(1)}M`
    if (abs >= 1e3) return `${sign}${sym}${(abs / 1e3).toFixed(0)}k`
  }
  return `${sign}${sym}${Math.round(abs)}`
}

function shiftMonth(year: number, month: number, deltaMonths: number): { year: number; month: number } {
  const total = year * 12 + (month - 1) + deltaMonths
  return { year: Math.floor(total / 12), month: ((total % 12) + 12) % 12 + 1 }
}

function isoRangeForPeriod(
  period: CashFlowPeriod,
  todayIso: string,
  customStart: string,
  customEnd: string,
): { startIso: string; endIso: string } {
  const { year, month } = parseIsoDateParts(todayIso)
  const pad = (n: number) => String(n).padStart(2, '0')
  switch (period) {
    case 'Last month': {
      const prev = shiftMonth(year, month, -1)
      return {
        startIso: `${prev.year}-${pad(prev.month)}-01`,
        endIso: `${prev.year}-${pad(prev.month)}-${pad(daysInMonth(prev.year, prev.month))}`,
      }
    }
    case 'Last 3 months': {
      const start = shiftMonth(year, month, -2)
      return { startIso: `${start.year}-${pad(start.month)}-01`, endIso: todayIso }
    }
    case 'This year':
      return { startIso: `${year}-01-01`, endIso: todayIso }
    case 'Last 12 months': {
      const start = shiftMonth(year, month, -11)
      return { startIso: `${start.year}-${pad(start.month)}-01`, endIso: todayIso }
    }
    case 'Custom range':
      return {
        startIso: customStart <= customEnd ? customStart : customEnd,
        endIso: customStart <= customEnd ? customEnd : customStart,
      }
    default:
      return { startIso: `${year}-${pad(month)}-01`, endIso: todayIso }
  }
}

export function AnalyticsPage() {
  const { activeWorkspace } = useWorkspace()
  const workspaceId = activeWorkspace?.id
  const baseCurrency = activeWorkspace?.base_currency ?? 'INR'
  const todayIso = useMemo(() => todayIstIso(), [])

  const [tab, setTab] = useState<AnalyticsTab>('net-worth')
  const [cfPeriod, setCfPeriod] = useState<CashFlowPeriod>('This month')
  const [cfCustomStart, setCfCustomStart] = useState<string>(`${todayIso.slice(0, 7)}-01`)
  const [cfCustomEnd, setCfCustomEnd] = useState<string>(todayIso)

  const accountsQuery = useWorkspaceAccounts(workspaceId)
  const txQuery = useWorkspaceTransactions(workspaceId)

  const accounts = accountsQuery.data ?? []
  const transactions = txQuery.data?.transactions ?? []
  const reversedIds = txQuery.data?.reversedIds ?? new Set<string>()

  const monthlyChangesQuery = useQuery<BalanceEvent[] | null>({
    queryKey: ['monthly-balance-changes', workspaceId ?? '', todayIso],
    enabled: Boolean(supabase && workspaceId),
    queryFn: async () => {
      if (!supabase || !workspaceId) return null
      try {
        const { data, error } = await supabase.rpc('monthly_balance_changes', {
          p_household_id: workspaceId,
          p_today: todayIso,
        })
        if (error || !Array.isArray(data)) return null
        const events: BalanceEvent[] = []
        for (const item of data) {
          if (Array.isArray(item) && item.length >= 3) {
            events.push({
              accountId: String(item[0]),
              dateIso: String(item[1]).slice(0, 10),
              deltaMinor: toInt(item[2]),
            })
          }
        }
        return events
      } catch {
        return null
      }
    },
  })

  const valuationsQuery = useQuery<{
    valuations: InvestmentValuationRow[]
    details: InvestmentDetailsRow[]
  }>({
    queryKey: ['analytics-valuations', workspaceId ?? ''],
    enabled: Boolean(supabase && workspaceId),
    queryFn: async () => {
      if (!supabase || !workspaceId) return { valuations: [], details: [] }
      try {
        const [valRes, detRes] = await Promise.all([
          supabase
            .from('investment_valuations')
            .select('id, account_id, household_id, as_of_date, value_minor, created_by, created_at, updated_at')
            .eq('household_id', workspaceId)
            .order('as_of_date', { ascending: true }),
          supabase
            .from('investment_details')
            .select(
              'id, account_id, household_id, asset_type, institution, opening_date, status, notes, interest_rate_bps, compounding, maturity_date, mf_scheme_code, mf_scheme_name, units, created_by, created_at, updated_at',
            )
            .eq('household_id', workspaceId),
        ])
        return {
          valuations: valRes.error ? [] : (valRes.data ?? []),
          details: detRes.error ? [] : (detRes.data ?? []),
        }
      } catch {
        return { valuations: [], details: [] }
      }
    },
  })

  const recurringQuery = useQuery<RecurringRow[]>({
    queryKey: workspaceQueryKeys.recurring(workspaceId ?? ''),
    enabled: Boolean(supabase && workspaceId),
    queryFn: async () => {
      if (!supabase || !workspaceId) return []
      const { data, error } = await supabase
        .from('recurring_transactions')
        .select(
          'id, household_id, transaction_type, account_id, transfer_account_id, amount_minor, currency_code, category_name, description, frequency, interval_count, start_date, end_date, next_due_date, anchor_day, auto_post, is_active, step_up_bps, step_up_minor, step_up_from, created_by, created_at, updated_at',
        )
        .eq('household_id', workspaceId)
        .order('next_due_date', { ascending: true })
      if (error) throw error
      return data ?? []
    },
  })

  const cardIds = useMemo(
    () => accounts.filter((a) => a.account_type === 'credit_card').map((a) => a.id),
    [accounts],
  )

  const statementsQuery = useQuery<{ rows: CardStatementSummaryRow[]; missing: boolean }>({
    queryKey: ['open-card-statements', workspaceId ?? '', cardIds.join(',')],
    enabled: Boolean(supabase && workspaceId && cardIds.length > 0),
    queryFn: async () => {
      if (!supabase || !workspaceId || cardIds.length === 0) return { rows: [], missing: false }
      try {
        const { data, error } = await supabase
          .from('credit_card_statement_summary')
          .select(
            'id, account_id, household_id, statement_period_start, statement_period_end, statement_date, payment_due_date, total_amount_minor, minimum_due_minor, currency_code, notes, created_at, updated_at, paid_minor, remaining_minor, minimum_paid, last_payment_date, status',
          )
          .in('account_id', cardIds)
          .neq('status', 'paid')
          .order('payment_due_date', { ascending: true })
        if (error) return { rows: [], missing: true }
        return { rows: data ?? [], missing: false }
      } catch {
        return { rows: [], missing: true }
      }
    },
  })

  const openMonthInCashFlow = (year: number, month: number) => {
    const pad = (n: number) => String(n).padStart(2, '0')
    setCfCustomStart(`${year}-${pad(month)}-01`)
    setCfCustomEnd(`${year}-${pad(month)}-${pad(daysInMonth(year, month))}`)
    setCfPeriod('Custom range')
    setTab('cash-flow')
  }

  const tabs: { id: AnalyticsTab; label: string; icon: typeof LineChart }[] = [
    { id: 'net-worth', label: 'Net Worth', icon: LineChart },
    { id: 'cash-flow', label: 'Cash Flow', icon: BarChart3 },
    { id: 'forecast', label: 'Forecast', icon: Calendar },
    { id: 'yearly', label: 'Yearly Trends', icon: TrendingUp },
  ]

  const isLoading = accountsQuery.isLoading || txQuery.isLoading

  return (
    <div className="space-y-6">
      <div className="flex flex-wrap items-end justify-between gap-4">
        <div>
          <h1 className="text-2xl font-bold tracking-tight text-ink">Charts &amp; Analytics</h1>
          <p className="mt-1 text-sm text-ink-soft">
            Net worth history, cash flow breakdown, upcoming balance forecast, and yearly trends.
          </p>
        </div>

        <div className="inline-flex rounded-2xl border border-outline bg-white/90 p-1 shadow-xs">
          {tabs.map(({ id, label, icon: Icon }) => (
            <button
              key={id}
              type="button"
              onClick={() => setTab(id)}
              className={`inline-flex items-center gap-1.5 rounded-xl px-3.5 py-2 text-sm font-semibold transition whitespace-nowrap ${
                tab === id
                  ? 'gradient-primary text-white shadow-sm'
                  : 'text-ink-soft hover:bg-canvas hover:text-ink'
              }`}
            >
              <Icon className="h-4 w-4" />
              <span>{label}</span>
            </button>
          ))}
        </div>
      </div>

      {isLoading ? (
        <div className="card-surface p-10 text-center text-sm text-ink-soft">
          Loading workspace analytics...
        </div>
      ) : accountsQuery.error || txQuery.error ? (
        <div className="card-surface flex items-start gap-3 p-6 text-negative">
          <AlertCircle className="mt-0.5 h-5 w-5 shrink-0" />
          <div className="text-sm">
            Could not load analytics data:{' '}
            {(accountsQuery.error as Error | null)?.message ??
              (txQuery.error as Error | null)?.message}
          </div>
        </div>
      ) : tab === 'net-worth' ? (
        <NetWorthSection
          accounts={accounts}
          transactions={transactions}
          monthlyChanges={monthlyChangesQuery.data ?? null}
          valuations={valuationsQuery.data?.valuations ?? []}
          investmentDetails={valuationsQuery.data?.details ?? []}
          todayIso={todayIso}
          defaultCurrency={baseCurrency}
        />
      ) : tab === 'cash-flow' ? (
        <CashFlowSection
          transactions={transactions}
          reversedIds={reversedIds}
          todayIso={todayIso}
          defaultCurrency={baseCurrency}
          period={cfPeriod}
          onPeriodChange={setCfPeriod}
          customStart={cfCustomStart}
          customEnd={cfCustomEnd}
          onCustomRangeChange={(start, end) => {
            setCfCustomStart(start)
            setCfCustomEnd(end)
          }}
        />
      ) : tab === 'forecast' ? (
        <ForecastSection
          accounts={accounts}
          transactions={transactions}
          reversedIds={reversedIds}
          recurring={recurringQuery.data ?? []}
          statements={statementsQuery.data?.rows ?? []}
          statementsMissing={statementsQuery.data?.missing ?? false}
          todayIso={todayIso}
          defaultCurrency={baseCurrency}
        />
      ) : (
        <YearlyTrendsSection
          transactions={transactions}
          reversedIds={reversedIds}
          todayIso={todayIso}
          currency={baseCurrency}
          onOpenMonth={openMonthInCashFlow}
        />
      )}
    </div>
  )
}

// =============================================================================
// Net Worth Section
// =============================================================================

function NetWorthSection({
  accounts,
  transactions,
  monthlyChanges,
  valuations,
  investmentDetails,
  todayIso,
  defaultCurrency,
}: {
  accounts: AccountBalanceRow[]
  transactions: TransactionRow[]
  monthlyChanges: BalanceEvent[] | null
  valuations: InvestmentValuationRow[]
  investmentDetails: InvestmentDetailsRow[]
  todayIso: string
  defaultCurrency: string
}) {
  const currencies = useMemo(() => {
    const set = new Set(accounts.map((a) => a.currency_code))
    const list = Array.from(set).sort()
    return list.length > 0 ? list : [defaultCurrency]
  }, [accounts, defaultCurrency])

  const [currency, setCurrency] = useState<string>(defaultCurrency)
  const [months, setMonths] = useState<number>(12)
  const [pickedIdx, setPickedIdx] = useState<number | null>(null)
  const [showTable, setShowTable] = useState(false)

  const activeCurrency = currencies.includes(currency) ? currency : currencies[0]

  const allEvents = useMemo<BalanceEvent[]>(() => {
    if (monthlyChanges) return monthlyChanges
    const out: BalanceEvent[] = []
    for (const tx of transactions) {
      if (tx.amount_minor <= 0) continue
      out.push(
        ...balanceEventsFor({
          type: tx.transaction_type,
          accountId: tx.account_id,
          transferAccountId: tx.transfer_account_id,
          amountMinor: tx.amount_minor,
          dateIso: tx.transaction_date,
        }),
      )
    }
    return out
  }, [monthlyChanges, transactions])

  const allValuations = useMemo(() => {
    const raw = valuations.map((v) => ({
      accountId: v.account_id,
      date: v.as_of_date,
      valueMinor: v.value_minor,
    }))
    const autoDetails = investmentDetails.filter((d) => (d.interest_rate_bps ?? 0) > 0)
    if (autoDetails.length === 0) return raw

    const accountMap = new Map(accounts.map((a) => [a.id, a]))
    const autoIds = new Set(autoDetails.map((d) => d.account_id))
    const computed = raw.filter((v) => !autoIds.has(v.accountId))

    for (const det of autoDetails) {
      const acc = accountMap.get(det.account_id)
      if (!acc) continue
      const transfers = transactions
        .filter(
          (tx) =>
            tx.transaction_type === 'transfer' &&
            (tx.account_id === det.account_id || tx.transfer_account_id === det.account_id),
        )
        .map((tx) => ({
          date: tx.transaction_date,
          amountMinor: tx.transfer_account_id === det.account_id ? tx.amount_minor : -tx.amount_minor,
        }))
      const holding: AutoHoldingInput = {
        accountId: det.account_id,
        openingMinor: acc.opening_balance_minor,
        openingDateIso: det.opening_date,
        transfers,
        rateBps: det.interest_rate_bps ?? 0,
        compounding: det.compounding,
        maturityDateIso: det.maturity_date,
      }
      computed.push(...accruedValuations(holding, todayIso))
    }
    return computed
  }, [accounts, investmentDetails, todayIso, transactions, valuations])

  const filteredAccounts = useMemo<HistoryAccount[]>(
    () =>
      accounts
        .filter((a) => a.currency_code === activeCurrency)
        .map((a) => ({
          id: a.id,
          name: a.name,
          type: a.account_type,
          openingMinor: a.opening_balance_minor,
          createdAtIso: a.created_at.slice(0, 10),
        })),
    [accounts, activeCurrency],
  )

  const { points, summary, byAccount, trimmed } = useMemo(() => {
    const ids = new Set(filteredAccounts.map((a) => a.id))
    const evs = allEvents.filter((e) => ids.has(e.accountId))
    const vals = allValuations.filter((v) => ids.has(v.accountId))
    const series = computeNetWorthSeries({
      accounts: filteredAccounts,
      events: evs,
      valuations: vals,
      dates: historyDates(todayIso, months),
    })
    let first = series.findIndex((p) => p.assetsMinor !== 0 || p.liabilitiesMinor !== 0)
    if (first < 0) first = Math.max(0, series.length - 1)
    if (series.length - first < 2 && series.length >= 2) first = series.length - 2
    const sliced = series.slice(first)
    const sum = summariseNetWorth(sliced)
    const breakdown =
      sliced.length === 0
        ? []
        : accountValuesOn({
            accounts: filteredAccounts,
            events: evs,
            valuations: vals,
            dateIso: sliced[sliced.length - 1].dateIso,
          })
    return { points: sliced, summary: sum, byAccount: breakdown, trimmed: first > 0 }
  }, [allEvents, allValuations, filteredAccounts, months, todayIso])

  if (accounts.length === 0) {
    return (
      <div className="card-surface p-10 text-center text-sm text-ink-soft">
        Add an account to see your net worth over time.
      </div>
    )
  }

  const latest = points[points.length - 1]
  const activePoint = pickedIdx !== null && points[pickedIdx] ? points[pickedIdx] : latest

  const svgW = 760
  const svgH = 240
  const padL = 68
  const padR = 20
  const padT = 20
  const padB = 34
  const plotW = svgW - padL - padR
  const plotH = svgH - padT - padB
  const values = points.map((p) => p.netMinor)
  const minVal = Math.min(0, ...values)
  const maxVal = Math.max(...values, minVal + 1)
  const span = maxVal - minVal || 1
  const xFor = (i: number) =>
    points.length <= 1 ? padL + plotW / 2 : padL + (i / (points.length - 1)) * plotW
  const yFor = (v: number) => padT + ((maxVal - v) / span) * plotH
  const linePath = points
    .map((p, i) => `${i === 0 ? 'M' : 'L'} ${xFor(i).toFixed(1)} ${yFor(p.netMinor).toFixed(1)}`)
    .join(' ')
  const zeroY = yFor(0)
  const areaPath =
    points.length > 0
      ? `${linePath} L ${xFor(points.length - 1).toFixed(1)} ${zeroY.toFixed(1)} L ${xFor(0).toFixed(1)} ${zeroY.toFixed(1)} Z`
      : ''

  return (
    <div className="space-y-5">
      {summary && latest && (
        <>
          <div className="grid gap-4 sm:grid-cols-2 lg:grid-cols-4">
            <div className="card-surface p-5">
              <p className="text-xs font-semibold text-ink-soft">Current Net Worth</p>
              <p className="mt-1.5 text-2xl font-bold text-ink">
                {formatMoney(summary.currentMinor, activeCurrency, { decimalDigits: 0 })}
              </p>
              {summary.changeSinceLastMonthMinor !== null && (
                <p
                  className={`mt-1 inline-flex items-center gap-0.5 text-xs font-semibold ${
                    summary.changeSinceLastMonthMinor >= 0 ? 'text-positive' : 'text-negative'
                  }`}
                >
                  {summary.changeSinceLastMonthMinor >= 0 ? (
                    <ArrowUpRight className="h-3.5 w-3.5" />
                  ) : (
                    <ArrowDownRight className="h-3.5 w-3.5" />
                  )}
                  {formatMoney(summary.changeSinceLastMonthMinor, activeCurrency, {
                    decimalDigits: 0,
                    showSign: true,
                  })}{' '}
                  vs last month
                </p>
              )}
            </div>
            <div className="card-surface p-5">
              <p className="text-xs font-semibold text-ink-soft">Assets (You own)</p>
              <p className="mt-1.5 text-2xl font-bold text-positive">
                {formatMoney(latest.assetsMinor, activeCurrency, { decimalDigits: 0 })}
              </p>
            </div>
            <div className="card-surface p-5">
              <p className="text-xs font-semibold text-ink-soft">Liabilities (You owe)</p>
              <p className="mt-1.5 text-2xl font-bold text-negative">
                {formatMoney(latest.liabilitiesMinor, activeCurrency, { decimalDigits: 0 })}
              </p>
            </div>
            <div className="card-surface p-5">
              <p className="text-xs font-semibold text-ink-soft">Change over period</p>
              <p
                className={`mt-1.5 text-2xl font-bold ${
                  (summary.changeOverPeriodMinor ?? 0) >= 0 ? 'text-positive' : 'text-negative'
                }`}
              >
                {summary.changeOverPeriodMinor === null
                  ? '—'
                  : formatMoney(summary.changeOverPeriodMinor, activeCurrency, {
                      decimalDigits: 0,
                      showSign: true,
                    })}
              </p>
              {summary.changeOverPeriodFraction !== null && (
                <p className="mt-1 text-xs text-ink-soft">
                  {(summary.changeOverPeriodFraction * 100).toFixed(1)}%
                </p>
              )}
            </div>
          </div>

          <div className="grid gap-6 lg:grid-cols-12">
            <div className="card-surface p-6 lg:col-span-8">
              <div className="flex flex-wrap items-start justify-between gap-3">
                <div>
                  <h2 className="text-base font-bold text-ink">Net worth trend</h2>
                  <p className="mt-0.5 text-xs text-ink-soft">
                    {activePoint ? (
                      <>
                        <span className="font-semibold text-ink">{formatIsoDate(activePoint.dateIso)}</span>
                        <span className="mx-1.5">·</span>
                        <span className="font-bold text-violet-accent">
                          {formatMoney(activePoint.netMinor, activeCurrency, { decimalDigits: 0 })}
                        </span>
                      </>
                    ) : trimmed ? (
                      'Starts from the first month with entries.'
                    ) : (
                      monthlyChanges ? 'Using database monthly totals' : 'Computed from transactions'
                    )}
                  </p>
                </div>

                <div className="flex flex-wrap items-center gap-1.5">
                  {currencies.length > 1 && (
                    <select
                      value={activeCurrency}
                      onChange={(e) => setCurrency(e.target.value)}
                      className="input-surface w-auto py-1 text-xs"
                    >
                      {currencies.map((c) => (
                        <option key={c} value={c}>
                          {c}
                        </option>
                      ))}
                    </select>
                  )}
                  {[
                    { count: 6, label: '6 months' },
                    { count: 12, label: '1 year' },
                    { count: 24, label: '2 years' },
                    { count: 120, label: 'All' },
                  ].map((opt) => (
                    <button
                      key={opt.count}
                      type="button"
                      onClick={() => {
                        setMonths(opt.count)
                        setPickedIdx(null)
                      }}
                      className={`rounded-full px-3 py-1 text-xs font-semibold transition whitespace-nowrap ${
                        months === opt.count
                          ? 'gradient-primary text-white shadow-sm'
                          : 'border border-outline bg-white text-ink-soft hover:text-ink'
                      }`}
                    >
                      {opt.label}
                    </button>
                  ))}
                </div>
              </div>

              <div className="mt-4 overflow-x-auto">
                <svg viewBox={`0 0 ${svgW} ${svgH}`} className="h-64 w-full min-w-[480px]">
                  {[0, 0.25, 0.5, 0.75, 1].map((t) => {
                    const v = minVal + t * span
                    const y = yFor(v)
                    return (
                      <g key={t}>
                        <line x1={padL} x2={svgW - padR} y1={y} y2={y} stroke="#e6e5f6" strokeWidth="1" />
                        <text x={padL - 8} y={y + 4} textAnchor="end" fontSize="11" fill="#4b4a74">
                          {compactMoney(v, activeCurrency)}
                        </text>
                      </g>
                    )
                  })}
                  {minVal < 0 && maxVal > 0 && (
                    <line
                      x1={padL}
                      x2={svgW - padR}
                      y1={zeroY}
                      y2={zeroY}
                      stroke="#8b5cf6"
                      strokeDasharray="4 4"
                      strokeWidth="1"
                    />
                  )}
                  {areaPath && <path d={areaPath} fill="#8b5cf6" fillOpacity="0.12" />}
                  {linePath && (
                    <path d={linePath} fill="none" stroke="#6d28d9" strokeWidth="2.5" strokeLinejoin="round" />
                  )}
                  {points.map((p, i) => {
                    const x = xFor(i)
                    const y = yFor(p.netMinor)
                    const showLabel =
                      points.length <= 8 || i === 0 || i === points.length - 1 || i % Math.ceil(points.length / 6) === 0
                    return (
                      <g
                        key={p.dateIso}
                        className="cursor-pointer"
                        onMouseEnter={() => setPickedIdx(i)}
                        onClick={() => setPickedIdx(i)}
                      >
                        <circle cx={x} cy={y} r={pickedIdx === i ? 6 : 3.5} fill="#6d28d9" />
                        {showLabel && (
                          <text x={x} y={svgH - 10} textAnchor="middle" fontSize="10" fill="#4b4a74">
                            {monthShortLabel(p.dateIso)}
                          </text>
                        )}
                      </g>
                    )
                  })}
                </svg>
              </div>
              <p className="mt-2 text-right text-[11px] text-ink-soft">
                {trimmed ? 'Starts from the first month with entries · ' : ''}
                {monthlyChanges ? 'Using database monthly totals' : 'Computed from transactions'}
              </p>
            </div>

            <div className="card-surface p-6 lg:col-span-4">
              <h2 className="text-base font-bold text-ink">What makes it up</h2>
              <p className="mt-0.5 text-xs text-ink-soft">
                Account values as of {formatIsoDate(latest.dateIso)}.
              </p>
              <div className="mt-4 max-h-72 divide-y divide-outline overflow-y-auto pr-1">
                {byAccount.length === 0 ? (
                  <p className="py-4 text-sm text-ink-soft">No non-zero accounts on this date.</p>
                ) : (
                  byAccount.map(({ account, valueMinor }) => (
                    <div key={account.id} className="flex items-center justify-between gap-2 py-2.5 text-sm">
                      <div className="min-w-0">
                        <p className="truncate font-semibold text-ink">{account.name}</p>
                        <p className="text-xs capitalize text-ink-soft">{account.type.replace('_', ' ')}</p>
                      </div>
                      <span
                        className={`shrink-0 font-bold tabular-nums ${valueMinor >= 0 ? 'text-positive' : 'text-negative'}`}
                      >
                        {formatMoney(valueMinor, activeCurrency, { decimalDigits: 0 })}
                      </span>
                    </div>
                  ))
                )}
              </div>
            </div>
          </div>

          <div className="text-center">
            <button
              type="button"
              onClick={() => setShowTable((v) => !v)}
              className="rounded-full border border-outline bg-white px-4 py-2 text-xs font-semibold text-ink-soft hover:text-ink"
            >
              {showTable ? 'Hide month by month' : 'Show month by month'}
            </button>
          </div>

          {showTable && (
            <div className="card-surface overflow-hidden">
              <div className="overflow-x-auto">
                <table className="w-full text-left text-sm">
                  <thead className="border-b border-outline bg-canvas/60 text-xs font-semibold text-ink-soft">
                    <tr>
                      <th className="px-5 py-3">Date</th>
                      <th className="px-5 py-3 text-right">Assets</th>
                      <th className="px-5 py-3 text-right">Liabilities</th>
                      <th className="px-5 py-3 text-right">Net Worth</th>
                    </tr>
                  </thead>
                  <tbody className="divide-y divide-outline">
                    {points
                      .slice()
                      .reverse()
                      .map((p) => (
                        <tr key={p.dateIso}>
                          <td className="px-5 py-3 font-medium text-ink">{formatIsoDate(p.dateIso)}</td>
                          <td className="px-5 py-3 text-right text-positive">
                            {formatMoney(p.assetsMinor, activeCurrency, { decimalDigits: 0 })}
                          </td>
                          <td className="px-5 py-3 text-right text-negative">
                            {formatMoney(p.liabilitiesMinor, activeCurrency, { decimalDigits: 0 })}
                          </td>
                          <td className="px-5 py-3 text-right font-bold text-ink">
                            {formatMoney(p.netMinor, activeCurrency, { decimalDigits: 0 })}
                          </td>
                        </tr>
                      ))}
                  </tbody>
                </table>
              </div>
            </div>
          )}
        </>
      )}
    </div>
  )
}

// =============================================================================
// Cash Flow Section
// =============================================================================

function CashFlowSection({
  transactions,
  reversedIds,
  todayIso,
  defaultCurrency,
  period,
  onPeriodChange,
  customStart,
  customEnd,
  onCustomRangeChange,
}: {
  transactions: TransactionRow[]
  reversedIds: Set<string>
  todayIso: string
  defaultCurrency: string
  period: CashFlowPeriod
  onPeriodChange: (p: CashFlowPeriod) => void
  customStart: string
  customEnd: string
  onCustomRangeChange: (start: string, end: string) => void
}) {
  const [selectedBar, setSelectedBar] = useState<number | null>(null)
  const range = useMemo(
    () => isoRangeForPeriod(period, todayIso, customStart, customEnd),
    [customEnd, customStart, period, todayIso],
  )

  const eligible = useMemo(
    () =>
      transactions.filter(
        (tx) =>
          (tx.transaction_type === 'income' || tx.transaction_type === 'expense') &&
          tx.reversal_of_id === null &&
          !reversedIds.has(tx.id) &&
          tx.currency_code === defaultCurrency &&
          tx.transaction_date >= range.startIso &&
          tx.transaction_date <= range.endIso,
      ),
    [defaultCurrency, range.endIso, range.startIso, reversedIds, transactions],
  )

  const foreignSkipped = useMemo(
    () =>
      transactions.filter(
        (tx) =>
          (tx.transaction_type === 'income' || tx.transaction_type === 'expense') &&
          tx.reversal_of_id === null &&
          !reversedIds.has(tx.id) &&
          tx.currency_code !== defaultCurrency &&
          tx.transaction_date >= range.startIso &&
          tx.transaction_date <= range.endIso,
      ).length,
    [defaultCurrency, range.endIso, range.startIso, reversedIds, transactions],
  )

  const { incomeMinor, expenseMinor, buckets, step, incomeByCat, expenseByCat } = useMemo(() => {
    let inc = 0
    let exp = 0
    const incMap = new Map<string, number>()
    const expMap = new Map<string, number>()
    const rows = eligible.map((tx) => {
      const isInc = tx.transaction_type === 'income'
      if (isInc) {
        inc += tx.amount_minor
        incMap.set(tx.category_name, (incMap.get(tx.category_name) ?? 0) + tx.amount_minor)
      } else {
        exp += tx.amount_minor
        expMap.set(tx.category_name, (expMap.get(tx.category_name) ?? 0) + tx.amount_minor)
      }
      return { dateIso: tx.transaction_date, isIncome: isInc, amountMinor: tx.amount_minor }
    })
    const sortEntries = (m: Map<string, number>) =>
      Array.from(m.entries()).sort((a, b) => b[1] - a[1])
    return {
      incomeMinor: inc,
      expenseMinor: exp,
      step: flowStepFor(range.startIso, range.endIso),
      buckets: flowBuckets({
        startIso: range.startIso,
        endIso: range.endIso,
        todayIso,
        rows,
      }),
      incomeByCat: sortEntries(incMap),
      expenseByCat: sortEntries(expMap),
    }
  }, [eligible, range.endIso, range.startIso, todayIso])

  const busiest = useMemo(() => busiestBucket(buckets), [buckets])
  const activeBucket =
    selectedBar !== null && buckets[selectedBar] ? buckets[selectedBar] : busiest
  const netMinor = incomeMinor - expenseMinor
  const savingsRate = incomeMinor > 0 ? ((incomeMinor - expenseMinor) / incomeMinor) * 100 : null

  const exportCsv = () => {
    const header = 'Date,Type,Category,Description,Amount,Currency\n'
    const lines = eligible.map((tx) => {
      const desc = (tx.description ?? '').replace(/"/g, '""')
      const cat = tx.category_name.replace(/"/g, '""')
      return `${tx.transaction_date},${tx.transaction_type},"${cat}","${desc}",${(tx.amount_minor / 100).toFixed(2)},${tx.currency_code}`
    })
    const blob = new Blob([header + lines.join('\n')], { type: 'text/csv;charset=utf-8;' })
    const url = URL.createObjectURL(blob)
    const a = document.createElement('a')
    a.href = url
    a.download = `cash-flow-${range.startIso}-to-${range.endIso}.csv`
    a.click()
    URL.revokeObjectURL(url)
  }

  const maxBar = Math.max(
    1,
    ...buckets.map((b) => Math.max(b.incomeMinor, b.expenseMinor)),
  )

  return (
    <div className="space-y-5">
      <div className="flex flex-wrap items-center gap-2">
        {(
          [
            'This month',
            'Last month',
            'Last 3 months',
            'This year',
            'Last 12 months',
            'Custom range',
          ] as CashFlowPeriod[]
        ).map((p) => (
          <button
            key={p}
            type="button"
            onClick={() => {
              onPeriodChange(p)
              setSelectedBar(null)
            }}
            className={`rounded-full px-3.5 py-1.5 text-xs font-semibold transition ${
              period === p
                ? 'gradient-primary text-white shadow-sm'
                : 'border border-outline bg-white text-ink-soft hover:text-ink'
            }`}
          >
            {p}
          </button>
        ))}

        <button
          type="button"
          onClick={exportCsv}
          disabled={eligible.length === 0}
          className="ml-auto inline-flex items-center gap-1.5 rounded-full border border-outline bg-white px-3.5 py-1.5 text-xs font-semibold text-ink-soft hover:text-ink disabled:opacity-50"
        >
          <Download className="h-3.5 w-3.5" />
          <span>Export CSV</span>
        </button>
      </div>

      {period === 'Custom range' && (
        <div className="flex flex-wrap items-center gap-3">
          <input
            type="date"
            value={customStart}
            onChange={(e) => onCustomRangeChange(e.target.value, customEnd)}
            className="input-surface w-auto py-1.5 text-sm"
          />
          <span className="text-xs text-ink-soft">to</span>
          <input
            type="date"
            value={customEnd}
            onChange={(e) => onCustomRangeChange(customStart, e.target.value)}
            className="input-surface w-auto py-1.5 text-sm"
          />
        </div>
      )}

      {foreignSkipped > 0 && (
        <div className="rounded-2xl border border-amber-200 bg-amber-50 px-4 py-2.5 text-xs text-amber-900">
          {foreignSkipped} non-{defaultCurrency} transaction(s) in this period were excluded because
          no live FX conversion table is populated in the web view yet.
        </div>
      )}

      <div className="grid gap-4 sm:grid-cols-3">
        <div className="card-surface p-5">
          <p className="text-xs font-semibold text-ink-soft">Money in</p>
          <p className="mt-1.5 text-2xl font-bold text-positive">
            {formatMoney(incomeMinor, defaultCurrency, { decimalDigits: 0 })}
          </p>
        </div>
        <div className="card-surface p-5">
          <p className="text-xs font-semibold text-ink-soft">Money out</p>
          <p className="mt-1.5 text-2xl font-bold text-pink-text">
            {formatMoney(expenseMinor, defaultCurrency, { decimalDigits: 0 })}
          </p>
        </div>
        <div className="card-surface p-5">
          <p className="text-xs font-semibold text-ink-soft">Net saved</p>
          <p className={`mt-1.5 text-2xl font-bold ${netMinor >= 0 ? 'text-positive' : 'text-negative'}`}>
            {formatMoney(netMinor, defaultCurrency, { decimalDigits: 0, showSign: true })}
          </p>
          {savingsRate !== null && (
            <p className="mt-1 text-xs text-ink-soft">{savingsRate.toFixed(1)}% savings rate</p>
          )}
        </div>
      </div>

      <div className="card-surface p-6">
        <div className="flex flex-wrap items-center justify-between gap-2">
          <div>
            <h2 className="text-base font-bold text-ink">
              {step === 'day' ? 'Daily' : step === 'week' ? 'Weekly' : 'Monthly'} cash flow
            </h2>
            <p className="text-xs text-ink-soft">
              {formatIsoDate(range.startIso)} – {formatIsoDate(range.endIso)}
            </p>
          </div>
          {activeBucket && (
            <div className="flex items-center gap-3 text-xs">
              <span className="font-semibold text-ink">
                {activeBucket.startIso === activeBucket.endIso
                  ? formatIsoDate(activeBucket.startIso, { omitYear: true })
                  : `${formatIsoDate(activeBucket.startIso, { omitYear: true })} – ${formatIsoDate(activeBucket.endIso, { omitYear: true })}`}
              </span>
              <span className="font-semibold text-positive">
                +{formatMoney(activeBucket.incomeMinor, defaultCurrency, { decimalDigits: 0 })}
              </span>
              <span className="font-semibold text-pink-text">
                -{formatMoney(activeBucket.expenseMinor, defaultCurrency, { decimalDigits: 0 })}
              </span>
            </div>
          )}
        </div>

        <div className="mt-5 flex h-52 items-end gap-1 overflow-x-auto pb-2">
          {buckets.map((b, i) => {
            const incH = b.future ? 0 : Math.round((b.incomeMinor / maxBar) * 165)
            const expH = b.future ? 0 : Math.round((b.expenseMinor / maxBar) * 165)
            const isSelected = selectedBar === i
            const label =
              step === 'day'
                ? String(parseIsoDateParts(b.startIso).day)
                : step === 'month'
                  ? monthShortLabel(b.startIso)
                  : formatIsoDate(b.startIso, { omitYear: true })
            return (
              <button
                key={b.startIso}
                type="button"
                onClick={() => setSelectedBar(i)}
                className={`flex min-w-[18px] flex-1 flex-col items-center justify-end gap-1 rounded-xl p-1 transition ${
                  isSelected ? 'bg-canvas' : 'hover:bg-canvas/60'
                }`}
                title={`${b.startIso}: +${formatMoney(b.incomeMinor, defaultCurrency, { decimalDigits: 0 })} / -${formatMoney(b.expenseMinor, defaultCurrency, { decimalDigits: 0 })}`}
              >
                <div className="flex h-[170px] w-full items-end justify-center gap-0.5">
                  <div
                    className="w-2 rounded-t-sm bg-positive/85"
                    style={{ height: `${Math.max(incH, b.incomeMinor > 0 ? 3 : 0)}px` }}
                  />
                  <div
                    className="w-2 rounded-t-sm bg-pink-accent/85"
                    style={{ height: `${Math.max(expH, b.expenseMinor > 0 ? 3 : 0)}px` }}
                  />
                </div>
                <span className={`text-[10px] ${b.future ? 'text-ink-soft/40' : 'text-ink-soft'}`}>
                  {buckets.length <= 16 || i % 2 === 0 ? label : ''}
                </span>
              </button>
            )
          })}
        </div>
      </div>

      <div className="grid gap-6 lg:grid-cols-12">
        <div className="lg:col-span-6">
          <CategoryBreakdownCard
            title="Spending by category"
            items={expenseByCat}
            totalMinor={expenseMinor}
            currency={defaultCurrency}
            barClass="bg-pink-accent"
          />
        </div>
        <div className="lg:col-span-6">
          <CategoryBreakdownCard
            title="Income by category"
            items={incomeByCat}
            totalMinor={incomeMinor}
            currency={defaultCurrency}
            barClass="bg-positive"
          />
        </div>
      </div>
    </div>
  )
}

function CategoryBreakdownCard({
  title,
  items,
  totalMinor,
  currency,
  barClass,
}: {
  title: string
  items: [string, number][]
  totalMinor: number
  currency: string
  barClass: string
}) {
  return (
    <div className="card-surface p-6">
      <h3 className="text-base font-bold text-ink">{title}</h3>
      {items.length === 0 ? (
        <p className="mt-4 text-sm text-ink-soft">No entries in this period.</p>
      ) : (
        <div className="mt-4 space-y-3">
          {items.slice(0, 12).map(([name, amount]) => {
            const pct = totalMinor > 0 ? (amount / totalMinor) * 100 : 0
            return (
              <div key={name} className="space-y-1">
                <div className="flex items-center justify-between text-sm">
                  <span className="truncate font-medium text-ink">{name}</span>
                  <span className="shrink-0 font-semibold text-ink">
                    {formatMoney(amount, currency, { decimalDigits: 0 })}{' '}
                    <span className="text-xs font-normal text-ink-soft">({pct.toFixed(0)}%)</span>
                  </span>
                </div>
                <div className="h-2 overflow-hidden rounded-full bg-canvas">
                  <div className={`h-full rounded-full ${barClass}`} style={{ width: `${Math.min(100, pct)}%` }} />
                </div>
              </div>
            )
          })}
        </div>
      )}
    </div>
  )
}

// =============================================================================
// Forecast & Safe to Spend Section
// =============================================================================

function ForecastSection({
  accounts,
  transactions,
  reversedIds,
  recurring,
  statements,
  statementsMissing,
  todayIso,
  defaultCurrency,
}: {
  accounts: AccountBalanceRow[]
  transactions: TransactionRow[]
  reversedIds: Set<string>
  recurring: RecurringRow[]
  statements: CardStatementSummaryRow[]
  statementsMissing: boolean
  todayIso: string
  defaultCurrency: string
}) {
  const initialBuffer = useMemo(() => readStoredBuffer(), [])
  const [horizonDays, setHorizonDays] = useState(60)
  const [includeIncome, setIncludeIncome] = useState(true)
  const [bufferMode, setBufferMode] = useState<BufferMode>(initialBuffer.mode)
  const [bufferCustomMinor, setBufferCustomMinor] = useState<number>(initialBuffer.customMinor)
  const [untilChoice, setUntilChoice] = useState<'income' | '30' | 'month'>('month')

  const spendableAccounts = useMemo(
    () =>
      accounts.filter(
        (a) => SPENDABLE_TYPES.has(a.account_type) && a.currency_code === defaultCurrency,
      ),
    [accounts, defaultCurrency],
  )
  const spendableIds = useMemo(() => new Set(spendableAccounts.map((a) => a.id)), [spendableAccounts])
  const openingMinor = useMemo(
    () => spendableAccounts.reduce((sum, a) => sum + a.current_balance_minor, 0),
    [spendableAccounts],
  )

  const usualMonthlyMinor = useMemo(() => {
    const { year, month } = parseIsoDateParts(todayIso)
    const pad = (n: number) => String(n).padStart(2, '0')
    const startShift = shiftMonth(year, month, -3)
    const fromIso = `${startShift.year}-${pad(startShift.month)}-01`
    const toIso = `${year}-${pad(month)}-01`
    let total = 0
    const monthsSeen = new Set<string>()
    for (const tx of transactions) {
      if (tx.transaction_type !== 'expense' || tx.currency_code !== defaultCurrency) continue
      if (tx.reversal_of_id !== null || reversedIds.has(tx.id)) continue
      if (tx.transaction_date < fromIso || tx.transaction_date >= toIso) continue
      total += tx.amount_minor
      monthsSeen.add(tx.transaction_date.slice(0, 7))
    }
    return Math.trunc(total / Math.max(1, monthsSeen.size))
  }, [defaultCurrency, reversedIds, todayIso, transactions])

  const bufferMinor =
    bufferMode === 'none'
      ? 0
      : bufferMode === 'half'
        ? Math.trunc(usualMonthlyMinor / 2)
        : bufferMode === 'custom'
          ? bufferCustomMinor
          : usualMonthlyMinor

  const endDateIso = shiftIsoDate(todayIso, horizonDays)
  const accountNames = useMemo(
    () => new Map(accounts.map((a) => [a.id, a.name])),
    [accounts],
  )

  const { forecast, safeToSpend, nextIncome } = useMemo(() => {
    const recEvents = recurringForecastEvents({
      items: recurring,
      todayIso,
      endDateIso,
      spendableAccountIds: spendableIds,
    })
    const cardIdsWithRecurring = new Set(
      recurring
        .filter(
          (r) =>
            r.is_active &&
            r.transaction_type === 'transfer' &&
            r.transfer_account_id !== null,
        )
        .map((r) => r.transfer_account_id as string),
    )
    const cardEvents = cardBillEvents({
      statements,
      todayIso,
      endDateIso,
      skipAccountIds: cardIdsWithRecurring,
      accountNames,
    })
    const allEvents = [...recEvents, ...cardEvents].filter(
      (ev) => includeIncome || ev.amountMinor < 0,
    )
    const fc = buildCashForecast({
      todayIso,
      horizonDays,
      openingMinor,
      events: allEvents,
    })
    const nextInc = nextIncomeDateIso(allEvents, todayIso)
    const targetUntil =
      untilChoice === 'income' && nextInc
        ? nextInc
        : untilChoice === '30'
          ? shiftIsoDate(todayIso, 30)
          : endOfMonthIso(todayIso)
    const sts = computeSafeToSpend(fc, targetUntil)
    return { forecast: fc, safeToSpend: sts, nextIncome: nextInc }
  }, [
    accountNames,
    endDateIso,
    horizonDays,
    includeIncome,
    openingMinor,
    recurring,
    spendableIds,
    statements,
    todayIso,
    untilChoice,
  ])

  const safeAfterBuffer = safeToSpend.amountMinor - bufferMinor

  const updateBuffer = (mode: BufferMode, customMinor = bufferCustomMinor) => {
    setBufferMode(mode)
    setBufferCustomMinor(customMinor)
    writeStoredBuffer(mode, customMinor)
  }

  const svgW = 760
  const svgH = 220
  const padL = 68
  const padR = 20
  const padT = 18
  const padB = 30
  const plotW = svgW - padL - padR
  const plotH = svgH - padT - padB
  const balances = forecast.days.map((d) => d.balanceMinor)
  const minVal = Math.min(0, ...balances)
  const maxVal = Math.max(...balances, minVal + 1)
  const span = maxVal - minVal || 1
  const xFor = (i: number) =>
    forecast.days.length <= 1 ? padL + plotW / 2 : padL + (i / (forecast.days.length - 1)) * plotW
  const yFor = (v: number) => padT + ((maxVal - v) / span) * plotH
  const linePath = forecast.days
    .map((d, i) => `${i === 0 ? 'M' : 'L'} ${xFor(i).toFixed(1)} ${yFor(d.balanceMinor).toFixed(1)}`)
    .join(' ')

  return (
    <div className="space-y-5">
      {statementsMissing && (
        <div className="rounded-2xl border border-amber-200 bg-amber-50 px-4 py-2.5 text-xs text-amber-900">
          Open credit card statements could not be loaded; forecast currently includes recurring
          schedules only.
        </div>
      )}

      <div className="grid gap-6 lg:grid-cols-12">
        <div className="card-surface p-5 lg:col-span-8">
          <div className="flex flex-wrap items-start justify-between gap-3">
            <div>
              <p className="text-xs font-semibold text-ink-soft">
                Safe to spend until {formatIsoDate(safeToSpend.untilDateIso)} ({safeToSpend.dayCount}{' '}
                days)
              </p>
              <p
                className={`mt-1.5 text-3xl font-bold ${
                  safeAfterBuffer >= 0 ? 'text-positive' : 'text-negative'
                }`}
              >
                {formatMoney(safeAfterBuffer, defaultCurrency, { decimalDigits: 0 })}
              </p>
              <p className="mt-1 text-xs text-ink-soft">
                Before buffer: {formatMoney(safeToSpend.amountMinor, defaultCurrency, { decimalDigits: 0 })}{' '}
                · Buffer: {formatMoney(bufferMinor, defaultCurrency, { decimalDigits: 0 })}
              </p>
            </div>
            <div className="flex flex-wrap gap-1.5">
              {(
                [
                  { id: 'month', label: 'End of month' },
                  { id: '30', label: '30 days' },
                  ...(nextIncome ? [{ id: 'income', label: 'Next pay day' }] : []),
                ] as { id: 'income' | '30' | 'month'; label: string }[]
              ).map((opt) => (
                <button
                  key={opt.id}
                  type="button"
                  onClick={() => setUntilChoice(opt.id)}
                  className={`rounded-full px-3 py-1 text-xs font-semibold ${
                    untilChoice === opt.id
                      ? 'gradient-primary text-white'
                      : 'border border-outline bg-white text-ink-soft'
                  }`}
                >
                  {opt.label}
                </button>
              ))}
            </div>
          </div>

          <div className="mt-4 flex flex-wrap items-center gap-2 border-t border-outline pt-4 text-xs">
            <span className="font-semibold text-ink-soft">Buffer:</span>
            {(
              [
                { id: 'none', label: 'None' },
                { id: 'half', label: 'Half month' },
                { id: 'month', label: '1 month usual' },
                { id: 'custom', label: 'Custom' },
              ] as { id: BufferMode; label: string }[]
            ).map((opt) => (
              <button
                key={opt.id}
                type="button"
                onClick={() => updateBuffer(opt.id)}
                className={`rounded-full px-3 py-1 font-semibold ${
                  bufferMode === opt.id
                    ? 'bg-ink text-white'
                    : 'border border-outline bg-white text-ink-soft'
                }`}
              >
                {opt.label}
              </button>
            ))}
            {bufferMode === 'custom' && (
              <input
                type="number"
                min={0}
                value={Math.round(bufferCustomMinor / 100)}
                onChange={(e) =>
                  updateBuffer('custom', Math.max(0, Math.round(Number(e.target.value || 0) * 100)))
                }
                className="input-surface w-28 py-1 text-xs"
              />
            )}
            <label className="ml-auto inline-flex items-center gap-1.5 font-medium text-ink-soft">
              <input
                type="checkbox"
                checked={includeIncome}
                onChange={(e) => setIncludeIncome(e.target.checked)}
              />
              Include scheduled income
            </label>
          </div>
        </div>

        <div className="card-surface flex flex-col justify-between p-5 lg:col-span-4">
          <div>
            <p className="text-xs font-semibold text-ink-soft">Spendable now</p>
            <p className="mt-1 text-2xl font-bold text-ink">
              {formatMoney(openingMinor, defaultCurrency, { decimalDigits: 0 })}
            </p>
          </div>
          <div className="mt-4 space-y-1 text-xs text-ink-soft">
            <div className="flex justify-between">
              <span>Committed bills</span>
              <span className="font-semibold text-negative">
                -{formatMoney(safeToSpend.committedMinor, defaultCurrency, { decimalDigits: 0 })}
              </span>
            </div>
            <div className="flex justify-between">
              <span>Expected income</span>
              <span className="font-semibold text-positive">
                +{formatMoney(safeToSpend.incomeMinor, defaultCurrency, { decimalDigits: 0 })}
              </span>
            </div>
            <div className="flex justify-between">
              <span>Lowest projected</span>
              <span className="font-semibold text-ink">
                {formatMoney(forecast.lowestMinor, defaultCurrency, { decimalDigits: 0 })} (
                {formatIsoDate(forecast.lowestDateIso, { omitYear: true })})
              </span>
            </div>
          </div>
        </div>
      </div>

      <div className="grid gap-6 lg:grid-cols-12">
        <div className="card-surface p-6 lg:col-span-7">
          <div className="flex flex-wrap items-center justify-between gap-2">
            <h2 className="text-base font-bold text-ink">Projected balance</h2>
            <div className="flex gap-1.5">
              {[30, 60, 90, 180].map((d) => (
                <button
                  key={d}
                  type="button"
                  onClick={() => setHorizonDays(d)}
                  className={`rounded-full px-3 py-1 text-xs font-semibold ${
                    horizonDays === d
                      ? 'gradient-primary text-white'
                      : 'border border-outline bg-white text-ink-soft'
                  }`}
                >
                  {d}d
                </button>
              ))}
            </div>
          </div>
          <div className="mt-4 overflow-x-auto">
            <svg viewBox={`0 0 ${svgW} ${svgH}`} className="h-56 w-full min-w-[460px]">
              {[0, 0.5, 1].map((t) => {
                const v = minVal + t * span
                const y = yFor(v)
                return (
                  <g key={t}>
                    <line x1={padL} x2={svgW - padR} y1={y} y2={y} stroke="#e6e5f6" strokeWidth="1" />
                    <text x={padL - 8} y={y + 4} textAnchor="end" fontSize="11" fill="#4b4a74">
                      {compactMoney(v, defaultCurrency)}
                    </text>
                  </g>
                )
              })}
              <path d={linePath} fill="none" stroke="#6d28d9" strokeWidth="2.5" strokeLinejoin="round" />
              <text x={padL} y={svgH - 8} fontSize="10" fill="#4b4a74">
                {formatIsoDate(todayIso, { omitYear: true })}
              </text>
              <text x={svgW - padR} y={svgH - 8} textAnchor="end" fontSize="10" fill="#4b4a74">
                {formatIsoDate(endDateIso, { omitYear: true })}
              </text>
            </svg>
          </div>
        </div>

        <div className="card-surface p-6 lg:col-span-5">
          <h3 className="text-base font-bold text-ink">
            Upcoming scheduled events ({forecast.events.length})
          </h3>
          {forecast.events.length === 0 ? (
            <p className="mt-3 text-sm text-ink-soft">
              No recurring transactions or open card bills fall within the next {horizonDays} days.
            </p>
          ) : (
            <div className="mt-3 max-h-64 divide-y divide-outline overflow-y-auto pr-1">
              {forecast.events.slice(0, 30).map((ev, idx) => (
                <div key={`${ev.dateIso}-${ev.label}-${idx}`} className="flex items-center justify-between gap-2 py-2.5 text-sm">
                  <div className="min-w-0">
                    <p className="truncate font-semibold text-ink">{ev.label}</p>
                    <p className="text-xs text-ink-soft">
                      {formatIsoDate(ev.dateIso)} · {ev.kind}
                    </p>
                  </div>
                  <span className={`shrink-0 font-bold tabular-nums ${ev.amountMinor >= 0 ? 'text-positive' : 'text-negative'}`}>
                    {formatMoney(ev.amountMinor, defaultCurrency, { decimalDigits: 0, showSign: true })}
                  </span>
                </div>
              ))}
            </div>
          )}
        </div>
      </div>
    </div>
  )
}

// =============================================================================
// Yearly Trends Section
// =============================================================================

function YearlyTrendsSection({
  transactions,
  reversedIds,
  todayIso,
  currency,
  onOpenMonth,
}: {
  transactions: TransactionRow[]
  reversedIds: Set<string>
  todayIso: string
  currency: string
  onOpenMonth: (year: number, month: number) => void
}) {
  const currentYear = parseIsoDateParts(todayIso).year
  const [year, setYear] = useState(currentYear)

  const availableYears = useMemo(() => {
    let firstYear = currentYear - 2
    for (const tx of transactions) {
      const y = parseIsoDateParts(tx.transaction_date).year
      if (Number.isFinite(y) && y < firstYear) firstYear = y
    }
    firstYear = Math.max(currentYear - 20, Math.min(currentYear, firstYear))
    const years: number[] = []
    for (let y = currentYear; y >= firstYear; y--) years.push(y)
    return years
  }, [currentYear, transactions])

  const monthly = useMemo(
    () =>
      computeYearlyMonthlyRows({
        year,
        todayIso,
        currency,
        transactions,
        reversedIds,
      }),
    [currency, reversedIds, todayIso, transactions, year],
  )

  const totalInc = monthly.reduce((s, r) => s + r.incomeMinor, 0)
  const totalExp = monthly.reduce((s, r) => s + r.expenseMinor, 0)
  const totalNet = totalInc - totalExp
  const prevInc = monthly.reduce((s, r) => s + r.prevIncomeMinor, 0)
  const prevExp = monthly.reduce((s, r) => s + r.prevExpenseMinor, 0)
  const maxBar = Math.max(1, ...monthly.map((r) => Math.max(r.incomeMinor, r.expenseMinor)))

  return (
    <div className="space-y-5">
      <div className="flex flex-wrap items-center gap-2">
        {availableYears.map((y) => (
          <button
            key={y}
            type="button"
            onClick={() => setYear(y)}
            className={`rounded-full px-4 py-1.5 text-xs font-semibold transition ${
              year === y
                ? 'gradient-primary text-white shadow-sm'
                : 'border border-outline bg-white text-ink-soft hover:text-ink'
            }`}
          >
            {y}
          </button>
        ))}
      </div>

      <div className="grid gap-4 sm:grid-cols-3">
        <div className="card-surface p-5">
          <p className="text-xs font-semibold text-ink-soft">Income ({year})</p>
          <p className="mt-1.5 text-2xl font-bold text-positive">
            {formatMoney(totalInc, currency, { decimalDigits: 0 })}
          </p>
          <p className="mt-1 text-xs text-ink-soft">
            {year - 1}: {formatMoney(prevInc, currency, { decimalDigits: 0 })}
          </p>
        </div>
        <div className="card-surface p-5">
          <p className="text-xs font-semibold text-ink-soft">Expenses ({year})</p>
          <p className="mt-1.5 text-2xl font-bold text-pink-text">
            {formatMoney(totalExp, currency, { decimalDigits: 0 })}
          </p>
          <p className="mt-1 text-xs text-ink-soft">
            {year - 1}: {formatMoney(prevExp, currency, { decimalDigits: 0 })}
          </p>
        </div>
        <div className="card-surface p-5">
          <p className="text-xs font-semibold text-ink-soft">Net saved ({year})</p>
          <p className={`mt-1.5 text-2xl font-bold ${totalNet >= 0 ? 'text-positive' : 'text-negative'}`}>
            {formatMoney(totalNet, currency, { decimalDigits: 0, showSign: true })}
          </p>
          <p className="mt-1 text-xs text-ink-soft">
            {year - 1}: {formatMoney(prevInc - prevExp, currency, { decimalDigits: 0, showSign: true })}
          </p>
        </div>
      </div>

      <div className="grid gap-6 lg:grid-cols-12">
        <div className="card-surface p-6 lg:col-span-7">
          <h2 className="text-base font-bold text-ink">Month by month ({year})</h2>
          <div className="mt-5 flex h-64 items-end gap-2">
            {monthly.map((row) => {
              const incH = row.future ? 0 : Math.round((row.incomeMinor / maxBar) * 200)
              const expH = row.future ? 0 : Math.round((row.expenseMinor / maxBar) * 200)
              return (
                <button
                  key={row.month}
                  type="button"
                  disabled={row.future}
                  onClick={() => onOpenMonth(year, row.month)}
                  className="flex flex-1 flex-col items-center justify-end gap-1 rounded-xl p-1 hover:bg-canvas disabled:opacity-40"
                  title={`Open ${row.label} ${year} in Cash Flow`}
                >
                  <div className="flex h-[205px] w-full items-end justify-center gap-0.5">
                    <div
                      className="w-2.5 rounded-t-sm bg-positive/85"
                      style={{ height: `${Math.max(incH, row.incomeMinor > 0 ? 3 : 0)}px` }}
                    />
                    <div
                      className="w-2.5 rounded-t-sm bg-pink-accent/85"
                      style={{ height: `${Math.max(expH, row.expenseMinor > 0 ? 3 : 0)}px` }}
                    />
                  </div>
                  <span className="text-xs font-medium text-ink-soft">{row.label}</span>
                </button>
              )
            })}
          </div>
        </div>

        <div className="card-surface overflow-hidden lg:col-span-5">
          <div className="overflow-x-auto">
            <table className="w-full text-left text-sm">
              <thead className="border-b border-outline bg-canvas/60 text-xs font-semibold text-ink-soft">
                <tr>
                  <th className="px-4 py-3">Month</th>
                  <th className="px-4 py-3 text-right">Income</th>
                  <th className="px-4 py-3 text-right">Expenses</th>
                  <th className="px-4 py-3 text-right">Net</th>
                </tr>
              </thead>
              <tbody className="divide-y divide-outline">
                {monthly.map((row) => (
                  <tr
                    key={row.month}
                    onClick={() => !row.future && onOpenMonth(year, row.month)}
                    className={row.future ? 'opacity-45' : 'cursor-pointer hover:bg-canvas/50'}
                  >
                    <td className="px-4 py-2.5 font-medium whitespace-nowrap text-ink">
                      {row.label} {year}
                    </td>
                    <td className="px-4 py-2.5 text-right whitespace-nowrap text-positive">
                      {formatMoney(row.incomeMinor, currency, { decimalDigits: 0 })}
                    </td>
                    <td className="px-4 py-2.5 text-right whitespace-nowrap text-pink-text">
                      {formatMoney(row.expenseMinor, currency, { decimalDigits: 0 })}
                    </td>
                    <td
                      className={`px-4 py-2.5 text-right font-bold whitespace-nowrap ${
                        row.netMinor >= 0 ? 'text-positive' : 'text-negative'
                      }`}
                    >
                      {formatMoney(row.netMinor, currency, { decimalDigits: 0, showSign: true })}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </div>
      </div>
    </div>
  )
}
