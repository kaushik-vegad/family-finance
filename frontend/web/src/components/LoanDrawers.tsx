import { useQueryClient } from '@tanstack/react-query'
import {
  AlertCircle,
  CalendarDays,
  CheckCircle2,
  Landmark,
  Loader2,
  Pencil,
  Plus,
  Trash2,
  X,
} from 'lucide-react'
import { useEffect, useId, useMemo, useState, type FormEvent } from 'react'
import { useAuth } from '../contexts/AuthContext'
import { useWorkspace, workspaceQueryKeys } from '../contexts/WorkspaceContext'
import type { LoanKind } from '../lib/database.types'
import { formatIsoDate, todayIstIso } from '../lib/dateUtils'
import {
  buildLoanHistory,
  createLoan,
  createPartLoan,
  describeLoanError,
  durationLabel,
  emiMinorFormula,
  fetchCardEmiMonths,
  fetchLoanRateChanges,
  fetchLoanTransactions,
  isLoanLiability,
  isLoanRepaid,
  loanDueLabel,
  loanEffectiveEmiMinor,
  loanKindLabel,
  loanLeftToDrawMinor,
  loanMovementLabel,
  loanOutstandingMinor,
  loanRateLabel,
  loanRemainingSchedule,
  loanRepaidFraction,
  loanSubtitle,
  parseRateBps,
  rateBpsLabel,
  recordLoanStart,
  removeLoanDisbursement,
  setCardEmiGst,
  setCardEmiMonth,
  type CardEmiMonthRow,
  type Loan,
  type LoanRateChangeRow,
} from '../lib/loanRules'
import { currencySymbol, formatMoney } from '../lib/moneyFormat'
import { parsePositiveMinor } from '../lib/recurringRules'
import type { AccountBalanceRow, TransactionRow } from '../lib/workspaceData'

const KIND_OPTIONS: { value: LoanKind; label: string; desc: string }[] = [
  { value: 'bank_loan', label: 'Bank loan', desc: 'Home, car, personal, education' },
  { value: 'card_emi', label: 'Card EMI', desc: 'Credit card instalment plan' },
  { value: 'borrowed', label: 'Borrowed', desc: 'Money borrowed from someone' },
  { value: 'lent', label: 'Lent (Receivable)', desc: 'Money owed to you' },
]

function money0(minor: number, currency: string): string {
  return formatMoney(minor, currency, { decimalDigits: 0 })
}

function moneyAuto(minor: number, currency: string): string {
  return formatMoney(minor, currency, { decimalDigits: minor % 100 === 0 ? 0 : 2 })
}

function parseNonNegativeMinor(raw: string): number | null {
  const cleaned = raw.replace(/,/g, '').trim()
  if (!cleaned) return 0
  const val = Number(cleaned)
  if (!Number.isFinite(val) || val < 0 || val > 1e13) return null
  return Math.round(val * 100)
}

interface AddLoanDrawerProps {
  open: boolean
  onClose: () => void
  accounts: AccountBalanceRow[]
  defaultKind?: LoanKind
  onCreated?: (message: string) => void
}

export function AddLoanDrawer({
  open,
  onClose,
  accounts,
  defaultKind = 'bank_loan',
  onCreated,
}: AddLoanDrawerProps) {
  const { user } = useAuth()
  const { activeWorkspace } = useWorkspace()
  const queryClient = useQueryClient()
  const titleId = useId()
  const todayIso = todayIstIso()

  const defaultCurrency = activeWorkspace?.base_currency ?? 'INR'
  const assetAccounts = useMemo(
    () => accounts.filter((a) => ['bank', 'cash', 'wallet'].includes(a.account_type)),
    [accounts],
  )
  const cardAccounts = useMemo(
    () => accounts.filter((a) => a.account_type === 'credit_card'),
    [accounts],
  )

  const [kind, setKind] = useState<LoanKind>(defaultKind)
  const [name, setName] = useState('')
  const [counterparty, setCounterparty] = useState('')
  const [isNew, setIsNew] = useState(false)
  const [principalText, setPrincipalText] = useState('')
  const [outstandingText, setOutstandingText] = useState('')
  const [rateText, setRateText] = useState('')
  const [tenureText, setTenureText] = useState('')
  const [emiText, setEmiText] = useState('')
  const [startDate, setStartDate] = useState(todayIso)
  const [nextDueDate, setNextDueDate] = useState('')
  const [payAccountId, setPayAccountId] = useState('')
  const [notes, setNotes] = useState('')

  // Part-disbursed bank loan options
  const [inParts, setInParts] = useState(false)
  const [sanctionedText, setSanctionedText] = useState('')
  const [dailyInterest, setDailyInterest] = useState(true)
  const [interestOnly, setInterestOnly] = useState(false)
  const [payouts, setPayouts] = useState<{ date: string; amount: string }[]>([
    { date: todayIso, amount: '' },
  ])
  const [ratesHistory, setRatesHistory] = useState<{ date: string; rate: string }[]>([])

  const [submitting, setSubmitting] = useState(false)
  const [error, setError] = useState<string | null>(null)

  const eligiblePayAccounts = kind === 'card_emi' ? cardAccounts : assetAccounts

  useEffect(() => {
    if (!open) return
    setKind(defaultKind)
    setName('')
    setCounterparty('')
    setIsNew(false)
    setPrincipalText('')
    setOutstandingText('')
    setRateText('')
    setTenureText('')
    setEmiText('')
    setStartDate(todayIstIso())
    setNextDueDate('')
    setNotes('')
    setInParts(false)
    setSanctionedText('')
    setDailyInterest(true)
    setInterestOnly(false)
    setPayouts([{ date: todayIstIso(), amount: '' }])
    setRatesHistory([])
    setError(null)
  }, [open, defaultKind])

  useEffect(() => {
    if (!open) return
    if (!eligiblePayAccounts.some((a) => a.id === payAccountId)) {
      setPayAccountId(eligiblePayAccounts[0]?.id ?? '')
    }
  }, [eligiblePayAccounts, open, payAccountId])

  useEffect(() => {
    if (!open) return
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key === 'Escape' && !submitting) onClose()
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [open, submitting, onClose])

  const selectedPayAccount = eligiblePayAccounts.find((a) => a.id === payAccountId) ?? null
  const currency = selectedPayAccount?.currency_code ?? defaultCurrency

  const suggestedEmi = useMemo(() => {
    const p = parsePositiveMinor(principalText)
    const bps = parseRateBps(rateText)
    const m = Number.parseInt(tenureText.trim(), 10)
    if (!p || bps === null || !Number.isFinite(m) || m < 1 || m > 600) return null
    return emiMinorFormula(p, bps, m)
  }, [principalText, rateText, tenureText])

  const handleSubmit = async (e: FormEvent) => {
    e.preventDefault()
    if (!activeWorkspace || !user) return

    const trimmedName = name.trim()
    if (!trimmedName) {
      setError('Enter a name, for example Home loan or Lent to Rahul.')
      return
    }
    const principalMinor = parsePositiveMinor(principalText)
    if (!principalMinor) {
      setError('Enter the original loan amount greater than zero.')
      return
    }
    const outstandingMinor = isNew
      ? 0
      : outstandingText.trim()
        ? parseNonNegativeMinor(outstandingText)
        : principalMinor
    if (outstandingMinor === null || outstandingMinor < 0) {
      setError('Enter a valid outstanding amount.')
      return
    }
    const rateBps = parseRateBps(rateText)
    if (rateBps === null) {
      setError('Enter an interest rate from 0 to 100 (up to 2 decimals).')
      return
    }
    const tenureRaw = tenureText.trim()
    const tenureMonths = tenureRaw ? Number.parseInt(tenureRaw, 10) : null
    if (tenureMonths !== null && (!Number.isFinite(tenureMonths) || tenureMonths < 1 || tenureMonths > 600)) {
      setError('Tenure must be between 1 and 600 months.')
      return
    }
    const emiRaw = emiText.trim()
    const emiMinor = emiRaw ? parsePositiveMinor(emiRaw) : null
    if (emiRaw && !emiMinor) {
      setError('Enter a valid EMI amount or leave it blank.')
      return
    }
    if (isNew && !payAccountId) {
      setError(
        kind === 'card_emi'
          ? 'Choose the credit card for this EMI.'
          : 'Choose the account the money moves through.',
      )
      return
    }

    let parsedPayouts: { date: string; amount: number }[] = []
    let sanctionedMinor: number | null = null
    if (kind === 'bank_loan' && inParts) {
      sanctionedMinor = sanctionedText.trim() ? parsePositiveMinor(sanctionedText) : null
      if (sanctionedMinor !== null && sanctionedMinor < principalMinor) {
        setError('The sanctioned amount cannot be less than what is disbursed so far.')
        return
      }
      if (payouts.length === 0) {
        setError('Add at least one disbursement payout.')
        return
      }
      let payoutSum = 0
      for (const row of payouts) {
        const amt = parsePositiveMinor(row.amount)
        if (!row.date || !amt) {
          setError('Each payout needs a date and an amount greater than zero.')
          return
        }
        payoutSum += amt
        parsedPayouts.push({ date: row.date, amount: amt })
      }
      if (payoutSum !== principalMinor) {
        setError(
          `The payouts (${moneyAuto(payoutSum, currency)}) must add up to the amount disbursed so far (${moneyAuto(principalMinor, currency)}).`,
        )
        return
      }
    }

    const parsedRates: { date: string; rate: number }[] = []
    if (kind === 'bank_loan' && inParts) {
      for (const row of ratesHistory) {
        if (!row.date && !row.rate.trim()) continue
        const r = parseRateBps(row.rate)
        if (!row.date || r === null) {
          setError('Each rate history entry needs a valid date and rate.')
          return
        }
        parsedRates.push({ date: row.date, rate: r })
      }
    }

    setSubmitting(true)
    setError(null)
    try {
      const accountId =
        kind === 'bank_loan' && inParts
          ? await createPartLoan({
              householdId: activeWorkspace.id,
              name: trimmedName,
              currency,
              outstandingMinor,
              principalMinor,
              sanctionedMinor: sanctionedMinor ?? principalMinor,
              annualRateBps: rateBps,
              tenureMonths,
              emiMinor,
              startDate,
              nextDueDate: nextDueDate.trim() || null,
              payFromAccountId: payAccountId || null,
              counterparty: counterparty.trim() || null,
              notes: notes.trim() || null,
              dailyInterest,
              interestOnly,
              payouts: parsedPayouts,
              rates: parsedRates,
            })
          : await createLoan({
              householdId: activeWorkspace.id,
              name: trimmedName,
              kind,
              currency,
              outstandingMinor,
              principalMinor,
              annualRateBps: rateBps,
              tenureMonths,
              emiMinor,
              startDate,
              nextDueDate: nextDueDate.trim() || null,
              payFromAccountId: payAccountId || null,
              counterparty: counterparty.trim() || null,
              notes: notes.trim() || null,
            })

      if (isNew && payAccountId) {
        await recordLoanStart({
          householdId: activeWorkspace.id,
          createdBy: user.id,
          accountId,
          name: trimmedName,
          kind,
          currencyCode: currency,
          principalMinor,
          otherAccountId: payAccountId,
          date: startDate,
        })
      }

      await Promise.all([
        queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.loans(activeWorkspace.id) }),
        queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.accounts(activeWorkspace.id) }),
        queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.transactions(activeWorkspace.id) }),
        queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.dashboard(activeWorkspace.id) }),
      ])
      onCreated?.(`${trimmedName} added.`)
      onClose()
    } catch (err) {
      setError(describeLoanError(err))
    } finally {
      setSubmitting(false)
    }
  }

  if (!open) return null

  const liability = isLoanLiability(kind)

  return (
    <div className="fixed inset-0 z-50 flex justify-end">
      <button
        type="button"
        aria-label="Close add loan drawer"
        onClick={() => !submitting && onClose()}
        className="fixed inset-0 bg-ink/30 backdrop-blur-[2px]"
      />
      <aside
        role="dialog"
        aria-modal="true"
        aria-labelledby={titleId}
        className="relative z-10 flex h-full w-full max-w-lg flex-col border-l border-outline bg-white shadow-2xl"
      >
        <div className="flex items-center justify-between border-b border-outline px-6 py-4">
          <div>
            <h2 id={titleId} className="text-lg font-bold text-ink">
              Add loan or receivable
            </h2>
            <p className="text-xs text-ink-soft">
              Tracks balance, interest, schedule and history cleanly.
            </p>
          </div>
          <button
            type="button"
            onClick={onClose}
            disabled={submitting}
            className="rounded-xl p-1.5 text-ink-soft hover:bg-canvas hover:text-ink"
          >
            <X className="h-5 w-5" />
          </button>
        </div>

        <form onSubmit={(e) => void handleSubmit(e)} className="flex flex-1 flex-col overflow-hidden">
          <div className="flex-1 space-y-4 overflow-y-auto px-6 py-5">
            <div className="grid grid-cols-2 gap-2">
              {KIND_OPTIONS.map((opt) => (
                <button
                  key={opt.value}
                  type="button"
                  onClick={() => {
                    setKind(opt.value)
                    if (opt.value !== 'bank_loan') setInParts(false)
                  }}
                  className={`rounded-2xl border p-3 text-left transition ${
                    kind === opt.value
                      ? 'border-violet-accent bg-violet-50/70'
                      : 'border-outline bg-white hover:bg-canvas/50'
                  }`}
                >
                  <p className="text-xs font-bold text-ink">{opt.label}</p>
                  <p className="mt-0.5 text-[11px] text-ink-soft">{opt.desc}</p>
                </button>
              ))}
            </div>

            <div>
              <label className="mb-1.5 block text-xs font-semibold text-ink-soft">Name</label>
              <input
                type="text"
                maxLength={80}
                value={name}
                onChange={(e) => setName(e.target.value)}
                placeholder={kind === 'lent' ? 'e.g. Lent to Rahul' : 'e.g. HDFC Home Loan'}
                className="input-surface"
              />
            </div>

            <div>
              <label className="mb-1.5 block text-xs font-semibold text-ink-soft">
                {kind === 'lent' ? 'Person (optional)' : kind === 'borrowed' ? 'From whom (optional)' : 'Bank or lender (optional)'}
              </label>
              <input
                type="text"
                maxLength={100}
                value={counterparty}
                onChange={(e) => setCounterparty(e.target.value)}
                placeholder={kind === 'lent' ? 'Rahul Sharma' : 'HDFC Bank'}
                className="input-surface"
              />
            </div>

            <label className="flex cursor-pointer items-start justify-between gap-3 rounded-2xl border border-outline p-3.5">
              <div>
                <p className="text-xs font-bold text-ink">
                  {liability ? 'Starting a new loan today' : 'Lending money now'}
                </p>
                <p className="mt-0.5 text-[11px] text-ink-soft">
                  {isNew
                    ? 'Records the transfer in your chosen account right away.'
                    : 'Already running — just enter what is still left.'}
                </p>
              </div>
              <input
                type="checkbox"
                checked={isNew}
                onChange={(e) => setIsNew(e.target.checked)}
                className="mt-0.5 h-4 w-4 accent-violet-accent"
              />
            </label>

            <div className="grid grid-cols-2 gap-3">
              <div>
                <label className="mb-1.5 block text-xs font-semibold text-ink-soft">
                  {inParts ? 'Disbursed so far' : 'Original amount'} ({currency})
                </label>
                <div className="input-surface flex items-center gap-1.5">
                  <span className="text-xs font-semibold text-ink-soft">{currencySymbol(currency)}</span>
                  <input
                    type="text"
                    inputMode="decimal"
                    value={principalText}
                    onChange={(e) => setPrincipalText(e.target.value)}
                    placeholder="0"
                    className="w-full min-w-0 bg-transparent text-sm font-semibold outline-none"
                  />
                </div>
              </div>
              {!isNew && (
                <div>
                  <label className="mb-1.5 block text-xs font-semibold text-ink-soft">
                    Still owed ({currency})
                  </label>
                  <div className="input-surface flex items-center gap-1.5">
                    <span className="text-xs font-semibold text-ink-soft">{currencySymbol(currency)}</span>
                    <input
                      type="text"
                      inputMode="decimal"
                      value={outstandingText}
                      onChange={(e) => setOutstandingText(e.target.value)}
                      placeholder={principalText || '0'}
                      className="w-full min-w-0 bg-transparent text-sm font-semibold outline-none"
                    />
                  </div>
                </div>
              )}
            </div>

            <div className="grid grid-cols-3 gap-3">
              <div>
                <label className="mb-1.5 block text-xs font-semibold text-ink-soft">Rate % / yr</label>
                <input
                  type="text"
                  inputMode="decimal"
                  value={rateText}
                  onChange={(e) => setRateText(e.target.value)}
                  placeholder="0"
                  className="input-surface"
                />
              </div>
              <div>
                <label className="mb-1.5 block text-xs font-semibold text-ink-soft">Months</label>
                <input
                  type="number"
                  min={1}
                  max={600}
                  value={tenureText}
                  onChange={(e) => setTenureText(e.target.value)}
                  placeholder="Optional"
                  className="input-surface tabular-nums"
                />
              </div>
              <div>
                <label className="mb-1.5 block text-xs font-semibold text-ink-soft">EMI</label>
                <input
                  type="text"
                  inputMode="decimal"
                  value={emiText}
                  onChange={(e) => setEmiText(e.target.value)}
                  placeholder={suggestedEmi ? String(Math.round(suggestedEmi / 100)) : 'Optional'}
                  className="input-surface"
                />
              </div>
            </div>
            {suggestedEmi && !emiText.trim() && (
              <button
                type="button"
                onClick={() => setEmiText((suggestedEmi / 100).toFixed(suggestedEmi % 100 === 0 ? 0 : 2))}
                className="text-xs font-semibold text-violet-accent hover:underline"
              >
                Use suggested EMI: {moneyAuto(suggestedEmi, currency)}/mo
              </button>
            )}

            <div className="grid grid-cols-2 gap-3">
              <div>
                <label className="mb-1.5 block text-xs font-semibold text-ink-soft">Start date</label>
                <input
                  type="date"
                  value={startDate}
                  onChange={(e) => setStartDate(e.target.value)}
                  className="input-surface"
                />
              </div>
              <div>
                <label className="mb-1.5 block text-xs font-semibold text-ink-soft">
                  Next due date (optional)
                </label>
                <input
                  type="date"
                  value={nextDueDate}
                  onChange={(e) => setNextDueDate(e.target.value)}
                  className="input-surface"
                />
              </div>
            </div>

            <div>
              <label className="mb-1.5 block text-xs font-semibold text-ink-soft">
                {kind === 'card_emi'
                  ? 'Credit card'
                  : liability
                    ? 'Paid from account'
                    : 'Receive into account'}
              </label>
              <select
                value={payAccountId}
                onChange={(e) => setPayAccountId(e.target.value)}
                className="input-surface"
              >
                <option value="">None / choose later</option>
                {eligiblePayAccounts.map((a) => (
                  <option key={a.id} value={a.id}>
                    {a.name} ({a.currency_code})
                  </option>
                ))}
              </select>
            </div>

            {kind === 'bank_loan' && (
              <div className="space-y-3 rounded-2xl border border-outline bg-canvas/50 p-4">
                <label className="flex cursor-pointer items-center justify-between gap-2">
                  <div>
                    <p className="text-xs font-bold text-ink">Paid out in parts (construction / tranches)</p>
                    <p className="text-[11px] text-ink-soft">Track sanctioned limit, payouts and daily interest.</p>
                  </div>
                  <input
                    type="checkbox"
                    checked={inParts}
                    onChange={(e) => setInParts(e.target.checked)}
                    className="h-4 w-4 accent-violet-accent"
                  />
                </label>

                {inParts && (
                  <div className="space-y-3 border-t border-outline pt-3">
                    <div>
                      <label className="mb-1 block text-xs font-semibold text-ink-soft">
                        Sanctioned amount ({currency})
                      </label>
                      <input
                        type="text"
                        inputMode="decimal"
                        value={sanctionedText}
                        onChange={(e) => setSanctionedText(e.target.value)}
                        placeholder={principalText || '0'}
                        className="input-surface"
                      />
                    </div>
                    <div className="flex flex-wrap gap-4 text-xs">
                      <label className="flex cursor-pointer items-center gap-2 font-medium text-ink">
                        <input
                          type="checkbox"
                          checked={dailyInterest}
                          onChange={(e) => setDailyInterest(e.target.checked)}
                          className="h-4 w-4 accent-violet-accent"
                        />
                        Daily interest
                      </label>
                      <label className="flex cursor-pointer items-center gap-2 font-medium text-ink">
                        <input
                          type="checkbox"
                          checked={interestOnly}
                          onChange={(e) => setInterestOnly(e.target.checked)}
                          className="h-4 w-4 accent-violet-accent"
                        />
                        Interest-only (pre-EMI)
                      </label>
                    </div>

                    <div className="space-y-2">
                      <div className="flex items-center justify-between">
                        <p className="text-xs font-semibold text-ink-soft">Payouts so far</p>
                        <button
                          type="button"
                          onClick={() => setPayouts((p) => [...p, { date: todayIso, amount: '' }])}
                          className="inline-flex items-center gap-1 text-[11px] font-semibold text-violet-accent hover:underline"
                        >
                          <Plus className="h-3 w-3" /> Add payout
                        </button>
                      </div>
                      {payouts.map((row, idx) => (
                        <div key={idx} className="flex items-center gap-2">
                          <input
                            type="date"
                            value={row.date}
                            onChange={(e) =>
                              setPayouts((prev) =>
                                prev.map((r, i) => (i === idx ? { ...r, date: e.target.value } : r)),
                              )
                            }
                            className="input-surface text-xs"
                          />
                          <input
                            type="text"
                            inputMode="decimal"
                            placeholder="Amount"
                            value={row.amount}
                            onChange={(e) =>
                              setPayouts((prev) =>
                                prev.map((r, i) => (i === idx ? { ...r, amount: e.target.value } : r)),
                              )
                            }
                            className="input-surface text-xs"
                          />
                          {payouts.length > 1 && (
                            <button
                              type="button"
                              onClick={() => setPayouts((prev) => prev.filter((_, i) => i !== idx))}
                              className="rounded-lg p-1.5 text-ink-soft hover:bg-white hover:text-negative"
                            >
                              <Trash2 className="h-3.5 w-3.5" />
                            </button>
                          )}
                        </div>
                      ))}
                    </div>

                    <div className="space-y-2">
                      <div className="flex items-center justify-between">
                        <p className="text-xs font-semibold text-ink-soft">Past rate changes (optional)</p>
                        <button
                          type="button"
                          onClick={() => setRatesHistory((r) => [...r, { date: startDate, rate: '' }])}
                          className="inline-flex items-center gap-1 text-[11px] font-semibold text-violet-accent hover:underline"
                        >
                          <Plus className="h-3 w-3" /> Add rate
                        </button>
                      </div>
                      {ratesHistory.map((row, idx) => (
                        <div key={idx} className="flex items-center gap-2">
                          <input
                            type="date"
                            value={row.date}
                            onChange={(e) =>
                              setRatesHistory((prev) =>
                                prev.map((r, i) => (i === idx ? { ...r, date: e.target.value } : r)),
                              )
                            }
                            className="input-surface text-xs"
                          />
                          <input
                            type="text"
                            inputMode="decimal"
                            placeholder="Rate %"
                            value={row.rate}
                            onChange={(e) =>
                              setRatesHistory((prev) =>
                                prev.map((r, i) => (i === idx ? { ...r, rate: e.target.value } : r)),
                              )
                            }
                            className="input-surface text-xs"
                          />
                          <button
                            type="button"
                            onClick={() => setRatesHistory((prev) => prev.filter((_, i) => i !== idx))}
                            className="rounded-lg p-1.5 text-ink-soft hover:bg-white hover:text-negative"
                          >
                            <Trash2 className="h-3.5 w-3.5" />
                          </button>
                        </div>
                      ))}
                    </div>
                  </div>
                )}
              </div>
            )}

            <div>
              <label className="mb-1.5 block text-xs font-semibold text-ink-soft">Notes (optional)</label>
              <textarea
                rows={2}
                maxLength={500}
                value={notes}
                onChange={(e) => setNotes(e.target.value)}
                className="input-surface"
              />
            </div>

            {error && (
              <div className="flex items-start gap-2 rounded-2xl border border-red-200 bg-red-50 px-3.5 py-2.5 text-xs font-medium text-negative">
                <AlertCircle className="mt-0.5 h-4 w-4 shrink-0" />
                <span>{error}</span>
              </div>
            )}
          </div>

          <div className="flex items-center justify-end gap-2.5 border-t border-outline bg-white px-6 py-4">
            <button
              type="button"
              onClick={onClose}
              disabled={submitting}
              className="rounded-full border border-outline px-4 py-2 text-sm font-semibold text-ink-soft hover:bg-canvas"
            >
              Cancel
            </button>
            <button
              type="submit"
              disabled={submitting}
              className="btn-gradient inline-flex items-center gap-2 rounded-full px-5 py-2 text-sm font-semibold"
            >
              {submitting && <Loader2 className="h-4 w-4 animate-spin" />}
              Save
            </button>
          </div>
        </form>
      </aside>
    </div>
  )
}

export type LoanDetailAction =
  | 'pay'
  | 'extra'
  | 'disburse'
  | 'fullEmi'
  | 'rate'
  | 'edit'
  | 'close'
  | 'reopen'

interface LoanDetailDrawerProps {
  loan: Loan | null
  accounts: AccountBalanceRow[]
  canEdit: boolean
  onClose: () => void
  onAction: (action: LoanDetailAction) => void
  onChanged: (message: string) => Promise<void>
}

export function LoanDetailDrawer({
  loan,
  accounts,
  canEdit,
  onClose,
  onAction,
  onChanged,
}: LoanDetailDrawerProps) {
  const todayIso = todayIstIso()
  const [tab, setTab] = useState<'history' | 'schedule' | 'disbursements' | 'rates' | 'cardMonths'>('history')
  const [txRows, setTxRows] = useState<TransactionRow[]>([])
  const [rateChanges, setRateChanges] = useState<LoanRateChangeRow[]>([])
  const [cardMonths, setCardMonths] = useState<CardEmiMonthRow[]>([])
  const [loading, setLoading] = useState(false)
  const [busy, setBusy] = useState(false)
  const [localError, setLocalError] = useState<string | null>(null)
  const [gstInput, setGstInput] = useState('')
  const [editingMonth, setEditingMonth] = useState<CardEmiMonthRow | null>(null)
  const [mPrincipal, setMPrincipal] = useState('')
  const [mInterest, setMInterest] = useState('')
  const [mGst, setMGst] = useState('')

  useEffect(() => {
    if (!loan) return
    setTab('history')
    setLocalError(null)
    setGstInput(loan.gstBps > 0 ? String(loan.gstBps / 100) : '0')
    setLoading(true)
    void Promise.all([
      fetchLoanTransactions(loan),
      fetchLoanRateChanges(loan.accountId),
      loan.autoBill !== null ? fetchCardEmiMonths(loan.accountId) : Promise.resolve([]),
    ])
      .then(([txs, rates, months]) => {
        setTxRows(txs)
        setRateChanges(rates)
        setCardMonths(months)
      })
      .catch((err) => setLocalError(describeLoanError(err)))
      .finally(() => setLoading(false))
  }, [loan])

  if (!loan) return null

  const outstanding = loanOutstandingMinor(loan)
  const repaid = isLoanRepaid(loan)
  const liability = isLoanLiability(loan.kind)
  const emi = loanEffectiveEmiMinor(loan)
  const dueText = loanDueLabel(loan, todayIso)
  const schedule = loanRemainingSchedule(loan, todayIso)
  const history = buildLoanHistory(loan, txRows)
  const accountNames = new Map(accounts.map((a) => [a.id, a.name]))
  const fraction = loanRepaidFraction(loan)
  const hasDisbursements = loan.sanctionedMinor !== null || loan.disbursements.length > 0

  const handleRemoveDisbursement = async (id: string) => {
    setBusy(true)
    setLocalError(null)
    try {
      await removeLoanDisbursement(id)
      await onChanged('Disbursement removed.')
    } catch (err) {
      setLocalError(describeLoanError(err))
    } finally {
      setBusy(false)
    }
  }

  const handleSaveGst = async () => {
    const bps = parseRateBps(gstInput)
    if (bps === null) {
      setLocalError('Enter GST from 0 to 100%.')
      return
    }
    setBusy(true)
    setLocalError(null)
    try {
      await setCardEmiGst(loan.accountId, bps)
      await onChanged('GST rate updated.')
    } catch (err) {
      setLocalError(describeLoanError(err))
    } finally {
      setBusy(false)
    }
  }

  const handleSaveCardMonth = async () => {
    if (!editingMonth) return
    const p = parseNonNegativeMinor(mPrincipal)
    const intr = parseNonNegativeMinor(mInterest)
    const g = parseNonNegativeMinor(mGst)
    if (p === null || intr === null || g === null || p + intr + g === 0) {
      setLocalError('Enter valid amounts from the statement.')
      return
    }
    setBusy(true)
    setLocalError(null)
    try {
      await setCardEmiMonth({
        accountId: loan.accountId,
        number: editingMonth.number,
        principalMinor: p,
        interestMinor: intr,
        gstMinor: g,
      })
      setEditingMonth(null)
      const fresh = await fetchCardEmiMonths(loan.accountId)
      setCardMonths(fresh)
      await onChanged('EMI month saved.')
    } catch (err) {
      setLocalError(describeLoanError(err))
    } finally {
      setBusy(false)
    }
  }

  return (
    <div className="fixed inset-0 z-50 flex justify-end">
      <button
        type="button"
        aria-label="Close loan details"
        onClick={onClose}
        className="fixed inset-0 bg-ink/30 backdrop-blur-[2px]"
      />
      <aside
        role="dialog"
        aria-modal="true"
        className="relative z-10 flex h-full w-full max-w-xl flex-col border-l border-outline bg-white shadow-2xl"
      >
        <div className="flex items-start justify-between border-b border-outline px-6 py-4">
          <div className="min-w-0">
            <div className="flex items-center gap-2">
              <Landmark className="h-5 w-5 shrink-0 text-violet-accent" />
              <h2 className="truncate text-lg font-bold text-ink">{loan.name}</h2>
            </div>
            <p className="mt-0.5 text-xs text-ink-soft">{loanSubtitle(loan)}</p>
          </div>
          <button
            type="button"
            onClick={onClose}
            className="rounded-xl p-1.5 text-ink-soft hover:bg-canvas hover:text-ink"
          >
            <X className="h-5 w-5" />
          </button>
        </div>

        <div className="flex-1 space-y-5 overflow-y-auto px-6 py-5">
          {/* Balance & progress */}
          <div className="rounded-3xl bg-gradient-to-br from-violet-50 via-white to-sky-50 p-5 ring-1 ring-outline">
            <div className="flex flex-wrap items-baseline justify-between gap-2">
              <div>
                <p className="text-xs font-medium text-ink-soft">
                  {liability ? 'Left to pay' : 'Left to receive'}
                </p>
                <p className="mt-0.5 text-2xl font-extrabold tabular-nums text-ink">
                  {money0(outstanding, loan.currencyCode)}
                </p>
              </div>
              <div className="text-right">
                <p className="text-xs font-medium text-ink-soft">Rate</p>
                <p className="text-sm font-bold text-violet-accent">{loanRateLabel(loan.annualRateBps)}</p>
              </div>
            </div>

            <div className="mt-3 h-2 w-full overflow-hidden rounded-full bg-outline/80">
              <div
                className="gradient-primary h-full rounded-full transition-all"
                style={{ width: `${Math.round(fraction * 100)}%` }}
              />
            </div>
            <div className="mt-2 flex flex-wrap justify-between gap-2 text-[11px] font-medium text-ink-soft">
              <span>{Math.round(fraction * 100)}% repaid</span>
              <span>
                {loan.sanctionedMinor !== null
                  ? `${money0(loan.principalMinor, loan.currencyCode)} of ${money0(loan.sanctionedMinor, loan.currencyCode)} disbursed`
                  : `Original: ${money0(loan.principalMinor, loan.currencyCode)}`}
              </span>
            </div>

            <div className="mt-4 grid grid-cols-2 gap-3 border-t border-outline/80 pt-3 text-xs sm:grid-cols-3">
              <div>
                <p className="text-ink-soft">{loan.interestOnly ? 'Monthly interest' : 'EMI'}</p>
                <p className="font-bold text-ink">{emi ? money0(emi, loan.currencyCode) : '—'}</p>
              </div>
              <div>
                <p className="text-ink-soft">Next due</p>
                <p className="font-bold text-ink">
                  {loan.nextDueDate ? formatIsoDate(loan.nextDueDate) : '—'}
                </p>
                {dueText && <p className="text-[11px] font-semibold text-amber-700">{dueText}</p>}
              </div>
              <div>
                <p className="text-ink-soft">Ends in</p>
                <p className="font-bold text-ink">
                  {schedule.paysOff && schedule.months > 0
                    ? durationLabel(schedule.months)
                    : loan.tenureMonths
                      ? durationLabel(loan.tenureMonths)
                      : '—'}
                </p>
              </div>
            </div>
            {loan.notes && (
              <p className="mt-3 border-t border-outline/80 pt-2.5 text-xs text-ink-soft">
                {loan.notes}
              </p>
            )}
          </div>

          {/* Action buttons */}
          {canEdit && (
            <div className="flex flex-wrap gap-2">
              {!loan.isClosed && !repaid && (
                <>
                  <button
                    type="button"
                    onClick={() => onAction('pay')}
                    className="btn-gradient rounded-full px-4 py-1.5 text-xs font-semibold"
                  >
                    {liability ? (loan.interestOnly ? 'Record interest' : 'Record payment') : 'Record repayment'}
                  </button>
                  {liability && (
                    <button
                      type="button"
                      onClick={() => onAction('extra')}
                      className="rounded-full border border-outline bg-white px-3.5 py-1.5 text-xs font-semibold text-ink hover:bg-canvas"
                    >
                      Pay extra
                    </button>
                  )}
                  {loan.kind === 'bank_loan' && (
                    <button
                      type="button"
                      onClick={() => onAction('disburse')}
                      className="rounded-full border border-outline bg-white px-3.5 py-1.5 text-xs font-semibold text-ink hover:bg-canvas"
                    >
                      Add disbursement
                    </button>
                  )}
                  {loan.interestOnly && (
                    <button
                      type="button"
                      onClick={() => onAction('fullEmi')}
                      className="rounded-full border border-outline bg-white px-3.5 py-1.5 text-xs font-semibold text-violet-accent hover:bg-violet-50"
                    >
                      Start full EMI
                    </button>
                  )}
                  {liability && (emi || loan.interestOnly) && (
                    <button
                      type="button"
                      onClick={() => onAction('rate')}
                      className="rounded-full border border-outline bg-white px-3.5 py-1.5 text-xs font-semibold text-ink hover:bg-canvas"
                    >
                      Change rate
                    </button>
                  )}
                </>
              )}
              <button
                type="button"
                onClick={() => onAction('edit')}
                className="inline-flex items-center gap-1 rounded-full border border-outline bg-white px-3.5 py-1.5 text-xs font-semibold text-ink-soft hover:bg-canvas hover:text-ink"
              >
                <Pencil className="h-3 w-3" /> Edit
              </button>
              {loan.isClosed ? (
                <button
                  type="button"
                  onClick={() => onAction('reopen')}
                  className="rounded-full border border-outline bg-white px-3.5 py-1.5 text-xs font-semibold text-positive hover:bg-emerald-50"
                >
                  Reopen
                </button>
              ) : (
                <button
                  type="button"
                  onClick={() => onAction('close')}
                  className="rounded-full border border-red-200 bg-white px-3.5 py-1.5 text-xs font-semibold text-negative hover:bg-red-50"
                >
                  {repaid ? 'Close' : liability ? 'Pay off & close' : 'Settle / write off'}
                </button>
              )}
            </div>
          )}

          {localError && (
            <div className="flex items-start gap-2 rounded-2xl border border-red-200 bg-red-50 px-3.5 py-2.5 text-xs font-medium text-negative">
              <AlertCircle className="mt-0.5 h-4 w-4 shrink-0" />
              <span>{localError}</span>
            </div>
          )}

          {/* Tabs */}
          <div className="flex flex-wrap gap-1.5 border-b border-outline pb-2">
            {(
              [
                ['history', 'History'],
                ['schedule', 'Schedule'],
                ...(hasDisbursements ? ([['disbursements', 'Disbursements']] as const) : []),
                ['rates', 'Rate changes'],
                ...(loan.autoBill !== null ? ([['cardMonths', 'EMI months']] as const) : []),
              ] as const
            ).map(([key, label]) => (
              <button
                key={key}
                type="button"
                onClick={() => setTab(key)}
                className={`rounded-full px-3 py-1 text-xs font-semibold transition ${
                  tab === key
                    ? 'bg-violet-accent text-white'
                    : 'text-ink-soft hover:bg-canvas hover:text-ink'
                }`}
              >
                {label}
              </button>
            ))}
          </div>

          {loading ? (
            <div className="flex items-center justify-center gap-2 py-8 text-xs text-ink-soft">
              <Loader2 className="h-4 w-4 animate-spin" /> Loading details…
            </div>
          ) : tab === 'history' ? (
            history.length === 0 ? (
              <p className="py-6 text-center text-xs text-ink-soft">No transactions recorded yet.</p>
            ) : (
              <div className="divide-y divide-outline/70">
                {history.map((m, idx) => (
                  <div key={idx} className="flex items-start justify-between gap-3 py-3 text-xs">
                    <div>
                      <p className="font-semibold text-ink">{loanMovementLabel(m.kind, loan)}</p>
                      <p className="text-ink-soft">
                        {formatIsoDate(m.date)}
                        {m.otherAccountId ? ` · ${accountNames.get(m.otherAccountId) ?? 'Account'}` : ''}
                      </p>
                      {(m.interestMinor > 0 || m.chargesMinor > 0) && (
                        <p className="mt-0.5 text-[11px] text-ink-soft">
                          Principal {moneyAuto(m.principalMinor, loan.currencyCode)}
                          {m.interestMinor > 0 && ` · Interest ${moneyAuto(m.interestMinor, loan.currencyCode)}`}
                          {m.chargesMinor > 0 && ` · Charges ${moneyAuto(m.chargesMinor, loan.currencyCode)}`}
                        </p>
                      )}
                    </div>
                    <span className="font-bold tabular-nums text-ink">
                      {moneyAuto(m.principalMinor + m.interestMinor + m.chargesMinor, loan.currencyCode)}
                    </span>
                  </div>
                ))}
              </div>
            )
          ) : tab === 'schedule' ? (
            schedule.rows.length === 0 ? (
              <p className="py-6 text-center text-xs text-ink-soft">
                {loan.interestOnly
                  ? 'No payoff schedule while only interest is being paid.'
                  : 'Add an EMI and due date to see the repayment schedule.'}
              </p>
            ) : (
              <div className="space-y-3">
                <div className="flex flex-wrap gap-4 rounded-2xl bg-canvas/70 p-3 text-xs">
                  <div>
                    <span className="text-ink-soft">Payoff: </span>
                    <span className="font-bold text-ink">
                      {schedule.payoffDate ? formatIsoDate(schedule.payoffDate) : '—'}
                    </span>
                  </div>
                  <div>
                    <span className="text-ink-soft">Total interest left: </span>
                    <span className="font-bold text-pink-text">
                      {money0(schedule.totalInterestMinor, loan.currencyCode)}
                    </span>
                  </div>
                </div>
                <div className="max-h-72 overflow-y-auto rounded-2xl border border-outline">
                  <table className="w-full text-left text-xs">
                    <thead className="sticky top-0 bg-canvas text-[11px] font-bold text-ink-soft">
                      <tr>
                        <th className="px-3 py-2">#</th>
                        <th className="px-3 py-2">Date</th>
                        <th className="px-3 py-2 text-right">Principal</th>
                        <th className="px-3 py-2 text-right">Interest</th>
                        <th className="px-3 py-2 text-right">Balance</th>
                      </tr>
                    </thead>
                    <tbody className="divide-y divide-outline/60 tabular-nums">
                      {schedule.rows.slice(0, 120).map((row) => (
                        <tr key={row.number}>
                          <td className="px-3 py-2 text-ink-soft">{row.number}</td>
                          <td className="px-3 py-2 text-ink">{formatIsoDate(row.date)}</td>
                          <td className="px-3 py-2 text-right text-ink">
                            {money0(row.principalMinor, loan.currencyCode)}
                          </td>
                          <td className="px-3 py-2 text-right text-pink-text">
                            {money0(row.interestMinor, loan.currencyCode)}
                          </td>
                          <td className="px-3 py-2 text-right font-semibold text-ink">
                            {money0(row.balanceMinor, loan.currencyCode)}
                          </td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              </div>
            )
          ) : tab === 'disbursements' ? (
            <div className="space-y-3">
              {loan.sanctionedMinor !== null && (
                <div className="rounded-2xl bg-canvas/70 p-3 text-xs">
                  <span className="text-ink-soft">Left to draw: </span>
                  <span className="font-bold text-ink">
                    {money0(loanLeftToDrawMinor(loan), loan.currencyCode)}
                  </span>
                </div>
              )}
              {loan.disbursements.length === 0 ? (
                <p className="py-4 text-center text-xs text-ink-soft">No disbursements recorded.</p>
              ) : (
                <div className="divide-y divide-outline/70">
                  {loan.disbursements.map((d) => (
                    <div key={d.id} className="flex items-center justify-between py-2.5 text-xs">
                      <div>
                        <p className="font-semibold text-ink">{formatIsoDate(d.date)}</p>
                        {d.beforeApp && (
                          <p className="text-[11px] text-ink-soft">Entered with loan</p>
                        )}
                      </div>
                      <div className="flex items-center gap-3">
                        <span className="font-bold tabular-nums text-ink">
                          {money0(d.amountMinor, loan.currencyCode)}
                        </span>
                        {canEdit && !d.beforeApp && !loan.isClosed && (
                          <button
                            type="button"
                            disabled={busy}
                            onClick={() => void handleRemoveDisbursement(d.id)}
                            className="rounded-lg p-1 text-ink-soft hover:bg-red-50 hover:text-negative"
                            title="Remove disbursement"
                          >
                            <Trash2 className="h-3.5 w-3.5" />
                          </button>
                        )}
                      </div>
                    </div>
                  ))}
                </div>
              )}
            </div>
          ) : tab === 'rates' ? (
            rateChanges.length === 0 ? (
              <p className="py-6 text-center text-xs text-ink-soft">No rate changes recorded yet.</p>
            ) : (
              <div className="divide-y divide-outline/70">
                {rateChanges.map((r) => (
                  <div key={r.id} className="py-3 text-xs">
                    <div className="flex items-center justify-between">
                      <span className="font-bold text-ink">
                        {rateBpsLabel(r.old_rate_bps)} → {rateBpsLabel(r.new_rate_bps)}
                      </span>
                      <span className="text-ink-soft">{formatIsoDate(r.effective_date)}</span>
                    </div>
                    <p className="mt-0.5 text-[11px] text-ink-soft">
                      Kept {r.kept === 'emi' ? 'EMI' : 'tenure'}
                      {r.new_emi_minor != null && ` · EMI ${money0(r.new_emi_minor, loan.currencyCode)}`}
                      {r.new_tenure_months != null && ` · ${durationLabel(r.new_tenure_months)}`}
                    </p>
                  </div>
                ))}
              </div>
            )
          ) : (
            <div className="space-y-3">
              {canEdit && (
                <div className="flex items-end gap-2 rounded-2xl bg-canvas/60 p-3">
                  <div className="flex-1">
                    <label className="mb-1 block text-[11px] font-semibold text-ink-soft">
                      GST on interest (%)
                    </label>
                    <input
                      type="text"
                      inputMode="decimal"
                      value={gstInput}
                      onChange={(e) => setGstInput(e.target.value)}
                      className="input-surface text-xs"
                    />
                  </div>
                  <button
                    type="button"
                    disabled={busy}
                    onClick={() => void handleSaveGst()}
                    className="btn-gradient rounded-full px-3.5 py-2 text-xs font-semibold"
                  >
                    Update GST
                  </button>
                </div>
              )}
              {editingMonth && (
                <div className="space-y-2 rounded-2xl border border-violet-200 bg-violet-50/50 p-3">
                  <p className="text-xs font-bold text-ink">
                    Month #{editingMonth.number} ({formatIsoDate(editingMonth.due_date)})
                  </p>
                  <div className="grid grid-cols-3 gap-2">
                    <input
                      type="text"
                      inputMode="decimal"
                      value={mPrincipal}
                      onChange={(e) => setMPrincipal(e.target.value)}
                      placeholder="Principal"
                      className="input-surface text-xs"
                    />
                    <input
                      type="text"
                      inputMode="decimal"
                      value={mInterest}
                      onChange={(e) => setMInterest(e.target.value)}
                      placeholder="Interest"
                      className="input-surface text-xs"
                    />
                    <input
                      type="text"
                      inputMode="decimal"
                      value={mGst}
                      onChange={(e) => setMGst(e.target.value)}
                      placeholder="GST"
                      className="input-surface text-xs"
                    />
                  </div>
                  <div className="flex justify-end gap-2">
                    <button
                      type="button"
                      onClick={() => setEditingMonth(null)}
                      className="rounded-full border border-outline bg-white px-3 py-1 text-xs font-semibold text-ink-soft"
                    >
                      Cancel
                    </button>
                    <button
                      type="button"
                      disabled={busy}
                      onClick={() => void handleSaveCardMonth()}
                      className="btn-gradient rounded-full px-3 py-1 text-xs font-semibold"
                    >
                      Save month
                    </button>
                  </div>
                </div>
              )}
              <div className="divide-y divide-outline/60 rounded-2xl border border-outline">
                {cardMonths.map((m) => (
                  <div key={m.id} className="flex items-center justify-between gap-2 px-3 py-2.5 text-xs">
                    <div>
                      <p className="font-semibold text-ink">
                        #{m.number} · {formatIsoDate(m.due_date)}
                      </p>
                      <p className="text-[11px] text-ink-soft">
                        P {moneyAuto(m.principal_minor, loan.currencyCode)} · I{' '}
                        {moneyAuto(m.interest_minor, loan.currencyCode)} · GST{' '}
                        {moneyAuto(m.gst_minor, loan.currencyCode)}
                      </p>
                    </div>
                    <div className="flex items-center gap-2">
                      {m.before_app ? (
                        <span className="rounded-lg bg-canvas px-2 py-0.5 text-[10px] font-bold text-ink-soft">
                          Earlier
                        </span>
                      ) : m.billed_at ? (
                        <span className="inline-flex items-center gap-1 rounded-lg bg-emerald-100 px-2 py-0.5 text-[10px] font-bold text-emerald-700">
                          <CheckCircle2 className="h-3 w-3" /> Billed
                        </span>
                      ) : (
                        <span className="inline-flex items-center gap-1 rounded-lg bg-amber-100 px-2 py-0.5 text-[10px] font-bold text-amber-800">
                          <CalendarDays className="h-3 w-3" /> Pending
                        </span>
                      )}
                      {canEdit && !m.before_app && m.due_date <= todayIso && (
                        <button
                          type="button"
                          onClick={() => {
                            setEditingMonth(m)
                            setMPrincipal(String(m.principal_minor / 100))
                            setMInterest(String(m.interest_minor / 100))
                            setMGst(String(m.gst_minor / 100))
                          }}
                          className="text-[11px] font-semibold text-violet-accent hover:underline"
                        >
                          {m.billed_at ? 'Edit' : 'Bill'}
                        </button>
                      )}
                    </div>
                  </div>
                ))}
              </div>
            </div>
          )}
        </div>
      </aside>
    </div>
  )
}

export { loanKindLabel }
