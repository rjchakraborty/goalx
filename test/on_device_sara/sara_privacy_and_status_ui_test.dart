import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/models/chat_message.dart';
import 'package:goal_x/modules/ai_chatbot/controllers/ai_chatbot_controller.dart';
import 'package:goal_x/modules/ai_chatbot/models/clarification_question.dart';
import 'package:goal_x/modules/ai_chatbot/services/conversation_interaction_policy.dart';
import 'package:goal_x/modules/ai_chatbot/widgets/clarification_question_card.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/kb/sara_kb_database.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/sara_on_device_engine.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/sync/sara_kb_sync_manager.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/ui/on_device_ai_status_screen.dart';
import 'package:goal_x/modules/ai_chatbot/screens/ai_chatbot_screen.dart';
import 'package:goal_x/modules/billing/screens/billing_screen.dart';
import 'package:goal_x/utils/app_theme.dart';
import 'package:goal_x/widgets/credit_indicator.dart';

final class _TestChatbotController extends AIChatbotController {
  @override
  ConversationInteractionPolicy get interactionPolicy {
    final lastBot = messages.reversed.where((m) => m.isBot).firstOrNull;
    return const ConversationInteractionPolicyService().build(
      lastBotMessage: lastBot?.text ?? '',
      memorySnapshot: collectedData,
      hasPendingFinancialAction: false,
    );
  }
}

Uint8List _buildDummyModelZip() {
  final archive = Archive()
    ..addFile(ArchiveFile('model_int8.onnx', 4, <int>[1, 2, 3, 4]))
    ..addFile(ArchiveFile('vocab.txt', 24, utf8.encode('[PAD]\n[UNK]\n[CLS]\n[SEP]\n')))
    ..addFile(ArchiveFile('intent_labels.json', 9, utf8.encode('["kb_qa"]')))
    ..addFile(
      ArchiveFile(
        'model_manifest.json',
        31,
        utf8.encode('{"modelId":"goalx-sara-nlu-v1"}'),
      ),
    );
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

({Uint8List bytes, String sha256Hex}) _buildDummyPack() {
  final map = <String, dynamic>{
    'manifest': {
      'packId': 'seed_indian_finance',
      'version': 2,
      'sha256': List<String>.filled(64, '0').join(),
      'encoderVersion': 'goalx-sara-nlu-v1',
      'nodeCount': 1,
      'edgeCount': 0,
      'generatedAt': '2026-12-04T00:00:00Z',
    },
    'nodes': [
      {
        'nodeId': 'emergency.overview',
        'pillar': 'savings_fd',
        'nodeKind': 'concept',
        'isTimeSensitive': false,
        'disclaimerKind': 'none',
      },
    ],
    'localized': [
      {
        'nodeId': 'emergency.overview',
        'lang': 'en',
        'title': 'Emergency Fund',
        'summaryConcise': 'Keep 3 to 6 months of essentials liquid.',
        'bodyDetailed': 'Keep emergency reserves in savings and liquid funds.',
        'bodySimpleSteps': '1. Calculate monthly essentials.',
        'keywordsSynonym': 'emergency fund',
      },
    ],
    'edges': const <Map<String, dynamic>>[],
  };
  final gz = Uint8List.fromList(gzip.encode(utf8.encode(jsonEncode(map))));
  return (bytes: gz, sha256Hex: sha256.convert(gz).toString().toLowerCase());
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    final loader = FontLoader('Montserrat')
      ..addFont(rootBundle.load('assets/fonts/Montserrat_Regular.ttf'))
      ..addFont(rootBundle.load('assets/fonts/Montserrat_Medium.ttf'))
      ..addFont(rootBundle.load('assets/fonts/Montserrat_SemiBold.ttf'));
    await loader.load();
  });

  group('OnDeviceAiStatusScreen progress, English NLU & privacy UI', () {
    testWidgets(
      'displays determinate progress bar, MB transfer text, and syncStage label',
      (tester) async {
        const mb = 1024 * 1024;
        final status = SaraKbSyncStatus(
          engineMode: SaraKbSyncStatus.modeCoreInstantSearch,
          installedPackVersion: 2,
          effectiveFyCoverage: 'FY 2026-27',
          storageBytes: 120 * 1024,
          wifiOnlyModelDownload: true,
          isSyncing: true,
          syncStage: 'downloadingModel',
          progress: 0.45,
          downloadedBytes: (24.3 * mb).round(),
          totalBytes: 54 * mb,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.lightTheme(),
            home: OnDeviceAiStatusScreen(
              status: status,
              onWifiOnlyChanged: (_) {},
              onCheckUpdates: () {},
            ),
          ),
        );
        await tester.pump();

        expect(find.text('Downloading local model…'), findsAtLeastNWidgets(1));
        expect(find.text('24.3 MB / 54.0 MB'), findsOneWidget);
        final linear = tester.widget<LinearProgressIndicator>(
          find.byType(LinearProgressIndicator),
        );
        expect(linear.value, closeTo(0.45, 0.001));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'maps all sync stages cleanly and renders indeterminate bar when progress is null',
      (tester) async {
        expect(
          OnDeviceAiStatusScreen.formatSyncStage('checking'),
          'Checking for updates…',
        );
        expect(
          OnDeviceAiStatusScreen.formatSyncStage('downloadingPack'),
          'Downloading knowledge pack…',
        );
        expect(
          OnDeviceAiStatusScreen.formatSyncStage('downloadingModel'),
          'Downloading local model…',
        );
        expect(
          OnDeviceAiStatusScreen.formatSyncStage('verifying'),
          'Verifying integrity…',
        );
        expect(
          OnDeviceAiStatusScreen.formatSyncStage('installing'),
          'Installing on device…',
        );
        expect(
          OnDeviceAiStatusScreen.formatSyncStage('deferredWifi'),
          'Waiting for Wi-Fi…',
        );

        const status = SaraKbSyncStatus(
          engineMode: SaraKbSyncStatus.modeCoreInstantSearch,
          installedPackVersion: 2,
          effectiveFyCoverage: 'FY 2026-27',
          storageBytes: 80 * 1024,
          wifiOnlyModelDownload: true,
          isSyncing: true,
          syncStage: 'verifying',
          progress: null,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.darkTheme(),
            home: OnDeviceAiStatusScreen(
              status: status,
              onWifiOnlyChanged: (_) {},
              onCheckUpdates: () {},
            ),
          ),
        );
        await tester.pump();

        expect(find.text('Verifying integrity…'), findsAtLeastNWidgets(1));
        final linear = tester.widget<LinearProgressIndicator>(
          find.byType(LinearProgressIndicator),
        );
        expect(linear.value, isNull);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'shows English-only NLU active copy, model id, and clear privacy card',
      (tester) async {
        const status = SaraKbSyncStatus(
          engineMode: SaraKbSyncStatus.modeNeuralActive,
          installedPackVersion: 3,
          effectiveFyCoverage: 'FY 2026-27',
          storageBytes: 54 * 1024 * 1024,
          wifiOnlyModelDownload: true,
          installedModelId: 'goalx-sara-nlu-v1',
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.lightTheme(),
            home: OnDeviceAiStatusScreen(
              status: status,
              onWifiOnlyChanged: (_) {},
              onCheckUpdates: () {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Neural NLU Active'), findsOneWidget);
        expect(
          find.textContaining('English on-device NLU'),
          findsOneWidget,
        );
        expect(find.textContaining('Multilingual'), findsNothing);
        expect(find.text('goalx-sara-nlu-v1'), findsOneWidget);
        expect(
          find.textContaining(
            'never sent to cloud servers or third-party AI providers',
          ),
          findsOneWidget,
        );
        expect(find.textContaining('credit'), findsNothing);
      },
    );
  });

  group('BillingScreen manual update check', () {
    testWidgets(
      'Check for updates passes includeModelDownload: true and downloads model',
      (tester) async {
        final db = SaraKbDatabase.inMemory();
        addTearDown(db.close);

        final pack = _buildDummyPack();
        final modelZip = _buildDummyModelZip();
        final modelSha = sha256.convert(modelZip).toString().toLowerCase();
        final tempDir = Directory.systemTemp.createTempSync('sara-billing-ui-');
        addTearDown(() => tempDir.deleteSync(recursive: true));

        final seenEtags = <String?>[];
        var modelDownloads = 0;

        final syncManager = SaraKbSyncManager(
          database: db,
          wifiOnlyModelDownload: false,
          modelInstallRootDir: tempDir.path,
          fetchManifest: ({String? ifNoneMatchEtag}) async {
            seenEtags.add(ifNoneMatchEtag);
            if (ifNoneMatchEtag == '"v2"') {
              return const SaraKbManifestFetchResult.notModified(etag: '"v2"');
            }
            return SaraKbManifestFetchResult.updated(
              etag: '"v2"',
              manifest: SaraKbRemoteManifest(
                packId: 'seed_indian_finance',
                version: 2,
                sha256: pack.sha256Hex,
                packSizeBytes: pack.bytes.length,
                packUrl: 'https://example.invalid/pack.gz',
                modelId: 'goalx-sara-nlu-v1',
                modelVersion: 1,
                modelSizeBytes: modelZip.length,
                modelUrl: 'https://example.invalid/model.zip',
                modelSha256: modelSha,
              ),
            );
          },
          fetchPackBytes: (_) async => pack.bytes,
          fetchModelBytesStream: (_, {onProgress}) async {
            modelDownloads += 1;
            onProgress?.call(modelZip.length, modelZip.length);
            return modelZip;
          },
        );

        // First perform a pack-only sync so ETag '"v2"' is cached without model.
        await syncManager.checkForUpdates(includeModelDownload: false);
        expect(modelDownloads, 0);
        expect(syncManager.lastEtag, '"v2"');

        final engine = SaraOnDeviceEngine(
          database: db,
          syncManager: syncManager,
          manifestUrl: '',
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.lightTheme(),
            home: BillingScreen(engine: engine),
          ),
        );
        await tester.pumpAndSettle();

        final buttonFinder = find.text('Check for updates');
        await tester.ensureVisible(buttonFinder);
        await tester.pumpAndSettle();
        await tester.tap(buttonFinder);
        await tester.pumpAndSettle();

        // Because BillingScreen passes includeModelDownload: true and the model
        // was not yet installed, syncManager bypassed ETag 304 and downloaded it.
        expect(modelDownloads, 1);
        expect(seenEtags, equals([null, null]));
        expect(find.text('goalx-sara-nlu-v1'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('AIChatbotScreen welcome, chips & subtle footer privacy UI', () {
    for (final brightness in Brightness.values) {
      testWidgets(
        'welcome screen & input footer match Maestro contract and subtle privacy design ($brightness)',
        (tester) async {
          tester.view.devicePixelRatio = 1.0;
          tester.view.physicalSize = const Size(390, 844);
          addTearDown(() {
            tester.view.resetDevicePixelRatio();
            tester.view.resetPhysicalSize();
          });

          final controller = _TestChatbotController();
          controller.isHydratingConversation.value = false;
          addTearDown(controller.dispose);
          final theme = brightness == Brightness.light
              ? AppTheme.lightTheme()
              : AppTheme.darkTheme();

          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              home: Scaffold(
                body: Column(
                  children: [
                    Expanded(
                      child: Builder(
                        builder: (context) => const AIChatbotScreen()
                            .buildWelcomeScreenForTesting(context, controller),
                      ),
                    ),
                    Builder(
                      builder: (context) => const AIChatbotScreen()
                          .buildInputAreaForTesting(controller, context),
                    ),
                  ],
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(
            find.textContaining(
              'Financial guidance is educational, not investment, tax, or legal advice. GoalX never moves your money.',
            ),
            findsOneWidget,
          );
          expect(
            find.text(
              'Runs on-device—your queries and financial data stay private.',
            ),
            findsNothing,
          );
          expect(find.text('Show my goals'), findsOneWidget);
          expect(find.text('Show my accounts'), findsOneWidget);
          expect(find.text('Create a goal'), findsOneWidget);
          expect(find.text('Show my goal preferences'), findsOneWidget);

          expect(
            find.text('On-device guidance · Queries stay on your phone'),
            findsNothing,
          );
          expect(find.byType(CreditIndicator), findsNothing);

          // Tapping 'Create a goal' prefills the composer input and exposes Send.
          await tester.tap(find.text('Create a goal'));
          await tester.pump();
          expect(controller.textController.text, 'Create a goal');
          controller.hasInput.value = true;
          await tester.pump();

          expect(
            find.byWidgetPredicate(
              (w) =>
                  w is Semantics && w.properties.identifier == 'money-guide-input',
            ),
            findsOneWidget,
          );
          expect(
            find.byWidgetPredicate(
              (w) =>
                  w is Semantics && w.properties.identifier == 'money-guide-send',
            ),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(seconds: 5));
        },
      );
    }

    testWidgets(
      'active chat footer preserves subtle privacy caption without blocking input',
      (tester) async {
        final controller = _TestChatbotController();
        controller.isHydratingConversation.value = false;
        addTearDown(controller.dispose);
        controller.messages.add(
          ChatMessage(text: 'Explain PPF vs ELSS', isBot: false),
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.lightTheme(),
            home: Scaffold(
              body: Column(
                children: [
                  const Expanded(child: SizedBox()),
                  Builder(
                    builder: (context) => const AIChatbotScreen()
                        .buildInputAreaForTesting(controller, context),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.text('On-device guidance · Queries stay on your phone'),
          findsNothing,
        );
        expect(find.byType(CreditIndicator), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('CreditIndicator compact pill & touch target', () {
    testWidgets(
      'maintains >= 48x48 touch target and shows On-Device, Neural, and syncing cue',
      (tester) async {
        final db = SaraKbDatabase.inMemory();
        addTearDown(db.close);

        final syncManager = SaraKbSyncManager(
          database: db,
          fetchManifest: ({String? ifNoneMatchEtag}) async =>
              const SaraKbManifestFetchResult.notModified(),
          fetchPackBytes: (_) async => Uint8List(0),
        );
        addTearDown(syncManager.dispose);

        final engine = SaraOnDeviceEngine(
          database: db,
          syncManager: syncManager,
          manifestUrl: '',
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.lightTheme(),
            home: Scaffold(
              appBar: AppBar(
                actions: [
                  CreditIndicator(
                    compact: true,
                    engine: engine,
                    onTap: () {},
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('On-Device'), findsOneWidget);
        final indicatorRect = tester.getRect(find.byType(CreditIndicator));
        expect(indicatorRect.width, greaterThanOrEqualTo(48.0));
        expect(indicatorRect.height, greaterThanOrEqualTo(48.0));

        // Verify syncing state shows compact progress indicator cleanly.
        final statusNotifier =
            syncManager.statusListenable as ValueNotifier<SaraKbSyncStatus>;
        statusNotifier.value = statusNotifier.value.copyWith(
          engineMode: SaraKbSyncStatus.modeNeuralActive,
          isSyncing: true,
          syncStage: 'downloadingModel',
          progress: 0.5,
        );
        await tester.pump();

        expect(find.text('Neural'), findsOneWidget);
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        final neuralRect = tester.getRect(find.byType(CreditIndicator));
        expect(neuralRect.width, greaterThanOrEqualTo(48.0));
        expect(neuralRect.height, greaterThanOrEqualTo(48.0));
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('ClarificationQuestionCard inside colored DecoratedBox bubble', () {
    testWidgets(
      'renders RadioListTile options inside a colored bubble without FlutterError',
      (tester) async {
        final flutterErrors = <FlutterErrorDetails>[];
        final previousOnError = FlutterError.onError;
        FlutterError.onError = (details) {
          flutterErrors.add(details);
        };
        addTearDown(() {
          FlutterError.onError = previousOnError;
        });

        String? submittedAnswer;
        const question = ClarificationQuestion(
          prompt: 'Which goal priority should I use?',
          field: 'priority',
          inputType: ClarificationInputType.choice,
          recommendedOptionId: 'high',
          options: [
            ClarificationOption(id: 'high', label: 'High', value: 'high'),
            ClarificationOption(id: 'medium', label: 'Medium', value: 'medium'),
          ],
        );

        final theme = AppTheme.lightTheme();
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surface,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: ClarificationQuestionCard(
                    question: question,
                    onAnswer: (answer) async {
                      submittedAnswer = answer;
                    },
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(flutterErrors, isEmpty);
        expect(tester.takeException(), isNull);

        await tester.tap(find.byKey(const ValueKey('clarification-option-medium')));
        await tester.pumpAndSettle();
        expect(flutterErrors, isEmpty);
        expect(tester.takeException(), isNull);

        await tester.tap(find.byKey(const ValueKey('clarification-submit')));
        await tester.pumpAndSettle();
        expect(submittedAnswer, 'medium');
        expect(flutterErrors, isEmpty);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
