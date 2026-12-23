import 'dart:convert';
import 'package:crypto/crypto.dart';
import '../models/goal_occurrence.dart';

import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/modules/ai_chatbot/models/chatbot_action.dart';
import 'package:goal_x/modules/ai_chatbot/services/sara_finance_snapshot.dart';
import 'package:goal_x/services/goal_schedule_service.dart';
import 'package:goal_x/services/recurring_goal_revision_planner.dart';
import 'package:goal_x/services/recurring_goal_service.dart';
import 'package:goal_x/services/reviewed_action_receipt_store.dart';
import 'package:goal_x/services/reviewed_goal_update_journal.dart';
import 'package:goal_x/modules/ai_chatbot/models/clarification_question.dart';
import 'package:uuid/uuid.dart';

class GoalUpdateClarification extends StateError {
  GoalUpdateClarification(this.question, Map<String, dynamic> payload)
      : _payload = jsonEncode(payload),
        super(question.prompt);
  final ClarificationQuestion question;
  final String _payload;
  Map<String, dynamic> get payload =>
      jsonDecode(_payload) as Map<String, dynamic>;
}

/// Strict model-facing patch. Identity and persistence fields are never inputs.
class ReviewedGoalPatch {
  ReviewedGoalPatch(Map<String, dynamic> payload) {
    if (payload.length != 2 ||
        payload['goalRef'] is! String ||
        !RegExp(r'^sr_[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$')
            .hasMatch(payload['goalRef'] as String) ||
        payload['patch'] is! Map) {
      throw const FormatException('Choose an existing goal before editing it.');
    }
    final patch = Map<String, dynamic>.from(payload['patch'] as Map);
    const fields = {
      'title',
      'type',
      'priority',
      'targetAmount',
      'targetDate',
      'cycleTargetAmount',
      'overallTargetAmount',
      'stepUpPercent',
      'stepUpIntervalMonths',
      'recurrenceFrequency',
      'recurrenceInterval',
      'recurrenceAnchorDate',
      'recurrenceEndType',
      'recurrenceEndDate',
      'recurrenceCount',
      'fundingFrequency',
      'carryForward',
      'remindersEnabled',
      'archived',
      'remove',
    };
    if (patch.isEmpty || patch.keys.any((key) => !fields.contains(key))) {
      throw const FormatException(
          'The goal change contains unsupported fields.');
    }
    if ((patch.containsKey('archived') || patch.containsKey('remove')) &&
        (patch.length != 1 || (patch.containsKey('remove') && patch['remove'] != true))) {
      throw const FormatException('Review archive, restore or removal separately.');
    }
    for (final entry in patch.entries) {
      final key = entry.key, value = entry.value;
      if (value == null) {
        if (!{
          'overallTargetAmount',
          'stepUpPercent',
          'recurrenceEndDate',
          'recurrenceCount'
        }.contains(key)) {
          throw FormatException('$key cannot be cleared.');
        }
        continue;
      }
      if ({
        'targetAmount',
        'cycleTargetAmount',
        'overallTargetAmount',
        'stepUpPercent'
      }.contains(key)) {
        if (value is! num ||
            !value.isFinite ||
            value <= 0 ||
            value > 1e12 ||
            (key == 'stepUpPercent' && (value < 0.01 || value > 100))) {
          throw FormatException('Invalid $key.');
        }
      } else if ({
        'stepUpIntervalMonths',
        'recurrenceInterval',
        'recurrenceCount'
      }.contains(key)) {
        if (value is! int ||
            value < 1 ||
            (key == 'stepUpIntervalMonths' && value != 1 && value != 12) ||
            (key == 'recurrenceInterval' && value > 365) ||
            (key == 'recurrenceCount' && value > 10000)) {
          throw FormatException('Invalid $key.');
        }
      } else if ({'carryForward', 'remindersEnabled', 'archived', 'remove'}.contains(key)) {
        if (value is! bool) throw FormatException('Invalid $key.');
      } else {
        if (value is! String ||
            value.trim().isEmpty ||
            value.length > (key == 'title' ? 200 : 160)) {
          throw FormatException('Invalid $key.');
        }
        if ({'targetDate', 'recurrenceAnchorDate', 'recurrenceEndDate'}
            .contains(key)) {
          final parsed = DateTime.tryParse(value);
          if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(value) ||
              parsed == null ||
              parsed.year < 1 ||
              _civil(parsed) != value) {
            throw FormatException('Invalid $key.');
          }
        }
        final options = switch (key) {
          'type' => GoalType.values.map((e) => e.name),
          'priority' => Priority.values.map((e) => e.name),
          'recurrenceFrequency' =>
            RecurrenceFrequency.values.map((e) => e.name),
          'recurrenceEndType' => RecurrenceEndType.values.map((e) => e.name),
          'fundingFrequency' => FundingFrequency.values.map((e) => e.name),
          _ => null,
        };
        if (options != null && !options.contains(value)) {
          throw FormatException('Invalid $key.');
        }
      }
    }
    _encoded = jsonEncode(payload);
  }

  late final String _encoded;
  String get goalRef => (jsonDecode(_encoded) as Map)['goalRef'] as String;
  Map<String, dynamic> get fields =>
      Map<String, dynamic>.from((jsonDecode(_encoded) as Map)['patch'] as Map);
  static String _civil(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
}

/// App-created review, detached from the provider and bound to one snapshot.
/// The opaque reference must have been resolved by the active tool registry.
class ReviewedGoalUpdate {
  ReviewedGoalUpdate._(this._encoded);
  final String _encoded;
  Map<String, dynamic> get plan => jsonDecode(_encoded) as Map<String, dynamic>;
  Map<String, dynamic> get binding =>
      Map<String, dynamic>.from(plan['binding'] as Map);
  String get targetUuid => binding['goalUuid'] as String;
  String get actionHash => binding['actionHash'] as String;

  /// Portable review evidence only; never carries device keys or execution state.
  Map<String, dynamic> portableProposal(
      ReviewedActionOrigin origin, int rawActionIndex) {
    origin.operationId(rawActionIndex);
    if (binding['ownerUid'] != origin.ownerUid ||
        binding['conversationId'] != origin.conversationId) {
      throw StateError('The proposal belongs to another conversation.');
    }
    return {
      'version': 1,
      'ownerUid': origin.ownerUid,
      'conversationId': origin.conversationId,
      'messageStorageId': origin.messageStorageId,
      'rawActionIndex': rawActionIndex,
      'targetUuid': targetUuid,
      'actionHash': actionHash,
      'asOf': plan['asOf'],
      'contextRevision': binding['reviewContextRevision'],
      'stateHash': _portableStateHash(plan),
    };
  }

  /// The caller must first verify this exact envelope against the server message.
  /// Rebuild using destination keys, then require the original financial state
  /// and outcome. A transferred envelope never establishes prior completion.
  factory ReviewedGoalUpdate.fromPortableProposal({
    required Map<String, dynamic> proposal,
    required ReviewedActionOrigin origin,
    required int rawActionIndex,
    required SaraFinanceSnapshot snapshot,
    required ChatbotAction action,
  }) {
    const keys = {
      'version', 'ownerUid', 'conversationId', 'messageStorageId',
      'rawActionIndex', 'targetUuid', 'actionHash', 'asOf',
      'contextRevision', 'stateHash',
    };
    final originalTime = proposal['asOf'] is String
        ? DateTime.tryParse(proposal['asOf'] as String) : null;
    if (proposal.length != keys.length ||
        !proposal.keys.every(keys.contains) ||
        proposal['version'] != 1 ||
        proposal['ownerUid'] != origin.ownerUid ||
        proposal['conversationId'] != origin.conversationId ||
        proposal['messageStorageId'] != origin.messageStorageId ||
        proposal['rawActionIndex'] != rawActionIndex ||
        snapshot.ownerUid != origin.ownerUid ||
        snapshot.conversationId != origin.conversationId ||
        proposal['actionHash'] != ReviewedActionReceiptStore.hashAction(action) ||
        proposal['contextRevision'] != snapshot.goalReviewContextRevision ||
        proposal['targetUuid'] is! String ||
        (proposal['targetUuid'] as String).isEmpty ||
        proposal['stateHash'] is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(proposal['stateHash'] as String) ||
        originalTime == null ||
        originalTime.toIso8601String() != proposal['asOf'] ||
        originalTime.isAfter(snapshot.asOf)) {
      throw StateError('The saved goal proposal could not be verified.');
    }
    origin.operationId(rawActionIndex);
    final rebuilt = ReviewedGoalUpdate.fromResolvedSnapshot(
        snapshot: snapshot.withAsOf(originalTime),
        goalUuid: proposal['targetUuid'] as String,
        action: action);
    if (_portableStateHash(rebuilt.plan) != proposal['stateHash']) {
      throw StateError('The saved goal proposal no longer matches your records.');
    }
    // Also evaluate recurring eligibility at the current time, not the saved time.
    return ReviewedGoalUpdate.fromStoredProposal(
        proposal: rebuilt.plan, snapshot: snapshot, action: action);
  }

  static String _portableStateHash(Map<String, dynamic> plan) {
    Map<String, dynamic> record(Object? raw) =>
        Map<String, dynamic>.from(raw as Map)..remove('id');
    List<Map<String, dynamic>> records(Object? raw, {bool transactions = false}) =>
        (raw as List).map((row) {
          final result = record(row);
          // Legacy numeric account IDs are device-local; accountUuid is retained.
          if (transactions) result.remove('accountId');
          return result;
        }).toList()
          ..sort((a, b) => (a['uuid'] as String).compareTo(b['uuid'] as String));
    Object? canonical(Object? value) {
      if (value is Map) {
        final keys = value.keys.cast<String>().toList()..sort();
        return {for (final key in keys) key: canonical(value[key])};
      }
      if (value is List) return value.map(canonical).toList();
      return value;
    }
    final changes = (plan['occurrenceChanges'] as List).map((raw) => {
      'before': record(raw['before']), 'after': record(raw['after']),
    }).toList()
      ..sort((a, b) => (a['before']!['uuid'] as String)
          .compareTo(b['before']!['uuid'] as String));
    return sha256.convert(utf8.encode(jsonEncode(canonical({
      'goalBefore': record(plan['goalBefore']),
      'goalAfter': record(plan['goalAfter']),
      'occurrencesBefore': records(plan['occurrencesBefore']),
      'transactionsBefore': records(plan['transactionsBefore'], transactions: true),
      'occurrenceChanges': changes,
    })))).toString();
  }
  static String messageIdForResponse(
      String owner, String conversation, String requestId) {
    if (owner.isEmpty || conversation.isEmpty || requestId.isEmpty) {
      throw ArgumentError(
          'A goal proposal needs its original response identity.');
    }
    return const Uuid().v5(Namespace.url.value,
        'goalx/reviewed-goal/$owner/$conversation/$requestId');
  }

  Map<String, dynamic> freezeForOperation(String operationId) {
    final frozen = plan;
    final operations = <Map<String, dynamic>>[];
    void upload(String entity, String uuid, Map data) {
      final id = '$operationId:$entity:$uuid';
      operations.add({
        'key': 'operation:$id',
        'value': {
          'entity': entity,
          'uuid': uuid,
          'operationId': id,
          'userId': binding['ownerUid'],
          'createdAt': frozen['asOf'],
          'reviewedGoalUpdateVersion': 1,
          'reviewedReceiptId': operationId,
          'data': data,
        }
      });
    }

    if (!ReviewedGoalUpdateJournal.same(
        frozen['goalBefore'], frozen['goalAfter'])) {
      upload('goal', targetUuid, frozen['goalAfter'] as Map);
    }
    for (final row in frozen['occurrenceChanges'] as List) {
      upload('goalOccurrence', row['after']['uuid'] as String,
          row['after'] as Map);
    }
    frozen['outboxOperations'] = operations;
    return frozen;
  }

  SavingsGoal get before => _goal(plan['goalBefore'] as Map);
  SavingsGoal get after => _goal(plan['goalAfter'] as Map);

  factory ReviewedGoalUpdate.fromStoredProposal({
    required Map<String, dynamic> proposal,
    required SaraFinanceSnapshot snapshot,
    required ChatbotAction action,
  }) {
    final bound = proposal['binding'];
    if (bound is! Map ||
        bound['contractVersion'] != 2 ||
        bound['ownerUid'] != snapshot.ownerUid ||
        bound['conversationId'] != snapshot.conversationId ||
        (bound.containsKey('reviewContextRevision')
            ? bound['reviewContextRevision'] !=
                snapshot.goalReviewContextRevision
            : bound['snapshotRevision'] != snapshot.revision) ||
        bound['actionHash'] != ReviewedActionReceiptStore.hashAction(action) ||
        bound['goalRef'] != action.payload['goalRef'] ||
        bound['goalUuid'] is! String) {
      throw StateError(
          'This goal proposal no longer matches your current records.');
    }
    final current =
        snapshot.goals.where((g) => g.uuid == bound['goalUuid']).toList();
    if (proposal['version'] != 2 ||
        proposal['kind'] != 'goalUpdate' ||
        current.length != 1 ||
        !ReviewedGoalUpdateJournal.same(
            current.single.toJson(), proposal['goalBefore']) ||
        !_sameTargetRecords(
            snapshot.occurrences
                .where((row) => row.goalUuid == bound['goalUuid'])
                .map((row) => row.toJson()),
            proposal['occurrencesBefore']) ||
        !_sameTargetRecords(
            snapshot.transactions
                .where((row) => row.goalUuid == bound['goalUuid'])
                .map((row) => row.toJson()),
            proposal['transactionsBefore']) ||
        !ReviewedGoalUpdateJournal.same(proposal['action'], action.toJson())) {
      throw StateError(
          'This frozen goal proposal no longer matches your records.');
    }
    final frozen = _goal(proposal['goalAfter'] as Map);
    if (current.single.isRecurring &&
        frozen.scheduleVersion != current.single.scheduleVersion) {
      final readiness = RecurringGoalService.evaluateScheduleRevision(
          current.single,
          occurrences: snapshot.occurrences,
          transactions: snapshot.transactions,
          now: snapshot.asOf);
      if (!readiness.canRevise ||
          readiness.nextAnchor == null ||
          frozen.recurrenceAnchorDate == null ||
          RecurringGoalRevisionPlanner.dateOnly(frozen.recurrenceAnchorDate!)
              .isBefore(RecurringGoalRevisionPlanner.dateOnly(
                  readiness.nextAnchor!))) {
        throw StateError(
            'The next contribution changed. Ask Sara to refresh this goal review.');
      }
    }
    return ReviewedGoalUpdate._(jsonEncode(proposal));
  }

  static bool _sameTargetRecords(
      Iterable<Map<String, dynamic>> current, Object? frozen) {
    if (frozen is! List) {
      return false;
    }
    Map<String, Map<String, dynamic>>? indexed(Iterable<Object?> rows) {
      final result = <String, Map<String, dynamic>>{};
      for (final row in rows) {
        if (row is! Map || row.keys.any((key) => key is! String)) {
          return null;
        }
        final uuid = row['uuid'];
        if (uuid is! String || uuid.isEmpty || result.containsKey(uuid)) {
          return null;
        }
        result[uuid] = Map<String, dynamic>.from(row);
      }
      return result;
    }

    final actual = indexed(current);
    final expected = indexed(frozen);
    return actual != null &&
        expected != null &&
        ReviewedGoalUpdateJournal.same(actual, expected);
  }

  static SavingsGoal _goal(Map raw) =>
      SavingsGoal.fromJson(Map<String, dynamic>.from(raw))
        ..id = raw['id'] as int;

  static Object? _millisecondDates(Object? value, [String key = '']) {
    if (value is Map) {
      return {
        for (final e in value.entries)
          e.key: _millisecondDates(e.value, e.key as String)
      };
    }
    if (value is List) return value.map((e) => _millisecondDates(e)).toList();
    if (value is String &&
        (key.endsWith('Date') ||
            key.endsWith('At') ||
            {'date', 'created_at', 'updated_at', 'windowStart'}
                .contains(key))) {
      final date = DateTime.tryParse(value);
      if (date != null) {
        return DateTime.fromMillisecondsSinceEpoch(date.millisecondsSinceEpoch,
                isUtc: date.isUtc)
            .toIso8601String();
      }
    }
    return value;
  }

  factory ReviewedGoalUpdate.fromResolvedSnapshot({
    required SaraFinanceSnapshot snapshot,
    required String goalUuid,
    required ChatbotAction action,
  }) {
    if (action.typeName != 'update_goal') {
      throw ArgumentError('An existing goal update is required.');
    }
    final patch = ReviewedGoalPatch(action.payload).fields;
    final matches = snapshot.goals.where((g) => g.uuid == goalUuid).toList();
    if (matches.length != 1 || matches.single.deletedAt != null) {
      throw StateError('This goal is no longer available.');
    }
    final source = matches.single;
    final now = DateTime.fromMillisecondsSinceEpoch(
        snapshot.asOf.millisecondsSinceEpoch,
        isUtc: snapshot.asOf.isUtc);
    SavingsGoal candidate;
    if (patch.containsKey('archived') || patch.containsKey('remove')) {
      candidate = _goal(source.toJson());
      if (patch.containsKey('archived')) {
        candidate.archived = patch['archived'] as bool;
      } else {
        final hasActivity = snapshot.transactions.any((row) => row.goalUuid == source.uuid && row.deletedAt == null);
        candidate.archived = hasActivity;
        candidate.deletedAt = hasActivity ? null : now;
      }
    } else if (!source.isRecurring) {
      const allowed = {
        'title',
        'type',
        'priority',
        'targetAmount',
        'targetDate',
        'remindersEnabled'
      };
      if (patch.keys.any((key) => !allowed.contains(key))) {
        throw const FormatException(
            'This goal does not have recurring contributions.');
      }
      candidate = _goal(source.toJson());
      if (patch.containsKey('title')) {
        candidate.title = (patch['title'] as String).trim();
      }
      if (patch.containsKey('type')) candidate.type = patch['type'] as String;
      if (patch.containsKey('priority')) {
        candidate.priority = patch['priority'] as String;
      }
      if (patch.containsKey('targetAmount')) {
        candidate.targetAmount = (patch['targetAmount'] as num).toDouble();
      }
      if (patch.containsKey('targetDate')) {
        candidate.targetDate = DateTime.parse(patch['targetDate'] as String);
      }
      if (patch.containsKey('remindersEnabled')) {
        candidate.remindersMuted = !(patch['remindersEnabled'] as bool);
      }
      if (!candidate.targetAmount.isFinite ||
          candidate.targetAmount <= 0 ||
          candidate.targetDate == null) {
        throw StateError('A positive target and target date are required.');
      }
    } else {
      if (patch.containsKey('targetAmount') ||
          patch.containsKey('targetDate')) {
        throw const FormatException(
            'Use the recurring contribution fields for this goal.');
      }
      if (source.isRecurringObligation &&
          patch.containsKey('overallTargetAmount')) {
        throw StateError(
            'Overall saving targets are available for recurring saving goals, not recurring payments.');
      }
      if (source.isRecurringObligation && patch['carryForward'] == false) {
        throw StateError(
            'Recurring payments must retain their unused recorded funds.');
      }
      if (source.isRecurringObligation &&
          (patch.containsKey('stepUpPercent') ||
              patch.containsKey('stepUpIntervalMonths'))) {
        throw StateError(
            'Automatic increases are available for recurring saving goals.');
      }
      if (source.stepUpPercent == null &&
          patch.containsKey('stepUpIntervalMonths') &&
          !patch.containsKey('stepUpPercent')) {
        throw GoalUpdateClarification(
            const ClarificationQuestion(
                prompt: 'By what percentage should the contribution increase?',
                field: 'stepUpPercent',
                inputType: ClarificationInputType.percentage),
            action.payload);
      }
      final requestedEnd =
          patch['recurrenceEndType'] ?? source.resolvedRecurrenceEndType.name;
      if (requestedEnd == 'endDate' &&
          (!patch.containsKey('recurrenceEndDate') &&
                  source.recurrenceEndDate == null ||
              patch.containsKey('recurrenceEndDate') &&
                  patch['recurrenceEndDate'] == null)) {
        throw GoalUpdateClarification(
            const ClarificationQuestion(
                prompt: 'When should these contributions end?',
                field: 'recurrenceEndDate',
                inputType: ClarificationInputType.date),
            action.payload);
      }
      if (requestedEnd == 'occurrenceCount' &&
          (!patch.containsKey('recurrenceCount') &&
                  source.recurrenceCount == null ||
              patch.containsKey('recurrenceCount') &&
                  patch['recurrenceCount'] == null)) {
        throw GoalUpdateClarification(
            const ClarificationQuestion(
                prompt: 'How many future contributions would you like?',
                field: 'recurrenceCount',
                inputType: ClarificationInputType.number),
            action.payload);
      }
      if (patch['recurrenceEndDate'] != null && requestedEnd != 'endDate' ||
          patch['recurrenceCount'] != null &&
              requestedEnd != 'occurrenceCount') {
        throw StateError(
            'Choose the matching end date or number-of-contributions rule before changing its value.');
      }
      if (source.stepUpPercent == null &&
          patch['stepUpPercent'] != null &&
          !patch.containsKey('stepUpIntervalMonths')) {
        throw GoalUpdateClarification(
            const ClarificationQuestion(
                prompt: 'How often should the contribution increase?',
                field: 'stepUpIntervalMonths',
                inputType: ClarificationInputType.choice,
                options: [
                  ClarificationOption(
                      id: 'monthly', label: 'Every month', value: '1'),
                  ClarificationOption(
                      id: 'yearly', label: 'Every year', value: '12'),
                ]),
            action.payload);
      }
      final initial = RecurringGoalRevisionBaseline.initial(source, asOf: now);
      final readiness = RecurringGoalService.evaluateScheduleRevision(source,
          occurrences: snapshot.occurrences,
          transactions: snapshot.transactions,
          now: now);
      final current = GoalScheduleService.currentWindow(source, now);
      final baseline = RecurringGoalRevisionBaseline(
          asOf: now,
          anchor: readiness.nextAnchor ?? initial.anchor,
          endDate: initial.endDate,
          count: readiness.canRevise && !readiness.preservesFirstCycle && current != null
              ? RecurringGoalRevisionBaseline.remainingAfterCurrent(
                  source, current.index)
              : initial.count,
          minimumAnchor: readiness.nextAnchor,
          readiness: readiness.canRevise
              ? RecurringRevisionReadiness.ready
              : RecurringRevisionReadiness.unavailable,
          blockMessage: readiness.message);
      final anchor = patch.containsKey('recurrenceAnchorDate')
          ? DateTime.parse(patch['recurrenceAnchorDate'] as String)
          : baseline.anchor;
      final percent = patch.containsKey('stepUpPercent')
          ? (patch['stepUpPercent'] as num?)?.toDouble()
          : source.stepUpPercent;
      final months =
          patch['stepUpIntervalMonths'] as int? ?? source.stepUpIntervalMonths;
      final amount = RecurringGoalRevisionPlanner.amountAfterStepUpChange(
          source: source,
          currentAmount: patch.containsKey('cycleTargetAmount')
              ? (patch['cycleTargetAmount'] as num).toDouble()
              : source.effectiveCycleTarget,
          amountExplicitlyOverridden: patch.containsKey('cycleTargetAmount'),
          currentPercent: source.stepUpPercent,
          currentIntervalMonths: source.stepUpIntervalMonths,
          nextPercent: percent,
          nextIntervalMonths: months,
          anchor: anchor);
      final overall = patch.containsKey('overallTargetAmount')
          ? (patch['overallTargetAmount'] as num?)?.toDouble()
          : source.overallTargetAmount;
      final endType = patch['recurrenceEndType'] as String? ??
          source.resolvedRecurrenceEndType.name;
      final input = RecurringGoalRevisionDraft(
          title: (patch['title'] as String? ?? source.title ?? '').trim(),
          type: patch['type'] as String? ?? source.type ?? GoalType.custom.name,
          priority: patch['priority'] as String? ??
              source.priority ??
              Priority.medium.name,
          cycleAmount: amount,
          overallTarget: overall,
          trackOverallTarget: overall != null,
          frequency: RecurrenceFrequency.values.byName(
              patch['recurrenceFrequency'] as String? ??
                  source.resolvedRecurrenceFrequency.name),
          interval:
              patch['recurrenceInterval'] as int? ?? source.recurrenceInterval,
          anchor: anchor,
          endType: RecurrenceEndType.values.byName(endType),
          endDate: patch.containsKey('recurrenceEndDate')
              ? patch['recurrenceEndDate'] == null
                  ? null
                  : DateTime.parse(patch['recurrenceEndDate'] as String)
              : baseline.endDate,
          count: patch.containsKey('recurrenceCount')
              ? patch['recurrenceCount'] as int?
              : baseline.count,
          fundingFrequency: FundingFrequency.values.byName(
              patch['fundingFrequency'] as String? ??
                  source.resolvedFundingFrequency.name),
          carryForward: patch['carryForward'] as bool? ?? source.carryForward,
          remindersEnabled:
              patch['remindersEnabled'] as bool? ?? !source.remindersMuted,
          stepUpPercent: percent,
          stepUpIntervalMonths: months);
      if (!readiness.canRevise &&
          RecurringGoalRevisionPlanner.scheduleChanged(source, baseline, input)) {
        throw GoalUpdateClarification(
            ClarificationQuestion(
                prompt: '${readiness.message} '
                    "Would you like to open this goal's activity?",
                field: 'goalScheduleResolution',
                inputType: ClarificationInputType.choice,
                options: const [
                  ClarificationOption(
                      id: 'view_activity',
                      label: 'View goal activity',
                      value: "Open this goal's activity"),
                  ClarificationOption(
                      id: 'cancel_change',
                      label: 'Keep schedule',
                      value: 'Cancel this schedule change'),
                ]),
            action.payload);
      }
      candidate = RecurringGoalRevisionPlanner.validatedCandidate(
          source, baseline, input);
    }
    if (candidate.title == null || candidate.title!.trim().isEmpty) {
      throw StateError('A goal name is required.');
    }
    final changed =
        jsonEncode(candidate.toJson()) != jsonEncode(source.toJson());
    if (changed) candidate.updated_at = now;
    final cleanup = candidate.deletedAt != null
        ? [for (final occurrence in snapshot.occurrences)
            if (occurrence.goalUuid == source.uuid && occurrence.deletedAt == null)
              {'key': occurrence.id, 'before': occurrence.toJson(),
                'after': (GoalOccurrence.fromJson(occurrence.toJson())
                  ..deletedAt = now..updatedAt = now).toJson()}]
        : source.isRecurring &&
            candidate.scheduleVersion != source.scheduleVersion
        ? RecurringGoalService.planScheduleRevisionCleanup(
            previousGoal: source,
            revisedGoal: candidate,
            occurrences: snapshot.occurrences,
            transactions: snapshot.transactions,
            now: now,
            retiredAt: now)
        : const [];
    return ReviewedGoalUpdate._(jsonEncode(_millisecondDates({
      'version': 2,
      'kind': 'goalUpdate',
      'action': action.toJson(),
      'binding': {
        'contractVersion': 2,
        'ownerUid': snapshot.ownerUid,
        'conversationId': snapshot.conversationId,
        'ownerEpoch': snapshot.sessionEpoch,
        'snapshotRevision': snapshot.revision,
        'reviewContextRevision': snapshot.goalReviewContextRevision,
        'goalUuid': goalUuid,
        'goalRef': action.payload['goalRef'],
        'actionHash': ReviewedActionReceiptStore.hashAction(action),
      },
      'asOf': now.toIso8601String(),
      'goalKey': source.id,
      'goalBefore': source.toJson(),
      'goalAfter': candidate.toJson(),
      'occurrencesBefore': snapshot.occurrences
          .where((e) => e.goalUuid == goalUuid)
          .map((e) => e.toJson())
          .toList(),
      'transactionsBefore': snapshot.transactions
          .where((e) => e.goalUuid == goalUuid)
          .map((e) => e.toJson())
          .toList(),
      'occurrenceChanges': cleanup,
    })));
  }
}
