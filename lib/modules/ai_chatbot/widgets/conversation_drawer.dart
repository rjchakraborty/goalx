import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:goal_x/controllers/user_profile_controller.dart';
import 'package:goal_x/firebase/firebase_controller.dart';
import 'package:goal_x/models/user_profile.dart';
import 'package:goal_x/modules/ai_chatbot/controllers/conversation_list_controller.dart';
import 'package:goal_x/modules/ai_chatbot/models/conversation.dart';
import 'package:goal_x/modules/ai_chatbot/services/conversation_firebase_service.dart';
import 'package:goal_x/theme/design_tokens.dart';
import 'package:goal_x/theme/interaction_state_colors.dart';
import 'package:goal_x/theme/text_style_manager.dart';
import 'package:goal_x/utils/common_utils.dart';
import 'package:goal_x/widgets/premium/premium_auth_gate_sheet.dart';
import 'package:goal_x/widgets/profile_avatar.dart';
import 'package:goal_x/widgets/goalx_avatar_art.dart';

/// Navigation drawer for conversation list, similar to ChatGPT's sidebar.
class ConversationDrawer extends StatelessWidget {
  const ConversationDrawer({
    super.key,
    required this.onConversationSelected,
    required this.onNewChat,
  });

  /// Callback when a conversation is selected
  final void Function(String conversationId) onConversationSelected;

  /// Callback when new chat is requested
  final VoidCallback onNewChat;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Drawer(
      backgroundColor: theme.scaffoldBackgroundColor,
      child: SafeArea(
        child: Column(
          children: [
            // Header with New Chat button
            _buildHeader(context, theme),
            const Divider(height: 1),

            // Conversation list or sign-in prompt (reactive to auth state)
            Expanded(
              child: Obx(() {
                final isLoggedIn =
                    FirebaseController.to.firebaseUser.value != null &&
                        !FirebaseController.to.isAnonymous;
                return isLoggedIn
                    ? _buildConversationList(context, theme)
                    : _buildSignInPrompt(context, theme);
              }),
            ),

            // Footer with user info
            const Divider(height: 1),
            _buildFooter(context, theme),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(BuildContext context, ThemeData theme) {
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          Expanded(
            child: Obx(() {
              final controller = Get.find<ConversationListController>();
              return FilledButton.icon(
                onPressed: controller.isCreating.value
                    ? null
                    : () {
                        onNewChat();
                        Navigator.of(context).pop();
                      },
                icon: controller.isCreating.value
                    ? SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: theme.colorScheme.onPrimary,
                        ),
                      )
                    : const Icon(Icons.add_rounded, size: 20),
                label: const Text('New Chat'),
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(DesignTokens.radius),
                  ),
                ),
              );
            }),
          ),
        ],
      ),
    );
  }

  Widget _buildConversationList(BuildContext context, ThemeData theme) {
    final controller = Get.find<ConversationListController>();
    return Obx(() {
      if (controller.isLoading.value && controller.conversations.isEmpty) {
        return const Center(
          child: CircularProgressIndicator(),
        );
      }

      if (controller.conversations.isEmpty) {
        if (controller.loadError.value != null) {
          return Center(
              child: TextButton.icon(
            onPressed: controller.retryConversations,
            icon: const Icon(Icons.refresh_rounded),
            label: Text(controller.loadError.value!),
          ));
        }
        return Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const GoalXAvatarArt(
                mood: GoalXAvatarMood.inviting,
                size: Size(96, 80),
              ),
              const SizedBox(height: 16),
              Text(
                'No conversations yet',
                style: TextStyleManager.bodyStyle(context).copyWith(
                  color: theme.colorScheme.onSurface,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Start a new chat to begin',
                style: TextStyleManager.bodyStyle(context).copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                  fontSize: 12,
                ),
              ),
            ],
          ),
        );
      }

      final grouped = controller.groupedConversations;

      return ListView.builder(
        padding: const EdgeInsets.symmetric(vertical: 8),
        itemCount: grouped.length +
            ((controller.hasMoreConversations.value ||
                    controller.loadError.value != null)
                ? 1
                : 0),
        itemBuilder: (context, groupIndex) {
          if (groupIndex == grouped.length) {
            return Padding(
              padding: const EdgeInsets.all(16),
              child: TextButton.icon(
                onPressed: controller.isLoadingMore.value
                    ? null
                    : controller.loadError.value != null
                        ? controller.retryConversations
                        : controller.loadOlderConversations,
                icon: controller.isLoadingMore.value
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.history_rounded),
                label: Text(controller.loadError.value ??
                    (controller.isLoadingMore.value
                        ? 'Loading chats…'
                        : 'Load older chats')),
              ),
            );
          }
          final group = grouped.keys.elementAt(groupIndex);
          final convs = grouped[group]!;

          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Group header
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                child: Text(
                  group.displayName,
                  style: TextStyleManager.bodyStyle(context).copyWith(
                    color: theme.colorScheme.onSurface.withOpacity(0.5),
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              // Conversations in this group
              ...convs.map((conv) => ConversationHistoryTile(
                    conversation: conv,
                    isSelected:
                        conv.id == controller.currentConversationId.value,
                    onTap: () {
                      onConversationSelected(conv.id);
                      Navigator.of(context).pop();
                    },
                    onRename: () => controller.showRenameDialog(context, conv),
                    onDelete: () => controller.showDeleteDialog(context, conv),
                    onPin: () => controller.togglePinConversation(conv.id),
                  )),
            ],
          );
        },
      );
    });
  }

  Widget _buildSignInPrompt(BuildContext context, ThemeData theme) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.lock_outline_rounded,
              size: 48,
              color: theme.colorScheme.primary.withOpacity(0.5),
            ),
            const SizedBox(height: 16),
            Text(
              'Sign in to save chats',
              style: TextStyleManager.titleStyle(context),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              'Your conversations will be saved and synced across devices.',
              style: TextStyleManager.bodyStyle(context).copyWith(
                color: theme.colorScheme.onSurface.withOpacity(0.6),
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: () {
                Navigator.of(context).pop();
                Get.bottomSheet(
                  const PremiumAuthGateSheet(
                    title: 'Sign in to save chats',
                    subtitle:
                        'Your chat history will be saved and accessible from any device.',
                  ),
                  isScrollControlled: true,
                  backgroundColor: theme.colorScheme.surface,
                  shape: const RoundedRectangleBorder(
                    borderRadius:
                        BorderRadius.vertical(top: Radius.circular(24)),
                  ),
                );
              },
              icon: const Icon(Icons.login_rounded),
              label: const Text('Sign In'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFooter(BuildContext context, ThemeData theme) {
    return Obx(() {
      final user = FirebaseController.to.firebaseUser.value;
      final isLoggedIn = user != null && !user.isAnonymous;
      final storedProfile = Get.isRegistered<UserProfileController>()
          ? Get.find<UserProfileController>().currentUserProfile.value : null;
      final profile = isLoggedIn
          ? storedProfile?.firebaseUid == user.uid
              ? storedProfile : UserProfile.fromFirebaseUser(user)
          : null;

      return Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            // User avatar
            ProfileAvatar(radius: 18, initials: profile?.initials ?? 'G',
                photoUrl: isLoggedIn ? profile?.photoUrl ?? user.photoURL : null),
            const SizedBox(width: 12),
            // User name/email
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    profile?.displayName ?? 'Guest',
                    style: TextStyleManager.bodyStyle(context).copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (isLoggedIn && user.email != null)
                    Text(
                      user.email!,
                      style: TextStyleManager.bodyStyle(context).copyWith(
                        fontSize: 11,
                        color: theme.colorScheme.onSurface.withOpacity(0.5),
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                ],
              ),
            ),
            // Settings/menu button
            IconButton(
              icon: Icon(
                Icons.more_horiz_rounded,
                color: theme.colorScheme.onSurface.withOpacity(0.5),
              ),
              onPressed: () => _showSettingsMenu(context, theme),
              tooltip: 'Settings',
            ),
          ],
        ),
      );
    });
  }

  void _showSettingsMenu(BuildContext context, ThemeData theme) {
    showModalBottomSheet(
      context: context,
      backgroundColor: theme.colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (context) {
        final isLoggedIn = FirebaseController.to.firebaseUser.value != null &&
            !FirebaseController.to.isAnonymous;

        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 8),
              Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: theme.colorScheme.onSurface.withOpacity(0.2),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(height: 16),
              if (isLoggedIn) ...[
                ListTile(
                  leading: const Icon(Icons.delete_sweep_outlined),
                  title: const Text('Clear all chats'),
                  onTap: () {
                    Navigator.pop(context);
                    _showClearAllDialog(context);
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.logout_rounded),
                  title: const Text('Sign out'),
                  onTap: () {
                    Navigator.pop(context);
                    Navigator.pop(context); // Close drawer
                    CommonUtils.showCommonFunDialog(
                      'Sign Out',
                      'Signing out clears active records from the app. Recovery copies may remain on this device. You can restore synced records by signing in again.',
                      textOk: 'Sign Out',
                      textCancel: 'Cancel',
                      onConfirm: () => UserProfileController.to.signOut(),
                      onCancel: () {},
                    );
                  },
                ),
              ] else ...[
                ListTile(
                  leading: const Icon(Icons.login_rounded),
                  title: const Text('Sign in'),
                  onTap: () {
                    Navigator.pop(context);
                    Navigator.pop(context); // Close drawer
                    Get.bottomSheet(
                      const PremiumAuthGateSheet(
                        title: 'Sign in',
                        subtitle: 'Sign in to save your chat history.',
                      ),
                      isScrollControlled: true,
                      backgroundColor: theme.colorScheme.surface,
                      shape: const RoundedRectangleBorder(
                        borderRadius:
                            BorderRadius.vertical(top: Radius.circular(24)),
                      ),
                    );
                  },
                ),
              ],
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
  }

  void _showClearAllDialog(BuildContext context) {
    Get.dialog(
      AlertDialog(
        title: const Text('Clear All Chats'),
        content: const Text(
          'This will permanently delete all your conversations. This action cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Get.back(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () async {
              Get.back();
              final userId = FirebaseController.to.firebaseUser.value?.uid;
              if (userId != null) {
                await ConversationFirebaseService.instance
                    .deleteAllConversations(userId);
              }
            },
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            child: const Text('Delete All'),
          ),
        ],
      ),
    );
  }
}

/// Individual conversation tile in the list
class ConversationHistoryTile extends StatelessWidget {
  const ConversationHistoryTile({
    super.key,
    required this.conversation,
    required this.isSelected,
    required this.onTap,
    required this.onRename,
    required this.onDelete,
    required this.onPin,
  });

  final Conversation conversation;
  final bool isSelected;
  final VoidCallback onTap;
  final VoidCallback onRename;
  final VoidCallback onDelete;
  final VoidCallback onPin;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final interactionColors = InteractionStateColors.of(context);
    final preview = conversation.historyPreview;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      child: Material(
        color: isSelected
            ? interactionColors.selectedBackground
            : Colors.transparent,
        borderRadius: BorderRadius.circular(DesignTokens.radius),
        child: InkWell(
          onTap: onTap,
          onLongPress: () => _showContextMenu(context, theme),
          borderRadius: BorderRadius.circular(DesignTokens.radius),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                // Chat icon
                Icon(
                  conversation.isPinned
                      ? Icons.push_pin_rounded
                      : Icons.chat_bubble_outline_rounded,
                  size: 18,
                  color: isSelected
                      ? interactionColors.selectedForeground
                      : interactionColors.unselectedSecondaryForeground,
                ),
                const SizedBox(width: 12),
                // Title and preview
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        conversation.title,
                        style: TextStyleManager.bodyStyle(context).copyWith(
                          fontWeight:
                              isSelected ? FontWeight.w600 : FontWeight.normal,
                          color: isSelected
                              ? interactionColors.selectedForeground
                              : interactionColors.unselectedForeground,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (preview != null) ...[
                        const SizedBox(height: 2),
                        Text(
                          preview,
                          style: TextStyleManager.bodyStyle(context).copyWith(
                            fontSize: DesignTokens.fontSizeBody,
                            fontWeight: FontWeight.w500,
                            color: isSelected
                                ? interactionColors.selectedSecondaryForeground
                                : interactionColors
                                    .unselectedSecondaryForeground,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ],
                  ),
                ),
                // More options
                IconButton(
                  icon: Icon(
                    Icons.more_vert_rounded,
                    size: 18,
                    color: isSelected
                        ? interactionColors.selectedSecondaryForeground
                        : interactionColors.unselectedSecondaryForeground,
                  ),
                  onPressed: () => _showContextMenu(context, theme),
                  tooltip: 'Conversation options',
                  constraints: const BoxConstraints(
                    minWidth: DesignTokens.minTouchTarget,
                    minHeight: DesignTokens.minTouchTarget,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _showContextMenu(BuildContext context, ThemeData theme) {
    showModalBottomSheet(
      context: context,
      backgroundColor: theme.colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (context) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 8),
              Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: theme.colorScheme.onSurface.withOpacity(0.2),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(height: 8),
              // Title
              Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: Text(
                  conversation.title,
                  style: TextStyleManager.titleStyle(context),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const Divider(),
              ListTile(
                leading: Icon(
                  conversation.isPinned
                      ? Icons.push_pin_outlined
                      : Icons.push_pin_rounded,
                ),
                title: Text(conversation.isPinned ? 'Unpin' : 'Pin'),
                onTap: () {
                  Navigator.pop(context);
                  onPin();
                },
              ),
              ListTile(
                leading: const Icon(Icons.edit_outlined),
                title: const Text('Rename'),
                onTap: () {
                  Navigator.pop(context);
                  onRename();
                },
              ),
              ListTile(
                leading:
                    const Icon(Icons.delete_outline_rounded, color: Colors.red),
                title:
                    const Text('Delete', style: TextStyle(color: Colors.red)),
                onTap: () {
                  Navigator.pop(context);
                  onDelete();
                },
              ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
  }
}
