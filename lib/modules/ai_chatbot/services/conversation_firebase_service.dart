import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:uuid/uuid.dart';
import 'package:goal_x/models/chat_message.dart';
import 'package:goal_x/modules/ai_chatbot/models/conversation.dart';
import 'package:goal_x/modules/ai_chatbot/models/chatbot_action.dart';
import 'package:goal_x/services/reviewed_action_receipt_store.dart';
import 'package:goal_x/services/finance_owner_guard.dart';
import 'package:goal_x/services/flow_diagnostics.dart';
import 'package:goal_x/services/firestore_error_code.dart'
    if (dart.library.js_interop) 'package:goal_x/services/firestore_error_code_web.dart';
import 'package:goal_x/utils/common_utils.dart';

/// An immutable copy of already-durable local message sources, never a new
/// conversation origin or a replacement for the pending journal.
class PendingConversationPublication {
  PendingConversationPublication._(this.ownerUid, this.conversationId,
      this.ownerEpoch, this.creationPending, this._messagesJson);

  final String ownerUid;
  final String conversationId;
  final int ownerEpoch;
  final bool creationPending;
  final String _messagesJson;

  List<Map<String, dynamic>> get messages => (jsonDecode(_messagesJson) as List)
      .map((row) => Map<String, dynamic>.from(row as Map))
      .toList(growable: false);

  String get signature => '$ownerUid/$conversationId/$ownerEpoch/'
      '$creationPending/${sha256.convert(utf8.encode(_messagesJson))}';

  static PendingConversationPublication? fromLocal({
    required String ownerUid,
    required int ownerEpoch,
    required Map<String, dynamic> data,
  }) {
    final binding = data['_conversationBinding'];
    final pending = data['_pendingChatMessages'];
    if (ownerUid.isEmpty ||
        binding is! Map ||
        binding['ownerUid'] != ownerUid ||
        binding['conversationId'] is! String ||
        (binding['conversationId'] as String).isEmpty ||
        (binding['conversationId'] as String).contains('/') ||
        binding['creationPending'] is! bool ||
        pending is! List ||
        pending.isEmpty) {
      return null;
    }
    final ids = <String>{};
    for (final row in pending) {
      if (row is! Map ||
          row['storageId'] is! String ||
          (row['storageId'] as String).isEmpty ||
          (row['storageId'] as String).contains('/') ||
          !ids.add(row['storageId'] as String) ||
          row['text'] is! String ||
          row['isBot'] is! bool ||
          row['timestamp'] is! int ||
          row['type'] is! int ||
          (row['type'] as int) < 0 ||
          (row['type'] as int) >= MessageType.values.length ||
          row.keys.any((key) => !const {
                'storageId',
                'text',
                'isBot',
                'type',
                'timestamp',
                'resultData',
                'options'
              }.contains(key))) {
        throw const FormatException('Invalid durable message source');
      }
      if ((row['resultData'] != null && row['resultData'] is! Map) ||
          (row['options'] != null &&
              (row['options'] is! List ||
                  (row['options'] as List).any((option) =>
                      option is! Map ||
                      option['text'] is! String ||
                      (option['icon'] != null && option['icon'] is! int) ||
                      (option['iconFontFamily'] != null &&
                          option['iconFontFamily'] is! String) ||
                      option.keys.any((key) => !const {
                            'text',
                            'icon',
                            'iconFontFamily'
                          }.contains(key)))))) {
        throw const FormatException('Invalid durable message payload');
      }
    }
    return PendingConversationPublication._(
        ownerUid,
        binding['conversationId'] as String,
        ownerEpoch,
        binding['creationPending'] as bool,
        jsonEncode(pending));
  }
}

class _PendingPublication {
  _PendingPublication(this.source);
  final PendingConversationPublication source;
  final flow = FlowDiagnostics('conversation.pending_publication');
  final cancelled = Completer<void>();
  late final Future<bool> future;

  bool get current =>
      !cancelled.isCompleted &&
      FirebaseAuth.instance.currentUser?.uid == source.ownerUid &&
      FinanceOwnerGuard.instance.isActiveFor(source.ownerUid) &&
      FinanceOwnerGuard.instance.sessionEpoch == source.ownerEpoch;
}

/// Firebase service for managing chat conversations.
/// Handles CRUD operations for conversations and messages in Firestore.
class ConversationFirebaseService {
  static final ConversationFirebaseService _instance =
      ConversationFirebaseService._internal();
  factory ConversationFirebaseService() => _instance;
  ConversationFirebaseService._internal();

  static ConversationFirebaseService get instance => _instance;

  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  final Map<String, _PendingPublication> _pendingPublications = {};
  final Set<(String, int, String)> _retiredPublications = {};

  /// Preserve callback failures across the web SDK's JS promise bridge so
  /// callers can distinguish transient reads from permanent validation errors.
  Future<T> _runTransaction<T>(Future<T> Function(Transaction) body) async {
    Object? callbackFailure;
    StackTrace? callbackStack;
    try {
      return await _firestore.runTransaction<T>((transaction) async {
        callbackFailure = null;
        callbackStack = null;
        try {
          return await body(transaction);
        } catch (error, stack) {
          callbackFailure = error;
          callbackStack = stack;
          rethrow;
        }
      });
    } catch (error, stack) {
      Error.throwWithStackTrace(
          callbackFailure ?? error, callbackStack ?? stack);
    }
  }

  /// Screen disposal may stop its local acknowledgments, but must not stop
  /// publication of a source already committed to the owner's local journal.
  Future<bool> publishPendingTranscript(PendingConversationPublication source,
      {bool retryTransient = true}) {
    if (_retiredPublications.contains(
        (source.ownerUid, source.ownerEpoch, source.conversationId))) {
      return Future<bool>.value(false);
    }
    // Foreground review must fail promptly offline, while detached handoffs
    // retain retries. Both jobs remain tracked for deletion cancellation.
    final key = '${source.signature}:$retryTransient';
    final existing = _pendingPublications[key];
    if (existing != null) return existing.future;
    final job = _PendingPublication(source);
    _pendingPublications[key] = job;
    return job.future = _publishPending(job, retryTransient).whenComplete(() {
      if (identical(_pendingPublications[key], job)) {
        _pendingPublications.remove(key);
      }
    });
  }

  Future<bool> _publishPending(
      _PendingPublication job, bool retryTransient) async {
    final source = job.source;
    final messages = source.messages;
    final parent =
        _conversationsRef(source.ownerUid).doc(source.conversationId);
    final created =
        Conversation.create(id: source.conversationId, userId: source.ownerUid);
    for (var offset = 0; offset < messages.length; offset += 100) {
      final batch = messages.skip(offset).take(100).toList(growable: false);
      var retry = 0;
      while (job.current) {
        try {
          job.flow.event('transaction_started');
          await _runTransaction((transaction) async {
            final refs = [
              for (final row in batch)
                _messagesRef(source.ownerUid, source.conversationId)
                    .doc(row['storageId'] as String)
            ];
            final docs = await Future.wait([
              transaction.get(parent),
              for (final ref in refs) transaction.get(ref),
            ]);
            if (!job.current) {
              throw StateError('The conversation account changed.');
            }
            final saved = docs.first;
            job.flow.event('documents_read');
            if ((!saved.exists && !source.creationPending) ||
                (saved.exists && saved.data()?['userId'] != source.ownerUid)) {
              throw StateError('The original conversation is unavailable.');
            }
            final missing = <int>[];
            for (var i = 0; i < batch.length; i++) {
              if (docs[i + 1].exists) {
                assertStoredPendingMessageMatches(
                    batch[i], docs[i + 1].data()!);
              } else {
                missing.add(i);
              }
            }
            if (missing.isEmpty) return;
            final updates = <String, dynamic>{
              if (!saved.exists) ...created.toFirestore(),
              'updatedAt': FieldValue.serverTimestamp(),
              'messageCount': saved.exists
                  ? FieldValue.increment(missing.length)
                  : missing.length,
            };
            var titleChosen = false;
            for (final i in missing) {
              final row = batch[i];
              if (row['isBot'] == false &&
                  (row['text'] as String).trim().isNotEmpty) {
                final text = row['text'] as String;
                updates['preview'] =
                    text.length > 100 ? '${text.substring(0, 97)}...' : text;
                if (!titleChosen &&
                    (!saved.exists ||
                        (saved.data()?['title'] == 'New Chat' &&
                            (saved.data()?['messageCount'] as num? ?? 0) <=
                                1))) {
                  updates['title'] = Conversation.generateTitle(text);
                  titleChosen = true;
                }
              }
              transaction.set(refs[i],
                  {...row, 'serverTimestamp': FieldValue.serverTimestamp()});
            }
            transaction.set(parent, updates, SetOptions(merge: true));
          });
          job.flow.event('committed');
          break;
        } catch (error) {
          if (!job.current) {
            job.flow.event('retired');
            return false;
          }
          final code = firestoreErrorCode(error);
          if (!retryTransient ||
              !const {
                'unavailable',
                'deadline-exceeded',
                'aborted',
                'internal',
                'unknown',
                'resource-exhausted'
              }.contains(code)) {
            rethrow;
          }
          job.flow.event('retrying', code: code);
          await Future.any<void>([
            Future<void>.delayed(
                Duration(seconds: retry < 4 ? 2 << retry++ : 30)),
            job.cancelled.future,
          ]);
        }
      }
      if (!job.current) return false;
    }
    return true;
  }

  Future<void> _cancelPendingPublications(String ownerUid,
      [String? conversationId]) async {
    if (conversationId != null) {
      _retiredPublications.add(
          (ownerUid, FinanceOwnerGuard.instance.sessionEpoch, conversationId));
    }
    final joining = <Future<void>>[];
    for (final job in _pendingPublications.values) {
      if (job.source.ownerUid == ownerUid &&
          (conversationId == null ||
              job.source.conversationId == conversationId)) {
        if (!job.cancelled.isCompleted) job.cancelled.complete();
        joining.add(job.future.then<void>((_) {}, onError: (Object _) {}));
        _retiredPublications.add((
          job.source.ownerUid,
          job.source.ownerEpoch,
          job.source.conversationId
        ));
      }
    }
    // Finish any already-submitted atomic commit before enumerating deletions.
    // Otherwise a late commit could leave new children outside that enumeration.
    await Future.wait(joining);
  }

  /// Collection reference for conversations
  CollectionReference<Map<String, dynamic>> _conversationsRef(String userId) {
    return _firestore
        .collection('users')
        .doc(userId)
        .collection('conversations');
  }

  /// Collection reference for messages within a conversation
  CollectionReference<Map<String, dynamic>> _messagesRef(
      String userId, String conversationId) {
    return _conversationsRef(userId).doc(conversationId).collection('messages');
  }

  // ============== CONVERSATION CRUD ==============

  /// Create a new conversation
  Future<Conversation> createConversation({
    required String userId,
    String? conversationId,
    String? title,
    Map<String, dynamic>? initialMemory,
  }) async {
    try {
      final docRef = _conversationsRef(userId).doc(conversationId);
      final conversation = Conversation.create(
        id: docRef.id,
        userId: userId,
        title: title,
      ).copyWith(memorySnapshot: initialMemory);

      return await _runTransaction((transaction) async {
        final existing = await transaction.get(docRef);
        if (FirebaseAuth.instance.currentUser?.uid != userId) {
          throw StateError('The conversation account changed.');
        }
        if (existing.exists) {
          if (existing.data()?['userId'] != userId) {
            throw StateError('The conversation owner does not match.');
          }
          return Conversation.fromFirestore(existing);
        }
        transaction.set(docRef, conversation.toFirestore());
        return conversation;
      });
    } catch (e) {
      CommonUtils.printLog('Failed to create conversation: $e');
      rethrow;
    }
  }

  /// Get a single conversation by ID
  Future<Conversation?> getConversation(
      String userId, String conversationId) async {
    try {
      final doc = await _conversationsRef(userId).doc(conversationId).get();
      if (!doc.exists) return null;
      return Conversation.fromFirestore(doc);
    } catch (e) {
      CommonUtils.printLog('Failed to get conversation: $e');
      return null;
    }
  }

  /// Get all conversations for a user (ordered by updatedAt descending)
  Future<List<Conversation>> getConversations(String userId,
      {bool includeArchived = false}) async {
    try {
      Query<Map<String, dynamic>> query = _conversationsRef(userId);

      // Apply filter first if needed
      if (!includeArchived) {
        query = query.where('isArchived', isEqualTo: false);
      }

      // Then apply ordering (requires composite index: isArchived + updatedAt)
      query = query.orderBy('updatedAt', descending: true);

      final snapshot = await query.get();
      return snapshot.docs
          .map((doc) => Conversation.fromFirestore(doc))
          .toList();
    } catch (e) {
      if (e.toString().contains('failed-precondition') ||
          e.toString().contains('index')) {
        CommonUtils.printLog(
            'Firestore index required. Deploy firestore.indexes.json or create index manually.');
      }
      CommonUtils.printLog('Failed to get conversations: $e');
      return [];
    }
  }

  /// Stream conversations for real-time updates
  /// Requires Firestore composite index: isArchived (ASC) + updatedAt (DESC)
  Stream<List<Conversation>> streamConversations(String userId,
      {bool includeArchived = false, int? limit}) {
    if (limit != null && limit < 1) {
      throw ArgumentError.value(limit, 'limit', 'Must be positive');
    }
    Query<Map<String, dynamic>> query = _conversationsRef(userId);

    // Apply filter first if needed
    if (!includeArchived) {
      query = query.where('isArchived', isEqualTo: false);
    }

    // Then apply ordering (requires composite index when combined with where clause)
    query = query.orderBy('updatedAt', descending: true);

    if (limit != null) query = query.limit(limit);

    return query.snapshots().map((snapshot) {
      return snapshot.docs
          .map((doc) => Conversation.fromFirestore(doc))
          .toList();
    }).handleError((error) {
      if (error.toString().contains('failed-precondition') ||
          error.toString().contains('index')) {
        CommonUtils.printLog(
            '❌ Firestore Index Error: Missing composite index for conversations query.');
        CommonUtils.printLog(
            '📋 Solution: Deploy firestore.indexes.json using Firebase CLI or create index via console.');
      }
      throw error; // Re-throw so caller can handle
    });
  }

  /// Update conversation metadata
  Future<void> updateConversation(
    String userId,
    String conversationId, {
    String? title,
    String? preview,
    int? messageCount,
    bool? isPinned,
    bool? isArchived,
    Map<String, dynamic>? memorySnapshot,
  }) async {
    try {
      final updates = <String, dynamic>{
        'updatedAt': FieldValue.serverTimestamp(),
      };

      if (title != null) updates['title'] = title;
      if (preview != null) updates['preview'] = preview;
      if (messageCount != null) updates['messageCount'] = messageCount;
      if (isPinned != null) updates['isPinned'] = isPinned;
      if (isArchived != null) updates['isArchived'] = isArchived;
      if (memorySnapshot != null) updates['memorySnapshot'] = memorySnapshot;

      await _conversationsRef(userId).doc(conversationId).update(updates);
    } catch (e) {
      CommonUtils.printLog('Failed to update conversation: $e');
      rethrow;
    }
  }

  /// Delete a conversation and all its messages
  Future<void> deleteConversation(String userId, String conversationId) async {
    await _cancelPendingPublications(userId, conversationId);
    try {
      // Delete all messages first
      final messagesSnapshot = await _messagesRef(userId, conversationId).get();
      final batch = _firestore.batch();

      for (final doc in messagesSnapshot.docs) {
        batch.delete(doc.reference);
      }

      // Delete the conversation document
      batch.delete(_conversationsRef(userId).doc(conversationId));

      await batch.commit();
      CommonUtils.printLog('Deleted conversation: $conversationId');
    } catch (e) {
      CommonUtils.printLog('Failed to delete conversation: $e');
      rethrow;
    }
  }

  /// Delete all conversations for a user
  Future<void> deleteAllConversations(String userId) async {
    await _cancelPendingPublications(userId);
    try {
      final conversations =
          await getConversations(userId, includeArchived: true);
      for (final conv in conversations) {
        await deleteConversation(userId, conv.id);
      }
      CommonUtils.printLog('Deleted all conversations for user: $userId');
    } catch (e) {
      CommonUtils.printLog('Failed to delete all conversations: $e');
      rethrow;
    }
  }

  // ============== MESSAGE CRUD ==============

  /// Add a message to a conversation
  Future<void> addMessage(
    String userId,
    String conversationId,
    ChatMessage message,
  ) async {
    try {
      final parent = _conversationsRef(userId).doc(conversationId);
      final source =
          _messagesRef(userId, conversationId).doc(message.storageId);
      await _runTransaction((transaction) async {
        final conversation = await transaction.get(parent);
        final existing = await transaction.get(source);
        if (FirebaseAuth.instance.currentUser?.uid != userId ||
            !conversation.exists ||
            conversation.data()?['userId'] != userId) {
          throw StateError('The conversation account changed.');
        }
        if (existing.exists) {
          assertStoredMessageMatches(message, existing.data()!);
          return;
        }
        final updates = <String, dynamic>{
          'updatedAt': FieldValue.serverTimestamp(),
          'messageCount': FieldValue.increment(1),
        };
        final conv = Conversation.fromFirestore(conversation);
        if (!message.isBot && message.text.trim().isNotEmpty) {
          updates['preview'] = message.text.length > 100
              ? '${message.text.substring(0, 97)}...'
              : message.text;
          // Auto-generate title from first user message if still "New Chat"
          if (conv.title == 'New Chat' && conv.messageCount <= 1) {
            updates['title'] = Conversation.generateTitle(message.text);
          }
        }
        transaction.set(source, {
          ...message.toMap(),
          'serverTimestamp': FieldValue.serverTimestamp(),
        });
        transaction.update(parent, updates);
      });
    } catch (e) {
      CommonUtils.printLog('Failed to add message: $e');
      rethrow;
    }
  }

  /// Immutable source replay must never overwrite another payload or count twice.
  static void assertStoredMessageMatches(
      ChatMessage expected, Map<String, dynamic> stored) {
    assertStoredPendingMessageMatches(expected.toMap(), stored);
  }

  static void assertStoredPendingMessageMatches(
      Map<String, dynamic> expected, Map<String, dynamic> stored) {
    final comparable = Map<String, dynamic>.from(stored)
      ..remove('serverTimestamp');
    if (!const DeepCollectionEquality().equals(expected, comparable)) {
      throw StateError('The saved message differs from its original source.');
    }
  }

  /// Recover an old transcript's original source without inventing a new origin.
  Future<String> findReviewedConversation(
      String ownerUid, ChatMessage message) async {
    QueryDocumentSnapshot<Map<String, dynamic>>? cursor;
    String? found;
    do {
      Query<Map<String, dynamic>> query =
          _conversationsRef(ownerUid).orderBy(FieldPath.documentId).limit(40);
      if (cursor != null) query = query.startAfterDocument(cursor);
      final page = await query.get(const GetOptions(source: Source.server));
      final sources = await Future.wait(page.docs.map((parent) => parent
          .reference
          .collection('messages')
          .doc(message.storageId)
          .get(const GetOptions(source: Source.server))));
      for (var index = 0; index < page.docs.length; index++) {
        final parent = page.docs[index];
        if (FirebaseAuth.instance.currentUser?.uid != ownerUid) {
          throw StateError('The conversation account changed.');
        }
        final source = sources[index];
        if (!source.exists) continue;
        if (message.resultData?['reviewReceiptVersion'] == 1) {
          assertReviewedMessageMatches(
              ReviewedActionOrigin(
                  ownerUid: ownerUid,
                  conversationId: parent.id,
                  messageStorageId: message.storageId),
              message,
              source.data()!);
        } else {
          assertStoredMessageMatches(message, source.data()!);
        }
        if (found != null) {
          throw StateError('More than one original review was found.');
        }
        found = parent.id;
      }
      if (page.docs.length < 40) break;
      cursor = page.docs.last;
    } while (true);
    if (found == null) {
      throw StateError('The original review could not be found.');
    }
    return found;
  }

  /// Persist charged recovery feedback before removing its pending request.
  Future<ChatMessage> recordTerminalRequestOutcome({
    required String ownerUid,
    required String conversationId,
    required ChatMessage sourceMessage,
    required String requestId,
    required String status,
    required String dayKey,
    required int creditsSpent,
  }) async {
    final expected = terminalRequestOutcome(
      ownerUid: ownerUid,
      sourceMessageId: sourceMessage.storageId,
      requestId: requestId,
      status: status,
      dayKey: dayKey,
      creditsSpent: creditsSpent,
    );
    final conversation = _conversationsRef(ownerUid).doc(conversationId);
    final source =
        _messagesRef(ownerUid, conversationId).doc(sourceMessage.storageId);
    final outcome =
        _messagesRef(ownerUid, conversationId).doc(expected.storageId);
    return _runTransaction((transaction) async {
      final parent = await transaction.get(conversation);
      final storedSource = await transaction.get(source);
      final storedOutcome = await transaction.get(outcome);
      if (FirebaseAuth.instance.currentUser?.uid != ownerUid ||
          !parent.exists ||
          parent.data()?['userId'] != ownerUid) {
        throw StateError('The recovered request belongs to another account.');
      }
      final data = storedSource.data();
      if (sourceMessage.isBot ||
          data == null ||
          data['isBot'] != false ||
          data['storageId'] != sourceMessage.storageId ||
          data['text'] != sourceMessage.text) {
        throw StateError('The recovered request source could not be verified.');
      }
      if (storedOutcome.exists) {
        assertTerminalOutcomeMatches(expected, storedOutcome.data()!);
        return ChatMessage.fromMap(storedOutcome.data()!);
      }
      transaction.set(outcome, {
        ...expected.toMap(),
        'serverTimestamp': FieldValue.serverTimestamp(),
      });
      transaction.update(conversation, {
        'messageCount': FieldValue.increment(1),
        'updatedAt': FieldValue.serverTimestamp(),
      });
      return expected;
    });
  }

  static ChatMessage terminalRequestOutcome({
    required String ownerUid,
    required String sourceMessageId,
    required String requestId,
    required String status,
    required String dayKey,
    required int creditsSpent,
  }) {
    if (ownerUid.isEmpty ||
        sourceMessageId.isEmpty ||
        !Uuid.isValidUUID(fromString: requestId) ||
        (status != 'failed' && status != 'expired') ||
        creditsSpent < 1 ||
        !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(dayKey)) {
      throw StateError('Invalid charged request outcome.');
    }
    return ChatMessage(
      storageId: const Uuid()
          .v5(Namespace.url.value, 'goalx/saathi-outcome/$ownerUid/$requestId'),
      isBot: true,
      text: status == 'failed'
          ? 'A previous Sara request failed after using $creditsSpent protected credits. See AI Usage for the charge.'
          : 'A previous Sara response expired after using $creditsSpent credits. Its content is no longer available; see AI Usage.',
      resultData: {
        'saathiRequestId': requestId,
        'saathiRequestStatus': status,
        'sourceMessageId': sourceMessageId,
        'dayKey': dayKey,
        'creditsSpent': creditsSpent,
      },
    );
  }

  static void assertTerminalOutcomeMatches(
      ChatMessage expected, Map<String, dynamic> stored) {
    final metadata = stored['resultData'];
    if (stored['storageId'] != expected.storageId ||
        stored['isBot'] != true ||
        stored['text'] != expected.text ||
        stored['type'] != expected.type.index ||
        metadata is! Map ||
        metadata.length != expected.resultData!.length ||
        !expected.resultData!.entries
            .every((entry) => metadata[entry.key] == entry.value)) {
      throw StateError(
          'The saved request outcome does not match this recovery.');
    }
  }

  /// Add multiple messages to a conversation (batch)
  Future<void> addMessages(
    String userId,
    String conversationId,
    List<ChatMessage> messages,
  ) async {
    if (messages.isEmpty) return;

    try {
      final batch = _firestore.batch();

      for (final message in messages) {
        final messageData = message.toMap();
        messageData['serverTimestamp'] = FieldValue.serverTimestamp();
        final docRef =
            _messagesRef(userId, conversationId).doc(message.storageId);
        batch.set(docRef, messageData);
      }

      await batch.commit();

      // Update conversation metadata
      final firstUserMessage = messages.firstWhere(
        (m) => !m.isBot && m.text.isNotEmpty,
        orElse: () => messages.first,
      );

      final updates = <String, dynamic>{
        'updatedAt': FieldValue.serverTimestamp(),
        'messageCount': FieldValue.increment(messages.length),
      };

      // Check if we need to set title/preview
      final conv = await getConversation(userId, conversationId);
      if (conv != null && conv.title == 'New Chat' && !firstUserMessage.isBot) {
        updates['title'] = Conversation.generateTitle(firstUserMessage.text);
      }
      for (final message in messages.reversed) {
        if (!message.isBot && message.text.trim().isNotEmpty) {
          updates['preview'] = message.text.length > 100
              ? '${message.text.substring(0, 97)}...'
              : message.text;
          break;
        }
      }

      await _conversationsRef(userId).doc(conversationId).update(updates);
    } catch (e) {
      CommonUtils.printLog('Failed to add messages: $e');
      rethrow;
    }
  }

  /// Verify origin against the server before any reviewed financial mutation.
  Future<void> verifyReviewedMessage(
    ReviewedActionOrigin origin,
    ChatMessage message,
  ) async {
    final stored = await _messagesRef(origin.ownerUid, origin.conversationId)
        .doc(origin.messageStorageId)
        .get(const GetOptions(source: Source.server));
    assertReviewedMessageMatches(origin, message, stored.data());
  }

  /// Shared by the pre-write check and transactional acknowledgment. Neither
  /// mutable selection nor equal display text proves a review's origin.
  static void assertReviewedMessageMatches(ReviewedActionOrigin origin,
      ChatMessage message, Map<String, dynamic>? stored) {
    origin.operationId(0);
    if (!message.isBot ||
        message.storageId != origin.messageStorageId ||
        message.resultData?['reviewReceiptVersion'] != 1) {
      throw StateError('The originating review is not verified.');
    }
    final expected = IndexedChatbotAction.parse(message.resultData?['actions']);
    if (expected.isEmpty) throw StateError('The review has no actions.');
    final result = stored?['resultData'];
    final actual =
        IndexedChatbotAction.parse(result is Map ? result['actions'] : null);
    if (stored?['isBot'] != true ||
        result is! Map ||
        result['reviewReceiptVersion'] != 1 ||
        !const DeepCollectionEquality().equals(
            result['portableGoalProposals'],
            message.resultData?['portableGoalProposals']) ||
        actual.length != expected.length ||
        List.generate(expected.length, (index) {
          return actual[index].rawActionIndex ==
                  expected[index].rawActionIndex &&
              ReviewedActionReceiptStore.hashAction(actual[index].action) ==
                  ReviewedActionReceiptStore.hashAction(expected[index].action);
        }).any((matches) => !matches)) {
      throw StateError(
          'The stored originating proposal changed or is missing.');
    }
  }

  /// Record action application without mutating the immutable message document.
  Future<void> markMessageActionsApplied(
    ReviewedActionOrigin origin,
    ChatMessage message,
  ) async {
    final receipts = await ReviewedActionReceiptStore.forActiveSession();
    final targets = await receipts.committedViewTargets(
        origin, IndexedChatbotAction.parse(message.resultData?['actions']));
    final conversation =
        _conversationsRef(origin.ownerUid).doc(origin.conversationId);
    final source = _messagesRef(origin.ownerUid, origin.conversationId)
        .doc(origin.messageStorageId);
    await _runTransaction((transaction) async {
      final stored = await transaction.get(source);
      final parent = await transaction.get(conversation);
      assertReviewedMessageMatches(origin, message, stored.data());
      if (!parent.exists) throw StateError('The conversation is unavailable.');
      transaction.update(conversation, {
        'appliedActionMessageIds':
            FieldValue.arrayUnion([origin.messageStorageId]),
        if (targets.isNotEmpty)
          'appliedActionTargets': {
            ...?parent.data()?['appliedActionTargets'] as Map?,
            origin.messageStorageId: targets,
          },
        'updatedAt': FieldValue.serverTimestamp(),
      });
    });
  }

  /// Get all messages for a conversation
  Future<List<ChatMessage>> getMessages(
      String userId, String conversationId) async {
    try {
      final conversation =
          await _conversationsRef(userId).doc(conversationId).get();
      final appliedIds = ((conversation.data()?['appliedActionMessageIds']
                  as List<dynamic>?) ??
              const <dynamic>[])
          .map((id) => id.toString())
          .toSet();
      final snapshot = await _messagesRef(userId, conversationId)
          .orderBy('timestamp', descending: false)
          .get();

      return snapshot.docs.map((doc) {
        final data = doc.data();
        data['storageId'] = doc.id;
        if (appliedIds.contains(doc.id) && data['resultData'] is Map) {
          data['resultData'] = <String, dynamic>{
            ...Map<String, dynamic>.from(data['resultData'] as Map),
            'actionsApplied': true,
            'appliedActionTargets':
                (conversation.data()?['appliedActionTargets'] as Map?)?[doc.id],
          };
        }
        return ChatMessage.fromMap(data);
      }).toList();
    } catch (e) {
      CommonUtils.printLog('Failed to get messages: $e');
      return [];
    }
  }

  /// Stream messages for real-time updates
  Stream<List<ChatMessage>> streamMessages(
      String userId, String conversationId) {
    return _messagesRef(userId, conversationId)
        .orderBy('timestamp', descending: false)
        .snapshots()
        .map((snapshot) {
      return snapshot.docs.map((doc) {
        final data = doc.data();
        data['storageId'] = doc.id;
        return ChatMessage.fromMap(data);
      }).toList();
    });
  }

  /// Clear all messages from a conversation (but keep the conversation)
  Future<void> clearMessages(String userId, String conversationId) async {
    try {
      final messagesSnapshot = await _messagesRef(userId, conversationId).get();
      final batch = _firestore.batch();

      for (final doc in messagesSnapshot.docs) {
        batch.delete(doc.reference);
      }

      await batch.commit();

      // Reset conversation metadata
      await _conversationsRef(userId).doc(conversationId).update({
        'updatedAt': FieldValue.serverTimestamp(),
        'messageCount': 0,
        'preview': null,
      });
    } catch (e) {
      CommonUtils.printLog('Failed to clear messages: $e');
      rethrow;
    }
  }

  /// Save memory snapshot for a conversation
  Future<void> saveMemorySnapshot(
    String userId,
    String conversationId,
    Map<String, dynamic> memorySnapshot,
  ) async {
    try {
      final docRef = _conversationsRef(userId).doc(conversationId);
      try {
        final doc = await docRef.get();
        if (!doc.exists) return;
      } on FirebaseException catch (e) {
        if (e.code != 'channel-error') rethrow;
      }
      await docRef.update({
        'memorySnapshot': memorySnapshot,
        'updatedAt': FieldValue.serverTimestamp(),
      });
    } catch (e) {
      CommonUtils.printLog('Failed to save memory snapshot: $e');
      rethrow;
    }
  }
}
