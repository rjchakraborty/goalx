import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/modules/ai_chatbot/models/chatbot_action.dart';
import 'package:goal_x/modules/ai_chatbot/services/sara_finance_snapshot.dart';
import 'package:goal_x/modules/ai_chatbot/services/chatbot_action_executor.dart';
import 'package:goal_x/modules/ai_chatbot/widgets/action_review_bottom_sheet.dart';
import 'package:goal_x/services/goal_schedule_service.dart';
import 'package:goal_x/services/reviewed_goal_update.dart';

void main() {
  for (final recurring in [false, true]) {
    testWidgets(
        'review discloses every editable setting (recurring=$recurring)',
        (tester) async {
      Get.testMode = true;
      addTearDown(Get.reset);
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final now = DateTime(2026, 1, 1);
      final goal = SavingsGoal(
          uuid: 'private-goal-id',
          title: 'Travel',
          type: 'purchase',
          priority: 'low',
          targetAmount: 5000,
          targetDate: recurring ? null : DateTime(2027),
          goalMode: recurring ? 'recurringContribution' : 'oneTime',
          cycleTargetAmount: recurring ? 5000 : null,
          recurrenceFrequency: 'monthly',
          recurrenceAnchorDate: recurring ? DateTime(2025, 1, 5) : null,
          created_at: DateTime(2025))
        ..id = 11;
      final action =
          ChatbotAction(type: ChatbotActionType.updateGoal, payload: {
        'goalRef': 'sr_12345678-1234-4234-8234-123456789012',
        'patch': {
          'title': 'Education',
          'type': 'education',
          'priority': 'high',
          if (!recurring) ...{
            'targetAmount': 7500,
            'targetDate': '2028-01-01',
          },
          if (recurring) ...{
            'cycleTargetAmount': 6000,
            'recurrenceFrequency': 'weekly',
            'recurrenceInterval': 2,
            'recurrenceAnchorDate': '2026-02-05',
            'recurrenceEndType': 'occurrenceCount',
            'recurrenceCount': 12,
            'stepUpPercent': 5,
            'stepUpIntervalMonths': 12,
            'fundingFrequency': 'weekly',
            'overallTargetAmount': 100000,
            'carryForward': false,
            'remindersEnabled': false,
          },
        },
      });
      final update = ReviewedGoalUpdate.fromResolvedSnapshot(
          snapshot: SaraFinanceSnapshot.fromRecords(
              ownerUid: 'owner',
              conversationId: 'conversation',
              sessionEpoch: 1,
              asOf: now,
              goals: [
                goal
              ],
              accounts: [],
              transactions: [],
              occurrences: [
                if (recurring)
                  GoalScheduleService.occurrenceForWindow(
                      goal, GoalScheduleService.currentWindow(goal, now)!)
                    ..id = 21
                    ..status = 'skipped'
                    ..fulfilledAt = now,
              ],
              preferences: {}),
          goalUuid: goal.uuid,
          action: action);
      await tester.pumpWidget(GetMaterialApp(
          home: MediaQuery(
              data: const MediaQueryData(textScaler: TextScaler.linear(2)),
              child: Scaffold(
                  body: ActionReviewBottomSheet(
                      actions: [action],
                      goalUpdates: {0: update},
                      onApply: () async =>
                          throw StateError('No approval was given'))))));
      await tester.pumpAndSettle();
      expect(find.textContaining('Travel → Education'), findsOneWidget);
      expect(find.textContaining('Category: Purchase → School & education'),
          findsOneWidget);
      expect(find.textContaining('Priority: Low → High'), findsOneWidget);
      if (recurring) {
        expect(find.textContaining('Funding: record manually → weekly'),
            findsOneWidget);
        expect(find.textContaining('Overall savings target: None → \$100000'),
            findsOneWidget);
        expect(find.textContaining('Extra savings carry forward: On → Off'),
            findsOneWidget);
        expect(find.textContaining('Goal reminders: On → Off'), findsOneWidget);
        expect(find.textContaining('Proposed contribution \$6000'),
            findsOneWidget);
        expect(find.textContaining('Frequency: Monthly → Every 2 weeks'),
            findsOneWidget);
        expect(find.textContaining('Off → 5.0% every year'), findsOneWidget);
        expect(find.textContaining('Starts 2026-02-05'), findsOneWidget);
        expect(
            find.textContaining('Schedule ending: Ongoing → 12 contributions'),
            findsOneWidget);
      } else {
        expect(find.textContaining('Target: \$5000 → \$7500'), findsOneWidget);
        expect(find.textContaining('Target date: 2027-01-01 → 2028-01-01'),
            findsOneWidget);
      }
      await tester.drag(
          find.byType(SingleChildScrollView), const Offset(0, -2000));
      await tester.pumpAndSettle();
      expect(find.text('Apply').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      expect(find.textContaining('private-goal-id'), findsNothing);
    });
  }

  testWidgets(
      'partial review identifies saved actions and retries the remainder',
      (tester) async {
    Get.testMode = true;
    addTearDown(Get.reset);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const saved = ChatbotAction(type: ChatbotActionType.updateGoal, payload: {
      'goalRef': 'sr_12345678-1234-4234-8234-123456789012',
      'patch': {'title': 'Retirement plan'},
    });
    const remaining =
        ChatbotAction(type: ChatbotActionType.createGoal, payload: {
      'title': 'Travel',
      'goalMode': 'oneTime',
      'targetAmount': 10000,
      'targetDate': '2027-01-01',
    });
    await tester.pumpWidget(GetMaterialApp(
        home: Scaffold(
            body: ActionReviewBottomSheet(
                actions: const [saved, remaining],
                rawActionIndices: const [3, 7],
                alreadyAppliedActionIndices: const {3},
                onApply: () async =>
                    throw StateError('No approval was given')))));
    await tester.pumpAndSettle();
    expect(find.text('1 change already saved'), findsOneWidget);
    expect(find.text('Already saved'), findsOneWidget);
    expect(find.text('Applied'), findsOneWidget);
    expect(find.text('Retry remaining'), findsOneWidget);
    expect(find.textContaining('Travel'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'review shows frozen current/proposed money, growth, boundary and remaining count',
      (tester) async {
    Get.testMode = true;
    addTearDown(Get.reset);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final now = DateTime(2026, 1, 1);
    final goal = SavingsGoal(
        uuid: 'private-goal-id',
        title: 'Retirement',
        type: 'investment',
        priority: 'medium',
        targetAmount: 5000,
        targetDate: null,
        goalMode: 'recurringContribution',
        cycleTargetAmount: 5000,
        recurrenceFrequency: 'monthly',
        recurrenceAnchorDate: DateTime(2025, 1, 5),
        recurrenceEndType: 'occurrenceCount',
        recurrenceCount: 36,
        stepUpPercent: 10,
        stepUpAnchorDate: DateTime(2025, 1, 5),
        created_at: DateTime(2024))
      ..id = 11;
    final occurrence = GoalScheduleService.occurrenceForWindow(
        goal, GoalScheduleService.currentWindow(goal, now)!)
      ..id = 21
      ..status = 'skipped'
      ..fulfilledAt = now;
    const action = ChatbotAction(type: ChatbotActionType.updateGoal, payload: {
      'goalRef': 'sr_12345678-1234-4234-8234-123456789012',
      'patch': {'stepUpPercent': null}
    });
    final update = ReviewedGoalUpdate.fromResolvedSnapshot(
        snapshot: SaraFinanceSnapshot.fromRecords(
            ownerUid: 'owner',
            conversationId: 'conversation',
            sessionEpoch: 1,
            asOf: now,
            goals: [goal],
            accounts: [],
            transactions: [],
            occurrences: [occurrence],
            preferences: {}),
        goalUuid: goal.uuid,
        action: action);
    var applied = 0;
    await tester.pumpWidget(GetMaterialApp(
        home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(1.5)),
            child: Scaffold(
                body: ActionReviewBottomSheet(
                    actions: const [action],
                    goalUpdates: {0: update},
                    onApply: () async {
                      applied++;
                      return ChatbotActionExecutionResult.success(
                          'Goal updated.');
                    })))));
    await tester.pumpAndSettle();
    expect(find.textContaining('Current contribution \$5500'), findsOneWidget);
    expect(find.textContaining('Proposed contribution \$5500'), findsOneWidget);
    expect(find.textContaining('10.0% every year → Off'), findsOneWidget);
    expect(find.textContaining('Starts 2026-02-05'), findsOneWidget);
    expect(find.textContaining('23 contributions'), findsOneWidget);
    expect(find.textContaining('private-goal-id'), findsNothing);
    expect(tester.takeException(), isNull);
    expect(applied, 0);
  });
}
