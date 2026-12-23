import 'package:flutter/material.dart';

/// GoalX's semantic icon catalog.
///
/// Branded identities such as Sara use dedicated assets. Functional icons use
/// one familiar Material outline/rounded family so the same financial concept
/// never changes glyph between screens.
abstract final class GoalXIcons {
  static const IconData dashboard = Icons.home_outlined;
  static const IconData dashboardSelected = Icons.home_rounded;
  static const IconData plan = Icons.auto_graph_outlined;
  static const IconData planSelected = Icons.auto_graph_rounded;
  static const IconData payday = Icons.call_split_rounded;
  static const IconData accounts = Icons.account_balance_wallet_outlined;
  static const IconData accountsSelected = Icons.account_balance_wallet_rounded;
  static const IconData settings = Icons.settings_outlined;
  static const IconData settingsSelected = Icons.settings_rounded;
  static const IconData goal = Icons.track_changes_outlined;

  static IconData accountType(String accountType) {
    switch (accountType) {
      case 'mutualFund':
      case 'stock':
        return Icons.show_chart_outlined;
      case 'bankSavings':
        return Icons.account_balance_outlined;
      case 'fixedDeposit':
        return Icons.lock_clock_outlined;
      case 'piggyBank':
        return Icons.savings_outlined;
      default:
        return Icons.account_balance_wallet_outlined;
    }
  }

  static IconData goalType(String? goalType) {
    switch (goalType) {
      case 'emergency':
        return Icons.health_and_safety_outlined;
      case 'purchase':
        return Icons.shopping_bag_outlined;
      case 'loanPrepayment':
        return Icons.credit_score_outlined;
      case 'investment':
        return Icons.trending_up_outlined;
      case 'housing':
        return Icons.home_work_outlined;
      case 'education':
        return Icons.school_outlined;
      case 'insurance':
        return Icons.verified_user_outlined;
      case 'healthcare':
        return Icons.medical_services_outlined;
      default:
        return goal;
    }
  }
}
