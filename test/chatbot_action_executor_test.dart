import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:goal_x/controllers/account_controller.dart';
import 'package:goal_x/controllers/goal_controller.dart';
import 'package:goal_x/controllers/transaction_controller.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/modules/ai_chatbot/models/chatbot_action.dart';
import 'package:goal_x/modules/ai_chatbot/services/chatbot_action_executor.dart';
import 'package:goal_x/services/ledger_math.dart';
import 'package:goal_x/services/ledger_service.dart';

class _FakeAccountController extends AccountController {
  @override
  // Test double intentionally skips database and refresh-service startup.
  // ignore: must_call_super
  void onInit() {}

  @override
  void onClose() {}

  @override
  Future<void> fetchAccounts() async {}
}

class _FakeTransactionController extends TransactionController {
  bool updateCalled = false;
  double? balanceSeenByController;

  @override
  // Test double intentionally skips database and refresh-service startup.
  // ignore: must_call_super
  void onInit() {}

  @override
  void onClose() {}

  @override
  Future<List<AccountTransaction>> fetchTransactions() async => transactions;

  @override
  Future<bool> updateTransaction({
    required AccountTransaction oldTransaction,
    required double newAmount,
    required String newType,
    required DateTime newDate,
    String? newNote,
  }) async {
    updateCalled = true;
    final account = AccountController.to.accounts.single;
    balanceSeenByController = account.currentBalance;
    account.currentBalance = LedgerMath.replaceOnAccountBalance(
      balance: account.currentBalance,
      oldTransactionType: oldTransaction.type,
      oldAmount: oldTransaction.amount,
      newTransactionType: newType,
      newAmount: newAmount,
    );
    return true;
  }
}

class _FakeLedgerService extends LedgerService {
  @override
  Future<LedgerValidationResult> validateUpdate({
    required AccountTransaction oldTransaction,
    required double newAmount,
    required String newType,
    required DateTime newDate,
    String? newNote,
  }) async {
    return const LedgerValidationResult.success();
  }
}

class _FakeGoalController extends GoalController {
  SavingsGoal? addedGoal;
  bool throwAfterAdd = false;

  @override
  // Test double intentionally skips database and reminder startup.
  // ignore: must_call_super
  void onInit() {}

  @override
  void onClose() {}

  @override
  Future<List<SavingsGoal>> fetchGoals() async => goals;

  @override
  Future<void> addGoal(SavingsGoal goal) async {
    addedGoal = goal;
    goals.add(goal);
    if (throwAfterAdd) {
      throw StateError('refresh failed after local commit');
    }
  }
}

void main() {
  group('ChatbotActionEntityResolver', () {
    test('rejects an ambiguous normalized account name', () {
      final accounts = [
        Account(
          name: 'Primary Savings',
          accountType: AccountType.bankSavings.name,
          currentBalance: 1000,
        ),
        Account(
          name: ' primary savings ',
          accountType: AccountType.other.name,
          currentBalance: 2000,
        ),
      ];

      final result = ChatbotActionEntityResolver.resolve<Account>(
        candidates: accounts,
        uuidOf: (account) => account.uuid,
        labelOf: (account) => account.name,
        requestedUuid: '',
        requestedLabel: 'PRIMARY SAVINGS',
        entityName: 'account',
        uuidField: 'accountUuid',
        labelField: 'accountName',
      );

      expect(result.isResolved, isFalse);
      expect(result.error, contains('More than one account'));
    });

    test('does not select the first account when no selector is supplied', () {
      final account = Account(
        name: 'Only Account',
        accountType: AccountType.bankSavings.name,
        currentBalance: 1000,
      );

      final result = ChatbotActionEntityResolver.resolve<Account>(
        candidates: [account],
        uuidOf: (candidate) => candidate.uuid,
        labelOf: (candidate) => candidate.name,
        requestedUuid: '',
        requestedLabel: '',
        entityName: 'account',
        uuidField: 'accountUuid',
        labelField: 'accountName',
      );

      expect(result.isResolved, isFalse);
      expect(result.error, contains('Specify accountUuid or accountName'));
    });
  });

  test('AI type change delegates sign handling to TransactionController',
      () async {
    Get.testMode = true;
    final accountController = _FakeAccountController();
    final transactionController = _FakeTransactionController();
    Get.put<AccountController>(accountController);
    Get.put<TransactionController>(transactionController);
    Get.put<LedgerService>(_FakeLedgerService());

    final account = Account(
      name: 'Primary Savings',
      accountType: AccountType.bankSavings.name,
      currentBalance: 900,
      uuid: 'account-1',
    );
    accountController.accounts.add(account);
    transactionController.transactions.add(
      AccountTransaction(
        id: 1,
        uuid: 'transaction-1',
        accountId: 1,
        accountUuid: account.uuid,
        accountName: account.name,
        amount: 100,
        date: DateTime.utc(2026, 7, 1),
        type: TransactionType.credit.name,
        goalUuid: 'goal-1',
      ),
    );

    final result = await ChatbotActionExecutor().execute(
      const ChatbotAction(
        type: ChatbotActionType.updateTransaction,
        payload: {
          'transactionUuid': 'transaction-1',
          'amount': 50,
          'type': 'debit',
        },
      ),
    );

    expect(result.success, isTrue);
    expect(transactionController.updateCalled, isTrue);
    expect(transactionController.balanceSeenByController, 900);
    expect(account.currentBalance, 750);

    Get.reset();
  });

  group('recurring create_goal action', () {
    late _FakeGoalController goalController;

    setUp(() {
      Get.testMode = true;
      goalController = _FakeGoalController();
      Get.put<GoalController>(goalController);
    });

    tearDown(Get.reset);

    test('step-up proposal maps the reviewed rule and rejects payment growth',
        () async {
      final payload = <String, dynamic>{
        'title': 'Appraisal saving',
        'goalMode': 'recurringContribution',
        'cycleTargetAmount': 5000,
        'recurrenceFrequency': 'monthly',
        'recurrenceAnchorDate': '2099-08-05',
        'recurrenceEndType': 'ongoing',
        'stepUpPercent': 10,
        'stepUpIntervalMonths': 12,
      };
      final result = await ChatbotActionExecutor().execute(
          ChatbotAction(type: ChatbotActionType.createGoal, payload: payload));
      expect(result.success, isTrue);
      expect(goalController.addedGoal!.stepUpPercent, 10);
      expect(goalController.addedGoal!.stepUpIntervalMonths, 12);
      expect(goalController.addedGoal!.stepUpAnchorDate, DateTime(2099, 8, 5));
      final invalid = await ChatbotActionExecutor().execute(ChatbotAction(
          type: ChatbotActionType.createGoal,
          payload: {
            ...payload,
            'title': 'Different',
            'goalMode': 'recurringObligation'
          }));
      expect(invalid.success, isFalse);
    });

    test('rejects a recurring goal with no recurrence schedule', () async {
      final result = await ChatbotActionExecutor().execute(
        const ChatbotAction(
          type: ChatbotActionType.createGoal,
          payload: {
            'title': 'Home loan EMI',
            'goalMode': 'recurringObligation',
            'cycleTargetAmount': 32000,
          },
        ),
      );

      expect(result.success, isFalse);
      expect(result.message, contains('valid cycle amount, frequency'));
      expect(goalController.addedGoal, isNull);
    });

    test('accepts and maps a complete recurring obligation payload', () async {
      final result = await ChatbotActionExecutor().execute(
        const ChatbotAction(
          type: ChatbotActionType.createGoal,
          payload: {
            'title': 'Home loan EMI',
            'goalMode': 'recurringObligation',
            'cycleTargetAmount': 32000,
            'recurrenceFrequency': 'monthly',
            'recurrenceInterval': 1,
            'recurrenceAnchorDate': '2099-08-05',
            'recurrenceEndType': 'occurrenceCount',
            'recurrenceCount': 24,
            'fundingFrequency': 'monthly',
            'carryForward': false,
            'remindersEnabled': true,
            'priority': 'high',
            'type': 'loanPrepayment',
          },
        ),
      );

      expect(result.success, isTrue);
      final goal = goalController.addedGoal;
      expect(goal, isNotNull);
      expect(goal!.title, 'Home loan EMI');
      expect(goal.resolvedGoalMode, GoalMode.recurringObligation);
      expect(goal.targetAmount, 32000);
      expect(goal.cycleTargetAmount, 32000);
      expect(goal.overallTargetAmount, isNull);
      expect(goal.targetDate, isNull);
      expect(goal.resolvedRecurrenceFrequency, RecurrenceFrequency.monthly);
      expect(goal.recurrenceInterval, 1);
      expect(goal.recurrenceAnchorDate, DateTime(2099, 8, 5));
      expect(goal.resolvedRecurrenceEndType, RecurrenceEndType.occurrenceCount);
      expect(goal.recurrenceCount, 24);
      expect(goal.resolvedFundingFrequency, FundingFrequency.monthly);
      // Obligation reserves always carry forward so recorded excess cannot
      // disappear after an EMI is marked paid.
      expect(goal.carryForward, isTrue);
      expect(goal.remindersMuted, isFalse);
      expect(goal.priority, Priority.high.name);
      expect(goal.type, GoalType.loanPrepayment.name);
      expect(goal.schemaVersion, 4);
    });

    test('missing recurring reminder choice defaults safely off', () async {
      final result = await ChatbotActionExecutor().execute(
        const ChatbotAction(
          type: ChatbotActionType.createGoal,
          payload: {
            'title': 'Annual insurance premium',
            'goalMode': 'recurringObligation',
            'cycleTargetAmount': 24000,
            'recurrenceFrequency': 'yearly',
            'recurrenceInterval': 1,
            'recurrenceAnchorDate': '2099-09-01',
            'recurrenceEndType': 'ongoing',
            'fundingFrequency': 'monthly',
            'carryForward': true,
          },
        ),
      );

      expect(result.success, isTrue);
      expect(goalController.addedGoal?.remindersMuted, isTrue);
    });

    test('reports a postcommit controller error without hiding the local write',
        () async {
      goalController.throwAfterAdd = true;

      final result = await ChatbotActionExecutor().executeAll([
        const ChatbotAction(
          type: ChatbotActionType.createGoal,
          payload: {
            'title': 'Repair reserve',
            'targetAmount': 1000,
            'targetDate': '2099-09-01',
          },
        ),
      ]);

      expect(result.success, isFalse);
      expect(result.details?['failed'], contains(contains('refresh failed')));
      expect(goalController.addedGoal?.title, 'Repair reserve');
      expect(goalController.goals.single.uuid, goalController.addedGoal?.uuid);
    });
  });
}
