import { useQuery, useQueryClient } from '@tanstack/react-query'
import {
  AlertCircle,
  CheckCircle2,
  FileSpreadsheet,
  History,
  Trash2,
  Upload,
} from 'lucide-react'
import { useMemo, useState, type ChangeEvent } from 'react'
import { useAuth } from '../contexts/AuthContext'
import { useWorkspace, workspaceQueryKeys } from '../contexts/WorkspaceContext'
import { formatIsoDate } from '../lib/dateUtils'
import { formatMoney } from '../lib/moneyFormat'
import {
  detectStatementHeader,
  findDuplicates,
  guessMapping,
  parseStatementRows,
  parseStatementText,
  suggestCategoryForRow,
  type AmountConvention,
  type CategoryRuleRow,
  type StatementImportRow,
  type StatementMapping,
} from '../lib/statementImport'
import { supabase } from '../lib/supabase'
import {
  buildDefaultCategoryRows,
  categoriesOfKind,
  useWorkspaceAccounts,
  useWorkspaceCategories,
  useWorkspaceTransactions,
} from '../lib/workspaceData'

const IMPORTABLE_ACCOUNT_TYPES = new Set(['bank', 'cash', 'wallet', 'credit_card'])

export function StatementImportPage() {
  const { user } = useAuth()
  const { activeWorkspace, memberRole } = useWorkspace()
  const workspaceId = activeWorkspace?.id
  const queryClient = useQueryClient()
  const canWrite = memberRole === 'owner' || memberRole === 'admin' || memberRole === 'member'

  const accountsQuery = useWorkspaceAccounts(workspaceId)
  const categoriesQuery = useWorkspaceCategories(workspaceId, { autoSeed: true })
  const txQuery = useWorkspaceTransactions(workspaceId)

  const accounts = useMemo(
    () => (accountsQuery.data ?? []).filter((a) => IMPORTABLE_ACCOUNT_TYPES.has(a.account_type)),
    [accountsQuery.data],
  )
  const [selectedAccountId, setSelectedAccountId] = useState<string>('')
  const activeAccount =
    accounts.find((a) => a.id === selectedAccountId) ?? accounts[0] ?? null

  const allCategories = useMemo(() => {
    const db = categoriesQuery.data ?? []
    return db.length > 0 ? db : buildDefaultCategoryRows()
  }, [categoriesQuery.data])
  const expenseCategories = useMemo(
    () => categoriesOfKind(allCategories, 'expense').map((c) => c.name),
    [allCategories],
  )
  const incomeCategories = useMemo(
    () => categoriesOfKind(allCategories, 'income').map((c) => c.name),
    [allCategories],
  )
  const availableCategorySet = useMemo(
    () => new Set([...expenseCategories, ...incomeCategories].map((n) => n.toLowerCase())),
    [expenseCategories, incomeCategories],
  )

  const rulesQuery = useQuery<CategoryRuleRow[]>({
    queryKey: ['category-rules', workspaceId ?? ''],
    enabled: Boolean(supabase && workspaceId),
    queryFn: async () => {
      if (!supabase || !workspaceId) return []
      const { data, error } = await supabase
        .from('category_rules')
        .select('id, household_id, pattern, kind, category_name, created_by, created_at')
        .eq('household_id', workspaceId)
        .order('pattern', { ascending: true })
      if (error) throw error
      return data ?? []
    },
  })

  const importsQuery = useQuery<StatementImportRow[]>({
    queryKey: ['statement-imports', workspaceId ?? ''],
    enabled: Boolean(supabase && workspaceId),
    queryFn: async () => {
      if (!supabase || !workspaceId) return []
      const { data, error } = await supabase
        .from('statement_imports')
        .select(
          'id, household_id, account_id, file_name, rows_in_file, imported_count, duplicate_count, skipped_count, imported_expense_minor, imported_income_minor, created_by, created_at',
        )
        .eq('household_id', workspaceId)
        .order('created_at', { ascending: false })
        .limit(20)
      if (error) throw error
      return data ?? []
    },
  })

  const rules = rulesQuery.data ?? []

  // Parsed file state
  const [fileName, setFileName] = useState<string>('')
  const [rawRows, setRawRows] = useState<string[][]>([])
  const [headerRowIndex, setHeaderRowIndex] = useState<number>(0)
  const [mapping, setMapping] = useState<StatementMapping | null>(null)
  const [selectedLines, setSelectedLines] = useState<Set<number>>(() => new Set())
  const [categoryOverrides, setCategoryOverrides] = useState<Map<number, string>>(() => new Map())

  const [importing, setImporting] = useState(false)
  const [statusMessage, setStatusMessage] = useState<string | null>(null)
  const [errorMessage, setErrorMessage] = useState<string | null>(null)

  // Rule creator form
  const [newRulePattern, setNewRulePattern] = useState('')
  const [newRuleKind, setNewRuleKind] = useState<'expense' | 'income'>('expense')
  const [newRuleCategory, setNewRuleCategory] = useState('Miscellaneous')

  const headerCells = rawRows[headerRowIndex] ?? []

  const parsedRows = useMemo(() => {
    if (!mapping || rawRows.length === 0) return []
    return parseStatementRows(rawRows, headerRowIndex, mapping)
  }, [headerRowIndex, mapping, rawRows])

  const duplicateFlags = useMemo(() => {
    if (!activeAccount || parsedRows.length === 0) return parsedRows.map(() => false)
    const txData = txQuery.data
    const existing = (txData?.transactions ?? [])
      .filter(
        (tx) =>
          tx.account_id === activeAccount.id &&
          tx.reversal_of_id === null &&
          !(txData?.reversedIds.has(tx.id) ?? false) &&
          (tx.transaction_type === 'expense' || tx.transaction_type === 'income'),
      )
      .map((tx) => ({
        dateIso: tx.transaction_date,
        amountMinor: tx.amount_minor,
        moneyOut: tx.transaction_type === 'expense',
      }))
    return findDuplicates(parsedRows, existing)
  }, [activeAccount, parsedRows, txQuery.data])

  const handleFileChange = async (event: ChangeEvent<HTMLInputElement>) => {
    const file = event.target.files?.[0]
    if (!file) return
    setErrorMessage(null)
    setStatusMessage(null)
    try {
      const text = await file.text()
      const rows = parseStatementText(text)
      if (rows.length < 2) {
        setErrorMessage('Could not find enough rows in this file. Try a CSV or HTML-table export.')
        return
      }
      const detected = detectStatementHeader(rows)
      const hIdx = detected?.rowIndex ?? 0
      const isCard = activeAccount?.account_type === 'credit_card'
      const guessed = detected
        ? guessMapping(rows, detected, isCard)
        : {
            columns: {
              date: 0,
              description: rows[0].length > 1 ? 1 : null,
              debit: null,
              credit: null,
              amount: rows[0].length > 2 ? 2 : null,
              direction: null,
              balance: null,
              reference: null,
            },
            dayFirst: true,
            convention: (isCard ? 'positiveIsMoneyOut' : 'negativeIsMoneyOut') as AmountConvention,
          }

      setFileName(file.name)
      setRawRows(rows)
      setHeaderRowIndex(hIdx)
      setMapping(guessed)
      setCategoryOverrides(new Map())

      // Default select all valid, non-duplicate rows
      const preview = parseStatementRows(rows, hIdx, guessed)
      const existing = activeAccount
        ? (txQuery.data?.transactions ?? [])
            .filter(
              (tx) =>
                tx.account_id === activeAccount.id &&
                tx.reversal_of_id === null &&
                !(txQuery.data?.reversedIds.has(tx.id) ?? false) &&
                (tx.transaction_type === 'expense' || tx.transaction_type === 'income'),
            )
            .map((tx) => ({
              dateIso: tx.transaction_date,
              amountMinor: tx.amount_minor,
              moneyOut: tx.transaction_type === 'expense',
            }))
        : []
      const dups = findDuplicates(preview, existing)
      const defaults = new Set<number>()
      preview.forEach((r, idx) => {
        if (r.isValid && !dups[idx]) defaults.add(r.lineNumber)
      })
      setSelectedLines(defaults)
    } catch (err) {
      setErrorMessage(err instanceof Error ? err.message : 'Could not read this file.')
    } finally {
      event.target.value = ''
    }
  }

  const updateColumn = (
    role: keyof StatementMapping['columns'],
    value: string,
  ) => {
    if (!mapping) return
    const idx = value === '' ? null : Number.parseInt(value, 10)
    setMapping({
      ...mapping,
      columns: {
        ...mapping.columns,
        [role]: Number.isFinite(idx as number) ? idx : null,
      },
    })
  }

  const handleImport = async () => {
    if (!supabase || !workspaceId || !user || !activeAccount || !canWrite) return
    const chosen = parsedRows.filter((r) => r.isValid && selectedLines.has(r.lineNumber))
    if (chosen.length === 0) {
      setErrorMessage('Select at least one valid row to import.')
      return
    }
    setImporting(true)
    setErrorMessage(null)
    setStatusMessage(null)

    let expenseTotal = 0
    let incomeTotal = 0
    const inserts = chosen.map((r) => {
      if (r.moneyOut) expenseTotal += r.amountMinor
      else incomeTotal += r.amountMinor
      const category =
        categoryOverrides.get(r.lineNumber) ??
        suggestCategoryForRow({
          description: r.description,
          moneyOut: r.moneyOut,
          rules,
          availableCategories: availableCategorySet,
        })
      return {
        household_id: workspaceId,
        transaction_type: (r.moneyOut ? 'expense' : 'income') as 'expense' | 'income',
        account_id: activeAccount.id,
        transfer_account_id: null,
        amount_minor: r.amountMinor,
        currency_code: activeAccount.currency_code,
        category_name: category,
        description: r.description ? r.description.slice(0, 500) : null,
        transaction_date: r.dateIso!,
        created_by: user.id,
      }
    })

    const dupCount = duplicateFlags.filter(Boolean).length
    const skippedCount = Math.max(0, parsedRows.length - chosen.length - dupCount)

    try {
      const { error: txErr } = await supabase.from('transactions').insert(inserts)
      if (txErr) throw txErr

      await supabase.from('statement_imports').insert({
        household_id: workspaceId,
        account_id: activeAccount.id,
        file_name: fileName ? fileName.slice(0, 200) : null,
        rows_in_file: parsedRows.length,
        imported_count: chosen.length,
        duplicate_count: dupCount,
        skipped_count: skippedCount,
        imported_expense_minor: expenseTotal,
        imported_income_minor: incomeTotal,
        created_by: user.id,
      })

      await Promise.all([
        queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.transactions(workspaceId) }),
        queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.accounts(workspaceId) }),
        queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.dashboard(workspaceId) }),
        queryClient.invalidateQueries({ queryKey: ['statement-imports', workspaceId] }),
      ])

      setStatusMessage(`Imported ${chosen.length} transactions into ${activeAccount.name}.`)
      setRawRows([])
      setMapping(null)
      setFileName('')
      setSelectedLines(new Set())
      setCategoryOverrides(new Map())
    } catch (err) {
      setErrorMessage(err instanceof Error ? err.message : 'Import failed.')
    } finally {
      setImporting(false)
    }
  }

  const handleAddRule = async () => {
    if (!supabase || !workspaceId || !user || !canWrite) return
    const pattern = newRulePattern.trim()
    if (pattern.length < 2) {
      setErrorMessage('Rule keyword must be at least 2 characters.')
      return
    }
    setErrorMessage(null)
    try {
      const { error } = await supabase.from('category_rules').insert({
        household_id: workspaceId,
        pattern,
        kind: newRuleKind,
        category_name: newRuleCategory,
        created_by: user.id,
      })
      if (error) throw error
      setNewRulePattern('')
      await queryClient.invalidateQueries({ queryKey: ['category-rules', workspaceId] })
      setStatusMessage(`Added rule "${pattern}" → ${newRuleCategory}.`)
    } catch (err) {
      setErrorMessage(err instanceof Error ? err.message : 'Could not add rule.')
    }
  }

  const handleDeleteRule = async (id: string) => {
    if (!supabase || !workspaceId || !canWrite) return
    try {
      const { error } = await supabase.from('category_rules').delete().eq('id', id)
      if (error) throw error
      await queryClient.invalidateQueries({ queryKey: ['category-rules', workspaceId] })
    } catch (err) {
      setErrorMessage(err instanceof Error ? err.message : 'Could not delete rule.')
    }
  }

  const toggleLine = (lineNumber: number) => {
    const next = new Set(selectedLines)
    if (next.has(lineNumber)) next.delete(lineNumber)
    else next.add(lineNumber)
    setSelectedLines(next)
  }

  const dupCount = duplicateFlags.filter(Boolean).length
  const validSelectedCount = parsedRows.filter(
    (r) => r.isValid && selectedLines.has(r.lineNumber),
  ).length

  return (
    <div className="space-y-6">
      <div>
        <h1 className="text-2xl font-bold tracking-tight text-ink">Statement Import</h1>
        <p className="mt-1 text-sm text-ink-soft">
          Import bank or credit card CSV, TSV, and HTML-table statement exports with duplicate
          detection and auto-categorisation rules.
        </p>
      </div>

      {statusMessage && (
        <div className="flex items-center gap-2 rounded-2xl border border-green-200 bg-green-50 px-4 py-3 text-sm text-positive">
          <CheckCircle2 className="h-4 w-4 shrink-0" />
          <span>{statusMessage}</span>
        </div>
      )}

      {errorMessage && (
        <div className="flex items-center gap-2 rounded-2xl border border-red-200 bg-red-50 px-4 py-3 text-sm text-negative">
          <AlertCircle className="h-4 w-4 shrink-0" />
          <span>{errorMessage}</span>
        </div>
      )}

      {/* Upload & Target Account beside Recent Imports */}
      <div className="grid gap-6 lg:grid-cols-12">
        <div className="card-surface flex flex-col justify-between gap-4 p-6 lg:col-span-7">
          <div className="flex flex-wrap items-end justify-between gap-4">
            <label className="block min-w-[220px] flex-1 space-y-1.5">
              <span className="text-xs font-semibold text-ink-soft">Target account</span>
              <select
                value={activeAccount?.id ?? ''}
                onChange={(e) => setSelectedAccountId(e.target.value)}
                className="input-surface py-2 text-sm"
              >
                {accounts.map((a) => (
                  <option key={a.id} value={a.id}>
                    {a.name} ({a.account_type.replace('_', ' ')}, {a.currency_code})
                  </option>
                ))}
              </select>
            </label>

            <label
              className={`btn-gradient inline-flex shrink-0 cursor-pointer items-center gap-2 rounded-full px-5 py-2.5 text-sm font-semibold whitespace-nowrap ${
                !activeAccount || !canWrite ? 'pointer-events-none opacity-50' : ''
              }`}
            >
              <Upload className="h-4 w-4" />
              <span>{fileName ? `Replace ${fileName}` : 'Choose CSV / HTML file'}</span>
              <input
                type="file"
                accept=".csv,.tsv,.txt,.html,.htm,.xls,text/csv,text/html,text/plain"
                onChange={(e) => void handleFileChange(e)}
                className="hidden"
              />
            </label>
          </div>

          <p className="text-xs text-ink-soft">
            Supports CSV, TSV, delimited text, and HTML-table <code className="rounded bg-canvas px-1">.xls</code> exports (XLSX, PDF, and OCR remain mobile-only).
          </p>
        </div>

        <div className="card-surface space-y-3 p-6 lg:col-span-5">
          <div className="flex items-center gap-2">
            <History className="h-4 w-4 text-ink-soft" />
            <h2 className="text-base font-bold text-ink">Recent imports</h2>
          </div>
          <div className="max-h-44 divide-y divide-outline overflow-y-auto">
            {(importsQuery.data ?? []).length === 0 ? (
              <p className="py-3 text-xs text-ink-soft">No statements imported yet.</p>
            ) : (
              (importsQuery.data ?? []).map((imp) => (
                <div key={imp.id} className="flex items-center justify-between gap-2 py-2.5 text-xs">
                  <div className="min-w-0">
                    <p className="truncate font-semibold text-ink">{imp.file_name || 'Statement file'}</p>
                    <p className="text-ink-soft">
                      {formatIsoDate(imp.created_at.slice(0, 10))} · {imp.imported_count} imported ·{' '}
                      {imp.duplicate_count} dup · {imp.skipped_count} skipped
                    </p>
                  </div>
                  <span className="shrink-0 font-semibold text-ink">
                    {imp.rows_in_file} rows
                  </span>
                </div>
              ))
            )}
          </div>
        </div>
      </div>

      {/* Column Mapping + Review */}
      {mapping && rawRows.length > 0 && (
        <div className="space-y-5">
          <div className="card-surface space-y-4 p-6">
            <div className="flex flex-wrap items-center justify-between gap-2">
              <div className="flex items-center gap-2">
                <FileSpreadsheet className="h-5 w-5 text-violet-accent" />
                <h2 className="text-base font-bold text-ink">Column mapping</h2>
              </div>
              <div className="flex flex-wrap items-center gap-3 text-xs">
                <label className="inline-flex items-center gap-1.5 font-medium text-ink-soft">
                  <input
                    type="checkbox"
                    checked={mapping.dayFirst}
                    onChange={(e) => setMapping({ ...mapping, dayFirst: e.target.checked })}
                  />
                  Day first (DD/MM/YYYY)
                </label>
                <select
                  value={mapping.convention}
                  onChange={(e) =>
                    setMapping({ ...mapping, convention: e.target.value as AmountConvention })
                  }
                  className="input-surface w-auto py-1 text-xs"
                >
                  <option value="negativeIsMoneyOut">Bank: negative is money out</option>
                  <option value="positiveIsMoneyOut">Card: positive is money out</option>
                </select>
              </div>
            </div>

            <div className="grid gap-3 sm:grid-cols-3 lg:grid-cols-6">
              {(
                [
                  { key: 'date', label: 'Date' },
                  { key: 'description', label: 'Description' },
                  { key: 'debit', label: 'Debit / Out' },
                  { key: 'credit', label: 'Credit / In' },
                  { key: 'amount', label: 'Single Amount' },
                  { key: 'direction', label: 'Dr/Cr Marker' },
                ] as { key: keyof StatementMapping['columns']; label: string }[]
              ).map(({ key, label }) => (
                <label key={key} className="block space-y-1">
                  <span className="text-[11px] font-semibold text-ink-soft">{label}</span>
                  <select
                    value={mapping.columns[key] ?? ''}
                    onChange={(e) => updateColumn(key, e.target.value)}
                    className="input-surface py-1.5 text-xs"
                  >
                    <option value="">— None —</option>
                    {headerCells.map((h, idx) => (
                      <option key={idx} value={idx}>
                        {idx + 1}: {h || `(Column ${idx + 1})`}
                      </option>
                    ))}
                  </select>
                </label>
              ))}
            </div>
          </div>

          <div className="card-surface overflow-hidden">
            <div className="flex flex-wrap items-center justify-between gap-3 border-b border-outline px-6 py-4">
              <div className="text-sm">
                <span className="font-bold text-ink">{parsedRows.length} rows detected</span>
                <span className="mx-2 text-ink-soft">·</span>
                <span className="font-semibold text-positive">{validSelectedCount} selected</span>
                {dupCount > 0 && (
                  <>
                    <span className="mx-2 text-ink-soft">·</span>
                    <span className="font-semibold text-amber-700">{dupCount} possible duplicate(s)</span>
                  </>
                )}
              </div>

              <button
                type="button"
                disabled={importing || validSelectedCount === 0 || !canWrite}
                onClick={() => void handleImport()}
                className="btn-gradient rounded-full px-5 py-2 text-sm font-semibold disabled:opacity-50"
              >
                {importing ? 'Importing...' : `Import ${validSelectedCount} rows`}
              </button>
            </div>

            <div className="overflow-x-auto">
              <table className="w-full text-left text-sm">
                <thead className="border-b border-outline bg-canvas/60 text-xs font-semibold text-ink-soft">
                  <tr>
                    <th className="w-10 px-4 py-3" />
                    <th className="px-4 py-3">Date</th>
                    <th className="px-4 py-3">Description</th>
                    <th className="px-4 py-3">Category</th>
                    <th className="px-4 py-3 text-right">Amount</th>
                    <th className="px-4 py-3">Status</th>
                  </tr>
                </thead>
                <tbody className="divide-y divide-outline">
                  {parsedRows.slice(0, 250).map((row, idx) => {
                    const isDup = duplicateFlags[idx]
                    const catOptions = row.moneyOut ? expenseCategories : incomeCategories
                    const suggested =
                      categoryOverrides.get(row.lineNumber) ??
                      suggestCategoryForRow({
                        description: row.description,
                        moneyOut: row.moneyOut,
                        rules,
                        availableCategories: availableCategorySet,
                      })
                    return (
                      <tr key={row.lineNumber} className={!row.isValid ? 'bg-red-50/40' : isDup ? 'bg-amber-50/40' : ''}>
                        <td className="px-4 py-2.5">
                          <input
                            type="checkbox"
                            disabled={!row.isValid}
                            checked={row.isValid && selectedLines.has(row.lineNumber)}
                            onChange={() => toggleLine(row.lineNumber)}
                          />
                        </td>
                        <td className="px-4 py-2.5 whitespace-nowrap text-xs text-ink">
                          {row.dateIso ? formatIsoDate(row.dateIso) : '—'}
                        </td>
                        <td className="max-w-xs truncate px-4 py-2.5 text-ink" title={row.description}>
                          {row.description || '—'}
                        </td>
                        <td className="px-4 py-2.5">
                          <select
                            disabled={!row.isValid}
                            value={suggested}
                            onChange={(e) => {
                              const next = new Map(categoryOverrides)
                              next.set(row.lineNumber, e.target.value)
                              setCategoryOverrides(next)
                            }}
                            className="input-surface w-44 py-1 text-xs"
                          >
                            {!catOptions.includes(suggested) && (
                              <option value={suggested}>{suggested}</option>
                            )}
                            {catOptions.map((c) => (
                              <option key={c} value={c}>
                                {c}
                              </option>
                            ))}
                          </select>
                        </td>
                        <td
                          className={`px-4 py-2.5 text-right font-semibold whitespace-nowrap ${
                            row.moneyOut ? 'text-negative' : 'text-positive'
                          }`}
                        >
                          {row.amountMinor > 0
                            ? `${row.moneyOut ? '-' : '+'}${formatMoney(
                                row.amountMinor,
                                activeAccount?.currency_code ?? 'INR',
                                { decimalDigits: 2 },
                              )}`
                            : '—'}
                        </td>
                        <td className="px-4 py-2.5 text-xs">
                          {row.error ? (
                            <span className="text-negative">{row.error}</span>
                          ) : isDup ? (
                            <span className="rounded-full bg-amber-100 px-2 py-0.5 font-semibold text-amber-800">
                              Duplicate
                            </span>
                          ) : (
                            <span className="text-positive">Ready</span>
                          )}
                        </td>
                      </tr>
                    )
                  })}
                </tbody>
              </table>
            </div>
          </div>
        </div>
      )}

      {/* Category Rules (full width below) */}
      <div className="card-surface space-y-4 p-6">
        <div className="flex flex-wrap items-center justify-between gap-3">
          <h2 className="text-base font-bold text-ink">Category rules</h2>
          <div className="flex flex-wrap items-center gap-2">
            <input
              type="text"
              placeholder="Keyword (e.g. Swiggy)"
              value={newRulePattern}
              onChange={(e) => setNewRulePattern(e.target.value)}
              className="input-surface min-w-[160px] flex-1 py-1.5 text-xs sm:w-48 sm:flex-none"
            />
            <select
              value={newRuleKind}
              onChange={(e) => setNewRuleKind(e.target.value as 'expense' | 'income')}
              className="input-surface w-24 py-1.5 text-xs"
            >
              <option value="expense">Expense</option>
              <option value="income">Income</option>
            </select>
            <select
              value={newRuleCategory}
              onChange={(e) => setNewRuleCategory(e.target.value)}
              className="input-surface w-40 py-1.5 text-xs"
            >
              {(newRuleKind === 'expense' ? expenseCategories : incomeCategories).map((c) => (
                <option key={c} value={c}>
                  {c}
                </option>
              ))}
            </select>
            <button
              type="button"
              disabled={!canWrite}
              onClick={() => void handleAddRule()}
              className="btn-gradient rounded-full px-4 py-1.5 text-xs font-semibold disabled:opacity-50"
            >
              Add rule
            </button>
          </div>
        </div>

        <div className="divide-y divide-outline md:grid md:grid-cols-2 md:gap-x-8 md:divide-y-0 lg:grid-cols-3">
          {rules.length === 0 ? (
            <p className="py-3 text-xs text-ink-soft md:col-span-2 lg:col-span-3">
              No custom rules saved yet.
            </p>
          ) : (
            rules.map((rule) => (
              <div
                key={rule.id}
                className="flex items-center justify-between gap-2 border-b border-outline/70 py-2.5 text-xs"
              >
                <div className="min-w-0 truncate">
                  <span className="font-semibold text-ink">&ldquo;{rule.pattern}&rdquo;</span>
                  <span className="mx-1.5 text-ink-soft">→</span>
                  <span className="text-violet-accent">{rule.category_name}</span>
                  <span className="ml-1.5 text-ink-soft">({rule.kind})</span>
                </div>
                {canWrite && (
                  <button
                    type="button"
                    onClick={() => void handleDeleteRule(rule.id)}
                    className="shrink-0 rounded-lg p-1 text-ink-soft hover:bg-canvas hover:text-negative"
                    title="Delete rule"
                  >
                    <Trash2 className="h-3.5 w-3.5" />
                  </button>
                )}
              </div>
            ))
          )}
        </div>
      </div>
    </div>
  )
}
