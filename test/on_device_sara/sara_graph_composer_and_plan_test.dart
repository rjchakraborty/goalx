import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/models/chat_message.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/composer/sara_deterministic_plan_builder.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/composer/sara_graph_composer.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/composer/sara_local_conversation_summarizer.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/composer/sara_safety_gate.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/kb/sara_kb_database.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/kb/sara_kb_models.dart';
import 'package:goal_x/modules/ai_chatbot/services/html_response_validator.dart';

void main() {
  late SaraKbDatabase db;

  setUp(() {
    db = SaraKbDatabase.inMemory();
    final manifestJson = jsonDecode(
      File('assets/sara_kb/manifest.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    final bytes = File('assets/sara_kb/seed_pack.json.gz').readAsBytesSync();
    db.applyPackBytes(bytes, expectedSha256: manifestJson['sha256'] as String);
  });

  tearDown(() {
    db.close();
  });

  group('SaraSafetyGate', () {
    const gate = SaraSafetyGate();

    test('blocks sensitive PII without echoing it back', () {
      final hit = gate.evaluate('My PAN is ABCDE1234F, how to save tax?');
      expect(hit, isNotNull);
      expect(hit!.kind, SaraSafetyInterceptKind.sensitivePii);
      expect(hit.replyMessage, isNot(contains('ABCDE1234F')));
    });

    test('returns 1930 / RBI Sachet / CMS playbook on loan-app harassment', () {
      final enHit = gate.evaluate(
        'A loan app recovery agent is threatening my contact list',
        language: 'English',
      );
      expect(enHit, isNotNull);
      expect(enHit!.kind, SaraSafetyInterceptKind.hardshipOrHarassment);
      expect(enHit.replyMessage, contains('1930'));
      expect(enHit.replyMessage, contains('cybercrime.gov.in'));
      expect(enHit.replyMessage, contains('RBI Sachet'));

      final hiHit = gate.evaluate(
        'Loan app wale dhamki de rahe hain',
        language: 'Hinglish',
      );
      expect(hiHit, isNotNull);
      expect(hiHit!.replyMessage, contains('1930'));
      expect(hiHit.replyMessage, contains('112'));
    });

    test('enforces SEBI educational boundary on stock/fund buy-sell tips', () {
      final tipHit = gate.evaluate('Which stock should I buy today for quick gains?');
      expect(tipHit, isNotNull);
      expect(tipHit!.kind, SaraSafetyInterceptKind.investmentAdviceRequest);
      expect(tipHit.replyMessage, contains('SEBI-registered Investment Adviser'));
    });
  });

  group('SaraGraphComposer', () {
    const composer = SaraGraphComposer();

    test('composes English & Hinglish replies with detail levels, FY footnotes, and currency preservation', () {
      final hits = db.searchHybrid(query: 'Section 80C', preferredLang: 'en');
      final traversal = db.expandGraph(hits, preferredLang: 'en');

      final detailed = composer.compose(
        userQuery: 'Explain 80C',
        traversal: traversal,
        currencySymbol: '\$',
        language: 'English',
        detailLevel: 'Detailed',
      );
      expect(detailed.disclaimerApplied, isTrue);
      expect(detailed.message, contains('FY 2026-27'));
      expect(detailed.message, contains('incometax.gov.in'));
      expect(detailed.message, contains('GoalX display currency is \$'));

      final concise = composer.compose(
        userQuery: 'Explain 80C',
        traversal: traversal,
        currencySymbol: '₹',
        language: 'English',
        detailLevel: 'Concise',
      );
      expect(concise.message.length, lessThan(detailed.message.length));

      final hinglishHits = db.searchHybrid(
        query: '80C tax kaise bachaye',
        preferredLang: 'hinglish',
      );
      final hinglishTraversal =
          db.expandGraph(hinglishHits, preferredLang: 'hinglish');
      final hinglishReply = composer.compose(
        userQuery: '80C tax kaise bachaye',
        traversal: hinglishTraversal,
        currencySymbol: '₹',
        language: 'Hinglish',
        detailLevel: 'Simple steps',
      );
      expect(hinglishReply.message, contains('Old Regime'));
      expect(hinglishReply.suggestions, isNotEmpty);
    });

    test('returns guided fallback chips for out-of-scope queries', () {
      final emptyTraversal = db.expandGraph(const <SaraKbSearchHit>[]);
      final reply = composer.compose(
        userQuery: 'quantum physics string theory',
        traversal: emptyTraversal,
        currencySymbol: '₹',
      );
      expect(reply.matchedNodeIds, isEmpty);
      expect(reply.suggestions, hasLength(3));
    });
  });

  group('SaraDeterministicPlanBuilder & HtmlResponseValidator', () {
    test('produces HTML5 final_plan documents accepted by HtmlResponseValidator', () {
      final validator = HtmlResponseValidator();

      for (final lang in const ['English', 'Hinglish']) {
        final html = SaraDeterministicPlanBuilder.buildFinalPlanHtml(
          title: 'Emergency & SIP Plan <script>alert(1)</script>',
          currencyCode: 'INR',
          currencySymbol: '₹',
          language: lang,
          goals: const [
            PlanGoalSnapshot(
              title: 'Emergency Fund',
              savedAmount: 120000,
              targetAmount: 300000,
            ),
          ],
          assumptions: const [
            PlanAssumption(label: 'Horizon', value: '36 months'),
          ],
          chartBars: const [
            PlanBarItem(label: 'Saved', amount: 120000, percentHeight: 40),
            PlanBarItem(label: 'Target', amount: 300000, percentHeight: 100),
          ],
          actionSteps: const [
            PlanStepRow(
              step: 'Monthly deposit',
              amountLabel: '₹5,000.00',
              cadence: 'Monthly',
            ),
          ],
          summaryText: 'Structured savings roadmap.',
        );

        final validation = validator.validate(html);
        expect(validation.isValid, isTrue, reason: validation.errorMessage);
        expect(html, isNot(contains('<script>alert(1)</script>')));
        expect(html, contains('&lt;script&gt;alert(1)&lt;/script&gt;'));
      }
    });
  });

  group('SaraLocalConversationSummarizer', () {
    test('derives deterministic title, description, tags, and SHA-256 hash', () {
      const summarizer = SaraLocalConversationSummarizer();
      final result = summarizer.summarize(
        transcript: [
          ChatMessage(
            text: 'How much should I keep in my emergency fund and 80C PPF?',
            isBot: false,
          ),
          ChatMessage(
            text: 'Aim for 6 months of essential expenses before market investments.',
            isBot: true,
          ),
        ],
        matchedNodes: const [
          SaraKbNode(
            nodeId: 'savings.emergency_fund',
            pillar: SaraKbPillar.savingsFd,
            nodeKind: SaraKbNodeKind.concept,
            isTimeSensitive: false,
          ),
        ],
      );

      expect(result.title, isNotEmpty);
      expect(result.description, contains('Asked:'));
      expect(result.tags, containsAll(<String>['savings', 'tax']));
      expect(result.summaryHash, hasLength(64));
    });
  });
}
