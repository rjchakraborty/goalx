import '../kb/sara_kb_models.dart';

/// Structured reply assembled deterministically from retrieved graph nodes and
/// optional Dart calculator output.
class SaraComposedReply {
  const SaraComposedReply({
    required this.message,
    required this.suggestions,
    required this.matchedNodeIds,
    required this.disclaimerApplied,
  });

  final String message;
  final List<String> suggestions;
  final List<String> matchedNodeIds;
  final bool disclaimerApplied;
}

/// Composes natural English or Hinglish educational answers from retrieved
/// [SaraKbTraversalResult] graphs without calling a generative LLM.
class SaraGraphComposer {
  const SaraGraphComposer();

  /// Minimum RRF threshold below which a retrieved hit is treated as low-confidence.
  static const double minConfidenceScore = 0.008;

  SaraComposedReply compose({
    required String userQuery,
    required SaraKbTraversalResult traversal,
    required String currencySymbol,
    String language = 'English',
    String detailLevel = 'Detailed',
    String? preferredName,
    String? calculatorMarkdownBlock,
    String? personalContextLine,
  }) {
    final isHinglish = language.trim().toLowerCase() == 'hinglish';
    final cleanName = preferredName?.trim();

    if (traversal.isEmpty || traversal.topScore < minConfidenceScore) {
      final greeting = cleanName != null && cleanName.isNotEmpty
          ? '$cleanName, '
          : '';
      final fallback = isHinglish
          ? '${greeting}is vishay par mere on-device finance guide mein seedhi jankari nahi mili — lekin main aapki FIRE eligibility, emergency fund, SIP planning, tax regime, ya GoalX goals check kar sakti hoon. Aap kis cheez se shuru karna chahenge?'
          : '${greeting}I do not have a direct match for that in my on-device Indian finance knowledge graph yet, but I can help check your FIRE eligibility, emergency fund buffer, monthly SIP gap, Old vs. New tax regime, or manage your GoalX goals and accounts. What would you like to look at first?';
      return SaraComposedReply(
        message: fallback,
        suggestions: isHinglish
            ? const [
                'Check my FIRE eligibility',
                'Is my emergency fund enough?',
                'Check my financial health',
              ]
            : const [
                'Check my FIRE eligibility',
                'Is my emergency fund enough?',
                'Check my financial health',
              ],
        matchedNodeIds: const <String>[],
        disclaimerApplied: false,
      );
    }

    final anchor = traversal.anchors.first;
    final anchorContent = anchor.content;
    final normalizedDetail = detailLevel.trim().toLowerCase();

    final body = switch (normalizedDetail) {
      'concise' => anchorContent.summaryConcise,
      'simple steps' || 'simple_steps' => anchorContent.bodySimpleSteps,
      _ => anchorContent.bodyDetailed,
    };

    final buffer = StringBuffer();
    final namePrefix =
        (cleanName != null && cleanName.isNotEmpty) ? '$cleanName, ' : '';
    buffer.writeln('${namePrefix}here is how **${anchorContent.title}** works:');
    buffer.writeln();
    buffer.writeln(body);

    if (personalContextLine != null && personalContextLine.trim().isNotEmpty) {
      buffer.writeln();
      buffer.writeln(personalContextLine.trim());
    }

    // Weave up to 2 related graph connections into plain, natural takeaways
    // (avoiding rigid search-engine labels like "Prerequisite —" / "Comparison —"
    // and skipping niche medical/insurance tangents unless the user asked about them).
    final userAskedHealth = RegExp(
      r'\b(health|medical|hospital|insurance|mediclaim|doctor|80d)\b',
      caseSensitive: false,
    ).hasMatch(userQuery);
    final takeawayBullets = <String>[];
    final seenRelated = <String>{anchor.node.nodeId};
    for (final edge in traversal.edges) {
      if (takeawayBullets.length >= 2) break;
      final neighborId = edge.srcNodeId == anchor.node.nodeId
          ? edge.dstNodeId
          : edge.srcNodeId;
      if (seenRelated.contains(neighborId)) continue;
      if (edge.relType != SaraKbEdgeType.comparedWith &&
          edge.relType != SaraKbEdgeType.qualifiesFor &&
          edge.relType != SaraKbEdgeType.prerequisite &&
          edge.relType != SaraKbEdgeType.alternativeTo) {
        continue;
      }
      final neighbor = traversal.relatedNodes[neighborId];
      if (neighbor == null) continue;
      if (!userAskedHealth &&
          RegExp(r'\b(health\s+insurance|medical\s+corpus|hospitalization|preventive\s+health)\b',
                  caseSensitive: false)
              .hasMatch(neighbor.content.title)) {
        continue;
      }
      seenRelated.add(neighborId);
      final lead = _conversationalLead(edge.relType, isHinglish: isHinglish);
      takeawayBullets.add(
        '- **$lead ${neighbor.content.title}:** ${neighbor.content.summaryConcise}',
      );
    }

    if (takeawayBullets.isNotEmpty && normalizedDetail != 'concise') {
      buffer.writeln();
      for (final bullet in takeawayBullets) {
        buffer.writeln(bullet);
      }
    }

    final example = anchorContent.exampleIndia?.trim();
    if (example != null &&
        example.isNotEmpty &&
        normalizedDetail != 'concise') {
      final adjustedExample = currencySymbol != '₹' && example.contains('₹')
          ? '$example (Illustrative ₹ figure; your GoalX display currency is $currencySymbol.)'
          : example;
      buffer.writeln();
      buffer.writeln(
        isHinglish
            ? 'In practice: $adjustedExample'
            : 'For example: $adjustedExample',
      );
    }

    if (calculatorMarkdownBlock != null &&
        calculatorMarkdownBlock.trim().isNotEmpty) {
      buffer.writeln();
      buffer.writeln(calculatorMarkdownBlock.trim());
    }

    final closingQuestion = _buildClosingQuestion(
      anchor: anchor,
      followUps: traversal.followUpPrompts,
      isHinglish: isHinglish,
    );
    buffer.writeln();
    buffer.writeln(closingQuestion);

    final disclaimer = _buildDisclaimer(anchor.node, isHinglish: isHinglish);
    if (disclaimer != null) {
      buffer.writeln();
      buffer.writeln(disclaimer);
    }

    final matchedIds = traversal.anchors
        .map((hit) => hit.node.nodeId)
        .toList(growable: false);

    final suggestions = _buildPrioritizedSuggestions(
      anchor: anchor,
      graphFollowUps: traversal.followUpPrompts,
      userAskedHealth: userAskedHealth,
    );

    return SaraComposedReply(
      message: buffer.toString().trim(),
      suggestions: suggestions,
      matchedNodeIds: matchedIds,
      disclaimerApplied: disclaimer != null,
    );
  }

  static String _conversationalLead(
    SaraKbEdgeType type, {
    required bool isHinglish,
  }) =>
      switch (type) {
        SaraKbEdgeType.comparedWith =>
          isHinglish ? 'Isse compare karein —' : 'Worth comparing with',
        SaraKbEdgeType.qualifiesFor =>
          isHinglish ? 'Tax & rule angle —' : 'How it connects to',
        SaraKbEdgeType.prerequisite =>
          isHinglish ? 'Pehle yeh strong rakhein —' : 'First make sure you have',
        SaraKbEdgeType.alternativeTo =>
          isHinglish ? 'Ek aur option —' : 'Another option is',
        _ => isHinglish ? 'Aur dekhein —' : 'Also worth knowing:',
      };

  static String _buildClosingQuestion({
    required SaraKbSearchHit anchor,
    required List<String> followUps,
    required bool isHinglish,
  }) {
    if (isHinglish) {
      return 'Kya aap chahte hain ki main aapke GoalX numbers ke hisaab se iska exact plan calculate karun, ya kisi aur option se compare karein?';
    }
    final pillar = anchor.node.pillar;
    final idLower = anchor.node.nodeId.toLowerCase();
    if (idLower.contains('fire') || idLower.contains('retire')) {
      return 'Would you like me to check your personal FIRE eligibility using your GoalX balances, or test a custom monthly expense scenario?';
    }
    if (idLower.contains('emergency')) {
      return 'Want me to check whether your current GoalX savings cover a 6-month emergency fund?';
    }
    if (pillar == SaraKbPillar.taxation) {
      return 'Want me to compare the Old vs. New tax regime using your annual income, or explore Section 80C options?';
    }
    if (pillar == SaraKbPillar.mutualFundsSip) {
      return 'Would you like me to calculate the monthly SIP needed for your target corpus, or set up a recurring goal in GoalX?';
    }
    if (followUps.isNotEmpty) {
      return 'Would you like to explore **${followUps.first}**, or run a personalized check with your GoalX balances?';
    }
    return 'Would you like me to run the numbers for your own GoalX goals and balances, or explore a related option?';
  }

  static List<String> _buildPrioritizedSuggestions({
    required SaraKbSearchHit anchor,
    required List<String> graphFollowUps,
    required bool userAskedHealth,
  }) {
    final idLower = anchor.node.nodeId.toLowerCase();
    if (idLower.contains('fire') || idLower.contains('retire')) {
      return const [
        'Check my FIRE eligibility',
        'How much SIP do I need?',
        'Check my financial health',
      ];
    }
    if (idLower.contains('emergency')) {
      return const [
        'Is my emergency fund enough?',
        'Check my financial health',
        'Check my FIRE eligibility',
      ];
    }
    final filteredGraph = graphFollowUps
        .where((s) =>
            userAskedHealth ||
            !RegExp(r'\b(health\s+insurance|medical|hospital)\b',
                    caseSensitive: false)
                .hasMatch(s))
        .take(3)
        .toList(growable: false);
    if (filteredGraph.isNotEmpty) return filteredGraph;
    return _defaultSuggestionsForPillar(anchor.node.pillar);
  }

  static List<String> _defaultSuggestionsForPillar(SaraKbPillar pillar) =>
      switch (pillar) {
        SaraKbPillar.taxation => const [
            'Which tax regime is better for me?',
            'Compare PPF vs ELSS',
            'Check my financial health',
          ],
        SaraKbPillar.mutualFundsSip => const [
            'Check my FIRE eligibility',
            'How much SIP do I need for 1 crore?',
            'Check my financial health',
          ],
        SaraKbPillar.savingsFd => const [
            'Is my emergency fund enough?',
            'Check my financial health',
            'Check my FIRE eligibility',
          ],
        _ => const [
            'Check my FIRE eligibility',
            'Is my emergency fund enough?',
            'Check my financial health',
          ],
      };

  static String? _buildDisclaimer(
    SaraKbNode node, {
    required bool isHinglish,
  }) {
    final fySuffix = node.isTimeSensitive && node.effectiveFy != null
        ? ' (${node.effectiveFy}'
            '${node.lastVerifiedAt != null ? ', verified ${node.lastVerifiedAt}' : ''})'
        : '';

    switch (node.disclaimerKind) {
      case SaraKbDisclaimerKind.taxVerify:
        return isHinglish
            ? '*Note$fySuffix: Tax niyam aur limits har Budget mein badal sakte hain. Final tax ke liye incometax.gov.in ya qualified CA se verify karein.*'
            : '*Note$fySuffix: Tax slabs, exemptions, and limits can change by Financial Year. Verify current rules on incometax.gov.in or with a qualified tax professional.*';
      case SaraKbDisclaimerKind.marketRisk:
        return isHinglish
            ? '*Note$fySuffix: Market-linked investments mein risk hota hai aur returns guaranteed nahi hote. Yeh sirf educational jankari hai, specific product advice nahi.*'
            : '*Note$fySuffix: Market-linked investments carry risk and do not guarantee future returns. This is educational guidance, not personalized investment advice.*';
      case SaraKbDisclaimerKind.rbiSafety:
        return isHinglish
            ? '*Note$fySuffix: Official guidelines ke liye hamesha RBI portal (rbi.org.in) aur cybercrime.gov.in check karein.*'
            : '*Note$fySuffix: Always verify regulated entities and current consumer rules on rbi.org.in or cybercrime.gov.in.*';
      case SaraKbDisclaimerKind.none:
        if (!node.isTimeSensitive || node.effectiveFy == null) return null;
        return isHinglish
            ? '*Reference: $fySuffix*'
            : '*Reference$fySuffix*';
    }
  }
}
