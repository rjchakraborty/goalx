import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:goal_x/firebase/firebase_controller.dart';
import 'package:goal_x/models/chat_message.dart';
import 'package:goal_x/modules/ai_chatbot/models/conversation.dart';
import 'package:goal_x/modules/ai_chatbot/services/conversation_firebase_service.dart';
import 'package:goal_x/services/reviewed_action_receipt_store.dart';
import 'package:goal_x/services/flow_diagnostics.dart';
import 'package:goal_x/utils/common_utils.dart';
import 'ai_chatbot_controller.dart';
import '../services/conversation_memory_service.dart';

typedef ConversationStreamFactory = Stream<List<Conversation>> Function(
  String userId,
);

typedef ConversationPageStreamFactory = Stream<List<Conversation>> Function(
  String userId,
  int limit,
);

typedef ReviewedMessageAcknowledgment = Future<void> Function(
  ReviewedActionOrigin origin,
  ChatMessage message,
);

/// Controller for managing chat conversations.
/// Handles conversation list, switching, creating, and deleting conversations.
class ConversationListController extends GetxController {
  static ConversationListController get to => Get.find();

  ConversationListController({
    ConversationStreamFactory? conversationStream,
    ConversationPageStreamFactory? conversationPageStream,
    ReviewedMessageAcknowledgment? reviewedMessageAcknowledgment,
    ReviewedMessageAcknowledgment? reviewedMessageVerification,
  })  : _conversationStream = conversationPageStream ??
            (conversationStream == null
                ? ((userId, limit) => ConversationFirebaseService.instance
                    .streamConversations(userId, limit: limit))
                : ((userId, _) => conversationStream(userId))),
        _reviewedMessageAcknowledgment = reviewedMessageAcknowledgment ??
            ((origin, message) => ConversationFirebaseService.instance
                .markMessageActionsApplied(origin, message)),
        _reviewedMessageVerification = reviewedMessageVerification ??
            ((origin, message) => ConversationFirebaseService.instance
                .verifyReviewedMessage(origin, message));

  final ConversationPageStreamFactory _conversationStream;
  final ReviewedMessageAcknowledgment _reviewedMessageAcknowledgment;
  final ReviewedMessageAcknowledgment _reviewedMessageVerification;

  ConversationFirebaseService get _firebaseService =>
      ConversationFirebaseService.instance;

  /// List of all conversations
  final RxList<Conversation> conversations = <Conversation>[].obs;

  /// Currently active conversation ID
  final RxnString currentConversationId = RxnString();

  /// Loading states
  final RxBool isLoading = false.obs;
  final RxBool isCreating = false.obs;
  final RxBool isLoadingMore = false.obs;
  final RxBool hasMoreConversations = false.obs;
  final RxnString loadError = RxnString();
  static const conversationPageSize = 20;
  int _visibleLimit = conversationPageSize;
  int _deliveredLimit = 0;
  String? _listOwnerId;

  /// Stream subscription for real-time updates
  StreamSubscription<List<Conversation>>? _conversationsSubscription;
  String? _subscriptionOwnerId;
  final Map<Future<void>, String?> _pendingSubscriptionCancellations = {};
  int _subscriptionGeneration = 0;
  Worker? _authWorker;

  /// Grouped conversations for display
  Map<ConversationGroup, List<Conversation>> get groupedConversations {
    final groups = <ConversationGroup, List<Conversation>>{};

    // First add pinned conversations to today group
    final pinned = conversations.where((c) => c.isPinned).toList();
    final unpinned = conversations.where((c) => !c.isPinned).toList();

    for (final conv in [...pinned, ...unpinned]) {
      final group = ConversationGroupExtension.fromDate(conv.updatedAt);
      groups.putIfAbsent(group, () => []).add(conv);
    }

    return groups;
  }

  /// Get current user ID
  String? get _userId => FirebaseController.to.firebaseUser.value?.uid;

  /// Whether user is logged in (non-anonymous)
  bool get isLoggedIn => _userId != null && !FirebaseController.to.isAnonymous;

  @override
  void onInit() {
    super.onInit();
    _setupAuthListener();
  }

  @override
  void onClose() {
    _authWorker?.dispose();
    _subscriptionGeneration++;
    unawaited(_cancelActiveSubscription());
    super.onClose();
  }

  /// Listen to auth changes and load conversations when user logs in
  void _setupAuthListener() {
    _authWorker = ever(FirebaseController.to.firebaseUser, (user) {
      if (user != null && !user.isAnonymous) {
        unawaited(loadConversations());
      } else {
        unawaited(_cancelConversationSubscription(clearState: true));
      }
    });

    // Initial load if already logged in
    if (isLoggedIn) {
      unawaited(loadConversations());
    }
  }

  /// Stops only the listener owned by [ownerId] before Firebase Auth revokes
  /// that owner's read access. A different active owner's stream is preserved.
  Future<bool> stopListeningForAuthTransition(String ownerId) async {
    if (ownerId.isEmpty) return false;
    final ownsSubscription = _subscriptionOwnerId == ownerId;
    final pending = _pendingSubscriptionCancellations.entries
        .where((entry) => entry.value == ownerId)
        .map((entry) => entry.key)
        .toList();
    if (!ownsSubscription &&
        pending.isEmpty &&
        (_subscriptionOwnerId != null || _userId != ownerId)) {
      return false;
    }
    // Joining an old owner's cancellation must not invalidate a new owner's
    // load or clear its published list.
    final clearState = _userId == ownerId &&
        (_subscriptionOwnerId == null || ownsSubscription);
    final generation =
        clearState ? ++_subscriptionGeneration : _subscriptionGeneration;

    final flow = FlowDiagnostics('conversation.auth_transition');
    flow.event(ownsSubscription
        ? 'cancellation_requested'
        : pending.isNotEmpty
            ? 'cancellation_joined'
            : 'already_stopped');
    if (ownsSubscription) {
      final cancellation = _cancelActiveSubscription();
      if (cancellation != null) pending.add(cancellation);
    }
    await Future.wait(pending);
    if (clearState && generation == _subscriptionGeneration) {
      conversations.clear();
      _resetPagination();
      currentConversationId.value = null;
      isLoading.value = false;
    }
    flow.event('stop_completed');
    return true;
  }

  Future<void>? _cancelActiveSubscription() {
    final subscription = _conversationsSubscription;
    if (subscription == null) return null;
    final completion = Completer<void>();
    final future = completion.future;
    // Register before cancel: another load or Auth transition can arrive while
    // native cancellation is pending, after the active reference is cleared.
    _pendingSubscriptionCancellations[future] = _subscriptionOwnerId;
    _conversationsSubscription = null;
    _subscriptionOwnerId = null;
    unawaited(Future<void>.sync(subscription.cancel).then((_) {
      _pendingSubscriptionCancellations.remove(future);
      completion.complete();
    }, onError: (Object error, StackTrace stackTrace) {
      _pendingSubscriptionCancellations.remove(future);
      completion.completeError(error, stackTrace);
    }));
    return future;
  }

  Future<void> _cancelConversationSubscription(
      {required bool clearState}) async {
    final generation = ++_subscriptionGeneration;
    _cancelActiveSubscription();
    await Future.wait(_pendingSubscriptionCancellations.keys.toList());
    if (clearState && generation == _subscriptionGeneration) {
      conversations.clear();
      _resetPagination();
      currentConversationId.value = null;
      isLoading.value = false;
    }
  }

  void _resetPagination() {
    _visibleLimit = conversationPageSize;
    _deliveredLimit = 0;
    _listOwnerId = null;
    hasMoreConversations.value = false;
    isLoadingMore.value = false;
    loadError.value = null;
  }

  /// Keep the entire requested window live. Disjoint one-shot pages can lose
  /// moved rows or retain deleted rows when another device edits older chats.
  Future<void> loadOlderConversations() async {
    if (isLoading.value || isLoadingMore.value || !hasMoreConversations.value) {
      return;
    }
    _visibleLimit = _deliveredLimit + conversationPageSize;
    isLoadingMore.value = true;
    await loadConversations(resetPagination: false);
  }

  Future<void> retryConversations() =>
      loadConversations(resetPagination: false);

  /// Load a bounded live window; opening a chat still reads its full transcript.
  Future<void> loadConversations({bool resetPagination = true}) async {
    final userId = _userId;
    if (userId == null) return;

    if (_listOwnerId != userId || resetPagination) {
      if (_listOwnerId != userId) {
        conversations.clear();
        currentConversationId.value = null;
      }
      _resetPagination();
      _listOwnerId = userId;
    }

    final generation = ++_subscriptionGeneration;
    isLoading.value = true;
    loadError.value = null;
    try {
      final previousCancellation = _cancelActiveSubscription();
      await Future.wait({
        if (previousCancellation != null) previousCancellation,
        ..._pendingSubscriptionCancellations.entries
            .where((entry) => entry.value == userId)
            .map((entry) => entry.key),
      });

      if (generation != _subscriptionGeneration ||
          _userId != userId ||
          !isLoggedIn) {
        if (generation == _subscriptionGeneration) isLoading.value = false;
        return;
      }

      // Subscribe to real-time updates
      _subscriptionOwnerId = userId;
      final visibleLimit = _visibleLimit;
      // The extra row is a sentinel, never shown twice on the next page.
      _conversationsSubscription =
          _conversationStream(userId, visibleLimit + 1).listen(
        (convs) {
          if (generation != _subscriptionGeneration ||
              _subscriptionOwnerId != userId) {
            return;
          }
          hasMoreConversations.value = convs.length > visibleLimit;
          _deliveredLimit = visibleLimit;
          conversations.assignAll(convs.take(visibleLimit));
          isLoading.value = false;
          isLoadingMore.value = false;
          loadError.value = null;
        },
        onError: (e) {
          if (generation != _subscriptionGeneration ||
              _subscriptionOwnerId != userId) {
            return;
          }
          CommonUtils.printLog('Conversation stream error: $e');
          isLoading.value = false;
          isLoadingMore.value = false;
          loadError.value = 'Could not load chats. Try again.';

          // Show user-friendly error for index issues
          if (e.toString().contains('failed-precondition') ||
              e.toString().contains('index')) {
            CommonUtils.showCommonToast(
              'Database setup required. Please contact support if this persists.',
              '',
            );
          } else {
            CommonUtils.showCommonToast(
              'Failed to load conversations. Please try again.',
              '',
            );
          }
        },
      );
    } catch (e) {
      if (generation == _subscriptionGeneration) {
        _subscriptionOwnerId = null;
        CommonUtils.printLog('Failed to load conversations: $e');
        isLoading.value = false;
        isLoadingMore.value = false;
        loadError.value = 'Could not load chats. Try again.';
      }
    }
  }

  /// Create a new conversation and switch to it
  Future<Conversation?> createNewConversation({String? title}) async {
    final userId = _userId;
    if (userId == null) {
      CommonUtils.showCommonToast(
          'Sign in required', 'Please sign in to save conversations.');
      return null;
    }

    isCreating.value = true;
    try {
      final conversation = await _firebaseService.createConversation(
        userId: userId,
        title: title,
      );

      currentConversationId.value = conversation.id;
      return conversation;
    } catch (e) {
      CommonUtils.printLog('Failed to create conversation: $e');
      CommonUtils.showCommonToast('Error', 'Failed to create new chat.');
      return null;
    } finally {
      isCreating.value = false;
    }
  }

  /// Switch to an existing conversation
  Future<List<ChatMessage>> switchToConversation(String conversationId) async {
    final userId = _userId;
    if (userId == null) return [];

    try {
      currentConversationId.value = conversationId;
      final messages =
          await _firebaseService.getMessages(userId, conversationId);
      return messages;
    } catch (e) {
      CommonUtils.printLog('Failed to switch conversation: $e');
      return [];
    }
  }

  /// Get the current conversation
  Conversation? get currentConversation {
    final id = currentConversationId.value;
    if (id == null) return null;
    return conversations.firstWhereOrNull((c) => c.id == id);
  }

  /// Delete a conversation
  Future<bool> deleteConversation(String conversationId) async {
    final userId = _userId;
    if (userId == null) return false;

    var removedOnline = false;
    try {
      await _firebaseService.deleteConversation(userId, conversationId);
      removedOnline = true;
      if (_userId != userId) return false;
      final removedLocal = Get.isRegistered<AIChatbotController>()
          ? await AIChatbotController.to
              .forgetLocalSaraConversation(conversationId)
          : await ConversationMemoryService().forgetSaraToolConversation(
              conversationId,
              isCurrent: () => _userId == userId);
      if (_userId != userId) return false;
      if (!removedLocal) throw StateError('Local conversation cleanup failed.');

      // If deleting current conversation, clear selection
      if (currentConversationId.value == conversationId) {
        currentConversationId.value = null;
      }

      CommonUtils.showCommonToast('Deleted', 'Conversation deleted.');
      return true;
    } catch (e) {
      CommonUtils.printLog('Failed to delete conversation: $e');
      if (_userId == userId) {
        CommonUtils.showCommonToast(
            'Error',
            removedOnline
                ? 'Conversation deleted online. Its saved data could not be removed from this device. Try again.'
                : 'Failed to delete conversation.');
      }
      return false;
    }
  }

  /// Rename a conversation
  Future<bool> renameConversation(
      String conversationId, String newTitle) async {
    final userId = _userId;
    if (userId == null) return false;

    try {
      await _firebaseService.updateConversation(userId, conversationId,
          title: newTitle);
      return true;
    } catch (e) {
      CommonUtils.printLog('Failed to rename conversation: $e');
      return false;
    }
  }

  /// Toggle pin status
  Future<bool> togglePinConversation(String conversationId) async {
    final userId = _userId;
    if (userId == null) return false;

    final conv = conversations.firstWhereOrNull((c) => c.id == conversationId);
    if (conv == null) return false;

    try {
      await _firebaseService.updateConversation(
        userId,
        conversationId,
        isPinned: !conv.isPinned,
      );
      return true;
    } catch (e) {
      CommonUtils.printLog('Failed to toggle pin: $e');
      return false;
    }
  }

  /// Archive a conversation
  Future<bool> archiveConversation(String conversationId) async {
    final userId = _userId;
    if (userId == null) return false;

    try {
      await _firebaseService.updateConversation(
        userId,
        conversationId,
        isArchived: true,
      );

      if (currentConversationId.value == conversationId) {
        currentConversationId.value = null;
      }

      CommonUtils.showCommonToast('Archived', 'Conversation archived.');
      return true;
    } catch (e) {
      CommonUtils.printLog('Failed to archive conversation: $e');
      return false;
    }
  }

  /// Add a message to the current conversation
  Future<void> addMessageToCurrentConversation(ChatMessage message) async {
    final userId = _userId;
    final conversationId = currentConversationId.value;
    if (userId == null || conversationId == null) return;

    try {
      await _firebaseService.addMessage(userId, conversationId, message);
    } catch (e) {
      CommonUtils.printLog('Failed to add message: $e');
    }
  }

  Future<void> verifyReviewedMessage(
      ReviewedActionOrigin origin, ChatMessage message) async {
    origin.operationId(0);
    if (_userId != origin.ownerUid ||
        message.storageId != origin.messageStorageId) {
      throw StateError('The review belongs to another account or message.');
    }
    await _reviewedMessageVerification(origin, message);
    if (_userId != origin.ownerUid) {
      throw StateError('The account changed while verifying the review.');
    }
  }

  Future<void> markMessageActionsApplied(
      ReviewedActionOrigin origin, ChatMessage message) async {
    origin.operationId(0); // Reject incomplete identities before any write.
    if (_userId != origin.ownerUid ||
        message.storageId != origin.messageStorageId) {
      throw StateError('The review belongs to another account or message.');
    }
    // Selection may change while a committed action is being acknowledged.
    // The write must still address the captured originating conversation.
    await _reviewedMessageAcknowledgment(origin, message);
    if (_userId != origin.ownerUid) {
      throw StateError('The account changed while saving the review.');
    }
  }

  /// Save memory snapshot to current conversation
  Future<void> saveMemoryToCurrentConversation(
      Map<String, dynamic> memory) async {
    final userId = _userId;
    final conversationId = currentConversationId.value;
    if (userId == null || conversationId == null) return;

    try {
      await _firebaseService.saveMemorySnapshot(userId, conversationId, memory);
    } catch (e) {
      CommonUtils.printLog('Failed to save memory: $e');
    }
  }

  /// Get memory snapshot from a conversation
  Future<Map<String, dynamic>?> getConversationMemory(
      String conversationId) async {
    final userId = _userId;
    if (userId == null) return null;

    try {
      final conv =
          await _firebaseService.getConversation(userId, conversationId);
      return conv?.memorySnapshot;
    } catch (e) {
      CommonUtils.printLog('Failed to get memory: $e');
      return null;
    }
  }

  /// Show rename dialog
  void showRenameDialog(BuildContext context, Conversation conversation) {
    final controller = TextEditingController(text: conversation.title);

    Get.dialog(
      AlertDialog(
        title: const Text('Rename Chat'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: 'Enter new name',
            border: OutlineInputBorder(),
          ),
          onSubmitted: (value) {
            if (value.trim().isNotEmpty) {
              renameConversation(conversation.id, value.trim());
              Get.back();
            }
          },
        ),
        actions: [
          TextButton(
            onPressed: () => Get.back(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              final value = controller.text.trim();
              if (value.isNotEmpty) {
                renameConversation(conversation.id, value);
                Get.back();
              }
            },
            child: const Text('Rename'),
          ),
        ],
      ),
    );
  }

  /// Show delete confirmation dialog
  void showDeleteDialog(BuildContext context, Conversation conversation) {
    Get.dialog(
      AlertDialog(
        title: const Text('Delete Chat'),
        content: Text(
            'Are you sure you want to delete "${conversation.title}"? This action cannot be undone.'),
        actions: [
          TextButton(
            onPressed: () => Get.back(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              deleteConversation(conversation.id);
              Get.back();
            },
            style: FilledButton.styleFrom(
              backgroundColor: Colors.red,
            ),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
  }
}
