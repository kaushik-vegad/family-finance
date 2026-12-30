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

export function parseIsoDateParts(isoDate: string): { year: number; month: number; day: number } {
  const clean = isoDate.length >= 10 ? isoDate.slice(0, 10) : isoDate
  const [year, month, day] = clean.split('-').map(Number)
  return { year, month, day }
}

/**
 * Whole calendar days from `fromIso` to `toIso` (positive if `toIso` is later).
 * Uses UTC midnights so local timezone/DST never shifts day counts.
 */
export function daysBetweenIso(fromIso: string, toIso: string): number {
  const a = parseIsoDateParts(fromIso)
  const b = parseIsoDateParts(toIso)
  const msA = Date.UTC(a.year, a.month - 1, a.day)
  const msB = Date.UTC(b.year, b.month - 1, b.day)
  return Math.round((msB - msA) / 86_400_000)
}

/**
 * True when `isoDate` is the final calendar day of its month (e.g., 28 Feb, 30 Apr, 31 Jan).
 */
export function isLastDayOfMonthIso(isoDate: string): boolean {
  const { year, month, day } = parseIsoDateParts(isoDate)
  return day === daysInMonth(year, month)
}

/**
 * Shifts a `YYYY-MM-DD` date by `deltaMonths`, clamping to the end of shorter months
 * (e.g., 2026-01-31 + 1 month -> 2026-02-28).
 */
export function addMonthsClampedIso(isoDate: string, deltaMonths: number, anchorDay?: number): string {
  const { year, month, day } = parseIsoDateParts(isoDate)
  const totalMonths = year * 12 + (month - 1) + deltaMonths
  const targetYear = Math.floor(totalMonths / 12)
  const targetMonth = (totalMonths % 12 + 12) % 12 + 1
  const lastDay = daysInMonth(targetYear, targetMonth)
  const targetDay = Math.min(anchorDay ?? day, lastDay)
  return `${targetYear}-${String(targetMonth).padStart(2, '0')}-${String(targetDay).padStart(2, '0')}`
}

const SHORT_MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec']

/**
 * Formats a `YYYY-MM-DD` calendar date as `5 Jan 2026` (or `5 Jan` when `omitYear` is true).
 */
export function formatIsoDate(isoDate: string, options: { omitYear?: boolean } = {}): string {
  const { year, month, day } = parseIsoDateParts(isoDate)
  if (!Number.isFinite(year) || !Number.isFinite(month) || !Number.isFinite(day)) return isoDate
  const mon = SHORT_MONTHS[month - 1] ?? ''
  return options.omitYear ? `${day} ${mon}` : `${day} ${mon} ${year}`
}

/**
 * Formats `YYYY-MM-DD` relative to `todayIso`: `Today`, `Tomorrow`, `Yesterday`, `5 Jan`, or `5 Jan 2028`.
 */
export function formatRelativeIstDay(isoDate: string, todayIso: string = todayIstIso()): string {
  const diff = daysBetweenIso(todayIso, isoDate)
  if (diff === 0) return 'Today'
  if (diff === 1) return 'Tomorrow'
  if (diff === -1) return 'Yesterday'
  const sameYear = parseIsoDateParts(isoDate).year === parseIsoDateParts(todayIso).year
  return formatIsoDate(isoDate, { omitYear: sameYear })
}

/**
 * Returns `YYYY-MM` month key for an IST date (defaults to today in IST).
 */
export function currentMonthKeyIst(now: Date = new Date()): string {
  return todayIstIso(now).slice(0, 7)
}
