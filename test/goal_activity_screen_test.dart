import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:goal_x/controllers/account_controller.dart';
import 'package:goal_x/controllers/archived_controller.dart';
import 'package:goal_x/controllers/goal_controller.dart';
import 'package:goal_x/controllers/home_controller.dart';
import 'package:goal_x/controllers/transaction_controller.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/currency.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/screens/goal_activity_screen.dart';
import 'package:goal_x/screens/goal_details_screen.dart';
import 'package:goal_x/services/finance_owner_guard.dart';
import 'package:goal_x/services/local_search_service.dart';
import 'package:goal_x/utils/app_theme.dart';
import 'package:goal_x/utils/compact_amount_parser.dart';
import 'package:goal_x/widgets/transaction_edit_dialog.dart';
import 'package:goal_x/widgets/search_filter_header.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final loader = FontLoader('Montserrat');
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      loader.addFont(rootBundle.load('assets/fonts/Montserrat_$weight.ttf'));
    }
    await loader.load();
  });
  setUp(() {
    Get.testMode = true;
    FinanceOwnerGuard.enableUnitTestBypass();
  });
  tearDown(Get.reset);

  test('recorded amount presentation preserves large and tiny decimals', () {
    expect(CompactAmountParser.format(20000), '20,000');
    expect(CompactAmountParser.format(0.0000001), '0.0000001');
    expect(CompactAmountParser.format(1e-13), '0.0000000000001');
    expect(CompactAmountParser.format(1.2345678901234e-7),
        '0.00000012345678901234');
  });

  test('newest first and UUID ordering do not depend on incoming order', () {
    final a = record('a', date: DateTime(2026, 10, 18));
    final b = record('b', date: a.date);
    final old = record('old', date: DateTime(2026, 10, 17));
    final list = [old, b, a]..sort(LocalSearchService.compareTransactions);
    expect(list.map((tx) => tx.uuid), ['a', 'b', 'old']);
  });

  for (final scenario in [
    (width: 320.0, scale: 2.0, negative: false),
    (width: 375.0, scale: 1.5, negative: true),
    (width: 375.0, scale: 2.0, negative: false),
  ]) {
    final negative = scenario.negative;
    testWidgets(
        'all 64 mixed-magnitude totals remain exact at ${scenario.width}px ${scenario.scale}x (negative: $negative)',
        (tester) async {
      installControllers();
      final controller = TransactionController.to;
      controller.transactions.assignAll([
        record('large-saved')..amount = 999999999999,
        record('large-out', type: 'debit')..amount = 999999999999,
        for (var i = 0; i < 60; i++)
          record('tiny-$i', type: negative ? 'debit' : 'credit')..amount = 1e-6,
        for (var i = 0; i < 2; i++)
          record('other-tiny-$i', type: negative ? 'credit' : 'debit')
            ..amount = 1e-6,
      ]);
      final before =
          jsonEncode(controller.transactions.map((tx) => tx.toJson()).toList());
      final semantics = tester.ensureSemantics();
      try {
        await pump(tester,
            width: scenario.width, scale: scenario.scale, dark: negative);
        expect(find.text('64 records · Newest first'), findsOneWidget);
        final saved =
            negative ? '₹9,99,99,99,99,999.000002' : '₹9,99,99,99,99,999.00006';
        final tookOut =
            negative ? '₹9,99,99,99,99,999.00006' : '₹9,99,99,99,99,999.000002';
        final net = negative ? '-₹0.000058' : '₹0.000058';
        for (final entry in [
          ('saved', 'Saved', saved),
          ('took-out', 'Took out', tookOut),
          ('net', 'Net recorded change', net),
        ]) {
          final value =
              find.byKey(ValueKey('activity-total-value-${entry.$1}'));
          await tester.ensureVisible(value);
          await tester.pumpAndSettle();
          final text = tester.widget<Text>(value);
          expect(text.data, entry.$3);
          expect(text.maxLines, isNull);
          expect(text.overflow, isNot(TextOverflow.ellipsis));
          final paragraph = tester.renderObject<RenderParagraph>(value);
          expect(paragraph.didExceedMaxLines, isFalse);
          expect(paragraph.size.width, lessThanOrEqualTo(scenario.width - 32));
          expect(
              tester
                  .getSemantics(
                      find.bySemanticsIdentifier('activity-total-${entry.$1}'))
                  .label,
              '${entry.$2} ${entry.$3}');
          expect(tester.takeException(), isNull);
        }
        expect(
            jsonEncode(
                controller.transactions.map((tx) => tx.toJson()).toList()),
            before);
      } finally {
        semantics.dispose();
      }
    });
  }

  testWidgets('all 61 scoped records reachable; browsing preserves records',
      (tester) async {
    installControllers();
    final controller = TransactionController.to;
    controller.transactions.assignAll([
      for (var i = 0; i < 61; i++)
        record('row-${i.toString().padLeft(2, '0')}'),
      record('other-goal', goalUuid: 'another'),
      record('deleted')..deletedAt = DateTime(2026, 10, 18),
    ]);
    final before =
        jsonEncode(controller.transactions.map((tx) => tx.toJson()).toList());
    await pump(tester);
    expect(find.text('61 records · Newest first'), findsOneWidget);
    expect(
        tester
            .widget<Text>(
                find.byKey(const ValueKey('activity-total-value-saved')))
            .data,
        '₹75.274');
    expect(
        tester
            .widget<Text>(
                find.byKey(const ValueKey('activity-total-value-net')))
            .data,
        '₹75.274');
    expect(find.text('Period: All time'), findsOneWidget);
    expect(find.byKey(const ValueKey('goal-activity-row-00')), findsOneWidget);
    await tester.scrollUntilVisible(
        find.byKey(const ValueKey('goal-activity-row-60')), 600,
        scrollable: find.descendant(
            of: find.byKey(const PageStorageKey('goal-activity-list')),
            matching: find.byType(Scrollable)),
        maxScrolls: 70);
    expect(find.text('Note row-60').hitTestable(), findsOneWidget);
    expect(find.text('Note other-goal'), findsNothing);
    expect(find.text('Note deleted'), findsNothing);
    expect(
        jsonEncode(controller.transactions.map((tx) => tx.toJson()).toList()),
        before);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'withdrawal, current archived account, edit cancel and live removal',
      (tester) async {
    installControllers();
    final tx = record('withdrawal', type: 'debit');
    TransactionController.to.transactions.assign(tx);
    AccountController.to.archivedAccounts.add(Account(
      uuid: 'account',
      name: 'Renamed account',
      accountType: 'bank',
      currentBalance: 200,
      archived: true,
    ));
    final before = jsonEncode(tx.toJson());
    await pump(tester);
    expect(find.text('Took out ₹1.234'), findsOneWidget);
    expect(find.text('Renamed account'), findsOneWidget);
    await tester.tap(find.text('Note withdrawal'));
    await tester.pumpAndSettle();
    expect(find.byType(TransactionEditDialog), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(jsonEncode(tx.toJson()), before);
    TransactionController.to.transactions.clear();
    await tester.pumpAndSettle();
    expect(find.text('No activity recorded for this goal.'), findsOneWidget);
    expect(find.text('Note withdrawal'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('filters browse without typing and survive editor return',
      (tester) async {
    installControllers();
    final withdrawal = record('withdrawal', type: 'debit');
    TransactionController.to.transactions.assignAll([
      record('saving'),
      withdrawal,
      record('unrelated', goalUuid: 'another'),
    ]);
    await pump(tester);
    await tester.tap(find.widgetWithText(FilterChip, 'Took out'));
    await tester.pumpAndSettle();
    expect(find.text('1 record · Newest first'), findsOneWidget);
    expect(
        tester
            .widget<Text>(
                find.byKey(const ValueKey('activity-total-value-saved')))
            .data,
        '₹0');
    expect(
        tester
            .widget<Text>(
                find.byKey(const ValueKey('activity-total-value-took-out')))
            .data,
        '₹1.234');
    expect(
        tester
            .widget<Text>(
                find.byKey(const ValueKey('activity-total-value-net')))
            .data,
        '-₹1.234');
    expect(find.text('Note saving'), findsNothing);
    await tester.tap(find.text('Note withdrawal'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<FilterChip>(find.widgetWithText(FilterChip, 'Took out'))
            .selected,
        isTrue);
    expect(find.text('Note withdrawal'), findsOneWidget);
    TransactionController.to.transactions.remove(withdrawal);
    await tester.pumpAndSettle();
    expect(find.text('No activity matches your search or filters.'),
        findsOneWidget);
    expect(find.text('No activity recorded for this goal.'), findsNothing);
    expect(
        tester
            .widget<Text>(
                find.byKey(const ValueKey('activity-total-value-net')))
            .data,
        '₹0');
    expect(tester.takeException(), isNull);
  });

  testWidgets('reader clear action removes the query and retains filters',
      (tester) async {
    installControllers();
    TransactionController.to.transactions.assignAll([
      record('saving'),
      record('withdrawal', type: 'debit'),
    ]);
    final before = jsonEncode(TransactionController.to.transactions
        .map((tx) => tx.toJson())
        .toList());
    final semantics = tester.ensureSemantics();
    try {
      await pump(tester);
      await tester.tap(find.widgetWithText(FilterChip, 'Took out'));
      await tester.enterText(find.byType(TextField), 'no matching record');
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(find.text('No activity matches your search or filters.'),
          findsOneWidget);

      final clear =
          tester.getSemantics(find.bySemanticsIdentifier('search-clear'));
      expect(clear.label, 'Clear search');
      expect(find.bySemanticsLabel('Clear search'), findsOneWidget);
      expect(clear.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
      tester.semantics.tap(find.semantics.byLabel('Clear search'));
      await tester.pumpAndSettle();

      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
          '');
      expect(find.bySemanticsIdentifier('search-clear'), findsNothing);
      expect(
          tester
              .widget<FilterChip>(find.widgetWithText(FilterChip, 'Took out'))
              .selected,
          isTrue);
      expect(find.text('1 record · Newest first'), findsOneWidget);
      expect(find.text('Note withdrawal'), findsOneWidget);
      expect(find.text('Note saving'), findsNothing);
      expect(
          jsonEncode(TransactionController.to.transactions
              .map((tx) => tx.toJson())
              .toList()),
          before);
      expect(tester.takeException(), isNull);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('tiny stored amount stays valid when the existing editor opens',
      (tester) async {
    installControllers();
    final tx = record('tiny')..amount = 1e-13;
    TransactionController.to.transactions.assign(tx);
    await pump(tester);
    await tester.tap(find.text('Note tiny'));
    await tester.pumpAndSettle();
    final fields = tester.widgetList<TextField>(find.byType(TextField));
    final amount = fields
        .singleWhere((field) => field.controller?.text == '0.0000000000001');
    expect(CompactAmountParser.parse(amount.controller!.text), tx.amount);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(tx.amount, 1e-13);
  });

  testWidgets('archived-goal transaction search result opens its goal',
      (tester) async {
    installControllers();
    Get.put<ArchivedController>(_Archived());
    final goal = SavingsGoal(
        uuid: 'goal',
        title: 'Archived holiday',
        type: 'other',
        targetAmount: 1000,
        targetDate: null,
        priority: 'medium',
        archived: true);
    ArchivedController.to.archivedGoals.assign(goal);
    TransactionController.to.transactions.assign(record('archived'));
    await tester.pumpWidget(GetMaterialApp(
        theme: AppTheme.lightTheme(),
        home: const Scaffold(
            body: SearchFilterHeader(
                searchScope: SearchScope.transactionsOnly,
                allowEmptyQuery: true))));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsIdentifier('search-result-transaction-0'));
    await tester.pumpAndSettle();
    expect(find.byType(GoalDetailsScreen), findsOneWidget);
    expect(
        tester
            .widget<GoalDetailsScreen>(find.byType(GoalDetailsScreen))
            .goal
            .uuid,
        goal.uuid);
    expect(tester.takeException(), isNull);
  });

  testWidgets('searching activity uses live names and stored amount precision',
      (tester) async {
    installControllers();
    final account = Account(
        uuid: 'account',
        name: 'Travel vault',
        accountType: 'bank',
        currentBalance: 20,
        archived: true);
    AccountController.to.archivedAccounts.add(account);
    TransactionController.to.transactions
        .assign(record('exact')..amount = 2.345);
    await pump(tester);
    await tester.enterText(find.byType(TextField), '2.345');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(find.text('Note exact'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Travel vault');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(find.text('Note exact'), findsOneWidget);
    account.name = 'Renamed vault';
    AccountController.to.archivedAccounts.refresh();
    await tester.pumpAndSettle();
    expect(find.text('No activity matches your search or filters.'),
        findsOneWidget);
  });

  testWidgets('empty, loading, unavailable and cached failure are distinct',
      (tester) async {
    installControllers();
    final controller = TransactionController.to;
    controller.loadState.value = TransactionLoadState.loading;
    await tester.pumpWidget(GetMaterialApp(
        theme: AppTheme.lightTheme(),
        home:
            const GoalActivityScreen(goalUuid: 'goal', goalTitle: 'Holiday')));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('No activity recorded for this goal.'), findsNothing);
    controller.loadState.value = TransactionLoadState.unavailable;
    await tester.pumpAndSettle();
    expect(find.text('Activity is unavailable.'), findsOneWidget);
    controller.loadState.value = TransactionLoadState.ready;
    await tester.pumpAndSettle();
    expect(find.text('No activity recorded for this goal.'), findsOneWidget);
    controller.transactions.assign(record('cached'));
    controller.loadState.value = TransactionLoadState.unavailable;
    await tester.pumpAndSettle();
    expect(find.text('Note cached'), findsOneWidget);
    expect(find.text('Could not refresh activity. Showing saved records.'),
        findsOneWidget);
  });

  testWidgets('custom dates allow an empty period before the first record',
      (tester) async {
    installControllers();
    TransactionController.to.transactions.assign(record('recent'));
    await pump(tester);
    final custom = find.widgetWithText(FilterChip, 'Custom');
    await tester.ensureVisible(custom);
    await tester.pumpAndSettle();
    await tester.tap(custom);
    await tester.pumpAndSettle();
    final picker = tester
        .widget<DateRangePickerDialog>(find.byType(DateRangePickerDialog));
    expect(picker.firstDate.isBefore(DateTime(2020)), isTrue);
    await tester.tap(find.byTooltip('Switch to input'));
    await tester.pumpAndSettle();
    final fields =
        tester.widgetList<TextField>(find.byType(TextField)).toList();
    final start = fields.singleWhere((field) =>
        field.decoration?.labelText?.toLowerCase().contains('start') == true);
    final end = fields.singleWhere((field) =>
        field.decoration?.labelText?.toLowerCase().contains('end') == true);
    await tester.enterText(find.byWidget(start), '01/01/2020');
    await tester.enterText(find.byWidget(end), '01/31/2020');
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(find.byType(DateRangePickerDialog), findsNothing);
    expect(find.text('Period: Jan 01, 2020 – Jan 31, 2020'), findsOneWidget);
    expect(find.text('No activity matches your search or filters.'),
        findsOneWidget);
  });

  testWidgets('shared search can reach record 61 beyond the initial 50',
      (tester) async {
    installControllers();
    TransactionController.to.transactions.assignAll([
      for (var i = 0; i < 61; i++)
        record('row-${i.toString().padLeft(2, '0')}'),
    ]);
    await tester.pumpWidget(GetMaterialApp(
      theme: AppTheme.lightTheme(),
      home: const Scaffold(
          body: SearchFilterHeader(searchScope: SearchScope.transactionsOnly)),
    ));
    await tester.pumpAndSettle();
    expect(find.bySemanticsIdentifier('search-results'), findsNothing);
    await tester.enterText(find.byType(TextField), 'Note');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    final scrollable = find.descendant(
        of: find.bySemanticsIdentifier('search-results'),
        matching: find.byType(Scrollable));
    await tester.scrollUntilVisible(
        find.byKey(const ValueKey('search-show-more')), 500,
        scrollable: scrollable, maxScrolls: 70);
    await tester.tap(find.byKey(const ValueKey('search-show-more')));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
        find.bySemanticsIdentifier('search-result-transaction-60'), 500,
        scrollable: scrollable, maxScrolls: 70);
    expect(find.textContaining('Note row-60').hitTestable(), findsOneWidget);
    expect(find.byKey(const ValueKey('search-show-more')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final dark in [false, true]) {
    testWidgets(
        'narrow phone at 2x text has readable activity (${dark ? 'dark' : 'light'})',
        (tester) async {
      installControllers();
      TransactionController.to.transactions.assign(record('long-note')
        ..note =
            'A long note explaining which savings contribution this record belongs to.');
      await pump(tester, scale: 2, dark: dark);
      final semantics = tester.ensureSemantics();
      expect(
          tester
              .getSemantics(find.bySemanticsIdentifier('activity-total-saved'))
              .label,
          'Saved ₹1.234');
      await tester.scrollUntilVisible(
          find.byKey(const ValueKey('goal-activity-long-note')), 300,
          scrollable: find.descendant(
              of: find.byKey(const PageStorageKey('goal-activity-list')),
              matching: find.byType(Scrollable)));
      expect(find.text('Saved ₹1.234').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      expect(
          tester
              .getSemantics(
                  find.bySemanticsIdentifier('goal-activity-long-note'))
              .flagsCollection
              .isButton,
          isTrue);
      semantics.dispose();
    });
  }

  for (final count in [5, 6]) {
    testWidgets(
        'Goal Details keeps five rows with all-activity link only above five ($count)',
        (tester) async {
      installControllers();
      final goal = SavingsGoal(
          uuid: 'goal',
          title: 'Holiday',
          type: 'other',
          targetAmount: 1000,
          targetDate: null,
          priority: 'medium');
      GoalController.to.goals.assign(goal);
      TransactionController.to.transactions.assignAll([
        for (var i = 0; i < count; i++) record('row-$i'),
      ]);
      await tester.pumpWidget(GetMaterialApp(
          theme: AppTheme.lightTheme(), home: GoalDetailsScreen(goal: goal)));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('goal-view-all-activity')),
          count > 5 ? findsOneWidget : findsNothing);
      expect(find.text('Tap to edit'), findsNWidgets(5));
      expect(tester.takeException(), isNull);
    });
  }
}

void installControllers() {
  Get.put<HomeController>(_Home());
  Get.put<AccountController>(_Accounts());
  Get.put<GoalController>(_Goals());
  Get.put<TransactionController>(_Transactions());
}

AccountTransaction record(String uuid,
        {String goalUuid = 'goal', String type = 'credit', DateTime? date}) =>
    AccountTransaction(
      uuid: uuid,
      accountId: 1,
      accountUuid: 'account',
      accountName: 'Saved account name',
      goalUuid: goalUuid,
      amount: 1.234,
      date: date ?? DateTime(2026, 10, 18, 10),
      type: type,
      note: 'Note $uuid',
    );

Future<void> pump(WidgetTester tester,
    {double width = 320, double scale = 1, bool dark = false}) async {
  tester.view.physicalSize = Size(width, 700);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(GetMaterialApp(
    theme: dark ? AppTheme.darkTheme() : AppTheme.lightTheme(),
    builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: child!),
    home: const GoalActivityScreen(goalUuid: 'goal', goalTitle: 'Holiday'),
  ));
  await tester.pumpAndSettle();
}

// Presentation fixtures skip startup I/O. Native/Hive acceptance is separate.
class _Home extends HomeController {
  @override
  // ignore: must_call_super
  void onInit() {
    selectedCurrency.value =
        Currency(name: 'Rupee', symbol: '₹', exchangeRateToUSD: 1);
  }

  @override
  void onClose() {}
}

class _Accounts extends AccountController {
  @override
  // ignore: must_call_super
  void onInit() {}
  @override
  void onClose() {}
}

class _Goals extends GoalController {
  @override
  // ignore: must_call_super
  void onInit() {}
  @override
  void onClose() {}
}

class _Transactions extends TransactionController {
  @override
  // ignore: must_call_super
  void onInit() {
    loadState.value = TransactionLoadState.ready;
  }

  @override
  void onClose() {}
}

class _Archived extends ArchivedController {
  @override
  // ignore: must_call_super
  void onInit() {}
  @override
  void onClose() {}
}
