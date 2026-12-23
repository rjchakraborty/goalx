import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/utils/app_theme.dart';
import 'package:goal_x/widgets/empty_state_widget.dart';

void main() {
  for (final dark in [false, true]) {
    testWidgets('Empty content passes vertical drag to its parent: dark=$dark',
        (tester) async {
      tester.view.physicalSize = const Size(1133, 744);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final parent = ScrollController();
      addTearDown(parent.dispose);
      await tester.pumpWidget(MaterialApp(
        theme: dark ? AppTheme.darkTheme() : AppTheme.lightTheme(),
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.6)),
          child: Scaffold(
            body: SingleChildScrollView(
              controller: parent,
              child: const Column(
                children: [
                  SizedBox(height: 400, child: Text('Current cycle controls')),
                  EmptyStateWidget(
                    title: 'No transactions yet',
                    message:
                        'Record your first saving to start tracking progress.',
                    icon: Icons.receipt_long_outlined,
                    artwork: EmptyStateArtwork.transactions,
                    showQuote: false,
                  ),
                  SizedBox(
                      height: 800, child: Text('Account funding controls')),
                ],
              ),
            ),
          ),
        ),
      ));
      parent.jumpTo(400);
      await tester.pumpAndSettle();
      final before = parent.offset;
      await tester.drag(find.text('No transactions yet'), const Offset(0, 200));
      await tester.pumpAndSettle();
      expect(parent.offset, lessThan(before - 30));
      expect(tester.takeException(), isNull);
    });
  }

  for (final dark in [false, true]) {
    for (final compact in [false, true]) {
      testWidgets('Empty action reachable: dark=$dark compact=$compact',
          (tester) async {
        tester.view.physicalSize = const Size(320, 240);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        var taps = 0;
        await tester.pumpWidget(MaterialApp(
          theme: dark ? AppTheme.darkTheme() : AppTheme.lightTheme(),
          home: MediaQuery(
            data: const MediaQueryData(
                textScaler: TextScaler.linear(2), disableAnimations: true),
            child: Scaffold(
                body: EmptyStateWidget(
              title: 'No Saving Goals Yet',
              message: 'Start creating goals to track your financial progress',
              icon: Icons.track_changes_outlined,
              artwork: EmptyStateArtwork.goals,
              showFriendlyExpression: true,
              compactMode: compact,
              showQuote: false,
              actionLabel: 'Create Goal',
              onActionPressed: () => taps++,
            )),
          ),
        ));
        expect(tester.takeException(), isNull);
        expect(
            find.byKey(const ValueKey('empty-state-artwork')), findsOneWidget);
        await tester.ensureVisible(find.text('Create Goal'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Create Goal'));
        expect(taps, 1);
        expect(tester.takeException(), isNull);
        final message = tester.widget<Text>(
            find.text('Start creating goals to track your financial progress'));
        expect(message.style!.color!.a, 1);
      });
    }
  }

  testWidgets('Error caller retains its icon and retry action', (tester) async {
    var retries = 0;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: EmptyStateWidget(
      title: 'Accounts could not sync',
      message: 'Check your connection and try again.',
      icon: Icons.cloud_off_rounded,
      showQuote: false,
      actionLabel: 'Retry sync',
      onActionPressed: () => retries++,
    ))));
    expect(find.byKey(const ValueKey('empty-state-artwork')), findsNothing);
    expect(find.byIcon(Icons.cloud_off_rounded), findsOneWidget);
    await tester.tap(find.text('Retry sync'));
    expect(retries, 1);
  });
}
