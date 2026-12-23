import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/utils/app_theme.dart';
import 'package:goal_x/widgets/premium/premium_card.dart';

void main() {
  testWidgets('interactive card clips its ink and invokes the action once',
      (tester) async {
    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme(),
        home: Scaffold(
          body: PremiumCard(
            onTap: () => taps++,
            child: const Text('Open'),
          ),
        ),
      ),
    );

    final card = tester.widget<Card>(find.byType(Card));
    expect(card.clipBehavior, Clip.antiAlias);
    expect(
      find.descendant(of: find.byType(Card), matching: find.byType(InkWell)),
      findsOneWidget,
    );

    await tester.tap(find.text('Open'));
    await tester.pump();
    expect(taps, 1);
  });

  testWidgets('custom radius and border remain supported', (tester) async {
    const radius = BorderRadius.all(Radius.circular(20));
    const border = Color(0xFF123456);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme(),
        home: const Scaffold(
          body: PremiumCard(
            borderRadius: radius,
            borderColor: border,
            borderWidth: 2,
            child: Text('Custom'),
          ),
        ),
      ),
    );

    final shape =
        tester.widget<Card>(find.byType(Card)).shape! as RoundedRectangleBorder;
    expect(shape.borderRadius, radius);
    expect(shape.side, const BorderSide(color: border, width: 2));
  });

  testWidgets('reduced motion shows delayed card immediately', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme(),
        home: const MediaQuery(
          data: MediaQueryData(disableAnimations: true),
          child: Scaffold(
            body: PremiumCard(
              animationDelay: 200,
              child: Text('Immediate'),
            ),
          ),
        ),
      ),
    );

    expect(find.byType(TweenAnimationBuilder<double>), findsNothing);
    expect(find.text('Immediate'), findsOneWidget);
  });

  testWidgets('normal mode keeps the entrance animation', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme(),
        home: const Scaffold(
          body: PremiumCard(
            animationDelay: 200,
            child: Text('Animated'),
          ),
        ),
      ),
    );

    expect(find.byType(TweenAnimationBuilder<double>), findsOneWidget);
  });
}
