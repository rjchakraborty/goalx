import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../theme/design_tokens.dart';
import '../../theme/text_style_manager.dart';

/// Premium Dropdown Widget - Consistent dropdown styling
///
/// Features:
/// - Custom container with premium border and radius
/// - Consistent padding and typography
/// - Haptic feedback on interaction
/// - Theme-aware colors
class PremiumDropdown<T> extends StatelessWidget {
  final T value;
  final List<DropdownMenuItem<T>> items;
  final ValueChanged<T?> onChanged;
  final String? hint;
  final IconData? icon;

  const PremiumDropdown({
    super.key,
    required this.value,
    required this.items,
    required this.onChanged,
    this.hint,
    this.icon,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: DesignTokens.spacingL,
        vertical: DesignTokens.spacingXs,
      ),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        border: Border.all(
          color:
              theme.colorScheme.outline.withOpacity(DesignTokens.opacitySubtle),
          width: DesignTokens.borderWidthThin,
        ),
        borderRadius: DesignTokens.borderRadius(DesignTokens.radiusS),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T>(
          value: value,
          items: items,
          onChanged: (T? newValue) {
            if (newValue != null) {
              HapticFeedback.lightImpact();
              onChanged(newValue);
            }
          },
          icon: Icon(
            icon ?? Icons.keyboard_arrow_down_rounded,
            color: theme.colorScheme.onSurface,
            size: DesignTokens.iconSizeMedium,
          ),
          isExpanded: true,
          style: TextStyleManager.bodyStyle(context).copyWith(
            fontSize: DesignTokens.fontSizeBody,
            fontWeight: DesignTokens.fontWeightMedium,
          ),
          dropdownColor: theme.colorScheme.surface,
          borderRadius: DesignTokens.borderRadius(DesignTokens.radiusM),
          elevation: 4,
        ),
      ),
    );
  }
}
