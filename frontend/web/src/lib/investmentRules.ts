import { useQuery } from '@tanstack/react-query'
import { workspaceQueryKeys } from '../contexts/WorkspaceContext'
import type {
  Database,
  InvestmentAssetType,
  InvestmentCompounding,
} from './database.types'
import { addMonthsClampedIso, daysBetweenIso, parseIsoDateParts, shiftIsoDate, todayIstIso } from './dateUtils'
import type { RecurringRow } from './recurringRules'
import { supabase } from './supabase'
import { fetchAllPages } from './transactionQueries'

export type InvestmentDetailsRow = Database['public']['Tables']['investment_details']['Row']
export type InvestmentValuationRow = Database['public']['Tables']['investment_valuations']['Row']
export type SavingsGoalSummary = Pick<
  Database['public']['Tables']['savings_goals']['Row'],
  'id' | 'name' | 'currency_code' | 'target_amount_minor' | 'current_amount_minor' | 'investment_account_id' | 'status' | 'plan_scope' | 'owner_user_id'
>

export const ASSET_TYPES: readonly InvestmentAssetType[] = [
  'stocks',
  'mutual_funds',
  'fixed_deposit',
  'recurring_deposit',
  'ppf_epf_nps',
  'gold',
  'bonds',
  'real_estate',
  'crypto',
  'other',
]

export const COMPOUNDING_OPTIONS: readonly InvestmentCompounding[] = [
  'simple',
  'monthly',
  'quarterly',
  'half_yearly',
  'yearly',
]

export function assetTypeLabel(type?: string | null): string {
  switch (type) {
    case 'stocks':
      return 'Stocks'
    case 'mutual_funds':
      return 'Mutual funds'
    case 'fixed_deposit':
      return 'Fixed deposits'
    case 'recurring_deposit':
      return 'Recurring deposits'
    case 'ppf_epf_nps':
      return 'PPF / EPF / NPS'
    case 'gold':
      return 'Gold'
    case 'bonds':
      return 'Bonds'
    case 'real_estate':
      return 'Real estate'
    case 'crypto':
      return 'Crypto'
    default:
      return 'Other'
  }
}

export function compoundingLabel(value?: string | null): string {
  switch (value) {
    case 'simple':
      return 'Simple interest'
    case 'monthly':
      return 'Compounded monthly'
    case 'quarterly':
      return 'Compounded quarterly'
    case 'half_yearly':
      return 'Compounded half-yearly'
    case 'yearly':
      return 'Compounded yearly'
    default:
      return 'Compounded quarterly'
  }
}

export function periodsPerYear(compounding?: string | null): number {
  switch (compounding) {
    case 'simple':
      return 0
    case 'monthly':
      return 12
    case 'half_yearly':
      return 2
    case 'yearly':
      return 1
    default:
      return 4
  }
}

export function isInterestType(assetType?: string | null): boolean {
  return (
    assetType === 'fixed_deposit' ||
    assetType === 'recurring_deposit' ||
    assetType === 'ppf_epf_nps' ||
    assetType === 'bonds'
  )
}

export interface InvestmentFlow {
  date: string
  amountMinor: number
}

export interface HoldingTransfer {
  date: string
  amountMinor: number
}

export interface Valuation {
  accountId: string
  date: string
  valueMinor: number
}

export interface HoldingStats {
  investedMinor: number
  withdrawnMinor: number
  valueMinor: number | null
  valueDate: string | null
  gainMinor: number | null
  returnFraction: number | null
  xirr: number | null
  flows: InvestmentFlow[]
  newerFlowsCount: number
  newerNetMinor: number
  netInvestedMinor: number
  currentMinor: number
  hasValue: boolean
}

export interface PortfolioStats {
  currentMinor: number
  netInvestedMinor: number
  gainMinor: number
  returnFraction: number | null
  xirr: number | null
  unvaluedCount: number
}

/**
 * Exact port of `xirr()` in frontend/app/lib/models/investment.dart.
 * 200-iteration bisection over [-0.99, 10.0], requiring >= 30 days and both inflows & outflows.
 */
export function xirr(flows: InvestmentFlow[]): number | null {
  if (flows.length < 2) return null
  let hasIn = false
  let hasOut = false
  let first = flows[0].date
  let last = flows[0].date
  for (const flow of flows) {
    if (flow.amountMinor < 0) hasIn = true
    if (flow.amountMinor > 0) hasOut = true
    if (flow.date < first) first = flow.date
    if (flow.date > last) last = flow.date
  }
  if (!hasIn || !hasOut) return null
  if (daysBetweenIso(first, last) < 30) return null

  const years = flows.map((flow) => daysBetweenIso(first, flow.date) / 365)
  const npv = (rate: number): number => {
    let total = 0
    for (let i = 0; i < flows.length; i++) {
      total += flows[i].amountMinor / Math.pow(1 + rate, years[i])
    }
    return total
  }

  let low = -0.99
  let high = 10.0
  let fLow = npv(low)
  const fHigh = npv(high)
  if (Number.isNaN(fLow) || Number.isNaN(fHigh) || (fLow > 0) === (fHigh > 0)) return null

  for (let i = 0; i < 200; i++) {
    const mid = (low + high) / 2
    const fMid = npv(mid)
    if ((fMid > 0) === (fLow > 0)) {
      low = mid
      fLow = fMid
    } else {
      high = mid
    }
  }
  return (low + high) / 2
}

export function computeHoldingStats(params: {
  openingMinor: number
  openingDate: string | null
  transfers: HoldingTransfer[]
  valuation: Valuation | null
  todayIso?: string
}): HoldingStats {
  const { openingMinor, openingDate, transfers, valuation, todayIso = todayIstIso() } = params
  const valueDate = valuation ? valuation.date.slice(0, 10) : null

  let invested = 0
  let withdrawn = 0
  let newerCount = 0
  let newerNet = 0
  const flows: InvestmentFlow[] = []

  let earliest: string | null = null
  for (const t of transfers) {
    const d = t.date.slice(0, 10)
    if (!earliest || d < earliest) earliest = d
  }

  if (openingMinor > 0) {
    const date = (openingDate ?? earliest ?? valueDate ?? todayIso).slice(0, 10)
    if (valueDate && date > valueDate) {
      newerCount++
      newerNet += openingMinor
    } else {
      invested += openingMinor
      flows.push({ date, amountMinor: -openingMinor })
    }
  }

  for (const t of transfers) {
    const date = t.date.slice(0, 10)
    if (valueDate && date > valueDate) {
      newerCount++
      newerNet += t.amountMinor
      continue
    }
    if (t.amountMinor > 0) {
      invested += t.amountMinor
      flows.push({ date, amountMinor: -t.amountMinor })
    } else if (t.amountMinor < 0) {
      withdrawn += -t.amountMinor
      flows.push({ date, amountMinor: -t.amountMinor })
    }
  }

  let gain: number | null = null
  let fraction: number | null = null
  let rate: number | null = null
  if (valuation && valueDate) {
    if (invested > 0 || withdrawn > 0) {
      gain = valuation.valueMinor + withdrawn - invested
      if (invested > 0) fraction = gain / invested
      flows.push({ date: valueDate, amountMinor: valuation.valueMinor })
      rate = xirr(flows)
    }
  }

  const netInvestedMinor = invested - withdrawn
  return {
    investedMinor: invested,
    withdrawnMinor: withdrawn,
    valueMinor: valuation ? valuation.valueMinor : null,
    valueDate,
    gainMinor: gain,
    returnFraction: fraction,
    xirr: rate,
    flows,
    newerFlowsCount: newerCount,
    newerNetMinor: newerNet,
    netInvestedMinor,
    currentMinor: valuation ? valuation.valueMinor : netInvestedMinor,
    hasValue: valuation !== null,
  }
}

export function combinePortfolioStats(stats: HoldingStats[]): PortfolioStats {
  let current = 0
  let net = 0
  let gain = 0
  let investedValued = 0
  let unvalued = 0
  const flows: InvestmentFlow[] = []

  for (const s of stats) {
    current += s.currentMinor
    net += s.netInvestedMinor
    if (s.hasValue) {
      gain += s.gainMinor ?? 0
      investedValued += s.investedMinor
      flows.push(...s.flows)
    } else {
      unvalued++
    }
  }

  return {
    currentMinor: current,
    netInvestedMinor: net,
    gainMinor: gain,
    returnFraction: investedValued > 0 ? gain / investedValued : null,
    xirr: xirr(flows),
    unvaluedCount: unvalued,
  }
}

export function percentLabel(fraction: number, decimals = 1): string {
  const value = fraction * 100
  const text = Math.abs(value).toFixed(decimals)
  if (value > 0 && Number.parseFloat(text) > 0) return `+${text}%`
  if (value < 0 && Number.parseFloat(text) > 0) return `-${text}%`
  return `${text}%`
}

export function latestValuations(valuations: Valuation[]): Map<string, Valuation> {
  const latest = new Map<string, Valuation>()
  for (const v of valuations) {
    const existing = latest.get(v.accountId)
    if (!existing || v.date > existing.date) {
      latest.set(v.accountId, v)
    }
  }
  return latest
}

function growthFactor(years: number, rateBps: number, compounding?: string | null): number {
  if (years <= 0) return 1
  const rate = rateBps / 10000
  const periods = periodsPerYear(compounding)
  if (periods === 0) return 1 + rate * years
  return Math.pow(1 + rate / periods, periods * years)
}

/** Exact port of `accruedValueMinor()` in investment_auto.dart. */
export function accruedValueMinor(params: {
  openingMinor: number
  openingDate: string | null
  transfers: HoldingTransfer[]
  rateBps: number
  compounding: string | null
  maturityDate: string | null
  asOfIso?: string
}): number {
  const day = (params.asOfIso ?? todayIstIso()).slice(0, 10)
  const maturity = params.maturityDate ? params.maturityDate.slice(0, 10) : null
  const end = maturity && maturity < day ? maturity : day

  let total = 0
  const add = (amountMinor: number, fromIso: string) => {
    const start = fromIso.slice(0, 10)
    const years = end > start ? daysBetweenIso(start, end) / 365 : 0
    total += amountMinor * growthFactor(years, params.rateBps, params.compounding)
  }

  if (params.openingMinor !== 0) {
    if (!params.openingDate) {
      total += params.openingMinor
    } else if (params.openingDate.slice(0, 10) <= day) {
      add(params.openingMinor, params.openingDate)
    }
  }
  for (const t of params.transfers) {
    if (t.date.slice(0, 10) > day) continue
    add(t.amountMinor, t.date)
  }

  const rounded = Math.round(total)
  return rounded < 0 ? 0 : rounded
}

export function mutualFundValueMinor(units: number | null, nav: number | null): number | null {
  if (units === null || nav === null) return null
  if (units < 0 || nav <= 0 || Number.isNaN(units) || Number.isNaN(nav)) return null
  return Math.round(units * nav * 100)
}

export function parseNumber(raw: unknown): number | null {
  if (raw === null || raw === undefined) return null
  const n = Number.parseFloat(String(raw).replace(/,/g, '').trim())
  return Number.isFinite(n) ? n : null
}

/** Parses AMFI NAV date "09-12-2026" -> "2026-12-09". */
export function parseNavDate(text: string | null | undefined): string | null {
  if (!text) return null
  const parts = text.trim().split('-')
  if (parts.length !== 3) return null
  const day = Number.parseInt(parts[0], 10)
  const month = Number.parseInt(parts[1], 10)
  const year = Number.parseInt(parts[2], 10)
  if (!Number.isFinite(day) || !Number.isFinite(month) || !Number.isFinite(year)) return null
  if (month < 1 || month > 12 || day < 1 || day > 31 || year < 1990) return null
  return `${year}-${String(month).padStart(2, '0')}-${String(day).padStart(2, '0')}`
}

export interface SipPayment {
  sipId: string
  date: string
  amountMinor: number
  steppedUp: boolean
  fromAccountId: string
  toAccountId: string | null
}

/** Exact port of `upcomingSipPayments()` in sip_schedule.dart, matching DB trigger `apply_recurring_step_up`. */
export function upcomingSipPayments(sips: RecurringRow[], count = 6): SipPayment[] {
  const all: SipPayment[] = []
  for (const sip of sips) {
    if (!sip.is_active || sip.amount_minor <= 0) continue
    let date = sip.next_due_date
    let amount = Number(sip.amount_minor)
    const stepBase = sip.step_up_from ?? sip.start_date
    let nextStep = addMonthsClampedIso(stepBase, 12)
    const hasSteps = sip.step_up_bps !== null || sip.step_up_minor !== null
    const anchor = sip.anchor_day || parseIsoDateParts(sip.start_date).day

    for (let i = 0; i < count; i++) {
      if (sip.end_date && date > sip.end_date) break
      let stepped = false
      let guard = 0
      while (hasSteps && date >= nextStep && guard < 50) {
        if (sip.step_up_bps !== null) {
          amount = amount + Math.trunc((amount * sip.step_up_bps + 5000) / 10000)
        } else if (sip.step_up_minor !== null) {
          amount = amount + Number(sip.step_up_minor)
        }
        nextStep = addMonthsClampedIso(nextStep, 12)
        stepped = true
        guard++
      }
      all.push({
        sipId: sip.id,
        date,
        amountMinor: amount,
        steppedUp: stepped,
        fromAccountId: sip.account_id,
        toAccountId: sip.transfer_account_id,
      })
      date =
        sip.frequency === 'weekly'
          ? shiftIsoDate(date, 7 * sip.interval_count)
          : addMonthsClampedIso(
              date,
              sip.frequency === 'yearly' ? 12 * sip.interval_count : sip.interval_count,
              anchor,
            )
    }
  }
  all.sort((a, b) => a.date.localeCompare(b.date))
  return all.slice(0, count)
}

export interface FundScheme {
  code: string
  name: string
}

export interface FundNav {
  nav: number
  dateIso: string
}

const MF_API_BASE = 'https://api.mfapi.in/mf'

export async function searchMutualFunds(query: string): Promise<FundScheme[]> {
  const text = query.trim()
  if (text.length < 3) return []
  try {
    const res = await fetch(`${MF_API_BASE}/search?q=${encodeURIComponent(text)}`)
    if (!res.ok) return []
    const json: unknown = await res.json()
    if (!Array.isArray(json)) return []
    const result: FundScheme[] = []
    for (const item of json) {
      if (!item || typeof item !== 'object') continue
      const row = item as { schemeCode?: unknown; schemeName?: unknown }
      const code = row.schemeCode != null ? String(row.schemeCode) : ''
      const name = row.schemeName != null ? String(row.schemeName) : ''
      if (!code || !name) continue
      result.push({ code, name })
      if (result.length >= 30) break
    }
    return result
  } catch {
    return []
  }
}

export async function fetchLatestNav(schemeCode: string): Promise<FundNav | null> {
  if (!/^[0-9]{3,10}$/.test(schemeCode)) return null
  try {
    const res = await fetch(`${MF_API_BASE}/${schemeCode}/latest`)
    if (!res.ok) return null
    const json: unknown = await res.json()
    if (!json || typeof json !== 'object') return null
    const data = (json as { data?: unknown }).data
    if (!Array.isArray(data) || data.length === 0 || !data[0] || typeof data[0] !== 'object') {
      return null
    }
    const row = data[0] as { nav?: unknown; date?: unknown }
    const nav = parseNumber(row.nav)
    const dateIso = parseNavDate(row.date != null ? String(row.date) : null)
    if (nav === null || nav <= 0 || !dateIso) return null
    return { nav, dateIso }
  } catch {
    return null
  }
}

export function describeInvestmentError(error: unknown): string {
  const message =
    typeof error === 'object' && error !== null && 'message' in error
      ? String((error as { message: unknown }).message)
      : String(error)
  const lower = message.toLowerCase()
  if (
    lower.includes('pgrst202') ||
    lower.includes('pgrst205') ||
    lower.includes('schema cache') ||
    (lower.includes('relation') && lower.includes('does not exist')) ||
    lower.includes('could not find the')
  ) {
    return 'Investments are not set up on this database yet. The latest migration needs to be applied first.'
  }
  if (lower.includes('row-level security') || lower.includes('permission denied')) {
    return 'You do not have permission to do that. In a family workspace, only owners and admins can add investments.'
  }
  if (lower.includes('transfers must')) {
    return 'That account cannot be used here. Pick an account from the same workspace.'
  }
  return message
}

export interface WorkspaceInvestmentsPayload {
  details: InvestmentDetailsRow[]
  valuations: Valuation[]
  transfers: Record<string, HoldingTransfer[]>
  sips: RecurringRow[]
  goals: SavingsGoalSummary[]
}

export function useWorkspaceInvestments(workspaceId: string | undefined, investmentAccountIds: string[]) {
  const keyIds = investmentAccountIds.slice().sort().join(',')
  return useQuery<WorkspaceInvestmentsPayload>({
    queryKey: [...workspaceQueryKeys.investments(workspaceId ?? ''), keyIds],
    enabled: Boolean(supabase && workspaceId),
    queryFn: async () => {
      if (!supabase || !workspaceId) {
        return { details: [], valuations: [], transfers: {}, sips: [], goals: [] }
      }
      const client = supabase
      const [detailsRes, rawValuations, sipsRes, goalsRes] = await Promise.all([
        client.from('investment_details').select('*').eq('household_id', workspaceId),
        fetchAllPages(async (from, to) => {
          const { data, error } = await client
            .from('investment_valuations')
            .select('account_id, as_of_date, value_minor')
            .eq('household_id', workspaceId)
            .order('as_of_date', { ascending: false })
            .order('id', { ascending: true })
            .range(from, to)
          if (error) throw error
          return data ?? []
        }),
        client
          .from('recurring_transactions')
          .select('*')
          .eq('household_id', workspaceId)
          .eq('transaction_type', 'transfer'),
        client
          .from('savings_goals')
          .select('id, name, currency_code, target_amount_minor, current_amount_minor, investment_account_id, status, plan_scope, owner_user_id')
          .eq('household_id', workspaceId),
      ])

      if (detailsRes.error) throw detailsRes.error

      const valuations: Valuation[] = rawValuations.map((v) => ({
        accountId: v.account_id,
        date: v.as_of_date,
        valueMinor: Number(v.value_minor),
      }))

      const transfers: Record<string, HoldingTransfer[]> = {}
      if (investmentAccountIds.length > 0) {
        const wanted = new Set(investmentAccountIds)
        const idList = investmentAccountIds.join(',')
        const [reversals, txRows] = await Promise.all([
          fetchAllPages(async (from, to) => {
            const { data, error } = await client
              .from('transactions')
              .select('id, reversal_of_id')
              .eq('household_id', workspaceId)
              .not('reversal_of_id', 'is', null)
              .order('id', { ascending: true })
              .range(from, to)
            if (error) throw error
            return data ?? []
          }),
          fetchAllPages(async (from, to) => {
            const { data, error } = await client
              .from('transactions')
              .select('id, account_id, transfer_account_id, amount_minor, transaction_date, reversal_of_id')
              .eq('household_id', workspaceId)
              .eq('transaction_type', 'transfer')
              .or(`account_id.in.(${idList}),transfer_account_id.in.(${idList})`)
              .order('transaction_date', { ascending: true })
              .order('id', { ascending: true })
              .range(from, to)
            if (error) throw error
            return data ?? []
          }),
        ])
        const reversed = new Set<string>()
        for (const r of reversals) {
          if (r.reversal_of_id) reversed.add(r.reversal_of_id)
        }
        for (const row of txRows) {
          if (row.reversal_of_id || reversed.has(row.id)) continue
          const amt = Number(row.amount_minor)
          if (amt <= 0) continue
          if (row.transfer_account_id && wanted.has(row.transfer_account_id)) {
            ;(transfers[row.transfer_account_id] ??= []).push({
              date: row.transaction_date,
              amountMinor: amt,
            })
          }
          if (wanted.has(row.account_id)) {
            ;(transfers[row.account_id] ??= []).push({
              date: row.transaction_date,
              amountMinor: -amt,
            })
          }
        }
      }

      const invSet = new Set(investmentAccountIds)
      const sips = (sipsRes.data ?? []).filter(
        (r) => r.transfer_account_id && invSet.has(r.transfer_account_id),
      )

      return {
        details: detailsRes.data ?? [],
        valuations,
        transfers,
        sips,
        goals: goalsRes.data ?? [],
      }
    },
  })
}

export async function createInvestment(params: {
  householdId: string
  name: string
  assetType: InvestmentAssetType
  currency: string
  investedMinor: number
  openingDate: string | null
  institution: string | null
  notes: string | null
  valueMinor: number | null
  valueDate: string | null
}): Promise<string> {
  if (!supabase) throw new Error('Supabase is not configured.')
  const { data, error } = await supabase.rpc('create_investment', {
    p_household_id: params.householdId,
    p_name: params.name,
    p_asset_type: params.assetType,
    p_currency: params.currency,
    p_invested_minor: params.investedMinor,
    p_opening_date: params.openingDate,
    p_institution: params.institution,
    p_notes: params.notes,
    p_value_minor: params.valueMinor,
    p_value_date: params.valueDate,
  })
  if (error) throw error
  return data
}

export async function saveValuation(params: {
  householdId: string
  accountId: string
  createdBy: string
  date: string
  valueMinor: number
}): Promise<void> {
  if (!supabase) throw new Error('Supabase is not configured.')
  const { error } = await supabase.from('investment_valuations').insert({
    account_id: params.accountId,
    household_id: params.householdId,
    as_of_date: params.date,
    value_minor: params.valueMinor,
    created_by: params.createdBy,
  })
  if (error) {
    if (error.code !== '23505') throw error
    const { error: updateErr } = await supabase
      .from('investment_valuations')
      .update({ value_minor: params.valueMinor })
      .eq('account_id', params.accountId)
      .eq('as_of_date', params.date)
    if (updateErr) throw updateErr
  }
}

export async function deleteValuation(accountId: string, dateIso: string): Promise<void> {
  if (!supabase) throw new Error('Supabase is not configured.')
  const { error } = await supabase
    .from('investment_valuations')
    .delete()
    .eq('account_id', accountId)
    .eq('as_of_date', dateIso)
  if (error) throw error
}

export interface AutoValueSettings {
  rateBps: number | null
  compounding: InvestmentCompounding | null
  maturityDate: string | null
  schemeCode: string | null
  schemeName: string | null
  units: number | null
}

export async function saveInvestmentDetails(params: {
  householdId: string
  accountId: string
  createdBy: string
  exists: boolean
  assetType: InvestmentAssetType
  institution: string | null
  notes: string | null
  auto?: AutoValueSettings
}): Promise<void> {
  if (!supabase) throw new Error('Supabase is not configured.')
  const autoFields = params.auto
    ? {
        interest_rate_bps: params.auto.rateBps,
        compounding: params.auto.rateBps === null ? null : params.auto.compounding,
        maturity_date: params.auto.maturityDate,
        mf_scheme_code: params.auto.schemeCode,
        mf_scheme_name: params.auto.schemeCode === null ? null : params.auto.schemeName,
        units: params.auto.schemeCode === null ? null : params.auto.units,
      }
    : {}

  if (params.exists) {
    const { error } = await supabase
      .from('investment_details')
      .update({
        asset_type: params.assetType,
        institution: params.institution,
        notes: params.notes,
        ...autoFields,
      })
      .eq('account_id', params.accountId)
    if (error) throw error
  } else {
    const { error } = await supabase.from('investment_details').insert({
      account_id: params.accountId,
      household_id: params.householdId,
      asset_type: params.assetType,
      institution: params.institution,
      notes: params.notes,
      ...autoFields,
      created_by: params.createdBy,
    })
    if (error) throw error
  }
}

export async function setInvestmentClosed(accountId: string, closed: boolean): Promise<void> {
  if (!supabase) throw new Error('Supabase is not configured.')
  const { error } = await supabase
    .from('investment_details')
    .update({ status: closed ? 'closed' : 'active' })
    .eq('account_id', accountId)
  if (error) throw error
}

export async function recordInvestmentTransfer(params: {
  householdId: string
  createdBy: string
  holdingAccountId: string
  otherAccountId: string
  moneyIn: boolean
  amountMinor: number
  currency: string
  date: string
  description: string
}): Promise<void> {
  if (!supabase) throw new Error('Supabase is not configured.')
  const { error } = await supabase.from('transactions').insert({
    household_id: params.householdId,
    transaction_type: 'transfer',
    account_id: params.moneyIn ? params.otherAccountId : params.holdingAccountId,
    transfer_account_id: params.moneyIn ? params.holdingAccountId : params.otherAccountId,
    amount_minor: params.amountMinor,
    currency_code: params.currency,
    category_name: 'Transfer',
    description: params.description,
    transaction_date: params.date,
    created_by: params.createdBy,
  })
  if (error) throw error
}

/**
 * Exact port of `RecurringTransactionService.createSip`.
 * Returns `false` if step-up columns are missing on DB (SIP itself still saved).
 */
export async function createSipRecurring(params: {
  householdId: string
  createdBy: string
  fromAccountId: string
  fundAccountId: string
  amountMinor: number
  currencyCode: string
  startDate: string
  fundName: string
  stepUpBps?: number | null
  stepUpMinor?: number | null
}): Promise<boolean> {
  if (!supabase) throw new Error('Supabase is not configured.')
  const baseRow: Database['public']['Tables']['recurring_transactions']['Insert'] = {
    household_id: params.householdId,
    transaction_type: 'transfer',
    account_id: params.fromAccountId,
    transfer_account_id: params.fundAccountId,
    amount_minor: params.amountMinor,
    currency_code: params.currencyCode,
    category_name: 'Transfer',
    description: `SIP: ${params.fundName}`,
    frequency: 'monthly',
    interval_count: 1,
    start_date: params.startDate,
    end_date: null,
    auto_post: true,
    created_by: params.createdBy,
  }
  const hasStepUp = params.stepUpBps != null || params.stepUpMinor != null
  if (!hasStepUp) {
    const { error } = await supabase.from('recurring_transactions').insert(baseRow)
    if (error) throw error
    return true
  }
  const { error } = await supabase.from('recurring_transactions').insert({
    ...baseRow,
    ...(params.stepUpBps != null ? { step_up_bps: params.stepUpBps } : {}),
    ...(params.stepUpMinor != null ? { step_up_minor: params.stepUpMinor } : {}),
  })
  if (!error) return true
  if (!error.message.toLowerCase().includes('step_up')) throw error
  const { error: fallbackErr } = await supabase.from('recurring_transactions').insert(baseRow)
  if (fallbackErr) throw fallbackErr
  return false
}

export async function setSipAmount(sipId: string, amountMinor: number): Promise<void> {
  if (!supabase) throw new Error('Supabase is not configured.')
  const { error } = await supabase
    .from('recurring_transactions')
    .update({ amount_minor: amountMinor })
    .eq('id', sipId)
  if (error) throw error
}

/**
 * Exact wrapper for `public.set_goal_investment(p_goal_id, p_account_id)` RPC.
 * Pass `accountId: null` to unlink.
 */
export async function setGoalInvestment(goalId: string, accountId: string | null): Promise<void> {
  if (!supabase) throw new Error('Supabase is not configured.')
  const { error } = await supabase.rpc('set_goal_investment', {
    p_goal_id: goalId,
    p_account_id: accountId,
  })
  if (error) throw error
}
