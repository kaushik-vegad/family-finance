import { useQuery, useQueryClient } from '@tanstack/react-query'
import {
  AlertCircle,
  CheckCircle2,
  ChevronLeft,
  ChevronRight,
  Copy,
  Loader2,
  Pencil,
  PiggyBank,
  Plus,
  Repeat,
  Trash2,
  Wallet,
  X,
} from 'lucide-react'
import { useEffect, useId, useMemo, useState, type FormEvent } from 'react'
import { CategoryPicker } from '../components/CategoryPicker'
import { useAuth } from '../contexts/AuthContext'
import { useWorkspace, workspaceQueryKeys } from '../contexts/WorkspaceContext'
import {
  BUDGET_GROUPS,
  averageMonthlySpend,
  budgetGroupLabel,
  budgetGroupNote,
  budgetGroupOf,
  guessBudgetGroup,
  rolloverCarry,
  suggestedBudgetMinor,
  type BudgetMonthRecord,
  type BudgetSpendRow,
} from '../lib/budgetInsights'
import type { BudgetGroup, Database, PlanScope } from '../lib/database.types'
import { currentMonthStartIst, daysInMonth, formatIsoDate, istDayOfMonth } from '../lib/dateUtils'
import { currencySymbol, formatMoney } from '../lib/moneyFormat'
import { supabase } from '../lib/supabase'
import {
  buildDefaultCategoryRows,
  categoriesOfKind,
  categoryKey,
  rankCategoryNamesByUsage,
  useWorkspaceCategories,
  useWorkspaceTransactions,
  type CategoryRow,
} from '../lib/workspaceData'

type BudgetCoreRow = Pick<
  Database['public']['Tables']['budgets']['Row'],
  | 'id'
  | 'household_id'
  | 'category_name'
  | 'currency_code'
  | 'limit_minor'
  | 'month_start'
  | 'plan_scope'
  | 'owner_user_id'
  | 'rollover_enabled'
  | 'budget_group'
  | 'target_minor'
  | 'target_date'
  | 'created_by'
  | 'created_at'
>

type IncomePlanRow = Database['public']['Tables']['income_plans']['Row']

interface CategorySpendSummary {
  label: string
  amountMinor: number
  count: number
}

interface BudgetRowView {
  budget: BudgetCoreRow
  group: BudgetGroup
  limitMinor: number
  carryMinor: number
  availableMinor: number
  spentMinor: number
  remainingMinor: number
  avgMinor: number | null
  txCount: number
  ratio: number
  isOver: boolean
  isHeadingOver: boolean
}

const monthLabelFormatter = new Intl.DateTimeFormat('en-IN', {
  month: 'long',
  year: 'numeric',
})

function shiftMonth(month: Date, delta: number): Date {
  return new Date(month.getFullYear(), month.getMonth() + delta, 1)
}

function toMonthPrefix(month: Date): string {
  const year = month.getFullYear()
  const monthNumber = String(month.getMonth() + 1).padStart(2, '0')
  return `${year}-${monthNumber}`
}

function toMonthStartIso(month: Date): string {
  return `${toMonthPrefix(month)}-01`
}

function isSameMonth(a: Date, b: Date): boolean {
  return a.getFullYear() === b.getFullYear() && a.getMonth() === b.getMonth()
}

function normalizeCategory(value: string): string {
  const trimmed = value.trim()
  return (trimmed || 'Uncategorised').toLowerCase()
}

function formatPlainAmount(minor: number): string {
  return minor % 100 === 0 ? String(Math.trunc(minor / 100)) : (minor / 100).toFixed(2)
}

function parseAmountMinor(raw: string): number | null {
  const cleaned = raw.replace(/,/g, '').trim()
  if (!cleaned) return null
  const value = Number(cleaned)
  if (!Number.isFinite(value) || value <= 0) return null
  return Math.round(value * 100)
}

function extractErrorCode(error: unknown): string | undefined {
  if (typeof error === 'object' && error !== null && 'code' in error) {
    const code = (error as { code?: unknown }).code
    return typeof code === 'string' ? code : undefined
  }
  return undefined
}

function extractErrorMessage(error: unknown, fallback: string): string {
  if (error instanceof Error && error.message.trim()) return error.message
  if (typeof error === 'object' && error !== null && 'message' in error) {
    const message = (error as { message?: unknown }).message
    if (typeof message === 'string' && message.trim()) return message
  }
  return fallback
}

interface BudgetFormDrawerProps {
  open: boolean
  mode: 'create' | 'edit'
  initialCategory: string
  initialLimitMinor: number | null
  editingBudget: BudgetCoreRow | null
  monthStart: string
  monthLabel: string
  baseCurrency: string
  planScope: PlanScope
  workspaceId: string | undefined
  userId: string | undefined
  existingBudgets: BudgetCoreRow[]
  spendingByCategory: Map<string, CategorySpendSummary>
  threeMonthAverages: Map<string, number>
  expenseCategories: CategoryRow[]
  suggestedCategoryNames: string[]
  canCreateCategory: boolean
  onClose: () => void
  onSaved: (message: string) => void
}

function BudgetFormDrawer({
  open,
  mode,
  initialCategory,
  initialLimitMinor,
  editingBudget,
  monthStart,
  monthLabel,
  baseCurrency,
  planScope,
  workspaceId,
  userId,
  existingBudgets,
  spendingByCategory,
  threeMonthAverages,
  expenseCategories,
  suggestedCategoryNames,
  canCreateCategory,
  onClose,
  onSaved,
}: BudgetFormDrawerProps) {
  const queryClient = useQueryClient()

  const titleId = useId()
  const categoryInputId = useId()
  const amountInputId = useId()

  const [categoryText, setCategoryText] = useState('')
  const [amountText, setAmountText] = useState('')
  const [budgetGroup, setBudgetGroup] = useState<BudgetGroup>('flexible')
  const [rolloverEnabled, setRolloverEnabled] = useState(false)
  const [targetText, setTargetText] = useState('')
  const [targetDate, setTargetDate] = useState('')
  const [submitting, setSubmitting] = useState(false)
  const [formError, setFormError] = useState<string | null>(null)

  useEffect(() => {
    if (!open) return
    setCategoryText(initialCategory)
    setAmountText(initialLimitMinor !== null ? formatPlainAmount(initialLimitMinor) : '')
    if (editingBudget) {
      setBudgetGroup(budgetGroupOf(editingBudget.budget_group))
      setRolloverEnabled(Boolean(editingBudget.rollover_enabled))
      setTargetText(
        editingBudget.target_minor != null ? formatPlainAmount(Number(editingBudget.target_minor)) : '',
      )
      setTargetDate(editingBudget.target_date ?? '')
    } else {
      const guessed = initialCategory ? guessBudgetGroup(initialCategory) : 'flexible'
      setBudgetGroup(guessed)
      setRolloverEnabled(guessed === 'occasional')
      setTargetText('')
      setTargetDate('')
    }
    setSubmitting(false)
    setFormError(null)
  }, [open, initialCategory, initialLimitMinor, editingBudget])

  useEffect(() => {
    if (!open) return
    const previousOverflow = document.body.style.overflow
    document.body.style.overflow = 'hidden'

    const handleKeyDown = (event: KeyboardEvent) => {
      if (event.key === 'Escape' && !submitting) {
        onClose()
      }
    }

    document.addEventListener('keydown', handleKeyDown)
    return () => {
      document.body.style.overflow = previousOverflow
      document.removeEventListener('keydown', handleKeyDown)
    }
  }, [open, submitting, onClose])

  if (!open) return null

  const symbol = currencySymbol(baseCurrency).trim()
  const cleanedAmount = amountText.replace(/,/g, '').trim()
  const numericAmount = cleanedAmount ? Number(cleanedAmount) : Number.NaN
  const limitMinor = parseAmountMinor(amountText)
  const amountTooLarge = Number.isFinite(numericAmount) && numericAmount > 1e13

  const trimmedCategory = categoryText.trim()
  const matchedSpend = trimmedCategory
    ? spendingByCategory.get(normalizeCategory(trimmedCategory))
    : undefined
  const matchedAvgMinor = trimmedCategory
    ? threeMonthAverages.get(normalizeCategory(trimmedCategory)) ?? null
    : null
  const suggestedLimitMinor = matchedAvgMinor ? suggestedBudgetMinor(matchedAvgMinor) : 0

  const handleSubmit = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault()
    if (submitting) return

    if (!supabase || !workspaceId || !userId) {
      setFormError('Workspace or session is not ready. Please try again.')
      return
    }
    if (trimmedCategory.length === 0 || trimmedCategory.length > 80) {
      setFormError('Enter a category name (up to 80 characters).')
      return
    }
    if (limitMinor === null || limitMinor <= 0) {
      setFormError('Enter a monthly limit greater than zero.')
      return
    }
    if (amountTooLarge) {
      setFormError('That amount is too large.')
      return
    }

    const parsedTargetMinor =
      budgetGroup === 'occasional' && targetText.trim() ? parseAmountMinor(targetText) : null
    if (budgetGroup === 'occasional' && targetText.trim() && (parsedTargetMinor === null || parsedTargetMinor <= 0)) {
      setFormError('Enter a target amount greater than zero, or leave it blank.')
      return
    }

    const key = normalizeCategory(trimmedCategory)
    const duplicate = existingBudgets.some(
      (row) => row.id !== editingBudget?.id && normalizeCategory(row.category_name) === key,
    )
    if (duplicate) {
      setFormError(`A budget for "${trimmedCategory}" already exists for ${monthLabel}.`)
      return
    }

    setSubmitting(true)
    setFormError(null)

    try {
      const extraFields = {
        rollover_enabled: rolloverEnabled,
        budget_group: budgetGroup,
        target_minor: budgetGroup === 'occasional' ? parsedTargetMinor : null,
        target_date: budgetGroup === 'occasional' && targetDate.trim() ? targetDate.trim() : null,
      }

      if (mode === 'edit' && editingBudget) {
        const { error } = await supabase
          .from('budgets')
          .update({
            category_name: trimmedCategory,
            limit_minor: limitMinor,
            ...extraFields,
          })
          .eq('id', editingBudget.id)
        if (error) throw error
      } else {
        const { error } = await supabase.from('budgets').insert({
          household_id: workspaceId,
          category_name: trimmedCategory,
          currency_code: baseCurrency,
          limit_minor: limitMinor,
          month_start: monthStart,
          plan_scope: planScope,
          owner_user_id: planScope === 'personal' ? userId : null,
          created_by: userId,
          ...extraFields,
        })
        if (error) throw error
      }

      await Promise.all([
        queryClient.invalidateQueries({
          queryKey: workspaceQueryKeys.dashboard(workspaceId),
        }),
        queryClient.invalidateQueries({
          queryKey: workspaceQueryKeys.transactions(workspaceId),
        }),
      ])

      onSaved(
        mode === 'edit'
          ? `Updated ${trimmedCategory} budget for ${monthLabel}.`
          : `Added ${trimmedCategory} budget for ${monthLabel}.`,
      )
      onClose()
    } catch (error) {
      if (extractErrorCode(error) === '23505') {
        setFormError(`A budget for "${trimmedCategory}" already exists for ${monthLabel}.`)
      } else {
        setFormError(extractErrorMessage(error, 'Could not save budget. Please try again.'))
      }
    } finally {
      setSubmitting(false)
    }
  }

  return (
    <div
      className="fixed inset-0 z-50 flex justify-end"
      role="dialog"
      aria-modal="true"
      aria-labelledby={titleId}
    >
      <div
        className="fixed inset-0 bg-ink/30 backdrop-blur-[2px] transition-opacity"
        onClick={() => {
          if (!submitting) onClose()
        }}
        aria-hidden="true"
      />

      <div className="relative z-10 flex h-full w-full max-w-md flex-col bg-white shadow-2xl">
        <div className="gradient-primary h-1 shrink-0" />

        <div className="flex items-start justify-between gap-3 border-b border-outline px-6 py-5">
          <div>
            <p className="text-[11px] font-extrabold tracking-[0.08em] text-violet-accent uppercase">
              {monthLabel}
            </p>
            <h2 id={titleId} className="mt-1 text-xl font-semibold tracking-tight text-ink">
              {mode === 'edit' ? 'Edit budget' : 'Add budget'}
            </h2>
            <p className="mt-0.5 text-xs text-ink-soft">
              {planScope === 'personal' ? 'Personal plan' : 'Shared family plan'} · {baseCurrency}
            </p>
          </div>
          <button
            type="button"
            onClick={onClose}
            disabled={submitting}
            aria-label="Close budget form"
            className="flex h-9 w-9 shrink-0 items-center justify-center rounded-full border border-outline text-ink-soft transition hover:bg-canvas hover:text-ink disabled:opacity-50"
          >
            <X className="h-4 w-4" />
          </button>
        </div>

        <form onSubmit={(event) => void handleSubmit(event)} className="flex flex-1 flex-col overflow-y-auto">
          <div className="flex-1 space-y-5 px-6 py-6">
            <div>
              <label
                htmlFor={categoryInputId}
                className="mb-1.5 block text-xs font-bold tracking-[0.06em] text-ink-soft uppercase"
              >
                Category
              </label>
              <CategoryPicker
                id={categoryInputId}
                categories={expenseCategories}
                kind="expense"
                value={categoryText}
                onChange={(nextName) => {
                  setCategoryText(nextName)
                  if (formError) setFormError(null)
                }}
                suggestedNames={suggestedCategoryNames}
                canCreate={canCreateCategory}
                workspaceId={workspaceId}
                userId={userId}
                placeholder="Choose an expense category"
              />
              {matchedSpend && (
                <p className="mt-1.5 text-xs font-medium text-ink-soft tabular-nums">
                  Spent so far in {monthLabel}:{' '}
                  <span className="font-semibold text-ink">
                    {formatMoney(matchedSpend.amountMinor, baseCurrency)}
                  </span>{' '}
                  ({matchedSpend.count} {matchedSpend.count === 1 ? 'entry' : 'entries'})
                </p>
              )}
            </div>

            <div>
              <label
                htmlFor={amountInputId}
                className="mb-1.5 block text-xs font-bold tracking-[0.06em] text-ink-soft uppercase"
              >
                Monthly limit
              </label>
              <div className="input-surface flex flex-wrap items-center gap-2 px-4 py-3">
                <span
                  aria-hidden="true"
                  className="shrink-0 select-none text-lg font-extrabold leading-none text-ink-soft"
                >
                  {symbol}
                </span>
                <input
                  id={amountInputId}
                  type="text"
                  inputMode="decimal"
                  placeholder="0.00"
                  value={amountText}
                  onChange={(event) => {
                    setAmountText(event.target.value)
                    if (formError) setFormError(null)
                  }}
                  className="min-w-[120px] flex-1 bg-transparent text-lg font-bold leading-none tracking-tight text-ink outline-none placeholder:text-[#8f8db4] tabular-nums"
                />
              </div>
              {amountTooLarge && (
                <p className="mt-1.5 text-xs font-medium text-negative">That amount is too large.</p>
              )}
              {matchedAvgMinor !== null && matchedAvgMinor > 0 && (
                <div className="mt-2 flex flex-wrap items-center justify-between gap-2 text-xs text-ink-soft">
                  <span>
                    3-month avg:{' '}
                    <span className="font-semibold text-ink tabular-nums">
                      {formatMoney(matchedAvgMinor, baseCurrency)}
                    </span>
                  </span>
                  {suggestedLimitMinor > 0 && (
                    <button
                      type="button"
                      onClick={() => setAmountText(formatPlainAmount(suggestedLimitMinor))}
                      className="font-semibold text-violet-accent hover:underline"
                    >
                      Use suggested ({formatMoney(suggestedLimitMinor, baseCurrency)})
                    </button>
                  )}
                </div>
              )}
              {matchedSpend && limitMinor !== null && !amountTooLarge && (
                <p
                  className={`mt-1.5 text-xs font-medium tabular-nums ${
                    matchedSpend.amountMinor > limitMinor ? 'text-negative' : 'text-positive'
                  }`}
                >
                  {matchedSpend.amountMinor > limitMinor
                    ? `Over limit by ${formatMoney(matchedSpend.amountMinor - limitMinor, baseCurrency)}`
                    : `${formatMoney(limitMinor - matchedSpend.amountMinor, baseCurrency)} remaining this month`}
                </p>
              )}
            </div>

            <div>
              <p className="mb-1.5 block text-xs font-bold tracking-[0.06em] text-ink-soft uppercase">
                Group
              </p>
              <div className="grid grid-cols-3 gap-2">
                {BUDGET_GROUPS.map((group) => (
                  <button
                    key={group}
                    type="button"
                    onClick={() => {
                      setBudgetGroup(group)
                      if (group === 'occasional' && !rolloverEnabled) {
                        setRolloverEnabled(true)
                      }
                    }}
                    className={`rounded-2xl border px-2.5 py-2 text-left transition ${
                      budgetGroup === group
                        ? 'border-violet-accent bg-violet-50/80'
                        : 'border-outline bg-white hover:bg-canvas/60'
                    }`}
                  >
                    <p className="text-xs font-bold text-ink">{budgetGroupLabel(group)}</p>
                    <p className="text-[10px] text-ink-soft">{budgetGroupNote(group)}</p>
                  </button>
                ))}
              </div>
            </div>

            {budgetGroup === 'occasional' && (
              <div className="grid grid-cols-2 gap-3 rounded-2xl border border-outline bg-canvas/50 p-3.5">
                <div>
                  <label className="mb-1 block text-[11px] font-semibold text-ink-soft">
                    Target amount (optional)
                  </label>
                  <input
                    type="text"
                    inputMode="decimal"
                    value={targetText}
                    onChange={(e) => setTargetText(e.target.value)}
                    placeholder="e.g. 50000"
                    className="input-surface text-xs"
                  />
                </div>
                <div>
                  <label className="mb-1 block text-[11px] font-semibold text-ink-soft">
                    Target date (optional)
                  </label>
                  <input
                    type="date"
                    value={targetDate}
                    onChange={(e) => setTargetDate(e.target.value)}
                    className="input-surface text-xs"
                  />
                </div>
              </div>
            )}

            <label className="flex cursor-pointer items-start justify-between gap-3 rounded-2xl border border-outline bg-white p-3.5">
              <div>
                <p className="text-xs font-bold text-ink">Roll over unused balance</p>
                <p className="mt-0.5 text-[11px] text-ink-soft">
                  Carries what is left (or overspent) into next month.
                </p>
              </div>
              <input
                type="checkbox"
                checked={rolloverEnabled}
                onChange={(e) => setRolloverEnabled(e.target.checked)}
                className="mt-0.5 h-4 w-4 accent-violet-accent"
              />
            </label>

            {formError && (
              <div className="flex items-start gap-2 rounded-2xl border border-rose-200 bg-rose-50 px-3.5 py-3 text-xs font-medium text-negative">
                <AlertCircle className="mt-0.5 h-4 w-4 shrink-0" />
                <span>{formError}</span>
              </div>
            )}
          </div>

          <div className="flex items-center justify-end gap-2.5 border-t border-outline bg-canvas/40 px-6 py-4">
            <button
              type="button"
              onClick={onClose}
              disabled={submitting}
              className="rounded-full border border-outline bg-white px-4 py-2 text-sm font-semibold text-ink transition hover:bg-canvas disabled:opacity-50"
            >
              Cancel
            </button>
            <button
              type="submit"
              disabled={submitting}
              className="btn-gradient inline-flex items-center gap-1.5 rounded-full px-5 py-2 text-sm font-semibold"
            >
              {submitting && <Loader2 className="h-4 w-4 animate-spin" />}
              <span>{mode === 'edit' ? 'Save changes' : 'Save budget'}</span>
            </button>
          </div>
        </form>
      </div>
    </div>
  )
}

export function BudgetPage() {
  const { user } = useAuth()
  const { activeWorkspace, memberRole } = useWorkspace()
  const queryClient = useQueryClient()

  const workspaceId = activeWorkspace?.id
  const baseCurrency = activeWorkspace?.base_currency ?? 'INR'
  const isFamilyWorkspace = activeWorkspace?.workspace_type === 'family'
  const [familyScopeChoice, setFamilyScopeChoice] = useState<PlanScope>('family')
  const planScope: PlanScope = isFamilyWorkspace ? familyScopeChoice : 'personal'

  const currentMonth = useMemo(() => currentMonthStartIst(), [])
  const [selectedMonth, setSelectedMonth] = useState<Date>(() => currentMonthStartIst())

  const monthStart = toMonthStartIso(selectedMonth)
  const monthPrefix = toMonthPrefix(selectedMonth)
  const monthLabel = monthLabelFormatter.format(selectedMonth)
  const isCurrentMonth = isSameMonth(selectedMonth, currentMonth)

  const canEdit = memberRole !== null && memberRole !== 'viewer'
  const canDeleteFamily = memberRole === 'owner' || memberRole === 'admin'

  const canDeleteBudget = (row: BudgetCoreRow): boolean => {
    if (row.plan_scope === 'personal' && row.owner_user_id === user?.id) return true
    return canDeleteFamily
  }

  const [drawerOpen, setDrawerOpen] = useState(false)
  const [drawerMode, setDrawerMode] = useState<'create' | 'edit'>('create')
  const [editingBudget, setEditingBudget] = useState<BudgetCoreRow | null>(null)
  const [initialCategory, setInitialCategory] = useState('')
  const [initialLimitMinor, setInitialLimitMinor] = useState<number | null>(null)

  const [confirmDeleteId, setConfirmDeleteId] = useState<string | null>(null)
  const [deletingId, setDeletingId] = useState<string | null>(null)
  const [copying, setCopying] = useState(false)
  const [incomeModalOpen, setIncomeModalOpen] = useState(false)
  const [incomeText, setIncomeText] = useState('')
  const [savingIncome, setSavingIncome] = useState(false)
  const [actionFeedback, setActionFeedback] = useState<{
    tone: 'success' | 'error'
    message: string
  } | null>(null)

  useEffect(() => {
    setDrawerOpen(false)
    setEditingBudget(null)
    setConfirmDeleteId(null)
    setDeletingId(null)
    setIncomeModalOpen(false)
    setActionFeedback(null)
  }, [workspaceId])

  useEffect(() => {
    setConfirmDeleteId(null)
  }, [monthStart])

  const historyStartIso = toMonthStartIso(shiftMonth(selectedMonth, -12))

  const budgetsQuery = useQuery<BudgetCoreRow[]>({
    queryKey: [...workspaceQueryKeys.dashboard(workspaceId ?? ''), 'budgets', monthStart],
    enabled: Boolean(supabase && workspaceId),
    queryFn: async () => {
      if (!supabase || !workspaceId) return []
      const { data, error } = await supabase
        .from('budgets')
        .select(
          'id, household_id, category_name, currency_code, limit_minor, month_start, plan_scope, owner_user_id, rollover_enabled, budget_group, target_minor, target_date, created_by, created_at',
        )
        .eq('household_id', workspaceId)
        .eq('month_start', monthStart)
        .order('category_name', { ascending: true })
      if (error) throw error
      return data ?? []
    },
  })

  const budgetHistoryQuery = useQuery<
    Pick<BudgetCoreRow, 'category_name' | 'currency_code' | 'month_start' | 'plan_scope' | 'owner_user_id' | 'limit_minor' | 'rollover_enabled'>[]
  >({
    queryKey: [...workspaceQueryKeys.dashboard(workspaceId ?? ''), 'budgets-history', monthStart],
    enabled: Boolean(supabase && workspaceId),
    queryFn: async () => {
      if (!supabase || !workspaceId) return []
      const { data, error } = await supabase
        .from('budgets')
        .select('category_name, currency_code, month_start, plan_scope, owner_user_id, limit_minor, rollover_enabled')
        .eq('household_id', workspaceId)
        .gte('month_start', historyStartIso)
        .lt('month_start', monthStart)
      if (error) throw error
      return data ?? []
    },
  })

  const incomePlanQuery = useQuery<IncomePlanRow | null>({
    queryKey: [...workspaceQueryKeys.dashboard(workspaceId ?? ''), 'income_plans', monthStart, baseCurrency, planScope],
    enabled: Boolean(supabase && workspaceId),
    queryFn: async () => {
      if (!supabase || !workspaceId) return null
      let query = supabase
        .from('income_plans')
        .select('*')
        .eq('household_id', workspaceId)
        .eq('month_start', monthStart)
        .eq('currency_code', baseCurrency)
        .eq('plan_scope', planScope)
      if (planScope === 'personal' && user?.id) {
        query = query.eq('owner_user_id', user.id)
      }
      const { data, error } = await query.maybeSingle()
      if (error) return null
      return data
    },
  })

  const {
    data: txData,
    isLoading: txLoading,
    error: txError,
    refetch: refetchTransactions,
  } = useWorkspaceTransactions(workspaceId)

  const transactions = txData?.transactions ?? []
  const reversedIds = txData?.reversedIds ?? new Set<string>()

  const scopedBudgets = useMemo(
    () =>
      (budgetsQuery.data ?? []).filter(
        (row) =>
          row.currency_code === baseCurrency && (row.plan_scope ?? 'family') === planScope,
      ),
    [budgetsQuery.data, baseCurrency, planScope],
  )

  const spendingByCategory = useMemo(() => {
    const totals = new Map<string, CategorySpendSummary>()
    for (const tx of transactions) {
      if (tx.transaction_type !== 'expense') continue
      if (tx.currency_code !== baseCurrency) continue
      if (!tx.transaction_date.startsWith(monthPrefix)) continue
      if (reversedIds.has(tx.id) || tx.reversal_of_id !== null) continue

      const rawCategory = tx.category_name?.trim() ?? ''
      const label = rawCategory || 'Uncategorised'
      const key = normalizeCategory(label)
      const amount = Math.abs(Number(tx.amount_minor ?? 0))
      const existing = totals.get(key)
      if (existing) {
        existing.amountMinor += amount
        existing.count += 1
      } else {
        totals.set(key, { label, amountMinor: amount, count: 1 })
      }
    }
    return totals
  }, [transactions, baseCurrency, monthPrefix, reversedIds])

  // Previous 3 calendar months spend for averageMonthlySpend & suggestions
  const threeMonthAverages = useMemo(() => {
    const prevPrefixes = new Set([
      toMonthPrefix(shiftMonth(selectedMonth, -1)),
      toMonthPrefix(shiftMonth(selectedMonth, -2)),
      toMonthPrefix(shiftMonth(selectedMonth, -3)),
    ])
    const rows: BudgetSpendRow[] = []
    for (const tx of transactions) {
      if (tx.transaction_type !== 'expense') continue
      if (tx.currency_code !== baseCurrency) continue
      if (reversedIds.has(tx.id) || tx.reversal_of_id !== null) continue
      const mk = tx.transaction_date.slice(0, 7)
      if (!prevPrefixes.has(mk)) continue
      rows.push({
        category: tx.category_name?.trim() || 'Uncategorised',
        amountMinor: Math.abs(Number(tx.amount_minor ?? 0)),
        monthKey: mk,
      })
    }
    return averageMonthlySpend(rows)
  }, [transactions, baseCurrency, selectedMonth, reversedIds])

  // Historical spend by normalised category -> monthKey for rolloverCarry
  const spendByCatMonth = useMemo(() => {
    const map = new Map<string, Map<string, number>>()
    for (const tx of transactions) {
      if (tx.transaction_type !== 'expense') continue
      if (tx.currency_code !== baseCurrency) continue
      if (reversedIds.has(tx.id) || tx.reversal_of_id !== null) continue
      const mk = tx.transaction_date.slice(0, 7)
      const key = normalizeCategory(tx.category_name || 'Uncategorised')
      let byMonth = map.get(key)
      if (!byMonth) {
        byMonth = new Map()
        map.set(key, byMonth)
      }
      byMonth.set(mk, (byMonth.get(mk) ?? 0) + Math.abs(Number(tx.amount_minor ?? 0)))
    }
    return map
  }, [transactions, baseCurrency, reversedIds])

  const historyRecordsByCat = useMemo(() => {
    const map = new Map<string, Map<string, BudgetMonthRecord>>()
    for (const row of budgetHistoryQuery.data ?? []) {
      if (row.currency_code !== baseCurrency) continue
      if ((row.plan_scope ?? 'family') !== planScope) continue
      if (planScope === 'personal' && row.owner_user_id !== user?.id) continue
      const key = normalizeCategory(row.category_name)
      const mk = row.month_start.slice(0, 7)
      let byMonth = map.get(key)
      if (!byMonth) {
        byMonth = new Map()
        map.set(key, byMonth)
      }
      byMonth.set(mk, {
        limit: Number(row.limit_minor ?? 0),
        rollover: Boolean(row.rollover_enabled),
      })
    }
    return map
  }, [budgetHistoryQuery.data, baseCurrency, planScope, user?.id])

  const categoriesQuery = useWorkspaceCategories(workspaceId, { autoSeed: canEdit })
  const workspaceCategories = categoriesQuery.data ?? []

  const expenseCategories = useMemo<CategoryRow[]>(() => {
    const active = categoriesOfKind(workspaceCategories, 'expense')
    const base =
      active.length > 0 ? active : categoriesOfKind(buildDefaultCategoryRows('expense'), 'expense')

    const seen = new Set(base.map((cat) => categoryKey(cat.name)))
    const extras: CategoryRow[] = []

    for (const tx of transactions) {
      if (tx.transaction_type !== 'expense') continue
      const trimmed = tx.category_name.trim()
      if (!trimmed) continue
      const key = categoryKey(trimmed)
      if (seen.has(key)) continue
      seen.add(key)
      extras.push({
        id: `tx:expense:${key}`,
        household_id: workspaceId ?? '',
        name: trimmed,
        kind: 'expense',
        group_name: 'My categories',
        icon: null,
        sort_order: 1000,
        is_default: false,
        is_active: true,
        created_by: null,
        created_at: '',
      })
    }

    extras.sort((a, b) => a.name.toLowerCase().localeCompare(b.name.toLowerCase()))
    return [...base, ...extras]
  }, [transactions, workspaceCategories, workspaceId])

  const suggestedCategoryNames = useMemo(
    () =>
      rankCategoryNamesByUsage(
        transactions,
        'expense',
        expenseCategories.map((cat) => cat.name),
        user?.id,
        6,
      ),
    [transactions, expenseCategories, user?.id],
  )

  const budgetRows = useMemo<BudgetRowView[]>(() => {
    const todayDay = istDayOfMonth()
    const totalDays = daysInMonth(selectedMonth.getFullYear(), selectedMonth.getMonth() + 1)
    const progress = totalDays > 0 ? todayDay / totalDays : 0

    return scopedBudgets.map((budget) => {
      const group = budgetGroupOf(budget.budget_group)
      const normKey = normalizeCategory(budget.category_name)
      const limitMinor = Math.max(0, Number(budget.limit_minor ?? 0))
      const carryMinor = rolloverCarry({
        monthStartIso: monthStart,
        records: historyRecordsByCat.get(normKey) ?? new Map(),
        spent: spendByCatMonth.get(normKey) ?? new Map(),
      })
      const availableMinor = limitMinor + carryMinor
      const spend = spendingByCategory.get(normKey)
      const spentMinor = spend?.amountMinor ?? 0
      const txCount = spend?.count ?? 0
      const remainingMinor = availableMinor - spentMinor
      const ratio = availableMinor > 0 ? spentMinor / availableMinor : spentMinor > 0 ? 1 : 0
      const isOver = spentMinor > availableMinor
      const evenPace = availableMinor * progress
      const projected = progress > 0 ? spentMinor * (totalDays / todayDay) : 0
      const isHeadingOver =
        !isOver &&
        isCurrentMonth &&
        todayDay >= 3 &&
        availableMinor > 0 &&
        spentMinor > evenPace * 1.1 &&
        projected > availableMinor
      return {
        budget,
        group,
        limitMinor,
        carryMinor,
        availableMinor,
        spentMinor,
        remainingMinor,
        avgMinor: threeMonthAverages.get(normKey) ?? null,
        txCount,
        ratio,
        isOver,
        isHeadingOver,
      }
    })
  }, [scopedBudgets, spendingByCategory, isCurrentMonth, selectedMonth, monthStart, historyRecordsByCat, spendByCatMonth, threeMonthAverages])

  const groupedBudgetRows = useMemo(() => {
    return BUDGET_GROUPS.map((group) => ({
      group,
      rows: budgetRows.filter((r) => r.group === group),
    })).filter((section) => section.rows.length > 0)
  }, [budgetRows])

  const unbudgetedCategories = useMemo(() => {
    const budgetedKeys = new Set(scopedBudgets.map((b) => normalizeCategory(b.category_name)))
    const rows: CategorySpendSummary[] = []
    for (const [key, summary] of spendingByCategory.entries()) {
      if (!budgetedKeys.has(key)) {
        rows.push(summary)
      }
    }
    return rows.sort((a, b) => b.amountMinor - a.amountMinor)
  }, [scopedBudgets, spendingByCategory])

  const totals = useMemo(() => {
    let budgetedMinor = 0
    let carryTotalMinor = 0
    let availableMinor = 0
    let spentMinor = 0
    let overBudgetCount = 0
    for (const row of budgetRows) {
      budgetedMinor += row.limitMinor
      carryTotalMinor += row.carryMinor
      availableMinor += row.availableMinor
      spentMinor += row.spentMinor
      if (row.isOver) overBudgetCount += 1
    }
    let unbudgetedMinor = 0
    for (const row of unbudgetedCategories) {
      unbudgetedMinor += row.amountMinor
    }
    return {
      budgetedMinor,
      carryTotalMinor,
      availableMinor,
      spentMinor,
      remainingMinor: availableMinor - spentMinor,
      overBudgetCount,
      unbudgetedMinor,
      overallRatio: availableMinor > 0 ? spentMinor / availableMinor : 0,
    }
  }, [budgetRows, unbudgetedCategories])

  const plannedIncomeMinor = incomePlanQuery.data ? Number(incomePlanQuery.data.planned_minor) : null
  const unplannedIncomeMinor =
    plannedIncomeMinor !== null ? plannedIncomeMinor - totals.budgetedMinor : null

  const openCreateDrawer = (prefillCategory = '') => {
    setDrawerMode('create')
    setEditingBudget(null)
    setInitialCategory(prefillCategory)
    setInitialLimitMinor(null)
    setActionFeedback(null)
    setDrawerOpen(true)
  }

  const openEditDrawer = (row: BudgetCoreRow) => {
    setDrawerMode('edit')
    setEditingBudget(row)
    setInitialCategory(row.category_name)
    setInitialLimitMinor(Number(row.limit_minor ?? 0))
    setActionFeedback(null)
    setDrawerOpen(true)
  }

  const handleCopyLastMonth = async () => {
    if (!supabase || !workspaceId || !user?.id || !canEdit || copying) return
    setCopying(true)
    setActionFeedback(null)
    try {
      const prevStart = toMonthStartIso(shiftMonth(selectedMonth, -1))
      const { data: rows, error } = await supabase
        .from('budgets')
        .select('category_name, currency_code, limit_minor, plan_scope, owner_user_id, rollover_enabled, budget_group, target_minor, target_date')
        .eq('household_id', workspaceId)
        .eq('month_start', prevStart)
      if (error) throw error

      const existing = new Set(scopedBudgets.map((b) => normalizeCategory(b.category_name)))
      const toInsert: Database['public']['Tables']['budgets']['Insert'][] = []
      for (const row of rows ?? []) {
        const scope = row.plan_scope ?? 'family'
        if (row.currency_code !== baseCurrency || scope !== planScope) continue
        if (scope === 'personal' && row.owner_user_id !== user.id) continue
        if (existing.has(normalizeCategory(row.category_name))) continue
        toInsert.push({
          household_id: workspaceId,
          category_name: row.category_name,
          currency_code: baseCurrency,
          limit_minor: row.limit_minor,
          rollover_enabled: Boolean(row.rollover_enabled),
          budget_group: budgetGroupOf(row.budget_group),
          target_minor: row.target_minor,
          target_date: row.target_date,
          month_start: monthStart,
          created_by: user.id,
          plan_scope: scope,
          owner_user_id: scope === 'personal' ? user.id : null,
        })
      }

      if (toInsert.length === 0) {
        setActionFeedback({
          tone: 'success',
          message:
            (rows ?? []).length === 0
              ? 'Last month has no budgets to copy.'
              : "Nothing new to copy. All of last month's categories already have budgets.",
        })
      } else {
        const { error: insertErr } = await supabase.from('budgets').insert(toInsert)
        if (insertErr) throw insertErr
        await queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.dashboard(workspaceId) })
        setActionFeedback({
          tone: 'success',
          message: `Copied ${toInsert.length} ${toInsert.length === 1 ? 'budget' : 'budgets'} from last month.`,
        })
      }
    } catch (error) {
      setActionFeedback({
        tone: 'error',
        message: `Could not copy budgets: ${extractErrorMessage(error, 'Unknown error.')}`,
      })
    } finally {
      setCopying(false)
    }
  }

  const handleSaveIncomePlan = async () => {
    if (!supabase || !workspaceId || !user?.id || !canEdit || savingIncome) return
    const cleaned = incomeText.replace(/,/g, '').trim()
    const num = cleaned ? Number(cleaned) : 0
    if (!Number.isFinite(num) || num < 0 || num > 1e13) {
      setActionFeedback({ tone: 'error', message: 'Enter a valid expected income (0 or more).' })
      return
    }
    const plannedMinor = Math.round(num * 100)
    setSavingIncome(true)
    try {
      const existingPlan = incomePlanQuery.data
      if (existingPlan) {
        const { error } = await supabase
          .from('income_plans')
          .update({ planned_minor: plannedMinor })
          .eq('id', existingPlan.id)
        if (error) throw error
      } else {
        const { error } = await supabase.from('income_plans').insert({
          household_id: workspaceId,
          month_start: monthStart,
          currency_code: baseCurrency,
          planned_minor: plannedMinor,
          plan_scope: planScope,
          owner_user_id: planScope === 'personal' ? user.id : null,
          created_by: user.id,
        })
        if (error) throw error
      }
      await queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.dashboard(workspaceId) })
      setIncomeModalOpen(false)
      setActionFeedback({ tone: 'success', message: 'Income plan saved.' })
    } catch (error) {
      setActionFeedback({
        tone: 'error',
        message: `Could not save income plan: ${extractErrorMessage(error, 'Unknown error.')}`,
      })
    } finally {
      setSavingIncome(false)
    }
  }

  const handleDelete = async (row: BudgetCoreRow) => {
    if (!supabase || !workspaceId || !canDeleteBudget(row) || deletingId) return
    setDeletingId(row.id)
    setActionFeedback(null)

    try {
      const { error } = await supabase.from('budgets').delete().eq('id', row.id)
      if (error) throw error

      setConfirmDeleteId(null)
      await Promise.all([
        queryClient.invalidateQueries({
          queryKey: workspaceQueryKeys.dashboard(workspaceId),
        }),
        queryClient.invalidateQueries({
          queryKey: workspaceQueryKeys.transactions(workspaceId),
        }),
      ])
      setActionFeedback({
        tone: 'success',
        message: `Deleted ${row.category_name} budget for ${monthLabel}.`,
      })
    } catch (error) {
      setActionFeedback({
        tone: 'error',
        message: `Could not delete budget: ${extractErrorMessage(error, 'Unknown error.')}`,
      })
    } finally {
      setDeletingId(null)
    }
  }

  const isLoading = budgetsQuery.isLoading || txLoading
  const loadError = budgetsQuery.error ?? txError
  const totalPct = Math.round(totals.overallRatio * 100)
  const isTotalOver = totals.budgetedMinor > 0 && totals.spentMinor > totals.budgetedMinor

  return (
    <section className="space-y-6">
      <div className="flex flex-wrap items-end justify-between gap-3">
        <div>
          <p className="text-xs font-extrabold tracking-[0.08em] text-violet-accent">PLAN</p>
          <h1 className="mt-1 text-3xl font-normal tracking-tight text-ink">Budget</h1>
          <p className="mt-1 text-sm text-ink-soft">
            Monthly spending limits and progress in {activeWorkspace?.name ?? 'your workspace'}.
          </p>
        </div>

        <div className="flex flex-wrap items-center gap-2.5">
          {isFamilyWorkspace && (
            <div
              role="tablist"
              aria-label="Budget scope"
              className="inline-flex items-center rounded-full border border-outline bg-white p-1 shadow-xs"
            >
              {(['family', 'personal'] as const).map((scope) => {
                const selected = planScope === scope
                return (
                  <button
                    key={scope}
                    type="button"
                    role="tab"
                    aria-selected={selected}
                    onClick={() => setFamilyScopeChoice(scope)}
                    className={`rounded-full px-3 py-1 text-xs font-semibold transition ${
                      selected
                        ? 'gradient-primary text-white shadow-xs'
                        : 'text-ink-soft hover:text-ink'
                    }`}
                  >
                    {scope === 'family' ? 'Family' : 'Personal'}
                  </button>
                )
              })}
            </div>
          )}
          <div className="inline-flex items-center gap-1 rounded-full border border-outline bg-white p-1 shadow-xs">
            <button
              type="button"
              onClick={() => setSelectedMonth((prev) => shiftMonth(prev, -1))}
              aria-label="Previous month"
              className="flex h-8 w-8 items-center justify-center rounded-full text-ink-soft transition hover:bg-canvas hover:text-ink"
            >
              <ChevronLeft className="h-4 w-4" />
            </button>
            <span className="min-w-[138px] px-2 text-center text-sm font-semibold text-ink tabular-nums">
              {monthLabel}
            </span>
            <button
              type="button"
              onClick={() => setSelectedMonth((prev) => shiftMonth(prev, 1))}
              aria-label="Next month"
              className="flex h-8 w-8 items-center justify-center rounded-full text-ink-soft transition hover:bg-canvas hover:text-ink"
            >
              <ChevronRight className="h-4 w-4" />
            </button>
          </div>

          {!isCurrentMonth && (
            <button
              type="button"
              onClick={() => setSelectedMonth(currentMonthStartIst())}
              className="rounded-full border border-outline bg-white px-3 py-1.5 text-xs font-semibold text-ink-soft transition hover:border-violet-300 hover:text-ink"
            >
              This month
            </button>
          )}

          {canEdit ? (
            <>
              <button
                type="button"
                disabled={copying}
                onClick={() => void handleCopyLastMonth()}
                className="inline-flex shrink-0 items-center gap-1.5 rounded-full border border-outline bg-white px-3.5 py-2 text-xs font-semibold text-ink transition hover:border-violet-300 hover:bg-violet-50 disabled:opacity-50 whitespace-nowrap"
              >
                {copying ? <Loader2 className="h-3.5 w-3.5 animate-spin" /> : <Copy className="h-3.5 w-3.5" />}
                <span>Copy last month</span>
              </button>
              <button
                type="button"
                onClick={() => openCreateDrawer()}
                className="btn-gradient inline-flex shrink-0 items-center gap-1.5 rounded-full px-4 py-2 text-sm font-semibold whitespace-nowrap"
              >
                <Plus className="h-4 w-4" />
                <span>Add budget</span>
              </button>
            </>
          ) : (
            memberRole === 'viewer' && (
              <span className="rounded-full border border-outline bg-white px-3 py-1 text-xs font-semibold text-ink-soft">
                View only
              </span>
            )
          )}
        </div>
      </div>

      {actionFeedback && (
        <div
          className={`flex items-center justify-between gap-3 rounded-2xl border px-4 py-3 text-sm font-medium ${
            actionFeedback.tone === 'success'
              ? 'border-emerald-200 bg-emerald-50 text-positive'
              : 'border-rose-200 bg-rose-50 text-negative'
          }`}
        >
          <div className="flex items-center gap-2">
            {actionFeedback.tone === 'success' ? (
              <CheckCircle2 className="h-4 w-4 shrink-0" />
            ) : (
              <AlertCircle className="h-4 w-4 shrink-0" />
            )}
            <span>{actionFeedback.message}</span>
          </div>
          <button
            type="button"
            onClick={() => setActionFeedback(null)}
            aria-label="Dismiss message"
            className="rounded-full p-1 transition hover:bg-white/60"
          >
            <X className="h-3.5 w-3.5" />
          </button>
        </div>
      )}

      {/* High-contrast summary row */}
      <div className="grid grid-cols-1 gap-4 sm:grid-cols-3">
        <div className="card-surface overflow-hidden">
          <div className="gradient-primary h-1" />
          <div className="p-5">
            <p className="text-xs font-bold tracking-[0.08em] text-ink-soft uppercase">
              Total budgeted
            </p>
            <p className="mt-2 text-2xl font-semibold text-ink tabular-nums">
              {formatMoney(totals.budgetedMinor, baseCurrency)}
            </p>
            <p className="mt-1 text-xs text-ink-soft tabular-nums">
              {budgetRows.length} {budgetRows.length === 1 ? 'category' : 'categories'} in {monthLabel}
              {totals.carryTotalMinor !== 0 &&
                ` · ${formatMoney(totals.carryTotalMinor, baseCurrency, { showSign: true })} carried`}
            </p>
          </div>
        </div>

        <div className="card-surface p-5">
          <p className="text-xs font-bold tracking-[0.08em] text-ink-soft uppercase">
            Total spent
          </p>
          <p
            className={`mt-2 text-2xl font-semibold tabular-nums ${
              isTotalOver ? 'text-negative' : 'text-ink'
            }`}
          >
            {formatMoney(totals.spentMinor, baseCurrency)}
          </p>
          <p className="mt-1 text-xs text-ink-soft tabular-nums">
            {totals.availableMinor > 0
              ? `${totalPct}% of available total`
              : 'No monthly limits set yet'}
            {totals.unbudgetedMinor > 0
              ? ` · ${formatMoney(totals.unbudgetedMinor, baseCurrency)} unbudgeted`
              : ''}
          </p>
        </div>

        <div className="card-surface p-5">
          <p className="text-xs font-bold tracking-[0.08em] text-ink-soft uppercase">
            {totals.remainingMinor < 0 ? 'Over budget' : 'Remaining'}
          </p>
          <p
            className={`mt-2 text-2xl font-semibold tabular-nums ${
              totals.remainingMinor < 0 ? 'text-negative' : 'text-positive'
            }`}
          >
            {formatMoney(
              totals.remainingMinor < 0
                ? Math.abs(totals.remainingMinor)
                : totals.remainingMinor,
              baseCurrency,
            )}
          </p>
          <p className="mt-1 text-xs text-ink-soft tabular-nums">
            {totals.overBudgetCount > 0
              ? `${totals.overBudgetCount} ${totals.overBudgetCount === 1 ? 'category' : 'categories'} over limit`
              : totals.budgetedMinor > 0
                ? 'On track across all budgeted categories'
                : 'Add a budget to track remaining spend'}
          </p>
        </div>
      </div>

      {/* Income plan strip */}
      <div className="card-surface flex flex-wrap items-center justify-between gap-3 px-5 py-4">
        <div className="flex items-center gap-3">
          <div className="flex h-9 w-9 shrink-0 items-center justify-center rounded-xl bg-emerald-100 text-positive">
            <Wallet className="h-4.5 w-4.5" />
          </div>
          <div>
            <p className="text-xs font-bold tracking-[0.06em] text-ink-soft uppercase">
              Planned income · {monthLabel}
            </p>
            <p className="mt-0.5 text-sm font-semibold text-ink tabular-nums">
              {plannedIncomeMinor !== null && plannedIncomeMinor > 0 ? (
                <>
                  {formatMoney(plannedIncomeMinor, baseCurrency)}
                  {unplannedIncomeMinor !== null && (
                    <span
                      className={`ml-2 text-xs font-medium ${
                        unplannedIncomeMinor < 0 ? 'text-negative' : 'text-positive'
                      }`}
                    >
                      {unplannedIncomeMinor < 0
                        ? `· ${formatMoney(Math.abs(unplannedIncomeMinor), baseCurrency)} over-planned`
                        : `· ${formatMoney(unplannedIncomeMinor, baseCurrency)} left to plan`}
                    </span>
                  )}
                </>
              ) : (
                <span className="font-normal text-ink-soft">Not set for this month</span>
              )}
            </p>
          </div>
        </div>
        {canEdit && (
          <button
            type="button"
            onClick={() => {
              setIncomeText(plannedIncomeMinor ? formatPlainAmount(plannedIncomeMinor) : '')
              setIncomeModalOpen(true)
            }}
            className="rounded-full border border-outline bg-white px-3.5 py-1.5 text-xs font-semibold text-violet-accent transition hover:border-violet-300 hover:bg-violet-50"
          >
            {plannedIncomeMinor ? 'Edit income plan' : 'Set income plan'}
          </button>
        )}
      </div>

      {/* Category budgets list */}
      {isLoading ? (
        <div className="card-surface flex items-center gap-3 p-6 text-sm font-medium text-ink-soft">
          <Loader2 className="h-4 w-4 animate-spin text-violet-accent" />
          <span>Loading budgets…</span>
        </div>
      ) : loadError ? (
        <div className="card-surface p-6">
          <div className="flex items-start gap-2.5 text-sm font-medium text-negative">
            <AlertCircle className="mt-0.5 h-4 w-4 shrink-0" />
            <span>
              Could not load budgets:{' '}
              {extractErrorMessage(loadError, 'Please check your connection and try again.')}
            </span>
          </div>
          <button
            type="button"
            onClick={() => {
              void budgetsQuery.refetch()
              void refetchTransactions()
            }}
            className="btn-gradient mt-4 rounded-full px-4 py-2 text-sm font-semibold"
          >
            Try again
          </button>
        </div>
      ) : budgetRows.length === 0 ? (
        <div className="card-surface p-8 text-center">
          <div className="mx-auto flex h-12 w-12 items-center justify-center rounded-2xl bg-violet-50 text-violet-accent">
            <PiggyBank className="h-6 w-6" />
          </div>
          <h2 className="mt-3 text-base font-semibold text-ink">
            No budgets for {monthLabel}
          </h2>
          <p className="mx-auto mt-1 max-w-md text-sm text-ink-soft">
            {canEdit
              ? 'Set monthly spending limits by category to track how your expenses compare to your plan.'
              : 'No monthly spending limits have been set for this month yet.'}
          </p>
          {canEdit && (
            <button
              type="button"
              onClick={() => openCreateDrawer()}
              className="btn-gradient mt-5 inline-flex items-center gap-1.5 rounded-full px-5 py-2.5 text-sm font-semibold"
            >
              <Plus className="h-4 w-4" />
              <span>Add budget</span>
            </button>
          )}
        </div>
      ) : (
        <div className="space-y-4">
          {groupedBudgetRows.map(({ group, rows }) => (
            <div key={group} className="card-surface overflow-hidden">
              <div className="flex flex-wrap items-center justify-between gap-2 border-b border-outline px-4 py-3.5 sm:px-6">
                <div>
                  <h2 className="text-sm font-semibold text-ink">{budgetGroupLabel(group)}</h2>
                  <p className="text-xs text-ink-soft">{budgetGroupNote(group)}</p>
                </div>
                <span className="rounded-full border border-outline bg-canvas/60 px-3 py-1 text-xs font-semibold text-ink-soft tabular-nums">
                  {rows.length} {rows.length === 1 ? 'category' : 'categories'}
                </span>
              </div>

              <ul className="divide-y divide-outline">
                {rows.map((row) => {
                  const {
                    budget,
                    limitMinor,
                    carryMinor,
                    availableMinor,
                    spentMinor,
                    remainingMinor,
                    avgMinor,
                    txCount,
                    ratio,
                    isOver,
                    isHeadingOver,
                  } = row
                  const pct = Math.round(ratio * 100)
                  const barWidth = Math.min(100, Math.max(0, ratio * 100))
                  const allowDelete = canDeleteBudget(budget)
                  const isConfirming = confirmDeleteId === budget.id
                  const isDeleting = deletingId === budget.id

                  return (
                    <li
                      key={budget.id}
                      className="space-y-3 p-4 transition hover:bg-canvas/40 sm:px-6 sm:py-5"
                    >
                      <div className="flex flex-wrap items-start justify-between gap-3">
                        <div className="min-w-0">
                          <div className="flex flex-wrap items-center gap-2">
                            <span className="text-sm font-semibold text-ink">
                              {budget.category_name}
                            </span>
                            {budget.rollover_enabled && (
                              <span className="inline-flex shrink-0 items-center gap-1 rounded-full bg-violet-50 px-2 py-0.5 text-[10px] font-semibold text-violet-accent ring-1 ring-violet-200 whitespace-nowrap">
                                <Repeat className="h-2.5 w-2.5" />
                                Rollover
                              </span>
                            )}
                            {isOver ? (
                              <span className="inline-flex shrink-0 items-center rounded-full bg-rose-50 px-2.5 py-0.5 text-[11px] font-semibold text-negative ring-1 ring-rose-200 whitespace-nowrap">
                                Over budget
                              </span>
                            ) : isHeadingOver ? (
                              <span className="inline-flex shrink-0 items-center rounded-full bg-amber-50 px-2.5 py-0.5 text-[11px] font-semibold text-amber-800 ring-1 ring-amber-200 whitespace-nowrap">
                                Heading over
                              </span>
                            ) : null}
                          </div>
                          <p className="mt-0.5 text-xs text-ink-soft tabular-nums">
                            {txCount} {txCount === 1 ? 'expense' : 'expenses'} · {pct}% used
                            {carryMinor !== 0 && (
                              <span className={carryMinor > 0 ? ' text-positive font-medium' : ' text-negative font-medium'}>
                                {' · '}
                                {carryMinor > 0
                                  ? `+${formatMoney(carryMinor, baseCurrency)} carried in`
                                  : `${formatMoney(carryMinor, baseCurrency)} overspent last month`}
                              </span>
                            )}
                            {avgMinor !== null && avgMinor > 0 && (
                              <span>{` · 3m avg ${formatMoney(avgMinor, baseCurrency)}`}</span>
                            )}
                            {group === 'occasional' && budget.target_minor != null && (
                              <span>
                                {` · Target ${formatMoney(Number(budget.target_minor), baseCurrency)}`}
                                {budget.target_date ? ` by ${formatIsoDate(budget.target_date)}` : ''}
                              </span>
                            )}
                          </p>
                        </div>

                        <div className="flex flex-wrap items-center gap-3">
                          <div className="text-right tabular-nums">
                            <p className="text-sm font-semibold text-ink">
                              <span className={isOver ? 'text-negative' : 'text-ink'}>
                                {formatMoney(spentMinor, baseCurrency)}
                              </span>{' '}
                              <span className="font-normal text-ink-soft">
                                of {formatMoney(availableMinor, baseCurrency)}
                              </span>
                            </p>
                            <p
                              className={`text-xs font-medium ${
                                isOver ? 'text-negative' : 'text-positive'
                              }`}
                            >
                              {isOver
                                ? `Over by ${formatMoney(Math.abs(remainingMinor), baseCurrency)}`
                                : `${formatMoney(remainingMinor, baseCurrency)} left`}
                              {carryMinor !== 0 && (
                                <span className="ml-1 font-normal text-ink-soft">
                                  (limit {formatMoney(limitMinor, baseCurrency)})
                                </span>
                              )}
                            </p>
                          </div>

                          {(canEdit || allowDelete) && (
                            <div className="flex items-center gap-1.5">
                              {isConfirming ? (
                                <>
                                  <button
                                    type="button"
                                    onClick={() => setConfirmDeleteId(null)}
                                    disabled={isDeleting}
                                    className="rounded-full border border-outline bg-white px-2.5 py-1 text-xs font-semibold text-ink-soft transition hover:text-ink disabled:opacity-50"
                                  >
                                    Cancel
                                  </button>
                                  <button
                                    type="button"
                                    onClick={() => void handleDelete(budget)}
                                    disabled={isDeleting}
                                    className="inline-flex items-center gap-1 rounded-full bg-red-600 px-3 py-1 text-xs font-semibold text-white transition hover:bg-red-700 disabled:opacity-60"
                                  >
                                    {isDeleting && <Loader2 className="h-3 w-3 animate-spin" />}
                                    <span>Delete</span>
                                  </button>
                                </>
                              ) : (
                                <>
                                  {canEdit && (
                                    <button
                                      type="button"
                                      onClick={() => openEditDrawer(budget)}
                                      aria-label={`Edit ${budget.category_name} budget`}
                                      className="flex h-8 w-8 items-center justify-center rounded-full border border-outline bg-white text-ink-soft transition hover:border-violet-300 hover:text-violet-accent"
                                    >
                                      <Pencil className="h-3.5 w-3.5" />
                                    </button>
                                  )}
                                  {allowDelete && (
                                    <button
                                      type="button"
                                      onClick={() => setConfirmDeleteId(budget.id)}
                                      aria-label={`Delete ${budget.category_name} budget`}
                                      className="flex h-8 w-8 items-center justify-center rounded-full border border-outline bg-white text-ink-soft transition hover:border-rose-300 hover:text-negative"
                                    >
                                      <Trash2 className="h-3.5 w-3.5" />
                                    </button>
                                  )}
                                </>
                              )}
                            </div>
                          )}
                        </div>
                      </div>

                      <div
                        role="progressbar"
                        aria-label={`${budget.category_name} budget usage`}
                        aria-valuenow={Math.min(pct, 100)}
                        aria-valuemin={0}
                        aria-valuemax={100}
                        className="h-2.5 w-full overflow-hidden rounded-full bg-canvas"
                      >
                        <div
                          className={`h-full rounded-full transition-all duration-300 ${
                            isOver
                              ? 'bg-red-600'
                              : isHeadingOver
                                ? 'bg-amber-500'
                                : 'gradient-primary'
                          }`}
                          style={{ width: `${barWidth}%` }}
                        />
                      </div>
                    </li>
                  )
                })}
              </ul>
            </div>
          ))}
        </div>
      )}

      {/* Unbudgeted spending categories in selected month */}
      {!isLoading && !loadError && unbudgetedCategories.length > 0 && (
        <div className="card-surface overflow-hidden">
          <div className="flex flex-wrap items-center justify-between gap-2 border-b border-outline px-4 py-4 sm:px-6">
            <div>
              <h2 className="text-sm font-semibold text-ink">Unbudgeted spending</h2>
              <p className="text-xs text-ink-soft">
                Expense categories in {monthLabel} without a monthly limit
              </p>
            </div>
            <span className="text-sm font-semibold text-ink tabular-nums">
              {formatMoney(totals.unbudgetedMinor, baseCurrency)}
            </span>
          </div>

          <ul className="divide-y divide-outline">
            {unbudgetedCategories.map((item) => {
              const avg = threeMonthAverages.get(normalizeCategory(item.label)) ?? null
              return (
                <li
                  key={normalizeCategory(item.label)}
                  className="flex flex-wrap items-center justify-between gap-3 px-4 py-3.5 sm:px-6"
                >
                  <div className="min-w-0">
                    <p className="text-sm font-medium text-ink">{item.label}</p>
                    <p className="text-xs text-ink-soft tabular-nums">
                      {item.count} {item.count === 1 ? 'expense' : 'expenses'}
                      {avg !== null && avg > 0 && ` · 3m avg ${formatMoney(avg, baseCurrency)}`}
                    </p>
                  </div>
                  <div className="flex items-center gap-3">
                    <span className="text-sm font-semibold text-ink tabular-nums">
                      {formatMoney(item.amountMinor, baseCurrency)}
                    </span>
                    {canEdit && (
                      <button
                        type="button"
                        onClick={() => openCreateDrawer(item.label)}
                        className="rounded-full border border-outline bg-white px-3 py-1 text-xs font-semibold text-violet-accent transition hover:border-violet-300 hover:bg-violet-50"
                      >
                        Set budget
                      </button>
                    )}
                  </div>
                </li>
              )
            })}
          </ul>
        </div>
      )}

      <BudgetFormDrawer
        open={drawerOpen}
        mode={drawerMode}
        initialCategory={initialCategory}
        initialLimitMinor={initialLimitMinor}
        editingBudget={editingBudget}
        monthStart={monthStart}
        monthLabel={monthLabel}
        baseCurrency={baseCurrency}
        planScope={planScope}
        workspaceId={workspaceId}
        userId={user?.id}
        existingBudgets={scopedBudgets}
        spendingByCategory={spendingByCategory}
        threeMonthAverages={threeMonthAverages}
        expenseCategories={expenseCategories}
        suggestedCategoryNames={suggestedCategoryNames}
        canCreateCategory={canEdit}
        onClose={() => setDrawerOpen(false)}
        onSaved={(message) => setActionFeedback({ tone: 'success', message })}
      />

      {incomeModalOpen && (
        <div className="fixed inset-0 z-50 flex items-center justify-center p-4">
          <button
            type="button"
            aria-label="Close income plan dialog"
            onClick={() => !savingIncome && setIncomeModalOpen(false)}
            className="fixed inset-0 bg-ink/30 backdrop-blur-[2px]"
          />
          <div className="relative z-10 w-full max-w-sm rounded-3xl border border-outline bg-white p-6 shadow-2xl">
            <h3 className="text-lg font-bold text-ink">Planned income</h3>
            <p className="mt-1 text-xs text-ink-soft">
              How much income do you expect in {monthLabel}? Set to 0 to clear.
            </p>
            <div className="mt-4">
              <div className="input-surface flex items-center gap-2">
                <span className="text-sm font-semibold text-ink-soft">
                  {currencySymbol(baseCurrency)}
                </span>
                <input
                  type="text"
                  inputMode="decimal"
                  value={incomeText}
                  onChange={(e) => setIncomeText(e.target.value)}
                  placeholder="0"
                  className="w-full min-w-0 bg-transparent text-sm font-bold text-ink outline-none"
                />
              </div>
            </div>
            <div className="mt-5 flex justify-end gap-2">
              <button
                type="button"
                disabled={savingIncome}
                onClick={() => setIncomeModalOpen(false)}
                className="rounded-full border border-outline px-4 py-2 text-xs font-semibold text-ink-soft hover:bg-canvas"
              >
                Cancel
              </button>
              <button
                type="button"
                disabled={savingIncome}
                onClick={() => void handleSaveIncomePlan()}
                className="btn-gradient inline-flex items-center gap-1.5 rounded-full px-4 py-2 text-xs font-semibold"
              >
                {savingIncome && <Loader2 className="h-3.5 w-3.5 animate-spin" />}
                Save
              </button>
            </div>
          </div>
        </div>
      )}
    </section>
  )
}
