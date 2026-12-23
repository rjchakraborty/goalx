import 'package:flutter/material.dart';
import 'package:goal_x/services/dashboard_insight_service.dart';
import 'package:goal_x/theme/design_tokens.dart';
import 'package:goal_x/theme/interaction_state_colors.dart';

/// Calm, high-signal strip of at most 2 proactive Dashboard insight cards.
class DashboardInsightStrip extends StatelessWidget {
  const DashboardInsightStrip({
    super.key,
    required this.insights,
    required this.onAction,
    required this.onDismiss,
  });

  final List<DashboardInsight> insights;
  final ValueChanged<DashboardInsight> onAction;
  final ValueChanged<DashboardInsight> onDismiss;

  @override
  Widget build(BuildContext context) {
    if (insights.isEmpty) return const SizedBox.shrink();
    final stateColors = InteractionStateColors.of(context);

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        DesignTokens.spacingL,
        DesignTokens.spacingM,
        DesignTokens.spacingL,
        0,
      ),
      child: Column(
        key: const ValueKey('dashboard-insight-strip'),
        children: insights.map((insight) {
          final bg = insight.isWarning
              ? Theme.of(context).colorScheme.errorContainer
              : stateColors.informationBackground;
          final fg = insight.isWarning
              ? Theme.of(context).colorScheme.onErrorContainer
              : stateColors.informationForeground;
          final border = insight.isWarning
              ? Theme.of(context).colorScheme.error.withValues(alpha: 0.4)
              : stateColors.informationBorder;

          return Padding(
            padding: const EdgeInsets.only(bottom: DesignTokens.spacingS),
            child: Container(
              key: ValueKey('insight-card-${insight.id}'),
              padding: const EdgeInsets.all(DesignTokens.spacingM),
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.circular(DesignTokens.cardRadius),
                border: Border.all(color: border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Text(
                          insight.title,
                          style:
                              Theme.of(context).textTheme.titleSmall?.copyWith(
                                    color: fg,
                                    fontWeight: FontWeight.w600,
                                  ),
                        ),
                      ),
                      Semantics(
                        button: true,
                        label: 'Dismiss ${insight.title}',
                        child: IconButton(
                          constraints: const BoxConstraints.tightFor(
                            width: 32,
                            height: 32,
                          ),
                          padding: EdgeInsets.zero,
                          iconSize: 18,
                          color: fg,
                          tooltip: 'Dismiss',
                          onPressed: () => onDismiss(insight),
                          icon: const Icon(Icons.close_rounded),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    insight.subtitle,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: fg,
                        ),
                  ),
                  const SizedBox(height: DesignTokens.spacingS),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton(
                      style: TextButton.styleFrom(
                        foregroundColor: fg,
                        padding: const EdgeInsets.symmetric(
                          horizontal: DesignTokens.spacingS,
                          vertical: 4,
                        ),
                        minimumSize: const Size(0, 36),
                      ),
                      onPressed: () => onAction(insight),
                      child: Text(
                        insight.ctaLabel,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        }).toList(growable: false),
      ),
    );
  }
}
