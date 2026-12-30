import type { BudgetGroup } from './database.types'
import { addMonthsClampedIso, parseIsoDateParts } from './dateUtils'

/**
 * Pure budget calculations ported unchanged from:
 * - frontend/app/lib/models/budget_insights.dart
 * - frontend/app/lib/models/budget_view.dart
 */

export const BUDGET_GROUPS: readonly BudgetGroup[] = ['fixed', 'flexible', 'occasional']

export function budgetGroupOf(value: string | null | undefined): BudgetGroup {
  if (value === 'fixed') return 'fixed'
  if (value === 'occasional') return 'occasional'
  return 'flexible'
}

export function budgetGroupLabel(group: BudgetGroup): string {
  switch (group) {
    case 'fixed':
      return 'Fixed'
    case 'occasional':
      return 'Occasional'
    default:
      return 'Flexible'
  }
}

export function budgetGroupNote(group: BudgetGroup): string {
  switch (group) {
    case 'fixed':
      return 'bills & EMIs'
    case 'occasional':
      return 'set aside monthly'
    default:
      return 'day-to-day'
  }
}

/** Exact port of `guessBudgetGroup()` in budget_view.dart. */
export function guessBudgetGroup(category: string): BudgetGroup {
  const name = category.toLowerCase()
  const fixed = [
    'rent',
    'emi',
    'loan',
    'interest',
    'sip',
    'mutual fund',
    'electricity',
    'internet',
    'broadband',
    'mobile',
    'phone',
    'maid',
    'salary',
    'water',
    'gas',
    'subscription',
  ]
  const occasional = [
    'insurance',
    'premium',
    'school',
    'fees',
    'tuition',
    'diwali',
    'festival',
    'gift',
    'vacation',
    'travel',
    'holiday',
    'annual',
    'tax',
    'repair',
  ]
  if (occasional.some((word) => name.includes(word))) return 'occasional'
  if (fixed.some((word) => name.includes(word))) return 'fixed'
  return 'flexible'
}

/**
 * Tidy budget suggestion rounded up to ₹50 (< ₹1,000), ₹100 (< ₹10,000), else ₹500.
 * Exact port of `suggestedBudgetMinor()` in budget_view.dart.
 */
export function suggestedBudgetMinor(usualMinor: number): number {
  if (usualMinor <= 0) return 0
  const step = usualMinor < 100_000 ? 5_000 : usualMinor < 1_000_000 ? 10_000 : 50_000
  return Math.trunc((usualMinor + step - 1) / step) * step
}

export interface BudgetSpendRow {
  category: string
  amountMinor: number
  monthKey: string
}

/**
 * Average monthly spend per normalised category over the active months in `rows`.
 * Exact port of `averageMonthlySpend()` in budget_insights.dart.
 */
export function averageMonthlySpend(rows: BudgetSpendRow[]): Map<string, number> {
  if (rows.length === 0) return new Map()
  const months = new Set(rows.map((r) => r.monthKey)).size
  const divisor = months < 1 ? 1 : months
  const totals = new Map<string, number>()
  for (const row of rows) {
    const key = row.category.trim().toLowerCase()
    totals.set(key, (totals.get(key) ?? 0) + row.amountMinor)
  }
  const result = new Map<string, number>()
  for (const [key, total] of totals.entries()) {
    result.set(key, Math.round(total / divisor))
  }
  return result
}

export interface BudgetMonthRecord {
  limit: number
  rollover: boolean
}

function monthKeyFromIso(isoDate: string): string {
  return isoDate.slice(0, 7)
}

function shiftMonthKey(monthStartIso: string, deltaMonths: number): string {
  const { year, month } = parseIsoDateParts(monthStartIso)
  const base = `${year}-${String(month).padStart(2, '0')}-01`
  return monthKeyFromIso(addMonthsClampedIso(base, deltaMonths))
}

/**
 * Simple per-category rollover carry into `monthStartIso`, walking forward up to `maxMonths`.
 * Exact port of `rolloverCarry()` in budget_insights.dart.
 */
export function rolloverCarry(params: {
  monthStartIso: string
  records: Map<string, BudgetMonthRecord>
  spent: Map<string, number>
  maxMonths?: number
}): number {
  const { monthStartIso, records, spent, maxMonths = 12 } = params
  let carry = 0
  for (let back = maxMonths; back >= 1; back--) {
    const key = shiftMonthKey(monthStartIso, -back)
    const record = records.get(key)
    if (!record || !record.rollover) {
      carry = 0
    } else {
      carry = record.limit + carry - (spent.get(key) ?? 0)
    }
  }
  return carry
}

export interface CarryOverResult {
  carried: Map<string, number>
  spentElsewhere: Map<string, number>
}

/**
 * Real carry-over capped to actual unspent money per month across all categories.
 * Exact port of `realCarryOver()` in budget_insights.dart.
 */
export function realCarryOver(params: {
  monthStartIso: string
  records: Map<string, Map<string, BudgetMonthRecord>>
  spent: Map<string, Map<string, number>>
  moneyLeft: Map<string, number>
  maxMonths?: number
}): CarryOverResult {
  const { monthStartIso, records, spent, moneyLeft, maxMonths = 12 } = params
  let carry = new Map<string, number>()
  let elsewhere = new Map<string, number>()
  const allCategories = new Set<string>([...records.keys(), ...spent.keys()])

  for (let back = maxMonths; back >= 1; back--) {
    const key = shiftMonthKey(monthStartIso, -back)
    let before = 0
    for (const val of carry.values()) before += val

    const next = new Map<string, number>()
    let over = 0
    for (const category of allCategories) {
      const record = records.get(category)?.get(key)
      const used = spent.get(category)?.get(key) ?? 0
      if (record && record.rollover) {
        next.set(category, record.limit + (carry.get(category) ?? 0) - used)
      } else {
        over += used - (record?.limit ?? 0)
      }
    }

    let left = 0
    let short = 0
    for (const c of next.values()) {
      if (c > 0) left += c
      if (c < 0) short -= c
    }

    const cash = moneyLeft.get(key)
    let most = cash !== undefined ? before + cash + short : over > 0 ? left - over : left
    if (most < 0) most = 0

    elsewhere = new Map()
    if (left > most && left > 0) {
      let given = 0
      const positive = Array.from(next.entries())
        .filter(([, val]) => val > 0)
        .sort((a, b) => b[1] - a[1])
        .map(([cat]) => cat)
      for (const category of positive.slice().reverse()) {
        const was = next.get(category) ?? 0
        const now = category === positive[0] ? most - given : Math.trunc((was * most) / left)
        given += now
        next.set(category, now)
        elsewhere.set(category, was - now)
      }
    }

    carry = new Map()
    for (const [cat, val] of next.entries()) {
      if (val !== 0) carry.set(cat, val)
    }
  }

  return { carried: carry, spentElsewhere: elsewhere }
}

export type BudgetAlertLevel = 'onTrack' | 'near' | 'over'

/** Exact port of `budgetAlertLevel()` in budget_insights.dart (80% near, 100% over). */
export function budgetAlertLevel(spent: number, limit: number): BudgetAlertLevel {
  if (limit <= 0) return 'onTrack'
  if (spent >= limit) return 'over'
  if (spent * 5 >= limit * 4) return 'near'
  return 'onTrack'
}

export interface BudgetPace {
  daysLeft: number
  dailyAllowance: number
  projected: number
  willOverspend: boolean
  hasProjection: boolean
}

/** Exact port of `budgetPace()` in budget_insights.dart. */
export function budgetPace(params: {
  monthYear: number
  monthNumber: number
  todayYear: number
  todayMonth: number
  todayDay: number
  spent: number
  limit: number
  minDaysForProjection?: number
}): BudgetPace | null {
  const {
    monthYear,
    monthNumber,
    todayYear,
    todayMonth,
    todayDay,
    spent,
    limit,
    minDaysForProjection = 3,
  } = params
  if (monthYear !== todayYear || monthNumber !== todayMonth) return null
  if (limit <= 0) return null

  const totalDays = new Date(Date.UTC(monthYear, monthNumber, 0)).getUTCDate()
  const daysLeft = totalDays - todayDay + 1
  const remaining = limit - spent
  const dailyAllowance = remaining <= 0 ? 0 : Math.floor(remaining / daysLeft)
  const hasProjection = todayDay >= minDaysForProjection
  const projected = Math.round((spent * totalDays) / todayDay)
  const willOverspend = hasProjection && spent < limit && projected > limit

  return {
    daysLeft,
    dailyAllowance,
    projected,
    willOverspend,
    hasProjection,
  }
}

/** Exact port of `budgetShortfall()` in budget_insights.dart. */
export function budgetShortfall(params: {
  leftInBudgets: number[]
  spendableMinor: number
  cardOwedMinor: number
}): number {
  let planned = 0
  for (const left of params.leftInBudgets) {
    if (left > 0) planned += left
  }
  const have = params.spendableMinor - params.cardOwedMinor
  const short = planned - (have > 0 ? have : 0)
  return short > 0 ? short : 0
}

