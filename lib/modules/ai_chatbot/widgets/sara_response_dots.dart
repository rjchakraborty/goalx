import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:goal_x/theme/design_tokens.dart';

/// Quiet, decorative activity beside the response's readable status text.
class SaraResponseDots extends StatefulWidget {
  const SaraResponseDots({super.key});

  @override
  State<SaraResponseDots> createState() => _SaraResponseDotsState();
}

class _SaraResponseDotsState extends State<SaraResponseDots>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _controller;
  bool _motionEnabled = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: DesignTokens.durationSlower * 3,
    );
    WidgetsBinding.instance.addObserver(this);
  }

  void _updateMotion() {
    final accessibility =
        WidgetsBinding.instance.platformDispatcher.accessibilityFeatures;
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _motionEnabled = TickerMode.valuesOf(context).enabled &&
        (lifecycle == null || lifecycle == AppLifecycleState.resumed) &&
        !(MediaQuery.maybeDisableAnimationsOf(context) ?? false) &&
        !accessibility.disableAnimations &&
        !accessibility.reduceMotion;
    if (_motionEnabled) {
      if (!_controller.isAnimating) _controller.repeat();
    } else {
      _controller.stop();
      _controller.value = 0;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _updateMotion();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    setState(_updateMotion);
  }

  @override
  void didChangeAccessibilityFeatures() {
    setState(_updateMotion);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.onSurfaceVariant;
    return ExcludeSemantics(
      child: RepaintBoundary(
        child: SizedBox(
          width: 23,
          height: 14,
          child: AnimatedBuilder(
            animation: _controller,
            builder: (context, _) => Row(
              children: [
                for (var index = 0; index < 3; index++) ...[
                  if (index > 0) const SizedBox(width: 4),
                  Opacity(
                    opacity: _motionEnabled
                        ? 0.35 +
                            0.65 *
                                (1 +
                                    math.cos(2 *
                                        math.pi *
                                        (_controller.value - index / 3))) /
                                2
                        : 0.65,
                    child: Container(
                      width: 5,
                      height: 5,
                      decoration:
                          BoxDecoration(color: color, shape: BoxShape.circle),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
