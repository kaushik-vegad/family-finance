import type { AccountType, TransactionType } from './database.types'
import { formatMoney } from './moneyFormat'

/**
 * Account rules and overspend checks ported from frontend/app/lib/models/account_rules.dart.
 */

export const spendFromTypes = new Set<string>(['bank', 'cash', 'wallet', 'credit_card'])
export const incomeIntoTypes = new Set<string>(['bank', 'cash', 'wallet'])

export interface AccountLike {
  account_type?: AccountType | string | null
  currency_code?: string | null
  name?: string | null
  current_balance_minor?: number | string | null
  credit_card_details?: { credit_limit_minor?: number | string | null } | null
}

export function accountTypeOf(account: AccountLike): string {
  return account.account_type?.toString() ?? 'other'
}

function toInt(value: unknown): number {
  if (typeof value === 'number' && Number.isFinite(value)) return Math.trunc(value)
  const parsed = Number.parseInt(String(value ?? ''), 10)
  return Number.isNaN(parsed) ? 0 : parsed
}

export function accountsForEntry<T extends AccountLike>(
  entryType: TransactionType,
  accounts: T[],
): T[] {
  const allowed = entryType === 'income' ? incomeIntoTypes : spendFromTypes
  const matching = accounts.filter((account) => allowed.has(accountTypeOf(account)))
  return matching.length === 0 ? accounts : matching
}

export function availableToSpendMinor(account: AccountLike): number | null {
  const type = accountTypeOf(account)
  const balance = toInt(account.current_balance_minor)
  if (type === 'credit_card') {
    const limit = account.credit_card_details?.credit_limit_minor
    if (limit == null) return null
    return toInt(limit) + balance
  }
  if (type === 'bank' || type === 'cash' || type === 'wallet') return balance
  return null
}

export function overspendProblem(account: AccountLike, amountMinor: number): string | null {
  const available = availableToSpendMinor(account)
  if (available === null || amountMinor <= available) return null
  const currency = account.currency_code?.toString() ?? 'INR'
  const name = account.name?.toString() ?? 'this account'
  const shown = formatMoney(available < 0 ? 0 : available, currency)

  if (accountTypeOf(account) === 'credit_card') {
    return `This is over the credit limit. Only ${shown} is left to spend on ${name}.`
  }
  return `Not enough money. Only ${shown} is available in ${name}.`
}

export function transferLabel(fromType?: string | null, toType?: string | null): string {
  switch (toType) {
    case 'credit_card':
      return 'Card payment'
    case 'loan':
      return 'Loan payment'
    case 'investment':
      return 'Investment'
    case 'receivable':
      return 'Money lent'
  }
  switch (fromType) {
    case 'loan':
      return 'Loan received'
    case 'receivable':
      return 'Repayment received'
    case 'investment':
      return 'Investment withdrawn'
    case 'credit_card':
      return 'Cash from card'
  }
  if (toType === 'cash') {
    return fromType === 'bank' ? 'Cash withdrawal' : 'Cash added'
  }
  if (fromType === 'cash' && toType === 'bank') return 'Cash deposit'
  if (toType === 'wallet') return 'Wallet top-up'
  return 'Transfer'
}

export function formatAccountType(type: string): string {
  switch (type) {
    case 'bank':
      return 'Bank'
    case 'cash':
      return 'Cash'
    case 'wallet':
      return 'Wallet'
    case 'credit_card':
      return 'Credit Card'
    case 'investment':
      return 'Investment'
    case 'loan':
      return 'Loan'
    case 'receivable':
      return 'Receivable'
    default:
      return 'Other'
  }
}
