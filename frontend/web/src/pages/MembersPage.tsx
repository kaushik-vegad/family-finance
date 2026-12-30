import { useQuery, useQueryClient } from '@tanstack/react-query'
import {
  AlertCircle,
  Check,
  Clock,
  Copy,
  Crown,
  Eye,
  Info,
  Loader2,
  LogOut,
  Mail,
  Send,
  ShieldCheck,
  UserMinus,
  UserPlus,
  UserRound,
  Users,
  X,
} from 'lucide-react'
import { useEffect, useId, useMemo, useRef, useState, type FormEvent } from 'react'
import { IncomingInvitesCard } from '../components/IncomingInvitesCard'
import { useAuth } from '../contexts/AuthContext'
import { useWorkspace } from '../contexts/WorkspaceContext'
import type { Database, MemberRole } from '../lib/database.types'
import { supabase } from '../lib/supabase'
import { useWorkspaceMemberNames } from '../lib/workspaceData'

type InviteRole = Exclude<MemberRole, 'owner'>
type PendingInviteRow = Database['public']['Functions']['household_pending_invites']['Returns'][number]

interface MemberRow {
  user_id: string
  role: MemberRole
  created_at: string
}

interface Notice {
  tone: 'success' | 'info' | 'error'
  text: string
}

interface ReadyInvite {
  email: string
  emailed: boolean
  emailNote: string | null
}

const ROLE_ORDER: Record<MemberRole, number> = {
  owner: 0,
  admin: 1,
  member: 2,
  viewer: 3,
}

const ROLE_META: Record<
  MemberRole,
  { label: string; description: string; badgeClass: string }
> = {
  owner: {
    label: 'Owner',
    description: 'Manages everything',
    badgeClass: 'bg-violet-100 text-violet-900 ring-1 ring-violet-300/80',
  },
  admin: {
    label: 'Admin',
    description: 'Manages accounts and people',
    badgeClass: 'bg-sky-100 text-sky-900 ring-1 ring-sky-300/80',
  },
  member: {
    label: 'Member',
    description: 'Can add and edit entries',
    badgeClass: 'bg-emerald-100 text-emerald-900 ring-1 ring-emerald-300/80',
  },
  viewer: {
    label: 'Viewer',
    description: 'Can only look',
    badgeClass: 'bg-slate-100 text-slate-700 ring-1 ring-slate-300/80',
  },
}

const INVITE_ROLES: InviteRole[] = ['member', 'viewer', 'admin']
const EMAIL_PATTERN = /^[^@\s]+@[^@\s]+\.[^@\s]+$/

function RoleIcon({ role }: { role: MemberRole }) {
  const cls = 'h-3 w-3 shrink-0'
  switch (role) {
    case 'owner':
      return <Crown className={cls} aria-hidden="true" />
    case 'admin':
      return <ShieldCheck className={cls} aria-hidden="true" />
    case 'viewer':
      return <Eye className={cls} aria-hidden="true" />
    default:
      return <UserRound className={cls} aria-hidden="true" />
  }
}

function RoleBadge({ role }: { role: MemberRole }) {
  const meta = ROLE_META[role] ?? ROLE_META.member
  return (
    <span
      className={`inline-flex shrink-0 items-center gap-1 rounded-full px-2.5 py-0.5 text-[11px] font-semibold whitespace-nowrap ${meta.badgeClass}`}
    >
      <RoleIcon role={role} />
      {meta.label}
    </span>
  )
}

function allowedRoleTargets(
  actorRole: MemberRole | null,
  targetRole: MemberRole,
  isSelf: boolean,
): MemberRole[] {
  // Mirrors set_household_member_role RPC rules. Owners step down by being switched by another owner.
  if (isSelf) return []
  if (actorRole === 'owner') return ['owner', 'admin', 'member', 'viewer']
  if (actorRole === 'admin' && (targetRole === 'member' || targetRole === 'viewer')) {
    return ['member', 'viewer']
  }
  return []
}

function canRemoveMember(
  actorRole: MemberRole | null,
  targetRole: MemberRole,
  isSelf: boolean,
  ownerCount: number,
): boolean {
  if (isSelf) return false
  if (actorRole === 'owner') {
    return targetRole !== 'owner' || ownerCount > 1
  }
  if (actorRole === 'admin') {
    return targetRole === 'member' || targetRole === 'viewer'
  }
  return false
}

function formatExpiry(raw: string): string {
  const expiresAt = Date.parse(raw)
  if (!Number.isFinite(expiresAt)) return ''
  const msLeft = expiresAt - Date.now()
  if (msLeft <= 0) return 'Expiring soon'
  const days = Math.floor(msLeft / (24 * 60 * 60 * 1000))
  if (days <= 0) return 'Expires today'
  return `Expires in ${days} ${days === 1 ? 'day' : 'days'}`
}

const SEND_INVITE_TIMEOUT_MS = 30_000

function buildInviteShareText(
  workspaceName: string,
  email: string,
  appLink?: string | null,
): string {
  const origin = typeof window !== 'undefined' ? window.location.origin : ''
  const targetLink = appLink && appLink.startsWith('https://') ? appLink : origin
  const linkLine = targetLink
    ? `${appLink && appLink.startsWith('https://') ? 'Get the app' : 'Open Family Finance'}: ${targetLink}\n`
    : ''
  return (
    `I have invited you to "${workspaceName}" on Family Finance.\n\n` +
    `${linkLine}` +
    `Sign in, or sign up, with ${email} to join — no code needed. ` +
    `The invite is open for 7 days.`
  )
}

async function copyText(text: string): Promise<boolean> {
  if (typeof navigator !== 'undefined' && navigator.clipboard?.writeText) {
    try {
      await navigator.clipboard.writeText(text)
      return true
    } catch {
      // Fall through to legacy copy attempt.
    }
  }
  if (typeof document === 'undefined') return false
  try {
    const area = document.createElement('textarea')
    area.value = text
    area.setAttribute('readonly', '')
    area.style.position = 'fixed'
    area.style.opacity = '0'
    document.body.appendChild(area)
    area.select()
    const ok = document.execCommand('copy')
    document.body.removeChild(area)
    return ok
  } catch {
    return false
  }
}

interface ConfirmDialogProps {
  open: boolean
  title: string
  description: string
  confirmLabel: string
  cancelLabel?: string
  busy: boolean
  onConfirm: () => void
  onCancel: () => void
}

function ConfirmDialog({
  open,
  title,
  description,
  confirmLabel,
  cancelLabel = 'Cancel',
  busy,
  onConfirm,
  onCancel,
}: ConfirmDialogProps) {
  const titleId = useId()

  useEffect(() => {
    if (!open) return
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key === 'Escape' && !busy) onCancel()
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [open, busy, onCancel])

  if (!open) return null

  return (
    <div
      className="fixed inset-0 z-50 flex items-center justify-center bg-ink/35 p-4 backdrop-blur-xs"
      role="presentation"
      onClick={() => {
        if (!busy) onCancel()
      }}
    >
      <div
        role="dialog"
        aria-modal="true"
        aria-labelledby={titleId}
        className="card-surface w-full max-w-md p-6"
        onClick={(event) => event.stopPropagation()}
      >
        <h2 id={titleId} className="text-lg font-semibold text-ink">
          {title}
        </h2>
        <p className="mt-2 text-sm leading-relaxed text-ink-soft">{description}</p>
        <div className="mt-6 flex items-center justify-end gap-2.5">
          <button
            type="button"
            disabled={busy}
            onClick={onCancel}
            className="rounded-full border border-outline bg-white px-4 py-2 text-sm font-semibold text-ink-soft transition hover:bg-canvas hover:text-ink disabled:opacity-50"
          >
            {cancelLabel}
          </button>
          <button
            type="button"
            disabled={busy}
            onClick={onConfirm}
            className="inline-flex items-center gap-1.5 rounded-full bg-negative px-4 py-2 text-sm font-semibold text-white transition hover:opacity-90 disabled:opacity-55"
          >
            {busy && <Loader2 className="h-3.5 w-3.5 animate-spin" />}
            <span>{confirmLabel}</span>
          </button>
        </div>
      </div>
    </div>
  )
}

export function MembersPage() {
  const { user } = useAuth()
  const { workspaces, activeWorkspace, memberRole, switchWorkspace, refreshWorkspaces } =
    useWorkspace()
  const queryClient = useQueryClient()

  const emailInputId = useId()
  const workspaceId = activeWorkspace?.id
  const workspaceName = activeWorkspace?.name ?? 'Family Workspace'
  const isFamily = activeWorkspace?.workspace_type === 'family'
  const canManage = isFamily && (memberRole === 'owner' || memberRole === 'admin')

  const [inviteEmail, setInviteEmail] = useState('')
  const [inviteRole, setInviteRole] = useState<InviteRole>('member')
  const [inviting, setInviting] = useState(false)
  const [readyInvite, setReadyInvite] = useState<ReadyInvite | null>(null)
  const [notice, setNotice] = useState<Notice | null>(null)
  const [roleUpdatingId, setRoleUpdatingId] = useState<string | null>(null)
  const [cancellingId, setCancellingId] = useState<string | null>(null)
  const [copiedKey, setCopiedKey] = useState<string | null>(null)
  const [memberToRemove, setMemberToRemove] = useState<{
    userId: string
    name: string
  } | null>(null)
  const [removing, setRemoving] = useState(false)
  const [leaveConfirmOpen, setLeaveConfirmOpen] = useState(false)
  const [leaving, setLeaving] = useState(false)

  const copyTimerRef = useRef<number | null>(null)

  useEffect(() => {
    setInviteEmail('')
    setInviteRole('member')
    setReadyInvite(null)
    setNotice(null)
    setMemberToRemove(null)
    setLeaveConfirmOpen(false)
  }, [workspaceId])

  useEffect(() => {
    return () => {
      if (copyTimerRef.current !== null) {
        window.clearTimeout(copyTimerRef.current)
      }
    }
  }, [])

  const membersQuery = useQuery<MemberRow[]>({
    queryKey: ['household-members', workspaceId ?? ''],
    enabled: Boolean(supabase && workspaceId && isFamily),
    queryFn: async () => {
      if (!supabase || !workspaceId) return []
      const { data, error } = await supabase
        .from('household_members')
        .select('user_id, role, created_at')
        .eq('household_id', workspaceId)
      if (error) throw error
      return (data ?? []) as MemberRow[]
    },
  })

  const { data: memberNames = {} } = useWorkspaceMemberNames(isFamily ? workspaceId : undefined)

  const invitesQuery = useQuery<PendingInviteRow[]>({
    queryKey: ['pending-invites', workspaceId ?? ''],
    enabled: Boolean(supabase && workspaceId && canManage),
    queryFn: async () => {
      if (!supabase || !workspaceId) return []
      const { data, error } = await supabase.rpc('household_pending_invites', {
        p_household_id: workspaceId,
      })
      if (error) throw error
      return data ?? []
    },
  })

  const releaseQuery = useQuery<string | null>({
    queryKey: ['app-release-link'],
    enabled: Boolean(supabase && isFamily),
    staleTime: 30 * 60_000,
    queryFn: async () => {
      if (!supabase) return null
      try {
        const { data, error } = await supabase
          .from('app_release')
          .select('download_url')
          .maybeSingle()
        if (error || !data?.download_url) return null
        return data.download_url
      } catch {
        return null
      }
    },
  })

  const displayMembers = useMemo(() => {
    const raw = membersQuery.data ?? []
    return raw
      .map((row) => {
        const named = memberNames[row.user_id]?.trim()
        const isSelf = row.user_id === user?.id
        const fallback = isSelf ? 'You' : `Member ${row.user_id.slice(0, 8)}`
        const name = named || fallback
        return {
          userId: row.user_id,
          name,
          role: row.role,
          isSelf,
          createdAt: row.created_at,
        }
      })
      .sort((a, b) => {
        const orderDiff = (ROLE_ORDER[a.role] ?? 9) - (ROLE_ORDER[b.role] ?? 9)
        if (orderDiff !== 0) return orderDiff
        return a.name.localeCompare(b.name, undefined, { sensitivity: 'base' })
      })
  }, [membersQuery.data, memberNames, user?.id])

  const ownerCount = useMemo(
    () => displayMembers.filter((m) => m.role === 'owner').length,
    [displayMembers],
  )
  const isSoleOwner = membersQuery.isSuccess && memberRole === 'owner' && ownerCount <= 1

  const familyWorkspaces = useMemo(
    () => workspaces.filter((w) => w.workspace_type === 'family'),
    [workspaces],
  )

  const markCopied = (key: string) => {
    setCopiedKey(key)
    if (copyTimerRef.current !== null) {
      window.clearTimeout(copyTimerRef.current)
    }
    copyTimerRef.current = window.setTimeout(() => {
      setCopiedKey(null)
      copyTimerRef.current = null
    }, 2200)
  }

  const handleCopyInvite = async (email: string, key: string) => {
    const text = buildInviteShareText(workspaceName, email, releaseQuery.data)
    const ok = await copyText(text)
    if (ok) {
      markCopied(key)
      setNotice({
        tone: 'info',
        text: `Invite link & instructions copied for ${email}. Share it via WhatsApp or email.`,
      })
    } else {
      setNotice({
        tone: 'error',
        text: 'Could not copy automatically. Ask them to sign in with the invited email.',
      })
    }
  }

  const handleInviteSubmit = async (event: FormEvent) => {
    event.preventDefault()
    if (!supabase || !workspaceId || !canManage) return

    const email = inviteEmail.trim().toLowerCase()
    if (!EMAIL_PATTERN.test(email)) {
      setNotice({
        tone: 'error',
        text: 'Enter the email address they sign in with.',
      })
      return
    }

    setInviting(true)
    setNotice(null)

    const { error: rpcError } = await supabase.rpc('invite_household_member', {
      p_household_id: workspaceId,
      p_email: email,
      p_role: inviteRole,
    })

    if (rpcError) {
      setInviting(false)
      setNotice({ tone: 'error', text: rpcError.message })
      return
    }

    let emailed = false
    let emailNote: string | null = null
    let timeoutId: number | null = null
    try {
      const invokePromise = supabase.functions.invoke('send-invite', {
        body: { household_id: workspaceId, email },
      })
      const timeoutPromise = new Promise<never>((_resolve, reject) => {
        timeoutId = window.setTimeout(
          () => reject(new Error('send-invite timeout')),
          SEND_INVITE_TIMEOUT_MS,
        )
      })
      const { data, error: fnError } = await Promise.race([invokePromise, timeoutPromise])
      if (!fnError && data && typeof data === 'object' && 'sent' in data && data.sent === true) {
        emailed = true
      } else if (data && typeof data === 'object' && 'reason' in data) {
        if (data.reason === 'limit') {
          emailNote = 'Daily email limit reached, so no email was sent.'
        } else if (data.reason === 'not_set_up') {
          emailNote = 'Email delivery is not configured yet.'
        } else {
          emailNote = 'The email could not be sent right now.'
        }
      } else {
        emailNote = 'The email could not be sent right now.'
      }
    } catch {
      emailNote = 'The email could not be sent right now.'
    } finally {
      if (timeoutId !== null) window.clearTimeout(timeoutId)
    }

    setReadyInvite({ email, emailed, emailNote })
    setInviteEmail('')
    setInviting(false)
    await queryClient.invalidateQueries({ queryKey: ['pending-invites', workspaceId] })
  }

  const handleRoleChange = async (userId: string, name: string, nextRole: MemberRole) => {
    if (!supabase || !workspaceId) return
    setRoleUpdatingId(userId)
    setNotice(null)

    const { error } = await supabase.rpc('set_household_member_role', {
      p_household_id: workspaceId,
      p_user_id: userId,
      p_role: nextRole,
    })

    setRoleUpdatingId(null)

    if (error) {
      setNotice({ tone: 'error', text: error.message })
      return
    }

    setNotice({
      tone: 'success',
      text: `${name} is now ${ROLE_META[nextRole].label.toLowerCase()}.`,
    })
    await Promise.all([
      queryClient.invalidateQueries({ queryKey: ['household-members', workspaceId] }),
      queryClient.invalidateQueries({ queryKey: ['pending-invites', workspaceId] }),
    ])
  }

  const handleConfirmRemove = async () => {
    if (!supabase || !workspaceId || !memberToRemove) return
    setRemoving(true)
    setNotice(null)

    const { error } = await supabase.rpc('remove_household_member', {
      p_household_id: workspaceId,
      p_user_id: memberToRemove.userId,
    })

    setRemoving(false)

    if (error) {
      setMemberToRemove(null)
      setNotice({ tone: 'error', text: error.message })
      return
    }

    const removedName = memberToRemove.name
    setMemberToRemove(null)
    setNotice({
      tone: 'success',
      text: `${removedName} was removed from ${workspaceName}.`,
    })
    await Promise.all([
      queryClient.invalidateQueries({ queryKey: ['household-members', workspaceId] }),
      queryClient.invalidateQueries({ queryKey: ['member-names', workspaceId] }),
      queryClient.invalidateQueries({ queryKey: ['pending-invites', workspaceId] }),
    ])
  }

  const handleCancelInvite = async (invite: PendingInviteRow) => {
    if (!supabase || !workspaceId) return
    setCancellingId(invite.id)
    setNotice(null)

    const { error } = await supabase.rpc('cancel_household_invite', {
      p_invite_id: invite.id,
    })

    setCancellingId(null)

    if (error) {
      setNotice({ tone: 'error', text: error.message })
      return
    }

    if (readyInvite?.email === invite.invite_email) {
      setReadyInvite(null)
    }
    setNotice({
      tone: 'success',
      text: `Invite for ${invite.invite_email} cancelled.`,
    })
    await queryClient.invalidateQueries({ queryKey: ['pending-invites', workspaceId] })
  }

  const handleConfirmLeave = async () => {
    if (!supabase || !workspaceId) return
    setLeaving(true)
    setNotice(null)

    const { error } = await supabase.rpc('leave_household', {
      p_household_id: workspaceId,
    })

    setLeaving(false)

    if (error) {
      setLeaveConfirmOpen(false)
      setNotice({ tone: 'error', text: error.message })
      return
    }

    setLeaveConfirmOpen(false)
    queryClient.removeQueries({ queryKey: ['household-members', workspaceId] })
    queryClient.removeQueries({ queryKey: ['pending-invites', workspaceId] })
    await refreshWorkspaces()
  }

  if (!activeWorkspace) {
    return (
      <section className="space-y-6">
        <div>
          <p className="text-xs font-extrabold tracking-[0.08em] text-violet-accent">WORKSPACE</p>
          <h1 className="mt-1 text-3xl font-normal tracking-tight text-ink">Members</h1>
          <p className="mt-1 text-sm text-ink-soft">Who shares this workspace.</p>
        </div>
        <div className="card-surface flex items-center gap-3 p-6 text-sm text-ink-soft">
          <Loader2 className="h-4 w-4 animate-spin text-violet-accent" />
          <span>Loading workspace…</span>
        </div>
      </section>
    )
  }

  if (!isFamily) {
    return (
      <section className="space-y-6">
        <div>
          <p className="text-xs font-extrabold tracking-[0.08em] text-violet-accent">WORKSPACE</p>
          <h1 className="mt-1 text-3xl font-normal tracking-tight text-ink">Members</h1>
          <p className="mt-1 text-sm text-ink-soft">
            Manage who can access {activeWorkspace.name}.
          </p>
        </div>

        <div className="card-surface overflow-hidden">
          <div className="gradient-primary h-1" />
          <div className="flex flex-col gap-4 p-6 sm:flex-row sm:items-start sm:p-8">
            <div className="flex h-12 w-12 shrink-0 items-center justify-center rounded-2xl bg-sky-50 text-sky-text ring-1 ring-sky-200/80">
              <Info className="h-6 w-6" aria-hidden="true" />
            </div>
            <div className="min-w-0 flex-1 space-y-2">
              <h2 className="text-lg font-semibold text-ink">
                Inviting members requires a Family workspace
              </h2>
              <p className="max-w-2xl text-sm leading-relaxed text-ink-soft">
                <span className="font-semibold text-ink">{activeWorkspace.name}</span> is a
                Personal workspace, so it stays completely private to you. Switch to a Family
                workspace to share accounts, budgets, and goals with others and manage member
                roles or invitations.
              </p>
              {familyWorkspaces.length > 0 ? (
                <div className="flex flex-wrap gap-2 pt-2">
                  {familyWorkspaces.map((ws) => (
                    <button
                      key={ws.id}
                      type="button"
                      onClick={() => switchWorkspace(ws.id)}
                      className="btn-gradient inline-flex items-center gap-1.5 rounded-full px-4 py-2 text-sm font-semibold"
                    >
                      <Users className="h-4 w-4" aria-hidden="true" />
                      <span>Switch to {ws.name}</span>
                    </button>
                  ))}
                </div>
              ) : (
                <p className="pt-1 text-xs text-ink-soft">
                  You can switch workspaces from the sidebar once you join or create a Family
                  workspace.
                </p>
              )}
            </div>
          </div>
        </div>

        <IncomingInvitesCard />
      </section>
    )
  }

  const pendingInvites = invitesQuery.data ?? []

  return (
    <section className="space-y-6">
      <div className="flex flex-wrap items-end justify-between gap-3">
        <div>
          <p className="text-xs font-extrabold tracking-[0.08em] text-violet-accent">WORKSPACE</p>
          <h1 className="mt-1 text-3xl font-normal tracking-tight text-ink">Members</h1>
          <p className="mt-1 text-sm text-ink-soft">Who shares {workspaceName}.</p>
        </div>
        {memberRole && <RoleBadge role={memberRole} />}
      </div>

      {/* Workspace banner */}
      <div className="card-surface overflow-hidden">
        <div className="gradient-primary h-1" />
        <div className="flex flex-wrap items-center justify-between gap-4 p-5 sm:px-6">
          <div className="flex min-w-0 items-center gap-3.5">
            <div className="flex h-11 w-11 shrink-0 items-center justify-center rounded-2xl bg-violet-50 text-violet-accent">
              <Users className="h-5 w-5" aria-hidden="true" />
            </div>
            <div className="min-w-0">
              <h2 className="truncate text-base font-semibold text-ink">{workspaceName}</h2>
              <p className="text-xs text-ink-soft">
                Shared accounts, budget and goals · {activeWorkspace.base_currency}
              </p>
            </div>
          </div>
          <div className="flex items-center gap-2">
            <span className="rounded-full border border-outline bg-canvas px-3 py-1 text-xs font-semibold text-ink-soft tabular-nums">
              {displayMembers.length} {displayMembers.length === 1 ? 'member' : 'members'}
            </span>
            {canManage && pendingInvites.length > 0 && (
              <span className="rounded-full bg-violet-50 px-3 py-1 text-xs font-semibold text-violet-accent tabular-nums">
                {pendingInvites.length} pending
              </span>
            )}
          </div>
        </div>
      </div>

      {/* Action notice */}
      {notice && (
        <div
          role={notice.tone === 'error' ? 'alert' : 'status'}
          className={`flex items-start justify-between gap-3 rounded-2xl border px-4 py-3 text-sm font-medium ${
            notice.tone === 'error'
              ? 'border-red-200 bg-red-50 text-negative'
              : notice.tone === 'success'
                ? 'border-emerald-200 bg-emerald-50 text-positive'
                : 'border-violet-200 bg-violet-50 text-violet-900'
          }`}
        >
          <div className="flex items-start gap-2">
            {notice.tone === 'error' ? (
              <AlertCircle className="mt-0.5 h-4 w-4 shrink-0" aria-hidden="true" />
            ) : notice.tone === 'success' ? (
              <Check className="mt-0.5 h-4 w-4 shrink-0" aria-hidden="true" />
            ) : (
              <Info className="mt-0.5 h-4 w-4 shrink-0" aria-hidden="true" />
            )}
            <span>{notice.text}</span>
          </div>
          <button
            type="button"
            onClick={() => setNotice(null)}
            aria-label="Dismiss notification"
            className="rounded-lg p-0.5 opacity-70 transition hover:opacity-100"
          >
            <X className="h-4 w-4" />
          </button>
        </div>
      )}

      {/* Just-created invite confirmation */}
      {readyInvite && (
        <div className="rounded-3xl border border-violet-200/90 bg-violet-50/80 p-5 sm:px-6">
          <div className="flex flex-col gap-3 sm:flex-row sm:items-center sm:justify-between">
            <div className="min-w-0">
              <p className="text-sm font-semibold text-ink">
                {readyInvite.emailed
                  ? `Invite emailed to ${readyInvite.email}`
                  : `Invite ready for ${readyInvite.email}`}
              </p>
              <p className="mt-0.5 text-xs leading-relaxed text-ink-soft">
                They will see a Join option when they sign in with that email.{' '}
                {readyInvite.emailed
                  ? 'You can also copy the invite link and message below.'
                  : `${readyInvite.emailNote ?? ''} Copy the invite link and message so they know.`.trim()}
              </p>
            </div>
            <button
              type="button"
              onClick={() => void handleCopyInvite(readyInvite.email, 'ready')}
              className="btn-gradient inline-flex shrink-0 items-center justify-center gap-1.5 rounded-full px-4 py-2 text-sm font-semibold whitespace-nowrap"
            >
              {copiedKey === 'ready' ? (
                <>
                  <Check className="h-4 w-4" aria-hidden="true" />
                  <span>Copied</span>
                </>
              ) : (
                <>
                  <Copy className="h-4 w-4" aria-hidden="true" />
                  <span>Copy invite link</span>
                </>
              )}
            </button>
          </div>
        </div>
      )}

      <div className={`grid grid-cols-1 gap-6 ${canManage ? 'lg:grid-cols-12' : ''}`}>
        {/* Members list */}
        <div className={`space-y-6 ${canManage ? 'lg:col-span-7' : ''}`}>
          <div className="card-surface overflow-hidden">
            <div className="flex items-center justify-between border-b border-outline px-5 py-4 sm:px-6">
              <h2 className="text-sm font-semibold text-ink">
                Members · {displayMembers.length}
              </h2>
              {!canManage && (
                <span className="text-xs text-ink-soft">Owners and admins manage roles</span>
              )}
            </div>

            {membersQuery.isLoading ? (
              <div className="flex items-center gap-3 p-6 text-sm text-ink-soft">
                <Loader2 className="h-4 w-4 animate-spin text-violet-accent" />
                <span>Loading members…</span>
              </div>
            ) : membersQuery.error ? (
              <div className="p-6">
                <div className="flex items-start gap-2.5 text-sm font-medium text-negative">
                  <AlertCircle className="mt-0.5 h-4 w-4 shrink-0" />
                  <span>Could not load members: {membersQuery.error.message}</span>
                </div>
                <button
                  type="button"
                  onClick={() => void membersQuery.refetch()}
                  className="btn-gradient mt-4 rounded-full px-4 py-2 text-sm font-semibold"
                >
                  Try again
                </button>
              </div>
            ) : displayMembers.length === 0 ? (
              <p className="p-6 text-sm text-ink-soft">No members found in this workspace.</p>
            ) : (
              <ul className="divide-y divide-outline">
                {displayMembers.map((member) => {
                  const roleTargets = allowedRoleTargets(memberRole, member.role, member.isSelf)
                  const removable = canRemoveMember(
                    memberRole,
                    member.role,
                    member.isSelf,
                    ownerCount,
                  )
                  const isUpdatingRole = roleUpdatingId === member.userId
                  const initial = (member.name.trim()[0] ?? '?').toUpperCase()

                  return (
                    <li
                      key={member.userId}
                      className="flex flex-col gap-3 px-5 py-4 transition hover:bg-canvas/50 sm:flex-row sm:items-center sm:justify-between sm:px-6"
                    >
                      <div className="flex min-w-0 items-center gap-3.5">
                        <div className="flex h-10 w-10 shrink-0 items-center justify-center rounded-full bg-violet-100 text-sm font-bold text-violet-accent">
                          {initial}
                        </div>
                        <div className="min-w-0">
                          <div className="flex flex-wrap items-center gap-2">
                            <span className="truncate text-sm font-semibold text-ink">
                              {member.name}
                            </span>
                            {member.isSelf && (
                              <span className="rounded-full bg-canvas px-2 py-0.5 text-[10px] font-bold tracking-wide text-ink-soft uppercase">
                                You
                              </span>
                            )}
                          </div>
                          <p className="mt-0.5 text-xs text-ink-soft">
                            {ROLE_META[member.role].description}
                          </p>
                        </div>
                      </div>

                      <div className="flex flex-wrap items-center gap-2 pl-13.5 sm:shrink-0 sm:justify-end sm:pl-0">
                        <RoleBadge role={member.role} />

                        {roleTargets.length > 0 && (
                          <div className="relative flex items-center">
                            {isUpdatingRole && (
                              <Loader2
                                className="mr-1.5 h-3.5 w-3.5 animate-spin text-violet-accent"
                                aria-hidden="true"
                              />
                            )}
                            <select
                              aria-label={`Change role for ${member.name}`}
                              value={member.role}
                              disabled={isUpdatingRole}
                              onChange={(event) => {
                                const nextRole = event.target.value as MemberRole
                                if (nextRole !== member.role) {
                                  void handleRoleChange(member.userId, member.name, nextRole)
                                }
                              }}
                              className="rounded-xl border border-input-border bg-white px-2.5 py-1 text-xs font-semibold text-ink outline-none transition focus:border-violet-accent focus:ring-2 focus:ring-violet-accent/20 disabled:opacity-55"
                            >
                              {roleTargets.map((roleOption) => (
                                <option key={roleOption} value={roleOption}>
                                  {ROLE_META[roleOption].label}
                                </option>
                              ))}
                            </select>
                          </div>
                        )}

                        {removable && (
                          <button
                            type="button"
                            onClick={() =>
                              setMemberToRemove({ userId: member.userId, name: member.name })
                            }
                            aria-label={`Remove ${member.name}`}
                            title={`Remove ${member.name}`}
                            className="inline-flex h-8 w-8 items-center justify-center rounded-xl text-ink-soft transition hover:bg-red-50 hover:text-negative"
                          >
                            <UserMinus className="h-4 w-4" aria-hidden="true" />
                          </button>
                        )}
                      </div>
                    </li>
                  )
                })}
              </ul>
            )}
          </div>

          {/* Pending invites (owners & admins) */}
          {canManage && (
            <div className="card-surface overflow-hidden">
              <div className="flex items-center justify-between border-b border-outline px-5 py-4 sm:px-6">
                <h2 className="text-sm font-semibold text-ink">
                  Pending invites · {pendingInvites.length}
                </h2>
                <Clock className="h-4 w-4 text-ink-soft" aria-hidden="true" />
              </div>

              {invitesQuery.isLoading ? (
                <div className="flex items-center gap-3 p-6 text-sm text-ink-soft">
                  <Loader2 className="h-4 w-4 animate-spin text-violet-accent" />
                  <span>Loading pending invites…</span>
                </div>
              ) : invitesQuery.error ? (
                <div className="flex items-start gap-2 p-5 text-sm text-negative sm:px-6">
                  <AlertCircle className="mt-0.5 h-4 w-4 shrink-0" />
                  <span>Could not load pending invites: {invitesQuery.error.message}</span>
                </div>
              ) : pendingInvites.length === 0 ? (
                <p className="px-5 py-5 text-sm text-ink-soft sm:px-6">
                  No pending invites right now.
                </p>
              ) : (
                <ul className="divide-y divide-outline">
                  {pendingInvites.map((invite) => {
                    const isCancelling = cancellingId === invite.id
                    const expiry = formatExpiry(invite.expires_at)
                    const isCopied = copiedKey === invite.id

                    return (
                      <li
                        key={invite.id}
                        className="flex flex-col gap-3 px-5 py-4 sm:flex-row sm:items-center sm:justify-between sm:px-6"
                      >
                        <div className="min-w-0">
                          <p className="truncate text-sm font-semibold text-ink">
                            {invite.invite_email}
                          </p>
                          <div className="mt-1 flex flex-wrap items-center gap-2 text-xs text-ink-soft">
                            <RoleBadge role={invite.invited_role} />
                            {expiry && <span>{expiry}</span>}
                          </div>
                        </div>
                        <div className="flex items-center gap-2 sm:shrink-0">
                          <button
                            type="button"
                            onClick={() => void handleCopyInvite(invite.invite_email, invite.id)}
                            className="inline-flex items-center gap-1.5 rounded-full border border-outline bg-white px-3 py-1.5 text-xs font-semibold text-ink-soft transition hover:bg-canvas hover:text-ink"
                          >
                            {isCopied ? (
                              <>
                                <Check className="h-3.5 w-3.5 text-positive" aria-hidden="true" />
                                <span className="text-positive">Copied</span>
                              </>
                            ) : (
                              <>
                                <Copy className="h-3.5 w-3.5" aria-hidden="true" />
                                <span>Copy link</span>
                              </>
                            )}
                          </button>
                          <button
                            type="button"
                            disabled={isCancelling}
                            onClick={() => void handleCancelInvite(invite)}
                            className="inline-flex items-center gap-1 rounded-full px-3 py-1.5 text-xs font-semibold text-negative transition hover:bg-red-50 disabled:opacity-50"
                          >
                            {isCancelling && (
                              <Loader2 className="h-3 w-3 animate-spin" aria-hidden="true" />
                            )}
                            <span>Cancel</span>
                          </button>
                        </div>
                      </li>
                    )
                  })}
                </ul>
              )}
            </div>
          )}
        </div>

        {/* Invite member form (owners & admins) */}
        {canManage && (
          <div className="lg:col-span-5">
            <form onSubmit={(event) => void handleInviteSubmit(event)} className="card-surface p-5 sm:p-6">
              <div className="flex items-center gap-2.5">
                <div className="flex h-9 w-9 shrink-0 items-center justify-center rounded-xl bg-violet-50 text-violet-accent">
                  <UserPlus className="h-4.5 w-4.5" aria-hidden="true" />
                </div>
                <div>
                  <h2 className="text-base font-semibold text-ink">Invite member</h2>
                  <p className="text-xs text-ink-soft">Invites stay open for 7 days.</p>
                </div>
              </div>

              <div className="mt-5 space-y-4">
                <div>
                  <label
                    htmlFor={emailInputId}
                    className="mb-1.5 block text-xs font-bold tracking-[0.06em] text-ink-soft uppercase"
                  >
                    Email address
                  </label>
                  <div className="input-surface flex items-center gap-2.5 px-3.5 py-2.5">
                    <Mail className="h-4 w-4 shrink-0 text-ink-soft" aria-hidden="true" />
                    <input
                      id={emailInputId}
                      type="email"
                      required
                      autoComplete="email"
                      value={inviteEmail}
                      onChange={(event) => {
                        setInviteEmail(event.target.value)
                        if (notice?.tone === 'error') setNotice(null)
                      }}
                      placeholder="name@example.com"
                      className="w-full min-w-0 bg-transparent text-sm text-ink outline-none placeholder:text-[#8f8db4]"
                    />
                  </div>
                </div>

                <div>
                  <p className="mb-1.5 text-xs font-bold tracking-[0.06em] text-ink-soft uppercase">
                    Role
                  </p>
                  <div className="flex flex-wrap gap-2" role="radiogroup" aria-label="Invite role">
                    {INVITE_ROLES.map((roleOption) => {
                      const active = inviteRole === roleOption
                      return (
                        <button
                          key={roleOption}
                          type="button"
                          role="radio"
                          aria-checked={active}
                          onClick={() => setInviteRole(roleOption)}
                          className={`inline-flex items-center gap-1.5 rounded-full px-3.5 py-1.5 text-xs font-semibold transition ${
                            active
                              ? 'bg-violet-accent text-white shadow-xs'
                              : 'border border-outline bg-canvas/70 text-ink-soft hover:bg-canvas hover:text-ink'
                          }`}
                        >
                          <RoleIcon role={roleOption} />
                          <span>{ROLE_META[roleOption].label}</span>
                        </button>
                      )
                    })}
                  </div>
                  <p className="mt-2 text-xs text-ink-soft">{ROLE_META[inviteRole].description}.</p>
                </div>

                <button
                  type="submit"
                  disabled={inviting}
                  className="btn-gradient flex w-full items-center justify-center gap-2 rounded-2xl px-4 py-3 text-sm font-semibold"
                >
                  {inviting ? (
                    <>
                      <Loader2 className="h-4 w-4 animate-spin" aria-hidden="true" />
                      <span>Sending invite…</span>
                    </>
                  ) : (
                    <>
                      <Send className="h-4 w-4" aria-hidden="true" />
                      <span>Invite member</span>
                    </>
                  )}
                </button>
              </div>
            </form>
          </div>
        )}
      </div>

      {/* Privacy note + Leave action */}
      <div className="flex flex-col items-start justify-between gap-3 border-t border-outline pt-5 sm:flex-row sm:items-center">
        <p className="text-xs text-ink-soft">
          Personal accounts stay private: only accounts in this Family workspace are shared.
        </p>
        <div className="flex flex-col items-start gap-1 sm:items-end">
          <button
            type="button"
            disabled={isSoleOwner}
            onClick={() => setLeaveConfirmOpen(true)}
            className="inline-flex items-center gap-1.5 rounded-full px-3.5 py-1.5 text-xs font-semibold text-negative transition hover:bg-red-50 disabled:cursor-not-allowed disabled:opacity-50"
          >
            <LogOut className="h-3.5 w-3.5" aria-hidden="true" />
            <span>Leave this workspace</span>
          </button>
          {isSoleOwner && (
            <span className="text-[11px] text-ink-soft">
              Make another member an owner before leaving.
            </span>
          )}
        </div>
      </div>

      <ConfirmDialog
        open={memberToRemove !== null}
        title="Remove member?"
        description={`Remove ${memberToRemove?.name ?? 'this member'} from ${workspaceName}? Their Personal workspace stays theirs. Shared family data remains in this Family workspace.`}
        confirmLabel="Remove member"
        busy={removing}
        onConfirm={() => void handleConfirmRemove()}
        onCancel={() => setMemberToRemove(null)}
      />

      <ConfirmDialog
        open={leaveConfirmOpen}
        title="Leave this workspace?"
        description={`You will no longer see ${workspaceName}. What you added stays there for the others. Your Personal workspace stays yours, and you will need a new invite to come back.`}
        confirmLabel="Leave workspace"
        cancelLabel="Stay"
        busy={leaving}
        onConfirm={() => void handleConfirmLeave()}
        onCancel={() => setLeaveConfirmOpen(false)}
      />
    </section>
  )
}
