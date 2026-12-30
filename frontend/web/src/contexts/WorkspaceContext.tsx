import { useQueryClient } from '@tanstack/react-query'
import {
  createContext,
  useCallback,
  useContext,
  useEffect,
  useMemo,
  useRef,
  useState,
  type ReactNode,
} from 'react'
import type { MemberRole, Workspace } from '../lib/database.types'
import { supabase } from '../lib/supabase'
import { useAuth } from './AuthContext'

export interface WorkspaceMembership {
  workspace: Workspace
  role: MemberRole
}

interface HouseholdMemberRow {
  role: MemberRole
  households: Workspace | null
}

interface WorkspaceContextValue {
  workspaces: Workspace[]
  activeWorkspace: Workspace | null
  memberRole: MemberRole | null
  loading: boolean
  error: string | null
  switchWorkspace: (workspaceId: string) => void
  refreshWorkspaces: (preferredWorkspaceId?: string) => Promise<void>
}

const STORAGE_KEY_PREFIX = 'family-finance:active-workspace:'
const REALTIME_DEBOUNCE_MS = 1500

export const workspaceQueryKeys = {
  transactions: (workspaceId: string) => ['transactions', workspaceId] as const,
  accounts: (workspaceId: string) => ['accounts', workspaceId] as const,
  dashboard: (workspaceId: string) => ['dashboard', workspaceId] as const,
  categories: (workspaceId: string) => ['categories', workspaceId] as const,
  recurring: (workspaceId: string) => ['recurring', workspaceId] as const,
  loans: (workspaceId: string) => ['loans', workspaceId] as const,
  investments: (workspaceId: string) => ['investments', workspaceId] as const,
  reminders: (workspaceId: string) => ['reminders', workspaceId] as const,
}

const WorkspaceContext = createContext<WorkspaceContextValue | null>(null)

function readStoredWorkspaceId(userId: string): string | null {
  try {
    return window.localStorage.getItem(`${STORAGE_KEY_PREFIX}${userId}`)
  } catch {
    return null
  }
}

function writeStoredWorkspaceId(userId: string, workspaceId: string): void {
  try {
    window.localStorage.setItem(`${STORAGE_KEY_PREFIX}${userId}`, workspaceId)
  } catch {
    // Ignore storage quota or privacy-mode errors.
  }
}

function pickInitialWorkspaceId(
  memberships: WorkspaceMembership[],
  userId: string,
  preferredWorkspaceId?: string,
): string | null {
  if (memberships.length === 0) return null

  if (preferredWorkspaceId && memberships.some((m) => m.workspace.id === preferredWorkspaceId)) {
    return preferredWorkspaceId
  }

  const storedId = readStoredWorkspaceId(userId)
  if (storedId && memberships.some((m) => m.workspace.id === storedId)) {
    return storedId
  }

  const personal = memberships.find((m) => m.workspace.workspace_type === 'personal')
  return personal ? personal.workspace.id : memberships[0].workspace.id
}

export function WorkspaceProvider({ children }: { children: ReactNode }) {
  const { user } = useAuth()
  const queryClient = useQueryClient()

  const [memberships, setMemberships] = useState<WorkspaceMembership[]>([])
  const [activeWorkspaceId, setActiveWorkspaceId] = useState<string | null>(null)
  const [loading, setLoading] = useState<boolean>(false)
  const [error, setError] = useState<string | null>(null)

  const debounceTimerRef = useRef<number | null>(null)

  const refreshWorkspaces = useCallback(
    async (preferredWorkspaceId?: string) => {
      if (!supabase || !user) {
        setMemberships([])
        setActiveWorkspaceId(null)
        setError(null)
        setLoading(false)
        return
      }

      setLoading(true)
      setError(null)

      const { data, error: queryError } = await supabase
        .from('household_members')
        .select('role, households(id, name, base_currency, workspace_type, created_at)')
        .eq('user_id', user.id)

      if (queryError) {
        setError(queryError.message)
        setLoading(false)
        return
      }

      const rows = (data ?? []) as unknown as HouseholdMemberRow[]
      const nextMemberships: WorkspaceMembership[] = rows
        .filter((row): row is { role: MemberRole; households: Workspace } => row.households !== null)
        .map((row) => ({
          role: row.role,
          workspace: row.households,
        }))
        .sort((a, b) => a.workspace.created_at.localeCompare(b.workspace.created_at))

      setMemberships(nextMemberships)

      const nextId = pickInitialWorkspaceId(nextMemberships, user.id, preferredWorkspaceId)
      setActiveWorkspaceId(nextId)
      if (nextId) {
        writeStoredWorkspaceId(user.id, nextId)
      }

      setLoading(false)
    },
    [user],
  )

  useEffect(() => {
    void refreshWorkspaces()
  }, [refreshWorkspaces])

  useEffect(() => {
    const client = supabase
    if (!client || !user || !activeWorkspaceId) return

    let hasConnectedOnce = false

    const scheduleInvalidation = () => {
      if (debounceTimerRef.current !== null) return
      debounceTimerRef.current = window.setTimeout(() => {
        debounceTimerRef.current = null
        void queryClient.invalidateQueries({
          queryKey: workspaceQueryKeys.transactions(activeWorkspaceId),
        })
        void queryClient.invalidateQueries({
          queryKey: workspaceQueryKeys.accounts(activeWorkspaceId),
        })
        void queryClient.invalidateQueries({
          queryKey: workspaceQueryKeys.dashboard(activeWorkspaceId),
        })
        void queryClient.invalidateQueries({
          queryKey: workspaceQueryKeys.categories(activeWorkspaceId),
        })
        void queryClient.invalidateQueries({
          queryKey: workspaceQueryKeys.recurring(activeWorkspaceId),
        })
        void queryClient.invalidateQueries({
          queryKey: workspaceQueryKeys.loans(activeWorkspaceId),
        })
        void queryClient.invalidateQueries({
          queryKey: workspaceQueryKeys.investments(activeWorkspaceId),
        })
        void queryClient.invalidateQueries({
          queryKey: workspaceQueryKeys.reminders(activeWorkspaceId),
        })
        void queryClient.invalidateQueries({
          queryKey: ['household-members', activeWorkspaceId],
        })
        void queryClient.invalidateQueries({
          queryKey: ['pending-invites', activeWorkspaceId],
        })
      }, REALTIME_DEBOUNCE_MS)
    }

    const filter = `household_id=eq.${activeWorkspaceId}`

    const channel = client
      .channel(`workspace-${activeWorkspaceId}`)
      .on(
        'postgres_changes',
        { event: '*', schema: 'public', table: 'transactions', filter },
        (payload) => {
          const newRecord = payload.new as { created_by?: string } | null
          const isOwnInsert =
            payload.eventType === 'INSERT' && newRecord?.created_by === user.id
          if (!isOwnInsert) {
            scheduleInvalidation()
          }
        },
      )
      .on(
        'postgres_changes',
        { event: '*', schema: 'public', table: 'accounts', filter },
        () => {
          scheduleInvalidation()
        },
      )
      .on(
        'postgres_changes',
        { event: '*', schema: 'public', table: 'recurring_transactions', filter },
        () => {
          scheduleInvalidation()
        },
      )
      .on(
        'postgres_changes',
        { event: '*', schema: 'public', table: 'loan_details', filter },
        () => {
          scheduleInvalidation()
        },
      )
      .on(
        'postgres_changes',
        { event: '*', schema: 'public', table: 'investment_details', filter },
        () => {
          scheduleInvalidation()
        },
      )
      .on(
        'postgres_changes',
        { event: '*', schema: 'public', table: 'investment_valuations', filter },
        () => {
          scheduleInvalidation()
        },
      )
      .subscribe((status) => {
        if (status === 'SUBSCRIBED') {
          if (hasConnectedOnce) {
            scheduleInvalidation()
          }
          hasConnectedOnce = true
        }
      })

    return () => {
      if (debounceTimerRef.current !== null) {
        window.clearTimeout(debounceTimerRef.current)
        debounceTimerRef.current = null
      }
      void client.removeChannel(channel)
    }
  }, [activeWorkspaceId, queryClient, user])

  const switchWorkspace = useCallback(
    (workspaceId: string) => {
      if (!user) return
      if (!memberships.some((m) => m.workspace.id === workspaceId)) return
      setActiveWorkspaceId(workspaceId)
      writeStoredWorkspaceId(user.id, workspaceId)
    },
    [memberships, user],
  )

  const workspaces = useMemo(() => memberships.map((m) => m.workspace), [memberships])

  const activeMembership = useMemo(
    () => memberships.find((m) => m.workspace.id === activeWorkspaceId) ?? null,
    [activeWorkspaceId, memberships],
  )

  const value = useMemo<WorkspaceContextValue>(
    () => ({
      workspaces,
      activeWorkspace: activeMembership?.workspace ?? null,
      memberRole: activeMembership?.role ?? null,
      loading,
      error,
      switchWorkspace,
      refreshWorkspaces,
    }),
    [activeMembership, error, loading, refreshWorkspaces, switchWorkspace, workspaces],
  )

  return <WorkspaceContext.Provider value={value}>{children}</WorkspaceContext.Provider>
}

export function useWorkspace(): WorkspaceContextValue {
  const ctx = useContext(WorkspaceContext)
  if (!ctx) {
    throw new Error('useWorkspace must be used within a WorkspaceProvider')
  }
  return ctx
}
