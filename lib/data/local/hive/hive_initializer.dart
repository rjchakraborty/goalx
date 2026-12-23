import 'package:hive_flutter/hive_flutter.dart';
import 'package:goal_x/data/local/hive/adapters/account_adapter.dart';
import 'package:goal_x/data/local/hive/adapters/account_transaction_adapter.dart';
import 'package:goal_x/data/local/hive/adapters/conversation_context_adapter.dart';
import 'package:goal_x/data/local/hive/adapters/savings_goal_adapter.dart';
import 'package:goal_x/data/local/hive/adapters/goal_occurrence_adapter.dart';
import 'package:goal_x/data/local/hive/adapters/user_profile_adapter.dart';
import 'package:goal_x/data/local/hive/hive_box_names.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/conversation_state.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/models/goal_occurrence.dart';
import 'package:goal_x/models/user_profile.dart';

class HiveInitializer {
  HiveInitializer._();

  static final HiveInitializer instance = HiveInitializer._();

  bool _initialized = false;
  Future<void>? _initializing;

  late Box<SavingsGoal> _goalBox;
  late Box<Account> _accountBox;
  late Box<AccountTransaction> _transactionBox;
  late Box<UserProfile> _userProfileBox;
  late Box<ConversationContext> _conversationBox;
  late Box<Map> _ledgerMutationBox;
  late Box<Map> _syncOutboxBox;
  late Box<Map> _accountBalanceEventBox;
  late Box<GoalOccurrence> _goalOccurrenceBox;
  late Box<Map> _reviewedActionReceiptBox;
  late Box<Map> _financeOwnerStateBox;
  late Box<Map> _financeOwnerArchiveBox;

  Future<void> init() {
    if (_initialized) {
      return Future.value();
    }
    return _initializing ??= _init();
  }

  Future<void> _init() async {
    try {
      await Hive.initFlutter();
      _registerAdapters();

      _goalBox = await Hive.openBox<SavingsGoal>(HiveBoxNames.savingsGoals);
      _accountBox = await Hive.openBox<Account>(HiveBoxNames.accounts);
      _transactionBox =
          await Hive.openBox<AccountTransaction>(HiveBoxNames.transactions);
      _userProfileBox =
          await Hive.openBox<UserProfile>(HiveBoxNames.userProfiles);
      _conversationBox =
          await Hive.openBox<ConversationContext>(HiveBoxNames.conversations);
      _ledgerMutationBox =
          await Hive.openBox<Map>(HiveBoxNames.ledgerMutations);
      _syncOutboxBox = await Hive.openBox<Map>(HiveBoxNames.syncOutbox);
      _accountBalanceEventBox =
          await Hive.openBox<Map>(HiveBoxNames.accountBalanceEvents);
      _goalOccurrenceBox =
          await Hive.openBox<GoalOccurrence>(HiveBoxNames.goalOccurrences);
      _reviewedActionReceiptBox =
          await Hive.openBox<Map>(HiveBoxNames.reviewedActionReceipts);
      _financeOwnerStateBox =
          await Hive.openBox<Map>(HiveBoxNames.financeOwnerState);
      _financeOwnerArchiveBox =
          await Hive.openBox<Map>(HiveBoxNames.financeOwnerArchive);

      _initialized = true;
    } finally {
      _initializing = null;
    }
  }

  void _registerAdapters() {
    if (!Hive.isAdapterRegistered(SavingsGoalAdapter.typeIdValue)) {
      Hive.registerAdapter(SavingsGoalAdapter());
    }
    if (!Hive.isAdapterRegistered(AccountAdapter.typeIdValue)) {
      Hive.registerAdapter(AccountAdapter());
    }
    if (!Hive.isAdapterRegistered(AccountTransactionAdapter.typeIdValue)) {
      Hive.registerAdapter(AccountTransactionAdapter());
    }
    if (!Hive.isAdapterRegistered(UserProfileAdapter.typeIdValue)) {
      Hive.registerAdapter(UserProfileAdapter());
    }
    if (!Hive.isAdapterRegistered(ConversationContextAdapter.typeIdValue)) {
      Hive.registerAdapter(ConversationContextAdapter());
    }
    if (!Hive.isAdapterRegistered(GoalOccurrenceAdapter.typeIdValue)) {
      Hive.registerAdapter(GoalOccurrenceAdapter());
    }
  }

  Box<SavingsGoal> get goalBox => _goalBox;
  Box<Account> get accountBox => _accountBox;
  Box<AccountTransaction> get transactionBox => _transactionBox;
  Box<UserProfile> get userProfileBox => _userProfileBox;
  Box<ConversationContext> get conversationBox => _conversationBox;
  Box<Map> get ledgerMutationBox => _ledgerMutationBox;
  Box<Map> get syncOutboxBox => _syncOutboxBox;
  Box<Map> get accountBalanceEventBox => _accountBalanceEventBox;
  Box<GoalOccurrence> get goalOccurrenceBox => _goalOccurrenceBox;
  Box<Map> get reviewedActionReceiptBox => _reviewedActionReceiptBox;
  Box<Map> get financeOwnerStateBox => _financeOwnerStateBox;
  Box<Map> get financeOwnerArchiveBox => _financeOwnerArchiveBox;
}
