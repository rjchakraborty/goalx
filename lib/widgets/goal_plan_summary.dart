import 'package:flutter/material.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/services/goal_schedule_service.dart';
import 'package:goal_x/theme/design_tokens.dart';
import 'package:goal_x/theme/interaction_state_colors.dart';
import 'package:intl/intl.dart';
import 'goal_step_up_field.dart';

/// A deterministic, user-readable summary shared by the goal creation flow.
///
/// It deliberately describes records and reminders only; GoalX never implies
/// that creating a plan will move or debit money.
class GoalPlanSummary extends StatelessWidget {
  const GoalPlanSummary({
    super.key,
    required this.goal,
    required this.currencySymbol,
    this.semanticsIdentifier = 'goal-create-plan-summary',
    this.asOf,
  });

  final SavingsGoal goal;
  final String currencySymbol;
  final String semanticsIdentifier;
  final DateTime? asOf;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final interactionColors = InteractionStateColors.of(context);
    final lines = _summaryLines();
    final semanticsLabel = <String>['Plan preview', ...lines].join('. ');

    return Semantics(
      identifier: semanticsIdentifier,
      container: true,
      label: semanticsLabel,
      child: ExcludeSemantics(
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.all(DesignTokens.spacingM),
          decoration: BoxDecoration(
            color: interactionColors.informationBackground,
            borderRadius: BorderRadius.circular(DesignTokens.radius),
            border: Border.all(
              color: interactionColors.informationBorder,
              width: DesignTokens.borderWidthMedium,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.fact_check_outlined,
                    size: 20,
                    color: interactionColors.informationForeground,
                  ),
                  const SizedBox(width: DesignTokens.spacingS),
                  Text(
                    'Plan preview',
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: interactionColors.informationForeground,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: DesignTokens.spacingS),
              for (var index = 0; index < lines.length; index++) ...[
                Text(
                  lines[index],
                  style: index == 0
                      ? theme.textTheme.bodyLarge?.copyWith(
                          color: interactionColors.informationForeground,
                          fontWeight: FontWeight.w600,
                        )
                      : theme.textTheme.bodyMedium?.copyWith(
                          color:
                              interactionColors.informationSecondaryForeground,
                          fontWeight: FontWeight.w500,
                        ),
                ),
                if (index != lines.length - 1)
                  const SizedBox(height: DesignTokens.spacingXs),
              ],
            ],
          ),
        ),
      ),
    );
  }

  List<String> _summaryLines() {
    if (!goal.isRecurring) {
      if (goal.targetAmount <= 0) {
        return [
          'Enter your target amount to preview this plan.',
          if (goal.targetDate == null) 'Choose target date.',
          'You will record contributions manually. GoalX will not move money.',
        ];
      }
      final targetDate = goal.targetDate;
      final date = targetDate == null
          ? ''
          : 'by ${DateFormat('d MMM yyyy').format(targetDate)}';
      return [
        'Build ${_money(goal.targetAmount)}${date.isEmpty ? '' : ' $date'}.',
        if (targetDate == null) 'Choose target date.',
        'You will record contributions manually. GoalX will not move money.',
      ];
    }

    if (goal.effectiveCycleTarget <= 0) {
      return [
        'Enter the amount needed each cycle to preview this plan.',
        GoalScheduleService.describe(goal),
        'This plan records activity only; it never auto-debits money.',
      ];
    }

    final action = goal.isRecurringObligation
        ? 'Keep ${_money(goal.effectiveCycleTarget)} ready'
        : 'Set aside ${_money(goal.effectiveCycleTarget)}';
    final lines = <String>[
      '$action ${GoalScheduleService.describe(goal).toLowerCase()}.',
    ];

    if (goal.isRecurringContribution && goal.overallTargetAmount != null) {
      lines.add('Overall corpus: ${_money(goal.overallTargetAmount!)}.');
    }
    final plannedCycles = GoalScheduleService.plannedOccurrenceCount(goal);
    if (plannedCycles != null) {
      lines.add(
        '$plannedCycles ${plannedCycles == 1 ? 'cycle' : 'cycles'} planned: '
        '${_money(GoalScheduleService.plannedContributionsBefore(goal, plannedCycles))} in total.',
      );
    }

    if (goal.stepUpPercent != null) {
      lines.add(stepUpPreview(goal, currencySymbol));
      lines.add(
          'Funding guidance below applies to the current cycle; later contributions increase with step-up.');
    }
    lines.add(
      'Funding guidance: ${_fundingLabel(goal.resolvedFundingFrequency)}.',
    );
    lines.addAll(_fundingPace(goal));
    lines.add(
      goal.carryForward
          ? 'Extra recorded funds can support the next cycle.'
          : 'Each cycle is measured separately without carry-forward.',
    );
    lines.add(
      goal.remindersMuted
          ? 'Due-date reminders are off for this plan.'
          : 'Due-date reminders are on when app notifications are allowed.',
    );
    lines.add('This plan records activity only; it never auto-debits money.');
    return lines;
  }

  String _money(double value) {
    final digits = value == value.roundToDouble() ? 0 : 2;
    return NumberFormat.currency(
      locale: 'en_IN',
      symbol: currencySymbol,
      decimalDigits: digits,
    ).format(value);
  }

  String _fundingLabel(FundingFrequency frequency) => switch (frequency) {
        FundingFrequency.manual => 'record when you add money',
        FundingFrequency.daily => 'set money aside daily',
        FundingFrequency.weekly => 'set money aside weekly',
        FundingFrequency.monthly => 'set money aside monthly',
      };

  List<String> _fundingPace(SavingsGoal goal) {
    final guidance = GoalScheduleService.fundingGuidance(
      goal,
      asOf: asOf ?? DateTime.now(),
    );
    if (guidance == null) return const [];

    final fundingUnit = _fundingUnit(goal.resolvedFundingFrequency);
    final fundingAdjective = _fundingAdjective(goal.resolvedFundingFrequency);
    final due = DateFormat('d MMM yyyy').format(guidance.firstCycleDueDate);
    final lines = <String>[];
    if (guidance.firstCycleSetAsideCount == 1) {
      lines.add(
        'First-cycle catch-up: set aside ${_money(guidance.firstCycleAmountPerSetAside)} now for the cycle due $due.',
      );
    } else {
      lines.add(
        'First cycle: set aside ${_money(guidance.firstCycleAmountPerSetAside)} per $fundingUnit across ${guidance.firstCycleSetAsideCount} set-asides before the $due due date.',
      );
    }

    if (guidance.requiresExactPerCyclePlanning) {
      final targets = guidance.targetsBeforeNextFundingEvent!;
      if (targets > 1) {
        lines.add(
          'Steady state: up to $targets ${_cycleUnit(goal)} targets (${_money(guidance.maximumReserveBeforeNextFundingEvent!)}) can fall before the next $fundingAdjective set-aside.',
        );
      } else {
        lines.add(
          'Steady state: the $fundingAdjective funding date does not align reliably with each ${_cycleUnit(goal)} cycle.',
        );
      }
      lines.add(
        'Use the exact ${_money(guidance.steadyStateAmountPerSetAside)} for each due cycle; a fixed $fundingAdjective division is not reliable.',
      );
    } else {
      lines.add(
        'Steady state: set aside ${_money(guidance.steadyStateAmountPerSetAside)} per $fundingUnit, based on at least ${guidance.steadyStateSetAsideCount} ${guidance.steadyStateSetAsideCount == 1 ? 'set-aside' : 'set-asides'} per cycle.',
      );
    }
    return lines;
  }

  String _fundingUnit(FundingFrequency frequency) => switch (frequency) {
        FundingFrequency.daily => 'day',
        FundingFrequency.weekly => 'week',
        FundingFrequency.monthly => 'month',
        FundingFrequency.manual => 'manual',
      };

  String _fundingAdjective(FundingFrequency frequency) => switch (frequency) {
        FundingFrequency.daily => 'daily',
        FundingFrequency.weekly => 'weekly',
        FundingFrequency.monthly => 'monthly',
        FundingFrequency.manual => 'manual',
      };

  String _cycleUnit(SavingsGoal goal) =>
      switch (goal.resolvedRecurrenceFrequency) {
        RecurrenceFrequency.daily => 'daily',
        RecurrenceFrequency.weekly => 'weekly',
        RecurrenceFrequency.monthly => 'monthly',
        RecurrenceFrequency.quarterly => 'quarterly',
        RecurrenceFrequency.halfYearly => 'half-yearly',
        RecurrenceFrequency.yearly => 'yearly',
      };
}
