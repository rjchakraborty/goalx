import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/goal_occurrence.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/modules/ai_chatbot/models/sara_tool_contract.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/tools/sara_programmatic_tool_router.dart';
import 'package:goal_x/modules/ai_chatbot/services/sara_finance_snapshot.dart';

void main() {
  test('SaraAppDestination stays frozen at 8 enum values and routes v1.2.0 Plan sub-routes',
      () {
    expect(SaraAppDestination.values.length, 8);

    final snap = SaraFinanceSnapshot.fromRecords(
      ownerUid: 'u1',
      conversationId: 'c1',
      sessionEpoch: 1,
      asOf: DateTime(2026, 12, 10),
      goals: const <SavingsGoal>[],
      accounts: const <Account>[],
      transactions: const <AccountTransaction>[],
      occurrences: const <GoalOccurrence>[],
      preferences: const <String, dynamic>{
        'currency': 'INR',
        'currencyConfigured': true,
        'smartSuggestions': true,
      },
    );
    const router = SaraProgrammaticToolRouter();

    final billsNav = router.route(
      userQuery: 'Open 12 month bills radar',
      snapshot: snap,
      isCurrent: () => true,
    );
    expect(billsNav.handled, isTrue);
    expect(billsNav.navigationDestination, SaraAppDestination.dashboard);
    expect(billsNav.navigationArgs?['homeDestination'], 'plan');
    expect(billsNav.navigationArgs?['planSubRoute'], 'billsRadar');

    final fireNav = router.route(
      userQuery: 'Open FIRE simulator',
      snapshot: snap,
      isCurrent: () => true,
    );
    expect(fireNav.handled, isTrue);
    expect(fireNav.navigationDestination, SaraAppDestination.dashboard);
    expect(fireNav.navigationArgs?['homeDestination'], 'plan');
    expect(fireNav.navigationArgs?['planSubRoute'], 'simulateLab');
    expect(fireNav.navigationArgs?['simulator'], 'fire');

    final genericSimNav = router.route(
      userQuery: 'Open simulate lab',
      snapshot: snap,
      isCurrent: () => true,
    );
    expect(genericSimNav.handled, isTrue);
    expect(genericSimNav.navigationArgs?['planSubRoute'], 'simulateLab');
  });
}
