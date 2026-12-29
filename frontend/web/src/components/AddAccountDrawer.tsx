import { useQueryClient } from '@tanstack/react-query'
import { AlertCircle, Info, Loader2, Lock, UserRound, Users, X } from 'lucide-react'
import { useEffect, useId, useMemo, useState, type FormEvent } from 'react'
import { useAuth } from '../contexts/AuthContext'
import { useWorkspace, workspaceQueryKeys } from '../contexts/WorkspaceContext'
import { formatAccountType } from '../lib/accountRules'
import type { AccountType, AccountVisibility } from '../lib/database.types'
import { currencyLabel, currencySymbol } from '../lib/moneyFormat'
import { supabase } from '../lib/supabase'

interface AddAccountDrawerProps {
  open: boolean
  onClose: () => void
}

const ACCOUNT_TYPES: AccountType[] = [
  'bank',
  'cash',
  'wallet',
  'credit_card',
  'investment',
  'loan',
  'receivable',
  'other',
]

const COMMON_CURRENCIES = [
  'INR',
  'USD',
  'EUR',
  'GBP',
  'JPY',
  'CNY',
  'AED',
  'CAD',
  'AUD',
  'SGD',
  'CHF',
]

const VISIBILITY_OPTIONS: { value: AccountVisibility; label: string; description: string }[] = [
  { value: 'shared', label: 'Shared', description: 'Visible to family members' },
  { value: 'personal', label: 'Personal', description: 'Only you' },
]

function parseSignedBalanceMinor(raw: string): { minor: number | null; tooLarge: boolean } {
  const cleaned = raw.replace(/,/g, '').trim()
  if (!cleaned) return { minor: 0, tooLarge: false }
  const value = Number(cleaned)
  if (!Number.isFinite(value)) return { minor: null, tooLarge: false }
  if (Math.abs(value) > 1e13) return { minor: null, tooLarge: true }
  return { minor: Math.round(value * 100), tooLarge: false }
}

export function AddAccountDrawer({ open, onClose }: AddAccountDrawerProps) {
  const { user } = useAuth()
  const { activeWorkspace } = useWorkspace()
  const queryClient = useQueryClient()

  const titleId = useId()
  const nameInputId = useId()
  const typeSelectId = useId()
  const currencySelectId = useId()
  const balanceInputId = useId()
  const institutionInputId = useId()
  const lastFourInputId = useId()

  const isPersonalWorkspace = activeWorkspace?.workspace_type === 'personal'
  const defaultCurrency = (activeWorkspace?.base_currency ?? 'INR').toUpperCase()
  const defaultVisibility: AccountVisibility = isPersonalWorkspace ? 'personal' : 'shared'

  const [name, setName] = useState('')
  const [accountType, setAccountType] = useState<AccountType>('bank')
  const [currencyCode, setCurrencyCode] = useState(defaultCurrency)
  const [balanceText, setBalanceText] = useState('')
  const [visibility, setVisibility] = useState<AccountVisibility>(defaultVisibility)
  const [institutionName, setInstitutionName] = useState('')
  const [lastFour, setLastFour] = useState('')
  const [submitting, setSubmitting] = useState(false)
  const [formError, setFormError] = useState<string | null>(null)

  const currencyOptions = useMemo(() => {
    const base = defaultCurrency
    return COMMON_CURRENCIES.includes(base) ? COMMON_CURRENCIES : [base, ...COMMON_CURRENCIES]
  }, [defaultCurrency])

  // Reset transient form state each time the drawer opens or workspace changes.
  useEffect(() => {
    if (!open) return
    setName('')
    setAccountType('bank')
    setCurrencyCode((activeWorkspace?.base_currency ?? 'INR').toUpperCase())
    setBalanceText('')
    setVisibility(activeWorkspace?.workspace_type === 'personal' ? 'personal' : 'shared')
    setInstitutionName('')
    setLastFour('')
    setFormError(null)
    setSubmitting(false)
  }, [open, activeWorkspace?.id, activeWorkspace?.base_currency, activeWorkspace?.workspace_type])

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

  const effectiveVisibility: AccountVisibility = isPersonalWorkspace ? 'personal' : visibility
  const symbol = currencySymbol(currencyCode).trim()
  const parsedBalance = parseSignedBalanceMinor(balanceText)
  const isDebtType = accountType === 'credit_card' || accountType === 'loan'

  const handleSubmit = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault()
    if (submitting) return

    if (!supabase || !activeWorkspace || !user) {
      setFormError('Workspace or session is not ready. Please try again.')
      return
    }

    const trimmedName = name.trim()
    if (!trimmedName) {
      setFormError('Enter an account name.')
      return
    }
    if (trimmedName.length > 80) {
      setFormError('Account name must be 80 characters or fewer.')
      return
    }

    const normalizedCurrency = currencyCode.trim().toUpperCase()
    if (!/^[A-Z]{3}$/.test(normalizedCurrency)) {
      setFormError('Choose a valid 3-letter currency code.')
      return
    }

    if (parsedBalance.tooLarge) {
      setFormError('That opening balance is too large.')
      return
    }
    if (parsedBalance.minor === null) {
      setFormError('Enter the opening balance as a number, or leave it blank for 0.')
      return
    }

    const trimmedInstitution = institutionName.trim()
    if (trimmedInstitution.length > 100) {
      setFormError('Institution name must be 100 characters or fewer.')
      return
    }

    const trimmedLastFour = lastFour.trim()
    if (trimmedLastFour && !/^[0-9]{4}$/.test(trimmedLastFour)) {
      setFormError('Last 4 digits must be exactly 4 numbers.')
      return
    }

    setSubmitting(true)
    setFormError(null)

    const { error } = await supabase.from('accounts').insert({
      household_id: activeWorkspace.id,
      name: trimmedName,
      account_type: accountType,
      visibility: effectiveVisibility,
      owner_user_id: effectiveVisibility === 'personal' ? user.id : null,
      currency_code: normalizedCurrency,
      opening_balance_minor: parsedBalance.minor,
      institution_name: trimmedInstitution || null,
      last_four: trimmedLastFour || null,
    })

    if (error) {
      const isRlsError =
        error.code === '42501' || error.message.toLowerCase().includes('row-level security')
      if (isRlsError && !isPersonalWorkspace && effectiveVisibility === 'personal') {
        setFormError(
          'Personal accounts cannot be created in a Family workspace. Switch visibility to Shared or add it in your Personal workspace.',
        )
      } else if (isRlsError && !isPersonalWorkspace) {
        setFormError(
          'Only owners and admins can add shared accounts in this Family workspace.',
        )
      } else {
        setFormError(error.message)
      }
      setSubmitting(false)
      return
    }

    await Promise.all([
      queryClient.invalidateQueries({
        queryKey: workspaceQueryKeys.accounts(activeWorkspace.id),
      }),
      queryClient.invalidateQueries({
        queryKey: workspaceQueryKeys.dashboard(activeWorkspace.id),
      }),
      queryClient.invalidateQueries({
        queryKey: workspaceQueryKeys.transactions(activeWorkspace.id),
      }),
    ])

    setSubmitting(false)
    onClose()
  }

  return (
    <div className="fixed inset-0 z-50 flex justify-end">
      <button
        type="button"
        aria-label="Close add account drawer"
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
              Add account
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
            {/* Account name */}
            <div>
              <label
                htmlFor={nameInputId}
                className="mb-1.5 block text-xs font-bold uppercase tracking-[0.06em] text-ink-soft"
              >
                Account name
              </label>
              <input
                id={nameInputId}
                type="text"
                autoFocus
                maxLength={80}
                placeholder="e.g. HDFC Savings, Cash Wallet"
                value={name}
                onChange={(event) => {
                  setName(event.target.value)
                  if (formError) setFormError(null)
                }}
                className="input-surface"
              />
            </div>

            {/* Account type & Currency */}
            <div className="grid grid-cols-1 gap-4 sm:grid-cols-2">
              <div>
                <label
                  htmlFor={typeSelectId}
                  className="mb-1.5 block text-xs font-bold uppercase tracking-[0.06em] text-ink-soft"
                >
                  Account type
                </label>
                <select
                  id={typeSelectId}
                  value={accountType}
                  onChange={(event) => {
                    setAccountType(event.target.value as AccountType)
                    if (formError) setFormError(null)
                  }}
                  className="input-surface"
                >
                  {ACCOUNT_TYPES.map((type) => (
                    <option key={type} value={type}>
                      {formatAccountType(type)}
                    </option>
                  ))}
                </select>
              </div>

              <div>
                <label
                  htmlFor={currencySelectId}
                  className="mb-1.5 block text-xs font-bold uppercase tracking-[0.06em] text-ink-soft"
                >
                  Currency
                </label>
                <select
                  id={currencySelectId}
                  value={currencyCode}
                  onChange={(event) => {
                    setCurrencyCode(event.target.value)
                    if (formError) setFormError(null)
                  }}
                  className="input-surface"
                >
                  {currencyOptions.map((code) => (
                    <option key={code} value={code}>
                      {currencyLabel(code)}
                    </option>
                  ))}
                </select>
              </div>
            </div>

            {/* Opening balance (flex wrapper with currency prefix + borderless input) */}
            <div>
              <label
                htmlFor={balanceInputId}
                className="mb-1.5 block text-xs font-bold uppercase tracking-[0.06em] text-ink-soft"
              >
                Opening balance
              </label>
              <div className="input-surface flex items-center gap-2.5 px-4 py-3">
                <span
                  aria-hidden="true"
                  className="shrink-0 select-none text-xl font-extrabold leading-none text-ink-soft"
                >
                  {symbol}
                </span>
                <input
                  id={balanceInputId}
                  type="text"
                  inputMode="decimal"
                  placeholder="0.00"
                  value={balanceText}
                  onChange={(event) => {
                    setBalanceText(event.target.value)
                    if (formError) setFormError(null)
                  }}
                  className="w-full min-w-0 bg-transparent text-xl font-extrabold leading-none tracking-tight text-ink outline-none placeholder:text-[#8f8db4]"
                />
              </div>
              {parsedBalance.tooLarge ? (
                <p className="mt-1.5 text-xs font-medium text-negative">
                  That opening balance is too large.
                </p>
              ) : (
                <p className="mt-1.5 text-xs text-ink-soft">
                  {isDebtType
                    ? 'Leave blank for 0. Use a negative amount (e.g. -5000) for money owed.'
                    : 'Leave blank for 0. Negative amounts are allowed.'}
                </p>
              )}
            </div>

            {/* Visibility */}
            <div>
              <div className="mb-1.5 flex items-center justify-between gap-2">
                <span className="text-xs font-bold uppercase tracking-[0.06em] text-ink-soft">
                  Visibility
                </span>
                {isPersonalWorkspace && (
                  <span className="inline-flex items-center gap-1 text-[11px] font-semibold text-ink-soft">
                    <Lock className="h-3 w-3" />
                    Locked to personal
                  </span>
                )}
              </div>

              {isPersonalWorkspace ? (
                <div className="flex items-center gap-2.5 rounded-2xl border border-outline bg-canvas/70 px-3.5 py-2.5 text-sm">
                  <span className="inline-flex h-8 w-8 shrink-0 items-center justify-center rounded-xl bg-sky-100 text-sky-900">
                    <UserRound className="h-4 w-4" />
                  </span>
                  <div>
                    <p className="font-semibold text-ink">Personal</p>
                    <p className="text-xs text-ink-soft">
                      Accounts in your Personal workspace are private to you.
                    </p>
                  </div>
                </div>
              ) : (
                <>
                  <div
                    role="radiogroup"
                    aria-label="Account visibility"
                    className="grid grid-cols-2 gap-1 rounded-2xl bg-canvas p-1 ring-1 ring-outline"
                  >
                    {VISIBILITY_OPTIONS.map((option) => {
                      const isSelected = visibility === option.value
                      return (
                        <button
                          key={option.value}
                          type="button"
                          role="radio"
                          aria-checked={isSelected}
                          onClick={() => {
                            setVisibility(option.value)
                            if (formError) setFormError(null)
                          }}
                          className={`inline-flex items-center justify-center gap-1.5 rounded-xl px-3 py-2 text-sm font-semibold transition ${
                            isSelected
                              ? 'gradient-primary text-white shadow-xs'
                              : 'text-ink-soft hover:text-ink'
                          }`}
                        >
                          {option.value === 'shared' ? (
                            <Users className="h-4 w-4" />
                          ) : (
                            <UserRound className="h-4 w-4" />
                          )}
                          <span>{option.label}</span>
                        </button>
                      )
                    })}
                  </div>
                  <p className="mt-1.5 text-xs text-ink-soft">
                    {VISIBILITY_OPTIONS.find((o) => o.value === visibility)?.description}
                  </p>
                  {visibility === 'personal' && (
                    <div className="mt-2 flex items-start gap-2 rounded-2xl bg-violet-50/80 px-3.5 py-2.5 text-xs text-ink-soft">
                      <Info className="mt-0.5 h-3.5 w-3.5 shrink-0 text-violet-accent" />
                      <span>
                        Family workspace rules only permit creating shared accounts. For private
                        accounts, switch to your Personal workspace.
                      </span>
                    </div>
                  )}
                </>
              )}
            </div>

            {/* Optional Institution name & Last 4 digits */}
            <div className="grid grid-cols-1 gap-4 sm:grid-cols-3">
              <div className="sm:col-span-2">
                <label
                  htmlFor={institutionInputId}
                  className="mb-1.5 block text-xs font-bold uppercase tracking-[0.06em] text-ink-soft"
                >
                  Institution (optional)
                </label>
                <input
                  id={institutionInputId}
                  type="text"
                  maxLength={100}
                  placeholder="e.g. HDFC Bank, ICICI"
                  value={institutionName}
                  onChange={(event) => {
                    setInstitutionName(event.target.value)
                    if (formError) setFormError(null)
                  }}
                  className="input-surface"
                />
              </div>

              <div>
                <label
                  htmlFor={lastFourInputId}
                  className="mb-1.5 block text-xs font-bold uppercase tracking-[0.06em] text-ink-soft"
                >
                  Last 4 (optional)
                </label>
                <input
                  id={lastFourInputId}
                  type="text"
                  inputMode="numeric"
                  maxLength={4}
                  placeholder="1234"
                  value={lastFour}
                  onChange={(event) => {
                    const digitsOnly = event.target.value.replace(/\D/g, '').slice(0, 4)
                    setLastFour(digitsOnly)
                    if (formError) setFormError(null)
                  }}
                  className="input-surface tabular-nums"
                />
              </div>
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
              disabled={submitting || parsedBalance.tooLarge}
              className="btn-gradient inline-flex flex-1 items-center justify-center gap-2 rounded-full px-5 py-2.5 text-sm font-semibold"
            >
              {submitting && <Loader2 className="h-4 w-4 animate-spin" />}
              <span>{submitting ? 'Saving…' : 'Save account'}</span>
            </button>
          </div>
        </form>
      </aside>
    </div>
  )
}
