import 'package:flutter/material.dart';
import 'package:goal_x/theme/text_style_manager.dart';
import 'package:goal_x/widgets/profile_header.dart';

class CommonTitleBar extends StatelessWidget implements PreferredSizeWidget {
  final String title;
  final List<Widget>? actions;
  final Widget? leading;
  final bool centerTitle;
  final double elevation;
  final Color? backgroundColor;
  final bool showProfileAction;

  const CommonTitleBar({
    super.key,
    required this.title,
    this.actions,
    this.leading,
    this.centerTitle = true,
    this.elevation = 0,
    this.backgroundColor,
    this.showProfileAction = true,
  });

  @override
  Widget build(BuildContext context) {
    List<Widget> appBarActions = [];

    // Add profile action if enabled
    if (showProfileAction) {
      appBarActions.add(
        Padding(
          padding: const EdgeInsets.only(right: 8.0),
          child: IconButton(
            icon: Icon(
              Icons.account_circle_outlined,
              color: Theme.of(context).colorScheme.onSurface,
            ),
            onPressed: () => showProfileSheet(context),
            tooltip: 'Profile',
          ),
        ),
      );
    }

    // Add custom actions
    if (actions != null) {
      appBarActions.addAll(actions!);
    }

    return AppBar(
      title: Text(
        title,
        style: TextStyleManager.headerStyle(context),
      ),
      centerTitle: centerTitle,
      elevation: elevation,
      backgroundColor:
          backgroundColor ?? Theme.of(context).appBarTheme.backgroundColor,
      foregroundColor: Theme.of(context).appBarTheme.foregroundColor,
      leading: leading,
      actions: appBarActions.isNotEmpty ? appBarActions : null,
    );
  }

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);
}
