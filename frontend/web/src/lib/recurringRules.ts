import { useQuery } from '@tanstack/react-query'
import { workspaceQueryKeys } from '../contexts/WorkspaceContext'
import type { Database, RecurringFrequency, TransactionType } from './database.types'
import {
  addMonthsClampedIso,
  daysBetweenIso,
  parseIsoDateParts,
  shiftIsoDate,
  todayIstIso,
} from './dateUtils'
import { supabase } from './supabase'

export type RecurringRow = Database['public']['Tables']['recurring_transactions']['Row']
export type RecurringKind = 'bills' | 'emis' | 'income' | 'subscriptions' | 'other'

const MONTH_NAMES = [
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
]

const SUBSCRIPTION_WORDS = [
  'netflix',
  'prime',
  'hotstar',
  'spotify',
  'youtube',
  'subscription',
  'zee5',
  'sonyliv',
  'icloud',
  'google one',
  'apple',
  'jiocinema',
]

const BILL_WORDS = [
  'electric',
  'power',
  'water',
  'gas',
  'mobile',
  'phone',
  'internet',
  'broadband',
  'wifi',
  'dth',
  'rent',
  'maintenance',
  'bill',
  'insurance',
]

/** "1st", "2nd", "3rd", "4th", "11th", "21st"... matching Flutter `ordinal()`. */
export function ordinal(day: number): string {
  const mod100 = day % 100
  if (mod100 >= 11 && mod100 <= 13) return `${day}th`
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

export function frequencyLabel(frequency: RecurringFrequency | string): string {
  switch (frequency) {
    case 'weekly':
      return 'Weekly'
    case 'yearly':
      return 'Yearly'
    default:
      return 'Monthly'
  }
}

/**
 * "Every month on the 5th", "Every 2 weeks", "Every year on 5 March".
 * Exact port of `scheduleDescription()` in recurring_transaction.dart.
 */
export function scheduleDescription(params: {
  frequency: RecurringFrequency | string
  intervalCount: number
  startDate: string
  dueDay?: number | null
}): string {
  const { frequency, intervalCount, startDate, dueDay } = params
  const { month, day: startDay } = parseIsoDateParts(startDate)
  const day = dueDay ?? startDay
  const every = intervalCount <= 1 ? 'Every' : `Every ${intervalCount}`
  if (frequency === 'weekly') {
    return intervalCount <= 1 ? 'Every week' : `${every} weeks`
  }
  if (frequency === 'yearly') {
    const yearOn = `${day} ${MONTH_NAMES[month - 1] ?? ''}`
    return intervalCount <= 1 ? `Every year on ${yearOn}` : `${every} years on ${yearOn}`
  }
  const monthOn = `on the ${ordinal(day)}`
  return intervalCount <= 1 ? `Every month ${monthOn}` : `${every} months ${monthOn}`
}

/**
 * Next occurrence date from `fromIso`, clamping monthly/yearly dates to month end.
 * Exact port of `firstRepeatDate()` in recurring_transaction.dart.
 */
export function firstRepeatDate(fromIso: string, frequency: RecurringFrequency | string): string {
  if (frequency === 'weekly') return shiftIsoDate(fromIso, 7)
  const months = frequency === 'yearly' ? 12 : 1
  return addMonthsClampedIso(fromIso, months)
}

export function dueDayOf(item: Pick<RecurringRow, 'anchor_day' | 'start_date'>): number {
  return item.anchor_day || parseIsoDateParts(item.start_date).day
}

/** A schedule that ran past its end date (as opposed to one stopped manually). */
export function isRecurringFinished(item: Pick<RecurringRow, 'is_active' | 'end_date' | 'next_due_date'>): boolean {
  return !item.is_active && item.end_date !== null && item.next_due_date > item.end_date
}

/** Due today (IST) or earlier and still active. */
export function isRecurringDue(
  item: Pick<RecurringRow, 'is_active' | 'next_due_date'>,
  todayIso: string = todayIstIso(),
): boolean {
  return item.is_active && item.next_due_date <= todayIso
}

export function daysUntilRecurringDue(
  item: Pick<RecurringRow, 'next_due_date'>,
  todayIso: string = todayIstIso(),
): number {
  return daysBetweenIso(todayIso, item.next_due_date)
}

export function recurringDueLabel(
  item: Pick<RecurringRow, 'next_due_date'>,
  todayIso: string = todayIstIso(),
): string {
  const days = daysUntilRecurringDue(item, todayIso)
  if (days === 0) return 'Due today'
  if (days === 1) return 'Due tomorrow'
  if (days > 1) return `Due in ${days} days`
  const late = -days
  return late === 1 ? 'Overdue by 1 day' : `Overdue by ${late} days`
}

/** Roughly what one schedule adds up to in a month, matching `_monthly` in recurring_screen.dart. */
export function monthlyEquivalentMinor(
  item: Pick<RecurringRow, 'amount_minor' | 'frequency' | 'interval_count'>,
): number {
  const every = item.interval_count <= 0 ? 1 : item.interval_count
  if (item.frequency === 'weekly') return Math.round((item.amount_minor * 52) / 12 / every)
  if (item.frequency === 'yearly') return Math.round(item.amount_minor / 12 / every)
  return Math.round(item.amount_minor / every)
}

/** Which filter chip a schedule belongs under, matching `_kindOf` in recurring_screen.dart. */
export function recurringKindOf(
  item: Pick<RecurringRow, 'transaction_type' | 'category_name' | 'description' | 'transfer_account_id'>,
  accountTypes: Map<string, string>,
): RecurringKind {
  if (item.transaction_type === 'income') return 'income'
  const text = `${item.category_name} ${item.description ?? ''}`.toLowerCase()
  if (item.transaction_type === 'transfer') {
    const to = item.transfer_account_id ? accountTypes.get(item.transfer_account_id) : undefined
    if (
      to === 'loan' ||
      to === 'investment' ||
      to === 'credit_card' ||
      text.includes('sip') ||
      text.includes('emi')
    ) {
      return 'emis'
    }
  }
  if (text.includes('emi') || text.includes('loan')) return 'emis'
  if (SUBSCRIPTION_WORDS.some((word) => text.includes(word))) return 'subscriptions'
  if (BILL_WORDS.some((word) => text.includes(word))) return 'bills'
  return 'other'
}

export function recurringTitle(
  item: Pick<RecurringRow, 'transaction_type' | 'category_name' | 'description' | 'transfer_account_id'>,
  accountNames: Map<string, string>,
): string {
  const note = (item.description ?? '').trim()
  if (item.transaction_type === 'transfer') {
    if (note) return note
    const to = item.transfer_account_id ? accountNames.get(item.transfer_account_id) : undefined
    return to ? `To ${to}` : 'Transfer'
  }
  return note || item.category_name
}

export function minorToInputText(minor: number): string {
  return minor % 100 === 0 ? String(Math.trunc(minor / 100)) : (minor / 100).toFixed(2)
}

export function parsePositiveMinor(raw: string): number | null {
  const cleaned = raw.replace(/,/g, '').trim()
  if (!cleaned) return null
  const value = Number(cleaned)
  if (!Number.isFinite(value) || value <= 0) return null
  if (value > 1e13) return null
  return Math.round(value * 100)
}

/** Computes end_date when stopping a schedule permanently, matching `RecurringTransactionService.stop`. */
export function computeStopEndDate(
  startDate: string,
  nextDueDate: string,
  todayIso: string = todayIstIso(),
): string {
  let end = shiftIsoDate(nextDueDate, -1)
  if (end > todayIso) end = todayIso
  if (end < startDate) end = startDate
  return end
}

/** Exact port of `RecurringTransactionService.describeError`. */
export function describeRecurringError(error: unknown): string {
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
    lower.includes('pgrst202') ||
    lower.includes('schema cache') ||
    (lower.includes('relation') && lower.includes('does not exist')) ||
    lower.includes('could not find the')
  ) {
    return 'Recurring transactions are not set up on this database yet. The latest migration needs to be applied first.'
  }
  if (lower.includes('foreign key')) {
    return 'This schedule has posted or skipped history, so it cannot be deleted. Stop it instead.'
  }
  if (lower.includes('row-level security') || lower.includes('permission')) {
    return 'You do not have permission to do that.'
  }
  return message
}

export function useWorkspaceRecurringTransactions(workspaceId: string | undefined) {
  return useQuery<RecurringRow[]>({
    queryKey: workspaceQueryKeys.recurring(workspaceId ?? ''),
    enabled: Boolean(supabase && workspaceId),
    queryFn: async () => {
      if (!supabase || !workspaceId) return []
      const { data, error } = await supabase
        .from('recurring_transactions')
        .select('*')
        .eq('household_id', workspaceId)
        .order('next_due_date', { ascending: true })
      if (error) throw error
      return data ?? []
    },
  })
}

export async function postDueRecurringTransactions(householdId: string): Promise<number> {
  if (!supabase) return 0
  try {
    const { data, error } = await supabase.rpc('post_due_recurring_transactions', {
      p_household_id: householdId,
    })
    if (error) return 0
    return typeof data === 'number' ? data : 0
  } catch {
    return 0
  }
}

export interface CreateRecurringInput {
  householdId: string
  createdBy: string
  type: TransactionType
  accountId: string
  transferAccountId: string | null
  amountMinor: number
  currencyCode: string
  category: string
  description: string | null
  frequency: RecurringFrequency
  intervalCount: number
  startDate: string
  endDate: string | null
  autoPost: boolean
  dayOfMonth?: number | null
}

export async function createRecurringTransaction(input: CreateRecurringInput): Promise<void> {
  if (!supabase) throw new Error('Supabase is not configured.')
  const startDay = parseIsoDateParts(input.startDate).day
  const payload: Database['public']['Tables']['recurring_transactions']['Insert'] = {
    household_id: input.householdId,
    transaction_type: input.type,
    account_id: input.accountId,
    transfer_account_id: input.transferAccountId,
    amount_minor: input.amountMinor,
    currency_code: input.currencyCode,
    category_name: input.category,
    description: input.description && input.description.trim() ? input.description.trim() : null,
    frequency: input.frequency,
    interval_count: input.intervalCount,
    start_date: input.startDate,
    end_date: input.endDate,
    auto_post: input.autoPost,
    created_by: input.createdBy,
    ...(input.dayOfMonth != null &&
    input.frequency !== 'weekly' &&
    input.dayOfMonth > startDay
      ? { anchor_day: input.dayOfMonth }
      : {}),
  }
  const { error } = await supabase.from('recurring_transactions').insert(payload)
  if (error) throw error
}

export interface UpdateRecurringInput {
  id: string
  amountMinor: number
  category: string
  description: string | null
  frequency: RecurringFrequency
  intervalCount: number
  endDate: string | null
  autoPost: boolean
}

export async function updateRecurringTransaction(input: UpdateRecurringInput): Promise<void> {
  if (!supabase) throw new Error('Supabase is not configured.')
  const { error } = await supabase
    .from('recurring_transactions')
    .update({
      amount_minor: input.amountMinor,
      category_name: input.category,
      description: input.description && input.description.trim() ? input.description.trim() : null,
      frequency: input.frequency,
      interval_count: input.intervalCount,
      end_date: input.endDate,
      auto_post: input.autoPost,
    })
    .eq('id', input.id)
  if (error) throw error
}

export async function confirmRecurringOccurrence(
  id: string,
  dueDate: string,
  amountMinor?: number | null,
): Promise<string> {
  if (!supabase) throw new Error('Supabase is not configured.')
  const params: Database['public']['Functions']['confirm_recurring_occurrence']['Args'] = {
    p_id: id,
    p_expected_date: dueDate,
    ...(amountMinor != null ? { p_amount_minor: amountMinor } : {}),
  }
  const { data, error } = await supabase.rpc('confirm_recurring_occurrence', params)
  if (error) throw error
  return data
}

export async function skipRecurringOccurrence(id: string): Promise<string> {
  if (!supabase) throw new Error('Supabase is not configured.')
  const { data, error } = await supabase.rpc('skip_recurring_occurrence', { p_id: id })
  if (error) throw error
  return data
}

export async function setRecurringActive(id: string, active: boolean): Promise<void> {
  if (!supabase) throw new Error('Supabase is not configured.')
  const { error } = await supabase
    .from('recurring_transactions')
    .update({ is_active: active })
    .eq('id', id)
  if (error) throw error
}

/**
 * Stops permanently keeping history, matching `RecurringTransactionService.stop`.
 */
export async function stopRecurringTransaction(id: string): Promise<void> {
  if (!supabase) throw new Error('Supabase is not configured.')
  const { data, error } = await supabase
    .from('recurring_transactions')
    .select('start_date, next_due_date')
    .eq('id', id)
    .single()
  if (error) throw error
  const endDate = computeStopEndDate(data.start_date, data.next_due_date, todayIstIso())
  const { error: updateError } = await supabase
    .from('recurring_transactions')
    .update({ is_active: false, end_date: endDate })
    .eq('id', id)
  if (updateError) throw updateError
}

/**
 * Deletes the schedule, or stops it if FK 23503 indicates existing history.
 * Returns `true` if deleted, `false` if stopped instead.
 */
export async function deleteOrStopRecurringTransaction(id: string): Promise<boolean> {
  if (!supabase) throw new Error('Supabase is not configured.')
  const { error } = await supabase.from('recurring_transactions').delete().eq('id', id)
  if (!error) return true
  if (error.code !== '23503') throw error
  await stopRecurringTransaction(id)
  return false
}
