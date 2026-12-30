import { useQueryClient } from '@tanstack/react-query'
import { AlertCircle, Loader2, X } from 'lucide-react'
import { useEffect, useId, useMemo, useState, type FormEvent } from 'react'
import { useAuth } from '../contexts/AuthContext'
import { useWorkspace, workspaceQueryKeys } from '../contexts/WorkspaceContext'
import type { RecurringFrequency, TransactionType } from '../lib/database.types'
import {
  formatIsoDate,
  isLastDayOfMonthIso,
  parseIsoDateParts,
  shiftIsoDate,
  todayIstIso,
} from '../lib/dateUtils'
import { currencySymbol } from '../lib/moneyFormat'
import {
  createRecurringTransaction,
  describeRecurringError,
  dueDayOf,
  minorToInputText,
  parsePositiveMinor,
  postDueRecurringTransactions,
  scheduleDescription,
  updateRecurringTransaction,
  type RecurringRow,
} from '../lib/recurringRules'
import {
  categoriesOfKind,
  useWorkspaceCategories,
  type AccountBalanceRow,
} from '../lib/workspaceData'
import { CategoryPicker } from './CategoryPicker'

interface RecurringDrawerProps {
  open: boolean
  onClose: () => void
  accounts: AccountBalanceRow[]
  existing?: RecurringRow | null
  onSaved?: (message: string) => void
}

const TYPE_OPTIONS: { value: TransactionType; label: string }[] = [
  { value: 'expense', label: 'Expense' },
  { value: 'income', label: 'Income' },
  { value: 'transfer', label: 'Transfer' },
]

const FREQUENCY_OPTIONS: { value: RecurringFrequency; label: string }[] = [
  { value: 'weekly', label: 'Weekly' },
  { value: 'monthly', label: 'Monthly' },
  { value: 'yearly', label: 'Yearly' },
]

export function RecurringDrawer({
  open,
  onClose,
  accounts,
  existing = null,
  onSaved,
}: RecurringDrawerProps) {
  const { user } = useAuth()
  const { activeWorkspace, memberRole } = useWorkspace()
  const queryClient = useQueryClient()
  const canCreateCategory = memberRole !== null && memberRole !== 'viewer'
  const categoriesQuery = useWorkspaceCategories(activeWorkspace?.id, {
    autoSeed: canCreateCategory,
  })
  const allCategories = categoriesQuery.data ?? []

  const titleId = useId()
  const amountId = useId()
  const categoryId = useId()
  const descriptionId = useId()
  const accountIdField = useId()
  const targetIdField = useId()
  const frequencyId = useId()
  const intervalId = useId()
  const startDateId = useId()
  const endDateId = useId()
  const preferredDayId = useId()

  const isEditing = Boolean(existing)
  const todayIso = todayIstIso()

  const [type, setType] = useState<TransactionType>('expense')
  const [accountId, setAccountId] = useState('')
  const [targetAccountId, setTargetAccountId] = useState('')
  const [amountText, setAmountText] = useState('')
  const [category, setCategory] = useState('')
  const [description, setDescription] = useState('')
  const [frequency, setFrequency] = useState<RecurringFrequency>('monthly')
  const [intervalText, setIntervalText] = useState('1')
  const [startDate, setStartDate] = useState(todayIso)
  const [endDate, setEndDate] = useState('')
  const [preferredDay, setPreferredDay] = useState<number | null>(null)
  const [autoPost, setAutoPost] = useState(true)
  const [submitting, setSubmitting] = useState(false)
  const [formError, setFormError] = useState<string | null>(null)

  useEffect(() => {
    if (!open) return
    setFormError(null)
    if (existing) {
      setType(existing.transaction_type)
      setAccountId(existing.account_id)
      setTargetAccountId(existing.transfer_account_id ?? '')
      setAmountText(minorToInputText(existing.amount_minor))
      setCategory(existing.category_name)
      setDescription(existing.description ?? '')
      setFrequency(existing.frequency)
      setIntervalText(String(existing.interval_count))
      setStartDate(existing.start_date)
      setEndDate(existing.end_date ?? '')
      setPreferredDay(dueDayOf(existing))
      setAutoPost(existing.auto_post)
    } else {
      const initialAccount = accounts[0]
      setType('expense')
      setAccountId(initialAccount?.id ?? '')
      setTargetAccountId('')
      setAmountText('')
      setCategory('')
      setDescription('')
      setFrequency('monthly')
      setIntervalText('1')
      setStartDate(todayIstIso())
      setEndDate('')
      setPreferredDay(null)
      setAutoPost(true)
    }
  }, [open, existing, accounts])

  useEffect(() => {
    if (!open) return
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key === 'Escape' && !submitting) onClose()
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [open, submitting, onClose])

  const sourceAccount = useMemo(
    () => accounts.find((a) => a.id === accountId) ?? null,
    [accounts, accountId],
  )

  const eligibleTargets = useMemo(() => {
    if (!sourceAccount) return []
    return accounts.filter(
      (a) =>
        a.id !== sourceAccount.id &&
        a.currency_code === sourceAccount.currency_code &&
        a.visibility === sourceAccount.visibility &&
        (a.visibility === 'shared' || a.owner_user_id === sourceAccount.owner_user_id),
    )
  }, [accounts, sourceAccount])

  // Keep transfer target valid when source account or type changes.
  useEffect(() => {
    if (isEditing || type !== 'transfer') return
    if (!eligibleTargets.some((t) => t.id === targetAccountId)) {
      setTargetAccountId(eligibleTargets[0]?.id ?? '')
    }
  }, [eligibleTargets, isEditing, targetAccountId, type])

  const pickerCategories = useMemo(
    () => categoriesOfKind(allCategories, type === 'income' ? 'income' : 'expense'),
    [allCategories, type],
  )

  const startDay = parseIsoDateParts(startDate).day
  const showPreferredDay =
    !isEditing &&
    frequency !== 'weekly' &&
    isLastDayOfMonthIso(startDate) &&
    startDay < 31

  const minStartDate = shiftIsoDate(todayIso, -365)
  const maxStartDate = shiftIsoDate(todayIso, 365 * 2)
  const maxEndDate = shiftIsoDate(startDate || todayIso, 365 * 30)

  const intervalPreview = Number.parseInt(intervalText.trim(), 10)
  const safeInterval = Number.isFinite(intervalPreview) && intervalPreview >= 1 ? intervalPreview : 1
  const previewDueDay = isEditing && existing
    ? dueDayOf(existing)
    : showPreferredDay && preferredDay && preferredDay > startDay
      ? preferredDay
      : startDay

  const previewText =
    `${scheduleDescription({
      frequency,
      intervalCount: safeInterval,
      startDate: startDate || todayIso,
      dueDay: previewDueDay,
    })}${isEditing ? '' : `, starting ${formatIsoDate(startDate || todayIso)}`}`

  const accountNameById = useMemo(() => {
    const map = new Map<string, string>()
    for (const a of accounts) map.set(a.id, a.name)
    return map
  }, [accounts])

  const handleSubmit = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault()
    if (!activeWorkspace || !user) return

    const amountMinor = parsePositiveMinor(amountText)
    const isTransfer = type === 'transfer'
    const intervalCount = Number.parseInt(intervalText.trim(), 10)
    const trimmedCategory = category.trim()
    const trimmedEnd = endDate.trim() || null

    if (!sourceAccount) {
      setFormError('Choose an account.')
      return
    }
    if (amountMinor === null || amountMinor <= 0) {
      setFormError('Enter an amount greater than zero, for example 1200 or 1200.50.')
      return
    }
    if (isTransfer && !targetAccountId) {
      setFormError('Choose the account to transfer to.')
      return
    }
    if (!isTransfer && !trimmedCategory) {
      setFormError('Enter a category, for example Rent.')
      return
    }
    if (!Number.isFinite(intervalCount) || intervalCount < 1 || intervalCount > 52 || String(intervalCount) !== intervalText.trim()) {
      setFormError('"Every" must be a number from 1 to 52.')
      return
    }
    if (trimmedEnd && trimmedEnd < startDate) {
      setFormError('The end date must be on or after the start date.')
      return
    }

    setSubmitting(true)
    setFormError(null)

    try {
      if (isEditing && existing) {
        await updateRecurringTransaction({
          id: existing.id,
          amountMinor,
          category: isTransfer ? 'Transfer' : trimmedCategory,
          description: description.trim() || null,
          frequency,
          intervalCount,
          endDate: trimmedEnd,
          autoPost,
        })
        await queryClient.invalidateQueries({
          queryKey: workspaceQueryKeys.recurring(activeWorkspace.id),
        })
        onSaved?.('Recurring transaction updated.')
        onClose()
      } else {
        await createRecurringTransaction({
          householdId: activeWorkspace.id,
          createdBy: user.id,
          type,
          accountId: sourceAccount.id,
          transferAccountId: isTransfer ? targetAccountId : null,
          amountMinor,
          currencyCode: sourceAccount.currency_code,
          category: isTransfer ? 'Transfer' : trimmedCategory,
          description: description.trim() || null,
          frequency,
          intervalCount,
          startDate,
          endDate: trimmedEnd,
          autoPost,
          dayOfMonth: showPreferredDay && preferredDay && preferredDay > startDay ? preferredDay : null,
        })

        let savedMessage = 'Recurring transaction saved.'
        if (autoPost && startDate <= todayIstIso()) {
          const posted = await postDueRecurringTransactions(activeWorkspace.id)
          if (posted > 0) {
            savedMessage = `Recurring transaction saved. Posted ${posted} transaction${posted === 1 ? '' : 's'}.`
            await Promise.all([
              queryClient.invalidateQueries({
                queryKey: workspaceQueryKeys.transactions(activeWorkspace.id),
              }),
              queryClient.invalidateQueries({
                queryKey: workspaceQueryKeys.accounts(activeWorkspace.id),
              }),
              queryClient.invalidateQueries({
                queryKey: workspaceQueryKeys.dashboard(activeWorkspace.id),
              }),
            ])
          }
        }

        await queryClient.invalidateQueries({
          queryKey: workspaceQueryKeys.recurring(activeWorkspace.id),
        })
        onSaved?.(savedMessage)
        onClose()
      }
    } catch (err) {
      setFormError(describeRecurringError(err))
    } finally {
      setSubmitting(false)
    }
  }

  if (!open) return null

  const isTransfer = type === 'transfer'
  const currencyCode = sourceAccount?.currency_code ?? existing?.currency_code ?? 'INR'

  return (
    <div className="fixed inset-0 z-50 flex justify-end">
      <button
        type="button"
        aria-label="Close recurring drawer"
        onClick={() => {
          if (!submitting) onClose()
        }}
        className="fixed inset-0 bg-ink/30 backdrop-blur-[2px]"
      />

      <aside
        role="dialog"
        aria-modal="true"
        aria-labelledby={titleId}
        className="relative z-10 flex h-full w-full max-w-md flex-col border-l border-outline bg-white shadow-2xl"
      >
        <div className="flex items-center justify-between border-b border-outline px-6 py-4">
          <div>
            <h2 id={titleId} className="text-lg font-bold tracking-tight text-ink">
              {isEditing ? 'Edit recurring' : 'Add recurring'}
            </h2>
            <p className="text-xs text-ink-soft">
              {isEditing
                ? 'Accounts, type, currency and start date stay locked.'
                : 'Schedule rent, EMIs, SIPs, subscriptions, salary or bills.'}
            </p>
          </div>
          <button
            type="button"
            onClick={onClose}
            disabled={submitting}
            aria-label="Close drawer"
            className="rounded-xl p-1.5 text-ink-soft transition hover:bg-canvas hover:text-ink disabled:opacity-50"
          >
            <X className="h-5 w-5" />
          </button>
        </div>

        <form onSubmit={(e) => void handleSubmit(e)} className="flex flex-1 flex-col overflow-hidden">
          <div className="flex-1 space-y-4 overflow-y-auto px-6 py-5">
            {isEditing && existing ? (
              <div className="rounded-2xl border border-outline bg-canvas/60 px-4 py-3 text-xs text-ink-soft">
                <p className="font-semibold text-ink">
                  {existing.transaction_type === 'transfer'
                    ? 'Transfer'
                    : existing.transaction_type === 'income'
                      ? 'Income'
                      : 'Expense'}{' '}
                  · {accountNameById.get(existing.account_id) ?? 'Account'}
                  {existing.transfer_account_id
                    ? ` → ${accountNameById.get(existing.transfer_account_id) ?? 'Account'}`
                    : ''}{' '}
                  · starts {formatIsoDate(existing.start_date)}
                </p>
                {(existing.step_up_bps != null || existing.step_up_minor != null) && (
                  <p className="mt-1 text-violet-accent font-medium">
                    Yearly step-up:{' '}
                    {existing.step_up_bps != null
                      ? `+${(existing.step_up_bps / 100).toFixed(existing.step_up_bps % 100 === 0 ? 0 : 2)}%`
                      : `+${currencySymbol(existing.currency_code)}${(existing.step_up_minor ?? 0) / 100}`}
                  </p>
                )}
              </div>
            ) : (
              <>
                <div className="grid grid-cols-3 gap-1.5 rounded-2xl bg-canvas p-1">
                  {TYPE_OPTIONS.map((option) => (
                    <button
                      key={option.value}
                      type="button"
                      onClick={() => {
                        setType(option.value)
                        setCategory('')
                        setFormError(null)
                      }}
                      className={`rounded-xl py-2 text-xs font-semibold transition ${
                        type === option.value
                          ? 'bg-white text-violet-accent shadow-sm'
                          : 'text-ink-soft hover:text-ink'
                      }`}
                    >
                      {option.label}
                    </button>
                  ))}
                </div>

                <div>
                  <label htmlFor={accountIdField} className="mb-1.5 block text-xs font-semibold text-ink-soft">
                    {isTransfer ? 'From account' : 'Account'}
                  </label>
                  <select
                    id={accountIdField}
                    value={accountId}
                    onChange={(e) => setAccountId(e.target.value)}
                    className="input-surface"
                  >
                    {accounts.map((account) => (
                      <option key={account.id} value={account.id}>
                        {account.name} ({account.currency_code})
                      </option>
                    ))}
                  </select>
                </div>

                {isTransfer && (
                  <div>
                    <label htmlFor={targetIdField} className="mb-1.5 block text-xs font-semibold text-ink-soft">
                      To account
                    </label>
                    <select
                      id={targetIdField}
                      value={targetAccountId}
                      onChange={(e) => setTargetAccountId(e.target.value)}
                      className="input-surface"
                    >
                      {eligibleTargets.length === 0 ? (
                        <option value="">No matching accounts</option>
                      ) : (
                        eligibleTargets.map((account) => (
                          <option key={account.id} value={account.id}>
                            {account.name} ({account.currency_code})
                          </option>
                        ))
                      )}
                    </select>
                  </div>
                )}
              </>
            )}

            <div>
              <label htmlFor={amountId} className="mb-1.5 block text-xs font-semibold text-ink-soft">
                Amount ({currencyCode})
              </label>
              <div className="input-surface flex items-center gap-2">
                <span className="text-sm font-semibold text-ink-soft">{currencySymbol(currencyCode)}</span>
                <input
                  id={amountId}
                  type="text"
                  inputMode="decimal"
                  value={amountText}
                  onChange={(e) => setAmountText(e.target.value)}
                  placeholder="0.00"
                  className="w-full min-w-0 bg-transparent text-sm font-semibold text-ink outline-none"
                />
              </div>
            </div>

            {!isTransfer && (
              <div>
                <label htmlFor={categoryId} className="mb-1.5 block text-xs font-semibold text-ink-soft">
                  Category
                </label>
                <CategoryPicker
                  id={categoryId}
                  categories={pickerCategories}
                  kind={type === 'income' ? 'income' : 'expense'}
                  value={category}
                  onChange={setCategory}
                  canCreate={canCreateCategory}
                  workspaceId={activeWorkspace?.id}
                  userId={user?.id}
                  placeholder="e.g. Rent, Salary, Netflix, SIP"
                />
              </div>
            )}

            <div>
              <label htmlFor={descriptionId} className="mb-1.5 block text-xs font-semibold text-ink-soft">
                Note (optional)
              </label>
              <input
                id={descriptionId}
                type="text"
                maxLength={500}
                value={description}
                onChange={(e) => setDescription(e.target.value)}
                placeholder="e.g. Home Rent, Broadband, Nifty 50 SIP"
                className="input-surface"
              />
            </div>

            <div className="grid grid-cols-3 gap-3">
              <div className="col-span-2">
                <label htmlFor={frequencyId} className="mb-1.5 block text-xs font-semibold text-ink-soft">
                  Repeats
                </label>
                <select
                  id={frequencyId}
                  value={frequency}
                  onChange={(e) => setFrequency(e.target.value as RecurringFrequency)}
                  className="input-surface"
                >
                  {FREQUENCY_OPTIONS.map((opt) => (
                    <option key={opt.value} value={opt.value}>
                      {opt.label}
                    </option>
                  ))}
                </select>
              </div>
              <div>
                <label htmlFor={intervalId} className="mb-1.5 block text-xs font-semibold text-ink-soft">
                  Every
                </label>
                <input
                  id={intervalId}
                  type="number"
                  min={1}
                  max={52}
                  value={intervalText}
                  onChange={(e) => setIntervalText(e.target.value)}
                  className="input-surface tabular-nums"
                />
              </div>
            </div>

            {!isEditing && (
              <div>
                <label htmlFor={startDateId} className="mb-1.5 block text-xs font-semibold text-ink-soft">
                  First date (IST)
                </label>
                <input
                  id={startDateId}
                  type="date"
                  min={minStartDate}
                  max={maxStartDate}
                  value={startDate}
                  onChange={(e) => {
                    setStartDate(e.target.value)
                    setPreferredDay(null)
                  }}
                  className="input-surface"
                />
              </div>
            )}

            {showPreferredDay && (
              <div>
                <label htmlFor={preferredDayId} className="mb-1.5 block text-xs font-semibold text-ink-soft">
                  Keep day of month (for shorter months)
                </label>
                <select
                  id={preferredDayId}
                  value={preferredDay ?? startDay}
                  onChange={(e) => setPreferredDay(Number(e.target.value))}
                  className="input-surface"
                >
                  {Array.from({ length: 31 - startDay + 1 }, (_, idx) => startDay + idx).map((day) => (
                    <option key={day} value={day}>
                      Day {day} of the month
                    </option>
                  ))}
                </select>
              </div>
            )}

            <div>
              <div className="mb-1.5 flex items-center justify-between">
                <label htmlFor={endDateId} className="text-xs font-semibold text-ink-soft">
                  End date (optional)
                </label>
                {endDate && (
                  <button
                    type="button"
                    onClick={() => setEndDate('')}
                    className="text-[11px] font-semibold text-violet-accent hover:underline"
                  >
                    Clear
                  </button>
                )}
              </div>
              <input
                id={endDateId}
                type="date"
                min={startDate || todayIso}
                max={maxEndDate}
                value={endDate}
                onChange={(e) => setEndDate(e.target.value)}
                className="input-surface"
              />
            </div>

            <p className="rounded-xl bg-violet-50 px-3.5 py-2.5 text-xs font-semibold text-violet-accent">
              {previewText}
            </p>

            <label className="flex cursor-pointer items-start justify-between gap-4 rounded-2xl border border-outline bg-white p-3.5">
              <div>
                <p className="text-sm font-semibold text-ink">Post automatically</p>
                <p className="mt-0.5 text-xs text-ink-soft">
                  {autoPost
                    ? 'Added by itself when due.'
                    : 'Waits for you to confirm each time (good for bills that change).'}
                </p>
              </div>
              <input
                type="checkbox"
                checked={autoPost}
                onChange={(e) => setAutoPost(e.target.checked)}
                className="mt-1 h-4 w-4 accent-violet-accent"
              />
            </label>

            {formError && (
              <div className="flex items-start gap-2 rounded-2xl border border-red-200 bg-red-50 px-3.5 py-2.5 text-xs font-medium text-negative">
                <AlertCircle className="mt-0.5 h-4 w-4 shrink-0" />
                <span>{formError}</span>
              </div>
            )}
          </div>

          <div className="flex items-center justify-end gap-2.5 border-t border-outline bg-white px-6 py-4">
            <button
              type="button"
              onClick={onClose}
              disabled={submitting}
              className="rounded-full border border-outline px-4 py-2 text-sm font-semibold text-ink-soft transition hover:bg-canvas hover:text-ink disabled:opacity-50"
            >
              Cancel
            </button>
            <button
              type="submit"
              disabled={submitting || accounts.length === 0}
              className="btn-gradient inline-flex items-center gap-2 rounded-full px-5 py-2 text-sm font-semibold"
            >
              {submitting && <Loader2 className="h-4 w-4 animate-spin" />}
              <span>{isEditing ? 'Save changes' : 'Save'}</span>
            </button>
          </div>
        </form>
      </aside>
    </div>
  )
}
