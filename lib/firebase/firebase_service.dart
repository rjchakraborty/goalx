import 'package:firebase_core/firebase_core.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import '../firebase_options.dart';

/// Service to handle core Firebase initialization and configuration.
class FirebaseService {
  static Future<void>? _initializationFuture;

  /// Initializes Firebase with platform-specific options.
  ///
  /// Every caller shares the same in-flight initialization. A failed attempt is
  /// cleared so the splash retry action can make one fresh attempt.
  static Future<void> initializeFirebase() {
    return _initializationFuture ??= _initializeFirebaseOnce();
  }

  static Future<void> _initializeFirebaseOnce() async {
    try {
      await Firebase.initializeApp(
        options: DefaultFirebaseOptions.currentPlatform,
      );
      // Apple web browsers can leave Firestore listen responses buffered.
      // Close each response after its data so empty server reads can settle.
      if (kIsWeb &&
          (defaultTargetPlatform == TargetPlatform.iOS ||
              defaultTargetPlatform == TargetPlatform.macOS)) {
        FirebaseFirestore.instance.settings = const Settings(
          webExperimentalForceLongPolling: true,
          webExperimentalAutoDetectLongPolling: false,
        );
      }
    } on FirebaseException catch (error) {
      // A hot restart can preserve a native default app while resetting Dart
      // statics. Reuse that app; avoid querying the app list before
      // initialization because Safari can expose a null web interop namespace.
      if (error.code == 'duplicate-app') return;
      _initializationFuture = null;
      rethrow;
    } catch (_) {
      _initializationFuture = null;
      rethrow;
    }
  }

  // Future: Add helpers for app-wide Firebase config, error handling, etc.
}
