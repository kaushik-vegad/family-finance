import {
  ArrowLeftRight,
  BarChart3,
  Bell,
  Flag,
  Flame,
  Home,
  LogOut,
  Menu,
  PieChart,
  Plus,
  ReceiptText,
  Repeat,
  Settings,
  TrendingUp,
  Upload,
  Users,
  Wallet,
  X,
  type LucideIcon,
} from 'lucide-react'
import { useState, type ReactNode } from 'react'
import { NavLink } from 'react-router-dom'
import { useAuth } from '../contexts/AuthContext'
import { useWorkspace } from '../contexts/WorkspaceContext'
import type { MemberRole } from '../lib/database.types'
import { AddTransactionDrawer } from './AddTransactionDrawer'
import { WorkspaceSwitcher } from './WorkspaceSwitcher'

interface NavItem {
  label: string
  to: string
  icon: LucideIcon
}

interface NavGroup {
  title: string
  items: NavItem[]
}

const NAV_GROUPS: NavGroup[] = [
  {
    title: 'MONEY',
    items: [
      { label: 'Spend', to: '/spend', icon: ArrowLeftRight },
      { label: 'Accounts', to: '/accounts', icon: Wallet },
      { label: 'Recurring', to: '/recurring', icon: Repeat },
      { label: 'Loans & EMIs', to: '/loans', icon: ReceiptText },
      { label: 'Investments', to: '/investments', icon: TrendingUp },
      { label: 'Import', to: '/import', icon: Upload },
    ],
  },
  {
    title: 'SEE',
    items: [
      { label: 'Home', to: '/', icon: Home },
      { label: 'Analytics', to: '/analytics', icon: BarChart3 },
      { label: 'Reminders', to: '/reminders', icon: Bell },
    ],
  },
  {
    title: 'PLAN',
    items: [
      { label: 'Budget', to: '/budget', icon: PieChart },
      { label: 'Goals', to: '/goals', icon: Flag },
      { label: 'FIRE Planning', to: '/fire', icon: Flame },
    ],
  },
  {
    title: 'WORKSPACE',
    items: [
      { label: 'Members', to: '/members', icon: Users },
      { label: 'Settings', to: '/settings', icon: Settings },
    ],
  },
]

function formatRole(role: MemberRole): string {
  return role.charAt(0).toUpperCase() + role.slice(1)
}

interface SidebarContentProps {
  userEmail: string | undefined
  onNavigate?: () => void
  onSignOut: () => void
  onCloseMobile?: () => void
}

function SidebarContent({
  userEmail,
  onNavigate,
  onSignOut,
  onCloseMobile,
}: SidebarContentProps) {
  return (
    <div className="flex h-full flex-col bg-white/95 backdrop-blur-sm">
      <div className="flex items-center justify-between px-5 py-5">
        <div className="flex items-center gap-2.5">
          <div className="gradient-primary flex h-9 w-9 shrink-0 items-center justify-center rounded-xl text-white shadow-sm">
            <Wallet className="h-4.5 w-4.5" />
          </div>
          <span className="text-[15px] font-bold tracking-tight text-ink">Family Finance</span>
        </div>
        {onCloseMobile && (
          <button
            type="button"
            onClick={onCloseMobile}
            aria-label="Close navigation menu"
            className="rounded-xl p-1.5 text-ink-soft hover:bg-canvas hover:text-ink lg:hidden"
          >
            <X className="h-5 w-5" />
          </button>
        )}
      </div>

      <nav className="flex-1 space-y-5 overflow-y-auto px-3 pb-6" aria-label="Main navigation">
        {NAV_GROUPS.map((group) => (
          <div key={group.title}>
            <p className="mb-1.5 px-3 text-[11px] font-extrabold tracking-[0.08em] text-ink-soft/80">
              {group.title}
            </p>
            <ul className="space-y-1">
              {group.items.map(({ label, to, icon: Icon }) => (
                <li key={to}>
                  <NavLink
                    to={to}
                    end={to === '/'}
                    onClick={onNavigate}
                    className={({ isActive }) =>
                      `flex items-center gap-3 rounded-2xl px-3 py-2.5 text-sm transition ${
                        isActive
                          ? 'gradient-primary font-semibold text-white shadow-sm'
                          : 'font-medium text-ink-soft hover:bg-canvas hover:text-ink'
                      }`
                    }
                  >
                    <Icon className="h-4.5 w-4.5 shrink-0" />
                    <span>{label}</span>
                  </NavLink>
                </li>
              ))}
            </ul>
          </div>
        ))}
      </nav>

      <div className="border-t border-outline p-3">
        {userEmail && (
          <p className="mb-2 truncate px-2 text-xs font-medium text-ink-soft" title={userEmail}>
            {userEmail}
          </p>
        )}
        <button
          type="button"
          onClick={onSignOut}
          className="flex w-full items-center gap-2.5 rounded-2xl px-3 py-2 text-sm font-medium text-ink-soft transition hover:bg-canvas hover:text-ink"
        >
          <LogOut className="h-4 w-4 shrink-0" />
          <span>Sign out</span>
        </button>
      </div>
    </div>
  )
}

export function AppShell({ children }: { children: ReactNode }) {
  const { user, signOut } = useAuth()
  const { workspaces, activeWorkspace, memberRole, loading, error, switchWorkspace, refreshWorkspaces } =
    useWorkspace()
  const [mobileMenuOpen, setMobileMenuOpen] = useState(false)
  const [addDrawerOpen, setAddDrawerOpen] = useState(false)

  const handleAddClick = () => {
    setAddDrawerOpen(true)
  }

  return (
    <div className="flex min-h-screen">
      {/* Desktop persistent left sidebar */}
      <aside className="hidden w-64 shrink-0 border-r border-outline/80 lg:sticky lg:top-0 lg:block lg:h-screen">
        <SidebarContent userEmail={user?.email} onSignOut={() => void signOut()} />
      </aside>

      {/* Mobile collapsible drawer */}
      {mobileMenuOpen && (
        <div className="fixed inset-0 z-50 flex lg:hidden">
          <button
            type="button"
            aria-label="Close navigation overlay"
            className="fixed inset-0 bg-ink/30 backdrop-blur-[2px]"
            onClick={() => setMobileMenuOpen(false)}
          />
          <aside className="relative z-10 h-full w-72 max-w-[82vw] border-r border-outline bg-white shadow-2xl">
            <SidebarContent
              userEmail={user?.email}
              onNavigate={() => setMobileMenuOpen(false)}
              onCloseMobile={() => setMobileMenuOpen(false)}
              onSignOut={() => {
                setMobileMenuOpen(false)
                void signOut()
              }}
            />
          </aside>
        </div>
      )}

      {/* Main column */}
      <div className="flex min-w-0 flex-1 flex-col">
        <header className="sticky top-0 z-30 border-b border-outline/80 bg-white/80 backdrop-blur-md">
          <div className="mx-auto flex max-w-7xl flex-wrap items-center justify-between gap-3 px-6 py-3">
            <div className="flex flex-wrap items-center gap-2.5">
              <button
                type="button"
                onClick={() => setMobileMenuOpen(true)}
                aria-label="Open navigation menu"
                className="rounded-xl border border-outline bg-white p-2 text-ink-soft transition hover:bg-canvas hover:text-ink lg:hidden"
              >
                <Menu className="h-5 w-5" />
              </button>

              <WorkspaceSwitcher
                workspaces={workspaces}
                activeWorkspace={activeWorkspace}
                loading={loading}
                onSelect={switchWorkspace}
              />

              {memberRole && (
                <span className="inline-flex shrink-0 items-center rounded-full border border-outline bg-canvas px-3 py-1 text-xs font-semibold text-ink-soft whitespace-nowrap">
                  {formatRole(memberRole)}
                </span>
              )}
            </div>

            <button
              type="button"
              onClick={handleAddClick}
              title="Add entry"
              className="btn-gradient inline-flex shrink-0 items-center gap-1.5 rounded-full px-4 py-2 text-sm font-semibold whitespace-nowrap"
            >
              <Plus className="h-4 w-4" />
              <span>Add</span>
            </button>
          </div>
        </header>

        <main className="w-full flex-1">
          <div className="mx-auto max-w-7xl px-6 py-6">
            {error ? (
              <div className="card-surface p-6">
                <h2 className="text-lg font-semibold text-ink">Could not load your workspaces</h2>
                <p className="mt-1 text-sm text-ink-soft">{error}</p>
                <button
                  type="button"
                  onClick={() => void refreshWorkspaces()}
                  className="btn-gradient mt-4 rounded-full px-4 py-2 text-sm font-semibold"
                >
                  Try again
                </button>
              </div>
            ) : (
              children
            )}
          </div>
        </main>
      </div>

      <AddTransactionDrawer open={addDrawerOpen} onClose={() => setAddDrawerOpen(false)} />
    </div>
  )
}
