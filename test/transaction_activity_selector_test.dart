import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/widgets/transaction_activity_selector.dart';

void main() {
  testWidgets('legacy edit explains the original allocation effect', (tester) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(
      body: TransactionActivitySelector(value: TransactionType.credit,
          schemaVersion: 3, onChanged: (_) {}),
    )));
    expect(find.text("Adds to goal progress and reduces this account's balance."),
        findsOneWidget);
  });

  testWidgets('presents one coherent selector and explains each ledger effect',
      (tester) async {
    var selected = TransactionType.credit;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => Padding(
              padding: const EdgeInsets.all(20),
              child: TransactionActivitySelector(
                value: selected,
                onChanged: (value) => setState(() => selected = value),
              ),
            ),
          ),
        ),
      ),
    );

    final credit = find.byKey(
      const ValueKey('transaction-activity-credit'),
    );
    final debit = find.byKey(
      const ValueKey('transaction-activity-debit'),
    );

    expect(tester.widget<Semantics>(credit).properties.selected, isTrue);
    expect(tester.widget<Semantics>(debit).properties.selected, isFalse);
    expect(
      find.text("Adds money to this account and saves it toward this goal."),
      findsOneWidget,
    );
    expect(tester.getSize(credit).width, tester.getSize(debit).width);

    await tester.tap(debit);
    await tester.pumpAndSettle();

    expect(selected, TransactionType.debit);
    expect(tester.widget<Semantics>(credit).properties.selected, isFalse);
    expect(tester.widget<Semantics>(debit).properties.selected, isTrue);
    expect(
      find.text("Takes money out of this account and reduces this goal's savings."),
      findsOneWidget,
    );
  });
}
