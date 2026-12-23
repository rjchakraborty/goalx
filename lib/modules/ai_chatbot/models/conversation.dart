import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:goal_x/models/chat_message.dart';

/// Represents a chat conversation with its metadata and messages.
/// Similar to ChatGPT's conversation model.
class Conversation {
  /// Unique identifier for the conversation
  final String id;

  /// User ID who owns this conversation
  final String userId;

  /// Auto-generated or user-edited title for the conversation
  final String title;

  /// When the conversation was created
  final DateTime createdAt;

  /// When the conversation was last updated (new message added)
  final DateTime updatedAt;

  /// Preview text from the most recent user message.
  final String? preview;

  /// Older conversations stored the opening message in both display fields.
  /// Suppress that redundant line without rewriting their saved metadata.
  String? get historyPreview {
    final text = preview?.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (text == null || text.isEmpty) return null;
    String normalized(String value) =>
        value.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();
    final heading = normalized(title);
    if (heading == normalized(text) ||
        heading == normalized(generateTitle(text))) {
      return null;
    }
    return text;
  }

  /// Number of messages in this conversation
  final int messageCount;

  /// Whether this conversation is pinned
  final bool isPinned;

  /// Whether this conversation is archived
  final bool isArchived;

  /// The messages in this conversation (loaded separately for performance)
  final List<ChatMessage>? messages;

  /// Memory snapshot for this conversation (user context, facts collected)
  final Map<String, dynamic>? memorySnapshot;

  const Conversation({
    required this.id,
    required this.userId,
    required this.title,
    required this.createdAt,
    required this.updatedAt,
    this.preview,
    this.messageCount = 0,
    this.isPinned = false,
    this.isArchived = false,
    this.messages,
    this.memorySnapshot,
  });

  /// Create a new conversation with default values
  factory Conversation.create({
    required String id,
    required String userId,
    String? title,
  }) {
    final now = DateTime.now();
    return Conversation(
      id: id,
      userId: userId,
      title: title ?? 'New Chat',
      createdAt: now,
      updatedAt: now,
      messageCount: 0,
      isPinned: false,
      isArchived: false,
    );
  }

  /// Copy with modified fields
  Conversation copyWith({
    String? id,
    String? userId,
    String? title,
    DateTime? createdAt,
    DateTime? updatedAt,
    String? preview,
    int? messageCount,
    bool? isPinned,
    bool? isArchived,
    List<ChatMessage>? messages,
    Map<String, dynamic>? memorySnapshot,
  }) {
    return Conversation(
      id: id ?? this.id,
      userId: userId ?? this.userId,
      title: title ?? this.title,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      preview: preview ?? this.preview,
      messageCount: messageCount ?? this.messageCount,
      isPinned: isPinned ?? this.isPinned,
      isArchived: isArchived ?? this.isArchived,
      messages: messages ?? this.messages,
      memorySnapshot: memorySnapshot ?? this.memorySnapshot,
    );
  }

  /// Convert to Firestore document
  Map<String, dynamic> toFirestore() {
    return {
      'userId': userId,
      'title': title,
      'createdAt': Timestamp.fromDate(createdAt),
      'updatedAt': Timestamp.fromDate(updatedAt),
      'preview': preview,
      'messageCount': messageCount,
      'isPinned': isPinned,
      'isArchived': isArchived,
      if (memorySnapshot != null) 'memorySnapshot': memorySnapshot,
    };
  }

  /// Create from Firestore document
  factory Conversation.fromFirestore(DocumentSnapshot doc) {
    final data = doc.data() as Map<String, dynamic>;
    return Conversation(
      id: doc.id,
      userId: data['userId'] as String? ?? '',
      title: data['title'] as String? ?? 'New Chat',
      createdAt: (data['createdAt'] as Timestamp?)?.toDate() ?? DateTime.now(),
      updatedAt: (data['updatedAt'] as Timestamp?)?.toDate() ?? DateTime.now(),
      preview: data['preview'] as String?,
      messageCount: data['messageCount'] as int? ?? 0,
      isPinned: data['isPinned'] as bool? ?? false,
      isArchived: data['isArchived'] as bool? ?? false,
      memorySnapshot: data['memorySnapshot'] as Map<String, dynamic>?,
    );
  }

  /// Generate a title from the first user message
  static String generateTitle(String firstMessage) {
    // Clean and truncate the message for a title
    String cleaned = firstMessage.trim();

    // Remove common prefixes
    final prefixes = ['I want to', 'I need to', 'Help me', 'Can you', 'Please'];
    for (final prefix in prefixes) {
      if (cleaned.toLowerCase().startsWith(prefix.toLowerCase())) {
        cleaned = cleaned.substring(prefix.length).trim();
        break;
      }
    }

    // Capitalize first letter
    if (cleaned.isNotEmpty) {
      cleaned = cleaned[0].toUpperCase() + cleaned.substring(1);
    }

    // Truncate to reasonable length
    if (cleaned.length > 40) {
      cleaned = '${cleaned.substring(0, 37)}...';
    }

    return cleaned.isEmpty ? 'New Chat' : cleaned;
  }

  /// Format the date for display in the conversation list
  String get formattedDate {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final yesterday = today.subtract(const Duration(days: 1));
    final conversationDate =
        DateTime(updatedAt.year, updatedAt.month, updatedAt.day);

    if (conversationDate == today) {
      return 'Today';
    } else if (conversationDate == yesterday) {
      return 'Yesterday';
    } else if (now.difference(updatedAt).inDays < 7) {
      const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
      return days[updatedAt.weekday - 1];
    } else if (now.year == updatedAt.year) {
      const months = [
        'Jan',
        'Feb',
        'Mar',
        'Apr',
        'May',
        'Jun',
        'Jul',
        'Aug',
        'Sep',
        'Oct',
        'Nov',
        'Dec'
      ];
      return '${months[updatedAt.month - 1]} ${updatedAt.day}';
    } else {
      return '${updatedAt.month}/${updatedAt.day}/${updatedAt.year}';
    }
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is Conversation &&
          runtimeType == other.runtimeType &&
          id == other.id;

  @override
  int get hashCode => id.hashCode;
}

/// Groups conversations by time period for display
enum ConversationGroup {
  today,
  yesterday,
  previous7Days,
  previous30Days,
  older,
}

extension ConversationGroupExtension on ConversationGroup {
  String get displayName {
    switch (this) {
      case ConversationGroup.today:
        return 'Today';
      case ConversationGroup.yesterday:
        return 'Yesterday';
      case ConversationGroup.previous7Days:
        return 'Previous 7 Days';
      case ConversationGroup.previous30Days:
        return 'Previous 30 Days';
      case ConversationGroup.older:
        return 'Older';
    }
  }

  static ConversationGroup fromDate(DateTime date) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final conversationDate = DateTime(date.year, date.month, date.day);
    final difference = today.difference(conversationDate).inDays;

    if (difference == 0) return ConversationGroup.today;
    if (difference == 1) return ConversationGroup.yesterday;
    if (difference <= 7) return ConversationGroup.previous7Days;
    if (difference <= 30) return ConversationGroup.previous30Days;
    return ConversationGroup.older;
  }
}
