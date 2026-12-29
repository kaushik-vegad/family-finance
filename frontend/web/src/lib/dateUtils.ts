/**
 * India Standard Time (Asia/Kolkata) date helpers matching database rules in
 * supabase/migrations/20261229000100_india_dates_and_month_end.sql.
 */

const istDateFormatter = new Intl.DateTimeFormat('en-CA', {
  timeZone: 'Asia/Kolkata',
  year: 'numeric',
  month: '2-digit',
  day: '2-digit',
})

function istDateParts(date: Date = new Date()): { year: number; month: number; day: number } {
  const iso = istDateFormatter.format(date)
  const [yearStr, monthStr, dayStr] = iso.split('-')
  return {
    year: Number(yearStr),
    month: Number(monthStr),
    day: Number(dayStr),
  }
}

/**
 * Returns today's calendar date in Asia/Kolkata as `YYYY-MM-DD`.
 */
export function todayIstIso(now: Date = new Date()): string {
  return istDateFormatter.format(now)
}

/**
 * Shifts a `YYYY-MM-DD` calendar date by `deltaDays` using UTC date arithmetic
 * so browser timezone / DST never alters the resulting calendar day.
 */
export function shiftIsoDate(isoDate: string, deltaDays: number): string {
  const [year, month, day] = isoDate.split('-').map(Number)
  const shifted = new Date(Date.UTC(year, month - 1, day + deltaDays))
  const y = shifted.getUTCFullYear()
  const m = String(shifted.getUTCMonth() + 1).padStart(2, '0')
  const d = String(shifted.getUTCDate()).padStart(2, '0')
  return `${y}-${m}-${d}`
}

/**
 * Returns yesterday's calendar date in Asia/Kolkata as `YYYY-MM-DD`.
 */
export function yesterdayIstIso(now: Date = new Date()): string {
  return shiftIsoDate(todayIstIso(now), -1)
}

/**
 * Returns a Date representing the 1st day of the current month in Asia/Kolkata.
 */
export function currentMonthStartIst(now: Date = new Date()): Date {
  const { year, month } = istDateParts(now)
  return new Date(year, month - 1, 1)
}

/**
 * Returns the day of the month (1-31) in Asia/Kolkata.
 */
export function istDayOfMonth(now: Date = new Date()): number {
  return istDateParts(now).day
}

/**
 * Returns the number of calendar days in the given year and 1-indexed month (1-12).
 */
export function daysInMonth(year: number, month: number): number {
  return new Date(Date.UTC(year, month, 0)).getUTCDate()
}
