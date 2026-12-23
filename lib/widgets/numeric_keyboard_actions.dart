import 'package:flutter/material.dart';
import 'package:keyboard_actions/keyboard_actions.dart';

class NumericKeyboardActions extends StatelessWidget {
  const NumericKeyboardActions({
    super.key,
    required this.focusNodes,
    required this.child,
    this.enabled = true,
    this.isDialog = false,
    this.autoScroll = false,
  });

  final List<FocusNode> focusNodes;
  final Widget child;
  final bool enabled;
  final bool isDialog;
  final bool autoScroll;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return KeyboardActions(
      enable: enabled && focusNodes.isNotEmpty,
      isDialog: isDialog,
      autoScroll: autoScroll,
      disableScroll: !autoScroll,
      tapOutsideBehavior: TapOutsideBehavior.translucentDismiss,
      keepFocusOnTappingNode: true,
      config: KeyboardActionsConfig(
        keyboardActionsPlatform: KeyboardActionsPlatform.IOS,
        keyboardBarColor: colorScheme.surfaceContainer,
        keyboardSeparatorColor: colorScheme.outlineVariant,
        nextFocus: focusNodes.length > 1,
        actions: [
          for (final focusNode in focusNodes)
            KeyboardActionsItem(
              focusNode: focusNode,
              displayArrows: focusNodes.length > 1,
              displayDoneButton: true,
              onTapAction: focusNode.unfocus,
            ),
        ],
      ),
      child: child,
    );
  }
}
