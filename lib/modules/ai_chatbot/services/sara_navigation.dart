import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:goal_x/binding/app_binding.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/modules/billing/screens/billing_screen.dart';
import 'package:goal_x/screens/account_details_screen.dart';
import 'package:goal_x/screens/goal_activity_screen.dart';
import 'package:goal_x/screens/goal_details_screen.dart';
import 'package:goal_x/screens/goals_screen.dart';
import 'package:goal_x/theme/design_tokens.dart';

import '../models/sara_tool_contract.dart';
import 'sara_finance_snapshot.dart';
import 'sara_read_tools.dart';

enum SaraHomeDestination { dashboard, plan, accounts, settings }

/// The existing Home owns these tabs. A covered or disposed Home never creates
/// a second shell just to satisfy a navigation request.
class SaraHomeNavigation {
  static final instance = SaraHomeNavigation();

  Object? _registration;
  bool Function(SaraHomeDestination)? _open;

  VoidCallback register(bool Function(SaraHomeDestination) open) {
    final registration = Object();
    _registration = registration;
    _open = open;
    return () {
      if (!identical(_registration, registration)) return;
      _registration = null;
      _open = null;
    };
  }

  bool open(SaraHomeDestination destination) =>
      _open?.call(destination) ?? false;
}

/// Internal, freshly resolved screen input; never serialized into model output.
class SaraNavigationTarget {
  const SaraNavigationTarget._(this.destination,
      {this.goal, this.account, required bool Function() isCurrent})
      : _isCurrent = isCurrent;
  final SaraAppDestination destination;
  final SavingsGoal? goal;
  final Account? account;
  final bool Function() _isCurrent;

  bool get isCurrent => _isCurrent();

  Widget buildPage(Widget Function() page) {
    if (isCurrent) return page();
    return Scaffold(
      appBar: AppBar(
        leading: const BackButton(),
        title: const Text('Page unavailable'),
      ),
      body: const Padding(
        padding: EdgeInsets.all(DesignTokens.spacingXl),
        child: Text('Go back to continue with your current conversation.'),
      ),
    );
  }

  /// Goal details may materialize scheduled occurrences through its existing
  /// controller. Opening that screen is deliberately not a pure read tool.
  bool get mayMaterializeOccurrences =>
      destination == SaraAppDestination.goalDetails;
}

class SaraNavigation {
  SaraNavigation({
    required SaraFinanceSnapshot snapshot,
    required SaraReadTools readTools,
    required Future<SaraFinanceSnapshot> Function() refreshSnapshot,
    required bool Function(SaraFinanceSnapshot) isCurrent,
    bool Function(SaraNavigationTarget)? openDestination,
  })  : _snapshot = snapshot,
        _readTools = readTools,
        _refreshSnapshot = refreshSnapshot,
        _isCurrent = isCurrent,
        _openDestination = openDestination ?? openAppDestination;

  final SaraFinanceSnapshot _snapshot;
  final SaraReadTools _readTools;
  final Future<SaraFinanceSnapshot> Function() _refreshSnapshot;
  final bool Function(SaraFinanceSnapshot) _isCurrent;
  final bool Function(SaraNavigationTarget) _openDestination;

  bool _current(SaraFinanceSnapshot snapshot) {
    try {
      return _isCurrent(snapshot);
    } catch (_) {
      return false;
    }
  }

  Future<SaraToolResult> open(SaraToolRequest request) async {
    SaraToolResult result(SaraToolOutcome outcome,
            {Map<String, dynamic>? data}) =>
        SaraToolResult(
            requestId: request.requestId,
            tool: request.tool,
            outcome: outcome,
            data: data);
    if (request.tool != SaraToolName.openAppDestination) {
      return result(SaraToolOutcome.unsupported);
    }
    if (!_current(_snapshot) || !_readTools.isBoundTo(_snapshot)) {
      return result(SaraToolOutcome.stale);
    }
    final destination = request.destination!;
    final goalDestination = destination == SaraAppDestination.goalDetails ||
        destination == SaraAppDestination.goalActivity;
    final accountDestination = destination == SaraAppDestination.accountDetails;
    final kind = goalDestination ? 'goal' : 'account';
    final reference = goalDestination ? request.goalRef : request.accountRef;
    final resolved = reference == null
        ? null
        : _readTools.resolveReference(reference, kind: kind);
    if ((goalDestination || accountDestination) && resolved == null) {
      return result(SaraToolOutcome.needsInput);
    }
    try {
      final fresh = await _refreshSnapshot();
      if (!_current(_snapshot) ||
          !_current(fresh) ||
          !_readTools.isBoundTo(fresh) ||
          fresh.ownerUid != _snapshot.ownerUid ||
          fresh.conversationId != _snapshot.conversationId ||
          fresh.sessionEpoch != _snapshot.sessionEpoch ||
          fresh.revision != _snapshot.revision) {
        return result(SaraToolOutcome.stale);
      }
      SavingsGoal? goal;
      Account? account;
      if (goalDestination || accountDestination) {
        final latest = _readTools.resolveReference(reference!, kind: kind);
        if (latest == null || latest.uuid != resolved!.uuid) {
          return result(SaraToolOutcome.stale);
        }
        if (goalDestination) {
          final matches = fresh.goals
              .where((g) => g.uuid == latest.uuid && g.deletedAt == null)
              .toList();
          if (matches.length != 1) return result(SaraToolOutcome.unavailable);
          goal = matches.single;
        } else {
          final matches = fresh.accounts
              .where((a) => a.uuid == latest.uuid && a.deletedAt == null)
              .toList();
          if (matches.length != 1) return result(SaraToolOutcome.unavailable);
          account = matches.single;
        }
      }
      // No await between the final scope fence and the actual route operation.
      if (!_current(fresh)) return result(SaraToolOutcome.stale);
      final target = SaraNavigationTarget._(destination,
          goal: goal,
          account: account,
          isCurrent: () =>
              _current(_snapshot) &&
              _current(fresh) &&
              _readTools.isBoundTo(fresh));
      final accepted = _openDestination(target);
      return result(
          accepted ? SaraToolOutcome.success : SaraToolOutcome.unavailable,
          data: accepted
              ? {
                  'destination': destination.name,
                  'navigationStatus': 'accepted',
                  'mayMaterializeOccurrences': target.mayMaterializeOccurrences,
                }
              : null);
    } catch (_) {
      return result(
          _current(_snapshot) ? SaraToolOutcome.failed : SaraToolOutcome.stale);
    }
  }

  /// Plain goal-list navigation has no model references or financial payload.
  /// Keep the scope fence through deferred page construction, as with tools.
  static bool openGoals({required bool Function() isCurrent}) =>
      openAppDestination(SaraNavigationTarget._(SaraAppDestination.goals,
          isCurrent: isCurrent));

  /// Applied actions carry stable UUIDs, never a cached local database ID.
  static bool openSavedItem({
    required SaraFinanceSnapshot snapshot,
    required String kind,
    required String uuid,
    required bool Function() isCurrent,
    bool Function(SaraNavigationTarget)? openDestination,
  }) {
    if (!isCurrent()) return false;
    final goals = snapshot.goals
        .where((row) => row.uuid == uuid && row.deletedAt == null)
        .toList();
    final accounts = snapshot.accounts
        .where((row) => row.uuid == uuid && row.deletedAt == null)
        .toList();
    if ((kind == 'goal' && goals.length != 1) ||
        (kind == 'account' && accounts.length != 1) ||
        !{'goal', 'account'}.contains(kind)) {
      return false;
    }
    return (openDestination ?? openAppDestination)(SaraNavigationTarget._(
        kind == 'goal'
            ? SaraAppDestination.goalDetails
            : SaraAppDestination.accountDetails,
        goal: kind == 'goal' ? goals.single : null,
        account: kind == 'account' ? accounts.single : null,
        isCurrent: isCurrent));
  }

  static bool openAppDestination(SaraNavigationTarget target) {
    if (!target.isCurrent) return false;
    switch (target.destination) {
      case SaraAppDestination.dashboard:
        return SaraHomeNavigation.instance.open(SaraHomeDestination.dashboard);
      case SaraAppDestination.accounts:
        return SaraHomeNavigation.instance.open(SaraHomeDestination.accounts);
      case SaraAppDestination.settings:
        return SaraHomeNavigation.instance.open(SaraHomeDestination.settings);
      case SaraAppDestination.goals:
      case SaraAppDestination.goalDetails:
      case SaraAppDestination.goalActivity:
      case SaraAppDestination.accountDetails:
      case SaraAppDestination.billing:
        return switch (target.destination) {
          SaraAppDestination.goals =>
            pushPage(target, () => const GoalsScreen()),
          SaraAppDestination.goalDetails =>
            pushPage(target, () => GoalDetailsScreen(goal: target.goal!)),
          SaraAppDestination.goalActivity => pushPage(
              target,
              () => GoalActivityScreen(
                  goalUuid: target.goal!.uuid,
                  goalTitle: target.goal!.title ?? 'Goal')),
          SaraAppDestination.accountDetails => pushPage(
              target, () => AccountDetailsScreen(account: target.account!)),
          SaraAppDestination.billing => pushPage(
              target, () => const BillingScreen(),
              binding: AppBinding()),
          _ => false,
        };
    }
  }

  /// Fixed route metadata only; page construction stays deferred and guarded.
  static bool pushPage(SaraNavigationTarget target, Widget Function() page,
      {Bindings? binding}) {
    if (!target.isCurrent || Get.key.currentState == null) return false;
    return Get.to<void>(() => target.buildPage(page),
            transition: kIsWeb ? Transition.noTransition : null,
            duration: kIsWeb ? Duration.zero : null,
            routeName: target.destination == SaraAppDestination.billing
                ? '/billing'
                : '/sara-navigation/${target.destination.name}',
            binding: binding) !=
        null;
  }
}
