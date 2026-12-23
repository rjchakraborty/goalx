import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/services/funnel_telemetry_service.dart';
import 'package:goal_x/services/goal_forecast_service.dart';
import 'package:goal_x/storage/storage_manager.dart';
import 'package:goal_x/theme/design_tokens.dart';
import 'package:goal_x/theme/interaction_state_colors.dart';
import 'package:goal_x/utils/compact_amount_parser.dart';

/// Optional Forecast & Inflation trajectory card for [GoalDetailsScreen].
///
/// Always keeps Cash-Truth balances separate and clearly marks projections as
/// illustrative and non-guaranteed.
class GoalForecastCard extends StatefulWidget {
  const GoalForecastCard({
    super.key,
    required this.goal,
    required this.cashTruthSaved,
    required this.accounts,
    required this.transactions,
    required this.currencySymbol,
  });

  final SavingsGoal goal;
  final double cashTruthSaved;
  final List<Account> accounts;
  final List<AccountTransaction> transactions;
  final String currencySymbol;

  @override
  State<GoalForecastCard> createState() => _GoalForecastCardState();
}

class _GoalForecastCardState extends State<GoalForecastCard> {
  final StorageManager _storage = StorageManager();
  bool _expanded = false;

  void _setExpanded(bool value) {
    setState(() => _expanded = value);
    FunnelTelemetryService.instance.track(
      FunnelEvent.forecastToggled,
      properties: {
        'source': 'goal_details',
        'enabled': value,
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final infoColors = InteractionStateColors.of(context);

    final returnOverride =
        _storage.getGoalForecastReturnOverride(widget.goal.uuid);
    final inflationOverride =
        _storage.getGoalForecastInflationOverride(widget.goal.uuid);
    final defaultInflation = _storage.getDefaultInflationPercent();

    final forecast = GoalForecastService.projectGoal(
      goal: widget.goal,
      cashTruthSaved: widget.cashTruthSaved,
      accounts: widget.accounts,
      transactions: widget.transactions,
      now: DateTime.now(),
      returnPercentOverride: returnOverride,
      inflationPercentOverride: inflationOverride,
      defaultInflationPercent: defaultInflation,
    );

    final hasOverrides = returnOverride != null || inflationOverride != null;

    return Card(
      key: const ValueKey('goal-forecast-card'),
      elevation: 0,
      margin: const EdgeInsets.only(top: DesignTokens.spacingL),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(DesignTokens.radius),
        side: BorderSide(color: colorScheme.outline),
      ),
      child: Padding(
        padding: const EdgeInsets.all(DesignTokens.spacingL),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () => _setExpanded(!_expanded),
              child: Row(
                children: [
                  Icon(
                    Icons.auto_graph_rounded,
                    size: 20,
                    color: colorScheme.primary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Forecast & Inflation',
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        if (!_expanded)
                          Text(
                            'Preview illustrative growth and inflation impact without changing recorded cash.',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
                  ),
                  Switch(
                    key: const ValueKey('goal-forecast-toggle'),
                    value: _expanded,
                    onChanged: _setExpanded,
                  ),
                ],
              ),
            ),
            if (_expanded) ...[
              const SizedBox(height: DesignTokens.spacingM),
              Row(
                children: [
                  Expanded(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: infoColors.informationBackground,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        '${forecast.returnSourceLabel} · ${forecast.projectedMonthsToTarget} mo horizon',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: infoColors.informationForeground,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                  if (hasOverrides)
                    TextButton(
                      onPressed: () async {
                        await _storage
                            .clearGoalForecastOverrides(widget.goal.uuid);
                        if (mounted) setState(() {});
                      },
                      child: const Text('Reset'),
                    ),
                ],
              ),
              const SizedBox(height: DesignTokens.spacingM),
              SizedBox(
                height: 118,
                width: double.infinity,
                child: CustomPaint(
                  painter: _ForecastTrajectoryPainter(
                    points: forecast.curvePoints,
                    primaryColor: colorScheme.primary,
                    cashLineColor: infoColors.successForeground,
                    targetLineColor: infoColors.warningForeground,
                    gridColor: colorScheme.outlineVariant,
                  ),
                ),
              ),
              const SizedBox(height: DesignTokens.spacingS),
              Wrap(
                spacing: 12,
                runSpacing: 4,
                children: [
                  _LegendItem(
                    color: infoColors.successForeground,
                    label:
                        'Cash-Truth (${widget.currencySymbol}${CompactAmountParser.format(forecast.cashTruthSaved)})',
                  ),
                  _LegendItem(
                    color: colorScheme.primary,
                    label: 'Projected path',
                    dashed: true,
                  ),
                  _LegendItem(
                    color: infoColors.warningForeground,
                    label: 'Inflation-adjusted target',
                  ),
                ],
              ),
              const SizedBox(height: DesignTokens.spacingL),
              Row(
                children: [
                  Expanded(
                    child: _ForecastMetric(
                      label: 'Projected corpus',
                      value:
                          '${widget.currencySymbol}${CompactAmountParser.format(forecast.projectedCorpusAtTarget)}',
                    ),
                  ),
                  Expanded(
                    child: _ForecastMetric(
                      label: 'Inflation target',
                      value:
                          '${widget.currencySymbol}${CompactAmountParser.format(forecast.inflationAdjustedTarget)}',
                    ),
                  ),
                  Expanded(
                    child: _ForecastMetric(
                      label: 'Est. monthly pace',
                      value:
                          '${widget.currencySymbol}${CompactAmountParser.format(forecast.requiredMonthlySaving)}',
                    ),
                  ),
                ],
              ),
              const SizedBox(height: DesignTokens.spacingM),
              _SliderRow(
                label:
                    'Expected return: ${forecast.assumedReturnPercent.toStringAsFixed(1)}% p.a.',
                value: forecast.assumedReturnPercent.clamp(0.0, 18.0),
                min: 0.0,
                max: 18.0,
                divisions: 36,
                onChanged: (v) async {
                  await _storage.setGoalForecastReturnOverride(
                      widget.goal.uuid, v);
                  if (mounted) setState(() {});
                },
              ),
              _SliderRow(
                label:
                    'Annual inflation: ${forecast.assumedInflationPercent.toStringAsFixed(1)}%',
                value: forecast.assumedInflationPercent.clamp(0.0, 12.0),
                min: 0.0,
                max: 12.0,
                divisions: 24,
                onChanged: (v) async {
                  await _storage.setGoalForecastInflationOverride(
                      widget.goal.uuid, v);
                  if (mounted) setState(() {});
                },
              ),
              const SizedBox(height: DesignTokens.spacingS),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: colorScheme.surfaceContainerHighest
                      .withValues(alpha: 0.45),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  forecast.disclaimer,
                  key: const ValueKey('goal-forecast-disclaimer'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _LegendItem extends StatelessWidget {
  const _LegendItem({
    required this.color,
    required this.label,
    this.dashed = false,
  });

  final Color color;
  final String label;
  final bool dashed;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 12,
          height: 3,
          decoration: BoxDecoration(
            color: dashed ? color.withValues(alpha: 0.65) : color,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        const SizedBox(width: 5),
        Text(
          label,
          style: Theme.of(context).textTheme.labelSmall,
        ),
      ],
    );
  }
}

class _ForecastMetric extends StatelessWidget {
  const _ForecastMetric({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
      ],
    );
  }
}

class _SliderRow extends StatelessWidget {
  const _SliderRow({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.onChanged,
  });

  final String label;
  final double value;
  final double min;
  final double max;
  final int divisions;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: Theme.of(context).textTheme.bodySmall),
        Slider(
          value: value.clamp(min, max),
          min: min,
          max: max,
          divisions: divisions,
          onChanged: onChanged,
        ),
      ],
    );
  }
}

class _ForecastTrajectoryPainter extends CustomPainter {
  _ForecastTrajectoryPainter({
    required this.points,
    required this.primaryColor,
    required this.cashLineColor,
    required this.targetLineColor,
    required this.gridColor,
  });

  final List<ForecastPoint> points;
  final Color primaryColor;
  final Color cashLineColor;
  final Color targetLineColor;
  final Color gridColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (points.length < 2) return;

    var maxY = 1.0;
    for (final pt in points) {
      maxY = math.max(maxY, pt.projectedCorpus);
      maxY = math.max(maxY, pt.inflationAdjustedTarget);
      maxY = math.max(maxY, pt.cashTruthBaseline);
    }
    maxY *= 1.1;

    double xFor(int index) =>
        (index / (points.length - 1)) * (size.width - 12) + 6;
    double yFor(double v) =>
        size.height - 10 - ((v / maxY).clamp(0.0, 1.0) * (size.height - 20));

    final gridPaint = Paint()
      ..color = gridColor.withValues(alpha: 0.45)
      ..strokeWidth = 1;
    for (final frac in [0.25, 0.5, 0.75, 1.0]) {
      final y = size.height - 10 - (frac * (size.height - 20));
      canvas.drawLine(Offset(6, y), Offset(size.width - 6, y), gridPaint);
    }

    // Cash-Truth baseline (solid horizontal line)
    final cashPaint = Paint()
      ..color = cashLineColor
      ..strokeWidth = 2.0
      ..style = PaintingStyle.stroke;
    final cashY = yFor(points.first.cashTruthBaseline);
    canvas.drawLine(
      Offset(xFor(0), cashY),
      Offset(xFor(points.length - 1), cashY),
      cashPaint,
    );

    // Inflation-adjusted target trajectory (muted solid thin line)
    final targetPath = Path();
    for (var i = 0; i < points.length; i++) {
      final pt = Offset(xFor(i), yFor(points[i].inflationAdjustedTarget));
      if (i == 0) {
        targetPath.moveTo(pt.dx, pt.dy);
      } else {
        targetPath.lineTo(pt.dx, pt.dy);
      }
    }
    canvas.drawPath(
      targetPath,
      Paint()
        ..color = targetLineColor.withValues(alpha: 0.85)
        ..strokeWidth = 1.8
        ..style = PaintingStyle.stroke,
    );

    // Projected growth path (dashed line)
    final projPaint = Paint()
      ..color = primaryColor
      ..strokeWidth = 2.4
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i < points.length - 1; i++) {
      final p0 = Offset(xFor(i), yFor(points[i].projectedCorpus));
      final p1 = Offset(xFor(i + 1), yFor(points[i + 1].projectedCorpus));
      _drawDashedSegment(canvas, p0, p1, projPaint);
    }
  }

  void _drawDashedSegment(Canvas canvas, Offset start, Offset end, Paint paint) {
    const dashLen = 6.0;
    const gapLen = 4.0;
    final total = (end - start).distance;
    if (total <= 0) return;
    final dir = (end - start) / total;
    var dist = 0.0;
    while (dist < total) {
      final next = math.min(total, dist + dashLen);
      canvas.drawLine(start + dir * dist, start + dir * next, paint);
      dist += dashLen + gapLen;
    }
  }

  @override
  bool shouldRepaint(covariant _ForecastTrajectoryPainter oldDelegate) =>
      oldDelegate.points != points ||
      oldDelegate.primaryColor != primaryColor ||
      oldDelegate.cashLineColor != cashLineColor ||
      oldDelegate.targetLineColor != targetLineColor;
}
