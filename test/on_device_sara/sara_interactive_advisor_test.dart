import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/chat_message.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/modules/ai_chatbot/models/clarification_question.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/kb/sara_kb_database.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/sara_on_device_engine.dart';
import 'package:goal_x/modules/ai_chatbot/services/sara_finance_snapshot.dart';

SaraFinanceSnapshot _sampleSnapshot({
  double savingsBalance = 500000,
  String ownerUid = 'test-user-1',
}) {
  return SaraFinanceSnapshot.fromRecords(
    ownerUid: ownerUid,
    conversationId: 'conv-advisor-1',
    sessionEpoch: 1,
    asOf: DateTime(2026, 12, 4),
    accounts: [
      Account(
        uuid: 'acct-1',
        name: 'HDFC Savings',
        accountType: 'bankSavings',
        currentBalance: savingsBalance,
      ),
    ],
    goals: [
      SavingsGoal(
        uuid: 'goal-1',
        title: 'Emergency Buffer',
        type: 'emergency',
        priority: 'high',
        targetAmount: 360000,
        targetDate: DateTime(2028, 12, 31),
      ),
    ],
    transactions: const [],
    occurrences: const [],
    preferences: const {'currency': 'INR', 'currencyConfigured': true},
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SaraInteractiveAdvisor & Conversational Composer', () {
    test(
      'FIRE eligibility asks 1 ClarificationQuestion, computes personalized readiness, remembers baseline, and supports scenario tweaks',
      () async {
        final db = SaraKbDatabase.pureInMemory();
        final engine = SaraOnDeviceEngine(database: db, manifestUrl: '');
        await engine.ensureInitialized();
        final snapshot = _sampleSnapshot(savingsBalance: 1200000);

        // Turn 1: Exact user query from screenshot ("Can you check my FIRE eligibility ?")
        final turn1 = await engine.respond(
          latestUserInput: 'Can you check my FIRE eligibility ?',
          history: const <ChatMessage>[],
          memorySnapshot: const <String, dynamic>{},
          forceFinalPlan: false,
          sourceKey: 'test-1',
          currencyCode: 'INR',
          currencySymbol: '₹',
          snapshot: snapshot,
        );

        expect(turn1.message, isNot(contains('Preventive Health Habits')));
        expect(turn1.message, contains('12.00 L'));
        expect(turn1.clarification, isNotNull);
        expect(turn1.clarification!.inputType, ClarificationInputType.money);

        // Turn 2: User answers monthly expenses
        final turn2 = await engine.respond(
          latestUserInput: '60,000',
          history: const <ChatMessage>[],
          memorySnapshot: const <String, dynamic>{},
          forceFinalPlan: false,
          sourceKey: 'test-2',
          currencyCode: 'INR',
          currencySymbol: '₹',
          snapshot: snapshot,
        );

        expect(turn2.clarification, isNull);
        expect(turn2.message, contains('Standard India FIRE'));
        expect(turn2.message, contains('60,000/month'));
        expect(turn2.message, contains('?'));

        // Turn 3: Multi-turn scenario tweak ("Try Lean FIRE (25x)")
        final turn3 = await engine.respond(
          latestUserInput: 'Try Lean FIRE (25x)',
          history: const <ChatMessage>[],
          memorySnapshot: const <String, dynamic>{},
          forceFinalPlan: false,
          sourceKey: 'test-3',
          currencyCode: 'INR',
          currencySymbol: '₹',
          snapshot: snapshot,
        );

        expect(turn3.message, contains('Lean FIRE'));
        expect(turn3.message, contains('25x'));

        // Turn 4: Emergency fund check automatically reuses saved 60,000 baseline
        final turn4 = await engine.respond(
          latestUserInput: 'Is my emergency fund enough?',
          history: const <ChatMessage>[],
          memorySnapshot: const <String, dynamic>{},
          forceFinalPlan: false,
          sourceKey: 'test-4',
          currencyCode: 'INR',
          currencySymbol: '₹',
          snapshot: snapshot,
        );

        expect(turn4.clarification, isNull);
        expect(turn4.message, contains('fully funded'));
        expect(turn4.message, contains('20.0 months'));
      },
    );

    test(
      'Financial health, Affordability, SIP Gap, and Tax Regime flows respond interactively and accurately',
      () async {
        final db = SaraKbDatabase.pureInMemory();
        final engine = SaraOnDeviceEngine(database: db, manifestUrl: '');
        await engine.ensureInitialized();
        final snapshot = _sampleSnapshot(savingsBalance: 400000);

        // Financial health
        final health = await engine.respond(
          latestUserInput: 'Check my financial health',
          history: const <ChatMessage>[],
          memorySnapshot: const <String, dynamic>{},
          forceFinalPlan: false,
          sourceKey: 'health-1',
          currencyCode: 'INR',
          currencySymbol: '₹',
          snapshot: snapshot,
        );
        expect(health.message, contains('4.00 L'));
        expect(health.message, contains('?'));

        // Affordability check with inline price
        final afford = await engine.respond(
          latestUserInput: 'Can I afford a car worth 8L?',
          history: const <ChatMessage>[],
          memorySnapshot: const <String, dynamic>{},
          forceFinalPlan: false,
          sourceKey: 'afford-1',
          currencyCode: 'INR',
          currencySymbol: '₹',
          snapshot: snapshot,
        );
        expect(afford.message, contains('8.00 L'));
        expect(afford.message, contains('12-month debt-free saving plan'));

        // SIP / Retirement gap
        final sip = await engine.respond(
          latestUserInput: 'How much SIP do I need to reach 1 cr in 10 years?',
          history: const <ChatMessage>[],
          memorySnapshot: const <String, dynamic>{},
          forceFinalPlan: false,
          sourceKey: 'sip-1',
          currencyCode: 'INR',
          currencySymbol: '₹',
          snapshot: snapshot,
        );
        expect(sip.message, contains('1.00 Cr'));
        expect(sip.message, contains('10 years'));
        expect(sip.message, contains('/month'));

        // Tax regime check -> asks annual income -> computes Old vs New -> tweak deductions
        final tax1 = await engine.respond(
          latestUserInput: 'Which tax regime is better for me?',
          history: const <ChatMessage>[],
          memorySnapshot: const <String, dynamic>{},
          forceFinalPlan: false,
          sourceKey: 'tax-1',
          currencyCode: 'INR',
          currencySymbol: '₹',
          snapshot: snapshot,
        );
        expect(tax1.clarification, isNotNull);

        final tax2 = await engine.respond(
          latestUserInput: '18,00,000',
          history: const <ChatMessage>[],
          memorySnapshot: const <String, dynamic>{},
          forceFinalPlan: false,
          sourceKey: 'tax-2',
          currencyCode: 'INR',
          currencySymbol: '₹',
          snapshot: snapshot,
        );
        expect(tax2.message, contains('New Tax Regime'));
        expect(tax2.message, contains('Old Tax Regime'));

        final tax3 = await engine.respond(
          latestUserInput: 'Try with 5L deductions',
          history: const <ChatMessage>[],
          memorySnapshot: const <String, dynamic>{},
          forceFinalPlan: false,
          sourceKey: 'tax-3',
          currencyCode: 'INR',
          currencySymbol: '₹',
          snapshot: snapshot,
        );
        expect(tax3.message, contains('5.00 L'));
      },
    );
  });
}
