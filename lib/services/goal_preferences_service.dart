import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../models/currency.dart';
import '../storage/storage_manager.dart';
import 'notification_service.dart';

class GoalNotificationPreferences {
  const GoalNotificationPreferences(
      {required this.enabled,
      required this.goalReminders,
      required this.milestones});
  final bool enabled;
  final bool goalReminders;
  final bool milestones;

  bool sameAs(GoalNotificationPreferences other) =>
      enabled == other.enabled &&
      goalReminders == other.goalReminders &&
      milestones == other.milestones;
}

enum GoalNotificationApplyOutcome { applied, permissionDenied }

class GoalPreferenceWriteFailure implements Exception {
  const GoalPreferenceWriteFailure({required this.restored});
  final bool restored;
}

/// Shared app operations. Model output cannot access this service directly;
/// chat must provide its current owner/review fence and expected saved values.
class GoalPreferencesService extends ChangeNotifier {
  GoalPreferencesService._();
  static final GoalPreferencesService instance = GoalPreferencesService._();
  final StorageManager _storage = StorageManager();
  Future<void>? _tail;

  GoalNotificationPreferences readNotifications() =>
      GoalNotificationPreferences(
          enabled: _storage.readData<bool>('notifications_enabled') ?? false,
          goalReminders:
              _storage.readData<bool>('notifications_goal_reminders_enabled') ??
                  true,
          milestones:
              _storage.readData<bool>('notifications_milestones_enabled') ??
                  true);

  Future<T> _serial<T>(Future<T> Function() operation) {
    final previous = _tail;
    final next = previous == null
        ? Future<T>.sync(operation)
        : previous.then((_) => operation());
    final settled =
        next.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    _tail = settled;
    settled.then((_) {
      if (identical(_tail, settled)) _tail = null;
      // Publish only the settled values, including any completed rollback.
      notifyListeners();
    });
    return next;
  }

  bool _current(bool Function()? current) {
    try {
      return current?.call() ?? true;
    } catch (_) {
      return false;
    }
  }

  String _encoded(Map<String, dynamic> values) {
    final keys = values.keys.toList()..sort();
    return jsonEncode({for (final key in keys) key: values[key]});
  }

  void _verify(bool Function()? current, Map<String, dynamic>? expected) {
    if (!_current(current))
      throw StateError('This settings request is no longer current.');
    if (expected != null &&
        _encoded(expected) != _encoded(_storage.goalPreferenceValues())) {
      throw StateError('Your settings changed. Review their current values.');
    }
  }

  Future<void> _restore(Map<String, dynamic> before, Map<String, dynamic> after,
      bool Function()? current,
      {GoalNotificationPreferences? notifications}) async {
    if (!_current(current)) throw StateError('The settings owner changed.');
    final actual = _storage.goalPreferenceValues();
    for (final key in {...before.keys, ...after.keys, ...actual.keys}) {
      bool matches(Map<String, dynamic> candidate) =>
          actual.containsKey(key) == candidate.containsKey(key) &&
          jsonEncode(actual[key]) == jsonEncode(candidate[key]);
      if (!matches(before) && !matches(after)) {
        throw StateError('Another operation changed these settings.');
      }
    }
    await _storage.restoreGoalPreferenceValues(before);
    _verify(current, before);
    if (notifications != null) await _schedule(notifications);
    _verify(current, before);
  }

  Future<void> _schedule(GoalNotificationPreferences preferences) async {
    if (preferences.enabled && preferences.goalReminders) {
      await NotificationService.to
          .rescheduleAllGoalReminders(throwOnFailure: true);
    } else {
      await NotificationService.to.cancelAllNotifications(throwOnFailure: true);
    }
  }

  Future<void> _simple(Future<void> Function() write,
          {required Map<String, dynamic> changes,
          Map<String, dynamic>? expected,
          bool Function()? isCurrent}) =>
      _serial(() async {
        _verify(isCurrent, expected);
        final before = _storage.goalPreferenceValues();
        final after = {...before, ...changes};
        try {
          await write();
          _verify(isCurrent, after);
        } catch (_) {
          var restored = false;
          try {
            await _restore(before, after, isCurrent);
            restored = true;
          } catch (_) {}
          throw GoalPreferenceWriteFailure(restored: restored);
        }
      });

  Future<void> setDisplayCurrency(Currency currency,
      {Map<String, dynamic>? expected, bool Function()? isCurrent}) {
    final canonical = StorageManager.supportedCurrencies
        .where((value) => value.name == currency.name)
        .toList();
    if (canonical.length != 1)
      return Future.error(
          ArgumentError('Choose a supported display currency.'));
    return _simple(
        () => _storage.persistGoalPreferences(currency: canonical.single),
        changes: {'selected_currency': jsonEncode(canonical.single.toJson())},
        expected: expected,
        isCurrent: isCurrent);
  }

  Future<void> setSmartSuggestions(bool enabled,
          {Map<String, dynamic>? expected, bool Function()? isCurrent}) =>
      _simple(() => _storage.persistGoalPreferences(smartSuggestions: enabled),
          changes: {'ai_suggestions_enabled': enabled},
          expected: expected,
          isCurrent: isCurrent);

  Future<GoalNotificationApplyOutcome> setNotifications(
          GoalNotificationPreferences next,
          {GoalNotificationPreferences? expected,
          bool preserveOnPermissionDenied = false,
          Map<String, dynamic>? expectedValues,
          bool Function()? isCurrent}) =>
      _serial(() async {
        _verify(isCurrent, expectedValues);
        if (kIsWeb)
          throw UnsupportedError('Notifications are unavailable on web.');
        final previous = readNotifications();
        if (expected != null && !previous.sameAs(expected)) {
          throw StateError(
              'Your notification settings changed. Review their current values.');
        }
        final before = _storage.goalPreferenceValues();
        var after = Map<String, dynamic>.from(before);
        try {
          var applied = next;
          var outcome = GoalNotificationApplyOutcome.applied;
          if (next.enabled) {
            final granted = await NotificationService.to.requestPermissions();
            final capability = await NotificationService.to.capabilityStatus();
            _verify(isCurrent, before);
            if (!capability.supported)
              throw StateError('Notification service is unavailable.');
            if (!granted || !capability.canNotify) {
              if (preserveOnPermissionDenied) {
                return GoalNotificationApplyOutcome.permissionDenied;
              }
              applied = GoalNotificationPreferences(
                  enabled: false,
                  goalReminders: next.goalReminders,
                  milestones: next.milestones);
              outcome = GoalNotificationApplyOutcome.permissionDenied;
            }
          }
          _verify(isCurrent, before);
          after = {
            ...before,
            'notifications_enabled': applied.enabled,
            'notifications_goal_reminders_enabled': applied.goalReminders,
            'notifications_milestones_enabled': applied.milestones
          };
          await _storage.persistGoalPreferences(
              notificationsEnabled: applied.enabled,
              goalRemindersEnabled: applied.goalReminders,
              milestonesEnabled: applied.milestones);
          _verify(isCurrent, after);
          await _schedule(applied);
          _verify(isCurrent, after);
          if (!readNotifications().sameAs(applied)) {
            throw StateError(
                'The saved notification preferences could not be verified.');
          }
          return outcome;
        } catch (_) {
          var restored = false;
          try {
            await _restore(before, after, isCurrent, notifications: previous);
            restored = true;
          } catch (_) {}
          throw GoalPreferenceWriteFailure(restored: restored);
        }
      });
}
