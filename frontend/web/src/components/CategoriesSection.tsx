import { useQueryClient } from '@tanstack/react-query'
import {
  AlertCircle,
  CheckCircle2,
  Eye,
  EyeOff,
  Loader2,
  Plus,
  RefreshCw,
  RotateCcw,
  Tag,
  X,
} from 'lucide-react'
import { useId, useMemo, useState, type FormEvent } from 'react'
import { useAuth } from '../contexts/AuthContext'
import { useWorkspace, workspaceQueryKeys } from '../contexts/WorkspaceContext'
import type { CategoryKind } from '../lib/database.types'
import { supabase } from '../lib/supabase'
import { useWorkspaceCategories, type CategoryRow } from '../lib/workspaceData'

const KIND_TABS: { value: CategoryKind; label: string }[] = [
  { value: 'expense', label: 'Expense' },
  { value: 'income', label: 'Income' },
]

function normalizeKey(name: string): string {
  return name.trim().toLowerCase()
}

function describeCategoryError(message: string): string {
  const lower = message.toLowerCase()
  if (lower.includes('categories') && (lower.includes('does not exist') || lower.includes('schema cache'))) {
    return 'Categories are not set up on the database yet. Apply the categories migration first.'
  }
  return message
}

export function CategoriesSection() {
  const { user } = useAuth()
  const { activeWorkspace, memberRole } = useWorkspace()
  const queryClient = useQueryClient()

  const workspaceId = activeWorkspace?.id
  const canEdit = Boolean(supabase && workspaceId && user && memberRole && memberRole !== 'viewer')

  const nameInputId = useId()
  const groupInputId = useId()
  const groupListId = useId()

  const [activeKind, setActiveKind] = useState<CategoryKind>('expense')
  const [showHidden, setShowHidden] = useState(false)
  const [addOpen, setAddOpen] = useState(false)
  const [newName, setNewName] = useState('')
  const [newGroup, setNewGroup] = useState('')
  const [saving, setSaving] = useState(false)
  const [seeding, setSeeding] = useState(false)
  const [busyId, setBusyId] = useState<string | null>(null)
  const [formError, setFormError] = useState<string | null>(null)
  const [notice, setNotice] = useState<{ tone: 'success' | 'error'; text: string } | null>(null)

  const categoriesQuery = useWorkspaceCategories(workspaceId, { autoSeed: canEdit })
  const allCategories = categoriesQuery.data ?? []

  const kindCategories = useMemo(
    () => allCategories.filter((cat) => cat.kind === activeKind),
    [allCategories, activeKind],
  )

  const hiddenCount = useMemo(
    () => kindCategories.filter((cat) => !cat.is_active).length,
    [kindCategories],
  )

  const visibleCategories = useMemo(
    () => (showHidden ? kindCategories : kindCategories.filter((cat) => cat.is_active)),
    [kindCategories, showHidden],
  )

  const groupSuggestions = useMemo(() => {
    const groups = new Set<string>()
    for (const cat of kindCategories) {
      const trimmed = cat.group_name?.trim()
      if (trimmed) groups.add(trimmed)
    }
    return Array.from(groups).sort((a, b) => a.localeCompare(b))
  }, [kindCategories])

  const groupedCategories = useMemo(() => {
    const map = new Map<string, CategoryRow[]>()
    for (const cat of visibleCategories) {
      const groupLabel = cat.group_name?.trim() || (cat.is_default ? 'General' : 'My categories')
      const list = map.get(groupLabel)
      if (list) list.push(cat)
      else map.set(groupLabel, [cat])
    }
    return Array.from(map.entries())
  }, [visibleCategories])

  const invalidateCategories = async () => {
    if (!workspaceId) return
    await queryClient.invalidateQueries({
      queryKey: workspaceQueryKeys.categories(workspaceId),
    })
  }

  const handleLoadDefaults = async () => {
    if (!supabase || !workspaceId || !canEdit || seeding) return
    setSeeding(true)
    setNotice(null)
    setFormError(null)

    const { data, error } = await supabase.rpc('ensure_categories', {
      p_household_id: workspaceId,
    })

    if (error) {
      setNotice({ tone: 'error', text: describeCategoryError(error.message) })
      setSeeding(false)
      return
    }

    await invalidateCategories()
    const added = typeof data === 'number' ? data : 0
    setNotice({
      tone: 'success',
      text:
        added === 0
          ? 'All default and existing categories are already loaded.'
          : `Added ${added} ${added === 1 ? 'category' : 'categories'}.`,
    })
    setSeeding(false)
  }

  const handleAddCategory = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault()
    if (!supabase || !workspaceId || !user || !canEdit || saving) return

    const trimmedName = newName.trim()
    if (!trimmedName) {
      setFormError('Enter a category name.')
      return
    }
    if (trimmedName.length > 80) {
      setFormError('Category name must be 80 characters or fewer.')
      return
    }

    const trimmedGroup = newGroup.trim()
    if (trimmedGroup.length > 60) {
      setFormError('Group name must be 60 characters or fewer.')
      return
    }

    const existingLocal = kindCategories.find(
      (cat) => normalizeKey(cat.name) === normalizeKey(trimmedName),
    )
    if (existingLocal && existingLocal.is_active) {
      setFormError(`"${existingLocal.name}" already exists.`)
      return
    }

    setSaving(true)
    setFormError(null)
    setNotice(null)

    if (existingLocal && !existingLocal.is_active) {
      const { error: restoreError } = await supabase
        .from('categories')
        .update({ is_active: true })
        .eq('id', existingLocal.id)
      if (restoreError) {
        setFormError(describeCategoryError(restoreError.message))
        setSaving(false)
        return
      }
      await invalidateCategories()
      setNewName('')
      setNewGroup('')
      setAddOpen(false)
      setNotice({
        tone: 'success',
        text: `Restored "${existingLocal.name}".`,
      })
      setSaving(false)
      return
    }

    const { error } = await supabase.from('categories').insert({
      household_id: workspaceId,
      name: trimmedName,
      kind: activeKind,
      group_name: trimmedGroup || 'My categories',
      created_by: user.id,
    })

    if (error) {
      if (error.code === '23505') {
        const { data: rows } = await supabase
          .from('categories')
          .select('id, name, kind, is_active')
          .eq('household_id', workspaceId)
          .eq('kind', activeKind)
        const match = (rows ?? []).find(
          (row) => normalizeKey(row.name) === normalizeKey(trimmedName),
        )
        if (match && !match.is_active) {
          await supabase.from('categories').update({ is_active: true }).eq('id', match.id)
          await invalidateCategories()
          setNewName('')
          setNewGroup('')
          setAddOpen(false)
          setNotice({ tone: 'success', text: `Restored "${match.name}".` })
          setSaving(false)
          return
        }
        setFormError('That category already exists. Check hidden categories too.')
      } else {
        setFormError(describeCategoryError(error.message))
      }
      setSaving(false)
      return
    }

    await invalidateCategories()
    setNewName('')
    setNewGroup('')
    setAddOpen(false)
    setNotice({ tone: 'success', text: `Added "${trimmedName}".` })
    setSaving(false)
  }

  const handleToggleActive = async (category: CategoryRow) => {
    if (!supabase || !workspaceId || !canEdit || busyId) return
    const nextActive = !category.is_active
    setBusyId(category.id)
    setNotice(null)

    const { error } = await supabase
      .from('categories')
      .update({ is_active: nextActive })
      .eq('id', category.id)

    if (error) {
      setNotice({ tone: 'error', text: describeCategoryError(error.message) })
      setBusyId(null)
      return
    }

    await invalidateCategories()
    setNotice({
      tone: 'success',
      text: nextActive
        ? `Restored "${category.name}".`
        : `Hidden "${category.name}". Existing entries keep using it.`,
    })
    setBusyId(null)
  }

  return (
    <article className="card-surface p-6">
      <div className="flex flex-wrap items-start justify-between gap-4">
        <div className="flex min-w-0 items-start gap-3.5">
          <div
            className="flex h-11 w-11 shrink-0 items-center justify-center rounded-2xl bg-violet-50 text-violet-accent ring-1 ring-violet-200/80"
            aria-hidden="true"
          >
            <Tag className="h-5 w-5" />
          </div>
          <div className="min-w-0">
            <p className="text-[11px] font-extrabold tracking-[0.08em] text-ink-soft uppercase">
              Organization
            </p>
            <h2 className="mt-0.5 text-lg font-semibold text-ink">Categories</h2>
            <p className="mt-1 max-w-xl text-sm leading-relaxed text-ink-soft">
              Manage expense and income categories for {activeWorkspace?.name ?? 'this workspace'}.
              Categories are hidden rather than permanently deleted so past transactions keep their
              labels.
            </p>
          </div>
        </div>

        {canEdit && (
          <div className="flex flex-wrap items-center gap-2">
            <button
              type="button"
              onClick={() => void handleLoadDefaults()}
              disabled={seeding}
              className="inline-flex shrink-0 items-center gap-1.5 rounded-full border border-outline bg-white px-3.5 py-2 text-xs font-semibold text-ink-soft transition hover:border-violet-300 hover:text-ink disabled:opacity-50"
            >
              {seeding ? (
                <Loader2 className="h-3.5 w-3.5 animate-spin" aria-hidden="true" />
              ) : (
                <RefreshCw className="h-3.5 w-3.5" aria-hidden="true" />
              )}
              <span>Load defaults</span>
            </button>

            <button
              type="button"
              onClick={() => {
                setAddOpen((prev) => !prev)
                setFormError(null)
              }}
              className={
                addOpen
                  ? 'inline-flex shrink-0 items-center gap-1.5 rounded-full border border-outline bg-white px-4 py-2 text-sm font-semibold text-ink-soft transition hover:bg-canvas hover:text-ink'
                  : 'btn-gradient inline-flex shrink-0 items-center gap-1.5 rounded-full px-4 py-2 text-sm font-semibold whitespace-nowrap'
              }
            >
              {addOpen ? (
                <>
                  <X className="h-4 w-4" aria-hidden="true" />
                  <span>Cancel</span>
                </>
              ) : (
                <>
                  <Plus className="h-4 w-4" aria-hidden="true" />
                  <span>Add category</span>
                </>
              )}
            </button>
          </div>
        )}
      </div>

      {notice && (
        <div
          role={notice.tone === 'error' ? 'alert' : 'status'}
          className={`mt-4 flex items-center justify-between gap-3 rounded-2xl border px-4 py-2.5 text-xs font-medium ${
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
          <button
            type="button"
            onClick={() => setNotice(null)}
            aria-label="Dismiss message"
            className="rounded-full p-1 transition hover:bg-black/5"
          >
            <X className="h-3.5 w-3.5" aria-hidden="true" />
          </button>
        </div>
      )}

      {addOpen && canEdit && (
        <form
          onSubmit={(event) => void handleAddCategory(event)}
          className="mt-4 space-y-3 rounded-2xl border border-outline bg-canvas/55 p-4"
          noValidate
        >
          <div className="grid gap-3 sm:grid-cols-2">
            <div>
              <label htmlFor={nameInputId} className="block text-xs font-semibold text-ink-soft">
                New {activeKind} category
              </label>
              <input
                id={nameInputId}
                type="text"
                maxLength={80}
                autoFocus
                placeholder={activeKind === 'income' ? 'e.g. Consulting' : 'e.g. Pet Supplies'}
                value={newName}
                onChange={(event) => {
                  setNewName(event.target.value)
                  if (formError) setFormError(null)
                }}
                disabled={saving}
                className="input-surface mt-1.5"
              />
            </div>
            <div>
              <label htmlFor={groupInputId} className="block text-xs font-semibold text-ink-soft">
                Group (optional)
              </label>
              <input
                id={groupInputId}
                type="text"
                list={groupListId}
                maxLength={60}
                placeholder="My categories"
                value={newGroup}
                onChange={(event) => {
                  setNewGroup(event.target.value)
                  if (formError) setFormError(null)
                }}
                disabled={saving}
                className="input-surface mt-1.5"
              />
              <datalist id={groupListId}>
                {groupSuggestions.map((group) => (
                  <option key={group} value={group} />
                ))}
              </datalist>
            </div>
          </div>

          {formError && (
            <p className="flex items-center gap-1.5 text-xs font-medium text-negative">
              <AlertCircle className="h-3.5 w-3.5 shrink-0" aria-hidden="true" />
              <span>{formError}</span>
            </p>
          )}

          <div className="flex justify-end">
            <button
              type="submit"
              disabled={saving}
              className="btn-gradient inline-flex items-center gap-1.5 rounded-full px-4 py-2 text-sm font-semibold whitespace-nowrap"
            >
              {saving ? (
                <Loader2 className="h-4 w-4 animate-spin" aria-hidden="true" />
              ) : (
                <Plus className="h-4 w-4" aria-hidden="true" />
              )}
              <span>{saving ? 'Adding…' : 'Save category'}</span>
            </button>
          </div>
        </form>
      )}

      {/* Kind tabs + Show hidden toggle */}
      <div className="mt-5 flex flex-wrap items-center justify-between gap-3 border-t border-outline pt-4">
        <div
          role="tablist"
          aria-label="Category kind"
          className="inline-grid grid-cols-2 gap-1 rounded-2xl bg-canvas p-1 ring-1 ring-outline"
        >
          {KIND_TABS.map((tab) => {
            const selected = activeKind === tab.value
            return (
              <button
                key={tab.value}
                type="button"
                role="tab"
                aria-selected={selected}
                onClick={() => {
                  setActiveKind(tab.value)
                  setFormError(null)
                }}
                className={`rounded-xl px-4 py-1.5 text-xs font-semibold transition ${
                  selected ? 'gradient-primary text-white shadow-xs' : 'text-ink-soft hover:text-ink'
                }`}
              >
                {tab.label}
              </button>
            )
          })}
        </div>

        {hiddenCount > 0 && (
          <button
            type="button"
            onClick={() => setShowHidden((prev) => !prev)}
            className="inline-flex items-center gap-1.5 rounded-full border border-outline bg-white px-3 py-1.5 text-xs font-semibold text-ink-soft transition hover:border-violet-300 hover:text-ink"
          >
            {showHidden ? (
              <EyeOff className="h-3.5 w-3.5" aria-hidden="true" />
            ) : (
              <Eye className="h-3.5 w-3.5" aria-hidden="true" />
            )}
            <span>
              {showHidden ? 'Hide archived' : `Show hidden (${hiddenCount})`}
            </span>
          </button>
        )}
      </div>

      {/* Category list */}
      <div className="mt-4">
        {categoriesQuery.isLoading ? (
          <div className="flex items-center gap-2 py-4 text-sm text-ink-soft">
            <Loader2 className="h-4 w-4 animate-spin text-violet-accent" aria-hidden="true" />
            <span>Loading categories…</span>
          </div>
        ) : categoriesQuery.isError ? (
          <div className="rounded-2xl border border-red-200 bg-red-50/70 px-4 py-3 text-xs font-medium text-negative">
            {describeCategoryError(categoriesQuery.error.message)}
          </div>
        ) : groupedCategories.length === 0 ? (
          <div className="rounded-2xl border border-outline bg-canvas/50 px-4 py-6 text-center text-sm text-ink-soft">
            No {activeKind} categories yet.
            {canEdit && ' Use “Load defaults” or “Add category” to get started.'}
          </div>
        ) : (
          <div className="space-y-4">
            {groupedCategories.map(([groupLabel, items]) => (
              <div key={groupLabel}>
                <p className="mb-2 text-[11px] font-bold tracking-[0.08em] text-ink-soft uppercase">
                  {groupLabel}
                </p>
                <div className="flex flex-wrap gap-2">
                  {items.map((cat) => {
                    const isBusy = busyId === cat.id
                    return (
                      <div
                        key={cat.id}
                        className={`inline-flex items-center gap-1.5 rounded-full border px-3 py-1 text-xs font-semibold transition ${
                          cat.is_active
                            ? 'border-outline bg-white text-ink'
                            : 'border-dashed border-outline bg-canvas/70 text-ink-soft'
                        }`}
                      >
                        <span className={cat.is_active ? '' : 'line-through'}>{cat.name}</span>
                        {!cat.is_default && (
                          <span className="rounded-full bg-violet-50 px-1.5 py-0.5 text-[10px] font-semibold text-violet-accent">
                            Custom
                          </span>
                        )}
                        {canEdit && (
                          <button
                            type="button"
                            disabled={isBusy}
                            onClick={() => void handleToggleActive(cat)}
                            aria-label={
                              cat.is_active
                                ? `Hide ${cat.name} category`
                                : `Restore ${cat.name} category`
                            }
                            title={
                              cat.is_active
                                ? 'Hide category (keeps existing entries intact)'
                                : 'Restore category'
                            }
                            className="ml-0.5 rounded-full p-0.5 text-ink-soft transition hover:bg-canvas hover:text-ink disabled:opacity-40"
                          >
                            {isBusy ? (
                              <Loader2 className="h-3 w-3 animate-spin" aria-hidden="true" />
                            ) : cat.is_active ? (
                              <EyeOff className="h-3 w-3" aria-hidden="true" />
                            ) : (
                              <RotateCcw className="h-3 w-3" aria-hidden="true" />
                            )}
                          </button>
                        )}
                      </div>
                    )
                  })}
                </div>
              </div>
            ))}
          </div>
        )}
      </div>
    </article>
  )
}
