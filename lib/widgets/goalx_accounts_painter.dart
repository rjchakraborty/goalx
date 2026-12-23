import 'dart:math' as math;
import 'package:flutter/material.dart';

/// Decorative empty-account artwork; the shared owner controls visibility.
/// A place for future records, without a bank, balance or success cue.
/// The existing owner must supply the accepted one-shot lifecycle wrapper.
class GoalXAccountsPainter extends CustomPainter {
  GoalXAccountsPainter(
      {required this.accent,
      required this.surface,
      this.progress = 1,
      this.friendly = false,
      this.animation,
      this.enterFraction = 3 / 7})
      : super(repaint: animation);
  final Color accent;
  final Color surface;
  final double progress;
  final bool friendly;
  final Animation<double>? animation;
  final double enterFraction;
  @override
  void paint(Canvas canvas, Size size) {
    final t = (animation?.value ?? progress).clamp(0.0, 1.0);
    final fraction = enterFraction.clamp(.001, .999);
    final arrive =
        Curves.easeOutCubic.transform((t / fraction).clamp(0.0, 1.0));
    final open = Curves.easeInOutCubic
        .transform(((t - fraction) / (1 - fraction)).clamp(0.0, 1.0));
    final scale = math.min(size.width / 144, size.height / 96);
    canvas.save();
    canvas.translate(
        (size.width - 144 * scale) / 2, (size.height - 96 * scale) / 2);
    canvas.scale(scale);
    canvas.drawOval(const Rect.fromLTWH(12, 8, 124, 80),
        Paint()..color = accent.withValues(alpha: .06));
    final stroke = Paint()
      ..color = accent
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    // A route leads beside the empty container, never into an implied deposit.
    final route = Path()
      ..moveTo(32, 74)
      ..cubicTo(58, 81, 56, 59, 70, 59);
    final metric = route.computeMetrics().first;
    canvas.drawPath(
        metric.extractPath(0, metric.length * (.2 + .8 * open)), stroke);
    final left = 86 - 4 * open;
    final right = 116 + 4 * open;
    // A shared base reads as an open container rather than a scanning frame.
    // Nothing appears or fills inside.
    canvas.drawPath(
        Path()
          ..moveTo(left + 9, 32)
          ..lineTo(left + 4, 32)
          ..quadraticBezierTo(left, 32, left, 36)
          ..lineTo(left, 57)
          ..quadraticBezierTo(left, 61, left + 4, 61)
          ..lineTo(right - 4, 61)
          ..quadraticBezierTo(right, 61, right, 57)
          ..lineTo(right, 36)
          ..quadraticBezierTo(right, 32, right - 4, 32)
          ..lineTo(right - 9, 32),
        stroke);
    canvas.save();
    canvas.translate(32, 63 + 6 * (1 - arrive));
    canvas.rotate(-4 * (1 - arrive) * math.pi / 180);
    final shape = RRect.fromRectAndRadius(
        const Rect.fromLTWH(-16, -16, 32, 32), const Radius.circular(12));
    canvas.drawRRect(shape, Paint()..color = surface);
    canvas.drawRRect(shape, stroke);
    if (friendly) {
      final gaze = open;
      canvas.drawCircle(Offset(-6 + gaze, -4), 1.4, Paint()..color = accent);
      canvas.drawCircle(Offset(5 + gaze, -4), 1.4, Paint()..color = accent);
      canvas.drawPath(
          Path()
            ..moveTo(-4, 2)
            ..quadraticBezierTo(0, 5, 4, 2),
          stroke..strokeWidth = 1.5);
    } else {
      canvas.drawLine(const Offset(-7, -5), const Offset(6, -5), stroke);
      canvas.drawLine(const Offset(-7, 3), const Offset(2, 3), stroke);
    }
    canvas.restore();
    canvas.restore();
  }

  @override
  bool? hitTest(Offset position) => false;
  @override
  bool shouldRepaint(covariant GoalXAccountsPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.accent != accent ||
      oldDelegate.surface != surface ||
      oldDelegate.friendly != friendly ||
      oldDelegate.animation != animation ||
      oldDelegate.enterFraction != enterFraction;
  @override
  bool shouldRebuildSemantics(covariant GoalXAccountsPainter oldDelegate) => false;
}
