import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:goal_x/theme/design_tokens.dart';
import 'package:goal_x/utils/responsive_utils.dart';

/// Keeps phone surfaces portrait and tablet surfaces landscape.
///
/// Native platform configuration owns the normal rotation lock. This gate is
/// the visible fallback for large-screen Android versions, multi-window modes,
/// or OEM behavior that can override a requested orientation.
class DeviceOrientationGate extends StatelessWidget {
  const DeviceOrientationGate({
    required this.child,
    super.key,
  });

  final Widget child;

  @visibleForTesting
  static bool isTabletClass(Size size) =>
      size.shortestSide >= ResponsiveUtils.mobileBreakpoint;

  @visibleForTesting
  static bool isSupportedOrientation(
    Size windowSize, {
    Size? displaySize,
    TargetPlatform platform = TargetPlatform.android,
  }) {
    final effectiveDisplaySize = displaySize ?? windowSize;
    final tablet = isTabletClass(effectiveDisplaySize);
    final windowIsPortrait = windowSize.height > windowSize.width;
    final windowIsLandscape = windowSize.width > windowSize.height;
    final displayIsLandscape =
        effectiveDisplaySize.width > effectiveDisplaySize.height;
    if (platform == TargetPlatform.android) {
      return tablet
          ? windowIsLandscape && displayIsLandscape
          : windowIsPortrait;
    }
    return tablet ? windowIsLandscape : windowIsPortrait;
  }

  static bool _isMobilePlatform(TargetPlatform platform) =>
      platform == TargetPlatform.android || platform == TargetPlatform.iOS;

  @override
  Widget build(BuildContext context) {
    final platform = Theme.of(context).platform;
    if (kIsWeb || !_isMobilePlatform(platform)) return child;

    final windowSize = MediaQuery.sizeOf(context);
    final display = View.maybeOf(context)?.display;
    final displaySize =
        display == null ? windowSize : display.size / display.devicePixelRatio;
    if (isSupportedOrientation(
      windowSize,
      displaySize: displaySize,
      platform: platform,
    )) {
      return child;
    }

    final theme = Theme.of(context);
    final tablet = isTabletClass(displaySize);
    final target = tablet ? 'landscape' : 'portrait';
    final device = tablet ? 'tablet' : 'phone';

    return Scaffold(
      key: const ValueKey('device-orientation-gate'),
      backgroundColor: theme.colorScheme.surface,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(DesignTokens.spacingXl),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Semantics(
                liveRegion: true,
                label: 'Rotate your $device to $target',
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      tablet
                          ? Icons.screen_rotation_rounded
                          : Icons.stay_current_portrait_rounded,
                      size: 48,
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(height: DesignTokens.spacingL),
                    Text(
                      'Rotate your $device',
                      key: const ValueKey('device-orientation-title'),
                      textAlign: TextAlign.center,
                      style: theme.textTheme.headlineSmall?.copyWith(
                        color: theme.colorScheme.onSurface,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: DesignTokens.spacingS),
                    Text(
                      tablet
                          ? 'GoalX uses a landscape workspace on tablets.'
                          : 'GoalX is designed for portrait on phones.',
                      key: const ValueKey('device-orientation-guidance'),
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyLarge?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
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
