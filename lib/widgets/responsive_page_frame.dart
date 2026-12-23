import 'package:flutter/material.dart';

import '../theme/design_tokens.dart';
import '../utils/responsive_utils.dart';

class ResponsivePageFrame extends StatelessWidget {
  const ResponsivePageFrame({
    super.key,
    required this.child,
    this.kind = ResponsiveContentKind.workspace,
    this.padding,
    this.alignment = Alignment.topCenter,
  });

  final Widget child;
  final ResponsiveContentKind kind;
  final EdgeInsetsGeometry? padding;
  final AlignmentGeometry alignment;

  @override
  Widget build(BuildContext context) {
    final effectivePadding = padding ??
        ResponsiveUtils.getResponsivePadding(
          context,
          mobile: const EdgeInsets.all(16),
          tablet: const EdgeInsets.all(24),
          desktop: const EdgeInsets.all(32),
        );

    return Align(
      alignment: alignment,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: ResponsiveUtils.getContentMaxWidth(kind),
        ),
        child: Padding(
          padding: effectivePadding,
          child: child,
        ),
      ),
    );
  }
}

/// Shared title and supporting copy for GoalX form pages.
///
/// Keeping this as one component prevents create/edit flows from drifting in
/// typography, line spacing, or vertical rhythm.
class FormPageIntro extends StatelessWidget {
  const FormPageIntro({
    super.key,
    required this.title,
    required this.description,
  });

  final String title;
  final String description;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          header: true,
          child: Text(
            title,
            style: theme.textTheme.headlineMedium?.copyWith(
              color: theme.colorScheme.onSurface,
              fontWeight: FontWeight.bold,
            ),
          ),
        ),
        const SizedBox(height: DesignTokens.spacingS),
        Text(
          description,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
            height: 1.45,
          ),
        ),
      ],
    );
  }
}

/// Aligns a form-page intro and its controls to one visual axis.
///
/// A surfaced form begins before the content gutter, but both the intro and
/// controls receive the same inset. This preserves the grouped card treatment
/// without making the heading look wider or detached from the form below it.
class ResponsiveFormLayout extends StatelessWidget {
  const ResponsiveFormLayout({
    super.key,
    required this.title,
    required this.description,
    required this.child,
    this.surface = true,
  });

  final String title;
  final String description;
  final Widget child;
  final bool surface;

  @override
  Widget build(BuildContext context) {
    final contentInset = surface
        ? ResponsiveUtils.responsive<double>(
            context,
            mobile: DesignTokens.spacingL,
            tablet: DesignTokens.spacingXl,
            desktop: DesignTokens.spacingXl,
          )
        : 0.0;

    final intro = Padding(
      padding: EdgeInsets.symmetric(horizontal: contentInset),
      child: KeyedSubtree(
        key: const ValueKey('form-page-intro-content'),
        child: FormPageIntro(title: title, description: description),
      ),
    );
    final body = Padding(
      padding: EdgeInsets.all(contentInset),
      child: KeyedSubtree(
        key: const ValueKey('form-page-body-content'),
        child: child,
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        intro,
        const SizedBox(height: DesignTokens.spacingXl),
        if (surface)
          Card(
            margin: EdgeInsets.zero,
            child: body,
          )
        else
          body,
      ],
    );
  }
}

class ResponsiveSplitView extends StatelessWidget {
  const ResponsiveSplitView({
    super.key,
    required this.primary,
    required this.secondary,
    this.minWidth = 900,
    this.primaryFlex = 2,
    this.secondaryFlex = 1,
    this.gap = 24,
    this.crossAxisAlignment = CrossAxisAlignment.start,
  });

  final Widget primary;
  final Widget secondary;
  final double minWidth;
  final int primaryFlex;
  final int secondaryFlex;
  final double gap;
  final CrossAxisAlignment crossAxisAlignment;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final split = ResponsiveUtils.isDesktop(context) &&
            constraints.maxWidth >= minWidth;
        if (!split) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [primary, SizedBox(height: gap), secondary],
          );
        }
        return Row(
          crossAxisAlignment: crossAxisAlignment,
          children: [
            Expanded(flex: primaryFlex, child: primary),
            SizedBox(width: gap),
            Expanded(flex: secondaryFlex, child: secondary),
          ],
        );
      },
    );
  }
}
