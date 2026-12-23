import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

enum GoalXWindowClass { compact, medium, expanded }

enum ResponsiveContentKind { form, readable, workspace }

/// Responsive design utility class for GoalX
/// Provides breakpoints, device detection, and adaptive sizing helpers
class ResponsiveUtils {
  // Screen breakpoint constants (in logical pixels)
  static const double mobileBreakpoint = 600;
  static const double tabletBreakpoint = 1024;

  // Max content width for desktop
  static const double maxDesktopContentWidth = 1440;
  static const double maxTabletContentWidth = 900;
  static const double maxFormContentWidth = 720;
  static const double maxReadableContentWidth = 960;
  static const double maxDetailContentWidth = 1200;

  static bool _isHandheldPlatform(TargetPlatform platform) {
    return platform == TargetPlatform.android ||
        platform == TargetPlatform.iOS ||
        platform == TargetPlatform.fuchsia;
  }

  @visibleForTesting
  static GoalXWindowClass windowClassForSize(
    Size size, {
    bool? web,
    TargetPlatform? platform,
  }) {
    final resolvedWeb = web ?? kIsWeb;
    final resolvedPlatform = platform ?? defaultTargetPlatform;
    final isHandheld = !resolvedWeb && _isHandheldPlatform(resolvedPlatform);

    if (size.width < mobileBreakpoint ||
        (isHandheld && size.shortestSide < mobileBreakpoint)) {
      return GoalXWindowClass.compact;
    }
    if (size.width < tabletBreakpoint) return GoalXWindowClass.medium;
    return GoalXWindowClass.expanded;
  }

  static GoalXWindowClass windowClass(BuildContext context) {
    return windowClassForSize(MediaQuery.sizeOf(context));
  }

  /// Returns true if screen width is less than mobile breakpoint
  static bool isMobile(BuildContext context) {
    return windowClass(context) == GoalXWindowClass.compact;
  }

  /// Returns true if screen width is between mobile and tablet breakpoints
  static bool isTablet(BuildContext context) {
    return windowClass(context) == GoalXWindowClass.medium;
  }

  /// Returns true if screen width is greater than tablet breakpoint
  static bool isDesktop(BuildContext context) {
    return windowClass(context) == GoalXWindowClass.expanded;
  }

  /// Returns the device type as a string
  static String getDeviceType(BuildContext context) {
    if (isMobile(context)) return 'mobile';
    if (isTablet(context)) return 'tablet';
    return 'desktop';
  }

  /// Returns number of columns for grid based on screen size
  static int getGridColumns(BuildContext context,
      {int? mobile, int? tablet, int? desktop}) {
    if (isMobile(context)) return mobile ?? 1;
    if (isTablet(context)) return tablet ?? 2;
    return desktop ?? 3;
  }

  /// Returns responsive padding based on screen size
  static EdgeInsets getResponsivePadding(
    BuildContext context, {
    EdgeInsets? mobile,
    EdgeInsets? tablet,
    EdgeInsets? desktop,
  }) {
    if (isMobile(context)) return mobile ?? const EdgeInsets.all(16);
    if (isTablet(context)) return tablet ?? const EdgeInsets.all(24);
    return desktop ?? const EdgeInsets.all(32);
  }

  /// Returns responsive horizontal padding
  static EdgeInsets getResponsiveHorizontalPadding(BuildContext context) {
    if (isMobile(context)) return const EdgeInsets.symmetric(horizontal: 16);
    if (isTablet(context)) return const EdgeInsets.symmetric(horizontal: 24);
    return const EdgeInsets.symmetric(horizontal: 32);
  }

  /// Returns responsive vertical padding
  static EdgeInsets getResponsiveVerticalPadding(BuildContext context) {
    if (isMobile(context)) return const EdgeInsets.symmetric(vertical: 12);
    if (isTablet(context)) return const EdgeInsets.symmetric(vertical: 16);
    return const EdgeInsets.symmetric(vertical: 20);
  }

  /// Returns responsive font size multiplier
  static double getFontSizeMultiplier(BuildContext context) {
    if (isMobile(context)) return 1.0;
    if (isTablet(context)) return 1.1;
    return 1.15;
  }

  /// Returns responsive spacing value
  static double getResponsiveSpacing(
    BuildContext context, {
    double? mobile,
    double? tablet,
    double? desktop,
  }) {
    if (isMobile(context)) return mobile ?? 8;
    if (isTablet(context)) return tablet ?? 12;
    return desktop ?? 16;
  }

  /// Returns responsive card spacing
  static double getCardSpacing(BuildContext context) {
    if (isMobile(context)) return 12;
    if (isTablet(context)) return 16;
    return 20;
  }

  /// Returns max width constraint for content area
  static double getMaxContentWidth(BuildContext context) {
    if (isMobile(context)) return double.infinity;
    if (isTablet(context)) return maxTabletContentWidth;
    return maxDesktopContentWidth;
  }

  static double getContentMaxWidth(ResponsiveContentKind kind) {
    switch (kind) {
      case ResponsiveContentKind.form:
        return maxFormContentWidth;
      case ResponsiveContentKind.readable:
        return maxReadableContentWidth;
      case ResponsiveContentKind.workspace:
        return maxDesktopContentWidth;
    }
  }

  /// Wraps content with max width constraint (centered on desktop)
  static Widget withMaxWidth(BuildContext context, Widget child) {
    final maxWidth = getMaxContentWidth(context);
    if (maxWidth == double.infinity) {
      return child;
    }
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: child,
      ),
    );
  }

  /// Returns responsive value based on screen size
  static T responsive<T>(
    BuildContext context, {
    required T mobile,
    T? tablet,
    T? desktop,
  }) {
    if (isMobile(context)) return mobile;
    if (isTablet(context)) return tablet ?? mobile;
    return desktop ?? tablet ?? mobile;
  }

  /// Returns cross axis count for GridView based on screen width
  static int getCrossAxisCount(
    BuildContext context, {
    int mobileCount = 1,
    int tabletCount = 2,
    int desktopCount = 3,
  }) {
    if (isMobile(context)) return mobileCount;
    if (isTablet(context)) return tabletCount;
    return desktopCount;
  }

  /// Returns child aspect ratio for GridView items
  static double getChildAspectRatio(
    BuildContext context, {
    double mobile = 1.0,
    double tablet = 1.2,
    double desktop = 1.3,
  }) {
    if (isMobile(context)) return mobile;
    if (isTablet(context)) return tablet;
    return desktop;
  }

  /// Returns orientation-aware value
  static T orientationAware<T>(
    BuildContext context, {
    required T portrait,
    required T landscape,
  }) {
    final orientation = MediaQuery.of(context).orientation;
    return orientation == Orientation.portrait ? portrait : landscape;
  }

  /// Returns whether to use compact layout (for smaller screens)
  static bool useCompactLayout(BuildContext context) {
    return isMobile(context);
  }

  /// Returns adaptive dialog width
  static double getDialogWidth(BuildContext context) {
    final width = MediaQuery.of(context).size.width;
    if (isMobile(context)) return width * 0.9;
    if (isTablet(context)) return width * 0.7;
    return 600; // Fixed width for desktop
  }

  /// Returns adaptive bottom sheet max height
  static double getBottomSheetMaxHeight(BuildContext context) {
    final height = MediaQuery.of(context).size.height;
    if (isMobile(context)) return height * 0.85;
    if (isTablet(context)) return height * 0.75;
    return height * 0.7;
  }

  /// Returns icon size based on screen size
  static double getIconSize(
    BuildContext context, {
    double mobile = 24,
    double tablet = 28,
    double desktop = 32,
  }) {
    if (isMobile(context)) return mobile;
    if (isTablet(context)) return tablet;
    return desktop;
  }

  /// Returns app bar height based on screen size
  static double getAppBarHeight(BuildContext context) {
    if (isMobile(context)) return kToolbarHeight;
    if (isTablet(context)) return kToolbarHeight + 8;
    return kToolbarHeight + 16;
  }

  /// Returns card elevation based on screen size
  static double getCardElevation(BuildContext context) {
    if (isMobile(context)) return 2;
    if (isTablet(context)) return 3;
    return 4;
  }

  /// Returns border radius based on screen size
  static double getBorderRadius(
    BuildContext context, {
    double mobile = 12,
    double tablet = 14,
    double desktop = 16,
  }) {
    if (isMobile(context)) return mobile;
    if (isTablet(context)) return tablet;
    return desktop;
  }
}

/// Extension on BuildContext for easier access to responsive utilities
extension ResponsiveContext on BuildContext {
  bool get isMobile => ResponsiveUtils.isMobile(this);
  bool get isTablet => ResponsiveUtils.isTablet(this);
  bool get isDesktop => ResponsiveUtils.isDesktop(this);
  String get deviceType => ResponsiveUtils.getDeviceType(this);
  int gridColumns({int? mobile, int? tablet, int? desktop}) =>
      ResponsiveUtils.getGridColumns(this,
          mobile: mobile, tablet: tablet, desktop: desktop);
  EdgeInsets get responsivePadding =>
      ResponsiveUtils.getResponsivePadding(this);
  EdgeInsets get responsiveHorizontalPadding =>
      ResponsiveUtils.getResponsiveHorizontalPadding(this);
  EdgeInsets get responsiveVerticalPadding =>
      ResponsiveUtils.getResponsiveVerticalPadding(this);
  double get fontSizeMultiplier => ResponsiveUtils.getFontSizeMultiplier(this);
  double get cardSpacing => ResponsiveUtils.getCardSpacing(this);
  double get maxContentWidth => ResponsiveUtils.getMaxContentWidth(this);
  Widget withMaxWidth(Widget child) =>
      ResponsiveUtils.withMaxWidth(this, child);
  T responsive<T>({required T mobile, T? tablet, T? desktop}) =>
      ResponsiveUtils.responsive(this,
          mobile: mobile, tablet: tablet, desktop: desktop);
}
