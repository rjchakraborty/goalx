import 'package:flutter/material.dart';
import 'package:goal_x/theme/text_style_manager.dart';
import 'package:goal_x/utils/common_utils.dart';
import 'package:goal_x/utils/compact_amount_parser.dart';

/// Shared confirmation shown below manually entered money fields.
///
/// The raw shorthand remains editable while the field has focus. This widget
/// immediately confirms the interpreted amount in words; the owning screen
/// continues to normalize the controller on blur and parse it again on save.
class CompactAmountFeedback extends StatelessWidget {
  const CompactAmountFeedback({
    super.key,
    required this.controller,
    this.helperText = 'Try 45k, 1.2 L, or 1.2 cr',
    this.semanticsIdentifier,
  });

  final TextEditingController controller;
  final String helperText;
  final String? semanticsIdentifier;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: controller,
      builder: (context, value, _) {
        final amount = CompactAmountParser.parse(value.text);
        final words = amount == null ||
                amount <= 0 ||
                amount > CompactAmountParser.maximumAmount
            ? null
            : CommonUtils.amountInWords(amount);
        final content = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              helperText,
              style: TextStyleManager.captionStyle(context).copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 180),
              // Let AnimatedSwitcher assign a distinct key to each transition.
              // Rapid empty/value/empty edits can overlap outgoing fades.
              transitionBuilder: (child, animation) => FadeTransition(
                opacity: animation,
                child: child,
              ),
              child: words == null || words.isEmpty
                  ? const SizedBox.shrink()
                  : Padding(
                      key: ValueKey(words),
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        words,
                        style: TextStyleManager.captionStyle(context).copyWith(
                          color: theme.colorScheme.onSurface,
                          fontStyle: FontStyle.italic,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
            ),
          ],
        );

        if (semanticsIdentifier == null) return content;
        return Semantics(
          identifier: semanticsIdentifier,
          liveRegion: true,
          child: content,
        );
      },
    );
  }
}
