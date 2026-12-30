import { useQuery, useQueryClient } from '@tanstack/react-query'
import { AlertCircle, Check, KeyRound, Loader2, Mail, Users, X } from 'lucide-react'
import { useState, type FormEvent } from 'react'
import { useAuth } from '../contexts/AuthContext'
import { useWorkspace } from '../contexts/WorkspaceContext'
import type { Database } from '../lib/database.types'
import { supabase } from '../lib/supabase'

type IncomingInviteRow =
  Database['public']['Functions']['my_household_invites']['Returns'][number]

function roleDescription(role: string): string {
  switch (role) {
    case 'admin':
      return 'As an admin: add and edit entries, and manage members.'
    case 'viewer':
      return 'As a viewer: look, without changing anything.'
    default:
      return 'As a member: add and edit entries.'
  }
}

export function IncomingInvitesCard() {
  const { user } = useAuth()
  const { refreshWorkspaces } = useWorkspace()
  const queryClient = useQueryClient()

  const [busyId, setBusyId] = useState<string | null>(null)
  const [notice, setNotice] = useState<{ tone: 'success' | 'error'; text: string } | null>(null)
  const [legacyToken, setLegacyToken] = useState('')
  const [showLegacy, setShowLegacy] = useState(false)
  const [acceptingToken, setAcceptingToken] = useState(false)

  const invitesQuery = useQuery<IncomingInviteRow[]>({
    queryKey: ['my-household-invites', user?.id ?? ''],
    enabled: Boolean(supabase && user?.id),
    queryFn: async () => {
      if (!supabase) return []
      const { data, error } = await supabase.rpc('my_household_invites', {})
      if (error) throw error
      return data ?? []
    },
  })

  const handleAnswer = async (invite: IncomingInviteRow, join: boolean) => {
    if (!supabase || busyId) return
    setBusyId(invite.id)
    setNotice(null)
    try {
      const { data: householdId, error } = await supabase.rpc('answer_household_invite', {
        p_invite_id: invite.id,
        p_join: join,
      })
      if (error) {
        setNotice({ tone: 'error', text: error.message })
        return
      }
      await queryClient.invalidateQueries({ queryKey: ['my-household-invites', user?.id ?? ''] })
      if (join && householdId) {
        await refreshWorkspaces(householdId)
        setNotice({ tone: 'success', text: `Joined "${invite.household_name}".` })
      } else {
        setNotice({ tone: 'success', text: `Declined invite to "${invite.household_name}".` })
      }
    } catch (err) {
      setNotice({
        tone: 'error',
        text: err instanceof Error ? err.message : 'Could not update invite.',
      })
    } finally {
      setBusyId(null)
    }
  }

  const handleAcceptLegacyToken = async (e: FormEvent<HTMLFormElement>) => {
    e.preventDefault()
    if (!supabase || acceptingToken) return
    const token = legacyToken.trim()
    if (token.length < 32) {
      setNotice({ tone: 'error', text: 'Enter the full invitation code (at least 32 characters).' })
      return
    }
    setAcceptingToken(true)
    setNotice(null)
    try {
      const { data: householdId, error } = await supabase.rpc('accept_household_invite', {
        p_token: token,
      })
      if (error || !householdId) {
        setNotice({
          tone: 'error',
          text: error?.message ?? 'Could not accept invitation code.',
        })
        return
      }
      setLegacyToken('')
      setShowLegacy(false)
      await refreshWorkspaces(householdId)
      setNotice({ tone: 'success', text: 'Joined the Family workspace.' })
    } catch (err) {
      setNotice({
        tone: 'error',
        text: err instanceof Error ? err.message : 'Could not accept invitation code.',
      })
    } finally {
      setAcceptingToken(false)
    }
  }

  const invites = invitesQuery.data ?? []

  return (
    <article className="card-surface p-6">
      <div className="flex flex-wrap items-start justify-between gap-3">
        <div className="flex items-start gap-3">
          <div className="flex h-10 w-10 shrink-0 items-center justify-center rounded-2xl bg-violet-50 text-violet-accent ring-1 ring-violet-200/80">
            <Mail className="h-5 w-5" />
          </div>
          <div>
            <p className="text-[11px] font-extrabold tracking-[0.08em] text-ink-soft uppercase">
              Invitations
            </p>
            <h2 className="mt-0.5 text-lg font-semibold text-ink">Incoming family invites</h2>
            <p className="mt-0.5 text-xs text-ink-soft">
              Invites sent to your confirmed email address appear here automatically.
            </p>
          </div>
        </div>
        <button
          type="button"
          onClick={() => {
            setShowLegacy((v) => !v)
            setNotice(null)
          }}
          className="inline-flex shrink-0 items-center gap-1.5 rounded-full border border-outline bg-white px-3 py-1.5 text-xs font-semibold text-ink-soft transition hover:border-violet-300 hover:text-ink"
        >
          <KeyRound className="h-3.5 w-3.5" />
          <span>{showLegacy ? 'Hide code box' : 'Have a code?'}</span>
        </button>
      </div>

      {notice && (
        <div
          role={notice.tone === 'error' ? 'alert' : 'status'}
          className={`mt-4 flex items-center gap-2 rounded-2xl border px-3.5 py-2.5 text-xs font-medium ${
            notice.tone === 'error'
              ? 'border-red-200 bg-red-50 text-negative'
              : 'border-emerald-200 bg-emerald-50 text-positive'
          }`}
        >
          {notice.tone === 'error' ? (
            <AlertCircle className="h-4 w-4 shrink-0" />
          ) : (
            <Check className="h-4 w-4 shrink-0" />
          )}
          <span>{notice.text}</span>
        </div>
      )}

      {invitesQuery.isLoading ? (
        <div className="mt-4 flex items-center gap-2 text-xs text-ink-soft">
          <Loader2 className="h-4 w-4 animate-spin text-violet-accent" />
          <span>Checking invites…</span>
        </div>
      ) : invites.length === 0 ? (
        <p className="mt-4 rounded-2xl border border-dashed border-outline px-4 py-3 text-xs text-ink-soft">
          No pending family invitations for your account right now.
        </p>
      ) : (
        <ul className="mt-4 space-y-2.5">
          {invites.map((invite) => {
            const inviter = (invite.invited_by_name ?? '').trim()
            const title = inviter
              ? `${inviter} invited you to ${invite.household_name}`
              : `You are invited to ${invite.household_name}`
            const busy = busyId === invite.id
            return (
              <li
                key={invite.id}
                className="flex flex-wrap items-center justify-between gap-3 rounded-2xl border border-violet-200/80 bg-violet-50/40 p-4"
              >
                <div className="flex min-w-0 items-start gap-3">
                  <Users className="mt-0.5 h-4 w-4 shrink-0 text-violet-accent" />
                  <div className="min-w-0">
                    <p className="text-sm font-semibold text-ink">{title}</p>
                    <p className="mt-0.5 text-xs text-ink-soft">
                      {roleDescription(invite.invited_role)}
                    </p>
                  </div>
                </div>
                <div className="flex shrink-0 items-center gap-2">
                  <button
                    type="button"
                    disabled={busy}
                    onClick={() => void handleAnswer(invite, true)}
                    className="btn-gradient inline-flex items-center gap-1 rounded-full px-3.5 py-1.5 text-xs font-semibold disabled:opacity-60"
                  >
                    {busy ? (
                      <Loader2 className="h-3.5 w-3.5 animate-spin" />
                    ) : (
                      <Check className="h-3.5 w-3.5" />
                    )}
                    <span>Join</span>
                  </button>
                  <button
                    type="button"
                    disabled={busy}
                    onClick={() => void handleAnswer(invite, false)}
                    className="inline-flex items-center gap-1 rounded-full border border-outline bg-white px-3 py-1.5 text-xs font-semibold text-ink-soft hover:bg-canvas disabled:opacity-60"
                  >
                    <X className="h-3.5 w-3.5" />
                    <span>Decline</span>
                  </button>
                </div>
              </li>
            )
          })}
        </ul>
      )}

      {showLegacy && (
        <form
          onSubmit={(e) => void handleAcceptLegacyToken(e)}
          className="mt-4 space-y-2.5 rounded-2xl border border-outline bg-canvas/60 p-4"
        >
          <p className="text-xs font-semibold text-ink">Join with legacy invite code</p>
          <div className="flex flex-col gap-2 sm:flex-row">
            <input
              type="text"
              value={legacyToken}
              onChange={(e) => setLegacyToken(e.target.value)}
              placeholder="Paste invitation code (32+ characters)"
              className="input-surface text-xs"
              disabled={acceptingToken}
            />
            <button
              type="submit"
              disabled={acceptingToken}
              className="btn-gradient inline-flex shrink-0 items-center justify-center gap-1.5 rounded-full px-4 py-2 text-xs font-semibold disabled:opacity-60"
            >
              {acceptingToken && <Loader2 className="h-3.5 w-3.5 animate-spin" />}
              <span>Accept code</span>
            </button>
          </div>
        </form>
      )}
    </article>
  )
}
