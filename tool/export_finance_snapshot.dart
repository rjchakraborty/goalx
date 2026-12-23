import 'dart:convert';
import 'dart:io';

import 'package:goal_x/data/local/hive/adapters/account_adapter.dart';
import 'package:goal_x/data/local/hive/adapters/account_transaction_adapter.dart';
import 'package:goal_x/data/local/hive/adapters/savings_goal_adapter.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:hive/hive.dart';

Future<void> main(List<String> arguments) async {
  if (arguments.length != 2) {
    stderr.writeln(
      'Usage: dart run tool/export_finance_snapshot.dart <hive-dir> <output-json>',
    );
    exitCode = 64;
    return;
  }

  Hive.registerAdapter(AccountAdapter());
  Hive.registerAdapter(AccountTransactionAdapter());
  Hive.registerAdapter(SavingsGoalAdapter());
  Hive.init(arguments.first);

  final accounts = await Hive.openBox<Account>('hive_accounts');
  final goals = await Hive.openBox<SavingsGoal>('hive_savings_goals');
  final transactions =
      await Hive.openBox<AccountTransaction>('hive_account_transactions');
  File(arguments.last).writeAsStringSync(
    jsonEncode({
      'accounts': accounts.values.map((item) => item.toJson()).toList(),
      'savings_goals': goals.values.map((item) => item.toJson()).toList(),
      'transactions': transactions.values.map((item) => item.toJson()).toList(),
    }),
  );
  stdout.writeln(
    'Stopped-device Hive read: '
    'accounts=${accounts.length} '
    'goals=${goals.length} '
    'transactions=${transactions.length}',
  );
  await Hive.close();
}
