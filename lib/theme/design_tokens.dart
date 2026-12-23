/// Design Tokens for GoalX Premium Design System
///
/// Centralized constants for spacing, sizing, animations, and other design values.
/// Ensures consistency across the entire app.
library;

import 'package:flutter/material.dart';

class DesignTokens {
  DesignTokens._();

  // ==================== SPACING ====================
  // A 4px base with an 8px visual rhythm.
  static const double spacingXxs = 2.0;
  static const double spacingXs = 4.0;
  static const double spacingS = 8.0;
  static const double spacingM = 12.0;
  static const double spacingL = 16.0;
  static const double spacingXl = 24.0;
  static const double spacingXxl = 32.0;
  static const double spacingXxlPlus = 40.0;
  static const double spacingXxxl = 48.0;
  static const double spacing4xl = 64.0;

  /// Keep financial activity subordinate to the dashboard's summary and goals.
  static const double dashboardChartMaxHeight = 280.0;

  // ==================== BORDER RADIUS ====================
  /// Backward-compatible control radius.
  static const double radius = 12.0;

  // Legacy/specific radii (for reference, prefer using `radius`)
  static const double radiusXs = 6.0;
  static const double radiusS = 8.0;
  static const double radiusM = 12.0;
  static const double radiusL = 16.0;
  static const double radiusXl = 20.0;
  static const double radiusXxl = 24.0;
  static const double radiusFull = 9999.0;

  // Component roles. Controls stay compact while grouping surfaces receive
  // enough radius to be visually distinct from fields nested inside them.
  static const double compactRadius = radiusS;
  static const double cardRadius = radiusL;
  static const double featureRadius = radiusXl;
  static const double overlayRadius = radiusXxl;
  static const double buttonRadius = radiusM;
  static const double inputRadius = radiusM;
  static const double chipRadius = radiusS;

  // ==================== ELEVATIONS ====================
  static const double elevationNone = 0.0;
  static const double elevationLow = 1.0;
  static const double elevationMedium = 2.0;
  static const double elevationHigh = 4.0;

  // ==================== ANIMATION DURATIONS ====================
  static const Duration durationInstant = Duration(milliseconds: 100);
  static const Duration durationFast = Duration(milliseconds: 150);
  static const Duration durationMedium = Duration(milliseconds: 200);
  static const Duration durationSlow = Duration(milliseconds: 300);
  static const Duration durationSlower = Duration(milliseconds: 400);

  // ==================== ANIMATION CURVES ====================
  static const Curve curveEnter = Curves.easeOutCubic;
  static const Curve curveExit = Curves.easeInCubic;
  static const Curve curveStandard = Curves.easeInOutCubic;
  static const Curve curveBouncy = Curves.easeOutBack;
  static const Curve curveSmooth = Curves.easeInOutCubic;

  // ==================== COMPONENT SIZING ====================
  // Touch targets (minimum for accessibility)
  static const double minTouchTarget = 48.0;

  // Button heights
  static const double buttonHeightSmall = 40.0;
  static const double buttonHeightMedium = 48.0;
  static const double buttonHeightLarge = 52.0;

  // Icon sizes
  static const double iconSizeSmall = 16.0;
  static const double iconSizeMedium = 20.0;
  static const double iconSizeLarge = 24.0;
  static const double iconSizeXLarge = 32.0;

  // Card padding
  static const double cardPaddingSmall = 12.0;
  static const double cardPaddingMedium = 16.0;
  static const double cardPaddingLarge = 20.0;

  // ==================== BORDER WIDTHS ====================
  static const double borderWidthThin = 1.0;
  static const double borderWidthMedium = 1.5;
  static const double borderWidthThick = 2.0;

  // ==================== OPACITY LEVELS ====================
  static const double opacityDisabled = 0.38;
  static const double opacityMedium = 0.6;
  static const double opacityHigh = 0.87;
  static const double opacitySubtle = 0.2;
  static const double opacityVerySubtle = 0.1;
  static const double stateHoverOpacity = 0.08;
  static const double stateFocusOpacity = 0.12;
  static const double statePressedOpacity = 0.12;

  // ==================== TYPOGRAPHY ====================
  // Font weights
  static const FontWeight fontWeightRegular = FontWeight.w400;
  static const FontWeight fontWeightMedium = FontWeight.w500;
  static const FontWeight fontWeightSemiBold = FontWeight.w600;
  static const FontWeight fontWeightBold = FontWeight.w700;

  // Font sizes
  static const double fontSizeCaption = 12.0;
  static const double fontSizeBody = 14.0;
  static const double fontSizeBodyLarge = 15.0;
  static const double fontSizeSubtitle = 16.0;
  static const double fontSizeTitle = 18.0;
  static const double fontSizeHeadline = 22.0;
  static const double fontSizeDisplay = 28.0;

  // ==================== LAYOUT ====================
  // Screen padding
  static const EdgeInsets screenPadding = EdgeInsets.all(spacingL);
  static const EdgeInsets screenPaddingHorizontal =
      EdgeInsets.symmetric(horizontal: spacingL);
  static const EdgeInsets screenPaddingVertical =
      EdgeInsets.symmetric(vertical: spacingL);

  // Card padding
  static const EdgeInsets cardPadding = EdgeInsets.all(cardPaddingMedium);
  static const EdgeInsets cardPaddingSmallInset =
      EdgeInsets.all(cardPaddingSmall);
  static const EdgeInsets cardPaddingLargeInset =
      EdgeInsets.all(cardPaddingLarge);

  // List item padding
  static const EdgeInsets listItemPadding = EdgeInsets.symmetric(
    horizontal: spacingL,
    vertical: spacingM,
  );

  // ==================== HELPER METHODS ====================

  /// Returns EdgeInsets with symmetric horizontal/vertical padding
  static EdgeInsets symmetric({double? horizontal, double? vertical}) {
    return EdgeInsets.symmetric(
      horizontal: horizontal ?? 0,
      vertical: vertical ?? 0,
    );
  }

  /// Returns EdgeInsets with all sides equal
  static EdgeInsets all(double value) => EdgeInsets.all(value);

  /// Returns EdgeInsets with individual sides
  static EdgeInsets only({
    double left = 0,
    double top = 0,
    double right = 0,
    double bottom = 0,
  }) {
    return EdgeInsets.only(
      left: left,
      top: top,
      right: right,
      bottom: bottom,
    );
  }

  /// Returns a BorderRadius with all corners equal
  static BorderRadius borderRadius(double radius) {
    return BorderRadius.circular(radius);
  }

  /// Returns standard card border radius
  static BorderRadius get cardBorderRadius => borderRadius(cardRadius);

  /// Returns standard button border radius
  static BorderRadius get buttonBorderRadius => borderRadius(buttonRadius);

  /// Returns standard input border radius
  static BorderRadius get inputBorderRadius => borderRadius(inputRadius);
}
