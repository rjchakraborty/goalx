import 'package:flutter/material.dart';
import 'package:goal_x/utils/common_utils.dart';
import 'package:get/get.dart';

import 'package:goal_x/firebase/firebase_controller.dart';
import 'package:goal_x/theme/design_tokens.dart';
import 'package:goal_x/theme/text_style_manager.dart';
import 'package:goal_x/widgets/auth/email_password_form.dart';
import 'package:goal_x/widgets/premium/premium_widgets.dart';
import 'package:goal_x/widgets/saathi_mark.dart';

/// Premium login bottom sheet used to gate paid features.
///
/// Requirement: users cannot use paid AI (Gemini) features on anonymous login.
class PremiumAuthGateSheet extends StatelessWidget {
  const PremiumAuthGateSheet({
    super.key,
    required this.title,
    required this.subtitle,
  });

  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: theme.colorScheme.onSurface.withOpacity(0.25),
                borderRadius: BorderRadius.circular(999),
              ),
            ),
            const SizedBox(height: 16),
            PremiumCard(
              child: Row(
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: theme.colorScheme.primary.withOpacity(0.12),
                      borderRadius: BorderRadius.circular(DesignTokens.radius),
                    ),
                    child: Center(
                      child: SaathiMark(
                        size: 26,
                        color: theme.colorScheme.primary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(title,
                            style: TextStyleManager.subtitleStyle(context)
                                .copyWith(fontWeight: FontWeight.w700)),
                        const SizedBox(height: 2),
                        Text(
                          subtitle,
                          style: TextStyleManager.bodyStyle(context).copyWith(
                            fontSize: 13,
                            color: theme.colorScheme.onSurface.withOpacity(0.7),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            PremiumCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Why sign in?',
                      style: TextStyleManager.bodyStyle(context)
                          .copyWith(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 8),
                  _Bullet(text: 'Sync goals, accounts, and chat transcripts across devices'),
                  _Bullet(text: 'Access your GoalX records across mobile and web'),
                  _Bullet(text: 'Keep local backups and cloud sync seamlessly aligned'),
                ],
              ),
            ),
            const SizedBox(height: 16),
            Obx(
              () => PremiumButton(
                label: 'Continue with Google',
                icon: Icons.g_mobiledata_rounded,
                onPressed: FirebaseController.to.isAuthOperationInProgress.value
                    ? null
                    : () async {
                        try {
                          final result =
                              await FirebaseController.to.signInWithGoogle();
                          if (context.mounted && result != null) {
                            Navigator.of(context).pop();
                            CommonUtils.showCommonToast(
                              'Welcome!',
                              'You’re signed in. Your progress syncs across devices.',
                              duration: const Duration(seconds: 3),
                            );
                          }
                        } catch (e) {
                          if (!context.mounted) return;
                          CommonUtils.showCommonToast(
                            'Sign In Failed',
                            e.toString().replaceFirst('Exception: ', ''),
                          );
                        }
                      },
                isLoading: FirebaseController.to.isGoogleSignInLoading.value,
                fullWidth: true,
                side: BorderSide(color: theme.colorScheme.outline, width: 1),
              ),
            ),
            if (FirebaseController.supportsAppleSignIn) ...[
              const SizedBox(height: 12),
              Obx(
                () => PremiumButton(
                  label: 'Continue with Apple',
                  icon: Icons.apple_rounded,
                  onPressed: FirebaseController
                          .to.isAuthOperationInProgress.value
                      ? null
                      : () async {
                          try {
                            final result =
                                await FirebaseController.to.signInWithApple();
                            if (context.mounted && result != null) {
                              Navigator.of(context).pop();
                              CommonUtils.showCommonToast(
                                'Welcome!',
                                'You’re signed in. Your progress syncs across devices.',
                                duration: const Duration(seconds: 3),
                              );
                            }
                          } catch (e) {
                            if (!context.mounted) return;
                            CommonUtils.showCommonToast(
                              'Sign In Failed',
                              e.toString().replaceFirst('Exception: ', ''),
                            );
                          }
                        },
                  isLoading: FirebaseController.to.isAppleSignInLoading.value,
                  backgroundColor: theme.colorScheme.onSurface,
                  foregroundColor: theme.colorScheme.surface,
                  fullWidth: true,
                ),
              ),
            ],
            const SizedBox(height: 12),
            Obx(() => PremiumButton.outlined(
                  label: 'Continue with Email',
                  icon: Icons.email_outlined,
                  onPressed:
                      FirebaseController.to.isAuthOperationInProgress.value
                          ? null
                          : () async {
                              final route = ModalRoute.of(context);
                              Navigator.of(context).pop();
                              if (route != null) await route.completed;
                              _showEmailAuthBottomSheet();
                            },
                  fullWidth: true,
                )),
            const SizedBox(height: 12),
            Obx(() => PremiumButton.outlined(
                  label: 'Not now',
                  onPressed:
                      FirebaseController.to.isAuthOperationInProgress.value
                          ? null
                          : () => Navigator.of(context).pop(),
                  fullWidth: true,
                )),
          ],
        ),
      ),
    );
  }

  /// Shows the email/password authentication bottom sheet
  static void _showEmailAuthBottomSheet() {
    final theme = Get.theme;

    Get.bottomSheet(
      Builder(
          builder: (sheetContext) => Container(
                decoration: BoxDecoration(
                  color: theme.colorScheme.surface,
                  borderRadius:
                      const BorderRadius.vertical(top: Radius.circular(24)),
                ),
                child: SafeArea(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        // Handle bar
                        Container(
                          width: 40,
                          height: 4,
                          decoration: BoxDecoration(
                            color:
                                theme.colorScheme.onSurface.withOpacity(0.25),
                            borderRadius: BorderRadius.circular(999),
                          ),
                        ),
                        const SizedBox(height: 20),

                        // Title
                        Text(
                          'Sign in with Email',
                          style: theme.textTheme.headlineSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'Enter your email and password to unlock AI features',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: theme.colorScheme.onSurface.withOpacity(0.7),
                          ),
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 24),

                        // Email/Password Form
                        EmailPasswordForm(
                          onSuccess: () {
                            if (!sheetContext.mounted) return;
                            Navigator.of(sheetContext).pop();
                            CommonUtils.showCommonToast(
                              'Welcome!',
                              'You’re signed in. Your progress syncs across devices.',
                              duration: const Duration(seconds: 3),
                            );
                          },
                        ),
                      ],
                    ),
                  ),
                ),
              )),
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
    );
  }
}

class _Bullet extends StatelessWidget {
  const _Bullet({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Icon(Icons.circle_rounded,
                size: 6, color: theme.colorScheme.onSurface.withOpacity(0.6)),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyleManager.bodyStyle(context).copyWith(
                fontSize: 13,
                color: theme.colorScheme.onSurface.withOpacity(0.8),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
