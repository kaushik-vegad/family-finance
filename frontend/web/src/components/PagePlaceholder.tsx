import { useWorkspace } from '../contexts/WorkspaceContext'

interface PagePlaceholderProps {
  title: string
  description: string
  group: string
}

export function PagePlaceholder({ title, description, group }: PagePlaceholderProps) {
  const { activeWorkspace, memberRole } = useWorkspace()

  return (
    <section className="space-y-6">
      <div>
        <p className="text-xs font-extrabold tracking-[0.08em] text-violet-accent">{group}</p>
        <h1 className="mt-1 text-3xl font-normal tracking-tight text-ink">{title}</h1>
        <p className="mt-1.5 text-sm text-ink-soft">{description}</p>
      </div>

      <div className="card-surface p-6">
        <p className="text-xs font-bold tracking-[0.08em] text-ink-soft uppercase">
          Workspace context
        </p>
        <p className="mt-2 text-sm text-ink-soft">
          {activeWorkspace ? (
            <>
              Viewing{' '}
              <span className="font-semibold text-ink">{activeWorkspace.name}</span> (
              {activeWorkspace.workspace_type === 'personal' ? 'Personal' : 'Family'} ·{' '}
              {activeWorkspace.base_currency})
              {memberRole ? ` as ${memberRole}.` : '.'}
            </>
          ) : (
            'No active workspace loaded yet.'
          )}
        </p>
      </div>
    </section>
  )
}
