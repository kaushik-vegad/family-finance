import { useQuery } from '@tanstack/react-query'
import { workspaceQueryKeys } from '../contexts/WorkspaceContext'
import type { Database } from './database.types'
import { supabase } from './supabase'
import { fetchAllPages, fetchMemberNames, fetchReversedIds } from './transactionQueries'

export type CreditCardDetailsSummary = Pick<
  Database['public']['Tables']['credit_card_details']['Row'],
  'credit_limit_minor' | 'statement_closing_day' | 'payment_due_day'
>

export type AccountBalanceRow = Database['public']['Views']['account_balances']['Row'] & {
  credit_card_details?: CreditCardDetailsSummary | null
}
export type TransactionRow = Database['public']['Tables']['transactions']['Row']
export type CategoryRow = Database['public']['Tables']['categories']['Row']

export const DEFAULT_EXPENSE_CATEGORIES = [
  'Groceries',
  'Milk & Dairy',
  'Fruits & Vegetables',
  'Food & Dining',
  'Food Delivery',
  'Rent',
  'Electricity',
  'Internet & Broadband',
  'Mobile & Recharge',
  'Fuel',
  'Cab & Auto',
  'Medicines',
  'Medical & Doctor',
  'Shopping',
  'Entertainment',
  'Subscriptions & OTT',
  'Travel & Holidays',
  'Education & School Fees',
  'Health Insurance',
  'Miscellaneous',
] as const

export const DEFAULT_INCOME_CATEGORIES = [
  'Salary',
  'Bonus',
  'Business Income',
  'Freelance & Side Income',
  'Reimbursements',
  'Interest Income',
  'Dividends',
  'Rental Income',
  'Refunds & Cashback',
  'Gifts Received',
  'Other Income',
] as const

export interface WorkspaceTransactionsData {
  transactions: TransactionRow[]
  reversedIds: Set<string>
}

export function resolveMemberLabel(
  userId: string | null | undefined,
  memberNames: Record<string, string>,
  currentUserId?: string | null,
): string {
  if (!userId) return 'Unknown member'
  const named = memberNames[userId]?.trim()
  if (named) return userId === currentUserId ? `${named} (You)` : named
  return userId === currentUserId ? 'You' : 'Member'
}

export function useWorkspaceAccounts(workspaceId: string | undefined) {
  return useQuery<AccountBalanceRow[]>({
    queryKey: workspaceQueryKeys.accounts(workspaceId ?? ''),
    enabled: Boolean(supabase && workspaceId),
    queryFn: async () => {
      if (!supabase || !workspaceId) return []
      const { data, error } = await supabase
        .from('account_balances')
        .select(
          'id, household_id, name, account_type, visibility, owner_user_id, currency_code, opening_balance_minor, current_balance_minor, institution_name, last_four, created_at, updated_at',
        )
        .eq('household_id', workspaceId)
        .order('account_type', { ascending: true })
        .order('name', { ascending: true })
      if (error) throw error

      const accounts: AccountBalanceRow[] = data ?? []
      const creditCardIds = accounts
        .filter((account) => account.account_type === 'credit_card')
        .map((account) => account.id)

      if (creditCardIds.length === 0) return accounts

      const { data: cardDetails, error: cardError } = await supabase
        .from('credit_card_details')
        .select('account_id, credit_limit_minor, statement_closing_day, payment_due_day')
        .eq('household_id', workspaceId)
        .in('account_id', creditCardIds)
      if (cardError) throw cardError

      const detailsByAccountId = new Map<string, CreditCardDetailsSummary>()
      for (const detail of cardDetails ?? []) {
        detailsByAccountId.set(detail.account_id, {
          credit_limit_minor: detail.credit_limit_minor,
          statement_closing_day: detail.statement_closing_day,
          payment_due_day: detail.payment_due_day,
        })
      }

      return accounts.map((account) => {
        if (account.account_type !== 'credit_card') return account
        return {
          ...account,
          credit_card_details: detailsByAccountId.get(account.id) ?? null,
        }
      })
    },
  })
}

export function useWorkspaceMemberNames(workspaceId: string | undefined) {
  return useQuery<Record<string, string>>({
    queryKey: ['member-names', workspaceId ?? ''],
    enabled: Boolean(supabase && workspaceId),
    staleTime: 5 * 60_000,
    queryFn: async () => {
      if (!supabase || !workspaceId) return {}
      return fetchMemberNames(supabase, workspaceId)
    },
  })
}

export function useWorkspaceTransactions(workspaceId: string | undefined) {
  return useQuery<WorkspaceTransactionsData>({
    queryKey: workspaceQueryKeys.transactions(workspaceId ?? ''),
    enabled: Boolean(supabase && workspaceId),
    queryFn: async () => {
      if (!supabase || !workspaceId) {
        return { transactions: [], reversedIds: new Set<string>() }
      }
      const client = supabase
      const [transactions, reversedIds] = await Promise.all([
        fetchAllPages(async (from, to) => {
          const { data, error } = await client
            .from('transactions')
            .select(
              'id, household_id, transaction_type, account_id, transfer_account_id, amount_minor, currency_code, category_name, description, transaction_date, reversal_of_id, created_by, created_at',
            )
            .eq('household_id', workspaceId)
            .order('transaction_date', { ascending: false })
            .order('created_at', { ascending: false })
            .order('id', { ascending: false })
            .range(from, to)
          if (error) throw error
          return data ?? []
        }),
        fetchReversedIds(client, workspaceId),
      ])
      return { transactions, reversedIds }
    },
  })
}

export function useWorkspaceCategories(
  workspaceId: string | undefined,
  options: { autoSeed?: boolean } = {},
) {
  const { autoSeed = false } = options
  return useQuery<CategoryRow[]>({
    queryKey: workspaceQueryKeys.categories(workspaceId ?? ''),
    enabled: Boolean(supabase && workspaceId),
    staleTime: 2 * 60_000,
    queryFn: async () => {
      if (!supabase || !workspaceId) return []
      const { data, error } = await supabase
        .from('categories')
        .select(
          'id, household_id, name, kind, group_name, icon, sort_order, is_default, is_active, created_by, created_at',
        )
        .eq('household_id', workspaceId)
        .order('sort_order', { ascending: true })
        .order('name', { ascending: true })
      if (error) throw error

      const rows = data ?? []
      if (rows.length === 0 && autoSeed) {
        const { error: seedError } = await supabase.rpc('ensure_categories', {
          p_household_id: workspaceId,
        })
        if (!seedError) {
          const { data: seeded, error: reloadError } = await supabase
            .from('categories')
            .select(
              'id, household_id, name, kind, group_name, icon, sort_order, is_default, is_active, created_by, created_at',
            )
            .eq('household_id', workspaceId)
            .order('sort_order', { ascending: true })
            .order('name', { ascending: true })
          if (!reloadError && seeded) return seeded
        }
      }

      return rows
    },
  })
}
