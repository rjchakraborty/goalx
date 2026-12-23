import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:goal_x/controllers/goal_controller.dart';
import 'package:goal_x/controllers/home_controller.dart';
import 'package:goal_x/models/currency.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/screens/goal_creation_screen.dart';
import 'package:goal_x/services/form_draft_store.dart';
import 'package:goal_x/theme/interaction_state_colors.dart';
import 'package:goal_x/utils/app_theme.dart';
import 'package:goal_x/utils/datetime_utils.dart';
import 'package:goal_x/widgets/app_message_host.dart';

class _GoalControllerStub extends GoalController {
  SavingsGoal? savedGoal;
  int addCalls = 0;

  @override
  // Avoid production persistence during a widget-only form test.
  // ignore: must_call_super
  void onInit() {}

  @override
  void resetFormState() {
    selectedType.value = GoalType.purchase;
    selectedPriority.value = Priority.medium;
    date.value = DateTimeUtils.formatDateForInput(
      DateTime.now().subtract(const Duration(days: 1)),
    );
    amountInWords.value = '';
  }

  @override
  Future<void> addGoal(SavingsGoal goal) async {
    addCalls++;
    savedGoal = goal;
  }
}

class _HomeControllerStub extends HomeController {
  @override
  // Avoid production backup/storage initialization during a widget-only test.
  // ignore: must_call_super
  void onInit() {
    selectedCurrency.value = Currency(
      name: 'INR',
      symbol: '₹',
      exchangeRateToUSD: 0.012,
    );
  }
}

void main() {
  test('fresh goal form does not choose a target date', () {
    final controller = GoalController();
    controller.date.value = '2099-01-01';
    controller.resetFormState();
    expect(controller.date.value, isEmpty);
  });
  TestWidgetsFlutterBinding.ensureInitialized();
  late _MemoryDraftStorage draftStorage;
  late FormDraftStore draftStore;

  setUp(() {
    draftStorage = _MemoryDraftStorage();
    draftStore = FormDraftStore(storage: draftStorage);
  });

  testWidgets(
      'recurring saving step-up is optional, restores its draft and reaches the saved goal',
      (tester) async {
    tester.view.physicalSize = const Size(430, 932);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = _GoalControllerStub();
    Get.put<GoalController>(controller);
    Get.put<HomeController>(_HomeControllerStub());
    await tester.pumpWidget(
        GetMaterialApp(home: GoalCreationScreen(draftStore: draftStore)));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('goal-step-up-entry')), findsNothing);
    await tester.tap(find.text('Save regularly'));
    await tester.pumpAndSettle();
    final fields = find.byType(TextFormField);
    await tester.ensureVisible(fields.at(0));
    await tester.enterText(fields.at(0), 'Salary growth saving');
    await tester.ensureVisible(fields.at(1));
    await tester.enterText(fields.at(1), '5000');
    tester.testTextInput.hide();
    final entry = find.byKey(const ValueKey('goal-step-up-entry'));
    await tester.ensureVisible(entry);
    await tester.tap(entry);
    await tester.pumpAndSettle();
    await tester.tap(find.text('15%'));
    await tester.ensureVisible(find.byKey(const ValueKey('goal-step-up-save')));
    await tester.tap(find.byKey(const ValueKey('goal-step-up-save')));
    await tester.pumpAndSettle();
    expect(find.text('15% yearly · Tap to edit'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 400));
    final draft = await draftStore.restore(
        profileKey: FormDraftStore.currentProfileKey(),
        type: FormDraftType.goalCreation);
    expect(draft!.fields['stepUpPercent'], 15);
    expect(draft.fields['stepUpIntervalMonths'], 12);
    await tester.ensureVisible(find.text('Create Goal'));
    await tester.tap(find.text('Create Goal'));
    await tester.pumpAndSettle();
    expect(controller.addCalls, 1);
    expect(controller.savedGoal!.stepUpPercent, 15);
    expect(controller.savedGoal!.stepUpIntervalMonths, 12);
    expect(controller.savedGoal!.stepUpAnchorDate,
        controller.savedGoal!.recurrenceAnchorDate);
    expect(controller.savedGoal!.cycleTargetAmount, 5000);
  });

  tearDown(() {
    Get.reset();
  });

  for (final entry in <String, ThemeData>{
    'light': AppTheme.lightTheme(),
    'dark': AppTheme.darkTheme(),
  }.entries) {
    testWidgets(
      '${entry.key} selected goal mode keeps all copy high contrast and large',
      (tester) async {
        tester.view.physicalSize = const Size(800, 1400);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        Get.put<GoalController>(_GoalControllerStub());
        Get.put<HomeController>(_HomeControllerStub());
        await tester.pumpWidget(
          GetMaterialApp(
            theme: entry.value,
            home: GoalCreationScreen(draftStore: draftStore),
          ),
        );
        await tester.pumpAndSettle();

        final colors = entry.value.extension<InteractionStateColors>()!;
        final title = tester.widget<Text>(find.text('Save once'));
        final description = tester.widget<Text>(
          find.text('Build one total amount by a target date.'),
        );
        final materials = tester.widgetList<Material>(
          find.ancestor(
            of: find.text('Save once'),
            matching: find.byType(Material),
          ),
        );

        expect(
          materials
              .any((material) => material.color == colors.selectedBackground),
          isTrue,
        );
        expect(title.style?.color, colors.selectedForeground);
        expect(title.style?.fontSize, 16);
        expect(description.style?.color, colors.selectedSecondaryForeground);
        expect(description.style?.fontSize, 14);
      },
    );
  }

  testWidgets(
    'past-date validation unlocks submit and today accepts compact amount',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final goalController = _GoalControllerStub();
      Get.put<GoalController>(goalController);
      Get.put<HomeController>(_HomeControllerStub());

      await tester.pumpWidget(
        GetMaterialApp(
          initialRoute: '/',
          getPages: [
            GetPage(
              name: '/',
              page: () => GoalCreationScreen(draftStore: draftStore),
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      final fields = find.byType(TextFormField);
      await tester.enterText(fields.at(0), 'Emergency buffer');
      await tester.enterText(fields.at(1), '1.2 L');
      await tester.ensureVisible(find.text('Create Goal'));
      await tester.tap(find.text('Create Goal'));
      await tester.pump();

      expect(goalController.addCalls, 0);

      goalController.date.value =
          DateTimeUtils.formatDateForInput(DateTime.now());
      await tester.pump(const Duration(seconds: 4));
      await tester.ensureVisible(find.text('Create Goal'));
      await tester.tap(find.text('Create Goal'));
      await tester.pumpAndSettle();

      expect(goalController.addCalls, 1);
      expect(goalController.savedGoal?.targetAmount, 120000);
      expect(
        goalController.savedGoal?.targetDate,
        DateTime(DateTime.now().year, DateTime.now().month, DateTime.now().day),
      );
    },
  );

  testWidgets('missing target date is visible and cannot create a goal',
      (tester) async {
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = _GoalControllerStub();
    Get.put<GoalController>(controller);
    Get.put<HomeController>(_HomeControllerStub());
    await tester.pumpWidget(GetMaterialApp(
      home: GoalCreationScreen(draftStore: draftStore),
    ));
    await tester.pumpAndSettle();
    controller.date.value = '';
    await tester.enterText(find.byType(TextFormField).at(0), 'Rainy day');
    await tester.enterText(find.byType(TextFormField).at(1), '1000');
    await tester.pumpAndSettle();
    expect(find.text('Choose target date'), findsOneWidget);
    expect(find.text('Choose target date.'), findsOneWidget);
    await tester.ensureVisible(find.text('Create Goal'));
    await tester.tap(find.text('Create Goal'));
    await tester.pumpAndSettle();
    expect(controller.addCalls, 0);
    expect(find.text('Choose a target date before saving'), findsOneWidget);
    await tester.ensureVisible(find.text('Choose target date'));
    await tester.tap(find.text('Choose target date'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(controller.date.value, isEmpty);
    expect(controller.addCalls, 0);
  });

  for (final days in [-5, 45]) {
    testWidgets('draft keeps the chosen target date ($days days)',
        (tester) async {
      final date = DateTimeUtils.formatDateForInput(
          DateTime.now().add(Duration(days: days)));
      await draftStore.save(
        profileKey: 'guest',
        type: FormDraftType.goalCreation,
        fields: {
          'name': 'Chosen date',
          'amount': '1000',
          'goalType': GoalType.emergency.name,
          'priority': Priority.medium.name,
          'targetDate': date,
        },
      );
      final controller = _GoalControllerStub();
      Get.put<GoalController>(controller);
      Get.put<HomeController>(_HomeControllerStub());
      await tester.pumpWidget(GetMaterialApp(
        home: GoalCreationScreen(draftStore: draftStore),
      ));
      await tester.pumpAndSettle();
      expect(controller.date.value, date);
      expect(controller.addCalls, 0);
    });
  }

  testWidgets(
    'recurring payment creation previews and saves a finite monthly schedule',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final goalController = _GoalControllerStub();
      Get.put<GoalController>(goalController);
      Get.put<HomeController>(_HomeControllerStub());

      await tester.pumpWidget(
        GetMaterialApp(
          initialRoute: '/',
          getPages: [
            GetPage(
              name: '/',
              page: () => GoalCreationScreen(draftStore: draftStore),
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      final recurringPayment = find.text('Prepare for recurring payment');
      await tester.ensureVisible(recurringPayment);
      await tester.tap(recurringPayment);
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('goal-create-name')),
        'Home loan EMI',
      );
      await tester.enterText(
        find.byKey(const ValueKey('goal-create-cycle-amount')),
        '32k',
      );

      final countPolicy = find.widgetWithText(ChoiceChip, 'Number of times');
      await tester.ensureVisible(countPolicy);
      await tester.tap(countPolicy);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('goal-create-occurrence-count')),
        '12',
      );
      await tester.pump();

      expect(find.text('Monthly'), findsOneWidget);
      expect(find.text('Plan preview'), findsOneWidget);
      expect(
        find.text(
            'This plan records activity only; it never auto-debits money.'),
        findsOneWidget,
      );
      expect(
        find.text('This controls guidance only. GoalX never transfers money.'),
        findsOneWidget,
      );
      expect(find.text('Due-date reminders'), findsOneWidget);

      final submit = find.byKey(const ValueKey('goal-create-submit'));
      await tester.ensureVisible(submit);
      await tester.tap(submit);
      await tester.pumpAndSettle();

      expect(goalController.addCalls, 1);
      final savedGoal = goalController.savedGoal;
      expect(savedGoal, isNotNull);
      expect(savedGoal!.resolvedGoalMode, GoalMode.recurringObligation);
      expect(
          savedGoal.resolvedRecurrenceFrequency, RecurrenceFrequency.monthly);
      expect(savedGoal.cycleTargetAmount, 32000);
      expect(savedGoal.targetAmount, 32000);
      expect(savedGoal.targetDate, isNull);
      expect(savedGoal.resolvedRecurrenceEndType,
          RecurrenceEndType.occurrenceCount);
      expect(savedGoal.recurrenceCount, 12);
      expect(savedGoal.carryForward, isTrue);
      expect(savedGoal.remindersMuted, isFalse);
    },
  );

  testWidgets(
    'compact cycle amount keeps its full value after a dropdown takes focus',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final goalController = _GoalControllerStub();
      Get.put<GoalController>(goalController);
      Get.put<HomeController>(_HomeControllerStub());
      await tester.pumpWidget(
        GetMaterialApp(
          home: GoalCreationScreen(draftStore: draftStore),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Save regularly'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('goal-create-name')),
        'Twenty thousand regression',
      );

      final amountField = find.byKey(
        const ValueKey('goal-create-cycle-amount'),
      );
      await tester.enterText(amountField, '20K');
      await tester.pumpAndSettle();
      expect(find.text('Twenty Thousand'), findsOneWidget);

      await tester.tap(find.byType(DropdownButtonFormField<GoalType>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Emergency fund').last);
      await tester.pumpAndSettle();

      final amountInput = tester.widget<TextFormField>(amountField);
      expect(amountInput.controller?.text, '20,000');
      expect(find.text('Twenty Thousand'), findsOneWidget);
      expect(GoalController.to.selectedType.value, GoalType.emergency);

      final submit = find.byKey(const ValueKey('goal-create-submit'));
      await tester.ensureVisible(submit);
      await tester.tap(submit);
      await tester.pumpAndSettle();

      expect(goalController.addCalls, 1);
      expect(goalController.savedGoal?.cycleTargetAmount, 20000);
    },
  );

  testWidgets(
    'disabled optional corpus stays off when a draft contains stale text',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final futureDate = DateTimeUtils.formatDateForInput(
        DateTime.now().add(const Duration(days: 20)),
      );
      await draftStore.save(
        profileKey: 'guest',
        type: FormDraftType.goalCreation,
        fields: {
          'name': 'Salary SIP',
          'amount': '5k',
          'goalType': GoalType.investment.name,
          'priority': Priority.medium.name,
          'goalMode': GoalMode.recurringContribution.name,
          'overallTargetEnabled': false,
          'overallTargetAmount': '10 L',
          'recurrenceFrequency': RecurrenceFrequency.monthly.name,
          'recurrenceInterval': '1',
          'recurrenceAnchorDate': futureDate,
          'recurrenceEndType': RecurrenceEndType.ongoing.name,
          'fundingFrequency': FundingFrequency.monthly.name,
          'carryForward': true,
          'remindersEnabled': true,
        },
      );

      Get.put<GoalController>(_GoalControllerStub());
      Get.put<HomeController>(_HomeControllerStub());
      await tester.pumpWidget(
        GetMaterialApp(home: GoalCreationScreen(draftStore: draftStore)),
      );
      await tester.pumpAndSettle();

      final toggleRegion =
          find.bySemanticsIdentifier('goal-create-corpus-toggle');
      expect(toggleRegion, findsOneWidget);
      final toggle = find.descendant(
        of: toggleRegion,
        matching: find.byType(SwitchListTile),
      );
      expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
      expect(
        find.byKey(const ValueKey('goal-create-corpus-amount')),
        findsNothing,
      );

      await tester.enterText(
        find.byKey(const ValueKey('goal-create-name')),
        'Updated salary SIP',
      );
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Draft restored'), findsNothing);
      final savedDraft = await draftStore.restore(
        profileKey: 'guest',
        type: FormDraftType.goalCreation,
      );
      expect(savedDraft?.fields['overallTargetEnabled'], isFalse);
      expect(savedDraft?.fields['overallTargetAmount'], isEmpty);
    },
  );

  testWidgets(
    'a delayed draft restore never overwrites edits made on this visit',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final delayedDraftStore = _DelayedDraftStore();
      final goalController = _GoalControllerStub();
      Get.put<GoalController>(goalController);
      Get.put<HomeController>(_HomeControllerStub());

      await tester.pumpWidget(
        GetMaterialApp(
          home: GoalCreationScreen(draftStore: delayedDraftStore),
        ),
      );
      await tester.pump(const Duration(seconds: 1));

      final recurringPayment = find.text('Prepare for recurring payment');
      await tester.ensureVisible(recurringPayment);
      await tester.tap(recurringPayment);
      await tester.pump();
      await tester.enterText(
        find.byKey(const ValueKey('goal-create-name')),
        'Current EMI reserve',
      );
      await tester.enterText(
        find.byKey(const ValueKey('goal-create-cycle-amount')),
        '30k',
      );

      delayedDraftStore.complete(
        FormDraft(
          savedAt: DateTime.now(),
          fields: <String, Object?>{
            'name': 'Older draft',
            'amount': '',
            'goalMode': GoalMode.oneTime.name,
          },
        ),
      );
      await tester.pumpAndSettle();

      final nameField = tester.widget<TextFormField>(
        find.byKey(const ValueKey('goal-create-name')),
      );
      final amountField = tester.widget<TextFormField>(
        find.byKey(const ValueKey('goal-create-cycle-amount')),
      );
      expect(nameField.controller?.text, 'Current EMI reserve');
      expect(amountField.controller?.text, '30k');
      expect(find.text('Draft restored'), findsNothing);

      final submit = find.byKey(const ValueKey('goal-create-submit'));
      await tester.ensureVisible(submit);
      await tester.tap(submit);
      await tester.pumpAndSettle();

      expect(goalController.addCalls, 1);
      expect(goalController.savedGoal?.resolvedGoalMode,
          GoalMode.recurringObligation);
      expect(goalController.savedGoal?.cycleTargetAmount, 30000);
    },
  );

  testWidgets(
    'draft notice is removed with the create route and never leaks when reopened',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final futureDate = DateTimeUtils.formatDateForInput(
        DateTime.now().add(const Duration(days: 20)),
      );
      await draftStore.save(
        profileKey: 'guest',
        type: FormDraftType.goalCreation,
        fields: <String, Object?>{
          'name': 'Route-owned draft',
          'amount': '30k',
          'goalType': GoalType.loanPrepayment.name,
          'priority': Priority.high.name,
          'goalMode': GoalMode.oneTime.name,
          'targetDate': futureDate,
        },
      );

      Get.put<GoalController>(_GoalControllerStub());
      Get.put<HomeController>(_HomeControllerStub());
      await tester.pumpWidget(
        GetMaterialApp(
          builder: (context, child) => AppMessageHost(
            child: child ?? const SizedBox.shrink(),
          ),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  key: const ValueKey('open-goal-creation'),
                  onPressed: () => Navigator.of(context).push<void>(
                    MaterialPageRoute<void>(
                      builder: (_) => GoalCreationScreen(
                        draftStore: draftStore,
                      ),
                    ),
                  ),
                  child: const Text('Open create goal'),
                ),
              ),
            ),
          ),
        ),
      );

      for (var visit = 0; visit < 2; visit++) {
        await tester.tap(find.byKey(const ValueKey('open-goal-creation')));
        await tester.pump(const Duration(milliseconds: 700));
        await tester.pumpAndSettle();
        expect(find.text('Draft restored'), findsOneWidget);

        Navigator.of(tester.element(find.byType(GoalCreationScreen))).pop();
        await tester.pump(const Duration(milliseconds: 700));
        await tester.pumpAndSettle();
        expect(
          find.text('Draft restored'),
          findsNothing,
          reason: 'A draft notice must not survive its create route.',
        );
      }
    },
  );
}

class _MemoryDraftStorage implements FormDraftStorage {
  final Map<String, Object> values = {};

  @override
  T? read<T>(String key) => values[key] as T?;

  @override
  Future<void> remove(String key) async {
    values.remove(key);
  }

  @override
  Future<void> write(String key, Object value) async {
    values[key] = value;
  }
}

class _DelayedDraftStore extends FormDraftStore {
  _DelayedDraftStore() : super(storage: _MemoryDraftStorage());

  final Completer<FormDraft?> _restoreCompleter = Completer<FormDraft?>();

  @override
  Future<FormDraft?> restore({
    required String profileKey,
    required FormDraftType type,
  }) =>
      _restoreCompleter.future;

  void complete(FormDraft? draft) => _restoreCompleter.complete(draft);
}
