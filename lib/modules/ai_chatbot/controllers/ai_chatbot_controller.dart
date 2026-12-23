import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:goal_x/services/saathi_eligibility_service.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:goal_x/firebase/firebase_controller.dart';
import 'package:goal_x/controllers/user_profile_controller.dart';
import 'package:goal_x/models/chat_message.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/models/conversation_state.dart';
import 'package:goal_x/data/local/hive/hive_box_names.dart';
import 'package:goal_x/services/finance_owner_guard.dart';
import 'package:goal_x/services/flow_diagnostics.dart';
import 'package:goal_x/services/reviewed_goal_update.dart';
import 'package:goal_x/services/reviewed_preference_update.dart';
import 'package:goal_x/services/reviewed_record_update.dart';
import 'package:hive/hive.dart';
import 'package:goal_x/modules/ai_chatbot/controllers/conversation_list_controller.dart';
import 'package:goal_x/modules/ai_chatbot/models/gemini_response.dart';
import 'package:goal_x/modules/ai_chatbot/models/sara_tool_turn.dart';
import 'package:goal_x/modules/ai_chatbot/models/sara_tool_contract.dart';
import 'package:goal_x/modules/ai_chatbot/screens/plan_webview_screen.dart';
import 'package:goal_x/modules/ai_chatbot/widgets/action_review_bottom_sheet.dart';
import 'package:goal_x/modules/ai_chatbot/models/chatbot_action.dart';
import 'package:goal_x/modules/ai_chatbot/models/clarification_question.dart';
import 'package:goal_x/modules/ai_chatbot/services/chatbot_action_executor.dart';
import 'package:goal_x/modules/ai_chatbot/services/conversation_facts_extractor.dart';
import 'package:goal_x/modules/ai_chatbot/services/conversation_financial_facts_extractor.dart';
import 'package:goal_x/modules/ai_chatbot/services/conversation_guide_preferences_extractor.dart';
import 'package:goal_x/modules/ai_chatbot/services/conversation_memory_service.dart';
import 'package:goal_x/modules/ai_chatbot/services/conversation_firebase_service.dart';
import 'package:goal_x/modules/ai_chatbot/services/conversation_insights_service.dart';
import 'package:goal_x/modules/ai_chatbot/services/conversation_interaction_policy.dart';
import 'package:goal_x/modules/ai_chatbot/services/gemini_chat_service.dart';
import 'package:goal_x/modules/ai_chatbot/services/goalx_financial_context_service.dart';
import 'package:goal_x/modules/ai_chatbot/services/answer_suggestion_service.dart';
import 'package:goal_x/modules/ai_chatbot/services/html_response_validator.dart';
import 'package:goal_x/modules/ai_chatbot/services/saved_plan_content.dart';
import 'package:goal_x/modules/ai_chatbot/services/sara_finance_snapshot.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/sara_on_device_engine.dart';
import 'package:goal_x/modules/ai_chatbot/services/sara_navigation.dart';
import 'package:goal_x/modules/ai_chatbot/services/sara_tool_session.dart';
import 'package:goal_x/modules/ai_chatbot/services/sensitive_financial_data_detector.dart';
import 'package:goal_x/modules/ai_chatbot/utils/chatbot_access_policy.dart';
import 'package:goal_x/modules/ai_chatbot/utils/chat_rate_limiter.dart';
import 'package:goal_x/services/saathi_callable_client.dart';
import 'package:goal_x/services/reviewed_action_receipt_store.dart';
import 'package:goal_x/widgets/premium/premium_auth_gate_sheet.dart';
import 'package:goal_x/utils/common_utils.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:speech_to_text/speech_to_text.dart' as stt;
import 'package:uuid/uuid.dart';

class AIChatbotController extends GetxController {
  static AIChatbotController get to => Get.find();

  static const List<String> _defaultSuggestions =
      AnswerSuggestionService.starterSuggestions;
  static const int _smartSuggestionsVersion = 11;

  late final GeminiChatService _chatService;
  late final AnswerSuggestionService _answerSuggestionService;
  late ConversationMemoryService _memoryService;
  late final HtmlResponseValidator _htmlValidator;
  late final ChatbotActionExecutor _actionExecutor;
  late final ConversationInsightsService _insightsService;
  late final ConversationFactsExtractor _factsExtractor;
  late final ConversationFinancialFactsExtractor _financialFactsExtractor;
  late final ConversationGuidePreferencesExtractor _guidePreferencesExtractor;
  late final ConversationInteractionPolicyService _interactionPolicyService;
  late final SensitiveFinancialDataDetector _sensitiveDataDetector;

  DateTime? _lastInsightsRunAt;
  int _lastInsightsMessageCount = 0;
  bool _insightsInFlight = false;

  DateTime? _lastSuggestionsRunAt;
  int _lastSuggestionsMessageCount = 0;
  bool _suggestionsInFlight = false;
  final List<StreamSubscription<BoxEvent>> _suggestionStoreSubscriptions = [];
  Timer? _suggestionStoreDebounce;
  int _suggestionStateRevision = 0;
  bool _submissionInFlight = false;
  int _conversationGeneration = 0;
  String? _savedConversationId;
  bool _conversationCreationPending = false;
  SaraToolSession? _saraToolSession;
  final Map<String, Timer> _reviewAckRetries = {};
  final _terminalNavigationPermits = <String,
      ({
    SaraToolSession session,
    String source,
    SaraToolRequest request,
    SaraToolResult result
  })>{};
  String? _saraToolSourceKey;
  ChatMessage? _unboundTranscriptSource;
  final Map<String, Map<String, dynamic>> _pendingChatMessages = {};
  Future<void> _messageWrites = Future<void>.value();
  Timer? _messageRetry;
  int _messageRetryAttempt = 0;
  final RxnString preparingReview = RxnString();
  final RxBool isHydratingConversation = true.obs;
  final RxBool conversationLoadUnavailable = false.obs;
  String? _queuedInitialPrompt;
  bool get canAutofocusComposer =>
      !isHydratingConversation.value && !_hasUserEngaged;

  void queueInitialPrompt(String? prompt) {
    final trimmed = prompt?.trim();
    if (trimmed == null || trimmed.isEmpty) return;
    if (!isHydratingConversation.value && !conversationLoadUnavailable.value) {
      unawaited(handleUserInput(trimmed));
      return;
    }
    _queuedInitialPrompt = trimmed;
  }

  void _consumeQueuedInitialPrompt() {
    final pending = _queuedInitialPrompt;
    _queuedInitialPrompt = null;
    if (pending == null ||
        pending.isEmpty ||
        conversationLoadUnavailable.value) {
      return;
    }
    unawaited(handleUserInput(pending));
  }

  /// Track if user has actually engaged (sent at least one message)
  bool _hasUserEngaged = false;

  final conversationState = ConversationState.listening.obs;
  final messages = <ChatMessage>[].obs;
  final collectedData = <String, dynamic>{}.obs;
  final isProcessing = false.obs;
  final responseStage = ''.obs;
  final responseDraft = ''.obs;

  final isListening = false.obs;
  final RxString voiceStatus = ''.obs;

  final textController = TextEditingController();
  final inputFocusNode = FocusNode();
  final scrollController = ScrollController();
  final clarificationAnchorKey = GlobalKey();

  late final stt.SpeechToText _speechToText;
  int _voiceGeneration = 0;
  int? _pendingVoiceGeneration;
  Future<void>? _pendingVoiceStart;
  bool _voiceNeedsCancel = false;
  // SpeechToText is a singleton, including across controller replacements.
  static Future<void>? _voiceOperations;

  final Map<String, String> _planHtmlCache = {};
  String? _latestHtmlId;
  bool _planOpenInFlight = false;

  /// Rate limiter to prevent chat spam (Loophole L6 mitigation).
  final ChatRateLimiter _rateLimiter = ChatRateLimiter(
    maxRequestsPerMinute: 10,
    maxRequestsPerHour: 60,
    burstLimit: 3,
    burstWindowSeconds: 5,
  );

  final RxList<String> smartSuggestions = <String>[..._defaultSuggestions].obs;
  final RxBool suggestionsLoading = false.obs;

  /// Tracks whether the text input has content (for showing send vs mic button)
  final RxBool hasInput = false.obs;
  final RxnString voiceErrorMessage = RxnString();
  final RxnString recoveryNotice = RxnString();
  final RxnString recoveredResponseText = RxnString();
  final RxnString recoveredPlanHtml = RxnString();
  final RxList<ChatbotAction> recoveredActions = <ChatbotAction>[].obs;
  String? _recoveredOwnerUid;
  final isRecoveringRequests = false.obs;
  Worker? _recoveryAuthWorker;

  bool get canViewRecoveredResponse =>
      _recoveredOwnerUid != null &&
      FirebaseController.to.firebaseUser.value?.uid == _recoveredOwnerUid;

  @override
  void onInit() {
    super.onInit();
    _chatService = GeminiChatService();
    _answerSuggestionService = AnswerSuggestionService();
    _memoryService = ConversationMemoryService();
    _htmlValidator = HtmlResponseValidator();
    _actionExecutor = ChatbotActionExecutor();
    _insightsService = ConversationInsightsService();
    _factsExtractor = const ConversationFactsExtractor();
    _financialFactsExtractor = const ConversationFinancialFactsExtractor();
    _guidePreferencesExtractor = const ConversationGuidePreferencesExtractor();
    _interactionPolicyService = const ConversationInteractionPolicyService();
    _sensitiveDataDetector = const SensitiveFinancialDataDetector();

    _speechToText = stt.SpeechToText();

    // Listen for text changes to toggle mic/send button
    textController.addListener(_onTextChanged);
    _recoveryAuthWorker = ever(FirebaseController.to.firebaseUser, (_) {
      _prefetchAdultConfirmation();
      if (!_memoryService.isCurrentSession) _replaceMemorySession();
      if (_recoveredOwnerUid != null && !canViewRecoveredResponse) {
        _clearRecoveredView();
        recoveryNotice.value = null;
      }
    });

    _prefetchAdultConfirmation();
    _hydrateConversationState();
    // App stores are opened during bootstrap. Do not initialize or repair data
    // just to render chips, and never spend credits on store-change refreshes.
    for (final name in [
      HiveBoxNames.savingsGoals,
      HiveBoxNames.accounts,
      HiveBoxNames.transactions,
      HiveBoxNames.financeOwnerState,
      HiveBoxNames.ledgerMutations,
      HiveBoxNames.syncOutbox,
      HiveBoxNames.reviewedActionReceipts,
    ]) {
      if (!Hive.isBoxOpen(name)) continue;
      final Stream<BoxEvent> changes = switch (name) {
        HiveBoxNames.savingsGoals => Hive.box<SavingsGoal>(name).watch(),
        HiveBoxNames.accounts => Hive.box<Account>(name).watch(),
        HiveBoxNames.transactions => Hive.box<AccountTransaction>(name).watch(),
        _ => Hive.box<Map>(name).watch(),
      };
      _suggestionStoreSubscriptions.add(changes.listen((_) {
        _suggestionStateRevision++;
        smartSuggestions.clear();
        _suggestionStoreDebounce?.cancel();
        _suggestionStoreDebounce = Timer(const Duration(milliseconds: 150), () {
          if (!isClosed &&
              !isHydratingConversation.value &&
              !isProcessing.value) {
            _scheduleSmartSuggestionsRefresh(allowModel: false);
          }
        });
      }));
    }
  }

  void _prefetchAdultConfirmation() {
    final user = FirebaseController.to.firebaseUser.value;
    if (user == null || user.isAnonymous) return;
    unawaited(
        SaathiEligibilityService.instance.prefetchAdultConfirmation(user.uid));
  }

  bool _isMemorySessionCurrent(ConversationMemoryService memory) =>
      !isClosed && identical(memory, _memoryService) && memory.isCurrentSession;

  bool _isMemoryOperationCurrent(
          ConversationMemoryService memory, int generation) =>
      _isMemorySessionCurrent(memory) && generation == _conversationGeneration;

  void _replaceMemorySession() {
    stopVoiceInput();
    _memoryService.invalidate();
    _memoryService = ConversationMemoryService();
    _conversationGeneration++;
    _resetMessagePersistence();
    messages.clear();
    collectedData.clear();
    _planHtmlCache.clear();
    _latestHtmlId = null;
    _hasUserEngaged = false;
    conversationLoadUnavailable.value = false;
    textController.clear();
    conversationState.value = ConversationState.listening;
    smartSuggestions.assignAll(_defaultSuggestions);
    _clearRecoveredView();
    recoveryNotice.value = null;
    _lastInsightsRunAt = null;
    _lastInsightsMessageCount = 0;
    _lastSuggestionsRunAt = null;
    _lastSuggestionsMessageCount = 0;
    _insightsInFlight = false;
    _suggestionsInFlight = false;
    _submissionInFlight = false;
    isRecoveringRequests.value = false;
    _planOpenInFlight = false;
    isProcessing.value = false;
    suggestionsLoading.value = false;
    isListening.value = false;
    voiceStatus.value = 'stopped';
    voiceErrorMessage.value = null;
    if (Get.isRegistered<ConversationListController>()) {
      ConversationListController.to.currentConversationId.value = null;
    }
    _hydrateConversationState();
  }

  void _onTextChanged() {
    hasInput.value = textController.text.trim().isNotEmpty;
  }

  ConversationInteractionPolicy get interactionPolicy {
    final lastBot = _lastBotMessage();
    return _interactionPolicyService.build(
      lastBotMessage: lastBot?.text ?? '',
      memorySnapshot: collectedData,
      hasPendingFinancialAction: lastBot != null &&
          !actionsAlreadyApplied(lastBot) &&
          actionsForMessage(lastBot).isNotEmpty,
    );
  }

  ClarificationQuestion? get activeClarification {
    if (messages.isEmpty ||
        isHydratingConversation.value ||
        conversationLoadUnavailable.value ||
        !messages.last.isBot ||
        actionsForMessage(messages.last).isNotEmpty) {
      return null;
    }
    final value = messages.last.resultData?['clarification'];
    if (value is! Map) return null;
    try {
      return ClarificationQuestion.fromJson(Map<String, dynamic>.from(value));
    } on FormatException {
      return null;
    }
  }

  Future<void> submitQuickReply(String reply) async {
    final memoryService = _memoryService;
    final generation = _conversationGeneration;
    await HapticFeedback.selectionClick();
    if (!_isMemoryOperationCurrent(memoryService, generation)) return;
    await handleUserInput(reply);
  }

  Future<void> submitClarificationAnswer(
      ChatMessage source, ClarificationQuestion question, String answer) async {
    if (messages.isEmpty ||
        messages.last.storageId != source.storageId ||
        !source.isBot ||
        source.resultData?['clarification'] is! Map ||
        source.resultData!['clarification']['field'] != question.field ||
        isProcessing.value ||
        _submissionInFlight ||
        answer.trim().isEmpty) {
      return;
    }
    // The answer travels through the same latest-user-input path as typing in
    // the composer; previous choices never replace a later submitted answer.
    await handleUserInput(answer.trim());
  }

  void prefillQuickReply(String reply) {
    if (isProcessing.value || _submissionInFlight) return;
    cancelVoiceForManualAnswer();
    HapticFeedback.lightImpact();
    textController.value = TextEditingValue(
      text: reply,
      selection: TextSelection.collapsed(offset: reply.length),
    );
    inputFocusNode.requestFocus();
    CommonUtils.showCommonToast(
      'Edit before sending',
      'The reply is in the message box and has not been sent.',
    );
  }

  Future<void> toggleVoiceInput() async {
    if (isProcessing.value) return;
    if (isListening.value) {
      await stopVoiceInput();
    } else {
      await startVoiceInput();
    }
  }

  Future<void> startVoiceInput() {
    if (isProcessing.value ||
        _submissionInFlight ||
        isHydratingConversation.value ||
        conversationLoadUnavailable.value ||
        isListening.value) {
      return Future<void>.value();
    }
    if (_pendingVoiceGeneration == _voiceGeneration &&
        _pendingVoiceStart != null) {
      return _pendingVoiceStart!;
    }
    final memoryService = _memoryService;
    if (!_isMemorySessionCurrent(memoryService)) return Future<void>.value();
    final conversationGeneration = _conversationGeneration;
    final voiceGeneration = ++_voiceGeneration;
    _voiceNeedsCancel = true;
    bool isCurrent() =>
        voiceGeneration == _voiceGeneration &&
        _isMemoryOperationCurrent(memoryService, conversationGeneration);
    voiceErrorMessage.value = null;
    final operation =
        (_voiceOperations ?? Future<void>.value()).then((_) async {
      if (!isCurrent()) return;
      try {
        void onStatus(String status) {
          if (!isCurrent()) return;
          voiceStatus.value = status;
          if (status == 'notListening' || status == 'done') {
            isListening.value = false;
          }
        }

        // initialize returns early on subsequent sessions in speech_to_text.
        _speechToText.statusListener = onStatus;
        _speechToText.errorListener = (error) {
          if (!isCurrent()) return;
          unawaited(stopVoiceInput());
          voiceStatus.value = error.errorMsg;
          isListening.value = false;
          final permissionBlocked =
              error.errorMsg.toLowerCase().contains('permission');
          voiceErrorMessage.value = permissionBlocked
              ? 'Microphone or speech permission is blocked. You can keep '
                  'typing, or enable it in device settings.'
              : error.errorMsg;
        };
        final available = await _speechToText.initialize(
          onStatus: _speechToText.statusListener,
          onError: _speechToText.errorListener,
          options: [stt.SpeechToText.androidNoBluetooth],
        );
        if (!isCurrent()) return;

        final hasPermission = await _speechToText.hasPermission;
        if (!isCurrent()) return;
        if (!available || !hasPermission) {
          isListening.value = false;
          voiceErrorMessage.value = hasPermission
              ? 'Speech recognition is not available on this device. You can '
                  'keep typing instead.'
              : 'Microphone or speech permission is blocked. You can keep '
                  'typing, or enable it in device settings.';
          return;
        }

        isListening.value = true;
        voiceStatus.value = 'listening';

        await _speechToText.listen(
          listenOptions: stt.SpeechListenOptions(
            listenMode: stt.ListenMode.dictation,
            partialResults: true,
            // Keep native cancellation on the same serialized operation tail.
            cancelOnError: false,
          ),
          onResult: (result) {
            if (!isCurrent()) return;
            final recognized = result.recognizedWords;
            if (recognized.trim().isEmpty) return;

            textController.value = textController.value.copyWith(
              text: recognized,
              selection: TextSelection.collapsed(offset: recognized.length),
            );
          },
        );
      } catch (e) {
        if (!isCurrent()) return;
        isListening.value = false;
        voiceErrorMessage.value =
            'Unable to start voice dictation. You can keep typing instead.';
        CommonUtils.printLog('Voice input start failed: $e');
      }
    });
    _voiceOperations = operation;
    _pendingVoiceGeneration = voiceGeneration;
    _pendingVoiceStart = operation;
    operation.whenComplete(() {
      if (identical(_pendingVoiceStart, operation)) {
        _pendingVoiceStart = null;
        _pendingVoiceGeneration = null;
      }
    });
    return operation;
  }

  /// Manual selection or editing wins synchronously over pending dictation.
  void cancelVoiceForManualAnswer() {
    unawaited(stopVoiceInput());
  }

  Future<void> stopVoiceInput() {
    final shouldCancel = _voiceNeedsCancel;
    _voiceNeedsCancel = false;
    _voiceGeneration++;
    isListening.value = false;
    voiceStatus.value = 'stopped';
    if (!shouldCancel) return _voiceOperations ?? Future<void>.value();
    final operation =
        (_voiceOperations ?? Future<void>.value()).then((_) async {
      try {
        // Cancel discards final callbacks that could replace an explicit draft.
        await _speechToText.cancel();
      } catch (_) {
        // Local generation fencing remains effective if native cancellation fails.
      }
    });
    _voiceOperations = operation;
    return operation;
  }

  void _hydrateConversationState() {
    final flow = FlowDiagnostics('conversation.hydrate');
    final memoryService = _memoryService;
    final generation = _conversationGeneration;
    isHydratingConversation.value = true;
    Future.microtask(() async {
      if (!_isMemoryOperationCurrent(memoryService, generation)) {
        flow.event('session_stale');
        return;
      }
      try {
        final memory = await memoryService.hydrate();
        flow.event(memory.isEmpty ? 'memory_empty' : 'memory_read');
        if (!_isMemoryOperationCurrent(memoryService, generation)) return;
        if (memory.isNotEmpty) {
          collectedData.assignAll(memory);
        }

        final transcriptJson = await memoryService.hydrateTranscript();
        if (!_isMemoryOperationCurrent(memoryService, generation)) return;
        final restored = _tryParseTranscript(transcriptJson);
        flow.event(restored.isEmpty ? 'transcript_empty' : 'transcript_parsed');
        final savedBinding = memory['_conversationBinding'];
        final currentUid = FirebaseController.to.firebaseUser.value?.uid;
        if (savedBinding is Map &&
            savedBinding['ownerUid'] == currentUid &&
            savedBinding['conversationId'] is String &&
            (savedBinding['conversationId'] as String).isNotEmpty) {
          _savedConversationId = savedBinding['conversationId'] as String;
          _conversationCreationPending =
              savedBinding['creationPending'] == true;
          if (Get.isRegistered<ConversationListController>()) {
            ConversationListController.to.currentConversationId.value =
                _savedConversationId;
          }
          final pending = memory['_pendingChatMessages'];
          if (pending is List) {
            for (final row in pending.whereType<Map>()) {
              _retainPendingSource(Map<String, dynamic>.from(row));
            }
          }
        }
        if (restored.isEmpty &&
            savedBinding is Map &&
            savedBinding['ownerUid'] == currentUid &&
            savedBinding['conversationId'] is String &&
            (savedBinding['conversationId'] as String).isNotEmpty &&
            savedBinding['creationPending'] != true &&
            (memory['_pendingChatMessages'] == null ||
                (memory['_pendingChatMessages'] is List &&
                    (memory['_pendingChatMessages'] as List).isEmpty)) &&
            Get.isRegistered<ConversationListController>()) {
          await loadConversation(savedBinding['conversationId'] as String);
          return;
        }
        if (restored.isNotEmpty) {
          final acknowledged = await _overlayAcknowledgedActions(restored,
              stillCurrent: () =>
                  _isMemoryOperationCurrent(memoryService, generation));
          if (!_isMemoryOperationCurrent(memoryService, generation)) return;
          messages.assignAll(acknowledged);
          flow.event('messages_restored');
          final binding = memory['_conversationBinding'];
          final uid = FirebaseController.to.firebaseUser.value?.uid;
          if (binding is Map &&
              binding['ownerUid'] == uid &&
              binding['conversationId'] is String &&
              (binding['conversationId'] as String).isNotEmpty) {
            _savedConversationId = binding['conversationId'] as String;
            _conversationCreationPending = binding['creationPending'] == true;
            if (Get.isRegistered<ConversationListController>()) {
              ConversationListController.to.currentConversationId.value =
                  _savedConversationId;
            }
          } else {
            final source = memory['_unboundConversationSource'];
            _unboundTranscriptSource = source is Map
                ? ChatMessage.fromMap(Map<String, dynamic>.from(source))
                : restored.last;
          }
          final pending = memory['_pendingChatMessages'];
          if (pending is List) {
            for (final row in pending.whereType<Map>()) {
              _retainPendingSource(Map<String, dynamic>.from(row));
            }
          }
          _scheduleMessageWrites();
          _restoreSavedPlans();
          _scrollToBottom();

          // If we have restored messages, user has engaged
          _hasUserEngaged = restored.any((msg) => !msg.isBot);
          isHydratingConversation.value = false;

          // Saved chips may refer to records deleted since this chat was saved.
          // Recompute locally against current owner data without a paid round.
          _scheduleSmartSuggestionsRefresh(allowModel: false, persist: true);
          await recoverPendingRequests();
          _consumeQueuedInitialPrompt();
          return;
        }
      } catch (e) {
        flow.event('failed', error: e);
        CommonUtils.printLog('Failed to load conversation memory: $e');
      }

      if (!_isMemoryOperationCurrent(memoryService, generation)) return;
      isHydratingConversation.value = false;
      flow.event('welcome_initialized');
      _initializeConversation();
      await recoverPendingRequests();
      _consumeQueuedInitialPrompt();
    });
  }

  Future<void> recoverPendingRequests({bool allowToolResume = true}) async {
    if (isRecoveringRequests.value) return;
    final memoryService = _memoryService;
    final recoveryGeneration = _conversationGeneration;
    isRecoveringRequests.value = true;
    try {
      await FirebaseController.to.initialize();
      if (!_isMemoryOperationCurrent(memoryService, recoveryGeneration)) return;
      recoveryNotice.value = null;
      _clearRecoveredView();
    } finally {
      if (_isMemorySessionCurrent(memoryService)) {
        isRecoveringRequests.value = false;
      }
    }
  }

  Future<void> dismissRecoveredResponse() async {
    if (!canViewRecoveredResponse) return;
    _clearRecoveredView();
    recoveryNotice.value = null;
  }

  void _clearRecoveredView() {
    _recoveredOwnerUid = null;
    recoveredResponseText.value = null;
    recoveredPlanHtml.value = null;
    recoveredActions.clear();
  }

  void viewRecoveredPlan() {
    final html = recoveredPlanHtml.value;
    if (html == null || !canViewRecoveredResponse) return;
    Get.to(() => PlanWebViewScreen(
          htmlContent: html,
          title: 'Recovered Sara plan',
        ));
  }

  List<ChatMessage> _tryParseTranscript(String raw) {
    if (raw.trim().isEmpty) return const <ChatMessage>[];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const <ChatMessage>[];

      final restored = <ChatMessage>[];
      for (final item in decoded) {
        if (item is! Map) continue;
        final map = Map<String, dynamic>.from(item);

        final text = (map['text'] ?? '').toString();
        if (text.trim().isEmpty) continue;

        final role = (map['role'] ?? '').toString();
        final isBot = role == 'bot';

        MessageType type = MessageType.text;
        final typeRaw = (map['type'] ?? '').toString();
        if (typeRaw.isNotEmpty) {
          try {
            type = MessageType.values.byName(typeRaw);
          } catch (_) {
            type = MessageType.text;
          }
        }

        DateTime? timestamp;
        final tsRaw = map['timestamp'];
        if (tsRaw is String && tsRaw.isNotEmpty) {
          try {
            timestamp = DateTime.parse(tsRaw);
          } catch (_) {
            timestamp = null;
          }
        }

        restored.add(
          ChatMessage(
            storageId: map['storageId'] as String?,
            text: text,
            isBot: isBot,
            type: type,
            resultData: map['resultData'] is Map
                ? Map<String, dynamic>.from(map['resultData'] as Map)
                : null,
            timestamp: timestamp,
          ),
        );
      }

      // Keep the chat lightweight on load.
      if (restored.length > 40) {
        return restored.sublist(restored.length - 40);
      }
      return restored;
    } catch (_) {
      return const <ChatMessage>[];
    }
  }

  void _initializeConversation() {
    final preferredName = _memoryService.guideProfile['preferred_name'];
    final greeting = preferredName == null ? 'Hi!' : 'Hi, $preferredName!';
    _addBotMessage(
      "$greeting I'm Sara — your calm, practical money companion from GoalX. "
      "Ask me to find your goals, accounts or activity, create a goal, or explain your settings. "
      "I can open the relevant page; proposed changes need Review & Apply before saving. "
      "I can remember preferences you explicitly share, and you can review or forget them anytime. "
      "My guidance is educational, not investment, tax, or legal advice, and GoalX never moves your money. What would you like help with?",
    );
    _scheduleSmartSuggestionsRefresh(allowModel: false);
  }

  bool get canRetrySavedRequest {
    if (isRecoveringRequests.value ||
        isHydratingConversation.value ||
        conversationLoadUnavailable.value ||
        isProcessing.value) {
      return false;
    }
    final turn = _savedToolTurn(_memoryService);
    if (turn == null) return false;
    final owner = FirebaseController.to.firebaseUser.value?.uid;
    final conversation = _savedConversationId;
    final source = _lastUserMessageId();
    return owner != null &&
        conversation != null &&
        source != null &&
        toolTurnCanRetry(turn,
            ownerUid: owner, conversationId: conversation, sourceKey: source);
  }

  @visibleForTesting
  static bool toolTurnCanRetry(
    SaraToolTurn turn, {
    required String ownerUid,
    required String conversationId,
    required String sourceKey,
  }) {
    if (!toolTurnMatchesSource(turn,
            ownerUid: ownerUid,
            conversationId: conversationId,
            sourceKey: sourceKey) ||
        turn.rounds.isEmpty) return false;
    final last = turn.rounds.last;
    if (last.rawResponse == null) return true;
    // A prompt-budget failure can occur between a completed read and creation
    // of the next round. Resume its journal without replaying the paid reads.
    final results = last.toolResults;
    return turn.rounds.length < SaraToolTurn.maxRounds &&
        isStrictNonfinancialToolResponse(last.rawResponse!) &&
        results != null &&
        results.isNotEmpty &&
        results.every((result) =>
            result['outcome'] == 'success' &&
            result['tool'] != 'open_app_destination');
  }

  Future<void> retrySavedRequest() async {
    if (_submissionInFlight || !canRetrySavedRequest) return;
    _submissionInFlight = true;
    final memory = _memoryService;
    final generation = _conversationGeneration;
    final owner = FirebaseController.to.firebaseUser.value!.uid;
    final conversation = _savedConversationId!;
    final source = _lastUserMessageId()!;
    bool current() =>
        _toolContextCurrent(memory, generation, owner, conversation, source);
    try {
      if (!await _confirmSaathiEligibility(owner, generation) || !current()) {
        return;
      }
      if (await _hasUnresolvedSaathiRequest(allowToolResume: false) ||
          !current() ||
          !canRetrySavedRequest) {
        return;
      }
      final turn = _savedToolTurn(memory)!;
      final snapshot = await SaraFinanceSnapshotStore.fromOpenHive()
          .capture(ownerUid: owner, conversationId: conversation);
      if (!current()) return;
      if (!toolTurnCanRestoreRegistry(turn,
          ownerUid: owner,
          conversationId: conversation,
          revision: snapshot.revision)) {
        recoveryNotice.value =
            'Your records changed since this request. Please ask again so Sara can use the current records.';
        return;
      }
      cancelVoiceForManualAnswer();
      inputFocusNode.unfocus();
      recoveryNotice.value = null;
      smartSuggestions.clear();
      suggestionsLoading.value = true;
      await _respondToUser(messages.lastWhere((m) => !m.isBot).text,
          requiredRetryTurn: turn);
    } catch (_) {
      if (current()) {
        recoveryNotice.value =
            'Could not resume this request. Your saved request has been kept.';
      }
    } finally {
      if (_isMemorySessionCurrent(memory)) _submissionInFlight = false;
    }
  }

  Future<void> handleUserInput(String rawInput) async {
    if (isHydratingConversation.value || conversationLoadUnavailable.value) {
      return;
    }
    final input = rawInput.trim();
    if (input.isEmpty) {
      CommonUtils.printLog('handleUserInput: Empty input, ignoring.');
      return;
    }
    if (isProcessing.value || _submissionInFlight) {
      CommonUtils.printLog(
          'handleUserInput: Already processing, ignoring duplicate request.');
      CommonUtils.showCommonToast('Please wait', 'Still thinking...');
      return;
    }

    cancelVoiceForManualAnswer();
    inputFocusNode.unfocus();
    if (_sensitiveDataDetector.containsSensitiveData(input)) {
      textController.clear();
      _addBotMessage(
        'For your privacy, remove PAN, Aadhaar, bank or card numbers, phone numbers, OTPs, PINs, and passwords. I did not send or save that message. Share only approximate amounts and non-identifying details.',
      );
      return;
    }

    _submissionInFlight = true;
    final memoryService = _memoryService;
    final generation = _conversationGeneration;

    try {
      responseStage.value = 'Preparing your reply…';
      responseDraft.value = '';
      await FirebaseController.to.initialize();
      if (!_isMemoryOperationCurrent(memoryService, generation)) return;
      final ownerUid = FirebaseController.to.firebaseUser.value?.uid;
      final lastBot = _lastBotMessage();
      final plainNavigationAllowed = activeClarification == null &&
          (lastBot == null || actionsForMessage(lastBot).isEmpty);
      final openAccounts = RegExp(
                  r'^(?:show|list|open)(?: me)? my accounts?[.!?]?$',
                  caseSensitive: false)
              .hasMatch(input) &&
          plainNavigationAllowed;
      final openGoals = RegExp(r'^(?:show|list|open)(?: me)? my goals?[.!?]?$',
                  caseSensitive: false)
              .hasMatch(input) &&
          plainNavigationAllowed;
      // Opening an existing app page is not AI guidance.
      if (!openAccounts &&
          !openGoals &&
          !await _confirmSaathiEligibility(ownerUid, generation)) {
        return;
      }
      if (await _hasUnresolvedSaathiRequest(allowToolResume: false)) return;
      if (!_isSubmissionCurrent(ownerUid, generation)) return;
      if (isListening.value) {
        await stopVoiceInput();
        if (!_isSubmissionCurrent(ownerUid, generation)) return;
      }

      // Mark that user has engaged with the chatbot
      _hasUserEngaged = true;

      _addUserMessage(input);
      textController.clear();
      _scrollToBottom();

      // Clear suggestions and show loading state while waiting for bot response.
      // New suggestions will be generated based on the bot's next question.
      smartSuggestions.clear();
      suggestionsLoading.value = true;

      await _captureFactsFromUserInput(input);
      if (!_isSubmissionCurrent(ownerUid, generation)) return;

      await _persistHistorySnapshot();
      if (!_isSubmissionCurrent(ownerUid, generation)) return;
      // Plain record-list requests use existing screens without model rounds
      // or paid follow-up suggestions. History still uses its normal sinks.
      if (openAccounts || openGoals) {
        suggestionsLoading.value = false;
        final guard = FinanceOwnerGuard.instance;
        final epoch = guard.sessionEpoch;
        final label = openGoals ? 'goals' : 'accounts';
        if (ownerUid == null || !guard.isActiveFor(ownerUid)) {
          _addBotMessage('Your $label are still loading. Try again shortly.');
        } else {
          _addBotMessage(
              'Opening your $label on the ${openGoals ? 'Goals' : 'Accounts'} page.');
        }
        await _persistHistorySnapshot();
        bool current() =>
            _isSubmissionCurrent(ownerUid, generation) &&
            _isMemoryOperationCurrent(memoryService, generation) &&
            ownerUid != null &&
            guard.sessionEpoch == epoch &&
            guard.isActiveFor(ownerUid);
        if (current()) {
          if (openGoals) {
            SaraNavigation.openGoals(isCurrent: current);
          } else {
            SaraHomeNavigation.instance.open(SaraHomeDestination.accounts);
          }
        }
        return;
      }
      await _respondToUser(input);
    } finally {
      if (_isMemorySessionCurrent(memoryService)) {
        _submissionInFlight = false;
        responseStage.value = '';
        responseDraft.value = '';
      }
    }
  }

  Future<void> _captureFactsFromUserInput(String input) async {
    final timing = kIsWeb ? FlowDiagnostics('sara.fact_capture') : null;
    final memoryService = _memoryService;
    final generation = _conversationGeneration;
    if (!_isMemoryOperationCurrent(memoryService, generation)) return;
    try {
      final now = DateTime.now();
      final lastBotText = _lastBotMessageText();

      final updates = <String, dynamic>{};
      updates.addAll(
        _factsExtractor.extractFactsFromUserMessage(
          input,
          now: now,
        ),
      );
      updates.addAll(
        _financialFactsExtractor.extractFactsFromUserMessage(
          input,
          now: now,
          lastBotMessage: lastBotText,
        ),
      );

      final guidePreferences =
          _guidePreferencesExtractor.extractFromUserMessage(input);
      if (guidePreferences.isNotEmpty) {
        if (!await memoryService.saveGuidePreferences(guidePreferences)) return;
        timing?.event('preferences_saved');
        if (!_isMemoryOperationCurrent(memoryService, generation)) return;
      }

      if (updates.isEmpty) {
        collectedData.assignAll(memoryService.snapshot);
        timing?.event('no_fact_updates');
        return;
      }

      if (!await memoryService.persist(updates, conversationState.value)) {
        return;
      }
      timing?.event('facts_saved');
      if (!_isMemoryOperationCurrent(memoryService, generation)) return;
      collectedData.assignAll(memoryService.snapshot);
    } catch (e) {
      CommonUtils.printLog('Failed to extract/persist user facts: $e');
    }
  }

  void _scheduleSmartSuggestionsRefresh(
      {bool allowModel = true, bool? persist}) {
    final shouldPersist = persist ?? allowModel;
    if (activeClarification != null) {
      smartSuggestions.clear();
      suggestionsLoading.value = false;
      return;
    }
    final generation = _conversationGeneration;
    final memoryService = _memoryService;
    final ownerUid = FirebaseController.to.firebaseUser.value?.uid;
    Future.microtask(() async {
      if (!_isMemoryOperationCurrent(memoryService, generation)) return;
      if (_suggestionsInFlight) return;

      final now = DateTime.now();
      final lastRunAt = _lastSuggestionsRunAt;

      // AI suggestions have network latency; throttle to prevent excessive API calls.
      if (allowModel &&
          lastRunAt != null &&
          now.difference(lastRunAt) < const Duration(seconds: 1) &&
          messages.length == _lastSuggestionsMessageCount) {
        suggestionsLoading.value = false;
        return;
      }

      _suggestionsInFlight = true;
      suggestionsLoading.value = true;
      final stateRevision = _suggestionStateRevision;
      try {
        final lastBotMessage = _lastBotMessage();
        final lastBotText = lastBotMessage?.text.trim() ?? '';

        // Action proposals already have a deterministic Review & Apply path.
        // Generic chips can duplicate or contradict that pending action.
        if (lastBotMessage != null &&
            actionsForMessage(lastBotMessage).isNotEmpty) {
          smartSuggestions.clear();
          if (shouldPersist) await _persistHistorySnapshot();
          return;
        }

        final conversationKey = _savedConversationId ?? 'local_session';
        final hasGraphChips = SaraOnDeviceEngine.instance
            .suggestionsFor(conversationKey)
            .isNotEmpty;
        if (!lastBotText.contains('?') && !hasGraphChips) {
          smartSuggestions.clear();
          if (shouldPersist) await _persistHistorySnapshot();
          return;
        }

        var appState = const SuggestionAppState();
        if (ownerUid != null) {
          try {
            final snapshot = await SaraFinanceSnapshotStore.fromOpenHive()
                .capture(
                    ownerUid: ownerUid,
                    conversationId:
                        _savedConversationId ?? lastBotMessage!.storageId);
            appState = SuggestionAppState.fromSnapshot(snapshot);
          } catch (_) {
            // Loading/recovery is unknown state; never infer missing records.
          }
        }
        bool accept() =>
            _isMemoryOperationCurrent(memoryService, generation) &&
            FirebaseController.to.firebaseUser.value?.uid == ownerUid &&
            _suggestionStateRevision == stateRevision &&
            lastBotMessage?.storageId == _lastBotMessage()?.storageId &&
            !isProcessing.value &&
            activeClarification == null;
        if (!accept()) return;
        final suggestions = await _answerSuggestionService.buildSuggestions(
          lastBotMessage: lastBotText,
          sourceMessageId: lastBotMessage!.storageId,
          lastUserMessage: _lastUserMessageText(),
          memorySnapshot: memoryService.snapshot,
          appState: appState,
          allowModel: allowModel,
          shouldAcceptResult: accept,
          conversationKey: conversationKey,
        );

        if (!accept()) return;

        if (!_hasUserEngaged &&
            messages.length == 1 &&
            messages.first.isBot &&
            ((appState.goalCount ?? 0) > 0 || (appState.accountCount ?? 0) > 0)) {
          final merged = <String>[
            if (suggestions.contains('Show my goals') ||
                (appState.goalCount ?? 0) > 0)
              'Show my goals',
            if (suggestions.contains('Show my accounts') ||
                (appState.accountCount ?? 0) > 0)
              'Show my accounts',
            'Create a goal',
            'Show my goal preferences',
            ...suggestions,
          ];
          final deduped = <String>[];
          for (final item in merged) {
            if (!deduped.contains(item)) deduped.add(item);
          }
          smartSuggestions.assignAll(deduped);
        } else {
          smartSuggestions.assignAll(suggestions);
        }
        if (shouldPersist) await _persistHistorySnapshot();
      } catch (e) {
        CommonUtils.printLog('Failed to refresh smart suggestions: $e');
        if (!_isMemoryOperationCurrent(memoryService, generation)) return;
        smartSuggestions.clear();
      } finally {
        if (_isMemorySessionCurrent(memoryService)) {
          _suggestionsInFlight = false;
          suggestionsLoading.value = false;
          _lastSuggestionsRunAt = DateTime.now();
          _lastSuggestionsMessageCount = messages.length;
          if (stateRevision != _suggestionStateRevision &&
              !isProcessing.value) {
            _scheduleSmartSuggestionsRefresh(allowModel: false);
          }
        }
      }
    });
  }

  String _lastBotMessageText() {
    return _lastBotMessage()?.text.trim() ?? '';
  }

  ChatMessage? _lastBotMessage() {
    for (var i = messages.length - 1; i >= 0; i--) {
      final msg = messages[i];
      if (!msg.isBot) continue;
      final text = msg.text.trim();
      if (text.isEmpty) continue;
      return msg;
    }
    return null;
  }

  String _lastUserMessageText() {
    for (var i = messages.length - 1; i >= 0; i--) {
      final msg = messages[i];
      if (msg.isBot) continue;
      final text = msg.text.trim();
      if (text.isNotEmpty) return text;
    }
    return '';
  }

  String? _lastUserMessageId() {
    for (var i = messages.length - 1; i >= 0; i--) {
      if (!messages[i].isBot) return messages[i].storageId;
    }
    return null;
  }

  Future<void> requestFinalPlan() async {
    if (isProcessing.value || _submissionInFlight) return;
    final memoryService = _memoryService;
    final generation = _conversationGeneration;
    _submissionInFlight = true;
    try {
      await FirebaseController.to.initialize();
      if (!_isMemoryOperationCurrent(memoryService, generation)) return;
      final ownerUid = FirebaseController.to.firebaseUser.value?.uid;
      if (!await _confirmSaathiEligibility(ownerUid, generation)) return;
      if (await _hasUnresolvedSaathiRequest(allowToolResume: false)) return;
      if (!_isSubmissionCurrent(ownerUid, generation)) return;
      const triggerText = 'Please craft the detailed plan now.';
      _addUserMessage(triggerText);
      _scrollToBottom();
      await _persistHistorySnapshot();
      if (!_isSubmissionCurrent(ownerUid, generation)) return;
      await _respondToUser(triggerText, forcePlan: true);
    } finally {
      if (_isMemorySessionCurrent(memoryService)) {
        _submissionInFlight = false;
      }
    }
  }

  bool _isSubmissionCurrent(String? uid, int generation) =>
      _isMemoryOperationCurrent(_memoryService, generation) &&
      generation == _conversationGeneration &&
      FirebaseController.to.firebaseUser.value?.uid == uid;

  Future<bool> _confirmSaathiEligibility(String? uid, int generation) async {
    try {
      await SaathiEligibilityService.instance.ensureAdult(uid);
      return _isSubmissionCurrent(uid, generation);
    } catch (_) {
      if (_isSubmissionCurrent(uid, generation)) {
        CommonUtils.showCommonToast('Sara unavailable',
            'Please confirm you are 18 or older to use Sara guidance.');
      }
      return false;
    }
  }

  Future<bool> _hasUnresolvedSaathiRequest(
          {bool allowToolResume = true}) async =>
      false;

  Future<void> _respondToUser(String latestInput,
      {bool forcePlan = false,
      SaraToolTurn? requiredRetryTurn,
      SaathiGenerationResult? recoveredToolResult}) async {
    final timing = kIsWeb ? FlowDiagnostics('sara.turn_preparation') : null;
    final memoryService = _memoryService;
    final requestGeneration = _conversationGeneration;
    String? requestUid;
    try {
      isProcessing.value = true;
      responseStage.value = 'Preparing your reply…';
      responseDraft.value = '';
      conversationState.value = forcePlan
          ? ConversationState.finalizing
          : ConversationState.responding;

      // Rate limiting check (Loophole L6 mitigation)
      final rateLimitResult = _rateLimiter.checkRequest();
      if (!rateLimitResult.allowed) {
        _addBotMessage(rateLimitResult.reason ??
            'Please slow down. Try again in a moment.');
        conversationState.value = ConversationState.listening;
        return;
      }

      // A browser can restore this named route without visiting SplashScreen.
      // Wait for Firebase Auth persistence hydration before enforcing access.
      await FirebaseController.to.initialize();
      timing?.event('auth_ready');
      if (!_isMemoryOperationCurrent(memoryService, requestGeneration)) return;
      final user = FirebaseController.to.firebaseUser.value;
      requestUid = user?.uid;
      final canUseChatbot = ChatbotAccessPolicy.canUseChatbot(
        isReleaseMode: kReleaseMode,
        hasUser: user != null,
        isAnonymous: user?.isAnonymous ?? true,
      );

      if (!canUseChatbot) {
        _addBotMessage('Please sign in to continue with Sara.');

        final theme = Get.theme;
        Get.bottomSheet(
          const PremiumAuthGateSheet(
            title: 'Sign in to use Sara',
            subtitle:
                'Sign in to sync and back up your goals, accounts, and Sara conversations across devices.',
          ),
          isScrollControlled: true,
          backgroundColor: theme.colorScheme.surface,
          shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
          ),
        );
        conversationState.value = ConversationState.listening;
        return;
      }

      final sourceMessageId = _lastUserMessageId();
      if (sourceMessageId == null) {
        throw StateError('Sara AI could not identify this message.');
      }

      GeminiResponse response;
      try {
        final requestMemory = ConversationMemoryService.cloudCollectedData(
          _memoryService.snapshot,
        );
        // Private journals and retirement proofs never become provider context.
        requestMemory['goalxApp'] = {
          'available': false,
          'status': 'unavailable',
          'reason': 'financialRecordsNotReady',
        };
        SaraToolSession? toolSession;
        SaraToolTurn? toolTurn;
        SaraFinanceSnapshotStore? toolStore;
        try {
          if (user != null &&
              !user.isAnonymous &&
              Get.isRegistered<ConversationListController>()) {
            await _ensureConversationOrigin(
                memoryService, requestGeneration, user.uid);
            timing?.event('conversation_bound');
            final conversation = _savedConversationId!;
            bool current() => _toolContextCurrent(memoryService,
                requestGeneration, user.uid, conversation, sourceMessageId);
            if (!current()) throw StateError('This conversation changed.');
            await _persistHistorySnapshot();
            if (!current()) throw StateError('This conversation changed.');
            timing?.event('transcript_saved');
            final store = SaraFinanceSnapshotStore.fromOpenHive();
            toolStore = store;
            final prior = _saraToolSession;
            SaraFinanceSnapshot? fresh;
            // A new session captures after its recovery boundary. Only reuse
            // checks and the plan-only path need a separate snapshot here.
            if (forcePlan ||
                (prior != null && _saraToolSourceKey == sourceMessageId)) {
              fresh = await store.capture(
                  ownerUid: user.uid, conversationId: conversation);
              if (!current()) throw StateError('This conversation changed.');
            }
            if (!forcePlan) {
              if (prior != null &&
                  fresh != null &&
                  _saraToolSourceKey == sourceMessageId &&
                  prior.snapshot.ownerUid == fresh.ownerUid &&
                  prior.snapshot.conversationId == fresh.conversationId &&
                  prior.snapshot.sessionEpoch == fresh.sessionEpoch &&
                  prior.snapshot.revision == fresh.revision) {
                toolSession = prior;
              } else {
                prior?.close();
                _terminalNavigationPermits.clear();
                toolSession = await SaraToolSession.open(
                    store: store,
                    ownerUid: user.uid,
                    conversationId: conversation,
                    isContextCurrent: current,
                    navigate: (request, references, snapshot) async {
                      final result = await SaraNavigation(
                        snapshot: snapshot,
                        readTools: references,
                        refreshSnapshot: () => store.capture(
                            ownerUid: user.uid, conversationId: conversation),
                        isCurrent: (checked) =>
                            current() &&
                            checked.ownerUid == user.uid &&
                            checked.conversationId == conversation &&
                            checked.sessionEpoch == store.guard.sessionEpoch,
                      ).open(request);
                      final active = _saraToolSession;
                      if (current() &&
                          active != null &&
                          identical(active.snapshot, snapshot) &&
                          request.tool == SaraToolName.openAppDestination &&
                          request.destination ==
                              SaraAppDestination.goalDetails &&
                          result.outcome == SaraToolOutcome.success &&
                          result.data?['navigationStatus'] == 'accepted' &&
                          result.data?['mayMaterializeOccurrences'] == true) {
                        _terminalNavigationPermits[request.requestId] = (
                          session: active,
                          source: sourceMessageId,
                          request: request,
                          result: result
                        );
                      }
                      return result;
                    });
                _saraToolSession = toolSession;
                _saraToolSourceKey = sourceMessageId;
              }
              final savedTurn = _savedToolTurn(memoryService);
              if (savedTurn != null &&
                  toolTurnCanRestoreRegistry(savedTurn,
                      ownerUid: user.uid,
                      conversationId: conversation,
                      revision: toolSession.snapshot.revision)) {
                toolTurn = savedTurn;
              }
            }
            final snapshot = toolSession?.snapshot ?? fresh!;
            requestMemory['goalxApp'] = await GoalXFinancialContextService(
                loadAccounts: () async => snapshot.accounts,
                loadGoals: () async => snapshot.goals,
                loadTransactions: () async => snapshot.transactions,
                loadOccurrences: () async => snapshot.occurrences,
                clock: () => snapshot.asOf).build(
                  namedRecordQuery: toolSession == null ? null : latestInput);
          }
        } catch (_) {
          toolSession?.close();
          toolSession = null;
          _saraToolSession = null;
          _saraToolSourceKey = null;
          CommonUtils.printLog('GoalX record queries are unavailable.');
        }
        if (requiredRetryTurn != null &&
            (toolSession == null ||
                toolTurn == null ||
                jsonEncode(toolTurn.toJson()) !=
                    jsonEncode(requiredRetryTurn.toJson()))) {
          recoveryNotice.value =
              'Your records changed since this request. Please ask again so Sara can use the current records.';
          suggestionsLoading.value = false;
          conversationState.value = ConversationState.listening;
          return;
        }
        if (!_isSaathiContextCurrent(requestUid, requestGeneration)) return;
        final activeSession = toolSession;
        timing?.event('tool_session_ready');
        final activeStore = toolStore;
        final conversation = _savedConversationId;
        response = await _chatService.generateResponse(
          history: messages.toList(),
          memorySnapshot: requestMemory,
          latestUserInput: latestInput,
          forceFinalPlan: forcePlan,
          sourceKey: sourceMessageId,
          toolSession: activeSession,
          toolTurn: toolTurn,
          recoveredToolResult: recoveredToolResult,
          onProgress: (stage, draft) {
            if (!_isSaathiContextCurrent(requestUid, requestGeneration) ||
                _lastUserMessageId() != sourceMessageId) {
              return;
            }
            final follow = scrollController.hasClients &&
                scrollController.position.extentAfter < 80;
            responseStage.value = switch (stage) {
              'generating' => 'Sara is drafting your reply…',
              'validating' => 'Checking your reply…',
              _ => 'Preparing your reply…',
            };
            if (draft != null) responseDraft.value = draft;
            if (follow) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (_isSaathiContextCurrent(requestUid, requestGeneration) &&
                    _lastUserMessageId() == sourceMessageId &&
                    scrollController.hasClients) {
                  scrollController
                      .jumpTo(scrollController.position.maxScrollExtent);
                }
              });
            }
          },
          onToolTurnChanged: switch ((
            activeSession,
            activeStore,
            conversation,
            requestUid,
          )) {
            (
              final session?,
              final store?,
              final conv?,
              final checkpointUid?,
            ) =>
              (turn) => _saveToolCheckpoint(
                  turn,
                  memoryService,
                  requestGeneration,
                  checkpointUid,
                  conv,
                  sourceMessageId,
                  session,
                  store),
            _ => null,
          },
        );
      } catch (e) {
        CommonUtils.printLog('Sara request failed (${e.runtimeType})');
        rethrow;
      }

      if (!_isSaathiContextCurrent(requestUid, requestGeneration)) return;

      // Record successful request for rate limiting
      timing?.event('response_validated');
      responseDraft.value = '';
      responseStage.value = 'Saving your reply…';
      _rateLimiter.recordRequest();

      final handledRequestIds = response.allRequestIds;

      final existingFinal = response.requestId == null
          ? -1
          : messages.indexWhere((message) =>
              requestIdsForMessage(message).contains(response.requestId));
      if (existingFinal >= 0) {
        // A local save can fail after publishing the in-memory message. A
        // recovered paid response must retain that proposal's execution origin.
        final replacement = messages[existingFinal].copyWith(resultData: {
          ...?messages[existingFinal].resultData,
          ..._responseProvenance(response, sourceKey: sourceMessageId),
        });
        messages[existingFinal] = replacement;
        _syncMessageToFirebase(replacement);
      } else if (response.mode == GeminiResponseMode.finalPlan &&
          response.hasHtml) {
        _presentFinalPlan(response, sourceKey: sourceMessageId);
        if (!_isSaathiContextCurrent(requestUid, requestGeneration)) return;
      } else {
        if (response.hasActions) {
          String? goalProposalMessageId;
          DateTime? goalProposalTimestamp;
          final goalProposals = <int, ReviewedGoalUpdate>{};
          final portableGoalProposals = <String, dynamic>{};
          GoalUpdateClarification? missing;
          ClarificationQuestion? invalidTransaction;
          for (var index = 0; index < response.actions.length; index++) {
            final action = response.actions[index];
            if (action.type == ChatbotActionType.addTransaction ||
                action.type == ChatbotActionType.updateTransaction &&
                    !isReviewedRecordAction(action)) {
              final session = _saraToolSession;
              if (session == null || !await session.validateCurrentSnapshot()) {
                throw StateError(
                    'Review this change using your current records.');
              }
              try {
                ChatbotActionEntityResolver.requireCurrentTransactionTargets(
                    actions: [action],
                    transactions: session.snapshot.transactions,
                    accounts: session.snapshot.accounts,
                    goals: session.snapshot.goals);
              } on StateError {
                invalidTransaction = const ClarificationQuestion(
                    prompt:
                        'I could not verify the saved records for that transaction. Nothing was changed. Which records would you like to view?',
                    field: 'recordSelection',
                    inputType: ClarificationInputType.choice,
                    options: [
                      ClarificationOption(
                          id: 'view_goals',
                          label: 'View my goals',
                          value:
                              'Show my saved goals so I can choose the goal to edit'),
                      ClarificationOption(
                          id: 'view_accounts',
                          label: 'View my accounts',
                          value:
                              'Show my accounts so I can find the activity to edit'),
                      ClarificationOption(
                          id: 'cancel_change',
                          label: 'Cancel change',
                          value: 'Cancel this change'),
                    ]);
                break;
              }
            }
            if (action.type != ChatbotActionType.updateGoal) continue;
            final session = _saraToolSession;
            if (!const [2, 3]
                    .contains(response.reviewedActionContractVersion) ||
                session == null) {
              throw StateError(
                  'Existing goal changes need current goal records.');
            }
            final turn = _savedToolTurn(memoryService);
            if (turn == null ||
                turn.sourceKey != sourceMessageId ||
                !const [2, 3].contains(turn.reviewedActionContractVersion) ||
                turn.rounds.isEmpty ||
                turn.rounds.last.requestId != response.requestId) {
              throw StateError(
                  'The original goal proposal could not be verified.');
            }
            late final ReviewedGoalUpdate update;
            try {
              update = await session.reviewGoalUpdate(action,
                  originalAsOf: turn.asOf);
            } on GoalUpdateClarification catch (question) {
              missing = question;
              break;
            }
            if (!_isSaathiContextCurrent(requestUid, requestGeneration)) return;
            goalProposals[index] = update;
          }
          if (missing != null || invalidTransaction != null) {
            final question = missing?.question ?? invalidTransaction!;
            _addBotMessage(question.prompt, resultData: {
              'clarification': question.toJson(),
              if (missing != null) 'goalUpdateClarification': missing.payload,
              ..._responseProvenance(response, sourceKey: sourceMessageId),
            });
          } else {
            if (goalProposals.isNotEmpty) {
              final conversation = _savedConversationId;
              final proposalOwner = requestUid;
              if (conversation == null ||
                  response.requestId == null ||
                  proposalOwner == null) {
                throw StateError(
                    'The original goal proposal is not bound to a conversation.');
              }
              goalProposalMessageId = ReviewedGoalUpdate.messageIdForResponse(
                  proposalOwner, conversation, response.requestId!);
              final origin = ReviewedActionOrigin(
                  ownerUid: proposalOwner,
                  conversationId: conversation,
                  messageStorageId: goalProposalMessageId);
              final receipts =
                  await ReviewedActionReceiptStore.forActiveSession();
              goalProposalTimestamp = await receipts.prepareGoalProposals(
                  origin: origin,
                  actions: response.actions,
                  updates: goalProposals,
                  isCurrent: () => _isSaathiContextCurrent(
                      proposalOwner, requestGeneration));
              for (final entry in goalProposals.entries) {
                final receipt = await receipts.read(origin, entry.key);
                if (!_isSaathiContextCurrent(proposalOwner, requestGeneration)) {
                  return;
                }
                final frozen = ReviewedGoalUpdate.fromStoredProposal(
                    proposal: receipt!.mutationPlan!,
                    snapshot: _saraToolSession!.snapshot,
                    action: response.actions[entry.key]);
                portableGoalProposals['${entry.key}'] =
                    frozen.portableProposal(origin, entry.key);
              }
              if (!_isSaathiContextCurrent(requestUid, requestGeneration)) {
                return;
              }
            }
            if (response.actions.any((action) =>
                action.type == ChatbotActionType.updatePreferences)) {
              final session = _saraToolSession;
              final conversation = _savedConversationId;
              final turn = _savedToolTurn(memoryService);
              final preferenceOwner = requestUid;
              if (response.actions.length != 1 ||
                  response.reviewedActionContractVersion != 3 ||
                  session == null ||
                  conversation == null ||
                  response.requestId == null ||
                  preferenceOwner == null ||
                  turn == null ||
                  turn.sourceKey != sourceMessageId ||
                  turn.reviewedActionContractVersion != 3 ||
                  turn.rounds.isEmpty ||
                  turn.rounds.last.requestId != response.requestId ||
                  !await session.validateCurrentSnapshot()) {
                throw StateError(
                    'Review settings using their current saved values.');
              }
              goalProposalMessageId = ReviewedGoalUpdate.messageIdForResponse(
                  preferenceOwner, conversation, response.requestId!);
              final origin = ReviewedActionOrigin(
                  ownerUid: preferenceOwner,
                  conversationId: conversation,
                  messageStorageId: goalProposalMessageId);
              final receipts =
                  await ReviewedActionReceiptStore.forActiveSession();
              await receipts.preparePreferenceProposal(
                  origin: origin,
                  action: response.actions.single,
                  isCurrent: () => _isSaathiContextCurrent(
                      preferenceOwner, requestGeneration));
              if (!_isSaathiContextCurrent(requestUid, requestGeneration)) {
                return;
              }
            }
            if (response.actions.any(isReviewedRecordAction)) {
              final session = _saraToolSession;
              final conversation = _savedConversationId;
              final turn = _savedToolTurn(memoryService);
              final recordOwner = requestUid;
              if (response.actions.length != 1 ||
                  response.reviewedActionContractVersion != 3 ||
                  session == null ||
                  conversation == null ||
                  response.requestId == null ||
                  recordOwner == null ||
                  turn == null ||
                  turn.sourceKey != sourceMessageId ||
                  turn.reviewedActionContractVersion != 3 ||
                  turn.rounds.isEmpty ||
                  turn.rounds.last.requestId != response.requestId) {
                throw StateError('This record proposal needs a current read.');
              }
              final update =
                  await session.reviewRecordUpdate(response.actions.single);
              goalProposalMessageId = ReviewedGoalUpdate.messageIdForResponse(
                  recordOwner, conversation, response.requestId!);
              final origin = ReviewedActionOrigin(
                  ownerUid: recordOwner,
                  conversationId: conversation,
                  messageStorageId: goalProposalMessageId);
              final receipts =
                  await ReviewedActionReceiptStore.forActiveSession();
              await receipts.prepareRecordProposal(
                  origin: origin,
                  action: response.actions.single,
                  update: update,
                  isCurrent: () =>
                      _isSaathiContextCurrent(recordOwner, requestGeneration));
              if (!_isSaathiContextCurrent(recordOwner, requestGeneration)) {
                return;
              }
            }
            _addBotMessage(
              response.message,
              storageId: goalProposalMessageId,
              timestamp: goalProposalTimestamp,
              resultData: {
                'actions': response.actions.map((a) => a.toJson()).toList(),
                'actionsApplied': false,
                // Older partial proposals have no durable execution history.
                // Recovery must separately establish this version's provenance.
                'reviewReceiptVersion': 1,
                if (portableGoalProposals.isNotEmpty)
                  'portableGoalProposals': portableGoalProposals,
                if (response.reviewedActionContractVersion != null)
                  'reviewedActionContractVersion':
                      response.reviewedActionContractVersion,
                ..._responseProvenance(response, sourceKey: sourceMessageId),
              },
            );
          }
        } else {
          _addBotMessage(
            response.message,
            resultData: {
              if (response.clarification != null)
                'clarification': response.clarification!.toJson(),
              ..._responseProvenance(response, sourceKey: sourceMessageId),
            },
          );
        }

        // Full transcript persistence below runs locally on-device.
        if (response.clarification == null && response.actions.isEmpty) {
          _scheduleInsightsUpdate();
        }
      }

      timing?.event('response_published');
      conversationState.value = ConversationState.listening;
      if (!_isSaathiContextCurrent(requestUid, requestGeneration)) return;
      final canSyncCloud = user != null && !user.isAnonymous;
      await _persistHistorySnapshot(
        replacementMemory: _saraToolSourceKey == sourceMessageId
            ? memoryService.snapshot
            : null,
        syncToCloud: canSyncCloud,
      );
      if (!_isSaathiContextCurrent(requestUid, requestGeneration)) return;
      if (canSyncCloud && _savedConversationId != null && handledRequestIds.isNotEmpty) {
        final durable = await _readDurableToolContext(memoryService, user.uid);
        if (!_isMemoryOperationCurrent(memoryService, requestGeneration) ||
            !_isSaathiContextCurrent(requestUid, requestGeneration)) {
          return;
        }
        if (durable?.userId != user.uid ||
            !requestIdsInTranscript(durable!.transcript)
                .containsAll(handledRequestIds)) {
          throw StateError(
              'The completed response could not be verified on this device.');
        }
      }

      if (!_isMemoryOperationCurrent(memoryService, requestGeneration)) return;
      // Update smart suggestions after the assistant response is added.
      _scheduleSmartSuggestionsRefresh();

      // Final plan is a good checkpoint to update insights (best-effort).
      if (forcePlan || response.mode == GeminiResponseMode.finalPlan) {
        _scheduleInsightsUpdate(force: true);
      }
    } catch (e) {
      if (!_isMemoryOperationCurrent(memoryService, requestGeneration)) return;
      if (!_isSaathiContextCurrent(requestUid, requestGeneration)) {
        return;
      }
      await _handleError(e);
    } finally {
      if (_isMemorySessionCurrent(memoryService)) {
        isProcessing.value = false;
        responseStage.value = '';
        responseDraft.value = '';
        timing?.event('processing_cleared');
        if (timing != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (_isMemoryOperationCurrent(memoryService, requestGeneration) &&
                !isProcessing.value) {
              // Frame completion is observable; it is not proof of screen pixels.
              timing.event('processing_cleared_frame');
            }
          });
        }
      }
    }
  }

  bool _isSaathiContextCurrent(String? uid, int generation) =>
      _isMemoryOperationCurrent(_memoryService, generation) &&
      generation == _conversationGeneration &&
      FirebaseController.to.firebaseUser.value?.uid == uid;

  @visibleForTesting
  static bool toolTurnMatchesSource(
    SaraToolTurn turn, {
    required String ownerUid,
    required String conversationId,
    required String sourceKey,
  }) =>
      turn.ownerUid == ownerUid &&
      turn.conversationId == conversationId &&
      turn.sourceKey == sourceKey;

  @visibleForTesting
  static bool toolTurnCanRestoreRegistry(
    SaraToolTurn turn, {
    required String ownerUid,
    required String conversationId,
    required String revision,
  }) =>
      turn.ownerUid == ownerUid &&
      turn.conversationId == conversationId &&
      turn.snapshotRevision == revision;

  @visibleForTesting
  static ConversationContext? readToolContextFromBox(
      Box<ConversationContext> box,
      {required String ownerUid,
      required String contextUuid,
      required int contextId}) {
    if (!box.isOpen) return null;
    final matches = box.values
        .where((context) =>
            context.userId == ownerUid &&
            context.uuid == contextUuid &&
            context.id == contextId)
        .toList();
    if (matches.length != 1) return null;
    final stored = matches.single;
    return ConversationContext.fromJson(stored.toJson())..id = stored.id;
  }

  Future<ConversationContext?> _readDurableToolContext(
      ConversationMemoryService memory, String owner) async {
    final expected = await memory.hydrateContext();
    if (!_isMemorySessionCurrent(memory) || expected?.userId != owner) {
      return null;
    }
    try {
      return await FinanceOwnerGuard.instance.runOwned(owner, () async {
        if (!_isMemorySessionCurrent(memory) ||
            !Hive.isBoxOpen(HiveBoxNames.conversations)) {
          return null;
        }
        return readToolContextFromBox(
            Hive.box<ConversationContext>(HiveBoxNames.conversations),
            ownerUid: owner,
            contextUuid: expected!.uuid,
            contextId: expected.id);
      });
    } catch (_) {
      return null;
    }
  }

  @visibleForTesting
  static bool toolPendingSourceMatches(
          String sourceKey, String pendingSource) =>
      pendingSource == sourceKey ||
      pendingSource == '$sourceKey:tool:1' ||
      pendingSource == '$sourceKey:tool:2';

  @visibleForTesting
  static bool isIntermediateToolResponse(String text) {
    try {
      final raw = jsonDecode(text);
      if (raw is! Map || raw['toolRequests'] == null) return false;
      final tools = raw['toolRequests'];
      return tools is! List || tools.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  @visibleForTesting
  static Set<String> requestIdsForMessage(ChatMessage message) {
    if (!message.isBot) return const {};
    return _requestIdsFromResultData(message.resultData);
  }

  static Set<String> _requestIdsFromResultData(Object? raw) {
    if (raw is! Map) return const {};
    final data = raw;
    final multiple = data['saathiRequestIds'];
    return {
      for (final value in [
        data['saathiRequestId'],
        if (multiple is List) ...multiple
      ])
        if (value is String && Uuid.isValidUUID(fromString: value)) value,
    };
  }

  @visibleForTesting
  static Set<String> requestIdsInTranscript(String transcript) {
    try {
      final rows = jsonDecode(transcript);
      if (rows is! List) return const {};
      return {
        for (final row in rows)
          if (row is Map &&
              (row['role'] != null
                  ? row['role'] == 'bot'
                  : row['isBot'] == true))
            ..._requestIdsFromResultData(row['resultData'])
      };
    } catch (_) {
      return const {};
    }
  }

  SaraToolTurn? _savedToolTurn(ConversationMemoryService memory) {
    try {
      final raw = memory.snapshot['_saraToolTurn'];
      return raw == null ? null : SaraToolTurn.fromJson(raw);
    } catch (_) {
      return null;
    }
  }

  bool _toolContextCurrent(ConversationMemoryService memory, int generation,
          String owner, String conversation, String source) =>
      _isMemoryOperationCurrent(memory, generation) &&
      _isSaathiContextCurrent(owner, generation) &&
      _savedConversationId == conversation &&
      Get.isRegistered<ConversationListController>() &&
      ConversationListController.to.currentConversationId.value ==
          conversation &&
      _lastUserMessageId() == source;

  Future<void> _saveToolCheckpoint(
      SaraToolTurn turn,
      ConversationMemoryService memory,
      int generation,
      String owner,
      String conversation,
      String source,
      SaraToolSession session,
      SaraFinanceSnapshotStore store) async {
    final timing = kIsWeb ? FlowDiagnostics('sara.tool_checkpoint') : null;
    bool current() =>
        _toolContextCurrent(memory, generation, owner, conversation, source);
    if (!current() ||
        !toolTurnMatchesSource(turn,
            ownerUid: owner, conversationId: conversation, sourceKey: source)) {
      throw StateError('This tool conversation changed.');
    }
    final terminalPermits = _terminalNavigationPermits.values
        .where((permit) =>
            identical(permit.session, session) &&
            permit.source == source &&
            turn.snapshotRevision == session.snapshot.revision &&
            terminalNavigationCheckpointMatches(
                turn, permit.request, permit.result))
        .toList();
    // Only an actually accepted, terminal navigation can change records through
    // the destination's existing lifecycle. This grants no further read turn.
    final terminalNavigation = terminalPermits.length == 1;
    Future<bool> sameRecords() async {
      if (terminalNavigation) {
        return current() &&
            identical(_saraToolSession, session) &&
            store.guard.sessionEpoch == session.snapshot.sessionEpoch;
      }
      final fresh =
          await store.capture(ownerUid: owner, conversationId: conversation);
      return current() &&
          fresh.sessionEpoch == session.snapshot.sessionEpoch &&
          fresh.revision == session.snapshot.revision &&
          turn.snapshotRevision == fresh.revision;
    }

    if (!await sameRecords()) throw StateError('Your records changed.');
    timing?.event('snapshot_verified');
    final saved = await memory.setSaraToolTurn(turn.toJson(),
        isCurrent: current, protectedSourceKeys: const {});
    if (!saved || !current()) {
      throw StateError('The tool request could not be saved.');
    }
    timing?.event('journal_saved');
    await _persistHistorySnapshot(replacementMemory: memory.snapshot);
    timing?.event('transcript_saved');
    if (!current()) throw StateError('This tool conversation changed.');
    final durable = await _readDurableToolContext(memory, owner);
    if (!current() ||
        durable == null ||
        durable.userId != owner ||
        jsonEncode(
                SaraToolTurn.fromJson(durable.collectedDataMap['_saraToolTurn'])
                    .toJson()) !=
            jsonEncode(turn.toJson())) {
      throw StateError(
          'The tool request could not be verified on this device.');
    }
    if (!await sameRecords()) throw StateError('Your records changed.');
    if (terminalNavigation) {
      _terminalNavigationPermits
          .remove(terminalPermits.single.request.requestId);
    }
  }

  @visibleForTesting
  static bool terminalNavigationCheckpointMatches(
      SaraToolTurn turn, SaraToolRequest request, SaraToolResult result) {
    try {
      if (request.tool != SaraToolName.openAppDestination ||
          request.destination != SaraAppDestination.goalDetails ||
          result.tool != request.tool ||
          result.requestId != request.requestId ||
          result.outcome != SaraToolOutcome.success ||
          result.data?['destination'] != 'goalDetails' ||
          result.data?['navigationStatus'] != 'accepted' ||
          result.data?['mayMaterializeOccurrences'] != true ||
          turn.rounds.isEmpty) {
        return false;
      }
      final last = turn.rounds.last;
      final raw = jsonDecode(last.rawResponse!);
      final requests = raw['toolRequests'];
      final results = last.toolResults;
      return requests is List &&
          requests.length == 1 &&
          results != null &&
          results.length == 1 &&
          jsonEncode(SaraToolRequest.fromJson(requests.single).toJson()) ==
              jsonEncode(request.toJson()) &&
          jsonEncode(SaraToolResult.fromJson(results.single).toJson()) ==
              jsonEncode(result.toJson());
    } catch (_) {
      return false;
    }
  }

  /// Classification only: callers still require a server-confirmed completed
  /// result and a verified durable retirement before acknowledging its ID.
  @visibleForTesting
  static bool isStrictNonfinancialToolResponse(String text) {
    try {
      final raw = jsonDecode(text);
      if (raw is! Map<String, dynamic> ||
          raw['mode'] != 'chat' ||
          raw['message'] is! String ||
          raw.keys.any((key) => !const {
                'mode',
                'message',
                'actions',
                'toolRequests',
                'clarification',
                'html'
              }.contains(key)) ||
          raw['clarification'] != null ||
          raw['html'] != null) {
        return false;
      }
      if (raw.containsKey('actions') &&
          (raw['actions'] is! List || (raw['actions'] as List).isNotEmpty)) {
        return false;
      }
      final tools = raw['toolRequests'];
      if (tools is! List || tools.isEmpty || tools.length > 2) return false;
      final requests = tools.map(SaraToolRequest.fromJson).toList();
      if (requests.map((request) => request.requestId).toSet().length !=
          requests.length) {
        return false;
      }
      if (requests.any(
              (request) => request.tool == SaraToolName.openAppDestination) &&
          requests.length != 1) {
        return false;
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  Map<String, dynamic> _responseProvenance(GeminiResponse response,
          {String? sourceKey}) =>
      {
        if (response.requestId != null) 'saathiRequestId': response.requestId,
        if (response.allRequestIds.isNotEmpty)
          'saathiRequestIds': response.allRequestIds,
        if (response.toolResults.isNotEmpty && sourceKey != null) ...{
          'saraToolSourceKey': sourceKey,
          'saraToolResults':
              response.toolResults.map((r) => r.toJson()).toList(),
        },
      };

  void _scheduleInsightsUpdate({bool force = false}) {
    final memoryService = _memoryService;
    final generation = _conversationGeneration;
    Future.microtask(() async {
      if (!_isMemoryOperationCurrent(memoryService, generation)) return;
      await _maybeUpdateInsights(force: force);
    });
  }

  Future<void> _maybeUpdateInsights({bool force = false}) async {
    final memoryService = _memoryService;
    final user = FirebaseController.to.firebaseUser.value;
    final expectedUid = user?.uid;
    final ownerUid = (user != null && !user.isAnonymous) ? user.uid : null;
    final generation = _conversationGeneration;

    if (_insightsInFlight) {
      return;
    }

    // Avoid spamming calls: require some conversation depth and throttle by time.
    if (messages.length < 6) {
      return;
    }

    final now = DateTime.now();
    final lastRun = _lastInsightsRunAt;
    if (!force && lastRun != null && now.difference(lastRun).inMinutes < 2) {
      return;
    }

    if (!force && _lastInsightsMessageCount == messages.length) {
      return;
    }

    _insightsInFlight = true;
    _lastInsightsRunAt = now;
    _lastInsightsMessageCount = messages.length;

    try {
      final context = await memoryService.hydrateContext();
      if (context == null) {
        return;
      }
      if (!_isSaathiContextCurrent(expectedUid, generation)) return;

      final insights = await _insightsService.buildInsights(
        context: context,
        transcript: messages.toList(growable: false),
        userId: ownerUid,
      );
      if (insights == null) {
        return;
      }

      if (!_isSaathiContextCurrent(expectedUid, generation)) return;

      if (!await memoryService.applyInsights(insights)) return;
      if (!_isMemoryOperationCurrent(memoryService, generation)) return;
      collectedData.assignAll(memoryService.snapshot);
    } catch (e) {
      CommonUtils.printLog('Conversation insights update failed: $e');
    } finally {
      if (_isMemorySessionCurrent(memoryService)) {
        _insightsInFlight = false;
      }
    }
  }

  void _presentFinalPlan(GeminiResponse response, {String? sourceKey}) {
    final validation = _htmlValidator.validate(response.html);
    if (validation.isValid) {
      final htmlId = _cachePlanHtml(validation.sanitizedHtml);
      _addPlanPreviewMessage(response.message, htmlId, response.modelUsed,
          requestId: response.requestId,
          provenance: _responseProvenance(response, sourceKey: sourceKey));
      return;
    }

    _addBotMessage(
      'I could not display the detailed plan safely. Here is the summary:\n'
      '${response.message}\n\n'
      'Ask me to create another plan if you want to retry.',
      resultData: {
        ..._responseProvenance(response, sourceKey: sourceKey),
      },
    );
  }

  Future<void> openPlanById(String htmlId, {String? title}) async {
    if (_planOpenInFlight) return;
    final message = messages.firstWhereOrNull((item) =>
        item.isBot &&
        item.type == MessageType.htmlPreview &&
        item.resultData?['htmlId'] == htmlId);
    if (message == null) return;
    final memoryService = _memoryService;
    final generation = _conversationGeneration;
    final owner = FirebaseController.to.firebaseUser.value?.uid;
    final conversation = Get.isRegistered<ConversationListController>()
        ? ConversationListController.to.currentConversationId.value
        : null;
    bool stillCurrent() =>
        _isMemoryOperationCurrent(memoryService, generation) &&
        FirebaseController.to.firebaseUser.value?.uid == owner &&
        (!Get.isRegistered<ConversationListController>() ||
            ConversationListController.to.currentConversationId.value ==
                conversation) &&
        messages.any((item) =>
            item.storageId == message.storageId &&
            item.resultData?['htmlId'] == htmlId);
    _planOpenInFlight = true;
    try {
      final html = _planHtmlCache[htmlId] ?? SavedPlanContent.read(message);
      if (!stillCurrent()) return;
      if (html == null) {
        CommonUtils.showCommonToast('Error', 'Plan is no longer available.');
        return;
      }
      _planHtmlCache[htmlId] = html;
      _latestHtmlId = htmlId;
      Get.to(() =>
          PlanWebViewScreen(htmlContent: html, title: title ?? 'Sara Plan'));
    } catch (_) {
      if (stillCurrent()) {
        CommonUtils.showCommonToast(
            'Error', 'Could not open the saved plan. Please try again.');
      }
    } finally {
      if (_isMemorySessionCurrent(memoryService)) {
        _planOpenInFlight = false;
      }
    }
  }

  String _cachePlanHtml(String html) {
    final id = DateTime.now().microsecondsSinceEpoch.toString();
    _planHtmlCache[id] = html;
    _latestHtmlId = id;
    return id;
  }

  void _restoreSavedPlans() {
    for (final message in messages) {
      final id = message.resultData?['htmlId'];
      final html = SavedPlanContent.read(message);
      if (id is String && id.isNotEmpty && html != null) {
        _planHtmlCache[id] = html;
        _latestHtmlId = id;
      }
    }
  }

  Future<void> _persistHistorySnapshot(
      {Map<String, dynamic>? replacementMemory,
      bool syncToCloud = true}) async {
    final memoryService = _memoryService;
    final generation = _conversationGeneration;
    if (!_isMemoryOperationCurrent(memoryService, generation)) return;
    final conversationId = Get.isRegistered<ConversationListController>()
        ? ConversationListController.to.currentConversationId.value
        : null;
    final transcriptPayload = <String, dynamic>{
      '_conversationBinding': _savedConversationId == null
          ? null
          : {
              'ownerUid': FirebaseController.to.firebaseUser.value?.uid,
              'conversationId': _savedConversationId,
              'creationPending': _conversationCreationPending,
            },
      '_pendingChatMessages':
          _pendingChatMessages.values.toList(growable: false),
      '_unboundConversationSource': _unboundTranscriptSource?.toMap(),
      'transcript': jsonEncode(
        messages.takeLast(20).map((m) {
          return {
            'role': m.isBot ? 'bot' : 'user',
            'storageId': m.storageId,
            'text': m.text,
            'type': m.type.name,
            if (m.resultData != null) 'resultData': m.resultData,
            'timestamp': m.timestamp.toIso8601String(),
          };
        }).toList(),
      ),
      // Persist current suggestions so they can be restored on app restart.
      '_smartSuggestions': smartSuggestions.toList(),
      '_smartSuggestionsForMessageId': _lastBotMessage()?.storageId,
      '_smartSuggestionsVersion': _smartSuggestionsVersion,
    };

    final saved = replacementMemory == null
        ? await memoryService.persist(
            transcriptPayload, conversationState.value, syncToCloud: false)
        : await memoryService.replaceConversation(
            {...replacementMemory, ...transcriptPayload},
            conversationState.value,
            isCurrent: () =>
                _isMemoryOperationCurrent(memoryService, generation) &&
                _savedConversationId == conversationId &&
                Get.isRegistered<ConversationListController>() &&
                ConversationListController.to.currentConversationId.value ==
                    conversationId);
    if (!saved) {
      throw StateError('The conversation could not be saved on this device.');
    }
    if (!_isMemoryOperationCurrent(memoryService, generation)) return;
    if (replacementMemory != null &&
        (_savedConversationId != conversationId ||
            !Get.isRegistered<ConversationListController>() ||
            ConversationListController.to.currentConversationId.value !=
                conversationId)) {
      return;
    }
    collectedData.assignAll(memoryService.snapshot);

    if (!syncToCloud) return;

    // Cloud acknowledgments must not keep the composer or local persistence busy.
    final snapshot =
        ConversationMemoryService.cloudCollectedData(memoryService.snapshot);
    memoryService.syncSnapshotToCloud().then((_) {
      if (!_isMemoryOperationCurrent(memoryService, generation) ||
          !Get.isRegistered<ConversationListController>()) {
        return;
      }
      final conversations = ConversationListController.to;
      if (conversations.currentConversationId.value != conversationId) return;
      conversations.saveMemoryToCurrentConversation(snapshot);
    });
  }

  /// Sync a message to Firebase conversation
  /// Auto-creates a conversation if one doesn't exist for logged-in users.
  /// Only syncs after user has actually engaged (sent their first message).
  void _syncMessageToFirebase(ChatMessage message) {
    if (!_hasUserEngaged ||
        !Get.isRegistered<ConversationListController>() ||
        !ConversationListController.to.isLoggedIn) {
      return;
    }
    // Capture an immutable pending source before later UI state changes.
    _retainPendingSource(message.toMap());
    _scheduleMessageWrites();
  }

  void _retainPendingSource(Map<String, dynamic> source) {
    final id = source['storageId'];
    if (id is! String || id.isEmpty) {
      throw StateError('The pending message has no stable identity.');
    }
    // UI deserialization substitutes fallback icons. The immutable journal
    // retains the original wire payload instead of serializing that UI copy.
    _pendingChatMessages[id] =
        jsonDecode(jsonEncode(source)) as Map<String, dynamic>;
  }

  void _resetMessagePersistence() {
    responseStage.value = '';
    responseDraft.value = '';
    _terminalNavigationPermits.clear();
    _saraToolSession?.close();
    _saraToolSession = null;
    _saraToolSourceKey = null;
    _savedConversationId = null;
    _conversationCreationPending = false;
    _unboundTranscriptSource = null;
    _pendingChatMessages.clear();
    _messageRetry?.cancel();
    _messageRetryAttempt = 0;
    // Old operations retain their captured generation and cannot change this one.
    _messageWrites = Future<void>.value();
    preparingReview.value = null;
    if (Get.isRegistered<ConversationListController>()) {
      ConversationListController.to.currentConversationId.value = null;
    }
  }

  void _scheduleMessageWrites() {
    if (_pendingChatMessages.isEmpty) return;
    _messageRetry?.cancel();
    final memoryService = _memoryService;
    final generation = _conversationGeneration;
    final uid = FirebaseController.to.firebaseUser.value?.uid;
    _messageWrites = _messageWrites.then((_) async {
      if (!_isMemoryOperationCurrent(memoryService, generation) ||
          uid == null ||
          _pendingChatMessages.isEmpty) {
        return;
      }
      await _persistHistorySnapshot();
      if (!_isMemoryOperationCurrent(memoryService, generation)) return;
      await _ensureConversationOrigin(memoryService, generation, uid);
      if (!_isMemoryOperationCurrent(memoryService, generation)) return;
      // Persist the origin and exact pending payloads before the first cloud write.
      await _persistHistorySnapshot();
      if (!_isMemoryOperationCurrent(memoryService, generation)) return;
      final source = PendingConversationPublication.fromLocal(
          ownerUid: uid,
          ownerEpoch: FinanceOwnerGuard.instance.sessionEpoch,
          data: memoryService.snapshot);
      if (source == null) {
        throw StateError('The pending conversation source is unavailable.');
      }
      final committed = await ConversationFirebaseService.instance
          .publishPendingTranscript(source, retryTransient: false);
      if (!committed || !_isMemoryOperationCurrent(memoryService, generation)) {
        return;
      }
      _conversationCreationPending = false;
      for (final message in source.messages) {
        _pendingChatMessages.remove(message['storageId']);
      }
      await _persistHistorySnapshot();
      _messageRetryAttempt = 0;
    }).catchError((Object error) {
      // Keep durable pending sources for automatic retry and Review preparation.
      CommonUtils.printLog(
          'Conversation save is pending: ${error.runtimeType}');
      if (_isMemoryOperationCurrent(memoryService, generation) &&
          _pendingChatMessages.isNotEmpty &&
          error is FirebaseException &&
          const {
            'unavailable',
            'deadline-exceeded',
            'aborted',
            'internal',
            'unknown',
            'resource-exhausted'
          }.contains(error.code)) {
        final seconds =
            _messageRetryAttempt < 4 ? 2 << _messageRetryAttempt++ : 30;
        _messageRetry = Timer(Duration(seconds: seconds), () {
          if (_isMemoryOperationCurrent(memoryService, generation)) {
            _scheduleMessageWrites();
          }
        });
      }
    });
  }

  Future<void> _ensureConversationOrigin(
      ConversationMemoryService memory, int generation, String uid) async {
    if (!_isMemoryOperationCurrent(memory, generation)) {
      throw StateError('The conversation changed.');
    }
    if (_savedConversationId != null) return;
    final legacySource = _unboundTranscriptSource;
    final selected = ConversationListController.to.currentConversationId.value;
    final id = legacySource == null
        ? (selected ?? const Uuid().v4())
        : await ConversationFirebaseService.instance
            .findReviewedConversation(uid, legacySource);
    if (!_isMemoryOperationCurrent(memory, generation)) {
      throw StateError('The conversation changed.');
    }
    _savedConversationId = id;
    _conversationCreationPending = legacySource == null && selected == null;
    _unboundTranscriptSource = null;
    ConversationListController.to.currentConversationId.value = id;
  }

  void _addUserMessage(String text) {
    final message = ChatMessage(text: text, isBot: false);
    messages.add(message);
    _syncMessageToFirebase(message);
  }

  void _addBotMessage(
    String text, {
    MessageType type = MessageType.text,
    List<ChatOption>? options,
    Map<String, dynamic>? resultData,
    String? storageId,
    DateTime? timestamp,
  }) {
    final message = ChatMessage(
      storageId: storageId,
      timestamp: timestamp,
      text: text,
      isBot: true,
      type: type,
      options: options,
      resultData: resultData,
    );
    messages.add(message);
    _syncMessageToFirebase(message);
    _scrollToBottom();
  }

  void _addPlanPreviewMessage(String summary, String htmlId, String modelUsed,
      {String? requestId, Map<String, dynamic> provenance = const {}}) {
    _addBotMessage(
      summary,
      type: MessageType.htmlPreview,
      resultData: {
        'htmlId': htmlId,
        'htmlContent': _planHtmlCache[htmlId],
        'model': modelUsed,
        'title': 'Personalized financial plan',
        if (requestId != null) 'saathiRequestId': requestId,
        ...provenance,
      },
    );
  }

  Future<void> _handleError(dynamic error) async {
    CommonUtils.printLog(
      'Sara request failed (${error.runtimeType})',
    );
    conversationState.value = ConversationState.listening;
    suggestionsLoading.value = false;
    smartSuggestions.clear();

    if (error is SaathiRequestStorageUnavailable) {
      recoveryNotice.value =
          'Make browser storage available before retrying this request.';
      _addBotMessage(
        'I stopped before sending another AI request because this browser could not save recovery information. Make browser storage available, then try again.',
      );
      await _persistHistorySnapshot();
      return;
    }
    if (error is SaathiRequestPending || error is SaathiIdentityChanged) {
      recoveryNotice.value =
          'Your previous Sara request needs a status check. Use Check status before asking again.';
      await _persistHistorySnapshot();
      return;
    }
    if (error is SaathiAllowanceExhausted ||
        error is SaathiAttemptLimitReached ||
        error is SaathiGenerationRateLimited) {
      _addBotMessage(
        'Sara is busy right now. Please wait a moment and try again.',
      );
      await _persistHistorySnapshot();
      return;
    }
    if (error is SaathiRequestTooExpensive) {
      _addBotMessage(
        canRetrySavedRequest
            ? 'I could not finish the saved lookup right now. Please ask again.'
            : 'This request is too large to process at once. Please ask about one goal or account at a time.',
      );
      await _persistHistorySnapshot();
      return;
    }
    if (error is SaathiRequestRefunded ||
        error is SaathiRequestNotFound ||
        error is SaathiRequestExpired ||
        error is SaathiRequestFailed) {
      _addBotMessage(
        'That Sara request did not complete. You can ask again.',
      );
      await _persistHistorySnapshot();
      return;
    }
    if (error is SaathiServiceUnavailable) {
      _addBotMessage(
        'Sara AI is unavailable right now. Please try again later.',
      );
      await _persistHistorySnapshot();
      return;
    }

    if (error is StateError) {
      final message = error.message;
      if (message.contains('Sara AI')) {
        _addBotMessage(message);
        await _persistHistorySnapshot();
        return;
      }
    }

    _addBotMessage(
      'I ran into a hiccup while thinking about that. Please rephrase your question or try again in a moment.',
    );
    await _persistHistorySnapshot();
  }

  void clearConversation() {
    _conversationGeneration++;
    _resetMessagePersistence();
    final memoryService = _memoryService;
    final generation = _conversationGeneration;
    messages.clear();
    _planHtmlCache.clear();
    _latestHtmlId = null;
    conversationState.value = ConversationState.listening;
    textController.clear();
    _hasUserEngaged = false; // Reset engagement flag

    smartSuggestions.assignAll(_defaultSuggestions);

    Future.microtask(() async {
      if (!_isMemoryOperationCurrent(memoryService, generation)) return;
      try {
        await memoryService.reset();
      } catch (_) {
        // Best-effort.
      }
    });
    _initializeConversation();
    CommonUtils.showCommonToast('Info', 'Conversation reset');
  }

  Map<String, String> get rememberedGuidePreferences =>
      Map<String, String>.unmodifiable(_memoryService.guideProfile);

  Future<void> forgetGuidePreferences() async {
    final memoryService = _memoryService;
    final generation = _conversationGeneration;
    if (!await memoryService.clearGuidePreferences()) return;
    if (!_isMemoryOperationCurrent(memoryService, generation)) return;
    collectedData.assignAll(memoryService.snapshot);
    CommonUtils.showCommonToast('Personalisation', 'Guide preferences cleared');
  }

  /// Start a new conversation (creates a new Firebase conversation if logged in)
  Future<void> startNewConversation() async {
    cancelVoiceForManualAnswer();
    _conversationGeneration++;
    _resetMessagePersistence();
    _memoryService.invalidate();
    final memoryService = _memoryService = ConversationMemoryService();
    final generation = _conversationGeneration;
    _submissionInFlight = false;
    _suggestionsInFlight = false;
    _insightsInFlight = false;
    isRecoveringRequests.value = false;
    isProcessing.value = false;
    suggestionsLoading.value = false;
    isHydratingConversation.value = true;
    conversationLoadUnavailable.value = false;
    recoveryNotice.value = null;
    // Clear local state first
    messages.clear();
    _planHtmlCache.clear();
    _latestHtmlId = null;
    conversationState.value = ConversationState.listening;
    textController.clear();
    smartSuggestions.assignAll(_defaultSuggestions);
    _hasUserEngaged = false; // Reset engagement flag for new conversation

    // Reset memory
    try {
      await memoryService.reset(syncToCloud: false);
    } catch (_) {}

    if (!_isMemoryOperationCurrent(memoryService, generation)) return;
    isHydratingConversation.value = false;
    unawaited(memoryService.syncSnapshotToCloud());
    // Don't create Firebase conversation yet - wait for first user message
    if (Get.isRegistered<ConversationListController>()) {
      final convController = Get.find<ConversationListController>();
      // Clear current conversation ID to start fresh
      convController.currentConversationId.value = null;
    }

    // Show welcome message
    _initializeConversation();
  }

  /// Forget local lookup recovery only after the conversation was deleted.
  Future<bool> forgetLocalSaraConversation(String conversationId) async {
    final memory = _memoryService;
    final generation = _conversationGeneration;
    final owner = FirebaseController.to.firebaseUser.value?.uid;
    if (owner == null) return false;
    bool current() =>
        _isMemoryOperationCurrent(memory, generation) &&
        _isSaathiContextCurrent(owner, generation);
    final wasSelected = _savedConversationId == conversationId;
    final forgotten = await memory.forgetSaraToolConversation(conversationId,
        isCurrent: current);
    if (!forgotten || !current()) return false;
    if (wasSelected && _savedConversationId == conversationId) {
      await startNewConversation();
    }
    return FirebaseController.to.firebaseUser.value?.uid == owner;
  }

  /// Load a conversation from Firebase by ID
  Future<void> loadConversation(String conversationId) async {
    final flow = FlowDiagnostics('conversation.select');
    cancelVoiceForManualAnswer();
    if (!Get.isRegistered<ConversationListController>() ||
        FirebaseController.to.firebaseUser.value?.uid == null) {
      return;
    }

    final generation = ++_conversationGeneration;
    isHydratingConversation.value = true;
    conversationLoadUnavailable.value = false;
    recoveryNotice.value = null;
    _resetMessagePersistence();
    _savedConversationId = conversationId;
    _memoryService.invalidate();
    final memoryService = _memoryService = ConversationMemoryService();
    final ownerUid = FirebaseController.to.firebaseUser.value?.uid;
    _submissionInFlight = false;
    _suggestionsInFlight = false;
    _insightsInFlight = false;
    isRecoveringRequests.value = false;
    isProcessing.value = false;
    suggestionsLoading.value = false;

    final convController = Get.find<ConversationListController>();
    bool stillCurrent() =>
        _isMemoryOperationCurrent(memoryService, generation) &&
        FirebaseController.to.firebaseUser.value?.uid == ownerUid &&
        Get.isRegistered<ConversationListController>() &&
        identical(convController, ConversationListController.to) &&
        _savedConversationId == conversationId &&
        convController.currentConversationId.value == conversationId;

    // Clear current state
    messages.clear();
    _planHtmlCache.clear();
    _latestHtmlId = null;
    conversationState.value = ConversationState.listening;
    textController.clear();
    smartSuggestions.assignAll(_defaultSuggestions);

    try {
      final loadedMessages =
          await convController.switchToConversation(conversationId);
      flow.event('messages_read');
      if (!stillCurrent()) return;
      if (loadedMessages.isEmpty) {
        // The API also returns [] for missing/unavailable sources. Retain the
        // durable binding, so a failed read cannot replace history with a greeting.
        _hasUserEngaged = false;
        conversationLoadUnavailable.value = true;
        recoveryNotice.value = 'Could not load this conversation.';
        return;
      }
      final acknowledged = await _overlayAcknowledgedActions(loadedMessages,
          stillCurrent: stillCurrent);
      flow.event('receipts_checked');
      if (!stillCurrent()) return;
      messages.assignAll(acknowledged);
      _restoreSavedPlans();
      _hasUserEngaged = loadedMessages.any((msg) => !msg.isBot);
      _scrollToBottom();
      final memory = await convController.getConversationMemory(conversationId);
      flow.event('memory_read');
      if (!stillCurrent()) return;
      smartSuggestions.clear();
      // Persist transcript, exact binding and memory together before enabling
      // answers. Question cards deliberately do not refresh smart suggestions.
      // Reading saved history must commit recovery state locally without
      // rewriting remote memory or moving an unchanged chat in the history list.
      await _persistHistorySnapshot(
          replacementMemory: memory ?? {}, syncToCloud: false);
      flow.event('local_committed');
      if (!stillCurrent()) return;
      _scheduleSmartSuggestionsRefresh(allowModel: false);
    } catch (_) {
      if (stillCurrent()) {
        conversationLoadUnavailable.value = true;
        recoveryNotice.value = 'Could not load this conversation.';
      }
    } finally {
      if (stillCurrent()) {
        isHydratingConversation.value = false;
        flow.event('ready');
      } else {
        flow.event('superseded');
      }
    }
  }

  Future<void> retryConversationLoad() async {
    final id = _savedConversationId;
    if (id == null ||
        isHydratingConversation.value ||
        !_isMemorySessionCurrent(_memoryService)) {
      return;
    }
    await loadConversation(id);
  }

  Future<void> exportPlan() async {
    if (_planHtmlCache.isEmpty) {
      _addBotMessage('Generate a plan first so I have something to export.');
      return;
    }

    final htmlId = _latestHtmlId ?? _planHtmlCache.keys.last;
    final html = _planHtmlCache[htmlId];
    if (html == null || html.trim().isEmpty) {
      _addBotMessage('Plan is no longer available. Please generate it again.');
      return;
    }

    if (kIsWeb) {
      _addBotMessage('Opening the plan. Use your browser to share or save it.');
      openPlanById(htmlId);
      return;
    }

    try {
      final dir = await getTemporaryDirectory();
      final safeTitle = 'goalx_ai_plan_$htmlId.html';
      final file = File('${dir.path}/$safeTitle');
      await file.writeAsString(html, flush: true);

      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(file.path)],
          text: 'Sara Plan',
        ),
      );
    } catch (e) {
      CommonUtils.printLog('Plan export/share failed: $e');
      CommonUtils.showCommonToast('Error', 'Could not export the plan.');
    }
  }

  List<ChatbotAction> actionsForMessage(ChatMessage message) {
    return indexedActionsForMessage(message)
        .map((entry) => entry.action)
        .toList(growable: false);
  }

  List<IndexedChatbotAction> indexedActionsForMessage(ChatMessage message) =>
      IndexedChatbotAction.parse(message.resultData?['actions']);

  bool actionsAlreadyApplied(ChatMessage message) {
    return message.resultData?['actionsApplied'] == true;
  }

  String? appliedActionViewLabel(ChatMessage message) {
    if (message.resultData?['reviewReceiptVersion'] != 1) return null;
    final kinds = actionsForMessage(message)
        .map((action) => ReviewedActionReceiptStore.viewTargetKind(action.type))
        .whereType<String>()
        .toList();
    if (kinds.isEmpty) return null;
    return kinds.length == 1
        ? (kinds.single == 'goal' ? 'View goal' : 'View account')
        : 'View changes';
  }

  Future<void> viewAppliedActionsForMessage(ChatMessage message) async {
    if (!actionsAlreadyApplied(message) ||
        message.resultData?['reviewReceiptVersion'] != 1) {
      return;
    }
    final uid = FirebaseController.to.firebaseUser.value?.uid;
    final conversationId = _savedConversationId;
    if (uid == null || conversationId == null) return;
    final generation = _conversationGeneration;
    final memory = _memoryService;
    final guard = FinanceOwnerGuard.instance;
    final epoch = guard.sessionEpoch;
    bool current() =>
        _isMemoryOperationCurrent(memory, generation) &&
        FirebaseController.to.firebaseUser.value?.uid == uid &&
        guard.activeOwnerUid == uid &&
        guard.sessionEpoch == epoch &&
        _savedConversationId == conversationId &&
        messages
                .where((row) =>
                    row.storageId == message.storageId &&
                    actionsAlreadyApplied(row))
                .length ==
            1;
    try {
      final origin = ReviewedActionOrigin(
          ownerUid: uid,
          conversationId: conversationId,
          messageStorageId: message.storageId);
      final entries = indexedActionsForMessage(message);
      final receipts = await ReviewedActionReceiptStore.forActiveSession();
      if (!current()) return;
      final local = await receipts.committedViewTargets(origin, entries);
      if (!current()) return;
      final targets = ReviewedActionReceiptStore.validatedViewTargets(
          origin,
          entries,
          local.isNotEmpty
              ? local
              : message.resultData?['appliedActionTargets']);
      if (targets.isEmpty) throw StateError('No saved target.');
      Map<String, dynamic>? target = targets.first;
      final store = SaraFinanceSnapshotStore.fromOpenHive();
      if (targets.length > 1) {
        final snapshot =
            await store.capture(ownerUid: uid, conversationId: conversationId);
        if (!current()) return;
        target = await Get.bottomSheet<Map<String, dynamic>>(SafeArea(
          child: Material(
              child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Padding(
                  padding: EdgeInsets.all(16), child: Text('View changes')),
              for (final item in targets)
                ListTile(
                  leading: Icon(item['kind'] == 'goal'
                      ? Icons.flag_outlined
                      : Icons.account_balance_outlined),
                  title: Text(
                      item['kind'] == 'goal' ? 'View goal' : 'View account'),
                  subtitle: Text(item['kind'] == 'goal'
                      ? snapshot.goals
                              .where((row) => row.uuid == item['uuid'])
                              .map((row) => row.title ?? 'Goal')
                              .firstOrNull ??
                          'Unavailable'
                      : snapshot.accounts
                              .where((row) => row.uuid == item['uuid'])
                              .map((row) => row.name)
                              .firstOrNull ??
                          'Unavailable'),
                  onTap: () => Get.back(result: item),
                ),
            ],
          )),
        ));
      }
      if (target == null || !current()) return;
      final fresh =
          await store.capture(ownerUid: uid, conversationId: conversationId);
      if (!current()) return;
      if (!SaraNavigation.openSavedItem(
          snapshot: fresh,
          kind: target['kind'] as String,
          uuid: target['uuid'] as String,
          isCurrent: current)) {
        throw StateError('Saved item unavailable.');
      }
    } catch (_) {
      if (current()) {
        CommonUtils.showCommonToast('Item unavailable',
            'This item may have been deleted or may still be syncing.');
      }
    }
  }

  Future<List<ChatMessage>> _overlayAcknowledgedActions(
      List<ChatMessage> transcript,
      {required bool Function() stillCurrent}) async {
    final uid = FirebaseController.to.firebaseUser.value?.uid;
    final conversationId = _savedConversationId;
    if (uid == null || conversationId == null || _conversationCreationPending) {
      return transcript;
    }
    bool current() =>
        stillCurrent() &&
        FirebaseController.to.firebaseUser.value?.uid == uid &&
        _savedConversationId == conversationId &&
        !_conversationCreationPending &&
        (!Get.isRegistered<ConversationListController>() ||
            ConversationListController.to.currentConversationId.value ==
                conversationId);
    final candidates = transcript.where((message) =>
        message.isBot &&
        !actionsAlreadyApplied(message) &&
        message.resultData?['reviewReceiptVersion'] == 1 &&
        indexedActionsForMessage(message).isNotEmpty &&
        transcript.where((row) => row.storageId == message.storageId).length ==
            1);
    if (candidates.isEmpty) return transcript;
    String snapshotOfTranscript() => jsonEncode(transcript
        .map((row) => {
              ...row.toMap(),
              'timestamp': row.timestamp.toIso8601String(),
            })
        .toList());
    final snapshot = snapshotOfTranscript();
    bool unchanged() => current() && snapshotOfTranscript() == snapshot;
    try {
      final flow = FlowDiagnostics('conversation.receipt_overlay');
      final store = await ReviewedActionReceiptStore.forActiveSession();
      flow.event('store_ready');
      if (!unchanged()) return transcript;
      // One lease covers the entire publication batch. Dataset replacement
      // cannot interleave receipt proofs from different finance generations.
      return await store.runExclusive(
          ReviewedActionOrigin(
              ownerUid: uid,
              conversationId: conversationId,
              messageStorageId: candidates.first.storageId), () async {
        flow.event('lease_admitted');
        final restored = List<ChatMessage>.of(transcript);
        for (var index = 0; index < restored.length; index++) {
          final message = restored[index];
          if (!unchanged()) return transcript;
          if (!candidates.contains(message)) continue;
          final entries = IndexedChatbotAction.parse(
              jsonDecode(jsonEncode(message.resultData!['actions'])));
          final origin = ReviewedActionOrigin(
              ownerUid: uid,
              conversationId: conversationId,
              messageStorageId: message.storageId);
          var applied = false;
          var needsAcknowledgment = false;
          try {
            final state = await store.reviewState(
                origin: origin,
                entries: entries,
                reviewedActionContractVersion: message
                    .resultData?['reviewedActionContractVersion'] as int?);
            if (!unchanged()) return transcript;
            applied = state.applied;
            needsAcknowledgment = state.needsAcknowledgment;
          } catch (_) {
            applied = false;
          }
          if (applied) {
            restored[index] = message.copyWith(resultData: {
              ...?message.resultData,
              'actionsApplied': true,
            });
            if (needsAcknowledgment) {
              _acknowledgeCommittedInBackground(message, origin);
            }
          }
        }
        return unchanged() ? restored : transcript;
      });
    } catch (_) {
      // Missing, invalidated or unverifiable proof must never imply Applied.
      return transcript;
    }
  }

  Future<void> reviewAndApplyActionsForMessage(ChatMessage message) async {
    if (preparingReview.value != null) return;
    final entries = IndexedChatbotAction.parse(
        jsonDecode(jsonEncode(message.resultData?['actions'])));
    if (entries.isEmpty) {
      return;
    }

    if (actionsAlreadyApplied(message)) {
      CommonUtils.showCommonToast(
          'Info', 'These actions have already been applied.');
      return;
    }
    if (message.resultData?['reviewReceiptVersion'] != 1) {
      CommonUtils.showCommonToast('New review needed',
          'Action history is unverified. Check your records, then request a new proposal.');
      return;
    }

    final uid = FirebaseController.to.firebaseUser.value?.uid;
    final conversations = Get.isRegistered<ConversationListController>()
        ? Get.find<ConversationListController>()
        : null;
    if (uid == null || conversations == null || !conversations.isLoggedIn) {
      CommonUtils.showCommonToast(
          'Sign in required', 'Sign in to create your goal.');
      return;
    }
    final generation = _conversationGeneration;
    final memory = _memoryService;
    final messageSnapshot = jsonEncode({
      ...message.toMap(),
      'timestamp': message.timestamp.toIso8601String(),
    });
    preparingReview.value = message.storageId;
    late final String conversationId;
    final goalUpdates = <int, ReviewedGoalUpdate>{};
    final preferenceUpdates = <int, ReviewedPreferenceUpdate>{};
    final recordUpdates = <int, ReviewedRecordUpdate>{};
    final alreadyAppliedActionIndices = <int>{};
    try {
      bool messageIsCurrent() {
        if (!_isMemoryOperationCurrent(memory, generation) ||
            FirebaseController.to.firebaseUser.value?.uid != uid ||
            (_savedConversationId != null &&
                conversations.currentConversationId.value !=
                    _savedConversationId)) {
          return false;
        }
        final matching = messages
            .where((item) => item.storageId == message.storageId)
            .toList();
        if (matching.length != 1) return false;
        if (jsonEncode({
              ...matching.single.toMap(),
              'timestamp': matching.single.timestamp.toIso8601String(),
            }) !=
            messageSnapshot) {
          return false;
        }
        final latest = indexedActionsForMessage(matching.single);
        return latest.length == entries.length &&
            List.generate(
                entries.length,
                (index) =>
                    latest[index].rawActionIndex ==
                        entries[index].rawActionIndex &&
                    ReviewedActionReceiptStore.hashAction(
                            latest[index].action) ==
                        ReviewedActionReceiptStore.hashAction(
                            entries[index].action)).every((same) => same);
      }

      final acknowledged = await _overlayAcknowledgedActions([message],
          stillCurrent: messageIsCurrent);
      if (!messageIsCurrent()) return;
      if (actionsAlreadyApplied(acknowledged.single)) {
        final index =
            messages.indexWhere((item) => item.storageId == message.storageId);
        messages[index] = acknowledged.single;
        return;
      }
      await _messageWrites;
      if (!messageIsCurrent()) return;
      await _ensureConversationOrigin(memory, generation, uid);
      if (!messageIsCurrent()) return;
      _scheduleMessageWrites();
      await _messageWrites;
      if (!messageIsCurrent()) return;
      conversationId = _savedConversationId!;
      final prepared = ReviewedActionOrigin(
          ownerUid: uid,
          conversationId: conversationId,
          messageStorageId: message.storageId);
      await conversations.verifyReviewedMessage(prepared, message);
      if (!messageIsCurrent()) return;
      await _persistHistorySnapshot();
      if (!messageIsCurrent()) return;
      final transactionEntries = entries
          .where((entry) =>
              entry.action.type == ChatbotActionType.addTransaction ||
              entry.action.type == ChatbotActionType.updateTransaction &&
                  !isReviewedRecordAction(entry.action))
          .toList();
      if (transactionEntries.isNotEmpty) {
        final receipts = await ReviewedActionReceiptStore.forActiveSession();
        final uncommitted = <ChatbotAction>[];
        for (final entry in transactionEntries) {
          final receipt = await receipts.read(prepared, entry.rawActionIndex);
          if (!messageIsCurrent()) return;
          if (receipt?.state != ReviewedActionState.committed) {
            uncommitted.add(entry.action);
          }
        }
        if (uncommitted.isNotEmpty) {
          final snapshot = await SaraFinanceSnapshotStore.fromOpenHive()
              .capture(ownerUid: uid, conversationId: conversationId);
          if (!messageIsCurrent()) return;
          ChatbotActionEntityResolver.requireCurrentTransactionTargets(
              actions: uncommitted, transactions: snapshot.transactions,
              accounts: snapshot.accounts, goals: snapshot.goals);
        }
        await _actionExecutor.prepareTransactionsForReview(
            entries: transactionEntries, origin: prepared,
            isCurrent: messageIsCurrent, receiptStore: receipts);
        if (!messageIsCurrent()) return;
      }
      final recordEntries = entries
          .where((entry) => isReviewedRecordAction(entry.action))
          .toList();
      if (recordEntries.isNotEmpty) {
        if (entries.length != 1 ||
            message.resultData?['reviewedActionContractVersion'] != 3) {
          throw StateError('This record proposal needs a new review.');
        }
        final entry = recordEntries.single;
        final receipts = await ReviewedActionReceiptStore.forActiveSession();
        final receipt = await receipts.read(prepared, entry.rawActionIndex);
        if (!messageIsCurrent()) return;
        if (receipt == null ||
            receipt.mutationPlan == null ||
            receipt.state == ReviewedActionState.invalidated ||
            receipt.payloadHash !=
                ReviewedActionReceiptStore.hashAction(entry.action)) {
          throw StateError(
              'The original record proposal could not be verified.');
        }
        if (receipt.state == ReviewedActionState.committed) {
          alreadyAppliedActionIndices.add(entry.rawActionIndex);
        } else {
          recordUpdates[entry.rawActionIndex] = ReviewedRecordUpdate.restore(
              plan: receipt.mutationPlan!,
              origin: prepared,
              action: entry.action);
        }
      }
      final preferenceEntries = entries
          .where((entry) =>
              entry.action.type == ChatbotActionType.updatePreferences)
          .toList();
      if (preferenceEntries.isNotEmpty) {
        if (entries.length != 1 ||
            message.resultData?['reviewedActionContractVersion'] != 3) {
          throw StateError('This settings proposal needs a new review.');
        }
        final entry = preferenceEntries.single;
        final receipts = await ReviewedActionReceiptStore.forActiveSession();
        final receipt = await receipts.read(prepared, entry.rawActionIndex);
        if (!messageIsCurrent()) return;
        if (receipt == null ||
            receipt.mutationPlan == null ||
            receipt.state == ReviewedActionState.invalidated ||
            receipt.payloadHash !=
                ReviewedActionReceiptStore.hashAction(entry.action)) {
          throw StateError(
              'The original settings proposal could not be verified.');
        }
        if (receipt.state == ReviewedActionState.committed) {
          alreadyAppliedActionIndices.add(entry.rawActionIndex);
        } else {
          final update = ReviewedPreferenceUpdate.restore(
              plan: receipt.mutationPlan!,
              action: entry.action,
              origin: prepared,
              rawActionIndex: entry.rawActionIndex);
          if (!update.matches(update.before) &&
              !(receipt.attemptStarted && update.matches(update.after))) {
            throw StateError(
                'Your settings changed. Ask Sara for a new review.');
          }
          preferenceUpdates[entry.rawActionIndex] = update;
        }
      }
      final goalEntries = entries
          .where((e) => e.action.type == ChatbotActionType.updateGoal)
          .toList();
      if (goalEntries.isNotEmpty) {
        if (!const [2, 3]
            .contains(message.resultData?['reviewedActionContractVersion'])) {
          throw StateError(
              'This existing goal proposal has no verified write contract.');
        }
        final receipts = await ReviewedActionReceiptStore.forActiveSession();
        if (!messageIsCurrent()) return;
        if (await receipts.hasCommittedReview(prepared, entries)) {
          if (!messageIsCurrent()) return;
          await _projectCommittedGoalReview(message, prepared);
          if (!_isMemoryOperationCurrent(memory, generation) ||
              FirebaseController.to.firebaseUser.value?.uid != uid ||
              _savedConversationId != conversationId) {
            return;
          }
          _acknowledgeCommittedInBackground(message, prepared);
          CommonUtils.showCommonToast(
              'Goal updated', 'Your reviewed changes are saved.');
          return;
        }
        final store = SaraFinanceSnapshotStore.fromOpenHive();
        await store.recoverReviewedGoalUpdates();
        if (!messageIsCurrent()) return;
        final snapshot =
            await store.capture(ownerUid: uid, conversationId: conversationId);
        if (!messageIsCurrent()) return;
        for (final entry in entries) {
          var receipt = await receipts.read(prepared, entry.rawActionIndex);
          if (!messageIsCurrent()) return;
          if (receipt != null &&
              (receipt.payloadHash !=
                      ReviewedActionReceiptStore.hashAction(entry.action) ||
                  receipt.state == ReviewedActionState.invalidated)) {
            throw StateError(
                'Ask Sara to refresh this proposal using your current records.');
          }
          if (receipt?.state == ReviewedActionState.committed) {
            alreadyAppliedActionIndices.add(entry.rawActionIndex);
            continue;
          }
          if (entry.action.type != ChatbotActionType.updateGoal) continue;
          final portable = message.resultData?['portableGoalProposals'];
          if (receipt?.mutationPlan == null && portable is Map &&
              portable['${entry.rawActionIndex}'] is Map) {
            final profile = Get.isRegistered<UserProfileController>()
                ? Get.find<UserProfileController>() : null;
            if (profile?.currentUserProfile.value?.firebaseUid != uid ||
                profile!.initialFinanceSyncState.value != InitialFinanceSyncState.idle ||
                profile.isSyncing.value) {
              throw StateError('Wait for your records to finish syncing, then reopen this review.');
            }
            final update = ReviewedGoalUpdate.fromPortableProposal(
                proposal: Map<String, dynamic>.from(portable['${entry.rawActionIndex}'] as Map),
                origin: prepared, rawActionIndex: entry.rawActionIndex,
                snapshot: snapshot, action: entry.action);
            receipt = await receipts.preparePortableGoalProposal(
                origin: prepared, rawActionIndex: entry.rawActionIndex,
                action: entry.action, update: update, isCurrent: messageIsCurrent);
            if (!messageIsCurrent()) return;
          }
          final proposal = receipt?.mutationPlan;
          if (receipt == null ||
              receipt.payloadHash !=
                  ReviewedActionReceiptStore.hashAction(entry.action) ||
              proposal == null ||
              receipt.state == ReviewedActionState.invalidated) {
            throw StateError(
                'Ask Sara to refresh this goal proposal using your current records.');
          }
          goalUpdates[entry.rawActionIndex] =
              ReviewedGoalUpdate.fromStoredProposal(
                  proposal: proposal, snapshot: snapshot, action: entry.action);
        }
      }
    } on StateError catch (error) {
      CommonUtils.showCommonToast(
          'Review your current records', error.message.toString());
      return;
    } catch (_) {
      CommonUtils.showCommonToast('Could not connect',
          'Check your connection and try reopening this review.');
      return;
    } finally {
      if (_isMemoryOperationCurrent(memory, generation)) {
        preparingReview.value = null;
      }
    }
    final origin = ReviewedActionOrigin(
        ownerUid: uid,
        conversationId: conversationId,
        messageStorageId: message.storageId);
    final reviewedMessage = message.copyWith(
        resultData:
            jsonDecode(jsonEncode(message.resultData)) as Map<String, dynamic>);
    bool originIsCurrent() {
      if (FirebaseController.to.firebaseUser.value?.uid != uid ||
          conversations.currentConversationId.value != conversationId) {
        return false;
      }
      final matching =
          messages.where((item) => item.storageId == origin.messageStorageId);
      if (matching.length != 1) return false;
      final current = indexedActionsForMessage(matching.single);
      return current.length == entries.length &&
          List.generate(
              entries.length,
              (index) =>
                  current[index].rawActionIndex ==
                      entries[index].rawActionIndex &&
                  ReviewedActionReceiptStore.hashAction(
                          current[index].action) ==
                      ReviewedActionReceiptStore.hashAction(
                          entries[index].action)).every((same) => same);
    }

    final ctx = Get.context;
    final theme = ctx != null && ctx.mounted ? Theme.of(ctx) : Get.theme;

    Get.bottomSheet(
      ActionReviewBottomSheet(
        goalUpdates: goalUpdates,
        preferenceUpdates: preferenceUpdates,
        recordUpdates: recordUpdates,
        alreadyAppliedActionIndices:
            Set.unmodifiable(alreadyAppliedActionIndices),
        actions: entries.map((entry) => entry.action).toList(growable: false),
        rawActionIndices: entries
            .map((entry) => entry.rawActionIndex)
            .toList(growable: false),
        onApply: () async {
          final applyFlow = FlowDiagnostics('review.apply');
          if (!originIsCurrent()) {
            throw StateError(
                'Reopen the original signed-in conversation to review its actions.');
          }
          applyFlow.event('message_verification_started');
          await conversations.verifyReviewedMessage(origin, reviewedMessage);
          applyFlow.event('message_verified');
          if (!originIsCurrent()) {
            throw StateError(
                'The review changed while verifying its original message. Nothing was applied.');
          }
          final projectsLocalCommit = entries.any((entry) =>
              entry.action.type == ChatbotActionType.updateGoal ||
              isReviewedRecordAction(entry.action) ||
              const {
                ChatbotActionType.updatePreferences,
                ChatbotActionType.updateAccount,
                ChatbotActionType.deleteTransaction
              }.contains(entry.action.type));
          final receipts = await ReviewedActionReceiptStore.forActiveSession();
          Future<ChatbotActionExecutionResult> executeAndProject() async {
            applyFlow.event('execution_started');
            final result = await _actionExecutor.executeReviewedBatch(
                entries: entries,
                origin: origin,
                receiptStore: receipts,
                goalUpdates: goalUpdates,
                preferenceUpdates: preferenceUpdates,
                recordUpdates: recordUpdates,
                isCurrent: originIsCurrent);
            if (!result.success) {
              applyFlow.event('execution_rejected');
              return result;
            }
            applyFlow.event('execution_committed');
            if (projectsLocalCommit) {
              await _projectCommittedGoalReview(reviewedMessage, origin);
              applyFlow.event('local_projection_updated');
            }
            return result;
          }

          // Publish durable local proof before the queued cloud uploader can
          // acquire the same lease. Server acknowledgment stays outside it.
          final result = projectsLocalCommit
              ? await receipts.runFinancialExclusive(origin, executeAndProject)
              : await executeAndProject();
          if (!result.success) return result;
          if (projectsLocalCommit) {
            _acknowledgeCommittedInBackground(reviewedMessage, origin);
            applyFlow.event('feedback_ready');
            return result;
          }
          try {
            applyFlow.event('acknowledgment_started');
            await _markActionsApplied(reviewedMessage, origin);
            applyFlow.event('acknowledgment_finished');
          } catch (_) {
            applyFlow.event('acknowledgment_pending');
            return ChatbotActionExecutionResult.failure(
                'Changes are saved. Finish saving the review to update this conversation.',
                details: result.details);
          }
          CommonUtils.showCommonToast('Success', result.message);
          applyFlow.event('feedback_ready');
          return result;
        },
      ),
      isScrollControlled: true,
      // The sheet owns dismissal of its exact route after successful completion.
      // Cancel/system back remain available before Apply; PopScope guards saves.
      isDismissible: false,
      enableDrag: false,
      backgroundColor: theme.colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
    );
  }

  Future<void> _projectCommittedGoalReview(
      ChatMessage message, ReviewedActionOrigin origin) async {
    final generation = _conversationGeneration;
    final snapshot = jsonEncode(message.toMap());
    bool current() {
      final matching =
          messages.where((row) => row.storageId == message.storageId).toList();
      return _conversationGeneration == generation &&
          FirebaseController.to.firebaseUser.value?.uid == origin.ownerUid &&
          _savedConversationId == origin.conversationId &&
          matching.length == 1 &&
          jsonEncode(matching.single.toMap()) == snapshot;
    }

    final projected =
        await _overlayAcknowledgedActions([message], stillCurrent: current);
    if (!current() || !actionsAlreadyApplied(projected.single)) return;
    final index =
        messages.indexWhere((row) => row.storageId == message.storageId);
    messages[index] = projected.single;
  }

  void _acknowledgeCommittedInBackground(
      ChatMessage message, ReviewedActionOrigin origin,
      {int attempt = 0}) {
    if (attempt > 3) return;
    final key = origin.operationId(0);
    if (_reviewAckRetries.containsKey(key)) return;
    final generation = _conversationGeneration;
    _reviewAckRetries[key] =
        Timer(Duration(seconds: attempt == 0 ? 0 : 2 * attempt), () async {
      _reviewAckRetries.remove(key);
      if (_conversationGeneration != generation ||
          FirebaseController.to.firebaseUser.value?.uid != origin.ownerUid ||
          _savedConversationId != origin.conversationId) {
        return;
      }
      try {
        await _markActionsApplied(message, origin);
      } catch (_) {
        if (_conversationGeneration == generation) {
          _acknowledgeCommittedInBackground(message, origin,
              attempt: attempt + 1);
        }
      }
    });
  }

  Future<void> _markActionsApplied(
      ChatMessage message, ReviewedActionOrigin origin) async {
    bool originIsCurrent() =>
        FirebaseController.to.firebaseUser.value?.uid == origin.ownerUid &&
        Get.isRegistered<ConversationListController>() &&
        Get.find<ConversationListController>().currentConversationId.value ==
            origin.conversationId;
    final receipts = await ReviewedActionReceiptStore.forActiveSession();
    await receipts.acknowledgeReview(
      origin: origin,
      entries: indexedActionsForMessage(message),
      saveMarker: () => Get.find<ConversationListController>()
          .markMessageActionsApplied(origin, message),
    );
    final viewTargets = await receipts.committedViewTargets(
        origin, indexedActionsForMessage(message));
    // The original cloud marker and local receipt are now durable even if a
    // different conversation is visible. Never replace that conversation's UI.
    if (!originIsCurrent()) return;
    final matching = messages
        .where((item) => item.storageId == origin.messageStorageId)
        .toList();
    if (matching.length != 1) {
      throw StateError('The originating review message is unavailable.');
    }
    final index = messages
        .indexWhere((item) => item.storageId == origin.messageStorageId);
    if (index == -1) {
      throw StateError('The originating review message is unavailable.');
    }
    final updatedMessage = messages[index].copyWith(resultData: {
      ...?messages[index].resultData,
      'actionsApplied': true,
      'appliedActionTargets': viewTargets,
    });
    messages[index] = updatedMessage;
    // The receipt and original conversation marker are the durable acknowledgment.
    // The owner-global memory snapshot can describe a different conversation;
    // do not send it through the mutable current-selection sync path here.
  }

  void _scrollToBottom() {
    final messageId = messages.isEmpty ? null : messages.last.storageId;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (messages.isEmpty || messages.last.storageId != messageId) return;
      if (scrollController.hasClients) {
        if (_revealTallClarification(messageId)) return;
        await scrollController.animateTo(
          scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
        );
        // A lazily built final card may only exist after reaching the end.
        if (_revealTallClarification(messageId)) return;
        if (scrollController.hasClients && messages.isNotEmpty &&
            messages.last.storageId == messageId &&
            scrollController.position.extentAfter > 1) {
          // Lazy variable-height rows can expand the extent during scrolling.
          await scrollController.animateTo(
            scrollController.position.maxScrollExtent,
            duration: const Duration(milliseconds: 250),
            curve: Curves.easeOut,
          );
          _revealTallClarification(messageId);
        }
      }
    });
  }

  bool _revealTallClarification(String? messageId) {
    if (!scrollController.hasClients ||
        messages.isEmpty || messages.last.storageId != messageId) {
      return false;
    }
    final context = clarificationAnchorKey.currentContext;
    final box = context?.findRenderObject();
    if (context == null || box is! RenderBox || !box.hasSize ||
        box.size.height <= scrollController.position.viewportDimension) {
      return false;
    }
    scrollController.position.ensureVisible(box, alignment: 0);
    return true;
  }

  @visibleForTesting
  void scrollLatestResponseForTesting() => _scrollToBottom();

  @override
  void onClose() {
    _suggestionStoreDebounce?.cancel();
    for (final subscription in _suggestionStoreSubscriptions) {
      unawaited(subscription.cancel());
    }
    for (final timer in _reviewAckRetries.values) {
      timer.cancel();
    }
    _reviewAckRetries.clear();
    _terminalNavigationPermits.clear();
    _saraToolSession?.close();
    _messageRetry?.cancel();
    unawaited(_memoryService.publishPendingTranscriptOnClose());
    _memoryService.invalidate();
    _conversationGeneration++;
    _recoveryAuthWorker?.dispose();
    stopVoiceInput();
    textController.removeListener(_onTextChanged);
    textController.dispose();
    inputFocusNode.dispose();
    scrollController.dispose();
    super.onClose();
  }
}

extension<T> on Iterable<T> {
  Iterable<T> takeLast(int count) {
    if (length <= count) {
      return this;
    }
    return skip(length - count);
  }
}
