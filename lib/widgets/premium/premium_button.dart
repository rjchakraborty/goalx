import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../theme/design_tokens.dart';

/// Premium Button Styles
enum PremiumButtonStyle {
  primary, // Primary color background with onPrimary text
  secondary, // Secondary color background
  outlined, // Transparent with border
  text, // Transparent, no border
}

/// Premium Button Widget - Reusable button component with consistent styling
///
/// Features:
/// - Multiple style variants (primary, secondary, outlined, text)
/// - Icon support with proper spacing
/// - Loading state with spinner
/// - Haptic feedback on press
/// - Consistent sizing and spacing
/// - Theme-aware colors
class PremiumButton extends StatelessWidget {
  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final bool isLoading;
  final PremiumButtonStyle style;
  final Size? minimumSize;
  final Color? backgroundColor;
  final Color? foregroundColor;
  final Color? disabledBackgroundColor;
  final Color? disabledForegroundColor;
  final EdgeInsets? padding;
  final bool fullWidth;
  final BorderSide? side;

  const PremiumButton({
    super.key,
    required this.label,
    this.icon,
    this.onPressed,
    this.isLoading = false,
    this.style = PremiumButtonStyle.primary,
    this.minimumSize,
    this.backgroundColor,
    this.foregroundColor,
    this.disabledBackgroundColor,
    this.disabledForegroundColor,
    this.padding,
    this.fullWidth = false,
    this.side,
  });

  /// Primary button constructor
  const PremiumButton.primary({
    super.key,
    required this.label,
    this.icon,
    this.onPressed,
    this.isLoading = false,
    this.minimumSize,
    this.fullWidth = false,
    this.side,
    this.disabledBackgroundColor,
    this.disabledForegroundColor,
  })  : style = PremiumButtonStyle.primary,
        backgroundColor = null,
        foregroundColor = null,
        padding = null;

  /// Secondary button constructor
  const PremiumButton.secondary({
    super.key,
    required this.label,
    this.icon,
    this.onPressed,
    this.isLoading = false,
    this.minimumSize,
    this.fullWidth = false,
    this.side,
    this.disabledBackgroundColor,
    this.disabledForegroundColor,
  })  : style = PremiumButtonStyle.secondary,
        backgroundColor = null,
        foregroundColor = null,
        padding = null;

  /// Outlined button constructor
  const PremiumButton.outlined({
    super.key,
    required this.label,
    this.icon,
    this.onPressed,
    this.isLoading = false,
    this.minimumSize,
    this.fullWidth = false,
    this.side,
    this.disabledBackgroundColor,
    this.disabledForegroundColor,
  })  : style = PremiumButtonStyle.outlined,
        backgroundColor = null,
        foregroundColor = null,
        padding = null;

  /// Text button constructor
  const PremiumButton.text({
    super.key,
    required this.label,
    this.icon,
    this.onPressed,
    this.isLoading = false,
    this.minimumSize,
    this.fullWidth = false,
    this.disabledBackgroundColor,
    this.disabledForegroundColor,
  })  : style = PremiumButtonStyle.text,
        backgroundColor = null,
        foregroundColor = null,
        padding = null,
        side = null;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final button = _buildButton(context, theme);

    if (fullWidth) {
      return SizedBox(
        width: double.infinity,
        child: button,
      );
    }

    return button;
  }

  Widget _buildButton(BuildContext context, ThemeData theme) {
    // Determine colors based on style
    final btnBackgroundColor = _getBackgroundColor(theme);
    final btnForegroundColor = _getForegroundColor(theme);

    final content =
        isLoading ? _buildLoadingContent(theme) : _buildButtonContent();
    final callback = !isLoading && onPressed != null ? _handlePress : null;

    switch (style) {
      case PremiumButtonStyle.primary:
      case PremiumButtonStyle.secondary:
        return ElevatedButton(
          onPressed: callback,
          style: ElevatedButton.styleFrom(
            backgroundColor: backgroundColor ?? btnBackgroundColor,
            foregroundColor: foregroundColor ?? btnForegroundColor,
            disabledBackgroundColor: disabledBackgroundColor,
            disabledForegroundColor: disabledForegroundColor,
            minimumSize:
                minimumSize ?? Size.fromHeight(DesignTokens.buttonHeightLarge),
            padding: padding ??
                EdgeInsets.symmetric(horizontal: DesignTokens.spacingL),
            side: side,
            shape: RoundedRectangleBorder(
              borderRadius: DesignTokens.buttonBorderRadius,
            ),
          ),
          child: content,
        );

      case PremiumButtonStyle.outlined:
        return OutlinedButton(
          onPressed: callback,
          style: OutlinedButton.styleFrom(
            foregroundColor: foregroundColor ?? theme.colorScheme.primary,
            disabledBackgroundColor: disabledBackgroundColor,
            disabledForegroundColor: disabledForegroundColor,
            minimumSize:
                minimumSize ?? Size.fromHeight(DesignTokens.buttonHeightLarge),
            padding: padding ??
                EdgeInsets.symmetric(horizontal: DesignTokens.spacingL),
            side: side ??
                BorderSide(
                  color: theme.colorScheme.outline.withValues(
                    alpha: DesignTokens.opacitySubtle * 1.5,
                  ),
                  width: DesignTokens.borderWidthThin,
                ),
            shape: RoundedRectangleBorder(
              borderRadius: DesignTokens.buttonBorderRadius,
            ),
          ),
          child: content,
        );

      case PremiumButtonStyle.text:
        return TextButton(
          onPressed: callback,
          style: TextButton.styleFrom(
            foregroundColor: foregroundColor ?? theme.colorScheme.primary,
            disabledBackgroundColor: disabledBackgroundColor,
            disabledForegroundColor: disabledForegroundColor,
            minimumSize:
                minimumSize ?? Size.fromHeight(DesignTokens.buttonHeightLarge),
            padding: padding ??
                EdgeInsets.symmetric(horizontal: DesignTokens.spacingL),
            shape: RoundedRectangleBorder(
              borderRadius: DesignTokens.buttonBorderRadius,
            ),
          ),
          child: content,
        );
    }
  }

  Color _getBackgroundColor(ThemeData theme) {
    if (backgroundColor != null) return backgroundColor!;

    switch (style) {
      case PremiumButtonStyle.primary:
        return theme.colorScheme.primary;
      case PremiumButtonStyle.secondary:
        return theme.colorScheme.secondaryContainer;
      case PremiumButtonStyle.outlined:
      case PremiumButtonStyle.text:
        return Colors.transparent;
    }
  }

  Color _getForegroundColor(ThemeData theme) {
    if (foregroundColor != null) return foregroundColor!;

    switch (style) {
      case PremiumButtonStyle.primary:
        return theme.colorScheme.onPrimary;
      case PremiumButtonStyle.secondary:
        return theme.colorScheme.onSecondaryContainer;
      case PremiumButtonStyle.outlined:
      case PremiumButtonStyle.text:
        return theme.colorScheme.primary;
    }
  }

  Widget _buildLoadingContent(ThemeData theme) {
    return SizedBox(
      height: DesignTokens.iconSizeMedium,
      width: DesignTokens.iconSizeMedium,
      child: CircularProgressIndicator(
        strokeWidth: 2,
        valueColor: AlwaysStoppedAnimation<Color>(_getForegroundColor(theme)),
      ),
    );
  }

  Widget _buildButtonContent() {
    if (icon == null) {
      return Text(
        label,
        style: TextStyle(
          fontSize: DesignTokens.fontSizeBodyLarge,
          fontWeight: DesignTokens.fontWeightSemiBold,
        ),
      );
    }

    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: DesignTokens.iconSizeMedium),
        SizedBox(width: DesignTokens.spacingM),
        Text(
          label,
          style: TextStyle(
            fontSize: DesignTokens.fontSizeBodyLarge,
            fontWeight: DesignTokens.fontWeightSemiBold,
          ),
        ),
      ],
    );
  }

  void _handlePress() {
    final callback = onPressed;
    if (callback == null || isLoading) return;
    HapticFeedback.mediumImpact();
    callback();
  }
}
