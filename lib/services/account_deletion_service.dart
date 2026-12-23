import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'account_deletion_request.dart';

class AccountDeletionService {
  AccountDeletionService._();
  static final instance = AccountDeletionService._();
  static const enabled =
      bool.fromEnvironment('GOALX_DELETION_RECOVERY_ENABLED', defaultValue: true);

  static const _ownerSubcollections = <String>[
    'savings_goals',
    'accounts',
    'transactions',
    'goal_occurrences',
    'account_balance_events',
    'conversations',
    'profile',
    'settings',
    'finance_state',
    'saathi_content_reports',
  ];

  static const _generationSubcollections = <String>[
    'savings_goals',
    'accounts',
    'transactions',
    'goal_occurrences',
    'account_balance_events',
  ];

  static AccountDeletionResolution parseStatus(Object? value) {
    if (value is! Map || value.length != 1 || !value.containsKey('state')) {
      throw const AccountDeletionUncertain();
    }
    return switch (value['state']) {
      'accepted' => AccountDeletionResolution.accepted,
      'cancelled' => AccountDeletionResolution.cancelled,
      'unconfirmed' => AccountDeletionResolution.unconfirmed,
      _ => throw const AccountDeletionUncertain(),
    };
  }

  static AccountDeletionResolution parseSubmission(Object? value) {
    if (value is Map && value.length == 2) {
      if (value['accepted'] == true &&
          value['completionTargetHours'] is int &&
          value['completionTargetHours'] == 24) {
        return AccountDeletionResolution.accepted;
      }
      if (value['accepted'] == false && value['state'] == 'cancelled') {
        return AccountDeletionResolution.cancelled;
      }
    }
    throw const AccountDeletionUncertain();
  }

  Future<AccountDeletionResolution> submit(
      AccountDeletionRequest request) async {
    if (!enabled) throw const AccountDeletionUnavailable();
    final user = FirebaseAuth.instance.currentUser;
    if (user == null || user.uid != request.uid) {
      throw const AccountDeletionUncertain();
    }

    await _purgeOwnerFirestore(user.uid);
    await _purgeOwnerStorage(user.uid);

    try {
      await user.delete();
    } on FirebaseAuthException catch (e) {
      if (e.code == 'requires-recent-login') {
        throw StateError(
            'Please sign in again to confirm deleting your account.');
      }
      rethrow;
    }

    return AccountDeletionResolution.accepted;
  }

  Future<AccountDeletionResolution> recover(
      AccountDeletionRequest request) async {
    final currentUser = FirebaseAuth.instance.currentUser;
    if (currentUser == null || currentUser.uid != request.uid) {
      return AccountDeletionResolution.accepted;
    }
    try {
      await currentUser.reload();
      return AccountDeletionResolution.cancelled;
    } on FirebaseAuthException catch (e) {
      if (e.code == 'user-not-found' ||
          e.code == 'user-disabled' ||
          e.code == 'user-token-expired') {
        return AccountDeletionResolution.accepted;
      }
      throw const AccountDeletionUncertain();
    } catch (_) {
      throw const AccountDeletionUncertain();
    }
  }

  Future<void> _purgeOwnerFirestore(String uid) async {
    try {
      final firestore = FirebaseFirestore.instance;
      final userRef = firestore.collection('users').doc(uid);

      try {
        final genSnap = await userRef.collection('finance_generations').get();
        for (final genDoc in genSnap.docs) {
          for (final sub in _generationSubcollections) {
            await _deleteCollection(
                firestore, genDoc.reference.collection(sub));
          }
          try {
            await genDoc.reference.delete();
          } catch (_) {}
        }
      } catch (_) {}

      for (final sub in _ownerSubcollections) {
        await _deleteCollection(firestore, userRef.collection(sub));
      }

      try {
        await userRef.delete();
      } catch (_) {}
    } catch (_) {}
  }

  Future<void> _deleteCollection(
    FirebaseFirestore firestore,
    CollectionReference<Map<String, dynamic>> collection,
  ) async {
    try {
      while (true) {
        final snapshot = await collection.limit(400).get();
        if (snapshot.docs.isEmpty) break;
        final batch = firestore.batch();
        for (final doc in snapshot.docs) {
          batch.delete(doc.reference);
        }
        await batch.commit();
        if (snapshot.docs.length < 400) break;
      }
    } catch (_) {}
  }

  Future<void> _purgeOwnerStorage(String uid) async {
    try {
      await _deleteStoragePrefix(FirebaseStorage.instance.ref('users/$uid'));
    } catch (_) {}
  }

  Future<void> _deleteStoragePrefix(Reference ref) async {
    try {
      final listResult = await ref.listAll();
      for (final item in listResult.items) {
        try {
          await item.delete();
        } catch (_) {}
      }
      for (final prefix in listResult.prefixes) {
        await _deleteStoragePrefix(prefix);
      }
    } catch (_) {}
  }
}
