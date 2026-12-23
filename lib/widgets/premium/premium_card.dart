import 'package:flutter/material.dart';
import '../../theme/design_tokens.dart';

/// Premium Card Widget - Reusable card component with consistent Notion-inspired styling
///
/// Features:
/// - Flat design (elevation: 0) with subtle border
/// - Optional entrance animation with delay
/// - Optional tap interaction with ripple
/// - Theme-aware colors
/// - Consistent spacing and radius
class PremiumCard extends StatelessWidget {
  final Widget child;
  final EdgeInsets? padding;
  final int? animationDelay;
  final VoidCallback? onTap;
  final Color? backgroundColor;
  final Color? borderColor;
  final double? borderWidth;
  final BorderRadius? borderRadius;

  const PremiumCard({
    super.key,
    required this.child,
    this.padding,
    this.animationDelay,
    this.onTap,
    this.backgroundColor,
    this.borderColor,
    this.borderWidth,
    this.borderRadius,
  });

  @override
  Widget build(BuildContext context) {
    final widget = _buildCard(context);
    final accessibility =
        WidgetsBinding.instance.platformDispatcher.accessibilityFeatures;
    final animationsDisabled =
        (MediaQuery.maybeDisableAnimationsOf(context) ?? false) ||
            accessibility.disableAnimations ||
            accessibility.reduceMotion;

    // Add entrance animation if delay is specified
    if (animationDelay != null && !animationsDisabled) {
      return TweenAnimationBuilder<double>(
        tween: Tween(begin: 0.0, end: 1.0),
        duration: DesignTokens.durationSlower +
            Duration(milliseconds: animationDelay!),
        curve: DesignTokens.curveEnter,
        builder: (context, value, child) {
          return Transform.translate(
            offset: Offset(0, 20 * (1 - value)),
            child: Opacity(
              opacity: value,
              child: child,
            ),
          );
        },
        child: widget,
      );
    }

    return widget;
  }

  Widget _buildCard(BuildContext context) {
    final theme = Theme.of(context);
    final effectiveRadius = borderRadius ?? DesignTokens.cardBorderRadius;
    final content = Padding(
      padding: padding ?? DesignTokens.cardPadding,
      child: child,
    );

    return Card(
      color: backgroundColor,
      clipBehavior: Clip.antiAlias,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: effectiveRadius,
        side: BorderSide(
          color: borderColor ?? theme.colorScheme.outlineVariant,
          width: borderWidth ?? DesignTokens.borderWidthThin,
        ),
      ),
      child: onTap == null
          ? content
          : InkWell(
              onTap: onTap,
              borderRadius: effectiveRadius,
              child: content,
            ),
    );
  }
}
