import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:goal_x/models/chat_message.dart';
import 'package:goal_x/models/conversation_state.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/sara_on_device_engine.dart';
import 'package:goal_x/utils/common_utils.dart';

class ConversationInsightsResult {
  const ConversationInsightsResult({
    required this.requestId,
    required this.title,
    required this.description,
    required this.tags,
    required this.summaryHash,
    required this.syncedWithVector,
    required this.embeddingDocPath,
  });

  final String requestId;
  final String title;
  final String description;
  final List<String> tags;
  final String summaryHash;
  final bool syncedWithVector;
  final String? embeddingDocPath;
}

class ConversationInsightsService {
  ConversationInsightsService({SaraOnDeviceEngine? onDeviceEngine})
      : _engine = onDeviceEngine;

  final SaraOnDeviceEngine? _engine;

  Future<ConversationInsightsResult?> buildInsights({
    required ConversationContext context,
    required List<ChatMessage> transcript,
    String? userId,
  }) async {
    if (transcript.isEmpty) {
      return null;
    }

    try {
      final engine = _engine ?? SaraOnDeviceEngine.instance;
      final summary = await engine.summarizeAndIndexConversation(
        transcript: transcript,
        conversationUuid: context.uuid,
        ownerUid: userId,
      );

      final normalizedSummary = summary.description.trim();
      final normalizedTitle = summary.title.trim().isEmpty
          ? 'Personalized plan'
          : summary.title.trim();
      final tags = summary.tags.isEmpty ? <String>['finance'] : summary.tags;
      final hashInput = '$normalizedTitle\n$normalizedSummary';
      final summaryHash = sha256.convert(utf8.encode(hashInput)).toString();

      return ConversationInsightsResult(
        requestId: 'local-${context.uuid}',
        title: normalizedTitle,
        description: normalizedSummary,
        tags: tags,
        summaryHash: summaryHash,
        syncedWithVector: true,
        embeddingDocPath: null,
      );
    } catch (e) {
      CommonUtils.printLog('Conversation insights local indexing failed: $e');
      return null;
    }
  }

  static String sourceKeyFor(String contextUuid, List<ChatMessage> transcript) {
    final recent = transcript.length > 30
        ? transcript.sublist(transcript.length - 30)
        : transcript;
    final hash = sha256
        .convert(utf8.encode(jsonEncode(
            recent.map((message) => [message.isBot, message.text]).toList())))
        .toString();
    return '$contextUuid:$hash';
  }

  /// Retained as a completed no-op now that summaries run locally in SQLite.
  Future<bool> reconcilePendingSummaries({
    required String userId,
    required String? currentSourceKey,
  }) async =>
      true;

  static ({String title, String description, List<String> tags})
      parseSummaryResponse(String raw) {
    if (raw.trim().isEmpty) {
      throw const FormatException('Empty Sara summary.');
    }
    final decoded = jsonDecode(_extractJson(raw)) as Map<String, dynamic>;
    final title = decoded['title'];
    final description = decoded['description'];
    if (title is! String ||
        title.trim().isEmpty ||
        description is! String ||
        description.trim().isEmpty) {
      throw const FormatException('Invalid Sara summary fields.');
    }
    final tags = (decoded['tags'] as List?)
            ?.map((e) => e.toString().toLowerCase())
            .toSet()
            .take(5)
            .toList() ??
        <String>[];
    return (title: title, description: description, tags: tags);
  }

  static String _extractJson(String raw) {
    final trimmed = raw.trim();
    if (trimmed.startsWith('{') && trimmed.endsWith('}')) {
      return trimmed;
    }
    final match = RegExp(r'\{[\s\S]*\}').firstMatch(trimmed);
    if (match != null) {
      return match.group(0)!;
    }
    throw const FormatException('Sara summary was not valid JSON.');
  }
}
