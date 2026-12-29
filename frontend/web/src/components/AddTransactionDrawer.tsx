import { useQueryClient } from '@tanstack/react-query'
import { AlertCircle, ArrowUpDown, CheckCircle2, Info, Loader2, X } from 'lucide-react'
import { useEffect, useId, useMemo, useState, type FormEvent } from 'react'
import { useAuth } from '../contexts/AuthContext'
import { useWorkspace, workspaceQueryKeys } from '../contexts/WorkspaceContext'
import {
  accountsForEntry,
  availableToSpendMinor,
  formatAccountType,
  overspendProblem,
  transferLabel,
} from '../lib/accountRules'
import type { TransactionType } from '../lib/database.types'
import { currencySymbol, formatMoney } from '../lib/moneyFormat'
import { supabase } from '../lib/supabase'
import {
  DEFAULT_EXPENSE_CATEGORIES,
  DEFAULT_INCOME_CATEGORIES,
  useWorkspaceAccounts,
  useWorkspaceCategories,
  type AccountBalanceRow,
} from '../lib/workspaceData'

interface AddTransactionDrawerProps {
  open: boolean
  onClose: () => void
}

const ENTRY_TABS: { value: TransactionType; label: string }[] = [
  { value: 'expense', label: 'Expense' },
  { value: 'income', label: 'Income' },
  { value: 'transfer', label: 'Transfer' },
]

function toLocalIsoDate(date: Date): string {
  const year = date.getFullYear()
  const month = String(date.getMonth() + 1).padStart(2, '0')
  const day = String(date.getDate()).padStart(2, '0')
  return `${year}-${month}-${day}`
}

function getTodayIso(): string {
  return toLocalIsoDate(new Date())
}

function getYesterdayIso(): string {
  const date = new Date()
  date.setDate(date.getDate() - 1)
  return toLocalIsoDate(date)
}

function parseAmountMinor(raw: string): number | null {
  const cleaned = raw.replace(/,/g, '').trim()
  if (!cleaned) return null
  const value = Number(cleaned)
  if (!Number.isFinite(value) || value <= 0) return null
  return Math.round(value * 100)
}

function formatAccountBalanceSummary(account: AccountBalanceRow): string {
  const available = availableToSpendMinor(account)
  if (available === null) {
    return formatAccountType(account.account_type)
  }
  const formatted = formatMoney(available, account.currency_code)
  if (account.account_type === 'credit_card') return `${formatted} limit left`
  if (account.account_type === 'cash') return `${formatted} in hand`
  return `${formatted} available`
}

function formatAccountOptionLabel(account: AccountBalanceRow): string {
  const summary = formatAccountBalanceSummary(account)
  return `${account.name} (${summary})`
}

function eligibleTransferTargets(
  accounts: AccountBalanceRow[],
  source: AccountBalanceRow | null,
): AccountBalanceRow[] {
  if (!source) return []
  return accounts.filter(
    (account) =>
      account.id !== source.id &&
      account.currency_code === source.currency_code &&
      account.visibility === source.visibility &&
      (account.visibility === 'shared' || account.owner_user_id === source.owner_user_id),
  )
}

export function AddTransactionDrawer({ open, onClose }: AddTransactionDrawerProps) {
  const { user } = useAuth()
  const { activeWorkspace, memberRole } = useWorkspace()
  const queryClient = useQueryClient()
  const accountsQuery = useWorkspaceAccounts(activeWorkspace?.id)
  const accounts = accountsQuery.data ?? []
  const canWrite = memberRole !== null && memberRole !== 'viewer'
  const categoriesQuery = useWorkspaceCategories(activeWorkspace?.id, { autoSeed: canWrite })
  const workspaceCategories = categoriesQuery.data ?? []

  const titleId = useId()
  const amountInputId = useId()
  const categoryInputId = useId()
  const categoryListId = useId()
  const accountSelectId = useId()
  const targetSelectId = useId()
  const dateInputId = useId()
  const noteInputId = useId()

  const [entryType, setEntryType] = useState<TransactionType>('expense')
  const [amountText, setAmountText] = useState('')
  const [category, setCategory] = useState('')
  const [accountId, setAccountId] = useState('')
  const [targetAccountId, setTargetAccountId] = useState('')
  const [transactionDate, setTransactionDate] = useState(getTodayIso)
  const [description, setDescription] = useState('')
  const [submitting, setSubmitting] = useState(false)
  const [formError, setFormError] = useState<string | null>(null)

  const categoryOptions = useMemo(() => {
    const kind = entryType === 'income' ? 'income' : 'expense'
    const activeNames = workspaceCategories
      .filter((item) => item.kind === kind && item.is_active)
      .map((item) => item.name)
    if (activeNames.length > 0) return activeNames
    return Array.from(
      kind === 'income' ? DEFAULT_INCOME_CATEGORIES : DEFAULT_EXPENSE_CATEGORIES,
    )
  }, [entryType, workspaceCategories])

  const todayIso = getTodayIso()
  const yesterdayIso = getYesterdayIso()

  const sourceAccounts = useMemo(
    () => accountsForEntry(entryType, accounts),
    [entryType, accounts],
  )

  const selectedSource = useMemo(() => {
    if (sourceAccounts.length === 0) return null
    return sourceAccounts.find((account) => account.id === accountId) ?? sourceAccounts[0]
  }, [sourceAccounts, accountId])

  const targetAccounts = useMemo(
    () => eligibleTransferTargets(accounts, selectedSource),
    [accounts, selectedSource],
  )

  const selectedTarget = useMemo(() => {
    if (targetAccounts.length === 0) return null
    return targetAccounts.find((account) => account.id === targetAccountId) ?? targetAccounts[0]
  }, [targetAccounts, targetAccountId])

  // Reset transient form state each time the drawer opens.
  useEffect(() => {
    if (!open) return
    setEntryType('expense')
    setAmountText('')
    setCategory('')
    setTransactionDate(getTodayIso())
    setDescription('')
    setFormError(null)
    setSubmitting(false)
  }, [open, activeWorkspace?.id])

  // Keep selected source account valid when entry type or workspace accounts change.
  useEffect(() => {
    if (!open) return
    const nextSourceId =
      sourceAccounts.find((account) => account.id === accountId)?.id ?? sourceAccounts[0]?.id ?? ''
    if (nextSourceId !== accountId) {
      setAccountId(nextSourceId)
    }
  }, [open, sourceAccounts, accountId])

  // Keep selected transfer target valid when source account or accounts change.
  useEffect(() => {
    if (!open) return
    const nextTargetId =
      targetAccounts.find((account) => account.id === targetAccountId)?.id ??
      targetAccounts[0]?.id ??
      ''
    if (nextTargetId !== targetAccountId) {
      setTargetAccountId(nextTargetId)
    }
  }, [open, targetAccounts, targetAccountId])

  // Handle Escape key and lock background scrolling while open.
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

  const isTransfer = entryType === 'transfer'
  const activeCurrency = selectedSource?.currency_code ?? activeWorkspace?.base_currency ?? 'INR'
  const symbol = currencySymbol(activeCurrency).trim()

  const parsedAmount = amountText.replace(/,/g, '').trim()
  const numericAmount = parsedAmount ? Number(parsedAmount) : Number.NaN
  const amountMinor = parseAmountMinor(amountText)
  const amountTooLarge = Number.isFinite(numericAmount) && numericAmount > 1e13

  const availableMinor = selectedSource ? availableToSpendMinor(selectedSource) : null
  const liveOverspendError =
    selectedSource && amountMinor !== null && !amountTooLarge && entryType !== 'income'
      ? overspendProblem(selectedSource, amountMinor)
      : null

  const projectedBalanceMinor =
    availableMinor !== null && amountMinor !== null && !amountTooLarge
      ? entryType === 'income'
        ? availableMinor + amountMinor
        : availableMinor - amountMinor
      : null

  const canSwapTransferAccounts =
    isTransfer &&
    selectedTarget !== null &&
    sourceAccounts.some((account) => account.id === selectedTarget.id)

  const handleTypeChange = (nextType: TransactionType) => {
    setEntryType(nextType)
    setFormError(null)
  }

  const handleSwapTransfer = () => {
    if (!selectedSource || !selectedTarget || !canSwapTransferAccounts) return
    setAccountId(selectedTarget.id)
    setTargetAccountId(selectedSource.id)
    setFormError(null)
  }

  const handleSubmit = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault()
    if (submitting) return

    if (!supabase || !activeWorkspace || !user) {
      setFormError('Workspace or session is not ready. Please try again.')
      return
    }
    if (!selectedSource) {
      setFormError('Choose an account.')
      return
    }
    if (amountMinor === null) {
      setFormError('Enter an amount greater than zero.')
      return
    }
    if (amountTooLarge) {
      setFormError('That amount is too large.')
      return
    }
    if (isTransfer && !selectedTarget) {
      setFormError('Choose the account to transfer to.')
      return
    }
    if (!isTransfer && !category.trim()) {
      setFormError('Enter a category, for example Groceries.')
      return
    }
    if (liveOverspendError) {
      setFormError(liveOverspendError)
      return
    }

    setSubmitting(true)
    setFormError(null)

    const { error } = await supabase.from('transactions').insert({
      household_id: activeWorkspace.id,
      transaction_type: entryType,
      account_id: selectedSource.id,
      transfer_account_id: isTransfer && selectedTarget ? selectedTarget.id : null,
      amount_minor: amountMinor,
      currency_code: selectedSource.currency_code,
      category_name: isTransfer ? 'Transfer' : category.trim(),
      description: description.trim() || null,
      transaction_date: transactionDate || todayIso,
      created_by: user.id,
    })

    if (error) {
      setFormError(error.message)
      setSubmitting(false)
      return
    }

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

    setSubmitting(false)
    onClose()
  }

  const submitLabel =
    entryType === 'transfer'
      ? 'Save transfer'
      : entryType === 'income'
        ? 'Save income'
        : 'Save expense'

  return (
    <div className="fixed inset-0 z-50 flex justify-end">
      <button
        type="button"
        aria-label="Close add entry drawer"
        disabled={submitting}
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
          <div>
            <h2 id={titleId} className="text-lg font-bold tracking-tight text-ink">
              Add entry
            </h2>
            {activeWorkspace && (
              <p className="text-xs font-medium text-ink-soft">{activeWorkspace.name}</p>
            )}
          </div>
          <button
            type="button"
            onClick={onClose}
            disabled={submitting}
            aria-label="Close"
            className="rounded-xl p-1.5 text-ink-soft transition hover:bg-canvas hover:text-ink disabled:opacity-50"
          >
            <X className="h-5 w-5" />
          </button>
        </div>

        <form onSubmit={(event) => void handleSubmit(event)} className="flex min-h-0 flex-1 flex-col">
          <div className="flex-1 space-y-5 overflow-y-auto px-5 py-5">
            {/* Entry type segmented tabs */}
            <div
              role="tablist"
              aria-label="Entry type"
              className="grid grid-cols-3 gap-1 rounded-2xl bg-canvas p-1 ring-1 ring-outline"
            >
              {ENTRY_TABS.map((tab) => {
                const isSelected = entryType === tab.value
                return (
                  <button
                    key={tab.value}
                    type="button"
                    role="tab"
                    aria-selected={isSelected}
                    onClick={() => handleTypeChange(tab.value)}
                    className={`rounded-xl px-3 py-2 text-sm font-semibold transition ${
                      isSelected
                        ? 'gradient-primary text-white shadow-xs'
                        : 'text-ink-soft hover:text-ink'
                    }`}
                  >
                    {tab.label}
                  </button>
                )
              })}
            </div>

            {/* Amount */}
            <div>
              <label
                htmlFor={amountInputId}
                className="mb-1.5 block text-xs font-bold uppercase tracking-[0.06em] text-ink-soft"
              >
                Amount
              </label>
              <div className="input-surface flex items-center gap-2.5 px-4 py-3">
                <span
                  aria-hidden="true"
                  className="shrink-0 select-none text-2xl font-extrabold leading-none text-ink-soft"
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
                  className="w-full min-w-0 bg-transparent text-2xl font-extrabold leading-none tracking-tight text-ink outline-none placeholder:text-[#8f8db4]"
                />
              </div>
              {amountTooLarge && (
                <p className="mt-1.5 text-xs font-medium text-negative">That amount is too large.</p>
              )}
            </div>

            {/* Account selector + live remaining balance / limit feedback */}
            <div className="space-y-3">
              <div>
                <label
                  htmlFor={accountSelectId}
                  className="mb-1.5 block text-xs font-bold uppercase tracking-[0.06em] text-ink-soft"
                >
                  {entryType === 'income' ? 'Into' : isTransfer ? 'From' : 'Paid from'}
                </label>

                {accountsQuery.isLoading ? (
                  <div className="flex items-center gap-2 rounded-2xl border border-outline bg-canvas/50 px-3.5 py-3 text-sm text-ink-soft">
                    <Loader2 className="h-4 w-4 animate-spin" />
                    <span>Loading accounts…</span>
                  </div>
                ) : accountsQuery.isError ? (
                  <div className="rounded-2xl border border-red-200 bg-red-50 px-3.5 py-2.5 text-sm text-negative">
                    Could not load accounts.
                  </div>
                ) : sourceAccounts.length === 0 ? (
                  <div className="rounded-2xl border border-outline bg-canvas/60 px-3.5 py-3 text-sm text-ink-soft">
                    No accounts available in this workspace yet. Add an account first.
                  </div>
                ) : (
                  <select
                    id={accountSelectId}
                    value={selectedSource?.id ?? ''}
                    onChange={(event) => {
                      setAccountId(event.target.value)
                      if (formError) setFormError(null)
                    }}
                    className="input-surface"
                  >
                    {sourceAccounts.map((account) => (
                      <option key={account.id} value={account.id}>
                        {formatAccountOptionLabel(account)}
                      </option>
                    ))}
                  </select>
                )}
              </div>

              {/* Live balance / overspend feedback */}
              {selectedSource && (
                <div aria-live="polite">
                  {liveOverspendError ? (
                    <div className="flex items-start gap-2 rounded-2xl border border-red-200 bg-red-50 px-3.5 py-2.5 text-xs font-medium text-negative">
                      <AlertCircle className="mt-0.5 h-4 w-4 shrink-0" />
                      <span>{liveOverspendError}</span>
                    </div>
                  ) : availableMinor !== null ? (
                    <div className="flex items-center justify-between gap-3 rounded-2xl border border-outline bg-canvas/70 px-3.5 py-2.5 text-xs">
                      <span className="flex items-center gap-1.5 font-medium text-ink-soft">
                        {projectedBalanceMinor !== null && (
                          <CheckCircle2 className="h-3.5 w-3.5 shrink-0 text-positive" />
                        )}
                        {projectedBalanceMinor !== null
                          ? entryType === 'income'
                            ? 'Balance after this'
                            : selectedSource.account_type === 'credit_card'
                              ? 'Limit left after this'
                              : 'Remaining after this'
                          : selectedSource.account_type === 'credit_card'
                            ? 'Credit limit left'
                            : selectedSource.account_type === 'cash'
                              ? 'Cash in hand'
                              : 'Available balance'}
                      </span>
                      <span
                        className={`font-bold tabular-nums ${
                          projectedBalanceMinor !== null && entryType === 'income'
                            ? 'text-positive'
                            : 'text-ink'
                        }`}
                      >
                        {formatMoney(
                          projectedBalanceMinor !== null ? projectedBalanceMinor : availableMinor,
                          selectedSource.currency_code,
                        )}
                      </span>
                    </div>
                  ) : (
                    <div className="flex items-center justify-between gap-3 rounded-2xl border border-outline bg-canvas/70 px-3.5 py-2.5 text-xs text-ink-soft">
                      <span>{formatAccountType(selectedSource.account_type)}</span>
                      <span className="font-semibold text-ink tabular-nums">
                        {formatMoney(
                          selectedSource.current_balance_minor,
                          selectedSource.currency_code,
                        )}
                      </span>
                    </div>
                  )}
                </div>
              )}

              {/* Transfer destination account */}
              {isTransfer && (
                <div className="space-y-2 pt-1">
                  <div className="flex items-center justify-between">
                    <label
                      htmlFor={targetSelectId}
                      className="text-xs font-bold uppercase tracking-[0.06em] text-ink-soft"
                    >
                      To
                    </label>
                    <button
                      type="button"
                      onClick={handleSwapTransfer}
                      disabled={!canSwapTransferAccounts}
                      className="inline-flex items-center gap-1 rounded-full px-2.5 py-1 text-xs font-semibold text-violet-accent transition hover:bg-violet-50 disabled:cursor-not-allowed disabled:opacity-40"
                    >
                      <ArrowUpDown className="h-3.5 w-3.5" />
                      <span>Swap</span>
                    </button>
                  </div>

                  {targetAccounts.length === 0 ? (
                    <div className="rounded-2xl border border-outline bg-canvas/60 px-3.5 py-2.5 text-sm text-ink-soft">
                      No matching account to transfer to (must share currency and visibility).
                    </div>
                  ) : (
                    <>
                      <select
                        id={targetSelectId}
                        value={selectedTarget?.id ?? ''}
                        onChange={(event) => {
                          setTargetAccountId(event.target.value)
                          if (formError) setFormError(null)
                        }}
                        className="input-surface"
                      >
                        {targetAccounts.map((account) => (
                          <option key={account.id} value={account.id}>
                            {formatAccountOptionLabel(account)}
                          </option>
                        ))}
                      </select>
                      {selectedSource && selectedTarget && (
                        <div className="flex items-start gap-2 rounded-2xl bg-violet-50/80 px-3.5 py-2.5 text-xs text-ink-soft">
                          <Info className="mt-0.5 h-3.5 w-3.5 shrink-0 text-violet-accent" />
                          <span>
                            Shows as{' '}
                            <strong className="font-semibold text-ink">
                              {transferLabel(
                                selectedSource.account_type,
                                selectedTarget.account_type,
                              )}
                            </strong>
                            . Not counted as spending, so your budget stays the same.
                          </span>
                        </div>
                      )}
                    </>
                  )}
                </div>
              )}
            </div>

            {/* Category (Expense / Income only) */}
            {!isTransfer && (
              <div>
                <label
                  htmlFor={categoryInputId}
                  className="mb-1.5 block text-xs font-bold uppercase tracking-[0.06em] text-ink-soft"
                >
                  Category
                </label>
                <input
                  id={categoryInputId}
                  type="text"
                  list={categoryListId}
                  maxLength={80}
                  placeholder={entryType === 'income' ? 'e.g. Salary, Dividend' : 'e.g. Groceries, Rent'}
                  value={category}
                  onChange={(event) => {
                    setCategory(event.target.value)
                    if (formError) setFormError(null)
                  }}
                  className="input-surface"
                />
                <datalist id={categoryListId}>
                  {categoryOptions.map((option) => (
                    <option key={option} value={option} />
                  ))}
                </datalist>
                {categoryOptions.length > 0 && (
                  <div className="mt-2 flex flex-wrap gap-1.5">
                    {categoryOptions.slice(0, 8).map((option) => {
                      const isSelected = category.trim().toLowerCase() === option.toLowerCase()
                      return (
                        <button
                          key={option}
                          type="button"
                          onClick={() => {
                            setCategory(option)
                            if (formError) setFormError(null)
                          }}
                          className={`rounded-full px-2.5 py-1 text-[11px] font-semibold transition ${
                            isSelected
                              ? 'bg-violet-accent text-white'
                              : 'border border-outline bg-white text-ink-soft hover:border-violet-300 hover:text-ink'
                          }`}
                        >
                          {option}
                        </button>
                      )
                    })}
                  </div>
                )}
              </div>
            )}

            {/* Date */}
            <div>
              <label
                htmlFor={dateInputId}
                className="mb-1.5 block text-xs font-bold uppercase tracking-[0.06em] text-ink-soft"
              >
                Date
              </label>
              <div className="mb-2 flex items-center gap-2">
                <button
                  type="button"
                  onClick={() => setTransactionDate(todayIso)}
                  className={`rounded-full px-3 py-1 text-xs font-semibold transition ${
                    transactionDate === todayIso
                      ? 'bg-violet-accent text-white'
                      : 'border border-outline bg-white text-ink-soft hover:bg-canvas hover:text-ink'
                  }`}
                >
                  Today
                </button>
                <button
                  type="button"
                  onClick={() => setTransactionDate(yesterdayIso)}
                  className={`rounded-full px-3 py-1 text-xs font-semibold transition ${
                    transactionDate === yesterdayIso
                      ? 'bg-violet-accent text-white'
                      : 'border border-outline bg-white text-ink-soft hover:bg-canvas hover:text-ink'
                  }`}
                >
                  Yesterday
                </button>
              </div>
              <input
                id={dateInputId}
                type="date"
                max={todayIso}
                value={transactionDate}
                onChange={(event) => setTransactionDate(event.target.value)}
                className="input-surface"
              />
            </div>

            {/* Optional Note */}
            <div>
              <label
                htmlFor={noteInputId}
                className="mb-1.5 block text-xs font-bold uppercase tracking-[0.06em] text-ink-soft"
              >
                Note (optional)
              </label>
              <textarea
                id={noteInputId}
                rows={2}
                placeholder="Add a short note…"
                value={description}
                onChange={(event) => setDescription(event.target.value)}
                className="input-surface resize-none"
              />
            </div>

            {formError && (
              <div
                role="alert"
                className="flex items-start gap-2 rounded-2xl border border-red-200 bg-red-50 px-3.5 py-2.5 text-sm font-medium text-negative"
              >
                <AlertCircle className="mt-0.5 h-4 w-4 shrink-0" />
                <span>{formError}</span>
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
              disabled={
                submitting ||
                accountsQuery.isLoading ||
                !selectedSource ||
                Boolean(liveOverspendError) ||
                amountTooLarge ||
                (isTransfer && !selectedTarget)
              }
              className="btn-gradient inline-flex flex-1 items-center justify-center gap-2 rounded-full px-5 py-2.5 text-sm font-semibold"
            >
              {submitting && <Loader2 className="h-4 w-4 animate-spin" />}
              <span>{submitting ? 'Saving…' : submitLabel}</span>
            </button>
          </div>
        </form>
      </aside>
    </div>
  )
}
