import { useQuery, useQueryClient } from '@tanstack/react-query'
import {
  AlertCircle,
  ArrowDownLeft,
  ArrowUpRight,
  CreditCard,
  History,
  Link2,
  Loader2,
  Pencil,
  Plus,
  ReceiptText,
  Trash2,
  Unlink,
  X,
} from 'lucide-react'
import { useEffect, useId, useMemo, useState, type FormEvent } from 'react'
import { useAuth } from '../contexts/AuthContext'
import { useWorkspace, workspaceQueryKeys } from '../contexts/WorkspaceContext'
import { formatAccountType } from '../lib/accountRules'
import {
  creditCardAvailableMinor,
  describeStatementError,
  formatOrdinalDay,
  parseMinorUnits,
  statementPaidFraction,
  statementStatusLabel,
  suggestStatementDates,
  type CreditCardStatementSummaryRow,
  type StatementPaymentItem,
  type StatementStatus,
  type UnallocatedPaymentRow,
} from '../lib/creditCardStatements'
import type { Database } from '../lib/database.types'
import { currentMonthKeyIst, formatIsoDate, todayIstIso } from '../lib/dateUtils'
import { formatMoney } from '../lib/moneyFormat'
import { supabase } from '../lib/supabase'
import {
  resolveMemberLabel,
  useWorkspaceAccounts,
  useWorkspaceMemberNames,
  type AccountBalanceRow,
} from '../lib/workspaceData'

type HistoryRow = Database['public']['Tables']['account_change_history']['Row']

type AccountTxRow = Pick<
  Database['public']['Tables']['transactions']['Row'],
  | 'id'
  | 'transaction_type'
  | 'account_id'
  | 'transfer_account_id'
  | 'amount_minor'
  | 'currency_code'
  | 'category_name'
  | 'description'
  | 'transaction_date'
  | 'created_by'
  | 'created_at'
  | 'reversal_of_id'
>

type DetailTab = 'entries' | 'bills' | 'history'

interface AccountDetailDrawerProps {
  open: boolean
  account: AccountBalanceRow | null
  /** Effective display balance (e.g. market value for investments when toggle is on). */
  displayBalanceMinor?: number
  marketValueActive?: boolean
  onClose: () => void
  onEdit: (account: AccountBalanceRow) => void
}

function formatIstTimestamp(iso: string): string {
  const date = new Date(iso)
  if (Number.isNaN(date.getTime())) return iso
  return new Intl.DateTimeFormat('en-IN', {
    timeZone: 'Asia/Kolkata',
    day: 'numeric',
    month: 'short',
    year: 'numeric',
    hour: '2-digit',
    minute: '2-digit',
  }).format(date)
}

function statusBadgeClasses(status: StatementStatus): string {
  switch (status) {
    case 'paid':
      return 'bg-emerald-50 text-positive ring-1 ring-emerald-200'
    case 'overdue':
      return 'bg-red-50 text-negative ring-1 ring-red-200'
    case 'partially_paid':
      return 'bg-amber-50 text-amber-800 ring-1 ring-amber-200'
    default:
      return 'bg-slate-100 text-ink-soft ring-1 ring-slate-200'
  }
}

function formatDeleteAccountError(error: unknown): string {
  const message =
    error && typeof error === 'object' && 'message' in error
      ? String((error as { message: unknown }).message)
      : String(error)
  const code =
    error && typeof error === 'object' && 'code' in error
      ? String((error as { code: unknown }).code)
      : ''

  if (code === '23503' || message.toLowerCase().includes('foreign key')) {
    return 'This account cannot be deleted because it has linked transactions, statements, loans, or investment records.'
  }
  if (code === '42501' || message.toLowerCase().includes('row-level security')) {
    return 'You do not have permission to delete this account.'
  }
  return message
}

export function AccountDetailDrawer({
  open,
  account,
  displayBalanceMinor,
  marketValueActive = false,
  onClose,
  onEdit,
}: AccountDetailDrawerProps) {
  const { user } = useAuth()
  const { activeWorkspace, memberRole } = useWorkspace()
  const queryClient = useQueryClient()
  const titleId = useId()

  const workspaceId = activeWorkspace?.id
  const isPersonalWorkspace = activeWorkspace?.workspace_type === 'personal'
  const isCreditCard = account?.account_type === 'credit_card'

  const [tab, setTab] = useState<DetailTab>('entries')
  const [confirmDelete, setConfirmDelete] = useState(false)
  const [deleting, setDeleting] = useState(false)
  const [actionError, setActionError] = useState<string | null>(null)
  const [actionSuccess, setActionSuccess] = useState<string | null>(null)
  const [expandedStatementId, setExpandedStatementId] = useState<string | null>(null)
  const [showAddStatement, setShowAddStatement] = useState(false)
  const [busyStatementAction, setBusyStatementAction] = useState(false)

  // Add statement form state
  const [stmtPeriodStart, setStmtPeriodStart] = useState('')
  const [stmtPeriodEnd, setStmtPeriodEnd] = useState('')
  const [stmtDate, setStmtDate] = useState('')
  const [stmtDueDate, setStmtDueDate] = useState('')
  const [stmtTotalText, setStmtTotalText] = useState('')
  const [stmtMinDueText, setStmtMinDueText] = useState('')
  const [stmtNotes, setStmtNotes] = useState('')

  const { data: allAccounts = [] } = useWorkspaceAccounts(workspaceId)
  const { data: memberNames = {} } = useWorkspaceMemberNames(workspaceId)

  const accountNames = useMemo(() => {
    const map: Record<string, string> = {}
    for (const a of allAccounts) {
      map[a.id] = a.name
    }
    return map
  }, [allAccounts])

  const canWrite =
    memberRole === 'owner' || memberRole === 'admin' || memberRole === 'member'

  // Matches supabase/migrations/0008_personal_workspace_security.sql accounts_delete_personal_or_admin
  const canEditOrDelete = Boolean(
    account &&
      (isPersonalWorkspace
        ? memberRole === 'owner' && account.owner_user_id === user?.id
        : (memberRole === 'owner' || memberRole === 'admin') &&
          account.visibility === 'shared'),
  )

  // Reset local state when drawer opens or target account changes
  useEffect(() => {
    if (!open || !account) return
    setTab('entries')
    setConfirmDelete(false)
    setDeleting(false)
    setActionError(null)
    setActionSuccess(null)
    setExpandedStatementId(null)
    setShowAddStatement(false)
    setBusyStatementAction(false)

    if (account.account_type === 'credit_card') {
      const closingDay = Number(account.credit_card_details?.statement_closing_day ?? 1)
      const dueDay = Number(account.credit_card_details?.payment_due_day ?? 15)
      const suggested = suggestStatementDates(todayIstIso(), closingDay, dueDay)
      setStmtPeriodStart(suggested.periodStart)
      setStmtPeriodEnd(suggested.periodEnd)
      setStmtDate(suggested.statementDate)
      setStmtDueDate(suggested.dueDate)
      const owed = Number(account.current_balance_minor ?? 0)
      setStmtTotalText(owed < 0 ? (Math.abs(owed) / 100).toFixed(2) : '')
      setStmtMinDueText('')
      setStmtNotes('')
    }
  }, [open, account])

  // Escape key & scroll lock
  useEffect(() => {
    if (!open) return
    const prevOverflow = document.body.style.overflow
    document.body.style.overflow = 'hidden'
    const handleKey = (e: KeyboardEvent) => {
      if (e.key === 'Escape' && !deleting && !busyStatementAction) onClose()
    }
    document.addEventListener('keydown', handleKey)
    return () => {
      document.body.style.overflow = prevOverflow
      document.removeEventListener('keydown', handleKey)
    }
  }, [open, deleting, busyStatementAction, onClose])

  // Recent entries query (matches AccountScreen._load)
  const entriesQuery = useQuery<{ rows: AccountTxRow[]; reversedIds: Set<string> }>({
    queryKey: ['account-detail-entries', workspaceId ?? '', account?.id ?? ''],
    enabled: Boolean(open && supabase && workspaceId && account),
    queryFn: async () => {
      if (!supabase || !workspaceId || !account) {
        return { rows: [], reversedIds: new Set<string>() }
      }
      const [rowsRes, reversalsRes] = await Promise.all([
        supabase
          .from('transactions')
          .select(
            'id, transaction_type, account_id, transfer_account_id, amount_minor, currency_code, category_name, description, transaction_date, created_by, created_at, reversal_of_id',
          )
          .eq('household_id', workspaceId)
          .or(`account_id.eq.${account.id},transfer_account_id.eq.${account.id}`)
          .order('transaction_date', { ascending: false })
          .order('created_at', { ascending: false })
          .order('id', { ascending: false })
          .range(0, 49),
        supabase
          .from('transactions')
          .select('reversal_of_id')
          .eq('household_id', workspaceId)
          .or(`account_id.eq.${account.id},transfer_account_id.eq.${account.id}`)
          .not('reversal_of_id', 'is', null),
      ])
      if (rowsRes.error) throw rowsRes.error
      if (reversalsRes.error) throw reversalsRes.error
      const reversedIds = new Set<string>()
      for (const r of reversalsRes.data ?? []) {
        if (r.reversal_of_id) reversedIds.add(r.reversal_of_id)
      }
      return { rows: rowsRes.data ?? [], reversedIds }
    },
  })

  // This month in/out query (matches AccountScreen._loadMonth, using IST month start)
  const monthStartIso = `${currentMonthKeyIst()}-01`
  const monthStatsQuery = useQuery<{ moneyIn: number; moneyOut: number; count: number }>({
    queryKey: ['account-detail-month', workspaceId ?? '', account?.id ?? '', monthStartIso],
    enabled: Boolean(open && supabase && workspaceId && account),
    queryFn: async () => {
      if (!supabase || !workspaceId || !account) {
        return { moneyIn: 0, moneyOut: 0, count: 0 }
      }
      const { data, error } = await supabase
        .from('transactions')
        .select('id, transaction_type, account_id, transfer_account_id, amount_minor, reversal_of_id')
        .eq('household_id', workspaceId)
        .or(`account_id.eq.${account.id},transfer_account_id.eq.${account.id}`)
        .gte('transaction_date', monthStartIso)
      if (error) throw error
      const rows = data ?? []
      const reversedIds = new Set<string>()
      for (const r of rows) {
        if (r.reversal_of_id) reversedIds.add(r.reversal_of_id)
      }
      let moneyIn = 0
      let moneyOut = 0
      let count = 0
      for (const r of rows) {
        if (r.reversal_of_id || reversedIds.has(r.id)) continue
        const amount = Number(r.amount_minor)
        const into =
          r.transaction_type === 'income' ||
          (r.transaction_type === 'transfer' && r.transfer_account_id === account.id)
        if (into) moneyIn += amount
        else moneyOut += amount
        count += 1
      }
      return { moneyIn, moneyOut, count }
    },
  })

  // Account change history query
  const historyQuery = useQuery<HistoryRow[]>({
    queryKey: ['account-change-history', workspaceId ?? '', account?.id ?? ''],
    enabled: Boolean(open && supabase && workspaceId && account && tab === 'history'),
    queryFn: async () => {
      if (!supabase || !account) return []
      const { data, error } = await supabase
        .from('account_change_history')
        .select(
          'id, household_id, account_id, actor_user_id, changed_at, old_name, new_name, old_institution_name, new_institution_name, old_last_four, new_last_four, old_opening_balance_minor, new_opening_balance_minor',
        )
        .eq('account_id', account.id)
        .order('changed_at', { ascending: false })
        .limit(50)
      if (error) throw error
      return data ?? []
    },
  })

  // Credit card statements summary
  const statementsQuery = useQuery<CreditCardStatementSummaryRow[]>({
    queryKey: ['card-statements', account?.id ?? ''],
    enabled: Boolean(open && supabase && account && isCreditCard && tab === 'bills'),
    queryFn: async () => {
      if (!supabase || !account) return []
      const { data, error } = await supabase
        .from('credit_card_statement_summary')
        .select(
          'id, account_id, household_id, statement_period_start, statement_period_end, statement_date, payment_due_date, total_amount_minor, minimum_due_minor, currency_code, notes, created_at, updated_at, paid_minor, remaining_minor, minimum_paid, last_payment_date, status',
        )
        .eq('account_id', account.id)
        .order('statement_date', { ascending: false })
      if (error) throw error
      return data ?? []
    },
  })

  // Unallocated card payments view
  const unallocatedQuery = useQuery<UnallocatedPaymentRow[]>({
    queryKey: ['card-unallocated-payments', account?.id ?? ''],
    enabled: Boolean(open && supabase && account && isCreditCard && tab === 'bills'),
    queryFn: async () => {
      if (!supabase || !account) return []
      const { data, error } = await supabase
        .from('credit_card_unallocated_payments')
        .select(
          'transaction_id, household_id, card_account_id, source_account_id, amount_minor, currency_code, transaction_date, description, unallocated_minor',
        )
        .eq('card_account_id', account.id)
        .order('transaction_date', { ascending: false })
      if (error) throw error
      return data ?? []
    },
  })

  // Linked payments for expanded statement (matches CreditCardStatementService.loadPayments)
  const linkedPaymentsQuery = useQuery<StatementPaymentItem[]>({
    queryKey: ['card-statement-payments', expandedStatementId ?? ''],
    enabled: Boolean(open && supabase && isCreditCard && expandedStatementId && tab === 'bills'),
    queryFn: async () => {
      if (!supabase || !expandedStatementId) return []
      const { data: allocations, error: allocError } = await supabase
        .from('credit_card_statement_payments')
        .select('id, transaction_id, allocated_amount_minor, created_at')
        .eq('statement_id', expandedStatementId)
        .order('created_at', { ascending: false })
      if (allocError) throw allocError
      const rows = allocations ?? []
      if (rows.length === 0) return []

      const txIds = rows.map((r) => r.transaction_id)
      const [txRes, revRes] = await Promise.all([
        supabase
          .from('transactions')
          .select('id, account_id, transaction_date, description')
          .in('id', txIds),
        supabase
          .from('transactions')
          .select('reversal_of_id')
          .in('reversal_of_id', txIds),
      ])
      if (txRes.error) throw txRes.error
      if (revRes.error) throw revRes.error

      const byId = new Map<
        string,
        { account_id: string; transaction_date: string; description: string | null }
      >()
      for (const tx of txRes.data ?? []) {
        byId.set(tx.id, {
          account_id: tx.account_id,
          transaction_date: tx.transaction_date,
          description: tx.description,
        })
      }
      const reversedIds = new Set<string>()
      for (const rev of revRes.data ?? []) {
        if (rev.reversal_of_id) reversedIds.add(rev.reversal_of_id)
      }

      return rows.map((row) => {
        const tx = byId.get(row.transaction_id)
        return {
          id: row.id,
          transactionId: row.transaction_id,
          allocatedMinor: Number(row.allocated_amount_minor),
          createdAt: row.created_at,
          transactionDate: tx?.transaction_date ?? null,
          sourceAccountId: tx?.account_id ?? null,
          description: tx?.description ?? null,
          reversed: reversedIds.has(row.transaction_id),
        }
      })
    },
  })

  if (!open || !account) return null

  const bookBalance = Number(account.current_balance_minor ?? 0)
  const effectiveBalance = displayBalanceMinor ?? bookBalance
  const cardDetails = isCreditCard ? account.credit_card_details : null
  const owed = bookBalance < 0 ? -bookBalance : 0
  const inCredit = bookBalance > 0 ? bookBalance : 0
  const limitMinor = cardDetails ? Number(cardDetails.credit_limit_minor) : null
  const usedFraction = limitMinor && limitMinor > 0 ? owed / limitMinor : null
  const availableMinor =
    limitMinor !== null ? creditCardAvailableMinor(limitMinor, bookBalance) : null

  const refreshBillQueries = async () => {
    await Promise.all([
      queryClient.invalidateQueries({ queryKey: ['card-statements', account.id] }),
      queryClient.invalidateQueries({ queryKey: ['card-unallocated-payments', account.id] }),
      expandedStatementId
        ? queryClient.invalidateQueries({
            queryKey: ['card-statement-payments', expandedStatementId],
          })
        : Promise.resolve(),
    ])
  }

  const handleDeleteAccount = async () => {
    if (!supabase || !workspaceId || deleting) return
    setDeleting(true)
    setActionError(null)
    setActionSuccess(null)
    try {
      const { error } = await supabase
        .from('accounts')
        .delete()
        .eq('id', account.id)
        .eq('household_id', workspaceId)
      if (error) {
        setActionError(formatDeleteAccountError(error))
        setConfirmDelete(false)
        return
      }
      await Promise.all([
        queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.accounts(workspaceId) }),
        queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.dashboard(workspaceId) }),
        queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.transactions(workspaceId) }),
        queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.reminders(workspaceId) }),
      ])
      onClose()
    } catch (err) {
      setActionError(formatDeleteAccountError(err))
      setConfirmDelete(false)
    } finally {
      setDeleting(false)
    }
  }

  const handleCreateStatement = async (e: FormEvent<HTMLFormElement>) => {
    e.preventDefault()
    if (!supabase || !workspaceId || !user || busyStatementAction) return
    const totalMinor = parseMinorUnits(stmtTotalText)
    if (totalMinor === null || totalMinor <= 0) {
      setActionError('Enter a valid statement total greater than zero.')
      return
    }
    const minDueMinor = stmtMinDueText.trim()
      ? parseMinorUnits(stmtMinDueText)
      : Math.min(totalMinor, Math.round(totalMinor * 0.05))
    if (minDueMinor === null || minDueMinor < 0) {
      setActionError('Enter a valid minimum due amount.')
      return
    }
    if (minDueMinor > totalMinor) {
      setActionError('The minimum due cannot be more than the statement total.')
      return
    }
    if (!stmtPeriodStart || !stmtPeriodEnd || !stmtDate || !stmtDueDate) {
      setActionError('Fill in all statement dates.')
      return
    }

    const entityScope: 'personal' | 'family' =
      account.visibility === 'personal' ? 'personal' : 'family'

    setBusyStatementAction(true)
    setActionError(null)
    setActionSuccess(null)
    try {
      const { error } = await supabase.from('credit_card_statements').insert({
        account_id: account.id,
        household_id: workspaceId,
        statement_period_start: stmtPeriodStart,
        statement_period_end: stmtPeriodEnd,
        statement_date: stmtDate,
        payment_due_date: stmtDueDate,
        total_amount_minor: totalMinor,
        minimum_due_minor: minDueMinor,
        currency_code: account.currency_code,
        notes: stmtNotes.trim() || null,
        entity_scope: entityScope,
        entity_owner_user_id:
          entityScope === 'personal' ? (account.owner_user_id ?? user.id) : null,
        created_by: user.id,
      })
      if (error) {
        setActionError(describeStatementError(error))
        return
      }
      setShowAddStatement(false)
      setStmtTotalText('')
      setStmtMinDueText('')
      setStmtNotes('')
      setActionSuccess('Statement saved. Any matching payments are auto-linked by the database.')
      await refreshBillQueries()
    } catch (err) {
      setActionError(describeStatementError(err))
    } finally {
      setBusyStatementAction(false)
    }
  }

  const handleLinkPayment = async (
    statement: CreditCardStatementSummaryRow,
    payment: UnallocatedPaymentRow,
  ) => {
    if (!supabase || busyStatementAction) return
    const allocateMinor = Math.min(
      Number(statement.remaining_minor),
      Number(payment.unallocated_minor),
    )
    if (allocateMinor <= 0) return

    setBusyStatementAction(true)
    setActionError(null)
    setActionSuccess(null)
    try {
      const { error } = await supabase.rpc('allocate_statement_payment', {
        p_statement_id: statement.id,
        p_transaction_id: payment.transaction_id,
        p_amount_minor: allocateMinor,
      })
      if (error) {
        setActionError(describeStatementError(error))
        return
      }
      setActionSuccess(
        `Linked ${formatMoney(allocateMinor, account.currency_code)} to ${formatIsoDate(statement.statement_date)} bill.`,
      )
      await refreshBillQueries()
    } catch (err) {
      setActionError(describeStatementError(err))
    } finally {
      setBusyStatementAction(false)
    }
  }

  const handleUnlinkPayment = async (paymentId: string) => {
    if (!supabase || busyStatementAction) return
    setBusyStatementAction(true)
    setActionError(null)
    setActionSuccess(null)
    try {
      const { error } = await supabase.rpc('remove_statement_payment', {
        p_payment_id: paymentId,
      })
      if (error) {
        setActionError(describeStatementError(error))
        return
      }
      setActionSuccess('Payment unlinked from statement.')
      await refreshBillQueries()
    } catch (err) {
      setActionError(describeStatementError(err))
    } finally {
      setBusyStatementAction(false)
    }
  }

  const handleDeleteStatement = async (statementId: string) => {
    if (!supabase || busyStatementAction) return
    setBusyStatementAction(true)
    setActionError(null)
    setActionSuccess(null)
    try {
      const { error } = await supabase
        .from('credit_card_statements')
        .delete()
        .eq('id', statementId)
      if (error) {
        setActionError(describeStatementError(error))
        return
      }
      if (expandedStatementId === statementId) setExpandedStatementId(null)
      setActionSuccess('Statement deleted.')
      await refreshBillQueries()
    } catch (err) {
      setActionError(describeStatementError(err))
    } finally {
      setBusyStatementAction(false)
    }
  }

  const statements = statementsQuery.data ?? []
  const unallocated = unallocatedQuery.data ?? []
  const openStatements = statements.filter(
    (s) => s.status !== 'paid' && Number(s.remaining_minor) > 0,
  )

  return (
    <div className="fixed inset-0 z-50 flex justify-end">
      <button
        type="button"
        aria-label="Close account details"
        disabled={deleting || busyStatementAction}
        onClick={onClose}
        className="fixed inset-0 bg-ink/30 backdrop-blur-[2px] transition-opacity"
      />

      <aside
        role="dialog"
        aria-modal="true"
        aria-labelledby={titleId}
        className="relative z-10 flex h-full w-full max-w-xl flex-col border-l border-outline bg-white shadow-2xl"
      >
        {/* Header */}
        <div className="flex items-start justify-between gap-3 border-b border-outline px-5 py-4">
          <div className="min-w-0">
            <h2 id={titleId} className="truncate text-lg font-bold tracking-tight text-ink">
              {account.name}
            </h2>
            <p className="mt-0.5 flex flex-wrap items-center gap-x-2 text-xs text-ink-soft">
              <span>{formatAccountType(account.account_type)}</span>
              {account.institution_name && (
                <>
                  <span aria-hidden="true">·</span>
                  <span>{account.institution_name}</span>
                </>
              )}
              {account.last_four && (
                <>
                  <span aria-hidden="true">·</span>
                  <span className="tabular-nums">•••• {account.last_four}</span>
                </>
              )}
              <span aria-hidden="true">·</span>
              <span>{account.visibility === 'shared' ? 'Shared' : 'Personal'}</span>
            </p>
          </div>
          <div className="flex shrink-0 items-center gap-1.5">
            {canEditOrDelete && (
              <>
                <button
                  type="button"
                  onClick={() => onEdit(account)}
                  className="inline-flex items-center gap-1 rounded-full border border-outline bg-white px-3 py-1.5 text-xs font-semibold text-ink-soft transition hover:border-violet-300 hover:bg-violet-50 hover:text-violet-accent"
                >
                  <Pencil className="h-3.5 w-3.5" />
                  <span>Edit</span>
                </button>
                <button
                  type="button"
                  onClick={() => setConfirmDelete(true)}
                  aria-label="Delete account"
                  className="inline-flex items-center justify-center rounded-full border border-outline bg-white p-1.5 text-ink-soft transition hover:border-red-200 hover:bg-red-50 hover:text-negative"
                >
                  <Trash2 className="h-3.5 w-3.5" />
                </button>
              </>
            )}
            <button
              type="button"
              onClick={onClose}
              disabled={deleting || busyStatementAction}
              aria-label="Close"
              className="rounded-xl p-1.5 text-ink-soft transition hover:bg-canvas hover:text-ink disabled:opacity-50"
            >
              <X className="h-5 w-5" />
            </button>
          </div>
        </div>

        {/* Delete confirmation banner */}
        {confirmDelete && (
          <div className="border-b border-red-200 bg-red-50 px-5 py-3.5">
            <p className="text-sm font-semibold text-negative">Delete “{account.name}”?</p>
            <p className="mt-0.5 text-xs text-red-800">
              Accounts with existing transactions, statements, loans, or investments cannot be
              deleted by database rules. This action cannot be undone.
            </p>
            <div className="mt-3 flex items-center gap-2">
              <button
                type="button"
                disabled={deleting}
                onClick={() => void handleDeleteAccount()}
                className="inline-flex items-center gap-1.5 rounded-full bg-negative px-4 py-1.5 text-xs font-semibold text-white transition hover:bg-red-700 disabled:opacity-60"
              >
                {deleting && <Loader2 className="h-3.5 w-3.5 animate-spin" />}
                <span>Confirm delete</span>
              </button>
              <button
                type="button"
                disabled={deleting}
                onClick={() => setConfirmDelete(false)}
                className="rounded-full border border-outline bg-white px-3.5 py-1.5 text-xs font-semibold text-ink-soft hover:bg-canvas"
              >
                Cancel
              </button>
            </div>
          </div>
        )}

        {/* Scrollable body */}
        <div className="flex-1 space-y-5 overflow-y-auto px-5 py-5">
          {/* Hero balance card */}
          <div className="rounded-2xl border border-outline bg-canvas/70 p-4">
            {isCreditCard ? (
              <div>
                <p className="text-xs font-bold uppercase tracking-[0.06em] text-ink-soft">
                  {inCredit > 0 ? 'In credit' : 'You owe'}
                </p>
                <p
                  className={`mt-1 text-3xl font-extrabold tracking-tight tabular-nums ${
                    inCredit > 0 ? 'text-positive' : owed > 0 ? 'text-negative' : 'text-ink'
                  }`}
                >
                  {formatMoney(inCredit > 0 ? inCredit : owed, account.currency_code)}
                </p>
                {usedFraction !== null && limitMinor !== null && availableMinor !== null && (
                  <div className="mt-3">
                    <div className="flex items-center justify-between text-xs text-ink-soft tabular-nums">
                      <span>Limit used {Math.round(usedFraction * 100)}%</span>
                      <span>
                        {formatMoney(availableMinor, account.currency_code, { decimalDigits: 0 })}{' '}
                        available of{' '}
                        {formatMoney(limitMinor, account.currency_code, { decimalDigits: 0 })}
                      </span>
                    </div>
                    <div className="mt-1.5 h-2 overflow-hidden rounded-full bg-white ring-1 ring-outline">
                      <div
                        className={`h-full rounded-full transition-all ${
                          usedFraction > 1
                            ? 'bg-negative'
                            : usedFraction >= 0.8
                              ? 'bg-amber-500'
                              : 'bg-violet-accent'
                        }`}
                        style={{ width: `${Math.min(100, Math.max(0, usedFraction * 100))}%` }}
                      />
                    </div>
                  </div>
                )}
                {cardDetails && (
                  <p className="mt-2.5 text-xs text-ink-soft">
                    Bill closes on the {formatOrdinalDay(cardDetails.statement_closing_day)}, pay by
                    the {formatOrdinalDay(cardDetails.payment_due_day)}
                  </p>
                )}
              </div>
            ) : (
              <div>
                <div className="flex items-center justify-between gap-2">
                  <p className="text-xs font-bold uppercase tracking-[0.06em] text-ink-soft">
                    {account.account_type === 'cash'
                      ? 'In hand'
                      : marketValueActive
                        ? 'Market value'
                        : 'Balance'}
                  </p>
                  {marketValueActive && (
                    <span className="rounded-full bg-violet-100 px-2 py-0.5 text-[10px] font-semibold text-violet-900">
                      Book: {formatMoney(bookBalance, account.currency_code, { decimalDigits: 0 })}
                    </span>
                  )}
                </div>
                <p
                  className={`mt-1 text-3xl font-extrabold tracking-tight tabular-nums ${
                    effectiveBalance < 0 ? 'text-negative' : 'text-ink'
                  }`}
                >
                  {formatMoney(effectiveBalance, account.currency_code)}
                </p>
              </div>
            )}

            {/* This month stats */}
            <div className="mt-4 grid grid-cols-3 gap-3 border-t border-outline pt-3 text-xs">
              <div>
                <p className="text-ink-soft">This month in</p>
                <p className="mt-0.5 font-bold text-positive tabular-nums">
                  {formatMoney(monthStatsQuery.data?.moneyIn ?? 0, account.currency_code, {
                    decimalDigits: 0,
                  })}
                </p>
              </div>
              <div>
                <p className="text-ink-soft">This month out</p>
                <p className="mt-0.5 font-bold text-negative tabular-nums">
                  {formatMoney(monthStatsQuery.data?.moneyOut ?? 0, account.currency_code, {
                    decimalDigits: 0,
                  })}
                </p>
              </div>
              <div>
                <p className="text-ink-soft">Entries</p>
                <p className="mt-0.5 font-bold text-ink tabular-nums">
                  {monthStatsQuery.data?.count ?? 0}
                </p>
              </div>
            </div>
          </div>

          {actionError && (
            <div
              role="alert"
              className="flex items-start gap-2 rounded-2xl border border-red-200 bg-red-50 px-3.5 py-2.5 text-xs font-medium text-negative"
            >
              <AlertCircle className="mt-0.5 h-4 w-4 shrink-0" />
              <span>{actionError}</span>
            </div>
          )}

          {actionSuccess && (
            <div className="rounded-2xl border border-emerald-200 bg-emerald-50 px-3.5 py-2.5 text-xs font-medium text-positive">
              {actionSuccess}
            </div>
          )}

          {/* Tabs */}
          <div className="flex items-center gap-1 rounded-2xl border border-outline bg-canvas/60 p-1">
            <button
              type="button"
              onClick={() => {
                setTab('entries')
                setActionError(null)
              }}
              className={`flex flex-1 items-center justify-center gap-1.5 rounded-xl px-3 py-2 text-xs font-semibold transition ${
                tab === 'entries'
                  ? 'bg-white text-ink shadow-sm'
                  : 'text-ink-soft hover:text-ink'
              }`}
            >
              <ReceiptText className="h-3.5 w-3.5" />
              <span>Entries</span>
            </button>
            {isCreditCard && (
              <button
                type="button"
                onClick={() => {
                  setTab('bills')
                  setActionError(null)
                }}
                className={`flex flex-1 items-center justify-center gap-1.5 rounded-xl px-3 py-2 text-xs font-semibold transition ${
                  tab === 'bills'
                    ? 'bg-white text-ink shadow-sm'
                    : 'text-ink-soft hover:text-ink'
                }`}
              >
                <CreditCard className="h-3.5 w-3.5" />
                <span>Bills & Payments</span>
              </button>
            )}
            <button
              type="button"
              onClick={() => {
                setTab('history')
                setActionError(null)
              }}
              className={`flex flex-1 items-center justify-center gap-1.5 rounded-xl px-3 py-2 text-xs font-semibold transition ${
                tab === 'history'
                  ? 'bg-white text-ink shadow-sm'
                  : 'text-ink-soft hover:text-ink'
              }`}
            >
              <History className="h-3.5 w-3.5" />
              <span>History</span>
            </button>
          </div>

          {/* Entries Tab */}
          {tab === 'entries' && (
            <div>
              {entriesQuery.isLoading ? (
                <div className="flex items-center gap-2 py-6 text-xs text-ink-soft">
                  <Loader2 className="h-4 w-4 animate-spin text-violet-accent" />
                  <span>Loading recent entries…</span>
                </div>
              ) : entriesQuery.error ? (
                <p className="py-4 text-xs text-negative">
                  Could not load entries: {entriesQuery.error.message}
                </p>
              ) : (entriesQuery.data?.rows.length ?? 0) === 0 ? (
                <p className="rounded-2xl border border-dashed border-outline p-6 text-center text-xs text-ink-soft">
                  No transactions recorded on this account yet.
                </p>
              ) : (
                <ul className="divide-y divide-outline rounded-2xl border border-outline bg-white">
                  {entriesQuery.data?.rows.map((tx) => {
                    const isReversal = tx.reversal_of_id !== null
                    const isReversed = entriesQuery.data?.reversedIds.has(tx.id) ?? false
                    const isIncoming =
                      tx.transaction_type === 'income' ||
                      (tx.transaction_type === 'transfer' && tx.transfer_account_id === account.id)
                    const otherAccountId =
                      tx.transaction_type === 'transfer'
                        ? tx.account_id === account.id
                          ? tx.transfer_account_id
                          : tx.account_id
                        : null
                    return (
                      <li key={tx.id} className="flex items-center justify-between gap-3 px-4 py-3">
                        <div className="flex min-w-0 items-center gap-3">
                          <span
                            className={`flex h-8 w-8 shrink-0 items-center justify-center rounded-xl ${
                              isIncoming
                                ? 'bg-emerald-50 text-positive'
                                : 'bg-violet-50 text-violet-accent'
                            }`}
                          >
                            {isIncoming ? (
                              <ArrowDownLeft className="h-4 w-4" />
                            ) : (
                              <ArrowUpRight className="h-4 w-4" />
                            )}
                          </span>
                          <div className="min-w-0">
                            <div className="flex items-center gap-1.5">
                              <span
                                className={`truncate text-sm font-medium text-ink ${
                                  isReversal || isReversed ? 'line-through opacity-60' : ''
                                }`}
                              >
                                {tx.description || tx.category_name}
                              </span>
                              {(isReversal || isReversed) && (
                                <span className="shrink-0 rounded-full bg-slate-100 px-1.5 py-0.5 text-[10px] font-semibold text-ink-soft">
                                  {isReversal ? 'Reversal' : 'Reversed'}
                                </span>
                              )}
                            </div>
                            <p className="truncate text-[11px] text-ink-soft">
                              {formatIsoDate(tx.transaction_date)} · {tx.category_name}
                              {otherAccountId && accountNames[otherAccountId]
                                ? ` · ${isIncoming ? 'from' : 'to'} ${accountNames[otherAccountId]}`
                                : ''}
                            </p>
                          </div>
                        </div>
                        <span
                          className={`shrink-0 text-sm font-semibold tabular-nums ${
                            isReversal || isReversed
                              ? 'text-ink-soft line-through'
                              : isIncoming
                                ? 'text-positive'
                                : 'text-ink'
                          }`}
                        >
                          {isIncoming ? '+' : '-'}
                          {formatMoney(Number(tx.amount_minor), tx.currency_code)}
                        </span>
                      </li>
                    )
                  })}
                </ul>
              )}
            </div>
          )}

          {/* Bills & Payments Tab (Credit Card only) */}
          {tab === 'bills' && isCreditCard && (
            <div className="space-y-4">
              <div className="flex items-center justify-between gap-2">
                <p className="text-xs text-ink-soft">
                  Card payment transfers auto-link to open statements. You can also link or unlink
                  payments manually below.
                </p>
                {canWrite && (
                  <button
                    type="button"
                    onClick={() => {
                      setShowAddStatement((v) => !v)
                      setActionError(null)
                    }}
                    className="inline-flex shrink-0 items-center gap-1 rounded-full border border-violet-300 bg-violet-50 px-3 py-1.5 text-xs font-semibold text-violet-accent hover:bg-violet-100"
                  >
                    <Plus className="h-3.5 w-3.5" />
                    <span>{showAddStatement ? 'Cancel' : 'Add bill'}</span>
                  </button>
                )}
              </div>

              {showAddStatement && (
                <form
                  onSubmit={(e) => void handleCreateStatement(e)}
                  className="space-y-3 rounded-2xl border border-violet-200 bg-violet-50/40 p-4"
                >
                  <p className="text-xs font-bold uppercase tracking-[0.06em] text-violet-accent">
                    New statement bill
                  </p>
                  <div className="grid grid-cols-2 gap-3">
                    <div>
                      <label className="mb-1 block text-[11px] font-semibold text-ink-soft">
                        Period start
                      </label>
                      <input
                        type="date"
                        value={stmtPeriodStart}
                        onChange={(e) => setStmtPeriodStart(e.target.value)}
                        className="input-surface py-1.5 text-xs"
                        required
                      />
                    </div>
                    <div>
                      <label className="mb-1 block text-[11px] font-semibold text-ink-soft">
                        Period end
                      </label>
                      <input
                        type="date"
                        value={stmtPeriodEnd}
                        onChange={(e) => setStmtPeriodEnd(e.target.value)}
                        className="input-surface py-1.5 text-xs"
                        required
                      />
                    </div>
                    <div>
                      <label className="mb-1 block text-[11px] font-semibold text-ink-soft">
                        Statement date
                      </label>
                      <input
                        type="date"
                        value={stmtDate}
                        onChange={(e) => setStmtDate(e.target.value)}
                        className="input-surface py-1.5 text-xs"
                        required
                      />
                    </div>
                    <div>
                      <label className="mb-1 block text-[11px] font-semibold text-ink-soft">
                        Due date
                      </label>
                      <input
                        type="date"
                        value={stmtDueDate}
                        onChange={(e) => setStmtDueDate(e.target.value)}
                        className="input-surface py-1.5 text-xs"
                        required
                      />
                    </div>
                    <div>
                      <label className="mb-1 block text-[11px] font-semibold text-ink-soft">
                        Total amount ({account.currency_code})
                      </label>
                      <input
                        type="text"
                        inputMode="decimal"
                        placeholder="0.00"
                        value={stmtTotalText}
                        onChange={(e) => setStmtTotalText(e.target.value)}
                        className="input-surface py-1.5 text-xs tabular-nums"
                        required
                      />
                    </div>
                    <div>
                      <label className="mb-1 block text-[11px] font-semibold text-ink-soft">
                        Minimum due (optional)
                      </label>
                      <input
                        type="text"
                        inputMode="decimal"
                        placeholder="Auto ~5%"
                        value={stmtMinDueText}
                        onChange={(e) => setStmtMinDueText(e.target.value)}
                        className="input-surface py-1.5 text-xs tabular-nums"
                      />
                    </div>
                  </div>
                  <div>
                    <label className="mb-1 block text-[11px] font-semibold text-ink-soft">
                      Notes (optional)
                    </label>
                    <input
                      type="text"
                      value={stmtNotes}
                      onChange={(e) => setStmtNotes(e.target.value)}
                      placeholder="e.g. Verified against bank PDF"
                      className="input-surface py-1.5 text-xs"
                    />
                  </div>
                  <div className="flex justify-end gap-2">
                    <button
                      type="submit"
                      disabled={busyStatementAction}
                      className="btn-gradient inline-flex items-center gap-1.5 rounded-full px-4 py-1.5 text-xs font-semibold disabled:opacity-60"
                    >
                      {busyStatementAction && <Loader2 className="h-3.5 w-3.5 animate-spin" />}
                      <span>Save bill</span>
                    </button>
                  </div>
                </form>
              )}

              {/* Statements list */}
              {statementsQuery.isLoading ? (
                <div className="flex items-center gap-2 py-4 text-xs text-ink-soft">
                  <Loader2 className="h-4 w-4 animate-spin text-violet-accent" />
                  <span>Loading statements…</span>
                </div>
              ) : statementsQuery.error ? (
                <p className="text-xs text-negative">
                  Could not load statements: {statementsQuery.error.message}
                </p>
              ) : statements.length === 0 ? (
                <p className="rounded-2xl border border-dashed border-outline p-6 text-center text-xs text-ink-soft">
                  No statements added for this card yet.
                </p>
              ) : (
                <ul className="space-y-3">
                  {statements.map((stmt) => {
                    const isExpanded = expandedStatementId === stmt.id
                    const fraction = statementPaidFraction(
                      Number(stmt.total_amount_minor),
                      Number(stmt.paid_minor),
                    )
                    return (
                      <li
                        key={stmt.id}
                        className="overflow-hidden rounded-2xl border border-outline bg-white"
                      >
                        <button
                          type="button"
                          onClick={() =>
                            setExpandedStatementId(isExpanded ? null : stmt.id)
                          }
                          className="flex w-full items-start justify-between gap-3 p-4 text-left transition hover:bg-canvas/50"
                        >
                          <div className="min-w-0">
                            <div className="flex flex-wrap items-center gap-2">
                              <span className="text-sm font-semibold text-ink">
                                {formatIsoDate(stmt.statement_date)} bill
                              </span>
                              <span
                                className={`rounded-full px-2 py-0.5 text-[10px] font-semibold ${statusBadgeClasses(stmt.status)}`}
                              >
                                {statementStatusLabel(stmt.status)}
                              </span>
                            </div>
                            <p className="mt-0.5 text-[11px] text-ink-soft">
                              Period {formatIsoDate(stmt.statement_period_start, { omitYear: true })}{' '}
                              – {formatIsoDate(stmt.statement_period_end, { omitYear: true })} · Due{' '}
                              {formatIsoDate(stmt.payment_due_date)}
                            </p>
                            <div className="mt-2 h-1.5 w-44 overflow-hidden rounded-full bg-slate-100">
                              <div
                                className={`h-full rounded-full ${
                                  stmt.status === 'paid'
                                    ? 'bg-positive'
                                    : stmt.status === 'overdue'
                                      ? 'bg-negative'
                                      : 'bg-violet-accent'
                                }`}
                                style={{ width: `${Math.round(fraction * 100)}%` }}
                              />
                            </div>
                          </div>
                          <div className="shrink-0 text-right tabular-nums">
                            <p className="text-sm font-bold text-ink">
                              {formatMoney(Number(stmt.total_amount_minor), stmt.currency_code)}
                            </p>
                            <p className="text-[11px] text-ink-soft">
                              Paid {formatMoney(Number(stmt.paid_minor), stmt.currency_code)}
                            </p>
                            {Number(stmt.remaining_minor) > 0 && (
                              <p className="text-[11px] font-semibold text-amber-700">
                                Left {formatMoney(Number(stmt.remaining_minor), stmt.currency_code)}
                              </p>
                            )}
                          </div>
                        </button>

                        {isExpanded && (
                          <div className="border-t border-outline bg-canvas/40 px-4 py-3">
                            <div className="flex items-center justify-between gap-2">
                              <p className="text-[11px] font-bold uppercase tracking-[0.06em] text-ink-soft">
                                Linked payments
                              </p>
                              {canWrite && Number(stmt.paid_minor) === 0 && (
                                <button
                                  type="button"
                                  disabled={busyStatementAction}
                                  onClick={() => void handleDeleteStatement(stmt.id)}
                                  className="inline-flex items-center gap-1 text-[11px] font-semibold text-negative hover:underline disabled:opacity-50"
                                >
                                  <Trash2 className="h-3 w-3" />
                                  <span>Delete bill</span>
                                </button>
                              )}
                            </div>

                            {linkedPaymentsQuery.isLoading ? (
                              <div className="flex items-center gap-1.5 py-2 text-xs text-ink-soft">
                                <Loader2 className="h-3.5 w-3.5 animate-spin" />
                                <span>Loading payments…</span>
                              </div>
                            ) : (linkedPaymentsQuery.data?.length ?? 0) === 0 ? (
                              <p className="mt-1.5 text-xs text-ink-soft">
                                No payments linked to this statement yet.
                              </p>
                            ) : (
                              <ul className="mt-2 space-y-1.5">
                                {linkedPaymentsQuery.data?.map((pay) => (
                                  <li
                                    key={pay.id}
                                    className="flex items-center justify-between gap-2 rounded-xl border border-outline bg-white px-3 py-2 text-xs"
                                  >
                                    <div className="min-w-0">
                                      <p className="truncate font-medium text-ink">
                                        {pay.sourceAccountId
                                          ? accountNames[pay.sourceAccountId] ?? 'Transfer'
                                          : 'Transfer'}
                                        {pay.description ? ` · ${pay.description}` : ''}
                                      </p>
                                      <p className="text-[11px] text-ink-soft">
                                        {pay.transactionDate
                                          ? formatIsoDate(pay.transactionDate)
                                          : 'Unknown date'}
                                        {pay.reversed ? ' · Reversed' : ''}
                                      </p>
                                    </div>
                                    <div className="flex shrink-0 items-center gap-2">
                                      <span
                                        className={`font-semibold tabular-nums ${
                                          pay.reversed ? 'text-ink-soft line-through' : 'text-positive'
                                        }`}
                                      >
                                        {formatMoney(pay.allocatedMinor, stmt.currency_code)}
                                      </span>
                                      {canWrite && (
                                        <button
                                          type="button"
                                          disabled={busyStatementAction}
                                          onClick={() => void handleUnlinkPayment(pay.id)}
                                          title="Unlink payment"
                                          className="rounded-lg p-1 text-ink-soft hover:bg-red-50 hover:text-negative disabled:opacity-50"
                                        >
                                          <Unlink className="h-3.5 w-3.5" />
                                        </button>
                                      )}
                                    </div>
                                  </li>
                                ))}
                              </ul>
                            )}

                            {stmt.notes && (
                              <p className="mt-2 text-[11px] text-ink-soft">Note: {stmt.notes}</p>
                            )}
                          </div>
                        )}
                      </li>
                    )
                  })}
                </ul>
              )}

              {/* Unallocated payments */}
              {unallocated.length > 0 && (
                <div className="rounded-2xl border border-amber-200 bg-amber-50/50 p-4">
                  <p className="text-xs font-bold uppercase tracking-[0.06em] text-amber-800">
                    Unallocated payments ({unallocated.length})
                  </p>
                  <p className="mt-0.5 text-[11px] text-amber-900/80">
                    Transfers to this card not yet fully linked to a statement.
                  </p>
                  <ul className="mt-2.5 space-y-2">
                    {unallocated.map((pay) => (
                      <li
                        key={pay.transaction_id}
                        className="flex flex-wrap items-center justify-between gap-2 rounded-xl border border-amber-200/80 bg-white px-3 py-2 text-xs"
                      >
                        <div className="min-w-0">
                          <p className="font-medium text-ink">
                            {accountNames[pay.source_account_id] ?? 'Account'} ·{' '}
                            {formatIsoDate(pay.transaction_date)}
                          </p>
                          <p className="text-[11px] text-ink-soft tabular-nums">
                            {formatMoney(Number(pay.unallocated_minor), pay.currency_code)}{' '}
                            unallocated of{' '}
                            {formatMoney(Number(pay.amount_minor), pay.currency_code)}
                            {pay.description ? ` · ${pay.description}` : ''}
                          </p>
                        </div>
                        {canWrite && openStatements.length > 0 && (
                          <button
                            type="button"
                            disabled={busyStatementAction}
                            onClick={() => void handleLinkPayment(openStatements[0], pay)}
                            className="inline-flex shrink-0 items-center gap-1 rounded-full bg-violet-accent px-2.5 py-1 text-[11px] font-semibold text-white hover:opacity-90 disabled:opacity-60"
                          >
                            <Link2 className="h-3 w-3" />
                            <span>
                              Link to {formatIsoDate(openStatements[0].statement_date, { omitYear: true })}
                            </span>
                          </button>
                        )}
                      </li>
                    ))}
                  </ul>
                </div>
              )}
            </div>
          )}

          {/* Account Change History Tab */}
          {tab === 'history' && (
            <div>
              {historyQuery.isLoading ? (
                <div className="flex items-center gap-2 py-6 text-xs text-ink-soft">
                  <Loader2 className="h-4 w-4 animate-spin text-violet-accent" />
                  <span>Loading audit history…</span>
                </div>
              ) : historyQuery.error ? (
                <p className="py-4 text-xs text-negative">
                  Could not load history: {historyQuery.error.message}
                </p>
              ) : (historyQuery.data?.length ?? 0) === 0 ? (
                <p className="rounded-2xl border border-dashed border-outline p-6 text-center text-xs text-ink-soft">
                  No edits recorded for this account yet. Changes to name, institution, last 4
                  digits, or opening balance appear here automatically.
                </p>
              ) : (
                <ul className="space-y-2.5">
                  {historyQuery.data?.map((entry) => {
                    const actor = resolveMemberLabel(
                      entry.actor_user_id,
                      memberNames,
                      user?.id,
                    )
                    const changes: string[] = []
                    if (entry.old_name !== entry.new_name) {
                      changes.push(`Name: “${entry.old_name ?? '—'}” → “${entry.new_name ?? '—'}”`)
                    }
                    if (entry.old_institution_name !== entry.new_institution_name) {
                      changes.push(
                        `Institution: “${entry.old_institution_name ?? '—'}” → “${entry.new_institution_name ?? '—'}”`,
                      )
                    }
                    if (entry.old_last_four !== entry.new_last_four) {
                      changes.push(
                        `Last 4: ${entry.old_last_four ?? '—'} → ${entry.new_last_four ?? '—'}`,
                      )
                    }
                    if (
                      Number(entry.old_opening_balance_minor ?? 0) !==
                      Number(entry.new_opening_balance_minor ?? 0)
                    ) {
                      changes.push(
                        `Opening balance: ${formatMoney(Number(entry.old_opening_balance_minor ?? 0), account.currency_code)} → ${formatMoney(Number(entry.new_opening_balance_minor ?? 0), account.currency_code)}`,
                      )
                    }

                    return (
                      <li
                        key={entry.id}
                        className="rounded-2xl border border-outline bg-white p-3.5 text-xs"
                      >
                        <div className="flex items-center justify-between gap-2 text-ink-soft">
                          <span className="font-semibold text-ink">{actor}</span>
                          <span className="tabular-nums">{formatIstTimestamp(entry.changed_at)}</span>
                        </div>
                        <ul className="mt-2 space-y-1 text-ink">
                          {changes.length > 0 ? (
                            changes.map((line, i) => (
                              <li key={i} className="font-medium">
                                {line}
                              </li>
                            ))
                          ) : (
                            <li className="text-ink-soft">Account details updated.</li>
                          )}
                        </ul>
                      </li>
                    )
                  })}
                </ul>
              )}
            </div>
          )}
        </div>
      </aside>
    </div>
  )
}
