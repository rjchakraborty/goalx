import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:get/get.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:goal_x/services/firebase_app_check_service.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:sign_in_with_apple/sign_in_with_apple.dart';
import 'package:crypto/crypto.dart';
import '../firebase/firebase_service.dart';
import '../services/finance_owner_guard.dart';
import '../services/account_deletion_request.dart';
import '../services/account_deletion_service.dart';
import '../controllers/account_controller.dart';
import '../controllers/archived_controller.dart';
import '../controllers/goal_controller.dart';
import '../controllers/transaction_controller.dart';
import '../services/flow_diagnostics.dart';
import '../services/apple_token_diagnostics.dart';
import 'apple_credential.dart';
import '../firebase_options.dart';
import '../widgets/app_message_host.dart';

class AuthOperationInProgressException implements Exception {
  const AuthOperationInProgressException();

  @override
  String toString() =>
      'Another sign-in is already in progress. Please wait and try again.';
}

/// Serializes Firebase Auth mutations across every provider.
class AuthOperationLock {
  bool _isLocked = false;

  bool get isLocked => _isLocked;

  Future<T> run<T>(Future<T> Function() operation) async {
    if (_isLocked) {
      throw const AuthOperationInProgressException();
    }

    _isLocked = true;
    try {
      return await operation();
    } finally {
      _isLocked = false;
    }
  }
}

/// Controller to manage all Firebase-related logic and user state.
/// Handles authentication, initialization, and exposes user info for the app.
class FirebaseController extends GetxController {
  static FirebaseController get to => Get.find();

  static bool get supportsAppleSignIn =>
      kIsWeb ||
      defaultTargetPlatform == TargetPlatform.iOS ||
      defaultTargetPlatform == TargetPlatform.macOS;

  /// The current Firebase user (null if not signed in)
  final Rxn<User> firebaseUser = Rxn<User>();

  /// Whether Firebase is initialized
  final RxBool isInitialized = false.obs;

  /// One shared lock prevents overlapping provider/account mutations.
  final RxBool isAuthOperationInProgress = false.obs;
  final RxnString activeAuthOperation = RxnString();

  /// Loading states for different auth methods
  final RxBool isAnonymousSignInLoading = false.obs;
  final RxBool isGoogleSignInLoading = false.obs;
  final RxBool isAppleSignInLoading = false.obs;
  final RxBool isEmailSignInLoading = false.obs;

  final AuthOperationLock _authOperationLock = AuthOperationLock();
  Future<void>? _initializationFuture;
  StreamSubscription<User?>? _authStateSubscription;
  Completer<void>? _authSettled;

  /// Screens wait for the current provider and owner reconciliation together.
  Future<void> waitForAuthCompletion() async {
    await _authSettled?.future;
  }

  @override
  void onInit() {
    super.onInit();
    // Named web deep links can bypass SplashScreen. Start the same deduplicated
    // Auth bootstrap as soon as the permanent controller is registered.
    unawaited(initialize().catchError((Object error, StackTrace stackTrace) {
      debugPrint('Firebase Auth bootstrap failed: $error');
    }));
  }

  /// Initialize Firebase and establish exactly one auth-state subscription.
  Future<void> initialize() {
    if (isInitialized.value) return Future<void>.value();
    return _initializationFuture ??= _initializeOnce();
  }

  Future<void> _initializeOnce() async {
    try {
      await FirebaseService.initializeFirebase();
      final auth = FirebaseAuth.instance;
      if (!kIsWeb &&
          (defaultTargetPlatform == TargetPlatform.iOS ||
              defaultTargetPlatform == TargetPlatform.macOS ||
              defaultTargetPlatform == TargetPlatform.android)) {
        // Apple bootstraps the default app from its plist before Dart starts.
        // Reusing it bypasses Core's authDomain map; send the override with
        // every Auth platform request instead.
        auth.customAuthDomain = DefaultFirebaseOptions.authDomain;
        FlowDiagnostics('auth.configuration').event('custom_domain_configured');
      }
      if (_authStateSubscription == null) {
        final initialAuthState = Completer<User?>();
        _authStateSubscription = auth.authStateChanges().listen(
          (user) {
            // An Auth operation can change Firebase's current user before the
            // old local finance owner has been archived and removed. Publish
            // the new identity only after the owner transition settles.
            if (!FinanceOwnerGuard.instance.isTransitioning) {
              if (user == null ||
                  !FinanceOwnerGuard.instance.isActiveFor(user.uid)) {
                // An external Auth change has no matching local owner yet.
                // Hide stale projections while the guarded storage stays shut.
                _clearFinanceProjections();
                if (FinanceOwnerGuard.instance.hasStoredOwner) {
                  closeInvalidatedSessionRoutes();
                }
              }
              firebaseUser.value = user;
            }
            if (!initialAuthState.isCompleted) {
              initialAuthState.complete(user);
            }
          },
          onError: (Object error, StackTrace stackTrace) {
            if (!initialAuthState.isCompleted) {
              initialAuthState.completeError(error, stackTrace);
            }
          },
        );
        // FlutterFire web restores persisted Auth state asynchronously. Routing
        // from the synchronous currentUser value can leave the app thinking a
        // restored password user is still anonymous or signed out.
        await initialAuthState.future;
      } else {
        firebaseUser.value = auth.currentUser;
      }
      isInitialized.value = true;
    } catch (_) {
      _initializationFuture = null;
      rethrow;
    }
  }

  Future<T> _runAuthOperation<T>({
    required String name,
    RxBool? loadingState,
    required Future<T> Function() operation,
    Future<void> Function()? beforeArchive,
    Future<void> Function()? beforeCredentialChange,
    String? deletionOwnerUid,
    Future<T> Function()? resumeAcceptedDeletion,
  }) {
    return _authOperationLock.run(() async {
      final flow = FlowDiagnostics('auth.$name');
      final settled = Completer<void>();
      _authSettled = settled;
      isAuthOperationInProgress.value = true;
      activeAuthOperation.value = name;
      loadingState?.value = true;
      try {
        if (!isInitialized.value) {
          await initialize();
        }
        flow.event('firebase_ready');
        if (name == 'passwordReset') {
          return await operation();
        }
        final ownerGuard = FinanceOwnerGuard.instance;
        if (resumeAcceptedDeletion != null &&
            deletionOwnerUid != null &&
            (ownerGuard.deletionBlockedFor(deletionOwnerUid) ||
                ownerGuard.pendingDeletionRequest?.uid == deletionOwnerUid)) {
          flow.event('deletion_recovery_started');
          try {
            if (beforeCredentialChange != null) {
              await beforeCredentialChange();
              flow.event('credential_change_hook_completed');
            }
            final result = await resumeAcceptedDeletion();
            flow.event('deletion_recovery_completed');
            return result;
          } finally {
            _clearFinanceProjections();
            if (!ownerGuard.isTransitioning) _refreshReactiveUser();
          }
        }
        flow.event('owner_transition_started');
        await ownerGuard.beginTransition(
          beforeArchive: beforeArchive,
          allowSignedOutRecovery: name == 'emailSignIn' ||
              name == 'googleSignIn' ||
              name == 'appleSignIn',
        );
        flow.event('owner_archived');
        final previousUid = FirebaseAuth.instance.currentUser?.uid;
        try {
          // User-scoped remote listeners must stop while the old credential is
          // still valid. If this hook fails, the reconciliation below restores
          // the old owner and republishes Auth so listeners can be reattached.
          if (beforeCredentialChange != null) {
            await beforeCredentialChange();
            flow.event('credential_change_hook_completed');
          }
          final result = await operation();
          flow.event(result == null &&
                  (name == 'googleSignIn' || name == 'appleSignIn')
              ? 'provider_returned_without_credential'
              : 'provider_completed');
          return result;
        } finally {
          // A cancellation or failed Auth call still needs reconciliation:
          // the provider may have changed currentUser before throwing.
          final settledUid = FirebaseAuth.instance.currentUser?.uid;
          if (settledUid != previousUid ||
              ownerGuard.hasPendingAcceptedDeletion ||
              ownerGuard.hasPendingDeletionRequest) {
            _clearFinanceProjections();
          }
          await ownerGuard.reconcileAfterAuth(
            settledUid,
          );
          flow.event('owner_reconciled');
          _refreshReactiveUser();
        }
      } catch (error, stackTrace) {
        flow.event('failed', error: error, stackTrace: stackTrace);
        rethrow;
      } finally {
        loadingState?.value = false;
        activeAuthOperation.value = null;
        isAuthOperationInProgress.value = false;
        settled.complete();
        if (identical(_authSettled, settled)) _authSettled = null;
        flow.event('settled');
      }
    });
  }

  @override
  void onClose() {
    _authStateSubscription?.cancel();
    _authStateSubscription = null;
    super.onClose();
  }

  /// Returns true if a user is currently signed in
  bool get isLoggedIn => firebaseUser.value != null;

  /// Navigation follows the reconciled identity, not only a provider callback.
  bool get hasSettledSignedInUser {
    final user = firebaseUser.value;
    return isInitialized.value &&
        !isAuthOperationInProgress.value &&
        user != null &&
        !user.isAnonymous &&
        FinanceOwnerGuard.instance.isActiveFor(user.uid);
  }

  /// Returns true if the current user is anonymous
  bool get isAnonymous => firebaseUser.value?.isAnonymous ?? false;

  /// Get user display name
  String get userDisplayName {
    final user = firebaseUser.value;
    if (user == null) return 'Guest';
    if (user.isAnonymous) return 'Guest';
    return user.displayName ?? user.email ?? 'User';
  }

  /// Get user email
  String? get userEmail => firebaseUser.value?.email;

  /// Get user photo URL
  String? get userPhotoUrl => firebaseUser.value?.photoURL;

  /// Sign in anonymously with Firebase Auth
  Future<UserCredential?> signInAnonymously() {
    return _runAuthOperation(
      name: 'anonymousSignIn',
      loadingState: isAnonymousSignInLoading,
      operation: _signInAnonymously,
    );
  }

  Future<UserCredential?> _signInAnonymously() async {
    try {
      // Ensure Firebase is initialized before attempting authentication
      if (!isInitialized.value) {
        debugPrint('Firebase not initialized yet, waiting...');
        await initialize();
      }

      debugPrint('Attempting anonymous sign-in...');
      final credential = await FirebaseAuth.instance.signInAnonymously();
      debugPrint('Anonymous sign-in successful: ${credential.user?.uid}');
      return credential;
    } on FirebaseAuthException catch (e) {
      debugPrint('FirebaseAuthException: ${e.code} - ${e.message}');
      switch (e.code) {
        case 'operation-not-allowed':
          throw Exception(
              'Anonymous authentication is not enabled. Please enable it in the Firebase Console.');
        case 'network-request-failed':
          throw Exception(
              'Network error. Please check your internet connection.');
        default:
          throw Exception('Authentication failed: ${e.message}');
      }
    } catch (e) {
      debugPrint('Unexpected error during anonymous sign-in: $e');
      throw Exception('Failed to sign in: $e');
    }
  }

  /// Sign in with Google
  ///
  /// If the current user is anonymous, this will attempt to link the Google
  /// credential to the existing anonymous account first (preserving the UID and data).
  /// If linking fails (e.g., credential already used by another account), it will
  /// fall back to regular sign-in which creates/uses a different account.
  Future<UserCredential?> signInWithGoogle() {
    return _runAuthOperation(
      name: 'googleSignIn',
      loadingState: isGoogleSignInLoading,
      operation: _signInWithGoogle,
    );
  }

  Future<UserCredential?> _signInWithGoogle() async {
    try {
      // Ensure Firebase is initialized
      if (!isInitialized.value) {
        await initialize();
      }

      debugPrint('Attempting Google sign-in...');

      // Check if current user is anonymous BEFORE any auth changes
      final currentUser = FirebaseAuth.instance.currentUser;
      final wasAnonymous = currentUser?.isAnonymous ?? false;
      final provider = GoogleAuthProvider()..addScope('email');
      final userCredential = await _signInOrLinkWithProvider(
        provider: provider,
        currentUser: currentUser,
        wasAnonymous: wasAnonymous,
        providerName: 'Google',
      );

      // Force reactive update to ensure UI refreshes
      _refreshReactiveUser();

      return userCredential;
    } on FirebaseAuthException catch (e, stackTrace) {
      final cancelled = const {
        'popup-closed-by-user',
        'cancelled-popup-request',
        'web-context-cancelled',
        'user-cancelled',
      }.contains(e.code);
      FlowDiagnostics('auth.google.provider').event(
        cancelled ? 'cancelled' : 'failed',
        code: e.code,
        error: cancelled ? null : e,
        stackTrace: cancelled ? null : stackTrace,
      );
      debugPrint('FirebaseAuthException during Google sign-in: ${e.code}');
      switch (e.code) {
        case 'account-exists-with-different-credential':
          throw Exception(
              'An account already exists with a different sign-in method.');
        case 'invalid-credential':
          throw Exception('Invalid credentials. Please try again.');
        case 'operation-not-allowed':
          throw Exception(
              'Google sign-in is not enabled. Please contact support.');
        case 'user-disabled':
          throw Exception(
              'This account has been disabled. Please contact support.');
        case 'user-not-found':
          throw Exception('No user found for this account.');
        case 'wrong-password':
          throw Exception('Wrong password provided.');
        case 'network-request-failed':
          throw Exception(
              'Network error. Please check your internet connection.');
        case 'popup-closed-by-user':
        case 'cancelled-popup-request':
        case 'web-context-cancelled':
        case 'user-cancelled':
          return null;
        default:
          throw Exception(
              'Google sign-in could not finish. Please try again or continue with email.');
      }
    } catch (e) {
      debugPrint('Unexpected error during Google sign-in: $e');
      throw Exception(
          'Google sign-in could not finish. Please try again or continue with email.');
    }
  }

  /// Sign in with Apple (iOS/macOS only)
  ///
  /// If the current user is anonymous, this will attempt to link the Apple
  /// credential to the existing anonymous account first (preserving the UID and data).
  /// If linking fails (e.g., credential already used by another account), it will
  /// fall back to regular sign-in which creates/uses a different account.
  Future<UserCredential?> signInWithApple() {
    return _runAuthOperation(
      name: 'appleSignIn',
      loadingState: isAppleSignInLoading,
      operation: _signInWithApple,
    );
  }

  Future<UserCredential?> _signInWithApple() async {
    final flow = FlowDiagnostics('auth.apple.provider');
    try {
      // Check if Apple Sign In is available
      if (!supportsAppleSignIn) {
        throw Exception('Apple Sign In is not available on this platform.');
      }

      // Ensure Firebase is initialized
      if (!isInitialized.value) {
        await initialize();
      }

      debugPrint('Attempting Apple sign-in...');

      // Check if current user is anonymous BEFORE any auth changes
      final currentUser = FirebaseAuth.instance.currentUser;
      final wasAnonymous = currentUser?.isAnonymous ?? false;
      final oldUid = currentUser?.uid;

      if (kIsWeb) {
        final provider = AppleAuthProvider()
          ..addScope('email')
          ..addScope('name');
        final userCredential = await _signInOrLinkWithProvider(
          provider: provider,
          currentUser: currentUser,
          wasAnonymous: wasAnonymous,
          providerName: 'Apple',
        );
        _refreshReactiveUser();
        return userCredential;
      }

      // Check if Apple Sign In is available
      final bool isAvailable = await SignInWithApple.isAvailable();
      if (!isAvailable) {
        throw Exception('Apple Sign In is not available on this device.');
      }
      flow.event('native_available');

      // Generate a random nonce
      final rawNonce = _generateNonce();
      final nonce = _sha256ofString(rawNonce);

      // Request credential from Apple
      final appleCredential = await SignInWithApple.getAppleIDCredential(
        scopes: [
          AppleIDAuthorizationScopes.email,
          AppleIDAuthorizationScopes.fullName,
        ],
        nonce: nonce,
      );
      flow.event('apple_credential_received');

      if (appleCredential.identityToken == null ||
          appleCredential.identityToken!.isEmpty) {
        throw const FormatException('Apple did not return an identity token.');
      }
      flow.event('token_checked',
          checks: appleTokenChecks(
            token: appleCredential.identityToken!,
            expectedAudience:
                FirebaseAuth.instance.app.options.iosBundleId ?? '',
            expectedNonce: nonce,
            hasAuthorizationCode: appleCredential.authorizationCode.isNotEmpty,
          ));

      // Create an `OAuthCredential` from the credential returned by Apple
      final oauthCredential =
          appleFirebaseCredential(appleCredential, rawNonce);

      UserCredential userCredential;
      flow.event('firebase_exchange_started');

      // If currently anonymous, try to link first (preserves UID and data)
      if (wasAnonymous && currentUser != null) {
        try {
          debugPrint(
              'Attempting to link Apple credential to anonymous account (UID: $oldUid)...');
          userCredential =
              await currentUser.linkWithCredential(oauthCredential);
          debugPrint(
              'Successfully linked Apple credential to anonymous account. UID preserved: ${userCredential.user?.uid}');
        } on FirebaseAuthException catch (linkError) {
          debugPrint(
              'Failed to link credential: ${linkError.code} - ${linkError.message}');

          // If credential is already in use by another account, sign in normally
          if (linkError.code == 'credential-already-in-use' ||
              linkError.code == 'email-already-in-use' ||
              linkError.code == 'provider-already-linked') {
            debugPrint(
                'Credential already in use, falling back to regular sign-in...');
            userCredential = await FirebaseAuth.instance
                .signInWithCredential(oauthCredential);
            debugPrint(
                'Signed in with existing Apple account. New UID: ${userCredential.user?.uid}');

            // Note: Data from anonymous account (oldUid) is now orphaned.
            // Consider implementing data migration here if needed.
          } else {
            rethrow;
          }
        }
      } else {
        // Not anonymous, just sign in normally
        userCredential =
            await FirebaseAuth.instance.signInWithCredential(oauthCredential);
        debugPrint('Apple sign-in successful: ${userCredential.user?.uid}');
      }

      // Update display name if available
      flow.event('firebase_exchange_completed');
      if (userCredential.user != null && appleCredential.givenName != null) {
        final displayName =
            '${appleCredential.givenName ?? ''} ${appleCredential.familyName ?? ''}'
                .trim();
        if (displayName.isNotEmpty) {
          await userCredential.user!.updateDisplayName(displayName);
          await userCredential.user!.reload();
        }
      }

      // Force reactive update to ensure UI refreshes
      _refreshReactiveUser();

      return userCredential;
    } on SignInWithAppleAuthorizationException catch (e, stack) {
      final cancelled = e.code == AuthorizationErrorCode.canceled;
      flow.event(cancelled ? 'cancelled' : 'native_authorization_failed',
          code: e.code.name, error: cancelled ? null : e, stackTrace: stack);
      switch (e.code) {
        case AuthorizationErrorCode.canceled:
          debugPrint('Apple sign-in was cancelled by user');
          return null;
        case AuthorizationErrorCode.failed:
          throw Exception('Apple sign-in failed. Please try again.');
        case AuthorizationErrorCode.invalidResponse:
          throw Exception('Invalid response from Apple. Please try again.');
        case AuthorizationErrorCode.notHandled:
          throw Exception('Apple sign-in not handled. Please try again.');
        case AuthorizationErrorCode.unknown:
          throw Exception('Unknown error occurred during Apple sign-in.');
        default:
          throw Exception('Apple sign-in failed: ${e.message}');
      }
    } on FirebaseAuthException catch (e, stack) {
      flow.event('firebase_exchange_failed', error: e, stackTrace: stack);
      switch (e.code) {
        case 'account-exists-with-different-credential':
          throw Exception(
              'An account already exists with a different sign-in method.');
        case 'invalid-credential':
          throw Exception('Invalid Apple credentials. Please try again.');
        case 'operation-not-allowed':
          throw Exception(
              'Apple sign-in is not enabled. Please contact support.');
        case 'user-disabled':
          throw Exception(
              'This account has been disabled. Please contact support.');
        case 'network-request-failed':
          throw Exception(
              'Network error. Please check your internet connection.');
        case 'popup-closed-by-user':
        case 'cancelled-popup-request':
        case 'web-context-cancelled':
        case 'user-cancelled':
          return null;
        default:
          throw Exception(
              'Apple sign-in could not finish. Please try again or continue with email.');
      }
    } catch (e, stack) {
      flow.event('unexpected_failure', error: e, stackTrace: stack);
      throw Exception(
          'Apple sign-in could not finish. Please try again or continue with email.');
    }
  }

  /// Generate a random nonce for Apple Sign In
  String _generateNonce([int length = 32]) {
    const charset =
        '0123456789ABCDEFGHIJKLMNOPQRSTUVXYZabcdefghijklmnopqrstuvwxyz-._';
    final random = Random.secure();
    return List.generate(length, (_) => charset[random.nextInt(charset.length)])
        .join();
  }

  /// Generate SHA256 hash of a string
  String _sha256ofString(String input) {
    final bytes = utf8.encode(input);
    final digest = sha256.convert(bytes);
    return digest.toString();
  }

  Future<UserCredential> _signInOrLinkWithProvider({
    required AuthProvider provider,
    required User? currentUser,
    required bool wasAnonymous,
    required String providerName,
  }) async {
    if (!wasAnonymous || currentUser == null) {
      return kIsWeb
          ? FirebaseAuth.instance.signInWithPopup(provider)
          : FirebaseAuth.instance.signInWithProvider(provider);
    }

    try {
      return kIsWeb
          ? await currentUser.linkWithPopup(provider)
          : await currentUser.linkWithProvider(provider);
    } on FirebaseAuthException catch (linkError) {
      if (linkError.code != 'credential-already-in-use' &&
          linkError.code != 'email-already-in-use' &&
          linkError.code != 'provider-already-linked') {
        rethrow;
      }

      debugPrint(
          '$providerName credential already exists; signing in to that account.');
      final credential = linkError.credential;
      if (credential != null) {
        return FirebaseAuth.instance.signInWithCredential(credential);
      }
      return kIsWeb
          ? FirebaseAuth.instance.signInWithPopup(provider)
          : FirebaseAuth.instance.signInWithProvider(provider);
    }
  }

  void _refreshReactiveUser() {
    if (FinanceOwnerGuard.instance.isTransitioning) return;
    final freshUser = FirebaseAuth.instance.currentUser;
    // Notify once, including an unchanged user after provider reconciliation.
    firebaseUser.trigger(freshUser);
  }

  /// Close retained view models and modal routes after external Auth loss.
  /// Normal sign-in/out transitions retain their existing navigation owner.
  void closeInvalidatedSessionRoutes() {
    if (Get.key.currentState == null) return;
    FocusManager.instance.primaryFocus?.unfocus();
    AppMessageController.instance.dismiss();
    Get.offAllNamed<void>('/auth');
  }

  void _clearFinanceProjections() {
    // A lazy factory is registered but has no projection to clear. Resolving
    // it here would run onInit while the finance owner fence is still closed.
    if (Get.isRegistered<AccountController>() &&
        !Get.isPrepared<AccountController>()) {
      AccountController.to.accounts.clear();
      AccountController.to.archivedAccounts.clear();
    }
    if (Get.isRegistered<TransactionController>() &&
        !Get.isPrepared<TransactionController>()) {
      TransactionController.to.transactions.clear();
    }
    if (Get.isRegistered<GoalController>() &&
        !Get.isPrepared<GoalController>()) {
      GoalController.to.goals.clear();
      GoalController.to.dashboardGoals.clear();
    }
    if (Get.isRegistered<ArchivedController>() &&
        !Get.isPrepared<ArchivedController>()) {
      ArchivedController.to.archivedGoals.clear();
    }
  }

  /// Sign in with email and password
  ///
  /// Sign-in never links credentials to an anonymous account. Linking belongs
  /// to the explicit sign-up flow; a sign-in attempt must authenticate an
  /// existing account and persist that account across browser restarts.
  Future<UserCredential?> signInWithEmailAndPassword({
    required String email,
    required String password,
  }) {
    return _runAuthOperation(
      name: 'emailSignIn',
      loadingState: isEmailSignInLoading,
      operation: () => _signInWithEmailAndPassword(
        email: email,
        password: password,
      ),
    );
  }

  Future<UserCredential?> _signInWithEmailAndPassword({
    required String email,
    required String password,
  }) async {
    try {
      // Ensure Firebase is initialized
      if (!isInitialized.value) {
        await initialize();
      }

      debugPrint('Attempting email sign-in...');

      final userCredential =
          await FirebaseAuth.instance.signInWithEmailAndPassword(
        email: email,
        password: password,
      );
      debugPrint('Email sign-in successful: ${userCredential.user?.uid}');

      _refreshReactiveUser();

      return userCredential;
    } on FirebaseAuthException catch (e) {
      debugPrint(
          'FirebaseAuthException during email sign-in: ${e.code} - ${e.message}');
      switch (e.code) {
        case 'user-not-found':
        case 'wrong-password':
        case 'invalid-credential':
          throw Exception('Incorrect email or password. Please try again.');
        case 'user-disabled':
          throw Exception(
              'This account has been disabled. Please contact support.');
        case 'too-many-requests':
          throw Exception(
              'Too many attempts. Please wait a few minutes and try again.');
        case 'network-request-failed':
          throw Exception(
              'No internet connection. Please check your network and try again.');
        default:
          throw Exception('Unable to sign in. Please try again.');
      }
    } catch (e) {
      debugPrint('Unexpected error during email sign-in: $e');
      // Check if it's already our custom exception
      if (e is Exception && e.toString().startsWith('Exception: ')) {
        rethrow;
      }
      throw Exception('Something went wrong. Please try again.');
    }
  }

  /// Create a new account with email and password
  Future<UserCredential?> createUserWithEmailAndPassword({
    required String email,
    required String password,
    String? displayName,
  }) {
    return _runAuthOperation(
      name: 'emailSignUp',
      loadingState: isEmailSignInLoading,
      operation: () => _createUserWithEmailAndPassword(
        email: email,
        password: password,
        displayName: displayName,
      ),
    );
  }

  Future<UserCredential?> _createUserWithEmailAndPassword({
    required String email,
    required String password,
    String? displayName,
  }) async {
    try {
      // Ensure Firebase is initialized
      if (!isInitialized.value) {
        await initialize();
      }

      debugPrint('Attempting to create an email account...');

      // Check if current user is anonymous BEFORE any auth changes
      final currentUser = FirebaseAuth.instance.currentUser;
      final wasAnonymous = currentUser?.isAnonymous ?? false;
      final oldUid = currentUser?.uid;

      UserCredential userCredential;

      // If currently anonymous, try to link first (preserves UID and data)
      if (wasAnonymous && currentUser != null) {
        try {
          debugPrint(
              'Attempting to link new email credential to anonymous account (UID: $oldUid)...');
          final credential =
              EmailAuthProvider.credential(email: email, password: password);
          userCredential = await currentUser.linkWithCredential(credential);
          debugPrint(
              'Successfully linked email credential. UID preserved: ${userCredential.user?.uid}');

          // Reload user to get updated isAnonymous status
          await userCredential.user?.reload();
        } on FirebaseAuthException catch (linkError) {
          debugPrint(
              'Failed to link credential: ${linkError.code} - ${linkError.message}');
          if (linkError.code == 'email-already-in-use') {
            throw Exception(
                'This email is already registered. Try signing in instead.');
          }
          rethrow;
        }
      } else {
        // Not anonymous, create new account
        userCredential =
            await FirebaseAuth.instance.createUserWithEmailAndPassword(
          email: email,
          password: password,
        );
        debugPrint('Account created: ${userCredential.user?.uid}');
      }

      // Update display name if provided
      if (displayName != null &&
          displayName.isNotEmpty &&
          userCredential.user != null) {
        await userCredential.user!.updateDisplayName(displayName);
        await userCredential.user!.reload();
      }

      // Always get fresh user reference and force reactive update
      // This is important when linking anonymous accounts as the UID stays the same
      // but isAnonymous changes - we need to trigger the reactive listeners
      _refreshReactiveUser();

      return userCredential;
    } on FirebaseAuthException catch (e) {
      debugPrint(
          'FirebaseAuthException during account creation: ${e.code} - ${e.message}');
      switch (e.code) {
        case 'email-already-in-use':
          throw Exception(
              'This email is already registered. Try signing in instead.');
        case 'invalid-email':
          throw Exception('Please enter a valid email address.');
        case 'weak-password':
          throw Exception(
              'Your password needs to be stronger. Use at least 8 characters with uppercase, lowercase, and numbers.');
        case 'operation-not-allowed':
          throw Exception(
              'Email sign-up is not available right now. Please try again later.');
        case 'network-request-failed':
          throw Exception(
              'No internet connection. Please check your network and try again.');
        default:
          throw Exception('Could not create account. Please try again.');
      }
    } catch (e) {
      debugPrint('Unexpected error during account creation: $e');
      // Check if it's already our custom exception
      if (e is Exception && e.toString().startsWith('Exception: ')) {
        rethrow;
      }
      throw Exception('Something went wrong. Please try again.');
    }
  }

  /// Send password reset email
  Future<void> sendPasswordResetEmail(String email) {
    return _runAuthOperation(
      name: 'passwordReset',
      loadingState: isEmailSignInLoading,
      operation: () => _sendPasswordResetEmail(email),
    );
  }

  Future<void> _sendPasswordResetEmail(String email) async {
    try {
      await FirebaseAuth.instance.sendPasswordResetEmail(email: email);
      debugPrint('Password reset request completed.');
    } on FirebaseAuthException catch (e) {
      debugPrint(
          'FirebaseAuthException during password reset: ${e.code} - ${e.message}');
      switch (e.code) {
        case 'user-not-found':
          // Give the same recovery response without disclosing account existence.
          return;
        case 'invalid-email':
          throw Exception('Please enter a valid email address.');
        case 'too-many-requests':
          throw Exception(
              'Too many attempts. Please wait a few minutes and try again.');
        default:
          throw Exception('Could not send reset email. Please try again.');
      }
    } catch (e) {
      debugPrint('Unexpected error during password reset: $e');
      if (e is Exception && e.toString().startsWith('Exception: ')) {
        rethrow;
      }
      throw Exception('Something went wrong. Please try again.');
    }
  }

  /// Sign out the current user
  Future<void> signOut({
    Future<void> Function()? beforeArchive,
    Future<void> Function()? beforeCredentialChange,
  }) {
    return _runAuthOperation(
      name: 'signOut',
      beforeArchive: beforeArchive,
      beforeCredentialChange: beforeCredentialChange,
      operation: _signOut,
    );
  }

  Future<void> _signOut() async {
    try {
      await FirebaseAuth.instance.signOut();

      debugPrint('User signed out successfully');
    } catch (e) {
      debugPrint('Error during sign out: $e');
      throw Exception('Could not sign out. Please try again.');
    }
  }

  /// Delete the current user account
  Future<void> deleteAccount({
    required String expectedUid,
    Future<void> Function()? beforeCredentialChange,
  }) {
    final guard = FinanceOwnerGuard.instance;
    if (!AccountDeletionService.enabled &&
        !guard.hasPendingDeletionRequest &&
        !guard.deletionBlockedFor(expectedUid)) {
      throw const AccountDeletionUnavailable();
    }
    return _runAuthOperation(
      name: 'deleteAccount',
      deletionOwnerUid: expectedUid,
      beforeCredentialChange: beforeCredentialChange,
      resumeAcceptedDeletion: () async {
        if (guard.hasPendingDeletionRequest) {
          await guard.resumeDeletionRequest(
              resolveDeletionRequest: AccountDeletionService.instance.recover,
              signOutAcceptedOwner: _signOutAcceptedOwner);
        } else {
          await guard.resumeAcceptedDeletionCleanup(
              signOutAcceptedOwner: _signOutAcceptedOwner);
        }
      },
      operation: () => _deleteAccount(expectedUid),
    );
  }

  Future<void> _signOutAcceptedOwner(String expectedUid) async {
    if (FirebaseAuth.instance.currentUser?.uid == expectedUid) {
      await FirebaseAuth.instance.signOut();
    }
  }

  Future<void> _deleteAccount(String expectedUid) async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) throw StateError('Sign in before deleting your account.');
    if (user.uid != expectedUid) {
      throw StateError('Your account changed. Review the deletion again.');
    }
    if (!FirebaseAppCheckService.isActivated) {
      throw StateError(FirebaseAppCheckService.unavailableMessage);
    }
    if (user.providerData
        .any((provider) => provider.providerId == 'apple.com')) {
      if (kIsWeb) {
        throw StateError(
            'Use GoalX on iOS to revoke Apple access before deletion, '
            'or request account and data deletion at goalx.web.app/delete-account.');
      }
      final rawNonce = _generateNonce();
      final apple = await SignInWithApple.getAppleIDCredential(
        scopes: const [],
        nonce: _sha256ofString(rawNonce),
      );
      if (apple.identityToken == null) {
        throw StateError('Apple did not confirm your identity. Try again.');
      }
      await user.reauthenticateWithCredential(
          appleFirebaseCredential(apple, rawNonce));
      await FirebaseAuth.instance
          .revokeTokenWithAuthorizationCode(apple.authorizationCode);
    }
    final guard = FinanceOwnerGuard.instance;
    // No request may leave the device until its recovery proof is durable.
    final request = await guard.prepareDeletionRequest(user.uid);
    try {
      final resolution = await AccountDeletionService.instance.submit(request);
      await _finishDeletionResolution(request, resolution);
    } catch (error) {
      if (guard.hasPendingDeletionRequest &&
          !guard.hasPendingAcceptedDeletion) {
        final resolution =
            await AccountDeletionService.instance.recover(request);
        if (resolution == AccountDeletionResolution.cancelled &&
            error is FirebaseFunctionsException &&
            error.code == 'failed-precondition' &&
            error.details is Map &&
            error.details['reason'] == 'recent-login-required') {
          // Reopen only after cancellation, then preserve the sign-in guidance.
          await guard.cancelDeletionRequest(request);
          rethrow;
        }
        await _finishDeletionResolution(request, resolution);
        return;
      }
      rethrow;
    }
  }

  Future<void> _finishDeletionResolution(AccountDeletionRequest request,
      AccountDeletionResolution resolution) async {
    final guard = FinanceOwnerGuard.instance;
    if (resolution == AccountDeletionResolution.cancelled) {
      await guard.cancelDeletionRequest(request);
      throw const AccountDeletionCancelled();
    }
    if (resolution != AccountDeletionResolution.accepted) {
      throw const AccountDeletionUncertain();
    }
    await guard.markDeletionAccepted(request.uid);
    await _signOutAcceptedOwner(request.uid);
  }

  // TODO: Add methods for Firestore, Storage, Messaging, Crashlytics, etc.
}
