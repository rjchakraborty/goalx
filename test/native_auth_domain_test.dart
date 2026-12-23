import 'package:firebase_auth/firebase_auth.dart';
// Exercise the actual FlutterFire codecs and an already configured native app.
// ignore: depend_on_referenced_packages
import 'package:firebase_auth_platform_interface/src/pigeon/messages.pigeon.dart';
// ignore: depend_on_referenced_packages
import 'package:firebase_core_platform_interface/test.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/firebase/firebase_controller.dart';
import 'package:goal_x/firebase/firebase_service.dart';
import 'package:goal_x/firebase_options.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test('preconfigured iOS app sends the custom domain in native OAuth requests',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final core = _PreconfiguredNativeCore();
    TestFirebaseCoreHostApi.setUp(core);
    final messenger = binding.defaultBinaryMessenger;
    for (final listener in ['registerIdTokenListener', 'registerAuthStateListener']) {
      final channel = BasicMessageChannel<Object?>(
        'dev.flutter.pigeon.firebase_auth_platform_interface.FirebaseAuthHostApi.$listener',
        FirebaseAuthHostApi.pigeonChannelCodec,
      );
      messenger.setMockDecodedMessageHandler<Object?>(
          channel, (_) async => <Object?>['test.$listener']);
      messenger.setMockMethodCallHandler(
          MethodChannel('test.$listener'), (_) async => null);
    }
    AuthPigeonFirebaseApp? nativeRequest;
    final signIn = BasicMessageChannel<Object?>(
      'dev.flutter.pigeon.firebase_auth_platform_interface.FirebaseAuthHostApi.signInWithProvider',
      FirebaseAuthHostApi.pigeonChannelCodec,
    );
    messenger.setMockDecodedMessageHandler<Object?>(signIn, (message) async {
      nativeRequest = (message! as List<Object?>).first as AuthPigeonFirebaseApp;
      return <Object?>['web-context-cancelled', 'Test provider cancelled', null];
    });

    await FirebaseService.initializeFirebase();
    await expectLater(
      FirebaseAuth.instance.signInWithProvider(GoogleAuthProvider()),
      throwsA(isA<FirebaseAuthException>()),
    );
    expect(nativeRequest!.customAuthDomain, isNull,
        reason: 'FirebaseOptions alone is lost when reusing the native app');

    final controller = FirebaseController();
    addTearDown(controller.onClose);
    await controller.initialize();
    expect(core.initializeAppCalls, 0,
        reason: 'iOS already configured the app; Core never sends Dart options');
    await expectLater(
      FirebaseAuth.instance.signInWithProvider(GoogleAuthProvider()),
      throwsA(isA<FirebaseAuthException>()),
    );
    expect(nativeRequest, isNotNull);
    expect(nativeRequest!.customAuthDomain, 'goalx.web.app');
  });
}

class _PreconfiguredNativeCore extends MockFirebaseApp {
  int initializeAppCalls = 0;

  @override
  Future<List<CoreInitializeResponse>> initializeCore() async {
    const options = DefaultFirebaseOptions.ios;
    return [
      CoreInitializeResponse(
        name: '[DEFAULT]',
        options: CoreFirebaseOptions(
          apiKey: options.apiKey,
          appId: options.appId,
          messagingSenderId: options.messagingSenderId,
          projectId: options.projectId,
          storageBucket: options.storageBucket,
          iosBundleId: options.iosBundleId,
        ),
        pluginConstants: {},
      ),
    ];
  }

  @override
  Future<CoreInitializeResponse> initializeApp(
      String appName, CoreFirebaseOptions initializeAppRequest) {
    initializeAppCalls++;
    return super.initializeApp(appName, initializeAppRequest);
  }
}
