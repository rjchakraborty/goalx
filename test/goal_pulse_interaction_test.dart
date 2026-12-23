import 'package:goal_x/widgets/goalx_avatar_art.dart';
import 'support/avatar_art.dart';
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:goal_x/controllers/account_controller.dart';
import 'package:goal_x/controllers/goal_controller.dart';
import 'package:goal_x/controllers/home_controller.dart';
import 'package:goal_x/controllers/transaction_controller.dart';
import 'package:goal_x/controllers/user_profile_controller.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/currency.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/screens/goal_details_screen.dart';
import 'package:goal_x/screens/account_creation_screen.dart';
import 'package:goal_x/utils/app_theme.dart';
import 'package:goal_x/widgets/goal_state_backdrop.dart';
import 'package:goal_x/widgets/premium/premium_button.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => Get.testMode = true);
  tearDown(Get.reset);

  for (final dark in [false, true]) {
    testWidgets('Goal Details empty records keep smaller neutral slot: $dark',
        (tester) async {
      await _pumpNoEligibleAccounts(tester, dark: dark);
      final art = find.byKey(const ValueKey('goalx-avatar-transactions'));
      expect(art, findsOneWidget);
      await tester.ensureVisible(art);
      await tester.pumpAndSettle();
      expect(tester.getSize(art), const Size(90, 60));
      final painter =
          tester.widget<CustomPaint>(art).painter! as GoalXAvatarPainter;
      expect(
          tester
              .widget<GoalXAvatarArt>(
                  find.byKey(const ValueKey('empty-state-artwork')).first)
              .mood,
          GoalXAvatarMood.attentive);
      expect(painter.animation.value, 1);
      expect(find.text('No transactions yet'), findsOneWidget);
      expect(find.byKey(const ValueKey('goal-details-empty-record-saving')),
          findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  for (final readiness in [
    InitialFinanceSyncState.pending,
    InitialFinanceSyncState.failed
  ]) {
    testWidgets('Goal Details records wait for loaded finance: $readiness',
        (tester) async {
      await _pumpNoEligibleAccounts(tester, readiness: readiness);
      expect(
          (tester
                  .widget<CustomPaint>(
                      find.byKey(const ValueKey('goalx-avatar-transactions')))
                  .painter! as GoalXAvatarPainter)
              .animation
              .value,
          1);
      expect(find.text('Record saving'), findsOneWidget);
      UserProfileController.to.initialFinanceSyncState.value =
          InitialFinanceSyncState.idle;
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('goalx-avatar-transactions')),
          findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Goal Details records remain static without profile readiness',
      (tester) async {
    await _pumpNoEligibleAccounts(tester, profileAvailable: false);
    expect(
        (tester
                .widget<CustomPaint>(
                    find.byKey(const ValueKey('goalx-avatar-transactions')))
                .painter! as GoalXAvatarPainter)
            .animation
            .value,
        1);
    expect(find.text('No transactions yet'), findsOneWidget);
    expect(find.text('Record saving'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Goal Details records guide covers and resumes the same phase',
      (tester) async {
    await _pumpNoEligibleAccounts(tester, settle: false);
    final art = find.byKey(const ValueKey('goalx-avatar-transactions'));
    await tester.ensureVisible(art);
    await tester.pump();
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final painter =
        tester.widget<CustomPaint>(art).painter! as GoalXAvatarPainter;
    final animation = painter.animation as AnimationController;
    expect(animation.value, greaterThan(0));
    expect(animation.value, lessThan(1));
    await tester
        .tap(find.byKey(const ValueKey('goal-details-empty-record-saving')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('record-saving-guide-title')),
        findsOneWidget);
    final covered = animation.value;
    expect(animation.isAnimating, isFalse);
    await tester.pump(const Duration(seconds: 1));
    expect(animation.value, covered);
    Navigator.of(tester
            .element(find.byKey(const ValueKey('record-saving-guide-title'))))
        .pop();
    await tester.pumpAndSettle();
    expect(animation.value, greaterThanOrEqualTo(covered));
    expect(animation.value, 1);
    expect(animation.isAnimating, isFalse);
    expect(TransactionController.to.transactions, isEmpty);
    expect(tester.takeException(), isNull);
  });

  for (final loadState in [
    TransactionLoadState.loading,
    TransactionLoadState.unavailable
  ]) {
    testWidgets(
        'Goal Details records require transaction readiness: $loadState',
        (tester) async {
      await _pumpNoEligibleAccounts(tester, transactionReadiness: loadState);
      expect(
          (tester
                  .widget<CustomPaint>(
                      find.byKey(const ValueKey('goalx-avatar-transactions')))
                  .painter! as GoalXAvatarPainter)
              .animation
              .value,
          1);
      expect(find.text('Record saving'), findsOneWidget);
      TransactionController.to.loadState.value = TransactionLoadState.ready;
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('goalx-avatar-transactions')),
          findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Goal Details record art follows actual nondeleted goal records',
      (tester) async {
    await _pumpNoEligibleAccounts(tester);
    final transactions = TransactionController.to.transactions;
    final transaction = AccountTransaction(
        accountId: 1,
        accountUuid: 'source-account',
        accountName: 'Source account',
        amount: 10,
        date: DateTime.now(),
        type: TransactionType.credit.name,
        goalUuid: 'accounts-art-goal',
        uuid: 'records-art-entry');
    transactions.add(transaction);
    await tester.pumpAndSettle();
    expect(
        find.byKey(const ValueKey('goalx-avatar-transactions')), findsNothing);
    transaction.deletedAt = DateTime.now();
    transactions.refresh();
    await tester.pumpAndSettle();
    final art = find.byKey(const ValueKey('goalx-avatar-transactions'));
    expect(art, findsOneWidget);
    expect(
        tester
            .widget<GoalXAvatarArt>(
                find.ancestor(of: art, matching: find.byType(GoalXAvatarArt)))
            .mood,
        GoalXAvatarMood.attentive);
    expect(transactions.single.uuid, 'records-art-entry');
    expect(transactions.single.amount, 10);
    expect(transactions.single.deletedAt, isNotNull);
    expect(tester.takeException(), isNull);
  });

  for (final dark in [false, true]) {
    testWidgets('Goal Details empty Accounts stays neutral and smaller: $dark',
        (tester) async {
      await _pumpNoEligibleAccounts(tester, dark: dark);
      final art = find.byKey(const ValueKey('goalx-avatar-accounts'));
      expect(art, findsOneWidget);
      await tester.ensureVisible(art);
      await tester.pumpAndSettle();
      expect(tester.getSize(art), const Size(90, 60));
      final painter =
          tester.widget<CustomPaint>(art).painter! as GoalXAvatarPainter;
      expect(
          tester.widget<GoalXAvatarArt>(find.byType(GoalXAvatarArt).first).mood,
          isNot(GoalXAvatarMood.inviting));
      expect(painter.animation.value, 1);
      expect(find.text('No Accounts Available'), findsOneWidget);
      expect(find.text('Add Account'), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      expect((painter.animation as AnimationController).isAnimating, isFalse);
      expect(tester.binding.transientCallbackCount, 0);
      expect(tester.takeException(), isNull);
    });
  }

  for (final state in [
    InitialFinanceSyncState.pending,
    InitialFinanceSyncState.failed
  ]) {
    testWidgets('Goal Details empty Accounts waits for finance: $state',
        (tester) async {
      await _pumpNoEligibleAccounts(tester, readiness: state);
      expect(find.text('No Accounts Available'), findsOneWidget);
      expect(find.text('Add Account'), findsOneWidget);
      expect(
          (tester
                  .widget<CustomPaint>(
                      find.byKey(const ValueKey('goalx-avatar-accounts')))
                  .painter! as GoalXAvatarPainter)
              .animation
              .value,
          1);
      UserProfileController.to.initialFinanceSyncState.value =
          InitialFinanceSyncState.idle;
      await tester.pump();
      final art = find.byKey(const ValueKey('goalx-avatar-accounts'));
      expect(art, findsOneWidget);
      await tester.ensureVisible(art);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
      'Goal Details tracking-only empty is neutral, eligibility unchanged',
      (tester) async {
    await _pumpNoEligibleAccounts(tester, trackingOnly: true);
    final art = find.byKey(const ValueKey('goalx-avatar-accounts'));
    expect(art, findsOneWidget);
    expect(
        tester
            .widget<GoalXAvatarArt>(
                find.ancestor(of: art, matching: find.byType(GoalXAvatarArt)))
            .mood,
        GoalXAvatarMood.accountSelection);
    expect(find.text('No Accounts Available'), findsOneWidget);
    expect(find.text('Tracking source'), findsNothing);
    // Preserve the existing early return when every account is hidden.
    expect(find.text('Show tracking-only accounts'), findsNothing);
    AccountController.to.accounts.add(Account(
        name: 'Eligible source',
        accountType: AccountType.bankSavings.name,
        currentBalance: 0,
        uuid: 'eligible-source',
        goalAvailability: GoalAvailability.availableNow.name));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('goalx-avatar-accounts')), findsNothing);
    expect(find.text('Eligible source'), findsOneWidget);
    expect(find.text('Show tracking-only accounts'), findsOneWidget);
    expect(find.text('Tracking source'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Goal Details empty Accounts Add Account preserves return phase',
      (tester) async {
    await _pumpNoEligibleAccounts(tester);
    final art = find.byKey(const ValueKey('goalx-avatar-accounts'));
    await tester.ensureVisible(art);
    await tester.pump();
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final painter =
        tester.widget<CustomPaint>(art).painter! as GoalXAvatarPainter;
    final animation = painter.animation as AnimationController;
    expect(animation.value, greaterThan(0));
    expect(animation.value, lessThan(1));
    await tester.tap(find.text('Add Account'));
    await tester.pumpAndSettle();
    expect(find.byType(AccountCreationScreen), findsOneWidget);
    final covered = animation.value;
    expect(animation.isAnimating, isFalse);
    await tester.pump(const Duration(seconds: 1));
    expect(animation.value, covered);
    Navigator.of(tester.element(find.byType(AccountCreationScreen))).pop();
    await tester.pumpAndSettle();
    expect(find.text('No Accounts Available'), findsOneWidget);
    expect(animation.value, greaterThanOrEqualTo(covered));
    expect(animation.value, 1);
    expect(animation.isAnimating, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'Goal Details maps saved progress and schedule pace to the quiet contour',
      (tester) async {
    await tester.runAsync(() async {
      final font = FontLoader('Montserrat')
        ..addFont(rootBundle.load('assets/fonts/Montserrat_Regular.ttf'));
      await font.load();
    });
    tester.view.physicalSize = const Size(402, 874);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final now = DateTime.now();
    final goal = SavingsGoal(
      title: 'Stateful goal',
      type: GoalType.custom.name,
      targetAmount: 1000,
      targetDate: now.add(const Duration(days: 50)),
      priority: Priority.medium.name,
      uuid: 'goal-state-backdrop-screen-test',
      created_at: now.subtract(const Duration(days: 50)),
      monthlyCommitment: 100,
      checkInDay: 7,
    )..id = 6;

    Get.put<HomeController>(_HomeControllerStub());
    Get.put<AccountController>(_AccountControllerStub());
    Get.put<GoalController>(_GoalControllerStub(currentAmount: 250));
    Get.put<TransactionController>(_TransactionControllerStub());

    await tester.pumpWidget(
      GetMaterialApp(
        theme: AppTheme.lightTheme(),
        home: GoalDetailsScreen(goal: goal),
      ),
    );
    await tester.pumpAndSettle();

    final backdrop = tester.widget<GoalStateBackdrop>(
      find.byKey(const ValueKey('goal-state-backdrop')),
    );
    expect(backdrop.progress, closeTo(0.25, 0.0001));
    expect(backdrop.pace, lessThan(0));
    expect(backdrop.pace, greaterThanOrEqualTo(-1));
    expect(backdrop.isComplete, isFalse);
    expect(find.text('₹ 0.00 recorded of ₹ 100.00 this month'), findsOneWidget);
    expect(
      find.text(
        'GoalX validates records only. It never moves or auto-debits money.',
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('goal-details-empty-record-saving')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  for (final brightness in Brightness.values) {
    testWidgets(
      'Goal Details Pulse keeps primary and supporting text readable in $brightness',
      (tester) async {
        tester.view.physicalSize = const Size(402, 874);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final theme = brightness == Brightness.light
            ? AppTheme.lightTheme()
            : AppTheme.darkTheme();
        final goal = SavingsGoal(
          title: 'Pulse contrast',
          type: GoalType.custom.name,
          targetAmount: 1000,
          targetDate: DateTime.now().add(const Duration(days: 50)),
          priority: Priority.medium.name,
          uuid: 'goal-pulse-contrast-${brightness.name}',
          monthlyCommitment: 100,
          checkInDay: 7,
        )..id = 20;

        Get.put<HomeController>(_HomeControllerStub());
        Get.put<AccountController>(_AccountControllerStub());
        Get.put<GoalController>(_GoalControllerStub());
        Get.put<TransactionController>(_TransactionControllerStub());

        await tester.pumpWidget(
          GetMaterialApp(
            theme: theme,
            home: GoalDetailsScreen(goal: goal),
          ),
        );
        await tester.pumpAndSettle();

        final card = find.byKey(const ValueKey('goal-pulse-card'));
        final progress = find.byKey(const ValueKey('goal-pulse-progress'));
        final gap = find.descendant(
          of: card,
          matching: find.text('₹ 100.00 left in this month\'s rhythm.'),
        );
        final date = find.descendant(
          of: card,
          matching: find.text('Check-in day: 7'),
        );
        final explanation = find.descendant(
          of: card,
          matching: find.text(
            'GoalX validates records only. It never moves or auto-debits money.',
          ),
        );

        expect(card, findsOneWidget);
        expect(progress, findsOneWidget);
        expect(gap, findsOneWidget);
        expect(date, findsOneWidget);
        expect(explanation, findsOneWidget);

        final progressColor = tester.widget<Text>(progress).style!.color!;
        final supportingColors = [
          tester.widget<Text>(gap).style!.color!,
          tester.widget<Text>(date).style!.color!,
          tester.widget<Text>(explanation).style!.color!,
        ];
        final surface = tester
            .widget<Material>(
              find.descendant(of: card, matching: find.byType(Material)).first,
            )
            .color!;

        expect(progressColor, theme.colorScheme.onSurface);
        expect(progressColor.a, 1);
        expect(_contrast(progressColor, surface), greaterThanOrEqualTo(4.5));
        for (final color in supportingColors) {
          expect(color, theme.colorScheme.onSurfaceVariant);
          expect(color.a, 1);
          expect(color, isNot(progressColor));
          expect(_contrast(color, surface), greaterThanOrEqualTo(4.5));
        }
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
      'Goal Pulse accepts compact amount, locks save, and mutates after success',
      (tester) async {
    tester.view.physicalSize = const Size(900, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final goal = SavingsGoal(
      title: 'Emergency buffer',
      type: GoalType.emergency.name,
      targetAmount: 500000,
      targetDate: DateTime.now().add(const Duration(days: 365)),
      priority: Priority.high.name,
      uuid: 'goal-pulse-widget-test',
    )..id = 7;
    final goalController = _GoalControllerStub();
    Get.put<HomeController>(_HomeControllerStub());
    Get.put<AccountController>(_AccountControllerStub());
    Get.put<GoalController>(goalController);
    Get.put<TransactionController>(_TransactionControllerStub());

    await tester.pumpWidget(
      GetMaterialApp(home: GoalDetailsScreen(goal: goal)),
    );
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('Set a saving rhythm'));
    await tester.tap(find.text('Set a saving rhythm'));
    await tester.pumpAndSettle();

    final amountField = find.byType(TextField).last;
    expect(
        tester.widget<TextField>(amountField).keyboardType, TextInputType.text);
    expect(tester.widget<TextField>(amountField).controller?.text, isEmpty);
    expect(find.byKey(const ValueKey('goal-pulse-calculated-pace')),
        findsOneWidget);
    expect(find.text('No fixed day'), findsOneWidget);
    await tester.tap(find.text('Save rhythm'));
    await tester.pumpAndSettle();
    expect(goalController.updateCalls, 0);
    expect(find.text('Enter a valid monthly amount'), findsOneWidget);
    await tester.enterText(amountField, '1.2 L');
    await tester.tap(find.text('Save rhythm'));
    await tester.tap(find.text('Save rhythm'));
    await tester.pump();

    expect(goalController.updateCalls, 1);
    expect(goal.monthlyCommitment, isNull);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    goalController.saveGate.complete();
    await tester.pumpAndSettle();

    expect(find.text('Set a saving rhythm'), findsNothing);
    expect(goal.monthlyCommitment, 120000);
    expect(goalController.lastUpdated, isNot(same(goal)));

    await tester.ensureVisible(find.text('Record saving'));
    await tester.tap(find.text('Record saving'));
    await tester.pumpAndSettle();

    expect(find.text('Record a saving'), findsOneWidget);
    expect(find.text('Which account did you save into?'), findsOneWidget);
    expect(
      find.text(
        'No money moves. GoalX only updates your recorded goal progress and account balance.',
      ),
      findsOneWidget,
    );
    expect(find.text('Add an account'), findsOneWidget);
  });

  testWidgets('Record saving guides account choice before amount entry',
      (tester) async {
    tester.view.physicalSize = const Size(900, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final goal = SavingsGoal(
      title: 'Emergency buffer',
      type: GoalType.emergency.name,
      targetAmount: 500000,
      targetDate: DateTime.now().add(const Duration(days: 365)),
      priority: Priority.high.name,
      uuid: 'goal-pulse-record-saving-test',
    )
      ..id = 8
      ..monthlyCommitment = 25000;
    final accountController = _AccountControllerStub();
    accountController.accounts.add(
      Account(
        name: 'Salary account',
        accountType: AccountType.bankSavings.name,
        currentBalance: 45,
        uuid: 'salary-account-test',
      ),
    );

    Get.put<HomeController>(_HomeControllerStub());
    Get.put<AccountController>(accountController);
    Get.put<GoalController>(_GoalControllerStub());
    Get.put<TransactionController>(_TransactionControllerStub());

    await tester.pumpWidget(
      GetMaterialApp(home: GoalDetailsScreen(goal: goal)),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('goal-details-empty-record-saving')),
      findsOneWidget,
    );
    await tester.ensureVisible(find.text('Record saving'));
    await tester.tap(find.text('Record saving'));
    await tester.pumpAndSettle();

    expect(find.text('Which account did you save into?'), findsOneWidget);
    final guidedAccount =
        find.byKey(const ValueKey('record-saving-account-salary-account-test'));
    expect(guidedAccount, findsOneWidget);

    await tester.tap(guidedAccount);
    await tester.pumpAndSettle();

    expect(find.text('Goal activity'), findsOneWidget);
    expect(find.text('Saved'), findsOneWidget);
    expect(
      find.text("Adds money to this account and saves it toward this goal."),
      findsOneWidget,
    );
    expect(
        find.bySemanticsIdentifier('goal-transaction-amount'), findsOneWidget);
    await tester.enterText(
        find.bySemanticsIdentifier('goal-transaction-amount'), '20000');
    await tester.pumpAndSettle();
    expect(find.textContaining('Insufficient account balance'), findsNothing);
    expect(
        tester
            .widget<PremiumButton>(
                find.widgetWithText(PremiumButton, 'SAVE TRANSACTION'))
            .onPressed,
        isNotNull);
  });

  for (final outcome in ['cancel', 'created', 'trackingOnly']) {
    testWidgets('Record saving account handoff: $outcome', (tester) async {
      tester.view.physicalSize = const Size(900, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final accounts = _AccountControllerStub();
      Get.put<HomeController>(_HomeControllerStub());
      Get.put<AccountController>(accounts);
      Get.put<GoalController>(_GoalControllerStub());
      Get.put<TransactionController>(_TransactionControllerStub());
      await tester.pumpWidget(GetMaterialApp(
        home: GoalDetailsScreen(
          goal: SavingsGoal(
            title: 'First saving',
            targetAmount: 1000,
            targetDate: DateTime.now().add(const Duration(days: 365)),
            type: GoalType.custom.name,
            priority: Priority.medium.name,
          ),
        ),
      ));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Record saving'));
      await tester.tap(find.text('Record saving'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add an account'));
      await tester.pumpAndSettle();
      expect(find.byType(AccountCreationScreen), findsOneWidget);
      if (outcome != 'cancel') {
        accounts.accounts.add(Account(
          name: 'New source',
          accountType: AccountType.bankSavings.name,
          currentBalance: 2000,
          uuid: 'new-source',
          goalAvailability: outcome == 'trackingOnly'
              ? GoalAvailability.trackingOnly.name
              : GoalAvailability.availableNow.name,
        ));
      }
      Navigator.of(tester.element(find.byType(AccountCreationScreen)))
          .pop(outcome == 'cancel' ? null : true);
      await tester.pumpAndSettle();
      expect(find.text('Record a saving'),
          outcome == 'cancel' ? findsNothing : findsOneWidget);
      expect(find.text('Goal activity'), findsNothing);
      expect(
          find.bySemanticsIdentifier('goal-transaction-amount'), findsNothing);
      if (outcome == 'created') {
        await tester.tap(
            find.byKey(const ValueKey('record-saving-account-new-source')));
        await tester.pumpAndSettle();
        expect(find.text('Goal activity'), findsOneWidget);
      } else if (outcome == 'trackingOnly') {
        expect(find.text('Add an account'), findsOneWidget);
        expect(find.text('New source'), findsNothing);
      }
    });
  }

  testWidgets('editing a saving rhythm retains its exact saved amount and day',
      (tester) async {
    tester.view.physicalSize = const Size(900, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final goal = SavingsGoal(
      title: 'Existing rhythm',
      type: GoalType.custom.name,
      priority: Priority.medium.name,
      targetAmount: 100000,
      targetDate: DateTime.now().add(const Duration(days: 365)),
    )
      ..monthlyCommitment = 1234.56
      ..checkInDay = 7;
    Get.put<HomeController>(_HomeControllerStub());
    Get.put<AccountController>(_AccountControllerStub());
    Get.put<GoalController>(_GoalControllerStub());
    Get.put<TransactionController>(_TransactionControllerStub());
    await tester
        .pumpWidget(GetMaterialApp(home: GoalDetailsScreen(goal: goal)));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('goal-pulse-adjust')));
    await tester.tap(find.byKey(const ValueKey('goal-pulse-adjust')));
    await tester.pumpAndSettle();
    expect(
        tester.widget<TextField>(find.byType(TextField).last).controller?.text,
        '1,234.56');
    expect(find.text('Day 7'), findsOneWidget);
    expect(goal.monthlyCommitment, 1234.56);
  });

  testWidgets('large Pulse editor keeps its heading below the status bar',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final semantics = tester.ensureSemantics();
    await tester.runAsync(() async {
      final font = FontLoader('Montserrat')
        ..addFont(rootBundle.load('assets/fonts/Montserrat_Regular.ttf'));
      await font.load();
    });
    tester.view.physicalSize = const Size(402, 874);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 62, bottom: 34);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPadding);
    final goal = SavingsGoal(
      title: 'Existing rhythm',
      type: GoalType.custom.name,
      priority: Priority.medium.name,
      targetAmount: 100000,
      targetDate: DateTime.now().add(const Duration(days: 365)),
    )
      ..monthlyCommitment = 1234.56
      ..checkInDay = 7;
    Get.put<HomeController>(_HomeControllerStub());
    Get.put<AccountController>(_AccountControllerStub());
    Get.put<GoalController>(_GoalControllerStub());
    Get.put<TransactionController>(_TransactionControllerStub());
    await tester.pumpWidget(GetMaterialApp(
      theme: AppTheme.lightTheme(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: const TextScaler.linear(1.35),
        ),
        child: child!,
      ),
      home: GoalDetailsScreen(goal: goal),
    ));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('goal-pulse-adjust')));
    await tester.tap(find.byKey(const ValueKey('goal-pulse-adjust')));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('Adjust saving rhythm')).dy,
        greaterThanOrEqualTo(62));
    expect(tester.takeException(), isNull);
    expect(goal.monthlyCommitment, 1234.56);
    await tester.tap(find.byType(TextField).last);
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    final save = find.widgetWithText(FilledButton, 'Save rhythm');
    expect(tester.getBottomRight(save).dy, lessThanOrEqualTo(874 - 320));
    expect(tester.takeException(), isNull);
    await tester.enterText(find.byType(TextField).last, '2499.75');
    final dismiss = await tester.startGesture(
        tester.getCenter(find.byKey(const ValueKey('goal-pulse-close'))));
    await tester.pump(const Duration(milliseconds: 100));
    await dismiss.up();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('goal-pulse-close')), findsNothing);
    expect(goal.monthlyCommitment, 1234.56);
    expect(goal.checkInDay, 7);
    semantics.dispose();
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets(
      'Goal Details account header fits an iPhone mini at iOS XXXL text',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await tester.runAsync(() async {
      final font = FontLoader('Montserrat')
        ..addFont(rootBundle.load('assets/fonts/Montserrat_Regular.ttf'));
      await font.load();
    });
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 59, bottom: 34);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPadding);

    final goal = SavingsGoal(
      title: 'Accessible account header',
      type: GoalType.custom.name,
      targetAmount: 6000,
      targetDate: DateTime.now().add(const Duration(days: 365)),
      priority: Priority.medium.name,
      uuid: 'goal-details-account-header-large-text',
    )..id = 21;
    Get.put<HomeController>(_HomeControllerStub());
    Get.put<AccountController>(_AccountControllerStub());
    Get.put<GoalController>(_GoalControllerStub());
    Get.put<TransactionController>(_TransactionControllerStub());

    await tester.pumpWidget(GetMaterialApp(
      theme: AppTheme.lightTheme(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: const TextScaler.linear(1.35),
        ),
        child: child!,
      ),
      home: GoalDetailsScreen(goal: goal),
    ));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Select Account'));
    await tester.pumpAndSettle();

    final titleRect = tester.getRect(find.text('Select Account'));
    final action = find.widgetWithText(TextButton, 'New');
    final actionRect = tester.getRect(action);
    expect(action, findsOneWidget);
    expect(titleRect.left, greaterThanOrEqualTo(16));
    expect(titleRect.overlaps(actionRect), isFalse);
    expect(actionRect.right, lessThanOrEqualTo(359));
    expect(tester.takeException(), isNull);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets(
      'Goal Details financial summary and emergency heading fit an iPhone mini at iOS XXXL text',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await tester.runAsync(() async {
      final font = FontLoader('Montserrat')
        ..addFont(rootBundle.load('assets/fonts/Montserrat_Regular.ttf'));
      await font.load();
    });
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 59, bottom: 34);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPadding);

    final goal = SavingsGoal(
      title: 'Accessible emergency goal',
      type: GoalType.emergency.name,
      targetAmount: 50000,
      targetDate: DateTime.now().add(const Duration(days: 365)),
      priority: Priority.high.name,
      uuid: 'goal-details-summary-large-text',
    )..id = 22;
    Get.put<HomeController>(_HomeControllerStub());
    Get.put<AccountController>(_AccountControllerStub());
    Get.put<GoalController>(_GoalControllerStub(currentAmount: 1500));
    Get.put<TransactionController>(_TransactionControllerStub());

    await tester.pumpWidget(GetMaterialApp(
      theme: AppTheme.lightTheme(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: const TextScaler.linear(1.35),
        ),
        child: child!,
      ),
      home: GoalDetailsScreen(goal: goal),
    ));
    await tester.pumpAndSettle();

    final summary =
        find.byKey(const ValueKey('goal-details-financial-summary'));
    expect(summary, findsOneWidget);
    await tester.ensureVisible(summary);
    await tester.pumpAndSettle();
    final summaryRect = tester.getRect(summary);
    for (final text in [
      'Target Amount:',
      '₹ 50000.00',
      'Contributed So Far:',
      '₹ 1500.00',
      'Remaining:',
      '₹ 48500.00',
    ]) {
      final item = find.text(text);
      expect(item, findsOneWidget);
      final itemRect = tester.getRect(item);
      expect(itemRect.left, greaterThanOrEqualTo(summaryRect.left));
      expect(itemRect.right, lessThanOrEqualTo(summaryRect.right));
    }

    final emergency =
        find.byKey(const ValueKey('goal-details-emergency-guidance'));
    await tester.ensureVisible(emergency);
    await tester.pumpAndSettle();
    final heading = find.text('Emergency fund planning');
    final emergencyRect = tester.getRect(emergency);
    final headingRect = tester.getRect(heading);
    expect(heading, findsOneWidget);
    expect(headingRect.left, greaterThanOrEqualTo(emergencyRect.left));
    expect(headingRect.right, lessThanOrEqualTo(emergencyRect.right));
    expect(tester.takeException(), isNull);
    debugDefaultTargetPlatformOverride = null;
  });

  for (final variant in [
    (
      name: 'Android phone',
      platform: TargetPlatform.android,
      size: const Size(411, 914),
      textScale: 1.0,
      topInset: 24.0,
      bottomInset: 24.0,
    ),
    (
      name: 'iPhone mini at iOS XXXL text',
      platform: TargetPlatform.iOS,
      size: const Size(375, 812),
      textScale: 1.35,
      topInset: 59.0,
      bottomInset: 34.0,
    ),
  ]) {
    testWidgets(
        'Goal Details keeps the calculated pace currency with its amount: ${variant.name}',
        (tester) async {
      debugDefaultTargetPlatformOverride = variant.platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = variant.size;
      tester.view.devicePixelRatio = 1;
      tester.view.padding = FakeViewPadding(
        top: variant.topInset,
        bottom: variant.bottomInset,
      );
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPadding);

      final goal = SavingsGoal(
        title: 'Calculated pace wrapping',
        type: GoalType.emergency.name,
        targetAmount: 50000,
        targetDate: DateTime.now().add(const Duration(days: 1)),
        priority: Priority.high.name,
        uuid: 'goal-details-pace-${variant.platform}-${variant.textScale}',
      )..id = 23;
      final homeController = _HomeControllerStub();
      Get.put<HomeController>(homeController);
      homeController.selectedCurrency.value = Currency(
        name: 'US Dollar',
        symbol: r'$',
        exchangeRateToUSD: 1,
      );
      Get.put<AccountController>(_AccountControllerStub());
      Get.put<GoalController>(_GoalControllerStub(currentAmount: 1500));
      Get.put<TransactionController>(_TransactionControllerStub());

      await tester.pumpWidget(GetMaterialApp(
        theme: AppTheme.lightTheme(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(variant.textScale),
          ),
          child: child!,
        ),
        home: GoalDetailsScreen(goal: goal),
      ));
      await tester.pumpAndSettle();

      final pace = find.byKey(
        const ValueKey('goal-details-calculated-pace'),
      );
      expect(pace, findsOneWidget);
      await tester.ensureVisible(pace);
      await tester.pumpAndSettle();

      final paragraph = tester.renderObject<RenderParagraph>(pace);
      final text = paragraph.text.toPlainText();
      const amount = r'$ 48500.00';
      final amountStart = text.indexOf(amount);
      expect(amountStart, isNonNegative);
      final boxes = paragraph.getBoxesForSelection(
        TextSelection(
          baseOffset: amountStart,
          extentOffset: amountStart + amount.length,
        ),
      );
      expect(boxes, isNotEmpty);
      expect(
        boxes.map((box) => box.top.round()).toSet(),
        hasLength(1),
      );
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    });
  }

  for (final variant in [
    (
      name: 'Android normal text',
      platform: TargetPlatform.android,
      textScale: 1.0,
      topInset: 24.0,
      bottomInset: 24.0,
    ),
    (
      name: 'Android enlarged text',
      platform: TargetPlatform.android,
      textScale: 1.3,
      topInset: 24.0,
      bottomInset: 24.0,
    ),
    (
      name: 'iOS normal text',
      platform: TargetPlatform.iOS,
      textScale: 1.0,
      topInset: 62.0,
      bottomInset: 34.0,
    ),
    (
      name: 'iOS enlarged text',
      platform: TargetPlatform.iOS,
      textScale: 1.35,
      topInset: 62.0,
      bottomInset: 34.0,
    ),
  ]) {
    testWidgets(
        'Record saving keeps its header and action clear: ${variant.name}',
        (tester) async {
      debugDefaultTargetPlatformOverride = variant.platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = const Size(402, 874);
      tester.view.devicePixelRatio = 1;
      tester.view.padding = FakeViewPadding(
        top: variant.topInset,
        bottom: variant.bottomInset,
      );
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPadding);

      final goal = SavingsGoal(
        title: 'Keyboard-safe saving',
        type: GoalType.custom.name,
        targetAmount: 500000,
        targetDate: DateTime.now().add(const Duration(days: 365)),
        priority: Priority.medium.name,
        uuid: 'record-saving-layout-${variant.platform}-${variant.textScale}',
      )..id = 19;
      final accountController = _AccountControllerStub();
      accountController.accounts.add(
        Account(
          name: 'Salary account',
          accountType: AccountType.bankSavings.name,
          currentBalance: 80000,
          uuid: 'salary-account-layout-test',
        ),
      );
      final goalController = _GoalControllerStub();
      Get.put<HomeController>(_HomeControllerStub());
      Get.put<AccountController>(accountController);
      Get.put<GoalController>(goalController);
      Get.put<TransactionController>(_TransactionControllerStub());

      await tester.pumpWidget(GetMaterialApp(
        theme: AppTheme.lightTheme(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(variant.textScale),
          ),
          child: child!,
        ),
        home: GoalDetailsScreen(goal: goal),
      ));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Record saving'));
      await tester.tap(find.text('Record saving'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(
          const ValueKey('record-saving-account-salary-account-layout-test')));
      await tester.pumpAndSettle();

      expect(tester.getTopLeft(find.text('Salary account').last).dy,
          greaterThanOrEqualTo(variant.topInset));
      final saveLabel = find.text('SAVE TRANSACTION');
      final saveButton = find.ancestor(
        of: saveLabel,
        matching: find.byType(ElevatedButton),
      );
      expect(saveButton, findsOneWidget);
      expect(
          find.bySemanticsIdentifier('goal-transaction-save'), findsOneWidget);
      expect(tester.widget<ElevatedButton>(saveButton).onPressed, isNull);

      tester.view.viewInsets = const FakeViewPadding(bottom: 320);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();

      final amountField = find.bySemanticsIdentifier('goal-transaction-amount');
      await tester.enterText(amountField, '0');
      await tester.pump();
      final amountError = find.text('Amount must be greater than zero.');
      final footer = find.byKey(const ValueKey('goal-transaction-footer'));
      expect(amountError, findsOneWidget);
      expect(tester.getRect(amountError).bottom,
          lessThanOrEqualTo(tester.getRect(find.text('Date').last).top));
      expect(tester.getRect(amountError).bottom,
          lessThanOrEqualTo(tester.getRect(footer).top));
      expect(tester.widget<ElevatedButton>(saveButton).onPressed, isNull);

      await tester.enterText(amountField, '2000');
      await tester.pump();
      expect(find.text('Amount must be greater than zero.'), findsNothing);
      expect(tester.widget<ElevatedButton>(saveButton).onPressed, isNotNull);

      final keyboardTop = 874 - 320;
      final buttonRect = tester.getRect(saveButton);
      final labelRect = tester.getRect(saveLabel);
      expect(buttonRect.bottom, lessThanOrEqualTo(keyboardTop));
      expect(buttonRect.contains(labelRect.topLeft), isTrue);
      expect(buttonRect.contains(labelRect.bottomRight), isTrue);

      final noteField = find.byKey(const ValueKey('goal-transaction-note'));
      await tester.ensureVisible(noteField);
      await tester.tap(noteField);
      await tester.pumpAndSettle();
      expect(tester.getRect(noteField).bottom,
          lessThanOrEqualTo(tester.getRect(footer).top));
      expect(tester.takeException(), isNull);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('SAVE TRANSACTION'), findsNothing);
      expect(goalController.recordCalls, 0);
      debugDefaultTargetPlatformOverride = null;
    });
  }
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

Future<void> _pumpNoEligibleAccounts(WidgetTester tester,
    {bool dark = false,
    bool trackingOnly = false,
    bool settle = true,
    bool profileAvailable = true,
    TransactionLoadState transactionReadiness = TransactionLoadState.ready,
    InitialFinanceSyncState readiness = InitialFinanceSyncState.idle}) async {
  await tester.runAsync(() async {
    final font = FontLoader('Montserrat')
      ..addFont(rootBundle.load('assets/fonts/Montserrat_Regular.ttf'));
    await font.load();
  });
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  Get.put<HomeController>(_HomeControllerStub());
  final accounts = Get.put<AccountController>(_AccountControllerStub());
  if (trackingOnly) {
    accounts.accounts.add(Account(
        name: 'Tracking source',
        accountType: AccountType.bankSavings.name,
        currentBalance: 0,
        uuid: 'tracking-source',
        goalAvailability: GoalAvailability.trackingOnly.name));
  }
  Get.put<GoalController>(_GoalControllerStub());
  Get.put<TransactionController>(
      _TransactionControllerStub()..loadState.value = transactionReadiness);
  if (profileAvailable) {
    Get.put<UserProfileController>(
        _ProfileControllerStub()..initialFinanceSyncState.value = readiness);
  }
  await tester.pumpWidget(GetMaterialApp(
    theme: dark ? AppTheme.darkTheme() : AppTheme.lightTheme(),
    home: MediaQuery(
        data: MediaQueryData(
            size: const Size(390, 844),
            textScaler: TextScaler.linear(dark ? 1.5 : 1)),
        child: GoalDetailsScreen(
            goal: SavingsGoal(
                title: 'Account selection',
                type: GoalType.custom.name,
                targetAmount: 1000,
                targetDate: DateTime.now().add(const Duration(days: 60)),
                priority: Priority.medium.name,
                uuid: 'accounts-art-goal')
              ..id = 31)),
  ));
  await precacheAvatarArt(tester);
  if (settle) await tester.pumpAndSettle();
}

class _ProfileControllerStub extends UserProfileController {
  @override
  // Test fake intentionally skips Firebase startup.
  // ignore: must_call_super
  void onInit() {}
  @override
  void onClose() {}
}

class _GoalControllerStub extends GoalController {
  _GoalControllerStub({this.currentAmount = 0});

  final saveGate = Completer<void>();
  int updateCalls = 0;
  int recordCalls = 0;
  SavingsGoal? lastUpdated;
  double currentAmount;

  @override
  // Test fake intentionally skips startup persistence.
  // ignore: must_call_super
  void onInit() {}

  @override
  void onClose() {}

  @override
  double calculateGoalCurrentAmount(int goalId, String goalUuid) =>
      currentAmount;

  @override
  Future<GoalUpdateResult> updateGoal(SavingsGoal goal) async {
    updateCalls++;
    lastUpdated = goal;
    await saveGate.future;
    goal.touch();
    return GoalUpdateResult.refreshed;
  }

  @override
  Future<bool> recordTransaction(
    Account account,
    double amount,
    DateTime date,
    TransactionType txType, {
    required String goalUuid,
    String? note,
    String? goalOccurrenceKey,
  }) async {
    recordCalls++;
    return true;
  }
}

class _AccountControllerStub extends AccountController {
  @override
  // Test fake intentionally skips startup persistence.
  // ignore: must_call_super
  void onInit() {}

  @override
  void onClose() {}
}

class _TransactionControllerStub extends TransactionController {
  @override
  // Test fake intentionally skips startup persistence.
  // ignore: must_call_super
  void onInit() {}

  @override
  void onClose() {}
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
