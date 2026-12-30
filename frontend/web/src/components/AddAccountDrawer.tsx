import { useQueryClient } from '@tanstack/react-query'
import { AlertCircle, Loader2, Lock, UserRound, Users, X } from 'lucide-react'
import { useEffect, useId, useState, type FormEvent } from 'react'
import { useAuth } from '../contexts/AuthContext'
import { useWorkspace, workspaceQueryKeys } from '../contexts/WorkspaceContext'
import { formatAccountType } from '../lib/accountRules'
import type { AccountType, AccountVisibility } from '../lib/database.types'
import { currencyLabel, currencySymbol } from '../lib/moneyFormat'
import { supabase } from '../lib/supabase'
import type { AccountBalanceRow } from '../lib/workspaceData'

interface AddAccountDrawerProps {
  open: boolean
  onClose: () => void
  /** When provided, opens the drawer in edit mode for this account. */
  account?: AccountBalanceRow | null
}

// Matches Flutter AccountDialog._types (loans, investments, and receivables require companion detail rows).
const ACCOUNT_TYPES: AccountType[] = ['bank', 'credit_card', 'cash', 'wallet', 'other']

// Matches Flutter AccountDialog._wallets.
const WALLET_PRESETS = ['Paytm', 'Amazon Pay', 'PhonePe', 'Mobikwik', 'Other'] as const

const DAY_OPTIONS = Array.from({ length: 31 }, (_, index) => index + 1)

function formatOrdinalDay(day: number): string {
  if (day >= 11 && day <= 13) return `${day}th`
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

function formatPlainMinor(minor: number): string {
  return minor % 100 === 0 ? String(Math.trunc(minor / 100)) : (minor / 100).toFixed(2)
}

function parseSignedBalanceMinor(raw: string): { minor: number | null; tooLarge: boolean } {
  const cleaned = raw.replace(/,/g, '').trim()
  if (!cleaned) return { minor: 0, tooLarge: false }
  const value = Number(cleaned)
  if (!Number.isFinite(value)) return { minor: null, tooLarge: false }
  if (Math.abs(value) > 1e13) return { minor: null, tooLarge: true }
  return { minor: Math.round(value * 100), tooLarge: false }
}

function parsePositiveLimitMinor(raw: string): {
  minor: number | null
  empty: boolean
  tooLarge: boolean
} {
  const cleaned = raw.replace(/,/g, '').trim()
  if (!cleaned) return { minor: null, empty: true, tooLarge: false }
  const value = Number(cleaned)
  if (!Number.isFinite(value) || value <= 0) {
    return { minor: null, empty: false, tooLarge: false }
  }
  if (value > 1e13) return { minor: null, empty: false, tooLarge: true }
  return { minor: Math.round(value * 100), empty: false, tooLarge: false }
}

export function AddAccountDrawer({ open, onClose, account = null }: AddAccountDrawerProps) {
  const { user } = useAuth()
  const { activeWorkspace } = useWorkspace()
  const queryClient = useQueryClient()

  const titleId = useId()
  const nameInputId = useId()
  const typeSelectId = useId()
  const balanceInputId = useId()
  const institutionInputId = useId()
  const lastFourInputId = useId()
  const creditLimitInputId = useId()
  const closingDaySelectId = useId()
  const dueDaySelectId = useId()

  const isEditing = Boolean(account)
  const isPersonalWorkspace = activeWorkspace?.workspace_type === 'personal'
  const defaultCurrency = (activeWorkspace?.base_currency ?? 'INR').toUpperCase()
  const currencyCode = isEditing && account ? account.currency_code.toUpperCase() : defaultCurrency
  const effectiveVisibility: AccountVisibility =
    isEditing && account
      ? account.visibility
      : isPersonalWorkspace
        ? 'personal'
        : 'shared'

  const [name, setName] = useState('')
  const [accountType, setAccountType] = useState<AccountType>('bank')
  const [balanceText, setBalanceText] = useState('')
  const [institutionName, setInstitutionName] = useState('')
  const [lastFour, setLastFour] = useState('')
  const [creditLimitText, setCreditLimitText] = useState('')
  const [statementClosingDay, setStatementClosingDay] = useState(1)
  const [paymentDueDay, setPaymentDueDay] = useState(15)
  const [walletPreset, setWalletPreset] = useState<string | null>(null)
  const [submitting, setSubmitting] = useState(false)
  const [formError, setFormError] = useState<string | null>(null)

  // Reset form state each time the drawer opens, changes target account, or switches workspace.
  useEffect(() => {
    if (!open) return
    if (account) {
      setName(account.name)
      setAccountType(account.account_type)
      setBalanceText(formatPlainMinor(Number(account.opening_balance_minor ?? 0)))
      setInstitutionName(account.institution_name ?? '')
      setLastFour(account.last_four ?? '')
      const details = account.credit_card_details
      setCreditLimitText(
        details?.credit_limit_minor != null
          ? formatPlainMinor(Number(details.credit_limit_minor))
          : '',
      )
      setStatementClosingDay(Number(details?.statement_closing_day ?? 1))
      setPaymentDueDay(Number(details?.payment_due_day ?? 15))
      setWalletPreset(null)
    } else {
      setName('')
      setAccountType('bank')
      setBalanceText('')
      setInstitutionName('')
      setLastFour('')
      setCreditLimitText('')
      setStatementClosingDay(1)
      setPaymentDueDay(15)
      setWalletPreset(null)
    }
    setFormError(null)
    setSubmitting(false)
  }, [open, account, activeWorkspace?.id, activeWorkspace?.base_currency, activeWorkspace?.workspace_type])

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

  const symbol = currencySymbol(currencyCode).trim()
  const parsedBalance = parseSignedBalanceMinor(balanceText)
  const parsedCreditLimit = parsePositiveLimitMinor(creditLimitText)
  const isCreditCard = accountType === 'credit_card'
  const isDebtType = accountType === 'credit_card' || accountType === 'loan'
  const showInstitution = isEditing || accountType !== 'cash'
  const showLastFour = isEditing || accountType === 'bank' || accountType === 'credit_card'

  const invalidateWorkspaceQueries = async (workspaceId: string) => {
    await Promise.all([
      queryClient.invalidateQueries({
        queryKey: workspaceQueryKeys.accounts(workspaceId),
      }),
      queryClient.invalidateQueries({
        queryKey: workspaceQueryKeys.dashboard(workspaceId),
      }),
      queryClient.invalidateQueries({
        queryKey: workspaceQueryKeys.transactions(workspaceId),
      }),
    ])
  }

  const saveCreditCardDetails = async (
    accountId: string,
    householdId: string,
    hasExisting: boolean,
    limitMinor: number,
  ): Promise<string | null> => {
    if (!supabase) return 'Supabase client is not ready.'
    const payload = {
      credit_limit_minor: limitMinor,
      statement_closing_day: statementClosingDay,
      payment_due_day: paymentDueDay,
    }

    if (hasExisting) {
      const { error } = await supabase
        .from('credit_card_details')
        .update(payload)
        .eq('account_id', accountId)
        .eq('household_id', householdId)
      return error ? error.message : null
    }

    const { error } = await supabase.from('credit_card_details').insert({
      account_id: accountId,
      household_id: householdId,
      ...payload,
    })
    if (!error) return null

    // If a row already exists concurrently, update it with only the updatable columns.
    if (error.code === '23505') {
      const { error: updateError } = await supabase
        .from('credit_card_details')
        .update(payload)
        .eq('account_id', accountId)
        .eq('household_id', householdId)
      return updateError ? updateError.message : null
    }

    return error.message
  }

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
    if (!isEditing && !/^[A-Z]{3}$/.test(normalizedCurrency)) {
      setFormError('Choose a valid 3-letter currency code.')
      return
    }

    if (parsedBalance.tooLarge) {
      setFormError('That opening balance is too large.')
      return
    }
    if (parsedBalance.minor === null) {
      setFormError(
        !isEditing && isCreditCard
          ? 'Enter what is owed right now, or 0.'
          : 'Enter the opening balance as a number, or leave it blank for 0.',
      )
      return
    }
    if (!isEditing && isCreditCard && parsedBalance.minor < 0) {
      setFormError('Enter what is owed as a positive amount.')
      return
    }

    const trimmedInstitution = showInstitution ? institutionName.trim() : ''
    if (showInstitution && trimmedInstitution.length > 100) {
      setFormError('Institution name must be 100 characters or fewer.')
      return
    }

    const trimmedLastFour = showLastFour ? lastFour.trim() : ''
    if (showLastFour && trimmedLastFour && !/^[0-9]{4}$/.test(trimmedLastFour)) {
      setFormError('Last 4 digits must be exactly 4 numbers.')
      return
    }

    if (isCreditCard) {
      if (parsedCreditLimit.tooLarge) {
        setFormError('That credit limit is too large.')
        return
      }
      const existingHasDetails = Boolean(account?.credit_card_details)
      if (!isEditing) {
        if (parsedCreditLimit.empty || parsedCreditLimit.minor === null) {
          setFormError('Enter the credit limit.')
          return
        }
      } else {
        if (!parsedCreditLimit.empty && parsedCreditLimit.minor === null) {
          setFormError('Enter a valid credit limit greater than zero.')
          return
        }
        if (parsedCreditLimit.empty && existingHasDetails) {
          setFormError('Enter a credit limit greater than zero.')
          return
        }
      }
      if (
        !Number.isInteger(statementClosingDay) ||
        statementClosingDay < 1 ||
        statementClosingDay > 31
      ) {
        setFormError('Statement closing day must be between 1 and 31.')
        return
      }
      if (!Number.isInteger(paymentDueDay) || paymentDueDay < 1 || paymentDueDay > 31) {
        setFormError('Payment due day must be between 1 and 31.')
        return
      }
    }

    setSubmitting(true)
    setFormError(null)

    if (isEditing && account) {
      const nextInstitution = trimmedInstitution || null
      const nextLastFour = trimmedLastFour || null
      const accountFieldsChanged =
        trimmedName !== account.name ||
        nextInstitution !== (account.institution_name ?? null) ||
        nextLastFour !== (account.last_four ?? null) ||
        parsedBalance.minor !== Number(account.opening_balance_minor ?? 0)

      if (accountFieldsChanged) {
        const { error: rpcError } = await supabase.rpc('update_account_details', {
          p_account_id: account.id,
          p_name: trimmedName,
          p_institution_name: nextInstitution,
          p_last_four: nextLastFour,
          p_opening_balance_minor: parsedBalance.minor,
        })

        if (rpcError) {
          const isRlsError =
            rpcError.code === '42501' || rpcError.message.toLowerCase().includes('permission')
          setFormError(
            isRlsError && !isPersonalWorkspace
              ? 'Only owners and admins can edit shared accounts in this Family workspace.'
              : rpcError.message,
          )
          setSubmitting(false)
          return
        }
      }

      if (isCreditCard && parsedCreditLimit.minor !== null) {
        const cardError = await saveCreditCardDetails(
          account.id,
          activeWorkspace.id,
          Boolean(account.credit_card_details),
          parsedCreditLimit.minor,
        )
        if (cardError) {
          await invalidateWorkspaceQueries(activeWorkspace.id)
          setFormError(`Could not save credit card settings: ${cardError}`)
          setSubmitting(false)
          return
        }
      }

      await invalidateWorkspaceQueries(activeWorkspace.id)
      setSubmitting(false)
      onClose()
      return
    }

    // Match Flutter AccountDialog: on create, a credit card's "owed right now" is negated.
    const openingBalanceMinor =
      isCreditCard && parsedBalance.minor > 0 ? -parsedBalance.minor : parsedBalance.minor

    const { data: created, error } = await supabase
      .from('accounts')
      .insert({
        household_id: activeWorkspace.id,
        name: trimmedName,
        account_type: accountType,
        visibility: effectiveVisibility,
        owner_user_id: effectiveVisibility === 'personal' ? user.id : null,
        currency_code: normalizedCurrency,
        opening_balance_minor: openingBalanceMinor,
        institution_name: showInstitution ? trimmedInstitution || null : null,
        last_four: showLastFour ? trimmedLastFour || null : null,
      })
      .select('id')
      .single()

    if (error || !created) {
      const isRlsError =
        error?.code === '42501' ||
        error?.message.toLowerCase().includes('row-level security')
      if (isRlsError && !isPersonalWorkspace) {
        setFormError(
          'Only owners and admins can add shared accounts in this Family workspace.',
        )
      } else {
        setFormError(error?.message ?? 'Could not create account. Please try again.')
      }
      setSubmitting(false)
      return
    }

    if (isCreditCard) {
      const cardError = await saveCreditCardDetails(
        created.id,
        activeWorkspace.id,
        false,
        parsedCreditLimit.minor!,
      )
      if (cardError) {
        await invalidateWorkspaceQueries(activeWorkspace.id)
        setFormError(
          `Account created, but credit card settings could not be saved: ${cardError}`,
        )
        setSubmitting(false)
        return
      }
    }

    await invalidateWorkspaceQueries(activeWorkspace.id)
    setSubmitting(false)
    onClose()
  }

  return (
    <div className="fixed inset-0 z-50 flex justify-end">
      <button
        type="button"
        aria-label={isEditing ? 'Close edit account drawer' : 'Close add account drawer'}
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
              {isEditing ? 'Edit account' : 'Add account'}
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
            {isEditing ? (
              <div className="flex flex-wrap items-center gap-2 rounded-2xl border border-outline bg-canvas/70 px-3.5 py-2.5 text-xs text-ink-soft">
                <Lock className="h-3.5 w-3.5 shrink-0" />
                <span className="font-semibold text-ink">{formatAccountType(accountType)}</span>
                <span aria-hidden="true">·</span>
                <span className="font-semibold text-ink">{currencyLabel(currencyCode)}</span>
                <span aria-hidden="true">·</span>
                <span className="font-semibold text-ink">
                  {effectiveVisibility === 'shared' ? 'Shared' : 'Personal'}
                </span>
                <span className="w-full text-[11px] text-ink-soft">
                  Account type, currency, and visibility cannot be changed after creation.
                </span>
              </div>
            ) : (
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
                  <div className="mb-1.5 flex items-center justify-between gap-2">
                    <span className="text-xs font-bold uppercase tracking-[0.06em] text-ink-soft">
                      Currency
                    </span>
                    <span className="inline-flex items-center gap-1 text-[11px] font-semibold text-ink-soft">
                      <Lock className="h-3 w-3" />
                      Workspace
                    </span>
                  </div>
                  <div className="flex items-center gap-2 rounded-2xl border border-outline bg-canvas/70 px-3.5 py-2.5 text-sm font-semibold text-ink">
                    <span>{currencyLabel(currencyCode)}</span>
                  </div>
                </div>
              </div>
            )}

            {/* Wallet preset chips (matches Flutter AccountDialog._wallets) */}
            {!isEditing && accountType === 'wallet' && (
              <div>
                <span className="mb-1.5 block text-xs font-bold uppercase tracking-[0.06em] text-ink-soft">
                  Which wallet
                </span>
                <div className="flex flex-wrap gap-2">
                  {WALLET_PRESETS.map((preset) => {
                    const selected = walletPreset === preset
                    return (
                      <button
                        key={preset}
                        type="button"
                        onClick={() => {
                          setWalletPreset(preset)
                          const trimmed = name.trim()
                          const isAutoName =
                            !trimmed || WALLET_PRESETS.some((x) => trimmed === `${x} wallet`)
                          if (isAutoName) {
                            setName(preset === 'Other' ? '' : `${preset} wallet`)
                          }
                          setInstitutionName(preset === 'Other' ? '' : preset)
                          if (formError) setFormError(null)
                        }}
                        className={`rounded-full px-3.5 py-1.5 text-xs font-semibold transition ${
                          selected
                            ? 'bg-violet-accent text-white shadow-sm'
                            : 'border border-outline bg-white text-ink hover:border-violet-300 hover:bg-violet-50'
                        }`}
                      >
                        {preset}
                      </button>
                    )
                  })}
                </div>
              </div>
            )}

            {/* Opening balance (flex wrapper with currency prefix + borderless input) */}
            <div>
              <label
                htmlFor={balanceInputId}
                className="mb-1.5 block text-xs font-bold uppercase tracking-[0.06em] text-ink-soft"
              >
                {!isEditing && isCreditCard ? 'Owed right now' : 'Opening balance'}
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
                  placeholder={!isEditing && isCreditCard ? '0' : '0.00'}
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
              ) : !isEditing && isCreditCard && parsedBalance.minor !== null && parsedBalance.minor < 0 ? (
                <p className="mt-1.5 text-xs font-medium text-negative">
                  Enter what is owed as a positive amount.
                </p>
              ) : (
                <p className="mt-1.5 text-xs text-ink-soft">
                  {!isEditing && isCreditCard
                    ? 'Leave blank for 0. Enter what is owed as a positive amount (e.g. 5000) — it is stored as owed.'
                    : isDebtType
                      ? 'What the account owed when you started, as a negative amount (e.g. -5000).'
                      : 'Leave blank for 0. Negative amounts are allowed.'}
                </p>
              )}
            </div>

            {/* Credit card details */}
            {isCreditCard && (
              <div className="space-y-4 rounded-2xl border border-violet-200/80 bg-violet-50/40 p-4">
                <div>
                  <p className="text-xs font-extrabold uppercase tracking-[0.06em] text-violet-accent">
                    Credit card details
                  </p>
                  <p className="mt-0.5 text-xs text-ink-soft">
                    Set your limit and billing cycle for utilization tracking and reminders.
                  </p>
                </div>

                <div>
                  <label
                    htmlFor={creditLimitInputId}
                    className="mb-1.5 block text-xs font-bold uppercase tracking-[0.06em] text-ink-soft"
                  >
                    Credit limit {!isEditing && <span className="text-negative">*</span>}
                  </label>
                  <div className="input-surface flex items-center gap-2.5 px-4 py-3">
                    <span
                      aria-hidden="true"
                      className="shrink-0 select-none text-lg font-extrabold leading-none text-ink-soft"
                    >
                      {symbol}
                    </span>
                    <input
                      id={creditLimitInputId}
                      type="text"
                      inputMode="decimal"
                      placeholder="1,00,000"
                      value={creditLimitText}
                      onChange={(event) => {
                        setCreditLimitText(event.target.value)
                        if (formError) setFormError(null)
                      }}
                      className="w-full min-w-0 bg-transparent text-lg font-bold leading-none tracking-tight text-ink outline-none placeholder:text-[#8f8db4]"
                    />
                  </div>
                  {parsedCreditLimit.tooLarge && (
                    <p className="mt-1.5 text-xs font-medium text-negative">
                      That credit limit is too large.
                    </p>
                  )}
                </div>

                <div className="grid grid-cols-1 gap-3 sm:grid-cols-2">
                  <div>
                    <label
                      htmlFor={closingDaySelectId}
                      className="mb-1.5 block text-xs font-bold uppercase tracking-[0.06em] text-ink-soft"
                    >
                      Statement closing day
                    </label>
                    <select
                      id={closingDaySelectId}
                      value={statementClosingDay}
                      onChange={(event) => {
                        setStatementClosingDay(Number(event.target.value))
                        if (formError) setFormError(null)
                      }}
                      className="input-surface"
                    >
                      {DAY_OPTIONS.map((day) => (
                        <option key={day} value={day}>
                          {formatOrdinalDay(day)}
                        </option>
                      ))}
                    </select>
                  </div>

                  <div>
                    <label
                      htmlFor={dueDaySelectId}
                      className="mb-1.5 block text-xs font-bold uppercase tracking-[0.06em] text-ink-soft"
                    >
                      Payment due day
                    </label>
                    <select
                      id={dueDaySelectId}
                      value={paymentDueDay}
                      onChange={(event) => {
                        setPaymentDueDay(Number(event.target.value))
                        if (formError) setFormError(null)
                      }}
                      className="input-surface"
                    >
                      {DAY_OPTIONS.map((day) => (
                        <option key={day} value={day}>
                          {formatOrdinalDay(day)}
                        </option>
                      ))}
                    </select>
                  </div>
                </div>
              </div>
            )}

            {/* Visibility (create mode only — strictly determined by workspace type) */}
            {!isEditing && (
              <div>
                <div className="mb-1.5 flex items-center justify-between gap-2">
                  <span className="text-xs font-bold uppercase tracking-[0.06em] text-ink-soft">
                    Visibility
                  </span>
                  <span className="inline-flex items-center gap-1 text-[11px] font-semibold text-ink-soft">
                    <Lock className="h-3 w-3" />
                    {isPersonalWorkspace ? 'Locked to personal' : 'Locked to shared'}
                  </span>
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
                  <div className="flex items-center gap-2.5 rounded-2xl border border-outline bg-canvas/70 px-3.5 py-2.5 text-sm">
                    <span className="inline-flex h-8 w-8 shrink-0 items-center justify-center rounded-xl bg-violet-100 text-violet-900">
                      <Users className="h-4 w-4" />
                    </span>
                    <div>
                      <p className="font-semibold text-ink">Shared</p>
                      <p className="text-xs text-ink-soft">
                        Everyone in this Family workspace can see it.
                      </p>
                    </div>
                  </div>
                )}
              </div>
            )}

            {/* Optional Institution name & Last 4 digits (hidden for cash; last 4 only for bank/credit card on create) */}
            {(showInstitution || showLastFour) && (
              <div
                className={`grid grid-cols-1 gap-4 ${showInstitution && showLastFour ? 'sm:grid-cols-3' : ''}`}
              >
                {showInstitution && (
                  <div className={showLastFour ? 'sm:col-span-2' : ''}>
                    <label
                      htmlFor={institutionInputId}
                      className="mb-1.5 block text-xs font-bold uppercase tracking-[0.06em] text-ink-soft"
                    >
                      {accountType === 'wallet'
                        ? 'Provider (optional)'
                        : accountType === 'other' && !isEditing
                          ? 'What is it (optional)'
                          : 'Institution (optional)'}
                    </label>
                    <input
                      id={institutionInputId}
                      type="text"
                      maxLength={100}
                      placeholder={
                        accountType === 'wallet'
                          ? 'e.g. Paytm, PhonePe, Amazon Pay'
                          : accountType === 'other' && !isEditing
                            ? 'e.g. Gift card, prepaid card, deposit'
                            : 'e.g. HDFC Bank, ICICI'
                      }
                      value={institutionName}
                      onChange={(event) => {
                        setInstitutionName(event.target.value)
                        if (formError) setFormError(null)
                      }}
                      className="input-surface"
                    />
                  </div>
                )}

                {showLastFour && (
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
                )}
              </div>
            )}

            {isEditing && (
              <p className="text-xs text-ink-soft">
                Changes to account details are recorded in the account audit history. Existing
                entries stay as they are.
              </p>
            )}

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
              disabled={submitting || parsedBalance.tooLarge || parsedCreditLimit.tooLarge}
              className="btn-gradient inline-flex flex-1 items-center justify-center gap-2 rounded-full px-5 py-2.5 text-sm font-semibold"
            >
              {submitting && <Loader2 className="h-4 w-4 animate-spin" />}
              <span>{submitting ? 'Saving…' : isEditing ? 'Save changes' : 'Save account'}</span>
            </button>
          </div>
        </form>
      </aside>
    </div>
  )
}
