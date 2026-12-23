import 'dart:math' as math;
import 'package:flutter/material.dart';

/// Decorative asset only. The shared empty-state owner keeps title, CTA and state.
/// Pass route/viewport visibility explicitly; one entrance, never a repeating loop.
class GoalXNoGoalsArt extends StatefulWidget {
  const GoalXNoGoalsArt(
      {super.key,
      required this.active,
      required this.enterDuration,
      required this.pathDuration,
      this.size = const Size(144, 96),
      this.friendly = false,
      this.painterBuilder,
      this.painterKey = const ValueKey('goalx-no-goals-art')});
  final bool active;
  final Duration enterDuration;
  final Duration pathDuration;
  final Size size;
  final bool friendly;
  /// Other decorative painters share this same one-shot lifecycle owner.
  final CustomPainter Function(Animation<double> animation, Color accent,
      Color surface, double enterFraction)? painterBuilder;
  final Key painterKey;
  @override
  State<GoalXNoGoalsArt> createState() => _GoalXNoGoalsArtState();
}

class _GoalXNoGoalsArtState extends State<GoalXNoGoalsArt>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _controller;
  bool _foreground = true;
  bool _reduced = false;
  @override
  void initState() {
    super.initState();
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    _controller = AnimationController(
        vsync: this, duration: widget.enterDuration + widget.pathDuration);
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(covariant GoalXNoGoalsArt oldWidget) {
    super.didUpdateWidget(oldWidget);
    final duration = widget.enterDuration + widget.pathDuration;
    if (_controller.duration != duration) {
      _controller.stop();
      _controller.duration = duration;
    }
    _sync();
  }

  @override
  void didChangeAccessibilityFeatures() {
    if (mounted) _sync();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (mounted) _sync();
  }

  void _sync() {
    final a = WidgetsBinding.instance.platformDispatcher.accessibilityFeatures;
    _reduced = (MediaQuery.maybeDisableAnimationsOf(context) ?? false) ||
        a.disableAnimations ||
        a.reduceMotion;
    if (_reduced || _controller.duration == Duration.zero) {
      _controller.stop();
      _controller.value = 1;
      return;
    }
    if (!widget.active ||
        !_foreground ||
        !TickerMode.valuesOf(context).enabled) {
      _controller.stop();
      return;
    }
    if (_controller.value < 1 && !_controller.isAnimating) {
      _controller.forward();
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final enterFraction = widget.enterDuration.inMicroseconds /
        math.max(1, (widget.enterDuration + widget.pathDuration).inMicroseconds);
    return ExcludeSemantics(
        child: IgnorePointer(
            child: RepaintBoundary(
      child: SizedBox.fromSize(
          size: widget.size,
          child: CustomPaint(
            key: widget.painterKey,
            painter: widget.painterBuilder
                    ?.call(_controller, c.secondary, c.surface, enterFraction) ??
                GoalXNoGoalsPainter(
                animation: _controller,
                accent: c.secondary,
                surface: c.surface,
                friendly: widget.friendly,
                enterFraction: enterFraction),
          )),
    )));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.dispose();
    super.dispose();
  }
}

/// Pure-time vector; progress=1 is the static/reduced-motion final frame.
/// The rounded waypoint and path derive from GoalX's existing local artwork.
class GoalXNoGoalsPainter extends CustomPainter {
  GoalXNoGoalsPainter(
      {this.animation,
      this.progress = 1,
      required this.accent,
      required this.surface,
      this.friendly = false,
      this.enterFraction = 3 / 7})
      : super(repaint: animation);
  final Animation<double>? animation;
  final double progress;
  final Color accent;
  final Color surface;
  final bool friendly;
  final double enterFraction;
  static final Path _route = Path()
    ..moveTo(32, 74)
    ..cubicTo(62, 84, 42, 45, 74, 49)
    ..cubicTo(98, 53, 102, 49, 114, 40);
  static final _metric = _route.computeMetrics().first;
  @override
  void paint(Canvas canvas, Size size) {
    final t = (animation?.value ?? progress).clamp(0.0, 1.0);
    final fraction = enterFraction.clamp(.001, .999);
    final enter = Curves.easeOutCubic.transform((t / fraction).clamp(0.0, 1.0));
    final reveal = Curves.easeInOutCubic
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
      ..strokeCap = StrokeCap.round;
    // An open intention, never a completed target or an implied money transfer.
    canvas.drawPath(
        _metric.extractPath(0, _metric.length * (.12 + .88 * reveal)), stroke);
    canvas.save();
    canvas.translate(32, 63 + (1 - enter) * 6);
    canvas.rotate(
        (-4 * (1 - enter) + math.sin(reveal * math.pi) * 2) * math.pi / 180);
    final waypoint = RRect.fromRectAndRadius(
        const Rect.fromLTWH(-16, -16, 32, 32), const Radius.circular(12));
    canvas.drawRRect(waypoint, Paint()..color = surface);
    canvas.drawRRect(waypoint, stroke);
    if (friendly) {
      final gaze = 1.2 * reveal;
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
  bool shouldRepaint(covariant GoalXNoGoalsPainter oldDelegate) =>
      oldDelegate.animation != animation ||
      oldDelegate.progress != progress ||
      oldDelegate.accent != accent ||
      oldDelegate.surface != surface ||
      oldDelegate.friendly != friendly ||
      oldDelegate.enterFraction != enterFraction;
  @override
  bool shouldRebuildSemantics(covariant GoalXNoGoalsPainter oldDelegate) =>
      false;
}
