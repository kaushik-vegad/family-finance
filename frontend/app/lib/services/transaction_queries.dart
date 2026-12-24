// Reads that several screens need, in one place.
//
// The database returns at most 1000 rows to one request, whatever limit is
// asked for, so anything that can grow has to be read a page at a time.

import 'package:supabase_flutter/supabase_flutter.dart';

import 'perf_log.dart';

const _rowsPerPage = 1000;

/// Reads every page. [page] must order by something unique (end with `id`),
/// or a row could come twice and another not at all.
Future<List<Map<String, dynamic>>> fetchAllPages(
  Future<List<Map<String, dynamic>>> Function(int from, int to) page,
) async {
  final all = <Map<String, dynamic>>[];
  var from = 0;
  while (true) {
    final rows = await page(from, from + _rowsPerPage - 1);
    all.addAll(rows);
    if (rows.length < _rowsPerPage) break;
    from += _rowsPerPage;
  }
  return all;
}

/// Every reversal in the workspace, as `{reversal_of_id: ...}` rows.
///
/// Not limited to one type: reversing an expense writes an income row, so a
/// query for expenses alone never sees that they were reversed.
Future<List<Map<String, dynamic>>> fetchReversalRows(
  SupabaseClient client,
  String householdId,
) =>
    fetchAllPages((from, to) async => List<Map<String, dynamic>>.from(
        await client
            .from('transactions')
            .select('id, reversal_of_id')
            .eq('household_id', householdId)
            .not('reversal_of_id', 'is', null)
            .order('id')
            .range(from, to)));

/// The ids of the entries that have been reversed.
Future<Set<String>> fetchReversedIds(
  SupabaseClient client,
  String householdId,
) async =>
    {
      for (final row in await fetchReversalRows(client, householdId))
        if (row['reversal_of_id'] != null) row['reversal_of_id'].toString(),
    };

/// Display names of the people in a workspace, by user id. Empty when they
/// cannot be read, for example before migration 20261228000100.
Future<Map<String, String>> fetchMemberNames(
  SupabaseClient client,
  String householdId,
) async {
  try {
    final rows = await client.rpc('household_member_names',
        params: {'p_household_id': householdId});
    final names = <String, String>{};
    for (final row in rows as List) {
      final id = (row as Map)['user_id']?.toString();
      final name = row['display_name']?.toString().trim() ?? '';
      if (id != null && name.isNotEmpty) names[id] = name;
    }
    return names;
  } catch (failure) {
    noteProblem('workspace: member names', failure);
    return const {};
  }
}
