import { useQuery, useQueryClient } from '@tanstack/react-query'
import {
  AlertCircle,
  CheckCircle2,
  ChevronDown,
  ChevronUp,
  History,
  Link2,
  Loader2,
  Pause,
  Pencil,
  Play,
  Plus,
  RotateCcw,
  Target,
  Trash2,
  X,
} from 'lucide-react'
import { useEffect, useId, useMemo, useState, type FormEvent } from 'react'
import { useAuth } from '../contexts/AuthContext'
import { useWorkspace, workspaceQueryKeys } from '../contexts/WorkspaceContext'
import type {
  Database,
  GoalContributionMethod,
  GoalStatus,
  PlanScope,
} from '../lib/database.types'
import { shiftIsoDate, todayIstIso } from '../lib/dateUtils'
import {
  accruedValueMinor,
  latestValuations,
  setGoalInvestment,
  useWorkspaceInvestments,
} from '../lib/investmentRules'
import { currencySymbol, formatMoney } from '../lib/moneyFormat'
import { supabase } from '../lib/supabase'
import { useWorkspaceAccounts, type AccountBalanceRow } from '../lib/workspaceData'

type GoalRow = Database['public']['Tables']['savings_goals']['Row']
type ContributionRow = Database['public']['Tables']['goal_contributions']['Row']
type MilestoneRow = Database['public']['Tables']['goal_milestones']['Row']

interface GoalView {
  goal: GoalRow
  savedMinor: number
  targetMinor: number
  remainingMinor: number
  ratio: number
  percent: number
  effectiveStatus: GoalStatus
  contributions: ContributionRow[]
  linkedAccount: AccountBalanceRow | null
}

const CASH_ACCOUNT_TYPES = new Set(['bank', 'cash', 'wallet'])

const dateFormatter = new Intl.DateTimeFormat('en-IN', {
  day: '2-digit',
  month: 'short',
  year: 'numeric',
})

function formatGoalDate(dateStr: string | null): string {
  if (!dateStr) return 'No target date'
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
  if (!Number.isFinite(value) || value <= 0) return null
  return Math.round(value * 100)
}

function extractErrorMessage(error: unknown, fallback: string): string {
  if (error instanceof Error && error.message.trim()) return error.message
  if (typeof error === 'object' && error !== null && 'message' in error) {
    const message = (error as { message?: unknown }).message
    if (typeof message === 'string' && message.trim()) return message
  }
  return fallback
}

function contributionMethodLabel(
  row: ContributionRow,
  accountById: Map<string, AccountBalanceRow>,
): string {
  const accountName = row.account_id ? accountById.get(row.account_id)?.name ?? 'an account' : null
  if (!accountName) return 'Recorded directly'
  if (row.method === 'set_aside') return `Set aside in ${accountName}`
  if (row.method === 'moved') return `Moved to ${accountName}`
  if (row.method === 'invested') return `Invested in ${accountName}`
  return accountName
}

interface GoalFormDrawerProps {
  open: boolean
  mode: 'create' | 'edit'
  editingGoal: GoalRow | null
  editingSavedMinor: number
  baseCurrency: string
  planScope: PlanScope
  workspaceId: string | undefined
  userId: string | undefined
  onClose: () => void
  onSaved: (message: string) => void
}

function GoalFormDrawer({
  open,
  mode,
  editingGoal,
  editingSavedMinor,
  baseCurrency,
  planScope,
  workspaceId,
  userId,
  onClose,
  onSaved,
}: GoalFormDrawerProps) {
  const queryClient = useQueryClient()

  const titleId = useId()
  const nameInputId = useId()
  const descriptionInputId = useId()
  const targetInputId = useId()
  const dateInputId = useId()

  const [nameText, setNameText] = useState('')
  const [descriptionText, setDescriptionText] = useState('')
  const [targetText, setTargetText] = useState('')
  const [targetDate, setTargetDate] = useState('')
  const [submitting, setSubmitting] = useState(false)
  const [formError, setFormError] = useState<string | null>(null)

  const currency = editingGoal?.currency_code ?? baseCurrency

  useEffect(() => {
    if (!open) return
    setNameText(editingGoal?.name ?? '')
    setDescriptionText(editingGoal?.description ?? '')
    setTargetText(
      editingGoal ? formatPlainAmount(Number(editingGoal.target_amount_minor ?? 0)) : '',
    )
    setTargetDate(editingGoal?.target_date ?? '')
    setSubmitting(false)
    setFormError(null)
  }, [open, editingGoal])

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

  const symbol = currencySymbol(currency).trim()
  const cleanedAmount = targetText.replace(/,/g, '').trim()
  const numericAmount = cleanedAmount ? Number(cleanedAmount) : Number.NaN
  const targetMinor = parseAmountMinor(targetText)
  const amountTooLarge = Number.isFinite(numericAmount) && numericAmount > 1e13

  const handleSubmit = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault()
    if (submitting) return

    if (!supabase || !workspaceId || !userId) {
      setFormError('Workspace or session is not ready. Please try again.')
      return
    }

    const trimmedName = nameText.trim()
    const trimmedDescription = descriptionText.trim()

    if (trimmedName.length < 2 || trimmedName.length > 100) {
      setFormError('Enter a goal name (2–100 characters).')
      return
    }
    if (trimmedDescription.length > 500) {
      setFormError('Description cannot exceed 500 characters.')
      return
    }
    if (targetMinor === null || targetMinor <= 0) {
      setFormError('Enter a target amount greater than zero.')
      return
    }
    if (amountTooLarge) {
      setFormError('That amount is too large.')
      return
    }

    setSubmitting(true)
    setFormError(null)

    try {
      if (mode === 'edit' && editingGoal) {
        const nextStatus: GoalStatus =
          editingGoal.status === 'paused'
            ? 'paused'
            : editingSavedMinor >= targetMinor
              ? 'completed'
              : 'active'

        const { error } = await supabase
          .from('savings_goals')
          .update({
            name: trimmedName,
            description: trimmedDescription || null,
            target_amount_minor: targetMinor,
            target_date: targetDate || null,
            status: nextStatus,
            updated_at: new Date().toISOString(),
          })
          .eq('id', editingGoal.id)
          .eq('household_id', workspaceId)

        if (error) throw error
      } else {
        const { error } = await supabase.from('savings_goals').insert({
          household_id: workspaceId,
          name: trimmedName,
          description: trimmedDescription || null,
          target_amount_minor: targetMinor,
          currency_code: currency,
          target_date: targetDate || null,
          status: 'active',
          created_by: userId,
          plan_scope: planScope,
          owner_user_id: planScope === 'personal' ? userId : null,
        })

        if (error) throw error
      }

      await queryClient.invalidateQueries({
        queryKey: workspaceQueryKeys.dashboard(workspaceId),
      })

      onSaved(mode === 'edit' ? `Updated "${trimmedName}".` : `Added "${trimmedName}".`)
      onClose()
    } catch (error) {
      setFormError(extractErrorMessage(error, 'Could not save goal. Please try again.'))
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
              Savings goal
            </p>
            <h2 id={titleId} className="mt-1 text-xl font-semibold tracking-tight text-ink">
              {mode === 'edit' ? 'Edit goal' : 'Add goal'}
            </h2>
            <p className="mt-0.5 text-xs text-ink-soft">
              {planScope === 'personal' ? 'Personal plan' : 'Shared family plan'} · {currency}
            </p>
          </div>
          <button
            type="button"
            onClick={onClose}
            disabled={submitting}
            aria-label="Close goal form"
            className="flex h-9 w-9 shrink-0 items-center justify-center rounded-full border border-outline text-ink-soft transition hover:bg-canvas hover:text-ink disabled:opacity-50"
          >
            <X className="h-4 w-4" />
          </button>
        </div>

        <form
          onSubmit={(event) => void handleSubmit(event)}
          className="flex flex-1 flex-col overflow-y-auto"
        >
          <div className="flex-1 space-y-5 px-6 py-6">
            <div>
              <label
                htmlFor={nameInputId}
                className="mb-1.5 block text-xs font-bold tracking-[0.06em] text-ink-soft uppercase"
              >
                Goal name
              </label>
              <input
                id={nameInputId}
                type="text"
                maxLength={100}
                autoFocus
                placeholder="e.g. Emergency fund, New car, Vacation"
                value={nameText}
                onChange={(event) => {
                  setNameText(event.target.value)
                  if (formError) setFormError(null)
                }}
                className="input-surface"
              />
            </div>

            <div>
              <label
                htmlFor={targetInputId}
                className="mb-1.5 block text-xs font-bold tracking-[0.06em] text-ink-soft uppercase"
              >
                Target amount
              </label>
              <div className="input-surface flex flex-wrap items-center gap-2 px-4 py-3">
                <span
                  aria-hidden="true"
                  className="shrink-0 select-none text-lg font-extrabold leading-none text-ink-soft"
                >
                  {symbol}
                </span>
                <input
                  id={targetInputId}
                  type="text"
                  inputMode="decimal"
                  placeholder="0.00"
                  value={targetText}
                  onChange={(event) => {
                    setTargetText(event.target.value)
                    if (formError) setFormError(null)
                  }}
                  className="min-w-[120px] flex-1 bg-transparent text-lg font-bold leading-none tracking-tight text-ink outline-none placeholder:text-[#8f8db4] tabular-nums"
                />
              </div>
              {amountTooLarge && (
                <p className="mt-1.5 text-xs font-medium text-negative">That amount is too large.</p>
              )}
              {mode === 'edit' && targetMinor !== null && !amountTooLarge && (
                <p className="mt-1.5 text-xs font-medium text-ink-soft tabular-nums">
                  Saved so far:{' '}
                  <span className="font-semibold text-ink">
                    {formatMoney(editingSavedMinor, currency)}
                  </span>
                </p>
              )}
            </div>

            <div>
              <div className="mb-1.5 flex items-center justify-between gap-2">
                <label
                  htmlFor={dateInputId}
                  className="text-xs font-bold tracking-[0.06em] text-ink-soft uppercase"
                >
                  Target date (optional)
                </label>
                {targetDate && (
                  <button
                    type="button"
                    onClick={() => setTargetDate('')}
                    className="text-xs font-semibold text-violet-accent hover:underline"
                  >
                    Clear date
                  </button>
                )}
              </div>
              <input
                id={dateInputId}
                type="date"
                value={targetDate}
                onChange={(event) => {
                  setTargetDate(event.target.value)
                  if (formError) setFormError(null)
                }}
                className="input-surface tabular-nums"
              />
            </div>

            <div>
              <label
                htmlFor={descriptionInputId}
                className="mb-1.5 block text-xs font-bold tracking-[0.06em] text-ink-soft uppercase"
              >
                Description (optional)
              </label>
              <textarea
                id={descriptionInputId}
                rows={3}
                maxLength={500}
                placeholder="What is this savings goal for?"
                value={descriptionText}
                onChange={(event) => {
                  setDescriptionText(event.target.value)
                  if (formError) setFormError(null)
                }}
                className="input-surface resize-none"
              />
              <p className="mt-1 text-right text-[11px] text-ink-soft tabular-nums">
                {descriptionText.length}/500
              </p>
            </div>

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
              <span>{mode === 'edit' ? 'Save changes' : 'Save goal'}</span>
            </button>
          </div>
        </form>
      </div>
    </div>
  )
}

interface ContributionDrawerProps {
  open: boolean
  goalView: GoalView | null
  accounts: AccountBalanceRow[]
  workspaceId: string | undefined
  onClose: () => void
  onSaved: (message: string) => void
}

function ContributionDrawer({
  open,
  goalView,
  accounts,
  workspaceId,
  onClose,
  onSaved,
}: ContributionDrawerProps) {
  const queryClient = useQueryClient()

  const titleId = useId()
  const amountInputId = useId()
  const fromSelectId = useId()
  const toSelectId = useId()
  const dateInputId = useId()
  const noteInputId = useId()

  const [amountText, setAmountText] = useState('')
  const [contributionDate, setContributionDate] = useState(() => todayIstIso())
  const [noteText, setNoteText] = useState('')
  const [fromAccountId, setFromAccountId] = useState('')
  const [method, setMethod] = useState<GoalContributionMethod>('set_aside')
  const [toAccountId, setToAccountId] = useState('')
  const [submitting, setSubmitting] = useState(false)
  const [formError, setFormError] = useState<string | null>(null)

  const currency = goalView?.goal.currency_code ?? 'INR'

  const sourceAccounts = useMemo(
    () =>
      accounts.filter(
        (account) =>
          account.currency_code === currency && CASH_ACCOUNT_TYPES.has(account.account_type),
      ),
    [accounts, currency],
  )

  const destinationAccounts = useMemo(
    () =>
      accounts.filter((account) => {
        if (account.currency_code !== currency) return false
        if (account.id === fromAccountId) return false
        if (method === 'invested') return account.account_type === 'investment'
        return CASH_ACCOUNT_TYPES.has(account.account_type)
      }),
    [accounts, currency, fromAccountId, method],
  )

  useEffect(() => {
    if (!open || !goalView) return
    setAmountText('')
    setContributionDate(todayIstIso())
    setNoteText('')
    setMethod('set_aside')
    setFromAccountId(sourceAccounts[0]?.id ?? '')
    setToAccountId('')
    setSubmitting(false)
    setFormError(null)
  }, [open, goalView?.goal.id])

  useEffect(() => {
    if (!open) return
    if (method === 'set_aside' || !fromAccountId) {
      setToAccountId('')
      return
    }
    if (!destinationAccounts.some((account) => account.id === toAccountId)) {
      setToAccountId(destinationAccounts[0]?.id ?? '')
    }
  }, [open, method, fromAccountId, destinationAccounts, toAccountId])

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

  if (!open || !goalView) return null

  const { goal, savedMinor, targetMinor, remainingMinor } = goalView
  const symbol = currencySymbol(currency).trim()
  const cleanedAmount = amountText.replace(/,/g, '').trim()
  const numericAmount = cleanedAmount ? Number(cleanedAmount) : Number.NaN
  const amountMinor = parseAmountMinor(amountText)
  const amountTooLarge = Number.isFinite(numericAmount) && numericAmount > 1e13

  const selectedSource = fromAccountId
    ? sourceAccounts.find((account) => account.id === fromAccountId) ?? null
    : null
  const availableMinor = selectedSource ? Number(selectedSource.current_balance_minor ?? 0) : null

  const handleSubmit = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault()
    if (submitting) return

    if (!supabase || !workspaceId) {
      setFormError('Workspace or session is not ready. Please try again.')
      return
    }
    if (amountMinor === null || amountMinor <= 0) {
      setFormError('Enter an amount greater than zero.')
      return
    }
    if (amountTooLarge) {
      setFormError('That amount is too large.')
      return
    }
    if (noteText.trim().length > 500) {
      setFormError('Note cannot exceed 500 characters.')
      return
    }
    const maxContributionDate = shiftIsoDate(todayIstIso(), 1)
    if (contributionDate && (contributionDate < '2000-01-01' || contributionDate > maxContributionDate)) {
      setFormError('Choose a date between 1 Jan 2000 and tomorrow.')
      return
    }
    if (selectedSource && availableMinor !== null && amountMinor > availableMinor) {
      setFormError(
        `Not enough in ${selectedSource.name}: ${formatMoney(availableMinor, currency)} available.`,
      )
      return
    }
    if (selectedSource && method !== 'set_aside' && !toAccountId) {
      setFormError(
        method === 'invested'
          ? 'Add an investment account first, or choose "Keep it".'
          : 'Choose the account to move it to.',
      )
      return
    }

    setSubmitting(true)
    setFormError(null)

    try {
      const { error } = await supabase.rpc('record_goal_contribution', {
        p_goal_id: goal.id,
        p_amount_minor: amountMinor,
        p_contribution_date: contributionDate || todayIstIso(),
        p_note: noteText.trim() || null,
        p_method: selectedSource ? method : null,
        p_from_account_id: selectedSource ? selectedSource.id : null,
        p_to_account_id: selectedSource && method !== 'set_aside' ? toAccountId || null : null,
      })

      if (error) throw error

      await Promise.all([
        queryClient.invalidateQueries({
          queryKey: workspaceQueryKeys.dashboard(workspaceId),
        }),
        queryClient.invalidateQueries({
          queryKey: workspaceQueryKeys.accounts(workspaceId),
        }),
        queryClient.invalidateQueries({
          queryKey: workspaceQueryKeys.transactions(workspaceId),
        }),
      ])

      const message =
        selectedSource && method === 'set_aside'
          ? `Set aside ${formatMoney(amountMinor, currency)} for "${goal.name}".`
          : `Added ${formatMoney(amountMinor, currency)} to "${goal.name}".`
      onSaved(message)
      onClose()
    } catch (error) {
      setFormError(
        extractErrorMessage(error, 'Could not record contribution. Please try again.'),
      )
    } finally {
      setSubmitting(false)
    }
  }

  const methodOptions: { value: GoalContributionMethod; title: string; detail: string }[] = [
    {
      value: 'set_aside',
      title: 'Keep it',
      detail: selectedSource
        ? `Set aside in ${selectedSource.name}. No transfer recorded.`
        : 'Set aside in the account. No transfer recorded.',
    },
    {
      value: 'moved',
      title: 'Move to another account',
      detail: 'Records a transfer to another bank, cash, or wallet account.',
    },
    {
      value: 'invested',
      title: 'Put into an investment',
      detail: 'Records a transfer into an investment account.',
    },
  ]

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
          <div className="min-w-0">
            <p className="text-[11px] font-extrabold tracking-[0.08em] text-violet-accent uppercase">
              Add money
            </p>
            <h2 id={titleId} className="mt-1 truncate text-xl font-semibold tracking-tight text-ink">
              {goal.name}
            </h2>
            <p className="mt-0.5 text-xs text-ink-soft tabular-nums">
              {formatMoney(savedMinor, currency)} of {formatMoney(targetMinor, currency)}
              {remainingMinor > 0 ? ` · ${formatMoney(remainingMinor, currency)} left` : ' · Target reached'}
            </p>
          </div>
          <button
            type="button"
            onClick={onClose}
            disabled={submitting}
            aria-label="Close contribution form"
            className="flex h-9 w-9 shrink-0 items-center justify-center rounded-full border border-outline text-ink-soft transition hover:bg-canvas hover:text-ink disabled:opacity-50"
          >
            <X className="h-4 w-4" />
          </button>
        </div>

        <form
          onSubmit={(event) => void handleSubmit(event)}
          className="flex flex-1 flex-col overflow-y-auto"
        >
          <div className="flex-1 space-y-5 px-6 py-6">
            <div>
              <label
                htmlFor={amountInputId}
                className="mb-1.5 block text-xs font-bold tracking-[0.06em] text-ink-soft uppercase"
              >
                Contribution amount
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
                  autoFocus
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
              {amountMinor !== null && !amountTooLarge && (
                <p className="mt-1.5 text-xs font-medium text-ink-soft tabular-nums">
                  New saved total:{' '}
                  <span className="font-semibold text-ink">
                    {formatMoney(savedMinor + amountMinor, currency)}
                  </span>
                </p>
              )}
            </div>

            <div>
              <label
                htmlFor={fromSelectId}
                className="mb-1.5 block text-xs font-bold tracking-[0.06em] text-ink-soft uppercase"
              >
                From account
              </label>
              <select
                id={fromSelectId}
                value={fromAccountId}
                onChange={(event) => {
                  setFromAccountId(event.target.value)
                  if (formError) setFormError(null)
                }}
                className="input-surface"
              >
                {sourceAccounts.map((account) => (
                  <option key={account.id} value={account.id}>
                    {account.name} ({formatMoney(Number(account.current_balance_minor ?? 0), currency)})
                  </option>
                ))}
                <option value="">No account (record directly)</option>
              </select>
              {selectedSource && availableMinor !== null && (
                <p className="mt-1.5 text-xs font-medium text-ink-soft tabular-nums">
                  {formatMoney(availableMinor, currency)} available
                </p>
              )}
            </div>

            {selectedSource && (
              <div className="space-y-2.5">
                <p className="text-xs font-bold tracking-[0.06em] text-ink-soft uppercase">
                  How to handle this money
                </p>
                <div className="space-y-2">
                  {methodOptions.map((option) => {
                    const selected = method === option.value
                    return (
                      <button
                        key={option.value}
                        type="button"
                        onClick={() => {
                          setMethod(option.value)
                          if (formError) setFormError(null)
                        }}
                        className={`flex w-full items-start gap-3 rounded-2xl border px-3.5 py-3 text-left transition ${
                          selected
                            ? 'border-violet-accent bg-violet-50/70 ring-1 ring-violet-accent/20'
                            : 'border-outline bg-white hover:bg-canvas/50'
                        }`}
                      >
                        <span
                          className={`mt-0.5 flex h-4 w-4 shrink-0 items-center justify-center rounded-full border ${
                            selected ? 'border-violet-accent' : 'border-input-border'
                          }`}
                        >
                          {selected && (
                            <span className="h-2 w-2 rounded-full bg-violet-accent" />
                          )}
                        </span>
                        <span className="min-w-0">
                          <span className="block text-sm font-semibold text-ink">
                            {option.title}
                          </span>
                          <span className="mt-0.5 block text-xs text-ink-soft">
                            {option.detail}
                          </span>
                        </span>
                      </button>
                    )
                  })}
                </div>

                {method !== 'set_aside' && (
                  <div className="pt-1">
                    <label
                      htmlFor={toSelectId}
                      className="mb-1.5 block text-xs font-bold tracking-[0.06em] text-ink-soft uppercase"
                    >
                      To account
                    </label>
                    {destinationAccounts.length === 0 ? (
                      <p className="rounded-2xl border border-amber-200 bg-amber-50 px-3.5 py-2.5 text-xs font-medium text-amber-800">
                        {method === 'invested'
                          ? 'No investment account in this currency yet.'
                          : 'No other bank, cash, or wallet account in this currency.'}
                      </p>
                    ) : (
                      <select
                        id={toSelectId}
                        value={toAccountId}
                        onChange={(event) => {
                          setToAccountId(event.target.value)
                          if (formError) setFormError(null)
                        }}
                        className="input-surface"
                      >
                        {destinationAccounts.map((account) => (
                          <option key={account.id} value={account.id}>
                            {account.name}
                          </option>
                        ))}
                      </select>
                    )}
                  </div>
                )}
              </div>
            )}

            <div>
              <label
                htmlFor={dateInputId}
                className="mb-1.5 block text-xs font-bold tracking-[0.06em] text-ink-soft uppercase"
              >
                Date
              </label>
              <input
                id={dateInputId}
                type="date"
                min="2000-01-01"
                max={shiftIsoDate(todayIstIso(), 1)}
                value={contributionDate}
                onChange={(event) => {
                  setContributionDate(event.target.value)
                  if (formError) setFormError(null)
                }}
                className="input-surface tabular-nums"
              />
            </div>

            <div>
              <label
                htmlFor={noteInputId}
                className="mb-1.5 block text-xs font-bold tracking-[0.06em] text-ink-soft uppercase"
              >
                Note (optional)
              </label>
              <input
                id={noteInputId}
                type="text"
                maxLength={500}
                placeholder="e.g. Monthly top-up or bonus"
                value={noteText}
                onChange={(event) => {
                  setNoteText(event.target.value)
                  if (formError) setFormError(null)
                }}
                className="input-surface"
              />
            </div>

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
              <span>
                {amountMinor !== null && !amountTooLarge
                  ? `Add ${formatMoney(amountMinor, currency)}`
                  : 'Add money'}
              </span>
            </button>
          </div>
        </form>
      </div>
    </div>
  )
}

export function GoalsPage() {
  const { user } = useAuth()
  const { activeWorkspace, memberRole } = useWorkspace()
  const queryClient = useQueryClient()

  const workspaceId = activeWorkspace?.id
  const baseCurrency = activeWorkspace?.base_currency ?? 'INR'
  const isFamilyWorkspace = activeWorkspace?.workspace_type === 'family'
  const [familyScopeChoice, setFamilyScopeChoice] = useState<PlanScope>('family')
  const planScope: PlanScope = isFamilyWorkspace ? familyScopeChoice : 'personal'

  const canEdit = memberRole !== null && memberRole !== 'viewer'
  const canDeleteFamily = memberRole === 'owner' || memberRole === 'admin'

  const canDeleteGoal = (goal: GoalRow): boolean => {
    if (goal.plan_scope === 'personal' && goal.owner_user_id === user?.id) return true
    return canDeleteFamily
  }

  const canUndoContribution = (goal: GoalRow, row: ContributionRow): boolean =>
    canEdit && (row.created_by === user?.id || canDeleteGoal(goal))

  const [goalDrawerOpen, setGoalDrawerOpen] = useState(false)
  const [goalDrawerMode, setGoalDrawerMode] = useState<'create' | 'edit'>('create')
  const [editingGoal, setEditingGoal] = useState<GoalRow | null>(null)
  const [editingSavedMinor, setEditingSavedMinor] = useState(0)

  const [contributionGoalId, setContributionGoalId] = useState<string | null>(null)
  const [expandedGoalIds, setExpandedGoalIds] = useState<Record<string, boolean>>({})

  const [confirmDeleteId, setConfirmDeleteId] = useState<string | null>(null)
  const [deletingId, setDeletingId] = useState<string | null>(null)
  const [togglingPauseId, setTogglingPauseId] = useState<string | null>(null)
  const [confirmUndoId, setConfirmUndoId] = useState<string | null>(null)
  const [undoingId, setUndoingId] = useState<string | null>(null)
  const [linkGoal, setLinkGoal] = useState<GoalRow | null>(null)
  const [savingLink, setSavingLink] = useState(false)
  const [milestoneGoal, setMilestoneGoal] = useState<GoalRow | null>(null)
  const [milestoneTitle, setMilestoneTitle] = useState('')
  const [milestoneAmount, setMilestoneAmount] = useState('')
  const [milestoneDate, setMilestoneDate] = useState('')
  const [milestoneError, setMilestoneError] = useState<string | null>(null)
  const [savingMilestone, setSavingMilestone] = useState(false)
  const [deletingMilestoneId, setDeletingMilestoneId] = useState<string | null>(null)

  const [actionFeedback, setActionFeedback] = useState<{
    tone: 'success' | 'error'
    message: string
  } | null>(null)

  useEffect(() => {
    setGoalDrawerOpen(false)
    setEditingGoal(null)
    setEditingSavedMinor(0)
    setContributionGoalId(null)
    setExpandedGoalIds({})
    setConfirmDeleteId(null)
    setDeletingId(null)
    setTogglingPauseId(null)
    setConfirmUndoId(null)
    setUndoingId(null)
    setLinkGoal(null)
    setSavingLink(false)
    setMilestoneGoal(null)
    setMilestoneTitle('')
    setMilestoneAmount('')
    setMilestoneDate('')
    setMilestoneError(null)
    setSavingMilestone(false)
    setDeletingMilestoneId(null)
    setActionFeedback(null)
  }, [workspaceId])

  const goalsQuery = useQuery<GoalRow[]>({
    queryKey: [...workspaceQueryKeys.dashboard(workspaceId ?? ''), 'savings_goals'],
    enabled: Boolean(supabase && workspaceId),
    queryFn: async () => {
      if (!supabase || !workspaceId) return []
      const { data, error } = await supabase
        .from('savings_goals')
        .select(
          'id, household_id, name, description, target_amount_minor, current_amount_minor, currency_code, target_date, status, plan_scope, owner_user_id, investment_account_id, created_by, created_at, updated_at',
        )
        .eq('household_id', workspaceId)
        .order('created_at', { ascending: false })
        .limit(500)
      if (error) throw error
      return data ?? []
    },
  })

  const contributionsQuery = useQuery<ContributionRow[]>({
    queryKey: [...workspaceQueryKeys.dashboard(workspaceId ?? ''), 'goal_contributions'],
    enabled: Boolean(supabase && workspaceId),
    queryFn: async () => {
      if (!supabase || !workspaceId) return []
      const { data, error } = await supabase
        .from('goal_contributions')
        .select(
          'id, goal_id, household_id, amount_minor, contribution_date, note, account_id, method, transaction_id, created_by, created_at',
        )
        .eq('household_id', workspaceId)
        .order('contribution_date', { ascending: false })
        .order('created_at', { ascending: false })
        .limit(1000)
      if (error) throw error
      return data ?? []
    },
  })

  const milestonesQuery = useQuery<MilestoneRow[]>({
    queryKey: [...workspaceQueryKeys.dashboard(workspaceId ?? ''), 'goal_milestones'],
    enabled: Boolean(supabase && workspaceId),
    queryFn: async () => {
      if (!supabase || !workspaceId) return []
      const { data, error } = await supabase
        .from('goal_milestones')
        .select('id, goal_id, household_id, title, target_amount_minor, target_date, sort_order, created_by, created_at')
        .eq('household_id', workspaceId)
        .order('sort_order', { ascending: true })
        .order('created_at', { ascending: true })
      if (error) throw error
      return data ?? []
    },
  })

  const milestonesByGoalId = useMemo(() => {
    const map = new Map<string, MilestoneRow[]>()
    for (const m of milestonesQuery.data ?? []) {
      const list = map.get(m.goal_id) ?? []
      list.push(m)
      map.set(m.goal_id, list)
    }
    return map
  }, [milestonesQuery.data])

  const accountsQuery = useWorkspaceAccounts(workspaceId)
  const accounts = accountsQuery.data ?? []

  const investmentAccountIds = useMemo(
    () => accounts.filter((a) => a.account_type === 'investment').map((a) => a.id),
    [accounts],
  )
  const investmentsQuery = useWorkspaceInvestments(workspaceId, investmentAccountIds)

  const marketValueByAccountId = useMemo(() => {
    const map = new Map<string, number>()
    const data = investmentsQuery.data
    if (!data || investmentAccountIds.length === 0) return map
    const latest = latestValuations(data.valuations)
    for (const [accountId, val] of latest.entries()) {
      map.set(accountId, val.valueMinor)
    }
    const todayIso = todayIstIso()
    for (const detail of data.details) {
      if (detail.interest_rate_bps === null || detail.interest_rate_bps <= 0) continue
      const acc = accounts.find((a) => a.id === detail.account_id)
      const accrued = accruedValueMinor({
        openingMinor: Number(acc?.opening_balance_minor ?? 0),
        openingDate: detail.opening_date,
        transfers: data.transfers[detail.account_id] ?? [],
        rateBps: Number(detail.interest_rate_bps),
        compounding: detail.compounding,
        maturityDate: detail.maturity_date,
        asOfIso: todayIso,
      })
      map.set(detail.account_id, accrued)
    }
    return map
  }, [investmentsQuery.data, investmentAccountIds.length, accounts])

  const accountById = useMemo(() => {
    const map = new Map<string, AccountBalanceRow>()
    for (const account of accounts) {
      map.set(account.id, account)
    }
    return map
  }, [accounts])

  const contributionsByGoal = useMemo(() => {
    const map = new Map<string, ContributionRow[]>()
    for (const row of contributionsQuery.data ?? []) {
      const list = map.get(row.goal_id)
      if (list) {
        list.push(row)
      } else {
        map.set(row.goal_id, [row])
      }
    }
    return map
  }, [contributionsQuery.data])

  const goalViews = useMemo<GoalView[]>(() => {
    const scoped = (goalsQuery.data ?? [])
      .filter(
        (goal) =>
          goal.currency_code === baseCurrency && (goal.plan_scope ?? 'family') === planScope,
      )
      .sort((a, b) => {
        const aDate = a.target_date ?? '9999-12-31'
        const bDate = b.target_date ?? '9999-12-31'
        const dateCompare = aDate.localeCompare(bDate)
        if (dateCompare !== 0) return dateCompare
        return a.name.toLowerCase().localeCompare(b.name.toLowerCase())
      })

    return scoped.map((goal) => {
      const contributions = contributionsByGoal.get(goal.id) ?? []
      const baseSaved = Math.max(0, Number(goal.current_amount_minor ?? 0))
      const linkedAccount = goal.investment_account_id
        ? accountById.get(goal.investment_account_id) ?? null
        : null

      let savedMinor = baseSaved
      if (linkedAccount) {
        let putInMinor = 0
        for (const row of contributions) {
          if (row.account_id === linkedAccount.id) {
            putInMinor += Number(row.amount_minor ?? 0)
          }
        }
        // Matches Flutter dashboard_screen._marketValues override + goals_screen._savedOf.
        const worthMinor =
          linkedAccount.account_type === 'investment'
            ? (marketValueByAccountId.get(linkedAccount.id) ??
              Number(linkedAccount.current_balance_minor ?? 0))
            : Number(linkedAccount.current_balance_minor ?? 0)
        savedMinor = Math.max(0, baseSaved - putInMinor + worthMinor)
      }

      const targetMinor = Math.max(0, Number(goal.target_amount_minor ?? 0))
      const remainingMinor = Math.max(0, targetMinor - savedMinor)
      const ratio = targetMinor > 0 ? Math.min(1, Math.max(0, savedMinor / targetMinor)) : 0
      const percent = targetMinor > 0 ? Math.floor((savedMinor * 100) / targetMinor) : 0
      const effectiveStatus: GoalStatus =
        goal.status === 'paused'
          ? 'paused'
          : targetMinor > 0 && savedMinor >= targetMinor
            ? 'completed'
            : 'active'

      return {
        goal,
        savedMinor,
        targetMinor,
        remainingMinor,
        ratio,
        percent,
        effectiveStatus,
        contributions,
        linkedAccount,
      }
    })
  }, [goalsQuery.data, baseCurrency, planScope, contributionsByGoal, accountById, marketValueByAccountId])

  const totals = useMemo(() => {
    let totalSavedMinor = 0
    let totalTargetMinor = 0
    let totalRemainingMinor = 0
    let activeCount = 0
    let completedCount = 0
    let pausedCount = 0

    for (const view of goalViews) {
      totalSavedMinor += view.savedMinor
      totalTargetMinor += view.targetMinor
      totalRemainingMinor += view.remainingMinor
      if (view.effectiveStatus === 'completed') {
        completedCount += 1
      } else if (view.effectiveStatus === 'paused') {
        pausedCount += 1
      } else {
        activeCount += 1
      }
    }

    return {
      totalSavedMinor,
      totalTargetMinor,
      totalRemainingMinor,
      activeCount,
      completedCount,
      pausedCount,
      overallPercent:
        totalTargetMinor > 0 ? Math.floor((totalSavedMinor * 100) / totalTargetMinor) : 0,
    }
  }, [goalViews])

  const contributionGoalView = useMemo(
    () =>
      contributionGoalId
        ? goalViews.find((view) => view.goal.id === contributionGoalId) ?? null
        : null,
    [contributionGoalId, goalViews],
  )

  const openCreateDrawer = () => {
    setGoalDrawerMode('create')
    setEditingGoal(null)
    setEditingSavedMinor(0)
    setActionFeedback(null)
    setGoalDrawerOpen(true)
  }

  const openEditDrawer = (view: GoalView) => {
    setGoalDrawerMode('edit')
    setEditingGoal(view.goal)
    setEditingSavedMinor(view.savedMinor)
    setActionFeedback(null)
    setGoalDrawerOpen(true)
  }

  const toggleHistory = (goalId: string) => {
    setExpandedGoalIds((prev) => ({ ...prev, [goalId]: !prev[goalId] }))
    setConfirmUndoId(null)
  }

  const handleTogglePause = async (view: GoalView) => {
    if (!supabase || !workspaceId || !canEdit || togglingPauseId) return
    const isPaused = view.goal.status === 'paused'
    const nextStatus: GoalStatus = isPaused
      ? view.savedMinor >= view.targetMinor
        ? 'completed'
        : 'active'
      : 'paused'

    setTogglingPauseId(view.goal.id)
    setActionFeedback(null)

    try {
      const { error } = await supabase
        .from('savings_goals')
        .update({
          status: nextStatus,
          updated_at: new Date().toISOString(),
        })
        .eq('id', view.goal.id)
        .eq('household_id', workspaceId)

      if (error) throw error

      await queryClient.invalidateQueries({
        queryKey: workspaceQueryKeys.dashboard(workspaceId),
      })
      setActionFeedback({
        tone: 'success',
        message: isPaused
          ? `Resumed "${view.goal.name}".`
          : `Paused "${view.goal.name}".`,
      })
    } catch (error) {
      setActionFeedback({
        tone: 'error',
        message: `Could not update goal: ${extractErrorMessage(error, 'Unknown error.')}`,
      })
    } finally {
      setTogglingPauseId(null)
    }
  }

  const handleDeleteGoal = async (goal: GoalRow) => {
    if (!supabase || !workspaceId || !canDeleteGoal(goal) || deletingId) return
    setDeletingId(goal.id)
    setActionFeedback(null)

    try {
      const { error } = await supabase
        .from('savings_goals')
        .delete()
        .eq('id', goal.id)
        .eq('household_id', workspaceId)

      if (error) throw error

      setConfirmDeleteId(null)
      await queryClient.invalidateQueries({
        queryKey: workspaceQueryKeys.dashboard(workspaceId),
      })
      setActionFeedback({
        tone: 'success',
        message: `Deleted "${goal.name}".`,
      })
    } catch (error) {
      setActionFeedback({
        tone: 'error',
        message: `Could not delete goal: ${extractErrorMessage(error, 'Unknown error.')}`,
      })
    } finally {
      setDeletingId(null)
    }
  }

  const handleDeleteMilestone = async (goal: GoalRow, milestone: MilestoneRow) => {
    if (!supabase || !workspaceId || !canDeleteGoal(goal) || deletingMilestoneId) return
    setDeletingMilestoneId(milestone.id)
    setActionFeedback(null)

    try {
      const { error } = await supabase
        .from('goal_milestones')
        .delete()
        .eq('id', milestone.id)
        .eq('household_id', workspaceId)

      if (error) throw error

      await queryClient.invalidateQueries({
        queryKey: workspaceQueryKeys.dashboard(workspaceId),
      })
      setActionFeedback({
        tone: 'success',
        message: 'Milestone deleted.',
      })
    } catch (error) {
      setActionFeedback({
        tone: 'error',
        message: extractErrorMessage(error, 'Could not delete milestone.'),
      })
    } finally {
      setDeletingMilestoneId(null)
    }
  }

  const handleUndoContribution = async (row: ContributionRow) => {
    if (!supabase || !workspaceId || undoingId) return
    setUndoingId(row.id)
    setActionFeedback(null)

    try {
      const { error } = await supabase.rpc('remove_goal_contribution', {
        p_contribution_id: row.id,
      })

      if (error) throw error

      setConfirmUndoId(null)
      await Promise.all([
        queryClient.invalidateQueries({
          queryKey: workspaceQueryKeys.dashboard(workspaceId),
        }),
        queryClient.invalidateQueries({
          queryKey: workspaceQueryKeys.accounts(workspaceId),
        }),
        queryClient.invalidateQueries({
          queryKey: workspaceQueryKeys.transactions(workspaceId),
        }),
      ])
      setActionFeedback({
        tone: 'success',
        message: `Undid contribution of ${formatMoney(Number(row.amount_minor ?? 0), baseCurrency)}.`,
      })
    } catch (error) {
      setActionFeedback({
        tone: 'error',
        message: `Could not undo contribution: ${extractErrorMessage(error, 'Unknown error.')}`,
      })
    } finally {
      setUndoingId(null)
    }
  }

  const isLoading =
    goalsQuery.isLoading || contributionsQuery.isLoading || accountsQuery.isLoading
  const loadError = goalsQuery.error ?? contributionsQuery.error ?? accountsQuery.error

  const activeSummaryParts: string[] = []
  if (totals.completedCount > 0) {
    activeSummaryParts.push(`${totals.completedCount} completed`)
  }
  if (totals.pausedCount > 0) {
    activeSummaryParts.push(`${totals.pausedCount} paused`)
  }

  return (
    <section className="space-y-6">
      <div className="flex flex-wrap items-end justify-between gap-3">
        <div>
          <p className="text-xs font-extrabold tracking-[0.08em] text-violet-accent">PLAN</p>
          <h1 className="mt-1 text-3xl font-normal tracking-tight text-ink">Goals</h1>
          <p className="mt-1 text-sm text-ink-soft">
            Track savings targets and contributions in {activeWorkspace?.name ?? 'your workspace'}.
          </p>
        </div>

        <div className="flex flex-wrap items-center gap-2.5">
          {isFamilyWorkspace && (
            <div
              role="tablist"
              aria-label="Goals scope"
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
          {canEdit ? (
            <button
              type="button"
              onClick={openCreateDrawer}
              className="btn-gradient inline-flex shrink-0 items-center gap-1.5 rounded-full px-4 py-2 text-sm font-semibold whitespace-nowrap"
            >
              <Plus className="h-4 w-4" />
              <span>Add goal</span>
            </button>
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

      {/* Summary cards */}
      <div className="grid grid-cols-1 gap-4 sm:grid-cols-3">
        <div className="card-surface overflow-hidden">
          <div className="gradient-primary h-1" />
          <div className="p-5">
            <p className="text-xs font-bold tracking-[0.08em] text-ink-soft uppercase">
              Total saved
            </p>
            <p className="mt-2 text-2xl font-semibold text-ink tabular-nums">
              {formatMoney(totals.totalSavedMinor, baseCurrency)}
            </p>
            <p className="mt-1 text-xs text-ink-soft tabular-nums">
              {totals.totalTargetMinor > 0
                ? `${totals.overallPercent}% of total target`
                : 'No savings goals yet'}
            </p>
          </div>
        </div>

        <div className="card-surface p-5">
          <p className="text-xs font-bold tracking-[0.08em] text-ink-soft uppercase">
            Total target
          </p>
          <p className="mt-2 text-2xl font-semibold text-ink tabular-nums">
            {formatMoney(totals.totalTargetMinor, baseCurrency)}
          </p>
          <p className="mt-1 text-xs text-ink-soft tabular-nums">
            {goalViews.length === 0
              ? 'Add a goal to start tracking'
              : totals.totalRemainingMinor > 0
                ? `${formatMoney(totals.totalRemainingMinor, baseCurrency)} left to save`
                : 'All targets reached'}
          </p>
        </div>

        <div className="card-surface p-5">
          <p className="text-xs font-bold tracking-[0.08em] text-ink-soft uppercase">
            Active goals
          </p>
          <p className="mt-2 text-2xl font-semibold text-ink tabular-nums">
            {totals.activeCount}
          </p>
          <p className="mt-1 text-xs text-ink-soft tabular-nums">
            {activeSummaryParts.length > 0
              ? activeSummaryParts.join(' · ')
              : `${goalViews.length} total ${goalViews.length === 1 ? 'goal' : 'goals'}`}
          </p>
        </div>
      </div>

      {isLoading ? (
        <div className="card-surface flex items-center gap-3 p-6 text-sm font-medium text-ink-soft">
          <Loader2 className="h-4 w-4 animate-spin text-violet-accent" />
          <span>Loading savings goals…</span>
        </div>
      ) : loadError ? (
        <div className="card-surface p-6">
          <div className="flex items-start gap-2.5 text-sm font-medium text-negative">
            <AlertCircle className="mt-0.5 h-4 w-4 shrink-0" />
            <span>
              Could not load goals:{' '}
              {extractErrorMessage(loadError, 'Please check your connection and try again.')}
            </span>
          </div>
          <button
            type="button"
            onClick={() => {
              void goalsQuery.refetch()
              void contributionsQuery.refetch()
              void accountsQuery.refetch()
            }}
            className="btn-gradient mt-4 rounded-full px-4 py-2 text-sm font-semibold"
          >
            Try again
          </button>
        </div>
      ) : goalViews.length === 0 ? (
        <div className="card-surface p-8 text-center">
          <div className="mx-auto flex h-12 w-12 items-center justify-center rounded-2xl bg-violet-50 text-violet-accent">
            <Target className="h-6 w-6" />
          </div>
          <h2 className="mt-3 text-base font-semibold text-ink">No savings goals yet</h2>
          <p className="mx-auto mt-1 max-w-md text-sm text-ink-soft">
            {canEdit
              ? 'Create a savings goal for an emergency fund, big purchase, or milestone and record contributions as you go.'
              : 'No savings goals have been added for this workspace yet.'}
          </p>
          {canEdit && (
            <button
              type="button"
              onClick={openCreateDrawer}
              className="btn-gradient mt-5 inline-flex items-center gap-1.5 rounded-full px-5 py-2.5 text-sm font-semibold"
            >
              <Plus className="h-4 w-4" />
              <span>Add goal</span>
            </button>
          )}
        </div>
      ) : (
        <div className="card-surface overflow-hidden">
          <div className="flex flex-wrap items-center justify-between gap-2 border-b border-outline px-4 py-4 sm:px-6">
            <div>
              <h2 className="text-sm font-semibold text-ink">Savings goals</h2>
              <p className="text-xs text-ink-soft">
                {planScope === 'personal' ? 'Personal' : 'Shared family'} targets in {baseCurrency}
              </p>
            </div>
            <span className="rounded-full border border-outline bg-canvas/60 px-3 py-1 text-xs font-semibold text-ink-soft tabular-nums">
              {totals.overallPercent}% saved overall
            </span>
          </div>

          <ul className="divide-y divide-outline">
            {goalViews.map((view) => {
              const {
                goal,
                savedMinor,
                targetMinor,
                remainingMinor,
                ratio,
                percent,
                effectiveStatus,
                contributions,
                linkedAccount,
              } = view

              const barWidth = Math.min(100, Math.max(0, ratio * 100))
              const allowDelete = canDeleteGoal(goal)
              const isConfirmingDelete = confirmDeleteId === goal.id
              const isDeleting = deletingId === goal.id
              const isTogglingPause = togglingPauseId === goal.id
              const isExpanded = Boolean(expandedGoalIds[goal.id])

              const statusBadge =
                effectiveStatus === 'completed' ? (
                  <span className="inline-flex shrink-0 items-center rounded-full bg-emerald-50 px-2.5 py-0.5 text-[11px] font-semibold text-positive ring-1 ring-emerald-200 whitespace-nowrap">
                    Completed
                  </span>
                ) : effectiveStatus === 'paused' ? (
                  <span className="inline-flex shrink-0 items-center rounded-full bg-canvas px-2.5 py-0.5 text-[11px] font-semibold text-ink-soft ring-1 ring-outline whitespace-nowrap">
                    Paused
                  </span>
                ) : (
                  <span className="inline-flex shrink-0 items-center rounded-full bg-violet-50 px-2.5 py-0.5 text-[11px] font-semibold text-violet-accent ring-1 ring-violet-200 whitespace-nowrap">
                    In progress
                  </span>
                )

              return (
                <li
                  key={goal.id}
                  className="space-y-3 p-4 transition hover:bg-canvas/40 sm:px-6 sm:py-5"
                >
                  <div className="flex flex-wrap items-start justify-between gap-3">
                    <div className="min-w-0 flex-1">
                      <div className="flex flex-wrap items-center gap-2">
                        <span className="text-sm font-semibold text-ink">{goal.name}</span>
                        {statusBadge}
                      </div>
                      {goal.description && (
                        <p className="mt-1 line-clamp-2 text-xs text-ink-soft">
                          {goal.description}
                        </p>
                      )}
                      <p className="mt-1 text-xs text-ink-soft tabular-nums">
                        {goal.target_date
                          ? `Target ${formatGoalDate(goal.target_date)}`
                          : 'No target date'}
                        {' · '}
                        {percent}% saved
                        {linkedAccount ? ` · Linked to ${linkedAccount.name}` : ''}
                      </p>
                    </div>

                    <div className="flex flex-wrap items-center gap-3">
                      <div className="text-right tabular-nums">
                        <p className="text-sm font-semibold text-ink">
                          {formatMoney(savedMinor, baseCurrency)}{' '}
                          <span className="font-normal text-ink-soft">
                            of {formatMoney(targetMinor, baseCurrency)}
                          </span>
                        </p>
                        <p
                          className={`text-xs font-medium ${
                            remainingMinor === 0 ? 'text-positive' : 'text-ink-soft'
                          }`}
                        >
                          {remainingMinor === 0
                            ? 'Target reached'
                            : `${formatMoney(remainingMinor, baseCurrency)} left`}
                        </p>
                      </div>

                      {(canEdit || allowDelete) && (
                        <div className="flex flex-wrap items-center gap-1.5">
                          {isConfirmingDelete ? (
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
                                onClick={() => void handleDeleteGoal(goal)}
                                disabled={isDeleting}
                                className="inline-flex items-center gap-1 rounded-full bg-red-600 px-3 py-1 text-xs font-semibold text-white transition hover:bg-red-700 disabled:opacity-60"
                              >
                                {isDeleting && <Loader2 className="h-3 w-3 animate-spin" />}
                                <span>Delete</span>
                              </button>
                            </>
                          ) : (
                            <>
                              {canEdit && effectiveStatus !== 'paused' && (
                                <button
                                  type="button"
                                  onClick={() => {
                                    setActionFeedback(null)
                                    setContributionGoalId(goal.id)
                                  }}
                                  className="rounded-full border border-outline bg-white px-3 py-1 text-xs font-semibold text-violet-accent transition hover:border-violet-300 hover:bg-violet-50 whitespace-nowrap"
                                >
                                  Add money
                                </button>
                              )}
                              {canEdit && (
                                <button
                                  type="button"
                                  onClick={() => void handleTogglePause(view)}
                                  disabled={isTogglingPause}
                                  aria-label={
                                    goal.status === 'paused'
                                      ? `Resume ${goal.name}`
                                      : `Pause ${goal.name}`
                                  }
                                  title={goal.status === 'paused' ? 'Resume goal' : 'Pause goal'}
                                  className="flex h-8 w-8 items-center justify-center rounded-full border border-outline bg-white text-ink-soft transition hover:border-violet-300 hover:text-violet-accent disabled:opacity-50"
                                >
                                  {isTogglingPause ? (
                                    <Loader2 className="h-3.5 w-3.5 animate-spin" />
                                  ) : goal.status === 'paused' ? (
                                    <Play className="h-3.5 w-3.5" />
                                  ) : (
                                    <Pause className="h-3.5 w-3.5" />
                                  )}
                                </button>
                              )}
                              {canEdit && (
                                <button
                                  type="button"
                                  onClick={() => {
                                    setActionFeedback(null)
                                    setLinkGoal(goal)
                                  }}
                                  aria-label={`Link investment to ${goal.name}`}
                                  title={linkedAccount ? 'Change linked investment' : 'Link investment'}
                                  className={`flex h-8 w-8 items-center justify-center rounded-full border transition ${
                                    linkedAccount
                                      ? 'border-violet-300 bg-violet-50 text-violet-accent'
                                      : 'border-outline bg-white text-ink-soft hover:border-violet-300 hover:text-violet-accent'
                                  }`}
                                >
                                  <Link2 className="h-3.5 w-3.5" />
                                </button>
                              )}
                              {canEdit && (
                                <button
                                  type="button"
                                  onClick={() => openEditDrawer(view)}
                                  aria-label={`Edit ${goal.name}`}
                                  className="flex h-8 w-8 items-center justify-center rounded-full border border-outline bg-white text-ink-soft transition hover:border-violet-300 hover:text-violet-accent"
                                >
                                  <Pencil className="h-3.5 w-3.5" />
                                </button>
                              )}
                              {allowDelete && (
                                <button
                                  type="button"
                                  onClick={() => setConfirmDeleteId(goal.id)}
                                  aria-label={`Delete ${goal.name}`}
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
                    aria-label={`${goal.name} savings progress`}
                    aria-valuenow={Math.min(percent, 100)}
                    aria-valuemin={0}
                    aria-valuemax={100}
                    className="h-2.5 w-full overflow-hidden rounded-full bg-canvas"
                  >
                    <div
                      className={`h-full rounded-full transition-all duration-300 ${
                        effectiveStatus === 'completed'
                          ? 'bg-emerald-600'
                          : effectiveStatus === 'paused'
                            ? 'bg-ink-soft/40'
                            : 'gradient-primary'
                      }`}
                      style={{ width: `${barWidth}%` }}
                    />
                  </div>

                  {/* Goal milestones */}
                  {((milestonesByGoalId.get(goal.id)?.length ?? 0) > 0 || canEdit) && (
                    <div className="space-y-1.5">
                      <div className="flex items-center justify-between gap-2">
                        <span className="text-[11px] font-bold tracking-[0.04em] text-ink-soft uppercase">
                          Milestones
                        </span>
                        {canEdit && (
                          <button
                            type="button"
                            onClick={() => {
                              setActionFeedback(null)
                              setMilestoneGoal(goal)
                              setMilestoneTitle('')
                              setMilestoneAmount('')
                              setMilestoneDate('')
                              setMilestoneError(null)
                            }}
                            className="inline-flex items-center gap-1 text-[11px] font-semibold text-violet-accent hover:underline"
                          >
                            <Plus className="h-3 w-3" />
                            <span>Add milestone</span>
                          </button>
                        )}
                      </div>
                      {(milestonesByGoalId.get(goal.id) ?? []).length > 0 && (
                        <div className="flex flex-wrap gap-1.5">
                          {(milestonesByGoalId.get(goal.id) ?? []).map((milestone) => {
                            const reached = savedMinor >= Number(milestone.target_amount_minor)
                            const allowDeleteMilestone = canDeleteGoal(goal)
                            const isDeletingMilestone = deletingMilestoneId === milestone.id

                            return (
                              <span
                                key={milestone.id}
                                className={`inline-flex items-center gap-1.5 rounded-full px-2.5 py-1 text-[11px] font-semibold ${
                                  reached
                                    ? 'bg-emerald-50 text-positive ring-1 ring-emerald-200'
                                    : 'bg-canvas text-ink-soft ring-1 ring-outline'
                                }`}
                              >
                                {reached && <CheckCircle2 className="h-3 w-3 shrink-0" />}
                                <span>{milestone.title}</span>
                                <span className="tabular-nums opacity-80">
                                  (
                                  {formatMoney(Number(milestone.target_amount_minor), baseCurrency, {
                                    decimalDigits: 0,
                                  })}
                                  )
                                </span>
                                {milestone.target_date && (
                                  <span className="text-[10px] opacity-70">
                                    · {formatGoalDate(milestone.target_date)}
                                  </span>
                                )}
                                {allowDeleteMilestone && (
                                  <button
                                    type="button"
                                    disabled={isDeletingMilestone}
                                    aria-label={`Delete milestone ${milestone.title}`}
                                    onClick={() => void handleDeleteMilestone(goal, milestone)}
                                    className="ml-0.5 rounded-full p-0.5 hover:bg-black/10 disabled:opacity-50"
                                  >
                                    {isDeletingMilestone ? (
                                      <Loader2 className="h-2.5 w-2.5 animate-spin" />
                                    ) : (
                                      <X className="h-2.5 w-2.5" />
                                    )}
                                  </button>
                                )}
                              </span>
                            )
                          })}
                        </div>
                      )}
                    </div>
                  )}

                  {contributions.length > 0 && (
                    <div>
                      <button
                        type="button"
                        onClick={() => toggleHistory(goal.id)}
                        className="inline-flex items-center gap-1.5 text-xs font-semibold text-ink-soft transition hover:text-ink"
                      >
                        <History className="h-3.5 w-3.5" />
                        <span className="tabular-nums">
                          {contributions.length}{' '}
                          {contributions.length === 1 ? 'contribution' : 'contributions'}
                        </span>
                        {isExpanded ? (
                          <ChevronUp className="h-3.5 w-3.5" />
                        ) : (
                          <ChevronDown className="h-3.5 w-3.5" />
                        )}
                      </button>

                      {isExpanded && (
                        <ul className="mt-2.5 divide-y divide-outline rounded-2xl border border-outline bg-white">
                          {contributions.map((row) => {
                            const allowUndo = canUndoContribution(goal, row)
                            const isConfirmingUndo = confirmUndoId === row.id
                            const isUndoing = undoingId === row.id
                            const methodText = contributionMethodLabel(row, accountById)

                            return (
                              <li
                                key={row.id}
                                className="flex flex-wrap items-center justify-between gap-2.5 px-3.5 py-2.5 text-xs"
                              >
                                <div className="min-w-0">
                                  <p className="font-semibold text-ink tabular-nums">
                                    {formatMoney(Number(row.amount_minor ?? 0), baseCurrency)}
                                    <span className="ml-2 font-normal text-ink-soft">
                                      {formatGoalDate(row.contribution_date)}
                                    </span>
                                  </p>
                                  <p className="mt-0.5 text-ink-soft">
                                    {methodText}
                                    {row.note ? ` · ${row.note}` : ''}
                                  </p>
                                </div>

                                {allowUndo && (
                                  <div className="flex items-center gap-1.5">
                                    {isConfirmingUndo ? (
                                      <>
                                        <button
                                          type="button"
                                          onClick={() => setConfirmUndoId(null)}
                                          disabled={isUndoing}
                                          className="rounded-full border border-outline bg-white px-2.5 py-1 text-[11px] font-semibold text-ink-soft transition hover:text-ink disabled:opacity-50"
                                        >
                                          Cancel
                                        </button>
                                        <button
                                          type="button"
                                          onClick={() => void handleUndoContribution(row)}
                                          disabled={isUndoing}
                                          className="inline-flex items-center gap-1 rounded-full bg-red-600 px-2.5 py-1 text-[11px] font-semibold text-white transition hover:bg-red-700 disabled:opacity-60"
                                        >
                                          {isUndoing && (
                                            <Loader2 className="h-3 w-3 animate-spin" />
                                          )}
                                          <span>Undo</span>
                                        </button>
                                      </>
                                    ) : (
                                      <button
                                        type="button"
                                        onClick={() => setConfirmUndoId(row.id)}
                                        className="inline-flex items-center gap-1 rounded-full border border-outline bg-white px-2.5 py-1 text-[11px] font-semibold text-ink-soft transition hover:border-rose-300 hover:text-negative"
                                      >
                                        <RotateCcw className="h-3 w-3" />
                                        <span>Undo</span>
                                      </button>
                                    )}
                                  </div>
                                )}
                              </li>
                            )
                          })}
                        </ul>
                      )}
                    </div>
                  )}
                </li>
              )
            })}
          </ul>
        </div>
      )}

      <GoalFormDrawer
        open={goalDrawerOpen}
        mode={goalDrawerMode}
        editingGoal={editingGoal}
        editingSavedMinor={editingSavedMinor}
        baseCurrency={baseCurrency}
        planScope={planScope}
        workspaceId={workspaceId}
        userId={user?.id}
        onClose={() => setGoalDrawerOpen(false)}
        onSaved={(message) => setActionFeedback({ tone: 'success', message })}
      />

      <ContributionDrawer
        open={contributionGoalView !== null}
        goalView={contributionGoalView}
        accounts={accounts}
        workspaceId={workspaceId}
        onClose={() => setContributionGoalId(null)}
        onSaved={(message) => setActionFeedback({ tone: 'success', message })}
      />

      {linkGoal && (
        <div className="fixed inset-0 z-50 flex items-center justify-center p-4">
          <button
            type="button"
            aria-label="Close link investment dialog"
            onClick={() => !savingLink && setLinkGoal(null)}
            className="fixed inset-0 bg-ink/30 backdrop-blur-[2px]"
          />
          <div className="relative z-10 w-full max-w-sm rounded-3xl border border-outline bg-white p-6 shadow-2xl">
            <h3 className="text-lg font-bold text-ink">Link investment</h3>
            <p className="mt-1 text-xs text-ink-soft">
              Choose an investment in {linkGoal.currency_code} whose value counts towards “{linkGoal.name}”.
            </p>
            <div className="mt-4 space-y-2">
              {accounts
                .filter(
                  (a) =>
                    a.account_type === 'investment' &&
                    a.currency_code === linkGoal.currency_code,
                )
                .map((inv) => {
                  const selected = linkGoal.investment_account_id === inv.id
                  return (
                    <button
                      key={inv.id}
                      type="button"
                      disabled={savingLink}
                      onClick={() => {
                        setSavingLink(true)
                        void setGoalInvestment(linkGoal.id, selected ? null : inv.id)
                          .then(async () => {
                            if (workspaceId) {
                              await Promise.all([
                                queryClient.invalidateQueries({
                                  queryKey: workspaceQueryKeys.dashboard(workspaceId),
                                }),
                                queryClient.invalidateQueries({
                                  queryKey: workspaceQueryKeys.investments(workspaceId),
                                }),
                              ])
                            }
                            setActionFeedback({
                              tone: 'success',
                              message: selected
                                ? `Unlinked ${inv.name} from "${linkGoal.name}".`
                                : `Linked ${inv.name} to "${linkGoal.name}".`,
                            })
                            setLinkGoal(null)
                          })
                          .catch((err) => {
                            setActionFeedback({
                              tone: 'error',
                              message: extractErrorMessage(err, 'Could not update goal investment link.'),
                            })
                          })
                          .finally(() => setSavingLink(false))
                      }}
                      className={`flex w-full items-center justify-between rounded-2xl border px-3.5 py-2.5 text-left text-xs font-semibold transition ${
                        selected
                          ? 'border-violet-accent bg-violet-50 text-violet-accent'
                          : 'border-outline bg-white text-ink hover:bg-canvas'
                      }`}
                    >
                      <span className="truncate">{inv.name}</span>
                      <span className="shrink-0 text-[11px] font-bold">
                        {selected ? 'Unlink' : 'Link'}
                      </span>
                    </button>
                  )
                })}
              {accounts.filter(
                (a) =>
                  a.account_type === 'investment' &&
                  a.currency_code === linkGoal.currency_code,
              ).length === 0 && (
                <p className="py-3 text-center text-xs text-ink-soft">
                  No investment accounts in {linkGoal.currency_code} yet.
                </p>
              )}
            </div>
            <div className="mt-4 flex justify-end gap-2">
              {linkGoal.investment_account_id && (
                <button
                  type="button"
                  disabled={savingLink}
                  onClick={() => {
                    setSavingLink(true)
                    void setGoalInvestment(linkGoal.id, null)
                      .then(async () => {
                        if (workspaceId) {
                          await Promise.all([
                            queryClient.invalidateQueries({
                              queryKey: workspaceQueryKeys.dashboard(workspaceId),
                            }),
                            queryClient.invalidateQueries({
                              queryKey: workspaceQueryKeys.investments(workspaceId),
                            }),
                          ])
                        }
                        setActionFeedback({
                          tone: 'success',
                          message: `Unlinked investment from "${linkGoal.name}".`,
                        })
                        setLinkGoal(null)
                      })
                      .catch((err) => {
                        setActionFeedback({
                          tone: 'error',
                          message: extractErrorMessage(err, 'Could not unlink investment.'),
                        })
                      })
                      .finally(() => setSavingLink(false))
                  }}
                  className="rounded-full border border-red-200 px-3.5 py-1.5 text-xs font-semibold text-negative hover:bg-red-50"
                >
                  Unlink
                </button>
              )}
              <button
                type="button"
                disabled={savingLink}
                onClick={() => setLinkGoal(null)}
                className="rounded-full border border-outline px-4 py-1.5 text-xs font-semibold text-ink-soft hover:bg-canvas"
              >
                Close
              </button>
            </div>
          </div>
        </div>
      )}

      {milestoneGoal && (
        <div className="fixed inset-0 z-50 flex items-center justify-center p-4">
          <button
            type="button"
            aria-label="Close milestone dialog"
            onClick={() => !savingMilestone && setMilestoneGoal(null)}
            className="fixed inset-0 bg-ink/30 backdrop-blur-[2px]"
          />
          <div className="relative z-10 w-full max-w-sm rounded-3xl border border-outline bg-white p-6 shadow-2xl">
            <h3 className="text-lg font-bold text-ink">Add milestone</h3>
            <p className="mt-1 text-xs text-ink-soft">
              Break “{milestoneGoal.name}” into a smaller checkpoint.
            </p>
            <div className="mt-4 space-y-3 text-xs">
              <div>
                <label className="mb-1 block font-semibold text-ink-soft">Title</label>
                <input
                  type="text"
                  maxLength={100}
                  value={milestoneTitle}
                  onChange={(e) => setMilestoneTitle(e.target.value)}
                  placeholder="e.g. First ₹50,000"
                  className="input-surface text-xs"
                />
              </div>
              <div>
                <label className="mb-1 block font-semibold text-ink-soft">
                  Target amount ({milestoneGoal.currency_code})
                </label>
                <input
                  type="text"
                  inputMode="decimal"
                  value={milestoneAmount}
                  onChange={(e) => setMilestoneAmount(e.target.value)}
                  placeholder="0"
                  className="input-surface text-xs"
                />
              </div>
              <div>
                <label className="mb-1 block font-semibold text-ink-soft">
                  Target date (optional)
                </label>
                <input
                  type="date"
                  value={milestoneDate}
                  onChange={(e) => setMilestoneDate(e.target.value)}
                  className="input-surface text-xs"
                />
              </div>
              {milestoneError && (
                <p className="font-medium text-negative">{milestoneError}</p>
              )}
            </div>
            <div className="mt-5 flex justify-end gap-2">
              <button
                type="button"
                disabled={savingMilestone}
                onClick={() => setMilestoneGoal(null)}
                className="rounded-full border border-outline px-4 py-2 text-xs font-semibold text-ink-soft hover:bg-canvas"
              >
                Cancel
              </button>
              <button
                type="button"
                disabled={savingMilestone}
                onClick={() => {
                  const title = milestoneTitle.trim()
                  const amountMinor = parseAmountMinor(milestoneAmount)
                  if (title.length < 2 || title.length > 100) {
                    setMilestoneError('Enter a title between 2 and 100 characters.')
                    return
                  }
                  if (amountMinor === null || amountMinor <= 0) {
                    setMilestoneError('Enter a target amount greater than zero.')
                    return
                  }
                  if (!supabase || !workspaceId || !user?.id) return
                  const client = supabase
                  const goalId = milestoneGoal.id
                  const userId = user.id
                  setSavingMilestone(true)
                  setMilestoneError(null)
                  const existingCount = milestonesByGoalId.get(goalId)?.length ?? 0
                  void (async () => {
                    try {
                      const { error } = await client.from('goal_milestones').insert({
                        goal_id: goalId,
                        household_id: workspaceId,
                        title,
                        target_amount_minor: amountMinor,
                        target_date: milestoneDate.trim() || null,
                        sort_order: existingCount,
                        created_by: userId,
                      })
                      if (error) throw error
                      await queryClient.invalidateQueries({
                        queryKey: workspaceQueryKeys.dashboard(workspaceId),
                      })
                      setActionFeedback({ tone: 'success', message: 'Milestone added.' })
                      setMilestoneGoal(null)
                    } catch (err) {
                      setMilestoneError(extractErrorMessage(err, 'Could not add milestone.'))
                    } finally {
                      setSavingMilestone(false)
                    }
                  })()
                }}
                className="btn-gradient inline-flex items-center gap-1.5 rounded-full px-4 py-2 text-xs font-semibold"
              >
                {savingMilestone && <Loader2 className="h-3.5 w-3.5 animate-spin" />}
                Save
              </button>
            </div>
          </div>
        </div>
      )}
    </section>
  )
}
