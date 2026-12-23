import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/sara_on_device_engine.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/sync/sara_kb_sync_manager.dart';
import 'package:goal_x/theme/design_tokens.dart';
import 'package:goal_x/theme/interaction_state_colors.dart';
import 'package:goal_x/theme/text_style_manager.dart';

/// A compact on-device status indicator widget for app bars.
///
/// Displays whether Sara's core offline engine or neural NLU model is active
/// and opens the On-Device AI & Knowledge Status screen (`/billing`).
class CreditIndicator extends StatelessWidget {
  const CreditIndicator({
    super.key,
    this.onTap,
    this.compact = false,
    this.engine,
  });

  /// Optional callback when tapped; defaults to navigating to `/billing`.
  final VoidCallback? onTap;

  /// Use compact sizing in toolbars.
  final bool compact;

  /// Optional override for widget tests.
  final SaraOnDeviceEngine? engine;

  @override
  Widget build(BuildContext context) {
    final interactionColors = InteractionStateColors.of(context);
    final syncManager = (engine ?? SaraOnDeviceEngine.instance).syncManager;

    return ValueListenableBuilder<SaraKbSyncStatus>(
      valueListenable: syncManager.statusListenable,
      builder: (context, status, _) {
        final isNeural = status.isNeuralActive;
        final label = isNeural ? 'Neural' : 'On-Device';
        final bg = isNeural
            ? interactionColors.selectedBackground
            : interactionColors.unselectedBackground;
        final fg = isNeural
            ? interactionColors.selectedForeground
            : interactionColors.unselectedForeground;
        final border = isNeural
            ? interactionColors.selectedBorder
            : interactionColors.unselectedBorder;
        final syncSuffix = status.isSyncing ? ' Syncing.' : '';
        final tooltipSuffix = status.isSyncing ? ' · Syncing' : '';

        return Semantics(
          button: true,
          label: 'On-Device AI & Knowledge. ${status.engineMode}.$syncSuffix',
          child: Tooltip(
            message:
                'On-Device AI & Knowledge · ${status.engineMode}$tooltipSuffix',
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: onTap ?? () => Get.toNamed('/billing'),
                borderRadius: BorderRadius.circular(DesignTokens.radius),
                child: Container(
                  constraints: const BoxConstraints(
                    minWidth: DesignTokens.minTouchTarget,
                    minHeight: DesignTokens.minTouchTarget,
                  ),
                  alignment: Alignment.center,
                  padding: EdgeInsets.symmetric(
                    horizontal: compact ? 10 : 12,
                    vertical: compact ? 4 : 6,
                  ),
                  decoration: BoxDecoration(
                    color: bg,
                    borderRadius: BorderRadius.circular(DesignTokens.radius),
                    border: Border.all(
                      color: border,
                      width: 1,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (status.isSyncing)
                        SizedBox(
                          width: compact ? 12 : 14,
                          height: compact ? 12 : 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 1.5,
                            value: status.progress,
                            valueColor: AlwaysStoppedAnimation<Color>(fg),
                          ),
                        )
                      else
                        Icon(
                          isNeural
                              ? Icons.auto_awesome_rounded
                              : Icons.bolt_rounded,
                          size: compact ? 14 : 16,
                          color: fg,
                        ),
                      SizedBox(width: compact ? 4 : 6),
                      Text(
                        label,
                        style: TextStyleManager.bodyStyle(context).copyWith(
                          fontSize: compact ? 12 : 13,
                          fontWeight: FontWeight.w600,
                          color: fg,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Summary card for Sara's on-device knowledge status in settings or headers.
class CreditBalanceCard extends StatelessWidget {
  const CreditBalanceCard({super.key, this.engine});

  final SaraOnDeviceEngine? engine;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final syncManager = (engine ?? SaraOnDeviceEngine.instance).syncManager;

    return ValueListenableBuilder<SaraKbSyncStatus>(
      valueListenable: syncManager.statusListenable,
      builder: (context, status, _) {
        return Container(
          margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: theme.colorScheme.surface,
            borderRadius: BorderRadius.circular(DesignTokens.radius),
            border: Border.all(
              color: theme.colorScheme.outline.withValues(alpha: 0.2),
            ),
          ),
          child: Row(
            children: [
              Icon(
                status.isNeuralActive
                    ? Icons.auto_awesome_rounded
                    : Icons.bolt_rounded,
                size: 18,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      status.engineMode,
                      style: TextStyleManager.bodyStyle(context).copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      'Offline-ready · ${status.effectiveFyCoverage}',
                      style: TextStyleManager.captionStyle(context).copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              TextButton(
                onPressed: () => Get.toNamed('/billing'),
                child: const Text('Status'),
              ),
            ],
          ),
        );
      },
    );
  }
}
