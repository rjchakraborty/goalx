import 'dart:async';
import 'dart:ui';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:get/get.dart';
import 'package:goal_x/binding/app_binding.dart';
import 'package:goal_x/firebase/firebase_service.dart';
import 'package:goal_x/firebase/restored_auth_session.dart';
import 'package:goal_x/screens/home_screen.dart';
import 'package:goal_x/screens/auth_screen.dart';
import 'package:goal_x/screens/splash_screen.dart';
import 'package:goal_x/storage/storage_manager.dart';
import 'package:goal_x/modules/billing/screens/billing_screen.dart';
import 'package:goal_x/utils/app_theme.dart';
import 'package:goal_x/services/notification_service.dart';
import 'package:goal_x/services/firebase_app_check_service.dart';
import 'package:goal_x/modules/ai_chatbot/controllers/ai_chatbot_controller.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/sara_on_device_engine.dart';
import 'package:goal_x/modules/ai_chatbot/screens/ai_chatbot_screen.dart';
import 'package:goal_x/widgets/app_message_host.dart';
import 'package:goal_x/widgets/device_orientation_gate.dart';
import 'package:goal_x/storage/key_value_store.dart';
import 'package:goal_x/services/finance_owner_guard.dart';
import 'package:goal_x/services/account_deletion_service.dart';
import 'package:goal_x/screens/account_deletion_recovery_screen.dart';
import 'package:goal_x/controllers/user_profile_controller.dart';
import 'package:goal_x/services/flow_diagnostics.dart';
import 'package:goal_x/services/diagnostic_navigation_observer.dart';
import 'package:goal_x/services/deferred_web_fonts.dart';
import 'package:goal_x/utils/startup_destination.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  FlutterError.onError = (details) {
    FlutterError.presentError(details);
    FlowDiagnostics('app.framework').event('uncaught',
        error: details.exception, stackTrace: details.stack, fatal: true);
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    FlowDiagnostics('app.async')
        .event('uncaught', error: error, stackTrace: stack, fatal: true);
    return true;
  };
  // Safari does not resume event-queued startup futures while Flutter's web
  // runner is still waiting for an async main(). Mount a real first frame
  // immediately, then initialize storage/Firebase from the widget lifecycle.
  runApp(const GoalXBootstrap());
}

Future<void> _initializeGoalXServices() async {
  final startup = FlowDiagnostics('app.startup');
  // Opt-in startup diagnosis: never log Auth identities or provider payloads.
  const traceStartup = kDebugMode &&
      bool.fromEnvironment('GOALX_TRACE_STARTUP', defaultValue: false);
  final startupClock = traceStartup ? (Stopwatch()..start()) : null;
  void trace(String stage) {
    if (startupClock != null) {
      debugPrint('GoalX.Startup $stage ${startupClock.elapsedMilliseconds}ms');
    }
  }

  trace('begin');
  try {
    await FirebaseService.initializeFirebase();
    await FlowDiagnostics.initializeRemote();
    startup.event('firebase_ready');
    trace('firebase-ready');
  } catch (error, stack) {
    startup.event('firebase_failed', error: error, stackTrace: stack);
    throw StateError('firebase: $error');
  }
  try {
    await GoalXKeyValueStore.initialize();
    unawaited(SaraOnDeviceEngine.instance.ensureInitialized());
    trace('storage-ready');
    startup.event('storage_ready');
  } catch (error, stack) {
    startup.event('storage_failed', error: error, stackTrace: stack);
    throw StateError('storage: $error');
  }
  // AppBinding has eager Firebase consumers, so core initialization must
  // complete before GetX constructs them. FirebaseService still owns and
  // deduplicates the single initialization operation.
  try {
    await FirebaseAppCheckService.activate();
    if (FirebaseAppCheckService.activationError != null) {
      startup.event('app_check_unavailable',
          error: FirebaseAppCheckService.activationError);
    } else {
      startup.event('app_check_ready');
    }
    trace('app-check-ready');
  } catch (error, stack) {
    startup.event('app_check_failed', error: error, stackTrace: stack);
    throw StateError('app-check: $error');
  }
  // AppBinding eagerly starts finance controllers, ledger recovery, and the
  // outbox. Resolve persisted Auth and any interrupted owner transition before
  // constructing any of them.
  try {
    final resolvedUser =
        await resolveRestoredAuthSession(FirebaseAuth.instance);
    trace('auth-ready');
    await FinanceOwnerGuard.instance.initializeWithResolvedAuth(
      resolvedUser?.uid,
      resolveDeletionRequest: AccountDeletionService.instance.recover,
      signOutAcceptedOwner: (expectedUid) async {
        if (FirebaseAuth.instance.currentUser?.uid == expectedUid) {
          await FirebaseAuth.instance.signOut();
        }
      },
    );
    trace('finance-owner-ready');
    startup.event('owner_ready');
  } catch (error, stack) {
    startup.event('owner_failed', error: error, stackTrace: stack);
    throw StateError('finance owner: $error');
  }
  startup.event('ready');
  trace('complete');
}

class GoalXBootstrap extends StatefulWidget {
  const GoalXBootstrap({super.key});

  @override
  State<GoalXBootstrap> createState() => _GoalXBootstrapState();
}

class _GoalXBootstrapState extends State<GoalXBootstrap> {
  late Future<void> _initialization;
  late final String _destination;

  @override
  void initState() {
    super.initState();
    // Capture before the temporary MaterialApp replaces the browser hash.
    _destination = startupDestination(kIsWeb ? Uri.base.fragment : null);
    _initialization = _initializeGoalXServices();
  }

  void _retry() {
    setState(() => _initialization = _initializeGoalXServices());
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<void>(
      future: _initialization,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.done &&
            snapshot.error == null) {
          return GoalXApp(startupRoute: _destination);
        }

        final brightness =
            WidgetsBinding.instance.platformDispatcher.platformBrightness;
        final isDark = brightness == Brightness.dark;
        final foreground = isDark ? Colors.white : Colors.black;
        final background = isDark ? const Color(0xFF191919) : Colors.white;

        return MaterialApp(
          debugShowCheckedModeBanner: false,
          builder: (context, child) => DeviceOrientationGate(
            child: child ?? const SizedBox.shrink(),
          ),
          home: Scaffold(
            backgroundColor: background,
            body: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'GoalX',
                    style: TextStyle(
                      color: foreground,
                      fontFamily: 'Montserrat',
                      fontSize: 48,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -1.5,
                    ),
                  ),
                  const SizedBox(height: 16),
                  if (snapshot.hasError) ...[
                    Text(
                      "GoalX couldn't start.",
                      style: TextStyle(color: foreground),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 12),
                    OutlinedButton(
                        onPressed: _retry, child: const Text('Retry')),
                  ] else
                    SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: foreground.withValues(alpha: 0.65),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class GoalXApp extends StatefulWidget {
  const GoalXApp({super.key, this.startupRoute = '/home'});
  final String startupRoute;

  @override
  State<GoalXApp> createState() => _GoalXAppState();
}

class _GoalXAppState extends State<GoalXApp> with WidgetsBindingObserver {
  SemanticsHandle? _webSemanticsHandle;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Flutter web otherwise waits for the browser's hidden accessibility
    // activator before it publishes any semantic nodes. Keeping one app-level
    // client alive makes every route available to screen readers and semantic
    // browser automation from the first rendered frame.
    if (kIsWeb) {
      _webSemanticsHandle = SemanticsBinding.instance.ensureSemantics();
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      Get.changeThemeMode(StorageManager().getThemeMode());
      DeferredWebFonts.load();
    });
  }

  @override
  void dispose() {
    _webSemanticsHandle?.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangePlatformBrightness() {
    if (StorageManager().getThemeMode() == ThemeMode.system) {
      // Force GetX to update theme when system brightness changes
      Get.changeThemeMode(ThemeMode.system);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    FlowDiagnostics('app.lifecycle').event(state.name);
    if (state == AppLifecycleState.resumed &&
        Get.isRegistered<NotificationService>()) {
      NotificationService.to.handleAppResumed();
    }
    if ((state == AppLifecycleState.inactive ||
            state == AppLifecycleState.paused ||
            state == AppLifecycleState.detached) &&
        Get.isRegistered<AIChatbotController>()) {
      Get.find<AIChatbotController>().stopVoiceInput();
    }
  }

  @override
  Widget build(BuildContext context) {
    return GetMaterialApp(
      navigatorObservers: [DiagnosticNavigationObserver()],
      builder: (context, child) => AppMessageHost(
        child: DeviceOrientationGate(
          child: ValueListenableBuilder(
            valueListenable: FinanceOwnerGuard.instance.deletionRecoveryState,
            builder: (context, state, _) {
              final content = child ?? const SizedBox.shrink();
              if (!Get.isRegistered<UserProfileController>() ||
                  Get.isPrepared<UserProfileController>()) {
                return AccountDeletionRecoveryGate(
                    state: state, busy: false, onRetry: null, child: content);
              }
              final profile = UserProfileController.to;
              return Obx(() => AccountDeletionRecoveryGate(
                  state: state,
                  busy: profile.isDeletingAccount.value,
                  onRetry: profile.retryPendingDeletion,
                  child: content));
            },
          ),
        ),
      ),
      initialBinding: AppBinding(),
      initialRoute: '/',
      title: 'GoalX Savings Manager',
      theme: AppTheme.lightTheme(),
      darkTheme: AppTheme.darkTheme(),
      themeMode: StorageManager().getThemeMode(),
      debugShowCheckedModeBanner: false,
      // Use GetX routing
      getPages: [
        GetPage(
            name: '/',
            page: () => SplashScreen(destination: widget.startupRoute),
            binding: AppBinding()),
        GetPage(
            name: '/auth',
            transition: Transition.noTransition,
            transitionDuration: Duration.zero,
            page: () =>
                AuthScreen(destination: startupDestination(Get.arguments)),
            binding: AppBinding()),
        GetPage(
            name: '/home',
            page: () => const HomeScreen(),
            binding: AppBinding()),
        GetPage(
            name: '/sara',
            transition: kIsWeb ? Transition.noTransition : null,
            transitionDuration: kIsWeb ? Duration.zero : null,
            page: () => const AIChatbotScreen(autoFocusInput: true),
            binding: AppBinding()),
        GetPage(
            name: '/saathi',
            transition: kIsWeb ? Transition.noTransition : null,
            transitionDuration: kIsWeb ? Duration.zero : null,
            page: () => const AIChatbotScreen(autoFocusInput: true),
            binding: AppBinding()),
        GetPage(
            name: '/billing',
            page: () => const BillingScreen(),
            binding: AppBinding()),
      ],
    );
  }
}
