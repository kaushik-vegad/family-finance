import { useQuery } from '@tanstack/react-query'
import { workspaceQueryKeys } from '../contexts/WorkspaceContext'
import type {
  CategoryKind,
  Database,
  LoanKind,
  LoanRateChangeKept,
} from './database.types'
import {
  addMonthsClampedIso,
  daysBetweenIso,
  parseIsoDateParts,
  todayIstIso,
} from './dateUtils'
import { supabase } from './supabase'
import type { AccountBalanceRow, TransactionRow } from './workspaceData'

export type LoanDetailsRow = Database['public']['Tables']['loan_details']['Row']
export type LoanDisbursementRow = Database['public']['Tables']['loan_disbursements']['Row']
export type LoanRateChangeRow = Database['public']['Tables']['loan_rate_changes']['Row']
export type CardEmiMonthRow = Database['public']['Tables']['card_emi_months']['Row']

export const MAX_LOAN_TENURE_MONTHS = 600
export const INTEREST_EXPENSE_CATEGORY = 'Loan Interest'
export const INTEREST_INCOME_CATEGORY = 'Interest Income'
export const CHARGES_CATEGORY = 'Loan Charges'
export const WRITTEN_OFF_CATEGORY = 'Written Off'
export const ADJUSTMENT_CATEGORY = 'Loan Adjustment'

export interface LoanEvent {
  date: string
  addedMinor: number
  oldRateBps: number | null
  newRateBps: number | null
}

export interface LoanDisbursement {
  id: string
  date: string
  amountMinor: number
  beforeApp: boolean
}

export interface Loan {
  accountId: string
  householdId: string
  name: string
  currencyCode: string
  kind: LoanKind
  principalMinor: number
  annualRateBps: number
  balanceMinor: number
  startDate: string
  isClosed: boolean
  counterparty: string | null
  tenureMonths: number | null
  plannedEmiMinor: number | null
  nextDueDate: string | null
  payFromAccountId: string | null
  notes: string | null
  autoBill: boolean | null
  gstBps: number
  sanctionedMinor: number | null
  dailyInterest: boolean
  interestOnly: boolean
  disbursements: LoanDisbursement[]
  rateEvents: LoanEvent[]
}

export interface LoanPartTerms {
  sanctionedMinor: number | null
  dailyInterest: boolean
  interestOnly: boolean
}

export interface ScheduleRow {
  number: number
  date: string
  paymentMinor: number
  interestMinor: number
  principalMinor: number
  balanceMinor: number
}

export interface LoanSchedule {
  rows: ScheduleRow[]
  totalInterestMinor: number
  totalPaidMinor: number
  paysOff: boolean
  months: number
  payoffDate: string | null
}

export interface LoanTotals {
  owedMinor: number
  lentMinor: number
  monthlyEmiMinor: number
}

export interface RateChangeOption {
  emiMinor: number
  monthsLeft: number
  payoffDate: string | null
  totalInterestMinor: number
  possible: boolean
  problem: string | null
}

export interface RateChangePreview {
  oldRateBps: number
  newRateBps: number
  oldEmiMinor: number
  oldMonthsLeft: number
  oldInterestMinor: number
  keepEmi: RateChangeOption
  keepTenure: RateChangeOption
}

export type LoanMovementKind =
  | 'paid'
  | 'received'
  | 'lent'
  | 'repaid'
  | 'paidOff'
  | 'writtenOff'
  | 'closingAdjustment'
  | 'adjustment'

export interface LoanMovement {
  date: string
  kind: LoanMovementKind
  otherAccountId: string | null
  principalMinor: number
  interestMinor: number
  chargesMinor: number
  transactions: TransactionRow[]
}

export function loanKindLabel(kind: LoanKind): string {
  switch (kind) {
    case 'card_emi':
      return 'Credit card EMI'
    case 'borrowed':
      return 'Borrowed from someone'
    case 'lent':
      return 'Lent to someone'
    default:
      return 'Bank or finance loan'
  }
}

export function isLoanLiability(kind: LoanKind): boolean {
  return kind !== 'lent'
}

export function loanOutstandingMinor(loan: Pick<Loan, 'kind' | 'balanceMinor'>): number {
  const value = isLoanLiability(loan.kind) ? -loan.balanceMinor : loan.balanceMinor
  return value < 0 ? 0 : value
}

export function isLoanRepaid(loan: Pick<Loan, 'kind' | 'balanceMinor'>): boolean {
  return loanOutstandingMinor(loan) === 0
}

export function loanRepaidFraction(
  loan: Pick<Loan, 'kind' | 'balanceMinor' | 'principalMinor'>,
): number {
  const outstanding = loanOutstandingMinor(loan)
  if (loan.principalMinor <= 0) return outstanding === 0 ? 1 : 0
  const fraction = 1 - outstanding / loan.principalMinor
  if (fraction < 0) return 0
  if (fraction > 1) return 1
  return fraction
}

export function loanLeftToDrawMinor(loan: Pick<Loan, 'sanctionedMinor' | 'principalMinor'>): number {
  const left = (loan.sanctionedMinor ?? 0) - loan.principalMinor
  return left > 0 ? left : 0
}

export function loanSubtitle(loan: Pick<Loan, 'kind' | 'counterparty'>): string {
  const who = (loan.counterparty ?? '').trim()
  const label = loanKindLabel(loan.kind)
  return who ? `${label} · ${who}` : label
}

/** "8.50%" from basis points, matching `rateBpsLabel`. */
export function rateBpsLabel(bps: number): string {
  const whole = Math.trunc(bps / 100)
  const part = String(Math.abs(bps) % 100).padStart(2, '0')
  return `${whole}.${part}%`
}

export function loanRateLabel(annualRateBps: number): string {
  if (annualRateBps <= 0) return 'No interest'
  return rateBpsLabel(annualRateBps)
}

/**
 * Parses a typed yearly rate ("10.5", "8.75%") into basis points (1050, 875).
 * Exact port of `parseRateBps` in loan.dart.
 */
export function parseRateBps(input: string): number | null {
  const text = input.trim().replace(/%/g, '').trim()
  if (!text) return 0
  const match = /^(\d{1,3})(?:\.(\d{1,2}))?$/.exec(text)
  if (!match) return null
  const whole = Number.parseInt(match[1], 10)
  const fraction = Number.parseInt((match[2] ?? '').padEnd(2, '0'), 10)
  const bps = whole * 100 + fraction
  return bps > 10000 ? null : bps
}

/** Exact port of `durationLabel` in loan_math.dart. */
export function durationLabel(months: number): string {
  if (months <= 0) return '0 months'
  const years = Math.trunc(months / 12)
  const rest = months % 12
  const parts: string[] = []
  if (years > 0) parts.push(years === 1 ? '1 year' : `${years} years`)
  if (rest > 0) parts.push(rest === 1 ? '1 month' : `${rest} months`)
  return parts.join(' ')
}

export function daysInYear(year: number): number {
  const start = Date.UTC(year, 0, 1)
  const next = Date.UTC(year + 1, 0, 1)
  return Math.round((next - start) / 86_400_000)
}

/** Same day a month earlier, clamped to the month's last day. */
export function monthBeforeIso(isoDate: string, anchorDay?: number): string {
  return addMonthsClampedIso(isoDate, -1, anchorDay)
}

/** Interest for one month rounded half up, matching `monthlyInterestMinor`. */
export function monthlyInterestMinor(outstandingMinor: number, annualRateBps: number): number {
  if (outstandingMinor <= 0 || annualRateBps <= 0) return 0
  return Math.trunc((outstandingMinor * annualRateBps * 2 + 120000) / 240000)
}

/** Equal monthly instalment matching `emiMinor` in loan_math.dart. */
export function emiMinorFormula(
  principalMinor: number,
  annualRateBps: number,
  months: number,
): number {
  if (principalMinor <= 0 || months <= 0) return 0
  if (annualRateBps <= 0) return Math.trunc((principalMinor + months - 1) / months)
  const rate = annualRateBps / 120000
  const growth = Math.pow(1 + rate, months)
  return Math.round((principalMinor * rate * growth) / (growth - 1))
}

/**
 * Daily-balance interest from `fromIso` to `toIso`, matching `interestBetween` in loan_math.dart.
 */
export function interestBetween(params: {
  fromIso: string
  toIso: string
  owedMinor: number
  rateBps: number
  events?: LoanEvent[]
  wholeRupees?: boolean
}): number {
  const { fromIso, toIso, owedMinor, rateBps, events = [], wholeRupees = false } = params
  const later = events
    .filter((e) => daysBetweenIso(fromIso, e.date) > 0)
    .slice()
    .sort((a, b) => a.date.localeCompare(b.date))

  let owed = owedMinor - later.reduce((sum, e) => sum + e.addedMinor, 0)
  const firstRateEvent = later.find((e) => e.oldRateBps !== null)
  let rate = firstRateEvent?.oldRateBps ?? rateBps
  let day = fromIso
  let sum = 0

  const upTo = (end: string) => {
    const days = daysBetweenIso(day, end)
    if (days > 0 && owed > 0) sum += owed * rate * days
    day = end
  }

  for (const e of later) {
    if (daysBetweenIso(e.date, toIso) <= 0) break
    upTo(e.date)
    owed += e.addedMinor
    rate = e.newRateBps ?? rate
  }
  upTo(toIso)

  const toYear = parseIsoDateParts(toIso).year
  const parts = 10000 * daysInYear(toYear)
  if (!wholeRupees) return Math.trunc((sum * 2 + parts) / (parts * 2))
  return Math.trunc((sum * 2 + parts * 100) / (parts * 200)) * 100
}

export function loanNextInterestMinor(loan: Loan): number {
  const outstanding = loanOutstandingMinor(loan)
  const due = loan.nextDueDate
  if (!loan.dailyInterest || !due) {
    return monthlyInterestMinor(outstanding, loan.annualRateBps)
  }
  const before = monthBeforeIso(due)
  const fromIso = loan.startDate > before ? loan.startDate : before
  const events: LoanEvent[] = [
    ...loan.disbursements
      .filter((d) => d.date > loan.startDate)
      .map((d) => ({
        date: d.date,
        addedMinor: d.amountMinor,
        oldRateBps: null,
        newRateBps: null,
      })),
    ...loan.rateEvents,
  ]
  return interestBetween({
    fromIso,
    toIso: due,
    owedMinor: outstanding,
    rateBps: loan.annualRateBps,
    events,
    wholeRupees: loan.plannedEmiMinor === null || loan.plannedEmiMinor % 100 === 0,
  })
}

export function loanEffectiveEmiMinor(loan: Loan): number | null {
  return loan.interestOnly ? loanNextInterestMinor(loan) : loan.plannedEmiMinor
}

export function loanHasInstalments(loan: Loan): boolean {
  const emi = loanEffectiveEmiMinor(loan)
  return emi !== null && emi > 0
}

export function buildLoanSchedule(params: {
  outstandingMinor: number
  annualRateBps: number
  emiMinor: number
  firstDueIso: string
  extraMonthlyMinor?: number
  maxMonths?: number
  daily?: boolean
  firstInterestMinor?: number | null
}): LoanSchedule {
  const {
    outstandingMinor,
    annualRateBps,
    emiMinor,
    firstDueIso,
    extraMonthlyMinor = 0,
    maxMonths = MAX_LOAN_TENURE_MONTHS,
    daily = false,
    firstInterestMinor = null,
  } = params

  if (outstandingMinor <= 0) {
    return {
      rows: [],
      totalInterestMinor: 0,
      totalPaidMinor: 0,
      paysOff: true,
      months: 0,
      payoffDate: null,
    }
  }

  const payment = emiMinor + (extraMonthlyMinor < 0 ? 0 : extraMonthlyMinor)
  if (payment <= 0 || payment <= monthlyInterestMinor(outstandingMinor, annualRateBps)) {
    return {
      rows: [],
      totalInterestMinor: 0,
      totalPaidMinor: 0,
      paysOff: false,
      months: 0,
      payoffDate: null,
    }
  }

  const rows: ScheduleRow[] = []
  let balance = outstandingMinor
  let date = firstDueIso
  let before = monthBeforeIso(date)
  const anchor = parseIsoDateParts(firstDueIso).day
  let totalInterest = 0
  let totalPaid = 0

  while (balance > 0 && rows.length < maxMonths) {
    const interest =
      rows.length === 0 && firstInterestMinor !== null
        ? firstInterestMinor
        : daily
          ? interestBetween({
              fromIso: before,
              toIso: date,
              owedMinor: balance,
              rateBps: annualRateBps,
              wholeRupees: emiMinor % 100 === 0,
            })
          : monthlyInterestMinor(balance, annualRateBps)

    let pay = payment
    if (pay >= balance + interest) pay = balance + interest
    if (daily && balance + interest - pay <= Math.trunc(emiMinor / 50)) {
      pay = balance + interest
    }
    const principal = pay - interest
    balance -= principal
    totalInterest += interest
    totalPaid += pay
    rows.push({
      number: rows.length + 1,
      date,
      paymentMinor: pay,
      interestMinor: interest,
      principalMinor: principal,
      balanceMinor: balance,
    })
    before = date
    date = addMonthsClampedIso(date, 1, anchor)
  }

  const paysOff = balance <= 0
  return {
    rows,
    totalInterestMinor: totalInterest,
    totalPaidMinor: totalPaid,
    paysOff,
    months: rows.length,
    payoffDate: paysOff && rows.length > 0 ? rows[rows.length - 1].date : null,
  }
}

export function loanRemainingSchedule(loan: Loan, todayIso: string = todayIstIso()): LoanSchedule {
  const emi = loanEffectiveEmiMinor(loan)
  if (!emi || emi <= 0 || loan.interestOnly) {
    return {
      rows: [],
      totalInterestMinor: 0,
      totalPaidMinor: 0,
      paysOff: false,
      months: 0,
      payoffDate: null,
    }
  }
  const firstDueIso = loan.nextDueDate ?? todayIso
  return buildLoanSchedule({
    outstandingMinor: loanOutstandingMinor(loan),
    annualRateBps: loan.annualRateBps,
    emiMinor: emi,
    firstDueIso,
    daily: loan.dailyInterest,
    firstInterestMinor: loan.dailyInterest ? loanNextInterestMinor(loan) : null,
  })
}

export function prepaymentWhatIf(params: {
  outstandingMinor: number
  annualRateBps: number
  emiMinor: number
  firstDueIso: string
  lumpSumMinor?: number
  extraMonthlyMinor?: number
  daily?: boolean
}) {
  const before = buildLoanSchedule({
    outstandingMinor: params.outstandingMinor,
    annualRateBps: params.annualRateBps,
    emiMinor: params.emiMinor,
    firstDueIso: params.firstDueIso,
    daily: params.daily,
  })
  const lump = Math.max(0, params.lumpSumMinor ?? 0)
  const after = buildLoanSchedule({
    outstandingMinor: params.outstandingMinor - lump,
    annualRateBps: params.annualRateBps,
    emiMinor: params.emiMinor,
    firstDueIso: params.firstDueIso,
    extraMonthlyMinor: params.extraMonthlyMinor ?? 0,
    daily: params.daily,
  })
  return {
    before,
    after,
    interestSavedMinor:
      before.paysOff && after.paysOff ? before.totalInterestMinor - after.totalInterestMinor : 0,
    monthsSaved: before.paysOff && after.paysOff ? before.months - after.months : 0,
  }
}

export function splitLoanPayment(params: {
  paymentMinor: number
  outstandingMinor: number
  annualRateBps: number
  monthInterestMinor?: number | null
}): { interestMinor: number; principalMinor: number } {
  const interest =
    params.monthInterestMinor ??
    monthlyInterestMinor(params.outstandingMinor, params.annualRateBps)
  const interestPart = params.paymentMinor < interest ? params.paymentMinor : interest
  let principal = params.paymentMinor - interestPart
  if (principal > params.outstandingMinor) principal = params.outstandingMinor
  return { interestMinor: interestPart, principalMinor: principal }
}

export function loanDueLabel(loan: Loan, todayIso: string = todayIstIso()): string | null {
  if (!loan.nextDueDate || loan.isClosed || isLoanRepaid(loan)) return null
  const days = daysBetweenIso(todayIso, loan.nextDueDate)
  if (days === 0) return 'Due today'
  if (days === 1) return 'Due tomorrow'
  if (days > 1) return `Due in ${days} days`
  return days === -1 ? 'Overdue by 1 day' : `Overdue by ${-days} days`
}

export function summariseLoans(loans: Loan[]): LoanTotals {
  let owedMinor = 0
  let lentMinor = 0
  let monthlyEmiMinor = 0
  for (const loan of loans) {
    if (loan.isClosed) continue
    const outstanding = loanOutstandingMinor(loan)
    if (isLoanLiability(loan.kind)) {
      owedMinor += outstanding
      const emi = loanEffectiveEmiMinor(loan)
      if (outstanding > 0 && emi !== null && emi > 0) monthlyEmiMinor += emi
    } else {
      lentMinor += outstanding
    }
  }
  return { owedMinor, lentMinor, monthlyEmiMinor }
}

export function previewRateChange(
  loan: Loan,
  newRateBps: number,
  todayIso: string = todayIstIso(),
): RateChangePreview | null {
  const emi = loanEffectiveEmiMinor(loan)
  const outstanding = loanOutstandingMinor(loan)
  if (!emi || emi <= 0 || loan.interestOnly || outstanding <= 0) return null

  const firstDueIso = loan.nextDueDate ?? todayIso
  const current = loanRemainingSchedule(loan, todayIso)
  const oldMonths = current.paysOff ? current.months : 0

  const sameEmi = buildLoanSchedule({
    outstandingMinor: outstanding,
    annualRateBps: newRateBps,
    emiMinor: emi,
    firstDueIso,
    daily: loan.dailyInterest,
  })
  let keepEmi: RateChangeOption = sameEmi.paysOff
    ? {
        emiMinor: emi,
        monthsLeft: sameEmi.months,
        payoffDate: sameEmi.payoffDate,
        totalInterestMinor: sameEmi.totalInterestMinor,
        possible: true,
        problem: null,
      }
    : {
        emiMinor: 0,
        monthsLeft: 0,
        payoffDate: null,
        totalInterestMinor: 0,
        possible: false,
        problem:
          emi <= monthlyInterestMinor(outstanding, newRateBps)
            ? 'The current EMI would not cover the interest at this rate, so the loan would never end.'
            : 'Keeping this EMI would stretch the loan past 50 years.',
      }

  let keepTenure: RateChangeOption
  if (oldMonths <= 0) {
    keepTenure = {
      emiMinor: 0,
      monthsLeft: 0,
      payoffDate: null,
      totalInterestMinor: 0,
      possible: false,
      problem: 'There is no end date to keep yet.',
    }
  } else {
    const newEmi = emiMinorFormula(outstanding, newRateBps, oldMonths)
    const schedule = buildLoanSchedule({
      outstandingMinor: outstanding,
      annualRateBps: newRateBps,
      emiMinor: newEmi,
      firstDueIso,
      daily: loan.dailyInterest,
    })
    keepTenure = {
      emiMinor: newEmi,
      monthsLeft: schedule.months,
      payoffDate: schedule.payoffDate,
      totalInterestMinor: schedule.totalInterestMinor,
      possible: schedule.paysOff,
      problem: schedule.paysOff ? null : 'Could not compute a valid payoff schedule.',
    }
  }

  if (keepEmi.possible) {
    const total = loan.tenureMonths
    const projectedTenure =
      total === null
        ? keepEmi.monthsLeft
        : Math.max(0, Math.min(total, total - oldMonths)) + keepEmi.monthsLeft
    if (projectedTenure > MAX_LOAN_TENURE_MONTHS) {
      keepEmi = {
        emiMinor: 0,
        monthsLeft: 0,
        payoffDate: null,
        totalInterestMinor: 0,
        possible: false,
        problem: 'Keeping this EMI would stretch the loan past 50 years.',
      }
    }
  }

  return {
    oldRateBps: loan.annualRateBps,
    newRateBps,
    oldEmiMinor: emi,
    oldMonthsLeft: oldMonths,
    oldInterestMinor: current.paysOff ? current.totalInterestMinor : 0,
    keepEmi,
    keepTenure,
  }
}

export function tenureWhenKeepingEmi(preview: RateChangePreview, loan: Loan): number {
  const total = loan.tenureMonths
  if (total === null) return preview.keepEmi.monthsLeft
  const paid = Math.max(0, Math.min(total, total - preview.oldMonthsLeft))
  return paid + preview.keepEmi.monthsLeft
}

export function loanInterestDescription(loan: Pick<Loan, 'name'>): string {
  return `Interest: ${loan.name}`
}
export function loanGstDescription(loan: Pick<Loan, 'name'>): string {
  return `GST on interest: ${loan.name}`
}
export function loanChargesDescription(loan: Pick<Loan, 'name'>): string {
  return `Closing charges: ${loan.name}`
}
export function loanPaidOffDescription(loan: Pick<Loan, 'name'>): string {
  return `Paid off: ${loan.name}`
}
export function loanSettledDescription(loan: Pick<Loan, 'name'>): string {
  return `Settled: ${loan.name}`
}
export function loanWrittenOffDescription(loan: Pick<Loan, 'name'>): string {
  return `Written off: ${loan.name}`
}
export function loanClosingAdjustmentDescription(loan: Pick<Loan, 'name'>): string {
  return `Closing adjustment: ${loan.name}`
}

export function loanMovementLabel(kind: LoanMovementKind, loan: Loan): string {
  switch (kind) {
    case 'paid':
      if (loan.autoBill !== null) return 'EMI billed on card'
      return loanHasInstalments(loan) ? 'EMI paid' : 'Paid back'
    case 'received':
      return loan.kind === 'borrowed' ? 'Money borrowed' : 'Loan received'
    case 'lent':
      return 'Money lent'
    case 'repaid':
      return 'Repayment received'
    case 'paidOff':
      return 'Paid off'
    case 'writtenOff':
      return 'Written off'
    case 'closingAdjustment':
      return 'Settled for less'
    default:
      return 'Adjustment'
  }
}

/** Exact port of `loanHistory()` in loan_history.dart. */
export function buildLoanHistory(loan: Loan, rows: TransactionRow[]): LoanMovement[] {
  const reversed = new Set<string>()
  for (const row of rows) {
    if (row.reversal_of_id) reversed.add(row.reversal_of_id)
  }
  const live = rows.filter((row) => !row.reversal_of_id && !reversed.has(row.id))
  const seen = new Set<string>()
  const byKey = new Map<string, LoanMovement>()
  const interestRows: TransactionRow[] = []
  const liability = isLoanLiability(loan.kind)

  const getLine = (date: string, kind: LoanMovementKind, other: string | null): LoanMovement => {
    const key = `${date}|${kind}|${other ?? ''}`
    let existing = byKey.get(key)
    if (!existing) {
      existing = {
        date,
        kind,
        otherAccountId: other,
        principalMinor: 0,
        interestMinor: 0,
        chargesMinor: 0,
        transactions: [],
      }
      byKey.set(key, existing)
    }
    return existing
  }

  for (const row of live) {
    if (seen.has(row.id)) continue
    seen.add(row.id)
    const date = row.transaction_date.slice(0, 10)
    const from = row.account_id
    const to = row.transfer_account_id
    const onLoan = from === loan.accountId || to === loan.accountId
    const desc = row.description ?? ''

    if (!onLoan) {
      if (
        desc === loanInterestDescription(loan) ||
        desc === loanGstDescription(loan) ||
        desc === loanChargesDescription(loan) ||
        desc === loanClosingAdjustmentDescription(loan)
      ) {
        interestRows.push(row)
      }
      continue
    }

    let kind: LoanMovementKind
    let other: string | null
    if (
      row.transaction_type === 'transfer' &&
      to === loan.accountId &&
      liability &&
      desc === loanPaidOffDescription(loan)
    ) {
      kind = 'paidOff'
      other = from
    } else if (from === loan.accountId && desc === loanClosingAdjustmentDescription(loan)) {
      kind = 'closingAdjustment'
      other = null
    } else if (
      row.transaction_type === 'expense' &&
      from === loan.accountId &&
      desc === loanWrittenOffDescription(loan)
    ) {
      kind = 'writtenOff'
      other = null
    } else if (row.transaction_type === 'transfer' && to === loan.accountId) {
      kind = liability ? 'paid' : 'lent'
      other = from
    } else if (row.transaction_type === 'transfer' && from === loan.accountId) {
      kind = liability ? 'received' : 'repaid'
      other = to
    } else {
      kind = 'adjustment'
      other = null
    }

    const movement = getLine(date, kind, other)
    movement.principalMinor += Number(row.amount_minor)
    movement.transactions.push(row)
  }

  for (const row of interestRows) {
    const date = row.transaction_date.slice(0, 10)
    const other = row.account_id
    const payOffKey = `${date}|paidOff|${other}`
    const kind: LoanMovementKind = byKey.has(payOffKey)
      ? 'paidOff'
      : liability
        ? 'paid'
        : 'repaid'
    const movement = getLine(date, kind, other)
    const desc = row.description ?? ''
    if (
      desc === loanChargesDescription(loan) ||
      desc === loanGstDescription(loan) ||
      desc === loanClosingAdjustmentDescription(loan)
    ) {
      movement.chargesMinor += Number(row.amount_minor)
    } else {
      movement.interestMinor += Number(row.amount_minor)
    }
    movement.transactions.push(row)
  }

  return Array.from(byKey.values()).sort((a, b) => b.date.localeCompare(a.date))
}

export function combineLoans(
  accounts: AccountBalanceRow[],
  details: LoanDetailsRow[],
  disbursements: Pick<LoanDisbursementRow, 'id' | 'account_id' | 'paid_on' | 'amount_minor' | 'before_app'>[],
  rateEvents: Pick<LoanRateChangeRow, 'account_id' | 'effective_date' | 'old_rate_bps' | 'new_rate_bps'>[],
): Loan[] {
  const byId = new Map<string, AccountBalanceRow>()
  for (const account of accounts) byId.set(account.id, account)

  const disbByAccount = new Map<string, LoanDisbursement[]>()
  for (const d of disbursements) {
    const list = disbByAccount.get(d.account_id) ?? []
    list.push({
      id: d.id,
      date: d.paid_on,
      amountMinor: Number(d.amount_minor),
      beforeApp: d.before_app,
    })
    disbByAccount.set(d.account_id, list)
  }

  const rateByAccount = new Map<string, LoanEvent[]>()
  for (const r of rateEvents) {
    const list = rateByAccount.get(r.account_id) ?? []
    list.push({
      date: r.effective_date,
      addedMinor: 0,
      oldRateBps: Number(r.old_rate_bps),
      newRateBps: Number(r.new_rate_bps),
    })
    rateByAccount.set(r.account_id, list)
  }

  const result: Loan[] = []
  for (const row of details) {
    const account = byId.get(row.account_id)
    if (!account) continue
    result.push({
      accountId: account.id,
      householdId: account.household_id,
      name: account.name,
      currencyCode: account.currency_code,
      kind: row.kind,
      principalMinor: Number(row.principal_minor),
      annualRateBps: Number(row.annual_rate_bps),
      balanceMinor: Number(account.current_balance_minor),
      startDate: row.start_date,
      isClosed: row.status === 'closed',
      counterparty: row.counterparty,
      tenureMonths: row.tenure_months,
      plannedEmiMinor: row.emi_minor === null ? null : Number(row.emi_minor),
      nextDueDate: row.next_due_date,
      payFromAccountId: row.pay_from_account_id,
      notes: row.notes,
      autoBill: row.emi_auto_bill,
      gstBps: Number(row.emi_gst_bps ?? 0),
      sanctionedMinor: row.sanctioned_minor === null ? null : Number(row.sanctioned_minor),
      dailyInterest: row.daily_interest,
      interestOnly: row.interest_only,
      disbursements: disbByAccount.get(row.account_id) ?? [],
      rateEvents: rateByAccount.get(row.account_id) ?? [],
    })
  }
  return result
}

/** Exact port of `LoanService.describeError`. */
export function describeLoanError(error: unknown): string {
  const message =
    typeof error === 'object' && error !== null && 'message' in error
      ? String((error as { message: unknown }).message)
      : String(error)
  const details =
    typeof error === 'object' && error !== null && 'details' in error && (error as { details: unknown }).details
      ? String((error as { details: unknown }).details)
      : ''
  const code =
    typeof error === 'object' && error !== null && 'code' in error && (error as { code: unknown }).code
      ? String((error as { code: unknown }).code)
      : ''
  const lower = `${message} ${details} ${code}`.toLowerCase()

  if (
    lower.includes('create_part_loan') ||
    lower.includes('loan_disbursement') ||
    lower.includes('sanctioned_minor')
  ) {
    return lower.includes('loan_details_sanctioned_check')
      ? 'The sanctioned amount cannot be less than what is disbursed.'
      : 'Loans paid out in parts are not set up on this database yet. Migration 20270105000100 needs to be applied first.'
  }
  if (lower.includes('record_loan_rate_change') || lower.includes('loan_rate_changes')) {
    return 'Rate changes are not set up on this database yet. Migration 20261223000200 needs to be applied first.'
  }
  if (lower.includes('not enough money') || lower.includes('over the credit limit')) {
    return message
  }
  if (
    lower.includes('pgrst202') ||
    lower.includes('pgrst205') ||
    lower.includes('schema cache') ||
    (lower.includes('relation') && lower.includes('does not exist')) ||
    lower.includes('could not find the') ||
    lower.includes('accounts_account_type_check')
  ) {
    return 'Loans are not set up on this database yet. The latest migration needs to be applied first.'
  }
  if (lower.includes('row-level security') || lower.includes('permission denied')) {
    return 'You do not have permission to do that. In a family workspace, only owners and admins can add loans.'
  }
  if (lower.includes('transfers must')) {
    return 'That account cannot be used here. Pick an account from the same workspace.'
  }
  return message
}

export interface WorkspaceLoansPayload {
  details: LoanDetailsRow[]
  disbursements: Pick<LoanDisbursementRow, 'id' | 'account_id' | 'paid_on' | 'amount_minor' | 'before_app'>[]
  rateEvents: Pick<LoanRateChangeRow, 'account_id' | 'effective_date' | 'old_rate_bps' | 'new_rate_bps'>[]
}

export function useWorkspaceLoans(workspaceId: string | undefined) {
  return useQuery<WorkspaceLoansPayload>({
    queryKey: workspaceQueryKeys.loans(workspaceId ?? ''),
    enabled: Boolean(supabase && workspaceId),
    queryFn: async () => {
      if (!supabase || !workspaceId) {
        return { details: [], disbursements: [], rateEvents: [] }
      }
      const { data: detailsData, error } = await supabase
        .from('loan_details')
        .select('*')
        .eq('household_id', workspaceId)
        .order('created_at', { ascending: true })
      if (error) throw error
      const details = detailsData ?? []

      const needsStory = details.some((d) => d.daily_interest || d.sanctioned_minor !== null)
      if (!needsStory) {
        return { details, disbursements: [], rateEvents: [] }
      }

      const [disbRes, rateRes] = await Promise.all([
        supabase
          .from('loan_disbursements')
          .select('id, account_id, paid_on, amount_minor, before_app')
          .eq('household_id', workspaceId)
          .order('paid_on', { ascending: true }),
        supabase
          .from('loan_rate_changes')
          .select('account_id, effective_date, old_rate_bps, new_rate_bps')
          .eq('household_id', workspaceId)
          .order('effective_date', { ascending: true })
          .order('created_at', { ascending: true }),
      ])
      if (disbRes.error) throw disbRes.error
      if (rateRes.error) throw rateRes.error

      return {
        details,
        disbursements: disbRes.data ?? [],
        rateEvents: rateRes.data ?? [],
      }
    },
  })
}

async function ensureCategoryBestEffort(
  householdId: string,
  userId: string,
  name: string,
  kind: CategoryKind,
  groupName: string,
): Promise<void> {
  if (!supabase) return
  try {
    await supabase.from('categories').insert({
      household_id: householdId,
      name,
      kind,
      group_name: groupName,
      created_by: userId,
    })
  } catch {
    // Category already exists or categories table not installed; plain name still works.
  }
}

export async function createLoan(params: {
  householdId: string
  name: string
  kind: LoanKind
  currency: string
  outstandingMinor: number
  principalMinor: number
  annualRateBps: number
  tenureMonths: number | null
  emiMinor: number | null
  startDate: string
  nextDueDate: string | null
  payFromAccountId: string | null
  counterparty: string | null
  notes: string | null
}): Promise<string> {
  if (!supabase) throw new Error('Supabase is not configured.')
  const { data, error } = await supabase.rpc('create_loan', {
    p_household_id: params.householdId,
    p_name: params.name,
    p_kind: params.kind,
    p_currency: params.currency,
    p_outstanding_minor: params.outstandingMinor,
    p_principal_minor: params.principalMinor,
    p_annual_rate_bps: params.annualRateBps,
    p_tenure_months: params.tenureMonths,
    p_emi_minor: params.emiMinor,
    p_start_date: params.startDate,
    p_next_due_date: params.nextDueDate,
    p_pay_from_account_id: params.payFromAccountId,
    p_counterparty: params.counterparty,
    p_notes: params.notes,
  })
  if (error) throw error
  return data
}

export async function createPartLoan(params: {
  householdId: string
  name: string
  currency: string
  outstandingMinor: number
  principalMinor: number
  sanctionedMinor: number | null
  annualRateBps: number
  tenureMonths: number | null
  emiMinor: number | null
  startDate: string
  nextDueDate: string | null
  payFromAccountId: string | null
  counterparty: string | null
  notes: string | null
  dailyInterest: boolean
  interestOnly: boolean
  payouts: { date: string; amount: number }[]
  rates: { date: string; rate: number }[]
}): Promise<string> {
  if (!supabase) throw new Error('Supabase is not configured.')
  const { data, error } = await supabase.rpc('create_part_loan', {
    p_household_id: params.householdId,
    p_name: params.name,
    p_currency: params.currency,
    p_outstanding_minor: params.outstandingMinor,
    p_principal_minor: params.principalMinor,
    p_sanctioned_minor: params.sanctionedMinor,
    p_annual_rate_bps: params.annualRateBps,
    p_tenure_months: params.tenureMonths,
    p_emi_minor: params.emiMinor,
    p_start_date: params.startDate,
    p_next_due_date: params.nextDueDate,
    p_pay_from_account_id: params.payFromAccountId,
    p_counterparty: params.counterparty,
    p_notes: params.notes,
    p_daily_interest: params.dailyInterest,
    p_interest_only: params.interestOnly,
    p_payouts: params.payouts,
    p_rates: params.rates,
  })
  if (error) throw error
  return data
}

export async function recordLoanStart(params: {
  householdId: string
  createdBy: string
  accountId: string
  name: string
  kind: LoanKind
  currencyCode: string
  principalMinor: number
  otherAccountId: string
  date: string
}): Promise<void> {
  if (!supabase) throw new Error('Supabase is not configured.')
  const liability = isLoanLiability(params.kind)
  const { error } = await supabase.from('transactions').insert({
    household_id: params.householdId,
    transaction_type: 'transfer',
    account_id: liability ? params.accountId : params.otherAccountId,
    transfer_account_id: liability ? params.otherAccountId : params.accountId,
    amount_minor: params.principalMinor,
    currency_code: params.currencyCode,
    category_name: 'Transfer',
    description: liability
      ? params.kind === 'card_emi'
        ? `Converted to EMI: ${params.name}`
        : `Loan received: ${params.name}`
      : `Lent: ${params.name}`,
    transaction_date: params.date,
    created_by: params.createdBy,
  })
  if (error) throw error
}

export async function recordLoanPayment(params: {
  loan: Loan
  createdBy: string
  otherAccountId: string
  date: string
  principalMinor: number
  interestMinor: number
  newNextDue: string | null
}): Promise<void> {
  if (!supabase) throw new Error('Supabase is not configured.')
  const { loan } = params
  const liability = isLoanLiability(loan.kind)
  const label = liability ? 'Payment' : 'Repayment received'
  const rows: Database['public']['Tables']['transactions']['Insert'][] = []

  if (params.principalMinor > 0) {
    rows.push({
      household_id: loan.householdId,
      transaction_type: 'transfer',
      account_id: liability ? params.otherAccountId : loan.accountId,
      transfer_account_id: liability ? loan.accountId : params.otherAccountId,
      amount_minor: params.principalMinor,
      currency_code: loan.currencyCode,
      category_name: 'Transfer',
      description: `${label}: ${loan.name}`,
      transaction_date: params.date,
      created_by: params.createdBy,
    })
  }

  if (params.interestMinor > 0) {
    const category = liability ? INTEREST_EXPENSE_CATEGORY : INTEREST_INCOME_CATEGORY
    if (liability) {
      await ensureCategoryBestEffort(loan.householdId, params.createdBy, category, 'expense', 'Loans & EMIs')
    }
    rows.push({
      household_id: loan.householdId,
      transaction_type: liability ? 'expense' : 'income',
      account_id: params.otherAccountId,
      transfer_account_id: null,
      amount_minor: params.interestMinor,
      currency_code: loan.currencyCode,
      category_name: category,
      description: `Interest: ${loan.name}`,
      transaction_date: params.date,
      created_by: params.createdBy,
    })
  }

  if (rows.length === 0) return
  const { error } = await supabase.from('transactions').insert(rows)
  if (error) throw error

  const repaid = params.principalMinor >= loanOutstandingMinor(loan)
  const changes: Database['public']['Tables']['loan_details']['Update'] = {}
  if (params.newNextDue && !repaid) changes.next_due_date = params.newNextDue
  if (repaid) changes.status = 'closed'

  if (Object.keys(changes).length > 0) {
    const { error: updateErr } = await supabase
      .from('loan_details')
      .update(changes)
      .eq('account_id', loan.accountId)
    if (updateErr) throw updateErr
  }
}

export async function addLoanDisbursement(params: {
  accountId: string
  paidOn: string
  amountMinor: number
  intoAccountId: string | null
  newEmiMinor: number | null
}): Promise<string> {
  if (!supabase) throw new Error('Supabase is not configured.')
  const { data, error } = await supabase.rpc('add_loan_disbursement', {
    p_account_id: params.accountId,
    p_paid_on: params.paidOn,
    p_amount_minor: params.amountMinor,
    p_into_account_id: params.intoAccountId,
    p_new_emi_minor: params.newEmiMinor,
  })
  if (error) throw error
  return data
}

export async function removeLoanDisbursement(disbursementId: string): Promise<void> {
  if (!supabase) throw new Error('Supabase is not configured.')
  const { error } = await supabase.rpc('remove_loan_disbursement', {
    p_disbursement_id: disbursementId,
  })
  if (error) throw error
}

export async function startFullEmi(params: {
  accountId: string
  emiMinor: number
  months: number
  firstDue: string
}): Promise<void> {
  if (!supabase) throw new Error('Supabase is not configured.')
  const { error } = await supabase
    .from('loan_details')
    .update({
      interest_only: false,
      emi_minor: params.emiMinor,
      tenure_months: params.months,
      next_due_date: params.firstDue,
    })
    .eq('account_id', params.accountId)
  if (error) throw error
}

export async function payOffLoan(params: {
  loan: Loan
  createdBy: string
  fromAccountId: string
  date: string
  amountMinor: number
  interestMinor: number
  chargesMinor: number
}): Promise<void> {
  if (!supabase) throw new Error('Supabase is not configured.')
  const { loan } = params
  const outstanding = loanOutstandingMinor(loan)
  const rows: Database['public']['Tables']['transactions']['Insert'][] = []

  if (params.amountMinor > 0) {
    rows.push({
      household_id: loan.householdId,
      transaction_type: 'transfer',
      account_id: params.fromAccountId,
      transfer_account_id: loan.accountId,
      amount_minor: Math.min(params.amountMinor, outstanding),
      currency_code: loan.currencyCode,
      category_name: 'Transfer',
      description: loanPaidOffDescription(loan),
      transaction_date: params.date,
      created_by: params.createdBy,
    })
  }
  if (params.amountMinor > outstanding) {
    await ensureCategoryBestEffort(loan.householdId, params.createdBy, CHARGES_CATEGORY, 'expense', 'Loans & EMIs')
    rows.push({
      household_id: loan.householdId,
      transaction_type: 'expense',
      account_id: params.fromAccountId,
      transfer_account_id: null,
      amount_minor: params.amountMinor - outstanding,
      currency_code: loan.currencyCode,
      category_name: CHARGES_CATEGORY,
      description: loanClosingAdjustmentDescription(loan),
      transaction_date: params.date,
      created_by: params.createdBy,
    })
  }
  if (params.amountMinor < outstanding) {
    await ensureCategoryBestEffort(loan.householdId, params.createdBy, ADJUSTMENT_CATEGORY, 'income', 'Other income')
    rows.push({
      household_id: loan.householdId,
      transaction_type: 'income',
      account_id: loan.accountId,
      transfer_account_id: null,
      amount_minor: outstanding - params.amountMinor,
      currency_code: loan.currencyCode,
      category_name: ADJUSTMENT_CATEGORY,
      description: loanClosingAdjustmentDescription(loan),
      transaction_date: params.date,
      created_by: params.createdBy,
    })
  }
  if (params.interestMinor > 0) {
    await ensureCategoryBestEffort(loan.householdId, params.createdBy, INTEREST_EXPENSE_CATEGORY, 'expense', 'Loans & EMIs')
    rows.push({
      household_id: loan.householdId,
      transaction_type: 'expense',
      account_id: params.fromAccountId,
      transfer_account_id: null,
      amount_minor: params.interestMinor,
      currency_code: loan.currencyCode,
      category_name: INTEREST_EXPENSE_CATEGORY,
      description: loanInterestDescription(loan),
      transaction_date: params.date,
      created_by: params.createdBy,
    })
  }
  if (params.chargesMinor > 0) {
    await ensureCategoryBestEffort(loan.householdId, params.createdBy, CHARGES_CATEGORY, 'expense', 'Loans & EMIs')
    rows.push({
      household_id: loan.householdId,
      transaction_type: 'expense',
      account_id: params.fromAccountId,
      transfer_account_id: null,
      amount_minor: params.chargesMinor,
      currency_code: loan.currencyCode,
      category_name: CHARGES_CATEGORY,
      description: loanChargesDescription(loan),
      transaction_date: params.date,
      created_by: params.createdBy,
    })
  }

  if (rows.length > 0) {
    const { error } = await supabase.from('transactions').insert(rows)
    if (error) throw error
  }
  await setLoanClosed(loan.accountId, true)
}

export async function settleLentLoan(params: {
  loan: Loan
  createdBy: string
  date: string
  intoAccountId: string | null
  writeOff: boolean
}): Promise<void> {
  if (!supabase) throw new Error('Supabase is not configured.')
  const { loan } = params
  const outstanding = loanOutstandingMinor(loan)
  if (outstanding > 0) {
    if (params.writeOff) {
      await ensureCategoryBestEffort(loan.householdId, params.createdBy, WRITTEN_OFF_CATEGORY, 'expense', 'Loans & EMIs')
      const { error } = await supabase.from('transactions').insert({
        household_id: loan.householdId,
        transaction_type: 'expense',
        account_id: loan.accountId,
        transfer_account_id: null,
        amount_minor: outstanding,
        currency_code: loan.currencyCode,
        category_name: WRITTEN_OFF_CATEGORY,
        description: loanWrittenOffDescription(loan),
        transaction_date: params.date,
        created_by: params.createdBy,
      })
      if (error) throw error
    } else if (params.intoAccountId) {
      const { error } = await supabase.from('transactions').insert({
        household_id: loan.householdId,
        transaction_type: 'transfer',
        account_id: loan.accountId,
        transfer_account_id: params.intoAccountId,
        amount_minor: outstanding,
        currency_code: loan.currencyCode,
        category_name: 'Transfer',
        description: loanSettledDescription(loan),
        transaction_date: params.date,
        created_by: params.createdBy,
      })
      if (error) throw error
    }
  }
  await setLoanClosed(loan.accountId, true)
}

export async function prepayLoan(params: {
  loan: Loan
  createdBy: string
  fromAccountId: string
  date: string
  amountMinor: number
  chargesMinor: number
  newEmiMinor: number | null
}): Promise<void> {
  if (!supabase) throw new Error('Supabase is not configured.')
  const { loan } = params
  if (params.chargesMinor > 0) {
    await ensureCategoryBestEffort(loan.householdId, params.createdBy, CHARGES_CATEGORY, 'expense', 'Loans & EMIs')
  }
  const rows: Database['public']['Tables']['transactions']['Insert'][] = [
    {
      household_id: loan.householdId,
      transaction_type: 'transfer',
      account_id: params.fromAccountId,
      transfer_account_id: loan.accountId,
      amount_minor: params.amountMinor,
      currency_code: loan.currencyCode,
      category_name: 'Transfer',
      description: `Extra payment: ${loan.name}`,
      transaction_date: params.date,
      created_by: params.createdBy,
    },
  ]
  if (params.chargesMinor > 0) {
    rows.push({
      household_id: loan.householdId,
      transaction_type: 'expense',
      account_id: params.fromAccountId,
      transfer_account_id: null,
      amount_minor: params.chargesMinor,
      currency_code: loan.currencyCode,
      category_name: CHARGES_CATEGORY,
      description: `Prepayment charges: ${loan.name}`,
      transaction_date: params.date,
      created_by: params.createdBy,
    })
  }
  const { error } = await supabase.from('transactions').insert(rows)
  if (error) throw error

  if (params.newEmiMinor !== null && params.newEmiMinor > 0) {
    const { error: updateErr } = await supabase
      .from('loan_details')
      .update({ emi_minor: params.newEmiMinor })
      .eq('account_id', loan.accountId)
    if (updateErr) throw updateErr
  }
}

export async function updateLoanTerms(params: {
  accountId: string
  annualRateBps: number
  tenureMonths: number | null
  emiMinor: number | null
  nextDueDate: string | null
  counterparty: string | null
  notes: string | null
  parts?: LoanPartTerms | null
}): Promise<void> {
  if (!supabase) throw new Error('Supabase is not configured.')
  const updatePayload: Database['public']['Tables']['loan_details']['Update'] = {
    annual_rate_bps: params.annualRateBps,
    tenure_months: params.tenureMonths,
    emi_minor: params.emiMinor,
    next_due_date: params.nextDueDate,
    counterparty: params.counterparty,
    notes: params.notes,
    ...(params.parts
      ? {
          sanctioned_minor: params.parts.sanctionedMinor,
          daily_interest: params.parts.dailyInterest,
          interest_only: params.parts.interestOnly,
        }
      : {}),
  }
  const { error } = await supabase
    .from('loan_details')
    .update(updatePayload)
    .eq('account_id', params.accountId)
  if (error) throw error
}

export async function setLoanClosed(accountId: string, closed: boolean): Promise<void> {
  if (!supabase) throw new Error('Supabase is not configured.')
  const { error } = await supabase
    .from('loan_details')
    .update({ status: closed ? 'closed' : 'active' })
    .eq('account_id', accountId)
  if (error) throw error
}

export async function recordLoanRateChange(params: {
  accountId: string
  effectiveDate: string
  newRateBps: number
  kept: LoanRateChangeKept
  newEmiMinor: number | null
  newTenureMonths: number | null
}): Promise<string> {
  if (!supabase) throw new Error('Supabase is not configured.')
  const { data, error } = await supabase.rpc('record_loan_rate_change', {
    p_account_id: params.accountId,
    p_effective_date: params.effectiveDate,
    p_new_rate_bps: params.newRateBps,
    p_kept: params.kept,
    p_new_emi_minor: params.kept === 'emi' ? null : params.newEmiMinor,
    p_new_tenure_months: params.kept === 'emi' ? params.newTenureMonths : null,
  })
  if (error) throw error
  return data
}

export async function fetchLoanTransactions(loan: Loan): Promise<TransactionRow[]> {
  if (!supabase) return []
  const cols =
    'id, household_id, transaction_type, account_id, transfer_account_id, amount_minor, currency_code, category_name, description, transaction_date, created_by, created_at, reversal_of_id, reversal_reason'
  const [onAccount, named] = await Promise.all([
    supabase
      .from('transactions')
      .select(cols)
      .eq('household_id', loan.householdId)
      .or(`account_id.eq.${loan.accountId},transfer_account_id.eq.${loan.accountId}`)
      .order('transaction_date', { ascending: false })
      .limit(600),
    supabase
      .from('transactions')
      .select(cols)
      .eq('household_id', loan.householdId)
      .in('description', [
        loanInterestDescription(loan),
        loanGstDescription(loan),
        loanChargesDescription(loan),
        loanClosingAdjustmentDescription(loan),
      ])
      .order('transaction_date', { ascending: false })
      .limit(600),
  ])
  if (onAccount.error) throw onAccount.error
  if (named.error) throw named.error

  const rows = new Map<string, TransactionRow>()
  for (const row of [...(onAccount.data ?? []), ...(named.data ?? [])]) {
    rows.set(row.id, row)
  }
  const ids = Array.from(rows.keys())
  for (let start = 0; start < ids.length; start += 100) {
    const chunk = ids.slice(start, start + 100)
    const { data: reversals } = await supabase
      .from('transactions')
      .select(cols)
      .in('reversal_of_id', chunk)
    for (const row of reversals ?? []) rows.set(row.id, row)
  }
  return Array.from(rows.values())
}

export async function fetchLoanRateChanges(accountId: string): Promise<LoanRateChangeRow[]> {
  if (!supabase) return []
  const { data, error } = await supabase
    .from('loan_rate_changes')
    .select('*')
    .eq('account_id', accountId)
    .order('effective_date', { ascending: false })
    .order('created_at', { ascending: false })
  if (error) return []
  return data ?? []
}

export async function fetchCardEmiMonths(accountId: string): Promise<CardEmiMonthRow[]> {
  if (!supabase) return []
  const { data, error } = await supabase
    .from('card_emi_months')
    .select('*')
    .eq('account_id', accountId)
    .order('number', { ascending: true })
  if (error) return []
  return data ?? []
}

export async function billDueCardEmis(householdId: string): Promise<number> {
  if (!supabase) return 0
  try {
    const { data, error } = await supabase.rpc('bill_due_card_emis', {
      p_household_id: householdId,
    })
    if (error) return 0
    return typeof data === 'number' ? data : 0
  } catch {
    return 0
  }
}

export async function setCardEmiMonth(params: {
  accountId: string
  number: number
  principalMinor: number
  interestMinor: number
  gstMinor: number
}): Promise<void> {
  if (!supabase) throw new Error('Supabase is not configured.')
  const { error } = await supabase.rpc('set_card_emi_month', {
    p_account_id: params.accountId,
    p_number: params.number,
    p_principal_minor: params.principalMinor,
    p_interest_minor: params.interestMinor,
    p_gst_minor: params.gstMinor,
  })
  if (error) throw error
}

export async function setCardEmiGst(accountId: string, gstBps: number): Promise<void> {
  if (!supabase) throw new Error('Supabase is not configured.')
  const { error } = await supabase.rpc('set_card_emi_gst', {
    p_account_id: accountId,
    p_gst_bps: gstBps,
  })
  if (error) throw error
}
