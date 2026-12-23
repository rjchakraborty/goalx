import 'dart:async';
import 'package:firebase_core/firebase_core.dart';

/// Retry decisions use canonical codes, never an exception's display message.
String? firestoreErrorCode(Object error) {
  if (error is FirebaseException) {
    return error.code.replaceFirst(RegExp(r'^firestore/'), '');
  }
  if (error is TimeoutException) return 'deadline-exceeded';
  return null;
}
