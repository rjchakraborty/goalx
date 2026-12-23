import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/widgets/premium/premium_button.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final hapticCalls = <MethodCall>[];

  setUp(() {
    hapticCalls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'HapticFeedback.vibrate') hapticCalls.add(call);
      return null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  testWidgets('null callback is disabled and emits no haptic', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: PremiumButton.primary(label: 'Unavailable'),
        ),
      ),
    );

    final button = tester.widget<ElevatedButton>(find.byType(ElevatedButton));
    expect(button.onPressed, isNull);

    await tester.tap(find.text('Unavailable'));
    await tester.pump();

    expect(hapticCalls, isEmpty);
  });

  testWidgets('loading state is disabled and emits no haptic', (tester) async {
    var presses = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PremiumButton.primary(
            label: 'Save',
            isLoading: true,
            onPressed: () => presses++,
          ),
        ),
      ),
    );

    final button = tester.widget<ElevatedButton>(find.byType(ElevatedButton));
    expect(button.onPressed, isNull);

    await tester.tap(find.byType(CircularProgressIndicator));
    await tester.pump();

    expect(presses, 0);
    expect(hapticCalls, isEmpty);
  });

  testWidgets('enabled button haptics and invokes callback exactly once',
      (tester) async {
    var presses = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PremiumButton.primary(
            label: 'Save',
            onPressed: () => presses++,
          ),
        ),
      ),
    );

    await tester.tap(find.text('Save'));
    await tester.pump();

    expect(presses, 1);
    expect(hapticCalls, hasLength(1));
  });
}
