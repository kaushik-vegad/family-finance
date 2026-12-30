import { useQuery, useQueryClient } from '@tanstack/react-query'
import { AlertCircle, CheckCircle2, Flame, Save } from 'lucide-react'
import { useEffect, useMemo, useState } from 'react'
import { useAuth } from '../contexts/AuthContext'
import { useWorkspace, workspaceQueryKeys } from '../contexts/WorkspaceContext'
import type { RecurringRow } from '../lib/analyticsRules'
import type { PlanScope } from '../lib/database.types'
import { parseIsoDateParts, todayIstIso } from '../lib/dateUtils'
import {
  buildFirePath,
  formatShortFireMoney,
  formatTimeToFire,
  projectFire,
  validateFireInputs,
  type FireInputs,
  type FirePlanRow,
} from '../lib/fireMath'
import { formatMoney } from '../lib/moneyFormat'
import { supabase } from '../lib/supabase'
import { useWorkspaceAccounts, useWorkspaceTransactions } from '../lib/workspaceData'

function shiftMonth(year: number, month: number, deltaMonths: number): { year: number; month: number } {
  const total = year * 12 + (month - 1) + deltaMonths
  return { year: Math.floor(total / 12), month: ((total % 12) + 12) % 12 + 1 }
}

function minorToInput(minor: number): string {
  return (minor / 100).toFixed(2)
}

function parseMinor(raw: string): number {
  const value = Number.parseFloat(raw.trim().replace(/,/g, ''))
  if (!Number.isFinite(value) || value <= 0) return 0
  return Math.round(value * 100)
}

function parsePercent(raw: string): number {
  const value = Number.parseFloat(raw.trim())
  return Number.isFinite(value) ? value : 0
}

function readStoredAge(workspaceId: string): string {
  try {
    return window.localStorage.getItem(`fire_age_${workspaceId}`) ?? ''
  } catch {
    return ''
  }
}

function writeStoredAge(workspaceId: string, raw: string): void {
  try {
    const trimmed = raw.trim()
    if (!trimmed) window.localStorage.removeItem(`fire_age_${workspaceId}`)
    else window.localStorage.setItem(`fire_age_${workspaceId}`, trimmed)
  } catch {
    // Ignore storage errors.
  }
}

export function FirePlanningPage() {
  const { user } = useAuth()
  const { activeWorkspace, memberRole } = useWorkspace()
  const workspaceId = activeWorkspace?.id
  const currency = activeWorkspace?.base_currency ?? 'INR'
  const queryClient = useQueryClient()
  const todayIso = useMemo(() => todayIstIso(), [])

  const canWrite = memberRole === 'owner' || memberRole === 'admin' || memberRole === 'member'
  const defaultScope: PlanScope =
    activeWorkspace?.workspace_type === 'personal' ? 'personal' : 'family'

  const [planScope, setPlanScope] = useState<PlanScope>(defaultScope)
  const [expensesText, setExpensesText] = useState('0.00')
  const [corpusText, setCorpusText] = useState('0.00')
  const [investingText, setInvestingText] = useState('0.00')
  const [returnText, setReturnText] = useState('8')
  const [inflationText, setInflationText] = useState('6')
  const [withdrawalText, setWithdrawalText] = useState('4')
  const [stepUpText, setStepUpText] = useState('0')
  const [ageText, setAgeText] = useState(() => (workspaceId ? readStoredAge(workspaceId) : ''))
  const [autoFields, setAutoFields] = useState<Set<'spending' | 'invested' | 'investing'>>(
    () => new Set(),
  )
  const [saving, setSaving] = useState(false)
  const [message, setMessage] = useState<string | null>(null)
  const [error, setError] = useState<string | null>(null)

  useEffect(() => {
    setPlanScope(defaultScope)
    if (workspaceId) setAgeText(readStoredAge(workspaceId))
  }, [defaultScope, workspaceId])

  const accountsQuery = useWorkspaceAccounts(workspaceId)
  const txQuery = useWorkspaceTransactions(workspaceId)

  const plansQuery = useQuery<FirePlanRow[]>({
    queryKey: ['fire-plans', workspaceId ?? ''],
    enabled: Boolean(supabase && workspaceId),
    queryFn: async () => {
      if (!supabase || !workspaceId) return []
      const { data, error: queryErr } = await supabase
        .from('fire_plans')
        .select(
          'id, household_id, currency_code, monthly_expenses_minor, current_corpus_minor, monthly_investment_minor, expected_return_percent, inflation_percent, withdrawal_rate_percent, annual_investment_step_up_percent, created_by, created_at, updated_at, plan_scope, owner_user_id',
        )
        .eq('household_id', workspaceId)
        .order('currency_code', { ascending: true })
        .limit(100)
      if (queryErr) throw queryErr
      return data ?? []
    },
  })

  const recurringQuery = useQuery<RecurringRow[]>({
    queryKey: workspaceQueryKeys.recurring(workspaceId ?? ''),
    enabled: Boolean(supabase && workspaceId),
    queryFn: async () => {
      if (!supabase || !workspaceId) return []
      const { data, error: recErr } = await supabase
        .from('recurring_transactions')
        .select(
          'id, household_id, transaction_type, account_id, transfer_account_id, amount_minor, currency_code, category_name, description, frequency, interval_count, start_date, end_date, next_due_date, anchor_day, auto_post, is_active, step_up_bps, step_up_minor, step_up_from, created_by, created_at, updated_at',
        )
        .eq('household_id', workspaceId)
        .eq('is_active', true)
        .eq('transaction_type', 'transfer')
      if (recErr) throw recErr
      return data ?? []
    },
  })

  const currentPlan = useMemo(() => {
    const plans = plansQuery.data ?? []
    return (
      plans.find((p) => p.currency_code === currency && (p.plan_scope ?? 'family') === planScope) ??
      null
    )
  }, [currency, planScope, plansQuery.data])

  const dataSuggestions = useMemo(() => {
    const accounts = accountsQuery.data ?? []
    const investments = accounts.filter(
      (a) => a.account_type === 'investment' && a.currency_code === currency,
    )
    const investmentIds = new Set(investments.map((a) => a.id))
    const investedMinor = investments.reduce((s, a) => s + a.current_balance_minor, 0)

    let investingMinor = 0
    for (const r of recurringQuery.data ?? []) {
      if (!r.transfer_account_id || !investmentIds.has(r.transfer_account_id)) continue
      const every = Math.max(1, Math.min(100, r.interval_count || 1))
      if (r.frequency === 'weekly') investingMinor += Math.round((r.amount_minor * 52) / 12 / every)
      else if (r.frequency === 'yearly') investingMinor += Math.round(r.amount_minor / 12 / every)
      else investingMinor += Math.round(r.amount_minor / every)
    }

    const { year, month } = parseIsoDateParts(todayIso)
    const pad = (n: number) => String(n).padStart(2, '0')
    const startShift = shiftMonth(year, month, -6)
    const startIso = `${startShift.year}-${pad(startShift.month)}-01`
    const endIso = `${year}-${pad(month)}-01`
    const transactions = txQuery.data?.transactions ?? []
    const reversedIds = txQuery.data?.reversedIds ?? new Set<string>()
    let spendTotal = 0
    const monthsSeen = new Set<string>()
    for (const tx of transactions) {
      if (tx.transaction_type !== 'expense' || tx.currency_code !== currency) continue
      if (tx.reversal_of_id !== null || reversedIds.has(tx.id)) continue
      if (tx.transaction_date < startIso || tx.transaction_date >= endIso) continue
      spendTotal += tx.amount_minor
      monthsSeen.add(tx.transaction_date.slice(0, 7))
    }
    const spendingMinor = monthsSeen.size === 0 ? 0 : Math.trunc(spendTotal / monthsSeen.size)

    return { spendingMinor, investedMinor, investingMinor }
  }, [accountsQuery.data, currency, recurringQuery.data, todayIso, txQuery.data])

  useEffect(() => {
    const nextAuto = new Set<'spending' | 'invested' | 'investing'>()
    const expSaved = currentPlan?.monthly_expenses_minor ?? 0
    const corpSaved = currentPlan?.current_corpus_minor ?? 0
    const invSaved = currentPlan?.monthly_investment_minor ?? 0

    if (expSaved === 0 && dataSuggestions.spendingMinor > 0) {
      setExpensesText(minorToInput(dataSuggestions.spendingMinor))
      nextAuto.add('spending')
    } else {
      setExpensesText(minorToInput(expSaved))
    }

    if (corpSaved === 0 && dataSuggestions.investedMinor > 0) {
      setCorpusText(minorToInput(dataSuggestions.investedMinor))
      nextAuto.add('invested')
    } else {
      setCorpusText(minorToInput(corpSaved))
    }

    if (invSaved === 0 && dataSuggestions.investingMinor > 0) {
      setInvestingText(minorToInput(dataSuggestions.investingMinor))
      nextAuto.add('investing')
    } else {
      setInvestingText(minorToInput(invSaved))
    }

    setReturnText(String(currentPlan?.expected_return_percent ?? 8))
    setInflationText(String(currentPlan?.inflation_percent ?? 6))
    setWithdrawalText(String(currentPlan?.withdrawal_rate_percent ?? 4))
    setStepUpText(String(currentPlan?.annual_investment_step_up_percent ?? 0))
    setAutoFields(nextAuto)
  }, [currentPlan, dataSuggestions])

  const inputs: FireInputs = useMemo(
    () => ({
      monthlyExpensesMinor: parseMinor(expensesText),
      currentCorpusMinor: parseMinor(corpusText),
      monthlyInvestmentMinor: parseMinor(investingText),
      expectedReturnPercent: parsePercent(returnText),
      inflationPercent: parsePercent(inflationText),
      withdrawalRatePercent: parsePercent(withdrawalText),
      annualStepUpPercent: parsePercent(stepUpText),
    }),
    [corpusText, expensesText, inflationText, investingText, returnText, stepUpText, withdrawalText],
  )

  const projection = useMemo(() => projectFire(inputs), [inputs])
  const pathPoints = useMemo(() => buildFirePath(inputs), [inputs])

  const currentAge = Number.parseInt(ageText.trim(), 10)
  const fireAge =
    Number.isFinite(currentAge) && currentAge > 0 && projection?.monthsToFire != null
      ? currentAge + Math.round(projection.monthsToFire / 12)
      : null

  const fireYear =
    projection?.monthsToFire != null
      ? parseIsoDateParts(todayIso).year + Math.floor((parseIsoDateParts(todayIso).month - 1 + projection.monthsToFire) / 12)
      : null

  const handleSave = async () => {
    if (!supabase || !workspaceId || !user) return
    if (!canWrite) {
      setError('Viewers can view FIRE plans but cannot edit them.')
      return
    }
    const validationError = validateFireInputs(inputs)
    if (validationError) {
      setError(validationError)
      setMessage(null)
      return
    }
    setSaving(true)
    setError(null)
    setMessage(null)

    const payload = {
      monthly_expenses_minor: autoFields.has('spending') ? 0 : inputs.monthlyExpensesMinor,
      current_corpus_minor: autoFields.has('invested') ? 0 : inputs.currentCorpusMinor,
      monthly_investment_minor: autoFields.has('investing') ? 0 : inputs.monthlyInvestmentMinor,
      expected_return_percent: inputs.expectedReturnPercent,
      inflation_percent: inputs.inflationPercent,
      withdrawal_rate_percent: inputs.withdrawalRatePercent,
      annual_investment_step_up_percent: inputs.annualStepUpPercent,
    }

    try {
      if (!currentPlan) {
        const { error: insertErr } = await supabase.from('fire_plans').insert({
          ...payload,
          household_id: workspaceId,
          currency_code: currency,
          created_by: user.id,
          plan_scope: planScope,
          owner_user_id: planScope === 'personal' ? user.id : null,
        })
        if (insertErr) throw insertErr
      } else {
        const { error: updateErr } = await supabase
          .from('fire_plans')
          .update({
            ...payload,
            updated_at: new Date().toISOString(),
          })
          .eq('id', currentPlan.id)
          .eq('household_id', workspaceId)
        if (updateErr) throw updateErr
      }
      await queryClient.invalidateQueries({ queryKey: ['fire-plans', workspaceId] })
      setMessage('FIRE plan saved.')
    } catch (err) {
      setError(err instanceof Error ? err.message : 'Could not save the FIRE plan.')
    } finally {
      setSaving(false)
    }
  }

  const clearAuto = (field: 'spending' | 'invested' | 'investing') => {
    if (!autoFields.has(field)) return
    const next = new Set(autoFields)
    next.delete(field)
    setAutoFields(next)
  }

  const svgW = 760
  const svgH = 240
  const padL = 74
  const padR = 20
  const padT = 20
  const padB = 34
  const plotW = svgW - padL - padR
  const plotH = svgH - padT - padB
  const maxY = Math.max(
    1,
    ...pathPoints.map((p) => Math.max(p.corpusMinor, p.targetMinor)),
  )
  const xFor = (i: number) =>
    pathPoints.length <= 1 ? padL : padL + (i / (pathPoints.length - 1)) * plotW
  const yFor = (v: number) => padT + ((maxY - v) / maxY) * plotH
  const corpusPath = pathPoints
    .map((p, i) => `${i === 0 ? 'M' : 'L'} ${xFor(i).toFixed(1)} ${yFor(p.corpusMinor).toFixed(1)}`)
    .join(' ')
  const targetPath = pathPoints
    .map((p, i) => `${i === 0 ? 'M' : 'L'} ${xFor(i).toFixed(1)} ${yFor(p.targetMinor).toFixed(1)}`)
    .join(' ')

  return (
    <div className="space-y-6">
      <div className="flex flex-wrap items-end justify-between gap-4">
        <div>
          <h1 className="text-2xl font-bold tracking-tight text-ink">FIRE Planning</h1>
          <p className="mt-1 text-sm text-ink-soft">
            Estimate when work becomes optional using your live spending, investments, and SIPs.
          </p>
        </div>

        <div className="flex flex-wrap items-center gap-2">
          {activeWorkspace?.workspace_type !== 'personal' && (
            <div className="inline-flex rounded-full border border-outline bg-white p-1">
              {(['family', 'personal'] as PlanScope[]).map((scope) => (
                <button
                  key={scope}
                  type="button"
                  onClick={() => setPlanScope(scope)}
                  className={`rounded-full px-3.5 py-1 text-xs font-semibold capitalize ${
                    planScope === scope
                      ? 'gradient-primary text-white'
                      : 'text-ink-soft hover:text-ink'
                  }`}
                >
                  {scope}
                </button>
              ))}
            </div>
          )}

          <button
            type="button"
            disabled={saving || !canWrite}
            onClick={() => void handleSave()}
            className="btn-gradient inline-flex items-center gap-1.5 rounded-full px-4 py-2 text-sm font-semibold disabled:opacity-50"
          >
            <Save className="h-4 w-4" />
            <span>{saving ? 'Saving...' : 'Save plan'}</span>
          </button>
        </div>
      </div>

      {message && (
        <div className="flex items-center gap-2 rounded-2xl border border-green-200 bg-green-50 px-4 py-3 text-sm text-positive">
          <CheckCircle2 className="h-4 w-4 shrink-0" />
          <span>{message}</span>
        </div>
      )}

      {error && (
        <div className="flex items-center gap-2 rounded-2xl border border-red-200 bg-red-50 px-4 py-3 text-sm text-negative">
          <AlertCircle className="h-4 w-4 shrink-0" />
          <span>{error}</span>
        </div>
      )}

      {/* Inputs (left) + sticky Results & Chart (right) */}
      <div className="grid gap-6 lg:grid-cols-12">
        <div className="card-surface space-y-4 p-6 lg:col-span-5">
          <h2 className="text-base font-bold text-ink">Assumptions</h2>

          <label className="block space-y-1">
            <div className="flex justify-between text-xs font-semibold text-ink-soft">
              <span>Monthly expenses ({currency})</span>
              {autoFields.has('spending') && <span className="text-violet-accent">Auto (6m avg)</span>}
            </div>
            <input
              type="text"
              inputMode="decimal"
              disabled={!canWrite}
              value={expensesText}
              onChange={(e) => {
                clearAuto('spending')
                setExpensesText(e.target.value)
              }}
              className="input-surface py-2 text-sm"
            />
          </label>

          <label className="block space-y-1">
            <div className="flex justify-between text-xs font-semibold text-ink-soft">
              <span>Current invested corpus ({currency})</span>
              {autoFields.has('invested') && <span className="text-violet-accent">Auto (live)</span>}
            </div>
            <input
              type="text"
              inputMode="decimal"
              disabled={!canWrite}
              value={corpusText}
              onChange={(e) => {
                clearAuto('invested')
                setCorpusText(e.target.value)
              }}
              className="input-surface py-2 text-sm"
            />
          </label>

          <label className="block space-y-1">
            <div className="flex justify-between text-xs font-semibold text-ink-soft">
              <span>Monthly investment ({currency})</span>
              {autoFields.has('investing') && <span className="text-violet-accent">Auto (SIPs)</span>}
            </div>
            <input
              type="text"
              inputMode="decimal"
              disabled={!canWrite}
              value={investingText}
              onChange={(e) => {
                clearAuto('investing')
                setInvestingText(e.target.value)
              }}
              className="input-surface py-2 text-sm"
            />
          </label>

          <div className="grid grid-cols-2 gap-3">
            <label className="block space-y-1">
              <span className="text-xs font-semibold text-ink-soft">Return (% p.a.)</span>
              <input
                type="text"
                inputMode="decimal"
                disabled={!canWrite}
                value={returnText}
                onChange={(e) => setReturnText(e.target.value)}
                className="input-surface py-2 text-sm"
              />
            </label>
            <label className="block space-y-1">
              <span className="text-xs font-semibold text-ink-soft">Inflation (% p.a.)</span>
              <input
                type="text"
                inputMode="decimal"
                disabled={!canWrite}
                value={inflationText}
                onChange={(e) => setInflationText(e.target.value)}
                className="input-surface py-2 text-sm"
              />
            </label>
            <label className="block space-y-1">
              <span className="text-xs font-semibold text-ink-soft">Withdrawal (%)</span>
              <input
                type="text"
                inputMode="decimal"
                disabled={!canWrite}
                value={withdrawalText}
                onChange={(e) => setWithdrawalText(e.target.value)}
                className="input-surface py-2 text-sm"
              />
            </label>
            <label className="block space-y-1">
              <span className="text-xs font-semibold text-ink-soft">Step-up (% / yr)</span>
              <input
                type="text"
                inputMode="decimal"
                disabled={!canWrite}
                value={stepUpText}
                onChange={(e) => setStepUpText(e.target.value)}
                className="input-surface py-2 text-sm"
              />
            </label>
          </div>

          <label className="block space-y-1">
            <span className="text-xs font-semibold text-ink-soft">Your current age (optional)</span>
            <input
              type="number"
              min={1}
              max={110}
              value={ageText}
              onChange={(e) => {
                setAgeText(e.target.value)
                if (workspaceId) writeStoredAge(workspaceId, e.target.value)
              }}
              placeholder="e.g. 32"
              className="input-surface py-2 text-sm"
            />
          </label>
        </div>

        <div className="space-y-5 lg:col-span-7 lg:sticky lg:top-20 lg:self-start">
          {/* Result hero cards */}
          <div className="grid gap-4 sm:grid-cols-3">
            <div className="gradient-primary-deep rounded-3xl p-5 text-white shadow-lg">
              <div className="flex items-center gap-2 text-[11px] font-semibold uppercase tracking-wider text-white/80">
                <Flame className="h-4 w-4" />
                <span>Time to FIRE</span>
              </div>
              <p className="mt-2 text-2xl font-bold">
                {projection ? formatTimeToFire(projection.monthsToFire) : '—'}
              </p>
              {fireYear !== null && (
                <p className="mt-1 text-xs text-white/85">
                  Around {fireYear}
                  {fireAge !== null ? ` (age ~${fireAge})` : ''}
                </p>
              )}
            </div>

            <div className="card-surface p-5">
              <p className="text-xs font-semibold text-ink-soft">Target corpus (today)</p>
              <p className="mt-2 text-2xl font-bold text-ink">
                {projection ? formatShortFireMoney(projection.targetTodayMinor, currency) : '—'}
              </p>
              {projection?.targetAtFireMinor != null && projection.monthsToFire !== 0 && (
                <p className="mt-1 text-xs text-ink-soft">
                  At FIRE: {formatShortFireMoney(projection.targetAtFireMinor, currency)}
                </p>
              )}
            </div>

            <div className="card-surface p-5">
              <p className="text-xs font-semibold text-ink-soft">Current progress</p>
              <p className="mt-2 text-2xl font-bold text-violet-accent">
                {projection ? `${(projection.progress * 100).toFixed(1)}%` : '—'}
              </p>
              <div className="mt-3 h-2 overflow-hidden rounded-full bg-canvas">
                <div
                  className="gradient-primary h-full rounded-full transition-all"
                  style={{ width: `${Math.min(100, (projection?.progress ?? 0) * 100)}%` }}
                />
              </div>
            </div>
          </div>

          <div className="card-surface space-y-4 p-6">
            <div className="flex flex-wrap items-center justify-between gap-2">
              <div>
                <h2 className="text-base font-bold text-ink">Projected corpus vs target</h2>
                <p className="text-xs text-ink-soft">
                  Nominal growth with inflation-adjusted FIRE number.
                </p>
              </div>
              <div className="flex items-center gap-4 text-xs font-semibold">
                <span className="inline-flex items-center gap-1.5 text-violet-accent">
                  <span className="h-2.5 w-2.5 rounded-full bg-violet-accent" />
                  Projected corpus
                </span>
                <span className="inline-flex items-center gap-1.5 text-pink-text">
                  <span className="h-2.5 w-2.5 rounded-full bg-pink-accent" />
                  FIRE target
                </span>
              </div>
            </div>

            {pathPoints.length === 0 ? (
              <div className="py-12 text-center text-sm text-ink-soft">
                Enter positive monthly expenses and withdrawal rate to see the projection chart.
              </div>
            ) : (
              <div className="overflow-x-auto">
                <svg viewBox={`0 0 ${svgW} ${svgH}`} className="h-60 w-full min-w-[460px]">
                  {[0, 0.25, 0.5, 0.75, 1].map((t) => {
                    const v = t * maxY
                    const y = yFor(v)
                    return (
                      <g key={t}>
                        <line x1={padL} x2={svgW - padR} y1={y} y2={y} stroke="#e6e5f6" strokeWidth="1" />
                        <text x={padL - 8} y={y + 4} textAnchor="end" fontSize="11" fill="#4b4a74">
                          {formatShortFireMoney(v, currency)}
                        </text>
                      </g>
                    )
                  })}
                  <path
                    d={targetPath}
                    fill="none"
                    stroke="#ec4899"
                    strokeWidth="2"
                    strokeDasharray="6 4"
                  />
                  <path
                    d={corpusPath}
                    fill="none"
                    stroke="#6d28d9"
                    strokeWidth="2.5"
                    strokeLinejoin="round"
                  />
                  <text x={padL} y={svgH - 10} fontSize="10" fill="#4b4a74">
                    Now
                  </text>
                  <text x={svgW - padR} y={svgH - 10} textAnchor="end" fontSize="10" fill="#4b4a74">
                    +{pathPoints[pathPoints.length - 1]?.yearOffset ?? 0} yrs
                  </text>
                </svg>
              </div>
            )}

            {projection && projection.monthsToFire !== 0 && (
              <div className="grid gap-3 border-t border-outline pt-4 sm:grid-cols-3">
                {[500000, 1000000, 2500000].map((extra) => {
                  const faster = projectFire(inputs, extra)
                  return (
                    <div key={extra} className="rounded-2xl bg-canvas/70 px-4 py-3">
                      <p className="text-xs font-medium text-ink-soft">
                        +{formatMoney(extra, currency, { decimalDigits: 0 })}/mo
                      </p>
                      <p className="mt-0.5 text-sm font-bold text-ink">
                        {faster ? formatTimeToFire(faster.monthsToFire) : '—'}
                      </p>
                    </div>
                  )
                })}
              </div>
            )}
          </div>
        </div>
      </div>
    </div>
  )
}
