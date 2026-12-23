import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/services/finance_cloud_dataset.dart';
import 'package:goal_x/services/sync_outbox_contract.dart';

void main() {
  const generation = '12345678-1234-4234-9234-123456789abc';
  final hash = List.filled(64, 'a').join();
  Map<String, dynamic> ready() => {
        'version': 1,
        'activeGeneration': generation,
        'stagingGeneration': null,
        'phase': 'ready',
        'restoreHash': null,
      };
  Map<String, dynamic> staging() => {
        ...ready(),
        'activeGeneration': 'legacy',
        'stagingGeneration': generation,
        'phase': 'staging',
        'restoreHash': hash,
      };
  final counts = {
    for (final collection in SyncOutboxContract.restoreCollections)
      collection: 0
  };
  Map<String, dynamic> manifest() => {
        'version': 1,
        'ownerUid': 'owner',
        'previousGeneration': 'legacy',
        'snapshotHash': hash,
        'state': 'staging',
        'counts': Map<String, int>.from(counts),
        'createdAt': '2026-10-20T12:00:00.000Z',
      };
  void validate(Map<String, dynamic>? data) =>
      FinanceCloudDataset.validateManifest(data,
          ownerUid: 'owner', snapshotHash: hash, counts: counts);

  test('missing control explicitly means ready legacy dataset', () {
    final state = FinanceCloudDataset.validateControl(null);
    expect(state['activeGeneration'], 'legacy');
    expect(state['phase'], 'ready');
    expect(state['stagingGeneration'], isNull);
  });
  test('ready and staging controls preserve generation fence', () {
    expect(FinanceCloudDataset.validateControl(ready()), ready());
    expect(FinanceCloudDataset.validateControl(staging()), staging());
  });
  for (final bad in <Map<String, dynamic>>[
    {'version': 2},
    {'activeGeneration': '../wrong'},
    {'stagingGeneration': generation},
    {'phase': 'unknown'},
    {'restoreHash': hash},
  ]) {
    test('reject malformed ready control $bad', () {
      expect(() => FinanceCloudDataset.validateControl({...ready(), ...bad}),
          throwsStateError);
    });
  }
  for (final bad in <Map<String, dynamic>>[
    {'activeGeneration': generation},
    {'stagingGeneration': 'legacy'},
    {'stagingGeneration': null},
    {'restoreHash': 'bad'},
    {'restoreHash': null},
  ]) {
    test('reject malformed staging control $bad', () {
      expect(() => FinanceCloudDataset.validateControl({...staging(), ...bad}),
          throwsStateError);
    });
  }
  test('matching staging and sealed manifests accepted', () {
    validate(manifest());
    validate({...manifest(), 'state': 'sealed'});
  });
  for (final bad in <Map<String, dynamic>>[
    {'version': 2},
    {'ownerUid': 'other'},
    {'snapshotHash': List.filled(64, 'b').join()},
    {'previousGeneration': '../wrong'},
    {'state': 'ready'},
    {'createdAt': 'invalid'},
    {
      'counts': {...counts, 'accounts': 1}
    },
    {
      'counts': {...counts, 'accounts': -1}
    },
    {
      'counts': {...counts, 'accounts': 0.0}
    },
    {
      'counts': {...counts, 'extra': 0}
    },
    {'unexpected': true},
  ]) {
    test('reject mismatched manifest $bad', () {
      expect(() => validate({...manifest(), ...bad}), throwsStateError);
    });
  }
  test('missing manifest rejected', () {
    expect(() => validate(null), throwsStateError);
  });
  test('generation conflict carries identity without financial records', () {
    final conflict =
        FinanceCloudGenerationChanged('owner', 'legacy', generation);
    expect(conflict.ownerUid, 'owner');
    expect(conflict.expectedGeneration, 'legacy');
    expect(conflict.actualGeneration, generation);
  });

  test('snapshot numeric encodings and nested map key order are equivalent',
      () {
    expect(
        FinanceCloudDataset.sameSnapshot({
          'amount': 20,
          'rows': [
            {
              'uuid': 'row',
              'nested': {'b': 2, 'a': 1}
            }
          ]
        }, {
          'rows': [
            {
              'nested': {'a': 1.0, 'b': 2.0},
              'uuid': 'row'
            }
          ],
          'amount': 20.0,
        }),
        isTrue);
  });

  for (final field in [
    'ledgerOperationId',
    'ledgerProtocolVersion',
    'ledgerBootstrapId',
    'ledgerBootstrapPending',
    'id',
    'accountId',
    'restoreId',
  ]) {
    test('snapshot proof preserves $field', () {
      expect(
          FinanceCloudDataset.sameSnapshot(
              {'uuid': 'row', field: 1}, {'uuid': 'row', field: 2}),
          isFalse);
      expect(
          FinanceCloudDataset.sameSnapshot(
              {'uuid': 'row', field: null}, {'uuid': 'row'}),
          isFalse);
    });
  }

  test('snapshot arrays retain order and exact nested values', () {
    expect(
        FinanceCloudDataset.sameSnapshot({
          'rows': [1, 2]
        }, {
          'rows': [2, 1]
        }),
        isFalse);
    expect(
        FinanceCloudDataset.sameSnapshot({
          'rows': [
            {'amount': 1}
          ]
        }, {
          'rows': [
            {'amount': 2}
          ]
        }),
        isFalse);
    expect(FinanceCloudDataset.sameSnapshot(null, null), isTrue);
    expect(FinanceCloudDataset.sameSnapshot(null, {}), isFalse);
  });

  test('snapshot proof does not round distinct large integer IDs', () {
    expect(
        FinanceCloudDataset.sameSnapshot(
            {'id': 9007199254740993}, {'id': 9007199254740992}),
        isFalse);
    expect(
        FinanceCloudDataset.sameSnapshot(
            {'id': 9007199254740993}, {'id': 9007199254740992.0}),
        isFalse);
  });
}
