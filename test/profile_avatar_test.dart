import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/widgets/profile_avatar.dart';

void main() {
  testWidgets('missing or invalid photo keeps readable initials',
      (tester) async {
    for (final url in [
      null,
      '',
      ' ',
      'javascript:alert(1)',
      'http://example.test/a'
    ]) {
      await tester.pumpWidget(
          MaterialApp(home: ProfileAvatar(initials: 'RJ', photoUrl: url)));
      expect(find.text('RJ'), findsOneWidget);
      expect(find.byType(Image), findsNothing);
    }
  });

  testWidgets(
      'remote photo retains fallback and supports browser image loading',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(
        home: ProfileAvatar(
            initials: 'RJ', photoUrl: 'https://example.test/photo.png')));
    final image = tester.widget<Image>(find.byType(Image));
    expect((image.image as NetworkImage).webHtmlElementStrategy,
        WebHtmlElementStrategy.prefer);
    expect(find.text('RJ'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text('RJ'), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}
