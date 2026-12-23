import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/widgets/app_message_host.dart';

void main() {
  tearDown(AppMessageController.instance.reset);

  testWidgets('deduplicates identical messages and does not move a docked FAB',
      (tester) async {
    const fabKey = ValueKey('test-fab');

    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => AppMessageHost(
          child: child ?? const SizedBox.shrink(),
        ),
        home: Scaffold(
          body: const SizedBox.expand(),
          floatingActionButton: FloatingActionButton(
            key: fabKey,
            onPressed: null,
            child: const Icon(Icons.add_rounded),
          ),
          floatingActionButtonLocation:
              FloatingActionButtonLocation.centerDocked,
          bottomNavigationBar: const BottomAppBar(
            shape: CircularNotchedRectangle(),
            child: SizedBox(height: 64),
          ),
        ),
      ),
    );

    final fabBefore = tester.getRect(find.byKey(fabKey));
    expect(
      AppMessageController.instance.show(
        'Draft restored',
        'Your unfinished form is ready to continue.',
      ),
      isTrue,
    );
    expect(
      AppMessageController.instance.show(
        'Draft restored',
        'Your unfinished form is ready to continue.',
      ),
      isFalse,
    );
    await tester.pumpAndSettle();

    expect(find.text('Draft restored'), findsOneWidget);
    expect(tester.getRect(find.byKey(fabKey)), fabBefore);
  });

  testWidgets('supports a single accessible action and replaces old feedback',
      (tester) async {
    final semantics = tester.ensureSemantics();
    try {
      var undone = false;
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => AppMessageHost(
            child: child ?? const SizedBox.shrink(),
          ),
          home: const Scaffold(body: SizedBox.expand()),
        ),
      );

      AppMessageController.instance.show('Saved', 'Goal updated.');
      AppMessageController.instance.show(
        'Goal deleted',
        'Family holiday',
        actionLabel: 'Undo',
        onAction: () => undone = true,
      );
      await tester.pumpAndSettle();

      expect(find.text('Saved'), findsNothing);
      expect(find.text('Goal deleted'), findsOneWidget);
      expect(find.bySemanticsLabel('Undo'), findsOneWidget);
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();

      expect(undone, isTrue);
      expect(find.text('Goal deleted'), findsNothing);
    } finally {
      semantics.dispose();
    }
  });

  for (final size in [const Size(390, 844), const Size(1280, 800)]) {
    for (final reduceMotion in [false, true]) {
      testWidgets(
          'enlarged feedback reserves controls $size motion=$reduceMotion',
          (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final draft = TextEditingController(text: 'Unsaved draft');
        addTearDown(draft.dispose);
        var selected = false;
        var undone = false;
        const tabKey = ValueKey('archive-tab');
        const fieldKey = ValueKey('draft-field');
        const fabKey = ValueKey('stable-fab');
        await tester.pumpWidget(MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: const TextScaler.linear(1.5),
              disableAnimations: reduceMotion,
              padding: const EdgeInsets.only(top: 24, bottom: 16),
              viewInsets: const EdgeInsets.only(bottom: 260),
            ),
            child: AppMessageHost(child: child!),
          ),
          home: Scaffold(
            appBar: AppBar(title: const Text('Goals')),
            body: ListView(children: [
              TextButton(
                key: tabKey,
                onPressed: () => selected = true,
                child: const Text('Archived'),
              ),
              TextField(key: fieldKey, controller: draft),
            ]),
            floatingActionButton: const FloatingActionButton(
              key: fabKey,
              onPressed: null,
              child: Icon(Icons.add),
            ),
          ),
        ));
        await tester.tap(find.byKey(fieldKey));
        await tester.pump();
        final field = tester.element(find.byKey(fieldKey));
        final fabBefore = tester.getRect(find.byKey(fabKey));
        AppMessageController.instance.show(
          'Goal archived',
          '"Family holiday and emergency reserve" is archived. Your history is preserved.',
          duration: const Duration(seconds: 30),
          actionLabel: 'Undo',
          onAction: () => undone = true,
        );
        await tester.pump();
        // Feedback must be fully readable on its first rendered frame, even
        // when the platform permits motion. Check rendered ancestor opacity.
        final fades = tester.widgetList<FadeTransition>(find.ancestor(
          of: find.text('Goal archived'),
          matching: find.byType(FadeTransition),
        ));
        for (final fade in fades) {
          expect(fade.opacity.value, 1);
        }
        // The intermediate frame must also reserve space for navigation.
        final card = find.ancestor(
            of: find.text('Goal archived'), matching: find.byType(Material));
        expect(
            tester
                .getRect(card.first)
                .overlaps(tester.getRect(find.byKey(tabKey))),
            isFalse);
        await tester.pumpAndSettle();
        expect(tester.getRect(find.byKey(fabKey)), fabBefore);
        await tester.tap(find.byKey(tabKey));
        expect(selected, isTrue);
        expect(tester.element(find.byKey(fieldKey)), same(field));
        expect(draft.text, 'Unsaved draft');
        expect(
            tester
                .widget<EditableText>(find.byType(EditableText))
                .focusNode
                .hasFocus,
            isTrue);
        await tester.tap(find.text('Undo'));
        await tester.pump();
        expect(find.text('Goal archived'), findsNothing);
        await tester.pumpAndSettle();
        expect(undone, isTrue);
        expect(draft.text, 'Unsaved draft');
        expect(tester.takeException(), isNull);
      });
    }
  }
}
