/**
 * Pure TypeScript bank & credit-card statement parser ported from:
 * - frontend/app/lib/models/csv_parser.dart
 * - frontend/app/lib/models/html_table.dart
 * - frontend/app/lib/models/statement_import.dart
 *
 * All money amounts are integer minor units (paise/cents).
 * No mobile OCR or PDF plugins; supports CSV, TSV, pipe/semicolon text, and
 * HTML-table `.xls`/`.html` bank exports.
 */

import type { Database } from './database.types'
import { daysInMonth } from './dateUtils'

export type CategoryRuleRow = Database['public']['Tables']['category_rules']['Row']
export type StatementImportRow = Database['public']['Tables']['statement_imports']['Row']

// =============================================================================
// CSV parser (csv_parser.dart)
// =============================================================================

export function detectCsvDelimiter(text: string): string {
  const candidates = [',', ';', '\t', '|'] as const
  const counts: Record<string, number[]> = { ',': [], ';': [], '\t': [], '|': [] }

  let inQuotes = false
  let lineCounts: Record<string, number> = { ',': 0, ';': 0, '\t': 0, '|': 0 }
  let lines = 0

  for (let i = 0; i < text.length && lines < 30; i++) {
    const ch = text[i]
    if (ch === '"') {
      inQuotes = !inQuotes
    } else if (!inQuotes && (ch === '\n' || ch === '\r')) {
      if (ch === '\r' && i + 1 < text.length && text[i + 1] === '\n') i++
      for (const c of candidates) counts[c].push(lineCounts[c])
      lineCounts = { ',': 0, ';': 0, '\t': 0, '|': 0 }
      lines++
    } else if (!inQuotes && ch in lineCounts) {
      lineCounts[ch]++
    }
  }

  if (lines < 30 && Object.values(lineCounts).some((n) => n > 0)) {
    for (const c of candidates) counts[c].push(lineCounts[c])
  }

  let best = ','
  let bestScore = 0
  for (const c of candidates) {
    const perLine = counts[c].filter((n) => n > 0)
    if (perLine.length === 0) continue
    const score = perLine.length * 1000 + Math.max(...perLine)
    if (score > bestScore) {
      best = c
      bestScore = score
    }
  }
  return best
}

export function parseCsv(text: string, delimiter?: string): string[][] {
  const source = text.startsWith('\uFEFF') ? text.slice(1) : text
  const sep = delimiter ?? detectCsvDelimiter(source)

  const rows: string[][] = []
  let row: string[] = []
  let cell = ''
  let inQuotes = false
  let cellWasQuoted = false

  const endCell = () => {
    row.push(cellWasQuoted ? cell : cell.trim())
    cell = ''
    cellWasQuoted = false
  }

  const endRow = () => {
    endCell()
    if (row.some((v) => v.trim().length > 0)) {
      rows.push(row.map((v) => v.trim()))
    }
    row = []
  }

  for (let i = 0; i < source.length; i++) {
    const ch = source[i]
    if (inQuotes) {
      if (ch === '"') {
        if (i + 1 < source.length && source[i + 1] === '"') {
          cell += '"'
          i++
        } else {
          inQuotes = false
        }
      } else {
        cell += ch
      }
      continue
    }

    if (ch === '"' && cell.trim().length === 0) {
      inQuotes = true
      cellWasQuoted = true
      cell = ''
    } else if (ch === sep) {
      endCell()
    } else if (ch === '\n' || ch === '\r') {
      if (ch === '\r' && i + 1 < source.length && source[i + 1] === '\n') i++
      endRow()
    } else {
      cell += ch
    }
  }
  if (cell.length > 0 || row.length > 0 || cellWasQuoted) endRow()
  return rows
}

// =============================================================================
// HTML table reader (html_table.dart)
// =============================================================================

function cleanHtmlCell(raw: string): string {
  return raw
    .replace(/<br\s*\/?>/gi, ' ')
    .replace(/<[^>]*>/g, '')
    .replace(/&nbsp;/g, ' ')
    .replace(/&amp;/g, '&')
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"')
    .replace(/&apos;/g, "'")
    .replace(/&#39;/g, "'")
    .replace(/&#(\d+);/g, (_match, numStr: string) => {
      const code = Number.parseInt(numStr, 10)
      return !Number.isFinite(code) || code > 0x10ffff ? '' : String.fromCodePoint(code)
    })
    .replace(/\s+/g, ' ')
    .trim()
}

export function parseHtmlTableRows(html: string): string[][] {
  const rowPattern = /<tr\b[^>]*>([\s\S]*?)<\/tr\s*>/gi
  const cellPattern = /<t[dh]\b[^>]*>([\s\S]*?)<\/t[dh]\s*>/gi
  const rows: string[][] = []

  let rowMatch: RegExpExecArray | null
  while ((rowMatch = rowPattern.exec(html)) !== null) {
    const inner = rowMatch[1]
    const cells: string[] = []
    cellPattern.lastIndex = 0
    let cellMatch: RegExpExecArray | null
    while ((cellMatch = cellPattern.exec(inner)) !== null) {
      cells.push(cleanHtmlCell(cellMatch[1]))
    }
    if (cells.some((v) => v.length > 0)) rows.push(cells)
  }
  return rows
}

export function parseStatementText(text: string): string[][] {
  const trimmed = text.trimStart().toLowerCase()
  const looksHtml =
    trimmed.startsWith('<!doctype html') ||
    trimmed.startsWith('<html') ||
    trimmed.includes('<table') ||
    trimmed.includes('<tr')
  if (looksHtml) {
    const htmlRows = parseHtmlTableRows(text)
    if (htmlRows.length > 0) return htmlRows
  }
  return parseCsv(text)
}

// =============================================================================
// Columns & header detection (statement_import.dart)
// =============================================================================

export interface StatementColumns {
  date: number | null
  description: number | null
  debit: number | null
  credit: number | null
  amount: number | null
  direction: number | null
  balance: number | null
  reference: number | null
}

export interface StatementHeader {
  rowIndex: number
  headers: string[]
  columns: StatementColumns
}

export type AmountConvention = 'negativeIsMoneyOut' | 'positiveIsMoneyOut'

export interface StatementMapping {
  columns: StatementColumns
  dayFirst: boolean
  convention: AmountConvention
}

type Role =
  | 'date'
  | 'valueDate'
  | 'description'
  | 'debit'
  | 'credit'
  | 'amount'
  | 'debitCreditCombined'
  | 'direction'
  | 'balance'
  | 'reference'

function normalizeHeader(header: string): string {
  return header
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, ' ')
    .trim()
}

function classifyHeader(header: string): { role: Role; priority: number } | null {
  const h = normalizeHeader(header)
  if (!h) return null

  if (h === 'dr cr' || h === 'cr dr' || h === 'drcr' || h === 'crdr') {
    return { role: 'direction', priority: 0 }
  }
  if (h.includes('sign') || h === 'debit credit indicator') {
    return { role: 'direction', priority: 1 }
  }
  if (h === 'transaction type' || h === 'type' || h === 'txn type') {
    return { role: 'direction', priority: 5 }
  }
  if (h === 'debit credit') return { role: 'debitCreditCombined', priority: 0 }
  if (h.includes('balance') || h === 'bal' || h === 'closing bal') {
    return { role: 'balance', priority: 0 }
  }

  const words = new Set(h.split(' '))
  const amountWord = words.has('amount') || words.has('amt')
  const sided = amountWord && words.has('dr') !== words.has('cr')

  if (
    h.includes('withdrawal') ||
    h.includes('withdrawl') ||
    (h.includes('debit') && !h.includes('credit')) ||
    (sided && words.has('dr')) ||
    h === 'dr' ||
    h.includes('paid out') ||
    h.includes('money out')
  ) {
    return { role: 'debit', priority: 0 }
  }
  if (
    h.includes('deposit') ||
    (h.includes('credit') && !h.includes('debit') && !h.includes('card')) ||
    (sided && words.has('cr')) ||
    h === 'cr' ||
    h.includes('paid in') ||
    h.includes('money in')
  ) {
    return { role: 'credit', priority: 0 }
  }
  if (h.includes('amount') || amountWord) {
    if (
      h.includes('foreign') ||
      h.includes('original') ||
      h.includes('usd') ||
      h.includes('intl') ||
      h.includes('currency')
    ) {
      return { role: 'amount', priority: 3 }
    }
    return { role: 'amount', priority: 0 }
  }
  if (h.includes('date') || h === 'dt' || h.endsWith(' dt')) {
    if (h.includes('value')) return { role: 'valueDate', priority: 0 }
    if (h.includes('tran') || h.includes('txn') || h.includes('posting')) {
      return { role: 'date', priority: 0 }
    }
    return { role: 'date', priority: 1 }
  }
  if (
    h.includes('narration') ||
    h.includes('particulars') ||
    h.includes('remarks') ||
    h.includes('description') ||
    h.includes('details') ||
    h.includes('merchant') ||
    h === 'transaction'
  ) {
    return { role: 'description', priority: 0 }
  }
  if (h.includes('chq') || h.includes('cheque') || h.includes('ref') || h.includes('utr')) {
    return { role: 'reference', priority: 0 }
  }
  return null
}

export function guessColumns(headers: string[]): StatementColumns {
  const best = new Map<Role, { index: number; priority: number }>()
  for (let i = 0; i < headers.length; i++) {
    const classified = classifyHeader(headers[i])
    if (!classified) continue
    const current = best.get(classified.role)
    if (!current || classified.priority < current.priority) {
      best.set(classified.role, { index: i, priority: classified.priority })
    }
  }

  const date = best.get('date')?.index ?? best.get('valueDate')?.index ?? null
  let direction = best.get('direction') ?? null
  const hasSplit = best.has('debit') || best.has('credit')
  if (hasSplit && direction && direction.priority >= 5) direction = null

  const combined = best.get('debitCreditCombined')?.index ?? null
  const plainAmount = best.get('amount')?.index ?? null
  const amount = plainAmount ?? combined
  const directionColumn = direction?.index ?? (plainAmount !== null ? combined : null)

  return {
    date,
    description: best.get('description')?.index ?? null,
    debit: best.get('debit')?.index ?? null,
    credit: best.get('credit')?.index ?? null,
    amount: hasSplit ? null : amount,
    direction: hasSplit ? null : directionColumn,
    balance: best.get('balance')?.index ?? null,
    reference: best.get('reference')?.index ?? null,
  }
}

export function detectStatementHeader(rows: string[][]): StatementHeader | null {
  let best: StatementHeader | null = null
  let bestScore = 0
  const limit = Math.min(rows.length, 200)
  for (let i = 0; i < limit; i++) {
    const columns = guessColumns(rows[i])
    const hasAmount =
      columns.debit !== null || columns.credit !== null || columns.amount !== null
    if (columns.date === null || !hasAmount) continue
    let score = 2
    if (columns.description !== null) score += 2
    if (columns.debit !== null && columns.credit !== null) score += 1
    if (columns.balance !== null) score += 1
    if (score > bestScore) {
      best = { rowIndex: i, headers: rows[i], columns }
      bestScore = score
    }
  }
  return best
}

// =============================================================================
// Date & Amount parsing
// =============================================================================

const MONTHS: Record<string, number> = {
  jan: 1,
  january: 1,
  feb: 2,
  february: 2,
  mar: 3,
  march: 3,
  apr: 4,
  april: 4,
  may: 5,
  jun: 6,
  june: 6,
  jul: 7,
  july: 7,
  aug: 8,
  august: 8,
  sep: 9,
  sept: 9,
  september: 9,
  oct: 10,
  october: 10,
  nov: 11,
  november: 11,
  dec: 12,
  december: 12,
}

function validIsoDate(year: number, month: number, day: number): string | null {
  if (year < 1990 || year > 2100) return null
  if (month < 1 || month > 12) return null
  if (day < 1 || day > daysInMonth(year, month)) return null
  return `${year}-${String(month).padStart(2, '0')}-${String(day).padStart(2, '0')}`
}

function fullYear(y: number): number {
  return y < 100 ? 2000 + y : y
}

export function parseStatementDateIso(text: string, dayFirst = true): string | null {
  let value = text.trim()
  if (!value) return null
  value = value.replace(/[T\s]+\d{1,2}:\d{2}(:\d{2})?(\s*[APap][Mm])?$/, '')

  let m = /^(\d{4})[-/.](\d{1,2})[-/.](\d{1,2})$/.exec(value)
  if (m) return validIsoDate(Number(m[1]), Number(m[2]), Number(m[3]))

  m = /^(\d{1,2})[-/.](\d{1,2})[-/.](\d{2,4})$/.exec(value)
  if (m) {
    const a = Number(m[1])
    const b = Number(m[2])
    const year = fullYear(Number(m[3]))
    return dayFirst ? validIsoDate(year, b, a) : validIsoDate(year, a, b)
  }

  m = /^(\d{1,2})[\s\-/.,]*([A-Za-z]{3,9})[\s\-/.,]*(\d{2,4})$/.exec(value)
  if (m) {
    const month = MONTHS[m[2].toLowerCase()]
    if (!month) return null
    return validIsoDate(fullYear(Number(m[3])), month, Number(m[1]))
  }

  m = /^([A-Za-z]{3,9})[\s\-/.]*(\d{1,2})[\s,\-/.]+(\d{2,4})$/.exec(value)
  if (m) {
    const month = MONTHS[m[1].toLowerCase()]
    if (!month) return null
    return validIsoDate(fullYear(Number(m[3])), month, Number(m[2]))
  }
  return null
}

export function guessDayFirst(samples: string[]): boolean {
  let dayVotes = 0
  let monthVotes = 0
  for (const sample of samples) {
    const m = /^(\d{1,2})[-/.](\d{1,2})[-/.](\d{2,4})/.exec(sample.trim())
    if (!m) continue
    if (Number(m[1]) > 12) dayVotes++
    if (Number(m[2]) > 12) monthVotes++
  }
  return monthVotes <= dayVotes
}

export interface ParsedAmount {
  minor: number
  negative: boolean
  marker: 'dr' | 'cr' | null
}

export function parseStatementAmount(text: string): ParsedAmount | null {
  let value = text
    .replace(/[\u2212\u2012\u2013\u2014]/g, '-')
    .replace(/[`'"*=\u200b\u200e\u200f\ufeff]/g, '')
    .replace(/\/-\s*$/, '')
    .replace(/[(\[]\s*(dr|cr|d|c)\.?\s*[)\]]\s*$/i, (_m, g1: string) =>
      g1.toLowerCase().startsWith('d') ? ' dr' : ' cr',
    )
    .trim()
  if (!value) return null

  let marker: 'dr' | 'cr' | null = null
  const suffix = /\s*(?<![a-z])(dr|cr|debit|credit)\.?\s*$/i.exec(value)
  const prefix = /^\s*(dr|cr|debit|credit)\.?\s+/i.exec(value)
  if (suffix) {
    marker = suffix[1].toLowerCase().startsWith('d') ? 'dr' : 'cr'
    value = value.slice(0, suffix.index)
  } else if (prefix) {
    marker = prefix[1].toLowerCase().startsWith('d') ? 'dr' : 'cr'
    value = value.slice(prefix[0].length)
  }

  value = value
    .replace(/(?<![a-z])(rs|inr)(?![a-z])\.?/gi, '')
    .replace(/₹/g, '')
    .replace(/,/g, '')
    .replace(/\s/g, '')

  let negative = false
  if (value.startsWith('(') && value.endsWith(')')) {
    negative = true
    value = value.slice(1, -1)
  }
  if (value.startsWith('-')) {
    negative = true
    value = value.slice(1)
  } else if (value.endsWith('-')) {
    negative = true
    value = value.slice(0, -1)
  }
  if (value.startsWith('+')) value = value.slice(1)
  else if (value.endsWith('+')) value = value.slice(0, -1)

  const m = /^(\d*)(?:\.(\d*))?$/.exec(value)
  if (!m || (!m[1] && !m[2])) return null
  if (m[1].length > 13) return null

  const whole = m[1] ? Number.parseInt(m[1], 10) : 0
  let frac = m[2] ?? ''
  let roundUp = false
  if (frac.length > 2) {
    roundUp = frac.charCodeAt(2) >= 53
    frac = frac.slice(0, 2)
  }
  frac = frac.padEnd(2, '0')
  let minor = whole * 100 + Number.parseInt(frac, 10)
  if (roundUp) minor += 1
  return { minor, negative, marker }
}

function directionMarker(text: string): 'dr' | 'cr' | null {
  const t = text.trim().toLowerCase()
  if (!t) return null
  if (t === 'dr' || t === 'd' || t.startsWith('debit') || t === 'db') return 'dr'
  if (t === 'cr' || t === 'c' || t.startsWith('credit')) return 'cr'
  return null
}

function cellAt(row: string[], idx: number | null): string {
  return idx !== null && idx >= 0 && idx < row.length ? row[idx].trim() : ''
}

function looksLikeNonTransaction(description: string): boolean {
  return /^(opening|closing|brought forward|carried forward|total|grand total|statement summary|page \d)/i.test(
    description.trim(),
  )
}

export interface ImportRow {
  lineNumber: number
  dateIso: string | null
  description: string
  amountMinor: number
  moneyOut: boolean
  reference: string
  error: string | null
  isValid: boolean
}

export function guessMapping(
  rows: string[][],
  header: StatementHeader,
  isCreditCard = false,
): StatementMapping {
  const dateCol = header.columns.date
  const samples: string[] = []
  if (dateCol !== null) {
    for (let i = header.rowIndex + 1; i < rows.length && samples.length < 50; i++) {
      if (dateCol < rows[i].length) samples.push(rows[i][dateCol])
    }
  }
  return {
    columns: header.columns,
    dayFirst: guessDayFirst(samples),
    convention: isCreditCard ? 'positiveIsMoneyOut' : 'negativeIsMoneyOut',
  }
}

export function parseStatementRows(
  rows: string[][],
  headerRowIndex: number,
  mapping: StatementMapping,
): ImportRow[] {
  const c = mapping.columns
  const result: ImportRow[] = []

  for (let i = headerRowIndex + 1; i < rows.length; i++) {
    const row = rows[i]
    const description = cellAt(row, c.description)
    const dateText = cellAt(row, c.date)
    const dateIso = parseStatementDateIso(dateText, mapping.dayFirst)

    let amountMinor: number | null = null
    let moneyOut: boolean | null = null
    let error: string | null = null

    if (c.debit !== null || c.credit !== null) {
      const debitMinor = parseStatementAmount(cellAt(row, c.debit))?.minor ?? 0
      const creditMinor = parseStatementAmount(cellAt(row, c.credit))?.minor ?? 0
      if (debitMinor > 0 && creditMinor > 0) {
        const net = creditMinor - debitMinor
        if (net === 0) {
          error = 'Debit and credit are both filled in'
        } else {
          amountMinor = Math.abs(net)
          moneyOut = net < 0
        }
      } else if (debitMinor > 0) {
        amountMinor = debitMinor
        moneyOut = true
      } else if (creditMinor > 0) {
        amountMinor = creditMinor
        moneyOut = false
      }
    } else if (c.amount !== null) {
      const parsed = parseStatementAmount(cellAt(row, c.amount))
      if (parsed && parsed.minor > 0) {
        amountMinor = parsed.minor
        const marker = parsed.marker ?? directionMarker(cellAt(row, c.direction))
        if (marker === 'dr') moneyOut = true
        else if (marker === 'cr') moneyOut = false
        else if (mapping.convention === 'positiveIsMoneyOut') moneyOut = !parsed.negative
        else moneyOut = parsed.negative
      }
    }

    const hasAmount = amountMinor !== null && amountMinor > 0
    if (!dateIso && !hasAmount) continue
    if (!hasAmount && looksLikeNonTransaction(description)) continue
    if (hasAmount && !dateIso && looksLikeNonTransaction(description)) continue

    if (!error) {
      if (!dateIso) error = `Could not read date "${dateText}"`
      else if (!hasAmount) {
        if (looksLikeNonTransaction(description) || !description) continue
        error = 'No amount found'
      }
    }

    const amt = amountMinor ?? 0
    result.push({
      lineNumber: i + 1,
      dateIso,
      description,
      amountMinor: amt,
      moneyOut: moneyOut ?? true,
      reference: cellAt(row, c.reference),
      error,
      isValid: error === null && dateIso !== null && amt > 0,
    })
  }
  return result
}

// =============================================================================
// Duplicates (by count, matching Flutter exactly)
// =============================================================================

export interface ExistingTransactionKey {
  dateIso: string
  amountMinor: number
  moneyOut: boolean
}

function dupKey(dateIso: string, amountMinor: number, moneyOut: boolean): string {
  return `${dateIso.slice(0, 10)}|${amountMinor}|${moneyOut ? 'out' : 'in'}`
}

export function findDuplicates(
  rows: ImportRow[],
  existing: ExistingTransactionKey[],
): boolean[] {
  const available = new Map<string, number>()
  for (const tx of existing) {
    const key = dupKey(tx.dateIso, tx.amountMinor, tx.moneyOut)
    available.set(key, (available.get(key) ?? 0) + 1)
  }
  return rows.map((row) => {
    if (!row.isValid || !row.dateIso) return false
    const key = dupKey(row.dateIso, row.amountMinor, row.moneyOut)
    const left = available.get(key) ?? 0
    if (left > 0) {
      available.set(key, left - 1)
      return true
    }
    return false
  })
}

// =============================================================================
// Category rules & built-in hints
// =============================================================================

const BUILT_IN_HINTS: readonly { keyword: string; kind: 'expense' | 'income'; category: string }[] = [
  { keyword: 'swiggy', kind: 'expense', category: 'Food Delivery' },
  { keyword: 'zomato', kind: 'expense', category: 'Food Delivery' },
  { keyword: 'bigbasket', kind: 'expense', category: 'Groceries' },
  { keyword: 'blinkit', kind: 'expense', category: 'Groceries' },
  { keyword: 'zepto', kind: 'expense', category: 'Groceries' },
  { keyword: 'instamart', kind: 'expense', category: 'Groceries' },
  { keyword: 'dmart', kind: 'expense', category: 'Groceries' },
  { keyword: 'country delight', kind: 'expense', category: 'Milk & Dairy' },
  { keyword: 'milkbasket', kind: 'expense', category: 'Milk & Dairy' },
  { keyword: 'licious', kind: 'expense', category: 'Meat, Fish & Eggs' },
  { keyword: 'freshtohome', kind: 'expense', category: 'Meat, Fish & Eggs' },
  { keyword: 'uber', kind: 'expense', category: 'Cab & Auto' },
  { keyword: 'ola', kind: 'expense', category: 'Cab & Auto' },
  { keyword: 'rapido', kind: 'expense', category: 'Cab & Auto' },
  { keyword: 'irctc', kind: 'expense', category: 'Travel & Holidays' },
  { keyword: 'makemytrip', kind: 'expense', category: 'Travel & Holidays' },
  { keyword: 'netflix', kind: 'expense', category: 'Subscriptions & OTT' },
  { keyword: 'hotstar', kind: 'expense', category: 'Subscriptions & OTT' },
  { keyword: 'spotify', kind: 'expense', category: 'Subscriptions & OTT' },
  { keyword: 'youtube', kind: 'expense', category: 'Subscriptions & OTT' },
  { keyword: 'amazon', kind: 'expense', category: 'Shopping' },
  { keyword: 'flipkart', kind: 'expense', category: 'Shopping' },
  { keyword: 'myntra', kind: 'expense', category: 'Clothing' },
  { keyword: 'airtel', kind: 'expense', category: 'Mobile & Recharge' },
  { keyword: 'jio', kind: 'expense', category: 'Mobile & Recharge' },
  { keyword: 'vodafone', kind: 'expense', category: 'Mobile & Recharge' },
  { keyword: 'electricity', kind: 'expense', category: 'Electricity' },
  { keyword: 'bescom', kind: 'expense', category: 'Electricity' },
  { keyword: 'petrol', kind: 'expense', category: 'Fuel' },
  { keyword: 'hpcl', kind: 'expense', category: 'Fuel' },
  { keyword: 'bpcl', kind: 'expense', category: 'Fuel' },
  { keyword: 'salary', kind: 'income', category: 'Salary' },
  { keyword: 'interest', kind: 'income', category: 'Interest Income' },
  { keyword: 'dividend', kind: 'income', category: 'Dividends' },
  { keyword: 'cashback', kind: 'income', category: 'Refunds & Cashback' },
  { keyword: 'refund', kind: 'income', category: 'Refunds & Cashback' },
]

export function suggestCategoryForRow(params: {
  description: string
  moneyOut: boolean
  rules: CategoryRuleRow[]
  availableCategories: Set<string>
}): string {
  const kind: 'expense' | 'income' = params.moneyOut ? 'expense' : 'income'
  const lower = params.description.toLowerCase()

  for (const rule of params.rules) {
    if (rule.kind !== kind) continue
    const pat = rule.pattern.trim().toLowerCase()
    if (pat && lower.includes(pat)) return rule.category_name
  }
  for (const hint of BUILT_IN_HINTS) {
    if (hint.kind !== kind) continue
    if (lower.includes(hint.keyword) && params.availableCategories.has(hint.category.toLowerCase())) {
      return hint.category
    }
  }
  return kind === 'expense' ? 'Miscellaneous' : 'Other Income'
}
