import { useQueryClient } from '@tanstack/react-query'
import {
  AlertCircle,
  ArrowDownLeft,
  ArrowLeftRight,
  ArrowUpRight,
  CheckCircle2,
  ChevronLeft,
  ChevronRight,
  Loader2,
  Plus,
  RotateCcw,
  Search,
  Split,
  Tag,
  Trash2,
  X,
} from 'lucide-react'
import { useEffect, useId, useMemo, useState, type FormEvent, type ReactNode } from 'react'
import { CategoryPicker } from '../components/CategoryPicker'
import { useAuth } from '../contexts/AuthContext'
import { useWorkspace, workspaceQueryKeys } from '../contexts/WorkspaceContext'
import { transferLabel } from '../lib/accountRules'
import type { TransactionType } from '../lib/database.types'
import { currentMonthStartIst } from '../lib/dateUtils'
import { currencySymbol, formatMoney } from '../lib/moneyFormat'
import { supabase } from '../lib/supabase'
import {
  categoriesOfKind,
  rankCategoryNamesByUsage,
  resolveMemberLabel,
  useWorkspaceAccounts,
  useWorkspaceCategories,
  useWorkspaceMemberNames,
  useWorkspaceTransactions,
  type CategoryRow,
  type TransactionRow,
} from '../lib/workspaceData'

const WRITER_ROLES = new Set(['owner', 'admin', 'member'])

const dateFormatter = new Intl.DateTimeFormat('en-IN', {
  day: '2-digit',
  month: 'short',
  year: 'numeric',
})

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

function isSameMonth(a: Date, b: Date): boolean {
  return a.getFullYear() === b.getFullYear() && a.getMonth() === b.getMonth()
}

function formatTxDate(dateStr: string): string {
  const parsed = new Date(`${dateStr}T00:00:00`)
  return Number.isNaN(parsed.getTime()) ? dateStr : dateFormatter.format(parsed)
}

function formatPlainAmount(minor: number): string {
  return minor % 100 === 0 ? String(Math.trunc(minor / 100)) : (minor / 100).toFixed(2)
}

function parseAmountMinor(raw: string): number | null {
  const cleaned = raw.replace(/,/g, '').trim()
  if (!cleaned) return null
  const value = Number(cleaned)
  if (!Number.isFinite(value) || value <= 0 || value > 1e13) return null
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

function TypeIcon({ type }: { type: TransactionType }) {
  if (type === 'income') {
    return (
      <span className="flex h-8 w-8 shrink-0 items-center justify-center rounded-xl bg-emerald-50 text-positive">
        <ArrowDownLeft className="h-4 w-4" />
      </span>
    )
  }
  if (type === 'transfer') {
    return (
      <span className="flex h-8 w-8 shrink-0 items-center justify-center rounded-xl bg-sky-50 text-sky-text">
        <ArrowLeftRight className="h-4 w-4" />
      </span>
    )
  }
  return (
    <span className="flex h-8 w-8 shrink-0 items-center justify-center rounded-xl bg-rose-50 text-negative">
      <ArrowUpRight className="h-4 w-4" />
    </span>
  )
}

function amountDisplay(tx: TransactionRow): { text: string; className: string } {
  const absMinor = Math.abs(Number(tx.amount_minor ?? 0))
  if (tx.transaction_type === 'income') {
    return {
      text: formatMoney(absMinor, tx.currency_code, { showSign: true }),
      className: 'text-positive',
    }
  }
  if (tx.transaction_type === 'expense') {
    return {
      text: formatMoney(-absMinor, tx.currency_code),
      className: 'text-negative',
    }
  }
  return {
    text: formatMoney(absMinor, tx.currency_code),
    className: 'text-ink',
  }
}

type ReversalStatusFilter = 'all' | 'active' | 'reversed' | 'withReversals' | 'reversal'

/**
 * Mirrors Flutter _tableDescription for reversal entries so raw
 * "Reversal of transaction <uuid>: ..." text is never shown in the UI.
 */
function formatEntryDescription(tx: TransactionRow): string | null {
  if (tx.reversal_of_id !== null) {
    const reason = tx.reversal_reason?.trim() ?? ''
    return reason ? `Reversal · ${reason}` : 'Reversal transaction'
  }
  return tx.description
}

type ActiveAction =
  | { type: 'reverse'; tx: TransactionRow }
  | { type: 'category'; tx: TransactionRow }
  | { type: 'split'; tx: TransactionRow }

interface ActionDrawerShellProps {
  title: string
  subtitle?: string
  busy: boolean
  onClose: () => void
  children: ReactNode
}

function ActionDrawerShell({ title, subtitle, busy, onClose, children }: ActionDrawerShellProps) {
  const titleId = useId()

  useEffect(() => {
    const previousOverflow = document.body.style.overflow
    document.body.style.overflow = 'hidden'

    const handleKeyDown = (event: KeyboardEvent) => {
      if (event.key === 'Escape' && !busy) {
        onClose()
      }
    }

    document.addEventListener('keydown', handleKeyDown)
    return () => {
      document.body.style.overflow = previousOverflow
      document.removeEventListener('keydown', handleKeyDown)
    }
  }, [busy, onClose])

  return (
    <div className="fixed inset-0 z-50 flex justify-end">
      <button
        type="button"
        aria-label={`Close ${title.toLowerCase()} drawer`}
        disabled={busy}
        onClick={onClose}
        className="fixed inset-0 bg-ink/30 backdrop-blur-[2px] transition-opacity"
      />
      <aside
        role="dialog"
        aria-modal="true"
        aria-labelledby={titleId}
        className="relative z-10 flex h-full w-full max-w-md flex-col border-l border-outline bg-white shadow-2xl"
      >
        <div className="flex items-center justify-between border-b border-outline px-5 py-4">
          <div className="min-w-0">
            <h2 id={titleId} className="text-lg font-bold tracking-tight text-ink">
              {title}
            </h2>
            {subtitle && <p className="truncate text-xs font-medium text-ink-soft">{subtitle}</p>}
          </div>
          <button
            type="button"
            onClick={onClose}
            disabled={busy}
            aria-label="Close"
            className="rounded-xl p-1.5 text-ink-soft transition hover:bg-canvas hover:text-ink disabled:opacity-50"
          >
            <X className="h-5 w-5" />
          </button>
        </div>
        {children}
      </aside>
    </div>
  )
}

function TransactionSummaryCard({
  tx,
  title,
  accountLabel,
}: {
  tx: TransactionRow
  title: string
  accountLabel: string
}) {
  const amount = amountDisplay(tx)
  return (
    <div className="rounded-2xl border border-outline bg-canvas/60 px-4 py-3">
      <div className="flex items-start justify-between gap-3">
        <div className="flex min-w-0 items-start gap-2.5">
          <TypeIcon type={tx.transaction_type} />
          <div className="min-w-0">
            <p className="truncate text-sm font-semibold text-ink">{title}</p>
            {tx.description && (
              <p className="mt-0.5 text-xs text-ink-soft break-words">{tx.description}</p>
            )}
            <p className="mt-1 text-xs text-ink-soft">
              <span className="tabular-nums">{formatTxDate(tx.transaction_date)}</span>
              {' · '}
              <span>{accountLabel}</span>
            </p>
          </div>
        </div>
        <span className={`shrink-0 text-sm font-bold tabular-nums ${amount.className}`}>
          {amount.text}
        </span>
      </div>
    </div>
  )
}

interface ReverseTransactionDrawerProps {
  tx: TransactionRow
  title: string
  accountLabel: string
  canWrite: boolean
  workspaceId: string
  onClose: () => void
  onSuccess: (message: string) => void
}

function ReverseTransactionDrawer({
  tx,
  title,
  accountLabel,
  canWrite,
  workspaceId,
  onClose,
  onSuccess,
}: ReverseTransactionDrawerProps) {
  const queryClient = useQueryClient()
  const reasonId = useId()
  const [reason, setReason] = useState('')
  const [submitting, setSubmitting] = useState(false)
  const [error, setError] = useState<string | null>(null)

  const trimmedReason = reason.trim()
  const canConfirm = trimmedReason.length >= 5 && trimmedReason.length <= 500

  const handleSubmit = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault()
    if (submitting) return
    if (!canWrite) {
      setError('You do not have permission to reverse transactions.')
      return
    }
    if (!canConfirm) {
      setError('Reversal reason must be between 5 and 500 characters.')
      return
    }
    if (!supabase) {
      setError('Connection is not ready. Please try again.')
      return
    }

    setSubmitting(true)
    setError(null)
    try {
      const { error: rpcError } = await supabase.rpc('reverse_transaction', {
        p_transaction_id: tx.id,
        p_reason: trimmedReason,
      })
      if (rpcError) throw rpcError

      await Promise.all([
        queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.transactions(workspaceId) }),
        queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.accounts(workspaceId) }),
        queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.dashboard(workspaceId) }),
      ])

      onSuccess('Transaction reversed successfully.')
      onClose()
    } catch (err) {
      setError(`Reversal failed: ${extractErrorMessage(err, 'Please try again.')}`)
      setSubmitting(false)
    }
  }

  return (
    <ActionDrawerShell
      title="Reverse transaction"
      subtitle={accountLabel}
      busy={submitting}
      onClose={onClose}
    >
      <form onSubmit={(event) => void handleSubmit(event)} className="flex min-h-0 flex-1 flex-col">
        <div className="flex-1 space-y-5 overflow-y-auto px-5 py-5">
          <TransactionSummaryCard tx={tx} title={title} accountLabel={accountLabel} />

          <p className="text-sm leading-relaxed text-ink-soft">
            This will create an opposite transaction. The original record will remain unchanged.
          </p>

          <div>
            <div className="mb-1.5 flex items-center justify-between gap-2">
              <label
                htmlFor={reasonId}
                className="text-xs font-bold uppercase tracking-[0.06em] text-ink-soft"
              >
                Reason for reversal
              </label>
              <span className="text-[11px] font-medium text-ink-soft tabular-nums">
                {trimmedReason.length}/500
              </span>
            </div>
            <textarea
              id={reasonId}
              autoFocus
              rows={3}
              maxLength={500}
              value={reason}
              onChange={(event) => {
                setReason(event.target.value)
                if (error) setError(null)
              }}
              placeholder="e.g. Incorrect amount entered"
              className="input-surface resize-none"
            />
            {trimmedReason.length > 0 && trimmedReason.length < 5 && (
              <p className="mt-1.5 text-xs font-medium text-ink-soft">
                Enter at least 5 characters.
              </p>
            )}
          </div>

          {error && (
            <div
              role="alert"
              className="flex items-start gap-2 rounded-2xl border border-red-200 bg-red-50 px-3.5 py-2.5 text-sm font-medium text-negative"
            >
              <AlertCircle className="mt-0.5 h-4 w-4 shrink-0" />
              <span>{error}</span>
            </div>
          )}
        </div>

        <div className="flex items-center gap-3 border-t border-outline bg-white px-5 py-4">
          <button
            type="button"
            onClick={onClose}
            disabled={submitting}
            className="rounded-full border border-outline bg-white px-5 py-2.5 text-sm font-semibold text-ink-soft transition hover:bg-canvas hover:text-ink disabled:opacity-50"
          >
            Cancel
          </button>
          <button
            type="submit"
            disabled={submitting || !canConfirm}
            className="inline-flex flex-1 items-center justify-center gap-2 rounded-full bg-negative px-5 py-2.5 text-sm font-semibold text-white transition hover:opacity-95 disabled:cursor-not-allowed disabled:opacity-50"
          >
            {submitting ? (
              <Loader2 className="h-4 w-4 animate-spin" />
            ) : (
              <RotateCcw className="h-4 w-4" />
            )}
            <span>{submitting ? 'Reversing…' : 'Confirm reversal'}</span>
          </button>
        </div>
      </form>
    </ActionDrawerShell>
  )
}

interface ChangeCategoryDrawerProps {
  tx: TransactionRow
  title: string
  accountLabel: string
  canWrite: boolean
  workspaceId: string
  userId?: string
  categories: CategoryRow[]
  transactions: TransactionRow[]
  onClose: () => void
  onSuccess: (message: string) => void
}

function ChangeCategoryDrawer({
  tx,
  title,
  accountLabel,
  canWrite,
  workspaceId,
  userId,
  categories,
  transactions,
  onClose,
  onSuccess,
}: ChangeCategoryDrawerProps) {
  const queryClient = useQueryClient()
  const pickerId = useId()
  const categoryKind = tx.transaction_type === 'income' ? 'income' : 'expense'

  const kindCategories = useMemo(
    () => categoriesOfKind(categories, categoryKind),
    [categories, categoryKind],
  )
  const suggestedNames = useMemo(
    () =>
      rankCategoryNamesByUsage(
        transactions,
        categoryKind,
        kindCategories.map((item) => item.name),
        userId,
        6,
      ),
    [transactions, categoryKind, kindCategories, userId],
  )

  const [selectedCategory, setSelectedCategory] = useState(tx.category_name)
  const [submitting, setSubmitting] = useState(false)
  const [error, setError] = useState<string | null>(null)

  const handleSubmit = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault()
    if (submitting) return
    const name = selectedCategory.trim()
    if (!canWrite) {
      setError('You can only look at entries in this workspace.')
      return
    }
    if (!name || name.length > 80) {
      setError('Choose a category.')
      return
    }
    if (!supabase) {
      setError('Connection is not ready. Please try again.')
      return
    }

    setSubmitting(true)
    setError(null)
    try {
      // Exact RPC from supabase/migrations/20261226000100_change_entry_category.sql
      const { error: rpcError } = await supabase.rpc('set_transaction_category', {
        p_transaction_id: tx.id,
        p_category: name,
      })
      if (rpcError) throw rpcError

      await Promise.all([
        queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.transactions(workspaceId) }),
        queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.dashboard(workspaceId) }),
      ])

      const before = tx.category_name
      if (before !== name) {
        onSuccess(`Moved from ${before} to ${name}.`)
      }
      onClose()
    } catch (err) {
      const code = extractErrorCode(err)
      const message = extractErrorMessage(err, 'Could not change the category.')
      const missing = code === 'PGRST202' || message.includes('set_transaction_category')
      setError(
        missing
          ? 'Changing a category needs the latest database update (change entry category).'
          : message,
      )
      setSubmitting(false)
    }
  }

  return (
    <ActionDrawerShell
      title="Change category"
      subtitle="Only the category changes; the change is kept."
      busy={submitting}
      onClose={onClose}
    >
      <form onSubmit={(event) => void handleSubmit(event)} className="flex min-h-0 flex-1 flex-col">
        <div className="flex-1 space-y-5 overflow-y-auto px-5 py-5">
          <TransactionSummaryCard tx={tx} title={title} accountLabel={accountLabel} />

          <div>
            <label
              htmlFor={pickerId}
              className="mb-1.5 block text-xs font-bold uppercase tracking-[0.06em] text-ink-soft"
            >
              New category
            </label>
            <CategoryPicker
              id={pickerId}
              categories={kindCategories}
              kind={categoryKind}
              value={selectedCategory}
              onChange={(nextName) => {
                setSelectedCategory(nextName)
                if (error) setError(null)
              }}
              suggestedNames={suggestedNames}
              canCreate={canWrite}
              workspaceId={workspaceId}
              userId={userId}
              placeholder={
                categoryKind === 'income' ? 'Choose an income category' : 'Choose an expense category'
              }
            />
          </div>

          {error && (
            <div
              role="alert"
              className="flex items-start gap-2 rounded-2xl border border-red-200 bg-red-50 px-3.5 py-2.5 text-sm font-medium text-negative"
            >
              <AlertCircle className="mt-0.5 h-4 w-4 shrink-0" />
              <span>{error}</span>
            </div>
          )}
        </div>

        <div className="flex items-center gap-3 border-t border-outline bg-white px-5 py-4">
          <button
            type="button"
            onClick={onClose}
            disabled={submitting}
            className="rounded-full border border-outline bg-white px-5 py-2.5 text-sm font-semibold text-ink-soft transition hover:bg-canvas hover:text-ink disabled:opacity-50"
          >
            Cancel
          </button>
          <button
            type="submit"
            disabled={submitting || !selectedCategory.trim()}
            className="btn-gradient inline-flex flex-1 items-center justify-center gap-2 rounded-full px-5 py-2.5 text-sm font-semibold"
          >
            {submitting && <Loader2 className="h-4 w-4 animate-spin" />}
            <span>{submitting ? 'Saving…' : 'Save category'}</span>
          </button>
        </div>
      </form>
    </ActionDrawerShell>
  )
}

interface SplitRowDraft {
  id: number
  category: string
  amountText: string
}

interface SplitTransactionDrawerProps {
  tx: TransactionRow
  title: string
  accountLabel: string
  canWrite: boolean
  workspaceId: string
  userId?: string
  categories: CategoryRow[]
  transactions: TransactionRow[]
  onClose: () => void
  onSuccess: (message: string) => void
}

function SplitTransactionDrawer({
  tx,
  title,
  accountLabel,
  canWrite,
  workspaceId,
  userId,
  categories,
  transactions,
  onClose,
  onSuccess,
}: SplitTransactionDrawerProps) {
  const queryClient = useQueryClient()
  const categoryKind = tx.transaction_type === 'income' ? 'income' : 'expense'
  const totalMinor = Math.abs(Number(tx.amount_minor ?? 0))
  const symbol = currencySymbol(tx.currency_code).trim()

  const kindCategories = useMemo(
    () => categoriesOfKind(categories, categoryKind),
    [categories, categoryKind],
  )
  const hasCategories = kindCategories.length > 0
  const suggestedNames = useMemo(
    () =>
      rankCategoryNamesByUsage(
        transactions,
        categoryKind,
        kindCategories.map((item) => item.name),
        userId,
        6,
      ),
    [transactions, categoryKind, kindCategories, userId],
  )

  const [nextRowId, setNextRowId] = useState(3)
  const [rows, setRows] = useState<SplitRowDraft[]>([
    { id: 1, category: tx.category_name, amountText: '' },
    { id: 2, category: '', amountText: '' },
  ])
  const [submitting, setSubmitting] = useState(false)
  const [error, setError] = useState<string | null>(null)

  const parsedRows = useMemo(
    () =>
      rows.map((row) => ({
        ...row,
        trimmedCategory: row.category.trim(),
        amountMinor: parseAmountMinor(row.amountText),
      })),
    [rows],
  )

  const enteredSumMinor = useMemo(
    () => parsedRows.reduce((sum, row) => sum + (row.amountMinor ?? 0), 0),
    [parsedRows],
  )
  const remainingMinor = totalMinor - enteredSumMinor

  const hasInvalidRow = parsedRows.some(
    (row) =>
      row.trimmedCategory.length < 1 ||
      row.trimmedCategory.length > 80 ||
      row.amountMinor === null ||
      row.amountMinor <= 0,
  )
  const isValid =
    tx.transaction_type !== 'transfer' &&
    rows.length >= 2 &&
    !hasInvalidRow &&
    enteredSumMinor === totalMinor

  const updateRow = (id: number, patch: Partial<Pick<SplitRowDraft, 'category' | 'amountText'>>) => {
    setRows((prev) => prev.map((row) => (row.id === id ? { ...row, ...patch } : row)))
    if (error) setError(null)
  }

  const addRow = () => {
    setRows((prev) => [...prev, { id: nextRowId, category: '', amountText: '' }])
    setNextRowId((prev) => prev + 1)
    if (error) setError(null)
  }

  const removeRow = (id: number) => {
    if (rows.length <= 2) return
    setRows((prev) => prev.filter((row) => row.id !== id))
    if (error) setError(null)
  }

  const fillRemaining = (id: number) => {
    const otherSum = parsedRows
      .filter((row) => row.id !== id)
      .reduce((sum, row) => sum + (row.amountMinor ?? 0), 0)
    const neededMinor = totalMinor - otherSum
    if (neededMinor <= 0) return
    updateRow(id, { amountText: formatPlainAmount(neededMinor) })
  }

  const handleSubmit = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault()
    if (submitting) return
    if (!canWrite) {
      setError('You do not have permission to reverse transactions.')
      return
    }
    if (tx.transaction_type === 'transfer') {
      setError('Only expenses and income can be split.')
      return
    }
    if (rows.length < 2 || hasInvalidRow) {
      setError(
        'A split needs at least two entries, each with a category and an amount above zero.',
      )
      return
    }
    if (enteredSumMinor !== totalMinor) {
      setError('The split entries do not add up to the original amount.')
      return
    }
    if (!supabase) {
      setError('Connection is not ready. Please try again.')
      return
    }

    const entries = parsedRows.map((row) => ({
      category: row.trimmedCategory,
      amount_minor: row.amountMinor as number,
    }))

    setSubmitting(true)
    setError(null)
    try {
      const { data: written, error: rpcError } = await supabase.rpc('split_transaction', {
        p_transaction_id: tx.id,
        p_entries: entries,
      })
      if (rpcError) throw rpcError

      await Promise.all([
        queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.transactions(workspaceId) }),
        queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.accounts(workspaceId) }),
        queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.dashboard(workspaceId) }),
      ])

      const count = typeof written === 'number' ? written : entries.length
      onSuccess(`Split into ${count} entries.`)
      onClose()
    } catch (err) {
      setError(`Could not split this entry: ${extractErrorMessage(err, 'Please try again.')}`)
      setSubmitting(false)
    }
  }

  return (
    <ActionDrawerShell
      title="Split this entry?"
      subtitle={`Original total: ${formatMoney(totalMinor, tx.currency_code)}`}
      busy={submitting}
      onClose={onClose}
    >
      <form onSubmit={(event) => void handleSubmit(event)} className="flex min-h-0 flex-1 flex-col">
        <div className="flex-1 space-y-5 overflow-y-auto px-5 py-5">
          <TransactionSummaryCard tx={tx} title={title} accountLabel={accountLabel} />

          <p className="text-sm leading-relaxed text-ink-soft">
            This entry will be reversed and replaced by one entry per category, on the same date
            and account. Both the reversal and the new entries stay in your history.
          </p>

          <div className="space-y-3">
            {rows.map((row, index) => {
              const otherSum = parsedRows
                .filter((item) => item.id !== row.id)
                .reduce((sum, item) => sum + (item.amountMinor ?? 0), 0)
              const fillableMinor = totalMinor - otherSum
              const currentMinor = parsedRows[index]?.amountMinor ?? null

              return (
                <div
                  key={row.id}
                  className="space-y-2.5 rounded-2xl border border-outline bg-white p-3.5"
                >
                  <div className="flex items-center justify-between gap-2">
                    <span className="text-xs font-bold uppercase tracking-[0.06em] text-ink-soft">
                      Part {index + 1}
                    </span>
                    <div className="flex items-center gap-2">
                      {fillableMinor > 0 && currentMinor !== fillableMinor && (
                        <button
                          type="button"
                          onClick={() => fillRemaining(row.id)}
                          className="rounded-full bg-violet-50 px-2.5 py-0.5 text-[11px] font-semibold text-violet-accent transition hover:bg-violet-100"
                        >
                          Use {formatMoney(fillableMinor, tx.currency_code)}
                        </button>
                      )}
                      {rows.length > 2 && (
                        <button
                          type="button"
                          onClick={() => removeRow(row.id)}
                          aria-label={`Remove part ${index + 1}`}
                          className="rounded-lg p-1 text-ink-soft transition hover:bg-rose-50 hover:text-negative"
                        >
                          <Trash2 className="h-3.5 w-3.5" />
                        </button>
                      )}
                    </div>
                  </div>

                  {hasCategories ? (
                    <CategoryPicker
                      categories={kindCategories}
                      kind={categoryKind}
                      value={row.category}
                      onChange={(nextName) => updateRow(row.id, { category: nextName })}
                      suggestedNames={suggestedNames}
                      canCreate={canWrite}
                      workspaceId={workspaceId}
                      userId={userId}
                      placeholder={
                        categoryKind === 'income'
                          ? 'Choose an income category'
                          : 'Choose an expense category'
                      }
                    />
                  ) : (
                    <input
                      type="text"
                      maxLength={80}
                      value={row.category}
                      onChange={(event) => updateRow(row.id, { category: event.target.value })}
                      placeholder={
                        categoryKind === 'income'
                          ? 'e.g. Salary, Bonus'
                          : 'e.g. Groceries, Household Supplies'
                      }
                      className="input-surface py-2 text-sm"
                    />
                  )}

                  <div className="input-surface flex items-center gap-2 px-3.5 py-2">
                    <span
                      aria-hidden="true"
                      className="shrink-0 select-none text-sm font-bold text-ink-soft"
                    >
                      {symbol}
                    </span>
                    <input
                      type="text"
                      inputMode="decimal"
                      placeholder="0.00"
                      aria-label={`Amount for part ${index + 1}`}
                      value={row.amountText}
                      onChange={(event) => updateRow(row.id, { amountText: event.target.value })}
                      className="w-full min-w-0 bg-transparent text-sm font-bold text-ink outline-none placeholder:text-[#8f8db4]"
                    />
                  </div>
                </div>
              )
            })}

            <button
              type="button"
              onClick={addRow}
              className="inline-flex w-full items-center justify-center gap-1.5 rounded-2xl border border-dashed border-input-border bg-canvas/40 px-4 py-2.5 text-xs font-semibold text-violet-accent transition hover:border-violet-accent hover:bg-violet-50/50"
            >
              <Plus className="h-3.5 w-3.5" />
              <span>Add another part</span>
            </button>
          </div>

          <div className="flex items-center justify-between gap-3 rounded-2xl border border-outline bg-canvas/70 px-4 py-3 text-xs">
            <div>
              <p className="font-medium text-ink-soft">Split total</p>
              <p className="mt-0.5 text-sm font-bold text-ink tabular-nums">
                {formatMoney(enteredSumMinor, tx.currency_code)} /{' '}
                {formatMoney(totalMinor, tx.currency_code)}
              </p>
            </div>
            <div className="text-right">
              {remainingMinor === 0 ? (
                <span className="inline-flex items-center gap-1 rounded-full bg-emerald-50 px-2.5 py-1 font-semibold text-positive">
                  <CheckCircle2 className="h-3.5 w-3.5" />
                  Balanced
                </span>
              ) : remainingMinor > 0 ? (
                <span className="font-semibold text-amber-800 tabular-nums">
                  {formatMoney(remainingMinor, tx.currency_code)} left
                </span>
              ) : (
                <span className="font-semibold text-negative tabular-nums">
                  {formatMoney(Math.abs(remainingMinor), tx.currency_code)} over
                </span>
              )}
            </div>
          </div>

          {error && (
            <div
              role="alert"
              className="flex items-start gap-2 rounded-2xl border border-red-200 bg-red-50 px-3.5 py-2.5 text-sm font-medium text-negative"
            >
              <AlertCircle className="mt-0.5 h-4 w-4 shrink-0" />
              <span>{error}</span>
            </div>
          )}
        </div>

        <div className="flex items-center gap-3 border-t border-outline bg-white px-5 py-4">
          <button
            type="button"
            onClick={onClose}
            disabled={submitting}
            className="rounded-full border border-outline bg-white px-5 py-2.5 text-sm font-semibold text-ink-soft transition hover:bg-canvas hover:text-ink disabled:opacity-50"
          >
            Not now
          </button>
          <button
            type="submit"
            disabled={submitting || !isValid}
            className="btn-gradient inline-flex flex-1 items-center justify-center gap-2 rounded-full px-5 py-2.5 text-sm font-semibold"
          >
            {submitting ? (
              <Loader2 className="h-4 w-4 animate-spin" />
            ) : (
              <Split className="h-4 w-4" />
            )}
            <span>{submitting ? 'Splitting…' : 'Split it'}</span>
          </button>
        </div>
      </form>
    </ActionDrawerShell>
  )
}

export function SpendPage() {
  const { user } = useAuth()
  const { activeWorkspace, memberRole } = useWorkspace()
  const workspaceId = activeWorkspace?.id
  const isFamily = activeWorkspace?.workspace_type === 'family'
  const baseCurrency = activeWorkspace?.base_currency ?? 'INR'
  const canWrite = memberRole !== null && WRITER_ROLES.has(memberRole)

  const currentMonth = currentMonthStartIst()
  const [selectedMonth, setSelectedMonth] = useState<Date | null>(() => currentMonthStartIst())
  const [search, setSearch] = useState('')
  const [typeFilter, setTypeFilter] = useState<'all' | TransactionType>('all')
  const [statusFilter, setStatusFilter] = useState<ReversalStatusFilter>('all')
  const [memberFilter, setMemberFilter] = useState<string>('all')
  const [activeAction, setActiveAction] = useState<ActiveAction | null>(null)
  const [notice, setNotice] = useState<string | null>(null)

  const { data: accounts = [] } = useWorkspaceAccounts(workspaceId)
  const { data: memberNames = {} } = useWorkspaceMemberNames(workspaceId)
  const { data: categories = [] } = useWorkspaceCategories(workspaceId, { autoSeed: canWrite })
  const {
    data: txData,
    isLoading,
    error,
    refetch,
  } = useWorkspaceTransactions(workspaceId)

  const transactions = txData?.transactions ?? []
  const reversedIds = txData?.reversedIds ?? new Set<string>()

  const isCurrentMonth = selectedMonth !== null && isSameMonth(selectedMonth, currentMonth)
  const selectedMonthPrefix = selectedMonth ? toMonthPrefix(selectedMonth) : null
  const monthLabel = selectedMonth ? monthLabelFormatter.format(selectedMonth) : 'All time'

  const accountsById = useMemo(
    () => new Map(accounts.map((a) => [a.id, a])),
    [accounts],
  )

  const memberOptions = useMemo(() => {
    const ids = new Set<string>(Object.keys(memberNames))
    for (const tx of transactions) {
      if (tx.created_by) ids.add(tx.created_by)
    }
    return Array.from(ids)
      .map((id) => ({
        id,
        label: resolveMemberLabel(id, memberNames, user?.id),
      }))
      .sort((a, b) => a.label.localeCompare(b.label))
  }, [memberNames, transactions, user?.id])

  const renderEntryTitle = (tx: TransactionRow) => {
    if (tx.transaction_type === 'transfer') {
      const from = accountsById.get(tx.account_id)
      const to = tx.transfer_account_id ? accountsById.get(tx.transfer_account_id) : undefined
      return transferLabel(from?.account_type, to?.account_type)
    }
    return tx.category_name
  }

  const filtered = useMemo(() => {
    const query = search.trim().toLowerCase()
    return transactions.filter((tx) => {
      if (selectedMonthPrefix && !tx.transaction_date.startsWith(selectedMonthPrefix)) return false
      if (typeFilter !== 'all' && tx.transaction_type !== typeFilter) return false
      if (isFamily && memberFilter !== 'all' && tx.created_by !== memberFilter) return false

      const isReversal = tx.reversal_of_id !== null
      const isReversed = reversedIds.has(tx.id)
      // Matches Flutter transactions_screen.dart: reversal entries are hidden by default ('all').
      if (statusFilter === 'all' && isReversal) return false
      if (statusFilter === 'reversal' && !isReversal) return false
      if (statusFilter === 'reversed' && !isReversed) return false
      if (statusFilter === 'active' && (isReversal || isReversed)) return false

      if (!query) return true
      const acctName = accountsById.get(tx.account_id)?.name ?? ''
      const toAcctName = tx.transfer_account_id
        ? (accountsById.get(tx.transfer_account_id)?.name ?? '')
        : ''
      const title = renderEntryTitle(tx)
      const creator = resolveMemberLabel(tx.created_by, memberNames, user?.id)
      const desc = formatEntryDescription(tx) ?? ''
      const haystack =
        `${title} ${tx.category_name} ${desc} ${acctName} ${toAcctName} ${creator}`.toLowerCase()
      return haystack.includes(query)
    })
  }, [
    accountsById,
    isFamily,
    memberFilter,
    memberNames,
    reversedIds,
    search,
    selectedMonthPrefix,
    statusFilter,
    transactions,
    typeFilter,
    user?.id,
  ])

  const summary = useMemo(() => {
    let incomeMinor = 0
    let expenseMinor = 0
    for (const tx of filtered) {
      if (tx.currency_code !== baseCurrency) continue
      if (reversedIds.has(tx.id) || tx.reversal_of_id !== null) continue
      const amt = Math.abs(Number(tx.amount_minor ?? 0))
      if (tx.transaction_type === 'income') incomeMinor += amt
      else if (tx.transaction_type === 'expense') expenseMinor += amt
    }
    return { incomeMinor, expenseMinor }
  }, [baseCurrency, filtered, reversedIds])

  const renderAccountLabel = (tx: TransactionRow) => {
    const from = accountsById.get(tx.account_id)
    if (tx.transaction_type === 'transfer') {
      const to = tx.transfer_account_id ? accountsById.get(tx.transfer_account_id) : undefined
      return `${from?.name ?? 'Account'} → ${to?.name ?? 'Account'}`
    }
    return from?.name ?? 'Account'
  }

  const getRowCapabilities = (tx: TransactionRow) => {
    const isReversed = reversedIds.has(tx.id)
    const isReversal = tx.reversal_of_id !== null
    const isTransfer = tx.transaction_type === 'transfer'
    return {
      isReversed,
      isReversal,
      canChangeCategory: canWrite && !isTransfer && !isReversal,
      canSplit: canWrite && !isTransfer && !isReversal && !isReversed,
      canReverse: canWrite && !isReversal && !isReversed,
    }
  }

  const handleActionSuccess = (message: string) => {
    setNotice(message)
  }

  const renderActionButtons = (tx: TransactionRow, compact = false) => {
    const caps = getRowCapabilities(tx)
    if (!caps.canChangeCategory && !caps.canSplit && !caps.canReverse) {
      return null
    }

    const baseButtonClass = compact
      ? 'inline-flex items-center gap-1 rounded-full border border-outline bg-white px-2.5 py-1 text-[11px] font-semibold text-ink-soft transition hover:border-violet-300 hover:text-ink'
      : 'inline-flex items-center gap-1 rounded-lg px-2 py-1 text-[11px] font-semibold text-ink-soft transition hover:bg-canvas hover:text-ink'

    return (
      <div className={`flex flex-wrap items-center gap-1 ${compact ? 'mt-2' : 'justify-end'}`}>
        {caps.canChangeCategory && (
          <button
            type="button"
            title="Change category"
            onClick={() => setActiveAction({ type: 'category', tx })}
            className={baseButtonClass}
          >
            <Tag className="h-3 w-3" aria-hidden="true" />
            <span>Category</span>
          </button>
        )}
        {caps.canSplit && (
          <button
            type="button"
            title="Split transaction"
            onClick={() => setActiveAction({ type: 'split', tx })}
            className={baseButtonClass}
          >
            <Split className="h-3 w-3" aria-hidden="true" />
            <span>Split</span>
          </button>
        )}
        {caps.canReverse && (
          <button
            type="button"
            title="Reverse transaction"
            onClick={() => setActiveAction({ type: 'reverse', tx })}
            className={
              compact
                ? 'inline-flex items-center gap-1 rounded-full border border-outline bg-white px-2.5 py-1 text-[11px] font-semibold text-ink-soft transition hover:border-rose-200 hover:bg-rose-50 hover:text-negative'
                : 'inline-flex items-center gap-1 rounded-lg px-2 py-1 text-[11px] font-semibold text-ink-soft transition hover:bg-rose-50 hover:text-negative'
            }
          >
            <RotateCcw className="h-3 w-3" aria-hidden="true" />
            <span>Reverse</span>
          </button>
        )}
      </div>
    )
  }

  return (
    <section className="space-y-5">
      <div className="flex flex-wrap items-end justify-between gap-3">
        <div>
          <p className="text-xs font-extrabold tracking-[0.08em] text-violet-accent">MONEY</p>
          <h1 className="mt-1 text-3xl font-normal tracking-tight text-ink">Spend</h1>
          <p className="mt-1 text-sm text-ink-soft">
            Transactions in {activeWorkspace?.name ?? 'your workspace'}, with creator attribution.
          </p>
        </div>

        <div className="flex flex-wrap items-center gap-2.5">
          {/* IST month switcher matching BudgetPage */}
          <div className="inline-flex items-center gap-1 rounded-full border border-outline bg-white p-1 shadow-xs">
            <button
              type="button"
              onClick={() =>
                setSelectedMonth((prev) => shiftMonth(prev ?? currentMonthStartIst(), -1))
              }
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
              onClick={() =>
                setSelectedMonth((prev) => shiftMonth(prev ?? currentMonthStartIst(), 1))
              }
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

          <button
            type="button"
            onClick={() =>
              setSelectedMonth((prev) => (prev === null ? currentMonthStartIst() : null))
            }
            aria-pressed={selectedMonth === null}
            className={`rounded-full px-3 py-1.5 text-xs font-semibold transition ${
              selectedMonth === null
                ? 'bg-violet-accent text-white shadow-xs'
                : 'border border-outline bg-white text-ink-soft hover:border-violet-300 hover:text-ink'
            }`}
          >
            All time
          </button>
        </div>
      </div>

      <div className="flex flex-wrap items-center gap-2 text-xs font-semibold tabular-nums">
        <span className="rounded-full border border-emerald-200 bg-emerald-50 px-3 py-1 text-positive">
          In: {formatMoney(summary.incomeMinor, baseCurrency)}
        </span>
        <span className="rounded-full border border-rose-200 bg-rose-50 px-3 py-1 text-negative">
          Out: {formatMoney(summary.expenseMinor, baseCurrency)}
        </span>
      </div>

      {notice && (
        <div
          role="status"
          className="flex items-center justify-between gap-3 rounded-2xl border border-emerald-200 bg-emerald-50 px-4 py-3 text-sm font-medium text-positive"
        >
          <span className="flex items-center gap-2">
            <CheckCircle2 className="h-4 w-4 shrink-0" />
            <span>{notice}</span>
          </span>
          <button
            type="button"
            onClick={() => setNotice(null)}
            aria-label="Dismiss message"
            className="rounded-lg p-1 text-positive/80 transition hover:bg-emerald-100 hover:text-positive"
          >
            <X className="h-4 w-4" />
          </button>
        </div>
      )}

      {/* Filters bar */}
      <div className="card-surface flex flex-col gap-3 p-4 sm:flex-row sm:flex-wrap sm:items-center">
        <div className="relative min-w-0 flex-1 sm:min-w-[200px]">
          <Search
            className="pointer-events-none absolute top-1/2 left-3 h-4 w-4 -translate-y-1/2 text-ink-soft"
            aria-hidden="true"
          />
          <input
            type="search"
            value={search}
            onChange={(e) => setSearch(e.target.value)}
            placeholder="Search category, note, account…"
            aria-label="Search transactions"
            className="input-surface py-2 pr-3 pl-10 text-sm"
          />
        </div>

        <select
          value={typeFilter}
          onChange={(e) => setTypeFilter(e.target.value as 'all' | TransactionType)}
          aria-label="Filter by type"
          className="input-surface w-full py-2 text-sm sm:w-auto sm:min-w-[140px]"
        >
          <option value="all">All types</option>
          <option value="expense">Expenses</option>
          <option value="income">Income</option>
          <option value="transfer">Transfers</option>
        </select>

        <select
          value={statusFilter}
          onChange={(e) => setStatusFilter(e.target.value as ReversalStatusFilter)}
          aria-label="Filter reversed entries"
          className="input-surface w-full py-2 text-sm sm:w-auto sm:min-w-[175px]"
        >
          <option value="all">Show crossed out</option>
          <option value="active">Hide reversed</option>
          <option value="reversed">Only reversed</option>
          <option value="withReversals">With reversal entries</option>
          <option value="reversal">Only reversal entries</option>
        </select>

        {isFamily && (
          <select
            value={memberFilter}
            onChange={(e) => setMemberFilter(e.target.value)}
            aria-label="Filter by member"
            className="input-surface w-full py-2 text-sm sm:w-auto sm:min-w-[160px]"
          >
            <option value="all">All members</option>
            {memberOptions.map((member) => (
              <option key={member.id} value={member.id}>
                {member.label}
              </option>
            ))}
          </select>
        )}

        <span className="text-xs font-medium text-ink-soft tabular-nums sm:ml-auto">
          {filtered.length} {filtered.length === 1 ? 'entry' : 'entries'}
        </span>
      </div>

      {isLoading ? (
        <div className="card-surface flex items-center gap-3 p-6 text-sm font-medium text-ink-soft">
          <Loader2 className="h-4 w-4 animate-spin text-violet-accent" />
          <span>Loading transactions…</span>
        </div>
      ) : error ? (
        <div className="card-surface p-6">
          <div className="flex items-start gap-2.5 text-sm font-medium text-negative">
            <AlertCircle className="mt-0.5 h-4 w-4 shrink-0" />
            <span>Could not load transactions: {error.message}</span>
          </div>
          <button
            type="button"
            onClick={() => void refetch()}
            className="btn-gradient mt-4 rounded-full px-4 py-2 text-sm font-semibold"
          >
            Try again
          </button>
        </div>
      ) : filtered.length === 0 ? (
        <div className="card-surface p-8 text-center">
          <p className="text-base font-semibold text-ink">No matching transactions</p>
          <p className="mt-1 text-sm text-ink-soft">
            {transactions.length === 0
              ? 'Transactions recorded in this workspace will appear here.'
              : selectedMonth
                ? `No entries match in ${monthLabel}. Try another month or adjust your filters.`
                : 'Try adjusting your search or filters.'}
          </p>
        </div>
      ) : (
        <div className="card-surface overflow-hidden">
          {/* Desktop / tablet compact table (no fixed wide overflow) */}
          <div className="hidden md:block">
            <table className="w-full table-auto border-collapse text-left text-sm">
              <thead className="border-b border-outline bg-canvas/70 text-[11px] font-bold tracking-[0.06em] text-ink-soft uppercase">
                <tr>
                  <th className="px-4 py-3 whitespace-nowrap">Date</th>
                  <th className="px-4 py-3">Entry</th>
                  <th className="px-4 py-3">Account</th>
                  <th className="px-4 py-3 whitespace-nowrap">Added by</th>
                  <th className="px-4 py-3 text-right whitespace-nowrap">Amount</th>
                  {canWrite && (
                    <th className="px-4 py-3 text-right whitespace-nowrap">Actions</th>
                  )}
                </tr>
              </thead>
              <tbody className="divide-y divide-outline">
                {filtered.map((tx) => {
                  const isReversed = reversedIds.has(tx.id)
                  const isReversal = tx.reversal_of_id !== null
                  const amount = amountDisplay(tx)
                  const creator = resolveMemberLabel(tx.created_by, memberNames, user?.id)
                  const descriptionText = formatEntryDescription(tx)

                  return (
                    <tr
                      key={tx.id}
                      className={`transition hover:bg-canvas/50 ${
                        isReversed ? 'bg-canvas/30' : ''
                      }`}
                    >
                      <td className="px-4 py-3 align-top text-xs font-medium whitespace-nowrap text-ink-soft tabular-nums">
                        {formatTxDate(tx.transaction_date)}
                      </td>
                      <td className="px-4 py-3 align-top">
                        <div className="flex items-start gap-2.5">
                          <TypeIcon type={tx.transaction_type} />
                          <div className="min-w-0">
                            <div className="flex flex-wrap items-center gap-1.5">
                              <span
                                className={`font-semibold ${
                                  isReversed ? 'text-ink-soft line-through' : 'text-ink'
                                }`}
                              >
                                {renderEntryTitle(tx)}
                              </span>
                              {isReversed && (
                                <span className="inline-flex items-center gap-1 rounded-full bg-amber-100 px-2 py-0.5 text-[10px] font-semibold text-amber-900">
                                  <RotateCcw className="h-2.5 w-2.5" />
                                  Reversed
                                </span>
                              )}
                              {isReversal && (
                                <span className="inline-flex items-center rounded-full bg-slate-100 px-2 py-0.5 text-[10px] font-semibold text-slate-700">
                                  Reversal
                                </span>
                              )}
                            </div>
                            {descriptionText && (
                              <p className="mt-0.5 text-xs break-words text-ink-soft">
                                {descriptionText}
                              </p>
                            )}
                          </div>
                        </div>
                      </td>
                      <td className="px-4 py-3 align-top text-xs font-medium text-ink-soft">
                        {renderAccountLabel(tx)}
                      </td>
                      <td className="px-4 py-3 align-top text-xs font-medium whitespace-nowrap text-ink">
                        {creator}
                      </td>
                      <td className="px-4 py-3 text-right align-top whitespace-nowrap">
                        <span
                          className={`font-semibold tabular-nums ${
                            isReversed ? 'text-ink-soft line-through' : amount.className
                          }`}
                        >
                          {amount.text}
                        </span>
                      </td>
                      {canWrite && (
                        <td className="px-4 py-3 text-right align-top whitespace-nowrap">
                          {renderActionButtons(tx)}
                        </td>
                      )}
                    </tr>
                  )
                })}
              </tbody>
            </table>
          </div>

          {/* Mobile stacked list */}
          <ul className="divide-y divide-outline md:hidden">
            {filtered.map((tx) => {
              const isReversed = reversedIds.has(tx.id)
              const isReversal = tx.reversal_of_id !== null
              const amount = amountDisplay(tx)
              const creator = resolveMemberLabel(tx.created_by, memberNames, user?.id)
              const descriptionText = formatEntryDescription(tx)

              return (
                <li
                  key={tx.id}
                  className={`flex items-start justify-between gap-3 p-4 ${
                    isReversed ? 'bg-canvas/30' : ''
                  }`}
                >
                  <div className="flex min-w-0 flex-1 items-start gap-2.5">
                    <TypeIcon type={tx.transaction_type} />
                    <div className="min-w-0 flex-1">
                      <div className="flex flex-wrap items-center gap-1.5">
                        <span
                          className={`text-sm font-semibold ${
                            isReversed ? 'text-ink-soft line-through' : 'text-ink'
                          }`}
                        >
                          {renderEntryTitle(tx)}
                        </span>
                        {isReversed && (
                          <span className="inline-flex items-center gap-1 rounded-full bg-amber-100 px-2 py-0.5 text-[10px] font-semibold text-amber-900">
                            <RotateCcw className="h-2.5 w-2.5" />
                            Reversed
                          </span>
                        )}
                        {isReversal && (
                          <span className="inline-flex items-center rounded-full bg-slate-100 px-2 py-0.5 text-[10px] font-semibold text-slate-700">
                            Reversal
                          </span>
                        )}
                      </div>
                      {descriptionText && (
                        <p className="mt-0.5 text-xs break-words text-ink-soft">
                          {descriptionText}
                        </p>
                      )}
                      <p className="mt-1 text-xs text-ink-soft">
                        <span className="tabular-nums">{formatTxDate(tx.transaction_date)}</span>
                        {' · '}
                        <span>{renderAccountLabel(tx)}</span>
                        {' · '}
                        <span className="font-medium text-ink">{creator}</span>
                      </p>
                      {renderActionButtons(tx, true)}
                    </div>
                  </div>
                  <span
                    className={`shrink-0 text-sm font-semibold whitespace-nowrap tabular-nums ${
                      isReversed ? 'text-ink-soft line-through' : amount.className
                    }`}
                  >
                    {amount.text}
                  </span>
                </li>
              )
            })}
          </ul>
        </div>
      )}

      {activeAction?.type === 'reverse' && workspaceId && (
        <ReverseTransactionDrawer
          tx={activeAction.tx}
          title={renderEntryTitle(activeAction.tx)}
          accountLabel={renderAccountLabel(activeAction.tx)}
          canWrite={canWrite}
          workspaceId={workspaceId}
          onClose={() => setActiveAction(null)}
          onSuccess={handleActionSuccess}
        />
      )}

      {activeAction?.type === 'category' && workspaceId && (
        <ChangeCategoryDrawer
          tx={activeAction.tx}
          title={renderEntryTitle(activeAction.tx)}
          accountLabel={renderAccountLabel(activeAction.tx)}
          canWrite={canWrite}
          workspaceId={workspaceId}
          userId={user?.id}
          categories={categories}
          transactions={transactions}
          onClose={() => setActiveAction(null)}
          onSuccess={handleActionSuccess}
        />
      )}

      {activeAction?.type === 'split' && workspaceId && (
        <SplitTransactionDrawer
          tx={activeAction.tx}
          title={renderEntryTitle(activeAction.tx)}
          accountLabel={renderAccountLabel(activeAction.tx)}
          canWrite={canWrite}
          workspaceId={workspaceId}
          userId={user?.id}
          categories={categories}
          transactions={transactions}
          onClose={() => setActiveAction(null)}
          onSuccess={handleActionSuccess}
        />
      )}
    </section>
  )
}
