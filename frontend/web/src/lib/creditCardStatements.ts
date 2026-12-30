import type { Database } from './database.types'
import { daysInMonth, parseIsoDateParts, shiftIsoDate } from './dateUtils'

/**
 * Pure helpers and types for credit card statement tracking and payment linking.
 * Ported from frontend/app/lib/models/credit_card_statement.dart and
 * frontend/app/lib/services/credit_card_statement_service.dart.
 */

export type CreditCardStatementSummaryRow =
  Database['public']['Views']['credit_card_statement_summary']['Row']
export type UnallocatedPaymentRow =
  Database['public']['Views']['credit_card_unallocated_payments']['Row']
export type StatementStatus = CreditCardStatementSummaryRow['status']

export interface StatementPaymentItem {
  id: string
  transactionId: string
  allocatedMinor: number
  createdAt: string
  transactionDate: string | null
  sourceAccountId: string | null
  description: string | null
  reversed: boolean
}

export function statementStatusLabel(status: StatementStatus): string {
  switch (status) {
    case 'paid':
      return 'Paid'
    case 'overdue':
      return 'Overdue'
    case 'partially_paid':
      return 'Partially paid'
    default:
      return 'Unpaid'
  }
}

export function statementPaidFraction(totalMinor: number, paidMinor: number): number {
  if (totalMinor <= 0) return 1
  const fraction = paidMinor / totalMinor
  if (fraction < 0) return 0
  if (fraction > 1) return 1
  return fraction
}

export function creditCardAvailableMinor(limitMinor: number, balanceMinor: number): number {
  return limitMinor + balanceMinor
}

export function formatOrdinalDay(day: number): string {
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

function pad2(value: number): string {
  return String(value).padStart(2, '0')
}

function clampedIsoDay(year: number, month: number, day: number): string {
  let y = year
  let m = month
  while (m < 1) {
    m += 12
    y -= 1
  }
  while (m > 12) {
    m -= 12
    y += 1
  }
  const lastDay = daysInMonth(y, m)
  const clamped = day > lastDay ? lastDay : day
  return `${y}-${pad2(m)}-${pad2(clamped)}`
}

export interface SuggestedStatementDates {
  periodStart: string
  periodEnd: string
  statementDate: string
  dueDate: string
}

/**
 * Mirrors suggestStatementDates() in frontend/app/lib/models/credit_card_statement.dart.
 */
export function suggestStatementDates(
  todayIso: string,
  closingDay: number,
  dueDay: number,
): SuggestedStatementDates {
  const { year, month } = parseIsoDateParts(todayIso)
  let end = clampedIsoDay(year, month, closingDay)
  if (end > todayIso) {
    end = clampedIsoDay(year, month - 1, closingDay)
  }
  const endParts = parseIsoDateParts(end)
  const previousEnd = clampedIsoDay(endParts.year, endParts.month - 1, closingDay)
  const start = shiftIsoDate(previousEnd, 1)
  let due = clampedIsoDay(endParts.year, endParts.month, dueDay)
  if (due <= end) {
    due = clampedIsoDay(endParts.year, endParts.month + 1, dueDay)
  }
  return {
    periodStart: start,
    periodEnd: end,
    statementDate: end,
    dueDate: due,
  }
}

/**
 * Parses a typed money amount ("1,234.5") into minor units (123450) without
 * floating-point rounding. Returns null for invalid input.
 */
export function parseMinorUnits(input: string): number | null {
  const text = input.replace(/,/g, '').trim()
  const match = /^(\d+)(?:\.(\d{1,2}))?$/.exec(text)
  if (!match) return null
  const whole = Number.parseInt(match[1], 10)
  if (!Number.isSafeInteger(whole)) return null
  const fraction = (match[2] ?? '').padEnd(2, '0')
  const minor = whole * 100 + Number.parseInt(fraction, 10)
  return Number.isSafeInteger(minor) ? minor : null
}

/**
 * Mirrors CreditCardStatementService.describeError() in
 * frontend/app/lib/services/credit_card_statement_service.dart.
 */
export function describeStatementError(error: unknown): string {
  const message =
    error && typeof error === 'object' && 'message' in error
      ? String((error as { message: unknown }).message)
      : String(error)
  if (message.includes('credit_card_statements_unique_per_card')) {
    return 'A statement with this statement date already exists for this card.'
  }
  if (message.includes('credit_card_statements_minimum_check')) {
    return 'The minimum due cannot be more than the statement total.'
  }
  if (message.includes('credit_card_statements_due_check')) {
    return 'The due date cannot be before the statement date.'
  }
  if (message.includes('credit_card_statements_date_check')) {
    return 'The statement date cannot be before the end of the period.'
  }
  if (message.includes('credit_card_statements_period_check')) {
    return 'The period end cannot be before the period start.'
  }
  if (message.includes('credit_card_statement_payments_statement_id_fkey')) {
    return 'This statement has payments linked to it. Remove them first.'
  }
  if (message.toLowerCase().includes('row-level security')) {
    return 'You do not have permission to do that.'
  }
  return message
}
