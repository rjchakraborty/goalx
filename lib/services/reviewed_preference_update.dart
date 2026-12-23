import 'dart:convert';

import '../modules/ai_chatbot/models/chatbot_action.dart';
import '../storage/storage_manager.dart';
import 'goal_preferences_service.dart';
import 'reviewed_action_receipt_store.dart';

/// Model input contains one settings group, never owner, receipt or old values.
class ReviewedPreferencePatch {
  ReviewedPreferencePatch(Map<String, dynamic> payload) {
    if (payload.length != 1 || payload['patch'] is! Map) {
      throw const FormatException('Choose a setting to change.');
    }
    final patch = Map<String, dynamic>.from(payload['patch'] as Map);
    const flags = {
      'notificationsEnabled',
      'goalRemindersEnabled',
      'milestonesEnabled'
    };
    final groups = <String>{};
    if (patch.isEmpty) {
      throw const FormatException('Choose a setting to change.');
    }
    for (final entry in patch.entries) {
      if (entry.key == 'currency') {
        if (entry.value is! String ||
            !StorageManager.supportedCurrencies
                .any((currency) => currency.name == entry.value)) {
          throw const FormatException('Choose a supported display currency.');
        }
        groups.add('currency');
      } else if (entry.key == 'smartSuggestions' || flags.contains(entry.key)) {
        if (entry.value is! bool) {
          throw const FormatException('Settings require true or false.');
        }
        groups.add(
            entry.key == 'smartSuggestions' ? 'suggestions' : 'notifications');
      } else {
        throw const FormatException('Unsupported setting.');
      }
    }
    if (groups.length != 1) {
      throw const FormatException('Review one settings group at a time.');
    }
    _encoded = jsonEncode(patch);
  }
  late final String _encoded;
  Map<String, dynamic> get values =>
      jsonDecode(_encoded) as Map<String, dynamic>;
}

class ReviewedPreferenceUpdate {
  ReviewedPreferenceUpdate._(this._encoded);
  final String _encoded;
  Map<String, dynamic> get plan => jsonDecode(_encoded) as Map<String, dynamic>;
  Map<String, dynamic> get before =>
      Map<String, dynamic>.from(plan['before'] as Map);
  Map<String, dynamic> get after =>
      Map<String, dynamic>.from(plan['after'] as Map);
  String get actionHash => plan['actionHash'] as String;

  factory ReviewedPreferenceUpdate.prepare(
      {required ChatbotAction action,
      required ReviewedActionOrigin origin,
      required int rawActionIndex}) {
    if (action.type != ChatbotActionType.updatePreferences) {
      throw StateError('This is not a settings proposal.');
    }
    final patch = ReviewedPreferencePatch(action.payload).values;
    final before = StorageManager().goalPreferenceValues();
    final after = Map<String, dynamic>.from(before);
    if (patch.containsKey('currency')) {
      final currency = StorageManager.supportedCurrencies
          .singleWhere((value) => value.name == patch['currency']);
      after['selected_currency'] = jsonEncode(currency.toJson());
    }
    if (patch.containsKey('smartSuggestions')) {
      after['ai_suggestions_enabled'] = patch['smartSuggestions'];
    }
    if (patch.keys.any((key) => key.endsWith('Enabled'))) {
      after.addAll({
        'notifications_enabled': patch['notificationsEnabled'] ??
            before['notifications_enabled'] ??
            false,
        'notifications_goal_reminders_enabled': patch['goalRemindersEnabled'] ??
            before['notifications_goal_reminders_enabled'] ??
            true,
        'notifications_milestones_enabled': patch['milestonesEnabled'] ??
            before['notifications_milestones_enabled'] ??
            true,
      });
    }
    return ReviewedPreferenceUpdate._(jsonEncode({
      'version': 1,
      'kind': 'goalPreferences',
      'operationId': origin.operationId(rawActionIndex),
      'actionHash': ReviewedActionReceiptStore.hashAction(action),
      'action': action.toJson(),
      'before': before,
      'after': after,
    }));
  }

  factory ReviewedPreferenceUpdate.restore(
      {required Map<String, dynamic> plan,
      required ChatbotAction action,
      required ReviewedActionOrigin origin,
      required int rawActionIndex}) {
    ReviewedPreferencePatch(action.payload);
    if (plan['version'] != 1 ||
        plan['kind'] != 'goalPreferences' ||
        plan['operationId'] != origin.operationId(rawActionIndex) ||
        plan['actionHash'] != ReviewedActionReceiptStore.hashAction(action) ||
        plan['before'] is! Map ||
        plan['after'] is! Map ||
        plan['action'] is! Map ||
        ReviewedActionReceiptStore.hashAction(ChatbotAction.fromJson(
                Map<String, dynamic>.from(plan['action'] as Map))) !=
            plan['actionHash']) {
      throw StateError('The original settings review could not be verified.');
    }
    return ReviewedPreferenceUpdate._(jsonEncode(plan));
  }

  bool matches(Map<String, dynamic> expected) =>
      ReviewedActionReceiptStore.sameEntity(
          StorageManager().goalPreferenceValues(), expected);

  Future<void> apply(
      {required bool Function() isCurrent, bool recover = false}) async {
    final action = ChatbotAction.fromJson(
        Map<String, dynamic>.from(plan['action'] as Map));
    final patch = ReviewedPreferencePatch(action.payload).values;
    final expected = recover && matches(after) ? after : before;
    if (!isCurrent() || !matches(expected)) {
      throw StateError('Your settings changed. Request a new review.');
    }
    final service = GoalPreferencesService.instance;
    if (patch.containsKey('currency')) {
      await service.setDisplayCurrency(
          StorageManager.supportedCurrencies
              .singleWhere((value) => value.name == patch['currency']),
          expected: expected,
          isCurrent: isCurrent);
    } else if (patch.containsKey('smartSuggestions')) {
      await service.setSmartSuggestions(patch['smartSuggestions'] as bool,
          expected: expected, isCurrent: isCurrent);
    } else {
      final outcome = await service.setNotifications(
          GoalNotificationPreferences(
              enabled: after['notifications_enabled'] as bool,
              goalReminders:
                  after['notifications_goal_reminders_enabled'] as bool,
              milestones: after['notifications_milestones_enabled'] as bool),
          expectedValues: expected,
          isCurrent: isCurrent,
          preserveOnPermissionDenied: true);
      if (outcome == GoalNotificationApplyOutcome.permissionDenied) {
        throw StateError(
            'Device notification permission is blocked. Your saved settings were not changed.');
      }
    }
    if (!isCurrent() || !matches(after)) {
      throw StateError('The settings outcome needs recovery.');
    }
  }
}
