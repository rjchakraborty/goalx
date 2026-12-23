import 'dart:convert';

import 'package:uuid/uuid.dart';

enum ConversationState { listening, responding, finalizing, endFlow }

class ConversationContext {
  int id = 0;

  String uuid;
  String userId;

  int currentStateIndex;

  String? currentQuestionId;
  String collectedData; // JSON string of user responses
  String title;
  String description;
  List<String> tags;
  String transcript; // JSON array of chat messages
  bool syncedWithVector;
  String? summaryHash;
  DateTime lastOpenedAt;
  DateTime? embeddingUpdatedAt;
  String? embeddingDocPath;

  DateTime createdAt;

  DateTime updatedAt;

  ConversationContext({
    required this.userId,
    ConversationState currentState = ConversationState.listening,
    String? uuid,
    this.currentQuestionId,
    this.collectedData = '{}',
    this.title = 'Untitled conversation',
    this.description = '',
    List<String>? initialTags,
    this.transcript = '[]',
    this.syncedWithVector = false,
    this.summaryHash,
    DateTime? lastOpenedAt,
    this.embeddingUpdatedAt,
    this.embeddingDocPath,
    DateTime? createdAt,
    DateTime? updatedAt,
  })  : uuid = uuid ?? const Uuid().v4(),
        currentStateIndex = currentState.index,
        tags = initialTags ?? <String>[],
        lastOpenedAt = lastOpenedAt ?? DateTime.now(),
        createdAt = createdAt ?? DateTime.now(),
        updatedAt = updatedAt ?? DateTime.now();

  // Getter for currentState
  ConversationState get currentState {
    return ConversationState.values[currentStateIndex];
  }

  // Setter for currentState
  set currentState(ConversationState state) {
    currentStateIndex = state.index;
    touch();
  }

  void touch() {
    updatedAt = DateTime.now();
  }

  Map<String, dynamic> get collectedDataMap {
    if (collectedData.isEmpty) {
      return {};
    }
    try {
      final decoded = jsonDecode(collectedData);
      if (decoded is Map<String, dynamic>) {
        return Map<String, dynamic>.from(decoded);
      }
    } catch (_) {
      // Ignore malformed JSON and fall back to an empty map
    }
    return {};
  }

  void mergeCollectedData(Map<String, dynamic> data) {
    if (data.isEmpty) {
      return;
    }
    final updated = collectedDataMap;
    updated.addAll(data);
    collectedData = jsonEncode(updated);
    touch();
  }

  void replaceCollectedData(Map<String, dynamic> data) {
    collectedData = jsonEncode(data);
    touch();
  }

  // Convert to JSON for backup/sync
  Map<String, dynamic> toJson() => {
        'id': 0, // Always use 0 for backup
        'uuid': uuid,
        'userId': userId,
        'currentState': currentState.name,
        'currentQuestionId': currentQuestionId,
        'collectedData': collectedData,
        'title': title,
        'description': description,
        'tags': tags,
        'transcript': transcript,
        'syncedWithVector': syncedWithVector,
        'summaryHash': summaryHash,
        'lastOpenedAt': lastOpenedAt.toIso8601String(),
        'embeddingUpdatedAt': embeddingUpdatedAt?.toIso8601String(),
        'embeddingDocPath': embeddingDocPath,
        'createdAt': createdAt.toIso8601String(),
        'updatedAt': updatedAt.toIso8601String(),
      };

  factory ConversationContext.fromJson(Map<String, dynamic> json) {
    return ConversationContext(
      userId: json['userId'],
      uuid: json['uuid'],
      currentState: ConversationState.values.byName(json['currentState']),
      currentQuestionId: json['currentQuestionId'],
      collectedData: json['collectedData'] ?? '{}',
      title: json['title'] ?? 'Untitled conversation',
      description: json['description'] ?? '',
      initialTags: (json['tags'] as List?)?.map((e) => e.toString()).toList(),
      transcript: json['transcript'] ?? '[]',
      syncedWithVector: json['syncedWithVector'] ?? false,
      summaryHash: json['summaryHash'] as String?,
      lastOpenedAt: json['lastOpenedAt'] != null
          ? DateTime.parse(json['lastOpenedAt'])
          : null,
      embeddingUpdatedAt: json['embeddingUpdatedAt'] != null
          ? DateTime.parse(json['embeddingUpdatedAt'])
          : null,
      embeddingDocPath: json['embeddingDocPath'] as String?,
      createdAt:
          json['createdAt'] != null ? DateTime.parse(json['createdAt']) : null,
      updatedAt:
          json['updatedAt'] != null ? DateTime.parse(json['updatedAt']) : null,
    );
  }
}
