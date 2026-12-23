import 'package:flutter/material.dart';
import 'package:goal_x/theme/interaction_state_colors.dart';
import 'package:get/get.dart';
import 'package:goal_x/screens/settings_screen.dart';
import 'package:goal_x/services/funnel_telemetry_service.dart';
import 'package:goal_x/theme/app_icons.dart';
import '../controllers/user_profile_controller.dart';
import 'account_privacy_dialogs.dart';
import 'profile_avatar.dart';
import '../firebase/firebase_controller.dart';
import '../theme/design_tokens.dart';
import '../theme/text_style_manager.dart';
import '../utils/common_utils.dart';
import '../widgets/auth/email_password_form.dart';

Future<T?> showProfileSheet<T>(BuildContext context) {
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (context) => const ProfileHeader(isExpanded: true),
  );
}

/// Profile header widget that shows user info and auth options
class ProfileHeader extends StatelessWidget {
  final bool isExpanded;
  final VoidCallback? onTap;

  const ProfileHeader({
    super.key,
    this.isExpanded = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final interactionColors = InteractionStateColors.of(context);
    return GetX<UserProfileController>(
      init: UserProfileController(),
      builder: (controller) {
        return Container(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.75,
          ),
          child: SingleChildScrollView(
            child: Container(
              padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surface,
                borderRadius:
                    const BorderRadius.vertical(top: Radius.circular(24)),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Drag handle
                  Container(
                    width: 40,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 20),
                    decoration: BoxDecoration(
                      color: Theme.of(context)
                          .colorScheme
                          .onSurface
                          .withOpacity(0.3),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),

                  // Profile Header Section
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: interactionColors.informationBackground,
                      borderRadius: BorderRadius.circular(DesignTokens.radius),
                      border: Border.all(
                        color: interactionColors.informationBorder,
                        width: DesignTokens.borderWidthMedium,
                      ),
                    ),
                    child: Row(
                      children: [
                        // Enhanced Avatar
                        Container(
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: Theme.of(context)
                                  .colorScheme
                                  .primary
                                  .withOpacity(0.2),
                              width: 2,
                            ),
                          ),
                          child: ProfileAvatar(photoUrl: controller.userPhotoUrl,
                              initials: controller.userInitials),
                        ),
                        const SizedBox(width: 16),

                        // User Info
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                controller.userDisplayName,
                                style: TextStyleManager.headerStyle(context)
                                    .copyWith(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 4),
                              if (controller.userEmail != null) ...[
                                Text(
                                  controller.userEmail!,
                                  style: TextStyleManager.bodyStyle(context)
                                      .copyWith(
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurface
                                        .withOpacity(0.7),
                                    fontSize: 14,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                                const SizedBox(height: 6),
                              ] else
                                const SizedBox(height: 6),

                              if (controller.canChangeProfilePhoto)
                                TextButton.icon(
                                  onPressed: controller.isLoading.value || controller.isUpdatingPhoto.value
                                      ? null : controller.changeProfilePhoto,
                                  icon: const Icon(Icons.photo_camera_outlined, size: 18),
                                  label: Text(controller.isUpdatingPhoto.value
                                      ? 'Saving photo…' : 'Change photo'),
                                ),

                              // Status Badge
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 10, vertical: 4),
                                decoration: BoxDecoration(
                                  color: controller.isAnonymous
                                      ? Theme.of(context)
                                          .colorScheme
                                          .secondary
                                          .withOpacity(0.15)
                                      : Theme.of(context)
                                          .colorScheme
                                          .primary
                                          .withOpacity(0.15),
                                  borderRadius: BorderRadius.circular(
                                      DesignTokens.radius),
                                  border: Border.all(
                                    color: controller.isAnonymous
                                        ? Theme.of(context)
                                            .colorScheme
                                            .secondary
                                            .withOpacity(0.3)
                                        : Theme.of(context)
                                            .colorScheme
                                            .primary
                                            .withOpacity(0.3),
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      controller.isAnonymous
                                          ? Icons.person_outline_rounded
                                          : Icons.verified_user_rounded,
                                      size: 16,
                                      color: controller.isAnonymous
                                          ? Theme.of(context)
                                              .colorScheme
                                              .secondary
                                          : Theme.of(context)
                                              .colorScheme
                                              .primary,
                                    ),
                                    const SizedBox(width: 4),
                                    Text(
                                      controller.isAnonymous
                                          ? 'Guest Account'
                                          : 'Signed In',
                                      style: TextStyleManager.bodyStyle(context)
                                          .copyWith(
                                        color: controller.isAnonymous
                                            ? Theme.of(context)
                                                .colorScheme
                                                .secondary
                                            : Theme.of(context)
                                                .colorScheme
                                                .primary,
                                        fontSize: 14,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 16),

                  _buildEnhancedActionButton(
                    context,
                    key: const ValueKey('profile-open-settings'),
                    icon: GoalXIcons.settings,
                    title: 'Settings',
                    subtitle: 'Theme, currency, backups, AI & privacy',
                    onTap: () {
                      FunnelTelemetryService.instance.track(
                        FunnelEvent.settingsOpenedFromProfile,
                      );
                      Navigator.pop(context);
                      Get.to(() => const SettingsScreen(showAppBar: true));
                    },
                  ),

                  const SizedBox(height: 20),

                  // Action Section
                  if (controller.isAnonymous) ...[
                    // Sign In Section for Anonymous Users
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        'Sign In to Sync Your Data',
                        style: TextStyleManager.subtitleStyle(context).copyWith(
                          fontWeight: FontWeight.w600,
                          fontSize: 16,
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Keep your goals and progress safe across all devices',
                      style: TextStyleManager.bodyStyle(context).copyWith(
                        color: Theme.of(context)
                            .colorScheme
                            .onSurface
                            .withOpacity(0.7),
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(height: 20),

                    // Google Sign In Button
                    _buildEnhancedAuthButton(
                      context,
                      icon: Icons.g_mobiledata_rounded,
                      iconColor: const Color(0xFF4285F4),
                      title: 'Continue with Google',
                      subtitle: 'Sync across all your devices',
                      onTap: () {
                        Navigator.pop(context);
                        controller.linkWithProvider('google');
                      },
                      isLoading: controller.isLoading.value,
                      isPrimary: true,
                    ),

                    const SizedBox(height: 12),

                    // Apple Sign In on supported native platforms and web.
                    if (FirebaseController.supportsAppleSignIn)
                      _buildEnhancedAuthButton(
                        context,
                        icon: Icons.apple_rounded,
                        iconColor: Colors.white,
                        title: 'Continue with Apple',
                        subtitle: 'Secure sign in with Apple ID',
                        onTap: () {
                          Navigator.pop(context);
                          controller.linkWithProvider('apple');
                        },
                        isLoading: controller.isLoading.value,
                        backgroundColor:
                            Theme.of(context).colorScheme.onSurface,
                        textColor: Theme.of(context).colorScheme.surface,
                      ),

                    const SizedBox(height: 12),

                    // Email Sign In Button
                    _buildEnhancedAuthButton(
                      context,
                      icon: Icons.email_outlined,
                      iconColor: Theme.of(context).colorScheme.primary,
                      title: 'Continue with Email',
                      subtitle: 'Sign in with email and password',
                      onTap: () {
                        Navigator.pop(context);
                        _showEmailAuthBottomSheet();
                      },
                      isLoading: false,
                    ),
                  ] else ...[
                    // Account Management for Signed In Users
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        'Account Management',
                        style: TextStyleManager.subtitleStyle(context).copyWith(
                          fontWeight: FontWeight.w600,
                          fontSize: 16,
                        ),
                      ),
                    ),
                    const SizedBox(height: 20),

                    // Sync Data Button
                    _buildEnhancedActionButton(
                      context,
                      icon: Icons.sync_rounded,
                      title: 'Sync Data',
                      subtitle: 'Backup to cloud storage',
                      onTap: () {
                        Navigator.pop(context);
                        controller.syncAllDataWithFirebase();
                      },
                      isLoading: controller.isSyncing.value,
                      isPrimary: true,
                    ),

                    const SizedBox(height: 12),

                    // Sign Out Button
                    _buildEnhancedActionButton(
                      context,
                      icon: Icons.logout_rounded,
                      title: 'Sign Out',
                      subtitle: 'Continue as guest user',
                      onTap: () {
                        Navigator.pop(context);
                        _showSignOutConfirmation(context, controller);
                      },
                      iconColor: Theme.of(context).colorScheme.error,
                      isDestructive: true,
                    ),
                  ],

                  const SizedBox(height: 24),

                  if (Get.isRegistered<FirebaseController>() &&
                      FirebaseController.to.firebaseUser.value != null) ...[
                    _buildEnhancedActionButton(
                      context,
                      icon: Icons.delete_forever_outlined,
                      title: 'Delete GoalX account',
                      subtitle: 'Delete your account and associated data',
                      isDestructive: true,
                      isLoading: controller.isSyncing.value,
                      onTap: () async {
                        final confirmed = await showDialog<bool>(
                          context: context,
                          builder: (_) => const DeleteGoalXAccountDialog(),
                        );
                        if (confirmed == true && context.mounted) {
                          Navigator.pop(context);
                          await controller.deleteAccount();
                        }
                      },
                    ),
                    const SizedBox(height: 12),
                  ],

                  // Close Button
                  SizedBox(
                    width: double.infinity,
                    child: TextButton(
                      onPressed: () => Navigator.pop(context),
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(
                          borderRadius:
                              BorderRadius.circular(DesignTokens.radius),
                        ),
                      ),
                      child: Text(
                        'Close',
                        style: TextStyleManager.buttonStyle(context).copyWith(
                          fontSize: 15,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildEnhancedAuthButton(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
    Color? iconColor,
    Color? backgroundColor,
    Color? textColor,
    bool isLoading = false,
    bool isPrimary = false,
  }) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: isLoading ? null : onTap,
        borderRadius: BorderRadius.circular(DesignTokens.radius),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: backgroundColor ??
                (isPrimary
                    ? Theme.of(context).colorScheme.primary.withOpacity(0.1)
                    : Theme.of(context).colorScheme.surface),
            borderRadius: BorderRadius.circular(DesignTokens.radius),
            border: Border.all(
              color: backgroundColor != null
                  ? Colors.transparent
                  : (isPrimary
                      ? Theme.of(context).colorScheme.primary.withOpacity(0.3)
                      : Theme.of(context).colorScheme.outline.withOpacity(0.2)),
              width: 1.5,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withOpacity(0.05),
                blurRadius: 8,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: backgroundColor != null
                      ? Colors.white.withOpacity(0.2)
                      : Theme.of(context).colorScheme.primary.withOpacity(0.1),
                  borderRadius: BorderRadius.circular(DesignTokens.radius),
                ),
                child: isLoading
                    ? Center(
                        child: SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            valueColor: AlwaysStoppedAnimation<Color>(
                              backgroundColor != null
                                  ? Colors.white.withOpacity(
                                      0.9) // High contrast for colored backgrounds
                                  : (textColor ??
                                      Theme.of(context).colorScheme.primary),
                            ),
                          ),
                        ),
                      )
                    : Icon(
                        icon,
                        size: 20,
                        color: iconColor ??
                            (textColor ??
                                Theme.of(context).colorScheme.primary),
                      ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyleManager.titleStyle(context).copyWith(
                        color: textColor ??
                            Theme.of(context).colorScheme.onSurface,
                        fontWeight: FontWeight.w600,
                        fontSize: 15,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: TextStyleManager.bodyStyle(context).copyWith(
                        color: (textColor ??
                                Theme.of(context).colorScheme.onSurface)
                            .withOpacity(0.7),
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.arrow_forward_ios_rounded,
                size: 14,
                color: (textColor ?? Theme.of(context).colorScheme.onSurface)
                    .withOpacity(0.5),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildEnhancedActionButton(
    BuildContext context, {
    Key? key,
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
    Color? iconColor,
    bool isLoading = false,
    bool isPrimary = false,
    bool isDestructive = false,
  }) {
    final effectiveIconColor = iconColor ??
        (isDestructive
            ? Theme.of(context).colorScheme.error
            : Theme.of(context).colorScheme.primary);

    return Material(
      key: key,
      color: Colors.transparent,
      child: InkWell(
        onTap: isLoading ? null : onTap,
        borderRadius: BorderRadius.circular(DesignTokens.radius),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: isPrimary
                ? Theme.of(context).colorScheme.primary.withOpacity(0.1)
                : (isDestructive
                    ? Theme.of(context).colorScheme.error.withOpacity(0.05)
                    : Theme.of(context).colorScheme.surface),
            borderRadius: BorderRadius.circular(DesignTokens.radius),
            border: Border.all(
              color: isPrimary
                  ? Theme.of(context).colorScheme.primary.withOpacity(0.3)
                  : (isDestructive
                      ? Theme.of(context).colorScheme.error.withOpacity(0.2)
                      : Theme.of(context).colorScheme.outline.withOpacity(0.2)),
              width: 1.5,
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: effectiveIconColor.withOpacity(0.1),
                  borderRadius: BorderRadius.circular(DesignTokens.radius),
                ),
                child: isLoading
                    ? Center(
                        child: SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            valueColor: AlwaysStoppedAnimation<Color>(
                              // Ensure high contrast for loading indicators
                              Theme.of(context).brightness == Brightness.dark
                                  ? Colors.white.withOpacity(0.9)
                                  : (isDestructive
                                      ? Colors.red[700]!
                                      : Colors.blue[700]!),
                            ),
                          ),
                        ),
                      )
                    : Icon(
                        icon,
                        size: 20,
                        color: effectiveIconColor,
                      ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyleManager.titleStyle(context).copyWith(
                        fontWeight: FontWeight.w600,
                        fontSize: 15,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: TextStyleManager.bodyStyle(context).copyWith(
                        color: Theme.of(context)
                            .colorScheme
                            .onSurface
                            .withOpacity(0.7),
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showSignOutConfirmation(
      BuildContext context, UserProfileController controller) {
    CommonUtils.showCommonFunDialog(
      'Sign Out',
      'Signing out clears active records from the app. Recovery copies may remain on this device. You can restore synced records by signing in again.',
      textOk: 'Sign Out',
      textCancel: 'Cancel',
      onConfirm: () => controller.signOut(),
      onCancel: () {},
    );
  }

  /// Shows the email/password authentication bottom sheet
  void _showEmailAuthBottomSheet() {
    final theme = Get.theme;

    Get.bottomSheet(
      Container(
        decoration: BoxDecoration(
          color: theme.colorScheme.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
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
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.25),
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
                const SizedBox(height: 20),

                // Title
                Text(
                  'Continue with email',
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Sign in or create an account to sync your progress',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.7),
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 24),

                // Email Password Form
                EmailPasswordForm(
                  onSuccess: () {
                    Get.back(); // Close the bottom sheet
                    CommonUtils.showCommonToast(
                      'Welcome!',
                      'You are now signed in.',
                      duration: const Duration(seconds: 3),
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
    );
  }
}
