import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/theme/app_icons.dart';

void main() {
  test('account types use stable financial glyphs across screens', () {
    expect(
      GoalXIcons.accountType('mutualFund'),
      Icons.show_chart_outlined,
    );
    expect(
      GoalXIcons.accountType('bankSavings'),
      Icons.account_balance_outlined,
    );
    expect(
      GoalXIcons.accountType('fixedDeposit'),
      Icons.lock_clock_outlined,
    );
    expect(GoalXIcons.accountType('piggyBank'), Icons.savings_outlined);
    expect(
      GoalXIcons.accountType('unknown'),
      Icons.account_balance_wallet_outlined,
    );
  });

  test('navigation exposes distinct selected states', () {
    expect(GoalXIcons.dashboard, isNot(GoalXIcons.dashboardSelected));
    expect(GoalXIcons.accounts, isNot(GoalXIcons.accountsSelected));
    expect(GoalXIcons.settings, isNot(GoalXIcons.settingsSelected));
  });
}
