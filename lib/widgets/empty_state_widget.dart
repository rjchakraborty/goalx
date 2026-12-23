import 'package:flutter/material.dart';
import 'package:goal_x/theme/design_tokens.dart';
import 'package:goal_x/theme/text_style_manager.dart';
import 'package:goal_x/utils/quote_manager.dart';
import 'package:goal_x/widgets/goalx_avatar_art.dart';

/// Caller-owned intent; errors and completion retain their existing icon.
enum EmptyStateArtwork { goals, accounts, transactions, archive, search, completed }

class EmptyStateWidget extends StatefulWidget {
  final String title;
  final String message;
  final IconData icon;
  final VoidCallback? onActionPressed;
  final String? actionLabel;
  final IconData? actionIcon;
  final Key? actionKey;
  final double? iconSize;
  final double? titleFontSize;
  final bool showQuote;
  final Quote? quote;
  final bool compactMode;
  final EmptyStateArtwork? artwork;
  final bool showFriendlyExpression;

  /// Opt in only after the caller has established a genuine empty state.
  final bool animateArtwork;

  // Constructor with backward compatibility
  const EmptyStateWidget({
    Key? key,
    required this.title,
    required this.message,
    required this.icon,
    this.onActionPressed,
    this.actionLabel,
    this.actionIcon,
    this.actionKey,
    this.iconSize = 64.0,
    this.titleFontSize,
    this.showQuote = true, // Default to true for backward compatibility
    this.quote,
    this.compactMode = false, // Default to false for backward compatibility
    this.artwork,
    this.showFriendlyExpression = false,
    this.animateArtwork = false,
  }) : super(key: key);

  @override
  State<EmptyStateWidget> createState() => _EmptyStateWidgetState();
}

class _EmptyStateWidgetState extends State<EmptyStateWidget> {
  Widget _buildArtwork(BuildContext context, double size) {
    final mood = switch (widget.artwork!) {
      EmptyStateArtwork.goals =>
        widget.showFriendlyExpression
            ? GoalXAvatarMood.inviting : GoalXAvatarMood.attentive,
      EmptyStateArtwork.accounts => widget.showFriendlyExpression
          ? GoalXAvatarMood.inviting : GoalXAvatarMood.accountSelection,
      EmptyStateArtwork.transactions => GoalXAvatarMood.attentive,
      EmptyStateArtwork.archive => GoalXAvatarMood.resting,
      EmptyStateArtwork.search => GoalXAvatarMood.searching,
      EmptyStateArtwork.completed => GoalXAvatarMood.pleased,
    };
    return GoalXAvatarArt(
      key: const ValueKey('empty-state-artwork'),
      size: Size(size * 1.5, size),
      mood: mood,
      painterKey: ValueKey('goalx-avatar-${widget.artwork!.name}'),
      animate: widget.animateArtwork && !widget.compactMode,
    );
  }

  Widget _buildActionButton() {
    final style = ElevatedButton.styleFrom(
      padding: widget.compactMode
          ? const EdgeInsets.symmetric(horizontal: 16, vertical: 8)
          : const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(DesignTokens.radius),
      ),
    );
    final label = Text(
      widget.actionLabel!,
      style: TextStyle(fontSize: widget.compactMode ? 12.0 : 14.0),
    );

    if (widget.actionIcon == null) {
      return ElevatedButton(
        key: widget.actionKey,
        onPressed: widget.onActionPressed,
        style: style,
        child: label,
      );
    }
    return ElevatedButton.icon(
      key: widget.actionKey,
      onPressed: widget.onActionPressed,
      style: style,
      icon: Icon(widget.actionIcon),
      label: label,
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    final iconColor = isDarkMode
        ? Theme.of(context).colorScheme.primary.withOpacity(0.7)
        : Theme.of(context).colorScheme.primary.withOpacity(0.5);

    // Get a random quote if showQuote is true and no specific quote provided
    final quoteToShow = widget.showQuote && !widget.compactMode
        ? (widget.quote ?? QuoteManager.instance.getRandomQuote())
        : null;

    return LayoutBuilder(
      builder: (context, constraints) {
        // Adjust layout based on available space
        final isSmallScreen = constraints.maxHeight < 400 || widget.compactMode;

        // Adjust icon size for compact mode
        final effectiveIconSize = widget.compactMode
            ? (widget.iconSize! * 0.7).clamp(16.0, 40.0)
            : widget.iconSize!;

        return Center(
          child: SingleChildScrollView(
            // An embedded empty state must not consume its parent's drags.
            physics: constraints.hasBoundedHeight
                ? const AlwaysScrollableScrollPhysics()
                : const NeverScrollableScrollPhysics(),
            padding: EdgeInsets.all(widget.compactMode ? 8.0 : 24.0),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                // In compact mode, display icon and title in the same row
                if (widget.compactMode)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (widget.artwork != null)
                        _buildArtwork(context, effectiveIconSize)
                      else
                        Icon(
                          widget.icon,
                          size: effectiveIconSize,
                          color: iconColor,
                        ),
                      const SizedBox(width: 8.0),
                      Flexible(
                        child: Text(
                          widget.title,
                          style: TextStyleManager.titleStyle(context).copyWith(
                            fontWeight: FontWeight.bold,
                            fontSize: 16.0,
                          ),
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ],
                  )
                else
                  // Standard layout for normal mode
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // Icon with a subtle background
                      if (widget.artwork != null)
                        _buildArtwork(context, effectiveIconSize * 1.5)
                      else
                        Container(
                          width: effectiveIconSize * 1.5,
                          height: effectiveIconSize * 1.5,
                          decoration: BoxDecoration(
                            color: iconColor.withOpacity(0.1),
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            widget.icon,
                            size: effectiveIconSize,
                            color: iconColor,
                          ),
                        ),

                      SizedBox(height: isSmallScreen ? 16.0 : 24.0),

                      // Title text
                      Text(
                        widget.title,
                        style: TextStyleManager.titleStyle(context).copyWith(
                          fontWeight: FontWeight.bold,
                          fontSize: widget.titleFontSize ??
                              (isSmallScreen ? 18.0 : 22.0),
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ],
                  ),

                const SizedBox(height: 8.0),

                // Message text
                Text(
                  widget.message,
                  style: TextStyleManager.bodyStyle(context).copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                    fontSize: widget.compactMode ? 13.0 : null,
                  ),
                  textAlign: TextAlign.center,
                ),

                // Action button if provided
                if (widget.onActionPressed != null &&
                    widget.actionLabel != null)
                  Padding(
                    padding:
                        EdgeInsets.only(top: widget.compactMode ? 8.0 : 24.0),
                    child: _buildActionButton(),
                  ),

                // Quote section if enabled
                if (quoteToShow != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 32.0),
                    child: Container(
                      padding: const EdgeInsets.all(16.0),
                      decoration: BoxDecoration(
                        color: Theme.of(context).cardColor,
                        borderRadius:
                            BorderRadius.circular(DesignTokens.radius),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withOpacity(0.05),
                            blurRadius: 10,
                            offset: const Offset(0, 2),
                          ),
                        ],
                      ),
                      child: Column(
                        children: [
                          Text(
                            '"${quoteToShow.text}"',
                            textAlign: TextAlign.center,
                            style: TextStyleManager.bodyStyle(context).copyWith(
                              fontStyle: FontStyle.italic,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Align(
                            alignment: Alignment.centerRight,
                            child: Text(
                              "— ${quoteToShow.author}",
                              style: TextStyleManager.captionStyle(context)
                                  .copyWith(
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

