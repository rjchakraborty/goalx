import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/services/reviewed_record_update.dart';
import 'package:goal_x/services/reviewed_preference_update.dart';
import 'package:goal_x/services/reviewed_action_receipt_store.dart';
import 'package:goal_x/modules/ai_chatbot/services/sara_finance_snapshot.dart';
import 'package:goal_x/services/reviewed_goal_update.dart';
import 'package:goal_x/modules/ai_chatbot/models/chatbot_action.dart';
import 'package:goal_x/modules/ai_chatbot/widgets/action_review_bottom_sheet.dart';
import 'package:goal_x/modules/ai_chatbot/services/chatbot_action_executor.dart';

void main() {
  tearDown(Get.reset);

  testWidgets('account review uses readable types without rewriting the proposal',
      (tester) async {
    for (final entry in {
      'fixedDeposit': 'Fixed deposit',
      'bankSavings': 'Bank account',
      'piggyBank': 'Cash / Piggy bank',
      'mutualFund': 'Mutual fund',
      'other': 'Other',
      'futureAccountType': 'Future Account Type',
    }.entries) {
      final action = ChatbotAction(type: ChatbotActionType.createAccount,
          payload: {'name': 'Review account', 'type': entry.key, 'balance': 100});
      await tester.pumpWidget(GetMaterialApp(home: Scaffold(
        body: ActionReviewBottomSheet(actions: [action], onApply: () async =>
            ChatbotActionExecutionResult.failure('Not applied')),
      )));
      await tester.pumpAndSettle();
      expect(find.text('Review account • ${entry.value} • Balance \$100'), findsOneWidget);
      expect(action.payload['type'], entry.key);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('account type change review keeps original values and readable labels',
      (tester) async {
    final account = Account(name: 'Savings', accountType: 'bankSavings', currentBalance: 100);
    final action = ChatbotAction(type: ChatbotActionType.updateAccount, payload: {
      'accountRef': 'sr_12345678-1234-4234-8234-123456789012',
      'patch': {'type': 'fixedDeposit'},
    });
    final update = ReviewedRecordUpdate.prepare(snapshot: SaraFinanceSnapshot.fromRecords(
        ownerUid: 'owner', conversationId: 'conversation', sessionEpoch: 1,
        asOf: DateTime(2026, 10, 23), goals: [], accounts: [account],
        transactions: [], occurrences: [], preferences: {}),
        targetUuid: account.uuid, action: action);
    await tester.pumpWidget(GetMaterialApp(home: Scaffold(
      body: ActionReviewBottomSheet(actions: [action], recordUpdates: {0: update},
          onApply: () async => ChatbotActionExecutionResult.failure('Not applied')),
    )));
    await tester.pumpAndSettle();
    expect(find.textContaining('Account type: Bank account → Fixed deposit'), findsOneWidget);
    expect(account.accountType, 'bankSavings');
    expect(update.plan['accountAfter']['accountType'], 'fixedDeposit');
    expect(tester.takeException(), isNull);
  });

  testWidgets('missing Smart suggestions preference reviews its actual off default', (tester) async {
    const origin = ReviewedActionOrigin(ownerUid: 'owner', conversationId: 'conversation', messageStorageId: 'message');
    const action = ChatbotAction(type: ChatbotActionType.updatePreferences, payload: {'patch': {'smartSuggestions': true}});
    final update = ReviewedPreferenceUpdate.restore(origin: origin, rawActionIndex: 0, action: action,
        plan: {'version': 1, 'kind': 'goalPreferences', 'operationId': origin.operationId(0),
          'actionHash': ReviewedActionReceiptStore.hashAction(action), 'action': action.toJson(),
          'before': <String, dynamic>{}, 'after': {'ai_suggestions_enabled': true}});
    await tester.pumpWidget(GetMaterialApp(home: Scaffold(body: ActionReviewBottomSheet(
        actions: const [action], preferenceUpdates: {0: update},
        onApply: () async => ChatbotActionExecutionResult.failure('Not applied')))));
    await tester.pumpAndSettle();
    expect(find.textContaining('Smart suggestions: Off → On'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('notification review omits unchanged implicit defaults', (tester) async {
    const origin = ReviewedActionOrigin(ownerUid: 'owner', conversationId: 'conversation', messageStorageId: 'message');
    const action = ChatbotAction(type: ChatbotActionType.updatePreferences, payload: {'patch': {
      'notificationsEnabled': true, 'goalRemindersEnabled': true, 'milestonesEnabled': true}});
    final update = ReviewedPreferenceUpdate.restore(origin: origin, rawActionIndex: 0, action: action,
        plan: {'version': 1, 'kind': 'goalPreferences', 'operationId': origin.operationId(0),
          'actionHash': ReviewedActionReceiptStore.hashAction(action), 'action': action.toJson(),
          'before': <String, dynamic>{}, 'after': {'notifications_enabled': true,
            'notifications_goal_reminders_enabled': true, 'notifications_milestones_enabled': true}});
    await tester.pumpWidget(GetMaterialApp(home: Scaffold(body: ActionReviewBottomSheet(
        actions: const [action], preferenceUpdates: {0: update},
        onApply: () async => ChatbotActionExecutionResult.failure('Not applied')))));
    await tester.pumpAndSettle();
    expect(find.textContaining('Notifications: Off → On'), findsOneWidget);
    expect(find.textContaining('On → On'), findsNothing);
    expect(find.textContaining('Reminders also require device permission.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final type in [ChatbotActionType.updatePreferences, ChatbotActionType.updateAccount,
    ChatbotActionType.deleteTransaction]) {
    testWidgets('${type.name} requires its original trusted review', (tester) async {
      await tester.pumpWidget(GetMaterialApp(home: Scaffold(body: ActionReviewBottomSheet(
          actions: [ChatbotAction(type: type, payload: const {})],
          onApply: () async => ChatbotActionExecutionResult.success('Unexpected')))));
      await tester.pumpAndSettle();
      expect(tester.widget<ElevatedButton>(find.byType(ElevatedButton)).onPressed, isNull);
      expect(find.textContaining('must be reviewed before applying'), findsOneWidget);
    });
  }

  testWidgets('activity review discloses stored target and exact reversal', (tester) async {
    final account = Account(name: 'Travel savings', accountType: 'bankSavings', currentBalance: 1250);
    final goal = SavingsGoal(title: 'Travel', type: 'custom', priority: 'medium', targetAmount: 5000, targetDate: DateTime(2030));
    final transaction = AccountTransaction(accountId: account.id, accountUuid: account.uuid, goalUuid: goal.uuid,
        amount: 250, type: 'credit', date: DateTime(2026, 10, 1));
    final action = ChatbotAction(type: ChatbotActionType.deleteTransaction, title: 'Invented target',
        payload: {'activityRef': 'sr_12345678-1234-4234-8234-123456789012'});
    final update = ReviewedRecordUpdate.prepare(snapshot: SaraFinanceSnapshot.fromRecords(
        ownerUid: 'owner', conversationId: 'conversation', sessionEpoch: 1, asOf: DateTime(2026, 10, 21),
        goals: [goal], accounts: [account], transactions: [transaction], occurrences: [], preferences: {}),
        targetUuid: transaction.uuid, action: action);
    await tester.pumpWidget(GetMaterialApp(home: Scaffold(body: ActionReviewBottomSheet(
        actions: [action], recordUpdates: {0: update},
        onApply: () async => ChatbotActionExecutionResult.failure('Not applied')))));
    await tester.pumpAndSettle();
    expect(find.textContaining('Travel savings · Travel'), findsOneWidget);
    expect(find.textContaining('Recorded account balance: \$1250 → \$1000'), findsOneWidget);
    expect(find.textContaining('No real money moves.'), findsOneWidget);
    expect(find.text('Invented target'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final overlay in [false, true]) {
    testWidgets('successful review closes its own route (overlay: $overlay)',
        (tester) async {
      final pending = Completer<ChatbotActionExecutionResult>();
      await tester.pumpWidget(GetMaterialApp(
        home: Scaffold(
          body: TextButton(
            onPressed: () => Get.bottomSheet(
              ActionReviewBottomSheet(
                actions: const [
                  ChatbotAction(
                    type: ChatbotActionType.updateTransaction,
                    payload: {'transactionUuid': 'existing', 'amount': 1.5},
                  ),
                ],
                onApply: () => pending.future,
              ),
              isScrollControlled: true,
            ),
            child: const Text('Open review'),
          ),
        ),
      ));
      await tester.tap(find.text('Open review'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Apply'));
      await tester.pump();
      if (overlay) {
        Get.dialog(const AlertDialog(title: Text('Incoming backup')));
        await tester.pump(const Duration(milliseconds: 400));
      }
      pending.complete(ChatbotActionExecutionResult.success('Saved'));
      await tester.pumpAndSettle();
      expect(find.text('Incoming backup'),
          overlay ? findsOneWidget : findsNothing);
      expect(find.byType(ActionReviewBottomSheet, skipOffstage: false),
          findsNothing,
          reason: 'Completion must remove only the original review route.');
      if (overlay) {
        await Get.key.currentState!.maybePop();
        await tester.pumpAndSettle();
      }
      expect(find.text('Open review'), findsOneWidget);
      expect(Get.key.currentState!.canPop(), isFalse);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('pending review cannot be dismissed by system back',
      (tester) async {
    final pending = Completer<ChatbotActionExecutionResult>();
    await tester.pumpWidget(GetMaterialApp(
      home: Scaffold(
          body: TextButton(
        onPressed: () => Get.bottomSheet(
          ActionReviewBottomSheet(
            actions: const [
              ChatbotAction(
                type: ChatbotActionType.updateTransaction,
                payload: {'transactionUuid': 'existing', 'amount': 1.5},
              )
            ],
            onApply: () => pending.future,
          ),
          isScrollControlled: true,
        ),
        child: const Text('Open review'),
      )),
    ));
    await tester.tap(find.text('Open review'));
    await tester.pumpAndSettle();
    await Get.key.currentState!.maybePop();
    await tester.pumpAndSettle();
    expect(find.byType(ActionReviewBottomSheet), findsNothing);
    await tester.tap(find.text('Open review'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apply'));
    await tester.pump();
    expect(Get.key.currentState!.canPop(), isTrue);
    await Get.key.currentState!.maybePop();
    await tester.pump(const Duration(milliseconds: 400));
    pending.complete(ChatbotActionExecutionResult.failure('Not applied'));
    await tester.pumpAndSettle();
    expect(find.byType(ActionReviewBottomSheet), findsOneWidget,
        reason: 'An in-flight financial save must retain its review route.');
    await Get.key.currentState!.maybePop();
    await tester.pumpAndSettle();
    expect(find.byType(ActionReviewBottomSheet), findsNothing,
        reason: 'A settled review must allow navigation again.');
  });

  for (final type in ChatbotActionType.values.where((type) => !const {
    ChatbotActionType.updatePreferences, ChatbotActionType.updateAccount,
    ChatbotActionType.deleteTransaction}.contains(type))) {
    testWidgets('${type.name} review preserves fractional proposal amounts',
        (tester) async {
      final action = ChatbotAction(
          type: type,
          payload: type == ChatbotActionType.updateGoal
              ? {
                  'goalRef': 'sr_12345678-1234-4234-8234-123456789012',
                  'patch': {'targetAmount': 1234.567},
                }
              : {
                  'name': 'Savings',
                  'title': 'Target',
                  'balance': 1234.567,
                  'amount': 1234.567,
                  'targetAmount': 1234.567,
                });
      final updates = <int, ReviewedGoalUpdate>{};
      if (type == ChatbotActionType.updateGoal) {
        final goal = SavingsGoal(
            uuid: 'private-goal-id',
            title: 'Target',
            type: 'custom',
            priority: 'medium',
            targetAmount: 1000,
            targetDate: DateTime(2027),
            created_at: DateTime(2025))
          ..id = 11;
        updates[0] = ReviewedGoalUpdate.fromResolvedSnapshot(
            snapshot: SaraFinanceSnapshot.fromRecords(
                ownerUid: 'owner',
                conversationId: 'conversation',
                sessionEpoch: 1,
                asOf: DateTime(2026),
                goals: [goal],
                accounts: [],
                transactions: [],
                occurrences: [],
                preferences: {}),
            goalUuid: goal.uuid,
            action: action);
      }
      await tester.pumpWidget(GetMaterialApp(
          home: Scaffold(
        body: ActionReviewBottomSheet(
            goalUpdates: updates,
            onApply: () async =>
                ChatbotActionExecutionResult.failure('Not applied'),
            actions: [action]),
      )));
      await tester.pumpAndSettle();
      expect(find.textContaining('\$1234.567'), findsOneWidget);
      expect(find.textContaining('\$1234.57'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('one-time goal review discloses reminders without unchanged comparisons',
      (tester) async {
    final goal = SavingsGoal(title: 'Trip', type: 'custom', priority: 'medium',
        targetAmount: 1000, targetDate: DateTime(2030), created_at: DateTime(2025))
      ..id = 11;
    const action = ChatbotAction(type: ChatbotActionType.updateGoal, payload: {
      'goalRef': 'sr_12345678-1234-4234-8234-123456789012',
      'patch': {'remindersEnabled': false}});
    final update = ReviewedGoalUpdate.fromResolvedSnapshot(
        snapshot: SaraFinanceSnapshot.fromRecords(ownerUid: 'owner',
            conversationId: 'conversation', sessionEpoch: 1, asOf: DateTime(2026),
            goals: [goal], accounts: [], transactions: [], occurrences: [], preferences: {}),
        goalUuid: goal.uuid, action: action);
    await tester.pumpWidget(GetMaterialApp(home: Scaffold(body: ActionReviewBottomSheet(
        actions: const [action], goalUpdates: {0: update},
        onApply: () async => ChatbotActionExecutionResult.failure('Not applied')))));
    await tester.pumpAndSettle();
    expect(find.textContaining('Goal reminders: On → Off'), findsOneWidget);
    expect(find.textContaining('Trip → Trip'), findsNothing);
    expect(find.textContaining('Target date'), findsNothing);
    expect(find.textContaining('Target \$1000'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('goal update without a trusted plan cannot be approved',
      (tester) async {
    var applied = 0;
    await tester.pumpWidget(GetMaterialApp(
        home: Scaffold(
            body: ActionReviewBottomSheet(
                actions: const [
          ChatbotAction(type: ChatbotActionType.updateGoal, payload: {
            'goalRef': 'sr_12345678-1234-4234-8234-123456789012',
            'patch': {'targetAmount': 1234.567},
          }),
        ],
                onApply: () async {
                  applied++;
                  return ChatbotActionExecutionResult.success('Saved');
                }))));
    await tester.pumpAndSettle();
    expect(find.textContaining('Current goal records must be reviewed'),
        findsOneWidget);
    expect(find.textContaining('\$1234.567'), findsNothing);
    expect(tester.widget<ElevatedButton>(find.byType(ElevatedButton)).onPressed,
        isNull);
    expect(applied, 0);
  });

  testWidgets('review retains small amounts and significant integer zeroes',
      (tester) async {
    for (final entry in <num, String>{
      0: '\$0',
      1200.0: '\$1200',
      0.01: '\$0.01',
      0.0000001: '\$1e-7',
      999999999999.001: '\$999999999999.001',
    }.entries) {
      await tester.pumpWidget(GetMaterialApp(
          home: Scaffold(
        body: ActionReviewBottomSheet(
            onApply: () async =>
                ChatbotActionExecutionResult.failure('Not applied'),
            actions: [
              ChatbotAction(type: ChatbotActionType.createAccount, payload: {
                'name': 'Savings',
                'balance': entry.key,
              }),
            ]),
      )));
      await tester.pumpAndSettle();
      expect(find.textContaining('Balance ${entry.value}'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('review heading shows executable kind despite a generated title',
      (tester) async {
    await tester.pumpWidget(GetMaterialApp(
        home: Scaffold(
      body: ActionReviewBottomSheet(
          onApply: () async =>
              ChatbotActionExecutionResult.failure('Not applied'),
          actions: const [
            ChatbotAction(
                type: ChatbotActionType.createGoal,
                title: 'Create Bank Savings Account',
                payload: {
                  'title': 'A goal',
                  'targetAmount': 1200,
                  'targetDate': '2030-10-09'
                }),
          ]),
    )));
    await tester.pumpAndSettle();
    expect(find.text('Create goal'), findsOneWidget);
    expect(find.text('Create Bank Savings Account'), findsNothing);
    expect(find.textContaining('Target \$1200'), findsOneWidget);
  });

  testWidgets(
    'recurring AI review explains saving and payment plans before apply',
    (tester) async {
      await tester.pumpWidget(
        GetMaterialApp(
          home: Scaffold(
            body: ActionReviewBottomSheet(
              onApply: () async =>
                  ChatbotActionExecutionResult.failure('Not applied.'),
              actions: const [
                ChatbotAction(
                  type: ChatbotActionType.createGoal,
                  payload: {
                    'title': 'Weekly SIP',
                    'goalMode': 'recurringContribution',
                    'cycleTargetAmount': 5000,
                    'overallTargetAmount': 500000,
                    'recurrenceFrequency': 'weekly',
                    'recurrenceInterval': 2,
                    'recurrenceAnchorDate': '2026-08-01',
                    'recurrenceEndType': 'ongoing',
                    'fundingFrequency': 'monthly',
                    'carryForward': false,
                    'remindersEnabled': true,
                  },
                ),
                ChatbotAction(
                  type: ChatbotActionType.createGoal,
                  payload: {
                    'title': 'Home EMI',
                    'goalMode': 'recurringObligation',
                    'cycleTargetAmount': 32000,
                    'recurrenceFrequency': 'monthly',
                    'recurrenceInterval': 1,
                    'recurrenceAnchorDate': '2026-08-05',
                    'recurrenceEndType': 'occurrenceCount',
                    'recurrenceCount': 120,
                    'fundingFrequency': 'manual',
                    'carryForward': false,
                    'remindersEnabled': false,
                  },
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('Recurring saving'), findsOneWidget);
      expect(find.textContaining('Every 2 weeks'), findsOneWidget);
      expect(
        find.textContaining('Funding: monthly / salary day'),
        findsOneWidget,
      );
      expect(
        find.textContaining('Extra savings do not carry forward'),
        findsOneWidget,
      );
      expect(find.textContaining('Overall corpus \$500000'), findsOneWidget);
      expect(find.textContaining('Due-date reminders on'), findsOneWidget);

      expect(find.textContaining('Recurring payment'), findsOneWidget);
      expect(find.textContaining('\$32000 due each cycle'), findsOneWidget);
      expect(find.textContaining('Funding: record manually'), findsOneWidget);
      expect(
        find.textContaining('Unused reserve stays available'),
        findsOneWidget,
      );
      expect(find.textContaining('Due-date reminders off'), findsOneWidget);
    },
  );

  const actions = [
    ChatbotAction(
        type: ChatbotActionType.createAccount, payload: {'name': 'First'}),
    ChatbotAction(
        type: ChatbotActionType.createAccount, payload: {'name': 'Second'}),
  ];
  Map<String, dynamic> outcome(int index, String state,
          {bool started = false}) =>
      {
        'rawActionIndex': index,
        'state': state,
        'attemptStarted': started,
      };
  Future<void> show(WidgetTester tester,
      Future<ChatbotActionExecutionResult> Function() apply,
      {double scale = 1}) async {
    await tester.pumpWidget(GetMaterialApp(
        home: MediaQuery(
      data: MediaQueryData(
          size: const Size(375, 520), textScaler: TextScaler.linear(scale)),
      child: Scaffold(
          body: ActionReviewBottomSheet(
              actions: actions,
              rawActionIndices: const [0, 2],
              onApply: apply)),
    )));
    await tester.pumpAndSettle();
  }

  testWidgets('partial outcomes retain raw indices and permit remaining retry',
      (tester) async {
    var calls = 0;
    await show(
        tester,
        () async => ChatbotActionExecutionResult(
              success: ++calls == 2,
              message: calls == 1 ? 'One change saved.' : 'Changes saved.',
              details: {
                'outcomes': [
                  outcome(0, 'committed'),
                  outcome(2, calls == 1 ? 'notApplied' : 'committed')
                ]
              },
            ));
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(find.text('1 of 2 changes applied.'), findsOneWidget);
    expect(find.text('Not applied'), findsOneWidget);
    expect(find.text('Retry remaining'), findsOneWidget);
    expect(
        find.byWidgetPredicate((widget) =>
            widget is Semantics &&
            widget.properties.identifier == 'action-review-status-2'),
        findsOneWidget);
    await tester.tap(find.text('Retry remaining'));
    await tester.pumpAndSettle();
    expect(calls, 2);
    expect(find.text('2 of 2 changes applied.'), findsOneWidget);
    expect(tester.widget<ElevatedButton>(find.byType(ElevatedButton)).onPressed,
        isNull);
  });

  testWidgets(
      'uncertain save blocks another apply and stays readable at large text',
      (tester) async {
    tester.view.physicalSize = const Size(375, 520);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var calls = 0;
    await show(tester, () async {
      calls++;
      return ChatbotActionExecutionResult.failure('Recover the previous save.',
          details: {
            'outcomes': [
              outcome(0, 'committed'),
              outcome(2, 'uncertain', started: true)
            ]
          });
    }, scale: 2);
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(find.text('Needs recovery'), findsOneWidget);
    expect(tester.widget<ElevatedButton>(find.byType(ElevatedButton)).onPressed,
        isNull);
    expect(find.text('Close'), findsOneWidget);
    expect(calls, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('unverified exception never labels an unknown save unapplied',
      (tester) async {
    await show(tester, () async => throw StateError('Unverified outcome'));
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(find.text('Not verified'), findsNWidgets(2));
    expect(find.text('Not applied'), findsNothing);
    expect(find.text('0 confirmed applied; remaining outcomes not verified.'),
        findsOneWidget);
    expect(tester.widget<ElevatedButton>(find.byType(ElevatedButton)).onPressed,
        isNull);
  });

  testWidgets(
      'pending save disables apply and cancellation until outcome settles',
      (tester) async {
    final pending = Completer<ChatbotActionExecutionResult>();
    var calls = 0;
    await show(tester, () {
      calls++;
      return pending.future;
    });
    await tester.tap(find.text('Apply'));
    await tester.pump();
    expect(tester.widget<ElevatedButton>(find.byType(ElevatedButton)).onPressed,
        isNull);
    expect(tester.widget<OutlinedButton>(find.byType(OutlinedButton)).onPressed,
        isNull);
    pending.complete(
        ChatbotActionExecutionResult.failure('No change saved.', details: {
      'outcomes': [outcome(0, 'notApplied'), outcome(2, 'prepared')]
    }));
    await tester.pumpAndSettle();
    expect(calls, 1);
    expect(find.text('Try again'), findsOneWidget);
  });
}
