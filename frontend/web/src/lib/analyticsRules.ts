/**
 * Pure TypeScript analytics math ported from:
 * - frontend/app/lib/models/net_worth_history.dart
 * - frontend/app/lib/models/cash_flow_chart.dart
 * - frontend/app/lib/models/cash_forecast.dart
 * - frontend/app/lib/models/investment_auto.dart (accruedValuations)
 * - frontend/app/lib/screens/yearly_trends_screen.dart
 *
 * All calendar dates are `YYYY-MM-DD` strings (IST / Asia/Kolkata).
 * All money amounts are integer minor units (paise/cents).
 */

import type { Database, InvestmentCompounding } from './database.types'
import {
  daysBetweenIso,
  daysInMonth,
  parseIsoDateParts,
  shiftIsoDate,
} from './dateUtils'
import { accruedValueMinor, type HoldingTransfer, type Valuation } from './investmentRules'

export type RecurringRow = Database['public']['Tables']['recurring_transactions']['Row']
export type CardStatementSummaryRow =
  Database['public']['Views']['credit_card_statement_summary']['Row']

function toIsoDate(year: number, month: number, day: number): string {
  return `${year}-${String(month).padStart(2, '0')}-${String(day).padStart(2, '0')}`
}

function normalizeIso(value: string): string {
  return value.length >= 10 ? value.slice(0, 10) : value
}

export function monthEndIso(year: number, month: number): string {
  return toIsoDate(year, month, daysInMonth(year, month))
}

export function endOfMonthIso(isoDate: string): string {
  const { year, month } = parseIsoDateParts(isoDate)
  return monthEndIso(year, month)
}

function shiftMonthStartIso(year: number, month: number, deltaMonths: number): {
  year: number
  month: number
} {
  const total = year * 12 + (month - 1) + deltaMonths
  return {
    year: Math.floor(total / 12),
    month: ((total % 12) + 12) % 12 + 1,
  }
}

/** ISO weekday matching Dart's `DateTime.weekday`: Monday = 1 .. Sunday = 7. */
function isoWeekday(isoDate: string): number {
  const { year, month, day } = parseIsoDateParts(isoDate)
  const jsDay = new Date(Date.UTC(year, month - 1, day)).getUTCDay()
  return jsDay === 0 ? 7 : jsDay
}

// =============================================================================
// Net Worth History (net_worth_history.dart + investment_auto.dart)
// =============================================================================

export interface HistoryAccount {
  id: string
  name: string
  type: string
  openingMinor: number
  createdAtIso: string
}

export interface BalanceEvent {
  accountId: string
  dateIso: string
  deltaMinor: number
}

export function balanceEventsFor(params: {
  type: string
  accountId: string
  transferAccountId: string | null
  amountMinor: number
  dateIso: string
}): BalanceEvent[] {
  const day = normalizeIso(params.dateIso)
  switch (params.type) {
    case 'income':
      return [{ accountId: params.accountId, dateIso: day, deltaMinor: params.amountMinor }]
    case 'expense':
      return [{ accountId: params.accountId, dateIso: day, deltaMinor: -params.amountMinor }]
    case 'transfer': {
      const out: BalanceEvent[] = [
        { accountId: params.accountId, dateIso: day, deltaMinor: -params.amountMinor },
      ]
      if (params.transferAccountId) {
        out.push({
          accountId: params.transferAccountId,
          dateIso: day,
          deltaMinor: params.amountMinor,
        })
      }
      return out
    }
    default:
      return []
  }
}

export interface NetWorthPoint {
  dateIso: string
  assetsMinor: number
  liabilitiesMinor: number
  netMinor: number
}

/**
 * Dates to measure net worth on: end of each previous month, and `todayIso`
 * for the current one, oldest first. `months` counts the current month.
 */
export function historyDates(todayIso: string, months: number): string[] {
  const now = normalizeIso(todayIso)
  const { year, month } = parseIsoDateParts(now)
  const count = months < 1 ? 1 : months
  const result: string[] = []
  for (let back = count - 1; back >= 1; back--) {
    const shifted = shiftMonthStartIso(year, month, -back)
    result.push(monthEndIso(shifted.year, shifted.month))
  }
  result.push(now)
  return result
}

export interface AutoHoldingInput {
  accountId: string
  openingMinor: number
  openingDateIso: string | null
  transfers: HoldingTransfer[]
  rateBps: number
  compounding: InvestmentCompounding | string | null
  maturityDateIso: string | null
}

function firstMoneyDateIso(holding: AutoHoldingInput): string | null {
  let first: string | null = null
  if (holding.openingMinor !== 0 && holding.openingDateIso) {
    first = normalizeIso(holding.openingDateIso)
  }
  for (const transfer of holding.transfers) {
    const d = normalizeIso(transfer.date)
    if (!first || d < first) first = d
  }
  return first
}

/**
 * Month-end accrued valuations from first money in until `todayIso`, plus `todayIso`.
 */
export function accruedValuations(holding: AutoHoldingInput, todayIso: string): Valuation[] {
  const end = normalizeIso(todayIso)
  const first = firstMoneyDateIso(holding)
  const compute = (asOfIso: string) =>
    accruedValueMinor({
      openingMinor: holding.openingMinor,
      openingDate: holding.openingDateIso,
      transfers: holding.transfers,
      rateBps: holding.rateBps,
      compounding: holding.compounding,
      maturityDate: holding.maturityDateIso,
      asOf: asOfIso,
    })

  if (!first) {
    return [{ accountId: holding.accountId, date: end, valueMinor: compute(end) }]
  }

  const result: Valuation[] = []
  let { year, month } = parseIsoDateParts(first)
  let guard = 0
  while (guard < 600) {
    guard++
    const mEnd = monthEndIso(year, month)
    if (mEnd >= end) break
    if (mEnd >= first) {
      result.push({ accountId: holding.accountId, date: mEnd, valueMinor: compute(mEnd) })
    }
    month++
    if (month > 12) {
      month = 1
      year++
    }
  }
  result.push({ accountId: holding.accountId, date: end, valueMinor: compute(end) })
  return result
}

export function computeNetWorthSeries(params: {
  accounts: HistoryAccount[]
  events: BalanceEvent[]
  valuations: Valuation[]
  dates: string[]
}): NetWorthPoint[] {
  const { accounts, events, valuations, dates } = params
  const eventsByAccount = new Map<string, BalanceEvent[]>()
  for (const ev of events) {
    const list = eventsByAccount.get(ev.accountId)
    if (list) list.push(ev)
    else eventsByAccount.set(ev.accountId, [ev])
  }

  const valuationsByAccount = new Map<string, Valuation[]>()
  for (const val of valuations) {
    const list = valuationsByAccount.get(val.accountId)
    if (list) list.push(val)
    else valuationsByAccount.set(val.accountId, [val])
  }

  const assets = new Array<number>(dates.length).fill(0)
  const liabilities = new Array<number>(dates.length).fill(0)

  for (const account of accounts) {
    const list = (eventsByAccount.get(account.id) ?? [])
      .slice()
      .sort((a, b) => a.dateIso.localeCompare(b.dateIso))
    const values = (valuationsByAccount.get(account.id) ?? [])
      .slice()
      .sort((a, b) => normalizeIso(a.date).localeCompare(normalizeIso(b.date)))

    let start = normalizeIso(account.createdAtIso)
    if (list.length > 0 && list[0].dateIso < start) {
      start = list[0].dateIso
    }

    let balance = account.openingMinor
    let next = 0
    let valueIndex = 0
    let latestValue: number | null = null

    for (let i = 0; i < dates.length; i++) {
      const date = normalizeIso(dates[i])
      while (next < list.length && list[next].dateIso <= date) {
        balance += list[next].deltaMinor
        next++
      }
      while (valueIndex < values.length && normalizeIso(values[valueIndex].date) <= date) {
        latestValue = values[valueIndex].valueMinor
        valueIndex++
      }
      if (date < start) continue

      const shown =
        account.type === 'investment' && latestValue !== null ? latestValue : balance
      if (shown > 0) {
        assets[i] += shown
      } else if (shown < 0) {
        liabilities[i] += -shown
      }
    }
  }

  return dates.map((d, i) => ({
    dateIso: normalizeIso(d),
    assetsMinor: assets[i],
    liabilitiesMinor: liabilities[i],
    netMinor: assets[i] - liabilities[i],
  }))
}

export interface AccountValueItem {
  account: HistoryAccount
  valueMinor: number
}

export function accountValuesOn(params: {
  accounts: HistoryAccount[]
  events: BalanceEvent[]
  valuations: Valuation[]
  dateIso: string
}): AccountValueItem[] {
  const result: AccountValueItem[] = []
  for (const account of params.accounts) {
    const [point] = computeNetWorthSeries({
      accounts: [account],
      events: params.events.filter((e) => e.accountId === account.id),
      valuations: params.valuations.filter((v) => v.accountId === account.id),
      dates: [params.dateIso],
    })
    if (point.netMinor !== 0) {
      result.push({ account, valueMinor: point.netMinor })
    }
  }
  result.sort((a, b) => Math.abs(b.valueMinor) - Math.abs(a.valueMinor))
  return result
}

export interface NetWorthSummary {
  currentMinor: number
  changeSinceLastMonthMinor: number | null
  changeOverPeriodMinor: number | null
  changeOverPeriodFraction: number | null
  highest: NetWorthPoint
  lowest: NetWorthPoint
}

export function summariseNetWorth(points: NetWorthPoint[]): NetWorthSummary | null {
  if (points.length === 0) return null
  let highest = points[0]
  let lowest = points[0]
  for (const p of points) {
    if (p.netMinor > highest.netMinor) highest = p
    if (p.netMinor < lowest.netMinor) lowest = p
  }
  const last = points[points.length - 1]
  const first = points[0]
  return {
    currentMinor: last.netMinor,
    changeSinceLastMonthMinor:
      points.length >= 2 ? last.netMinor - points[points.length - 2].netMinor : null,
    changeOverPeriodMinor: points.length >= 2 ? last.netMinor - first.netMinor : null,
    changeOverPeriodFraction:
      points.length >= 2 && first.netMinor > 0
        ? (last.netMinor - first.netMinor) / first.netMinor
        : null,
    highest,
    lowest,
  }
}

// =============================================================================
// Cash Flow Chart (cash_flow_chart.dart)
// =============================================================================

export type FlowStep = 'day' | 'week' | 'month'

export interface FlowBucket {
  startIso: string
  endIso: string
  incomeMinor: number
  expenseMinor: number
  future: boolean
}

export interface FlowInputRow {
  dateIso: string
  isIncome: boolean
  amountMinor: number
}

export function flowStepFor(startIso: string, endIso: string): FlowStep {
  const days = daysBetweenIso(normalizeIso(startIso), normalizeIso(endIso)) + 1
  if (days <= 31) return 'day'
  if (days <= 98) return 'week'
  return 'month'
}

export function flowBuckets(params: {
  startIso: string
  endIso: string
  todayIso: string
  rows: FlowInputRow[]
}): FlowBucket[] {
  const first = normalizeIso(params.startIso)
  let last = normalizeIso(params.endIso)
  const now = normalizeIso(params.todayIso)
  const step = flowStepFor(first, last)

  const firstParts = parseIsoDateParts(first)
  const lastParts = parseIsoDateParts(last)
  if (
    step === 'day' &&
    firstParts.day === 1 &&
    firstParts.year === lastParts.year &&
    firstParts.month === lastParts.month
  ) {
    last = monthEndIso(firstParts.year, firstParts.month)
  }

  const buckets: FlowBucket[] = []
  if (step === 'day') {
    for (let d = first; d <= last; d = shiftIsoDate(d, 1)) {
      buckets.push({ startIso: d, endIso: d, incomeMinor: 0, expenseMinor: 0, future: false })
    }
  } else if (step === 'week') {
    let d = first
    while (d <= last) {
      let sunday = shiftIsoDate(d, 7 - isoWeekday(d))
      if (sunday > last) sunday = last
      buckets.push({ startIso: d, endIso: sunday, incomeMinor: 0, expenseMinor: 0, future: false })
      d = shiftIsoDate(sunday, 1)
    }
  } else {
    let d = first
    while (d <= last) {
      const parts = parseIsoDateParts(d)
      let mEnd = monthEndIso(parts.year, parts.month)
      if (mEnd > last) mEnd = last
      buckets.push({ startIso: d, endIso: mEnd, incomeMinor: 0, expenseMinor: 0, future: false })
      const nextMonth = shiftMonthStartIso(parts.year, parts.month, 1)
      d = toIsoDate(nextMonth.year, nextMonth.month, 1)
    }
  }

  for (const bucket of buckets) {
    bucket.future = bucket.startIso > now
  }

  if (buckets.length === 0) return buckets

  for (const row of params.rows) {
    const d = normalizeIso(row.dateIso)
    if (d < first || d > last) continue
    let lo = 0
    let hi = buckets.length - 1
    while (lo < hi) {
      const mid = (lo + hi) >> 1
      if (buckets[mid].endIso < d) lo = mid + 1
      else hi = mid
    }
    if (row.isIncome) buckets[lo].incomeMinor += row.amountMinor
    else buckets[lo].expenseMinor += row.amountMinor
  }

  return buckets
}

export function busiestBucket(buckets: FlowBucket[]): FlowBucket | null {
  let best: FlowBucket | null = null
  for (const bucket of buckets) {
    if (bucket.expenseMinor > 0 && (!best || bucket.expenseMinor > best.expenseMinor)) {
      best = bucket
    }
  }
  return best
}

// =============================================================================
// Cash Forecast & Safe to Spend (cash_forecast.dart)
// =============================================================================

export function nextOccurrenceIso(
  currentIso: string,
  frequency: string,
  intervalCount: number,
  anchorDay: number,
): string {
  const step = intervalCount < 1 ? 1 : intervalCount
  if (frequency === 'weekly') {
    return shiftIsoDate(currentIso, 7 * step)
  }
  const { year, month } = parseIsoDateParts(currentIso)
  const months = frequency === 'yearly' ? 12 * step : step
  const next = shiftMonthStartIso(year, month, months)
  const last = daysInMonth(next.year, next.month)
  return toIsoDate(next.year, next.month, Math.min(anchorDay, last))
}

export interface ForecastEvent {
  dateIso: string
  amountMinor: number
  label: string
  kind: 'income' | 'expense' | 'transfer' | 'card'
  fromAccountId: string | null
  toAccountId: string | null
}

function recurringLabel(item: RecurringRow): string {
  const desc = (item.description ?? '').trim()
  if (desc) return desc
  if (item.category_name.trim()) return item.category_name.trim()
  if (item.transaction_type === 'income') return 'Income'
  if (item.transaction_type === 'transfer') return 'Transfer'
  return 'Expense'
}

export function recurringForecastEvents(params: {
  items: RecurringRow[]
  todayIso: string
  endDateIso: string
  spendableAccountIds: Set<string>
}): ForecastEvent[] {
  const start = normalizeIso(params.todayIso)
  const end = normalizeIso(params.endDateIso)
  const events: ForecastEvent[] = []

  for (const item of params.items) {
    if (!item.is_active || item.amount_minor <= 0) continue

    let delta = 0
    if (item.transaction_type === 'income') {
      if (params.spendableAccountIds.has(item.account_id)) delta = item.amount_minor
    } else if (item.transaction_type === 'transfer') {
      if (params.spendableAccountIds.has(item.account_id)) delta -= item.amount_minor
      if (item.transfer_account_id && params.spendableAccountIds.has(item.transfer_account_id)) {
        delta += item.amount_minor
      }
    } else {
      if (params.spendableAccountIds.has(item.account_id)) delta = -item.amount_minor
    }
    if (delta === 0) continue

    const label = recurringLabel(item)
    let due = normalizeIso(item.next_due_date)
    let first = true
    const endLimit = item.end_date ? normalizeIso(item.end_date) : null
    for (let guard = 0; guard < 400; guard++) {
      if (due > end) break
      if (endLimit && due > endLimit) break
      if (due < start) {
        if (first) {
          events.push({
            dateIso: start,
            amountMinor: delta,
            label,
            kind: item.transaction_type,
            fromAccountId: item.account_id,
            toAccountId: item.transfer_account_id,
          })
        }
      } else {
        events.push({
          dateIso: due,
          amountMinor: delta,
          label,
          kind: item.transaction_type,
          fromAccountId: item.account_id,
          toAccountId: item.transfer_account_id,
        })
      }
      first = false
      due = nextOccurrenceIso(due, item.frequency, item.interval_count, item.due_day)
    }
  }

  return events
}

export function cardBillEvents(params: {
  statements: CardStatementSummaryRow[]
  todayIso: string
  endDateIso: string
  skipAccountIds?: Set<string>
  accountNames?: Map<string, string>
}): ForecastEvent[] {
  const start = normalizeIso(params.todayIso)
  const end = normalizeIso(params.endDateIso)
  const skip = params.skipAccountIds ?? new Set<string>()
  const names = params.accountNames ?? new Map<string, string>()
  const events: ForecastEvent[] = []

  for (const s of params.statements) {
    if (s.status === 'paid') continue
    if (s.remaining_minor <= 0) continue
    if (skip.has(s.account_id)) continue
    const due = normalizeIso(s.payment_due_date)
    const dateIso = due < start ? start : due
    if (dateIso > end) continue
    const name = names.get(s.account_id)
    events.push({
      dateIso,
      amountMinor: -s.remaining_minor,
      label: !name ? 'Card bill' : `${name} bill`,
      kind: 'card',
      fromAccountId: null,
      toAccountId: s.account_id,
    })
  }
  return events
}

export interface ForecastDay {
  dateIso: string
  balanceMinor: number
  changeMinor: number
}

export interface CashForecast {
  openingMinor: number
  days: ForecastDay[]
  events: ForecastEvent[]
  lowestMinor: number
  lowestDateIso: string
  firstNegativeDateIso: string | null
  endMinor: number
}

export function buildCashForecast(params: {
  todayIso: string
  horizonDays: number
  openingMinor: number
  events: ForecastEvent[]
}): CashForecast {
  const start = normalizeIso(params.todayIso)
  const length = params.horizonDays < 1 ? 1 : params.horizonDays
  const changes = new Array<number>(length + 1).fill(0)
  const inside: ForecastEvent[] = []

  for (const ev of params.events) {
    const idx = daysBetweenIso(start, ev.dateIso)
    if (idx < 0 || idx > length) continue
    changes[idx] += ev.amountMinor
    inside.push(ev)
  }
  inside.sort((a, b) => {
    const byDate = a.dateIso.localeCompare(b.dateIso)
    if (byDate !== 0) return byDate
    return a.amountMinor - b.amountMinor
  })

  const days: ForecastDay[] = []
  let balance = params.openingMinor
  let lowest = params.openingMinor
  let lowestDateIso = start
  let firstNegativeDateIso: string | null = null

  for (let i = 0; i <= length; i++) {
    balance += changes[i]
    const dateIso = shiftIsoDate(start, i)
    days.push({ dateIso, balanceMinor: balance, changeMinor: changes[i] })
    if (i === 0 || balance < lowest) {
      lowest = balance
      lowestDateIso = dateIso
    }
    if (balance < 0 && !firstNegativeDateIso) firstNegativeDateIso = dateIso
  }

  return {
    openingMinor: params.openingMinor,
    days,
    events: inside,
    lowestMinor: lowest,
    lowestDateIso,
    firstNegativeDateIso,
    endMinor: days.length === 0 ? params.openingMinor : days[days.length - 1].balanceMinor,
  }
}

export interface SafeToSpend {
  amountMinor: number
  untilDateIso: string
  dayCount: number
  perDayMinor: number
  committedMinor: number
  incomeMinor: number
  isShortfall: boolean
}

export function computeSafeToSpend(forecast: CashForecast, untilDateIso: string): SafeToSpend {
  const start = forecast.days[0].dateIso
  let last = daysBetweenIso(start, normalizeIso(untilDateIso))
  if (last < 0) last = 0
  if (last > forecast.days.length - 1) last = forecast.days.length - 1

  let lowest = forecast.days[0].balanceMinor
  for (let i = 0; i <= last; i++) {
    if (forecast.days[i].balanceMinor < lowest) lowest = forecast.days[i].balanceMinor
  }

  let committed = 0
  let income = 0
  for (const ev of forecast.events) {
    if (daysBetweenIso(start, ev.dateIso) > last) continue
    if (ev.amountMinor < 0) committed += -ev.amountMinor
    else income += ev.amountMinor
  }

  const count = last + 1
  return {
    amountMinor: lowest,
    untilDateIso: forecast.days[last].dateIso,
    dayCount: count,
    perDayMinor: lowest > 0 ? Math.trunc(lowest / count) : 0,
    committedMinor: committed,
    incomeMinor: income,
    isShortfall: lowest < 0,
  }
}

export function nextIncomeDateIso(events: ForecastEvent[], todayIso: string): string | null {
  const start = normalizeIso(todayIso)
  let best: string | null = null
  for (const ev of events) {
    if (ev.amountMinor <= 0 || ev.kind !== 'income') continue
    if (ev.dateIso <= start) continue
    if (!best || ev.dateIso < best) best = ev.dateIso
  }
  return best
}

// =============================================================================
// Yearly Trends helpers (yearly_trends_screen.dart)
// =============================================================================

export interface MonthlyTrendRow {
  month: number // 1..12
  label: string
  incomeMinor: number
  expenseMinor: number
  netMinor: number
  prevIncomeMinor: number
  prevExpenseMinor: number
  future: boolean
}

const MONTH_LABELS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec']

export function computeYearlyMonthlyRows(params: {
  year: number
  todayIso: string
  currency: string
  transactions: {
    transaction_date: string
    transaction_type: string
    currency_code: string
    amount_minor: number
    reversal_of_id: string | null
    id: string
  }[]
  reversedIds: Set<string>
}): MonthlyTrendRow[] {
  const todayParts = parseIsoDateParts(params.todayIso)
  const isCurrentYear = params.year === todayParts.year

  const rows: MonthlyTrendRow[] = MONTH_LABELS.map((label, idx) => ({
    month: idx + 1,
    label,
    incomeMinor: 0,
    expenseMinor: 0,
    netMinor: 0,
    prevIncomeMinor: 0,
    prevExpenseMinor: 0,
    future: isCurrentYear && idx + 1 > todayParts.month,
  }))

  const prevYearEndDay = Math.min(todayParts.day, daysInMonth(params.year - 1, todayParts.month))
  const prevYearCutoff = isCurrentYear
    ? toIsoDate(params.year - 1, todayParts.month, prevYearEndDay)
    : toIsoDate(params.year - 1, 12, 31)

  for (const tx of params.transactions) {
    if (tx.reversal_of_id !== null || params.reversedIds.has(tx.id)) continue
    if (tx.currency_code !== params.currency) continue
    if (tx.transaction_type !== 'income' && tx.transaction_type !== 'expense') continue
    const parts = parseIsoDateParts(tx.transaction_date)
    if (parts.month < 1 || parts.month > 12) continue

    const bucket = rows[parts.month - 1]
    if (parts.year === params.year) {
      if (tx.transaction_type === 'income') bucket.incomeMinor += tx.amount_minor
      else bucket.expenseMinor += tx.amount_minor
    } else if (parts.year === params.year - 1 && tx.transaction_date <= prevYearCutoff) {
      if (tx.transaction_type === 'income') bucket.prevIncomeMinor += tx.amount_minor
      else bucket.prevExpenseMinor += tx.amount_minor
    }
  }

  for (const row of rows) {
    row.netMinor = row.incomeMinor - row.expenseMinor
  }
  return rows
}
