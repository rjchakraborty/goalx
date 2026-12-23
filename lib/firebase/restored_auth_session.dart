import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';

/// Validate a cached identity before local finance startup. An unavailable
/// network preserves offline access; only explicit invalidation signs out.
Future<User?> resolveRestoredAuthSession(
  FirebaseAuth auth, {
  Duration verificationTimeout = const Duration(seconds: 3),
}) async {
  final restored = await auth.authStateChanges().first;
  if (restored == null) return auth.currentUser;
  var initialTokenEvent = true;
  var sessionChanged = false;
  final trackingFailure = Completer<void>();
  final updates = auth.idTokenChanges().listen(
    (_) {
      if (initialTokenEvent) {
        initialTokenEvent = false;
      } else {
        sessionChanged = true;
      }
    },
    onError: (Object error, StackTrace stack) {
      if (!trackingFailure.isCompleted) {
        trackingFailure.completeError(error, stack);
      }
    },
  );

  Future<void> verify() async {
    try {
      await restored.reload();
    } on FirebaseAuthException catch (error) {
      if (error.code == 'user-not-found' || error.code == 'user-disabled') {
        // Some SDKs invalidate automatically. A late result must never sign
        // out a replacement account, including after the offline timeout.
        if (!sessionChanged && auth.currentUser?.uid == restored.uid) {
          await auth.signOut();
        }
      } else if ((error.code == 'user-token-expired' ||
              error.code == 'invalid-user-token') &&
          auth.currentUser == null) {
        // The SDK already cleared this invalid session. Continue to Auth
        // without another sign-out; a still-present session remains an error.
        return;
      } else if (error.code != 'network-request-failed') {
        rethrow;
      }
    } finally {
      await updates.cancel();
    }
  }

  // Keep the original future observed: a late authoritative invalidation still
  // runs the guarded sign-out above, while late transport errors are consumed.
  await Future.any([verify(), trackingFailure.future])
      .timeout(verificationTimeout, onTimeout: () {});
  return auth.currentUser;
}
