import 'package:goal_x/widgets/goalx_avatar_art.dart';
import 'support/avatar_art.dart';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:goal_x/controllers/account_controller.dart';
import 'package:goal_x/controllers/archived_controller.dart';
import 'package:goal_x/controllers/goal_controller.dart';
import 'package:goal_x/controllers/home_controller.dart';
import 'package:goal_x/controllers/transaction_controller.dart';
import 'package:goal_x/controllers/user_profile_controller.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/currency.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/screens/account_details_screen.dart';
import 'package:goal_x/screens/accounts_screen.dart';
import 'package:goal_x/screens/dashboard_screen.dart';
import 'package:goal_x/screens/goals_screen.dart';
import 'package:goal_x/utils/app_theme.dart';

void main() {
  for (final goals in [false, true]) {
    for (final dark in [false, true]) {
      testWidgets('No-match portrait keeps text reachable with keyboard and 2x text: goals=$goals dark=$dark',
          (tester) async {
        await _pumpDashboard(tester, size: const Size(320, 568));
        UserProfileController.to.initialFinanceSyncState.value = InitialFinanceSyncState.idle;
        await tester.pumpWidget(GetMaterialApp(
          theme: dark ? AppTheme.darkTheme() : AppTheme.lightTheme(),
          home: MediaQuery(
            data: const MediaQueryData(size: Size(320, 568),
              viewInsets: EdgeInsets.only(bottom: 280),
              textScaler: TextScaler.linear(2)),
            child: goals ? const GoalsScreen() : const Scaffold(body: AccountsScreen()),
          ),
        ));
        await tester.enterText(find.byType(TextField), 'no-such-avatar-result');
        await tester.pumpAndSettle();
        final message = find.text(goals ? 'No matching goals' : 'No results for "no-such-avatar-result"');
        expect(message, findsOneWidget);
        if (!goals) {
          await tester.drag(find.byType(ListView).first, const Offset(0, -220));
          await tester.pumpAndSettle();
        }
        final rect = tester.getRect(message);
        expect(rect.top, greaterThanOrEqualTo(0));
        expect(rect.bottom, lessThanOrEqualTo(288));
        expect(find.byType(GoalXAvatarArt), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  }

  for (final dark in [false, true]) {
    testWidgets('Accounts genuine empty artwork preserves content: dark=$dark',
        (tester) async {
      await _pumpDashboard(tester, size: const Size(390, 844));
      AccountController.to.accounts.clear();
      AccountController.to.archivedAccounts.clear();
      UserProfileController.to.initialFinanceSyncState.value =
          InitialFinanceSyncState.idle;
      await _pumpAccountsView(tester, dark: dark, textScale: dark ? 1.5 : 1);
      await tester.pumpAndSettle();
      expect(find.text('No Accounts Yet'), findsOneWidget);
      expect(find.text('Create Account'), findsOneWidget);
      final art = find.byKey(const ValueKey('goalx-avatar-accounts'));
      expect(art, findsOneWidget);
      expect(tester.getSize(art), const Size(144, 96));
      final painter =
          tester.widget<CustomPaint>(art).painter! as GoalXAvatarPainter;
      expect(
          tester.widget<GoalXAvatarArt>(find.byType(GoalXAvatarArt).first).mood,
          GoalXAvatarMood.inviting);
      expect(painter.animation.value, 1);
      await tester.pump(const Duration(seconds: 2));
      expect((painter.animation as AnimationController).isAnimating, isFalse);
      expect(tester.binding.transientCallbackCount, 0);
      expect(tester.takeException(), isNull);
    });
  }

  for (final state in [
    InitialFinanceSyncState.pending,
    InitialFinanceSyncState.failed,
  ]) {
    testWidgets('Accounts artwork waits for settled finance: $state',
        (tester) async {
      await _pumpDashboard(tester, size: const Size(390, 844));
      AccountController.to.accounts.clear();
      UserProfileController.to.initialFinanceSyncState.value = state;
      await _pumpAccountsView(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('goalx-avatar-accounts')), findsNothing);
      UserProfileController.to.initialFinanceSyncState.value =
          InitialFinanceSyncState.idle;
      await tester.pumpAndSettle();
      expect(
          find.byKey(const ValueKey('goalx-avatar-accounts')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Accounts query empty remains search feedback', (tester) async {
    await _pumpDashboard(tester, size: const Size(390, 844));
    UserProfileController.to.initialFinanceSyncState.value =
        InitialFinanceSyncState.idle;
    await _pumpAccountsView(tester);
    await tester.enterText(find.byType(TextField), 'no-such-account');
    await tester.pumpAndSettle();
    expect(find.bySemanticsIdentifier('search-no-results'), findsOneWidget);
    expect(find.byKey(const ValueKey('goalx-avatar-accounts')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Accounts with archived records keep neutral expression',
      (tester) async {
    final fixture = await _pumpDashboard(tester, size: const Size(390, 844));
    AccountController.to.accounts.clear();
    AccountController.to.archivedAccounts.assign(fixture.account);
    UserProfileController.to.initialFinanceSyncState.value =
        InitialFinanceSyncState.idle;
    await _pumpAccountsView(tester);
    await tester.pumpAndSettle();
    expect(
        tester.widget<GoalXAvatarArt>(find.byType(GoalXAvatarArt).first).mood,
        isNot(GoalXAvatarMood.inviting));
    await tester.tap(find.byTooltip('Filters'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Archived'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Close filters'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('goalx-avatar-accounts')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final dark in [false, true]) {
    testWidgets(
        'Dashboard no-goals artwork stays compact and still: dark=$dark',
        (tester) async {
      await _pumpDashboard(tester,
          size: const Size(390, 844),
          textScale: dark ? 2 : 1,
          theme: dark ? AppTheme.darkTheme() : AppTheme.lightTheme());
      GoalController.to.goals.clear();
      GoalController.to.dashboardGoals.clear();
      UserProfileController.to.initialFinanceSyncState.value =
          InitialFinanceSyncState.idle;
      await tester.pumpAndSettle();
      expect(find.text('No Goals Yet'), findsOneWidget);
      expect(find.text('Create Goal'), findsOneWidget);
      final art = find.byType(GoalXAvatarArt);
      expect(art, findsOneWidget);
      final size = tester.getSize(art);
      expect(size.width, closeTo(33.6, .01));
      expect(size.height, closeTo(22.4, .01));
      final paint = tester
          .widgetList<CustomPaint>(
              find.descendant(of: art, matching: find.byType(CustomPaint)))
          .singleWhere((widget) => widget.painter is GoalXAvatarPainter);
      final painter = paint.painter! as GoalXAvatarPainter;
      expect(painter.animation.value, 1);
      expect(
          tester.widget<GoalXAvatarArt>(find.byType(GoalXAvatarArt).first).mood,
          isNot(GoalXAvatarMood.inviting));
      await tester.pump(const Duration(seconds: 2));
      expect(painter.animation.value, 1);
      expect(tester.binding.transientCallbackCount, 0);
      expect(tester.takeException(), isNull);
    });
  }

  for (final state in [
    InitialFinanceSyncState.pending,
    InitialFinanceSyncState.failed,
  ]) {
    testWidgets('Dashboard no-goals artwork waits for confirmed data: $state',
        (tester) async {
      await _pumpDashboard(tester, size: const Size(390, 844));
      GoalController.to.goals.clear();
      GoalController.to.dashboardGoals.clear();
      UserProfileController.to.initialFinanceSyncState.value = state;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(GoalXAvatarArt), findsNothing);
      UserProfileController.to.initialFinanceSyncState.value =
          InitialFinanceSyncState.idle;
      await tester.pumpAndSettle();
      expect(find.byType(GoalXAvatarArt), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Dashboard confirmed completion uses a pleased still avatar',
      (tester) async {
    final fixture = await _pumpDashboard(tester, size: const Size(390, 844));
    GoalController.to.goals.assign(fixture.goals.first..completed = true);
    GoalController.to.dashboardGoals.clear();
    UserProfileController.to.initialFinanceSyncState.value =
        InitialFinanceSyncState.idle;
    await tester.pumpAndSettle();
    expect(find.text('All goals completed'), findsOneWidget);
    expect(find.text('View Goals'), findsOneWidget);
    expect(tester.widget<GoalXAvatarArt>(find.byType(GoalXAvatarArt)).mood,
        GoalXAvatarMood.pleased);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Dashboard no-goals artwork stays still in a hidden IndexedStack',
      (tester) async {
    await _pumpDashboard(tester, size: const Size(390, 844));
    GoalController.to.goals.clear();
    GoalController.to.dashboardGoals.clear();
    UserProfileController.to.initialFinanceSyncState.value =
        InitialFinanceSyncState.idle;
    await tester.pumpWidget(GetMaterialApp(
      theme: AppTheme.lightTheme(),
      home: const Scaffold(
        body: IndexedStack(index: 1, children: [
          DashboardScreen(),
          Text('Other tab'),
        ]),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Other tab'), findsOneWidget);
    expect(find.byType(GoalXAvatarArt, skipOffstage: false), findsOneWidget);
    final paint = tester.widget<CustomPaint>(find.byWidgetPredicate(
        (widget) =>
            widget is CustomPaint && widget.painter is GoalXAvatarPainter,
        skipOffstage: false));
    final painter = paint.painter! as GoalXAvatarPainter;
    expect(painter.animation.value, 1);
    await tester.pump(const Duration(seconds: 2));
    expect(painter.animation.value, 1);
    expect(tester.binding.transientCallbackCount, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Saving Goals motion excludes completed records hidden by filter',
      (tester) async {
    final fixture = await _pumpDashboard(tester, size: const Size(390, 844));
    final completed = fixture.goals.first..completed = true;
    GoalController.to.goals.assign(completed);
    GoalController.to.dashboardGoals.clear();
    UserProfileController.to.initialFinanceSyncState.value =
        InitialFinanceSyncState.idle;
    await tester.pumpWidget(GetMaterialApp(
        theme: AppTheme.lightTheme(), home: const GoalsScreen()));
    await tester.pumpAndSettle();
    expect(find.text('No Saving Goals Yet'), findsOneWidget);
    expect(tester.widget<GoalXAvatarArt>(find.byType(GoalXAvatarArt)).animate,
        isFalse);
    GoalController.to.goals.clear();
    await tester.pump();
    expect(find.byType(GoalXAvatarArt), findsOneWidget);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  for (final state in [
    InitialFinanceSyncState.pending,
    InitialFinanceSyncState.failed,
  ]) {
    testWidgets('Saving Goals motion waits for confirmed empty data: $state',
        (tester) async {
      await _pumpDashboard(tester, size: const Size(390, 844));
      GoalController.to.goals.clear();
      GoalController.to.dashboardGoals.clear();
      UserProfileController.to.initialFinanceSyncState.value = state;
      await tester.pumpWidget(GetMaterialApp(
          theme: AppTheme.lightTheme(), home: const GoalsScreen()));
      await tester.pumpAndSettle();
      expect(tester.widget<GoalXAvatarArt>(find.byType(GoalXAvatarArt)).animate,
          isFalse);
      UserProfileController.to.initialFinanceSyncState.value =
          InitialFinanceSyncState.idle;
      await tester.pump();
      expect(find.byType(GoalXAvatarArt), findsOneWidget);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => Get.testMode = true);
  tearDown(Get.reset);

  testWidgets('global filters are visible before typing and stay in one sheet',
      (tester) async {
    await _pumpDashboard(tester, size: const Size(390, 844));
    expect(find.byTooltip('Filters'), findsOneWidget);
    expect(find.text('Last 7 days'), findsNothing);
    await tester.tap(find.byTooltip('Filters'));
    await tester.pumpAndSettle();
    expect(find.text('Last 7 days'), findsOneWidget);
    expect(find.text('Last month'), findsOneWidget);
    await tester.tap(find.text('Last 7 days'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Close filters'));
    await tester.pumpAndSettle();
    expect(find.text('Last 7 days'), findsNothing);
    expect(
        find.byKey(const ValueKey('dashboard-activity-summary')), findsNothing);
    expect(find.byTooltip('Filters'), findsOneWidget);
    await tester.tap(find.byTooltip('Filters'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Reset'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Close filters'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('goal archive filter retains the existing cards and query',
      (tester) async {
    final fixture = await _pumpDashboard(tester, size: const Size(390, 844));
    final goal = fixture.goals.first;
    goal.archived = true;
    GoalController.to.goals.remove(goal);
    ArchivedController.to.archivedGoals.assign(goal);
    await tester.pumpWidget(GetMaterialApp(
        theme: AppTheme.lightTheme(), home: const GoalsScreen()));
    await tester.pumpAndSettle();
    expect(find.byType(SegmentedButton<int>), findsNothing);
    await tester.enterText(find.byType(TextField), goal.title!);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('No matching goals'), findsOneWidget);
    await tester.tap(find.byTooltip('Filters'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Archived'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Close filters'));
    await tester.pumpAndSettle();
    expect(
        find.descendant(
            of: find.byKey(Key('archived-goal-${goal.id}')),
            matching: find.text(goal.title!)),
        findsOneWidget);
    expect(find.byKey(Key('archived-goal-${goal.id}')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final showGoals in [false, true]) {
    for (final textScale in [1.0, 1.5]) {
      testWidgets(
          '${showGoals ? 'Goals' : 'Dashboard'} qualifies incomplete goal activity at ${textScale}x',
          (tester) async {
        const size = Size(375, 812);
        final fixture = await _pumpDashboard(
          tester,
          size: size,
          textScale: textScale,
        );
        final goal = fixture.goals.first;
        final ledger = fixture.transactionController.transactions.toList();
        final profile = UserProfileController.to;
        final transactions = fixture.transactionController;
        GoalController.to.goals.assign(goal);
        GoalController.to.dashboardGoals.assign(goal);
        transactions.transactions.clear();
        profile.initialFinanceSyncState.value = InitialFinanceSyncState.pending;
        if (showGoals) {
          await tester.pumpWidget(GetMaterialApp(
            theme: AppTheme.lightTheme(),
            home: MediaQuery(
              data: MediaQueryData(
                size: size,
                textScaler: TextScaler.linear(textScale),
              ),
              child: const GoalsScreen(),
            ),
          ));
        }
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        final card = showGoals
            ? find.ancestor(
                of: find.text(goal.title!), matching: find.byType(Card))
            : find.byKey(ValueKey('dashboard-goal-${goal.uuid}'));
        Finder inside(Finder child) =>
            find.descendant(of: card, matching: child);
        void expectQualified({required bool hasAmount, bool failed = false}) {
          expect(card, findsOneWidget);
          expect(
              inside(find.text(failed
                  ? 'Saved activity could not refresh.'
                  : 'Syncing saved activity…')),
              findsOneWidget);
          expect(inside(find.textContaining('saved on this device')),
              hasAmount ? findsOneWidget : findsNothing);
          expect(inside(find.textContaining('%')), findsNothing);
          expect(inside(find.text('Review')), findsNothing);
          expect(inside(find.text('On track')), findsNothing);
          expect(
              inside(find.byWidgetPredicate((widget) =>
                  (widget is LinearProgressIndicator && widget.value != null) ||
                  (widget is CircularProgressIndicator &&
                      widget.value != null))),
              findsNothing);
          expect(
              inside(find.byWidgetPredicate((widget) =>
                  widget is Semantics &&
                  (widget.properties.label?.contains('Goal status:') == true ||
                      widget.properties.label?.contains('Goal is on track') ==
                          true ||
                      widget.properties.label
                              ?.contains('Goal needs attention') ==
                          true))),
              findsNothing);
          expect(tester.takeException(), isNull);
        }

        // The local read is complete, but its empty ledger is not a cloud zero.
        expect(transactions.loadState.value, TransactionLoadState.ready);
        expectQualified(hasAmount: false);
        expect(inside(find.textContaining(showGoals ? '₹0' : '₹ 0.00')),
            findsNothing);

        // Another goal's records establish nothing about this goal's progress.
        transactions.transactions.assign(
            AccountTransaction.fromJson(ledger.first.toJson())
              ..goalUuid = fixture.goals.last.uuid);
        await tester.pump();
        expectQualified(hasAmount: false);

        transactions.transactions.assign(ledger.first);
        await tester.pump();
        expectQualified(hasAmount: true);
        expect(
            inside(find.text(showGoals
                ? '₹2000 saved on this device'
                : '₹ 2000.00 saved on this device')),
            findsOneWidget);

        // Keep cached records visible on failure; readiness alone must rebuild.
        profile.initialFinanceSyncState.value = InitialFinanceSyncState.failed;
        transactions.loadState.value = TransactionLoadState.unavailable;
        await tester.pump();
        expectQualified(hasAmount: true, failed: true);
        transactions.transactions.clear();
        await tester.pump();
        expectQualified(hasAmount: false, failed: true);

        profile.initialFinanceSyncState.value = InitialFinanceSyncState.pending;
        transactions.loadState.value = TransactionLoadState.ready;
        await tester.pump();
        expectQualified(hasAmount: false);
        profile.initialFinanceSyncState.value = InitialFinanceSyncState.idle;
        await tester.pump();
        expect(
            inside(find.textContaining('saved on this device')), findsNothing);
        expect(inside(find.textContaining('0%')), findsOneWidget);
        expect(inside(find.text(showGoals ? '₹0 / ₹50000' : '₹ 0.00')),
            findsOneWidget);

        transactions.transactions.assignAll(ledger);
        await tester.pump();
        expect(inside(find.textContaining('4%')), findsOneWidget);
        expect(inside(find.text(showGoals ? '₹1950 / ₹50000' : '₹ 1950.00')),
            findsOneWidget);
        profile.initialFinanceSyncState.value = InitialFinanceSyncState.failed;
        await tester.pump();
        expectQualified(hasAmount: true, failed: true);
        profile.initialFinanceSyncState.value = InitialFinanceSyncState.idle;
        await tester.pump();
        expect(inside(find.textContaining('4%')), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('Goals card shows zero after exact fractional withdrawal',
      (tester) async {
    final fixture = await _pumpDashboard(tester, size: const Size(402, 874));
    final goal = fixture.goals.first;
    GoalController.to.goals.assign(goal);
    fixture.transactionController.transactions.assignAll([
      for (final entry in [('credit', 0.30), ('debit', 0.10), ('debit', 0.20)])
        AccountTransaction(
            accountId: fixture.account.id,
            accountUuid: fixture.account.uuid,
            goalUuid: goal.uuid,
            amount: entry.$2,
            type: entry.$1,
            date: DateTime(2026, 10, 17)),
    ]);
    await tester.pumpWidget(GetMaterialApp(
        theme: AppTheme.lightTheme(), home: const GoalsScreen()));
    await tester.pumpAndSettle();
    expect(find.text('₹0 / ₹50000'), findsOneWidget);
    expect(find.textContaining('₹-0'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final size in [const Size(402, 874), const Size(1194, 834)]) {
    testWidgets('Goals ledger arrival and removal rebuild cards at $size',
        (tester) async {
      final fixture = await _pumpDashboard(tester, size: size);
      final ledger = fixture.transactionController.transactions.toList();
      GoalController.to.goals.assign(fixture.goals.first);
      fixture.transactionController.transactions.clear();
      await tester.pumpWidget(GetMaterialApp(
          theme: AppTheme.lightTheme(), home: const GoalsScreen()));
      await tester.pumpAndSettle();
      expect(find.text('₹0 / ₹50000'), findsOneWidget);

      // Delayed presentation input only; real Hive/restart proof uses Maestro.
      fixture.transactionController.transactions.assignAll(ledger);
      await tester.pumpAndSettle();
      expect(find.text('₹1950 / ₹50000'), findsOneWidget);
      expect(find.text('4%'), findsOneWidget);

      fixture.transactionController.transactions.removeLast();
      await tester.pumpAndSettle();
      expect(find.text('₹2000 / ₹50000'), findsOneWidget);
      fixture.transactionController.transactions.clear();
      await tester.pumpAndSettle();
      expect(find.text('₹0 / ₹50000'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
      'Dashboard search follows separately arriving goals and transactions without retyping',
      (tester) async {
    final fixture = await _pumpDashboard(tester, size: const Size(402, 874));
    final goals = GoalController.to;
    final transactions = fixture.transactionController;
    final savedTransactions = transactions.transactions.toList();
    goals.goals.clear();
    goals.dashboardGoals.clear();
    transactions.transactions.clear();
    await _enterSearch(tester, fixture.query);
    expect(
        find.bySemanticsIdentifier('search-result-account-0'), findsOneWidget);
    expect(find.bySemanticsIdentifier('search-result-goal-0'), findsNothing);
    expect(find.bySemanticsIdentifier('search-result-transaction-0'),
        findsNothing);

    // Presentation ordering only; native Maestro proves real Firebase hydration.
    goals.goals.assignAll(fixture.goals);
    await tester.pumpAndSettle();
    expect(find.bySemanticsIdentifier('search-result-goal-0'), findsOneWidget);
    expect(find.bySemanticsIdentifier('search-result-goal-1'), findsOneWidget);
    expect(find.bySemanticsIdentifier('search-result-transaction-0'),
        findsNothing);

    transactions.transactions.assignAll(savedTransactions);
    await tester.pumpAndSettle();
    _expectIndexedResultIdentifiers();
    expect(find.widgetWithText(TextField, fixture.query), findsOneWidget);

    goals.goals.clear();
    await tester.pumpAndSettle();
    expect(find.bySemanticsIdentifier('search-result-goal-0'), findsNothing);
    ArchivedController.to.archivedGoals.assignAll(fixture.goals);
    await tester.pumpAndSettle();
    _expectIndexedResultIdentifiers();
    expect(find.widgetWithText(TextField, fixture.query), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    goals.goals.clear();
    transactions.transactions.clear();
    ArchivedController.to.archivedGoals.clear();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'Dashboard account search follows live membership without retyping',
      (tester) async {
    final fixture = await _pumpDashboard(tester, size: const Size(402, 874));
    await _enterSearch(tester, fixture.query);
    expect(
        find.bySemanticsIdentifier('search-result-account-0'), findsOneWidget);

    // Presentation-only updates; real archive persistence is verified in Maestro.
    final controller = AccountController.to;
    controller.accounts.remove(fixture.account);
    controller.archivedAccounts.add(fixture.account);
    await tester.pumpAndSettle();
    expect(find.bySemanticsIdentifier('search-result-account-0'), findsNothing);
    expect(find.bySemanticsIdentifier('search-result-transaction-0'),
        findsOneWidget);
    expect(find.bySemanticsIdentifier('search-result-transaction-1'),
        findsOneWidget);
    expect(find.widgetWithText(TextField, fixture.query), findsOneWidget);

    controller.archivedAccounts.remove(fixture.account);
    controller.accounts.add(fixture.account);
    await tester.pumpAndSettle();
    expect(
        find.bySemanticsIdentifier('search-result-account-0'), findsOneWidget);
    expect(find.widgetWithText(TextField, fixture.query), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    controller.accounts.clear();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'archived account availability is explicit and restores on unarchive',
      (tester) async {
    final fixture = await _pumpDashboard(tester, size: const Size(402, 874));
    final account = fixture.account;
    final originalBalance = account.currentBalance;
    for (final availability in GoalAvailability.values) {
      account.goalAvailability = availability.name;
      account.archived = true;
      await tester.pumpWidget(GetMaterialApp(
        theme: AppTheme.lightTheme(),
        home: AccountDetailsScreen(
          key: ValueKey('archived-${availability.name}'),
          account: account,
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.text('Archived — not for goals'), findsOneWidget);
      expect(find.text('Available now'), findsNothing);
      expect(account.goalAvailability, availability.name);
      expect(account.currentBalance, originalBalance);
    }
    account.goalAvailability = GoalAvailability.availableNow.name;
    account.archived = false;
    await tester.pumpWidget(GetMaterialApp(
      theme: AppTheme.lightTheme(),
      home: AccountDetailsScreen(
          key: const ValueKey('restored'), account: account),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Available now'), findsOneWidget);
    expect(find.text('Archived — not for goals'), findsNothing);
    expect(account.currentBalance, originalBalance);
    expect(tester.takeException(), isNull);
  });

  testWidgets('account query follows selected tab and live archive membership',
      (tester) async {
    final fixture = await _pumpDashboard(tester, size: const Size(402, 874));
    final controller = AccountController.to;
    final archived = Account(
      uuid: 'archived-search-account',
      name: 'Archived search match',
      accountType: AccountType.bankSavings.name,
      currentBalance: 123,
      archived: true,
    );
    controller.archivedAccounts.add(archived);
    await tester.pumpWidget(GetMaterialApp(
      theme: AppTheme.lightTheme(),
      home: const Scaffold(body: AccountsScreen()),
    ));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Archived search');
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.bySemanticsIdentifier('search-no-results'), findsOneWidget);
    expect(find.text(fixture.account.name), findsNothing);

    expect(find.byType(SegmentedButton<int>), findsNothing);
    await tester.tap(find.byTooltip('Filters'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Archived'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Close filters'));
    await tester.pumpAndSettle();
    expect(find.text(archived.name), findsOneWidget);
    expect(find.bySemanticsIdentifier('search-no-results'), findsNothing);

    // Presentation-only regression: emulate the controller's real list updates.
    // Runtime tests separately prove persistence and the Unarchive action.
    controller.archivedAccounts.remove(archived);
    archived.archived = false;
    controller.accounts.add(archived);
    await tester.pumpAndSettle();
    expect(find.text(archived.name), findsNothing);
    expect(find.bySemanticsIdentifier('search-no-results'), findsOneWidget);
    await tester.tap(find.byTooltip('Filters'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Active'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Close filters'));
    await tester.pumpAndSettle();
    expect(find.text(archived.name), findsOneWidget);
    expect(find.text(fixture.account.name), findsNothing);
    expect(find.bySemanticsIdentifier('search-no-results'), findsNothing);

    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text(fixture.account.name), findsOneWidget);
    expect(find.text(archived.name), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'account history uses UUID despite colliding or remapped local IDs',
      (tester) async {
    final fixture = await _pumpDashboard(tester, size: const Size(360, 800));
    fixture.transactionController.transactions.add(
      _transaction(
        uuid: 'different-account-transaction',
        account: Account(
          uuid: 'different-account',
          name: 'Other synced account',
          accountType: AccountType.bankSavings.name,
          currentBalance: 100,
        )..id = fixture.account.id,
        goal: fixture.goals.first,
        amount: 99,
        type: TransactionType.credit,
        note: 'Unrelated synced history',
        date: DateTime(2026, 10, 9),
      ),
    );
    fixture.transactionController.transactions.first.accountId = 999;
    await tester.pumpWidget(GetMaterialApp(
      theme: AppTheme.lightTheme(),
      home: AccountDetailsScreen(account: fixture.account),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Search contribution'), findsOneWidget);
    expect(find.text('Search withdrawal'), findsOneWidget);
    expect(find.text('Unrelated synced history'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'all-scope search exposes the account result, opens it, clears, and resets with a fresh Dashboard',
    (tester) async {
      const size = Size(402, 874);
      final fixture = await _pumpDashboard(tester, size: size);

      await _enterSearch(tester, fixture.query);

      _expectCompleteSearchSections();
      _expectIndexedResultIdentifiers();
      final accountResult =
          find.bySemanticsIdentifier('search-result-account-0');
      expect(accountResult, findsOneWidget);
      expect(accountResult.hitTestable(), findsOneWidget);
      expect(find.byKey(const ValueKey('dashboard-goal-rail')), findsNothing);

      await tester.tap(accountResult);
      await tester.pumpAndSettle();

      final details = find.byType(AccountDetailsScreen);
      expect(details, findsOneWidget);
      expect(
        tester.widget<AccountDetailsScreen>(details).account.uuid,
        fixture.account.uuid,
      );
      expect(fixture.transactionController.accountFetchCount, 1);

      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.close_rounded));
      await tester.pump(const Duration(milliseconds: 300));

      expect(
        find.bySemanticsIdentifier('search-result-account-0'),
        findsNothing,
      );
      expect(find.text('Accounts'), findsNothing);
      expect(find.text('Transactions'), findsNothing);
      expect(find.byKey(const ValueKey('dashboard-goal-rail')), findsOneWidget);
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
          isEmpty);

      await _enterSearch(tester, fixture.query);
      expect(
        find.bySemanticsIdentifier('search-result-account-0'),
        findsOneWidget,
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await _pumpDashboardView(tester, size: size);

      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
          isEmpty);
      expect(
        find.bySemanticsIdentifier('search-result-account-0'),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('dashboard-goal-rail')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('no-result search hides the normal Dashboard until cleared',
      (tester) async {
    final fixture = await _pumpDashboard(
      tester,
      size: const Size(360, 800),
    );

    const missingQuery = 'no-such-finance-record';
    await _enterSearch(tester, missingQuery);

    expect(find.text('No results for "$missingQuery"'), findsOneWidget);
    expect(find.text('Goals'), findsNothing);
    expect(find.text(fixture.goals.first.title!), findsNothing);
    expect(find.byKey(const ValueKey('dashboard-goal-rail')), findsNothing);

    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('No results for "$missingQuery"'), findsNothing);
    expect(find.text('Goals'), findsOneWidget);
    expect(find.byKey(const ValueKey('dashboard-goal-rail')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final brightness in Brightness.values) {
    testWidgets(
      'Task135 search result and empty-state text roles remain readable in $brightness',
      (tester) async {
        final theme = brightness == Brightness.light
            ? AppTheme.lightTheme()
            : AppTheme.darkTheme();
        final fixture = await _pumpDashboard(
          tester,
          size: const Size(402, 874),
          theme: theme,
        );

        await _enterSearch(tester, fixture.query);

        final resultsRegion =
            find.bySemanticsIdentifier('dashboard-search-results');
        expect(resultsRegion, findsOneWidget);
        final renderedTheme = Theme.of(tester.element(resultsRegion));
        final canvas = _scaffoldCanvasColor(tester, resultsRegion);

        for (final section in const ['goal', 'transaction', 'account']) {
          final sectionTexts = _textDescendants(
            tester,
            find.bySemanticsIdentifier('search-section-$section'),
          );
          expect(sectionTexts, hasLength(2));
          for (final text in sectionTexts) {
            _expectOpaqueReadableRole(
              text.style?.color,
              expected: renderedTheme.colorScheme.onSurfaceVariant,
              surface: canvas,
            );
          }
        }

        for (final result in const [
          'search-result-goal-0',
          'search-result-goal-1',
          'search-result-transaction-0',
          'search-result-transaction-1',
          'search-result-account-0',
        ]) {
          final resultTexts = _textDescendants(
            tester,
            find.bySemanticsIdentifier(result),
          );
          expect(resultTexts, hasLength(2));
          _expectOpaqueReadableRole(
            resultTexts.first.style?.color,
            expected: renderedTheme.colorScheme.onSurface,
            surface: canvas,
          );
          _expectOpaqueReadableRole(
            resultTexts.last.style?.color,
            expected: renderedTheme.colorScheme.onSurfaceVariant,
            surface: canvas,
          );
        }

        const missingQuery = 'task135-no-results';
        await _enterSearch(tester, missingQuery);

        final noResults = find.bySemanticsIdentifier('search-no-results');
        expect(noResults, findsOneWidget);
        final noResultsText = tester.widget<Text>(
          find.descendant(
            of: noResults,
            matching: find.text('No results for "$missingQuery"'),
          ),
        );
        _expectOpaqueReadableRole(
          noResultsText.style?.color,
          expected: renderedTheme.colorScheme.onSurfaceVariant,
          surface: _scaffoldCanvasColor(tester, noResults),
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
      'visible account heading remains accessible in a compact enlarged search viewport',
      (tester) async {
    final semantics = tester.ensureSemantics();
    try {
      final fixture = await _pumpDashboard(
        tester,
        size: const Size(375, 480),
        textScale: 1.7,
      );
      await _enterSearch(tester, fixture.query);
      final accountResult =
          find.bySemanticsIdentifier('search-result-account-0');
      await tester.ensureVisible(accountResult);
      await tester.pumpAndSettle();
      final header = find.bySemanticsIdentifier('search-section-account');
      expect(header.hitTestable(), findsOneWidget);
      final node = tester.getSemantics(header);
      expect(node.label, 'Accounts, 1 result');
      expect(node.flagsCollection.isHeader, isTrue);
      expect(node.flagsCollection.isHidden, isFalse);
      expect(tester.takeException(), isNull);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('all result groups remain reachable at 1.3x text scale',
      (tester) async {
    final fixture = await _pumpDashboard(
      tester,
      size: const Size(360, 800),
      textScale: 1.3,
    );

    await _enterSearch(tester, fixture.query);

    _expectCompleteSearchSections();
    _expectIndexedResultIdentifiers();
    final accountResult = find.bySemanticsIdentifier('search-result-account-0');
    expect(accountResult, findsOneWidget);

    await tester.ensureVisible(accountResult);
    await tester.pump();
    expect(accountResult.hitTestable(), findsOneWidget);

    final lastTransaction = find.text('-₹50.00 · Search withdrawal');
    expect(lastTransaction, findsOneWidget);
    await tester.ensureVisible(lastTransaction);
    await tester.pump();
    expect(lastTransaction.hitTestable(), findsOneWidget);
    expect(
      find.byKey(ValueKey('dashboard-goal-${fixture.goals.first.uuid}')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });
}

void _expectCompleteSearchSections() {
  expect(find.text('Goals'), findsOneWidget);
  expect(find.text('Transactions'), findsOneWidget);
  expect(find.text('Accounts'), findsOneWidget);
  expect(find.text('(2)'), findsNWidgets(2));
  expect(find.text('(1)'), findsOneWidget);
}

void _expectIndexedResultIdentifiers() {
  expect(
    find.bySemanticsIdentifier('search-result-goal-0'),
    findsOneWidget,
  );
  expect(
    find.bySemanticsIdentifier('search-result-goal-1'),
    findsOneWidget,
  );
  expect(
    find.bySemanticsIdentifier('search-result-transaction-0'),
    findsOneWidget,
  );
  expect(
    find.bySemanticsIdentifier('search-result-transaction-1'),
    findsOneWidget,
  );
  expect(
    find.bySemanticsIdentifier('search-result-account-0'),
    findsOneWidget,
  );
}

Future<void> _enterSearch(WidgetTester tester, String query) async {
  final searchField = find.byType(TextField).first;
  await tester.tap(searchField);
  await tester.enterText(searchField, query);
  await tester.pump(const Duration(milliseconds: 300));
}

Future<_DashboardFixture> _pumpDashboard(
  WidgetTester tester, {
  required Size size,
  double textScale = 1,
  ThemeData? theme,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);

  final fixture = _DashboardFixture.create();
  Get.put<HomeController>(_HomeControllerStub());
  Get.put<AccountController>(
    _AccountControllerStub()..accounts.assign(fixture.account),
  );
  Get.put<ArchivedController>(_ArchivedControllerStub());
  Get.put<GoalController>(
    _GoalControllerStub()
      ..goals.assignAll(fixture.goals)
      ..dashboardGoals.assignAll(fixture.goals),
  );
  Get.put<TransactionController>(fixture.transactionController);
  Get.put<UserProfileController>(_UserProfileControllerStub());

  await _pumpDashboardView(
    tester,
    size: size,
    textScale: textScale,
    theme: theme,
  );
  return fixture;
}

Future<void> _pumpDashboardView(
  WidgetTester tester, {
  required Size size,
  double textScale = 1,
  ThemeData? theme,
}) async {
  await tester.pumpWidget(
    GetMaterialApp(
      theme: theme ?? AppTheme.lightTheme(),
      home: MediaQuery(
        data: MediaQueryData(
          size: size,
          textScaler: TextScaler.linear(textScale),
        ),
        child: const Scaffold(body: DashboardScreen()),
      ),
    ),
  );
  await precacheAvatarArt(tester);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> _pumpAccountsView(WidgetTester tester,
    {bool dark = false, double textScale = 1}) async {
  await tester.pumpWidget(GetMaterialApp(
    theme: dark ? AppTheme.darkTheme() : AppTheme.lightTheme(),
    home: MediaQuery(
      data: MediaQueryData(
          size: const Size(390, 844), textScaler: TextScaler.linear(textScale)),
      child: const Scaffold(body: AccountsScreen()),
    ),
  ));
  await precacheAvatarArt(tester);
  await tester.pump();
}

List<Text> _textDescendants(WidgetTester tester, Finder ancestor) {
  expect(ancestor, findsOneWidget);
  return tester
      .widgetList<Text>(
        find.descendant(of: ancestor, matching: find.byType(Text)),
      )
      .toList(growable: false);
}

Color _scaffoldCanvasColor(WidgetTester tester, Finder descendant) {
  final scaffoldFinder = find.ancestor(
    of: descendant,
    matching: find.byType(Scaffold),
  );
  expect(scaffoldFinder, findsOneWidget);
  final scaffold = tester.widget<Scaffold>(scaffoldFinder);
  return scaffold.backgroundColor ??
      Theme.of(tester.element(scaffoldFinder)).scaffoldBackgroundColor;
}

void _expectOpaqueReadableRole(
  Color? color, {
  required Color expected,
  required Color surface,
}) {
  expect(color, expected);
  expect((color!.a * 255).round(), 255);
  expect(_contrast(color, surface), greaterThanOrEqualTo(4.5));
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

class _DashboardFixture {
  _DashboardFixture({
    required this.query,
    required this.account,
    required this.goals,
    required this.transactionController,
  });

  factory _DashboardFixture.create() {
    const query = 'task121-search';
    final now = DateTime.utc(2026, 10, 8, 8);
    final account = Account(
      uuid: 'task121-account',
      name: 'Maestro Fund $query',
      accountType: AccountType.bankSavings.name,
      currentBalance: 23500,
      created_at: now,
      updated_at: now,
    )..id = 1;
    final goals = <SavingsGoal>[
      _goal(
        uuid: 'task121-pulse-goal',
        title: 'Pulse Goal $query',
        now: now,
      ),
      _goal(
        uuid: 'task121-recurring-goal',
        title: 'EMI Reserve $query',
        now: now,
      ),
    ];
    final transactions = <AccountTransaction>[
      _transaction(
        uuid: 'task121-credit',
        account: account,
        goal: goals.first,
        amount: 2000,
        type: TransactionType.credit,
        note: 'Search contribution',
        date: now,
      ),
      _transaction(
        uuid: 'task121-debit',
        account: account,
        goal: goals.first,
        amount: 50,
        type: TransactionType.debit,
        note: 'Search withdrawal',
        date: now.add(const Duration(hours: 1)),
      ),
    ];
    return _DashboardFixture(
      query: query,
      account: account,
      goals: goals,
      transactionController: _TransactionControllerStub()
        ..transactions.assignAll(transactions),
    );
  }

  final String query;
  final Account account;
  final List<SavingsGoal> goals;
  final _TransactionControllerStub transactionController;
}

SavingsGoal _goal({
  required String uuid,
  required String title,
  required DateTime now,
}) =>
    SavingsGoal(
      uuid: uuid,
      title: title,
      type: GoalType.custom.name,
      targetAmount: 50000,
      targetDate: now.add(const Duration(days: 30)),
      priority: Priority.medium.name,
      created_at: now,
      updated_at: now,
    );

AccountTransaction _transaction({
  required String uuid,
  required Account account,
  required SavingsGoal goal,
  required double amount,
  required TransactionType type,
  required String note,
  required DateTime date,
}) =>
    AccountTransaction(
      uuid: uuid,
      accountId: account.id,
      accountUuid: account.uuid,
      accountName: account.name,
      amount: amount,
      date: date,
      type: type.name,
      note: note,
      goalUuid: goal.uuid,
      created_at: date,
      updated_at: date,
    );

class _AccountControllerStub extends AccountController {
  @override
  // Test fake intentionally skips startup persistence.
  // ignore: must_call_super
  void onInit() {}

  @override
  void onClose() {}

  @override
  Future<void> fetchAccounts() async {}
}

class _ArchivedControllerStub extends ArchivedController {
  @override
  // Test fake intentionally skips startup persistence.
  // ignore: must_call_super
  void onInit() {}

  @override
  void onClose() {}

  @override
  Future<void> fetchArchivedGoals() async {}
}

class _GoalControllerStub extends GoalController {
  @override
  // Test fake intentionally skips startup persistence.
  // ignore: must_call_super
  void onInit() {}

  @override
  void onClose() {}

  @override
  Future<List<SavingsGoal>> fetchGoals() async => goals;
}

class _TransactionControllerStub extends TransactionController {
  _TransactionControllerStub() {
    loadState.value = TransactionLoadState.ready;
  }

  int accountFetchCount = 0;

  @override
  // Test fake intentionally skips startup persistence.
  // ignore: must_call_super
  void onInit() {}

  @override
  void onClose() {}

  @override
  Future<List<AccountTransaction>> fetchTransactions() async => transactions;

  @override
  Future<void> fetchTransactionsForAccount(int accountId) async {
    accountFetchCount++;
  }
}

class _HomeControllerStub extends HomeController {
  @override
  // Test fake intentionally skips storage and backup startup.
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
