import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/modules/ai_chatbot/models/conversation.dart';
import 'package:goal_x/modules/ai_chatbot/widgets/conversation_drawer.dart';
import 'package:goal_x/theme/design_tokens.dart';
import 'package:goal_x/theme/interaction_state_colors.dart';
import 'package:goal_x/utils/app_theme.dart';
import 'package:goal_x/widgets/goal_plan_summary.dart';

void main() {
  testWidgets('history hides the repeated opening message but keeps the title',
      (tester) async {
    const opening =
        'For my existing goal due Jan 1, 2027, change only the monthly amount.';
    final conversation = Conversation(
      id: 'saved-conversation',
      userId: 'owner',
      title: Conversation.generateTitle(opening),
      preview: opening,
      createdAt: DateTime(2026, 10, 21),
      updatedAt: DateTime(2026, 10, 21),
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ConversationHistoryTile(
          conversation: conversation,
          isSelected: true,
          onTap: () {},
          onRename: () {},
          onDelete: () {},
          onPin: () {},
        ),
      ),
    ));
    expect(find.text(conversation.title), findsOneWidget);
    expect(find.text(opening), findsNothing);
    expect(
        conversation
            .copyWith(preview: 'Keep the deadline unchanged.')
            .historyPreview,
        'Keep the deadline unchanged.');
    expect(conversation.copyWith(title: 'My savings plan').historyPreview,
        opening);
  });

  for (final entry in <String, ThemeData>{
    'light': AppTheme.lightTheme(),
    'dark': AppTheme.darkTheme(),
  }.entries) {
    test('${entry.key} interaction roles meet AAA text contrast', () {
      final colors = entry.value.extension<InteractionStateColors>();
      expect(colors, isNotNull);

      expect(
        _contrast(colors!.selectedForeground, colors.selectedBackground),
        greaterThanOrEqualTo(7),
      );
      expect(
        _contrast(
          colors.selectedSecondaryForeground,
          colors.selectedBackground,
        ),
        greaterThanOrEqualTo(7),
      );
      expect(
        _contrast(
          colors.informationForeground,
          colors.informationBackground,
        ),
        greaterThanOrEqualTo(7),
      );
      expect(
        _contrast(
          colors.informationSecondaryForeground,
          colors.informationBackground,
        ),
        greaterThanOrEqualTo(7),
      );
      expect(
        _contrast(
          colors.informationErrorForeground,
          colors.informationBackground,
        ),
        greaterThanOrEqualTo(7),
      );
      expect(
        _contrast(colors.unselectedForeground, colors.unselectedBackground),
        greaterThanOrEqualTo(7),
      );
      expect(
        _contrast(
          colors.unselectedSecondaryForeground,
          colors.unselectedBackground,
        ),
        greaterThanOrEqualTo(7),
      );
      expect(
        _contrast(colors.unselectedBorder, colors.unselectedBackground),
        greaterThanOrEqualTo(3),
      );
      expect(
        _contrast(
          entry.value.colorScheme.onPrimaryContainer,
          entry.value.colorScheme.primaryContainer,
        ),
        greaterThanOrEqualTo(7),
      );
      expect(entry.value.chipTheme.selectedColor, colors.selectedBackground);
      expect(entry.value.chipTheme.checkmarkColor, colors.selectedForeground);
      expect(
        entry.value.segmentedButtonTheme.style?.backgroundColor?.resolve(
          const {WidgetState.selected},
        ),
        colors.selectedBackground,
      );
      expect(
        entry.value.segmentedButtonTheme.style?.foregroundColor?.resolve(
          const {WidgetState.selected},
        ),
        colors.selectedForeground,
      );

      final selectedStates = <WidgetState>{WidgetState.selected};
      expect(
        entry.value.switchTheme.trackColor?.resolve(selectedStates),
        colors.selectedBackground,
      );
      expect(
        entry.value.switchTheme.thumbColor?.resolve(selectedStates),
        colors.selectedForeground,
      );
      expect(
        _contrast(
          entry.value.switchTheme.thumbColor!.resolve(selectedStates)!,
          entry.value.switchTheme.trackColor!.resolve(selectedStates)!,
        ),
        greaterThanOrEqualTo(7),
      );

      // Adaptive switches normally discard SwitchThemeData on iOS. GoalX's
      // app-level adaptation must preserve it so controls never become green.
      final adaptiveTheme = entry.value
          .getAdaptation<SwitchThemeData>()
          ?.adapt(entry.value, entry.value.switchTheme);
      expect(adaptiveTheme, isNotNull);
      expect(
        adaptiveTheme!.trackColor?.resolve(selectedStates),
        colors.selectedBackground,
      );

      final colorScheme = entry.value.colorScheme;
      expect(entry.value.scaffoldBackgroundColor, isNot(colorScheme.surface));
      expect(colorScheme.secondaryContainer, colors.selectedBackground);
      expect(colorScheme.onSecondaryContainer, colors.selectedForeground);
      expect(colorScheme.tertiary, colors.selectedBorder);
      expect(
        _contrast(colorScheme.onSecondary, colorScheme.secondary),
        greaterThanOrEqualTo(4.5),
      );

      final focusedBorder =
          entry.value.inputDecorationTheme.focusedBorder as OutlineInputBorder;
      expect(focusedBorder.borderSide.color, colors.selectedBorder);
      expect(
        entry.value.bottomNavigationBarTheme.selectedItemColor,
        colors.selectedBorder,
      );
      expect(
        entry.value.datePickerTheme.dayBackgroundColor?.resolve(
          selectedStates,
        ),
        colorScheme.secondary,
      );

      final cardShape = entry.value.cardTheme.shape as RoundedRectangleBorder;
      expect(
        cardShape.borderRadius,
        BorderRadius.circular(DesignTokens.cardRadius),
      );
      expect(entry.value.cardTheme.elevation, 1);
      expect(entry.value.cardTheme.clipBehavior, Clip.antiAlias);
      expect(entry.value.cardTheme.surfaceTintColor, Colors.transparent);

      final primaryButton = entry.value.elevatedButtonTheme.style!;
      final primaryBackground = primaryButton.backgroundColor!.resolve({})!;
      final primaryForeground = primaryButton.foregroundColor!.resolve({})!;
      expect(
        _contrast(primaryForeground, primaryBackground),
        greaterThanOrEqualTo(7),
      );
      expect(primaryBackground, isNot(colorScheme.secondary));
    });
  }

  test('interaction roles switch atomically during theme transitions', () {
    expect(
      InteractionStateColors.light.lerp(InteractionStateColors.dark, 0.49),
      same(InteractionStateColors.light),
    );
    expect(
      InteractionStateColors.light.lerp(InteractionStateColors.dark, 0.5),
      same(InteractionStateColors.dark),
    );

    for (final t in <double>[0, 0.25, 0.49, 0.5, 0.75, 1]) {
      final colors = InteractionStateColors.light.lerp(
        InteractionStateColors.dark,
        t,
      );
      expect(
        _contrast(colors.selectedForeground, colors.selectedBackground),
        greaterThanOrEqualTo(7),
      );
      expect(
        _contrast(
          colors.informationErrorForeground,
          colors.informationBackground,
        ),
        greaterThanOrEqualTo(7),
      );
    }
  });

  for (final entry in <String, ThemeData>{
    'light': AppTheme.lightTheme(),
    'dark': AppTheme.darkTheme(),
  }.entries) {
    testWidgets(
      '${entry.key} selected conversation keeps preview readable',
      (tester) async {
        final conversation = Conversation(
          id: 'conversation-id',
          userId: 'user-id',
          title: 'Monthly EMI planning',
          preview: 'Keep the next payment ready before its due date.',
          createdAt: DateTime(2026, 7, 20),
          updatedAt: DateTime(2026, 7, 20),
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: entry.value,
            home: Scaffold(
              body: ConversationHistoryTile(
                conversation: conversation,
                isSelected: true,
                onTap: () {},
                onRename: () {},
                onDelete: () {},
                onPin: () {},
              ),
            ),
          ),
        );

        final colors = entry.value.extension<InteractionStateColors>()!;
        final title = tester.widget<Text>(find.text(conversation.title));
        final preview = tester.widget<Text>(find.text(conversation.preview!));
        final materials = tester.widgetList<Material>(
          find.ancestor(
            of: find.text(conversation.title),
            matching: find.byType(Material),
          ),
        );

        expect(
          materials.any(
            (material) => material.color == colors.selectedBackground,
          ),
          isTrue,
        );
        expect(title.style?.color, colors.selectedForeground);
        expect(preview.style?.fontSize, greaterThanOrEqualTo(14));
        expect(preview.style?.color, colors.selectedSecondaryForeground);
      },
    );
  }

  for (final entry in <String, ThemeData>{
    'light': AppTheme.lightTheme(),
    'dark': AppTheme.darkTheme(),
  }.entries) {
    testWidgets(
      '${entry.key} plan preview uses outlined information colors and readable type',
      (tester) async {
        final goal = SavingsGoal(
          title: 'Preview',
          type: GoalType.purchase.name,
          targetAmount: 0,
          targetDate: null,
          priority: Priority.medium.name,
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: entry.value,
            home: Scaffold(
              body: GoalPlanSummary(goal: goal, currencySymbol: '₹'),
            ),
          ),
        );

        final colors = entry.value.extension<InteractionStateColors>()!;
        final preview = tester.widget<Text>(find.text('Plan preview'));
        final lead = tester.widget<Text>(
          find.text('Enter your target amount to preview this plan.'),
        );
        final support = tester.widget<Text>(
          find.text(
            'You will record contributions manually. GoalX will not move money.',
          ),
        );
        final containers = tester.widgetList<Container>(
          find.ancestor(
            of: find.text('Plan preview'),
            matching: find.byType(Container),
          ),
        );
        final summary = containers.firstWhere((container) {
          final decoration = container.decoration;
          return decoration is BoxDecoration &&
              decoration.color == colors.informationBackground;
        });
        final decoration = summary.decoration! as BoxDecoration;

        expect(preview.style?.color, colors.informationForeground);
        expect(lead.style?.fontSize, 16);
        expect(lead.style?.color, colors.informationForeground);
        expect(support.style?.fontSize, 14);
        expect(support.style?.color, colors.informationSecondaryForeground);
        expect(decoration.border, isNotNull);
        expect(decoration.color, colors.informationBackground);
      },
    );
  }
}

double _contrast(Color first, Color second) {
  final bright = first.computeLuminance() > second.computeLuminance()
      ? first.computeLuminance()
      : second.computeLuminance();
  final dark = first.computeLuminance() > second.computeLuminance()
      ? second.computeLuminance()
      : first.computeLuminance();
  return (bright + 0.05) / (dark + 0.05);
}
