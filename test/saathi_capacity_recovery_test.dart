import 'dart:async';
import 'dart:io';

// Controlled native SDK boundaries exercise the real client and local journal.
// These component tests make no network calls and are not Firebase E2E proof.
// ignore: depend_on_referenced_packages
import 'package:cloud_firestore_platform_interface/src/pigeon/messages.pigeon.dart'
    as firestore;
// ignore: depend_on_referenced_packages
import 'package:cloud_functions_platform_interface/src/pigeon/messages.pigeon.dart'
    as functions;
// ignore: depend_on_referenced_packages
import 'package:firebase_app_check_platform_interface/firebase_app_check_platform_interface.dart';
// ignore: depend_on_referenced_packages
import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
// ignore: depend_on_referenced_packages
import 'package:firebase_core_platform_interface/test.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_storage/get_storage.dart';
import 'package:hive/hive.dart';
import 'package:goal_x/data/local/hive/hive_box_names.dart';
import 'package:goal_x/firebase_options.dart';
import 'package:goal_x/services/firebase_app_check_service.dart';
import 'package:goal_x/services/finance_owner_guard.dart';
import 'package:goal_x/services/saathi_callable_client.dart';
import 'package:goal_x/storage/key_value_store.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;
  late SaathiCallableClient client;
  final callable = BasicMessageChannel<Object?>(
    'dev.flutter.pigeon.cloud_functions_platform_interface.CloudFunctionsHostApi.call',
    functions.CloudFunctionsHostApi.pigeonChannelCodec,
  );
  final document = BasicMessageChannel<Object?>(
    'dev.flutter.pigeon.cloud_firestore_platform_interface.FirebaseFirestoreHostApi.documentReferenceGet',
    firestore.FirebaseFirestoreHostApi.pigeonChannelCodec,
  );
  late Directory directory;
  late FirebaseAuthPlatform priorAuth;
  late FirebaseAppCheckPlatform priorCheck;
  late _Auth auth;
  late FinanceOwnerGuard ownerGuard;
  late FinanceOwnerStore ownerStore;
  var generateCalls = 0;
  var recoverCalls = 0;
  String? requestId;
  Object? reason;
  var recovered = false;
  var recoveryFailure = 'unavailable';
  var switchOwnerDuringRecovery = false;
  var limitedRecoveries = 0;
  Object? recoveryLimit;
  void Function()? duringRetry;
  Future<void> Function()? beforeRecoveryResponse;
  Future<void> Function()? beforeRecoveryAttempt;

  List<Object?> failure(String code, [Object? detail]) => [
        'firebase_functions',
        'Controlled SDK failure',
        {
          'code': code,
          'message': 'Controlled SDK failure',
          'additionalData': detail
        }
      ];

  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('saathi-capacity-');
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => directory.path,
    );
    TestFirebaseCoreHostApi.setUp(_Core());
    priorAuth = FirebaseAuthPlatform.instance;
    priorCheck = FirebaseAppCheckPlatform.instance;
    auth = _Auth();
    FirebaseAuthPlatform.instance = auth;
    FirebaseAppCheckPlatform.instance = _Check();
    await Firebase.initializeApp(options: DefaultFirebaseOptions.android);
    GetStorage('GetStorage', directory.path);
    await GoalXKeyValueStore.initialize();
    Hive.init('${directory.path}/hive');
    final dataBoxes = <FinanceOwnerDataBox>[];
    for (final name in [HiveBoxNames.savingsGoals, HiveBoxNames.accounts,
      HiveBoxNames.transactions, HiveBoxNames.userProfiles, HiveBoxNames.conversations,
      HiveBoxNames.ledgerMutations, HiveBoxNames.syncOutbox,
      HiveBoxNames.accountBalanceEvents, HiveBoxNames.goalOccurrences,
      HiveBoxNames.reviewedActionReceipts]) {
      dataBoxes.add(FinanceOwnerDataBox.fromBox(name, await Hive.openBox<Map>(name)));
    }
    ownerStore = FinanceOwnerStore(
        stateBox: await Hive.openBox<Map>(HiveBoxNames.financeOwnerState),
        archiveBox: await Hive.openBox<Map>(HiveBoxNames.financeOwnerArchive),
        dataBoxes: dataBoxes);
    await FirebaseAppCheckService.activate();
    expect(FirebaseAppCheckService.isActivated, isTrue);
    messenger.setMockDecodedMessageHandler<Object?>(document, (message) async {
      final request =
          (message! as List<Object?>)[1] as firestore.DocumentReferenceRequest;
      expect(request.path, 'users/capacity-owner/saathi_eligibility/access');
      return [
        firestore.InternalDocumentSnapshot(
          path: request.path,
          data: {'adultConfirmed': true, 'policyVersion': 1},
          metadata: firestore.InternalSnapshotMetadata(
              hasPendingWrites: false, isFromCache: false),
        )
      ];
    });
    messenger.setMockDecodedMessageHandler<Object?>(callable, (message) async {
      final arguments = (message! as List<Object?>).single as Map;
      final parameters = arguments['parameters'] as Map;
      expect(parameters['expectedUid'], 'capacity-owner');
      if (arguments['functionName'] == 'generateSaathi') {
        generateCalls++;
        requestId = parameters['requestId'] as String;
        return failure('resource-exhausted', reason);
      }
      expect(arguments['functionName'], 'recoverSaathiRequest');
      recoverCalls++;
      expect(parameters['requestId'], requestId);
      await beforeRecoveryAttempt?.call();
      if (recoverCalls <= limitedRecoveries) {
        if (recoverCalls == 1 && duringRetry != null) {
          Timer(const Duration(milliseconds: 5), duringRetry!);
        }
        return failure('resource-exhausted', recoveryLimit);
      }
      await beforeRecoveryResponse?.call();
      if (!recovered) return failure(recoveryFailure);
      if (switchOwnerDuringRecovery) auth.owner = 'another-owner';
      return [
        {
          'status': 'completed',
          'result': {
            'requestId': requestId,
            'dayKey': '2026-10-23',
            'text': '{"mode":"chat","message":"Saved reply","actions":[]}',
            'model': 'gemini-3.8-flash',
            'creditsSpent': 2,
            'remaining': 48,
            'usage': {
              'promptTokens': 100,
              'outputTokens': 20,
              'thinkingTokens': 0,
              'totalTokens': 120
            },
          },
        }
      ];
    });
  });
  setUp(() async {
    auth.owner = 'capacity-owner';
    await ownerStore.stateBox.clear();
    await ownerStore.archiveBox.clear();
    ownerGuard = FinanceOwnerGuard.forTesting(
        store: ownerStore, currentAuthUid: () => auth.owner);
    await ownerGuard.initializeWithResolvedAuth(auth.owner);
    client = SaathiCallableClient.forTesting(ownerGuard: ownerGuard);
    await client.pending.clearUser('capacity-owner');
    generateCalls = recoverCalls = 0;
    requestId = null;
    reason = null;
    recovered = false;
    recoveryFailure = 'unavailable';
    switchOwnerDuringRecovery = false;
    limitedRecoveries = 0;
    recoveryLimit = null;
    duringRetry = null;
    beforeRecoveryResponse = null;
    beforeRecoveryAttempt = null;
  });
  tearDownAll(() async {
    await client.pending.clearUser('capacity-owner');
    messenger.setMockDecodedMessageHandler<Object?>(callable, null);
    messenger.setMockDecodedMessageHandler<Object?>(document, null);
    messenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'), null);
    FirebaseAuthPlatform.instance = priorAuth;
    FirebaseAppCheckPlatform.instance = priorCheck;
    await auth.events.close();
    await Hive.close();
    await directory.delete(recursive: true);
  });

  Future<SaathiGenerationResult> generate() => client.generate(
      feature: 'chat',
      prompt: 'Explain an account.',
      sourceKey: 'source-1',
      tier: 'basic');

  for (final detail in [
    null,
    {'reason': 'unknown-capacity'},
    {'message': 'busy'}
  ]) {
    test(
        'unclassified capacity $detail retains its ID and recovers without another generation',
        () async {
      reason = detail;
      await expectLater(generate(), throwsA(isA<SaathiRequestPending>()));
      expect(generateCalls, 1);
      expect(recoverCalls, 1);
      final persisted = SaathiPendingRequestStore().forUser('capacity-owner');
      expect(persisted.single.requestId, requestId);
      expect(client.pending.forUser('another-owner'), isEmpty);
      recovered = true;
      final result = await generate();
      expect(result.requestId, persisted.single.requestId);
      expect(result.model, 'gemini-3.8-flash');
      expect(result.creditsSpent, 2);
      expect(generateCalls, 1);
      expect(recoverCalls, 2);
      expect(
          client.pending.forUser('capacity-owner').single.requestId, requestId);
      await client.acknowledge(result.requestId, ownerUid: 'capacity-owner');
      expect(client.pending.forUser('capacity-owner'), isEmpty);
    });
  }
  test('capacity error can immediately recover the completed result', () async {
    recovered = true;
    final result = await generate();
    expect(result.requestId, requestId);
    expect(result.creditsSpent, 2);
    expect(generateCalls, 1);
    expect(recoverCalls, 1);
    expect(
        client.pending.forUser('capacity-owner').single.requestId, requestId);
    await client.acknowledge(result.requestId, ownerUid: 'capacity-owner');
    expect(client.pending.forUser('capacity-owner'), isEmpty);
  });

  test('server-confirmed missing request releases its ID without regenerating',
      () async {
    recoveryFailure = 'not-found';
    await expectLater(generate(), throwsA(isA<SaathiRequestNotFound>()));
    expect(generateCalls, 1);
    expect(recoverCalls, 1);
    expect(client.pending.forUser('capacity-owner'), isEmpty);
  });

  test('rate rejection clears only a server-confirmed missing request', () async {
    reason = {'reason': 'generation-burst-limit'};
    recoveryFailure = 'not-found';
    await expectLater(generate(), throwsA(isA<SaathiGenerationRateLimited>()));
    expect(generateCalls, 1);
    expect(recoverCalls, 1);
    expect(client.pending.forUser('capacity-owner'), isEmpty);
  });

  test('rate rejection recovers a racing completed result without regeneration',
      () async {
    reason = {'reason': 'generation-burst-limit'};
    recovered = true;
    final result = await generate();
    expect(result.requestId, requestId);
    expect(generateCalls, 1);
    expect(recoverCalls, 1);
    expect(client.pending.forUser('capacity-owner').single.requestId, requestId);
  });

  test('unavailable rate recovery retains the original durable identity', () async {
    reason = {'reason': 'generation-burst-limit'};
    await expectLater(generate(), throwsA(isA<SaathiRequestPending>()));
    expect(generateCalls, 1);
    expect(recoverCalls, 1);
    expect(client.pending.forUser('capacity-owner').single.requestId, requestId);
  });

  test('read throttle retries only recovery with the same durable identity', () async {
    reason = {'reason': 'read-admission-limit', 'operation': 'generation'};
    limitedRecoveries = 1;
    recoveryLimit = {'reason': 'read-admission-limit', 'operation': 'recovery',
      'retryAfterMillis': 20};
    recovered = true;
    final result = await generate();
    expect(result.requestId, requestId);
    expect(generateCalls, 1);
    expect(recoverCalls, 2);
    expect(client.pending.forUser('capacity-owner').single.requestId, requestId);
    expect(auth.events.hasListener, isFalse);
  });

  test('a second throttle retains the pending ID without another retry', () async {
    limitedRecoveries = 2;
    recoveryLimit = {'reason': 'read-admission-limit', 'operation': 'recovery',
      'retryAfterMillis': 1.0};
    await expectLater(generate(), throwsA(isA<SaathiRequestPending>()));
    expect(generateCalls, 1);
    expect(recoverCalls, 2);
    expect(client.pending.forUser('capacity-owner').single.requestId, requestId);
    expect(auth.events.hasListener, isFalse);
  });

  for (final hint in [null, 0, -1, 0.5, '20', 5001, double.infinity]) {
    test('invalid recovery delay $hint does not retry or drop the ID', () async {
      limitedRecoveries = 1;
      recoveryLimit = {'reason': 'read-admission-limit', 'operation': 'recovery',
        'retryAfterMillis': hint};
      await expectLater(generate(), throwsA(isA<SaathiRequestPending>()));
      expect(recoverCalls, 1);
      expect(client.pending.forUser('capacity-owner').single.requestId, requestId);
    });
  }
  for (final detail in [
    {'reason': 'read-admission-capacity', 'operation': 'recovery', 'retryAfterMillis': 1},
    {'reason': 'read-admission-limit', 'operation': 'generation', 'retryAfterMillis': 1},
  ]) {
    test('other throttle $detail does not auto-retry recovery', () async {
      limitedRecoveries = 1;
      recoveryLimit = detail;
      await expectLater(generate(), throwsA(isA<SaathiRequestPending>()));
      expect(recoverCalls, 1);
      expect(generateCalls, 1);
    });
  }
  for (final returnToOwner in [false, true]) {
    test('owner change during wait cancels retry; return=$returnToOwner', () async {
      limitedRecoveries = 1;
      recoveryLimit = {'reason': 'read-admission-limit', 'operation': 'recovery',
        'retryAfterMillis': 100};
      duringRetry = () {
        auth.owner = 'another-owner';
        if (returnToOwner) auth.owner = 'capacity-owner';
      };
      await expectLater(generate(), throwsA(isA<SaathiRequestPending>()));
      expect(recoverCalls, 1);
      expect(generateCalls, 1);
      expect(client.pending.forUser('capacity-owner').single.requestId, requestId);
      expect(auth.events.hasListener, isFalse);
    });
  }
  test('owner change during retried response rejects the completed result', () async {
    limitedRecoveries = 1;
    recoveryLimit = {'reason': 'read-admission-limit', 'operation': 'recovery',
      'retryAfterMillis': 1};
    recovered = true;
    beforeRecoveryResponse = () async {
      auth.owner = 'another-owner';
      auth.owner = 'capacity-owner';
    };
    await expectLater(generate(), throwsA(isA<SaathiRequestPending>()));
    expect(recoverCalls, 2);
    expect(generateCalls, 1);
    expect(client.pending.forUser('capacity-owner').single.requestId, requestId);
  });

  for (final transition in ['auth-round-trip', 'finance-closing']) {
    test('cancelled retry error preserves pending ID after $transition', () async {
      limitedRecoveries = 1;
      recoveryLimit = {'reason': 'read-admission-limit', 'operation': 'recovery',
        'retryAfterMillis': 1};
      recoveryFailure = 'not-found';
      beforeRecoveryResponse = () async {
        if (transition == 'auth-round-trip') {
          auth.owner = 'another-owner';
          auth.owner = 'capacity-owner';
        } else {
          await ownerGuard.beginTransition();
        }
      };
      await expectLater(generate(), throwsA(isA<SaathiRequestPending>()));
      expect(recoverCalls, 2);
      expect(generateCalls, 1);
      expect(client.pending.forUser('capacity-owner').single.requestId, requestId);
      expect(auth.events.hasListener, isFalse);
    });
  }

  test('owner round trip during initial recovery prevents retry', () async {
    limitedRecoveries = 1;
    recoveryLimit = {'reason': 'read-admission-limit', 'operation': 'recovery',
      'retryAfterMillis': 1};
    recovered = true;
    beforeRecoveryAttempt = () async {
      if (recoverCalls == 1) {
        auth.owner = 'another-owner';
        auth.owner = 'capacity-owner';
      }
    };
    await expectLater(generate(), throwsA(isA<SaathiRequestPending>()));
    expect(recoverCalls, 1);
    expect(generateCalls, 1);
    expect(client.pending.forUser('capacity-owner').single.requestId, requestId);
  });

  test('guard transition cancels retry without waiting for a finance lease', () async {
    limitedRecoveries = 1;
    recoveryLimit = {'reason': 'read-admission-limit', 'operation': 'recovery',
      'retryAfterMillis': 100};
    final transitioned = Completer<void>();
    duringRetry = () {
      ownerGuard.beginTransition().then((_) => transitioned.complete(),
          onError: transitioned.completeError);
    };
    await expectLater(generate(), throwsA(isA<SaathiRequestPending>()));
    await transitioned.future.timeout(const Duration(seconds: 1));
    expect(recoverCalls, 1);
    expect(client.pending.forUser('capacity-owner').single.requestId, requestId);
  });

  test('owner change during capacity recovery cannot expose the old result',
      () async {
    recovered = true;
    switchOwnerDuringRecovery = true;
    await expectLater(generate(), throwsA(isA<SaathiRequestPending>()));
    expect(generateCalls, 1);
    expect(recoverCalls, 1);
    expect(
        client.pending.forUser('capacity-owner').single.requestId, requestId);
    expect(client.pending.forUser('another-owner'), isEmpty);
  });

  for (final entry in {
    'allowance-exhausted': isA<SaathiAllowanceExhausted>(),
    'attempt-limit': isA<SaathiAttemptLimitReached>(),
    'request-too-expensive': isA<SaathiRequestTooExpensive>(),
  }.entries) {
    test('definitive ${entry.key} releases the rejected journal entry',
        () async {
      reason = {'reason': entry.key};
      await expectLater(generate(), throwsA(entry.value));
      expect(generateCalls, 1);
      expect(recoverCalls, 0);
      expect(client.pending.forUser('capacity-owner'), isEmpty);
    });
  }
}

class _Auth extends FirebaseAuthPlatform {
  String? _owner = 'capacity-owner';
  final events = StreamController<UserPlatform?>.broadcast(sync: true);
  String? get owner => _owner;
  set owner(String? value) {
    _owner = value;
    events.add(currentUser);
  }
  @override
  FirebaseAuthPlatform delegateFor({required FirebaseApp app}) => this;
  @override
  FirebaseAuthPlatform setInitialValues(
          {InternalUserDetails? currentUser, String? languageCode}) =>
      this;
  @override
  UserPlatform? get currentUser => owner == null ? null : _User(this, owner!);
  @override
  Stream<UserPlatform?> authStateChanges() => events.stream;
}

class _User extends UserPlatform {
  _User(FirebaseAuthPlatform auth, String owner)
      : super(
            auth,
            _MultiFactor(auth),
            InternalUserDetails(
                userInfo: InternalUserInfo(
                    uid: owner, isAnonymous: false, isEmailVerified: true),
                providerData: []));
}

class _MultiFactor extends MultiFactorPlatform {
  _MultiFactor(super.auth);
}

class _Check extends FirebaseAppCheckPlatform {
  @override
  FirebaseAppCheckPlatform delegateFor({required FirebaseApp app}) => this;
  @override
  FirebaseAppCheckPlatform setInitialValues() => this;
  @override
  Future<void> activate(
      {WebProvider? providerWeb,
      AndroidAppCheckProvider? providerAndroid,
      AppleAppCheckProvider? providerApple,
      WindowsAppCheckProvider? providerWindows}) async {}
  @override
  Future<void> setTokenAutoRefreshEnabled(
      bool isTokenAutoRefreshEnabled) async {}
}

class _Core extends MockFirebaseApp {
  @override
  Future<List<CoreInitializeResponse>> initializeCore() async {
    const o = DefaultFirebaseOptions.android;
    return [
      CoreInitializeResponse(
          name: '[DEFAULT]',
          options: CoreFirebaseOptions(
              apiKey: o.apiKey,
              appId: o.appId,
              messagingSenderId: o.messagingSenderId,
              projectId: o.projectId,
              storageBucket: o.storageBucket),
          pluginConstants: {})
    ];
  }
}
