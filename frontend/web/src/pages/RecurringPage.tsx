import { useQueryClient } from '@tanstack/react-query'
import {
  AlertCircle,
  ArrowDownLeft,
  ArrowLeftRight,
  ArrowUpRight,
  Bolt,
  CheckCircle2,
  Loader2,
  MoreHorizontal,
  PauseCircle,
  Pencil,
  PlayCircle,
  Plus,
  ReceiptText,
  SkipForward,
  Trash2,
  TrendingUp,
  X,
} from 'lucide-react'
import { useEffect, useMemo, useRef, useState } from 'react'
import { RecurringDrawer } from '../components/RecurringDrawer'
import { useWorkspace, workspaceQueryKeys } from '../contexts/WorkspaceContext'
import { formatIsoDate, formatRelativeIstDay, shiftIsoDate, todayIstIso } from '../lib/dateUtils'
import { formatMoney } from '../lib/moneyFormat'
import {
  confirmRecurringOccurrence,
  deleteOrStopRecurringTransaction,
  describeRecurringError,
  isRecurringDue,
  isRecurringFinished,
  minorToInputText,
  monthlyEquivalentMinor,
  parsePositiveMinor,
  postDueRecurringTransactions,
  recurringKindOf,
  recurringTitle,
  scheduleDescription,
  setRecurringActive,
  skipRecurringOccurrence,
  useWorkspaceRecurringTransactions,
  type RecurringKind,
  type RecurringRow,
} from '../lib/recurringRules'
import { useWorkspaceAccounts } from '../lib/workspaceData'

type FilterKey = 'all' | RecurringKind

const FILTER_OPTIONS: { key: FilterKey; label: string }[] = [
  { key: 'all', label: 'All' },
  { key: 'bills', label: 'Bills' },
  { key: 'emis', label: 'EMIs & SIPs' },
  { key: 'income', label: 'Income' },
  { key: 'subscriptions', label: 'Subscriptions' },
  { key: 'other', label: 'Other' },
]

function formatMoneyShort(amountMinor: number, currency: string): string {
  return formatMoney(amountMinor, currency, {
    decimalDigits: amountMinor % 100 === 0 ? 0 : 2,
  })
}

export function RecurringPage() {
  const { activeWorkspace, memberRole } = useWorkspace()
  const queryClient = useQueryClient()
  const workspaceId = activeWorkspace?.id
  const canEdit = Boolean(memberRole && memberRole !== 'viewer')
  const todayIso = todayIstIso()

  const accountsQuery = useWorkspaceAccounts(workspaceId)
  const accounts = accountsQuery.data ?? []
  const recurringQuery = useWorkspaceRecurringTransactions(workspaceId)
  const items = recurringQuery.data ?? []

  const [filter, setFilter] = useState<FilterKey>('all')
  const [drawerOpen, setDrawerOpen] = useState(false)
  const [editingItem, setEditingItem] = useState<RecurringRow | null>(null)
  const [confirmItem, setConfirmItem] = useState<RecurringRow | null>(null)
  const [confirmAmountText, setConfirmAmountText] = useState('')
  const [confirmError, setConfirmError] = useState<string | null>(null)
  const [deleteTarget, setDeleteTarget] = useState<RecurringRow | null>(null)
  const [menuOpenId, setMenuOpenId] = useState<string | null>(null)
  const [busyId, setBusyId] = useState<string | null>(null)
  const [banner, setBanner] = useState<{ kind: 'success' | 'error'; text: string } | null>(null)

  const postedForWorkspaceRef = useRef<string | null>(null)

  // Auto-post due recurring items once per workspace load (matching Flutter app-open behavior).
  useEffect(() => {
    if (!workspaceId || !canEdit || postedForWorkspaceRef.current === workspaceId) return
    postedForWorkspaceRef.current = workspaceId
    void (async () => {
      const posted = await postDueRecurringTransactions(workspaceId)
      if (posted > 0) {
        setBanner({
          kind: 'success',
          text: `Posted ${posted} due recurring transaction${posted === 1 ? '' : 's'}.`,
        })
        await Promise.all([
          queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.recurring(workspaceId) }),
          queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.transactions(workspaceId) }),
          queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.accounts(workspaceId) }),
          queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.dashboard(workspaceId) }),
        ])
      }
    })()
  }, [workspaceId, canEdit, queryClient])

  useEffect(() => {
    if (!menuOpenId) return
    const handleOutside = () => setMenuOpenId(null)
    window.addEventListener('click', handleOutside)
    return () => window.removeEventListener('click', handleOutside)
  }, [menuOpenId])

  const accountNames = useMemo(() => {
    const map = new Map<string, string>()
    for (const a of accounts) map.set(a.id, a.name)
    return map
  }, [accounts])

  const accountTypes = useMemo(() => {
    const map = new Map<string, string>()
    for (const a of accounts) map.set(a.id, a.account_type)
    return map
  }, [accounts])

  const counts = useMemo(() => {
    const result: Record<RecurringKind, number> = {
      bills: 0,
      emis: 0,
      income: 0,
      subscriptions: 0,
      other: 0,
    }
    for (const item of items) {
      result[recurringKindOf(item, accountTypes)] += 1
    }
    return result
  }, [items, accountTypes])

  const summary = useMemo(() => {
    const active = items.filter((r) => r.is_active)
    const currency = active[0]?.currency_code ?? activeWorkspace?.base_currency ?? 'INR'
    const weekEnd = shiftIsoDate(todayIso, 7)
    let out = 0
    let comesIn = 0
    let next7Days = 0
    for (const r of active) {
      if (r.currency_code !== currency) continue
      if (r.transaction_type === 'income') {
        comesIn += monthlyEquivalentMinor(r)
      } else {
        out += monthlyEquivalentMinor(r)
        if (r.next_due_date <= weekEnd) next7Days += r.amount_minor
      }
    }
    return { currency, out, comesIn, next7Days }
  }, [items, activeWorkspace?.base_currency, todayIso])

  const filtered = useMemo(() => {
    if (filter === 'all') return items
    return items.filter((r) => recurringKindOf(r, accountTypes) === filter)
  }, [items, filter, accountTypes])

  const { due, soon, later, stopped } = useMemo(() => {
    const fortnight = shiftIsoDate(todayIso, 14)
    const dueList = filtered.filter((r) => isRecurringDue(r, todayIso))
    const upcoming = filtered
      .filter((r) => r.is_active && !isRecurringDue(r, todayIso))
      .slice()
      .sort((a, b) => a.next_due_date.localeCompare(b.next_due_date))
    return {
      due: dueList,
      soon: upcoming.filter((r) => r.next_due_date <= fortnight),
      later: upcoming.filter((r) => r.next_due_date > fortnight),
      stopped: filtered.filter((r) => !r.is_active),
    }
  }, [filtered, todayIso])

  const invalidateAfterChange = async (postedSomething: boolean) => {
    if (!workspaceId) return
    const tasks = [
      queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.recurring(workspaceId) }),
    ]
    if (postedSomething) {
      tasks.push(
        queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.transactions(workspaceId) }),
        queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.accounts(workspaceId) }),
        queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.dashboard(workspaceId) }),
      )
    }
    await Promise.all(tasks)
  }

  const handleConfirmOpen = (item: RecurringRow) => {
    setConfirmItem(item)
    setConfirmAmountText(minorToInputText(item.amount_minor))
    setConfirmError(null)
  }

  const handleConfirmSubmit = async () => {
    if (!confirmItem) return
    const parsed = parsePositiveMinor(confirmAmountText)
    if (parsed === null || parsed <= 0) {
      setConfirmError('Enter an amount greater than zero.')
      return
    }
    setBusyId(confirmItem.id)
    setConfirmError(null)
    try {
      await confirmRecurringOccurrence(
        confirmItem.id,
        confirmItem.next_due_date,
        parsed === confirmItem.amount_minor ? null : parsed,
      )
      await invalidateAfterChange(true)
      setBanner({ kind: 'success', text: 'Transaction posted.' })
      setConfirmItem(null)
    } catch (err) {
      setConfirmError(describeRecurringError(err))
    } finally {
      setBusyId(null)
    }
  }

  const handleSkip = async (item: RecurringRow) => {
    setBusyId(item.id)
    setMenuOpenId(null)
    try {
      await skipRecurringOccurrence(item.id)
      await invalidateAfterChange(false)
      setBanner({ kind: 'success', text: `${formatIsoDate(item.next_due_date)} skipped.` })
    } catch (err) {
      setBanner({ kind: 'error', text: `Could not skip this occurrence: ${describeRecurringError(err)}` })
    } finally {
      setBusyId(null)
    }
  }

  const handleToggleActive = async (item: RecurringRow) => {
    setBusyId(item.id)
    setMenuOpenId(null)
    try {
      await setRecurringActive(item.id, !item.is_active)
      await invalidateAfterChange(false)
      setBanner({ kind: 'success', text: item.is_active ? 'Stopped.' : 'Resumed.' })
    } catch (err) {
      setBanner({
        kind: 'error',
        text: `Could not change the recurring transaction: ${describeRecurringError(err)}`,
      })
    } finally {
      setBusyId(null)
    }
  }

  const handleDeleteConfirm = async () => {
    if (!deleteTarget) return
    setBusyId(deleteTarget.id)
    try {
      const deleted = await deleteOrStopRecurringTransaction(deleteTarget.id)
      await invalidateAfterChange(false)
      setBanner({
        kind: 'success',
        text: deleted
          ? 'Deleted.'
          : 'It has payments in its history, so it was stopped instead. Those entries stay.',
      })
      setDeleteTarget(null)
    } catch (err) {
      setBanner({ kind: 'error', text: `Could not delete: ${describeRecurringError(err)}` })
      setDeleteTarget(null)
    } finally {
      setBusyId(null)
    }
  }

  const renderIcon = (item: RecurringRow) => {
    if (item.transaction_type === 'income') {
      return (
        <div className="flex h-10 w-10 shrink-0 items-center justify-center rounded-2xl bg-emerald-100 text-emerald-700">
          <ArrowDownLeft className="h-5 w-5" />
        </div>
      )
    }
    const toType = item.transfer_account_id ? accountTypes.get(item.transfer_account_id) : undefined
    if (toType === 'investment') {
      return (
        <div className="flex h-10 w-10 shrink-0 items-center justify-center rounded-2xl bg-emerald-100 text-emerald-700">
          <TrendingUp className="h-5 w-5" />
        </div>
      )
    }
    if (toType === 'loan' || toType === 'credit_card') {
      return (
        <div className="flex h-10 w-10 shrink-0 items-center justify-center rounded-2xl bg-pink-100 text-pink-700">
          <ReceiptText className="h-5 w-5" />
        </div>
      )
    }
    if (item.transaction_type === 'transfer') {
      return (
        <div className="flex h-10 w-10 shrink-0 items-center justify-center rounded-2xl bg-sky-100 text-sky-700">
          <ArrowLeftRight className="h-5 w-5" />
        </div>
      )
    }
    const kind = recurringKindOf(item, accountTypes)
    if (kind === 'emis') {
      return (
        <div className="flex h-10 w-10 shrink-0 items-center justify-center rounded-2xl bg-pink-100 text-pink-700">
          <ReceiptText className="h-5 w-5" />
        </div>
      )
    }
    if (kind === 'subscriptions') {
      return (
        <div className="flex h-10 w-10 shrink-0 items-center justify-center rounded-2xl bg-violet-100 text-violet-accent">
          <PlayCircle className="h-5 w-5" />
        </div>
      )
    }
    if (kind === 'bills') {
      return (
        <div className="flex h-10 w-10 shrink-0 items-center justify-center rounded-2xl bg-amber-100 text-amber-700">
          <Bolt className="h-5 w-5" />
        </div>
      )
    }
    return (
      <div className="flex h-10 w-10 shrink-0 items-center justify-center rounded-2xl bg-pink-100 text-pink-700">
        <ArrowUpRight className="h-5 w-5" />
      </div>
    )
  }

  const renderGroup = (title: string, rows: RecurringRow[], isDueSection = false) => (
    <section className="space-y-3">
      <h3
        className={`px-1 text-xs font-extrabold tracking-[0.08em] uppercase ${
          isDueSection ? 'text-amber-800' : 'text-ink-soft'
        }`}
      >
        {title} ({rows.length})
      </h3>
      <div className="grid gap-4 md:grid-cols-2 xl:grid-cols-3">
        {rows.map((item) => {
          const isIncome = item.transaction_type === 'income'
          const fromName = accountNames.get(item.account_id) ?? 'Account'
          const toName = item.transfer_account_id ? accountNames.get(item.transfer_account_id) : undefined
          const where = toName ? `${fromName} → ${toName}` : isIncome ? `into ${fromName}` : fromName
          const finished = isRecurringFinished(item)
          const when = finished
            ? `Finished${item.end_date ? ` ${formatIsoDate(item.end_date)}` : ''}`
            : !item.is_active
              ? scheduleDescription({
                  frequency: item.frequency,
                  intervalCount: item.interval_count,
                  startDate: item.start_date,
                  dueDay: item.anchor_day,
                })
              : formatRelativeIstDay(item.next_due_date, todayIso)
          const isBusy = busyId === item.id

          return (
            <div
              key={item.id}
              className={`card-surface overflow-visible p-5 transition hover:-translate-y-0.5 hover:border-violet-200 ${
                isDueSection ? 'border-amber-200/90 bg-amber-50/30' : ''
              }`}
            >
              <div className="flex items-start gap-3">
                {renderIcon(item)}
                <div className="min-w-0 flex-1">
                  <div className="flex items-start justify-between gap-3">
                    <div className="min-w-0">
                      <p className="truncate text-sm font-semibold text-ink">
                        {recurringTitle(item, accountNames)}
                      </p>
                      <p className="truncate text-xs text-ink-soft">
                        {when} · {where}
                      </p>
                    </div>
                    <div className="flex shrink-0 items-center gap-2">
                      <span
                        className={`text-sm font-bold tabular-nums ${
                          isIncome ? 'text-positive' : 'text-ink'
                        }`}
                      >
                        {isIncome ? '+' : ''}
                        {formatMoneyShort(item.amount_minor, item.currency_code)}
                      </span>
                      {canEdit && (
                        <div className="relative">
                          <button
                            type="button"
                            disabled={isBusy}
                            aria-label="Schedule actions"
                            onClick={(e) => {
                              e.stopPropagation()
                              setMenuOpenId((prev) => (prev === item.id ? null : item.id))
                            }}
                            className="rounded-lg p-1 text-ink-soft transition hover:bg-canvas hover:text-ink disabled:opacity-50"
                          >
                            <MoreHorizontal className="h-4 w-4" />
                          </button>
                          {menuOpenId === item.id && (
                            <div
                              onClick={(e) => e.stopPropagation()}
                              className="absolute right-0 z-20 mt-1 w-44 rounded-2xl border border-outline bg-white p-1.5 shadow-xl"
                            >
                              <button
                                type="button"
                                onClick={() => {
                                  setMenuOpenId(null)
                                  setEditingItem(item)
                                  setDrawerOpen(true)
                                }}
                                className="flex w-full items-center gap-2 rounded-xl px-3 py-2 text-left text-xs font-semibold text-ink hover:bg-canvas"
                              >
                                <Pencil className="h-3.5 w-3.5 text-ink-soft" />
                                Edit
                              </button>
                              {item.is_active && (
                                <button
                                  type="button"
                                  onClick={() => void handleSkip(item)}
                                  className="flex w-full items-center gap-2 rounded-xl px-3 py-2 text-left text-xs font-semibold text-ink hover:bg-canvas"
                                >
                                  <SkipForward className="h-3.5 w-3.5 text-ink-soft" />
                                  Skip next one
                                </button>
                              )}
                              <button
                                type="button"
                                onClick={() => void handleToggleActive(item)}
                                className="flex w-full items-center gap-2 rounded-xl px-3 py-2 text-left text-xs font-semibold text-ink hover:bg-canvas"
                              >
                                {item.is_active ? (
                                  <>
                                    <PauseCircle className="h-3.5 w-3.5 text-ink-soft" />
                                    Stop
                                  </>
                                ) : (
                                  <>
                                    <PlayCircle className="h-3.5 w-3.5 text-positive" />
                                    Resume
                                  </>
                                )}
                              </button>
                              <button
                                type="button"
                                onClick={() => {
                                  setMenuOpenId(null)
                                  setDeleteTarget(item)
                                }}
                                className="flex w-full items-center gap-2 rounded-xl px-3 py-2 text-left text-xs font-semibold text-negative hover:bg-red-50"
                              >
                                <Trash2 className="h-3.5 w-3.5" />
                                Delete
                              </button>
                            </div>
                          )}
                        </div>
                      )}
                    </div>
                  </div>

                  <div className="mt-2 flex flex-wrap items-center gap-2">
                    {finished ? (
                      <span className="inline-flex rounded-lg bg-canvas px-2 py-0.5 text-[11px] font-bold text-ink-soft">
                        Finished
                      </span>
                    ) : !item.is_active ? (
                      <span className="inline-flex rounded-lg bg-canvas px-2 py-0.5 text-[11px] font-bold text-ink-soft">
                        Paused
                      </span>
                    ) : item.auto_post ? (
                      <span className="inline-flex rounded-lg bg-emerald-100 px-2 py-0.5 text-[11px] font-bold text-emerald-700">
                        Auto
                      </span>
                    ) : (
                      <span className="inline-flex rounded-lg bg-amber-100 px-2 py-0.5 text-[11px] font-bold text-amber-800">
                        Ask me
                      </span>
                    )}
                    {item.step_up_bps != null && (
                      <span className="inline-flex rounded-lg bg-violet-100 px-2 py-0.5 text-[11px] font-bold text-violet-accent">
                        Step-up +{(item.step_up_bps / 100).toFixed(item.step_up_bps % 100 === 0 ? 0 : 2)}%/yr
                      </span>
                    )}
                    {item.step_up_minor != null && (
                      <span className="inline-flex rounded-lg bg-violet-100 px-2 py-0.5 text-[11px] font-bold text-violet-accent">
                        Step-up +{formatMoneyShort(item.step_up_minor, item.currency_code)}/yr
                      </span>
                    )}
                    <span className="text-[11px] text-ink-soft">{item.category_name}</span>
                  </div>

                  {isDueSection && canEdit && (
                    <div className="mt-2.5 flex flex-wrap items-center gap-2">
                      <button
                        type="button"
                        disabled={isBusy}
                        onClick={() => handleConfirmOpen(item)}
                        className="btn-gradient inline-flex items-center gap-1.5 rounded-xl px-3.5 py-1.5 text-xs font-semibold"
                      >
                        {isBusy && <Loader2 className="h-3.5 w-3.5 animate-spin" />}
                        <span>{item.auto_post ? 'Post now' : 'Enter amount'}</span>
                      </button>
                      <button
                        type="button"
                        disabled={isBusy}
                        onClick={() => void handleSkip(item)}
                        className="rounded-xl border border-outline bg-white px-3.5 py-1.5 text-xs font-semibold text-ink-soft transition hover:bg-canvas hover:text-ink disabled:opacity-50"
                      >
                        Skip
                      </button>
                    </div>
                  )}
                </div>
              </div>
            </div>
          )
        })}
      </div>
    </section>
  )

  return (
    <div className="space-y-6">
      <div className="flex flex-wrap items-end justify-between gap-4">
        <div>
          <h1 className="text-2xl font-bold tracking-tight text-ink">Recurring</h1>
          <p className="mt-1 text-sm text-ink-soft">Rent, EMIs, SIPs, bills and salary.</p>
        </div>
        <div className="flex flex-wrap items-center justify-end gap-2">
          {items.length > 0 && (
            <div className="flex flex-wrap items-center gap-1.5">
              {FILTER_OPTIONS.filter((opt) => opt.key !== 'other' || counts.other > 0).map((opt) => {
                const count = opt.key === 'all' ? items.length : counts[opt.key]
                const selected = filter === opt.key
                return (
                  <button
                    key={opt.key}
                    type="button"
                    onClick={() => setFilter(opt.key)}
                    className={`rounded-full px-3 py-1.5 text-xs font-semibold transition ${
                      selected
                        ? 'bg-violet-accent text-white shadow-xs'
                        : 'border border-outline bg-white text-ink-soft hover:border-violet-300 hover:text-ink'
                    }`}
                  >
                    {opt.key === 'all'
                      ? `${opt.label} ${items.length}`
                      : count === 0
                        ? opt.label
                        : `${opt.label} ${count}`}
                  </button>
                )
              })}
            </div>
          )}
          {canEdit && (
            <button
              type="button"
              onClick={() => {
                setEditingItem(null)
                setDrawerOpen(true)
              }}
              className="btn-gradient inline-flex shrink-0 items-center gap-1.5 rounded-full px-4 py-2 text-sm font-semibold whitespace-nowrap"
            >
              <Plus className="h-4 w-4" />
              <span>Add recurring</span>
            </button>
          )}
        </div>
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
            aria-label="Dismiss message"
            className="rounded-lg p-1 hover:bg-black/5"
          >
            <X className="h-4 w-4" />
          </button>
        </div>
      )}

      {recurringQuery.isLoading ? (
        <div className="card-surface flex items-center justify-center gap-2 p-10 text-sm text-ink-soft">
          <Loader2 className="h-4 w-4 animate-spin" />
          <span>Loading recurring schedules…</span>
        </div>
      ) : recurringQuery.isError ? (
        <div className="card-surface p-6 text-center">
          <AlertCircle className="mx-auto h-8 w-8 text-negative" />
          <p className="mt-2 text-sm font-medium text-ink">
            {describeRecurringError(recurringQuery.error)}
          </p>
          <button
            type="button"
            onClick={() => void recurringQuery.refetch()}
            className="btn-gradient mt-4 rounded-full px-4 py-2 text-sm font-semibold"
          >
            Try again
          </button>
        </div>
      ) : (
        <>
          {items.length > 0 && (
            <div className="grid grid-cols-2 gap-4 lg:grid-cols-4">
              <div className="card-surface p-5">
                <p className="text-xs font-semibold text-ink-soft">Goes out a month</p>
                <p className="mt-1.5 text-2xl font-bold tabular-nums text-pink-text">
                  {formatMoneyShort(summary.out, summary.currency)}
                </p>
              </div>
              <div className="card-surface p-5">
                <p className="text-xs font-semibold text-ink-soft">Comes in</p>
                <p className="mt-1.5 text-2xl font-bold tabular-nums text-positive">
                  {formatMoneyShort(summary.comesIn, summary.currency)}
                </p>
              </div>
              <div className="card-surface p-5">
                <p className="text-xs font-semibold text-ink-soft">Next 7 days</p>
                <p className="mt-1.5 text-2xl font-bold tabular-nums text-ink">
                  {formatMoneyShort(summary.next7Days, summary.currency)}
                </p>
              </div>
              <div className="card-surface p-5">
                <p className="text-xs font-semibold text-ink-soft">Active rules</p>
                <p className="mt-1.5 text-2xl font-bold tabular-nums text-violet-accent">
                  {items.filter((r) => r.is_active).length}
                </p>
                <p className="mt-1 text-xs text-ink-soft">
                  {due.length > 0 ? `${due.length} due now` : `${stopped.length} paused`}
                </p>
              </div>
            </div>
          )}

          {items.length === 0 ? (
            <div className="card-surface p-8 text-center text-sm text-ink-soft">
              {canEdit
                ? 'Nothing here yet. Click "Add recurring" to set up your first one.'
                : 'Nothing here yet.'}
            </div>
          ) : filtered.length === 0 ? (
            <div className="card-surface p-8 text-center text-sm text-ink-soft">
              Nothing under this one.
            </div>
          ) : (
            <div className="space-y-4">
              {due.length > 0 && renderGroup('Due now', due, true)}
              {soon.length > 0 && renderGroup('This week and next', soon)}
              {later.length > 0 && renderGroup('Later', later)}
              {stopped.length > 0 && renderGroup('Stopped or finished', stopped)}
            </div>
          )}

          {items.length > 0 && (
            <p className="px-1 text-xs text-ink-soft">
              Auto posts on the day. Ask me waits for you to check the amount first. Either is
              skipped if the account is short, and you are told.
            </p>
          )}
        </>
      )}

      <RecurringDrawer
        open={drawerOpen}
        onClose={() => {
          setDrawerOpen(false)
          setEditingItem(null)
        }}
        accounts={accounts}
        existing={editingItem}
        onSaved={(message) => setBanner({ kind: 'success', text: message })}
      />

      {/* Confirm / post occurrence modal */}
      {confirmItem && (
        <div className="fixed inset-0 z-50 flex items-center justify-center p-4">
          <button
            type="button"
            aria-label="Close confirm dialog"
            onClick={() => setConfirmItem(null)}
            className="fixed inset-0 bg-ink/30 backdrop-blur-[2px]"
          />
          <div className="relative z-10 w-full max-w-sm rounded-3xl border border-outline bg-white p-6 shadow-2xl">
            <h3 className="text-lg font-bold text-ink">Post {confirmItem.category_name}</h3>
            <p className="mt-1 text-xs text-ink-soft">
              Due {formatIsoDate(confirmItem.next_due_date)}. Change the amount if this one is
              different.
            </p>
            <div className="mt-4">
              <label className="mb-1.5 block text-xs font-semibold text-ink-soft">
                Amount ({confirmItem.currency_code})
              </label>
              <input
                type="text"
                inputMode="decimal"
                value={confirmAmountText}
                onChange={(e) => setConfirmAmountText(e.target.value)}
                className="input-surface"
              />
            </div>
            {confirmError && (
              <p className="mt-2 text-xs font-medium text-negative">{confirmError}</p>
            )}
            <div className="mt-5 flex justify-end gap-2">
              <button
                type="button"
                onClick={() => setConfirmItem(null)}
                className="rounded-full border border-outline px-4 py-2 text-xs font-semibold text-ink-soft hover:bg-canvas"
              >
                Cancel
              </button>
              <button
                type="button"
                disabled={busyId === confirmItem.id}
                onClick={() => void handleConfirmSubmit()}
                className="btn-gradient inline-flex items-center gap-1.5 rounded-full px-4 py-2 text-xs font-semibold"
              >
                {busyId === confirmItem.id && <Loader2 className="h-3.5 w-3.5 animate-spin" />}
                Post transaction
              </button>
            </div>
          </div>
        </div>
      )}

      {/* Delete confirmation modal */}
      {deleteTarget && (
        <div className="fixed inset-0 z-50 flex items-center justify-center p-4">
          <button
            type="button"
            aria-label="Close delete dialog"
            onClick={() => setDeleteTarget(null)}
            className="fixed inset-0 bg-ink/30 backdrop-blur-[2px]"
          />
          <div className="relative z-10 w-full max-w-sm rounded-3xl border border-outline bg-white p-6 shadow-2xl">
            <h3 className="text-lg font-bold text-ink">Delete this schedule?</h3>
            <p className="mt-2 text-xs leading-relaxed text-ink-soft">
              Only possible if nothing has been posted or skipped from it yet. Otherwise, stop it
              instead. Transactions already posted stay.
            </p>
            <div className="mt-5 flex justify-end gap-2">
              <button
                type="button"
                onClick={() => setDeleteTarget(null)}
                className="rounded-full border border-outline px-4 py-2 text-xs font-semibold text-ink-soft hover:bg-canvas"
              >
                Cancel
              </button>
              <button
                type="button"
                disabled={busyId === deleteTarget.id}
                onClick={() => void handleDeleteConfirm()}
                className="inline-flex items-center gap-1.5 rounded-full bg-negative px-4 py-2 text-xs font-semibold text-white hover:opacity-90 disabled:opacity-50"
              >
                {busyId === deleteTarget.id && <Loader2 className="h-3.5 w-3.5 animate-spin" />}
                Delete
              </button>
            </div>
          </div>
        </div>
      )}
    </div>
  )
}
