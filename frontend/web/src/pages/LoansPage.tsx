import { useQueryClient } from '@tanstack/react-query'
import {
  AlertCircle,
  CheckCircle2,
  CreditCard,
  HandCoins,
  Landmark,
  Loader2,
  Plus,
  Users,
  X,
} from 'lucide-react'
import { useEffect, useMemo, useRef, useState } from 'react'
import { AddLoanDrawer, LoanDetailDrawer, type LoanDetailAction } from '../components/LoanDrawers'
import { useAuth } from '../contexts/AuthContext'
import { useWorkspace, workspaceQueryKeys } from '../contexts/WorkspaceContext'
import { overspendProblem } from '../lib/accountRules'
import type { LoanKind } from '../lib/database.types'
import { addMonthsClampedIso, formatIsoDate, parseIsoDateParts, todayIstIso } from '../lib/dateUtils'
import {
  addLoanDisbursement,
  billDueCardEmis,
  combineLoans,
  describeLoanError,
  durationLabel,
  emiMinorFormula,
  isLoanLiability,
  isLoanRepaid,
  loanDueLabel,
  loanEffectiveEmiMinor,
  loanLeftToDrawMinor,
  loanNextInterestMinor,
  loanOutstandingMinor,
  loanRateLabel,
  loanRemainingSchedule,
  loanRepaidFraction,
  loanSubtitle,
  monthlyInterestMinor,
  parseRateBps,
  payOffLoan,
  prepayLoan,
  previewRateChange,
  rateBpsLabel,
  recordLoanPayment,
  recordLoanRateChange,
  setLoanClosed,
  settleLentLoan,
  splitLoanPayment,
  startFullEmi,
  summariseLoans,
  tenureWhenKeepingEmi,
  updateLoanTerms,
  useWorkspaceLoans,
  type Loan,
} from '../lib/loanRules'
import { formatMoney } from '../lib/moneyFormat'
import { minorToInputText, parsePositiveMinor } from '../lib/recurringRules'
import { useWorkspaceAccounts } from '../lib/workspaceData'

function money0(minor: number, currency: string): string {
  return formatMoney(minor, currency, { decimalDigits: 0 })
}

function parseNonNegativeMinor(raw: string): number | null {
  const cleaned = raw.replace(/,/g, '').trim()
  if (!cleaned) return 0
  const val = Number(cleaned)
  if (!Number.isFinite(val) || val < 0 || val > 1e13) return null
  return Math.round(val * 100)
}

export function LoansPage() {
  const { user } = useAuth()
  const { activeWorkspace, memberRole } = useWorkspace()
  const queryClient = useQueryClient()
  const workspaceId = activeWorkspace?.id
  const canEdit = Boolean(memberRole && memberRole !== 'viewer')
  const todayIso = todayIstIso()

  const accountsQuery = useWorkspaceAccounts(workspaceId)
  const accounts = accountsQuery.data ?? []
  const loansQuery = useWorkspaceLoans(workspaceId)

  const loans = useMemo(
    () =>
      combineLoans(
        accounts,
        loansQuery.data?.details ?? [],
        loansQuery.data?.disbursements ?? [],
        loansQuery.data?.rateEvents ?? [],
      ),
    [accounts, loansQuery.data],
  )

  const [currencyFilter, setCurrencyFilter] = useState<string>('')
  const [showClosed, setShowClosed] = useState(false)
  const [addOpen, setAddOpen] = useState(false)
  const [addDefaultKind, setAddDefaultKind] = useState<LoanKind>('bank_loan')
  const [selectedLoanId, setSelectedLoanId] = useState<string | null>(null)
  const [activeModal, setActiveModal] = useState<LoanDetailAction | null>(null)
  const [busy, setBusy] = useState(false)
  const [banner, setBanner] = useState<{ kind: 'success' | 'error'; text: string } | null>(null)
  const [modalError, setModalError] = useState<string | null>(null)

  // Modal fields
  const [mDate, setMDate] = useState(todayIso)
  const [mAccountId, setMAccountId] = useState('')
  const [mAmount, setMAmount] = useState('')
  const [mInterest, setMInterest] = useState('')
  const [mInterestTouched, setMInterestTouched] = useState(false)
  const [mCharges, setMCharges] = useState('')
  const [mAdvanceDue, setMAdvanceDue] = useState(true)
  const [mNewEmi, setMNewEmi] = useState('')
  const [mNewEmiTouched, setMNewEmiTouched] = useState(false)
  const [mWriteOff, setMWriteOff] = useState(false)
  const [mRateText, setMRateText] = useState('')
  const [mKeepEmi, setMKeepEmi] = useState(true)
  const [mMonths, setMMonths] = useState('')
  const [mCounterparty, setMCounterparty] = useState('')
  const [mNotes, setMNotes] = useState('')
  const [mSanctioned, setMSanctioned] = useState('')
  const [mDaily, setMDaily] = useState(false)
  const [mInterestOnly, setMInterestOnly] = useState(false)
  const [mNextDue, setMNextDue] = useState('')

  const billedForRef = useRef<string | null>(null)
  useEffect(() => {
    if (!workspaceId || !canEdit || billedForRef.current === workspaceId) return
    billedForRef.current = workspaceId
    void (async () => {
      const billed = await billDueCardEmis(workspaceId)
      if (billed > 0) {
        setBanner({
          kind: 'success',
          text: `Billed ${billed} due credit card EMI instalment${billed === 1 ? '' : 's'}.`,
        })
        await Promise.all([
          queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.loans(workspaceId) }),
          queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.accounts(workspaceId) }),
          queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.transactions(workspaceId) }),
          queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.dashboard(workspaceId) }),
        ])
      }
    })()
  }, [workspaceId, canEdit, queryClient])

  const selectedLoan = useMemo(
    () => (selectedLoanId ? loans.find((l) => l.accountId === selectedLoanId) ?? null : null),
    [loans, selectedLoanId],
  )

  const currencies = useMemo(() => {
    const set = new Set(loans.map((l) => l.currencyCode))
    return Array.from(set).sort()
  }, [loans])

  const activeCurrency = currencies.includes(currencyFilter)
    ? currencyFilter
    : currencies[0] ?? activeWorkspace?.base_currency ?? 'INR'

  const inCurrency = useMemo(
    () => loans.filter((l) => l.currencyCode === activeCurrency),
    [loans, activeCurrency],
  )
  const activeLoans = useMemo(
    () => inCurrency.filter((l) => !l.isClosed && !isLoanRepaid(l)),
    [inCurrency],
  )
  const closedLoans = useMemo(
    () => inCurrency.filter((l) => l.isClosed || isLoanRepaid(l)),
    [inCurrency],
  )
  const totals = useMemo(() => summariseLoans(activeLoans), [activeLoans])

  const sortByDue = (a: Loan, b: Loan) => {
    if (!a.nextDueDate && !b.nextDueDate) return a.name.localeCompare(b.name)
    if (!a.nextDueDate) return 1
    if (!b.nextDueDate) return -1
    return a.nextDueDate.localeCompare(b.nextDueDate)
  }

  const bankLoans = activeLoans.filter((l) => l.kind === 'bank_loan').sort(sortByDue)
  const cardEmis = activeLoans.filter((l) => l.kind === 'card_emi').sort(sortByDue)
  const borrowed = activeLoans.filter((l) => l.kind === 'borrowed').sort(sortByDue)
  const lent = activeLoans.filter((l) => l.kind === 'lent').sort(sortByDue)

  const invalidateAll = async () => {
    if (!workspaceId) return
    await Promise.all([
      queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.loans(workspaceId) }),
      queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.accounts(workspaceId) }),
      queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.transactions(workspaceId) }),
      queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.dashboard(workspaceId) }),
    ])
  }

  const openActionModal = (action: LoanDetailAction) => {
    if (!selectedLoan) return
    setModalError(null)
    setMDate(todayIso)
    const eligible =
      selectedLoan.kind === 'card_emi'
        ? accounts.filter((a) => a.account_type === 'credit_card')
        : accounts.filter((a) => ['bank', 'cash', 'wallet'].includes(a.account_type))
    const preferred = selectedLoan.payFromAccountId
    setMAccountId(
      preferred && eligible.some((a) => a.id === preferred)
        ? preferred
        : eligible[0]?.id ?? '',
    )
    setMCharges('')
    setMNewEmi('')
    setMNewEmiTouched(false)
    setMInterestTouched(false)
    setMAdvanceDue(true)
    setMWriteOff(false)

    if (action === 'reopen') {
      void (async () => {
        setBusy(true)
        try {
          await setLoanClosed(selectedLoan.accountId, false)
          await invalidateAll()
          setBanner({ kind: 'success', text: 'Reopened.' })
        } catch (err) {
          setBanner({ kind: 'error', text: describeLoanError(err) })
        } finally {
          setBusy(false)
        }
      })()
      return
    }

    if (action === 'close' && loanOutstandingMinor(selectedLoan) <= 0) {
      void (async () => {
        setBusy(true)
        try {
          await setLoanClosed(selectedLoan.accountId, true)
          await invalidateAll()
          setBanner({ kind: 'success', text: 'Closed: nothing was left to pay.' })
        } catch (err) {
          setBanner({ kind: 'error', text: describeLoanError(err) })
        } finally {
          setBusy(false)
        }
      })()
      return
    }

    if (action === 'pay') {
      const emi = loanEffectiveEmiMinor(selectedLoan)
      const outstanding = loanOutstandingMinor(selectedLoan)
      const suggested = emi ?? (selectedLoan.annualRateBps > 0 ? loanNextInterestMinor(selectedLoan) : outstanding)
      setMAmount(suggested > 0 ? minorToInputText(suggested) : '')
      const split = splitLoanPayment({
        paymentMinor: suggested,
        outstandingMinor: outstanding,
        annualRateBps: selectedLoan.annualRateBps,
        monthInterestMinor: selectedLoan.dailyInterest ? loanNextInterestMinor(selectedLoan) : null,
      })
      setMInterest(split.interestMinor > 0 ? minorToInputText(split.interestMinor) : '')
    } else if (action === 'close') {
      setMAmount(minorToInputText(loanOutstandingMinor(selectedLoan)))
      setMInterest('')
    } else if (action === 'extra') {
      setMAmount('')
    } else if (action === 'disburse') {
      setMAmount('')
      setMAccountId('')
    } else if (action === 'rate') {
      setMRateText(selectedLoan.annualRateBps > 0 ? String(selectedLoan.annualRateBps / 100) : '')
      setMKeepEmi(true)
    } else if (action === 'fullEmi') {
      const m = selectedLoan.tenureMonths ?? 240
      setMMonths(String(m))
      const sug = emiMinorFormula(loanOutstandingMinor(selectedLoan), selectedLoan.annualRateBps, m)
      setMNewEmi(sug > 0 ? minorToInputText(sug) : '')
      setMNextDue(selectedLoan.nextDueDate ?? addMonthsClampedIso(todayIso, 1))
    } else if (action === 'edit') {
      setMRateText(selectedLoan.annualRateBps > 0 ? String(selectedLoan.annualRateBps / 100) : '0')
      setMMonths(selectedLoan.tenureMonths ? String(selectedLoan.tenureMonths) : '')
      setMNewEmi(selectedLoan.plannedEmiMinor ? minorToInputText(selectedLoan.plannedEmiMinor) : '')
      setMNextDue(selectedLoan.nextDueDate ?? '')
      setMCounterparty(selectedLoan.counterparty ?? '')
      setMNotes(selectedLoan.notes ?? '')
      setMSanctioned(selectedLoan.sanctionedMinor ? minorToInputText(selectedLoan.sanctionedMinor) : '')
      setMDaily(selectedLoan.dailyInterest)
      setMInterestOnly(selectedLoan.interestOnly)
    }

    setActiveModal(action)
  }

  const ratePreview = useMemo(() => {
    if (activeModal !== 'rate' || !selectedLoan) return null
    const bps = parseRateBps(mRateText)
    if (bps === null) return null
    return previewRateChange(selectedLoan, bps, todayIso)
  }, [activeModal, selectedLoan, mRateText, todayIso])

  const submitModal = async () => {
    if (!selectedLoan || !user || !activeModal) return
    const loan = selectedLoan
    const liability = isLoanLiability(loan.kind)
    const outstanding = loanOutstandingMinor(loan)
    setModalError(null)
    setBusy(true)

    try {
      if (activeModal === 'pay') {
        const total = parsePositiveMinor(mAmount)
        const interest = parseNonNegativeMinor(mInterest)
        const fee = parseNonNegativeMinor(mCharges)
        if (!total) throw new Error('Enter the amount paid.')
        if (interest === null || interest > total) {
          throw new Error('The interest part cannot be more than the amount.')
        }
        if (fee === null) throw new Error('Enter the late fee as an amount, or leave it blank.')
        if (total - interest > outstanding) {
          throw new Error(`That is more than what is outstanding (${money0(outstanding, loan.currencyCode)}).`)
        }
        if (!mAccountId) throw new Error('Choose an account.')
        if (liability) {
          const from = accounts.find((a) => a.id === mAccountId)
          if (from) {
            const problem = overspendProblem(from, total + fee)
            if (problem) throw new Error(problem)
          }
        }
        const nextDue =
          mAdvanceDue && loan.nextDueDate && loan.plannedEmiMinor
            ? addMonthsClampedIso(loan.nextDueDate, 1, parseIsoDateParts(loan.nextDueDate).day)
            : null
        await recordLoanPayment({
          loan,
          createdBy: user.id,
          otherAccountId: mAccountId,
          date: mDate,
          principalMinor: total - interest,
          interestMinor: interest + fee,
          newNextDue: nextDue,
        })
        await invalidateAll()
        setBanner({ kind: 'success', text: liability ? 'Payment recorded.' : 'Repayment recorded.' })
        setActiveModal(null)
      } else if (activeModal === 'extra') {
        const extra = parsePositiveMinor(mAmount)
        const charges = parseNonNegativeMinor(mCharges)
        const newEmi = mNewEmi.trim() ? parsePositiveMinor(mNewEmi) : null
        if (!extra) throw new Error('Enter the extra amount paid.')
        if (extra > outstanding) {
          throw new Error(`That is more than what is outstanding (${money0(outstanding, loan.currencyCode)}).`)
        }
        if (charges === null) throw new Error('Enter charges as an amount, or leave blank.')
        if (!mAccountId) throw new Error('Choose an account.')
        const from = accounts.find((a) => a.id === mAccountId)
        if (from) {
          const problem = overspendProblem(from, extra + charges)
          if (problem) throw new Error(problem)
        }
        await prepayLoan({
          loan,
          createdBy: user.id,
          fromAccountId: mAccountId,
          date: mDate,
          amountMinor: extra,
          chargesMinor: charges,
          newEmiMinor: newEmi,
        })
        await invalidateAll()
        setBanner({
          kind: 'success',
          text: newEmi
            ? `Extra payment saved. The EMI is now ${money0(newEmi, loan.currencyCode)}.`
            : 'Extra payment saved. The EMI stays; the loan ends sooner.',
        })
        setActiveModal(null)
      } else if (activeModal === 'disburse') {
        const amt = parsePositiveMinor(mAmount)
        if (!amt) throw new Error('Enter the amount the bank disbursed.')
        if (loan.sanctionedMinor !== null && amt > loanLeftToDrawMinor(loan)) {
          throw new Error(
            `Only ${money0(loanLeftToDrawMinor(loan), loan.currencyCode)} of the sanctioned amount is left.`,
          )
        }
        const hasEmi = !loan.interestOnly && loan.plannedEmiMinor !== null
        const emiParsed = hasEmi && mNewEmi.trim() ? parsePositiveMinor(mNewEmi) : null
        if (hasEmi && mNewEmi.trim() && !emiParsed) throw new Error('Enter the EMI as an amount.')
        if (
          hasEmi &&
          (emiParsed ?? loan.plannedEmiMinor!) <=
            monthlyInterestMinor(outstanding + amt, loan.annualRateBps)
        ) {
          throw new Error('That EMI is not enough to cover the monthly interest.')
        }
        await addLoanDisbursement({
          accountId: loan.accountId,
          paidOn: mDate,
          amountMinor: amt,
          intoAccountId: mAccountId || null,
          newEmiMinor: emiParsed === loan.plannedEmiMinor ? null : emiParsed,
        })
        await invalidateAll()
        setBanner({
          kind: 'success',
          text: 'Disbursement added. Interest now counts on the new amount.',
        })
        setActiveModal(null)
      } else if (activeModal === 'fullEmi') {
        const emi = parsePositiveMinor(mNewEmi)
        const months = Number.parseInt(mMonths.trim(), 10)
        if (!emi) throw new Error('Enter the full EMI amount.')
        if (!Number.isFinite(months) || months < 1 || months > 600) {
          throw new Error('Months must be between 1 and 600.')
        }
        if (!mNextDue) throw new Error('Choose the first EMI due date.')
        await startFullEmi({
          accountId: loan.accountId,
          emiMinor: emi,
          months,
          firstDue: mNextDue,
        })
        await invalidateAll()
        setBanner({
          kind: 'success',
          text: `The full EMI is ${money0(emi, loan.currencyCode)} from ${formatIsoDate(mNextDue)}.`,
        })
        setActiveModal(null)
      } else if (activeModal === 'rate') {
        const bps = parseRateBps(mRateText)
        if (bps === null) throw new Error('Enter a valid interest rate from 0 to 100.')
        let newEmi: number | null = null
        let newTenure: number | null = null
        if (!loan.interestOnly && ratePreview) {
          if (mKeepEmi) {
            if (!ratePreview.keepEmi.possible) {
              throw new Error(ratePreview.keepEmi.problem ?? 'Keeping EMI is not possible.')
            }
            newTenure = tenureWhenKeepingEmi(ratePreview, loan)
          } else {
            if (!ratePreview.keepTenure.possible) {
              throw new Error(ratePreview.keepTenure.problem ?? 'Keeping tenure is not possible.')
            }
            newEmi = ratePreview.keepTenure.emiMinor
          }
        }
        await recordLoanRateChange({
          accountId: loan.accountId,
          effectiveDate: mDate,
          newRateBps: bps,
          kept: mKeepEmi ? 'emi' : 'tenure',
          newEmiMinor: newEmi,
          newTenureMonths: newTenure,
        })
        await invalidateAll()
        setBanner({
          kind: 'success',
          text: loan.interestOnly
            ? 'New rate saved.'
            : mKeepEmi
              ? 'New rate saved. The EMI stays the same.'
              : `New rate saved. The EMI is now ${money0(newEmi ?? 0, loan.currencyCode)}.`,
        })
        setActiveModal(null)
      } else if (activeModal === 'close') {
        if (liability) {
          const amt = parseNonNegativeMinor(mAmount)
          const intr = parseNonNegativeMinor(mInterest)
          const chg = parseNonNegativeMinor(mCharges)
          if (amt === null || intr === null || chg === null) {
            throw new Error('Enter valid amounts.')
          }
          if (!mAccountId) throw new Error('Choose an account.')
          const from = accounts.find((a) => a.id === mAccountId)
          if (from) {
            const problem = overspendProblem(from, amt + intr + chg)
            if (problem) throw new Error(problem)
          }
          await payOffLoan({
            loan,
            createdBy: user.id,
            fromAccountId: mAccountId,
            date: mDate,
            amountMinor: amt,
            interestMinor: intr,
            chargesMinor: chg,
          })
          await invalidateAll()
          setBanner({ kind: 'success', text: 'Paid off and closed.' })
          setActiveModal(null)
        } else {
          if (!mWriteOff && !mAccountId) throw new Error('Choose the account it came back into.')
          await settleLentLoan({
            loan,
            createdBy: user.id,
            date: mDate,
            intoAccountId: mWriteOff ? null : mAccountId,
            writeOff: mWriteOff,
          })
          await invalidateAll()
          setBanner({
            kind: 'success',
            text: mWriteOff ? 'Written off and closed.' : 'Settled.',
          })
          setActiveModal(null)
        }
      } else if (activeModal === 'edit') {
        const bps = parseRateBps(mRateText)
        if (bps === null) throw new Error('Enter a rate from 0 to 100.')
        const months = mMonths.trim() ? Number.parseInt(mMonths.trim(), 10) : null
        if (months !== null && (!Number.isFinite(months) || months < 1 || months > 600)) {
          throw new Error('Months must be between 1 and 600.')
        }
        const emi = mNewEmi.trim() ? parsePositiveMinor(mNewEmi) : null
        if (mNewEmi.trim() && !emi) throw new Error('Enter a valid EMI amount.')
        const sanctioned = mSanctioned.trim() ? parsePositiveMinor(mSanctioned) : null
        if (sanctioned !== null && sanctioned < loan.principalMinor) {
          throw new Error('The sanctioned amount cannot be less than what is disbursed.')
        }
        await updateLoanTerms({
          accountId: loan.accountId,
          annualRateBps: bps,
          tenureMonths: months,
          emiMinor: emi,
          nextDueDate: mNextDue.trim() || null,
          counterparty: mCounterparty.trim() || null,
          notes: mNotes.trim() || null,
          parts:
            loan.kind === 'bank_loan' &&
            (sanctioned !== null || loan.sanctionedMinor !== null || mDaily || mInterestOnly)
              ? {
                  sanctionedMinor: sanctioned,
                  dailyInterest: mDaily,
                  interestOnly: mInterestOnly,
                }
              : null,
        })
        await invalidateAll()
        setBanner({ kind: 'success', text: 'Saved.' })
        setActiveModal(null)
      }
    } catch (err) {
      setModalError(describeLoanError(err))
    } finally {
      setBusy(false)
    }
  }

  const renderLoanCard = (loan: Loan) => {
    const liability = isLoanLiability(loan.kind)
    const outstanding = loanOutstandingMinor(loan)
    const emi = loanEffectiveEmiMinor(loan)
    const fraction = loanRepaidFraction(loan)
    const dueText = loanDueLabel(loan, todayIso)
    const schedule = loanRemainingSchedule(loan, todayIso)
    const isOverdue = dueText?.startsWith('Overdue')

    return (
      <button
        key={loan.accountId}
        type="button"
        onClick={() => setSelectedLoanId(loan.accountId)}
        className="card-surface w-full p-5 text-left transition hover:-translate-y-0.5 hover:border-violet-200"
      >
        <div className="flex items-start justify-between gap-3">
          <div className="flex min-w-0 items-center gap-3">
            <div
              className={`flex h-10 w-10 shrink-0 items-center justify-center rounded-2xl ${
                loan.kind === 'lent'
                  ? 'bg-emerald-100 text-emerald-700'
                  : loan.kind === 'card_emi'
                    ? 'bg-pink-100 text-pink-700'
                    : loan.kind === 'borrowed'
                      ? 'bg-amber-100 text-amber-700'
                      : 'bg-violet-100 text-violet-accent'
              }`}
            >
              {loan.kind === 'lent' ? (
                <HandCoins className="h-5 w-5" />
              ) : loan.kind === 'card_emi' ? (
                <CreditCard className="h-5 w-5" />
              ) : loan.kind === 'borrowed' ? (
                <Users className="h-5 w-5" />
              ) : (
                <Landmark className="h-5 w-5" />
              )}
            </div>
            <div className="min-w-0">
              <p className="truncate text-sm font-bold text-ink">{loan.name}</p>
              <p className="truncate text-xs text-ink-soft">{loanSubtitle(loan)}</p>
            </div>
          </div>
          <div className="shrink-0 text-right">
            <p
              className={`text-base font-extrabold tabular-nums ${
                liability ? 'text-ink' : 'text-positive'
              }`}
            >
              {money0(outstanding, loan.currencyCode)}
            </p>
            <p className="text-[11px] font-medium text-ink-soft">
              {loanRateLabel(loan.annualRateBps)}
            </p>
          </div>
        </div>

        <div className="mt-3 h-1.5 w-full overflow-hidden rounded-full bg-outline/80">
          <div
            className="gradient-primary h-full rounded-full"
            style={{ width: `${Math.round(fraction * 100)}%` }}
          />
        </div>

        <div className="mt-2.5 flex flex-wrap items-center justify-between gap-2 text-xs">
          <div className="flex flex-wrap items-center gap-2 text-ink-soft">
            {emi && (
              <span className="font-semibold text-ink">
                {money0(emi, loan.currencyCode)}/mo{loan.interestOnly ? ' (interest)' : ''}
              </span>
            )}
            {schedule.paysOff && schedule.months > 0 && (
              <span>{durationLabel(schedule.months)} left</span>
            )}
            {loan.sanctionedMinor !== null && loanLeftToDrawMinor(loan) > 0 && (
              <span className="rounded-lg bg-sky-100 px-2 py-0.5 text-[10px] font-bold text-sky-800">
                {money0(loanLeftToDrawMinor(loan), loan.currencyCode)} undrawn
              </span>
            )}
          </div>
          {dueText && (
            <span
              className={`rounded-lg px-2 py-0.5 text-[11px] font-bold ${
                isOverdue ? 'bg-red-100 text-negative' : 'bg-amber-100 text-amber-800'
              }`}
            >
              {dueText}
            </span>
          )}
          {loan.isClosed && (
            <span className="rounded-lg bg-canvas px-2 py-0.5 text-[11px] font-bold text-ink-soft">
              Closed
            </span>
          )}
        </div>
      </button>
    )
  }

  const eligibleModalAccounts = selectedLoan
    ? selectedLoan.kind === 'card_emi'
      ? accounts.filter((a) => a.account_type === 'credit_card')
      : accounts.filter((a) => ['bank', 'cash', 'wallet'].includes(a.account_type))
    : []

  return (
    <div className="space-y-6">
      <div className="flex flex-wrap items-end justify-between gap-4">
        <div>
          <h1 className="text-2xl font-bold tracking-tight text-ink">Loans & EMIs</h1>
          <p className="mt-1 text-sm text-ink-soft">What you owe and what is owed to you.</p>
        </div>
        {canEdit && (
          <div className="flex flex-wrap gap-2">
            <button
              type="button"
              onClick={() => {
                setAddDefaultKind('lent')
                setAddOpen(true)
              }}
              className="rounded-full border border-outline bg-white px-3.5 py-2 text-xs font-semibold text-ink hover:bg-canvas"
            >
              Record lent
            </button>
            <button
              type="button"
              onClick={() => {
                setAddDefaultKind('bank_loan')
                setAddOpen(true)
              }}
              className="btn-gradient inline-flex items-center gap-1.5 rounded-full px-4 py-2 text-sm font-semibold"
            >
              <Plus className="h-4 w-4" />
              Add loan
            </button>
          </div>
        )}
      </div>

      {banner && (
        <div
          className={`flex items-center justify-between gap-3 rounded-2xl border px-4 py-3 text-sm font-medium ${
            banner.kind === 'success'
              ? 'border-emerald-200 bg-emerald-50 text-emerald-800'
              : 'border-red-200 bg-red-50 text-negative'
          }`}
        >
          <div className="flex items-center gap-2">
            {banner.kind === 'success' ? (
              <CheckCircle2 className="h-4 w-4 shrink-0" />
            ) : (
              <AlertCircle className="h-4 w-4 shrink-0" />
            )}
            <span>{banner.text}</span>
          </div>
          <button
            type="button"
            onClick={() => setBanner(null)}
            className="rounded-lg p-1 hover:bg-black/5"
          >
            <X className="h-4 w-4" />
          </button>
        </div>
      )}

      {currencies.length > 1 && (
        <div className="flex items-center gap-2">
          {currencies.map((c) => (
            <button
              key={c}
              type="button"
              onClick={() => setCurrencyFilter(c)}
              className={`rounded-full px-3 py-1 text-xs font-semibold ${
                activeCurrency === c
                  ? 'bg-violet-accent text-white'
                  : 'border border-outline bg-white text-ink-soft hover:text-ink'
              }`}
            >
              {c}
            </button>
          ))}
        </div>
      )}

      {loansQuery.isLoading ? (
        <div className="card-surface flex items-center justify-center gap-2 p-10 text-sm text-ink-soft">
          <Loader2 className="h-4 w-4 animate-spin" /> Loading loans…
        </div>
      ) : loansQuery.isError ? (
        <div className="card-surface p-6 text-center">
          <AlertCircle className="mx-auto h-8 w-8 text-negative" />
          <p className="mt-2 text-sm text-ink">{describeLoanError(loansQuery.error)}</p>
          <button
            type="button"
            onClick={() => void loansQuery.refetch()}
            className="btn-gradient mt-4 rounded-full px-4 py-2 text-sm font-semibold"
          >
            Try again
          </button>
        </div>
      ) : (
        <>
          <div className="grid gap-4 sm:grid-cols-3">
            <div className="card-surface p-5">
              <p className="text-xs font-semibold text-ink-soft">You owe</p>
              <p className="mt-1.5 text-2xl font-bold tabular-nums text-pink-text">
                {money0(totals.owedMinor, activeCurrency)}
              </p>
            </div>
            <div className="card-surface p-5">
              <p className="text-xs font-semibold text-ink-soft">Owed to you</p>
              <p className="mt-1.5 text-2xl font-bold tabular-nums text-positive">
                {money0(totals.lentMinor, activeCurrency)}
              </p>
            </div>
            <div className="card-surface p-5">
              <p className="text-xs font-semibold text-ink-soft">Monthly EMIs</p>
              <p className="mt-1.5 text-2xl font-bold tabular-nums text-ink">
                {money0(totals.monthlyEmiMinor, activeCurrency)}
              </p>
            </div>
          </div>

          {loans.length === 0 ? (
            <div className="card-surface p-8 text-center text-sm text-ink-soft">
              {canEdit
                ? 'No loans or receivables yet. Click "Add loan" to track EMIs, disbursements, borrowing, or money lent.'
                : 'No loans or receivables yet.'}
            </div>
          ) : (
            <div className="space-y-6">
              {bankLoans.length > 0 && (
                <section className="space-y-3">
                  <h2 className="px-1 text-xs font-extrabold tracking-[0.08em] text-ink-soft uppercase">
                    Bank &amp; Finance Loans ({bankLoans.length})
                  </h2>
                  <div className="grid gap-4 md:grid-cols-2 xl:grid-cols-3">
                    {bankLoans.map(renderLoanCard)}
                  </div>
                </section>
              )}
              {cardEmis.length > 0 && (
                <section className="space-y-3">
                  <h2 className="px-1 text-xs font-extrabold tracking-[0.08em] text-ink-soft uppercase">
                    Credit Card EMIs ({cardEmis.length})
                  </h2>
                  <div className="grid gap-4 md:grid-cols-2 xl:grid-cols-3">
                    {cardEmis.map(renderLoanCard)}
                  </div>
                </section>
              )}
              {borrowed.length > 0 && (
                <section className="space-y-3">
                  <h2 className="px-1 text-xs font-extrabold tracking-[0.08em] text-ink-soft uppercase">
                    Borrowed from people ({borrowed.length})
                  </h2>
                  <div className="grid gap-4 md:grid-cols-2 xl:grid-cols-3">
                    {borrowed.map(renderLoanCard)}
                  </div>
                </section>
              )}
              {lent.length > 0 && (
                <section className="space-y-3">
                  <h2 className="px-1 text-xs font-extrabold tracking-[0.08em] text-ink-soft uppercase">
                    Lent / Receivables ({lent.length})
                  </h2>
                  <div className="grid gap-4 md:grid-cols-2 xl:grid-cols-3">
                    {lent.map(renderLoanCard)}
                  </div>
                </section>
              )}

              {closedLoans.length > 0 && (
                <section className="space-y-3">
                  <button
                    type="button"
                    onClick={() => setShowClosed((v) => !v)}
                    className="px-1 text-xs font-bold text-violet-accent hover:underline"
                  >
                    {showClosed ? 'Hide' : 'Show'} closed or repaid ({closedLoans.length})
                  </button>
                  {showClosed && (
                    <div className="grid gap-4 md:grid-cols-2 xl:grid-cols-3">
                      {closedLoans.map(renderLoanCard)}
                    </div>
                  )}
                </section>
              )}
            </div>
          )}
        </>
      )}

      <AddLoanDrawer
        open={addOpen}
        onClose={() => setAddOpen(false)}
        accounts={accounts}
        defaultKind={addDefaultKind}
        onCreated={(msg) => setBanner({ kind: 'success', text: msg })}
      />

      <LoanDetailDrawer
        loan={selectedLoan}
        accounts={accounts}
        canEdit={canEdit}
        onClose={() => setSelectedLoanId(null)}
        onAction={openActionModal}
        onChanged={async (msg) => {
          await invalidateAll()
          setBanner({ kind: 'success', text: msg })
        }}
      />

      {/* Action modal */}
      {activeModal && selectedLoan && (
        <div className="fixed inset-0 z-[60] flex items-center justify-center p-4">
          <button
            type="button"
            aria-label="Close modal"
            onClick={() => !busy && setActiveModal(null)}
            className="fixed inset-0 bg-ink/35 backdrop-blur-[2px]"
          />
          <div className="relative z-10 max-h-[88vh] w-full max-w-md overflow-y-auto rounded-3xl border border-outline bg-white p-6 shadow-2xl">
            <h3 className="text-lg font-bold text-ink">
              {activeModal === 'pay' && (isLoanLiability(selectedLoan.kind) ? 'Record payment' : 'Record repayment')}
              {activeModal === 'extra' && 'Pay extra off loan'}
              {activeModal === 'disburse' && 'Add disbursement'}
              {activeModal === 'fullEmi' && 'Start full EMI'}
              {activeModal === 'rate' && 'Change interest rate'}
              {activeModal === 'close' && (isLoanLiability(selectedLoan.kind) ? 'Pay off & close' : 'Settle receivable')}
              {activeModal === 'edit' && 'Edit loan terms'}
            </h3>
            <p className="mt-0.5 text-xs text-ink-soft">{selectedLoan.name}</p>

            <div className="mt-4 space-y-3.5 text-xs">
              {(activeModal === 'pay' || activeModal === 'extra' || activeModal === 'disburse' || activeModal === 'close' || activeModal === 'rate') && (
                <div>
                  <label className="mb-1 block font-semibold text-ink-soft">
                    {activeModal === 'rate' ? 'Effective date' : 'Date'}
                  </label>
                  <input
                    type="date"
                    value={mDate}
                    onChange={(e) => setMDate(e.target.value)}
                    className="input-surface text-xs"
                  />
                </div>
              )}

              {activeModal === 'pay' && (
                <>
                  <div>
                    <label className="mb-1 block font-semibold text-ink-soft">
                      Total amount ({selectedLoan.currencyCode})
                    </label>
                    <input
                      type="text"
                      inputMode="decimal"
                      value={mAmount}
                      onChange={(e) => {
                        const val = e.target.value
                        setMAmount(val)
                        if (!mInterestTouched) {
                          const p = parsePositiveMinor(val)
                          if (p) {
                            const s = splitLoanPayment({
                              paymentMinor: p,
                              outstandingMinor: loanOutstandingMinor(selectedLoan),
                              annualRateBps: selectedLoan.annualRateBps,
                              monthInterestMinor: selectedLoan.dailyInterest
                                ? loanNextInterestMinor(selectedLoan)
                                : null,
                            })
                            setMInterest(s.interestMinor > 0 ? minorToInputText(s.interestMinor) : '')
                          }
                        }
                      }}
                      className="input-surface text-sm font-bold"
                    />
                  </div>
                  <div className="grid grid-cols-2 gap-3">
                    <div>
                      <label className="mb-1 block font-semibold text-ink-soft">Interest part</label>
                      <input
                        type="text"
                        inputMode="decimal"
                        value={mInterest}
                        onChange={(e) => {
                          setMInterestTouched(true)
                          setMInterest(e.target.value)
                        }}
                        placeholder="0"
                        className="input-surface text-xs"
                      />
                    </div>
                    <div>
                      <label className="mb-1 block font-semibold text-ink-soft">Late fee (optional)</label>
                      <input
                        type="text"
                        inputMode="decimal"
                        value={mCharges}
                        onChange={(e) => setMCharges(e.target.value)}
                        placeholder="0"
                        className="input-surface text-xs"
                      />
                    </div>
                  </div>
                  <div>
                    <label className="mb-1 block font-semibold text-ink-soft">Account</label>
                    <select
                      value={mAccountId}
                      onChange={(e) => setMAccountId(e.target.value)}
                      className="input-surface text-xs"
                    >
                      {eligibleModalAccounts.map((a) => (
                        <option key={a.id} value={a.id}>
                          {a.name} ({money0(a.current_balance_minor, a.currency_code)})
                        </option>
                      ))}
                    </select>
                  </div>
                  {selectedLoan.nextDueDate && selectedLoan.plannedEmiMinor && (
                    <label className="flex items-center gap-2 font-medium text-ink">
                      <input
                        type="checkbox"
                        checked={mAdvanceDue}
                        onChange={(e) => setMAdvanceDue(e.target.checked)}
                        className="h-4 w-4 accent-violet-accent"
                      />
                      Move next due date forward by 1 month
                    </label>
                  )}
                </>
              )}

              {activeModal === 'extra' && (
                <>
                  <div>
                    <label className="mb-1 block font-semibold text-ink-soft">
                      Extra principal ({selectedLoan.currencyCode})
                    </label>
                    <input
                      type="text"
                      inputMode="decimal"
                      value={mAmount}
                      onChange={(e) => setMAmount(e.target.value)}
                      className="input-surface text-sm font-bold"
                    />
                  </div>
                  <div className="grid grid-cols-2 gap-3">
                    <div>
                      <label className="mb-1 block font-semibold text-ink-soft">Charges (optional)</label>
                      <input
                        type="text"
                        inputMode="decimal"
                        value={mCharges}
                        onChange={(e) => setMCharges(e.target.value)}
                        placeholder="0"
                        className="input-surface text-xs"
                      />
                    </div>
                    <div>
                      <label className="mb-1 block font-semibold text-ink-soft">New EMI (optional)</label>
                      <input
                        type="text"
                        inputMode="decimal"
                        value={mNewEmi}
                        onChange={(e) => setMNewEmi(e.target.value)}
                        placeholder="Keep current"
                        className="input-surface text-xs"
                      />
                    </div>
                  </div>
                  <div>
                    <label className="mb-1 block font-semibold text-ink-soft">From account</label>
                    <select
                      value={mAccountId}
                      onChange={(e) => setMAccountId(e.target.value)}
                      className="input-surface text-xs"
                    >
                      {eligibleModalAccounts.map((a) => (
                        <option key={a.id} value={a.id}>
                          {a.name} ({money0(a.current_balance_minor, a.currency_code)})
                        </option>
                      ))}
                    </select>
                  </div>
                </>
              )}

              {activeModal === 'disburse' && (
                <>
                  <div>
                    <label className="mb-1 block font-semibold text-ink-soft">
                      Amount disbursed ({selectedLoan.currencyCode})
                    </label>
                    <input
                      type="text"
                      inputMode="decimal"
                      value={mAmount}
                      onChange={(e) => {
                        const val = e.target.value
                        setMAmount(val)
                        if (!selectedLoan.interestOnly && selectedLoan.plannedEmiMinor && !mNewEmiTouched) {
                          const amt = parsePositiveMinor(val)
                          const sched = loanRemainingSchedule(selectedLoan, todayIso)
                          if (amt && sched.paysOff) {
                            const sug = emiMinorFormula(
                              loanOutstandingMinor(selectedLoan) + amt,
                              selectedLoan.annualRateBps,
                              sched.months,
                            )
                            setMNewEmi(minorToInputText(sug))
                          }
                        }
                      }}
                      className="input-surface text-sm font-bold"
                    />
                  </div>
                  <div>
                    <label className="mb-1 block font-semibold text-ink-soft">Where did it go?</label>
                    <select
                      value={mAccountId}
                      onChange={(e) => setMAccountId(e.target.value)}
                      className="input-surface text-xs"
                    >
                      <option value="">Paid directly to builder / seller</option>
                      {eligibleModalAccounts.map((a) => (
                        <option key={a.id} value={a.id}>
                          {a.name} ({a.currency_code})
                        </option>
                      ))}
                    </select>
                  </div>
                  {!selectedLoan.interestOnly && selectedLoan.plannedEmiMinor && (
                    <div>
                      <label className="mb-1 block font-semibold text-ink-soft">New EMI (optional)</label>
                      <input
                        type="text"
                        inputMode="decimal"
                        value={mNewEmi}
                        onChange={(e) => {
                          setMNewEmiTouched(true)
                          setMNewEmi(e.target.value)
                        }}
                        className="input-surface text-xs"
                      />
                    </div>
                  )}
                </>
              )}

              {activeModal === 'fullEmi' && (
                <>
                  <div className="grid grid-cols-2 gap-3">
                    <div>
                      <label className="mb-1 block font-semibold text-ink-soft">Months</label>
                      <input
                        type="number"
                        min={1}
                        max={600}
                        value={mMonths}
                        onChange={(e) => setMMonths(e.target.value)}
                        className="input-surface text-xs"
                      />
                    </div>
                    <div>
                      <label className="mb-1 block font-semibold text-ink-soft">Full EMI</label>
                      <input
                        type="text"
                        inputMode="decimal"
                        value={mNewEmi}
                        onChange={(e) => setMNewEmi(e.target.value)}
                        className="input-surface text-xs"
                      />
                    </div>
                  </div>
                  <div>
                    <label className="mb-1 block font-semibold text-ink-soft">First due date</label>
                    <input
                      type="date"
                      value={mNextDue}
                      onChange={(e) => setMNextDue(e.target.value)}
                      className="input-surface text-xs"
                    />
                  </div>
                </>
              )}

              {activeModal === 'rate' && (
                <>
                  <div>
                    <label className="mb-1 block font-semibold text-ink-soft">
                      New yearly rate % (currently {rateBpsLabel(selectedLoan.annualRateBps)})
                    </label>
                    <input
                      type="text"
                      inputMode="decimal"
                      value={mRateText}
                      onChange={(e) => setMRateText(e.target.value)}
                      className="input-surface text-sm font-bold"
                    />
                  </div>
                  {!selectedLoan.interestOnly && ratePreview && (
                    <div className="space-y-2">
                      <label
                        className={`block cursor-pointer rounded-2xl border p-3 ${
                          mKeepEmi ? 'border-violet-accent bg-violet-50/70' : 'border-outline'
                        }`}
                      >
                        <div className="flex items-center gap-2">
                          <input
                            type="radio"
                            checked={mKeepEmi}
                            onChange={() => setMKeepEmi(true)}
                          />
                          <span className="font-bold text-ink">Keep same EMI</span>
                        </div>
                        <p className="mt-1 pl-5 text-[11px] text-ink-soft">
                          {ratePreview.keepEmi.possible
                            ? `${durationLabel(ratePreview.keepEmi.monthsLeft)} left · total interest ${money0(ratePreview.keepEmi.totalInterestMinor, selectedLoan.currencyCode)}`
                            : ratePreview.keepEmi.problem}
                        </p>
                      </label>
                      <label
                        className={`block cursor-pointer rounded-2xl border p-3 ${
                          !mKeepEmi ? 'border-violet-accent bg-violet-50/70' : 'border-outline'
                        }`}
                      >
                        <div className="flex items-center gap-2">
                          <input
                            type="radio"
                            checked={!mKeepEmi}
                            onChange={() => setMKeepEmi(false)}
                          />
                          <span className="font-bold text-ink">Keep same end date</span>
                        </div>
                        <p className="mt-1 pl-5 text-[11px] text-ink-soft">
                          {ratePreview.keepTenure.possible
                            ? `New EMI ${money0(ratePreview.keepTenure.emiMinor, selectedLoan.currencyCode)}/mo · total interest ${money0(ratePreview.keepTenure.totalInterestMinor, selectedLoan.currencyCode)}`
                            : ratePreview.keepTenure.problem}
                        </p>
                      </label>
                    </div>
                  )}
                </>
              )}

              {activeModal === 'close' && (
                isLoanLiability(selectedLoan.kind) ? (
                  <>
                    <div>
                      <label className="mb-1 block font-semibold text-ink-soft">
                        Closure amount ({selectedLoan.currencyCode})
                      </label>
                      <input
                        type="text"
                        inputMode="decimal"
                        value={mAmount}
                        onChange={(e) => setMAmount(e.target.value)}
                        className="input-surface text-sm font-bold"
                      />
                    </div>
                    <div className="grid grid-cols-2 gap-3">
                      <div>
                        <label className="mb-1 block font-semibold text-ink-soft">Accrued interest</label>
                        <input
                          type="text"
                          inputMode="decimal"
                          value={mInterest}
                          onChange={(e) => setMInterest(e.target.value)}
                          placeholder="0"
                          className="input-surface text-xs"
                        />
                      </div>
                      <div>
                        <label className="mb-1 block font-semibold text-ink-soft">Closing charges</label>
                        <input
                          type="text"
                          inputMode="decimal"
                          value={mCharges}
                          onChange={(e) => setMCharges(e.target.value)}
                          placeholder="0"
                          className="input-surface text-xs"
                        />
                      </div>
                    </div>
                    <div>
                      <label className="mb-1 block font-semibold text-ink-soft">Pay from account</label>
                      <select
                        value={mAccountId}
                        onChange={(e) => setMAccountId(e.target.value)}
                        className="input-surface text-xs"
                      >
                        {eligibleModalAccounts.map((a) => (
                          <option key={a.id} value={a.id}>
                            {a.name} ({money0(a.current_balance_minor, a.currency_code)})
                          </option>
                        ))}
                      </select>
                    </div>
                  </>
                ) : (
                  <>
                    <label className="flex cursor-pointer items-center gap-2 font-semibold text-ink">
                      <input
                        type="checkbox"
                        checked={mWriteOff}
                        onChange={(e) => setMWriteOff(e.target.checked)}
                        className="h-4 w-4 accent-negative"
                      />
                      Write off (will not be paid back)
                    </label>
                    {!mWriteOff && (
                      <div>
                        <label className="mb-1 block font-semibold text-ink-soft">Received into account</label>
                        <select
                          value={mAccountId}
                          onChange={(e) => setMAccountId(e.target.value)}
                          className="input-surface text-xs"
                        >
                          {eligibleModalAccounts.map((a) => (
                            <option key={a.id} value={a.id}>
                              {a.name} ({a.currency_code})
                            </option>
                          ))}
                        </select>
                      </div>
                    )}
                  </>
                )
              )}

              {activeModal === 'edit' && (
                <>
                  <div className="grid grid-cols-3 gap-2">
                    <div>
                      <label className="mb-1 block font-semibold text-ink-soft">Rate %</label>
                      <input
                        type="text"
                        inputMode="decimal"
                        value={mRateText}
                        onChange={(e) => setMRateText(e.target.value)}
                        className="input-surface text-xs"
                      />
                    </div>
                    <div>
                      <label className="mb-1 block font-semibold text-ink-soft">Months</label>
                      <input
                        type="number"
                        min={1}
                        max={600}
                        value={mMonths}
                        onChange={(e) => setMMonths(e.target.value)}
                        className="input-surface text-xs"
                      />
                    </div>
                    <div>
                      <label className="mb-1 block font-semibold text-ink-soft">EMI</label>
                      <input
                        type="text"
                        inputMode="decimal"
                        value={mNewEmi}
                        onChange={(e) => setMNewEmi(e.target.value)}
                        className="input-surface text-xs"
                      />
                    </div>
                  </div>
                  <div className="grid grid-cols-2 gap-3">
                    <div>
                      <label className="mb-1 block font-semibold text-ink-soft">Next due</label>
                      <input
                        type="date"
                        value={mNextDue}
                        onChange={(e) => setMNextDue(e.target.value)}
                        className="input-surface text-xs"
                      />
                    </div>
                    <div>
                      <label className="mb-1 block font-semibold text-ink-soft">Counterparty</label>
                      <input
                        type="text"
                        value={mCounterparty}
                        onChange={(e) => setMCounterparty(e.target.value)}
                        className="input-surface text-xs"
                      />
                    </div>
                  </div>
                  {selectedLoan.kind === 'bank_loan' && (
                    <div className="space-y-2 rounded-2xl bg-canvas/60 p-3">
                      <div>
                        <label className="mb-1 block font-semibold text-ink-soft">Sanctioned limit</label>
                        <input
                          type="text"
                          inputMode="decimal"
                          value={mSanctioned}
                          onChange={(e) => setMSanctioned(e.target.value)}
                          placeholder="Optional"
                          className="input-surface text-xs"
                        />
                      </div>
                      <div className="flex gap-4">
                        <label className="flex items-center gap-2 font-medium text-ink">
                          <input
                            type="checkbox"
                            checked={mDaily}
                            onChange={(e) => setMDaily(e.target.checked)}
                            className="h-4 w-4 accent-violet-accent"
                          />
                          Daily interest
                        </label>
                        <label className="flex items-center gap-2 font-medium text-ink">
                          <input
                            type="checkbox"
                            checked={mInterestOnly}
                            onChange={(e) => setMInterestOnly(e.target.checked)}
                            className="h-4 w-4 accent-violet-accent"
                          />
                          Interest-only
                        </label>
                      </div>
                    </div>
                  )}
                  <div>
                    <label className="mb-1 block font-semibold text-ink-soft">Notes</label>
                    <textarea
                      rows={2}
                      value={mNotes}
                      onChange={(e) => setMNotes(e.target.value)}
                      className="input-surface text-xs"
                    />
                  </div>
                </>
              )}

              {modalError && (
                <div className="flex items-start gap-2 rounded-2xl border border-red-200 bg-red-50 px-3 py-2 text-xs font-medium text-negative">
                  <AlertCircle className="mt-0.5 h-4 w-4 shrink-0" />
                  <span>{modalError}</span>
                </div>
              )}
            </div>

            <div className="mt-5 flex justify-end gap-2">
              <button
                type="button"
                disabled={busy}
                onClick={() => setActiveModal(null)}
                className="rounded-full border border-outline px-4 py-2 text-xs font-semibold text-ink-soft hover:bg-canvas"
              >
                Cancel
              </button>
              <button
                type="button"
                disabled={busy}
                onClick={() => void submitModal()}
                className="btn-gradient inline-flex items-center gap-1.5 rounded-full px-4 py-2 text-xs font-semibold"
              >
                {busy && <Loader2 className="h-3.5 w-3.5 animate-spin" />}
                Save
              </button>
            </div>
          </div>
        </div>
      )}
    </div>
  )
}
