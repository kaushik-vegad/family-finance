import type { SupabaseClient } from '@supabase/supabase-js'
import type { Database } from './database.types'

/**
 * Shared transaction & member read helpers ported from
 * frontend/app/lib/services/transaction_queries.dart.
 */

const ROWS_PER_PAGE = 1000

export async function fetchAllPages<T>(
  page: (from: number, to: number) => Promise<T[]>,
): Promise<T[]> {
  const all: T[] = []
  let from = 0
  while (true) {
    const rows = await page(from, from + ROWS_PER_PAGE - 1)
    all.push(...rows)
    if (rows.length < ROWS_PER_PAGE) break
    from += ROWS_PER_PAGE
  }
  return all
}

export async function fetchReversalRows(
  client: SupabaseClient<Database>,
  householdId: string,
): Promise<{ id: string; reversal_of_id: string | null }[]> {
  return fetchAllPages(async (from, to) => {
    const { data, error } = await client
      .from('transactions')
      .select('id, reversal_of_id')
      .eq('household_id', householdId)
      .not('reversal_of_id', 'is', null)
      .order('id')
      .range(from, to)
    if (error) throw error
    return data ?? []
  })
}

export async function fetchReversedIds(
  client: SupabaseClient<Database>,
  householdId: string,
): Promise<Set<string>> {
  const rows = await fetchReversalRows(client, householdId)
  const ids = new Set<string>()
  for (const row of rows) {
    if (row.reversal_of_id) ids.add(row.reversal_of_id)
  }
  return ids
}

export async function fetchMemberNames(
  client: SupabaseClient<Database>,
  householdId: string,
): Promise<Record<string, string>> {
  try {
    const { data, error } = await client.rpc('household_member_names', {
      p_household_id: householdId,
    })
    if (error) return {}
    const names: Record<string, string> = {}
    for (const row of data ?? []) {
      const id = row.user_id?.toString()
      const name = row.display_name?.toString().trim() ?? ''
      if (id && name) names[id] = name
    }
    return names
  } catch {
    return {}
  }
}
