import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:goal_x/services/sync_conflict_resolver.dart';
import 'package:goal_x/services/sync_outbox_contract.dart';

void main() {
  final deleted = <String, dynamic>{
    'uuid': 'goal-1',
    'title': 'Travel',
    'targetAmount': 50000,
    'archived': false,
    'completed': false,
    'deletedAt': '2026-10-12T10:00:00.123456Z',
    'updated_at': '2026-10-12T10:00:00.123789Z',
  };
  final restored = {
    ...deleted,
    'deletedAt': null,
    'updated_at': '2026-10-12T10:00:01.456789Z'
  };
  bool upload(Map<String, dynamic>? remote) =>
      SyncConflictResolver.shouldUploadGoalUndo(
          deleted: deleted,
          restored: restored,
          remote: remote,
          updatedAtField: 'updated_at');
  Map<String, dynamic> receipt() => {
        'entity': SyncOutboxContract.goalUndoEntity,
        'uuid': 'goal-1',
        'userId': 'owner-1',
        'documents': [
          {
            'collection': 'savings_goals',
            'uuid': 'goal-1',
            'deleted': deleted,
            'restored': restored
          }
        ],
      };

  test(
      'explicit receipt restores exact tombstone but ordinary newer copy cannot',
      () {
    expect(upload(deleted), isTrue);
    expect(
        SyncConflictResolver.shouldUpload(
            local: restored, remote: deleted, updatedAtField: 'updated_at'),
        isFalse);
  });
  test('different deletion or business fields reject even with same UUID', () {
    expect(
        () => upload({...deleted, 'deletedAt': '2026-10-12T10:00:00.123457Z'}),
        throwsStateError);
    expect(() => upload({...deleted, 'title': 'Changed elsewhere'}),
        throwsStateError);
    expect(() => upload({...deleted, 'updated_at': '2026-10-12T11:00:00Z'}),
        throwsStateError);
  });
  test(
      'retry acknowledges only exact restoration and rejects newer remote edits',
      () {
    expect(upload(restored), isFalse);
    expect(
        () => upload({
              ...restored,
              'title': 'New edit',
              'updated_at': '2026-10-12T11:00:00Z'
            }),
        throwsStateError);
  });
  test('Undo before deletion upload handles absent or older active cloud', () {
    expect(upload(null), isTrue);
    expect(
        upload({
          ...deleted,
          'deletedAt': null,
          'updated_at': '2026-10-12T09:00:00Z'
        }),
        isTrue);
  });
  test('intervening active edit cannot be overwritten by later Undo', () {
    expect(
        () => upload({
              ...deleted,
              'deletedAt': null,
              'updated_at': '2026-10-12T10:00:00.500000Z'
            }),
        throwsStateError);
    expect(
        () => upload({
              ...deleted,
              'deletedAt': null,
              'title': 'Different',
              'updated_at': '2026-10-12T09:00:00Z'
            }),
        throwsStateError);
  });
  test(
      'local Hive precision tolerance never authorizes rounded cloud tombstone',
      () {
    final rounded = {
      ...deleted,
      'deletedAt': '2026-10-12T10:00:00.123Z',
      'updated_at': '2026-10-12T10:00:00.123Z'
    };
    expect(SyncOutboxContract.sameUndoDocument(rounded, deleted, local: true),
        isTrue);
    expect(() => upload(rounded), throwsStateError);
  });
  test('receipt rejects owner changes and unrelated entity injection', () {
    expect(() => SyncOutboxContract.validateGoalUndo(receipt(), 'owner-2'),
        throwsStateError);
    final invalid = receipt();
    (invalid['documents'] as List).add({
      'collection': 'accounts',
      'uuid': 'account-1',
      'deleted': {...deleted, 'uuid': 'account-1'},
      'restored': {...restored, 'uuid': 'account-1'}
    });
    expect(() => SyncOutboxContract.validateGoalUndo(invalid, 'owner-1'),
        throwsStateError);
  });
  test(
      'recurring child is restricted to its captured parent and ordered after it',
      () {
    final valid = receipt();
    (valid['documents'] as List).add({
      'collection': 'goal_occurrences',
      'uuid': 'cycle-1',
      'deleted': {...deleted, 'uuid': 'cycle-1', 'goalUuid': 'goal-1'},
      'restored': {...restored, 'uuid': 'cycle-1', 'goalUuid': 'goal-1'}
    });
    SyncOutboxContract.validateGoalUndo(valid, 'owner-1');
    ((valid['documents'] as List).last['restored'] as Map)['goalUuid'] =
        'goal-2';
    expect(() => SyncOutboxContract.validateGoalUndo(valid, 'owner-1'),
        throwsStateError);
  });
  test(
      'durable Hive receipt preserves exact microseconds after process-like reopen',
      () async {
    final directory =
        await Directory.systemTemp.createTemp('goalx_undo_receipt_');
    Hive.init(directory.path);
    try {
      var box = await Hive.openBox<Map>('undo');
      await box.put('goalUndo:goal-1', receipt());
      await box.flush();
      await box.close();
      box = await Hive.openBox<Map>('undo');
      final saved = box.get('goalUndo:goal-1')!;
      SyncOutboxContract.validateGoalUndo(saved, 'owner-1');
      final document = (saved['documents'] as List).single as Map;
      expect((document['deleted'] as Map)['deletedAt'], deleted['deletedAt']);
      expect((document['deleted'] as Map)['updated_at'], deleted['updated_at']);
      expect(upload(Map<String, dynamic>.from(document['deleted'] as Map)),
          isTrue);
      // Parent already uploaded but a child not yet acknowledged: repeat
      // decisions remain idempotent without deleting the durable receipt.
      expect(upload(restored), isFalse);
      expect(box.containsKey('goalUndo:goal-1'), isTrue);
      await box.close();
    } finally {
      await Hive.close();
      await directory.delete(recursive: true);
    }
  });

  test(
      'captured recovery action rejects another owner or newer same-goal intent',
      () {
    final captured = receipt();
    final changed = receipt();
    expect(SyncOutboxContract.samePendingGoalUndo(captured, changed), isTrue);
    changed['userId'] = 'owner-2';
    expect(SyncOutboxContract.samePendingGoalUndo(captured, changed), isFalse);
    changed['userId'] = 'owner-1';
    changed['documents'] = [
      {
        ...(captured['documents'] as List).single,
        'restored': {...restored, 'updated_at': '2026-10-12T12:00:00Z'}
      }
    ];
    expect(SyncOutboxContract.samePendingGoalUndo(captured, changed), isFalse);
  });

  test('cloud resolution rejects missing children and unrelated cloud targets',
      () {
    final selected = receipt()
      ..['cloudResolution'] = [
        {'collection': 'savings_goals', 'uuid': 'goal-1', 'data': deleted}
      ];
    SyncOutboxContract.validateGoalUndo(selected, 'owner-1');
    expect(
        SyncOutboxContract.samePendingGoalUndo(receipt(), selected), isFalse);
    selected['cloudResolution'] = [];
    expect(() => SyncOutboxContract.validateGoalUndo(selected, 'owner-1'),
        throwsStateError);
    selected['cloudResolution'] = [
      {'collection': 'accounts', 'uuid': 'goal-1', 'data': deleted}
    ];
    expect(() => SyncOutboxContract.validateGoalUndo(selected, 'owner-1'),
        throwsStateError);
    selected['cloudResolution'] = [
      {
        'collection': 'savings_goals',
        'uuid': 'goal-1',
        'data': {...deleted, 'uuid': 'other'}
      }
    ];
    expect(() => SyncOutboxContract.validateGoalUndo(selected, 'owner-1'),
        throwsStateError);
  });

  test('resolution phase survives real Hive reopen with exact newer revision',
      () async {
    final directory =
        await Directory.systemTemp.createTemp('goalx_undo_resolution_');
    Hive.init(directory.path);
    final newer = {...deleted, 'deletedAt': '2026-10-12T11:00:00.987654Z'};
    final selected = receipt()
      ..['cloudResolution'] = [
        {'collection': 'savings_goals', 'uuid': 'goal-1', 'data': newer}
      ];
    try {
      var box = await Hive.openBox<Map>('resolution');
      await box.put('goalUndo:goal-1', selected);
      await box.flush();
      await box.close();
      box = await Hive.openBox<Map>('resolution');
      final saved = box.get('goalUndo:goal-1')!;
      SyncOutboxContract.validateGoalUndo(saved, 'owner-1');
      expect((saved['cloudResolution'] as List).single['data'], newer);
      expect((saved['documents'] as List).single['restored'], restored);
      expect(() => SyncOutboxContract.validateGoalUndo(saved, 'owner-2'),
          throwsStateError);
      await box.close();
    } finally {
      await Hive.close();
      await directory.delete(recursive: true);
    }
  });
}
