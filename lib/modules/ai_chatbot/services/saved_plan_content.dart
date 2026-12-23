import 'package:goal_x/models/chat_message.dart';
import 'package:goal_x/modules/ai_chatbot/services/html_response_validator.dart';

/// Saved plans use the existing message persistence and the same passive-HTML
/// boundary as a newly generated plan. Stored content is never trusted markup.
class SavedPlanContent {
  static String? read(ChatMessage message) {
    if (!message.isBot || message.type != MessageType.htmlPreview) return null;
    final raw = message.resultData?['htmlContent'];
    if (raw is! String) return null;
    final validation = HtmlResponseValidator().validate(raw);
    return validation.isValid ? validation.sanitizedHtml : null;
  }
}
