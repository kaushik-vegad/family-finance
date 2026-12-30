/**
 * Pure TypeScript reminder rules ported from:
 * - frontend/app/lib/models/reminders.dart
 * - frontend/app/lib/models/reminder_alerts.dart
 *
 * Three things are reminded about:
 *   - unpaid credit-card statements, on their due date,
 *   - loan EMIs, on their next due date,
 *   - recurring expenses and transfers that are due.
 * A card or loan that already has an active recurring payment is reminded
 * about through that payment only, so nothing shows up twice.
 */

import type { CardStatementSummaryRow, RecurringRow } from './analyticsRules'
import type { Database } from './database.types'
import { daysBetweenIso, shiftIsoDate } from './dateUtils'

export type LoanDetailsRow = Database['public']['Tables']['loan_details']['Row']

export interface LoanReminderInput {
  accountId: string
  name: string
  currencyCode: string
  isClosed: boolean
  isRepaid: boolean
  isLiability: boolean
  hasInstalments: boolean
  nextDueDateIso: string | null
  emiMinor: number | null
  interestOnly: boolean
  autoBill: boolean | null
  payFromAccountId: string | null
}

export type ReminderKind = 'cardBill' | 'loanEmi' | 'recurring'

export interface Reminder {
  kind: ReminderKind
  title: string
  dateIso: string
  daysUntil: number
  amountMinor: number
  currencyCode: string
  detail: string | null
  accountIds: string[]
  recurringId: string | null
  autoPost: boolean
  fromAccountId: string | null
  key: string
  isOverdue: boolean
  isUrgent: boolean
}

export const LATER_STORAGE_KEY = 'notifications_later'
export const REMINDER_WINDOW_DAYS = 30
export const REMINDER_NEEDS_YOU_DAYS = 7

function normalizeIso(value: string): string {
  return value.length >= 10 ? value.slice(0, 10) : value
}

function makeReminderKey(
  kind: ReminderKind,
  recurringId: string | null,
  accountIds: string[],
  dateIso: string,
): string {
  const [y, m, d] = normalizeIso(dateIso).split('-').map(Number)
  return `${kind}:${recurringId ?? accountIds.join(',')}:${y}-${m}-${d}`
}

function recurringTitle(item: RecurringRow): string {
  const description = (item.description ?? '').trim()
  if (description) return description
  if (item.category_name.trim()) return item.category_name.trim()
  return item.transaction_type === 'transfer' ? 'Transfer' : 'Payment'
}

export function buildReminders(params: {
  todayIso: string
  windowDays?: number
  statements: CardStatementSummaryRow[]
  loans: LoanReminderInput[]
  recurring: RecurringRow[]
  accountNames: Map<string, string>
}): Reminder[] {
  const start = normalizeIso(params.todayIso)
  const windowDays = params.windowDays ?? REMINDER_WINDOW_DAYS
  const end = shiftIsoDate(start, windowDays)

  const coveredAccounts = new Set<string>()
  for (const item of params.recurring) {
    if (item.is_active && item.transaction_type === 'transfer' && item.transfer_account_id) {
      coveredAccounts.add(item.transfer_account_id)
    }
  }

  const result: Reminder[] = []

  for (const statement of params.statements) {
    if (statement.status === 'paid') continue
    if (statement.remaining_minor <= 0) continue
    if (coveredAccounts.has(statement.account_id)) continue
    const due = normalizeIso(statement.payment_due_date)
    if (due > end) continue
    const name = params.accountNames.get(statement.account_id) ?? ''
    const daysUntil = daysBetweenIso(start, due)
    const accountIds = [statement.account_id]
    result.push({
      kind: 'cardBill',
      title: !name ? 'Card bill' : `${name} bill`,
      dateIso: due,
      daysUntil,
      amountMinor: statement.remaining_minor,
      currencyCode: statement.currency_code,
      detail: statement.status === 'overdue' ? 'Statement overdue' : 'Credit card statement',
      accountIds,
      recurringId: null,
      autoPost: false,
      fromAccountId: null,
      key: makeReminderKey('cardBill', null, accountIds, due),
      isOverdue: daysUntil < 0,
      isUrgent: daysUntil <= 2,
    })
  }

  for (const loan of params.loans) {
    if (loan.isClosed || loan.isRepaid || !loan.isLiability) continue
    if (!loan.hasInstalments || !loan.nextDueDateIso || !loan.emiMinor || loan.emiMinor <= 0) {
      continue
    }
    if (coveredAccounts.has(loan.accountId)) continue
    const due = normalizeIso(loan.nextDueDateIso)
    if (due > end) continue
    const daysUntil = daysBetweenIso(start, due)
    const accountIds = [loan.accountId]
    result.push({
      kind: 'loanEmi',
      title: `${loan.name} ${loan.interestOnly ? 'interest' : 'EMI'}`,
      dateIso: due,
      daysUntil,
      amountMinor: loan.emiMinor,
      currencyCode: loan.currencyCode,
      detail:
        loan.autoBill === true
          ? 'Goes on the card automatically'
          : loan.autoBill === false
            ? 'Check it with the statement and add it'
            : null,
      accountIds,
      recurringId: null,
      autoPost: loan.autoBill === true,
      fromAccountId: loan.payFromAccountId,
      key: makeReminderKey('loanEmi', null, accountIds, due),
      isOverdue: daysUntil < 0,
      isUrgent: daysUntil <= 2,
    })
  }

  for (const item of params.recurring) {
    if (!item.is_active || item.amount_minor <= 0) continue
    if (item.transaction_type === 'income') continue
    const due = normalizeIso(item.next_due_date)
    if (due > end) continue
    const daysUntil = daysBetweenIso(start, due)
    const accountIds = item.transfer_account_id
      ? [item.account_id, item.transfer_account_id]
      : [item.account_id]
    result.push({
      kind: 'recurring',
      title: recurringTitle(item),
      dateIso: due,
      daysUntil,
      amountMinor: item.amount_minor,
      currencyCode: item.currency_code,
      detail: item.auto_post ? 'Posts automatically' : 'You need to post this',
      accountIds,
      recurringId: item.id,
      autoPost: item.auto_post,
      fromAccountId: item.account_id,
      key: makeReminderKey('recurring', item.id, accountIds, due),
      isOverdue: daysUntil < 0,
      isUrgent: daysUntil <= 2,
    })
  }

  result.sort((a, b) => {
    const byDate = a.dateIso.localeCompare(b.dateIso)
    if (byDate !== 0) return byDate
    return a.title.localeCompare(b.title)
  })
  return result
}

export function urgentCount(reminders: Reminder[]): number {
  return reminders.filter((r) => r.isUrgent).length
}

/**
 * Loads snoozed reminder keys ("Later" choices that last until tomorrow) from localStorage.
 */
export function loadLaterReminders(todayIso: string): Record<string, string> {
  try {
    const raw = window.localStorage.getItem(LATER_STORAGE_KEY)
    if (!raw) return {}
    const parsed = JSON.parse(raw) as unknown
    if (!Array.isArray(parsed)) return {}
    const kept: Record<string, string> = {}
    for (const entry of parsed) {
      if (typeof entry !== 'string') continue
      const at = entry.lastIndexOf('|')
      if (at <= 0) continue
      const key = entry.slice(0, at)
      const until = entry.slice(at + 1)
      if (until > todayIso) kept[key] = until
    }
    return kept
  } catch {
    return {}
  }
}

export function saveLaterReminders(map: Record<string, string>): void {
  try {
    const entries = Object.entries(map).map(([k, v]) => `${k}|${v}`)
    window.localStorage.setItem(LATER_STORAGE_KEY, JSON.stringify(entries))
  } catch {
    // Ignore storage errors in private mode.
  }
}
