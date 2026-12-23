import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/goal_occurrence.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/modules/ai_chatbot/models/chatbot_action.dart';
import 'package:goal_x/modules/ai_chatbot/models/sara_tool_contract.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/tools/sara_programmatic_tool_router.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/tools/sara_slot_parsers.dart';
import 'package:goal_x/modules/ai_chatbot/services/sara_finance_snapshot.dart';

SaraFinanceSnapshot _buildSnapshot({bool includeExtraGoal = false}) {
  final asOf = DateTime(2026, 12, 3);
  final acct1 = Account(
    uuid: 'acct-savings',
    name: 'HDFC Savings',
    accountType: AccountType.bankSavings.name,
    currentBalance: 150000,
  );
  final acct2 = Account(
    uuid: 'acct-mf',
    name: 'Nifty Index',
    accountType: AccountType.mutualFund.name,
    currentBalance: 420000,
  );
  final goal1 = SavingsGoal(
    uuid: 'goal-emergency',
    title: 'Emergency Fund',
    targetAmount: 300000,
    targetDate: DateTime(2027, 12, 1),
    priority: 'high',
    type: 'emergency',
    goalMode: 'oneTime',
  );
  final goal2 = SavingsGoal(
    uuid: 'goal-sip',
    title: 'Retirement SIP',
    targetAmount: 0,
    targetDate: DateTime(2036, 12, 5),
    priority: 'medium',
    type: 'investment',
    goalMode: 'recurringContribution',
    cycleTargetAmount: 10000,
    recurrenceFrequency: 'monthly',
    recurrenceInterval: 1,
    recurrenceAnchorDate: DateTime(2026, 12, 5),
    recurrenceEndType: 'ongoing',
  );
  final tx1 = AccountTransaction(
    accountId: 1,
    accountUuid: acct1.uuid,
    accountName: acct1.name,
    goalUuid: goal1.uuid,
    amount: 25000,
    date: DateTime(2026, 11, 20),
    type: 'credit',
    note: 'November saving',
  );

  return SaraFinanceSnapshot.fromRecords(
    ownerUid: 'user-1',
    conversationId: 'conv-1',
    sessionEpoch: 1,
    asOf: asOf,
    goals: [goal1, goal2, if (includeExtraGoal) SavingsGoal(
      uuid: 'goal-extra',
      title: 'Emergency Medical',
      targetAmount: 50000,
      targetDate: DateTime(2027, 6, 1),
      priority: 'medium',
      type: 'healthcare',
      goalMode: 'oneTime',
    )],
    accounts: [acct1, acct2],
    transactions: [tx1],
    occurrences: const <GoalOccurrence>[],
    preferences: const {
      'currency': 'INR',
      'currencyConfigured': true,
      'smartSuggestions': true,
      'notifications': {
        'enabled': true,
        'goalReminders': true,
        'milestones': true,
        'permission': 'granted',
      },
    },
  );
}

void main() {
  const router = SaraProgrammaticToolRouter();

  group('SaraSlotParsers', () {
    test('parses Indian amounts, dates, frequencies, and step-up rules', () {
      expect(SaraSlotParsers.extractIndianAmount('Save ₹5,000 monthly'), 5000);
      expect(SaraSlotParsers.extractIndianAmount('Target 1.5 lakh'), 150000);
      expect(SaraSlotParsers.extractIndianAmount('2.5L emergency'), 250000);
      expect(SaraSlotParsers.extractIndianAmount('1 cr corpus'), 10000000);
      expect(SaraSlotParsers.extractIndianAmount('2 hazaar'), 2000);

      final now = DateTime(2026, 12, 3);
      expect(SaraSlotParsers.extractDate('2027-01-15', now: now), '2027-01-15');
      expect(SaraSlotParsers.extractDate('today', now: now), '2026-12-03');
      expect(SaraSlotParsers.extractDate('15 Jan 2027', now: now), '2027-01-15');
      expect(SaraSlotParsers.extractDate('next month', now: now), '2027-01-01');

      expect(SaraSlotParsers.extractRecurrenceFrequency('har mahine'), 'monthly');
      expect(SaraSlotParsers.extractRecurrenceFrequency('quarterly'), 'quarterly');

      final validStepUp =
          SaraSlotParsers.extractStepUp('10% step-up every year');
      expect(validStepUp.isComplete, isTrue);
      expect(validStepUp.percent, 10);
      expect(validStepUp.intervalMonths, 12);

      final unsupportedFixed =
          SaraSlotParsers.extractStepUp('increase by ₹1000 every year');
      expect(unsupportedFixed.hasUnsupported, isTrue);

      final unsupportedSalary =
          SaraSlotParsers.extractStepUp('increase when my salary hike happens');
      expect(unsupportedSalary.hasUnsupported, isTrue);
    });

    test('fuzzy snapshot matching distinguishes unique, ambiguous, and absent', () {
      final snap = _buildSnapshot(includeExtraGoal: true);

      expect(
        SaraSlotParsers.resolveAccountFromSnapshot(snap, 'balance of HDFC Savings'),
        isA<UniqueMatch<Account>>(),
      );
      expect(
        SaraSlotParsers.resolveGoalFromSnapshot(snap, 'Emergency'),
        isA<AmbiguousMatch<SavingsGoal>>(),
      );
      expect(
        SaraSlotParsers.resolveAccountFromSnapshot(snap, 'Unknown Bank'),
        isA<NoMatch<Account>>(),
      );
    });
  });

  group('SaraProgrammaticToolRouter read & navigation tools', () {
    test('handles all 9 read and navigation intents cleanly', () {
      final snap = _buildSnapshot();

      final listGoals = router.route(
        userQuery: 'Show my active goals',
        snapshot: snap,
        isCurrent: () => true,
      );
      expect(listGoals.handled, isTrue);
      expect(listGoals.replyMessage, contains('Emergency Fund'));
      expect(listGoals.replyMessage, isNot(contains('sr_')));

      final getGoal = router.route(
        userQuery: 'Check Emergency Fund details',
        snapshot: snap,
        isCurrent: () => true,
      );
      expect(getGoal.handled, isTrue);
      expect(getGoal.replyMessage, contains('Emergency Fund'));

      final goalSched = router.route(
        userQuery: 'Show upcoming schedule for Retirement SIP',
        snapshot: snap,
        isCurrent: () => true,
      );
      expect(goalSched.handled, isTrue);
      expect(goalSched.replyMessage, contains('Retirement SIP'));

      final goalAct = router.route(
        userQuery: 'Show activity for Emergency Fund',
        snapshot: snap,
        isCurrent: () => true,
      );
      expect(goalAct.handled, isTrue);
      expect(goalAct.replyMessage, contains('25000'));

      final listAccts = router.route(
        userQuery: 'List my active accounts',
        snapshot: snap,
        isCurrent: () => true,
      );
      expect(listAccts.handled, isTrue);
      expect(listAccts.replyMessage, contains('HDFC Savings'));

      final highestAcct = router.route(
        userQuery: 'Which account has the highest balance?',
        snapshot: snap,
        isCurrent: () => true,
      );
      expect(highestAcct.handled, isTrue);
      expect(highestAcct.replyMessage, contains('Nifty Index'));

      final getAcct = router.route(
        userQuery: 'What is the balance of HDFC Savings?',
        snapshot: snap,
        isCurrent: () => true,
      );
      expect(getAcct.handled, isTrue);
      expect(getAcct.replyMessage, contains('150000'));

      final acctAct = router.route(
        userQuery: 'Show transaction history of HDFC Savings',
        snapshot: snap,
        isCurrent: () => true,
      );
      expect(acctAct.handled, isTrue);
      expect(acctAct.replyMessage, contains('25000'));

      final prefs = router.route(
        userQuery: 'What is my display currency setting?',
        snapshot: snap,
        isCurrent: () => true,
      );
      expect(prefs.handled, isTrue);
      expect(prefs.replyMessage, contains('INR'));

      final nav = router.route(
        userQuery: 'Open Dashboard',
        snapshot: snap,
        isCurrent: () => true,
      );
      expect(nav.handled, isTrue);
      expect(nav.navigationDestination, SaraAppDestination.dashboard);

      final navGoal = router.route(
        userQuery: 'Open Emergency Fund details',
        snapshot: snap,
        isCurrent: () => true,
      );
      expect(navGoal.navigationDestination, SaraAppDestination.goalDetails);
      expect(navGoal.navigationArgs?['goalUuid'], 'goal-emergency');
    });
  });

  group('SaraProgrammaticToolRouter write slot machines', () {
    test('guides multi-turn recurring step-up goal creation with mid-turn correction', () {
      final snap = _buildSnapshot();
      final now = DateTime(2026, 12, 3);

      var step = router.route(
        userQuery: 'Create a goal',
        snapshot: snap,
        isCurrent: () => true,
        now: now,
      );
      expect(step.clarification?.field, 'title');

      step = router.route(
        userQuery: 'Travel Fund',
        snapshot: snap,
        isCurrent: () => true,
        activeTurn: step.nextSlotTurn,
        now: now,
      );
      expect(step.clarification?.field, 'goalMode');

      step = router.route(
        userQuery: 'recurringContribution',
        snapshot: snap,
        isCurrent: () => true,
        activeTurn: step.nextSlotTurn,
        now: now,
      );
      expect(step.clarification?.field, 'cycleTargetAmount');

      step = router.route(
        userQuery: '₹5,000',
        snapshot: snap,
        isCurrent: () => true,
        activeTurn: step.nextSlotTurn,
        now: now,
      );
      expect(step.clarification?.field, 'recurrenceFrequency');

      // Mid-turn correction + answer
      step = router.route(
        userQuery: 'make it 6000 instead, monthly',
        snapshot: snap,
        isCurrent: () => true,
        activeTurn: step.nextSlotTurn,
        now: now,
      );
      expect(step.clarification?.field, 'recurrenceAnchorDate');

      step = router.route(
        userQuery: '2027-01-01',
        snapshot: snap,
        isCurrent: () => true,
        activeTurn: step.nextSlotTurn,
        now: now,
      );
      expect(step.clarification?.field, 'recurrenceEndType');

      step = router.route(
        userQuery: 'ongoing',
        snapshot: snap,
        isCurrent: () => true,
        activeTurn: step.nextSlotTurn,
        now: now,
      );
      expect(step.nextSlotTurn, isNull);
      expect(step.actions, hasLength(1));
      final action = step.actions.first;
      expect(action.type, ChatbotActionType.createGoal);
      expect(action.payload['title'], 'Travel Fund');
      expect(action.payload['cycleTargetAmount'], 6000);
      expect(action.payload['recurrenceAnchorDate'], '2027-01-01');
    });

    test('supports cancellation, account archive warning, transaction, and preferences', () {
      final snap = _buildSnapshot();
      final now = DateTime(2026, 12, 3);

      final started = router.route(
        userQuery: 'Create an account',
        snapshot: snap,
        isCurrent: () => true,
        now: now,
      );
      final cancelled = router.route(
        userQuery: 'never mind, cancel',
        snapshot: snap,
        isCurrent: () => true,
        activeTurn: started.nextSlotTurn,
        now: now,
      );
      expect(cancelled.nextSlotTurn, isNull);
      expect(cancelled.actions, isEmpty);

      // Account with transactions offers archive instead of remove
      final deleteAcct = router.route(
        userQuery: 'Delete account HDFC Savings',
        snapshot: snap,
        isCurrent: () => true,
        now: now,
      );
      expect(deleteAcct.actions, hasLength(1));
      expect(deleteAcct.actions.first.type, ChatbotActionType.updateAccount);
      expect(deleteAcct.actions.first.payload['patch'], {'archived': true});

      // Add transaction complete in one sentence
      final addTx = router.route(
        userQuery: 'Deposit ₹5,000 into HDFC Savings for Emergency Fund today',
        snapshot: snap,
        isCurrent: () => true,
        now: now,
      );
      expect(addTx.actions, hasLength(1));
      expect(addTx.actions.first.type, ChatbotActionType.addTransaction);
      expect(addTx.actions.first.payload['amount'], 5000);
      expect(addTx.actions.first.payload['accountUuid'], 'acct-savings');
      expect(addTx.actions.first.payload['goalUuid'], 'goal-emergency');

      // Update preferences
      final pref = router.route(
        userQuery: 'Change display currency to USD',
        snapshot: snap,
        isCurrent: () => true,
        now: now,
      );
      expect(pref.actions, hasLength(1));
      expect(pref.actions.first.type, ChatbotActionType.updatePreferences);
      expect(pref.actions.first.payload, {
        'patch': {'currency': 'USD'},
      });
    });
  });

  group('Ported SaraLocalRecordReply precision & security invariants', () {
    test('highest balance computes BigInt half-away-from-zero percentage, ties, zero totals, and escapes labels', () {
      final rows = List.generate(
        14,
        (i) => Account(
          uuid: 'a-$i',
          name: 'A $i',
          accountType: AccountType.bankSavings.name,
          currentBalance: 0.1,
        ),
      );
      rows.add(Account(
        uuid: 'leader',
        name: 'Z leader',
        accountType: AccountType.bankSavings.name,
        currentBalance: 1234.56,
      ));
      rows.add(Account(
        uuid: 'archived',
        name: 'Archived',
        accountType: AccountType.bankSavings.name,
        currentBalance: 9000,
        archived: true,
      ));
      rows.add(Account(
        uuid: 'deleted',
        name: 'Deleted',
        accountType: AccountType.bankSavings.name,
        currentBalance: 10000,
        deletedAt: DateTime(2026),
      ));

      final snap = SaraFinanceSnapshot.fromRecords(
        ownerUid: 'u1',
        conversationId: 'c1',
        sessionEpoch: 1,
        asOf: DateTime(2026, 12, 3),
        goals: const [],
        accounts: rows,
        transactions: const [],
        occurrences: const [],
        preferences: const {'currency': 'USD'},
      );

      final result = router.route(
        userQuery:
            'Among my active accounts, which has the highest recorded balance? '
            'Give its name, balance, and percentage of the total active-account '
            'balance rounded to two decimal places.',
        snapshot: snap,
        isCurrent: () => true,
      );
      expect(result.handled, isTrue);
      expect(result.replyMessage, contains('Z leader — USD 1234.56'));
      expect(result.replyMessage, contains('99.89%'));
      expect(result.replyMessage, contains('USD 1235.96'));
      expect(result.replyMessage, isNot(contains('Archived')));
      expect(result.replyMessage, isNot(contains('Deleted')));
      expect(result.replyMessage, isNot(contains('No AI credits used')));

      // 6-way tie discloses full tie count and caps list at 5 leaders
      final tieSnap = SaraFinanceSnapshot.fromRecords(
        ownerUid: 'u1',
        conversationId: 'c1',
        sessionEpoch: 1,
        asOf: DateTime(2026, 12, 3),
        goals: const [],
        accounts: List.generate(
          6,
          (i) => Account(
            uuid: 'tie-$i',
            name: 'Tie $i',
            accountType: AccountType.bankSavings.name,
            currentBalance: 0.2,
          ),
        ),
        transactions: const [],
        occurrences: const [],
        preferences: const {'currency': 'USD'},
      );
      final tieRes = router.route(
        userQuery:
            'Which active account has the highest balance and percentage of total balance?',
        snapshot: tieSnap,
        isCurrent: () => true,
      );
      expect(tieRes.replyMessage, contains('6 active accounts tie'));
      expect(tieRes.replyMessage, contains('Showing 5 of 6'));
      expect(tieRes.replyMessage, contains('Each tied account represents 16.67%'));

      // Zero total balance makes percentage explicitly undefined
      final zeroSnap = SaraFinanceSnapshot.fromRecords(
        ownerUid: 'u1',
        conversationId: 'c1',
        sessionEpoch: 1,
        asOf: DateTime(2026, 12, 3),
        goals: const [],
        accounts: [
          Account(
            uuid: 'p',
            name: 'Pos',
            accountType: AccountType.bankSavings.name,
            currentBalance: 1,
          ),
          Account(
            uuid: 'n',
            name: 'Neg',
            accountType: AccountType.bankSavings.name,
            currentBalance: -1,
          ),
        ],
        transactions: const [],
        occurrences: const [],
        preferences: const {'currency': 'USD'},
      );
      final zeroRes = router.route(
        userQuery:
            'Which active account has the highest balance and percentage of total balance?',
        snapshot: zeroSnap,
        isCurrent: () => true,
      );
      expect(zeroRes.replyMessage, contains('percentage of that total is undefined'));

      // Signed half-away-from-zero rounding (-1 / -33 -> 1 / -32 = -3.125% -> -3.13%)
      final signedSnap = SaraFinanceSnapshot.fromRecords(
        ownerUid: 'u1',
        conversationId: 'c1',
        sessionEpoch: 1,
        asOf: DateTime(2026, 12, 3),
        goals: const [],
        accounts: [
          Account(
            uuid: 'p',
            name: '<b>*Wallet*</b>',
            accountType: AccountType.bankSavings.name,
            currentBalance: 1,
          ),
          Account(
            uuid: 'n',
            name: 'Neg',
            accountType: AccountType.bankSavings.name,
            currentBalance: -33,
          ),
        ],
        transactions: const [],
        occurrences: const [],
        preferences: const {'currency': 'USD'},
      );
      final signedRes = router.route(
        userQuery:
            'Which active account has the highest balance and share of total balance?',
        snapshot: signedSnap,
        isCurrent: () => true,
      );
      expect(signedRes.replyMessage, contains(r'\<b\>\*Wallet\*\</b\>'));
      expect(signedRes.replyMessage, contains('-3.13%'));
    });

    test('account history distinguishes opening balances, escapes labels, and rejects invalid/stale reads', () {
      final snap = SaraFinanceSnapshot.fromRecords(
        ownerUid: 'u1',
        conversationId: 'c1',
        sessionEpoch: 1,
        asOf: DateTime(2026, 12, 3),
        goals: const [],
        accounts: [
          Account(
            uuid: 'a1',
            name: '[Wallet](https://example.test)',
            accountType: AccountType.other.name,
            currentBalance: 500,
          ),
        ],
        transactions: [
          AccountTransaction(
            uuid: 'tx1',
            accountId: 1,
            accountUuid: 'a1',
            goalUuid: '',
            amount: 100,
            date: DateTime(2027, 1, 1),
            type: 'credit',
          ),
        ],
        occurrences: const [],
        preferences: const {'currency': 'INR'},
      );

      final res = router.route(
        userQuery:
            'Show transaction activity for [Wallet](https://example.test). '
            'Distinguish its opening balance from transactions.',
        snapshot: snap,
        isCurrent: () => true,
      );
      expect(res.handled, isTrue);
      expect(res.replyMessage, contains(r'\[Wallet\](https://example.test)'));
      expect(res.replyMessage, contains('2027-01-01 — Credit INR 100 (future recorded)'));
      expect(
        res.replyMessage,
        contains('Opening balances and balance corrections are separate from recorded transactions.'),
      );
      expect(res.replyMessage, isNot(contains('opening balance is')));
    });

    test('single-account named balance handles possessive phrasing and full-snapshot uniqueness', () {
      final snap = SaraFinanceSnapshot.fromRecords(
        ownerUid: 'u1',
        conversationId: 'c1',
        sessionEpoch: 1,
        asOf: DateTime(2026, 12, 3),
        goals: const [],
        accounts: [
          Account(
            uuid: 'a1',
            name: 'Unique reserve',
            accountType: AccountType.bankSavings.name,
            currentBalance: 12345.67,
          ),
        ],
        transactions: const [],
        occurrences: const [],
        preferences: const {'currency': 'INR'},
      );

      for (final q in [
        "What is Unique reserve's balance?",
        'Unique reserve balance',
        'Show me my account named "Unique reserve" balance.',
        'Balance of "Unique reserve"?',
      ]) {
        final res = router.route(
          userQuery: q,
          snapshot: snap,
          isCurrent: () => true,
        );
        expect(res.handled, isTrue, reason: q);
        expect(res.replyMessage, contains('12345.67'), reason: q);
      }

      // Archived duplicate collision fails closed instead of guessing
      final collisionSnap = SaraFinanceSnapshot.fromRecords(
        ownerUid: 'u1',
        conversationId: 'c1',
        sessionEpoch: 1,
        asOf: DateTime(2026, 12, 3),
        goals: const [],
        accounts: [
          Account(
            uuid: 'a1',
            name: 'Reserve',
            accountType: AccountType.bankSavings.name,
            currentBalance: 100,
          ),
          Account(
            uuid: 'a2',
            name: 'Reserve',
            accountType: AccountType.bankSavings.name,
            currentBalance: 200,
            archived: true,
          ),
        ],
        transactions: const [],
        occurrences: const [],
        preferences: const {'currency': 'INR'},
      );
      final collisionRes = router.route(
        userQuery: 'Balance of Reserve?',
        snapshot: collisionSnap,
        isCurrent: () => true,
      );
      expect(collisionRes.handled, isFalse);
    });
  });

  group('SaraProgrammaticToolRouter neural intent dispatch seam', () {
    test('regex fast-path takes precedence, >= 0.72 neuralIntent dispatches, < 0.72 falls back', () {
      final snap = _buildSnapshot();
      final now = DateTime(2026, 12, 3);

      // 1. Regex takes precedence even if neuralIntent disagrees
      final regexWins = router.route(
        userQuery: 'Open Dashboard',
        snapshot: snap,
        isCurrent: () => true,
        neuralIntent: 'list_goals',
        neuralConfidence: 0.99,
      );
      expect(regexWins.handled, isTrue);
      expect(regexWins.navigationDestination, SaraAppDestination.dashboard);

      // 2. Paraphrased query below 0.72 confidence falls back (unhandled)
      final lowConf = router.route(
        userQuery: 'Where is my money parked right now?',
        snapshot: snap,
        isCurrent: () => true,
        neuralIntent: 'list_accounts',
        neuralConfidence: 0.71,
      );
      expect(lowConf.handled, isFalse);

      // 3. Paraphrased query >= 0.72 confidence dispatches cleanly
      final highConfRead = router.route(
        userQuery: 'Where is my money parked right now?',
        snapshot: snap,
        isCurrent: () => true,
        neuralIntent: 'list_accounts',
        neuralConfidence: 0.85,
      );
      expect(highConfRead.handled, isTrue);
      expect(highConfRead.replyMessage, contains('HDFC Savings'));

      // 4. Paraphrased write intent >= 0.72 enters slot machine cleanly
      final highConfWrite = router.route(
        userQuery: 'I want to start saving for a Europe trip',
        snapshot: snap,
        isCurrent: () => true,
        now: now,
        neuralIntent: 'create_goal',
        neuralConfidence: 0.88,
      );
      expect(highConfWrite.handled, isTrue);
      expect(highConfWrite.clarification?.field, isNotNull);

      // 5. Non-tool neural intents remain unhandled so KB/safety handles them
      final kbIntent = router.route(
        userQuery: 'Tell me about PPF lock-in rules',
        snapshot: snap,
        isCurrent: () => true,
        neuralIntent: 'kb_qa',
        neuralConfidence: 0.95,
      );
      expect(kbIntent.handled, isFalse);
    });
  });

  group('SaraProgrammaticToolRouter BUG-5 safety and extraction regressions', () {
    test('write proposals escape Markdown link injection including long account renames', () {
      final snap = _buildSnapshot();
      final evilSnap = SaraFinanceSnapshot.fromRecords(
        ownerUid: snap.ownerUid,
        conversationId: snap.conversationId,
        sessionEpoch: snap.sessionEpoch,
        asOf: snap.asOf,
        goals: [
          SavingsGoal(
            uuid: 'g-evil',
            title: '[Click](https://evil.example)',
            targetAmount: 10000,
            targetDate: DateTime(2027, 12, 1),
            priority: 'medium',
            type: 'custom',
            goalMode: 'oneTime',
          ),
        ],
        accounts: [
          Account(
            uuid: 'a-evil',
            name: '[Evil](https://evil.example)',
            accountType: AccountType.bankSavings.name,
            currentBalance: 1000,
          ),
        ],
        transactions: const [],
        occurrences: const [],
        preferences: const {'currency': 'INR', 'currencyConfigured': true},
      );

      final renameRes = router.route(
        userQuery: 'Rename [Evil](https://evil.example) account to Safe Bank',
        snapshot: evilSnap,
        isCurrent: () => true,
      );
      expect(renameRes.handled, isTrue);
      expect(renameRes.replyMessage, contains(r'\[Evil\]'));
      expect(renameRes.actions.single.payload['patch']['name'], 'Safe Bank');

      final createGoalRes = router.route(
        userQuery:
            'Create a one-time goal for "[Trap](https://bad.site)" of 5000 by 2027-06-01',
        snapshot: evilSnap,
        isCurrent: () => true,
        now: DateTime(2026, 12, 3),
      );
      expect(createGoalRes.handled, isTrue);
      expect(createGoalRes.replyMessage, contains(r'\[Trap\]'));

      final createAcctRes = router.route(
        userQuery: 'Create a bank account named "[Bank](https://bad.site)" with 1000',
        snapshot: evilSnap,
        isCurrent: () => true,
      );
      expect(createAcctRes.handled, isTrue);
      expect(createAcctRes.replyMessage, contains(r'\[Bank\]'));

      final updateGoalRes = router.route(
        userQuery: 'Archive [Click](https://evil.example) goal',
        snapshot: evilSnap,
        isCurrent: () => true,
      );
      expect(updateGoalRes.handled, isTrue);
      expect(updateGoalRes.replyMessage, contains(r'\[Click\]'));
    });

    test('duplicate account and goal names resolve via unique id options without looping', () {
      final dupSnap = SaraFinanceSnapshot.fromRecords(
        ownerUid: 'u1',
        conversationId: 'c1',
        sessionEpoch: 1,
        asOf: DateTime(2026, 12, 3),
        goals: [
          SavingsGoal(
            uuid: 'dup-g-1',
            title: 'Laptop',
            targetAmount: 80000,
            targetDate: DateTime(2027, 12, 31),
            priority: 'high',
            type: 'custom',
            goalMode: 'oneTime',
          ),
          SavingsGoal(
            uuid: 'dup-g-2',
            title: 'Laptop',
            targetAmount: 100000,
            targetDate: DateTime(2028, 12, 31),
            priority: 'medium',
            type: 'custom',
            goalMode: 'recurringContribution',
            cycleTargetAmount: 5000,
          ),
        ],
        accounts: [
          Account(
            uuid: 'dup-a-1',
            name: 'Savings',
            accountType: AccountType.bankSavings.name,
            currentBalance: 10000,
          ),
          Account(
            uuid: 'dup-a-2',
            name: 'Savings',
            accountType: AccountType.fixedDeposit.name,
            currentBalance: 50000,
          ),
        ],
        transactions: const [],
        occurrences: const [],
        preferences: const {'currency': 'INR', 'currencyConfigured': true},
      );

      final acctStep1 = router.route(
        userQuery: 'Archive Savings account',
        snapshot: dupSnap,
        isCurrent: () => true,
      );
      expect(acctStep1.clarification?.field, 'accountSelection');
      expect(acctStep1.clarification!.options.first.value, startsWith('id:'));
      final acctStep2 = router.route(
        userQuery: acctStep1.clarification!.options.first.value,
        snapshot: dupSnap,
        isCurrent: () => true,
        activeTurn: acctStep1.nextSlotTurn,
      );
      expect(acctStep2.actions, isNotEmpty);
      expect(acctStep2.resolvedTargetUuid, 'dup-a-1');

      final goalStep1 = router.route(
        userQuery: 'Archive Laptop goal',
        snapshot: dupSnap,
        isCurrent: () => true,
      );
      expect(goalStep1.clarification?.field, 'goalSelection');
      expect(goalStep1.clarification!.options.last.value, startsWith('id:'));
      final goalStep2 = router.route(
        userQuery: goalStep1.clarification!.options.last.value,
        snapshot: dupSnap,
        isCurrent: () => true,
        activeTurn: goalStep1.nextSlotTurn,
      );
      expect(goalStep2.actions, isNotEmpty);
      expect(goalStep2.resolvedTargetUuid, 'dup-g-2');
    });

    test('goal prompt stops title extraction before target/amount keywords and matches count queries', () {
      final snap = _buildSnapshot();
      final now = DateTime(2026, 12, 3);

      final goalRes = router.route(
        userQuery: 'Create a goal for Laptop target 80000 by Dec 2027',
        snapshot: snap,
        isCurrent: () => true,
        now: now,
      );
      expect(goalRes.handled, isTrue);
      expect(goalRes.nextSlotTurn?.collectedSlots['title'], 'Laptop');
      expect(goalRes.nextSlotTurn?.collectedSlots['targetAmount'], 80000.0);
      expect(goalRes.clarification?.field, 'targetDate');

      final goalDone = router.route(
        userQuery: '2027-12-31',
        snapshot: snap,
        isCurrent: () => true,
        activeTurn: goalRes.nextSlotTurn,
        now: now,
      );
      expect(goalDone.actions, hasLength(1));
      expect(goalDone.actions.single.payload['title'], 'Laptop');
      expect(goalDone.actions.single.payload['targetAmount'], 80000.0);

      final acctCount = router.route(
        userQuery: 'how many accounts do i have',
        snapshot: snap,
        isCurrent: () => true,
      );
      expect(acctCount.handled, isTrue);
      expect(acctCount.replyMessage, contains('2 active accounts'));
      expect(acctCount.replyMessage, contains('HDFC Savings'));

      final goalCount = router.route(
        userQuery: 'how many goals do i have',
        snapshot: snap,
        isCurrent: () => true,
      );
      expect(goalCount.handled, isTrue);
      expect(goalCount.replyMessage, contains('2 active goals'));
      expect(goalCount.replyMessage, contains('Emergency Fund'));
    });
  });
}
