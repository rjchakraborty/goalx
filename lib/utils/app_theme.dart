import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:goal_x/theme/account_colors.dart';
import 'package:goal_x/theme/design_tokens.dart';
import 'package:goal_x/theme/goalx_palette.dart';
import 'package:goal_x/theme/interaction_state_colors.dart';

/// Flutter intentionally drops [SwitchThemeData] for adaptive iOS switches.
/// GoalX keeps the native geometry but applies the same semantic colors on
/// every platform so an enabled control never falls back to system green.
class _GoalXSwitchThemeAdaptation extends Adaptation<SwitchThemeData> {
  const _GoalXSwitchThemeAdaptation();

  @override
  SwitchThemeData adapt(ThemeData theme, SwitchThemeData defaultValue) =>
      defaultValue;
}

class AppTheme {
  static const String _fontFamily = 'Montserrat';

  static TextStyle _font({
    double? fontSize,
    FontWeight? fontWeight,
    Color? color,
    double? letterSpacing,
  }) {
    return TextStyle(
      fontFamily: _fontFamily,
      fontSize: fontSize,
      fontWeight: fontWeight,
      color: color,
      letterSpacing: letterSpacing,
    );
  }

  // Notion-like neutrals with one restrained blue semantic accent.
  static const Color _lightBackground = GoalXPalette.lightCanvas;
  static const Color _lightSurface = GoalXPalette.lightSurface;
  static const Color _lightTextPrimary = GoalXPalette.lightTextPrimary;
  static const Color _lightTextSecondary = GoalXPalette.lightTextSecondary;
  static const Color _lightTextHint = GoalXPalette.lightTextSecondary;
  static const Color _lightBorder = GoalXPalette.lightBorder;
  static const Color _lightDivider = GoalXPalette.lightBorder;

  static const Color _darkBackground = GoalXPalette.darkCanvas;
  static const Color _darkSurface = GoalXPalette.darkSurface;
  static const Color _darkTextPrimary = GoalXPalette.darkTextPrimary;
  static const Color _darkTextSecondary = GoalXPalette.darkTextSecondary;
  static const Color _darkTextHint = GoalXPalette.darkTextSecondary;
  static const Color _darkBorder = GoalXPalette.darkBorder;
  static const Color _darkDivider = GoalXPalette.darkBorder;

  // Public Static Color Getters
  // Note: Since these are static, they cannot detect theme mode dynamically.
  // For now, we'll provide the light theme colors as defaults.
  // For proper theme-aware colors, use Theme.of(context).colorScheme instead.

  static const Color primary = _lightTextPrimary;
  static const Color secondary = _lightTextSecondary;
  static const Color background = _lightBackground;
  static const Color cardBackground = _lightSurface;
  static const Color textPrimary = _lightTextPrimary;
  static const Color textSecondary = _lightTextSecondary;
  static const Color border = _lightBorder;
  static const Color divider = _lightDivider;
  static const Color success = Color(0xFF27AE60);
  static const Color warning = Color(0xFFF2994A);
  static const Color error = Color(0xFFEB5757);
  static const Color info = GoalXPalette.lightAccent;
  static const Color accent = GoalXPalette.lightAccent;
  static const Color accentSurface = GoalXPalette.lightAccentSurface;

  // Typography
  static TextTheme _buildTextTheme(Color primary, Color secondary) {
    return TextTheme(
      displayLarge: _font(
          fontSize: 32,
          fontWeight: FontWeight.bold,
          color: primary,
          letterSpacing: -0.5),
      displayMedium: _font(
          fontSize: 28,
          fontWeight: FontWeight.bold,
          color: primary,
          letterSpacing: -0.5),
      displaySmall: _font(
          fontSize: 24,
          fontWeight: FontWeight.bold,
          color: primary,
          letterSpacing: -0.5),
      headlineLarge: _font(
          fontSize: 22,
          fontWeight: FontWeight.w700,
          color: primary,
          letterSpacing: -0.5),
      headlineMedium: _font(
          fontSize: 20,
          fontWeight: FontWeight.w600,
          color: primary,
          letterSpacing: -0.5),
      headlineSmall:
          _font(fontSize: 18, fontWeight: FontWeight.w600, color: primary),
      titleLarge:
          _font(fontSize: 16, fontWeight: FontWeight.w600, color: primary),
      titleMedium:
          _font(fontSize: 15, fontWeight: FontWeight.w600, color: primary),
      titleSmall:
          _font(fontSize: 14, fontWeight: FontWeight.w600, color: primary),
      bodyLarge:
          _font(fontSize: 16, fontWeight: FontWeight.w400, color: primary),
      bodyMedium:
          _font(fontSize: 14, fontWeight: FontWeight.w400, color: secondary),
      labelLarge:
          _font(fontSize: 14, fontWeight: FontWeight.w500, color: primary),
      labelMedium:
          _font(fontSize: 12, fontWeight: FontWeight.w500, color: primary),
      labelSmall:
          _font(fontSize: 11, fontWeight: FontWeight.w500, color: secondary),
      bodySmall:
          _font(fontSize: 12, fontWeight: FontWeight.w400, color: secondary),
    );
  }

  static IconButtonThemeData _iconButtonTheme(Color foreground) {
    return IconButtonThemeData(
      style: ButtonStyle(
        foregroundColor: WidgetStatePropertyAll<Color>(foreground),
        iconSize: const WidgetStatePropertyAll<double>(
          DesignTokens.iconSizeMedium,
        ),
        minimumSize: const WidgetStatePropertyAll<Size>(
          Size.square(DesignTokens.minTouchTarget),
        ),
        padding: const WidgetStatePropertyAll<EdgeInsets>(
          EdgeInsets.all(DesignTokens.spacingM),
        ),
        shape: const WidgetStatePropertyAll<OutlinedBorder>(CircleBorder()),
        overlayColor: WidgetStateProperty.resolveWith<Color?>((states) {
          if (states.contains(WidgetState.pressed)) {
            return foreground.withValues(
              alpha: DesignTokens.statePressedOpacity,
            );
          }
          if (states.contains(WidgetState.hovered) ||
              states.contains(WidgetState.focused)) {
            return foreground.withValues(
              alpha: states.contains(WidgetState.focused)
                  ? DesignTokens.stateFocusOpacity
                  : DesignTokens.stateHoverOpacity,
            );
          }
          return null;
        }),
      ),
    );
  }

  static ChipThemeData _chipTheme(InteractionStateColors colors) {
    return ChipThemeData(
      backgroundColor: colors.unselectedBackground,
      selectedColor: colors.selectedBackground,
      checkmarkColor: colors.selectedForeground,
      labelStyle: _font(
        fontSize: DesignTokens.fontSizeBody,
        fontWeight: FontWeight.w500,
        color: colors.unselectedForeground,
      ),
      secondaryLabelStyle: _font(
        fontSize: DesignTokens.fontSizeBody,
        fontWeight: FontWeight.w600,
        color: colors.selectedForeground,
      ),
      side: BorderSide(color: colors.unselectedBorder),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(DesignTokens.chipRadius),
      ),
      showCheckmark: true,
    );
  }

  static SegmentedButtonThemeData _segmentedButtonTheme(
    InteractionStateColors colors,
  ) {
    return SegmentedButtonThemeData(
      style: ButtonStyle(
        backgroundColor: WidgetStateProperty.resolveWith<Color>((states) =>
            states.contains(WidgetState.selected)
                ? colors.selectedBackground
                : colors.unselectedBackground),
        foregroundColor: WidgetStateProperty.resolveWith<Color>((states) =>
            states.contains(WidgetState.selected)
                ? colors.selectedForeground
                : colors.unselectedForeground),
        side:
            WidgetStateProperty.resolveWith<BorderSide>((states) => BorderSide(
                  color: states.contains(WidgetState.selected)
                      ? colors.selectedBorder
                      : colors.unselectedBorder,
                  width: states.contains(WidgetState.selected)
                      ? DesignTokens.borderWidthMedium
                      : DesignTokens.borderWidthThin,
                )),
        textStyle: const WidgetStatePropertyAll<TextStyle>(
          TextStyle(
            fontSize: DesignTokens.fontSizeBody,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }

  static SwitchThemeData _switchTheme(InteractionStateColors colors) {
    return SwitchThemeData(
      trackColor: WidgetStateProperty.resolveWith<Color>((states) {
        if (states.contains(WidgetState.disabled)) {
          return colors.unselectedBorder.withValues(alpha: 0.55);
        }
        return states.contains(WidgetState.selected)
            ? colors.selectedBackground
            : colors.unselectedBackground;
      }),
      thumbColor: WidgetStateProperty.resolveWith<Color>((states) {
        if (states.contains(WidgetState.disabled)) {
          return colors.unselectedSecondaryForeground;
        }
        return states.contains(WidgetState.selected)
            ? colors.selectedForeground
            : colors.unselectedForeground;
      }),
      trackOutlineColor: WidgetStateProperty.resolveWith<Color>((states) {
        if (states.contains(WidgetState.disabled)) {
          return colors.unselectedBorder.withValues(alpha: 0.7);
        }
        return states.contains(WidgetState.selected)
            ? colors.selectedBorder
            : colors.unselectedBorder;
      }),
      trackOutlineWidth: const WidgetStatePropertyAll<double>(1.5),
      overlayColor: WidgetStateProperty.resolveWith<Color?>((states) {
        if (states.contains(WidgetState.pressed) ||
            states.contains(WidgetState.focused)) {
          return colors.selectedBorder.withValues(
            alpha: DesignTokens.stateFocusOpacity,
          );
        }
        return null;
      }),
      materialTapTargetSize: MaterialTapTargetSize.padded,
    );
  }

  static ThemeData lightTheme() {
    return ThemeData(
      useMaterial3: true,
      adaptations: const <Adaptation<Object>>[
        _GoalXSwitchThemeAdaptation(),
      ],
      brightness: Brightness.light,
      fontFamily: _fontFamily,
      primaryColor: _lightTextPrimary,
      scaffoldBackgroundColor: _lightBackground,
      dividerColor: _lightDivider,
      hintColor: _lightTextHint,
      colorScheme: const ColorScheme.light(
        primary: _lightTextPrimary,
        onPrimary: _lightBackground,
        primaryContainer: GoalXPalette.lightSurfaceMuted,
        onPrimaryContainer: _lightTextPrimary,
        secondary: GoalXPalette.lightAccentStrong,
        onSecondary: Colors.white,
        secondaryContainer: GoalXPalette.lightAccentSurface,
        onSecondaryContainer: GoalXPalette.lightAccentForeground,
        tertiary: GoalXPalette.lightAccent,
        onTertiary: Colors.white,
        tertiaryContainer: GoalXPalette.lightAccentSurface,
        onTertiaryContainer: GoalXPalette.lightAccentForeground,
        surface: _lightSurface,
        onSurface: _lightTextPrimary,
        surfaceDim: GoalXPalette.lightSurfaceHigh,
        surfaceBright: GoalXPalette.lightSurface,
        surfaceContainerLowest: GoalXPalette.lightSurface,
        surfaceContainerLow: GoalXPalette.lightSurface,
        surfaceContainer: GoalXPalette.lightSurfaceMuted,
        surfaceContainerHigh: GoalXPalette.lightSurfaceMuted,
        surfaceContainerHighest: GoalXPalette.lightSurfaceHigh,
        surfaceTint: Colors.transparent,
        onSurfaceVariant: GoalXPalette.lightTextSecondary,
        error: Color(0xFFEB5757),
        outline: _lightBorder,
        outlineVariant: GoalXPalette.lightBorder,
      ),
      extensions: <ThemeExtension<dynamic>>[
        AccountColors.light,
        InteractionStateColors.light,
      ],
      textTheme: _buildTextTheme(_lightTextPrimary, _lightTextSecondary),
      chipTheme: _chipTheme(InteractionStateColors.light),
      segmentedButtonTheme: _segmentedButtonTheme(InteractionStateColors.light),
      switchTheme: _switchTheme(InteractionStateColors.light),
      appBarTheme: AppBarTheme(
        backgroundColor: _lightBackground,
        foregroundColor: _lightTextPrimary,
        elevation: 0,
        centerTitle: false,
        titleTextStyle: _font(
          fontSize: 18,
          fontWeight: FontWeight.w600,
          color: _lightTextPrimary,
        ),
        iconTheme: const IconThemeData(
          color: _lightTextPrimary,
          size: DesignTokens.iconSizeLarge,
        ),
        systemOverlayStyle: SystemUiOverlayStyle.dark,
        scrolledUnderElevation: 0,
      ),
      cardTheme: CardThemeData(
        color: _lightSurface,
        elevation: DesignTokens.elevationLow,
        shadowColor: const Color(0x0F000000),
        surfaceTintColor: Colors.transparent,
        clipBehavior: Clip.antiAlias,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(DesignTokens.cardRadius),
          side: const BorderSide(color: _lightBorder, width: 1),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: false,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
        hintStyle: _font(color: _lightTextHint, fontSize: 14),
        labelStyle: _font(color: _lightTextSecondary, fontSize: 14),
        errorStyle: _font(
          color: InteractionStateColors.light.informationErrorForeground,
        ),
        floatingLabelStyle:
            _font(color: _lightTextPrimary, fontWeight: FontWeight.w500),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(DesignTokens.radius),
          borderSide: const BorderSide(color: _lightBorder),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(DesignTokens.radius),
          borderSide: const BorderSide(color: _lightBorder),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(DesignTokens.radius),
          borderSide: const BorderSide(
            color: GoalXPalette.lightAccent,
            width: DesignTokens.borderWidthMedium,
          ),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(DesignTokens.radius),
          borderSide: const BorderSide(color: Color(0xFFEB5757)),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          // Use primary background with onPrimary foreground for proper contrast
          backgroundColor: const Color(0xFF000000), // Pure black for light mode
          foregroundColor: const Color(0xFFFFFFFF), // Pure white text
          elevation: 0,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(DesignTokens.radius),
          ),
          textStyle: _font(fontWeight: FontWeight.w500, fontSize: 14),
        ).copyWith(
          overlayColor: WidgetStateProperty.resolveWith<Color?>((states) {
            if (states.contains(WidgetState.hovered)) {
              return const Color(0xFFFFFFFF).withValues(alpha: 0.1);
            }
            if (states.contains(WidgetState.pressed)) {
              return const Color(0xFFFFFFFF).withValues(alpha: 0.2);
            }
            return null;
          }),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: _lightTextPrimary,
          side: const BorderSide(color: _lightBorder),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(DesignTokens.radius),
          ),
          textStyle: _font(fontWeight: FontWeight.w500, fontSize: 14),
        ).copyWith(
          overlayColor: WidgetStateProperty.resolveWith<Color?>((states) {
            if (states.contains(WidgetState.hovered)) {
              return _lightTextPrimary.withValues(alpha: 0.05);
            }
            if (states.contains(WidgetState.pressed)) {
              return _lightTextPrimary.withValues(alpha: 0.1);
            }
            return null;
          }),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: _lightTextPrimary,
          textStyle: _font(fontWeight: FontWeight.w500, fontSize: 14),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        ).copyWith(
          overlayColor: WidgetStateProperty.resolveWith<Color?>((states) {
            if (states.contains(WidgetState.hovered)) {
              return _lightTextPrimary.withValues(alpha: 0.05);
            }
            if (states.contains(WidgetState.pressed)) {
              return _lightTextPrimary.withValues(alpha: 0.1);
            }
            return null;
          }),
        ),
      ),
      iconTheme: const IconThemeData(color: _lightTextPrimary, size: 20),
      iconButtonTheme: _iconButtonTheme(_lightTextPrimary),
      bottomNavigationBarTheme: BottomNavigationBarThemeData(
        backgroundColor: _lightBackground,
        selectedItemColor: GoalXPalette.lightAccent,
        unselectedItemColor: _lightTextSecondary.withValues(alpha: 0.6),
        type: BottomNavigationBarType.fixed,
        elevation: 0,
        selectedLabelStyle: _font(fontSize: 12, fontWeight: FontWeight.w500),
        unselectedLabelStyle: _font(fontSize: 12, fontWeight: FontWeight.w400),
      ),
      bottomAppBarTheme: const BottomAppBarThemeData(
        color: _lightSurface,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        height: 64,
        padding: EdgeInsets.symmetric(horizontal: 8),
      ),
      floatingActionButtonTheme: const FloatingActionButtonThemeData(
        backgroundColor: _lightTextPrimary,
        foregroundColor: _lightBackground,
        elevation: 0,
        shape: CircleBorder(),
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: _lightSurface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(DesignTokens.overlayRadius),
          ),
        ),
        showDragHandle: false,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: _lightSurface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(DesignTokens.overlayRadius),
        ),
        titleTextStyle: _font(
          fontSize: 20,
          fontWeight: FontWeight.w600,
          color: _lightTextPrimary,
        ),
        contentTextStyle: _font(
          fontSize: 14,
          fontWeight: FontWeight.w400,
          color: _lightTextSecondary,
        ),
      ),
      datePickerTheme: DatePickerThemeData(
        backgroundColor: _lightSurface,
        surfaceTintColor: Colors.transparent,
        headerBackgroundColor: _lightSurface,
        headerForegroundColor: _lightTextPrimary,
        // Selected date background
        dayBackgroundColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return GoalXPalette.lightAccentStrong;
          }
          return Colors.transparent;
        }),
        dayForegroundColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return Colors.white; // White text on black background
          }
          if (states.contains(WidgetState.disabled)) {
            return _lightTextSecondary.withValues(alpha: 0.3);
          }
          return _lightTextPrimary;
        }),
        // Today's date - when selected should also have contrast
        todayBackgroundColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return GoalXPalette.lightAccentStrong;
          }
          return Colors.transparent;
        }),
        todayForegroundColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return Colors.white; // White text when today is selected
          }
          return _lightTextPrimary;
        }),
        todayBorder: BorderSide.none,
        // Year selection colors
        yearBackgroundColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return GoalXPalette.lightAccentStrong;
          }
          return Colors.transparent;
        }),
        yearForegroundColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return Colors.white; // White text on black background
          }
          return _lightTextPrimary;
        }),
        dayStyle: _font(fontWeight: FontWeight.w500),
        weekdayStyle:
            _font(fontWeight: FontWeight.w600, color: _lightTextSecondary),
        yearStyle: _font(fontWeight: FontWeight.w500),
      ),
    );
  }

  static ThemeData darkTheme() {
    return ThemeData(
      useMaterial3: true,
      adaptations: const <Adaptation<Object>>[
        _GoalXSwitchThemeAdaptation(),
      ],
      brightness: Brightness.dark,
      fontFamily: _fontFamily,
      primaryColor: _darkTextPrimary,
      scaffoldBackgroundColor: _darkBackground,
      dividerColor: _darkDivider,
      hintColor: _darkTextHint,
      colorScheme: const ColorScheme.dark(
        primary: _darkTextPrimary,
        onPrimary: _darkBackground,
        primaryContainer: GoalXPalette.darkSurfaceMuted,
        onPrimaryContainer: _darkTextPrimary,
        secondary: GoalXPalette.darkAccentStrong,
        onSecondary: GoalXPalette.darkAccentSurface,
        secondaryContainer: GoalXPalette.darkAccentSurface,
        onSecondaryContainer: GoalXPalette.darkAccentForeground,
        tertiary: GoalXPalette.darkAccent,
        onTertiary: GoalXPalette.darkAccentSurface,
        tertiaryContainer: GoalXPalette.darkAccentSurface,
        onTertiaryContainer: GoalXPalette.darkAccentForeground,
        surface: _darkSurface,
        onSurface: _darkTextPrimary,
        surfaceDim: GoalXPalette.darkCanvas,
        surfaceBright: GoalXPalette.darkSurfaceHigh,
        surfaceContainerLowest: GoalXPalette.darkCanvas,
        surfaceContainerLow: GoalXPalette.darkSurface,
        surfaceContainer: GoalXPalette.darkSurfaceMuted,
        surfaceContainerHigh: GoalXPalette.darkSurfaceHigh,
        surfaceContainerHighest: Color(0xFF383838),
        surfaceTint: Colors.transparent,
        onSurfaceVariant: GoalXPalette.darkTextSecondary,
        error: Color(0xFFEB5757),
        outline: _darkBorder,
        outlineVariant: GoalXPalette.darkBorder,
      ),
      extensions: <ThemeExtension<dynamic>>[
        AccountColors.dark,
        InteractionStateColors.dark,
      ],
      textTheme: _buildTextTheme(_darkTextPrimary, _darkTextSecondary),
      chipTheme: _chipTheme(InteractionStateColors.dark),
      segmentedButtonTheme: _segmentedButtonTheme(InteractionStateColors.dark),
      switchTheme: _switchTheme(InteractionStateColors.dark),
      appBarTheme: AppBarTheme(
        backgroundColor: _darkBackground,
        foregroundColor: _darkTextPrimary,
        elevation: 0,
        centerTitle: false,
        titleTextStyle: _font(
          fontSize: 18,
          fontWeight: FontWeight.w600,
          color: _darkTextPrimary,
        ),
        iconTheme: const IconThemeData(
          color: _darkTextPrimary,
          size: DesignTokens.iconSizeLarge,
        ),
        systemOverlayStyle: SystemUiOverlayStyle.light,
        scrolledUnderElevation: 0,
      ),
      cardTheme: CardThemeData(
        color: _darkSurface,
        elevation: DesignTokens.elevationLow,
        shadowColor: const Color(0x52000000),
        surfaceTintColor: Colors.transparent,
        clipBehavior: Clip.antiAlias,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(DesignTokens.cardRadius),
          side: const BorderSide(color: _darkBorder, width: 1),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: _darkSurface,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
        hintStyle: _font(color: _darkTextHint, fontSize: 14),
        labelStyle: _font(color: _darkTextSecondary, fontSize: 14),
        floatingLabelStyle:
            _font(color: _darkTextPrimary, fontWeight: FontWeight.w500),
        prefixIconColor: _darkTextSecondary,
        suffixIconColor: _darkTextSecondary,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(DesignTokens.radius),
          borderSide: const BorderSide(color: _darkBorder, width: 1.5),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(DesignTokens.radius),
          borderSide: const BorderSide(color: _darkBorder, width: 1.5),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(DesignTokens.radius),
          borderSide: const BorderSide(
            color: GoalXPalette.darkAccent,
            width: DesignTokens.borderWidthThick,
          ),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(DesignTokens.radius),
          borderSide: const BorderSide(color: Color(0xFFEB5757), width: 1.5),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(DesignTokens.radius),
          borderSide: const BorderSide(color: Color(0xFFEB5757), width: 2.0),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          // Use white background with black text for dark mode (better visibility)
          backgroundColor: const Color(0xFFFFFFFF), // White background
          foregroundColor: const Color(0xFF000000), // Black text
          elevation: 0,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(DesignTokens.radius),
          ),
          textStyle: _font(fontWeight: FontWeight.w500, fontSize: 14),
        ).copyWith(
          overlayColor: WidgetStateProperty.resolveWith<Color?>((states) {
            if (states.contains(WidgetState.hovered)) {
              return const Color(0xFF000000).withValues(alpha: 0.1);
            }
            if (states.contains(WidgetState.pressed)) {
              return const Color(0xFF000000).withValues(alpha: 0.2);
            }
            return null;
          }),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: _darkTextPrimary,
          side: const BorderSide(color: _darkBorder),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(DesignTokens.radius),
          ),
          textStyle: _font(fontWeight: FontWeight.w500, fontSize: 14),
        ).copyWith(
          overlayColor: WidgetStateProperty.resolveWith<Color?>((states) {
            if (states.contains(WidgetState.hovered)) {
              return _darkTextPrimary.withValues(alpha: 0.05);
            }
            if (states.contains(WidgetState.pressed)) {
              return _darkTextPrimary.withValues(alpha: 0.1);
            }
            return null;
          }),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: _darkTextPrimary,
          textStyle: _font(fontWeight: FontWeight.w500, fontSize: 14),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        ).copyWith(
          overlayColor: WidgetStateProperty.resolveWith<Color?>((states) {
            if (states.contains(WidgetState.hovered)) {
              return _darkTextPrimary.withValues(alpha: 0.05);
            }
            if (states.contains(WidgetState.pressed)) {
              return _darkTextPrimary.withValues(alpha: 0.1);
            }
            return null;
          }),
        ),
      ),
      iconTheme: const IconThemeData(color: _darkTextPrimary, size: 20),
      iconButtonTheme: _iconButtonTheme(_darkTextPrimary),
      bottomNavigationBarTheme: BottomNavigationBarThemeData(
        backgroundColor: _darkBackground,
        selectedItemColor: GoalXPalette.darkAccent,
        unselectedItemColor: _darkTextSecondary.withValues(alpha: 0.6),
        type: BottomNavigationBarType.fixed,
        elevation: 0,
        selectedLabelStyle: _font(fontSize: 12, fontWeight: FontWeight.w500),
        unselectedLabelStyle: _font(fontSize: 12, fontWeight: FontWeight.w400),
      ),
      bottomAppBarTheme: const BottomAppBarThemeData(
        color: _darkSurface,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        height: 64,
        padding: EdgeInsets.symmetric(horizontal: 8),
      ),
      floatingActionButtonTheme: const FloatingActionButtonThemeData(
        backgroundColor: _darkTextPrimary, // White background
        foregroundColor: _darkBackground, // Black icon
        elevation: 0,
        shape: CircleBorder(),
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: _darkSurface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(DesignTokens.overlayRadius),
          ),
        ),
        showDragHandle: false,
        modalBackgroundColor: _darkSurface,
        modalBarrierColor: Colors.black54,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: _darkSurface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(DesignTokens.overlayRadius),
        ),
        titleTextStyle: _font(
          fontSize: 20,
          fontWeight: FontWeight.w600,
          color: _darkTextPrimary,
        ),
        contentTextStyle: _font(
          fontSize: 14,
          fontWeight: FontWeight.w400,
          color: _darkTextSecondary,
        ),
      ),
      datePickerTheme: DatePickerThemeData(
        backgroundColor: _darkSurface,
        surfaceTintColor: Colors.transparent,
        headerBackgroundColor: _darkSurface,
        headerForegroundColor: _darkTextPrimary,
        // Selected date background - White for visibility
        dayBackgroundColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return GoalXPalette.darkAccentStrong;
          }
          return Colors.transparent;
        }),
        dayForegroundColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return GoalXPalette.darkAccentSurface;
          }
          if (states.contains(WidgetState.disabled)) {
            return _darkTextSecondary.withValues(alpha: 0.3);
          }
          return _darkTextPrimary;
        }),
        // Today's date - when selected should also have contrast
        todayBackgroundColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return GoalXPalette.darkAccentStrong;
          }
          return Colors.transparent;
        }),
        todayForegroundColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return GoalXPalette.darkAccentSurface;
          }
          return _darkTextPrimary;
        }),
        todayBorder: BorderSide.none,
        // Year selection colors
        yearBackgroundColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return GoalXPalette.darkAccentStrong;
          }
          return Colors.transparent;
        }),
        yearForegroundColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return GoalXPalette.darkAccentSurface;
          }
          return _darkTextPrimary;
        }),
        dayStyle: _font(fontWeight: FontWeight.w500),
        weekdayStyle:
            _font(fontWeight: FontWeight.w600, color: _darkTextSecondary),
        yearStyle: _font(fontWeight: FontWeight.w500),
      ),
    );
  }
}
