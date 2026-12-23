import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/modules/ai_chatbot/widgets/sara_response_dots.dart';

void main() {
  Widget host({bool reduceMotion = false, bool ticker = true}) => MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: reduceMotion),
          child: TickerMode(
            enabled: ticker,
            child: const Center(child: SaraResponseDots()),
          ),
        ),
      );

  List<double> opacities(WidgetTester tester) => tester
      .widgetList<Opacity>(find.descendant(
          of: find.byType(SaraResponseDots), matching: find.byType(Opacity)))
      .map((dot) => dot.opacity)
      .toList();

  testWidgets('three dots pulse without changing layout and dispose cleanly',
      (tester) async {
    await tester.pumpWidget(host());
    final bounds = tester.getRect(find.byType(SaraResponseDots));
    final initial = opacities(tester);
    expect(initial, hasLength(3));
    await tester.pump(const Duration(milliseconds: 200));
    expect(opacities(tester), isNot(equals(initial)));
    expect(tester.getRect(find.byType(SaraResponseDots)), bounds);
    expect(opacities(tester), everyElement(inInclusiveRange(0.35, 1.0)));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 2));
    expect(tester.takeException(), isNull);
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('reduced motion settles all dots and stops ticking',
      (tester) async {
    await tester.pumpWidget(host());
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpWidget(host(reduceMotion: true));
    expect(opacities(tester), [0.65, 0.65, 0.65]);
    await tester.pump(const Duration(seconds: 2));
    expect(opacities(tester), [0.65, 0.65, 0.65]);
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('covered routes stop ticking and resume when visible',
      (tester) async {
    await tester.pumpWidget(host(ticker: false));
    await tester.pump(const Duration(seconds: 2));
    expect(opacities(tester), [0.65, 0.65, 0.65]);
    expect(tester.binding.transientCallbackCount, 0);
    await tester.pumpWidget(host());
    await tester.pump(const Duration(milliseconds: 200));
    expect(opacities(tester).toSet().length, greaterThan(1));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('background lifecycle pauses and foreground resumes',
      (tester) async {
    await tester.pumpWidget(host());
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump();
    expect(opacities(tester), [0.65, 0.65, 0.65]);
    expect(tester.binding.transientCallbackCount, 0);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 200));
    expect(opacities(tester).toSet().length, greaterThan(1));
    await tester.pumpWidget(const SizedBox());
  });
}
