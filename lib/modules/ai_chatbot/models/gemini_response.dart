import 'package:goal_x/modules/ai_chatbot/models/chatbot_action.dart';
import 'clarification_question.dart';
import 'sara_tool_contract.dart';

enum GeminiResponseMode {
  chat,
  finalPlan,
}

class GeminiResponse {
  const GeminiResponse({
    required this.mode,
    required this.message,
    required this.rawText,
    required this.modelUsed,
    this.html,
    this.promptTokens,
    this.completionTokens,
    this.totalTokens,
    this.requestId,
    this.actions = const <ChatbotAction>[],
    this.clarification,
    this.toolRequests = const <SaraToolRequest>[],
    this.toolResults = const <SaraToolResult>[],
    this.handledRequestIds = const <String>[],
    this.reviewedActionContractVersion,
  });

  final GeminiResponseMode mode;
  final String message;
  final String rawText;
  final String modelUsed;
  final String? html;
  final int? promptTokens;
  final int? completionTokens;
  final int? totalTokens;
  final String? requestId;
  final List<ChatbotAction> actions;
  final ClarificationQuestion? clarification;
  final List<SaraToolRequest> toolRequests;
  final List<SaraToolResult> toolResults;
  final List<String> handledRequestIds;
  final int? reviewedActionContractVersion;

  List<String> get allRequestIds => List.unmodifiable({
        ...handledRequestIds,
        if (requestId != null) requestId!,
      });

  GeminiResponse withToolHistory({
    required List<String> requestIds,
    required List<SaraToolResult> results,
  }) =>
      GeminiResponse(
        mode: mode,
        message: message,
        rawText: rawText,
        modelUsed: modelUsed,
        html: html,
        promptTokens: promptTokens,
        completionTokens: completionTokens,
        totalTokens: totalTokens,
        requestId: requestId,
        actions: actions,
        reviewedActionContractVersion: reviewedActionContractVersion,
        clarification: clarification,
        toolRequests: toolRequests,
        toolResults: List.unmodifiable(results),
        handledRequestIds: List.unmodifiable(requestIds),
      );

  bool get hasHtml => html != null && html!.trim().isNotEmpty;

  bool get hasActions => actions.isNotEmpty;
}
