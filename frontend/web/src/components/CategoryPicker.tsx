import { useQueryClient } from '@tanstack/react-query'
import {
  ArrowLeft,
  Check,
  ChevronDown,
  ChevronRight,
  Loader2,
  Plus,
  Search,
  X,
} from 'lucide-react'
import { useEffect, useMemo, useState } from 'react'
import { workspaceQueryKeys } from '../contexts/WorkspaceContext'
import type { CategoryKind } from '../lib/database.types'
import { supabase } from '../lib/supabase'
import {
  categoryKey,
  findCategoryGroup,
  groupCategories,
  searchCategories,
  type CategoryRow,
} from '../lib/workspaceData'

interface CategoryPickerProps {
  id?: string
  categories: CategoryRow[]
  kind: CategoryKind
  value: string
  onChange: (name: string) => void
  suggestedNames?: string[]
  canCreate?: boolean
  workspaceId?: string
  userId?: string
  placeholder?: string
}

/**
 * Reusable 2-step Main Category -> Subcategory picker matching Flutter's
 * CategoryField / _CategoryPickerDialog in frontend/app/lib/widgets/category_field.dart.
 *
 * Transactions and budgets continue to store only the plain subcategory `name`
 * string so SpendPage and BudgetPage grouping keep working unchanged.
 */
export function CategoryPicker({
  id,
  categories,
  kind,
  value,
  onChange,
  suggestedNames = [],
  canCreate = false,
  workspaceId,
  userId,
  placeholder = 'Choose a category',
}: CategoryPickerProps) {
  const queryClient = useQueryClient()

  const [open, setOpen] = useState(false)
  const [selectedGroup, setSelectedGroup] = useState<string | null>(null)
  const [query, setQuery] = useState('')
  const [creating, setCreating] = useState(false)
  const [createError, setCreateError] = useState<string | null>(null)

  // Reset navigation state when kind switches (e.g., Expense <-> Income).
  useEffect(() => {
    setSelectedGroup(null)
    setQuery('')
    setCreateError(null)
  }, [kind])

  const selectedKey = categoryKey(value)
  const selectedGroupLabel = useMemo(
    () => findCategoryGroup(categories, value),
    [categories, value],
  )

  // Compact row of up to 6 quick-pick chips (with current choice promoted first, matching Flutter).
  const quickChips = useMemo(() => {
    const byKey = new Map<string, string>()
    for (const c of categories) {
      byKey.set(categoryKey(c.name), c.name)
    }

    const picked: string[] = []
    const seen = new Set<string>()
    const add = (name: string) => {
      const key = categoryKey(name)
      if (!key || seen.has(key)) return
      seen.add(key)
      picked.push(name)
    }

    for (const name of suggestedNames) {
      const canonical = byKey.get(categoryKey(name))
      if (canonical) add(canonical)
      if (picked.length >= 6) break
    }
    if (picked.length < 6) {
      for (const c of categories) {
        add(c.name)
        if (picked.length >= 6) break
      }
    }

    const trimmedValue = value.trim()
    if (trimmedValue && !picked.some((p) => categoryKey(p) === selectedKey)) {
      if (picked.length >= 6) picked.pop()
      picked.unshift(trimmedValue)
    }
    return picked
  }, [categories, suggestedNames, value, selectedKey])

  const typed = query.trim()
  const searching = typed.length > 0

  const allGroups = useMemo(() => groupCategories(categories), [categories])
  const filteredGroups = useMemo(
    () => groupCategories(searching ? searchCategories(categories, typed) : categories),
    [categories, searching, typed],
  )

  const activeGroup = useMemo(
    () => (selectedGroup ? allGroups.find((g) => g.name === selectedGroup) ?? null : null),
    [allGroups, selectedGroup],
  )

  const canAddTyped =
    searching &&
    typed.length <= 80 &&
    !categories.some((c) => categoryKey(c.name) === categoryKey(typed))

  const handleSelect = (name: string) => {
    onChange(name)
    setOpen(false)
    setSelectedGroup(null)
    setQuery('')
    setCreateError(null)
  }

  const handleAddTyped = async () => {
    if (!canAddTyped || creating) return

    // If Supabase creation is unavailable (viewer or unseeded), still allow using the text label.
    if (!canCreate || !supabase || !workspaceId || !userId) {
      handleSelect(typed)
      return
    }

    setCreating(true)
    setCreateError(null)
    const groupName = selectedGroup ?? 'My categories'

    const { data, error } = await supabase
      .from('categories')
      .insert({
        household_id: workspaceId,
        name: typed,
        kind,
        group_name: groupName,
        created_by: userId,
      })
      .select('name')
      .single()

    if (error) {
      if (error.code === '23505') {
        const { data: rows } = await supabase
          .from('categories')
          .select('id, name, is_active')
          .eq('household_id', workspaceId)
          .eq('kind', kind)
        const existing = (rows ?? []).find((r) => categoryKey(r.name) === categoryKey(typed))
        if (existing) {
          if (!existing.is_active) {
            await supabase.from('categories').update({ is_active: true }).eq('id', existing.id)
          }
          await queryClient.invalidateQueries({
            queryKey: workspaceQueryKeys.categories(workspaceId),
          })
          setCreating(false)
          handleSelect(existing.name)
          return
        }
      }
      // If table/migration isn't available yet, gracefully fall back to plain text category.
      const lower = error.message.toLowerCase()
      if (lower.includes('categories') && (lower.includes('does not exist') || lower.includes('schema cache'))) {
        setCreating(false)
        handleSelect(typed)
        return
      }
      setCreateError(error.message)
      setCreating(false)
      return
    }

    await queryClient.invalidateQueries({
      queryKey: workspaceQueryKeys.categories(workspaceId),
    })
    setCreating(false)
    handleSelect(data?.name ?? typed)
  }

  return (
    <div className="space-y-2">
      {/* Compact quick-pick chips (max 6) */}
      {quickChips.length > 0 && (
        <div className="flex flex-wrap gap-1.5">
          {quickChips.map((name) => {
            const isSelected = categoryKey(name) === selectedKey
            return (
              <button
                key={name}
                type="button"
                onClick={() => handleSelect(name)}
                className={`rounded-full px-2.5 py-1 text-[11px] font-semibold transition ${
                  isSelected
                    ? 'bg-violet-accent text-white shadow-xs'
                    : 'border border-outline bg-white text-ink-soft hover:border-violet-300 hover:text-ink'
                }`}
              >
                {name}
              </button>
            )
          })}
        </div>
      )}

      {/* Selected value trigger */}
      <button
        id={id}
        type="button"
        aria-expanded={open}
        onClick={() => {
          setOpen((prev) => !prev)
          setCreateError(null)
        }}
        className="input-surface flex items-center justify-between gap-2 text-left"
      >
        <span className="flex min-w-0 items-center gap-1.5 truncate">
          {value.trim() ? (
            <>
              {selectedGroupLabel && (
                <>
                  <span className="shrink-0 text-xs font-medium text-ink-soft">
                    {selectedGroupLabel}
                  </span>
                  <ChevronRight className="h-3.5 w-3.5 shrink-0 text-ink-soft/70" aria-hidden="true" />
                </>
              )}
              <span className="truncate font-semibold text-ink">{value.trim()}</span>
            </>
          ) : (
            <span className="text-[#8f8db4]">{placeholder}</span>
          )}
        </span>
        <ChevronDown
          className={`h-4 w-4 shrink-0 text-ink-soft transition-transform ${open ? 'rotate-180' : ''}`}
          aria-hidden="true"
        />
      </button>

      {/* Inline 2-step Main Category -> Subcategory panel */}
      {open && (
        <div className="overflow-hidden rounded-2xl border border-input-border bg-white shadow-md">
          {/* Header with optional Back button when inside a Main Category */}
          <div className="flex items-center gap-2 border-b border-outline bg-canvas/50 px-3 py-2">
            {selectedGroup && !searching && (
              <button
                type="button"
                onClick={() => {
                  setSelectedGroup(null)
                  setCreateError(null)
                }}
                aria-label="Back to main categories"
                className="inline-flex items-center gap-1 rounded-lg px-1.5 py-1 text-xs font-semibold text-violet-accent transition hover:bg-violet-50"
              >
                <ArrowLeft className="h-3.5 w-3.5" aria-hidden="true" />
                <span>All</span>
              </button>
            )}
            <span className="min-w-0 flex-1 truncate text-xs font-bold tracking-[0.04em] text-ink uppercase">
              {searching
                ? 'Search results'
                : selectedGroup
                  ? selectedGroup
                  : 'Main categories'}
            </span>
            <button
              type="button"
              onClick={() => setOpen(false)}
              aria-label="Close category picker"
              className="rounded-lg p-1 text-ink-soft transition hover:bg-canvas hover:text-ink"
            >
              <X className="h-3.5 w-3.5" aria-hidden="true" />
            </button>
          </div>

          {/* Search box */}
          <div className="border-b border-outline px-3 py-2">
            <div className="flex items-center gap-2 rounded-xl border border-outline bg-canvas/40 px-2.5 py-1.5 focus-within:border-violet-accent focus-within:bg-white">
              <Search className="h-3.5 w-3.5 shrink-0 text-ink-soft" aria-hidden="true" />
              <input
                type="text"
                autoFocus
                maxLength={80}
                value={query}
                onChange={(event) => {
                  setQuery(event.target.value)
                  if (createError) setCreateError(null)
                }}
                placeholder={
                  selectedGroup
                    ? `Search, or add new in ${selectedGroup}`
                    : 'Search, or type a new category'
                }
                className="w-full min-w-0 bg-transparent text-xs text-ink outline-none placeholder:text-[#8f8db4]"
              />
              {query && (
                <button
                  type="button"
                  onClick={() => setQuery('')}
                  aria-label="Clear search"
                  className="text-ink-soft hover:text-ink"
                >
                  <X className="h-3.5 w-3.5" aria-hidden="true" />
                </button>
              )}
            </div>
            {createError && (
              <p className="mt-1.5 text-[11px] font-medium text-negative">{createError}</p>
            )}
          </div>

          {/* Scrollable picker body */}
          <div className="max-h-60 overflow-y-auto p-1.5">
            {searching ? (
              <div className="space-y-1">
                {canAddTyped && (
                  <button
                    type="button"
                    disabled={creating}
                    onClick={() => void handleAddTyped()}
                    className="flex w-full items-center gap-2 rounded-xl px-2.5 py-2 text-left text-xs font-semibold text-violet-accent transition hover:bg-violet-50 disabled:opacity-50"
                  >
                    {creating ? (
                      <Loader2 className="h-3.5 w-3.5 shrink-0 animate-spin" aria-hidden="true" />
                    ) : (
                      <Plus className="h-3.5 w-3.5 shrink-0" aria-hidden="true" />
                    )}
                    <span className="truncate">
                      {canCreate ? 'Add' : 'Use'} “{typed}”
                      {selectedGroup ? ` under ${selectedGroup}` : ''}
                    </span>
                  </button>
                )}

                {filteredGroups.length === 0 && !canAddTyped ? (
                  <p className="px-3 py-4 text-center text-xs text-ink-soft">
                    No matching category.
                  </p>
                ) : (
                  filteredGroups.map((group) => (
                    <div key={group.name} className="pt-1">
                      <p className="px-2.5 pb-1 text-[10px] font-extrabold tracking-[0.08em] text-ink-soft uppercase">
                        {group.name}
                      </p>
                      {group.items.map((item) => {
                        const isSelected = categoryKey(item.name) === selectedKey
                        return (
                          <button
                            key={item.id}
                            type="button"
                            onClick={() => handleSelect(item.name)}
                            className={`flex w-full items-center justify-between gap-2 rounded-xl px-2.5 py-2 text-left text-xs transition ${
                              isSelected
                                ? 'bg-violet-50 font-semibold text-violet-accent'
                                : 'text-ink hover:bg-canvas/70'
                            }`}
                          >
                            <span className="truncate">{item.name}</span>
                            {isSelected && <Check className="h-3.5 w-3.5 shrink-0" aria-hidden="true" />}
                          </button>
                        )
                      })}
                    </div>
                  ))
                )}
              </div>
            ) : !selectedGroup ? (
              /* Step 1: Main Categories list */
              allGroups.length === 0 ? (
                <p className="px-3 py-4 text-center text-xs text-ink-soft">
                  No categories yet. Type a name above to add one.
                </p>
              ) : (
                <div className="space-y-0.5">
                  {allGroups.map((group) => {
                    const hasSelected = group.items.some(
                      (item) => categoryKey(item.name) === selectedKey,
                    )
                    const preview =
                      group.items
                        .slice(0, 3)
                        .map((item) => item.name)
                        .join(', ') + (group.items.length > 3 ? '…' : '')
                    return (
                      <button
                        key={group.name}
                        type="button"
                        onClick={() => {
                          setSelectedGroup(group.name)
                          setCreateError(null)
                        }}
                        className={`flex w-full items-center justify-between gap-3 rounded-xl px-2.5 py-2 text-left transition ${
                          hasSelected ? 'bg-violet-50/70' : 'hover:bg-canvas/70'
                        }`}
                      >
                        <div className="min-w-0 flex-1">
                          <p className="truncate text-xs font-semibold text-ink">{group.name}</p>
                          <p className="truncate text-[11px] text-ink-soft">{preview}</p>
                        </div>
                        <div className="flex shrink-0 items-center gap-1.5 text-ink-soft">
                          {hasSelected && (
                            <Check className="h-3.5 w-3.5 text-violet-accent" aria-hidden="true" />
                          )}
                          <span className="rounded-full bg-canvas px-1.5 py-0.5 text-[10px] font-semibold tabular-nums">
                            {group.items.length}
                          </span>
                          <ChevronRight className="h-3.5 w-3.5" aria-hidden="true" />
                        </div>
                      </button>
                    )
                  })}
                </div>
              )
            ) : (
              /* Step 2: Subcategories in the chosen Main Category */
              <div className="space-y-0.5">
                {(activeGroup?.items ?? []).map((item) => {
                  const isSelected = categoryKey(item.name) === selectedKey
                  return (
                    <button
                      key={item.id}
                      type="button"
                      onClick={() => handleSelect(item.name)}
                      className={`flex w-full items-center justify-between gap-2 rounded-xl px-2.5 py-2 text-left text-xs transition ${
                        isSelected
                          ? 'bg-violet-50 font-semibold text-violet-accent'
                          : 'text-ink hover:bg-canvas/70'
                      }`}
                    >
                      <span className="truncate">{item.name}</span>
                      {isSelected && <Check className="h-3.5 w-3.5 shrink-0" aria-hidden="true" />}
                    </button>
                  )
                })}
                {canCreate && (
                  <p className="px-2.5 pt-2 pb-1 text-[11px] text-ink-soft">
                    Type a new name in the search box above to add it under{' '}
                    <span className="font-semibold text-ink">{selectedGroup}</span>.
                  </p>
                )}
              </div>
            )}
          </div>
        </div>
      )}
    </div>
  )
}
