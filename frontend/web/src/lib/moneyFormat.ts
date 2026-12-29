/**
 * Currency formatting helpers ported from frontend/app/lib/models/money_format.dart.
 * Rupees use Indian digit grouping (en-IN: 12,34,567.00); other currencies use en-US grouping.
 */

const SYMBOLS: Record<string, string> = {
  INR: '₹',
  USD: '$',
  EUR: '€',
  GBP: '£',
  JPY: '¥',
  CNY: '¥',
  AED: 'AED ',
  CAD: 'CA$',
  AUD: 'A$',
  SGD: 'S$',
  CHF: 'CHF ',
}

export function currencySymbol(code: string): string {
  const upper = code.toUpperCase()
  return SYMBOLS[upper] ?? `${upper} `
}

export function currencyLabel(code: string): string {
  const upper = code.toUpperCase()
  const symbol = SYMBOLS[upper]?.trim()
  return !symbol || symbol === upper ? upper : `${symbol} ${upper}`
}

export function moneyFormat(code: string, decimalDigits = 2): Intl.NumberFormat {
  const upper = code.toUpperCase()
  return new Intl.NumberFormat(upper === 'INR' ? 'en-IN' : 'en-US', {
    style: 'decimal',
    minimumFractionDigits: decimalDigits,
    maximumFractionDigits: decimalDigits,
  })
}

export function formatMoney(
  amountMinor: number,
  code = 'INR',
  options: { decimalDigits?: number; showSign?: boolean } = {},
): string {
  const { decimalDigits = 2, showSign = false } = options
  const upper = code.toUpperCase()
  const value = amountMinor / 100
  const formattedAbs = moneyFormat(upper, decimalDigits).format(Math.abs(value))
  const symbol = currencySymbol(upper)

  if (amountMinor < 0) return `-${symbol}${formattedAbs}`
  if (showSign && amountMinor > 0) return `+${symbol}${formattedAbs}`
  return `${symbol}${formattedAbs}`
}
