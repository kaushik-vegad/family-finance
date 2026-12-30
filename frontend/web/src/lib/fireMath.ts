/**
 * Pure TypeScript FIRE planning math & validation ported directly from
 * frontend/app/lib/screens/fire_planning_screen.dart.
 *
 * All money amounts are integer minor units (paise/cents).
 */

import type { Database } from './database.types'
import { currencySymbol, formatMoney } from './moneyFormat'

export type FirePlanRow = Database['public']['Tables']['fire_plans']['Row']

export interface FireInputs {
  monthlyExpensesMinor: number
  currentCorpusMinor: number
  monthlyInvestmentMinor: number
  expectedReturnPercent: number
  inflationPercent: number
  withdrawalRatePercent: number
  annualStepUpPercent: number
}

export interface FireProjection {
  targetTodayMinor: number
  currentCorpusMinor: number
  progress: number // 0..1
  monthsToFire: number | null
  targetAtFireMinor: number | null
}

export interface FirePathPoint {
  yearOffset: number
  corpusMinor: number
  targetMinor: number
}

export function validateFireInputs(inputs: FireInputs): string | null {
  if (inputs.monthlyExpensesMinor <= 0) {
    return 'Enter monthly household expenses greater than zero.'
  }
  if (inputs.expectedReturnPercent < 0 || inputs.expectedReturnPercent > 50) {
    return 'Expected annual return must be between 0% and 50%.'
  }
  if (inputs.inflationPercent < 0 || inputs.inflationPercent > 30) {
    return 'Inflation must be between 0% and 30%.'
  }
  if (inputs.withdrawalRatePercent < 0.1 || inputs.withdrawalRatePercent > 20) {
    return 'Withdrawal rate must be between 0.1% and 20%.'
  }
  if (inputs.annualStepUpPercent < 0 || inputs.annualStepUpPercent > 50) {
    return 'Annual investment step-up must be between 0% and 50%.'
  }
  return null
}

export function projectFire(inputs: FireInputs, extraMonthlyMinor = 0): FireProjection | null {
  const {
    monthlyExpensesMinor,
    currentCorpusMinor,
    monthlyInvestmentMinor,
    expectedReturnPercent,
    inflationPercent,
    withdrawalRatePercent,
    annualStepUpPercent,
  } = inputs

  if (
    monthlyExpensesMinor <= 0 ||
    withdrawalRatePercent <= 0 ||
    expectedReturnPercent < 0 ||
    inflationPercent < 0 ||
    annualStepUpPercent < 0 ||
    annualStepUpPercent > 50
  ) {
    return null
  }

  const targetToday = (monthlyExpensesMinor * 12) / (withdrawalRatePercent / 100)
  const progress = Math.min(1, Math.max(0, currentCorpusMinor / targetToday))

  if (currentCorpusMinor >= targetToday) {
    return {
      targetTodayMinor: targetToday,
      currentCorpusMinor,
      progress,
      monthsToFire: 0,
      targetAtFireMinor: targetToday,
    }
  }

  const monthlyReturn = Math.pow(1 + expectedReturnPercent / 100, 1 / 12) - 1
  const monthlyInflation = Math.pow(1 + inflationPercent / 100, 1 / 12) - 1
  let projectedCorpus = currentCorpusMinor
  let projectedMonthlyInvestment = monthlyInvestmentMinor + extraMonthlyMinor
  let monthsToFire: number | null = null
  let targetAtFire: number | null = null

  // Bound projections to 100 years (1200 months), matching Flutter exactly.
  for (let month = 1; month <= 1200; month++) {
    if (month > 1 && (month - 1) % 12 === 0) {
      projectedMonthlyInvestment *= 1 + annualStepUpPercent / 100
    }
    projectedCorpus = projectedCorpus * (1 + monthlyReturn) + projectedMonthlyInvestment
    const futureTarget = targetToday * Math.pow(1 + monthlyInflation, month)
    if (projectedCorpus >= futureTarget) {
      monthsToFire = month
      targetAtFire = futureTarget
      break
    }
  }

  return {
    targetTodayMinor: targetToday,
    currentCorpusMinor,
    progress,
    monthsToFire,
    targetAtFireMinor: targetAtFire,
  }
}

export function buildFirePath(inputs: FireInputs): FirePathPoint[] {
  if (inputs.monthlyExpensesMinor <= 0 || inputs.withdrawalRatePercent <= 0) {
    return []
  }
  const projection = projectFire(inputs)
  const maxYears = Math.min(
    60,
    projection?.monthsToFire == null ? 30 : Math.ceil(projection.monthsToFire / 12) + 2,
  )

  const targetToday = (inputs.monthlyExpensesMinor * 12) / (inputs.withdrawalRatePercent / 100)
  const monthlyReturn = Math.pow(1 + inputs.expectedReturnPercent / 100, 1 / 12) - 1
  const monthlyInflation = Math.pow(1 + inputs.inflationPercent / 100, 1 / 12) - 1

  let corpus = inputs.currentCorpusMinor
  let investing = inputs.monthlyInvestmentMinor
  const points: FirePathPoint[] = [
    { yearOffset: 0, corpusMinor: corpus, targetMinor: targetToday },
  ]

  for (let month = 1; month <= maxYears * 12; month++) {
    if (month > 1 && (month - 1) % 12 === 0) {
      investing *= 1 + inputs.annualStepUpPercent / 100
    }
    corpus = corpus * (1 + monthlyReturn) + investing
    if (month % 12 === 0) {
      const yearOffset = month / 12
      const targetAtYear = targetToday * Math.pow(1 + monthlyInflation, month)
      points.push({ yearOffset, corpusMinor: corpus, targetMinor: targetAtYear })
    }
  }

  return points
}

export function formatTimeToFire(months: number | null): string {
  if (months === null) return 'Not within 100 years'
  if (months === 0) return 'Now'
  const years = Math.floor(months / 12)
  const rest = months % 12
  if (years === 0) return `${rest} ${rest === 1 ? 'month' : 'months'}`
  const y = `${years} ${years === 1 ? 'year' : 'years'}`
  return rest === 0 ? y : `${y}, ${rest} ${rest === 1 ? 'month' : 'months'}`
}

export function formatShortFireMoney(minor: number, currency: string): string {
  const code = currency.toUpperCase()
  const rupees = Math.abs(minor) / 100
  const sym = currencySymbol(code)
  const sign = minor < 0 ? '-' : ''
  if (code === 'INR') {
    if (rupees >= 1e7) {
      const v = rupees / 1e7
      return `${sign}${sym}${v.toFixed(v >= 10 ? 1 : 2).replace(/\.?0+$/, '')} Cr`
    }
    if (rupees >= 1e5) {
      const v = rupees / 1e5
      return `${sign}${sym}${v.toFixed(1).replace(/\.0$/, '')} L`
    }
  }
  return formatMoney(Math.round(minor), code, { decimalDigits: 0 })
}
