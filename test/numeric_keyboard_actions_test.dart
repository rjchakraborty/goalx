import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/widgets/numeric_keyboard_actions.dart';
import 'package:keyboard_actions/keyboard_actions.dart';

void main() {
  testWidgets('numeric keyboard wrapper exposes iOS Done action',
      (tester) async {
    final focusNode = FocusNode();
    addTearDown(focusNode.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NumericKeyboardActions(
            focusNodes: [focusNode],
            child: TextField(
              focusNode: focusNode,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
            ),
          ),
        ),
      ),
    );

    final actions =
        tester.widget<KeyboardActions>(find.byType(KeyboardActions));
    expect(actions.config.keyboardActionsPlatform, KeyboardActionsPlatform.IOS);
    expect(actions.config.actions, hasLength(1));
    expect(actions.config.actions!.single.displayDoneButton, isTrue);
    expect(actions.config.actions!.single.displayArrows, isFalse);

    focusNode.requestFocus();
    await tester.pump();
    expect(focusNode.hasFocus, isTrue);
    actions.config.actions!.single.onTapAction!();
    await tester.pump();
    expect(focusNode.hasFocus, isFalse);
  });
}
