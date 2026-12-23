import 'package:flutter/material.dart';

import 'goalx_palette.dart';

/// High-contrast colors for selected controls and explanatory surfaces.
///
/// Components should use these paired roles instead of combining an arbitrary
/// translucent fill with the normal surface text colors. Every foreground pair
/// is intentionally AAA contrast so state and copy remain legible at a glance.
/// Black remains the primary action color; this extension carries GoalX's
/// restrained blue accent for focus, selection, progress, and information.
@immutable
class InteractionStateColors extends ThemeExtension<InteractionStateColors> {
  const InteractionStateColors({
    required this.selectedBackground,
    required this.selectedForeground,
    required this.selectedSecondaryForeground,
    required this.selectedBorder,
    required this.unselectedBackground,
    required this.unselectedForeground,
    required this.unselectedSecondaryForeground,
    required this.unselectedBorder,
    required this.informationBackground,
    required this.informationForeground,
    required this.informationSecondaryForeground,
    this.informationErrorForeground = const Color(0xFFA02020),
    this.informationBorder = GoalXPalette.lightAccentBorder,
    this.successBackground = const Color(0xFFE8F5E9),
    this.successForeground = const Color(0xFF1B5E20),
    this.warningBackground = const Color(0xFFFFF4E5),
    this.warningForeground = const Color(0xFF8A4B00),
  });

  final Color selectedBackground;
  final Color selectedForeground;
  final Color selectedSecondaryForeground;
  final Color selectedBorder;
  final Color unselectedBackground;
  final Color unselectedForeground;
  final Color unselectedSecondaryForeground;
  final Color unselectedBorder;
  final Color informationBackground;
  final Color informationForeground;
  final Color informationSecondaryForeground;
  final Color informationErrorForeground;
  final Color informationBorder;
  final Color successBackground;
  final Color successForeground;
  final Color warningBackground;
  final Color warningForeground;

  static const light = InteractionStateColors(
    selectedBackground: GoalXPalette.lightAccentSurface,
    selectedForeground: GoalXPalette.lightAccentForeground,
    selectedSecondaryForeground: GoalXPalette.lightAccentSecondaryForeground,
    selectedBorder: GoalXPalette.lightAccent,
    unselectedBackground: GoalXPalette.lightSurface,
    unselectedForeground: GoalXPalette.lightTextPrimary,
    unselectedSecondaryForeground: Color(0xFF37352F),
    unselectedBorder: Color(0xFF8A8A8A),
    informationBackground: GoalXPalette.lightAccentSurface,
    informationForeground: GoalXPalette.lightAccentForeground,
    informationSecondaryForeground: GoalXPalette.lightAccentSecondaryForeground,
    informationErrorForeground: Color(0xFFA02020),
    informationBorder: GoalXPalette.lightAccentBorder,
    successBackground: Color(0xFFE8F5E9),
    successForeground: Color(0xFF1B5E20),
    warningBackground: Color(0xFFFFF4E5),
    warningForeground: Color(0xFF8A4B00),
  );

  static const dark = InteractionStateColors(
    selectedBackground: GoalXPalette.darkAccentSurface,
    selectedForeground: GoalXPalette.darkAccentForeground,
    selectedSecondaryForeground: GoalXPalette.darkAccentSecondaryForeground,
    selectedBorder: GoalXPalette.darkAccent,
    unselectedBackground: GoalXPalette.darkSurface,
    unselectedForeground: GoalXPalette.darkTextPrimary,
    unselectedSecondaryForeground: Color(0xFFE2E2E2),
    unselectedBorder: Color(0xFF707070),
    informationBackground: GoalXPalette.darkAccentSurface,
    informationForeground: GoalXPalette.darkAccentForeground,
    informationSecondaryForeground: GoalXPalette.darkAccentSecondaryForeground,
    informationErrorForeground: Color(0xFFFFB4AB),
    informationBorder: GoalXPalette.darkAccentBorder,
    successBackground: Color(0xFF142D1C),
    successForeground: Color(0xFF81C784),
    warningBackground: Color(0xFF332510),
    warningForeground: Color(0xFFFFB74D),
  );

  static InteractionStateColors of(BuildContext context) {
    final colors = Theme.of(context).extension<InteractionStateColors>();
    // Keep isolated widgets/tests safe when they provide a minimal ThemeData.
    // The production app registers this extension in both AppTheme variants.
    return colors ??
        (Theme.of(context).brightness == Brightness.dark ? dark : light);
  }

  @override
  InteractionStateColors copyWith({
    Color? selectedBackground,
    Color? selectedForeground,
    Color? selectedSecondaryForeground,
    Color? selectedBorder,
    Color? unselectedBackground,
    Color? unselectedForeground,
    Color? unselectedSecondaryForeground,
    Color? unselectedBorder,
    Color? informationBackground,
    Color? informationForeground,
    Color? informationSecondaryForeground,
    Color? informationErrorForeground,
    Color? informationBorder,
    Color? successBackground,
    Color? successForeground,
    Color? warningBackground,
    Color? warningForeground,
  }) {
    return InteractionStateColors(
      selectedBackground: selectedBackground ?? this.selectedBackground,
      selectedForeground: selectedForeground ?? this.selectedForeground,
      selectedSecondaryForeground:
          selectedSecondaryForeground ?? this.selectedSecondaryForeground,
      selectedBorder: selectedBorder ?? this.selectedBorder,
      unselectedBackground: unselectedBackground ?? this.unselectedBackground,
      unselectedForeground: unselectedForeground ?? this.unselectedForeground,
      unselectedSecondaryForeground:
          unselectedSecondaryForeground ?? this.unselectedSecondaryForeground,
      unselectedBorder: unselectedBorder ?? this.unselectedBorder,
      informationBackground:
          informationBackground ?? this.informationBackground,
      informationForeground:
          informationForeground ?? this.informationForeground,
      informationSecondaryForeground:
          informationSecondaryForeground ?? this.informationSecondaryForeground,
      informationErrorForeground:
          informationErrorForeground ?? this.informationErrorForeground,
      informationBorder: informationBorder ?? this.informationBorder,
      successBackground: successBackground ?? this.successBackground,
      successForeground: successForeground ?? this.successForeground,
      warningBackground: warningBackground ?? this.warningBackground,
      warningForeground: warningForeground ?? this.warningForeground,
    );
  }

  @override
  InteractionStateColors lerp(
    covariant InteractionStateColors? other,
    double t,
  ) {
    if (other == null) return this;
    // Foregrounds and their backgrounds are contrast pairs. Interpolating them
    // independently makes both mid-grey halfway through a light/dark theme
    // transition, so switch the complete palette as one atomic state instead.
    return t < 0.5 ? this : other;
  }
}
