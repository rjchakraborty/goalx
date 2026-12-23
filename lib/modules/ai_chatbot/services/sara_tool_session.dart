import '../models/sara_tool_contract.dart';
import 'sara_finance_snapshot.dart';
import 'sara_read_tools.dart';
import '../models/chatbot_action.dart';
import '../../../services/reviewed_goal_update.dart';
import '../../../services/reviewed_record_update.dart';
import '../models/clarification_question.dart';
import '../models/sara_tool_turn.dart';

typedef SaraToolNavigation = Future<SaraToolResult> Function(
  SaraToolRequest request,
  SaraReadTools references,
  SaraFinanceSnapshot snapshot,
);

/// One bounded tool session for one selected conversation. Each operation
/// rechecks live records after taking a fresh short snapshot; the model's
/// references never authorize access to a newer/different dataset.
class SaraToolSession {
  SaraToolSession._(
      this.snapshot, this._capture, this._isContextCurrent, this._navigate) {
    _reader = SaraReadTools.forSnapshot(snapshot, isCurrent: (_) => _current());
  }

  static Future<SaraToolSession> open({
    required SaraFinanceSnapshotStore store,
    required String ownerUid,
    required String conversationId,
    required bool Function() isContextCurrent,
    SaraToolNavigation? navigate,
  }) async {
    bool current() {
      try {
        return isContextCurrent();
      } catch (_) {
        return false;
      }
    }

    if (!current()) {
      throw StateError('This conversation is no longer selected.');
    }
    store.guard.assertOwner(ownerUid);
    await store.recoverReviewedGoalUpdates();
    if (!current()) throw StateError('This conversation is no longer selected.');
    Future<SaraFinanceSnapshot> capture() =>
        store.capture(ownerUid: ownerUid, conversationId: conversationId);
    final snapshot = await capture();
    if (!current()) {
      throw StateError('This conversation is no longer selected.');
    }
    return SaraToolSession._(snapshot, capture, current, navigate);
  }

  static const maxOperations = 24;
  final SaraFinanceSnapshot snapshot;
  final Future<SaraFinanceSnapshot> Function() _capture;
  final bool Function() _isContextCurrent;
  final SaraToolNavigation? _navigate;
  late final SaraReadTools _reader;
  bool _closed = false;
  bool _busy = false;
  int _operations = 0;

  List<SaraToolName> get availableTools =>
      List.unmodifiable(SaraToolName.values.where((tool) =>
          tool != SaraToolName.openAppDestination || _navigate != null));

  void close() => _closed = true;

  bool _current() => !_closed && _isContextCurrent();

  bool get isCurrent => _current();

  int? get reviewedGoalEditContractVersion =>
      _current() && _reader.hasIssuedGoalReference ? 2 : null;

  int? goalEditContractFor(SaraToolTurn turn) {
    if (!_current() || turn.ownerUid != snapshot.ownerUid ||
        turn.conversationId != snapshot.conversationId ||
        turn.snapshotRevision != snapshot.revision) {
      return null;
    }
    if (!turn.requiresGoalRecordRead) return turn.reviewedActionContractVersion;
    // Settings do not require a goal to exist. Version3 still bootstraps actual
    // goals and validates every goal patch against its issued reference.
    if (turn.reviewedActionContractVersion == 3) return 3;
    if (reviewedGoalEditContractVersion == null) return null;
    return hasIssuedGoalRead([
      if (turn.bootstrapGoalRead != null) turn.bootstrapGoalRead!,
      for (final round in turn.rounds)
        for (final raw in round.toolResults ?? <Map<String, dynamic>>[])
          SaraToolResult.fromJson(raw),
    ]) ? 2 : null;
  }

  bool hasIssuedGoalRead(Iterable<SaraToolResult> results) {
    if (!_current() || !_reader.isBoundTo(snapshot)) return false;
    for (final result in results) {
        if (result.outcome != SaraToolOutcome.success) continue;
        Object? rows;
        if (result.tool == SaraToolName.listGoals) {
          rows = result.data?['items'];
        } else if (result.tool == SaraToolName.getGoal) {
          rows = [result.data?['goal']];
        }
        if (rows is! List) continue;
        for (final row in rows) {
          if (row is Map && row['goalRef'] is String &&
              _reader.resolveReference(row['goalRef'] as String, kind: 'goal') != null) {
            return true;
          }
        }
    }
    return false;
  }

  Map<String, dynamic> exportRegistry() => _reader.exportState();

  bool restoreRegistry(Map<String, dynamic> registry) =>
      _current() && _reader.restoreState(registry);

  Future<ReviewedGoalUpdate> reviewGoalUpdate(ChatbotAction action, {DateTime? originalAsOf}) async {
    final patch = ReviewedGoalPatch(action.payload);
    if (!await validateCurrentSnapshot()) {
      throw StateError('Your records changed. Review this goal using its current records.');
    }
    final target = _reader.resolveReference(patch.goalRef, kind: 'goal');
    if (!_reader.isBoundTo(snapshot) || !_current()) {
      throw StateError('Choose the goal from its current records before editing it.');
    }
    if (target == null) {
      throw GoalUpdateClarification(
          const ClarificationQuestion(
              prompt: 'I could not verify the saved goal for that change. Would you like to view your goals?',
              field: 'goalSelection',
              inputType: ClarificationInputType.choice,
              options: [
                ClarificationOption(id: 'view_goals', label: 'View my goals',
                    value: 'Show my saved goals so I can choose the goal to edit'),
                ClarificationOption(id: 'cancel_change', label: 'Cancel change',
                    value: 'Cancel this goal change'),
              ]),
          action.payload);
    }
    return ReviewedGoalUpdate.fromResolvedSnapshot(
        snapshot: originalAsOf == null ? snapshot : snapshot.withAsOf(originalAsOf),
        goalUuid: target.uuid, action: action);
  }

  Future<ReviewedRecordUpdate> reviewRecordUpdate(ChatbotAction action) async {
    validateReviewedRecordAction(action);
    if (!await validateCurrentSnapshot()) throw StateError('Your records changed. Read them again.');
    final account = action.type == ChatbotActionType.updateAccount;
    final ref = action.payload[account ? 'accountRef' : 'activityRef'] as String;
    final target = _reader.resolveReference(ref, kind: account ? 'account' : 'activity');
    if (target == null || !_current() || !_reader.isBoundTo(snapshot)) {
      throw StateError('Choose the record from current app results.');
    }
    return ReviewedRecordUpdate.prepare(snapshot:snapshot,targetUuid:target.uuid,action:action);
  }

  Future<bool> validateCurrentSnapshot() async {
    if (!_current()) return false;
    try {
      final fresh = await _capture();
      if (!_current() || fresh.ownerUid != snapshot.ownerUid ||
          fresh.conversationId != snapshot.conversationId ||
          fresh.sessionEpoch != snapshot.sessionEpoch ||
          fresh.revision != snapshot.revision) {
        close();
        return false;
      }
      return true;
    } catch (_) {
      close();
      return false;
    }
  }

  Future<SaraToolResult> execute(SaraToolRequest request) async {
    SaraToolResult outcome(SaraToolOutcome value, String message) =>
        SaraToolResult(
            requestId: request.requestId,
            tool: request.tool,
            outcome: value,
            message: message);
    if (!_current()) {
      return outcome(SaraToolOutcome.stale, 'This conversation changed.');
    }
    if (_busy) {
      return outcome(
          SaraToolOutcome.unavailable, 'A record query is still finishing.');
    }
    if (_operations >= maxOperations) {
      close();
      return outcome(SaraToolOutcome.unavailable,
          'Start a fresh request to continue checking records.');
    }
    _busy = true;
    _operations++;
    try {
      final fresh = await _capture();
      if (!_current() ||
          fresh.ownerUid != snapshot.ownerUid ||
          fresh.conversationId != snapshot.conversationId ||
          fresh.sessionEpoch != snapshot.sessionEpoch ||
          fresh.revision != snapshot.revision) {
        close();
        return outcome(SaraToolOutcome.stale,
            'Your records changed. Refresh before continuing.');
      }
      if (request.tool == SaraToolName.openAppDestination) {
        final navigate = _navigate;
        if (navigate == null) {
          return outcome(SaraToolOutcome.unsupported,
              'Opening a page is unavailable in this session.');
        }
        final result = await navigate(request, _reader, snapshot);
        if (!_current()) {
          return outcome(SaraToolOutcome.stale, 'This conversation changed.');
        }
        return result;
      }
      return _reader.dispatch(request);
    } on StateError {
      return outcome(
          _current() ? SaraToolOutcome.unavailable : SaraToolOutcome.stale,
          'Your records are not ready to check.');
    } catch (_) {
      return outcome(
          SaraToolOutcome.failed, 'These records could not be checked safely.');
    } finally {
      _busy = false;
    }
  }
}
