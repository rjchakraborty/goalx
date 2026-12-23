import 'package:flutter/material.dart';

import '../models/account_transaction.dart';
import '../theme/design_tokens.dart';
import '../theme/interaction_state_colors.dart';
import '../theme/text_style_manager.dart';

/// One coherent binary control for how a ledger entry affects a goal.
class TransactionActivitySelector extends StatelessWidget {
  const TransactionActivitySelector({
    super.key,
    required this.value,
    required this.onChanged,
    this.enabled = true,
    this.schemaVersion = 4,
  });

  final TransactionType value;
  final ValueChanged<TransactionType> onChanged;
  final bool enabled;
  final int schemaVersion;

  @override
  Widget build(BuildContext context) {
    final colors = InteractionStateColors.of(context);
    final theme = Theme.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Goal activity', style: TextStyleManager.labelStyle(context)),
        const SizedBox(height: 8),
        Semantics(
          container: true,
          label: 'Goal activity type',
          child: Container(
            height: 56,
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              color: colors.unselectedBackground,
              borderRadius: BorderRadius.circular(DesignTokens.radius),
              border: Border.all(color: colors.unselectedBorder),
            ),
            child: Row(
              children: [
                Expanded(
                  child: _ActivitySegment(
                    semanticsIdentifier: 'transaction-activity-credit',
                    label: 'Saved',
                    icon: Icons.add_circle_outline_rounded,
                    selected: value == TransactionType.credit,
                    enabled: enabled,
                    colors: colors,
                    onTap: () => onChanged(TransactionType.credit),
                  ),
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: _ActivitySegment(
                    semanticsIdentifier: 'transaction-activity-debit',
                    label: 'Took out',
                    icon: Icons.remove_circle_outline_rounded,
                    selected: value == TransactionType.debit,
                    enabled: enabled,
                    colors: colors,
                    onTap: () => onChanged(TransactionType.debit),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 160),
          child: Text(
            schemaVersion < 4
                ? (value == TransactionType.credit
                    ? "Adds to goal progress and reduces this account's balance."
                    : "Reduces goal progress and restores this account's balance.")
                : (value == TransactionType.credit
                    ? "Adds money to this account and saves it toward this goal."
                    : "Takes money out of this account and reduces this goal's savings."),
            key: ValueKey(value),
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              height: 1.3,
            ),
          ),
        ),
      ],
    );
  }
}

class _ActivitySegment extends StatelessWidget {
  const _ActivitySegment({
    required this.semanticsIdentifier,
    required this.label,
    required this.icon,
    required this.selected,
    required this.enabled,
    required this.colors,
    required this.onTap,
  });

  final String semanticsIdentifier;
  final String label;
  final IconData icon;
  final bool selected;
  final bool enabled;
  final InteractionStateColors colors;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final foreground =
        selected ? colors.selectedForeground : colors.unselectedForeground;

    return Semantics(
      key: ValueKey(semanticsIdentifier),
      identifier: semanticsIdentifier,
      label: label,
      button: true,
      selected: selected,
      enabled: enabled,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOut,
        decoration: BoxDecoration(
          color: selected ? colors.selectedBackground : Colors.transparent,
          borderRadius: BorderRadius.circular(DesignTokens.radius - 4),
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: enabled ? onTap : null,
            borderRadius: BorderRadius.circular(DesignTokens.radius - 4),
            child: ExcludeSemantics(
              child: Center(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon, size: 19, color: foreground),
                    const SizedBox(width: 7),
                    Flexible(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.labelLarge?.copyWith(
                              color: foreground,
                              fontWeight:
                                  selected ? FontWeight.w700 : FontWeight.w600,
                            ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
