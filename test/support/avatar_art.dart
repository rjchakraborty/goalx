import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Decode the actual bundled artwork outside the fake widget-test clock.
Future<void> precacheAvatarArt(WidgetTester tester) async {
  final context = tester.element(find.byType(MaterialApp).first);
  await tester.runAsync(() async {
    for (final asset in [
      'goalx_avatar_neutral_v1.webp',
      'goalx_avatar_friendly_v1.webp',
      'goalx_avatar_neutral_still_v1.webp',
      'goalx_avatar_friendly_still_v1.webp',
      'goalx_avatar_archive_still_v1.webp',
      'goalx_avatar_completion_still_v1.webp',
    ]) {
      await precacheImage(AssetImage('assets/images/$asset'), context);
    }
  });
  await tester.pump();
}
