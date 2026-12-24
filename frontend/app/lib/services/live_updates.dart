import 'dart:async';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:supabase_flutter/supabase_flutter.dart';

import 'perf_log.dart';

/// Notices when someone else in the Family Workspace adds or changes entries
/// or accounts, so that Home can load the new figures by itself.
///
/// The database only tells each person about rows they may read. When the
/// connection was lost for a while, the figures are loaded again once it is
/// back, because what happened in between is not repeated.
class LiveUpdates {
  LiveUpdates._();

  static final LiveUpdates instance = LiveUpdates._();

  /// Goes up when there is something new.
  final ValueNotifier<int> changes = ValueNotifier(0);

  RealtimeChannel? _channel;
  String? _watching;
  Timer? _wait;

  SupabaseClient get _client => Supabase.instance.client;

  /// Follows this workspace; null follows none (a Personal Workspace has
  /// nobody else in it).
  void watch(String? workspaceId) {
    if (workspaceId == _watching) return;
    stop();
    if (workspaceId == null) return;
    _watching = workspaceId;
    try {
      final filter = PostgresChangeFilter(
        type: PostgresChangeFilterType.eq,
        column: 'household_id',
        value: workspaceId,
      );
      var connected = false;
      _channel = _client
          .channel('workspace-$workspaceId')
          .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'transactions',
            filter: filter,
            callback: _onTransaction,
          )
          .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'accounts',
            filter: filter,
            callback: (_) => _changed(),
          )
          .subscribe((status, error) {
        if (_watching != workspaceId) return;
        if (status == RealtimeSubscribeStatus.subscribed) {
          if (connected) _changed();
          connected = true;
        } else if (error != null) {
          noteProblem('live updates: $status', error);
        }
      });
    } catch (error) {
      // Pulling down to refresh still works.
      noteProblem('live updates: watch', error);
    }
  }

  void _onTransaction(PostgresChangePayload payload) {
    // This phone already shows what this person just added.
    final own = payload.eventType == PostgresChangeEvent.insert &&
        payload.newRecord['created_by']?.toString() ==
            _client.auth.currentUser?.id;
    if (!own) _changed();
  }

  /// Several at once, as from a statement import, count as one.
  void _changed() {
    if (_wait?.isActive ?? false) return;
    _wait = Timer(const Duration(seconds: 2), () => changes.value++);
  }

  void stop() {
    _wait?.cancel();
    _watching = null;
    final channel = _channel;
    _channel = null;
    if (channel == null) return;
    unawaited(_client.removeChannel(channel).then((_) {}, onError: (Object e) {
      noteProblem('live updates: stop', e);
    }));
  }
}
