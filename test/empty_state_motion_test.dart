import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/widgets/empty_state_widget.dart';
import 'package:goal_x/widgets/goalx_avatar_art.dart';

Widget host(Widget child, {bool reduced = false, bool enabled = true}) =>
    MaterialApp(
        home: MediaQuery(
      data: MediaQueryData(
          size: const Size(800, 600), disableAnimations: reduced),
      child: TickerMode(enabled: enabled, child: Scaffold(body: child)),
    ));

GoalXAvatarPainter painter(WidgetTester tester) => tester
    .widget<CustomPaint>(find.byWidgetPredicate((widget) =>
        widget is CustomPaint && widget.painter is GoalXAvatarPainter))
    .painter! as GoalXAvatarPainter;

Future<void> load(WidgetTester tester) async {
  await tester.runAsync(() async {
    for (final name in ['neutral', 'friendly', 'archive', 'completion']) {
      await precacheImage(
          AssetImage('assets/images/goalx_avatar_${name}_still_v1.webp'),
          tester.element(find.byType(GoalXAvatarArt).first));
    }
    await precacheImage(
        const AssetImage('assets/images/goalx_avatar_neutral_v1.webp'),
        tester.element(find.byType(GoalXAvatarArt).first));
    await precacheImage(
        const AssetImage('assets/images/goalx_avatar_friendly_v1.webp'),
        tester.element(find.byType(GoalXAvatarArt).first));
  });
  await tester.pump();
}

void main() {
  testWidgets(
      'Hidden acting view keeps its still and requests an atlas only when visible',
      (tester) async {
    final bundle = _CountingBundle();
    Widget page(bool enabled) => DefaultAssetBundle(
          bundle: bundle,
          child: host(
              const GoalXAvatarArt(
                  mood: GoalXAvatarMood.attentive, animate: true),
              enabled: enabled),
        );
    await tester.pumpWidget(page(false));
    await tester.runAsync(() => precacheImage(
        const AssetImage('assets/images/goalx_avatar_neutral_still_v1.webp'),
        tester.element(find.byType(GoalXAvatarArt))));
    await tester.pump();
    expect(painter(tester).image?.width, 256);
    expect(bundle.atlasRequested.isCompleted, isFalse);
    expect((painter(tester).animation as AnimationController).isAnimating,
        isFalse);
    await tester.pumpWidget(page(true));
    await tester.pump();
    await tester.runAsync(() async {
      await bundle.atlasRequested.future.timeout(const Duration(seconds: 5));
      await precacheImage(
          const AssetImage('assets/images/goalx_avatar_neutral_v1.webp'),
          tester.element(find.byType(GoalXAvatarArt)));
    });
    await tester.pumpAndSettle();
    expect(painter(tester).image?.width, 1024);
    expect(painter(tester).animation.value, 1);
    expect(
        bundle.requests
            .where((key) => key == 'assets/images/goalx_avatar_neutral_v1.webp')
            .length,
        1);
    expect(tester.takeException(), isNull);
  });

  for (final reduced in [false, true]) {
    testWidgets(
        'Static/reduced art fetches only its small still: reduced=$reduced',
        (tester) async {
      final bundle = _CountingBundle();
      await tester.pumpWidget(DefaultAssetBundle(
        bundle: bundle,
        child: host(
            GoalXAvatarArt(mood: GoalXAvatarMood.attentive, animate: reduced),
            reduced: reduced),
      ));
      await tester.runAsync(() => precacheImage(
          const AssetImage('assets/images/goalx_avatar_neutral_still_v1.webp'),
          tester.element(find.byType(GoalXAvatarArt))));
      await tester.pumpAndSettle();
      expect(painter(tester).image?.width, 256);
      expect(painter(tester).columns, 1);
      expect(bundle.requests.where((key) => key.endsWith('.webp')).toSet(),
          {'assets/images/goalx_avatar_neutral_still_v1.webp'});
      expect(tester.binding.transientCallbackCount, 0);
    });
  }

  testWidgets(
      'A covering route pauses acting; returning preserves phase and settles',
      (tester) async {
    await tester.pumpWidget(host(
        const GoalXAvatarArt(mood: GoalXAvatarMood.attentive, animate: true)));
    await load(tester);
    await tester.pump(const Duration(milliseconds: 200));
    final animation = painter(tester).animation;
    expect(animation.value, inExclusiveRange(0, 1));
    final navigator = Navigator.of(tester.element(find.byType(GoalXAvatarArt)));
    navigator.push(PageRouteBuilder<void>(
      transitionDuration: Duration.zero,
      reverseTransitionDuration: Duration.zero,
      pageBuilder: (_, __, ___) => const Scaffold(body: Text('Next page')),
    ));
    await tester.pump();
    await tester.pump();
    final covered = animation.value;
    await tester.pump(const Duration(seconds: 2));
    expect(animation.value, covered);
    navigator.pop();
    await tester.pump();
    await tester.pumpAndSettle();
    expect(animation.value, 1);
    await tester.pumpWidget(const SizedBox());
    expect(tester.binding.transientCallbackCount, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'Two acting cycles settle, rebuild does not replay, CTA remains active',
      (tester) async {
    var taps = 0;
    Widget page() => host(EmptyStateWidget(
          title: 'No goals',
          message: 'Create your first goal',
          icon: Icons.flag,
          artwork: EmptyStateArtwork.goals,
          animateArtwork: true,
          showQuote: false,
          actionLabel: 'Create',
          onActionPressed: () => taps++,
        ));
    await tester.pumpWidget(page());
    await load(tester);
    expect(painter(tester).image, isNotNull);
    await tester.pump(const Duration(milliseconds: 300));
    expect(painter(tester).animation.value, inExclusiveRange(0, 1));
    await tester.tap(find.text('Create'));
    expect(taps, 1);
    await tester.pumpAndSettle();
    expect(painter(tester).animation.value, 1);
    expect(painter(tester).frame, painter(tester).restingFrame);
    await tester.pumpWidget(page());
    await tester.pump(const Duration(seconds: 4));
    expect(painter(tester).animation.value, 1);
    expect(tester.binding.transientCallbackCount, 0);
    expect(tester.takeException(), isNull);
  });

  for (final mood in GoalXAvatarMood.values) {
    testWidgets('$mood has a decoded static/reduced frame without ticks',
        (tester) async {
      await tester.pumpWidget(
          host(GoalXAvatarArt(mood: mood, animate: true), reduced: true));
      await load(tester);
      expect(painter(tester).image, isNotNull);
      expect(painter(tester).image!.width, 256);
      expect(painter(tester).animation.value, 1);
      expect(painter(tester).frame, painter(tester).restingFrame);
      await tester.pump(const Duration(seconds: 4));
      expect(tester.binding.transientCallbackCount, 0);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
      'Background and TickerMode pause phase, foreground continues once',
      (tester) async {
    const art = GoalXAvatarArt(mood: GoalXAvatarMood.attentive, animate: true);
    await tester.pumpWidget(host(art));
    await load(tester);
    await tester.pump(const Duration(milliseconds: 250));
    final phase = painter(tester).animation.value;
    expect(phase, inExclusiveRange(0, 1));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(seconds: 2));
    expect(painter(tester).animation.value, phase);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(painter(tester).animation.value, greaterThan(phase));
    await tester.pumpWidget(host(art, enabled: false));
    final muted = painter(tester).animation.value;
    await tester.pump(const Duration(seconds: 2));
    expect(painter(tester).animation.value, muted);
    await tester.pumpWidget(host(art));
    await tester.pumpAndSettle();
    expect(painter(tester).animation.value, 1);
  });

  testWidgets(
      'Offscreen artwork waits until scrolled into view and pauses outside',
      (tester) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await tester.pumpWidget(host(SingleChildScrollView(
      controller: scroll,
      child: const Column(children: [
        SizedBox(height: 1000),
        GoalXAvatarArt(mood: GoalXAvatarMood.attentive, animate: true),
        SizedBox(height: 1000),
      ]),
    )));
    await load(tester);
    await tester.pump(const Duration(seconds: 1));
    expect(painter(tester).animation.value, 0);
    scroll.jumpTo(900);
    await tester.pump();
    expect(
        (painter(tester).animation as AnimationController).isAnimating, isTrue);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    final phase = painter(tester).animation.value;
    expect(phase, inExclusiveRange(0, 1));
    scroll.jumpTo(0);
    await tester.pump();
    final paused = painter(tester).animation.value;
    await tester.pump(const Duration(seconds: 1));
    expect(painter(tester).animation.value, paused);
  });

  testWidgets('Reduced motion enabled mid-cycle settles and does not restart',
      (tester) async {
    const art = GoalXAvatarArt(mood: GoalXAvatarMood.inviting, animate: true);
    await tester.pumpWidget(host(art));
    await load(tester);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpWidget(host(art, reduced: true));
    expect(painter(tester).animation.value, 1);
    await tester.pumpWidget(host(art));
    await tester.pump(const Duration(seconds: 1));
    expect(painter(tester).animation.value, 1);
    expect(tester.binding.transientCallbackCount, 0);
  });
}

class _CountingBundle extends CachingAssetBundle {
  final requests = <String>[];
  final atlasRequested = Completer<void>();
  @override
  Future<ByteData> load(String key) {
    requests.add(key);
    if (key == 'assets/images/goalx_avatar_neutral_v1.webp' &&
        !atlasRequested.isCompleted) {
      atlasRequested.complete();
    }
    return rootBundle.load(key);
  }
}
