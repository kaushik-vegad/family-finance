import { useQuery, useQueryClient } from '@tanstack/react-query'
import {
  AlertCircle,
  Bell,
  CalendarClock,
  CheckCircle2,
  Clock,
  CreditCard,
  ReceiptText,
  Repeat,
  RotateCcw,
} from 'lucide-react'
import { useMemo, useState } from 'react'
import { useNavigate } from 'react-router-dom'
import { useWorkspace, workspaceQueryKeys } from '../contexts/WorkspaceContext'
import type { CardStatementSummaryRow, RecurringRow } from '../lib/analyticsRules'
import { formatIsoDate, shiftIsoDate, todayIstIso } from '../lib/dateUtils'
import { isLoanLiability } from '../lib/loanRules'
import { formatMoney } from '../lib/moneyFormat'
import {
  buildReminders,
  loadLaterReminders,
  REMINDER_NEEDS_YOU_DAYS,
  REMINDER_WINDOW_DAYS,
  saveLaterReminders,
  urgentCount,
  type LoanDetailsRow,
  type LoanReminderInput,
  type Reminder,
  type ReminderKind,
} from '../lib/reminderRules'
import { supabase } from '../lib/supabase'
import { useWorkspaceAccounts } from '../lib/workspaceData'

function dueBadgeText(daysUntil: number): string {
  if (daysUntil < -1) return `${Math.abs(daysUntil)} days overdue`
  if (daysUntil === -1) return '1 day overdue'
  if (daysUntil === 0) return 'Due today'
  if (daysUntil === 1) return 'Due tomorrow'
  return `In ${daysUntil} days`
}

function kindIcon(kind: ReminderKind) {
  switch (kind) {
    case 'cardBill':
      return CreditCard
    case 'loanEmi':
      return ReceiptText
    default:
      return Repeat
  }
}

export function RemindersPage() {
  const { activeWorkspace } = useWorkspace()
  const workspaceId = activeWorkspace?.id
  const queryClient = useQueryClient()
  const navigate = useNavigate()
  const todayIso = useMemo(() => todayIstIso(), [])

  const [laterMap, setLaterMap] = useState<Record<string, string>>(() =>
    loadLaterReminders(todayIstIso()),
  )
  const [busyId, setBusyId] = useState<string | null>(null)
  const [actionMessage, setActionMessage] = useState<string | null>(null)
  const [actionError, setActionError] = useState<string | null>(null)
  const [showHidden, setShowHidden] = useState(false)

  const accountsQuery = useWorkspaceAccounts(workspaceId)
  const accounts = accountsQuery.data ?? []

  const cardIds = useMemo(
    () => accounts.filter((a) => a.account_type === 'credit_card').map((a) => a.id),
    [accounts],
  )

  const reminderSourcesQuery = useQuery<{
    recurring: RecurringRow[]
    statements: CardStatementSummaryRow[]
    loanDetails: LoanDetailsRow[]
  }>({
    queryKey: workspaceQueryKeys.reminders(workspaceId ?? ''),
    enabled: Boolean(supabase && workspaceId),
    queryFn: async () => {
      if (!supabase || !workspaceId) {
        return { recurring: [], statements: [], loanDetails: [] }
      }
      const { data: recurring, error: recError } = await supabase
        .from('recurring_transactions')
        .select(
          'id, household_id, transaction_type, account_id, transfer_account_id, amount_minor, currency_code, category_name, description, frequency, interval_count, start_date, end_date, next_due_date, anchor_day, auto_post, is_active, step_up_bps, step_up_minor, step_up_from, created_by, created_at, updated_at',
        )
        .eq('household_id', workspaceId)
        .order('next_due_date', { ascending: true })
      if (recError) throw recError

      let statements: CardStatementSummaryRow[] = []
      if (cardIds.length > 0) {
        try {
          const { data: stmtData, error: stmtErr } = await supabase
            .from('credit_card_statement_summary')
            .select(
              'id, account_id, household_id, statement_period_start, statement_period_end, statement_date, payment_due_date, total_amount_minor, minimum_due_minor, currency_code, notes, created_at, updated_at, paid_minor, remaining_minor, minimum_paid, last_payment_date, status',
            )
            .in('account_id', cardIds)
            .neq('status', 'paid')
            .order('payment_due_date', { ascending: true })
          if (!stmtErr && stmtData) statements = stmtData
        } catch {
          // Statements optional if unavailable
        }
      }

      let loanDetails: LoanDetailsRow[] = []
      try {
        const { data: loanData, error: loanErr } = await supabase
          .from('loan_details')
          .select(
            'id, account_id, household_id, kind, counterparty, principal_minor, annual_rate_bps, tenure_months, emi_minor, start_date, next_due_date, pay_from_account_id, status, notes, emi_gst_bps, emi_auto_bill, sanctioned_minor, daily_interest, interest_only, created_by, created_at, updated_at',
          )
          .eq('household_id', workspaceId)
        if (!loanErr && loanData) loanDetails = loanData
      } catch {
        // Loans optional if unavailable
      }

      return { recurring: recurring ?? [], statements, loanDetails }
    },
  })

  const { allReminders, visibleReminders, hiddenReminders } = useMemo(() => {
    const data = reminderSourcesQuery.data
    if (!data) {
      return { allReminders: [] as Reminder[], visibleReminders: [] as Reminder[], hiddenReminders: [] as Reminder[] }
    }
    const accountNames = new Map(accounts.map((a) => [a.id, a.name]))
    const accountById = new Map(accounts.map((a) => [a.id, a]))

    const loans: LoanReminderInput[] = data.loanDetails.map((d) => {
      const acc = accountById.get(d.account_id)
      const balance = acc?.current_balance_minor ?? 0
      return {
        accountId: d.account_id,
        name: acc?.name ?? 'Loan',
        currencyCode: acc?.currency_code ?? 'INR',
        isClosed: d.status === 'closed',
        isRepaid: balance >= 0,
        isLiability: isLoanLiability(d.kind),
        hasInstalments: d.emi_minor !== null && d.emi_minor > 0,
        nextDueDateIso: d.next_due_date,
        emiMinor: d.emi_minor,
        interestOnly: Boolean(d.interest_only),
        autoBill: d.emi_auto_bill,
        payFromAccountId: d.pay_from_account_id,
      }
    })

    const built = buildReminders({
      todayIso,
      windowDays: REMINDER_WINDOW_DAYS,
      statements: data.statements,
      loans,
      recurring: data.recurring,
      accountNames,
    })

    const visible: Reminder[] = []
    const hidden: Reminder[] = []
    for (const r of built) {
      const until = laterMap[r.key]
      if (until && until > todayIso) hidden.push(r)
      else visible.push(r)
    }
    return { allReminders: built, visibleReminders: visible, hiddenReminders: hidden }
  }, [accounts, laterMap, reminderSourcesQuery.data, todayIso])

  const needsYou = visibleReminders.filter((r) => r.daysUntil <= REMINDER_NEEDS_YOU_DAYS)
  const comingUp = visibleReminders.filter((r) => r.daysUntil > REMINDER_NEEDS_YOU_DAYS)
  const urgent = urgentCount(visibleReminders)

  const handleLater = (r: Reminder) => {
    const tomorrow = shiftIsoDate(todayIso, 1)
    const next = { ...laterMap, [r.key]: tomorrow }
    setLaterMap(next)
    saveLaterReminders(next)
    setActionMessage(`${r.title} hidden until tomorrow.`)
    setActionError(null)
  }

  const handleRestoreAll = () => {
    setLaterMap({})
    saveLaterReminders({})
    setShowHidden(false)
    setActionMessage('All snoozed reminders restored.')
  }

  const handlePostRecurring = async (r: Reminder) => {
    if (!supabase || !workspaceId || !r.recurringId) return
    setBusyId(r.key)
    setActionError(null)
    setActionMessage(null)
    try {
      const { error } = await supabase.rpc('confirm_recurring_occurrence', {
        p_id: r.recurringId,
        p_amount_minor: r.amountMinor,
        p_expected_date: r.dateIso,
      })
      if (error) throw error
      setActionMessage(`Recorded ${r.title}.`)
      await Promise.all([
        queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.reminders(workspaceId) }),
        queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.recurring(workspaceId) }),
        queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.transactions(workspaceId) }),
        queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.accounts(workspaceId) }),
        queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.dashboard(workspaceId) }),
      ])
    } catch (err) {
      setActionError(err instanceof Error ? err.message : 'Could not record payment.')
    } finally {
      setBusyId(null)
    }
  }

  const handleSkipRecurring = async (r: Reminder) => {
    if (!supabase || !workspaceId || !r.recurringId) return
    setBusyId(r.key)
    setActionError(null)
    setActionMessage(null)
    try {
      const { error } = await supabase.rpc('skip_recurring_occurrence', {
        p_id: r.recurringId,
      })
      if (error) throw error
      setActionMessage(`Skipped ${r.title} for this cycle.`)
      await Promise.all([
        queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.reminders(workspaceId) }),
        queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.recurring(workspaceId) }),
      ])
    } catch (err) {
      setActionError(err instanceof Error ? err.message : 'Could not skip payment.')
    } finally {
      setBusyId(null)
    }
  }

  const renderCard = (r: Reminder) => {
    const Icon = kindIcon(r.kind)
    const isBusy = busyId === r.key
    return (
      <div
        key={r.key}
        className={`card-surface flex flex-wrap items-center justify-between gap-4 p-5 ${
          r.isOverdue ? 'border-negative/30 bg-red-50/40' : ''
        }`}
      >
        <div className="flex min-w-0 items-start gap-3.5">
          <div
            className={`flex h-10 w-10 shrink-0 items-center justify-center rounded-2xl ${
              r.isOverdue
                ? 'bg-red-100 text-negative'
                : r.isUrgent
                  ? 'bg-amber-100 text-amber-800'
                  : 'bg-canvas text-violet-accent'
            }`}
          >
            <Icon className="h-5 w-5" />
          </div>
          <div className="min-w-0">
            <p className="truncate font-semibold text-ink">{r.title}</p>
            <div className="mt-1 flex flex-wrap items-center gap-2 text-xs text-ink-soft">
              <span
                className={`rounded-full px-2 py-0.5 font-semibold ${
                  r.isOverdue
                    ? 'bg-red-100 text-negative'
                    : r.isUrgent
                      ? 'bg-amber-100 text-amber-800'
                      : 'bg-canvas text-ink-soft'
                }`}
              >
                {dueBadgeText(r.daysUntil)}
              </span>
              <span>{formatIsoDate(r.dateIso)}</span>
              {r.detail && <span>· {r.detail}</span>}
            </div>
          </div>
        </div>

        <div className="flex flex-wrap items-center gap-2.5">
          <span className="mr-1 text-base font-bold text-ink">
            {formatMoney(r.amountMinor, r.currencyCode, { decimalDigits: 0 })}
          </span>

          {r.kind === 'recurring' && r.recurringId && (
            <>
              <button
                type="button"
                disabled={isBusy}
                onClick={() => void handlePostRecurring(r)}
                className="btn-gradient rounded-full px-3.5 py-1.5 text-xs font-semibold disabled:opacity-50"
              >
                Mark paid
              </button>
              <button
                type="button"
                disabled={isBusy}
                onClick={() => void handleSkipRecurring(r)}
                className="rounded-full border border-outline bg-white px-3 py-1.5 text-xs font-semibold text-ink-soft hover:text-ink disabled:opacity-50"
              >
                Skip
              </button>
            </>
          )}

          {r.kind === 'loanEmi' && (
            <button
              type="button"
              onClick={() => navigate('/loans')}
              className="btn-gradient rounded-full px-3.5 py-1.5 text-xs font-semibold"
            >
              Open Loans
            </button>
          )}

          {r.kind === 'cardBill' && (
            <button
              type="button"
              onClick={() => navigate('/accounts')}
              className="btn-gradient rounded-full px-3.5 py-1.5 text-xs font-semibold"
            >
              View Card
            </button>
          )}

          <button
            type="button"
            onClick={() => handleLater(r)}
            className="rounded-full border border-outline bg-white px-3 py-1.5 text-xs font-semibold text-ink-soft hover:text-ink"
            title="Hide until tomorrow"
          >
            Later
          </button>
        </div>
      </div>
    )
  }

  return (
    <div className="space-y-6">
      <div className="flex flex-wrap items-end justify-between gap-4">
        <div>
          <h1 className="text-2xl font-bold tracking-tight text-ink">Reminders</h1>
          <p className="mt-1 text-sm text-ink-soft">
            Upcoming credit card bills, loan EMIs, and recurring payments due in the next{' '}
            {REMINDER_WINDOW_DAYS} days.
          </p>
        </div>

        <div className="flex flex-wrap items-center gap-2">
          <span
            className={`inline-flex items-center rounded-full border px-3 py-1.5 text-xs font-semibold ${
              urgent > 0
                ? 'border-red-200 bg-red-50 text-negative'
                : 'border-outline bg-white text-ink-soft'
            }`}
          >
            {urgent} urgent
          </span>
          <span className="inline-flex items-center rounded-full border border-outline bg-white px-3 py-1.5 text-xs font-semibold text-ink-soft">
            {needsYou.length} due soon
          </span>
          <span className="inline-flex items-center rounded-full border border-outline bg-white px-3 py-1.5 text-xs font-semibold text-ink-soft">
            {allReminders.length} total
          </span>
          {hiddenReminders.length > 0 && (
            <button
              type="button"
              onClick={() => setShowHidden((v) => !v)}
              className="inline-flex items-center gap-1.5 rounded-full border border-outline bg-white px-3.5 py-1.5 text-xs font-semibold text-violet-accent hover:bg-canvas"
            >
              <Clock className="h-3.5 w-3.5" />
              <span>
                {showHidden ? 'Hide snoozed' : `${hiddenReminders.length} snoozed`}
              </span>
            </button>
          )}
        </div>
      </div>

      {actionMessage && (
        <div className="flex items-center gap-2 rounded-2xl border border-green-200 bg-green-50 px-4 py-3 text-sm text-positive">
          <CheckCircle2 className="h-4 w-4 shrink-0" />
          <span>{actionMessage}</span>
        </div>
      )}

      {actionError && (
        <div className="flex items-center gap-2 rounded-2xl border border-red-200 bg-red-50 px-4 py-3 text-sm text-negative">
          <AlertCircle className="h-4 w-4 shrink-0" />
          <span>{actionError}</span>
        </div>
      )}

      <div className="grid gap-4 sm:grid-cols-3">
        <div className="card-surface p-5">
          <p className="text-xs font-semibold text-ink-soft">Urgent (≤ 2 days)</p>
          <p className={`mt-1.5 text-2xl font-bold ${urgent > 0 ? 'text-negative' : 'text-ink'}`}>
            {urgent}
          </p>
        </div>
        <div className="card-surface p-5">
          <p className="text-xs font-semibold text-ink-soft">Due this week</p>
          <p className="mt-1.5 text-2xl font-bold text-ink">{needsYou.length}</p>
        </div>
        <div className="card-surface p-5">
          <p className="text-xs font-semibold text-ink-soft">Next {REMINDER_WINDOW_DAYS} days</p>
          <p className="mt-1.5 text-2xl font-bold text-ink">{allReminders.length}</p>
        </div>
      </div>

      {accountsQuery.isLoading || reminderSourcesQuery.isLoading ? (
        <div className="card-surface p-10 text-center text-sm text-ink-soft">
          Checking upcoming bills and payments...
        </div>
      ) : reminderSourcesQuery.error ? (
        <div className="card-surface flex items-center gap-3 p-6 text-sm text-negative">
          <AlertCircle className="h-5 w-5 shrink-0" />
          <span>{(reminderSourcesQuery.error as Error).message}</span>
        </div>
      ) : visibleReminders.length === 0 && (!showHidden || hiddenReminders.length === 0) ? (
        <div className="card-surface flex flex-col items-center p-12 text-center">
          <div className="flex h-12 w-12 items-center justify-center rounded-2xl bg-canvas text-violet-accent">
            <Bell className="h-6 w-6" />
          </div>
          <h2 className="mt-4 text-base font-bold text-ink">All caught up</h2>
          <p className="mt-1 text-sm text-ink-soft">
            No bills, EMIs, or recurring payments need your attention in the next{' '}
            {REMINDER_WINDOW_DAYS} days.
          </p>
        </div>
      ) : (
        <div className="grid gap-6 lg:grid-cols-12">
          <section className="space-y-3 lg:col-span-7">
            <h2 className="inline-flex items-center gap-2 px-1 text-xs font-extrabold tracking-[0.08em] text-ink-soft uppercase">
              <CalendarClock className="h-4 w-4" />
              <span>Needs attention (next {REMINDER_NEEDS_YOU_DAYS} days) · {needsYou.length}</span>
            </h2>
            {needsYou.length === 0 ? (
              <div className="card-surface p-8 text-center text-sm text-ink-soft">
                No overdue or due-soon items right now.
              </div>
            ) : (
              <div className="space-y-3">{needsYou.map(renderCard)}</div>
            )}
          </section>

          <div className="space-y-6 lg:col-span-5">
            <section className="space-y-3">
              <h2 className="px-1 text-xs font-extrabold tracking-[0.08em] text-ink-soft uppercase">
                Coming up later · {comingUp.length}
              </h2>
              {comingUp.length === 0 ? (
                <div className="card-surface p-6 text-center text-sm text-ink-soft">
                  Nothing else scheduled in the next {REMINDER_WINDOW_DAYS} days.
                </div>
              ) : (
                <div className="space-y-3">{comingUp.map(renderCard)}</div>
              )}
            </section>

            {showHidden && hiddenReminders.length > 0 && (
              <section className="space-y-3">
                <div className="flex items-center justify-between px-1">
                  <h2 className="text-xs font-extrabold tracking-[0.08em] text-ink-soft uppercase">
                    Snoozed until tomorrow ({hiddenReminders.length})
                  </h2>
                  <button
                    type="button"
                    onClick={handleRestoreAll}
                    className="inline-flex items-center gap-1 text-xs font-semibold text-violet-accent hover:underline"
                  >
                    <RotateCcw className="h-3.5 w-3.5" />
                    <span>Restore all</span>
                  </button>
                </div>
                <div className="space-y-2 opacity-80">
                  {hiddenReminders.map((r) => (
                    <div
                      key={r.key}
                      className="card-surface flex items-center justify-between px-5 py-3 text-sm"
                    >
                      <div>
                        <p className="font-semibold text-ink">{r.title}</p>
                        <p className="text-xs text-ink-soft">{formatIsoDate(r.dateIso)}</p>
                      </div>
                      <span className="font-bold text-ink">
                        {formatMoney(r.amountMinor, r.currencyCode, { decimalDigits: 0 })}
                      </span>
                    </div>
                  ))}
                </div>
              </section>
            )}
          </div>
        </div>
      )}

      <p className="px-1 text-xs text-ink-soft">
        Morning push notifications run on the mobile app only; this web view shows all live
        upcoming bills, EMIs, and recurring items in real time.
      </p>
    </div>
  )
}
