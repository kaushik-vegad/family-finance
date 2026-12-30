import { useQueryClient } from '@tanstack/react-query'
import {
  AlertCircle,
  Flag,
  Link2,
  Loader2,
  Pencil,
  RefreshCw,
  Search,
  Trash2,
  TrendingUp,
  Unlink,
  X,
} from 'lucide-react'
import { useEffect, useId, useMemo, useState, type FormEvent } from 'react'
import { useAuth } from '../contexts/AuthContext'
import { useWorkspace, workspaceQueryKeys } from '../contexts/WorkspaceContext'
import { overspendProblem } from '../lib/accountRules'
import type { InvestmentAssetType, InvestmentCompounding } from '../lib/database.types'
import { formatIsoDate, todayIstIso } from '../lib/dateUtils'
import {
  ASSET_TYPES,
  COMPOUNDING_OPTIONS,
  assetTypeLabel,
  compoundingLabel,
  createInvestment,
  createSipRecurring,
  deleteValuation,
  describeInvestmentError,
  fetchLatestNav,
  isInterestType,
  mutualFundValueMinor,
  parseNumber,
  percentLabel,
  recordInvestmentTransfer,
  saveInvestmentDetails,
  saveValuation,
  searchMutualFunds,
  setGoalInvestment,
  setInvestmentClosed,
  setSipAmount as updateSipAmount,
  type FundScheme,
  type HoldingStats,
  type InvestmentDetailsRow,
  type SavingsGoalSummary,
  type Valuation,
} from '../lib/investmentRules'
import { parseRateBps, rateBpsLabel } from '../lib/loanRules'
import { currencySymbol, formatMoney } from '../lib/moneyFormat'
import { minorToInputText, parsePositiveMinor, type RecurringRow } from '../lib/recurringRules'
import type { AccountBalanceRow } from '../lib/workspaceData'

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

interface AddInvestmentDrawerProps {
  open: boolean
  onClose: () => void
  defaultCurrency: string
  onCreated: (message: string) => void
}

export function AddInvestmentDrawer({
  open,
  onClose,
  defaultCurrency,
  onCreated,
}: AddInvestmentDrawerProps) {
  const { activeWorkspace } = useWorkspace()
  const queryClient = useQueryClient()
  const titleId = useId()
  const todayIso = todayIstIso()

  const [name, setName] = useState('')
  const [assetType, setAssetType] = useState<InvestmentAssetType>('mutual_funds')
  const [institution, setInstitution] = useState('')
  const [investedText, setInvestedText] = useState('')
  const [openingDate, setOpeningDate] = useState(todayIso)
  const [valueText, setValueText] = useState('')
  const [valueDate, setValueDate] = useState(todayIso)
  const [notes, setNotes] = useState('')
  const [submitting, setSubmitting] = useState(false)
  const [error, setError] = useState<string | null>(null)

  useEffect(() => {
    if (!open) return
    setName('')
    setAssetType('mutual_funds')
    setInstitution('')
    setInvestedText('')
    setOpeningDate(todayIstIso())
    setValueText('')
    setValueDate(todayIstIso())
    setNotes('')
    setError(null)
  }, [open])

  if (!open) return null

  const handleSubmit = async (e: FormEvent) => {
    e.preventDefault()
    if (!activeWorkspace) return
    const trimmedName = name.trim()
    if (!trimmedName) {
      setError('Enter a name for this holding, for example Nifty 50 Index Fund.')
      return
    }
    const investedMinor = parseNonNegativeMinor(investedText)
    if (investedMinor === null) {
      setError('Enter a valid amount invested (0 or more).')
      return
    }
    const valueMinor = valueText.trim() ? parseNonNegativeMinor(valueText) : null
    if (valueText.trim() && valueMinor === null) {
      setError('Enter a valid current value (0 or more).')
      return
    }

    setSubmitting(true)
    setError(null)
    try {
      await createInvestment({
        householdId: activeWorkspace.id,
        name: trimmedName,
        assetType,
        currency: defaultCurrency,
        investedMinor,
        openingDate: investedMinor > 0 ? openingDate || todayIso : null,
        institution: institution.trim() || null,
        notes: notes.trim() || null,
        valueMinor,
        valueDate: valueMinor !== null ? valueDate || todayIso : null,
      })
      await Promise.all([
        queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.investments(activeWorkspace.id) }),
        queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.accounts(activeWorkspace.id) }),
        queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.dashboard(activeWorkspace.id) }),
      ])
      onCreated(`${trimmedName} added.`)
      onClose()
    } catch (err) {
      setError(describeInvestmentError(err))
    } finally {
      setSubmitting(false)
    }
  }

  return (
    <div className="fixed inset-0 z-50 flex justify-end">
      <button
        type="button"
        aria-label="Close add investment drawer"
        onClick={() => !submitting && onClose()}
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
            <h2 id={titleId} className="text-lg font-bold text-ink">Add investment</h2>
            <p className="text-xs text-ink-soft">Stocks, mutual funds, FDs, gold, PPF and more.</p>
          </div>
          <button
            type="button"
            onClick={onClose}
            className="rounded-xl p-1.5 text-ink-soft hover:bg-canvas hover:text-ink"
          >
            <X className="h-5 w-5" />
          </button>
        </div>

        <form onSubmit={(e) => void handleSubmit(e)} className="flex flex-1 flex-col overflow-hidden">
          <div className="flex-1 space-y-4 overflow-y-auto px-6 py-5">
            <div>
              <label className="mb-1.5 block text-xs font-semibold text-ink-soft">Name</label>
              <input
                type="text"
                maxLength={80}
                value={name}
                onChange={(e) => setName(e.target.value)}
                placeholder="e.g. Parag Parikh Flexi Cap"
                className="input-surface"
              />
            </div>

            <div className="grid grid-cols-2 gap-3">
              <div>
                <label className="mb-1.5 block text-xs font-semibold text-ink-soft">Type</label>
                <select
                  value={assetType}
                  onChange={(e) => setAssetType(e.target.value as InvestmentAssetType)}
                  className="input-surface"
                >
                  {ASSET_TYPES.map((t) => (
                    <option key={t} value={t}>{assetTypeLabel(t)}</option>
                  ))}
                </select>
              </div>
              <div>
                <label className="mb-1.5 block text-xs font-semibold text-ink-soft">
                  Institution (optional)
                </label>
                <input
                  type="text"
                  maxLength={100}
                  value={institution}
                  onChange={(e) => setInstitution(e.target.value)}
                  placeholder="Zerodha, SBI…"
                  className="input-surface"
                />
              </div>
            </div>

            <div className="grid grid-cols-2 gap-3">
              <div>
                <label className="mb-1.5 block text-xs font-semibold text-ink-soft">
                  Invested so far ({defaultCurrency})
                </label>
                <div className="input-surface flex items-center gap-1.5">
                  <span className="text-xs font-semibold text-ink-soft">{currencySymbol(defaultCurrency)}</span>
                  <input
                    type="text"
                    inputMode="decimal"
                    value={investedText}
                    onChange={(e) => setInvestedText(e.target.value)}
                    placeholder="0"
                    className="w-full min-w-0 bg-transparent text-sm font-semibold outline-none"
                  />
                </div>
              </div>
              <div>
                <label className="mb-1.5 block text-xs font-semibold text-ink-soft">Start date</label>
                <input
                  type="date"
                  max={todayIso}
                  value={openingDate}
                  onChange={(e) => setOpeningDate(e.target.value)}
                  className="input-surface"
                />
              </div>
            </div>

            <div className="grid grid-cols-2 gap-3">
              <div>
                <label className="mb-1.5 block text-xs font-semibold text-ink-soft">
                  Current value (optional)
                </label>
                <div className="input-surface flex items-center gap-1.5">
                  <span className="text-xs font-semibold text-ink-soft">{currencySymbol(defaultCurrency)}</span>
                  <input
                    type="text"
                    inputMode="decimal"
                    value={valueText}
                    onChange={(e) => setValueText(e.target.value)}
                    placeholder="Same as invested"
                    className="w-full min-w-0 bg-transparent text-sm font-semibold outline-none"
                  />
                </div>
              </div>
              <div>
                <label className="mb-1.5 block text-xs font-semibold text-ink-soft">As of date</label>
                <input
                  type="date"
                  max={todayIso}
                  value={valueDate}
                  onChange={(e) => setValueDate(e.target.value)}
                  className="input-surface"
                />
              </div>
            </div>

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

          <div className="flex justify-end gap-2 border-t border-outline px-6 py-4">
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

export interface HoldingItem {
  account: AccountBalanceRow
  details: InvestmentDetailsRow | null
  stats: HoldingStats
  valuations: Valuation[]
  sips: RecurringRow[]
  linkedGoals: SavingsGoalSummary[]
  autoSource: 'interest' | 'nav' | 'manual'
}

interface InvestmentDetailDrawerProps {
  holding: HoldingItem | null
  allAccounts: AccountBalanceRow[]
  allGoals: SavingsGoalSummary[]
  canEdit: boolean
  onClose: () => void
  onChanged: (message: string) => Promise<void>
}

export function InvestmentDetailDrawer({
  holding,
  allAccounts,
  allGoals,
  canEdit,
  onClose,
  onChanged,
}: InvestmentDetailDrawerProps) {
  const { user } = useAuth()
  const todayIso = todayIstIso()

  const [tab, setTab] = useState<'overview' | 'valuations' | 'sips' | 'goals' | 'settings'>('overview')
  const [busy, setBusy] = useState(false)
  const [msg, setMsg] = useState<{ kind: 'success' | 'error'; text: string } | null>(null)

  // Quick forms
  const [valAmount, setValAmount] = useState('')
  const [valDate, setValDate] = useState(todayIso)

  const [txDir, setTxDir] = useState<'in' | 'out'>('in')
  const [txAmount, setTxAmount] = useState('')
  const [txAccountId, setTxAccountId] = useState('')
  const [txDate, setTxDate] = useState(todayIso)
  const [txNote, setTxNote] = useState('')

  // SIP form
  const [sipFromId, setSipFromId] = useState('')
  const [sipAmount, setSipAmount] = useState('')
  const [sipStart, setSipStart] = useState(todayIso)
  const [sipStepMode, setSipStepMode] = useState<'none' | 'percent' | 'fixed'>('none')
  const [sipStepValue, setSipStepValue] = useState('')
  const [editingSipId, setEditingSipId] = useState<string | null>(null)
  const [editingSipAmount, setEditingSipAmount] = useState('')

  // Auto-value & details form
  const [dType, setDType] = useState<InvestmentAssetType>('other')
  const [dInst, setDInst] = useState('')
  const [dNotes, setDNotes] = useState('')
  const [dRate, setDRate] = useState('')
  const [dComp, setDComp] = useState<InvestmentCompounding>('quarterly')
  const [dMaturity, setDMaturity] = useState('')
  const [dSchemeCode, setDSchemeCode] = useState('')
  const [dSchemeName, setDSchemeName] = useState('')
  const [dUnits, setDUnits] = useState('')
  const [mfQuery, setMfQuery] = useState('')
  const [mfResults, setMfResults] = useState<FundScheme[]>([])
  const [mfBusy, setMfBusy] = useState(false)
  const [liveNav, setLiveNav] = useState<{ nav: number; dateIso: string } | null>(null)

  const cashAccounts = useMemo(
    () =>
      holding
        ? allAccounts.filter(
            (a) =>
              ['bank', 'cash', 'wallet'].includes(a.account_type) &&
              a.currency_code === holding.account.currency_code &&
              a.visibility === holding.account.visibility &&
              (a.visibility === 'shared' || a.owner_user_id === holding.account.owner_user_id),
          )
        : [],
    [allAccounts, holding],
  )

  useEffect(() => {
    if (!holding) return
    setTab('overview')
    setMsg(null)
    setValAmount(holding.stats.valueMinor !== null ? minorToInputText(holding.stats.valueMinor) : '')
    setValDate(todayIso)
    setTxAmount('')
    setTxNote('')
    setTxDate(todayIso)
    setTxAccountId(cashAccounts[0]?.id ?? '')
    setSipFromId(cashAccounts[0]?.id ?? '')
    setSipAmount('')
    setSipStart(todayIso)
    setSipStepMode('none')
    setSipStepValue('')
    setEditingSipId(null)
    setLiveNav(null)
    setMfResults([])
    setMfQuery('')

    const d = holding.details
    setDType(d?.asset_type ?? 'other')
    setDInst(d?.institution ?? '')
    setDNotes(d?.notes ?? '')
    setDRate(d?.interest_rate_bps != null ? String(d.interest_rate_bps / 100) : '')
    setDComp(d?.compounding ?? 'quarterly')
    setDMaturity(d?.maturity_date ?? '')
    setDSchemeCode(d?.mf_scheme_code ?? '')
    setDSchemeName(d?.mf_scheme_name ?? '')
    setDUnits(d?.units != null ? String(d.units) : '')
  }, [holding?.account.id])

  if (!holding) return null

  const { account, details, stats, valuations, sips, linkedGoals } = holding
  const currency = account.currency_code
  const isClosed = details?.status === 'closed'
  const compatibleGoals = allGoals.filter((g) => g.currency_code === currency)

  const handleSaveValue = async () => {
    if (!user) return
    const minor = parseNonNegativeMinor(valAmount)
    if (minor === null) {
      setMsg({ kind: 'error', text: 'Enter a valid current value (0 or more).' })
      return
    }
    setBusy(true)
    setMsg(null)
    try {
      await saveValuation({
        householdId: account.household_id,
        accountId: account.id,
        createdBy: user.id,
        date: valDate || todayIso,
        valueMinor: minor,
      })
      await onChanged('Value updated.')
      setMsg({ kind: 'success', text: 'Value saved.' })
    } catch (err) {
      setMsg({ kind: 'error', text: describeInvestmentError(err) })
    } finally {
      setBusy(false)
    }
  }

  const handleDeleteValuation = async (dateIso: string) => {
    setBusy(true)
    setMsg(null)
    try {
      await deleteValuation(account.id, dateIso)
      await onChanged('Valuation deleted.')
    } catch (err) {
      setMsg({ kind: 'error', text: describeInvestmentError(err) })
    } finally {
      setBusy(false)
    }
  }

  const handleRecordTransfer = async () => {
    if (!user) return
    const amt = parsePositiveMinor(txAmount)
    if (!amt) {
      setMsg({ kind: 'error', text: 'Enter an amount greater than zero.' })
      return
    }
    if (!txAccountId) {
      setMsg({ kind: 'error', text: 'Choose a bank, cash, or wallet account.' })
      return
    }
    if (txDir === 'in') {
      const from = allAccounts.find((a) => a.id === txAccountId)
      if (from) {
        const problem = overspendProblem(from, amt)
        if (problem) {
          setMsg({ kind: 'error', text: problem })
          return
        }
      }
    }
    setBusy(true)
    setMsg(null)
    try {
      await recordInvestmentTransfer({
        householdId: account.household_id,
        createdBy: user.id,
        holdingAccountId: account.id,
        otherAccountId: txAccountId,
        moneyIn: txDir === 'in',
        amountMinor: amt,
        currency,
        date: txDate || todayIso,
        description: txNote.trim() || (txDir === 'in' ? `Invested: ${account.name}` : `Withdrawn: ${account.name}`),
      })
      setTxAmount('')
      setTxNote('')
      await onChanged(txDir === 'in' ? 'Investment added.' : 'Withdrawal recorded.')
      setMsg({ kind: 'success', text: txDir === 'in' ? 'Added.' : 'Withdrawn.' })
    } catch (err) {
      setMsg({ kind: 'error', text: describeInvestmentError(err) })
    } finally {
      setBusy(false)
    }
  }

  const handleCreateSip = async () => {
    if (!user) return
    const amt = parsePositiveMinor(sipAmount)
    if (!amt) {
      setMsg({ kind: 'error', text: 'Enter a SIP amount greater than zero.' })
      return
    }
    if (!sipFromId) {
      setMsg({ kind: 'error', text: 'Choose the account the SIP pays from.' })
      return
    }
    let stepUpBps: number | null = null
    let stepUpMinor: number | null = null
    if (sipStepMode === 'percent') {
      const parsed = parseRateBps(sipStepValue)
      if (!parsed || parsed <= 0) {
        setMsg({ kind: 'error', text: 'Enter a yearly step-up percentage above 0.' })
        return
      }
      stepUpBps = parsed
    } else if (sipStepMode === 'fixed') {
      const parsed = parsePositiveMinor(sipStepValue)
      if (!parsed) {
        setMsg({ kind: 'error', text: 'Enter a yearly step-up amount above 0.' })
        return
      }
      stepUpMinor = parsed
    }

    setBusy(true)
    setMsg(null)
    try {
      const stepSaved = await createSipRecurring({
        householdId: account.household_id,
        createdBy: user.id,
        fromAccountId: sipFromId,
        fundAccountId: account.id,
        amountMinor: amt,
        currencyCode: currency,
        startDate: sipStart || todayIso,
        fundName: account.name,
        stepUpBps,
        stepUpMinor,
      })
      setSipAmount('')
      setSipStepValue('')
      setSipStepMode('none')
      await onChanged(
        stepSaved
          ? 'SIP created under Recurring.'
          : 'SIP created. Yearly step-up could not be saved (migration 20261225000100 pending).',
      )
      setMsg({
        kind: 'success',
        text: stepSaved ? 'SIP saved.' : 'SIP saved without step-up.',
      })
    } catch (err) {
      setMsg({ kind: 'error', text: describeInvestmentError(err) })
    } finally {
      setBusy(false)
    }
  }

  const handleUpdateSipAmount = async (sipId: string) => {
    const amt = parsePositiveMinor(editingSipAmount)
    if (!amt) {
      setMsg({ kind: 'error', text: 'Enter a valid SIP amount.' })
      return
    }
    setBusy(true)
    setMsg(null)
    try {
      await updateSipAmount(sipId, amt)
      setEditingSipId(null)
      await onChanged('SIP amount updated.')
    } catch (err) {
      setMsg({ kind: 'error', text: describeInvestmentError(err) })
    } finally {
      setBusy(false)
    }
  }

  const handleToggleGoalLink = async (goal: SavingsGoalSummary, link: boolean) => {
    setBusy(true)
    setMsg(null)
    try {
      await setGoalInvestment(goal.id, link ? account.id : null)
      await onChanged(link ? `Linked to "${goal.name}".` : `Unlinked from "${goal.name}".`)
    } catch (err) {
      setMsg({ kind: 'error', text: describeInvestmentError(err) })
    } finally {
      setBusy(false)
    }
  }

  const handleSearchMf = async () => {
    if (mfQuery.trim().length < 3) {
      setMsg({ kind: 'error', text: 'Type at least 3 letters to search mutual funds.' })
      return
    }
    setMfBusy(true)
    setMsg(null)
    const rows = await searchMutualFunds(mfQuery)
    setMfResults(rows)
    setMfBusy(false)
    if (rows.length === 0) {
      setMsg({ kind: 'error', text: 'No matching mutual fund found (or AMFI lookup is offline).' })
    }
  }

  const handleFetchNav = async (code: string) => {
    setMfBusy(true)
    setMsg(null)
    const res = await fetchLatestNav(code)
    setMfBusy(false)
    if (!res) {
      setMsg({ kind: 'error', text: 'Could not fetch latest NAV right now.' })
      return
    }
    setLiveNav(res)
    const unitsNum = parseNumber(dUnits)
    const computed = mutualFundValueMinor(unitsNum, res.nav)
    if (computed !== null && user) {
      setBusy(true)
      try {
        await saveValuation({
          householdId: account.household_id,
          accountId: account.id,
          createdBy: user.id,
          date: res.dateIso > todayIso ? todayIso : res.dateIso,
          valueMinor: computed,
        })
        await onChanged(`Updated value from NAV ${res.nav.toFixed(4)} (${formatIsoDate(res.dateIso)}).`)
        setMsg({
          kind: 'success',
          text: `Saved value ${money0(computed, currency)} from NAV ${res.nav.toFixed(4)}.`,
        })
      } catch (err) {
        setMsg({ kind: 'error', text: describeInvestmentError(err) })
      } finally {
        setBusy(false)
      }
    }
  }

  const handleSaveDetails = async () => {
    if (!user) return
    const rateBps = dType && isInterestType(dType) && dRate.trim() ? parseRateBps(dRate) : null
    if (dType && isInterestType(dType) && dRate.trim() && rateBps === null) {
      setMsg({ kind: 'error', text: 'Enter an interest rate from 0 to 100%.' })
      return
    }
    const units = dSchemeCode.trim() && dUnits.trim() ? parseNumber(dUnits) : null
    if (dSchemeCode.trim() && dUnits.trim() && (units === null || units < 0)) {
      setMsg({ kind: 'error', text: 'Enter valid units (0 or more).' })
      return
    }
    setBusy(true)
    setMsg(null)
    try {
      await saveInvestmentDetails({
        householdId: account.household_id,
        accountId: account.id,
        createdBy: user.id,
        exists: Boolean(details),
        assetType: dType,
        institution: dInst.trim() || null,
        notes: dNotes.trim() || null,
        auto: {
          rateBps: isInterestType(dType) ? rateBps : null,
          compounding: isInterestType(dType) && rateBps !== null ? dComp : null,
          maturityDate: isInterestType(dType) && dMaturity ? dMaturity : null,
          schemeCode: dType === 'mutual_funds' && dSchemeCode.trim() ? dSchemeCode.trim() : null,
          schemeName: dType === 'mutual_funds' && dSchemeCode.trim() ? dSchemeName.trim() || null : null,
          units: dType === 'mutual_funds' && dSchemeCode.trim() ? units : null,
        },
      })
      await onChanged('Holding details saved.')
      setMsg({ kind: 'success', text: 'Details saved.' })
    } catch (err) {
      setMsg({ kind: 'error', text: describeInvestmentError(err) })
    } finally {
      setBusy(false)
    }
  }

  return (
    <div className="fixed inset-0 z-50 flex justify-end">
      <button
        type="button"
        aria-label="Close investment details"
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
              <TrendingUp className="h-5 w-5 shrink-0 text-violet-accent" />
              <h2 className="truncate text-lg font-bold text-ink">{account.name}</h2>
            </div>
            <p className="mt-0.5 text-xs text-ink-soft">
              {assetTypeLabel(details?.asset_type)}
              {details?.institution ? ` · ${details.institution}` : ''}
              {isClosed ? ' · Closed' : ''}
            </p>
          </div>
          <button
            type="button"
            onClick={onClose}
            className="rounded-xl p-1.5 text-ink-soft hover:bg-canvas hover:text-ink"
          >
            <X className="h-5 w-5" />
          </button>
        </div>

        <div className="flex-1 space-y-4 overflow-y-auto px-6 py-5">
          {/* Holding stats hero */}
          <div className="rounded-3xl bg-gradient-to-br from-violet-50 via-white to-sky-50 p-5 ring-1 ring-outline">
            <div className="flex flex-wrap items-baseline justify-between gap-2">
              <div>
                <p className="text-xs font-medium text-ink-soft">Current value</p>
                <p className="mt-0.5 text-2xl font-extrabold tabular-nums text-ink">
                  {money0(stats.currentMinor, currency)}
                </p>
              </div>
              {stats.gainMinor !== null && (
                <div className="text-right">
                  <p className="text-xs font-medium text-ink-soft">Gain / loss</p>
                  <p
                    className={`text-sm font-bold tabular-nums ${
                      stats.gainMinor >= 0 ? 'text-positive' : 'text-negative'
                    }`}
                  >
                    {formatMoney(stats.gainMinor, currency, { decimalDigits: 0, showSign: true })}
                    {stats.returnFraction !== null && ` (${percentLabel(stats.returnFraction)})`}
                  </p>
                </div>
              )}
            </div>
            <div className="mt-3 grid grid-cols-3 gap-2 border-t border-outline/80 pt-3 text-xs">
              <div>
                <p className="text-ink-soft">Invested</p>
                <p className="font-bold tabular-nums text-ink">{money0(stats.netInvestedMinor, currency)}</p>
              </div>
              <div>
                <p className="text-ink-soft">XIRR</p>
                <p className="font-bold tabular-nums text-violet-accent">
                  {stats.xirr !== null ? percentLabel(stats.xirr) : '—'}
                </p>
              </div>
              <div>
                <p className="text-ink-soft">As of</p>
                <p className="font-bold text-ink">
                  {holding.autoSource === 'interest'
                    ? 'Auto (today)'
                    : stats.valueDate
                      ? formatIsoDate(stats.valueDate)
                      : 'Cost basis'}
                </p>
              </div>
            </div>
            {stats.newerFlowsCount > 0 && holding.autoSource === 'manual' && (
              <p className="mt-3 rounded-xl bg-amber-50 px-3 py-2 text-[11px] font-medium text-amber-800">
                {stats.newerFlowsCount} transaction{stats.newerFlowsCount === 1 ? '' : 's'} (
                {formatMoney(stats.newerNetMinor, currency, { decimalDigits: 0, showSign: true })})
                happened after the last value date. Update value to include them.
              </p>
            )}
            {details?.mf_scheme_code && canEdit && (
              <div className="mt-3 flex flex-wrap items-center justify-between gap-2 rounded-xl bg-white/80 px-3 py-2 text-xs ring-1 ring-outline">
                <span className="truncate text-ink-soft">
                  {details.units != null ? `${details.units} units` : 'Set units to auto-value'}
                  {liveNav ? ` · NAV ₹${liveNav.nav.toFixed(4)} (${formatIsoDate(liveNav.dateIso)})` : ''}
                </span>
                <button
                  type="button"
                  disabled={mfBusy || busy}
                  onClick={() => void handleFetchNav(details.mf_scheme_code!)}
                  className="inline-flex shrink-0 items-center gap-1 font-semibold text-violet-accent hover:underline"
                >
                  {mfBusy ? <Loader2 className="h-3 w-3 animate-spin" /> : <RefreshCw className="h-3 w-3" />}
                  Fetch NAV
                </button>
              </div>
            )}
          </div>

          {msg && (
            <div
              className={`rounded-2xl border px-3.5 py-2.5 text-xs font-medium ${
                msg.kind === 'success'
                  ? 'border-emerald-200 bg-emerald-50 text-emerald-800'
                  : 'border-red-200 bg-red-50 text-negative'
              }`}
            >
              {msg.text}
            </div>
          )}

          {/* Tabs */}
          <div className="flex flex-wrap gap-1.5 border-b border-outline pb-2">
            {(
              [
                ['overview', 'Invest / Value'],
                ['valuations', `Values (${valuations.length})`],
                ['sips', `SIPs (${sips.length})`],
                ['goals', `Goals (${linkedGoals.length})`],
                ['settings', 'Details & Auto'],
              ] as const
            ).map(([k, label]) => (
              <button
                key={k}
                type="button"
                onClick={() => setTab(k)}
                className={`rounded-full px-3 py-1 text-xs font-semibold transition ${
                  tab === k ? 'bg-violet-accent text-white' : 'text-ink-soft hover:bg-canvas hover:text-ink'
                }`}
              >
                {label}
              </button>
            ))}
          </div>

          {tab === 'overview' && (
            <div className="space-y-4">
              {canEdit && (
                <>
                  <div className="space-y-2.5 rounded-2xl border border-outline p-4">
                    <h4 className="text-xs font-bold text-ink">Update current value</h4>
                    <div className="grid grid-cols-2 gap-2.5">
                      <input
                        type="text"
                        inputMode="decimal"
                        value={valAmount}
                        onChange={(e) => setValAmount(e.target.value)}
                        placeholder={`Value (${currency})`}
                        className="input-surface text-xs"
                      />
                      <input
                        type="date"
                        max={todayIso}
                        value={valDate}
                        onChange={(e) => setValDate(e.target.value)}
                        className="input-surface text-xs"
                      />
                    </div>
                    <button
                      type="button"
                      disabled={busy}
                      onClick={() => void handleSaveValue()}
                      className="btn-gradient rounded-full px-4 py-1.5 text-xs font-semibold"
                    >
                      Save value
                    </button>
                  </div>

                  <div className="space-y-2.5 rounded-2xl border border-outline p-4">
                    <div className="flex items-center justify-between">
                      <h4 className="text-xs font-bold text-ink">Move money</h4>
                      <div className="flex rounded-full bg-canvas p-0.5 text-[11px] font-semibold">
                        <button
                          type="button"
                          onClick={() => setTxDir('in')}
                          className={`rounded-full px-3 py-1 ${txDir === 'in' ? 'bg-white text-violet-accent shadow-xs' : 'text-ink-soft'}`}
                        >
                          Buy / Add
                        </button>
                        <button
                          type="button"
                          onClick={() => setTxDir('out')}
                          className={`rounded-full px-3 py-1 ${txDir === 'out' ? 'bg-white text-violet-accent shadow-xs' : 'text-ink-soft'}`}
                        >
                          Withdraw
                        </button>
                      </div>
                    </div>
                    <div className="grid grid-cols-2 gap-2.5">
                      <input
                        type="text"
                        inputMode="decimal"
                        value={txAmount}
                        onChange={(e) => setTxAmount(e.target.value)}
                        placeholder="Amount"
                        className="input-surface text-xs"
                      />
                      <input
                        type="date"
                        value={txDate}
                        onChange={(e) => setTxDate(e.target.value)}
                        className="input-surface text-xs"
                      />
                    </div>
                    <select
                      value={txAccountId}
                      onChange={(e) => setTxAccountId(e.target.value)}
                      className="input-surface text-xs"
                    >
                      {cashAccounts.length === 0 ? (
                        <option value="">No matching bank/cash/wallet account</option>
                      ) : (
                        cashAccounts.map((a) => (
                          <option key={a.id} value={a.id}>
                            {a.name} ({money0(a.current_balance_minor, a.currency_code)})
                          </option>
                        ))
                      )}
                    </select>
                    <input
                      type="text"
                      value={txNote}
                      onChange={(e) => setTxNote(e.target.value)}
                      placeholder="Note (optional)"
                      className="input-surface text-xs"
                    />
                    <button
                      type="button"
                      disabled={busy || cashAccounts.length === 0}
                      onClick={() => void handleRecordTransfer()}
                      className="btn-gradient rounded-full px-4 py-1.5 text-xs font-semibold"
                    >
                      {txDir === 'in' ? 'Record investment' : 'Record withdrawal'}
                    </button>
                  </div>
                </>
              )}
              {details && canEdit && (
                <button
                  type="button"
                  disabled={busy}
                  onClick={() =>
                    void setInvestmentClosed(account.id, !isClosed)
                      .then(() => onChanged(isClosed ? 'Holding reopened.' : 'Holding closed.'))
                      .catch((err) => setMsg({ kind: 'error', text: describeInvestmentError(err) }))
                  }
                  className="rounded-full border border-outline px-4 py-1.5 text-xs font-semibold text-ink-soft hover:bg-canvas hover:text-ink"
                >
                  {isClosed ? 'Reopen holding' : 'Mark as closed'}
                </button>
              )}
            </div>
          )}

          {tab === 'valuations' && (
            valuations.length === 0 ? (
              <p className="py-6 text-center text-xs text-ink-soft">No valuations recorded yet.</p>
            ) : (
              <div className="divide-y divide-outline/70">
                {valuations.map((v) => (
                  <div key={v.date} className="flex items-center justify-between py-2.5 text-xs">
                    <span className="font-medium text-ink">{formatIsoDate(v.date)}</span>
                    <div className="flex items-center gap-3">
                      <span className="font-bold tabular-nums text-ink">{moneyAuto(v.valueMinor, currency)}</span>
                      {canEdit && (
                        <button
                          type="button"
                          disabled={busy}
                          onClick={() => void handleDeleteValuation(v.date)}
                          className="rounded-lg p-1 text-ink-soft hover:bg-red-50 hover:text-negative"
                        >
                          <Trash2 className="h-3.5 w-3.5" />
                        </button>
                      )}
                    </div>
                  </div>
                ))}
              </div>
            )
          )}

          {tab === 'sips' && (
            <div className="space-y-4">
              {sips.length > 0 && (
                <div className="divide-y divide-outline/70 rounded-2xl border border-outline">
                  {sips.map((sip) => (
                    <div key={sip.id} className="space-y-2 p-3 text-xs">
                      <div className="flex items-center justify-between gap-2">
                        <div>
                          <p className="font-semibold text-ink">
                            {money0(sip.amount_minor, sip.currency_code)} / mo
                            {!sip.is_active && <span className="ml-2 text-ink-soft">(stopped)</span>}
                          </p>
                          <p className="text-[11px] text-ink-soft">
                            Next due {formatIsoDate(sip.next_due_date)}
                            {sip.step_up_bps != null && ` · Step-up +${rateBpsLabel(sip.step_up_bps)}/yr`}
                            {sip.step_up_minor != null && ` · Step-up +${money0(sip.step_up_minor, sip.currency_code)}/yr`}
                          </p>
                        </div>
                        {canEdit && sip.is_active && (
                          <button
                            type="button"
                            onClick={() => {
                              setEditingSipId(sip.id)
                              setEditingSipAmount(minorToInputText(sip.amount_minor))
                            }}
                            className="inline-flex items-center gap-1 font-semibold text-violet-accent hover:underline"
                          >
                            <Pencil className="h-3 w-3" /> Edit amount
                          </button>
                        )}
                      </div>
                      {editingSipId === sip.id && (
                        <div className="flex items-center gap-2 pt-1">
                          <input
                            type="text"
                            inputMode="decimal"
                            value={editingSipAmount}
                            onChange={(e) => setEditingSipAmount(e.target.value)}
                            className="input-surface text-xs"
                          />
                          <button
                            type="button"
                            disabled={busy}
                            onClick={() => void handleUpdateSipAmount(sip.id)}
                            className="btn-gradient rounded-full px-3 py-1.5 text-xs font-semibold"
                          >
                            Save
                          </button>
                          <button
                            type="button"
                            onClick={() => setEditingSipId(null)}
                            className="text-xs font-semibold text-ink-soft"
                          >
                            Cancel
                          </button>
                        </div>
                      )}
                    </div>
                  ))}
                </div>
              )}

              {canEdit && (
                <div className="space-y-2.5 rounded-2xl border border-outline p-4 text-xs">
                  <h4 className="font-bold text-ink">Set up a monthly SIP</h4>
                  <div className="grid grid-cols-2 gap-2.5">
                    <input
                      type="text"
                      inputMode="decimal"
                      value={sipAmount}
                      onChange={(e) => setSipAmount(e.target.value)}
                      placeholder="Monthly amount"
                      className="input-surface text-xs"
                    />
                    <input
                      type="date"
                      value={sipStart}
                      onChange={(e) => setSipStart(e.target.value)}
                      className="input-surface text-xs"
                    />
                  </div>
                  <select
                    value={sipFromId}
                    onChange={(e) => setSipFromId(e.target.value)}
                    className="input-surface text-xs"
                  >
                    {cashAccounts.map((a) => (
                      <option key={a.id} value={a.id}>{a.name}</option>
                    ))}
                  </select>
                  <div className="grid grid-cols-2 gap-2.5">
                    <select
                      value={sipStepMode}
                      onChange={(e) => setSipStepMode(e.target.value as 'none' | 'percent' | 'fixed')}
                      className="input-surface text-xs"
                    >
                      <option value="none">No yearly step-up</option>
                      <option value="percent">Step up by % / yr</option>
                      <option value="fixed">Step up by fixed amount / yr</option>
                    </select>
                    {sipStepMode !== 'none' && (
                      <input
                        type="text"
                        inputMode="decimal"
                        value={sipStepValue}
                        onChange={(e) => setSipStepValue(e.target.value)}
                        placeholder={sipStepMode === 'percent' ? 'e.g. 10' : 'e.g. 1000'}
                        className="input-surface text-xs"
                      />
                    )}
                  </div>
                  <button
                    type="button"
                    disabled={busy || cashAccounts.length === 0}
                    onClick={() => void handleCreateSip()}
                    className="btn-gradient rounded-full px-4 py-1.5 text-xs font-semibold"
                  >
                    Save SIP
                  </button>
                </div>
              )}
            </div>
          )}

          {tab === 'goals' && (
            <div className="space-y-2.5">
              <p className="text-xs text-ink-soft">
                Link this investment to a savings goal. Its value counts towards the goal.
              </p>
              {compatibleGoals.length === 0 ? (
                <p className="py-4 text-center text-xs text-ink-soft">
                  No goals in {currency} yet.
                </p>
              ) : (
                <div className="divide-y divide-outline/70 rounded-2xl border border-outline">
                  {compatibleGoals.map((goal) => {
                    const isLinkedHere = goal.investment_account_id === account.id
                    return (
                      <div key={goal.id} className="flex items-center justify-between gap-2 p-3 text-xs">
                        <div className="flex min-w-0 items-center gap-2">
                          <Flag className={`h-4 w-4 shrink-0 ${isLinkedHere ? 'text-violet-accent' : 'text-ink-soft'}`} />
                          <div className="min-w-0">
                            <p className="truncate font-semibold text-ink">{goal.name}</p>
                            <p className="text-[11px] text-ink-soft">
                              Target {money0(goal.target_amount_minor, goal.currency_code)}
                              {goal.investment_account_id && !isLinkedHere ? ' · Linked elsewhere' : ''}
                            </p>
                          </div>
                        </div>
                        {canEdit && (
                          <button
                            type="button"
                            disabled={busy}
                            onClick={() => void handleToggleGoalLink(goal, !isLinkedHere)}
                            className={`inline-flex shrink-0 items-center gap-1 rounded-full px-3 py-1 text-[11px] font-semibold ${
                              isLinkedHere
                                ? 'border border-red-200 bg-red-50 text-negative hover:bg-red-100'
                                : 'border border-outline bg-white text-violet-accent hover:bg-violet-50'
                            }`}
                          >
                            {isLinkedHere ? <Unlink className="h-3 w-3" /> : <Link2 className="h-3 w-3" />}
                            {isLinkedHere ? 'Unlink' : 'Link'}
                          </button>
                        )}
                      </div>
                    )
                  })}
                </div>
              )}
            </div>
          )}

          {tab === 'settings' && (
            <div className="space-y-3 text-xs">
              <div className="grid grid-cols-2 gap-3">
                <div>
                  <label className="mb-1 block font-semibold text-ink-soft">Asset type</label>
                  <select
                    value={dType}
                    onChange={(e) => setDType(e.target.value as InvestmentAssetType)}
                    disabled={!canEdit}
                    className="input-surface text-xs"
                  >
                    {ASSET_TYPES.map((t) => (
                      <option key={t} value={t}>{assetTypeLabel(t)}</option>
                    ))}
                  </select>
                </div>
                <div>
                  <label className="mb-1 block font-semibold text-ink-soft">Institution</label>
                  <input
                    type="text"
                    value={dInst}
                    onChange={(e) => setDInst(e.target.value)}
                    disabled={!canEdit}
                    className="input-surface text-xs"
                  />
                </div>
              </div>

              {isInterestType(dType) && (
                <div className="space-y-2.5 rounded-2xl bg-canvas/60 p-3.5">
                  <p className="font-bold text-ink">Auto-value by interest rate</p>
                  <div className="grid grid-cols-3 gap-2">
                    <input
                      type="text"
                      inputMode="decimal"
                      value={dRate}
                      onChange={(e) => setDRate(e.target.value)}
                      placeholder="Rate %"
                      disabled={!canEdit}
                      className="input-surface text-xs"
                    />
                    <select
                      value={dComp}
                      onChange={(e) => setDComp(e.target.value as InvestmentCompounding)}
                      disabled={!canEdit}
                      className="input-surface text-xs"
                    >
                      {COMPOUNDING_OPTIONS.map((c) => (
                        <option key={c} value={c}>{compoundingLabel(c)}</option>
                      ))}
                    </select>
                    <input
                      type="date"
                      value={dMaturity}
                      onChange={(e) => setDMaturity(e.target.value)}
                      disabled={!canEdit}
                      className="input-surface text-xs"
                    />
                  </div>
                </div>
              )}

              {dType === 'mutual_funds' && (
                <div className="space-y-2.5 rounded-2xl bg-canvas/60 p-3.5">
                  <p className="font-bold text-ink">Mutual fund NAV tracking (AMFI)</p>
                  {canEdit && (
                    <div className="flex gap-2">
                      <input
                        type="text"
                        value={mfQuery}
                        onChange={(e) => setMfQuery(e.target.value)}
                        placeholder="Search scheme name (min 3 chars)"
                        className="input-surface text-xs"
                      />
                      <button
                        type="button"
                        disabled={mfBusy}
                        onClick={() => void handleSearchMf()}
                        className="inline-flex shrink-0 items-center gap-1 rounded-full border border-outline bg-white px-3 py-1.5 font-semibold text-violet-accent hover:bg-violet-50"
                      >
                        {mfBusy ? <Loader2 className="h-3.5 w-3.5 animate-spin" /> : <Search className="h-3.5 w-3.5" />}
                        Search
                      </button>
                    </div>
                  )}
                  {mfResults.length > 0 && (
                    <div className="max-h-36 overflow-y-auto rounded-xl border border-outline bg-white divide-y divide-outline/60">
                      {mfResults.map((s) => (
                        <button
                          key={s.code}
                          type="button"
                          onClick={() => {
                            setDSchemeCode(s.code)
                            setDSchemeName(s.name)
                            setMfResults([])
                          }}
                          className="w-full px-3 py-2 text-left text-[11px] hover:bg-violet-50"
                        >
                          <p className="font-semibold text-ink">{s.name}</p>
                          <p className="text-ink-soft">Code: {s.code}</p>
                        </button>
                      ))}
                    </div>
                  )}
                  <div className="grid grid-cols-3 gap-2">
                    <input
                      type="text"
                      value={dSchemeCode}
                      onChange={(e) => setDSchemeCode(e.target.value)}
                      placeholder="AMFI code"
                      disabled={!canEdit}
                      className="input-surface text-xs"
                    />
                    <input
                      type="text"
                      inputMode="decimal"
                      value={dUnits}
                      onChange={(e) => setDUnits(e.target.value)}
                      placeholder="Units held"
                      disabled={!canEdit}
                      className="input-surface text-xs"
                    />
                    <input
                      type="text"
                      value={dSchemeName}
                      onChange={(e) => setDSchemeName(e.target.value)}
                      placeholder="Scheme name"
                      disabled={!canEdit}
                      className="input-surface text-xs"
                    />
                  </div>
                </div>
              )}

              <div>
                <label className="mb-1 block font-semibold text-ink-soft">Notes</label>
                <textarea
                  rows={2}
                  value={dNotes}
                  onChange={(e) => setDNotes(e.target.value)}
                  disabled={!canEdit}
                  className="input-surface text-xs"
                />
              </div>

              {canEdit && (
                <button
                  type="button"
                  disabled={busy}
                  onClick={() => void handleSaveDetails()}
                  className="btn-gradient rounded-full px-4 py-2 text-xs font-semibold"
                >
                  Save details
                </button>
              )}
            </div>
          )}
        </div>
      </aside>
    </div>
  )
}
