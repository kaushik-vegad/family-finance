import { Check, ChevronDown, UserRound, Users } from 'lucide-react'
import { useEffect, useRef, useState } from 'react'
import type { Workspace } from '../lib/database.types'

interface WorkspaceSwitcherProps {
  workspaces: Workspace[]
  activeWorkspace: Workspace | null
  loading: boolean
  onSelect: (workspaceId: string) => void
}

function WorkspaceTypeBadge({ type }: { type: Workspace['workspace_type'] }) {
  const isPersonal = type === 'personal'
  return (
    <span
      className={`inline-flex shrink-0 items-center gap-1 rounded-full px-2 py-0.5 text-[11px] font-semibold whitespace-nowrap ${
        isPersonal
          ? 'bg-sky-50 text-sky-text ring-1 ring-sky-200/80'
          : 'bg-violet-50 text-violet-accent ring-1 ring-violet-200/80'
      }`}
    >
      {isPersonal ? <UserRound className="h-3 w-3" /> : <Users className="h-3 w-3" />}
      {isPersonal ? 'Personal' : 'Family'}
    </span>
  )
}

export function WorkspaceSwitcher({
  workspaces,
  activeWorkspace,
  loading,
  onSelect,
}: WorkspaceSwitcherProps) {
  const [open, setOpen] = useState(false)
  const containerRef = useRef<HTMLDivElement>(null)

  useEffect(() => {
    if (!open) return

    const handlePointerDown = (event: MouseEvent) => {
      if (containerRef.current && !containerRef.current.contains(event.target as Node)) {
        setOpen(false)
      }
    }

    const handleKeyDown = (event: KeyboardEvent) => {
      if (event.key === 'Escape') setOpen(false)
    }

    document.addEventListener('mousedown', handlePointerDown)
    document.addEventListener('keydown', handleKeyDown)
    return () => {
      document.removeEventListener('mousedown', handlePointerDown)
      document.removeEventListener('keydown', handleKeyDown)
    }
  }, [open])

  if (loading) {
    return (
      <div className="inline-flex items-center rounded-full border border-outline bg-white px-3.5 py-2 text-sm text-ink-soft whitespace-nowrap">
        Loading workspace…
      </div>
    )
  }

  if (!activeWorkspace) {
    return (
      <div className="inline-flex items-center rounded-full border border-outline bg-white px-3.5 py-2 text-sm text-ink-soft whitespace-nowrap">
        No workspace
      </div>
    )
  }

  return (
    <div ref={containerRef} className="relative shrink-0">
      <button
        type="button"
        onClick={() => setOpen((prev) => !prev)}
        aria-haspopup="listbox"
        aria-expanded={open}
        className="inline-flex items-center gap-2 rounded-full border border-outline bg-white px-3.5 py-1.5 text-sm font-semibold text-ink shadow-xs transition hover:border-violet-300 whitespace-nowrap"
      >
        <span className="whitespace-nowrap">{activeWorkspace.name}</span>
        <WorkspaceTypeBadge type={activeWorkspace.workspace_type} />
        <ChevronDown
          className={`h-4 w-4 shrink-0 text-ink-soft transition-transform ${
            open ? 'rotate-180' : ''
          }`}
        />
      </button>

      {open && (
        <div
          role="listbox"
          aria-label="Switch workspace"
          className="card-surface absolute left-0 z-40 mt-2 min-w-max rounded-2xl p-1.5 shadow-xl"
        >
          {workspaces.map((workspace) => {
            const isSelected = workspace.id === activeWorkspace.id
            return (
              <button
                key={workspace.id}
                type="button"
                role="option"
                aria-selected={isSelected}
                onClick={() => {
                  onSelect(workspace.id)
                  setOpen(false)
                }}
                className={`flex w-full items-center justify-between gap-4 rounded-xl px-3 py-2.5 text-left text-sm transition whitespace-nowrap ${
                  isSelected
                    ? 'bg-violet-50/90 text-ink'
                    : 'text-ink-soft hover:bg-canvas hover:text-ink'
                }`}
              >
                <span className="flex items-center gap-2 whitespace-nowrap">
                  <span className="font-semibold text-ink whitespace-nowrap">
                    {workspace.name}
                  </span>
                  <WorkspaceTypeBadge type={workspace.workspace_type} />
                  <span className="text-xs font-medium text-ink-soft whitespace-nowrap">
                    {workspace.base_currency}
                  </span>
                </span>
                {isSelected && <Check className="h-4 w-4 shrink-0 text-violet-accent" />}
              </button>
            )
          })}
        </div>
      )}
    </div>
  )
}
