import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:goal_x/models/chat_message.dart';

import '../kb/sara_kb_models.dart';

/// Deterministic local conversation summary output matching GoalX's existing
/// `{title, description, tags, summaryHash}` insights shape without LLM calls.
class LocalConversationSummary {
  const LocalConversationSummary({
    required this.title,
    required this.description,
    required this.tags,
    required this.summaryHash,
  });

  final String title;
  final String description;
  final List<String> tags;
  final String summaryHash;
}

/// Derives concise conversation titles, recaps, and topic tags on-device.
class SaraLocalConversationSummarizer {
  const SaraLocalConversationSummarizer();

  static final Map<String, List<String>> _keywordToTag = <String, List<String>>{
    'retire': ['retirement'],
    'nps': ['retirement'],
    'epf': ['retirement'],
    'scss': ['retirement'],
    'tax': ['tax'],
    '80c': ['tax'],
    '80d': ['tax'],
    'regime': ['tax'],
    'ltcg': ['tax'],
    'stcg': ['tax'],
    'elss': ['tax', 'portfolio'],
    'insurance': ['insurance'],
    'mediclaim': ['insurance'],
    'term': ['insurance'],
    'sip': ['portfolio', 'savings'],
    'mutual': ['portfolio'],
    'index': ['portfolio'],
    'ppf': ['savings'],
    'fd': ['savings'],
    'rd': ['savings'],
    'emergency': ['savings'],
    'loan': ['debt'],
    'emi': ['debt'],
    'cibil': ['debt'],
    'credit': ['debt'],
    'budget': ['budget'],
    'goal': ['goals'],
  };

  LocalConversationSummary summarize({
    required List<ChatMessage> transcript,
    List<SaraKbNode> matchedNodes = const <SaraKbNode>[],
  }) {
    final userMessages = transcript
        .where((m) => !m.isBot && m.text.trim().isNotEmpty)
        .map((m) => _cleanLine(m.text))
        .toList(growable: false);
    final botMessages = transcript
        .where((m) => m.isBot && m.text.trim().isNotEmpty)
        .map((m) => _cleanLine(m.text))
        .toList(growable: false);

    final tags = _deriveTags(
      userMessages: userMessages,
      botMessages: botMessages,
      matchedNodes: matchedNodes,
    );

    final rawFocus = userMessages.isNotEmpty
        ? userMessages.first
        : (botMessages.isNotEmpty ? botMessages.first : 'Savings conversation');
    final title = _deriveTitle(rawFocus, tags);
    final description = _deriveDescription(userMessages, botMessages, title);
    final summaryHash = sha256
        .convert(utf8.encode('$title\n$description'))
        .toString();

    return LocalConversationSummary(
      title: title,
      description: description,
      tags: tags,
      summaryHash: summaryHash,
    );
  }

  List<String> _deriveTags({
    required List<String> userMessages,
    required List<String> botMessages,
    required List<SaraKbNode> matchedNodes,
  }) {
    final collected = <String>[];
    void addTag(String tag) {
      final clean = tag.trim().toLowerCase();
      if (clean.isEmpty || collected.contains(clean) || collected.length >= 5) {
        return;
      }
      collected.add(clean);
    }

    for (final node in matchedNodes) {
      switch (node.pillar) {
        case SaraKbPillar.taxation:
          addTag('tax');
        case SaraKbPillar.debtCreditSafety:
          addTag('debt');
        case SaraKbPillar.mutualFundsSip:
          addTag('portfolio');
        case SaraKbPillar.govtSchemes:
          addTag('retirement');
        case SaraKbPillar.savingsFd:
          addTag('savings');
        case SaraKbPillar.goalxHelp:
          addTag('goals');
      }
    }

    final corpus = '${userMessages.join(' ')} ${botMessages.join(' ')}'.toLowerCase();
    for (final entry in _keywordToTag.entries) {
      if (RegExp(r'\b' + RegExp.escape(entry.key) + r'\b').hasMatch(corpus)) {
        for (final tag in entry.value) {
          addTag(tag);
        }
      }
    }

    if (collected.isEmpty) {
      addTag('finance');
    }
    return List<String>.unmodifiable(collected);
  }

  String _deriveTitle(String firstLine, List<String> tags) {
    final cleaned = firstLine
        .replaceAll(RegExp(r'[*_`#>\[\]]'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (cleaned.isEmpty) {
      return tags.isNotEmpty ? 'Indian ${tags.first} plan' : 'Personalized plan';
    }
    const maxLen = 52;
    if (cleaned.length <= maxLen) return cleaned;
    final cut = cleaned.substring(0, maxLen).trimRight();
    final lastSpace = cut.lastIndexOf(' ');
    return lastSpace > 20 ? '${cut.substring(0, lastSpace)}...' : '$cut...';
  }

  String _deriveDescription(
    List<String> userMessages,
    List<String> botMessages,
    String fallbackTitle,
  ) {
    final parts = <String>[];
    if (userMessages.isNotEmpty) {
      parts.add('Asked: ${_truncate(userMessages.last, 110)}');
    }
    if (botMessages.isNotEmpty) {
      parts.add('Guidance: ${_truncate(botMessages.last, 140)}');
    }
    if (parts.isEmpty) return fallbackTitle;
    return parts.join(' ');
  }

  static String _cleanLine(String input) => input
      .replaceAll(RegExp(r'[*_`#]'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  static String _truncate(String text, int maxLen) {
    if (text.length <= maxLen) return text;
    return '${text.substring(0, maxLen).trimRight()}...';
  }
}
