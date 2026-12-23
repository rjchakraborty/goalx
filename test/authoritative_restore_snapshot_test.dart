import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/services/sync_outbox_contract.dart';

void main() {
  Map<String, List<Map<String, dynamic>>> snapshot() => {
        for (final collection in SyncOutboxContract.restoreCollections)
          collection: <Map<String, dynamic>>[],
      };

  Map<String, dynamic> marker() {
    final data = snapshot();
    data['accounts']!.add({
      'uuid': 'account',
      'currentBalance': 2500.25,
      'details': {'retained': true},
    });
    return SyncOutboxContract.authoritativeRestoreMarker(
        userId: 'owner', snapshot: data);
  }

  test('capture and read detach nested payloads from their callers', () {
    final data = snapshot();
    final account = <String, dynamic>{
      'uuid': 'account',
      'currentBalance': 25.50,
      'details': {'retained': true}
    };
    data['accounts']!.add(account);
    final captured = SyncOutboxContract.authoritativeRestoreMarker(
        userId: 'owner', snapshot: data);
    account['currentBalance'] = 99;
    (account['details'] as Map)['retained'] = false;
    final read =
        SyncOutboxContract.authoritativeRestoreSnapshot(captured, 'owner');
    expect(read['accounts']!.single['currentBalance'], 25.50);
    expect(read['accounts']!.single['details'], {'retained': true});
    read['accounts']!.single['currentBalance'] = 1000;
    expect(
        SyncOutboxContract.authoritativeRestoreSnapshot(
                captured, 'owner')['accounts']!
            .single['currentBalance'],
        25.50);
  });

  test('reject changed balance without changing snapshot identity', () {
    final captured = marker();
    ((captured['snapshot'] as Map)['accounts'] as List)
        .single['currentBalance'] = 0;
    expect(
        () =>
            SyncOutboxContract.authoritativeRestoreSnapshot(captured, 'owner'),
        throwsStateError);
  });

  test('a different owner cannot use a valid captured restore', () {
    expect(
        () =>
            SyncOutboxContract.authoritativeRestoreSnapshot(marker(), 'other'),
        throwsStateError);
  });

  test('legacy marker cannot silently capture new live records on retry', () {
    final legacy =
        SyncOutboxContract.authoritativeRestoreMarker(userId: 'owner');
    expect(SyncOutboxContract.isAuthoritativeRestoreMarker(legacy), isTrue);
    expect(
        () => SyncOutboxContract.authoritativeRestoreSnapshot(legacy, 'owner'),
        throwsStateError);
  });

  test('same payload has stable digest across map insertion order', () {
    final first = snapshot();
    first['accounts']!.add({'uuid': 'account', 'currentBalance': 10});
    final second = <String, List<Map<String, dynamic>>>{
      for (final key in first.keys.toList().reversed) key: first[key]!,
    };
    second['accounts'] = [
      {'currentBalance': 10, 'uuid': 'account'}
    ];
    final a = SyncOutboxContract.authoritativeRestoreMarker(
        userId: 'owner', snapshot: first);
    final b = SyncOutboxContract.authoritativeRestoreMarker(
        userId: 'owner', snapshot: second);
    expect(a['snapshotHash'], b['snapshotHash']);
    expect(a['restoreId'], isNot(b['restoreId']),
        reason:
            'Separate confirmations must retain separate restore identities.');
  });

  test('reject incomplete collections and duplicate record identities', () {
    final incomplete = snapshot()..remove('transactions');
    expect(
        () => SyncOutboxContract.authoritativeRestoreMarker(
            userId: 'owner', snapshot: incomplete),
        throwsStateError);
    final duplicate = snapshot();
    duplicate['accounts']!.addAll([
      {'uuid': 'same'},
      {'uuid': 'same'}
    ]);
    expect(
        () => SyncOutboxContract.authoritativeRestoreMarker(
            userId: 'owner', snapshot: duplicate),
        throwsStateError);
  });

  test('reject unknown snapshot versions and absent stable identity', () {
    final wrongVersion = marker()..['snapshotVersion'] = 2;
    final missingId = marker()..remove('restoreId');
    for (final captured in [wrongVersion, missingId]) {
      expect(
          () => SyncOutboxContract.authoritativeRestoreSnapshot(
              captured, 'owner'),
          throwsStateError);
    }
  });

  test('acknowledgement cannot consume a later confirmation or ordinary edit',
      () {
    final original = marker();
    final later = marker();
    expect(SyncOutboxContract.sameAuthoritativeRestore(original, original),
        isTrue);
    expect(
        SyncOutboxContract.sameAuthoritativeRestore(original, later), isFalse);
    expect(
        SyncOutboxContract.sameAuthoritativeRestore(
            original, {'entity': 'account', 'uuid': 'account'}),
        isFalse);
    final changed = Map<String, dynamic>.from(original)
      ..['snapshotHash'] = 'changed';
    expect(SyncOutboxContract.sameAuthoritativeRestore(original, changed),
        isFalse);
  });
}
