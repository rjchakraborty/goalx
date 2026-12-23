import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:dropdown_button2/dropdown_button2.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:goal_x/controllers/goal_controller.dart';
import 'package:goal_x/controllers/home_controller.dart';
import 'package:goal_x/controllers/transaction_controller.dart';
import 'package:goal_x/controllers/user_profile_controller.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/currency.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/screens/dashboard_screen.dart';
import 'package:goal_x/theme/design_tokens.dart';
import 'package:goal_x/utils/app_theme.dart';
import 'package:goal_x/utils/datetime_utils.dart';
import 'package:goal_x/widgets/transaction_edit_dialog.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => Get.testMode = true);
  tearDown(Get.reset);

  testWidgets('empty dashboard settles from sync state without adding any rows',
      (tester) async {
    await _pumpDashboard(tester, size: const Size(390, 844));
    final profile = UserProfileController.to;
    profile.initialFinanceSyncState.value = InitialFinanceSyncState.pending;
    await tester.pump();
    expect(find.text('Syncing saved goals…'), findsOneWidget);
    expect(find.text('Syncing saved transactions…'), findsOneWidget);
    expect(find.text('No Goals Yet'), findsNothing);

    profile.initialFinanceSyncState.value = InitialFinanceSyncState.idle;
    await tester.pump();
    expect(find.text('Syncing saved goals…'), findsNothing);
    expect(find.text('Syncing saved transactions…'), findsNothing);
    expect(find.text('No Goals Yet'), findsOneWidget);
    expect(find.text('No Transactions Yet'), findsOneWidget);
    expect(GoalController.to.goals, isEmpty);
    expect(TransactionController.to.transactions, isEmpty);
    expect(tester.takeException(), isNull);
  });

  const longGoalTitle =
      'Build a fully funded family emergency reserve before next monsoon';

  for (final size in [const Size(402, 874), const Size(360, 800)]) {
    testWidgets(
      'dashboard goal rail keeps its edge inset, next-card peek, and title semantics at ${size.width.toInt()}x${size.height.toInt()}',
      (tester) async {
        final semantics = tester.ensureSemantics();
        final goals = [
          _goal(uuid: 'long-title', title: longGoalTitle),
          _goal(uuid: 'next-goal', title: 'New laptop'),
        ];

        await _pumpDashboard(
          tester,
          size: size,
          goals: goals,
        );

        final rail = find.byKey(const ValueKey('dashboard-goal-rail'));
        final railList = find.descendant(
          of: rail,
          matching: find.byType(ListView),
        );
        final firstCard =
            find.byKey(const ValueKey('dashboard-goal-long-title'));
        final nextCard = find.byKey(const ValueKey('dashboard-goal-next-goal'));
        final title = find.text(longGoalTitle);

        expect(rail, findsOneWidget);
        expect(
            find.bySemanticsIdentifier('dashboard-goal-rail'), findsOneWidget);
        expect(railList, findsOneWidget);
        expect(firstCard, findsOneWidget);
        expect(nextCard, findsOneWidget);
        expect(title, findsOneWidget);

        final list = tester.widget<ListView>(railList);
        expect(list.scrollDirection, Axis.horizontal);
        expect(
          list.padding,
          const EdgeInsets.fromLTRB(
            DesignTokens.spacingL,
            0,
            DesignTokens.spacingXl,
            DesignTokens.spacingS,
          ),
        );

        final expectedCardWidth =
            (size.width - DesignTokens.spacingL - DesignTokens.spacingM - 52)
                .clamp(240.0, 340.0)
                .toDouble();
        final railRect = tester.getRect(rail);
        final firstCardRect = tester.getRect(firstCard);
        final nextCardRect = tester.getRect(nextCard);
        expect(firstCardRect.width, closeTo(expectedCardWidth, 0.1));
        expect(
          firstCardRect.left,
          greaterThanOrEqualTo(railRect.left + DesignTokens.spacingL),
        );
        expect(nextCardRect.left, lessThan(railRect.right));
        expect(nextCardRect.right, greaterThan(railRect.right));

        final titleWidget = tester.widget<Text>(title);
        expect(titleWidget.maxLines, 2);
        expect(titleWidget.overflow, TextOverflow.ellipsis);
        expect(titleWidget.semanticsLabel, longGoalTitle);
        expect(
          find.bySemanticsLabel(RegExp(RegExp.escape(longGoalTitle))),
          findsOneWidget,
        );
        semantics.dispose();
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('Goals and View All remain usable at 1.3x text scale',
      (tester) async {
    await _pumpDashboard(
      tester,
      size: const Size(360, 800),
      textScale: 1.3,
      goals: [_goal(uuid: 'accessible-goal', title: longGoalTitle)],
    );

    final goalsHeading = find.text('Goals');
    final viewAllLabel = find.text('View All');
    final viewAllButton = find.ancestor(
      of: viewAllLabel,
      matching: find.byType(TextButton),
    );

    expect(goalsHeading, findsOneWidget);
    expect(viewAllLabel, findsOneWidget);
    expect(viewAllButton, findsOneWidget);
    expect(viewAllButton.hitTestable(), findsOneWidget);
    expect(tester.widget<TextButton>(viewAllButton).onPressed, isNotNull);
    expect(
      tester.getRect(goalsHeading).right,
      lessThanOrEqualTo(tester.getRect(viewAllButton).left),
    );
    expect(
      find.byKey(const ValueKey('dashboard-goal-rail')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('dashboard-goal-accessible-goal')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  for (final brightness in Brightness.values) {
    testWidgets(
      'Goal Pulse keeps primary and supporting text readable in $brightness',
      (tester) async {
        final theme = brightness == Brightness.light
            ? AppTheme.lightTheme()
            : AppTheme.darkTheme();
        final goal = _goal(
          uuid: 'pulse-contrast-${brightness.name}',
          title: 'Emergency reserve',
        )..monthlyCommitment = 1000;

        await _pumpDashboard(
          tester,
          size: const Size(402, 874),
          goals: [goal],
          theme: theme,
        );

        final card = find.byKey(
          ValueKey('goal-pulse-dashboard-${goal.uuid}'),
        );
        final title = find.descendant(
          of: card,
          matching: find.text('Emergency reserve'),
        );
        final progress = find.descendant(
          of: card,
          matching: find.text('₹ 0.00 recorded of ₹ 1000.00 this month'),
        );
        final gap = find.descendant(
          of: card,
          matching: find.text(
            '₹ 1000.00 left — adjust the rhythm if this month changed.',
          ),
        );

        expect(card, findsOneWidget);
        expect(title, findsOneWidget);
        expect(progress, findsOneWidget);
        expect(gap, findsOneWidget);

        final titleColor = tester.widget<Text>(title).style!.color!;
        final progressColor = tester.widget<Text>(progress).style!.color!;
        final gapColor = tester.widget<Text>(gap).style!.color!;
        final surface = tester
            .widget<Material>(
              find.descendant(of: card, matching: find.byType(Material)).first,
            )
            .color!;

        expect(titleColor, theme.colorScheme.onSurface);
        expect(progressColor, theme.colorScheme.onSurface);
        expect(gapColor, theme.colorScheme.onSurfaceVariant);
        expect(titleColor.a, 1);
        expect(progressColor.a, 1);
        expect(gapColor.a, 1);
        expect(titleColor, isNot(gapColor));
        expect(_contrast(titleColor, surface), greaterThanOrEqualTo(4.5));
        expect(_contrast(progressColor, surface), greaterThanOrEqualTo(4.5));
        expect(_contrast(gapColor, surface), greaterThanOrEqualTo(4.5));
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
      'Goal Pulse qualifies pending empty activity without settled claims',
      (tester) async {
    final goal = _goal(uuid: 'pending-pulse', title: 'Pending monthly rhythm')
      ..monthlyCommitment = 1000;
    await _pumpDashboard(
      tester,
      size: const Size(360, 800),
      goals: [goal],
    );
    final card = find.byKey(ValueKey('goal-pulse-dashboard-${goal.uuid}'));
    expect(
      find.descendant(
        of: card,
        matching: find.text('₹ 0.00 recorded of ₹ 1000.00 this month'),
      ),
      findsOneWidget,
    );

    UserProfileController.to.initialFinanceSyncState.value =
        InitialFinanceSyncState.pending;
    TransactionController.to.loadState.value = TransactionLoadState.loading;
    await tester.pump();

    final displayed = tester
        .widgetList<Text>(
            find.descendant(of: card, matching: find.byType(Text)))
        .map((text) => text.data)
        .join(' | ');
    expect(
      find.descendant(
        of: card,
        matching: find.text('Syncing saved activity…'),
      ),
      findsOneWidget,
      reason:
          'Pending Pulse must qualify its actual financial copy: $displayed',
    );
    expect(
      find.descendant(
        of: card,
        matching: find.text('₹ 0.00 recorded of ₹ 1000.00 this month'),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: card,
        matching: find.textContaining('left — adjust the rhythm'),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: card,
        matching: find.text('₹ 1000.00 planned monthly rhythm'),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('Goal Pulse failed empty sync returns to settled on state alone',
      (tester) async {
    final goal =
        _goal(uuid: 'failed-pulse', title: 'Unavailable monthly rhythm')
          ..monthlyCommitment = 1000;
    await _pumpDashboard(
      tester,
      size: const Size(360, 800),
      goals: [goal],
    );
    final card = find.byKey(ValueKey('goal-pulse-dashboard-${goal.uuid}'));
    UserProfileController.to.initialFinanceSyncState.value =
        InitialFinanceSyncState.failed;
    await tester.pump();

    expect(
        _pulseText(card, 'Saved activity could not refresh.'), findsOneWidget);
    expect(
        _pulseText(card, '₹ 1000.00 planned monthly rhythm'), findsOneWidget);
    expect(_pulseText(card, '₹ 0.00 recorded of ₹ 1000.00 this month'),
        findsNothing);
    expect(_pulseText(card, '₹ 0.00 recorded this month on this device'),
        findsNothing);
    expect(
      find.descendant(
          of: card, matching: find.textContaining('left — adjust the rhythm')),
      findsNothing,
    );

    UserProfileController.to.initialFinanceSyncState.value =
        InitialFinanceSyncState.idle;
    await tester.pump();

    expect(_pulseText(card, 'Saved activity could not refresh.'), findsNothing);
    expect(_pulseText(card, '₹ 0.00 recorded of ₹ 1000.00 this month'),
        findsOneWidget);
    expect(TransactionController.to.transactions, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Goal Pulse observes local loading and unavailable states alone',
      (tester) async {
    final goal = _goal(uuid: 'local-pulse', title: 'Local monthly rhythm')
      ..monthlyCommitment = 1000;
    await _pumpDashboard(
      tester,
      size: const Size(360, 800),
      goals: [goal],
    );
    final card = find.byKey(ValueKey('goal-pulse-dashboard-${goal.uuid}'));
    TransactionController.to.loadState.value = TransactionLoadState.loading;
    await tester.pump();
    expect(_pulseText(card, 'Syncing saved activity…'), findsOneWidget);
    expect(_pulseText(card, '₹ 0.00 recorded of ₹ 1000.00 this month'),
        findsNothing);

    TransactionController.to.loadState.value = TransactionLoadState.unavailable;
    await tester.pump();
    expect(_pulseText(card, 'Syncing saved activity…'), findsNothing);
    expect(
        _pulseText(card, 'Saved activity could not refresh.'), findsOneWidget);

    TransactionController.to.loadState.value = TransactionLoadState.ready;
    await tester.pump();
    expect(_pulseText(card, 'Saved activity could not refresh.'), findsNothing);
    expect(_pulseText(card, '₹ 0.00 recorded of ₹ 1000.00 this month'),
        findsOneWidget);
    expect(TransactionController.to.transactions, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Goal Pulse distinguishes planned rhythm from a reduced target',
      (tester) async {
    final now = DateTime.now();
    final goal =
        _goal(uuid: 'reduced-target-pulse', title: 'Almost funded goal')
          ..monthlyCommitment = 1000;
    final records = [
      _transaction(
        uuid: 'opening-progress',
        goalUuid: goal.uuid,
        date: DateTime(now.year, now.month, 0),
        amount: 49900,
        type: TransactionType.credit,
      ),
      _transaction(
        uuid: 'current-saving',
        goalUuid: goal.uuid,
        date: DateTime(now.year, now.month, 1),
        amount: 100,
        type: TransactionType.credit,
      ),
      _transaction(
        uuid: 'current-withdrawal',
        goalUuid: goal.uuid,
        date: DateTime(now.year, now.month, 1),
        amount: 25,
        type: TransactionType.debit,
      ),
    ];
    final originalGoal = goal.toJson();
    final originalRecords = records.map((tx) => tx.toJson()).toList();
    await _pumpDashboard(tester,
        size: const Size(360, 800), goals: [goal], transactions: records);
    final card = find.byKey(ValueKey('goal-pulse-dashboard-${goal.uuid}'));
    final rail = find.byKey(const ValueKey('dashboard-goal-rail'));
    final settledRailHeight = tester.getSize(rail).height;
    UserProfileController.to.initialFinanceSyncState.value =
        InitialFinanceSyncState.pending;
    await tester.pump();

    expect(_pulseText(card, '₹ 75.00 recorded this month on this device'),
        findsOneWidget);
    expect(
        _pulseText(card, '₹ 1000.00 planned monthly rhythm'), findsOneWidget);
    expect(_pulseText(card, '₹ 75.00 recorded of ₹ 100.00 this month'),
        findsNothing);
    expect(_pulseText(card, '₹ 100.00 planned monthly rhythm'), findsNothing);
    expect(tester.getSize(rail).height, greaterThan(settledRailHeight));

    UserProfileController.to.initialFinanceSyncState.value =
        InitialFinanceSyncState.idle;
    TransactionController.to.loadState.value = TransactionLoadState.unavailable;
    await tester.pump();
    expect(
        _pulseText(card, 'Saved activity could not refresh.'), findsOneWidget);
    expect(_pulseText(card, '₹ 75.00 recorded this month on this device'),
        findsOneWidget);
    expect(
      find.descendant(
          of: card, matching: find.textContaining('left — adjust the rhythm')),
      findsNothing,
    );

    TransactionController.to.loadState.value = TransactionLoadState.ready;
    await tester.pump();
    expect(_pulseText(card, '₹ 75.00 recorded of ₹ 100.00 this month'),
        findsOneWidget);
    expect(
      _pulseText(
          card, '₹ 25.00 left — adjust the rhythm if this month changed.'),
      findsOneWidget,
    );
    expect(_pulseText(card, '₹ 1000.00 planned monthly rhythm'), findsNothing);
    expect(tester.getSize(rail).height, settledRailHeight);
    expect(goal.toJson(), originalGoal);
    expect(records.map((tx) => tx.toJson()), originalRecords);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'Goal Pulse qualifies partial arrivals before confirming achieved',
      (tester) async {
    final now = DateTime.now();
    final goal = _goal(uuid: 'partial-pulse', title: 'Partial monthly rhythm')
      ..monthlyCommitment = 1000;
    await _pumpDashboard(
      tester,
      size: const Size(360, 800),
      goals: [goal],
    );
    final card = find.byKey(ValueKey('goal-pulse-dashboard-${goal.uuid}'));
    UserProfileController.to.initialFinanceSyncState.value =
        InitialFinanceSyncState.pending;
    await tester.pump();
    TransactionController.to.transactions.assignAll([
      _transaction(
        uuid: 'older-saving',
        goalUuid: goal.uuid,
        date: DateTime(now.year, now.month, 0),
        amount: 5000,
        type: TransactionType.credit,
      ),
      _transaction(
        uuid: 'partial-saving',
        goalUuid: goal.uuid,
        date: DateTime(now.year, now.month, 1),
        amount: 1500,
        type: TransactionType.credit,
      ),
      _transaction(
        uuid: 'partial-withdrawal',
        goalUuid: goal.uuid,
        date: DateTime(now.year, now.month, 1),
        amount: 100,
        type: TransactionType.debit,
      ),
    ]);
    await tester.pump();

    expect(_pulseText(card, '₹ 1400.00 recorded this month on this device'),
        findsOneWidget);
    expect(_pulseText(card, 'Syncing saved activity…'), findsOneWidget);
    expect(_pulseText(card, 'Monthly rhythm met. Your ledger confirms it.'),
        findsNothing);
    expect(_pulseText(card, '₹ 6400.00 recorded this month on this device'),
        findsNothing);

    UserProfileController.to.initialFinanceSyncState.value =
        InitialFinanceSyncState.idle;
    await tester.pump();
    expect(_pulseText(card, '₹ 1400.00 recorded of ₹ 1000.00 this month'),
        findsOneWidget);
    expect(_pulseText(card, 'Monthly rhythm met. Your ledger confirms it.'),
        findsOneWidget);
    expect(_pulseText(card, 'Syncing saved activity…'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final scale in [1.0, 1.5]) {
    testWidgets('pending Goal Pulse remains usable at 360px and ${scale}x text',
        (tester) async {
      final now = DateTime.now();
      final goal = _goal(uuid: 'scaled-pulse', title: longGoalTitle)
        ..monthlyCommitment = 1000;
      await _pumpDashboard(tester,
          size: const Size(360, 800),
          textScale: scale,
          goals: [
            goal
          ],
          transactions: [
            _transaction(
                uuid: 'scaled-saving',
                goalUuid: goal.uuid,
                date: DateTime(now.year, now.month, 1),
                amount: 250,
                type: TransactionType.credit),
          ]);
      final card = find.byKey(ValueKey('goal-pulse-dashboard-${goal.uuid}'));
      UserProfileController.to.initialFinanceSyncState.value =
          InitialFinanceSyncState.pending;
      await tester.pump();
      final action =
          find.descendant(of: card, matching: find.byType(TextButton));
      await tester.ensureVisible(action);
      await tester.pumpAndSettle();

      expect(_pulseText(card, '₹ 250.00 recorded this month on this device'),
          findsOneWidget);
      expect(
          _pulseText(card, '₹ 1000.00 planned monthly rhythm'), findsOneWidget);
      expect(_pulseText(card, 'Syncing saved activity…'), findsOneWidget);
      expect(_pulseText(card, 'Record saving'), findsOneWidget);
      expect(action.hitTestable(), findsOneWidget);
      expect(tester.widget<TextButton>(action).onPressed, isNotNull);
      expect(tester.getSize(card).width, lessThanOrEqualTo(360));
      expect(tester.takeException(), isNull);
    });
  }

  for (final size in [const Size(402, 874), const Size(1280, 800)]) {
    testWidgets('activity chart keeps summary visible at ${size.width}',
        (tester) async {
      final now = DateTime.now();
      await _pumpDashboard(tester, size: size, transactions: [
        for (var day = 1; day <= 3; day++)
          _transaction(
              uuid: 'bounded-chart-$day',
              date: DateTime(now.year, now.month, day),
              amount: 100 * day.toDouble(),
              type: TransactionType.credit),
      ]);
      final surface = find.byKey(const ValueKey('dashboard-activity-summary'));
      final chart =
          find.descendant(of: surface, matching: find.byType(LineChart));
      final month =
          find.descendant(of: surface, matching: find.byType(ListView));
      expect(chart, findsOneWidget);
      expect(tester.getSize(chart).height, lessThanOrEqualTo(280));
      expect(tester.getSize(chart).width, greaterThan(size.width * .7));
      expect(tester.getRect(month).bottom, lessThan(size.height));
      expect(tester.takeException(), isNull);
    });
  }

  // Component coverage: these publications model completed controller refreshes,
  // not native storage or Firebase delivery.
  testWidgets(
      'chart reacts to transaction arrival after its initial empty load',
      (tester) async {
    await _pumpDashboard(tester, size: const Size(402, 874));
    expect(_activitySurface(), findsNothing);

    final now = DateTime.now();
    TransactionController.to.transactions.assignAll([
      _transaction(
        uuid: 'arrived-after-initial-load',
        date: DateTime(now.year, now.month, 3),
        amount: 125,
        type: TransactionType.credit,
      ),
      _transaction(
          uuid: 'arrived-second-day',
          date: DateTime(now.year, now.month, 4),
          amount: 25,
          type: TransactionType.debit),
      _transaction(
          uuid: 'arrived-third-day',
          date: DateTime(now.year, now.month, 5),
          amount: 50,
          type: TransactionType.credit),
    ]);
    await tester.pump();

    _expectChartAmounts(tester, [125, -25, 50]);
    expect(find.text('No Transaction Data'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final mutation in ['edit', 'delete', 'clear']) {
    testWidgets(
        'chart reacts to a published transaction $mutation without refresh',
        (tester) async {
      final now = DateTime.now();
      final dayOne = DateTime(now.year, now.month, 1);
      final dayTwo = DateTime(now.year, now.month, 2);
      await _pumpDashboard(tester, size: const Size(402, 874), transactions: [
        _transaction(
            uuid: 'live-first',
            date: dayOne,
            amount: 100,
            type: TransactionType.credit),
        _transaction(
            uuid: 'live-second',
            date: dayTwo,
            amount: 40,
            type: TransactionType.debit),
        _transaction(
            uuid: 'live-third',
            date: DateTime(now.year, now.month, 3),
            amount: 20,
            type: TransactionType.credit),
        _transaction(
            uuid: 'live-fourth',
            date: DateTime(now.year, now.month, 4),
            amount: 30,
            type: TransactionType.credit),
      ]);
      _expectChartAmounts(tester, [100, -40, 20, 30]);

      final transactions = TransactionController.to.transactions;
      switch (mutation) {
        case 'edit':
          transactions[0] = _transaction(
              uuid: 'live-first',
              date: dayOne,
              amount: 145,
              type: TransactionType.credit);
        case 'delete':
          transactions.removeAt(0);
        case 'clear':
          transactions.clear();
      }
      await tester.pump();

      if (mutation == 'clear') {
        expect(_activitySurface(), findsNothing);
        expect(find.byType(LineChart), findsNothing);
        expect(HomeController.to.dailyNet, isEmpty);
        expect(HomeController.to.allDates, isEmpty);
        expect(HomeController.to.transactions, isEmpty);
      } else {
        _expectChartAmounts(
            tester, mutation == 'edit' ? [145, -40, 20, 30] : [-40, 20, 30]);
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
      'late records preserve a custom period and refresh available months',
      (tester) async {
    final now = DateTime.now();
    final current = DateTime(now.year, now.month, 3);
    final older = DateTime(now.year, now.month - 2, 3);
    await _pumpDashboard(tester, size: const Size(402, 874), transactions: [
      _transaction(
          uuid: 'custom-current',
          date: current,
          amount: 10,
          type: TransactionType.credit),
      _transaction(
          uuid: 'custom-current-second',
          date: DateTime(now.year, now.month, 4),
          amount: 20,
          type: TransactionType.credit),
      _transaction(
          uuid: 'custom-current-third',
          date: DateTime(now.year, now.month, 5),
          amount: 40,
          type: TransactionType.credit),
      _transaction(
          uuid: 'custom-older',
          date: older,
          amount: 30,
          type: TransactionType.credit),
    ]);
    await _selectOnlyChartMonth(tester, older);
    expect(_chartPeriod(tester), 'Custom');
    _expectChartAmounts(tester, [30]);
    final originalMonthCount = _availableMonthCount(tester)!;

    TransactionController.to.transactions.addAll([
      _transaction(
          uuid: 'arrived-selected-month',
          date: older,
          amount: 5,
          type: TransactionType.credit),
      _transaction(
          uuid: 'arrived-outside-custom',
          date: current,
          amount: 999,
          type: TransactionType.credit),
      _transaction(
          uuid: 'new-oldest-month',
          date: DateTime(now.year, now.month - 5, 3),
          amount: 7,
          type: TransactionType.credit),
    ]);
    await tester.pump();

    expect(_chartPeriod(tester), 'Custom');
    _expectChartAmounts(tester, [35]);
    expect(_availableMonthCount(tester), originalMonthCount + 3);
    expect(tester.widget<Semantics>(_chartMonth(older)).properties.selected,
        isTrue);
    expect(tester.widget<Semantics>(_chartMonth(current)).properties.selected,
        isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('arrival outside the selected period cannot change chart values',
      (tester) async {
    final now = DateTime.now();
    await _pumpDashboard(tester, size: const Size(402, 874), transactions: [
      _transaction(
          uuid: 'selected-month',
          date: DateTime(now.year, now.month, 2),
          amount: 10,
          type: TransactionType.credit),
      _transaction(
          uuid: 'selected-month-second',
          date: DateTime(now.year, now.month, 3),
          amount: 20,
          type: TransactionType.credit),
      _transaction(
          uuid: 'selected-month-third',
          date: DateTime(now.year, now.month, 4),
          amount: 30,
          type: TransactionType.credit),
    ]);
    TransactionController.to.transactions.add(_transaction(
        uuid: 'outside-selected-month',
        date: DateTime(now.year, now.month - 2, 2),
        amount: 999,
        type: TransactionType.debit));
    await tester.pump();

    expect(_chartPeriod(tester), 'This Month');
    _expectChartAmounts(tester, [10, 20, 30]);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'removing the final custom-month record keeps its selected option',
      (tester) async {
    final now = DateTime.now();
    final older = DateTime(now.year, now.month - 2, 3);
    await _pumpDashboard(tester, size: const Size(402, 874), transactions: [
      for (var day = 1; day <= 3; day++)
        _transaction(
            uuid: 'other-month-$day',
            date: DateTime(now.year, now.month, day),
            amount: day.toDouble(),
            type: TransactionType.credit),
      _transaction(
          uuid: 'last-custom-record',
          date: older,
          amount: 30,
          type: TransactionType.credit),
    ]);
    await _selectOnlyChartMonth(tester, older);
    _expectChartAmounts(tester, [30]);

    TransactionController.to.transactions
        .removeWhere((transaction) => transaction.uuid == 'last-custom-record');
    await tester.pump();

    expect(_chartPeriod(tester), 'Custom');
    expect(_chartMonth(older), findsOneWidget);
    expect(tester.widget<Semantics>(_chartMonth(older)).properties.selected,
        isTrue);
    expect(find.text('No Transaction Data'), findsOneWidget);
    expect(HomeController.to.dailyNet, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('failed refresh never exposes a partial transaction chart',
      (tester) async {
    final now = DateTime.now();
    List<AccountTransaction> records(double first) => [
          for (var day = 1; day <= 3; day++)
            _transaction(
                uuid: 'refresh-$day',
                date: DateTime(now.year, now.month, day),
                amount: day == 1 ? first : 10 * day.toDouble(),
                type: TransactionType.credit),
        ];
    await _pumpDashboard(tester,
        size: const Size(402, 874), transactions: records(10));
    _expectChartAmounts(tester, [10, 20, 30]);
    final goalResult = Completer<List<SavingsGoal>>();
    (GoalController.to as _GoalControllerStub).fetchOverride =
        () => goalResult.future;
    final transactionController =
        TransactionController.to as _TransactionControllerStub;
    transactionController.fetchOverride = () async {
      transactionController.transactions.assignAll(records(900));
      return transactionController.transactions;
    };
    final refresh = tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator))
        .onRefresh();
    await tester.pump();
    try {
      expect(transactionController.transactions.first.amount, 900);
      _expectChartAmounts(tester, [10, 20, 30]);
    } finally {
      goalResult.completeError(StateError('Component goal refresh failed'));
      await refresh;
    }
    await tester.pump();

    _expectChartAmounts(tester, [10, 20, 30]);
    expect(transactionController.transactions.first.amount, 10);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('a publication at refresh grouping completion is not dropped',
      (tester) async {
    final now = DateTime.now();
    List<AccountTransaction> records(double first) => [
          for (var day = 1; day <= 3; day++)
            _transaction(
                uuid: 'completion-$day',
                date: DateTime(now.year, now.month, day),
                amount: day == 1 ? first : 10 * day.toDouble(),
                type: TransactionType.credit),
        ];
    await _pumpDashboard(tester,
        size: const Size(402, 874), transactions: records(10));
    final transactionController =
        TransactionController.to as _TransactionControllerStub;
    transactionController.fetchOverride = () async {
      transactionController.transactions.assignAll(records(100));
      return transactionController.transactions;
    };
    var boundaryObserved = false;
    final boundary = ever(HomeController.to.allDates, (_) {
      if (boundaryObserved) return;
      boundaryObserved = true;
      expect(HomeController.to.transactions.first.amount, 100);
      transactionController.transactions.assignAll(records(900));
    });
    addTearDown(boundary.dispose);

    await tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator))
        .onRefresh();
    await tester.pump();

    expect(boundaryObserved, isTrue);
    expect(transactionController.transactions.first.amount, 900);
    _expectChartAmounts(tester, [900, 20, 30]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('disposed Dashboard ignores subsequent transaction publications',
      (tester) async {
    final now = DateTime.now();
    await _pumpDashboard(tester, size: const Size(402, 874), transactions: [
      _transaction(
          uuid: 'before-dispose',
          date: DateTime(now.year, now.month, 2),
          amount: 10,
          type: TransactionType.credit),
    ]);
    final transactions = TransactionController.to.transactions;
    final home = HomeController.to;
    final previousNet = Map<DateTime, double>.from(home.dailyNet);
    final previousDates = home.allDates.toList();
    final previousTransactions =
        home.transactions.map((tx) => tx.uuid).toList();
    await tester.pumpWidget(const SizedBox.shrink());

    transactions.add(_transaction(
        uuid: 'after-dispose',
        date: DateTime(now.year, now.month, 3),
        amount: 900,
        type: TransactionType.credit));
    await tester.pump();

    expect(home.dailyNet, previousNet);
    expect(home.allDates, previousDates);
    expect(home.transactions.map((tx) => tx.uuid), previousTransactions);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'three transaction days render analytics controls inside the activity surface',
      (tester) async {
    final now = DateTime.now();
    final transactions = [
      _transaction(
        uuid: 'transaction-one',
        date: DateTime(now.year, now.month, 1),
        amount: 1200,
        type: TransactionType.credit,
      ),
      _transaction(
        uuid: 'transaction-two',
        date: DateTime(now.year, now.month, 2),
        amount: 300,
        type: TransactionType.debit,
      ),
      _transaction(
        uuid: 'transaction-three',
        date: DateTime(now.year, now.month, 3),
        amount: 450,
        type: TransactionType.credit,
      ),
    ];

    await _pumpDashboard(
      tester,
      size: const Size(402, 874),
      transactions: transactions,
    );

    final surface = find.byKey(const ValueKey('dashboard-activity-summary'));
    final filter = find.descendant(
      of: surface,
      matching: find.byType(DropdownButton2<String>),
    );
    final chart = find.descendant(
      of: surface,
      matching: find.byType(LineChart),
    );
    final monthRail = find.descendant(
      of: surface,
      matching: find.byType(ListView),
    );

    expect(surface, findsOneWidget);
    expect(tester.widget<Card>(surface).child, isNotNull);
    expect(filter, findsOneWidget);
    expect(chart, findsOneWidget);
    expect(monthRail, findsOneWidget);
    expect(
      find.descendant(of: surface, matching: find.text('This Month')),
      findsOneWidget,
    );
    expect(
        find.bySemanticsLabel(RegExp(r'3 days with activity')), findsOneWidget);
    final selectedMonth = find.byWidgetPredicate(
      (widget) =>
          widget is Semantics &&
          widget.properties.label?.endsWith('month filter') == true &&
          widget.properties.selected == true,
      description: 'selected month-filter semantics',
    );
    expect(selectedMonth, findsOneWidget);
    expect(
      tester.getSemantics(selectedMonth).flagsCollection.isSelected,
      ui.Tristate.isTrue,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'transaction semantics activate one editor and react to currency changes',
      (tester) async {
    final semantics = tester.ensureSemantics();
    await _pumpDashboard(
      tester,
      size: const Size(402, 874),
      transactions: [
        _transaction(
          uuid: 'semantic-debit',
          date: DateTime.utc(2026, 10, 7, 13, 38),
          amount: 300,
          type: TransactionType.debit,
        ),
      ],
    );

    await tester.ensureVisible(find.text('Recent transactions'));
    await tester.pumpAndSettle();

    Finder transactionSemanticsFor(String amount) => find.byWidgetPredicate(
          (widget) =>
              widget is Semantics &&
              widget.properties.label?.startsWith('Everyday savings\n') ==
                  true &&
              widget.properties.label?.endsWith(amount) == true,
          description: 'complete debit transaction semantics',
        );

    var transactionSemantics = transactionSemanticsFor('-₹300.00');
    expect(transactionSemantics, findsOneWidget);
    final properties =
        tester.widget<Semantics>(transactionSemantics).properties;
    expect(properties.button, isTrue);
    expect(properties.onTap, isNotNull);
    expect(
      find.bySemanticsLabel(
        RegExp(
          r'^Everyday savings.*-₹300\.00$',
          dotAll: true,
        ),
      ),
      findsOneWidget,
    );
    expect(find.semantics.byLabel('Everyday savings'), findsNothing);
    expect(find.semantics.byLabel('-₹300.00'), findsNothing);

    HomeController.to.selectedCurrency.value = Currency(
      name: 'US Dollar',
      symbol: '\$',
      exchangeRateToUSD: 1,
    );
    await tester.pump();

    transactionSemantics = transactionSemanticsFor('-\$300.00');
    expect(transactionSemantics, findsOneWidget);
    expect(find.text('-\$300.00'), findsOneWidget);
    expect(find.text('-₹300.00'), findsNothing);
    expect(
      find.semantics.byLabel(
        RegExp(
          r'^Everyday savings.*-\$300\.00$',
          dotAll: true,
        ),
      ),
      findsOneWidget,
    );
    expect(
      find.semantics.byLabel(
        RegExp(
          r'^Everyday savings.*-₹300\.00$',
          dotAll: true,
        ),
      ),
      findsNothing,
    );
    expect(find.semantics.byLabel('Everyday savings'), findsNothing);
    expect(find.semantics.byLabel('-\$300.00'), findsNothing);

    tester.semantics.tap(
      find.semantics.byLabel(
        RegExp(
          r'^Everyday savings.*-\$300\.00$',
          dotAll: true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(TransactionEditDialog), findsOneWidget);
    expect(find.text('Edit Transaction'), findsOneWidget);
    semantics.dispose();
    expect(tester.takeException(), isNull);
  });

  testWidgets('goal progress exposes its status without relying on color',
      (tester) async {
    final semantics = tester.ensureSemantics();
    await _pumpDashboard(
      tester,
      size: const Size(402, 874),
      goals: [_goal(uuid: 'status-goal', title: 'Status goal')],
    );

    expect(
      find.bySemanticsLabel(RegExp(r'Goal status: Review')),
      findsOneWidget,
    );
    semantics.dispose();
    expect(tester.takeException(), isNull);
  });

  testWidgets('dashboard preserves the Goals list on-track projection',
      (tester) async {
    final semantics = tester.ensureSemantics();
    final now = DateTime.now();
    final goal = SavingsGoal(
      uuid: 'projection-goal',
      title: 'Projection goal',
      type: GoalType.custom.name,
      targetAmount: 1000,
      targetDate: now.add(const Duration(days: 31)),
      priority: Priority.medium.name,
      created_at: now.subtract(const Duration(days: 90)),
      updated_at: now,
    );

    await _pumpDashboard(
      tester,
      size: const Size(402, 874),
      goals: [goal],
      transactions: [
        _transaction(
          uuid: 'projection-credit',
          date: now,
          amount: 500,
          type: TransactionType.credit,
          goalUuid: goal.uuid,
        ),
      ],
    );

    expect(
      find.bySemanticsLabel(RegExp(r'Goal status: On track')),
      findsOneWidget,
    );
    semantics.dispose();
    expect(tester.takeException(), isNull);
  });
}

Future<void> _pumpDashboard(
  WidgetTester tester, {
  required Size size,
  double textScale = 1,
  List<SavingsGoal> goals = const [],
  List<AccountTransaction> transactions = const [],
  ThemeData? theme,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);

  final goalController = _GoalControllerStub()
    ..goals.assignAll(goals)
    ..dashboardGoals.assignAll(goals);
  final transactionController = _TransactionControllerStub()
    ..transactions.assignAll(transactions);
  Get.put<HomeController>(_HomeControllerStub());
  Get.put<GoalController>(goalController);
  Get.put<TransactionController>(transactionController);
  Get.put<UserProfileController>(_UserProfileControllerStub());

  await tester.pumpWidget(
    GetMaterialApp(
      theme: theme,
      home: MediaQuery(
        data: MediaQueryData(
          size: size,
          textScaler: TextScaler.linear(textScale),
        ),
        child: const Scaffold(body: DashboardScreen()),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

Finder _activitySurface() =>
    find.byKey(const ValueKey('dashboard-activity-summary'));

Finder _pulseText(Finder card, String text) =>
    find.descendant(of: card, matching: find.text(text));

void _expectChartAmounts(WidgetTester tester, List<double> expected) {
  final chart =
      find.descendant(of: _activitySurface(), matching: find.byType(LineChart));
  expect(chart, findsOneWidget);
  expect(
      tester
          .widget<LineChart>(chart)
          .data
          .lineBarsData
          .single
          .spots
          .map((spot) => spot.y),
      expected);
}

String? _chartPeriod(WidgetTester tester) => tester
    .widget<DropdownButton2<String>>(find.descendant(
        of: _activitySurface(), matching: find.byType(DropdownButton2<String>)))
    .value;

int? _availableMonthCount(WidgetTester tester) => (tester
        .widget<ListView>(find.descendant(
            of: _activitySurface(), matching: find.byType(ListView)))
        .childrenDelegate as SliverChildBuilderDelegate)
    .childCount;

Finder _chartMonth(DateTime date) => find.byWidgetPredicate((widget) =>
    widget is Semantics &&
    widget.properties.label ==
        '${DateTimeUtils.formatMonth(date)} month filter');

Future<void> _selectOnlyChartMonth(WidgetTester tester, DateTime older) async {
  // Exercise the actual selection callbacks; this component test does not
  // establish horizontal-scroll gesture reachability on a native device.
  void select(DateTime month) => tester
      .widget<InkWell>(find.descendant(
          of: _chartMonth(month), matching: find.byType(InkWell)))
      .onTap!();
  select(older);
  await tester.pump();
  select(DateTime.now());
  await tester.pump();
}

double _contrast(Color foreground, Color background) {
  final composite = Color.alphaBlend(foreground, background);
  final lighter = math.max(
    composite.computeLuminance(),
    background.computeLuminance(),
  );
  final darker = math.min(
    composite.computeLuminance(),
    background.computeLuminance(),
  );
  return (lighter + 0.05) / (darker + 0.05);
}

SavingsGoal _goal({required String uuid, required String title}) => SavingsGoal(
      uuid: uuid,
      title: title,
      type: GoalType.custom.name,
      targetAmount: 50000,
      targetDate: DateTime.utc(2027, 10, 1),
      priority: Priority.medium.name,
      created_at: DateTime.utc(2026, 10, 1),
      updated_at: DateTime.utc(2026, 10, 1),
    );

AccountTransaction _transaction({
  required String uuid,
  required DateTime date,
  required double amount,
  required TransactionType type,
  String goalUuid = '',
}) =>
    AccountTransaction(
      uuid: uuid,
      accountId: 1,
      accountUuid: 'dashboard-account',
      accountName: 'Everyday savings',
      amount: amount,
      date: date,
      type: type.name,
      goalUuid: goalUuid,
      created_at: date,
      updated_at: date,
    );

class _GoalControllerStub extends GoalController {
  Future<List<SavingsGoal>> Function()? fetchOverride;

  @override
  // Test fake intentionally skips startup persistence.
  // ignore: must_call_super
  void onInit() {}

  @override
  void onClose() {}

  @override
  Future<List<SavingsGoal>> fetchGoals() async =>
      fetchOverride == null ? goals : await fetchOverride!();
}

class _TransactionControllerStub extends TransactionController {
  _TransactionControllerStub() {
    loadState.value = TransactionLoadState.ready;
  }

  Future<List<AccountTransaction>> Function()? fetchOverride;

  @override
  // Test fake intentionally skips startup persistence.
  // ignore: must_call_super
  void onInit() {}

  @override
  void onClose() {}

  @override
  Future<List<AccountTransaction>> fetchTransactions() async =>
      fetchOverride == null ? transactions : await fetchOverride!();
}

class _HomeControllerStub extends HomeController {
  @override
  // Test fake intentionally skips startup persistence.
  // ignore: must_call_super
  void onInit() {
    selectedCurrency.value = Currency(
      name: 'Indian Rupee',
      symbol: '₹',
      exchangeRateToUSD: 1,
    );
  }

  @override
  void onClose() {}
}

class _UserProfileControllerStub extends UserProfileController {
  @override
  // Test fake intentionally skips Firebase startup.
  // ignore: must_call_super
  void onInit() {}

  @override
  void onClose() {}
}
