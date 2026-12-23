import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:goal_x/models/currency.dart';
import 'package:goal_x/models/goal_creation_prefill.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/screens/simulate_lab_screen.dart';
import 'package:goal_x/services/funnel_telemetry_service.dart';
import 'package:hive/hive.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');
  late Directory tempDir;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('goalx_sim_lab_test_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, (_) async => tempDir.path);
    await GetStorage.init();
  });

  setUp(() {
    Get.testMode = true;
    GetStorage().listenable.value.clear();
    GetStorage().writeInMemory(
      'selected_currency',
      jsonEncode(
        Currency(name: 'INR', symbol: '₹', exchangeRateToUSD: 0.012).toJson(),
      ),
    );
    FunnelTelemetryService.instance.clearBuffer();
  });

  tearDown(() async {
    Get.reset();
    GetStorage().listenable.value.clear();
  });

  tearDownAll(() async {
    await Hive.close();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, null);
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  testWidgets(
      'SimulateLabScreen renders all 6 tools and emits GoalCreationPrefill + Sara prompt',
      (tester) async {
    GoalCreationPrefill? capturedPrefill;
    String? capturedPrompt;

    await tester.pumpWidget(
      GetMaterialApp(
        home: SimulateLabScreen(
          initialTool: SimulateLabTool.affordability,
          onOpenSara: ({String? initialPrompt}) {
            capturedPrompt = initialPrompt;
          },
          goalBuilder: (prefill) {
            capturedPrefill = prefill;
            return Scaffold(
              appBar: AppBar(title: const Text('Mock Goal')),
              body: const Text('Captured Prefill Route'),
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('simulate-affordability-result')),
      findsOneWidget,
    );

    // Switch through all remaining 5 tools cleanly without overflow
    await tester.tap(find.byKey(const ValueKey('simulate-lab-chip-fire')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('simulate-fire-result')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('simulate-lab-chip-sipStepUp')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('simulate-sip-result')),
      findsOneWidget,
    );

    await tester
        .tap(find.byKey(const ValueKey('simulate-lab-chip-emergencyRunway')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('simulate-runway-result')),
      findsOneWidget,
    );

    await tester.drag(find.byType(ListView).first, const Offset(-300, 0));
    await tester.pumpAndSettle();
    await tester
        .tap(find.byKey(const ValueKey('simulate-lab-chip-emiPrepayment')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('simulate-emi-result')),
      findsOneWidget,
    );

    await tester.drag(find.byType(ListView).first, const Offset(-200, 0));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('simulate-lab-chip-taxRegime')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('simulate-tax-result')),
      findsOneWidget,
    );
    expect(find.textContaining('India · FY 2026-27'), findsOneWidget);

    // Test Turn into Goal from SIP Step-Up
    await tester.drag(find.byType(ListView).first, const Offset(300, 0));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('simulate-lab-chip-sipStepUp')));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView).last, const Offset(0, -400));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('simulate-turn-into-goal')));
    await tester.pumpAndSettle();

    expect(capturedPrefill, isNotNull);
    expect(capturedPrefill!.goalMode, GoalMode.recurringContribution);
    expect(capturedPrefill!.stepUpPercent, 10.0);

    // Navigate back and verify Ask Sara prompt handoff
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('simulate-ask-sara')));
    await tester.pumpAndSettle();
    expect(capturedPrompt, contains('Calculate SIP growth'));
  });
}
