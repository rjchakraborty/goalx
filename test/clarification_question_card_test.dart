import 'dart:async';
import 'dart:ui' show Tristate;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/modules/ai_chatbot/models/clarification_question.dart';
import 'package:goal_x/modules/ai_chatbot/widgets/clarification_question_card.dart';
import 'package:goal_x/models/chat_message.dart';
import 'package:goal_x/modules/ai_chatbot/controllers/ai_chatbot_controller.dart';

void main() {
  testWidgets('tall latest clarification reveals its question on short screens',
      (tester) async {
    final controller = AIChatbotController();
    controller.messages.add(ChatMessage(text: 'Question', isBot: true));
    const question = ClarificationQuestion(
        prompt: 'What type of goal is this?',
        field: 'type', inputType: ClarificationInputType.choice,
        options: [
          ClarificationOption(id: 'a', label: 'Emergency fund', value: 'emergency'),
          ClarificationOption(id: 'b', label: 'Purchase', value: 'purchase'),
          ClarificationOption(id: 'c', label: 'Travel', value: 'travel'),
          ClarificationOption(id: 'd', label: 'Education', value: 'education'),
        ]);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Align(
      alignment: Alignment.topLeft,
      child: SizedBox(width: 390, height: 300, child: ListView(
        controller: controller.scrollController,
        children: [const SizedBox(height: 600),
          KeyedSubtree(key: controller.clarificationAnchorKey,
            child: Padding(padding: const EdgeInsets.all(16),
              child: ClarificationQuestionCard(question: question, onAnswer: (_) async {}))),
        ],
      )),
    ))));
    await tester.pumpAndSettle();
    controller.scrollController.jumpTo(controller.scrollController.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text(question.prompt)).dy, lessThan(0));
    expect(controller.clarificationAnchorKey.currentContext, isNotNull);
    expect((controller.clarificationAnchorKey.currentContext!.findRenderObject()! as RenderBox).size.height,
        greaterThan(controller.scrollController.position.viewportDimension));
    controller.scrollLatestResponseForTesting();
    tester.binding.scheduleFrame();
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text(question.prompt)).dy, greaterThanOrEqualTo(0));
    expect(tester.getBottomLeft(find.text(question.prompt)).dy, lessThan(300));
    // Users can still scroll to the answer controls after reading the question.
    await tester.drag(find.byType(ListView), const Offset(0, -400));
    await tester.pumpAndSettle();
    expect(tester.getBottomLeft(find.text('Continue')).dy, lessThanOrEqualTo(300));
    controller.scrollController.jumpTo(0);
    await tester.pumpAndSettle();
    controller.scrollLatestResponseForTesting();
    controller.messages.add(ChatMessage(text: 'Another conversation', isBot: true));
    tester.binding.scheduleFrame();
    await tester.pumpAndSettle();
    expect(controller.scrollController.offset, 0,
        reason: 'A queued scroll must not move a changed conversation');
    await tester.pumpWidget(const SizedBox());
    controller.scrollController.dispose();
    controller.textController.dispose();
    controller.inputFocusNode.dispose();
  });
  testWidgets(
      'clarification preserves useful explanation without repeating a question',
      (tester) async {
    const question = ClarificationQuestion(
        prompt: 'What date should saving start?',
        inputType: ClarificationInputType.date,
        field: 'startDate');
    Future<void> mount(String message) => tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ClarificationQuestionCard(
                question: question,
                contextMessage: message,
                onAnswer: (_) async {}))));
    await mount('**Question:** What date should saving start?');
    await tester.pumpAndSettle();
    expect(find.text(question.prompt), findsOneWidget);
    expect(find.textContaining('Question:'), findsNothing);
    await mount('February does not have 31 days. Please choose a valid date.');
    await tester.pumpAndSettle();
    expect(
        find.textContaining('February does not have 31 days.'), findsOneWidget);
    expect(find.text(question.prompt), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).readOnly, isFalse);
  });
  const frequency = ClarificationQuestion(
    prompt: 'How often should your contribution increase?',
    inputType: ClarificationInputType.choice,
    field: 'stepUpIntervalMonths',
    recommendedOptionId: 'year',
    options: [
      ClarificationOption(
          id: 'month', label: 'Every month', value: 'Increase it every month.'),
      ClarificationOption(
          id: 'year', label: 'Every year', value: 'Increase it every year.'),
    ],
  );

  Future<void> show(WidgetTester tester, ClarificationQuestion question,
      Future<void> Function(String) answer) async {
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: ClarificationQuestionCard(question: question, onAnswer: answer),
    ))));
    await tester.pumpAndSettle();
  }

  testWidgets('choice semantics keep question, options and input independent',
      (tester) async {
    final semantics = tester.ensureSemantics();
    await show(tester, frequency, (_) async {});
    expect(find.byType(TextField), findsNothing);
    await tester.tap(find.byKey(const ValueKey('clarification-custom-answer')));
    await tester.pumpAndSettle();

    final input = tester
        .getSemantics(find.byKey(const ValueKey('clarification-free-input')));
    final question = tester.getSemantics(find.text(frequency.prompt));
    final year = tester
        .getSemantics(find.byKey(const ValueKey('clarification-option-year')));
    final submit =
        tester.getSemantics(find.byKey(const ValueKey('clarification-submit')));
    expect(input.getSemanticsData().flagsCollection.isTextField, isTrue);
    expect(input.getSemanticsData().label, isNot(contains(frequency.prompt)));
    expect(input.getSemanticsData().hint, isNot(contains(frequency.prompt)));
    expect(input.rect.size,
        tester.getSize(find.byKey(const ValueKey('clarification-free-input'))));
    expect(input.getSemanticsData().identifier, 'clarification-free-input');
    expect({input.id, question.id, year.id, submit.id}, hasLength(4));
    expect(question.getSemanticsData().label, frequency.prompt);
    expect(year.getSemanticsData().flagsCollection.isInMutuallyExclusiveGroup,
        isTrue);
    expect(year.getSemanticsData().label, contains('Recommended'));
    expect(submit.getSemanticsData().flagsCollection.isButton, isTrue);

    await tester.tap(find.bySemanticsIdentifier('clarification-free-input'));
    await tester.enterText(
        find.byKey(const ValueKey('clarification-free-input')),
        'Every six months');
    await tester.pumpAndSettle();
    expect(input.getSemanticsData().flagsCollection.isFocused, Tristate.isTrue);
    expect(input.getSemanticsData().value, 'Every six months');
    semantics.dispose();
  });

  testWidgets(
      'outside header and question taps dismiss without changing answers',
      (tester) async {
    for (final type in ClarificationInputType.values) {
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
              appBar: AppBar(title: const Text('Sara conversation')),
              body: SingleChildScrollView(
                  child: ClarificationQuestionCard(
                      key: ValueKey(type),
                      question: ClarificationQuestion(
                          prompt: 'Choose the detail for your goal',
                          field: type.name,
                          inputType: type),
                      onAnswer: (_) async {})))));
      await tester.pumpAndSettle();
      final fields = ['clarification-free-input'];
      for (final key in fields) {
        final field = find.byKey(ValueKey(key));
        final editable =
            find.descendant(of: field, matching: find.byType(EditableText));
        final controller = tester.widget<TextField>(field).controller!;
        final focus = tester.widget<EditableText>(editable).focusNode;
        for (final outside in [
          find.text('Sara conversation'),
          find.text('Choose the detail for your goal'),
        ]) {
          await tester.enterText(
              field, key.endsWith('free-input') ? 'My answer' : '15');
          controller.selection = const TextSelection.collapsed(offset: 1);
          await tester.pump();
          final value = controller.value;
          expect(focus.hasFocus, isTrue,
              reason: '$type $key before outside tap');
          await tester.tap(outside);
          await tester.pumpAndSettle();
          expect(focus.hasFocus, isFalse, reason: '$type $key outside tap');
          expect(controller.value, value, reason: '$type $key retained answer');
          await tester.tap(field);
          await tester.pumpAndSettle();
          expect(focus.hasFocus, isTrue, reason: '$type $key inside editing');
          expect(controller.text, value.text);
        }
      }
    }
  });

  testWidgets(
      'typed input semantics preserve field bounds, voice and latest text',
      (tester) async {
    final semantics = tester.ensureSemantics();
    final controller = TextEditingController();
    final focus = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focus.dispose);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ClarificationQuestionCard(
      question: const ClarificationQuestion(
          prompt: 'How much should it increase?',
          inputType: ClarificationInputType.percentage,
          field: 'stepUpPercent'),
      answerController: controller,
      answerFocusNode: focus,
      answerSuffix: IconButton(
          tooltip: 'Speak your answer',
          onPressed: () {},
          icon: const Icon(Icons.mic)),
      onAnswer: (_) async {},
    ))));
    await tester.pumpAndSettle();
    final primary = tester
        .getSemantics(find.byKey(const ValueKey('clarification-free-input')));
    expect(find.byKey(const ValueKey('clarification-primary-input')),
        findsNothing);
    expect(find.byType(TextField), findsOneWidget);
    final voice = tester.getSemantics(find.byTooltip('Speak your answer'));
    expect(primary.getSemanticsData().flagsCollection.isTextField, isTrue);
    expect(primary.getSemanticsData().label, contains('Percentage'));
    expect(primary.rect.size,
        tester.getSize(find.byKey(const ValueKey('clarification-free-input'))));
    expect(primary.getSemanticsData().identifier, 'clarification-free-input');
    expect({primary.id, voice.id}, hasLength(2));
    expect(voice.getSemanticsData().flagsCollection.isButton, isTrue);
    await tester.enterText(
        find.byKey(const ValueKey('clarification-free-input')), '10');
    controller.text = 'Actually fifteen percent';
    focus.requestFocus();
    await tester.pumpAndSettle();
    final free = tester
        .getSemantics(find.byKey(const ValueKey('clarification-free-input')));
    expect(find.byKey(const ValueKey('clarification-primary-input')),
        findsNothing);
    expect(find.byType(TextField), findsOneWidget);
    expect(free.getSemanticsData().value, 'Actually fifteen percent');
    expect(free.id, primary.id);
    expect(free.getSemanticsData().flagsCollection.isFocused, Tristate.isTrue);
    semantics.dispose();
  });

  testWidgets(
      'recommendation is explicit; custom input overrides an earlier choice',
      (tester) async {
    final answers = <String>[];
    await show(tester, frequency, (value) async {
      answers.add(value);
    });
    expect(find.text('Recommended'), findsOneWidget);
    expect(answers, isEmpty);
    expect(tester.getTopLeft(find.text('Every year')).dy,
        lessThan(tester.getTopLeft(find.text('Every month')).dy));
    await tester.tap(find.byKey(const ValueKey('clarification-option-year')));
    await tester.tap(find.byKey(const ValueKey('clarification-custom-answer')));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byKey(const ValueKey('clarification-free-input')),
        'Every month after payday');
    await tester.pumpAndSettle();
    await tester
        .ensureVisible(find.byKey(const ValueKey('clarification-submit')));
    await tester.tap(find.byKey(const ValueKey('clarification-submit')));
    await tester.pumpAndSettle();
    expect(answers, ['Every month after payday']);
  });

  testWidgets('choosing after typing submits that latest selection',
      (tester) async {
    final answers = <String>[];
    await show(tester, frequency, (value) async {
      answers.add(value);
    });
    await tester.tap(find.byKey(const ValueKey('clarification-custom-answer')));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byKey(const ValueKey('clarification-free-input')),
        'Every six months');
    await tester.tap(find.byKey(const ValueKey('clarification-option-year')));
    await tester.pumpAndSettle();
    await tester
        .ensureVisible(find.byKey(const ValueKey('clarification-submit')));
    await tester.tap(find.byKey(const ValueKey('clarification-submit')));
    await tester.pumpAndSettle();
    expect(answers, ['Increase it every year.']);
  });

  testWidgets(
      'typed percentage can be replaced by a natural-language correction',
      (tester) async {
    final answers = <String>[];
    await show(
        tester,
        const ClarificationQuestion(
            prompt: 'How much should it increase?',
            inputType: ClarificationInputType.percentage,
            field: 'stepUpPercent'), (value) async {
      answers.add(value);
    });
    final primary = find.byKey(const ValueKey('clarification-free-input'));
    expect(tester.widget<TextField>(primary).keyboardType, TextInputType.text);
    await tester.enterText(primary, '10');
    await tester.pumpAndSettle();
    final free = find.byKey(const ValueKey('clarification-free-input'));
    expect(tester.widget<TextField>(free).keyboardType, TextInputType.text);
    expect(tester.widget<TextField>(free).controller!.text, '10');
    await tester.enterText(free, 'Actually, increase it by fifteen percent');
    await tester
        .ensureVisible(find.byKey(const ValueKey('clarification-submit')));
    await tester.tap(find.byKey(const ValueKey('clarification-submit')));
    await tester.pumpAndSettle();
    expect(answers, ['Actually, increase it by fifteen percent']);
  });

  testWidgets('one pending answer cannot be submitted twice', (tester) async {
    final finish = Completer<void>();
    final answers = <String>[];
    await show(tester, frequency, (value) async {
      answers.add(value);
      await finish.future;
    });
    await tester.tap(find.byKey(const ValueKey('clarification-option-year')));
    final submit = find.byKey(const ValueKey('clarification-submit'));
    await tester.tap(submit);
    await tester.pump();
    await tester.tap(submit);
    await tester.pump();
    expect(answers, ['Increase it every year.']);
    finish.complete();
    await tester.pumpAndSettle();
  });

  testWidgets('date picker selection remains editable through free text',
      (tester) async {
    final answers = <String>[];
    await show(
        tester,
        const ClarificationQuestion(
            prompt: 'When should saving start?',
            inputType: ClarificationInputType.date,
            field: 'recurrenceAnchorDate'), (value) async {
      answers.add(value);
    });
    await tester.tap(find.byKey(const ValueKey('clarification-free-input')));
    await tester.pumpAndSettle();
    expect(find.byType(DatePickerDialog), findsNothing);
    await tester.tap(find.byTooltip('Choose a date'));
    await tester.pumpAndSettle();
    expect(find.byType(DatePickerDialog), findsOneWidget);
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byKey(const ValueKey('clarification-free-input')),
        'Start on the first of next month instead');
    await tester
        .ensureVisible(find.byKey(const ValueKey('clarification-submit')));
    await tester.tap(find.byKey(const ValueKey('clarification-submit')));
    await tester.pumpAndSettle();
    expect(answers, ['Start on the first of next month instead']);
  });

  testWidgets('all input types keep a free-text answer at enlarged phone text',
      (tester) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    for (final type in ClarificationInputType.values) {
      final answers = <String>[];
      final question = ClarificationQuestion(
          prompt: 'Please choose the next detail for your goal',
          inputType: type,
          field: type.name,
          options: frequency.options,
          recommendedOptionId: 'year');
      await tester.pumpWidget(MaterialApp(
          home: MediaQuery(
              data: const MediaQueryData(textScaler: TextScaler.linear(1.5)),
              child: Scaffold(
                  body: SingleChildScrollView(
                      padding: const EdgeInsets.all(16),
                      child: ClarificationQuestionCard(
                          key: ValueKey(type),
                          question: question,
                          onAnswer: (answer) async {
                            answers.add(answer);
                          }))))));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsNothing);
      await tester.ensureVisible(
          find.byKey(const ValueKey('clarification-custom-answer')));
      await tester
          .tap(find.byKey(const ValueKey('clarification-custom-answer')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('clarification-answer-mode')),
          findsNothing);
      final free = find.byKey(const ValueKey('clarification-free-input'));
      await tester.ensureVisible(free);
      await tester.enterText(free, 'Actually, use my latest answer');
      final submit = find.byKey(const ValueKey('clarification-submit'));
      await tester.ensureVisible(submit);
      await tester.pumpAndSettle();
      await tester.tap(submit);
      await tester.pumpAndSettle();
      expect(answers, ['Actually, use my latest answer'], reason: type.name);
      expect(tester.takeException(), isNull, reason: type.name);
    }
  });

  testWidgets('voice/controller input supersedes a selected option',
      (tester) async {
    final input = TextEditingController();
    addTearDown(input.dispose);
    final answers = <String>[];
    var manualChanges = 0;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
      body: ClarificationQuestionCard(
          question: frequency,
          answerController: input,
          onManualInput: () => manualChanges++,
          onAnswer: (answer) async {
            answers.add(answer);
          }),
    )));
    await tester.tap(find.byKey(const ValueKey('clarification-option-year')));
    final manualBeforeVoice = manualChanges;
    input.text = 'Every six months';
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('clarification-submit')));
    await tester.pumpAndSettle();
    expect(answers, ['Every six months']);
    expect(manualChanges, manualBeforeVoice,
        reason: 'A programmatic voice result is not another manual input');
    await tester.pumpWidget(const SizedBox());
    expect(() => input.text = 'Still owned by the composer', returnsNormally);
  });

  testWidgets(
      'money answer has one stable field without mode switches or helper copy',
      (tester) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final input = TextEditingController();
    addTearDown(input.dispose);
    var manual = 0;
    const question = ClarificationQuestion(
        prompt: 'How much would you like to save?',
        inputType: ClarificationInputType.money,
        field: 'cycleAmount');
    await tester.pumpWidget(MaterialApp(
        home: RepaintBoundary(
            key: const ValueKey('money-card-render'),
            child: MediaQuery(
                data: const MediaQueryData(textScaler: TextScaler.linear(1.5)),
                child: Scaffold(
                    body: SingleChildScrollView(
                        padding: const EdgeInsets.all(16),
                        child: ClarificationQuestionCard(
                            question: question,
                            answerController: input,
                            onManualInput: () => manual++,
                            onAnswer: (_) async {})))))));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    expect(find.text('Amount'), findsOneWidget);
    expect(
        find.byKey(const ValueKey('clarification-free-input')), findsOneWidget);
    expect(find.text('Or type your own answer'), findsNothing);
    await tester.enterText(find.byType(TextField), '2500');
    input.selection = const TextSelection.collapsed(offset: 2);
    final draft = input.value;
    final beforeRebuild = manual;
    input.notifyListeners();
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).keyboardType,
        TextInputType.text);
    expect(input.value, draft);
    expect(manual, beforeRebuild);
    expect(find.text('Use words instead'), findsNothing);
    expect(
        find.byKey(const ValueKey('clarification-answer-mode')), findsNothing);
    input.text = 'Two thousand five hundred';
    await tester.pumpAndSettle();
    expect(input.text, 'Two thousand five hundred');
    expect(find.byType(TextField), findsOneWidget);
    expect(manual, beforeRebuild);
  });

  testWidgets(
      'provider choices alone never select the recommendation automatically',
      (tester) async {
    await show(tester, frequency, (_) async {});
    expect(find.byType(TextField), findsNothing);
    expect(
        tester
            .widget<FilledButton>(
                find.byKey(const ValueKey('clarification-submit')))
            .onPressed,
        isNull);
    final group =
        tester.widget<RadioGroup<String>>(find.byType(RadioGroup<String>));
    expect(group.groupValue, isNull);
    await tester.tap(find.byKey(const ValueKey('clarification-custom-answer')));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
  });

  testWidgets('same prompt with changed options clears the obsolete selection',
      (tester) async {
    await show(tester, frequency, (_) async {});
    await tester.tap(find.byKey(const ValueKey('clarification-option-year')));
    await tester.pumpAndSettle();
    await show(
        tester,
        ClarificationQuestion(
            prompt: frequency.prompt,
            inputType: frequency.inputType,
            field: frequency.field,
            options: const [
              ClarificationOption(
                  id: 'quarter',
                  label: 'Every quarter',
                  value: 'Every three months')
            ]),
        (_) async {});
    expect(
        find.byKey(const ValueKey('clarification-option-year')), findsNothing);
    expect(
        tester
            .widget<RadioGroup<String>>(find.byType(RadioGroup<String>))
            .groupValue,
        isNull);
    expect(
        tester
            .widget<FilledButton>(
                find.byKey(const ValueKey('clarification-submit')))
            .onPressed,
        isNull);
    expect(find.byType(TextField), findsNothing);
  });

  testWidgets(
      'new question definition clears typed draft even with same prompt',
      (tester) async {
    const first = ClarificationQuestion(
        prompt: 'Which amount?',
        inputType: ClarificationInputType.money,
        field: 'cycleAmount');
    await show(tester, first, (_) async {});
    await tester.enterText(find.byType(TextField), '3500');
    await show(
        tester,
        const ClarificationQuestion(
            prompt: 'Which amount?',
            inputType: ClarificationInputType.money,
            field: 'targetAmount'),
        (_) async {});
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty);
    expect(
        tester
            .widget<FilledButton>(
                find.byKey(const ValueKey('clarification-submit')))
            .onPressed,
        isNull);
  });

  testWidgets(
      'date cancellation preserves draft; stale picker cannot answer new question',
      (tester) async {
    final input = TextEditingController(text: '2028-01-15');
    addTearDown(input.dispose);
    var question = const ClarificationQuestion(
        prompt: 'When should saving start?',
        inputType: ClarificationInputType.date,
        field: 'recurrenceAnchorDate');
    late StateSetter update;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: StatefulBuilder(builder: (context, setState) {
      update = setState;
      return ClarificationQuestionCard(
          question: question, answerController: input, onAnswer: (_) async {});
    }))));
    await tester.tap(find.byTooltip('Choose a date'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(input.text, '2028-01-15');
    await tester.tap(find.byTooltip('Choose a date'));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(DatePickerDialog), findsNothing);
    expect(input.text, '2028-01-15');
    await tester.tap(find.byTooltip('Choose a date'));
    await tester.pumpAndSettle();
    update(() => question = const ClarificationQuestion(
        prompt: 'When should saving start?',
        inputType: ClarificationInputType.text,
        field: 'goalName'));
    await tester.pump();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(input.text, isEmpty);
    expect(find.byType(TextField), findsOneWidget);
    expect(
        tester
            .widget<FilledButton>(
                find.byKey(const ValueKey('clarification-submit')))
            .onPressed,
        isNull);
  });

  testWidgets('disabled card cannot change choice or submit existing draft',
      (tester) async {
    final input = TextEditingController(text: 'Existing answer');
    addTearDown(input.dispose);
    final answers = <String>[];
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ClarificationQuestionCard(
                question: frequency,
                enabled: false,
                answerController: input,
                onAnswer: (answer) async => answers.add(answer)))));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).enabled, isFalse);
    expect(
        tester
            .widget<FilledButton>(
                find.byKey(const ValueKey('clarification-submit')))
            .onPressed,
        isNull);
    await tester.tap(find.byKey(const ValueKey('clarification-option-year')));
    await tester.tap(find.byKey(const ValueKey('clarification-submit')));
    await tester.pumpAndSettle();
    expect(answers, isEmpty);
    expect(input.text, 'Existing answer');
  });

  testWidgets(
      'replaced external input and focus detach from the old owners safely',
      (tester) async {
    final first = TextEditingController();
    final next = TextEditingController(text: 'Voice supplied latest answer');
    final firstFocus = FocusNode();
    final nextFocus = FocusNode();
    addTearDown(first.dispose);
    addTearDown(next.dispose);
    addTearDown(firstFocus.dispose);
    addTearDown(nextFocus.dispose);
    Future<void> mount(TextEditingController input, FocusNode focus) =>
        tester.pumpWidget(MaterialApp(
            home: Scaffold(
                body: ClarificationQuestionCard(
                    question: frequency,
                    answerController: input,
                    answerFocusNode: focus,
                    onAnswer: (_) async {}))));
    await mount(first, firstFocus);
    await tester.pumpAndSettle();
    await mount(next, nextFocus);
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).controller,
        same(next));
    expect(tester.widget<TextField>(find.byType(TextField)).focusNode,
        same(nextFocus));
    first.text = 'Detached stale text';
    firstFocus.requestFocus();
    await tester.pumpAndSettle();
    expect(next.text, 'Voice supplied latest answer');
    await tester.pumpWidget(const SizedBox());
    expect(() => first.text = 'Still externally owned', returnsNormally);
    expect(() => next.text = 'Still externally owned', returnsNormally);
  });

  testWidgets(
      'replacing controller while calendar is open ignores its stale result',
      (tester) async {
    final first = TextEditingController(text: '2028-01-15');
    final latest = TextEditingController(text: '2029-05-12');
    addTearDown(first.dispose);
    addTearDown(latest.dispose);
    var current = first;
    late StateSetter update;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: StatefulBuilder(builder: (context, setState) {
      update = setState;
      return ClarificationQuestionCard(
          question: const ClarificationQuestion(
              prompt: 'Start date?',
              inputType: ClarificationInputType.date,
              field: 'startDate'),
          answerController: current,
          onAnswer: (_) async {});
    }))));
    await tester.tap(find.byTooltip('Choose a date'));
    await tester.pumpAndSettle();
    update(() => current = latest);
    await tester.pump();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(latest.text, '2029-05-12');
    expect(first.text, '2028-01-15');
  });

  testWidgets('a newer voice draft survives completion of the open calendar',
      (tester) async {
    final input = TextEditingController(text: '2028-01-15');
    addTearDown(input.dispose);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ClarificationQuestionCard(
                question: const ClarificationQuestion(
                    prompt: 'Start date?',
                    inputType: ClarificationInputType.date,
                    field: 'startDate'),
                answerController: input,
                onAnswer: (_) async {}))));
    await tester.tap(find.byTooltip('Choose a date'));
    await tester.pumpAndSettle();
    input.text = 'Start next month instead';
    await tester.pump();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(input.text, 'Start next month instead');
    expect(find.byType(TextField), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).keyboardType,
        TextInputType.text);
  });

  test('question round-trip retains choices and recommendation, never actions',
      () {
    final decoded = ClarificationQuestion.fromJson(frequency.toJson());
    expect(decoded.toJson(), frequency.toJson());
    expect(
        () => ClarificationQuestion.fromJson(
            {...frequency.toJson(), 'recommendedOptionId': 'missing'}),
        throwsFormatException);
    expect(
        () => ClarificationQuestion.fromJson({
              ...frequency.toJson(),
              'options': [
                frequency.options.first.toJson(),
                frequency.options.first.toJson()
              ]
            }),
        throwsFormatException);
    expect(
        ClarificationQuestion.fromJson(
            {...frequency.toJson(), 'inputType': 'future-input'}).inputType,
        ClarificationInputType.text);
  });
}
