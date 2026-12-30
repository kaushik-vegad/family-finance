import { useQuery } from '@tanstack/react-query'
import { workspaceQueryKeys } from '../contexts/WorkspaceContext'
import type { CategoryKind, Database } from './database.types'
import { shiftIsoDate, todayIstIso } from './dateUtils'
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

export interface CategoryGroup {
  name: string
  items: CategoryRow[]
}

interface DefaultCategorySeed {
  name: string
  kind: CategoryKind
  group_name: string
  icon: string
  sort_order: number
}

/**
 * Mirrors private.default_categories() in
 * supabase/migrations/20270103000100_category_list_v2.sql.
 */
const DEFAULT_CATEGORY_SEEDS: readonly DefaultCategorySeed[] = [
  // Food
  { name: 'Groceries', kind: 'expense', group_name: 'Food', icon: 'shopping_basket', sort_order: 10 },
  { name: 'Milk & Dairy', kind: 'expense', group_name: 'Food', icon: 'local_drink', sort_order: 11 },
  { name: 'Fruits & Vegetables', kind: 'expense', group_name: 'Food', icon: 'eco', sort_order: 12 },
  { name: 'Meat, Fish & Eggs', kind: 'expense', group_name: 'Food', icon: 'set_meal', sort_order: 13 },
  { name: 'Drinking Water', kind: 'expense', group_name: 'Food', icon: 'water_drop', sort_order: 14 },
  { name: 'Tea, Coffee & Snacks', kind: 'expense', group_name: 'Food', icon: 'local_cafe', sort_order: 15 },
  { name: 'Food & Dining', kind: 'expense', group_name: 'Food', icon: 'restaurant', sort_order: 16 },
  { name: 'Food Delivery', kind: 'expense', group_name: 'Food', icon: 'delivery_dining', sort_order: 17 },
  // Home
  { name: 'Rent', kind: 'expense', group_name: 'Home', icon: 'home', sort_order: 20 },
  { name: 'Maintenance & Society', kind: 'expense', group_name: 'Home', icon: 'apartment', sort_order: 21 },
  { name: 'Domestic Help', kind: 'expense', group_name: 'Home', icon: 'cleaning_services', sort_order: 22 },
  { name: 'Household Supplies', kind: 'expense', group_name: 'Home', icon: 'soap', sort_order: 23 },
  { name: 'Laundry & Ironing', kind: 'expense', group_name: 'Home', icon: 'local_laundry_service', sort_order: 24 },
  { name: 'Home Repairs', kind: 'expense', group_name: 'Home', icon: 'build', sort_order: 25 },
  { name: 'Furniture & Appliances', kind: 'expense', group_name: 'Home', icon: 'chair', sort_order: 26 },
  // Bills & Utilities
  { name: 'Electricity', kind: 'expense', group_name: 'Bills & Utilities', icon: 'bolt', sort_order: 30 },
  { name: 'Water', kind: 'expense', group_name: 'Bills & Utilities', icon: 'water_drop', sort_order: 31 },
  { name: 'Gas & LPG', kind: 'expense', group_name: 'Bills & Utilities', icon: 'local_fire_department', sort_order: 32 },
  { name: 'Mobile & Recharge', kind: 'expense', group_name: 'Bills & Utilities', icon: 'smartphone', sort_order: 33 },
  { name: 'Internet & Broadband', kind: 'expense', group_name: 'Bills & Utilities', icon: 'wifi', sort_order: 34 },
  { name: 'DTH & Cable', kind: 'expense', group_name: 'Bills & Utilities', icon: 'tv', sort_order: 35 },
  // Education
  { name: 'Education & School Fees', kind: 'expense', group_name: 'Education', icon: 'school', sort_order: 40 },
  { name: 'Tuition & Coaching', kind: 'expense', group_name: 'Education', icon: 'cast_for_education', sort_order: 41 },
  { name: 'Courses & Books', kind: 'expense', group_name: 'Education', icon: 'menu_book', sort_order: 42 },
  // Family
  { name: 'Kids & Baby', kind: 'expense', group_name: 'Family', icon: 'child_care', sort_order: 50 },
  { name: 'Parents & Family Support', kind: 'expense', group_name: 'Family', icon: 'family_restroom', sort_order: 51 },
  { name: 'Pets', kind: 'expense', group_name: 'Family', icon: 'pets', sort_order: 52 },
  { name: 'Household Contribution', kind: 'expense', group_name: 'Family', icon: 'handshake', sort_order: 53 },
  // Health
  { name: 'Medicines', kind: 'expense', group_name: 'Health', icon: 'medication', sort_order: 60 },
  { name: 'Medical & Doctor', kind: 'expense', group_name: 'Health', icon: 'medical_services', sort_order: 61 },
  { name: 'Fitness & Gym', kind: 'expense', group_name: 'Health', icon: 'fitness_center', sort_order: 62 },
  // Transport
  { name: 'Fuel', kind: 'expense', group_name: 'Transport', icon: 'local_gas_station', sort_order: 70 },
  { name: 'Cab & Auto', kind: 'expense', group_name: 'Transport', icon: 'local_taxi', sort_order: 71 },
  { name: 'Public Transport', kind: 'expense', group_name: 'Transport', icon: 'directions_bus', sort_order: 72 },
  { name: 'Parking & Tolls', kind: 'expense', group_name: 'Transport', icon: 'toll', sort_order: 73 },
  { name: 'Vehicle Service & Repair', kind: 'expense', group_name: 'Transport', icon: 'car_repair', sort_order: 74 },
  // Loans & EMIs
  { name: 'Home Loan EMI', kind: 'expense', group_name: 'Loans & EMIs', icon: 'account_balance', sort_order: 80 },
  { name: 'Vehicle Loan EMI', kind: 'expense', group_name: 'Loans & EMIs', icon: 'directions_car', sort_order: 81 },
  { name: 'Personal Loan EMI', kind: 'expense', group_name: 'Loans & EMIs', icon: 'payments', sort_order: 82 },
  { name: 'Credit Card Interest & Fees', kind: 'expense', group_name: 'Loans & EMIs', icon: 'credit_card', sort_order: 83 },
  // Insurance
  { name: 'Health Insurance', kind: 'expense', group_name: 'Insurance', icon: 'health_and_safety', sort_order: 85 },
  { name: 'Life Insurance', kind: 'expense', group_name: 'Insurance', icon: 'shield', sort_order: 86 },
  { name: 'Vehicle & Home Insurance', kind: 'expense', group_name: 'Insurance', icon: 'security', sort_order: 87 },
  // Shopping
  { name: 'Shopping', kind: 'expense', group_name: 'Shopping', icon: 'shopping_bag', sort_order: 90 },
  { name: 'Clothing', kind: 'expense', group_name: 'Shopping', icon: 'checkroom', sort_order: 91 },
  { name: 'Electronics & Gadgets', kind: 'expense', group_name: 'Shopping', icon: 'devices', sort_order: 92 },
  { name: 'Gifts & Celebrations', kind: 'expense', group_name: 'Shopping', icon: 'card_giftcard', sort_order: 93 },
  // Fun & Travel
  { name: 'Entertainment', kind: 'expense', group_name: 'Fun & Travel', icon: 'movie', sort_order: 95 },
  { name: 'Subscriptions & OTT', kind: 'expense', group_name: 'Fun & Travel', icon: 'subscriptions', sort_order: 96 },
  { name: 'Hobbies', kind: 'expense', group_name: 'Fun & Travel', icon: 'palette', sort_order: 97 },
  { name: 'Travel & Holidays', kind: 'expense', group_name: 'Fun & Travel', icon: 'flight', sort_order: 98 },
  // Personal & Giving
  { name: 'Personal Care & Salon', kind: 'expense', group_name: 'Personal & Giving', icon: 'spa', sort_order: 100 },
  { name: 'Religious & Festivals', kind: 'expense', group_name: 'Personal & Giving', icon: 'temple_hindu', sort_order: 101 },
  { name: 'Donations & Charity', kind: 'expense', group_name: 'Personal & Giving', icon: 'volunteer_activism', sort_order: 102 },
  // Taxes & Fees
  { name: 'Income Tax', kind: 'expense', group_name: 'Taxes & Fees', icon: 'receipt_long', sort_order: 105 },
  { name: 'Property & Other Taxes', kind: 'expense', group_name: 'Taxes & Fees', icon: 'gavel', sort_order: 106 },
  { name: 'Bank Charges', kind: 'expense', group_name: 'Taxes & Fees', icon: 'account_balance_wallet', sort_order: 107 },
  // Other
  { name: 'Cash Withdrawal', kind: 'expense', group_name: 'Other', icon: 'atm', sort_order: 110 },
  { name: 'Miscellaneous', kind: 'expense', group_name: 'Other', icon: 'more_horiz', sort_order: 111 },
  // Income
  { name: 'Salary', kind: 'income', group_name: 'Work', icon: 'work', sort_order: 200 },
  { name: 'Bonus', kind: 'income', group_name: 'Work', icon: 'star', sort_order: 201 },
  { name: 'Business Income', kind: 'income', group_name: 'Work', icon: 'storefront', sort_order: 202 },
  { name: 'Freelance & Side Income', kind: 'income', group_name: 'Work', icon: 'laptop', sort_order: 203 },
  { name: 'Reimbursements', kind: 'income', group_name: 'Work', icon: 'receipt', sort_order: 204 },
  { name: 'Interest Income', kind: 'income', group_name: 'Investments', icon: 'savings', sort_order: 210 },
  { name: 'Dividends', kind: 'income', group_name: 'Investments', icon: 'pie_chart', sort_order: 211 },
  { name: 'Capital Gains', kind: 'income', group_name: 'Investments', icon: 'trending_up', sort_order: 212 },
  { name: 'Rental Income', kind: 'income', group_name: 'Investments', icon: 'house', sort_order: 213 },
  { name: 'Pension', kind: 'income', group_name: 'Other income', icon: 'elderly', sort_order: 219 },
  { name: 'Refunds & Cashback', kind: 'income', group_name: 'Other income', icon: 'undo', sort_order: 220 },
  { name: 'Gifts Received', kind: 'income', group_name: 'Other income', icon: 'redeem', sort_order: 221 },
  { name: 'Tax Refund', kind: 'income', group_name: 'Other income', icon: 'request_quote', sort_order: 222 },
  { name: 'Family Contribution', kind: 'income', group_name: 'Other income', icon: 'diversity_3', sort_order: 223 },
  { name: 'Other Income', kind: 'income', group_name: 'Other income', icon: 'add_circle_outline', sort_order: 224 },
]

export const DEFAULT_EXPENSE_CATEGORIES: readonly string[] = DEFAULT_CATEGORY_SEEDS.filter(
  (c) => c.kind === 'expense',
).map((c) => c.name)

export const DEFAULT_INCOME_CATEGORIES: readonly string[] = DEFAULT_CATEGORY_SEEDS.filter(
  (c) => c.kind === 'income',
).map((c) => c.name)

/**
 * Fallback hierarchical category rows matching the database default list, used
 * when a workspace has no rows in `public.categories` yet.
 */
export function buildDefaultCategoryRows(kind?: CategoryKind): CategoryRow[] {
  const seeds = kind ? DEFAULT_CATEGORY_SEEDS.filter((c) => c.kind === kind) : DEFAULT_CATEGORY_SEEDS
  return seeds.map((seed) => ({
    id: `default:${seed.kind}:${seed.name.toLowerCase()}`,
    household_id: '',
    name: seed.name,
    kind: seed.kind,
    group_name: seed.group_name,
    icon: seed.icon,
    sort_order: seed.sort_order,
    is_default: true,
    is_active: true,
    created_by: null,
    created_at: '',
  }))
}

/**
 * Trimmed lowercase match key matching Flutter's `categoryKey()` in
 * frontend/app/lib/models/finance_category.dart.
 */
export function categoryKey(name: string): string {
  return name.trim().toLowerCase()
}

/**
 * Filters categories by kind (and active state unless includeHidden is true),
 * sorted by `sort_order` ascending then `name` case-insensitively.
 */
export function categoriesOfKind(
  all: CategoryRow[],
  kind: CategoryKind,
  options: { includeHidden?: boolean } = {},
): CategoryRow[] {
  const { includeHidden = false } = options
  return all
    .filter((c) => c.kind === kind && (includeHidden || c.is_active))
    .slice()
    .sort((a, b) => {
      const byOrder = a.sort_order - b.sort_order
      if (byOrder !== 0) return byOrder
      return a.name.toLowerCase().localeCompare(b.name.toLowerCase())
    })
}

/**
 * Groups sorted categories by `group_name` (Main Category), preserving display
 * order (first appearance / lowest sort_order per group). Categories without a
 * group are placed under 'Other', matching Flutter's `groupCategories()`.
 */
export function groupCategories(sorted: CategoryRow[]): CategoryGroup[] {
  const groups = new Map<string, CategoryRow[]>()
  for (const category of sorted) {
    const rawGroup = (category.group_name ?? '').trim()
    const groupName = rawGroup || 'Other'
    const existing = groups.get(groupName)
    if (existing) {
      existing.push(category)
    } else {
      groups.set(groupName, [category])
    }
  }
  return Array.from(groups.entries()).map(([name, items]) => ({ name, items }))
}

/**
 * Case-insensitive search across both subcategory `name` and main category `group_name`.
 */
export function searchCategories(list: CategoryRow[], query: string): CategoryRow[] {
  const q = categoryKey(query)
  if (!q) return list
  return list.filter(
    (c) => categoryKey(c.name).includes(q) || categoryKey(c.group_name ?? '').includes(q),
  )
}

export function categoryNameExists(
  all: CategoryRow[],
  name: string,
  kind: CategoryKind,
): boolean {
  const key = categoryKey(name)
  return all.some((c) => c.kind === kind && categoryKey(c.name) === key)
}

export function findCategoryGroup(
  categories: CategoryRow[],
  name: string,
): string | null {
  const key = categoryKey(name)
  if (!key) return null
  const match = categories.find((c) => categoryKey(c.name) === key)
  if (!match) return null
  const trimmed = (match.group_name ?? '').trim()
  return trimmed || 'Other'
}

/**
 * Ranks category names by the current user's non-reversal entries over the last
 * 90 IST days, matching UsageRanking.fromRows in
 * frontend/app/lib/models/usage_ranking.dart.
 */
export function rankCategoryNamesByUsage(
  transactions: TransactionRow[],
  kind: CategoryKind,
  availableNames: string[],
  userId: string | undefined,
  limit = 6,
): string[] {
  if (!userId) return availableNames.slice(0, limit)

  const sinceIso = shiftIsoDate(todayIstIso(), -90)
  const counts = new Map<string, number>()
  const latestDate = new Map<string, string>()

  for (const tx of transactions) {
    if (tx.reversal_of_id !== null) continue
    if (tx.created_by !== userId) continue
    if (tx.transaction_type !== kind) continue
    if (!tx.transaction_date || tx.transaction_date < sinceIso) continue
    const key = categoryKey(tx.category_name)
    if (!key) continue
    counts.set(key, (counts.get(key) ?? 0) + 1)
    const prev = latestDate.get(key) ?? ''
    if (tx.transaction_date > prev) {
      latestDate.set(key, tx.transaction_date)
    }
  }

  return availableNames
    .slice()
    .sort((a, b) => {
      const ka = categoryKey(a)
      const kb = categoryKey(b)
      const ca = counts.get(ka) ?? 0
      const cb = counts.get(kb) ?? 0
      if (cb !== ca) return cb - ca
      const da = latestDate.get(ka) ?? ''
      const db = latestDate.get(kb) ?? ''
      if (db !== da) return db.localeCompare(da)
      return 0
    })
    .slice(0, limit)
}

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
              'id, household_id, transaction_type, account_id, transfer_account_id, amount_minor, currency_code, category_name, description, transaction_date, reversal_of_id, reversal_reason, created_by, created_at',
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
