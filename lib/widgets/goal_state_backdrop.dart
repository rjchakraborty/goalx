import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:goal_x/theme/design_tokens.dart';

/// Deterministic visual geometry for [GoalStateBackdrop].
///
/// [progress] is normalized to `0...1`. [pace] is normalized to `-1...1`,
/// where a positive value gives the contour a slight upward direction toward
/// the trailing edge. Invalid values fall back to a calm empty state.
@immutable
class GoalStateBackdropGeometry {
  const GoalStateBackdropGeometry._({
    required this.progress,
    required this.fillExtent,
    required this.tiltRadians,
    required this.contourAmplitude,
    required this.opacity,
    required this.isResolved,
  });

  // Keep the field in the lower portion of the viewport. Even a completed
  // goal should read as a quiet ambient cue rather than a colored page.
  static const double minFillExtent = 0.30;
  static const double maxFillExtent = 0.60;
  static const double maxTiltRadians = 0.024;
  static const double maxLightOpacity = 0.08;
  static const double maxDarkOpacity = 0.11;

  final double progress;

  /// Fraction of the available height occupied from the bottom edge.
  final double fillExtent;

  /// Angle of the contour baseline. Its absolute value never exceeds
  /// [maxTiltRadians].
  final double tiltRadians;

  /// Wave height as a fraction of the shortest paint dimension.
  final double contourAmplitude;

  /// Maximum alpha used by the backdrop gradient.
  final double opacity;

  /// Whether the visual has settled into its completed state.
  final bool isResolved;

  factory GoalStateBackdropGeometry.resolve({
    required double progress,
    required double pace,
    required bool isComplete,
    required Brightness brightness,
  }) {
    final normalizedProgress = _normalize(progress, min: 0, max: 1);
    final normalizedPace = _normalize(pace, min: -1, max: 1);
    final isResolved = isComplete || normalizedProgress >= 1;
    final effectiveProgress = isResolved ? 1.0 : normalizedProgress;
    final isDark = brightness == Brightness.dark;
    final opacity = isResolved
        ? (isDark ? 0.10 : 0.072)
        : (isDark ? 0.06 : 0.045) +
            effectiveProgress * (isDark ? 0.035 : 0.025);

    return GoalStateBackdropGeometry._(
      progress: effectiveProgress,
      fillExtent:
          minFillExtent + (maxFillExtent - minFillExtent) * effectiveProgress,
      tiltRadians: isResolved ? 0 : -normalizedPace * maxTiltRadians,
      contourAmplitude: isResolved ? 0.006 : 0.018,
      opacity: opacity.clamp(
        0,
        isDark ? maxDarkOpacity : maxLightOpacity,
      ),
      isResolved: isResolved,
    );
  }

  static GoalStateBackdropGeometry lerp(
    GoalStateBackdropGeometry begin,
    GoalStateBackdropGeometry end,
    double t,
  ) {
    return GoalStateBackdropGeometry._(
      progress: _lerpDouble(begin.progress, end.progress, t),
      fillExtent: _lerpDouble(begin.fillExtent, end.fillExtent, t),
      tiltRadians: _lerpDouble(begin.tiltRadians, end.tiltRadians, t),
      contourAmplitude:
          _lerpDouble(begin.contourAmplitude, end.contourAmplitude, t),
      opacity: _lerpDouble(begin.opacity, end.opacity, t),
      isResolved: t < 0.5 ? begin.isResolved : end.isResolved,
    );
  }

  static double _normalize(
    double value, {
    required double min,
    required double max,
  }) {
    if (!value.isFinite) return 0;
    return value.clamp(min, max).toDouble();
  }

  static double _lerpDouble(double begin, double end, double t) =>
      begin + (end - begin) * t;

  @override
  bool operator ==(Object other) {
    return other is GoalStateBackdropGeometry &&
        other.progress == progress &&
        other.fillExtent == fillExtent &&
        other.tiltRadians == tiltRadians &&
        other.contourAmplitude == contourAmplitude &&
        other.opacity == opacity &&
        other.isResolved == isResolved;
  }

  @override
  int get hashCode => Object.hash(
        progress,
        fillExtent,
        tiltRadians,
        contourAmplitude,
        opacity,
        isResolved,
      );
}

/// Theme roles consumed by [GoalStateBackdrop].
@immutable
class GoalStateBackdropColors {
  const GoalStateBackdropColors({
    required this.accent,
    required this.neutral,
  });

  factory GoalStateBackdropColors.from(ColorScheme colorScheme) {
    return GoalStateBackdropColors(
      accent: colorScheme.tertiary,
      neutral: colorScheme.surfaceContainerLow,
    );
  }

  final Color accent;
  final Color neutral;

  @override
  bool operator ==(Object other) =>
      other is GoalStateBackdropColors &&
      other.accent == accent &&
      other.neutral == neutral;

  @override
  int get hashCode => Object.hash(accent, neutral);
}

/// A quiet, noninteractive goal-state wash behind an unchanged child.
///
/// The contour rises with [progress], receives at most a one-degree directional
/// cue from [pace], and settles almost flat when [isComplete] is true. The
/// decoration never contributes semantics or intercepts input.
class GoalStateBackdrop extends StatelessWidget {
  const GoalStateBackdrop({
    super.key,
    required this.progress,
    required this.pace,
    required this.child,
    this.isComplete = false,
  });

  final double progress;
  final double pace;
  final bool isComplete;
  final Widget child;

  static Duration animationDurationFor({required bool reduceMotion}) =>
      reduceMotion ? Duration.zero : DesignTokens.durationSlow;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final accessibility =
        WidgetsBinding.instance.platformDispatcher.accessibilityFeatures;
    final reduceMotion =
        (MediaQuery.maybeDisableAnimationsOf(context) ?? false) ||
            accessibility.disableAnimations ||
            accessibility.reduceMotion;
    final geometry = GoalStateBackdropGeometry.resolve(
      progress: progress,
      pace: pace,
      isComplete: isComplete,
      brightness: theme.brightness,
    );
    final colors = GoalStateBackdropColors.from(theme.colorScheme);

    return TweenAnimationBuilder<GoalStateBackdropGeometry>(
      tween: _GoalStateBackdropGeometryTween(
        begin: geometry,
        end: geometry,
      ),
      duration: animationDurationFor(reduceMotion: reduceMotion),
      curve: DesignTokens.curveStandard,
      builder: (context, animatedGeometry, unchangedChild) {
        return Stack(
          fit: StackFit.passthrough,
          clipBehavior: Clip.none,
          children: [
            Positioned.fill(
              child: IgnorePointer(
                child: ExcludeSemantics(
                  child: RepaintBoundary(
                    child: CustomPaint(
                      painter: _GoalStateBackdropPainter(
                        geometry: animatedGeometry,
                        colors: colors,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            unchangedChild!,
          ],
        );
      },
      child: child,
    );
  }
}

class _GoalStateBackdropGeometryTween extends Tween<GoalStateBackdropGeometry> {
  _GoalStateBackdropGeometryTween({
    required super.begin,
    required super.end,
  });

  @override
  GoalStateBackdropGeometry lerp(double t) {
    return GoalStateBackdropGeometry.lerp(begin!, end!, t);
  }
}

class _GoalStateBackdropPainter extends CustomPainter {
  const _GoalStateBackdropPainter({
    required this.geometry,
    required this.colors,
  });

  final GoalStateBackdropGeometry geometry;
  final GoalStateBackdropColors colors;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || !size.width.isFinite || !size.height.isFinite) return;

    final width = size.width;
    final height = size.height;
    final baseY = height * (1 - geometry.fillExtent);
    final slope = math.tan(geometry.tiltRadians);
    final amplitude = math.min(width, height) * geometry.contourAmplitude;
    double contourY(double fraction) =>
        baseY + slope * (width * fraction - width / 2);

    final path = Path()
      ..moveTo(0, contourY(0) + amplitude * 0.08)
      ..cubicTo(
        width * 0.18,
        contourY(0.18) - amplitude,
        width * 0.34,
        contourY(0.34) + amplitude * 0.55,
        width * 0.5,
        contourY(0.5),
      )
      ..cubicTo(
        width * 0.66,
        contourY(0.66) - amplitude * 0.45,
        width * 0.84,
        contourY(0.84) + amplitude,
        width,
        contourY(1) - amplitude * 0.08,
      )
      ..lineTo(width, height)
      ..lineTo(0, height)
      ..close();

    final softenedAccent = Color.lerp(colors.accent, colors.neutral, 0.42)!;
    final shaderRect = Rect.fromLTRB(
      0,
      math.max(0, baseY - amplitude),
      width,
      height,
    );
    final paint = Paint()
      ..isAntiAlias = true
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          colors.accent.withValues(alpha: geometry.opacity),
          softenedAccent.withValues(alpha: geometry.opacity * 0.52),
          colors.neutral.withValues(alpha: 0),
        ],
        stops: const [0, 0.52, 1],
      ).createShader(shaderRect);

    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _GoalStateBackdropPainter oldDelegate) =>
      oldDelegate.geometry != geometry || oldDelegate.colors != colors;
}
