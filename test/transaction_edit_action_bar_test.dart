import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/widgets/transaction_edit_dialog.dart';

void main() {
  Future<void> pumpActionBar(
    WidgetTester tester, {
    required double width,
    TextScaler textScaler = TextScaler.noScaling,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, 700);
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(
            size: Size(width, 700),
            textScaler: textScaler,
          ),
          child: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: TransactionEditActionBar(
                  isLoading: false,
                  onDelete: () {},
                  onCancel: () {},
                  onSave: () {},
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('keeps Delete readable beside Cancel and Save on a mini phone',
      (tester) async {
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    await pumpActionBar(tester, width: 375);

    expect(tester.takeException(), isNull);
    expect(find.text('Delete'), findsOneWidget);
    expect(find.text('Cancel'), findsOneWidget);
    expect(find.text('Save'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('Delete')).dy,
      tester.getTopLeft(find.text('Save')).dy,
    );
  });

  testWidgets('stacks safely on a narrow screen with large text',
      (tester) async {
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    await pumpActionBar(
      tester,
      width: 320,
      textScaler: const TextScaler.linear(2),
    );

    expect(tester.takeException(), isNull);
    expect(find.text('Delete'), findsOneWidget);
    expect(find.text('Cancel'), findsOneWidget);
    expect(find.text('Save'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('Cancel')).dy,
      greaterThan(tester.getTopLeft(find.text('Delete')).dy),
    );
  });
}
