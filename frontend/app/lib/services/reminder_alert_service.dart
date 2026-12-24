import 'dart:convert';

import 'package:flutter/foundation.dart'
    show TargetPlatform, ValueNotifier, defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/cash_forecast.dart' show forecastDate;
import '../models/money_format.dart';
import '../models/reminder_alerts.dart';
import '../models/reminders.dart';
import 'app_lock_service.dart';
import 'perf_log.dart';
import 'reminder_service.dart';

/// Hands the coming month's reminders to the phone, which shows them in the
/// morning whether or not the app is open. Android only. Nothing is sent to a
/// server; every time the app loads its figures the list is replaced.
class ReminderAlertService {
  ReminderAlertService._();

  static final ReminderAlertService instance = ReminderAlertService._();

  static const _channel = MethodChannel('family_finance/reminders');
  static const _hourKey = 'reminder_alerts.hour';
  static const _offeredKey = 'reminder_alerts.offered';

  /// The hour they are shown at; null when they are off.
  final ValueNotifier<int?> hour = ValueNotifier(null);

  bool get supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// What is known about each workspace, and which ones there are.
  final Map<String, ReminderData> _data = {};
  Set<String> _workspaces = const {};

  /// Goes up with every change, so that a slower, older one stops.
  int _round = 0;

  bool _read = false;

  Future<SharedPreferences> _prefs() async {
    final prefs = await SharedPreferences.getInstance();
    if (!_read) {
      _read = true;
      hour.value = prefs.getInt(_hourKey);
    }
    return prefs;
  }

  /// Reads the setting. Call before showing it.
  Future<void> load() async {
    if (!supported) return;
    try {
      await _prefs();
    } catch (error) {
      noteProblem('reminder alerts: load', error);
    }
  }

  /// True once: the app offers this a single time on its own.
  Future<bool> shouldOffer() async {
    if (!supported) return false;
    try {
      final prefs = await _prefs();
      return hour.value == null && prefs.getBool(_offeredKey) != true;
    } catch (error) {
      noteProblem('reminder alerts: shouldOffer', error);
      return false;
    }
  }

  Future<void> markOffered() async {
    try {
      await (await _prefs()).setBool(_offeredKey, true);
    } catch (error) {
      noteProblem('reminder alerts: markOffered', error);
    }
  }

  Future<bool> _call(String method, [Object? arguments]) async {
    try {
      return await _channel.invokeMethod<bool>(method, arguments) ?? false;
    } catch (error) {
      noteProblem('reminder alerts: $method', error);
      return false;
    }
  }

  /// Whether the phone lets this app show notifications.
  Future<bool> allowed() => _call('allowed');

  Future<bool> openPhoneSettings() => _call('settings');

  /// Shows a message straight away.
  Future<bool> test() => _call('test');

  /// Asks Android if needed. False when notifications are not allowed.
  Future<bool> turnOn([int at = 9]) async {
    // Android's question pauses the app; that is not leaving it.
    final ok =
        await AppLockService.instance.whilePicking(() => _call('ask'));
    if (!ok) return false;
    await _save(at);
    return true;
  }

  Future<void> setHour(int at) => _save(at);

  Future<void> _save(int at) async {
    final prefs = await _prefs();
    await prefs.setInt(_hourKey, at);
    await prefs.setBool(_offeredKey, true);
    hour.value = at;
    await _hand();
  }

  Future<void> turnOff() async {
    final prefs = await _prefs();
    await prefs.remove(_hourKey);
    hour.value = null;
    await _clear();
  }

  /// Nobody is signed in any more: their payments must not show.
  Future<void> signedOut() async {
    _data.clear();
    _workspaces = const {};
    if (supported) await _clear();
  }

  Future<void> _clear() async {
    _round++;
    await _call('set', {'items': '[]'});
  }

  /// Fresh figures for one workspace. [workspaces] are all the person's.
  Future<void> update(
    String workspaceId,
    ReminderData data,
    Iterable<String> workspaces,
  ) async {
    if (!supported) return;
    _data[workspaceId] = data;
    _workspaces = workspaces.toSet();
    await load();
    await _hand();
  }

  Future<void> _hand() async {
    final at = hour.value;
    final userId = Supabase.instance.client.auth.currentUser?.id;
    if (at == null || userId == null || _workspaces.isEmpty) return;
    final round = ++_round;
    try {
      final now = DateTime.now();
      final reminders = <Reminder>[];
      for (final id in _workspaces.toList()) {
        // The others are read once; opening one brings it up to date.
        final data = _data[id] ?? await _fetch(id);
        if (round != _round) return;
        _data[id] = data;
        reminders.addAll(buildReminders(
          today: forecastDate(now),
          windowDays: alertDaysAhead + 1,
          statements: data.statements,
          loans: data.loans,
          recurring: data.recurring,
          accountNames: data.accountNames,
        ));
      }
      if (Supabase.instance.client.auth.currentUser?.id != userId) return;
      final alerts = buildAlerts(
        reminders: reminders,
        now: now,
        hour: at,
        money: _money,
      );
      await _call('set', {
        'items': jsonEncode([for (final a in alerts) a.toJson()]),
      });
    } catch (error) {
      // What was handed over before stays.
      noteProblem('reminder alerts: hand over', error);
    }
  }

  Future<ReminderData> _fetch(String workspaceId) async {
    final accounts = await Supabase.instance.client
        .from('account_balances')
        .select(
            'id, household_id, name, account_type, visibility, owner_user_id, '
            'currency_code, opening_balance_minor, current_balance_minor, '
            'institution_name, last_four')
        .eq('household_id', workspaceId);
    return ReminderService()
        .load(workspaceId, List<Map<String, dynamic>>.from(accounts));
  }

  static String _money(int minor, String currency) =>
      moneyFormat(currency, decimalDigits: minor % 100 == 0 ? 0 : 2)
          .format(minor / 100);
}
