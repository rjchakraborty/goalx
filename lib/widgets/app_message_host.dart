import 'dart:async';

import 'package:flutter/material.dart';

import '../theme/design_tokens.dart';
import '../theme/interaction_state_colors.dart';

enum AppMessageType { info, success, warning, error }

@immutable
class AppMessageData {
  const AppMessageData({
    required this.id,
    required this.title,
    required this.message,
    required this.type,
    this.actionLabel,
    this.onAction,
    this.onDismissed,
  });

  final int id;
  final String title;
  final String message;
  final AppMessageType type;
  final String? actionLabel;
  final FutureOr<void> Function()? onAction;
  final VoidCallback? onDismissed;

  String get duplicateKey =>
      '$type\u0000$title\u0000$message\u0000$actionLabel';
}

/// App-wide, route-independent owner for brief user feedback.
///
/// Feedback reserves space above the navigator rather than covering route
/// controls. Bottom navigation and docked FABs retain their bottom anchor.
class AppMessageController {
  AppMessageController._();

  static final AppMessageController instance = AppMessageController._();

  final ValueNotifier<AppMessageData?> current = ValueNotifier(null);
  Timer? _timer;
  int _nextId = 0;
  int _hostCount = 0;

  bool show(
    String title,
    String message, {
    AppMessageType? type,
    Duration duration = const Duration(seconds: 4),
    String? actionLabel,
    FutureOr<void> Function()? onAction,
    VoidCallback? onDismissed,
  }) {
    final cleanTitle = title.trim();
    final cleanMessage = message.trim();
    if (cleanTitle.isEmpty || cleanMessage.isEmpty) return false;

    final next = AppMessageData(
      id: ++_nextId,
      title: cleanTitle,
      message: cleanMessage,
      type: type ?? _inferType(cleanTitle),
      actionLabel: actionLabel,
      onAction: onAction,
      onDismissed: onDismissed,
    );
    if (current.value?.duplicateKey == next.duplicateKey) return false;

    final previous = current.value;
    _timer?.cancel();
    previous?.onDismissed?.call();
    current.value = next;
    if (_hostCount > 0) {
      _timer = Timer(duration, () => dismiss(next.id));
    }
    return true;
  }

  void attachHost() {
    _hostCount++;
  }

  void detachHost() {
    if (_hostCount == 0) return;
    _hostCount--;
    if (_hostCount == 0) dismiss();
  }

  void dismiss([int? id]) {
    final visible = current.value;
    if (visible == null || (id != null && visible.id != id)) return;
    _timer?.cancel();
    _timer = null;
    current.value = null;
    visible.onDismissed?.call();
  }

  Future<void> invokeAction(int id) async {
    final visible = current.value;
    if (visible == null || visible.id != id) return;
    dismiss(id);
    await visible.onAction?.call();
  }

  AppMessageType _inferType(String title) {
    final normalized = title.toLowerCase();
    if (RegExp(r'error|failed|invalid|could not|not saved|missing|required')
        .hasMatch(normalized)) {
      return AppMessageType.error;
    }
    if (RegExp(r'warning|unavailable|not found|no backup|permission')
        .hasMatch(normalized)) {
      return AppMessageType.warning;
    }
    if (RegExp(r'success|created|updated|restored|welcome|thank|saved')
        .hasMatch(normalized)) {
      return AppMessageType.success;
    }
    return AppMessageType.info;
  }

  @visibleForTesting
  void reset() {
    _timer?.cancel();
    _timer = null;
    current.value = null;
    _nextId = 0;
    _hostCount = 0;
  }
}

/// Root feedback area for all short app messages.
class AppMessageHost extends StatefulWidget {
  const AppMessageHost({super.key, required this.child});

  final Widget child;

  @override
  State<AppMessageHost> createState() => _AppMessageHostState();
}

class _AppMessageHostState extends State<AppMessageHost> {
  @override
  void initState() {
    super.initState();
    AppMessageController.instance.attachHost();
  }

  @override
  void dispose() {
    AppMessageController.instance.detachHost();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<AppMessageData?>(
      valueListenable: AppMessageController.instance.current,
      child: widget.child,
      builder: (context, message, child) => ColoredBox(
        color: Theme.of(context).scaffoldBackgroundColor,
        child: Column(
          // Paint feedback after the navigator so modal-route BlockSemantics
          // cannot hide its announcement or action. Reverse layout keeps it top.
          verticalDirection: VerticalDirection.up,
          children: [
            Expanded(
              child: MediaQuery.removePadding(
                context: context,
                removeTop: message != null,
                child: child!,
              ),
            ),
            AnimatedSwitcher(
              // Whole-card fades make actionable feedback unreadable in motion.
              // Change it atomically so text keeps its theme contrast throughout.
              duration: Duration.zero,
              switchInCurve: DesignTokens.curveEnter,
              switchOutCurve: DesignTokens.curveExit,
              child: message == null
                  ? const SizedBox.shrink(key: ValueKey('no-app-message'))
                  : SafeArea(
                      key: ValueKey(message.id),
                      bottom: false,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(
                          DesignTokens.spacingL,
                          DesignTokens.spacingS,
                          DesignTokens.spacingL,
                          DesignTokens.spacingS,
                        ),
                        child: Align(
                          heightFactor: 1,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 520),
                            child: _AppMessageCard(message: message),
                          ),
                        ),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AppMessageCard extends StatelessWidget {
  const _AppMessageCard({required this.message});

  final AppMessageData message;

  @override
  Widget build(BuildContext context) {
    final colors = InteractionStateColors.of(context);
    final icon = switch (message.type) {
      AppMessageType.success => Icons.check_circle_outline_rounded,
      AppMessageType.warning => Icons.warning_amber_rounded,
      AppMessageType.error => Icons.error_outline_rounded,
      AppMessageType.info => Icons.info_outline_rounded,
    };
    final iconColor = message.type == AppMessageType.error
        ? colors.informationErrorForeground
        : colors.informationForeground;

    return Semantics(
      container: true,
      liveRegion: true,
      label: '${message.title}. ${message.message}',
      child: Material(
        color: colors.informationBackground,
        elevation: DesignTokens.elevationHigh,
        shadowColor: Colors.black.withValues(alpha: 0.18),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(DesignTokens.radius),
          side: BorderSide(
            color: colors.informationBorder,
            width: DesignTokens.borderWidthMedium,
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(icon, size: 22, color: iconColor),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      message.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                            color: colors.informationForeground,
                            fontWeight: FontWeight.w700,
                          ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      message.message,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: colors.informationSecondaryForeground,
                            height: 1.35,
                          ),
                    ),
                  ],
                ),
              ),
              if (message.actionLabel != null) ...[
                const SizedBox(width: 4),
                TextButton(
                  onPressed: () =>
                      AppMessageController.instance.invokeAction(message.id),
                  child: Text(message.actionLabel!, maxLines: 1),
                ),
              ] else
                Semantics(
                  button: true,
                  label: 'Dismiss',
                  child: IconButton(
                    onPressed: () =>
                        AppMessageController.instance.dismiss(message.id),
                    icon: const Icon(Icons.close_rounded, size: 20),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
