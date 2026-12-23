import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:goal_x/modules/ai_chatbot/controllers/ai_chatbot_controller.dart';
import 'package:goal_x/theme/design_tokens.dart';
import 'package:goal_x/modules/ai_chatbot/controllers/conversation_list_controller.dart';
import 'package:goal_x/modules/ai_chatbot/widgets/conversation_drawer.dart';
import 'package:goal_x/models/chat_message.dart';
import 'package:goal_x/theme/text_style_manager.dart';
import 'package:goal_x/services/platform_settings_service.dart';
import 'package:goal_x/modules/ai_chatbot/services/conversation_interaction_policy.dart';
import '../models/clarification_question.dart';
import '../models/chatbot_action.dart';
import '../widgets/clarification_question_card.dart';
import '../widgets/sara_response_dots.dart';
import 'package:goal_x/widgets/saathi_mark.dart';
import 'package:goal_x/widgets/goalx_avatar_art.dart';
import 'package:goal_x/widgets/numeric_keyboard_actions.dart';
import 'package:goal_x/utils/responsive_utils.dart';
import 'package:goal_x/widgets/sara_content_report_sheet.dart';
import 'package:goal_x/services/finance_owner_guard.dart';

class AIChatbotScreen extends StatelessWidget {
  const AIChatbotScreen({
    super.key,
    this.autoFocusInput = false,
    this.initialPrompt,
  });

  final bool autoFocusInput;
  final String? initialPrompt;

  void _navigateBack(BuildContext context) {
    final navigator = Navigator.of(context);
    if (navigator.canPop()) {
      navigator.pop();
      return;
    }

    // A browser can enter /sara directly, leaving no route to pop.
    Get.offAllNamed('/home');
  }

  @override
  Widget build(BuildContext context) {
    // Ensure ConversationListController is registered
    if (!Get.isRegistered<ConversationListController>()) {
      Get.put(ConversationListController());
    }

    final controller = AIChatbotController();
    final routeArg = Get.arguments is String ? Get.arguments as String : null;
    final effectivePrompt = initialPrompt ?? routeArg;
    return GetBuilder<AIChatbotController>(
      init: controller,
      initState: (_) {
        controller.queueInitialPrompt(effectivePrompt);
      },
      builder: (controller) {
        return Scaffold(
          backgroundColor: Theme.of(context).scaffoldBackgroundColor,
          // Add drawer for conversation list
          drawer: ConversationDrawer(
            onConversationSelected: (conversationId) {
              controller.loadConversation(conversationId);
            },
            onNewChat: () {
              controller.startNewConversation();
            },
          ),
          appBar: AppBar(
            titleSpacing: DesignTokens.spacingXs,
            toolbarHeight: SaathiToolbarTitle.toolbarHeightFor(context),
            leading: IconButton(
              icon: const Icon(Icons.arrow_back_rounded),
              onPressed: () => _navigateBack(context),
              tooltip: 'Back to dashboard',
            ),
            title: const SaathiToolbarTitle(),
            actions: [
              Builder(
                builder: (context) => IconButton(
                  icon: const Icon(Icons.forum_outlined),
                  onPressed: () => Scaffold.of(context).openDrawer(),
                  tooltip: 'Conversations',
                ),
              ),
              PopupMenuButton<String>(
                icon: const Icon(Icons.more_vert_rounded),
                tooltip: 'More options',
                onSelected: (value) {
                  switch (value) {
                    case 'new_chat':
                      controller.startNewConversation();
                      break;
                    case 'export':
                      controller.exportPlan();
                      break;
                    case 'clear':
                      controller.clearConversation();
                      break;
                    case 'memory':
                      _showGuideMemory(context, controller);
                      break;
                    case 'close':
                      Get.back();
                      break;
                  }
                },
                itemBuilder: (context) => [
                  const PopupMenuItem(
                    value: 'new_chat',
                    child: Row(
                      children: [
                        Icon(Icons.add_comment_outlined, size: 20),
                        SizedBox(width: 8),
                        Text('New Chat'),
                      ],
                    ),
                  ),
                  /* const PopupMenuItem(
                    value: 'export',
                    child: Row(
                      children: [
                        Icon(Icons.download_rounded, size: 20),
                        SizedBox(width: 8),
                        Text('Export Plan'),
                      ],
                    ),
                  ), */
                  const PopupMenuItem(
                    value: 'memory',
                    child: Row(
                      children: [
                        Icon(Icons.psychology_outlined, size: 20),
                        SizedBox(width: 8),
                        Text('What I remember'),
                      ],
                    ),
                  ),
                  const PopupMenuItem(
                    value: 'clear',
                    child: Row(
                      children: [
                        Icon(Icons.clear_all_rounded, size: 20),
                        SizedBox(width: 8),
                        Text('Clear Chat'),
                      ],
                    ),
                  ),
                  const PopupMenuDivider(),
                  const PopupMenuItem(
                    value: 'close',
                    child: Row(
                      children: [
                        Icon(Icons.close_rounded, size: 20),
                        SizedBox(width: 8),
                        Text('Close'),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
          body: GestureDetector(
            onTap: () => FocusScope.of(context).unfocus(),
            behavior: HitTestBehavior.translucent,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: ResponsiveUtils.maxReadableContentWidth,
                ),
                child: Column(
                  children: [
                    Obx(() {
                      final canRetry = controller.canRetrySavedRequest;
                      final notice = controller.recoveryNotice.value ??
                          (canRetry
                              ? 'Your question is saved. Retry when you’re ready.'
                              : null);
                      if (notice == null) return const SizedBox.shrink();
                      final recovered = controller.recoveredResponseText.value;
                      return MaterialBanner(
                        content: Text(notice),
                        actions: [
                          if (canRetry)
                            TextButton(
                              onPressed: controller.retrySavedRequest,
                              child: const Text('Retry saved request'),
                            ),
                          if (controller.conversationLoadUnavailable.value)
                            TextButton(
                              onPressed:
                                  controller.isHydratingConversation.value
                                      ? null
                                      : controller.retryConversationLoad,
                              child: const Text('Retry'),
                            ),
                          if (recovered != null &&
                              controller.canViewRecoveredResponse)
                            TextButton(
                              onPressed: () async {
                                await showDialog<void>(
                                  context: context,
                                  builder: (dialogContext) => AlertDialog(
                                    title:
                                        const Text('Recovered Sara response'),
                                    content: Obx(() {
                                      final text = controller
                                          .recoveredResponseText.value;
                                      if (!controller
                                              .canViewRecoveredResponse ||
                                          text == null) {
                                        return const Text(
                                            'This response is no longer available for the current account.');
                                      }
                                      return SingleChildScrollView(
                                        child: Column(
                                          mainAxisSize: MainAxisSize.min,
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            SelectableText(text),
                                            if (controller
                                                    .recoveredPlanHtml.value !=
                                                null) ...[
                                              const SizedBox(height: 12),
                                              const Text(
                                                  'The full plan is available in a read-only view.'),
                                            ],
                                            if (controller.recoveredActions
                                                .isNotEmpty) ...[
                                              const SizedBox(height: 16),
                                              const Text(
                                                  'Proposed actions (read-only)'),
                                              const SizedBox(height: 8),
                                              ...controller.recoveredActions
                                                  .map(
                                                (action) => Padding(
                                                  padding:
                                                      const EdgeInsets.only(
                                                          bottom: 12),
                                                  child: SelectableText(
                                                    const JsonEncoder
                                                            .withIndent('  ')
                                                        .convert(
                                                            action.toJson()),
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ],
                                        ),
                                      );
                                    }),
                                    actions: [
                                      if (controller.recoveredPlanHtml.value !=
                                          null)
                                        TextButton(
                                          onPressed: () {
                                            Navigator.pop(dialogContext);
                                            controller.viewRecoveredPlan();
                                          },
                                          child: const Text('View full plan'),
                                        ),
                                      TextButton(
                                        onPressed: () =>
                                            Navigator.pop(dialogContext),
                                        child: const Text('Keep for later'),
                                      ),
                                      TextButton(
                                        onPressed: () async {
                                          await controller
                                              .dismissRecoveredResponse();
                                          if (dialogContext.mounted) {
                                            Navigator.pop(dialogContext);
                                          }
                                        },
                                        child: const Text('Mark reviewed'),
                                      ),
                                    ],
                                  ),
                                );
                              },
                              child: const Text('View response'),
                            ),
                          TextButton(
                            onPressed: controller.recoverPendingRequests,
                            child: const Text('Check status'),
                          ),
                        ],
                      );
                    }),
                    Expanded(child: _buildChatArea(controller, context)),
                    _buildInputArea(controller, context),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  void _showGuideMemory(
    BuildContext context,
    AIChatbotController controller,
  ) {
    final preferences = controller.rememberedGuidePreferences;
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('What Sara remembers',
                  style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 8),
              const Text(
                'Only preferences you explicitly share are kept across chats. '
                'Per-chat amounts and messages are not shown here.',
              ),
              const SizedBox(height: 16),
              if (preferences.isEmpty)
                const Text('No guide preferences saved yet.')
              else
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: preferences.entries
                      .map((entry) => Chip(
                            label: Text(
                              '${_guidePreferenceLabel(entry.key)}: ${entry.value}',
                            ),
                          ))
                      .toList(),
                ),
              if (preferences.isNotEmpty) ...[
                const SizedBox(height: 16),
                TextButton.icon(
                  onPressed: () async {
                    await controller.forgetGuidePreferences();
                    if (sheetContext.mounted) Navigator.pop(sheetContext);
                  },
                  icon: const Icon(Icons.delete_outline_rounded),
                  label: const Text('Forget these preferences'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  String _guidePreferenceLabel(String key) {
    switch (key) {
      case 'preferred_name':
        return 'Name';
      case 'language':
        return 'Language';
      case 'detail_level':
        return 'Detail';
      case 'coaching_style':
        return 'Guidance';
      case 'experience_level':
        return 'Experience';
      case 'primary_focus':
        return 'Focus';
      default:
        return 'Preference';
    }
  }

  Widget _buildChatArea(AIChatbotController controller, BuildContext context) {
    return Obx(() {
      final pending = controller.responseStage.value.isNotEmpty;
      if (controller.messages.isEmpty && !pending) {
        return _buildWelcomeScreen(context, controller);
      }

      return ListView.builder(
        controller: controller.scrollController,
        padding: const EdgeInsets.all(DesignTokens.spacingL),
        itemCount: controller.messages.length + (pending ? 1 : 0),
        itemBuilder: (context, index) {
          if (index == controller.messages.length) {
            return Obx(() {
              final draft = controller.responseDraft.value;
              final theme = Theme.of(context);
              return Semantics(
                liveRegion: true,
                child: Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surface,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(children: [
                        const SaraResponseDots(),
                        const SizedBox(width: 10),
                        Expanded(
                            child: Text(controller.responseStage.value,
                                style: theme.textTheme.bodyMedium)),
                      ]),
                      if (draft.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        Text('Draft reply', style: theme.textTheme.labelMedium),
                        const SizedBox(height: 4),
                        Text(draft, style: theme.textTheme.bodyMedium),
                      ],
                    ],
                  ),
                ),
              );
            });
          }
          final message = controller.messages[index];
          return _buildMessageBubble(
            message,
            context,
            controller,
            isLast: index == controller.messages.length - 1 && !pending,
          );
        },
      );
    });
  }

  Widget _buildWelcomeScreen(
      BuildContext context, AIChatbotController controller) {
    return SingleChildScrollView(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const GoalXAvatarArt(
              mood: GoalXAvatarMood.inviting,
              size: Size(160, 128),
              animate: true,
            ),
            const SizedBox(height: 24),
            Text(
              'Meet Sara',
              style: TextStyleManager.headerStyle(context),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            Text(
              'Ask about your saved goals, accounts and activity, create a plan, or find the right page. Review proposed changes before saving. Financial guidance is educational, not investment, tax, or legal advice. GoalX never moves your money.',
              style: TextStyleManager.bodyStyle(context).copyWith(
                color: Theme.of(context).colorScheme.onSurface,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 24),
            _buildFeatureList(context),
            const SizedBox(height: 20),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final prompt in [
                'Show my goals',
                'Show my accounts',
                'Create a goal',
                'Show my goal preferences',
              ])
                ActionChip(
                    label: Text(prompt),
                    onPressed: () {
                      controller.prefillQuickReply(prompt);
                    }),
            ]),
            const SizedBox(height: 32),
            Text(
              'Choose a starting point or describe what you want to do.',
              style: TextStyleManager.subtitleStyle(context).copyWith(
                color: Theme.of(context).colorScheme.primary,
                fontWeight: FontWeight.w600,
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFeatureList(BuildContext context) {
    final features = [
      {
        'icon': Icons.account_balance_rounded,
        'text': 'Find your saved goals and accounts'
      },
      {
        'icon': Icons.security_rounded,
        'text': 'Create a savings or recurring plan'
      },
      {
        'icon': Icons.trending_up_rounded,
        'text': 'Understand goal progress and activity'
      },
      {
        'icon': Icons.account_balance_wallet_rounded,
        'text': 'Open the relevant page in GoalX'
      },
      {
        'icon': Icons.real_estate_agent_rounded,
        'text': 'Learn how settings and reminders work'
      },
      if (const bool.fromEnvironment('SARA_REVIEWED_PREFERENCES',
          defaultValue: false))
        {
          'icon': Icons.settings_outlined,
          'text': 'Review changes to settings and saved records'
        },
    ];

    return Column(
      children: features.map((feature) {
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            children: [
              Icon(
                feature['icon'] as IconData,
                color: Theme.of(context).colorScheme.primary,
                size: 20,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  feature['text'] as String,
                  style: TextStyleManager.bodyStyle(context),
                ),
              ),
            ],
          ),
        );
      }).toList(),
    );
  }

  Widget _buildMessageBubble(
      ChatMessage message, BuildContext context, AIChatbotController controller,
      {required bool isLast}) {
    final bubble = Container(
      key: isLast && message.isBot && message.resultData?['clarification'] is Map
          ? controller.clarificationAnchorKey : null,
      margin: EdgeInsets.only(bottom: isLast ? 0 : 16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: message.isBot
                  ? CrossAxisAlignment.start
                  : CrossAxisAlignment.end,
              children: [
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: message.isBot
                        ? Theme.of(context).colorScheme.surface
                        : Theme.of(context).colorScheme.primary,
                    borderRadius: BorderRadius.circular(12).copyWith(
                      topLeft: message.isBot
                          ? Radius.circular(2)
                          : Radius.circular(12),
                      topRight: message.isBot
                          ? Radius.circular(12)
                          : Radius.circular(2),
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Theme.of(context)
                            .shadowColor
                            .withValues(alpha: 0.05),
                        blurRadius: 8,
                        offset: Offset(0, 2),
                      ),
                    ],
                  ),
                  child: _buildMessageContent(message, context, controller),
                ),
              ],
            ),
          ),
        ],
      ),
    );
    if (!message.isBot || message.text.trim().isEmpty) return bubble;
    void showOptions() => _showResponseOptions(context, message);
    return Focus(
      key: ValueKey('response-actions-${message.storageId}'),
      onKeyEvent: (node, event) {
        if (!node.hasPrimaryFocus || event is! KeyDownEvent) {
          return KeyEventResult.ignored;
        }
        final key = event.logicalKey;
        if (key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.space ||
            key == LogicalKeyboardKey.contextMenu ||
            (key == LogicalKeyboardKey.f10 &&
                HardwareKeyboard.instance.isShiftPressed)) {
          showOptions();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Builder(builder: (focusContext) {
        final focused = Focus.of(focusContext).hasPrimaryFocus;
        return DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: focused
                  ? Theme.of(focusContext).colorScheme.primary
                  : Colors.transparent,
              width: 1.5,
            ),
          ),
          child: Semantics(
            button: true,
            hint: 'Response options',
            onTap: showOptions,
            onLongPress: showOptions,
            customSemanticsActions: {
              CustomSemanticsAction(label: 'Response options'): showOptions,
            },
            child: GestureDetector(
              onLongPress: showOptions,
              onSecondaryTap: showOptions,
              excludeFromSemantics: true,
              child: bubble,
            ),
          ),
        );
      }),
    );
  }

  Future<void> _showResponseOptions(
      BuildContext context, ChatMessage message) async {
    final ownerGuard = FinanceOwnerGuard.instance;
    final ownerEpoch = ownerGuard.sessionEpoch;
    final ownerUid = ownerGuard.activeOwnerUid;
    final report = await showModalBottomSheet<bool>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) => Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: ListTile(
          leading: const Icon(Icons.flag_outlined),
          title: const Text('Report response'),
          onTap: () => Navigator.of(sheetContext).pop(true),
        ),
      ),
    );
    if (report == true && context.mounted && ownerUid != null &&
        ownerGuard.sessionEpoch == ownerEpoch && ownerGuard.isActiveFor(ownerUid)) {
      await SaraContentReportSheet.show(context, message);
    }
  }

  @visibleForTesting
  Widget buildMessageBubbleForTesting(ChatMessage message, BuildContext context,
          AIChatbotController controller) =>
      _buildMessageBubble(message, context, controller, isLast: false);

  @visibleForTesting
  Widget buildMessageContentForTesting(ChatMessage message, BuildContext context,
          AIChatbotController controller) =>
      _buildMessageContent(message, context, controller);

  @visibleForTesting
  Widget buildWelcomeScreenForTesting(
          BuildContext context, AIChatbotController controller) =>
      _buildWelcomeScreen(context, controller);

  @visibleForTesting
  Widget buildInputAreaForTesting(
          AIChatbotController controller, BuildContext context) =>
      _buildInputArea(controller, context);

  Widget _buildMessageContent(ChatMessage message, BuildContext context,
      AIChatbotController controller) {
    final theme = Theme.of(context);
    final textColor = message.isBot
        ? theme.colorScheme.onSurface
        : theme.colorScheme.onPrimary;
    final baseStyle =
        TextStyleManager.bodyStyle(context).copyWith(color: textColor);
    final sheet = MarkdownStyleSheet.fromTheme(theme).copyWith(
      p: baseStyle,
      strong: baseStyle.copyWith(fontWeight: FontWeight.w600),
      listBullet: baseStyle,
      unorderedListAlign: WrapAlignment.start,
      listBulletPadding: const EdgeInsets.only(right: 8),
      a: baseStyle.copyWith(
        color: theme.colorScheme.primary,
        decoration: TextDecoration.underline,
        fontWeight: FontWeight.w600,
      ),
    );

    final actions =
        message.isBot ? controller.actionsForMessage(message) : const [];
    final actionsApplied =
        message.isBot && controller.actionsAlreadyApplied(message);
    final appliedViewLabel =
        actionsApplied ? controller.appliedActionViewLabel(message) : null;
    ClarificationQuestion? question;
    final rawQuestion = message.resultData?['clarification'];
    if (message.isBot && actions.isEmpty && rawQuestion is Map) {
      try {
        question = ClarificationQuestion.fromJson(
            Map<String, dynamic>.from(rawQuestion));
      } on FormatException {
        // A stored older question remains readable through its original text.
      }
    }
    final clarification = question;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (clarification != null)
          Obx(() {
            final current = controller.messages.isNotEmpty &&
                controller.messages.last.storageId == message.storageId;
            if (!current) {
              final historyText = message.text.trim().isNotEmpty
                  ? message.text
                  : clarification.prompt;
              return MarkdownBody(
                data: historyText,
                styleSheet: sheet,
                selectable: false,
                softLineBreak: true,
              );
            }
            return ClarificationQuestionCard(
              key: ValueKey('clarification-${message.storageId}'),
              question: clarification,
              contextMessage: message.text,
              enabled: !controller.isProcessing.value &&
                  !controller.isHydratingConversation.value &&
                  !controller.conversationLoadUnavailable.value,
              answerController: controller.textController,
              answerFocusNode: controller.inputFocusNode,
              answerError: controller.voiceErrorMessage.value,
              onManualInput: controller.cancelVoiceForManualAnswer,
              answerSuffix: IconButton(
                tooltip: controller.isListening.value
                    ? 'Stop voice input'
                    : 'Answer by voice',
                onPressed: controller.isProcessing.value ||
                        controller.isHydratingConversation.value ||
                        controller.conversationLoadUnavailable.value
                    ? null
                    : controller.toggleVoiceInput,
                icon: Icon(controller.isListening.value
                    ? Icons.stop_rounded
                    : Icons.mic_none_rounded),
              ),
              onAnswer: (answer) => controller.submitClarificationAnswer(
                  message, clarification, answer),
            );
          })
        else if (actions.isNotEmpty && !actionsApplied)
          Text(
            'Proposed changes\n\n'
            '${actions.map((action) => action.proposalSummary).join('\n')}\n\n'
            'Review the details and apply any pending changes.',
            style: baseStyle,
          )
        else
          MarkdownBody(
            data: _composeMarkdown(message),
            styleSheet: sheet,
            selectable: false,
            softLineBreak: true,
            onTapLink: (_, href, __) {
              if (href != null && href.startsWith('open-plan:')) {
                final planId = href.substring('open-plan:'.length);
                if (planId.isNotEmpty) {
                  controller.openPlanById(planId);
                }
              }
            },
          ),
        if (actions.isNotEmpty) ...[
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: Obx(() => OutlinedButton.icon(
                  onPressed: controller.preparingReview.value != null
                      ? null
                      : actionsApplied
                          ? (appliedViewLabel == null
                              ? null
                              : () => controller
                                  .viewAppliedActionsForMessage(message))
                          : () => controller
                              .reviewAndApplyActionsForMessage(message),
                  icon: controller.preparingReview.value == message.storageId
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : Icon(appliedViewLabel != null
                          ? Icons.open_in_new_rounded
                          : actionsApplied
                              ? Icons.check_circle_outline_rounded
                              : Icons.playlist_add_check_rounded),
                  label: Text(appliedViewLabel ??
                      (actionsApplied ? 'Applied' : 'Review & Apply')),
                )),
          ),
          if (actions.any(
              (action) => action.type == ChatbotActionType.updatePreferences))
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(actionsApplied
                  ? 'Saved on the device where you applied it. Other devices keep their own settings.'
                  : 'These settings apply only to this device.'),
            ),
        ],
      ],
    );
  }

  String _composeMarkdown(ChatMessage message) {
    if (message.type == MessageType.htmlPreview) {
      final htmlId = message.resultData?['htmlId']?.toString();
      if (htmlId != null && htmlId.isNotEmpty) {
        final trimmed = message.text.trimRight();
        if (trimmed.contains('open-plan:$htmlId')) {
          return trimmed;
        }
        return '$trimmed\n\n[View plan](open-plan:$htmlId)';
      }
    }
    return message.text;
  }

  Widget _buildInputArea(AIChatbotController controller, BuildContext context) {
    return Obx(() {
      if (controller.isHydratingConversation.value ||
          controller.conversationLoadUnavailable.value ||
          controller.activeClarification != null) {
        return const SafeArea(top: false, child: SizedBox(height: 8));
      }
      final inputKind = controller.interactionPolicy.inputKind;
      final needsNumericToolbar = inputKind == ConversationInputKind.money ||
          inputKind == ConversationInputKind.percentage;
      return NumericKeyboardActions(
        focusNodes: [controller.inputFocusNode],
        enabled: needsNumericToolbar,
        child: GestureDetector(
          onVerticalDragEnd: (details) {
            // Swipe down to dismiss keyboard
            if (details.primaryVelocity != null &&
                details.primaryVelocity! > 100) {
              FocusScope.of(context).unfocus();
            }
          },
          child: Container(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surface,
            ),
            child: SafeArea(
              top: false,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _buildTextInput(controller, context),
                  Obx(() {
                    final message = controller.voiceErrorMessage.value;
                    if (message == null) return const SizedBox.shrink();
                    return Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Semantics(
                        liveRegion: true,
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              Icons.mic_off_outlined,
                              size: 18,
                              color: Theme.of(context).colorScheme.error,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                message,
                                style: Theme.of(context)
                                    .textTheme
                                    .bodySmall
                                    ?.copyWith(
                                      color:
                                          Theme.of(context).colorScheme.error,
                                    ),
                              ),
                            ),
                            TextButton(
                              onPressed:
                                  PlatformSettingsService.openAppSettings,
                              child: const Text('Settings'),
                            ),
                          ],
                        ),
                      ),
                    );
                  }),
                  const SizedBox(height: 8),
                  _buildQuickPrompts(controller, context),
                ],
              ),
            ),
          ),
        ),
      );
    });
  }

  Widget _buildTextInput(AIChatbotController controller, BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final containerColor = SaathiComposerTypography.surfaceColor(context);

    return Container(
      decoration: BoxDecoration(
        color: containerColor,
        border: Border.all(
          color: isDark ? Colors.white : Colors.black,
          width: 1,
        ),
        borderRadius: BorderRadius.circular(DesignTokens.radius),
      ),
      padding: EdgeInsets.only(left: 5, top: 1, bottom: 1, right: 0),
      child: Row(
        // The action has a 48px touch target plus outer padding. Centering
        // keeps the shorter single-line field's top and bottom space equal.
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          // Text input field
          Expanded(
            child: Semantics(
              container: true,
              identifier: 'money-guide-input',
              child: Obx(() {
                final policy = controller.interactionPolicy;
                return TextField(
                  controller: controller.textController,
                  focusNode: controller.inputFocusNode,
                  onTapOutside: (_) => controller.inputFocusNode.unfocus(),
                  onChanged: (_) => controller.cancelVoiceForManualAnswer(),
                  autofocus: autoFocusInput && controller.canAutofocusComposer,
                  // A suggested answer kind must not prevent a natural-language
                  // reply, including timing, corrections and spelled-out values.
                  keyboardType: TextInputType.text,
                  textInputAction: TextInputAction.send,
                  decoration: InputDecoration(
                    filled: false,
                    hintText: policy.hintText,
                    hintStyle: SaathiComposerTypography.hintStyle(context),
                    border: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    errorBorder: InputBorder.none,
                    contentPadding: const EdgeInsets.fromLTRB(13, 14, 8, 14),
                    isDense: true,
                  ),
                  style: SaathiComposerTypography.inputStyle(context),
                  maxLines: 4,
                  minLines: 1,
                  textCapitalization: TextCapitalization.sentences,
                  onSubmitted: controller.handleUserInput,
                );
              }),
            ),
          ),
          // Action button: Mic or Send - embedded inside container
          Padding(
            padding: const EdgeInsets.all(6),
            // Keep Send/Mic inside the field's tap region so an outside-tap
            // unfocus cannot move the action before its gesture completes.
            child: TextFieldTapRegion(child: Obx(() {
              final isProcessing = controller.isProcessing.value ||
                  controller.responseStage.value.isNotEmpty;
              final hasText = controller.hasInput.value;
              final isListening = controller.isListening.value;

              // Show loading indicator when processing
              if (isProcessing) {
                return Container(
                  width: DesignTokens.minTouchTarget,
                  height: DesignTokens.minTouchTarget,
                  alignment: Alignment.center,
                  child: SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      valueColor: AlwaysStoppedAnimation<Color>(
                        theme.colorScheme.primary,
                      ),
                    ),
                  ),
                );
              }

              // Show send button when there's text
              if (hasText) {
                return Semantics(
                  container: true,
                  identifier: 'money-guide-send',
                  child: SizedBox(
                    width: DesignTokens.minTouchTarget,
                    height: DesignTokens.minTouchTarget,
                    child: IconButton(
                      tooltip: 'Send message',
                      onPressed: () => controller.handleUserInput(
                        controller.textController.text,
                      ),
                      style: IconButton.styleFrom(
                        backgroundColor: theme.colorScheme.primary,
                        foregroundColor: theme.colorScheme.onPrimary,
                      ),
                      icon: const Icon(Icons.arrow_upward_rounded, size: 20),
                    ),
                  ),
                );
              }

              // Show mic button by default
              return SizedBox(
                width: DesignTokens.minTouchTarget,
                height: DesignTokens.minTouchTarget,
                child: IconButton(
                  tooltip: isListening ? 'Stop listening' : 'Voice input',
                  onPressed: controller.toggleVoiceInput,
                  style: IconButton.styleFrom(
                    backgroundColor: isListening
                        ? theme.colorScheme.primary
                        : Colors.transparent,
                    foregroundColor: isListening
                        ? theme.colorScheme.onPrimary
                        : theme.colorScheme.onSurfaceVariant,
                  ),
                  icon: Icon(
                    isListening ? Icons.stop_rounded : Icons.mic_rounded,
                    size: 22,
                  ),
                ),
              );
            })),
          ),
        ],
      ),
    );
  }

  Widget _buildQuickPrompts(
      AIChatbotController controller, BuildContext context) {
    final theme = Theme.of(context);
    return Obx(
      () {
        final isProcessing = controller.isProcessing.value ||
            controller.responseStage.value.isNotEmpty;
        final isLoading = controller.suggestionsLoading.value;
        final suggestions = controller.smartSuggestions;
        final policy = controller.interactionPolicy;

        if (!policy.allowQuickReplies) {
          return const SizedBox.shrink();
        }

        // Show shimmer placeholders while loading
        if (isLoading || (isProcessing && suggestions.isEmpty)) {
          return SizedBox(
            width: double.infinity,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: List.generate(
                  4,
                  (index) => Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: _ShimmerChip(
                      width: 60.0 + (index * 15), // Varying widths
                      theme: theme,
                    ),
                  ),
                ),
              ),
            ),
          );
        }

        // Show actual suggestions when ready
        if (suggestions.isEmpty) {
          return const SizedBox.shrink();
        }

        return SizedBox(
          width: double.infinity,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: suggestions.map((topic) {
                return Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: Semantics(
                    button: true,
                    hint: 'Tap to send. Long press to edit before sending.',
                    child: Tooltip(
                      message: 'Tap to send · Hold to edit',
                      child: GestureDetector(
                        onLongPress: isProcessing
                            ? null
                            : () => controller.prefillQuickReply(topic),
                        child: ActionChip(
                          label: Text(topic),
                          shape: RoundedRectangleBorder(
                            borderRadius:
                                BorderRadius.circular(DesignTokens.radius),
                          ),
                          onPressed: isProcessing
                              ? null
                              : () => controller.submitQuickReply(topic),
                        ),
                      ),
                    ),
                  ),
                );
              }).toList(),
            ),
          ),
        );
      },
    );
  }
}

/// Semantic text roles for the Sara composer.
///
/// Primary entered text stays distinct from the supporting placeholder, and
/// both roles remain opaque so their contrast does not depend on the surface
/// underneath them.
abstract final class SaathiComposerTypography {
  static Color surfaceColor(BuildContext context) {
    final theme = Theme.of(context);
    return theme.brightness == Brightness.dark
        ? theme.colorScheme.surfaceContainerHighest
        : theme.colorScheme.surfaceContainerHigh;
  }

  static TextStyle hintStyle(BuildContext context) =>
      TextStyleManager.bodyStyle(context).copyWith(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      );

  static TextStyle inputStyle(BuildContext context) =>
      TextStyleManager.bodyStyle(context).copyWith(
        color: Theme.of(context).colorScheme.onSurface,
      );
}

/// Compact Sara lockup that keeps the supporting line readable beside the
/// toolbar actions, including at enlarged system text sizes.
class SaathiToolbarTitle extends StatelessWidget {
  const SaathiToolbarTitle({super.key});

  static const titleKey = ValueKey<String>('saathi-toolbar-title');
  static const subtitleKey = ValueKey<String>('saathi-toolbar-subtitle');
  static const headerKey = ValueKey<String>('saathi-toolbar-header');

  static bool usesEnlargedLayout(BuildContext context) =>
      MediaQuery.textScalerOf(context).scale(16) / 16 > 1.15;

  static double toolbarHeightFor(BuildContext context) =>
      usesEnlargedLayout(context) ? 80 : kToolbarHeight;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final usesEnlargedText = usesEnlargedLayout(context);

    return Column(
      key: headerKey,
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SaathiMark(
              size: 28,
              color: theme.colorScheme.onSurface,
            ),
            const SizedBox(width: DesignTokens.spacingS),
            Text(
              'Sara',
              key: titleKey,
              style: theme.textTheme.titleLarge?.copyWith(
                color: theme.colorScheme.onSurface,
                fontSize: 16,
                fontWeight: FontWeight.w600,
                height: 22 / 16,
              ),
            ),
          ],
        ),
        Text(
          'Your money companion',
          key: subtitleKey,
          maxLines: usesEnlargedText ? 2 : 1,
          style: theme.textTheme.labelMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
            fontSize: 12,
            fontWeight: FontWeight.w500,
            height: 16 / 12,
          ),
        ),
      ],
    );
  }
}

/// Animated shimmer chip placeholder for loading suggestions.
class _ShimmerChip extends StatefulWidget {
  const _ShimmerChip({required this.width, required this.theme});

  final double width;
  final ThemeData theme;

  @override
  State<_ShimmerChip> createState() => _ShimmerChipState();
}

class _ShimmerChipState extends State<_ShimmerChip>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _animation;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      duration: const Duration(milliseconds: 1200),
      vsync: this,
    )..repeat();
    _animation = Tween<double>(begin: -1.0, end: 2.0).animate(
      CurvedAnimation(parent: _controller, curve: Curves.easeInOut),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = widget.theme.brightness == Brightness.dark;
    final baseColor = isDark ? Colors.grey[800]! : Colors.grey[300]!;
    final highlightColor = isDark ? Colors.grey[600]! : Colors.grey[100]!;

    return AnimatedBuilder(
      animation: _animation,
      builder: (context, child) {
        return Container(
          width: widget.width,
          height: 32,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(DesignTokens.radius),
            gradient: LinearGradient(
              begin: Alignment.centerLeft,
              end: Alignment.centerRight,
              colors: [baseColor, highlightColor, baseColor],
              stops: [
                (_animation.value - 0.3).clamp(0.0, 1.0),
                _animation.value.clamp(0.0, 1.0),
                (_animation.value + 0.3).clamp(0.0, 1.0),
              ],
            ),
          ),
        );
      },
    );
  }
}
