import { useQueryClient } from '@tanstack/react-query'
import {
  AlertCircle,
  ArrowDown,
  ArrowUp,
  Check,
  CheckCircle2,
  ChevronDown,
  ChevronRight,
  Eye,
  EyeOff,
  Loader2,
  Pencil,
  Plus,
  RefreshCw,
  RotateCcw,
  Search,
  Tag,
  X,
} from 'lucide-react'
import { useEffect, useId, useMemo, useState, type FormEvent } from 'react'
import { useAuth } from '../contexts/AuthContext'
import { useWorkspace, workspaceQueryKeys } from '../contexts/WorkspaceContext'
import { CATEGORY_ICON_CHOICES, CategoryIcon } from '../lib/categoryIcons'
import type { CategoryKind } from '../lib/database.types'
import { supabase } from '../lib/supabase'
import {
  categoriesOfKind,
  categoryKey,
  categoryNameExists,
  groupCategories,
  searchCategories,
  useWorkspaceCategories,
  type CategoryRow,
} from '../lib/workspaceData'

const KIND_TABS: { value: CategoryKind; label: string }[] = [
  { value: 'expense', label: 'Expense' },
  { value: 'income', label: 'Income' },
]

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
  const [searchQuery, setSearchQuery] = useState('')
  const [expandedGroups, setExpandedGroups] = useState<Set<string>>(() => new Set())
  const [addOpen, setAddOpen] = useState(false)
  const [newName, setNewName] = useState('')
  const [newGroup, setNewGroup] = useState('My categories')
  const [saving, setSaving] = useState(false)
  const [seeding, setSeeding] = useState(false)
  const [busyId, setBusyId] = useState<string | null>(null)
  const [editingId, setEditingId] = useState<string | null>(null)
  const [editGroup, setEditGroup] = useState('')
  const [editIcon, setEditIcon] = useState('tag')
  const [formError, setFormError] = useState<string | null>(null)
  const [notice, setNotice] = useState<{ tone: 'success' | 'error'; text: string } | null>(null)

  const categoriesQuery = useWorkspaceCategories(workspaceId, { autoSeed: canEdit })
  const allCategories = categoriesQuery.data ?? []

  const activeOnlyForKind = useMemo(
    () => categoriesOfKind(allCategories, activeKind),
    [allCategories, activeKind],
  )

  const allForKind = useMemo(
    () => categoriesOfKind(allCategories, activeKind, { includeHidden: true }),
    [allCategories, activeKind],
  )

  const hiddenCount = allForKind.length - activeOnlyForKind.length

  const visibleCategories = useMemo(
    () => searchCategories(showHidden ? allForKind : activeOnlyForKind, searchQuery),
    [allForKind, activeOnlyForKind, showHidden, searchQuery],
  )

  // Groups preserve display order (lowest sort_order per group), matching Flutter's groupCategories().
  const groupedCategories = useMemo(
    () => groupCategories(visibleCategories),
    [visibleCategories],
  )

  const groupSuggestions = useMemo(
    () => groupCategories(allForKind).map((g) => g.name),
    [allForKind],
  )

  // Default to expanding the first main category when switching kind/workspace or loading initially.
  useEffect(() => {
    setExpandedGroups((prev) => {
      const valid = new Set(groupSuggestions)
      const next = new Set(Array.from(prev).filter((name) => valid.has(name)))
      if (next.size === 0 && groupSuggestions.length > 0) {
        next.add(groupSuggestions[0])
      }
      return next
    })
  }, [activeKind, workspaceId, groupSuggestions])

  const isSearching = searchQuery.trim().length > 0
  const allExpanded =
    groupedCategories.length > 0 &&
    groupedCategories.every((group) => expandedGroups.has(group.name))

  const toggleGroup = (groupName: string) => {
    setExpandedGroups((prev) => {
      const next = new Set(prev)
      if (next.has(groupName)) next.delete(groupName)
      else next.add(groupName)
      return next
    })
  }

  const toggleAllGroups = () => {
    if (allExpanded) {
      setExpandedGroups(new Set())
    } else {
      setExpandedGroups(new Set(groupedCategories.map((g) => g.name)))
    }
  }

  const openAddInGroup = (groupName: string) => {
    setNewGroup(groupName)
    setNewName('')
    setFormError(null)
    setAddOpen(true)
    setExpandedGroups((prev) => new Set(prev).add(groupName))
  }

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
      setFormError('Enter a subcategory name.')
      return
    }
    if (trimmedName.length > 80) {
      setFormError('Category name must be 80 characters or fewer.')
      return
    }

    const trimmedGroup = newGroup.trim()
    if (trimmedGroup.length > 60) {
      setFormError('Main category name must be 60 characters or fewer.')
      return
    }
    const targetGroup = trimmedGroup || 'My categories'

    const existingLocal = allForKind.find(
      (cat) => categoryKey(cat.name) === categoryKey(trimmedName),
    )
    if (existingLocal && existingLocal.is_active) {
      setFormError(`"${existingLocal.name}" already exists.`)
      return
    }

    if (!existingLocal && categoryNameExists(allCategories, trimmedName, activeKind)) {
      setFormError('That category already exists. Check hidden categories too.')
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
      const groupToExpand = (existingLocal.group_name ?? '').trim() || 'Other'
      setExpandedGroups((prev) => new Set(prev).add(groupToExpand))
      setNewName('')
      setAddOpen(false)
      setNotice({
        tone: 'success',
        text: `Restored "${existingLocal.name}" under ${groupToExpand}.`,
      })
      setSaving(false)
      return
    }

    const { error } = await supabase.from('categories').insert({
      household_id: workspaceId,
      name: trimmedName,
      kind: activeKind,
      group_name: targetGroup,
      created_by: user.id,
    })

    if (error) {
      if (error.code === '23505') {
        const { data: rows } = await supabase
          .from('categories')
          .select('id, name, group_name, is_active')
          .eq('household_id', workspaceId)
          .eq('kind', activeKind)
        const match = (rows ?? []).find(
          (row) => categoryKey(row.name) === categoryKey(trimmedName),
        )
        if (match && !match.is_active) {
          await supabase.from('categories').update({ is_active: true }).eq('id', match.id)
          await invalidateCategories()
          const groupToExpand = (match.group_name ?? '').trim() || 'Other'
          setExpandedGroups((prev) => new Set(prev).add(groupToExpand))
          setNewName('')
          setAddOpen(false)
          setNotice({
            tone: 'success',
            text: `Restored "${match.name}" under ${groupToExpand}.`,
          })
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
    setExpandedGroups((prev) => new Set(prev).add(targetGroup))
    setNewName('')
    setAddOpen(false)
    setNotice({ tone: 'success', text: `Added "${trimmedName}" under ${targetGroup}.` })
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

  const startEditRow = (cat: CategoryRow) => {
    setEditingId(cat.id)
    setEditGroup((cat.group_name ?? '').trim() || 'Other')
    setEditIcon(cat.icon ?? 'tag')
    setNotice(null)
  }

  const handleSaveEdit = async (cat: CategoryRow) => {
    if (!supabase || !workspaceId || !canEdit || busyId) return
    const targetGroup = editGroup.trim() || 'Other'
    if (targetGroup.length > 60) {
      setNotice({ tone: 'error', text: 'Main category name must be 60 characters or fewer.' })
      return
    }
    setBusyId(cat.id)
    setNotice(null)
    try {
      const { error } = await supabase
        .from('categories')
        .update({ group_name: targetGroup, icon: editIcon })
        .eq('id', cat.id)
      if (error) {
        setNotice({ tone: 'error', text: describeCategoryError(error.message) })
        return
      }
      await invalidateCategories()
      setExpandedGroups((prev) => new Set(prev).add(targetGroup))
      setEditingId(null)
      setNotice({ tone: 'success', text: `Updated "${cat.name}".` })
    } catch (err) {
      setNotice({
        tone: 'error',
        text: err instanceof Error ? describeCategoryError(err.message) : 'Could not update category.',
      })
    } finally {
      setBusyId(null)
    }
  }

  const handleMove = async (items: CategoryRow[], index: number, direction: -1 | 1) => {
    const targetIndex = index + direction
    if (!supabase || !workspaceId || !canEdit || busyId) return
    if (targetIndex < 0 || targetIndex >= items.length) return
    const current = items[index]
    const neighbor = items[targetIndex]

    setBusyId(current.id)
    setNotice(null)
    try {
      const nextCurrentOrder =
        current.sort_order === neighbor.sort_order
          ? neighbor.sort_order + direction
          : neighbor.sort_order
      const nextNeighborOrder = current.sort_order

      const [resA, resB] = await Promise.all([
        supabase.from('categories').update({ sort_order: nextCurrentOrder }).eq('id', current.id),
        supabase.from('categories').update({ sort_order: nextNeighborOrder }).eq('id', neighbor.id),
      ])
      if (resA.error || resB.error) {
        setNotice({
          tone: 'error',
          text: describeCategoryError(resA.error?.message ?? resB.error?.message ?? 'Could not reorder.'),
        })
        return
      }
      await invalidateCategories()
    } catch (err) {
      setNotice({
        tone: 'error',
        text: err instanceof Error ? describeCategoryError(err.message) : 'Could not reorder categories.',
      })
    } finally {
      setBusyId(null)
    }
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
              Subcategories are grouped under main categories for{' '}
              {activeWorkspace?.name ?? 'this workspace'}. Categories are hidden rather than
              deleted so past transactions and budgets stay intact.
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
                setAddOpen((prev) => {
                  const next = !prev
                  if (next && !newGroup.trim()) setNewGroup('My categories')
                  return next
                })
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
                Subcategory name ({activeKind})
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
                Main category (group)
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

          {groupSuggestions.length > 0 && (
            <div className="flex flex-wrap gap-1.5">
              {groupSuggestions.map((group) => {
                const isSelected = categoryKey(newGroup) === categoryKey(group)
                return (
                  <button
                    key={group}
                    type="button"
                    onClick={() => setNewGroup(group)}
                    className={`rounded-full px-2.5 py-1 text-[11px] font-semibold transition ${
                      isSelected
                        ? 'bg-violet-accent text-white'
                        : 'border border-outline bg-white text-ink-soft hover:border-violet-300 hover:text-ink'
                    }`}
                  >
                    {group}
                  </button>
                )
              })}
            </div>
          )}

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

      {/* Kind tabs, Search, Show hidden, and Expand/Collapse */}
      <div className="mt-5 space-y-3 border-t border-outline pt-4">
        <div className="flex flex-wrap items-center justify-between gap-3">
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

          <div className="flex flex-wrap items-center gap-2">
            {(hiddenCount > 0 || showHidden) && (
              <button
                type="button"
                onClick={() => setShowHidden((prev) => !prev)}
                className={`inline-flex items-center gap-1.5 rounded-full border px-3 py-1.5 text-xs font-semibold transition ${
                  showHidden
                    ? 'border-violet-300 bg-violet-50 text-violet-accent'
                    : 'border-outline bg-white text-ink-soft hover:border-violet-300 hover:text-ink'
                }`}
              >
                {showHidden ? (
                  <EyeOff className="h-3.5 w-3.5" aria-hidden="true" />
                ) : (
                  <Eye className="h-3.5 w-3.5" aria-hidden="true" />
                )}
                <span>Show hidden ({hiddenCount})</span>
              </button>
            )}

            {groupedCategories.length > 1 && !isSearching && (
              <button
                type="button"
                onClick={toggleAllGroups}
                className="rounded-full border border-outline bg-white px-3 py-1.5 text-xs font-semibold text-ink-soft transition hover:border-violet-300 hover:text-ink"
              >
                {allExpanded ? 'Collapse all' : 'Expand all'}
              </button>
            )}
          </div>
        </div>

        <div className="flex items-center gap-2 rounded-2xl border border-input-border bg-white px-3.5 py-2 focus-within:border-violet-accent focus-within:ring-2 focus-within:ring-violet-accent/15">
          <Search className="h-4 w-4 shrink-0 text-ink-soft" aria-hidden="true" />
          <input
            type="text"
            value={searchQuery}
            onChange={(event) => setSearchQuery(event.target.value)}
            placeholder="Search main categories or subcategories"
            aria-label="Search categories"
            className="w-full min-w-0 bg-transparent text-sm text-ink outline-none placeholder:text-[#8f8db4]"
          />
          {searchQuery && (
            <button
              type="button"
              onClick={() => setSearchQuery('')}
              aria-label="Clear search"
              className="rounded-full p-0.5 text-ink-soft hover:bg-canvas hover:text-ink"
            >
              <X className="h-4 w-4" aria-hidden="true" />
            </button>
          )}
        </div>
      </div>

      {/* Expandable Main Category -> nested Subcategory list */}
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
            {isSearching
              ? `No ${activeKind} categories match "${searchQuery.trim()}".`
              : `No ${activeKind} categories yet.${canEdit ? ' Use “Load defaults” or “Add category” to get started.' : ''}`}
          </div>
        ) : (
          <div className="space-y-2.5">
            {groupedCategories.map((group) => {
              const isExpanded = isSearching || expandedGroups.has(group.name)
              const groupHiddenCount = group.items.filter((item) => !item.is_active).length
              return (
                <div
                  key={group.name}
                  className="overflow-hidden rounded-2xl border border-outline bg-white"
                >
                  <div className="flex items-center justify-between gap-2 bg-canvas/45 px-4 py-2.5">
                    <button
                      type="button"
                      aria-expanded={isExpanded}
                      onClick={() => toggleGroup(group.name)}
                      className="flex min-w-0 flex-1 items-center gap-2 text-left"
                    >
                      {isExpanded ? (
                        <ChevronDown className="h-4 w-4 shrink-0 text-violet-accent" aria-hidden="true" />
                      ) : (
                        <ChevronRight className="h-4 w-4 shrink-0 text-ink-soft" aria-hidden="true" />
                      )}
                      <span className="truncate text-sm font-semibold text-ink">
                        {group.name}
                      </span>
                      <span className="shrink-0 rounded-full border border-outline bg-white px-2 py-0.5 text-[11px] font-semibold text-ink-soft tabular-nums">
                        {group.items.length}
                      </span>
                      {groupHiddenCount > 0 && (
                        <span className="shrink-0 rounded-full bg-slate-100 px-2 py-0.5 text-[10px] font-semibold text-ink-soft">
                          {groupHiddenCount} hidden
                        </span>
                      )}
                    </button>

                    {canEdit && (
                      <button
                        type="button"
                        onClick={() => openAddInGroup(group.name)}
                        aria-label={`Add subcategory under ${group.name}`}
                        className="inline-flex shrink-0 items-center gap-1 rounded-full border border-outline bg-white px-2.5 py-1 text-[11px] font-semibold text-ink-soft transition hover:border-violet-300 hover:text-violet-accent"
                      >
                        <Plus className="h-3 w-3" aria-hidden="true" />
                        <span>Add</span>
                      </button>
                    )}
                  </div>

                  {isExpanded && (
                    <ul className="divide-y divide-outline/80 border-t border-outline/80 pl-4 sm:pl-6">
                      {group.items.map((cat, idx) => {
                        const isBusy = busyId === cat.id
                        const isEditing = editingId === cat.id
                        return (
                          <li key={cat.id} className="py-2.5 pr-4 pl-2">
                            <div className="flex items-center justify-between gap-3">
                              <div className="flex min-w-0 flex-wrap items-center gap-2.5">
                                <span className="flex h-7 w-7 shrink-0 items-center justify-center rounded-xl bg-violet-50 text-violet-accent">
                                  <CategoryIcon name={cat.icon} className="h-3.5 w-3.5" />
                                </span>
                                <span
                                  className={`truncate text-sm ${
                                    cat.is_active
                                      ? 'font-medium text-ink'
                                      : 'text-ink-soft line-through'
                                  }`}
                                >
                                  {cat.name}
                                </span>
                                {!cat.is_default && (
                                  <span className="rounded-full bg-violet-50 px-2 py-0.5 text-[10px] font-semibold text-violet-accent">
                                    Custom
                                  </span>
                                )}
                                {!cat.is_active && (
                                  <span className="rounded-full bg-canvas px-2 py-0.5 text-[10px] font-semibold text-ink-soft">
                                    Hidden
                                  </span>
                                )}
                              </div>

                              {canEdit && (
                                <div className="flex shrink-0 items-center gap-1">
                                  <button
                                    type="button"
                                    disabled={isBusy || idx === 0}
                                    onClick={() => void handleMove(group.items, idx, -1)}
                                    title="Move up"
                                    aria-label={`Move ${cat.name} up`}
                                    className="rounded-lg border border-outline bg-white p-1 text-ink-soft transition hover:border-violet-300 hover:text-ink disabled:opacity-30"
                                  >
                                    <ArrowUp className="h-3 w-3" aria-hidden="true" />
                                  </button>
                                  <button
                                    type="button"
                                    disabled={isBusy || idx === group.items.length - 1}
                                    onClick={() => void handleMove(group.items, idx, 1)}
                                    title="Move down"
                                    aria-label={`Move ${cat.name} down`}
                                    className="rounded-lg border border-outline bg-white p-1 text-ink-soft transition hover:border-violet-300 hover:text-ink disabled:opacity-30"
                                  >
                                    <ArrowDown className="h-3 w-3" aria-hidden="true" />
                                  </button>
                                  <button
                                    type="button"
                                    disabled={isBusy}
                                    onClick={() =>
                                      isEditing ? setEditingId(null) : startEditRow(cat)
                                    }
                                    title="Edit group and icon"
                                    aria-label={`Edit ${cat.name}`}
                                    className={`rounded-lg border p-1 transition disabled:opacity-40 ${
                                      isEditing
                                        ? 'border-violet-300 bg-violet-50 text-violet-accent'
                                        : 'border-outline bg-white text-ink-soft hover:border-violet-300 hover:text-ink'
                                    }`}
                                  >
                                    <Pencil className="h-3 w-3" aria-hidden="true" />
                                  </button>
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
                                    className={`inline-flex shrink-0 items-center gap-1 rounded-full border px-2.5 py-1 text-[11px] font-semibold transition disabled:opacity-40 ${
                                      cat.is_active
                                        ? 'border-outline bg-white text-ink-soft hover:border-slate-300 hover:bg-canvas hover:text-ink'
                                        : 'border-violet-200 bg-violet-50 text-violet-accent hover:bg-violet-100'
                                    }`}
                                  >
                                    {isBusy ? (
                                      <Loader2 className="h-3 w-3 animate-spin" aria-hidden="true" />
                                    ) : cat.is_active ? (
                                      <EyeOff className="h-3 w-3" aria-hidden="true" />
                                    ) : (
                                      <RotateCcw className="h-3 w-3" aria-hidden="true" />
                                    )}
                                    <span>{cat.is_active ? 'Hide' : 'Restore'}</span>
                                  </button>
                                </div>
                              )}
                            </div>

                            {isEditing && canEdit && (
                              <div className="mt-2.5 space-y-2.5 rounded-xl border border-violet-200 bg-violet-50/40 p-3">
                                <div className="flex flex-wrap items-center gap-2">
                                  <input
                                    type="text"
                                    list={groupListId}
                                    maxLength={60}
                                    value={editGroup}
                                    onChange={(e) => setEditGroup(e.target.value)}
                                    placeholder="Main category group"
                                    aria-label="Edit main category group"
                                    className="input-surface min-w-[180px] flex-1 py-1.5 text-xs"
                                    disabled={isBusy}
                                  />
                                  <button
                                    type="button"
                                    disabled={isBusy}
                                    onClick={() => void handleSaveEdit(cat)}
                                    className="btn-gradient inline-flex items-center gap-1 rounded-full px-3 py-1.5 text-xs font-semibold disabled:opacity-60"
                                  >
                                    {isBusy ? (
                                      <Loader2 className="h-3 w-3 animate-spin" />
                                    ) : (
                                      <Check className="h-3 w-3" />
                                    )}
                                    <span>Save</span>
                                  </button>
                                  <button
                                    type="button"
                                    disabled={isBusy}
                                    onClick={() => setEditingId(null)}
                                    className="rounded-full border border-outline bg-white px-2.5 py-1.5 text-xs font-semibold text-ink-soft"
                                  >
                                    Cancel
                                  </button>
                                </div>
                                <div>
                                  <p className="mb-1.5 text-[10px] font-bold uppercase tracking-[0.06em] text-ink-soft">
                                    Icon
                                  </p>
                                  <div className="flex flex-wrap gap-1.5">
                                    {CATEGORY_ICON_CHOICES.map((choice) => {
                                      const selected = editIcon === choice.key
                                      return (
                                        <button
                                          key={choice.key}
                                          type="button"
                                          title={choice.label}
                                          onClick={() => setEditIcon(choice.key)}
                                          className={`flex h-7 w-7 items-center justify-center rounded-lg border transition ${
                                            selected
                                              ? 'border-violet-accent bg-violet-accent text-white'
                                              : 'border-outline bg-white text-ink-soft hover:border-violet-300 hover:text-ink'
                                          }`}
                                        >
                                          <CategoryIcon name={choice.key} className="h-3.5 w-3.5" />
                                        </button>
                                      )
                                    })}
                                  </div>
                                </div>
                              </div>
                            )}
                          </li>
                        )
                      })}
                    </ul>
                  )}
                </div>
              )
            })}
          </div>
        )}
      </div>
    </article>
  )
}
