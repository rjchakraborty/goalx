import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/models/chat_message.dart';
import 'package:goal_x/modules/ai_chatbot/controllers/ai_chatbot_controller.dart';
import 'package:goal_x/modules/ai_chatbot/models/clarification_question.dart';
import 'package:goal_x/modules/ai_chatbot/screens/ai_chatbot_screen.dart';
import 'package:goal_x/modules/ai_chatbot/widgets/clarification_question_card.dart';

void main() {
  for (final key in [LogicalKeyboardKey.space,
    LogicalKeyboardKey.contextMenu, LogicalKeyboardKey.f10]) {
    testWidgets('response options supports ${key.keyLabel}', (tester) async {
      final message = ChatMessage(text: 'Selected reply', isBot: true);
      final controller = AIChatbotController();
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(
        builder: (context) => const AIChatbotScreen()
            .buildMessageBubbleForTesting(message, context, controller),
      ))));
      final action = find.byKey(ValueKey('response-actions-${message.storageId}'));
      Focus.of(tester.element(find.descendant(
        of: action, matching: find.byType(DecoratedBox)).first)).requestFocus();
      await tester.pump();
      if (key == LogicalKeyboardKey.f10) {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      }
      await tester.sendKeyEvent(key);
      if (key == LogicalKeyboardKey.f10) {
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      }
      await tester.pumpAndSettle();
      expect(find.text('Report response'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('Report response'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('response shortcut preserves focused clarification input',
      (tester) async {
    final controller = AIChatbotController();
    controller.isHydratingConversation.value = false;
    const question = ClarificationQuestion(prompt: 'Which goal?',
        field: 'goalName', inputType: ClarificationInputType.text);
    final message = ChatMessage(text: 'Which goal?', isBot: true,
        resultData: {'clarification': question.toJson()});
    controller.messages.add(message);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(
      builder: (context) => const AIChatbotScreen()
          .buildMessageBubbleForTesting(message, context, controller),
    ))));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(TextField));
    await tester.enterText(find.byType(TextField), 'My goal');
    await tester.pump();
    expect(controller.inputFocusNode.hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(controller.inputFocusNode.hasPrimaryFocus, isTrue);
    expect(find.text('Report response'), findsNothing);
    expect(find.byType(ClarificationQuestionCard), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('assistant response supports keyboard options and dismissal',
      (tester) async {
    final before = FocusNode();
    final after = FocusNode();
    addTearDown(before.dispose);
    addTearDown(after.dispose);
    var afterActivations = 0;
    final controller = AIChatbotController();
    final message = ChatMessage(text: 'A keyboard-accessible reply.', isBot: true);
    final original = message.toMap();
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(
      builder: (context) => Column(children: [
        TextButton(focusNode: before, onPressed: () {},
            child: const Text('Before reply')),
        const AIChatbotScreen()
            .buildMessageBubbleForTesting(message, context, controller),
        TextButton(focusNode: after, onPressed: () => afterActivations++,
            child: const Text('After reply')),
      ]),
    ))));
    await tester.pumpAndSettle();
    expect(find.text('Report response'), findsNothing);
    before.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('Report response'), findsOneWidget);
    expect(afterActivations, 0);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('Report response'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('Report response'), findsOneWidget);
    Navigator.of(tester.element(find.text('Report response'))).pop();
    await tester.pumpAndSettle();
    expect(message.toMap(), original);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('reply actions appear only on long press and dismiss cleanly',
      (tester) async {
    final semantics = tester.ensureSemantics();
    final controller = AIChatbotController();
    final message = ChatMessage(text: 'Your saved account balance.', isBot: true);
    final original = message.toMap();
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(
      builder: (context) => const AIChatbotScreen()
          .buildMessageBubbleForTesting(message, context, controller),
    ))));
    await tester.pumpAndSettle();
    expect(find.text('Report response'), findsNothing);
    expect(find.byIcon(Icons.flag_outlined), findsNothing);
    await tester.longPress(find.text('Your saved account balance.'));
    await tester.pumpAndSettle();
    expect(find.text('Report response'), findsOneWidget);
    expect(find.byIcon(Icons.flag_outlined), findsOneWidget);
    Navigator.of(tester.element(find.text('Report response'))).pop();
    await tester.pumpAndSettle();
    expect(find.text('Report response'), findsNothing);
    expect(message.toMap(), original);
    await tester.tap(find.text('Your saved account balance.'));
    await tester.pumpAndSettle();
    expect(find.text('Report response'), findsNothing);
    final action = find.byWidgetPredicate((widget) => widget is Semantics &&
        widget.properties.hint == 'Response options');
    final node = tester.getSemantics(action);
    tester.binding.rootPipelineOwner.visitChildren((owner) {
      owner.semanticsOwner?.performAction(node.id, SemanticsAction.tap);
    });
    await tester.pumpAndSettle();
    expect(find.text('Report response'), findsOneWidget);
    Navigator.of(tester.element(find.text('Report response'))).pop();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    semantics.dispose();
  });

  testWidgets('user messages do not expose response reporting', (tester) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(
      builder: (context) => const AIChatbotScreen().buildMessageBubbleForTesting(
          ChatMessage(text: 'My question', isBot: false),
          context, AIChatbotController()),
    ))));
    await tester.longPress(find.text('My question'));
    await tester.pumpAndSettle();
    expect(find.text('Report response'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('answered and restored clarifications retain Markdown formatting',
      (tester) async {
    final controller = AIChatbotController();
    const question = ClarificationQuestion(
        prompt: 'When should contributions start?',
        field: 'startDate', inputType: ClarificationInputType.date);
    final message = ChatMessage(
        text: '**Question:** When should contributions start?\n\n'
            '- Choose a **date**\n- Or use *words*',
        isBot: true,
        resultData: {'clarification': question.toJson()});
    final stored = message.toMap();
    controller.messages.add(message);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(
      builder: (context) => const AIChatbotScreen()
          .buildMessageContentForTesting(message, context, controller),
    ))));
    await tester.pumpAndSettle();
    expect(find.byType(ClarificationQuestionCard), findsOneWidget);
    controller.messages.add(ChatMessage(text: '2026-11-01', isBot: false));
    await tester.pumpAndSettle();
    expect(find.byType(ClarificationQuestionCard), findsNothing);
    void verifyFormatting() {
      final paragraphs = tester.widgetList<RichText>(find.byType(RichText))
          .map((w) => w.text.toPlainText()).join('\n');
      expect(paragraphs, contains('Question:'));
      expect(paragraphs, contains('Choose a date'));
      expect(paragraphs, contains('Or use words'));
      expect(paragraphs, isNot(contains('**')));
      expect(paragraphs, isNot(contains('*words*')));
      expect(message.toMap(), stored);
    }
    verifyFormatting();
    final restored = ChatMessage.fromMap(stored);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(
      builder: (context) => const AIChatbotScreen()
          .buildMessageContentForTesting(restored, context, controller),
    ))));
    await tester.pumpAndSettle();
    verifyFormatting();
    expect(tester.takeException(), isNull);
  });
}
