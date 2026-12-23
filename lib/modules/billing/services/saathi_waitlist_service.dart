import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

class SaathiWaitlistException implements Exception {
  const SaathiWaitlistException(this.message);

  final String message;

  @override
  String toString() => message;
}

class SaathiWaitlistEntry {
  const SaathiWaitlistEntry({
    required this.email,
    required this.active,
    required this.emailConsent,
    required this.source,
    required this.createdAt,
    required this.updatedAt,
  });

  final String email;
  final bool active;
  final bool emailConsent;
  final String source;
  final DateTime createdAt;
  final DateTime updatedAt;

  factory SaathiWaitlistEntry.fromDocument(
    DocumentSnapshot<Map<String, dynamic>> document,
  ) {
    final data = document.data();
    final email = data?['email'];
    final active = data?['active'];
    final emailConsent = data?['emailConsent'];
    final source = data?['source'];
    final createdAt = data?['createdAt'];
    final updatedAt = data?['updatedAt'];
    if (data == null ||
        email is! String ||
        !isValidSaathiWaitlistEmail(email) ||
        active is! bool ||
        emailConsent is! bool ||
        emailConsent != active ||
        source is! String ||
        !const {'ai_usage', 'allowance_exhausted'}.contains(source) ||
        data['schemaVersion'] != 1 ||
        createdAt is! Timestamp ||
        updatedAt is! Timestamp) {
      throw const FormatException('Invalid Sara waitlist record.');
    }
    return SaathiWaitlistEntry(
      email: email,
      active: active,
      emailConsent: emailConsent,
      source: source,
      createdAt: createdAt.toDate(),
      updatedAt: updatedAt.toDate(),
    );
  }
}

bool isValidSaathiWaitlistEmail(String value) {
  final email = value.trim();
  return email.length >= 3 &&
      email.length <= 254 &&
      RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(email);
}

class SaathiWaitlistService {
  SaathiWaitlistService({
    FirebaseFirestore? firestore,
    FirebaseAuth? auth,
  })  : _firestore = firestore ?? FirebaseFirestore.instance,
        _auth = auth ?? FirebaseAuth.instance;

  final FirebaseFirestore _firestore;
  final FirebaseAuth _auth;

  String? get accountEmail => _auth.currentUser?.email;

  Future<SaathiWaitlistEntry?> load() async {
    final user = _requireEligibleUser();
    final snapshot =
        await _reference(user.uid).get(const GetOptions(source: Source.server));
    return snapshot.exists ? SaathiWaitlistEntry.fromDocument(snapshot) : null;
  }

  Future<SaathiWaitlistEntry> join({
    required String email,
    required String source,
  }) async {
    final user = _requireEligibleUser();
    final cleanEmail = email.trim();
    if (!isValidSaathiWaitlistEmail(cleanEmail)) {
      throw const SaathiWaitlistException('Enter a valid email address.');
    }
    if (!const {'ai_usage', 'allowance_exhausted'}.contains(source)) {
      throw const SaathiWaitlistException('Invalid waitlist entry point.');
    }
    final reference = _reference(user.uid);
    await _firestore.runTransaction((transaction) async {
      final existing = await transaction.get(reference);
      final existingCreatedAt = existing.data()?['createdAt'];
      transaction.set(reference, <String, dynamic>{
        'userId': user.uid,
        'email': cleanEmail,
        'active': true,
        'emailConsent': true,
        'source': source,
        'schemaVersion': 1,
        'createdAt': existingCreatedAt is Timestamp
            ? existingCreatedAt
            : FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      });
    });
    return (await load())!;
  }

  Future<SaathiWaitlistEntry> leave() async {
    final user = _requireEligibleUser();
    final reference = _reference(user.uid);
    await _firestore.runTransaction((transaction) async {
      final existing = await transaction.get(reference);
      if (!existing.exists) {
        throw const SaathiWaitlistException(
          'No waitlist membership was found.',
        );
      }
      final data = existing.data()!;
      transaction.set(reference, <String, dynamic>{
        'userId': user.uid,
        'email': data['email'],
        'active': false,
        'emailConsent': false,
        'source': data['source'],
        'schemaVersion': 1,
        'createdAt': data['createdAt'],
        'updatedAt': FieldValue.serverTimestamp(),
      });
    });
    return (await load())!;
  }

  User _requireEligibleUser() {
    final user = _auth.currentUser;
    if (user == null || user.isAnonymous) {
      throw const SaathiWaitlistException(
        'Sign in with email, Google, or Apple to join the waitlist.',
      );
    }
    return user;
  }

  DocumentReference<Map<String, dynamic>> _reference(String userId) {
    return _firestore
        .collection('users')
        .doc(userId)
        .collection('saathi_subscription_interest')
        .doc('current');
  }
}
