import { useQuery, useQueryClient } from '@tanstack/react-query'
import {
  AlertCircle,
  ArrowRight,
  Check,
  CheckCircle2,
  Crown,
  Download,
  Eye,
  KeyRound,
  Loader2,
  Lock,
  LogOut,
  Pencil,
  Plus,
  ShieldCheck,
  UserRound,
  Users,
  X,
} from 'lucide-react'
import { useEffect, useId, useMemo, useState, type FormEvent } from 'react'
import { Link } from 'react-router-dom'
import { triggerAppLockNow } from '../components/AppLockGate'
import { CategoriesSection } from '../components/CategoriesSection'
import { IncomingInvitesCard } from '../components/IncomingInvitesCard'
import { useAuth } from '../contexts/AuthContext'
import { useWorkspace } from '../contexts/WorkspaceContext'
import {
  LOCK_TIMEOUT_OPTIONS,
  createAppLockSettings,
  disableAppLock,
  isValidPin,
  isWeakPin,
  loadAppLockSettings,
  lockTimeoutLabel,
  saveAppLockSettings,
  type AppLockSettings,
} from '../lib/appLock'
import { downloadTransactionsCsv } from '../lib/csvExport'
import type { MemberRole, WorkspaceType } from '../lib/database.types'
import { todayIstIso } from '../lib/dateUtils'
import { currencyLabel } from '../lib/moneyFormat'
import { supabase } from '../lib/supabase'
import { useWorkspaceAccounts, useWorkspaceTransactions } from '../lib/workspaceData'

const COMMON_CURRENCIES = [
  'INR',
  'USD',
  'EUR',
  'GBP',
  'JPY',
  'CNY',
  'AED',
  'CAD',
  'AUD',
  'SGD',
  'CHF',
]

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

interface Notice {
  tone: 'success' | 'error'
  text: string
  showMembersLink?: boolean
}

function WorkspaceTypeBadge({ type }: { type: WorkspaceType }) {
  const isPersonal = type === 'personal'
  return (
    <span
      className={`inline-flex shrink-0 items-center gap-1 rounded-full px-2.5 py-0.5 text-[11px] font-semibold whitespace-nowrap ${
        isPersonal
          ? 'bg-sky-50 text-sky-text ring-1 ring-sky-200/80'
          : 'bg-violet-50 text-violet-accent ring-1 ring-violet-200/80'
      }`}
    >
      {isPersonal ? (
        <UserRound className="h-3 w-3 shrink-0" aria-hidden="true" />
      ) : (
        <Users className="h-3 w-3 shrink-0" aria-hidden="true" />
      )}
      {isPersonal ? 'Personal' : 'Family'}
    </span>
  )
}

function RoleBadge({ role }: { role: MemberRole }) {
  const meta = ROLE_META[role] ?? ROLE_META.member
  const iconClass = 'h-3 w-3 shrink-0'
  return (
    <span
      className={`inline-flex shrink-0 items-center gap-1 rounded-full px-2.5 py-0.5 text-[11px] font-semibold whitespace-nowrap ${meta.badgeClass}`}
    >
      {role === 'owner' ? (
        <Crown className={iconClass} aria-hidden="true" />
      ) : role === 'admin' ? (
        <ShieldCheck className={iconClass} aria-hidden="true" />
      ) : role === 'viewer' ? (
        <Eye className={iconClass} aria-hidden="true" />
      ) : (
        <UserRound className={iconClass} aria-hidden="true" />
      )}
      {meta.label}
    </span>
  )
}

function getInitials(displayName: string | null, email: string | undefined): string {
  const source = displayName?.trim() || email?.split('@')[0]?.trim() || ''
  if (!source) return '?'
  const parts = source.split(/[\s._-]+/).filter(Boolean)
  if (parts.length >= 2) {
    return `${parts[0][0]}${parts[1][0]}`.toUpperCase()
  }
  return source.slice(0, 2).toUpperCase()
}

function readMetadataDisplayName(metadata: unknown): string | null {
  if (!metadata || typeof metadata !== 'object') return null
  const record = metadata as Record<string, unknown>
  const candidates = [record.display_name, record.full_name, record.name]
  for (const value of candidates) {
    if (typeof value === 'string' && value.trim()) {
      return value.trim()
    }
  }
  return null
}

function validateWorkspaceName(raw: string): string | null {
  const trimmed = raw.trim()
  if (trimmed.length < 2) {
    return 'Workspace name must be at least 2 characters.'
  }
  if (trimmed.length > 80) {
    return 'Workspace name must be 80 characters or fewer.'
  }
  return null
}

export function SettingsPage() {
  const { user, signOut } = useAuth()
  const queryClient = useQueryClient()
  const {
    workspaces,
    activeWorkspace,
    memberRole,
    loading: workspaceLoading,
    switchWorkspace,
    refreshWorkspaces,
  } = useWorkspace()

  const workspaceId = activeWorkspace?.id
  const { data: workspaceAccounts = [] } = useWorkspaceAccounts(workspaceId)
  const { data: txData } = useWorkspaceTransactions(workspaceId)

  const renameInputId = useId()
  const familyNameInputId = useId()
  const familyCurrencySelectId = useId()
  const displayNameInputId = useId()
  const currentPasswordId = useId()
  const newPasswordId = useId()
  const repeatPasswordId = useId()

  const [notice, setNotice] = useState<Notice | null>(null)
  const [signingOut, setSigningOut] = useState(false)

  // Edit profile display_name state
  const [editingProfileName, setEditingProfileName] = useState(false)
  const [profileNameDraft, setProfileNameDraft] = useState('')
  const [savingProfileName, setSavingProfileName] = useState(false)
  const [profileNameError, setProfileNameError] = useState<string | null>(null)

  // Change password state (matches Flutter password_dialogs.dart: min 8 chars + re-auth)
  const [passwordOpen, setPasswordOpen] = useState(false)
  const [currentPassword, setCurrentPassword] = useState('')
  const [newPassword, setNewPassword] = useState('')
  const [repeatPassword, setRepeatPassword] = useState('')
  const [savingPassword, setSavingPassword] = useState(false)
  const [passwordError, setPasswordError] = useState<string | null>(null)

  // Web App Lock (PIN-only) state
  const [lockSettings, setLockSettings] = useState<AppLockSettings | null>(() =>
    user?.id ? loadAppLockSettings(user.id) : null,
  )
  const [pinFormOpen, setPinFormOpen] = useState(false)
  const [pinDraft, setPinDraft] = useState('')
  const [pinRepeat, setPinRepeat] = useState('')
  const [pinTimeout, setPinTimeout] = useState<number>(5)
  const [pinError, setPinError] = useState<string | null>(null)
  const [savingPin, setSavingPin] = useState(false)

  // Rename active workspace state
  const [editingName, setEditingName] = useState(false)
  const [nameDraft, setNameDraft] = useState('')
  const [renameError, setRenameError] = useState<string | null>(null)
  const [savingName, setSavingName] = useState(false)

  // Create Family workspace state
  const [createOpen, setCreateOpen] = useState(false)
  const [familyName, setFamilyName] = useState('')
  const [familyCurrency, setFamilyCurrency] = useState(activeWorkspace?.base_currency ?? 'INR')
  const [createError, setCreateError] = useState<string | null>(null)
  const [creatingFamily, setCreatingFamily] = useState(false)

  const profileQuery = useQuery<string | null>({
    queryKey: ['profile-display-name', user?.id ?? ''],
    enabled: Boolean(supabase && user?.id),
    staleTime: 5 * 60_000,
    queryFn: async () => {
      if (!supabase || !user) return null
      const { data, error } = await supabase
        .from('profiles')
        .select('display_name')
        .eq('id', user.id)
        .maybeSingle()
      if (error) throw error
      const trimmed = data?.display_name?.trim()
      return trimmed ? trimmed : null
    },
  })

  const displayName =
    profileQuery.data ?? readMetadataDisplayName(user?.user_metadata) ?? null
  const initials = getInitials(displayName, user?.email)

  const canRenameWorkspace =
    Boolean(supabase) &&
    Boolean(activeWorkspace) &&
    (memberRole === 'owner' || memberRole === 'admin')

  const familyWorkspaces = useMemo(
    () => workspaces.filter((workspace) => workspace.workspace_type === 'family'),
    [workspaces],
  )

  const currencyOptions = useMemo(() => {
    const base = activeWorkspace?.base_currency?.toUpperCase() ?? 'INR'
    return COMMON_CURRENCIES.includes(base) ? COMMON_CURRENCIES : [base, ...COMMON_CURRENCIES]
  }, [activeWorkspace?.base_currency])

  useEffect(() => {
    setEditingName(false)
    setNameDraft(activeWorkspace?.name ?? '')
    setRenameError(null)
  }, [activeWorkspace?.id, activeWorkspace?.name])

  useEffect(() => {
    if (!createOpen) {
      setFamilyCurrency(activeWorkspace?.base_currency ?? 'INR')
    }
  }, [activeWorkspace?.base_currency, createOpen])

  const handleSignOut = async () => {
    if (signingOut) return
    setSigningOut(true)
    setNotice(null)
    try {
      await signOut()
    } catch (err) {
      setNotice({
        tone: 'error',
        text: err instanceof Error ? err.message : 'Could not sign out. Please try again.',
      })
      setSigningOut(false)
    }
  }

  const handleStartRename = () => {
    if (!activeWorkspace) return
    setNameDraft(activeWorkspace.name)
    setRenameError(null)
    setNotice(null)
    setEditingName(true)
  }

  const handleCancelRename = () => {
    setEditingName(false)
    setNameDraft(activeWorkspace?.name ?? '')
    setRenameError(null)
  }

  const handleSaveRename = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault()
    if (!supabase || !activeWorkspace || !canRenameWorkspace || savingName) return

    const trimmed = nameDraft.trim()
    const problem = validateWorkspaceName(trimmed)
    if (problem) {
      setRenameError(problem)
      return
    }
    if (trimmed === activeWorkspace.name) {
      setEditingName(false)
      setRenameError(null)
      return
    }

    setSavingName(true)
    setRenameError(null)
    setNotice(null)

    const { error } = await supabase
      .from('households')
      .update({
        name: trimmed,
        base_currency: activeWorkspace.base_currency,
        updated_at: new Date().toISOString(),
      })
      .eq('id', activeWorkspace.id)

    if (error) {
      setRenameError(error.message)
      setSavingName(false)
      return
    }

    await refreshWorkspaces(activeWorkspace.id)
    setSavingName(false)
    setEditingName(false)
    setNotice({
      tone: 'success',
      text: `Workspace renamed to "${trimmed}".`,
    })
  }

  const handleToggleCreateForm = () => {
    setCreateOpen((prev) => {
      const next = !prev
      if (next) {
        setFamilyName('')
        setFamilyCurrency(activeWorkspace?.base_currency ?? 'INR')
        setCreateError(null)
      }
      return next
    })
  }

  const handleCreateFamily = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault()
    if (!supabase || creatingFamily) return

    const trimmed = familyName.trim()
    const problem = validateWorkspaceName(trimmed)
    if (problem) {
      setCreateError(problem)
      return
    }

    setCreatingFamily(true)
    setCreateError(null)
    setNotice(null)

    const { data: newWorkspaceId, error } = await supabase.rpc('create_household', {
      p_name: trimmed,
      p_base_currency: familyCurrency.toUpperCase(),
    })

    if (error || !newWorkspaceId) {
      setCreateError(error?.message ?? 'Could not create the Family workspace. Please try again.')
      setCreatingFamily(false)
      return
    }

    await refreshWorkspaces(newWorkspaceId)
    setCreatingFamily(false)
    setCreateOpen(false)
    setFamilyName('')
    setNotice({
      tone: 'success',
      text: `Created "${trimmed}" and switched to it.`,
      showMembersLink: true,
    })
  }

  useEffect(() => {
    setLockSettings(user?.id ? loadAppLockSettings(user.id) : null)
  }, [user?.id])

  const handleSaveProfileName = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault()
    if (!supabase || !user || savingProfileName) return
    const trimmed = profileNameDraft.trim()
    if (!trimmed) {
      setProfileNameError('Enter a display name.')
      return
    }
    if (trimmed.length > 80) {
      setProfileNameError('Display name must be 80 characters or fewer.')
      return
    }
    setSavingProfileName(true)
    setProfileNameError(null)
    setNotice(null)
    try {
      const { error } = await supabase
        .from('profiles')
        .update({ display_name: trimmed, updated_at: new Date().toISOString() })
        .eq('id', user.id)
      if (error) {
        setProfileNameError(error.message)
        return
      }
      await Promise.all([
        queryClient.invalidateQueries({ queryKey: ['profile-display-name', user.id] }),
        queryClient.invalidateQueries({ queryKey: ['member-names'] }),
      ])
      setEditingProfileName(false)
      setNotice({ tone: 'success', text: `Display name updated to "${trimmed}".` })
    } catch (err) {
      setProfileNameError(err instanceof Error ? err.message : 'Could not update display name.')
    } finally {
      setSavingProfileName(false)
    }
  }

  const handleChangePassword = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault()
    if (!supabase || !user?.email || savingPassword) return
    if (!currentPassword) {
      setPasswordError('Enter your current password.')
      return
    }
    if (newPassword.length < 8) {
      setPasswordError('Use at least 8 characters.')
      return
    }
    if (newPassword !== repeatPassword) {
      setPasswordError('The two passwords are not the same.')
      return
    }
    setSavingPassword(true)
    setPasswordError(null)
    setNotice(null)
    try {
      const { error: authErr } = await supabase.auth.signInWithPassword({
        email: user.email,
        password: currentPassword,
      })
      if (authErr) {
        setPasswordError('Your current password is not right.')
        return
      }
      const { error: updateErr } = await supabase.auth.updateUser({
        password: newPassword,
      })
      if (updateErr) {
        setPasswordError(updateErr.message)
        return
      }
      setCurrentPassword('')
      setNewPassword('')
      setRepeatPassword('')
      setPasswordOpen(false)
      setNotice({ tone: 'success', text: 'Password changed.' })
    } catch (err) {
      setPasswordError(err instanceof Error ? err.message : 'Could not change password.')
    } finally {
      setSavingPassword(false)
    }
  }

  const handleSavePin = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault()
    if (!user || savingPin) return
    if (!isValidPin(pinDraft)) {
      setPinError('PIN must be 4 to 6 digits.')
      return
    }
    if (isWeakPin(pinDraft)) {
      setPinError('Choose a less obvious PIN (avoid repeated digits or runs like 1234).')
      return
    }
    if (pinDraft !== pinRepeat) {
      setPinError('The two PINs do not match.')
      return
    }
    setSavingPin(true)
    setPinError(null)
    setNotice(null)
    try {
      const next = await createAppLockSettings(pinDraft, pinTimeout)
      saveAppLockSettings(user.id, next)
      setLockSettings(next)
      setPinDraft('')
      setPinRepeat('')
      setPinFormOpen(false)
      setNotice({ tone: 'success', text: 'App lock PIN saved on this browser.' })
    } catch (err) {
      setPinError(err instanceof Error ? err.message : 'Could not save PIN.')
    } finally {
      setSavingPin(false)
    }
  }

  const handlePinTimeoutChange = (minutes: number) => {
    if (!user || !lockSettings) return
    const next: AppLockSettings = { ...lockSettings, timeoutMinutes: minutes }
    saveAppLockSettings(user.id, next)
    setLockSettings(next)
    setNotice({ tone: 'success', text: `App lock timeout set: ${lockTimeoutLabel(minutes)}.` })
  }

  const handleDisablePin = () => {
    if (!user) return
    disableAppLock(user.id)
    setLockSettings(null)
    setPinFormOpen(false)
    setNotice({ tone: 'success', text: 'App lock turned off for this browser.' })
  }

  const handleExportCsv = () => {
    if (!activeWorkspace || !txData) return
    const count = downloadTransactionsCsv({
      workspaceName: activeWorkspace.name,
      dateLabel: todayIstIso(),
      transactions: txData.transactions,
      reversedIds: txData.reversedIds,
      accounts: workspaceAccounts,
    })
    setNotice({
      tone: 'success',
      text: `Exported ${count} ${count === 1 ? 'transaction' : 'transactions'} to CSV.`,
    })
  }

  return (
    <section className="space-y-6">
      <div>
        <p className="text-xs font-extrabold tracking-[0.08em] text-violet-accent">WORKSPACE</p>
        <h1 className="mt-1 text-3xl font-normal tracking-tight text-ink">Settings</h1>
        <p className="mt-1 text-sm text-ink-soft">
          Manage your account profile, active workspace, and shared Family workspaces.
        </p>
      </div>

      {notice && (
        <div
          role={notice.tone === 'error' ? 'alert' : 'status'}
          className={`flex flex-wrap items-center justify-between gap-3 rounded-2xl border px-4 py-3 text-sm ${
            notice.tone === 'error'
              ? 'border-red-200 bg-red-50/90 text-negative'
              : 'border-emerald-200 bg-emerald-50/90 text-emerald-900'
          }`}
        >
          <span className="flex items-center gap-2">
            {notice.tone === 'error' ? (
              <AlertCircle className="h-4 w-4 shrink-0" aria-hidden="true" />
            ) : (
              <CheckCircle2 className="h-4 w-4 shrink-0 text-emerald-600" aria-hidden="true" />
            )}
            <span>{notice.text}</span>
          </span>
          <div className="flex items-center gap-3">
            {notice.showMembersLink && (
              <Link
                to="/members"
                className="inline-flex items-center gap-1 font-semibold text-emerald-900 underline decoration-emerald-400 underline-offset-2 transition hover:text-emerald-950"
              >
                Invite members
                <ArrowRight className="h-3.5 w-3.5" aria-hidden="true" />
              </Link>
            )}
            <button
              type="button"
              onClick={() => setNotice(null)}
              aria-label="Dismiss notification"
              className="rounded-full p-1 transition hover:bg-black/5"
            >
              <X className="h-4 w-4" aria-hidden="true" />
            </button>
          </div>
        </div>
      )}

      {/* Account profile card */}
      <article className="card-surface p-6">
        <div className="flex flex-wrap items-start justify-between gap-4">
          <div className="flex min-w-0 items-center gap-4">
            <div
              className="gradient-primary-deep flex h-12 w-12 shrink-0 items-center justify-center rounded-2xl text-sm font-bold text-white shadow-sm"
              aria-hidden="true"
            >
              {initials}
            </div>
            <div className="min-w-0">
              <p className="text-[11px] font-extrabold tracking-[0.08em] text-ink-soft uppercase">
                Account profile
              </p>
              <h2 className="mt-0.5 truncate text-lg font-semibold text-ink">
                {displayName ?? user?.email ?? 'Signed in'}
              </h2>
              {displayName && user?.email && (
                <p className="truncate text-sm text-ink-soft">{user.email}</p>
              )}
              {!displayName && !user?.email && (
                <p className="text-sm text-ink-soft">No email address available.</p>
              )}
            </div>
          </div>

          <button
            type="button"
            onClick={handleSignOut}
            disabled={signingOut || !supabase}
            className="inline-flex shrink-0 items-center gap-2 rounded-full border border-outline bg-white px-4 py-2 text-sm font-semibold text-ink-soft transition hover:border-red-200 hover:bg-red-50/70 hover:text-negative disabled:cursor-not-allowed disabled:opacity-50"
          >
            {signingOut ? (
              <Loader2 className="h-4 w-4 animate-spin" aria-hidden="true" />
            ) : (
              <LogOut className="h-4 w-4" aria-hidden="true" />
            )}
            <span>{signingOut ? 'Signing out…' : 'Sign out'}</span>
          </button>
        </div>

        <dl className="mt-5 grid gap-3 border-t border-outline pt-5 sm:grid-cols-2">
          <div className="rounded-2xl bg-canvas/60 px-4 py-3">
            <dt className="text-xs font-medium text-ink-soft">Signed-in email</dt>
            <dd className="mt-0.5 truncate text-sm font-semibold text-ink">
              {user?.email ?? 'Not available'}
            </dd>
          </div>
          <div className="rounded-2xl bg-canvas/60 px-4 py-3">
            <div className="flex items-center justify-between gap-2">
              <dt className="text-xs font-medium text-ink-soft">Display name</dt>
              {!editingProfileName && user && (
                <button
                  type="button"
                  onClick={() => {
                    setProfileNameDraft(displayName ?? '')
                    setProfileNameError(null)
                    setEditingProfileName(true)
                  }}
                  className="inline-flex items-center gap-1 text-[11px] font-semibold text-violet-accent hover:underline"
                >
                  <Pencil className="h-3 w-3" />
                  <span>Edit</span>
                </button>
              )}
            </div>
            {editingProfileName ? (
              <form onSubmit={(e) => void handleSaveProfileName(e)} className="mt-1.5 space-y-2">
                <label htmlFor={displayNameInputId} className="sr-only">
                  Display name
                </label>
                <div className="flex items-center gap-2">
                  <input
                    id={displayNameInputId}
                    type="text"
                    maxLength={80}
                    autoFocus
                    value={profileNameDraft}
                    onChange={(e) => {
                      setProfileNameDraft(e.target.value)
                      if (profileNameError) setProfileNameError(null)
                    }}
                    placeholder="Your name"
                    className="input-surface py-1.5 text-sm"
                    disabled={savingProfileName}
                  />
                  <button
                    type="submit"
                    disabled={savingProfileName}
                    className="btn-gradient inline-flex shrink-0 items-center gap-1 rounded-full px-3 py-1.5 text-xs font-semibold"
                  >
                    {savingProfileName && <Loader2 className="h-3 w-3 animate-spin" />}
                    <span>Save</span>
                  </button>
                  <button
                    type="button"
                    disabled={savingProfileName}
                    onClick={() => {
                      setEditingProfileName(false)
                      setProfileNameError(null)
                    }}
                    className="rounded-full border border-outline bg-white px-2.5 py-1.5 text-xs font-semibold text-ink-soft"
                  >
                    Cancel
                  </button>
                </div>
                {profileNameError && (
                  <p className="text-xs font-medium text-negative">{profileNameError}</p>
                )}
              </form>
            ) : (
              <dd className="mt-0.5 truncate text-sm font-semibold text-ink">
                {profileQuery.isLoading ? (
                  <span className="font-normal text-ink-soft">Loading…</span>
                ) : (
                  displayName ?? <span className="font-normal text-ink-soft">Not set</span>
                )}
              </dd>
            )}
          </div>
        </dl>
      </article>

      {/* Active workspace card */}
      <article className="card-surface p-6">
        <div className="flex flex-wrap items-start justify-between gap-4">
          <div className="min-w-0">
            <p className="text-[11px] font-extrabold tracking-[0.08em] text-ink-soft uppercase">
              Active workspace
            </p>
            {workspaceLoading && !activeWorkspace ? (
              <p className="mt-2 text-sm text-ink-soft">Loading workspace…</p>
            ) : activeWorkspace ? (
              <div className="mt-1 flex flex-wrap items-center gap-2.5">
                <h2 className="text-xl font-semibold tracking-tight text-ink">
                  {activeWorkspace.name}
                </h2>
                <WorkspaceTypeBadge type={activeWorkspace.workspace_type} />
              </div>
            ) : (
              <p className="mt-2 text-sm text-ink-soft">No active workspace selected.</p>
            )}
          </div>

          {activeWorkspace && canRenameWorkspace && !editingName && (
            <button
              type="button"
              onClick={handleStartRename}
              className="inline-flex shrink-0 items-center gap-1.5 rounded-full border border-outline bg-white px-3.5 py-1.5 text-sm font-semibold text-ink-soft transition hover:border-violet-300 hover:text-ink"
            >
              <Pencil className="h-3.5 w-3.5" aria-hidden="true" />
              <span>Edit name</span>
            </button>
          )}
        </div>

        {activeWorkspace && editingName && (
          <form
            onSubmit={handleSaveRename}
            className="mt-4 rounded-2xl border border-outline bg-canvas/55 p-4"
            noValidate
          >
            <label htmlFor={renameInputId} className="block text-xs font-semibold text-ink-soft">
              Workspace name
            </label>
            <div className="mt-2 flex flex-col gap-2.5 sm:flex-row sm:items-center">
              <input
                id={renameInputId}
                type="text"
                value={nameDraft}
                onChange={(event) => {
                  setNameDraft(event.target.value)
                  if (renameError) setRenameError(null)
                }}
                maxLength={80}
                autoFocus
                placeholder="e.g., Personal Workspace or Home"
                className="input-surface sm:max-w-sm"
                disabled={savingName}
              />
              <div className="flex items-center gap-2">
                <button
                  type="submit"
                  disabled={savingName}
                  className="btn-gradient inline-flex items-center gap-1.5 rounded-full px-4 py-2 text-sm font-semibold whitespace-nowrap"
                >
                  {savingName ? (
                    <Loader2 className="h-4 w-4 animate-spin" aria-hidden="true" />
                  ) : (
                    <Check className="h-4 w-4" aria-hidden="true" />
                  )}
                  <span>{savingName ? 'Saving…' : 'Save'}</span>
                </button>
                <button
                  type="button"
                  onClick={handleCancelRename}
                  disabled={savingName}
                  className="rounded-full border border-outline bg-white px-4 py-2 text-sm font-semibold text-ink-soft transition hover:bg-canvas hover:text-ink disabled:opacity-50"
                >
                  Cancel
                </button>
              </div>
            </div>
            {renameError ? (
              <p className="mt-2 flex items-center gap-1.5 text-xs font-medium text-negative">
                <AlertCircle className="h-3.5 w-3.5 shrink-0" aria-hidden="true" />
                <span>{renameError}</span>
              </p>
            ) : (
              <p className="mt-2 text-xs text-ink-soft">Must be between 2 and 80 characters.</p>
            )}
          </form>
        )}

        {activeWorkspace && (
          <>
            <dl className="mt-5 grid gap-3 border-t border-outline pt-5 sm:grid-cols-3">
              <div className="rounded-2xl bg-canvas/60 px-4 py-3">
                <dt className="text-xs font-medium text-ink-soft">Base currency</dt>
                <dd className="mt-1 text-sm font-semibold text-ink">
                  {currencyLabel(activeWorkspace.base_currency)}
                </dd>
              </div>
              <div className="rounded-2xl bg-canvas/60 px-4 py-3">
                <dt className="text-xs font-medium text-ink-soft">Your role</dt>
                <dd className="mt-1 flex items-center gap-2">
                  {memberRole ? (
                    <RoleBadge role={memberRole} />
                  ) : (
                    <span className="text-sm text-ink-soft">—</span>
                  )}
                </dd>
              </div>
              <div className="rounded-2xl bg-canvas/60 px-4 py-3">
                <dt className="text-xs font-medium text-ink-soft">Visibility</dt>
                <dd className="mt-1 text-sm font-semibold text-ink">
                  {activeWorkspace.workspace_type === 'personal'
                    ? 'Private to you'
                    : 'Shared with members'}
                </dd>
              </div>
            </dl>

            <div className="mt-4 flex flex-wrap items-center justify-between gap-2 text-xs text-ink-soft">
              <span>
                {canRenameWorkspace
                  ? 'Owners and admins can rename this workspace at any time.'
                  : 'Only workspace owners and admins can rename this workspace.'}
              </span>
              {activeWorkspace.workspace_type === 'family' && (
                <Link
                  to="/members"
                  className="inline-flex items-center gap-1 font-semibold text-violet-accent transition hover:underline"
                >
                  Manage members
                  <ArrowRight className="h-3.5 w-3.5" aria-hidden="true" />
                </Link>
              )}
            </div>
          </>
        )}
      </article>

      {/* Create Family workspace card */}
      <article className="card-surface p-6">
        <div className="flex flex-wrap items-start justify-between gap-4">
          <div className="flex min-w-0 items-start gap-3.5">
            <div
              className="flex h-11 w-11 shrink-0 items-center justify-center rounded-2xl bg-violet-50 text-violet-accent ring-1 ring-violet-200/80"
              aria-hidden="true"
            >
              <Users className="h-5 w-5" />
            </div>
            <div className="min-w-0">
              <p className="text-[11px] font-extrabold tracking-[0.08em] text-ink-soft uppercase">
                Sharing
              </p>
              <h2 className="mt-0.5 text-lg font-semibold text-ink">Family workspace</h2>
              <p className="mt-1 max-w-xl text-sm leading-relaxed text-ink-soft">
                Keep your Personal workspace private. Create a Family workspace to track shared
                accounts, budgets, and goals with partners or family members.
              </p>
            </div>
          </div>

          <button
            type="button"
            onClick={handleToggleCreateForm}
            disabled={!supabase || creatingFamily}
            className={
              createOpen
                ? 'inline-flex shrink-0 items-center gap-1.5 rounded-full border border-outline bg-white px-4 py-2 text-sm font-semibold text-ink-soft transition hover:bg-canvas hover:text-ink disabled:opacity-50'
                : 'btn-gradient inline-flex shrink-0 items-center gap-1.5 rounded-full px-4 py-2 text-sm font-semibold whitespace-nowrap'
            }
          >
            {createOpen ? (
              <>
                <X className="h-4 w-4" aria-hidden="true" />
                <span>Cancel</span>
              </>
            ) : (
              <>
                <Plus className="h-4 w-4" aria-hidden="true" />
                <span>Create Family Workspace</span>
              </>
            )}
          </button>
        </div>

        {createOpen && (
          <form
            onSubmit={handleCreateFamily}
            className="mt-5 space-y-4 rounded-2xl border border-outline bg-canvas/55 p-4"
            noValidate
          >
            <div className="grid gap-4 sm:grid-cols-[1fr_180px]">
              <div>
                <label
                  htmlFor={familyNameInputId}
                  className="block text-xs font-semibold text-ink-soft"
                >
                  Family workspace name
                </label>
                <input
                  id={familyNameInputId}
                  type="text"
                  value={familyName}
                  onChange={(event) => {
                    setFamilyName(event.target.value)
                    if (createError) setCreateError(null)
                  }}
                  maxLength={80}
                  autoFocus
                  placeholder="e.g., Home or Our Family"
                  className="input-surface mt-1.5"
                  disabled={creatingFamily}
                />
              </div>
              <div>
                <label
                  htmlFor={familyCurrencySelectId}
                  className="block text-xs font-semibold text-ink-soft"
                >
                  Base currency
                </label>
                <select
                  id={familyCurrencySelectId}
                  value={familyCurrency}
                  onChange={(event) => setFamilyCurrency(event.target.value)}
                  className="input-surface mt-1.5"
                  disabled={creatingFamily}
                >
                  {currencyOptions.map((code) => (
                    <option key={code} value={code}>
                      {currencyLabel(code)}
                    </option>
                  ))}
                </select>
              </div>
            </div>

            {createError && (
              <p className="flex items-center gap-1.5 text-xs font-medium text-negative">
                <AlertCircle className="h-3.5 w-3.5 shrink-0" aria-hidden="true" />
                <span>{createError}</span>
              </p>
            )}

            <div className="flex flex-wrap items-center justify-between gap-3">
              <p className="text-xs text-ink-soft">
                You will be the Owner and can invite members from the Members page right after.
              </p>
              <button
                type="submit"
                disabled={creatingFamily}
                className="btn-gradient inline-flex items-center gap-1.5 rounded-full px-4 py-2 text-sm font-semibold whitespace-nowrap"
              >
                {creatingFamily ? (
                  <Loader2 className="h-4 w-4 animate-spin" aria-hidden="true" />
                ) : (
                  <Plus className="h-4 w-4" aria-hidden="true" />
                )}
                <span>{creatingFamily ? 'Creating…' : 'Create & switch'}</span>
              </button>
            </div>
          </form>
        )}

        {familyWorkspaces.length > 0 && (
          <div className="mt-5 border-t border-outline pt-4">
            <p className="text-xs font-medium text-ink-soft">
              Your Family workspaces ({familyWorkspaces.length})
            </p>
            <div className="mt-2.5 flex flex-wrap gap-2">
              {familyWorkspaces.map((workspace) => {
                const isActive = workspace.id === activeWorkspace?.id
                return (
                  <button
                    key={workspace.id}
                    type="button"
                    onClick={() => switchWorkspace(workspace.id)}
                    className={`inline-flex items-center gap-2 rounded-full border px-3 py-1.5 text-xs font-semibold transition ${
                      isActive
                        ? 'border-violet-300 bg-violet-50 text-violet-accent'
                        : 'border-outline bg-white text-ink-soft hover:border-violet-200 hover:text-ink'
                    }`}
                  >
                    <span>{workspace.name}</span>
                    <span className="font-normal opacity-80">{workspace.base_currency}</span>
                    {isActive && <Check className="h-3.5 w-3.5" aria-hidden="true" />}
                  </button>
                )
              })}
            </div>
          </div>
        )}
      </article>

      {/* Incoming family invites & legacy invite code */}
      <IncomingInvitesCard />

      {/* Security: password change & web PIN app lock */}
      <article className="card-surface space-y-5 p-6">
        <div>
          <p className="text-[11px] font-extrabold tracking-[0.08em] text-ink-soft uppercase">
            Security
          </p>
          <h2 className="mt-0.5 text-lg font-semibold text-ink">Password &amp; app lock</h2>
          <p className="mt-0.5 text-xs text-ink-soft">
            Change your password or protect this browser with a 4–6 digit PIN.
          </p>
        </div>

        {/* Change password */}
        <div className="rounded-2xl border border-outline bg-canvas/50 p-4">
          <div className="flex flex-wrap items-center justify-between gap-3">
            <div className="flex items-center gap-2.5">
              <KeyRound className="h-4 w-4 text-violet-accent" />
              <div>
                <p className="text-sm font-semibold text-ink">Account password</p>
                <p className="text-xs text-ink-soft">Requires your current password to verify.</p>
              </div>
            </div>
            <button
              type="button"
              onClick={() => {
                setPasswordOpen((v) => !v)
                setPasswordError(null)
              }}
              className="rounded-full border border-outline bg-white px-3.5 py-1.5 text-xs font-semibold text-ink-soft transition hover:border-violet-300 hover:text-ink"
            >
              {passwordOpen ? 'Cancel' : 'Change password'}
            </button>
          </div>

          {passwordOpen && (
            <form onSubmit={(e) => void handleChangePassword(e)} className="mt-4 space-y-3">
              <div className="grid gap-3 sm:grid-cols-3">
                <div>
                  <label
                    htmlFor={currentPasswordId}
                    className="mb-1 block text-xs font-semibold text-ink-soft"
                  >
                    Current password
                  </label>
                  <input
                    id={currentPasswordId}
                    type="password"
                    value={currentPassword}
                    onChange={(e) => {
                      setCurrentPassword(e.target.value)
                      if (passwordError) setPasswordError(null)
                    }}
                    className="input-surface py-1.5 text-sm"
                    disabled={savingPassword}
                  />
                </div>
                <div>
                  <label
                    htmlFor={newPasswordId}
                    className="mb-1 block text-xs font-semibold text-ink-soft"
                  >
                    New password (8+ chars)
                  </label>
                  <input
                    id={newPasswordId}
                    type="password"
                    value={newPassword}
                    onChange={(e) => {
                      setNewPassword(e.target.value)
                      if (passwordError) setPasswordError(null)
                    }}
                    className="input-surface py-1.5 text-sm"
                    disabled={savingPassword}
                  />
                </div>
                <div>
                  <label
                    htmlFor={repeatPasswordId}
                    className="mb-1 block text-xs font-semibold text-ink-soft"
                  >
                    Repeat new password
                  </label>
                  <input
                    id={repeatPasswordId}
                    type="password"
                    value={repeatPassword}
                    onChange={(e) => {
                      setRepeatPassword(e.target.value)
                      if (passwordError) setPasswordError(null)
                    }}
                    className="input-surface py-1.5 text-sm"
                    disabled={savingPassword}
                  />
                </div>
              </div>
              {passwordError && (
                <p className="text-xs font-medium text-negative">{passwordError}</p>
              )}
              <div className="flex justify-end">
                <button
                  type="submit"
                  disabled={savingPassword}
                  className="btn-gradient inline-flex items-center gap-1.5 rounded-full px-4 py-1.5 text-xs font-semibold disabled:opacity-60"
                >
                  {savingPassword && <Loader2 className="h-3.5 w-3.5 animate-spin" />}
                  <span>Update password</span>
                </button>
              </div>
            </form>
          )}
        </div>

        {/* Web App Lock (PIN-only) */}
        <div className="rounded-2xl border border-outline bg-canvas/50 p-4">
          <div className="flex flex-wrap items-center justify-between gap-3">
            <div className="flex items-center gap-2.5">
              <Lock className="h-4 w-4 text-violet-accent" />
              <div>
                <p className="text-sm font-semibold text-ink">
                  App lock (PIN){' '}
                  <span className="ml-1 rounded-full bg-white px-2 py-0.5 text-[10px] font-semibold text-ink-soft ring-1 ring-outline">
                    {lockSettings ? 'On' : 'Off'}
                  </span>
                </p>
                <p className="text-xs text-ink-soft">
                  Stored locally as a salted SHA-256 hash in this browser. Biometric unlock is
                  mobile-only.
                </p>
              </div>
            </div>
            <div className="flex flex-wrap items-center gap-2">
              {lockSettings && (
                <>
                  <button
                    type="button"
                    onClick={() => triggerAppLockNow()}
                    className="rounded-full border border-outline bg-white px-3 py-1.5 text-xs font-semibold text-ink-soft hover:border-violet-300 hover:text-ink"
                  >
                    Lock now
                  </button>
                  <button
                    type="button"
                    onClick={handleDisablePin}
                    className="rounded-full border border-red-200 bg-red-50 px-3 py-1.5 text-xs font-semibold text-negative hover:bg-red-100"
                  >
                    Turn off
                  </button>
                </>
              )}
              <button
                type="button"
                onClick={() => {
                  setPinTimeout(lockSettings?.timeoutMinutes ?? 5)
                  setPinDraft('')
                  setPinRepeat('')
                  setPinError(null)
                  setPinFormOpen((v) => !v)
                }}
                className="rounded-full border border-outline bg-white px-3.5 py-1.5 text-xs font-semibold text-ink-soft transition hover:border-violet-300 hover:text-ink"
              >
                {pinFormOpen ? 'Cancel' : lockSettings ? 'Change PIN' : 'Set up PIN'}
              </button>
            </div>
          </div>

          {lockSettings && !pinFormOpen && (
            <div className="mt-3 flex flex-wrap items-center gap-2 border-t border-outline pt-3 text-xs">
              <span className="font-medium text-ink-soft">Lock automatically:</span>
              <select
                value={lockSettings.timeoutMinutes}
                onChange={(e) => handlePinTimeoutChange(Number(e.target.value))}
                className="input-surface w-auto py-1 text-xs"
              >
                {LOCK_TIMEOUT_OPTIONS.map((minutes) => (
                  <option key={minutes} value={minutes}>
                    {lockTimeoutLabel(minutes)}
                  </option>
                ))}
              </select>
            </div>
          )}

          {pinFormOpen && (
            <form onSubmit={(e) => void handleSavePin(e)} className="mt-4 space-y-3">
              <div className="grid gap-3 sm:grid-cols-3">
                <div>
                  <label className="mb-1 block text-xs font-semibold text-ink-soft">
                    New PIN (4–6 digits)
                  </label>
                  <input
                    type="password"
                    inputMode="numeric"
                    maxLength={6}
                    value={pinDraft}
                    onChange={(e) => {
                      setPinDraft(e.target.value.replace(/\D/g, '').slice(0, 6))
                      if (pinError) setPinError(null)
                    }}
                    className="input-surface py-1.5 text-sm tracking-[0.2em]"
                    disabled={savingPin}
                  />
                </div>
                <div>
                  <label className="mb-1 block text-xs font-semibold text-ink-soft">
                    Repeat PIN
                  </label>
                  <input
                    type="password"
                    inputMode="numeric"
                    maxLength={6}
                    value={pinRepeat}
                    onChange={(e) => {
                      setPinRepeat(e.target.value.replace(/\D/g, '').slice(0, 6))
                      if (pinError) setPinError(null)
                    }}
                    className="input-surface py-1.5 text-sm tracking-[0.2em]"
                    disabled={savingPin}
                  />
                </div>
                <div>
                  <label className="mb-1 block text-xs font-semibold text-ink-soft">
                    Auto-lock delay
                  </label>
                  <select
                    value={pinTimeout}
                    onChange={(e) => setPinTimeout(Number(e.target.value))}
                    className="input-surface py-1.5 text-sm"
                    disabled={savingPin}
                  >
                    {LOCK_TIMEOUT_OPTIONS.map((minutes) => (
                      <option key={minutes} value={minutes}>
                        {lockTimeoutLabel(minutes)}
                      </option>
                    ))}
                  </select>
                </div>
              </div>
              {pinError && <p className="text-xs font-medium text-negative">{pinError}</p>}
              <div className="flex justify-end">
                <button
                  type="submit"
                  disabled={savingPin}
                  className="btn-gradient inline-flex items-center gap-1.5 rounded-full px-4 py-1.5 text-xs font-semibold disabled:opacity-60"
                >
                  {savingPin && <Loader2 className="h-3.5 w-3.5 animate-spin" />}
                  <span>Save PIN</span>
                </button>
              </div>
            </form>
          )}
        </div>
      </article>

      {/* Data & Export */}
      <article className="card-surface p-6">
        <div className="flex flex-wrap items-center justify-between gap-4">
          <div className="flex items-start gap-3">
            <div className="flex h-10 w-10 shrink-0 items-center justify-center rounded-2xl bg-violet-50 text-violet-accent ring-1 ring-violet-200/80">
              <Download className="h-5 w-5" />
            </div>
            <div>
              <p className="text-[11px] font-extrabold tracking-[0.08em] text-ink-soft uppercase">
                Data &amp; export
              </p>
              <h2 className="mt-0.5 text-lg font-semibold text-ink">Export transactions (CSV)</h2>
              <p className="mt-0.5 text-xs text-ink-soft">
                Downloads all {txData?.transactions.length ?? 0} transactions in{' '}
                {activeWorkspace?.name ?? 'this workspace'} formatted for Excel (UTF-8 with BOM).
              </p>
            </div>
          </div>
          <button
            type="button"
            disabled={!activeWorkspace || !txData || txData.transactions.length === 0}
            onClick={handleExportCsv}
            className="btn-gradient inline-flex shrink-0 items-center gap-1.5 rounded-full px-4 py-2 text-sm font-semibold disabled:opacity-50"
          >
            <Download className="h-4 w-4" />
            <span>Download CSV</span>
          </button>
        </div>
      </article>

      {/* Workspace categories management */}
      <CategoriesSection />
    </section>
  )
}
