import 'dart:async';

import 'package:supabase_flutter/supabase_flutter.dart';

import 'local_snapshot.dart';
import 'perf_log.dart';
import '../models/finance_category.dart';

/// Data access for categories. Permissions are enforced by the database.
class CategoryService {
  CategoryService([SupabaseClient? client])
      : _client = client ?? Supabase.instance.client;

  final SupabaseClient _client;

  Future<List<FinanceCategory>> load(String householdId) async {
    final rows = await _client
        .from('categories')
        .select()
        .eq('household_id', householdId)
        .order('sort_order')
        .order('name');
    final list = [
      for (final row in rows)
        FinanceCategory.fromJson(Map<String, dynamic>.from(row)),
    ];
    remember(list);
    _hold(householdId, list);
    return list;
  }

  /// The lists read since the app was opened, by person and workspace, with
  /// when that was.
  static final Map<String, (DateTime, List<FinanceCategory>)> _held = {};

  String _heldKey(String householdId) =>
      '${_client.auth.currentUser?.id}/$householdId';

  void _hold(String householdId, List<FinanceCategory> list) {
    if (list.isNotEmpty) _held[_heldKey(householdId)] = (DateTime.now(), list);
  }

  /// The list read earlier, if there is one: no waiting at all.
  List<FinanceCategory>? inHand(String householdId) =>
      _held[_heldKey(householdId)]?.$2;

  /// For opening a form at once: the list at hand, else the one kept on the
  /// phone, and only when there is neither, the server's. A list that is not
  /// fresh is read again meanwhile, for the next time.
  Future<List<FinanceCategory>> quick(
    String householdId, {
    required bool canWrite,
  }) async {
    final held = _held[_heldKey(householdId)];
    if (held != null) {
      if (DateTime.now().difference(held.$1) > const Duration(minutes: 2)) {
        // Once, however often it is asked for meanwhile.
        _hold(householdId, held.$2);
        unawaited(loadOrSeed(householdId, canWrite: canWrite));
      }
      return held.$2;
    }
    final userId = _client.auth.currentUser?.id;
    final kept =
        userId == null ? null : await _kept(userId, 'categories.$householdId');
    if (kept == null) return loadOrSeed(householdId, canWrite: canWrite);
    if (inHand(householdId) == null) _hold(householdId, kept);
    unawaited(loadOrSeed(householdId, canWrite: canWrite));
    return kept;
  }

  /// Each category's icon key by its name (lower case), from the last load,
  /// so a list of entries can show the right icon for a category name.
  static final Map<String, String> iconKeyByName = {};

  static void remember(List<FinanceCategory> list) {
    for (final c in list) {
      final icon = c.icon;
      if (icon != null && icon.isNotEmpty) {
        iconKeyByName[c.name.trim().toLowerCase()] = icon;
      }
    }
  }

  /// Loads the workspace's categories. When there are none yet, people who can
  /// write add the default list and import the names already in use. Never
  /// throws: if the migration is not installed yet, the result is an empty
  /// list and the app falls back to free-text categories. Without a
  /// connection, the list from last time is used, after a few seconds at most.
  Future<List<FinanceCategory>> loadOrSeed(
    String householdId, {
    required bool canWrite,
  }) async {
    final userId = _client.auth.currentUser?.id;
    final name = 'categories.$householdId';
    final kept = userId == null ? null : await _kept(userId, name);
    try {
      var list = kept == null
          ? await load(householdId)
          : await load(householdId).timeout(const Duration(seconds: 4));
      if (list.isEmpty && canWrite) {
        await _client.rpc('ensure_categories',
            params: {'p_household_id': householdId});
        list = await load(householdId);
      }
      if (userId != null && list.isNotEmpty) {
        await const LocalSnapshot()
            .save(userId, name, [for (final c in list) c.toJson()]);
      }
      return list;
    } catch (failure) {
      noteProblem('category: loadOrSeed', failure);
      return kept ?? const [];
    }
  }

  static Future<List<FinanceCategory>?> _kept(
      String userId, String name) async {
    final rows = await const LocalSnapshot()
        .load(userId, name, maxAge: const Duration(days: 60));
    if (rows is! List || rows.isEmpty) return null;
    try {
      final list = [
        for (final row in rows)
          FinanceCategory.fromJson(Map<String, dynamic>.from(row as Map)),
      ];
      remember(list);
      return list;
    } catch (_) {
      return null;
    }
  }

  /// Adds any missing defaults and imports names used in transactions,
  /// budgets and recurring schedules. Returns how many were added.
  Future<int> addDefaultsAndImport(String householdId) async {
    final result = await _client
        .rpc('ensure_categories', params: {'p_household_id': householdId});
    return result is num ? result.toInt() : 0;
  }

  /// Creates a category. If the name already exists (even hidden), that one is
  /// returned, and shown again if it was hidden.
  Future<FinanceCategory> create({
    required String householdId,
    required String name,
    required String kind,
    String? groupName,
  }) async {
    final userId = _client.auth.currentUser!.id;
    try {
      final row = await _client
          .from('categories')
          .insert({
            'household_id': householdId,
            'name': name.trim(),
            'kind': kind,
            'group_name':
                (groupName ?? '').trim().isEmpty ? 'My categories' : groupName!.trim(),
            'created_by': userId,
          })
          .select()
          .single();
      final created =
          FinanceCategory.fromJson(Map<String, dynamic>.from(row));
      final held = inHand(householdId);
      if (held != null) _hold(householdId, [...held, created]);
      return created;
    } on PostgrestException catch (error) {
      if (error.code != '23505') rethrow;
      final existing = (await load(householdId)).firstWhere(
        (c) => c.kind == kind && categoryKey(c.name) == categoryKey(name),
      );
      if (!existing.isActive) await setActive(existing.id, true);
      return existing;
    }
  }

  Future<void> setActive(String id, bool active) async {
    await _client.from('categories').update({'is_active': active}).eq('id', id);
  }

  String describeError(Object error) {
    final text = error is PostgrestException ? error.message : error.toString();
    if (text.contains('categories') &&
        (text.contains('does not exist') || text.contains('schema cache'))) {
      return 'Categories are not set up on the database yet. '
          'Apply the 20261211000100_categories migration first.';
    }
    return text;
  }
}
