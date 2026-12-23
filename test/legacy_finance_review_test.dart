import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/services/legacy_finance_review.dart';
import 'package:goal_x/services/sync_outbox_contract.dart';
import 'package:goal_x/utils/app_theme.dart';
import 'package:goal_x/widgets/legacy_finance_review_dialog.dart';

void main() {
  Map<String, List<Map<String, dynamic>>> snapshot() => {
        for (final collection in SyncOutboxContract.restoreCollections)
          collection: collection == 'accounts'
              ? [
                  {
                    'uuid': 'account',
                    'currentBalance': 100.25,
                    'metadata': {
                      'generation': 'old',
                      'localKey': 9007199254740993
                    }
                  }
                ]
              : <Map<String, dynamic>>[],
      };
  List<Map<String, dynamic>> pending() => [
        {
          'key': 'older-op',
          'value': {
            'entity': 'account',
            'uuid': 'account',
            'nested': [
              1,
              {'retained': true}
            ]
          }
        }
      ];
  LegacyFinanceReview review(
          {Map<String, List<Map<String, dynamic>>>? records,
          List<Map<String, dynamic>>? operations}) =>
      LegacyFinanceReview(
          ownerUid: 'owner',
          ownerEpoch: 3,
          generation: 'legacy',
          snapshot: records ?? snapshot(),
          pendingOperations: operations ?? pending());

  test(
      'review detaches input and every accessor without losing financial precision',
      () {
    final source = snapshot();
    final operations = pending();
    final bound = review(records: source, operations: operations);
    (source['accounts']!.single['metadata'] as Map)['localKey'] = 0;
    ((operations.single['value'] as Map)['nested'] as List).clear();
    final exposed = bound.snapshot;
    (exposed['accounts']!.single['metadata'] as Map)['localKey'] = 2;
    ((bound.pendingOperations.single['value'] as Map)['nested'] as List)
        .clear();
    expect((bound.snapshot['accounts']!.single['metadata'] as Map)['localKey'],
        9007199254740993);
    expect(
        ((bound.pendingOperations.single['value'] as Map)['nested'] as List)
            .length,
        2);
    expect(
        bound.matches(
            ownerUid: 'owner',
            ownerEpoch: 3,
            generation: 'legacy',
            snapshot: snapshot(),
            pendingOperations: pending()),
        isTrue);
  });

  test(
      'review rejects changed owner, session, generation, financial data or pending operations',
      () {
    final bound = review();
    bool matches(
            {String owner = 'owner',
            int epoch = 3,
            String generation = 'legacy',
            Map<String, List<Map<String, dynamic>>>? records,
            List<Map<String, dynamic>>? operations}) =>
        bound.matches(
            ownerUid: owner,
            ownerEpoch: epoch,
            generation: generation,
            snapshot: records ?? snapshot(),
            pendingOperations: operations ?? pending());
    expect(matches(owner: 'foreign'), isFalse);
    expect(matches(epoch: 4), isFalse);
    expect(matches(generation: 'new'), isFalse);
    final changedBalance = snapshot();
    changedBalance['accounts']!.single['currentBalance'] = 100.26;
    expect(matches(records: changedBalance), isFalse);
    final changedMetadata = snapshot();
    (changedMetadata['accounts']!.single['metadata'] as Map)['localKey'] =
        9007199254740992;
    expect(matches(records: changedMetadata), isFalse);
    final changedPending = pending();
    (changedPending.single['value'] as Map)['newMetadata'] = true;
    expect(matches(operations: changedPending), isFalse);
    expect(matches(operations: []), isFalse);
    final absentCollection = snapshot()..remove('transactions');
    expect(matches(records: absentCollection), isFalse);
  });

  test('incomplete or duplicate datasets cannot produce an actionable review',
      () {
    expect(() => review(records: snapshot()..remove('transactions')),
        throwsArgumentError);
    final duplicate = snapshot();
    duplicate['accounts']!.add(Map.from(duplicate['accounts']!.single));
    expect(() => review(records: duplicate), throwsArgumentError);
    expect(
        () => LegacyFinanceReview(
            ownerUid: '',
            ownerEpoch: 3,
            generation: 'legacy',
            snapshot: snapshot(),
            pendingOperations: pending()),
        throwsArgumentError);
  });

  for (final scale in [1.3, 1.5]) {
    for (final dark in [false, true]) {
      testWidgets(
          'review choices and cancel remain explicit at scale $scale dark $dark',
          (tester) async {
        tester.view.physicalSize = const Size(375, 812);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final choices = <LegacyFinanceReviewChoice>[];
        var cancels = 0;
        await tester.pumpWidget(MaterialApp(
          theme: dark ? AppTheme.darkTheme() : AppTheme.lightTheme(),
          builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: child!),
          home: Scaffold(
              body: Builder(
                  builder: (context) => TextButton(
                      onPressed: () => showDialog<void>(
                          context: context,
                          barrierDismissible: false,
                          builder: (_) => LegacyFinanceReviewDialog(
                              review: review(),
                              onChoice: choices.add,
                              onCancel: () => cancels++)),
                      child: const Text('Review')))),
        ));
        await tester.tap(find.text('Review'));
        await tester.pumpAndSettle();
        expect(choices, isEmpty);
        expect(cancels, 0);
        expect(find.text('Review older changes'), findsOneWidget);
        expect(
            find.text(
                'On this device:\nAccounts: 1\nGoals: 0\nTransactions: 0'),
            findsOneWidget);
        expect(find.textContaining('before continuing'), findsNothing);
        expect(find.textContaining('Recommended'), findsNothing);
        final cloud = find.byKey(const ValueKey('legacy-finance-use-cloud'));
        await tester.ensureVisible(cloud);
        await tester.pumpAndSettle();
        expect(tester.getSize(cloud).height, greaterThanOrEqualTo(48));
        await tester.tap(cloud);
        await tester.pump();
        expect(choices, [LegacyFinanceReviewChoice.cloud]);
        final device = find.byKey(const ValueKey('legacy-finance-use-device'));
        await tester.ensureVisible(device);
        await tester.pumpAndSettle();
        await tester.tap(device);
        await tester.pump();
        expect(choices, [
          LegacyFinanceReviewChoice.cloud,
          LegacyFinanceReviewChoice.device
        ]);
        final cancel = find.byKey(const ValueKey('legacy-finance-cancel'));
        await tester.ensureVisible(cancel);
        await tester.pumpAndSettle();
        await tester.tap(cancel);
        await tester.pump();
        expect(cancels, 1);
        expect(choices.length, 2);
        expect(tester.takeException(), isNull);
      });
    }
  }
}
