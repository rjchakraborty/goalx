import 'dart:math';
import 'package:uuid/uuid.dart';

enum AccountDeletionResolution { accepted, cancelled, unconfirmed }

class AccountDeletionUncertain implements Exception {
  const AccountDeletionUncertain();
  @override
  String toString() => 'Deletion needs verification. Your local records are '
      'locked until GoalX confirms the result. Retry to verify the same request.';
}

class AccountDeletionCancelled implements Exception {
  const AccountDeletionCancelled();
  @override
  String toString() =>
      'Deletion was not accepted. Your local records were kept.';
}

class AccountDeletionUnavailable implements Exception {
  const AccountDeletionUnavailable();
  @override
  String toString() => 'Account deletion is temporarily unavailable. '
      'Your records were kept. Request deletion at goalx.web.app/delete-account.';
}

/// This proof authorizes only a bounded status lookup. Never log or export it.
class AccountDeletionRequest {
  const AccountDeletionRequest._(
      this.uid, this.requestId, this.recoverySecret, this.sourceSnapshotId);
  final String uid;
  final String requestId;
  final String recoverySecret;
  final String sourceSnapshotId;

  factory AccountDeletionRequest.create(String uid, String snapshotId) {
    final random = Random.secure();
    return AccountDeletionRequest.fromMap({
      'version': 1,
      'uid': uid,
      'requestId': const Uuid().v4(),
      'recoverySecret': List.generate(32, (_) => random.nextInt(256))
          .map((v) => v.toRadixString(16).padLeft(2, '0'))
          .join(),
      'sourceSnapshotId': snapshotId,
    });
  }

  factory AccountDeletionRequest.fromMap(Map<dynamic, dynamic> value) {
    final uid = value['uid'];
    final id = value['requestId'];
    final secret = value['recoverySecret'];
    final snapshot = value['sourceSnapshotId'];
    if (value.length != 5 ||
        value['version'] is! int ||
        value['version'] != 1 ||
        uid is! String ||
        uid.isEmpty ||
        uid.length > 128 ||
        RegExp(r'[/\x00-\x1f]').hasMatch(uid) ||
        id is! String ||
        !RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$')
            .hasMatch(id) ||
        secret is! String ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(secret) ||
        snapshot is! String ||
        !RegExp(r'^[0-9a-f]{32}$').hasMatch(snapshot)) {
      throw const AccountDeletionUncertain();
    }
    return AccountDeletionRequest._(uid, id, secret, snapshot);
  }

  Map<String, dynamic> toMap() => {
        'version': 1,
        'uid': uid,
        'requestId': requestId,
        'recoverySecret': recoverySecret,
        'sourceSnapshotId': sourceSnapshotId
      };

  Map<String, dynamic> parameters() => {
        'expectedUid': uid,
        'requestId': requestId,
        'recoverySecret': recoverySecret
      };

  bool matches(AccountDeletionRequest other) =>
      uid == other.uid &&
      requestId == other.requestId &&
      recoverySecret == other.recoverySecret &&
      sourceSnapshotId == other.sourceSnapshotId;

  @override
  String toString() => 'AccountDeletionRequest(version: 1)';
}
