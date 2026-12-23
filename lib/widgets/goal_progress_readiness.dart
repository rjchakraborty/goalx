import 'package:flutter/material.dart';

import '../controllers/transaction_controller.dart';
import '../controllers/user_profile_controller.dart';

/// Presentation only: a local read does not establish cloud-ledger completeness.
class GoalProgressReadiness {
  GoalProgressReadiness.forGoal(String goalUuid) {
    final transactions = TransactionController.to;
    final sync = UserProfileController.to.initialFinancePresentationState;
    final local = transactions.loadState.value;
    hasSavedRecords =
        transactions.transactions.any((tx) => tx.goalUuid == goalUuid);
    isUnavailable = sync == InitialFinanceSyncState.failed ||
        local == TransactionLoadState.unavailable;
    isPending = sync == InitialFinanceSyncState.pending ||
        (sync == InitialFinanceSyncState.idle &&
            local == TransactionLoadState.loading &&
            !hasSavedRecords);
  }

  late final bool hasSavedRecords;
  late final bool isUnavailable;
  late final bool isPending;

  bool get needsQualification => isPending || isUnavailable;

  String get message => isPending
      ? 'Syncing saved activity…'
      : 'Saved activity could not refresh.';
}

class GoalProgressSyncNotice extends StatelessWidget {
  const GoalProgressSyncNotice({
    super.key,
    required this.readiness,
    required this.savedAmount,
    required this.targetAmount,
  });

  final GoalProgressReadiness readiness;
  final String? savedAmount;
  final String targetAmount;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (readiness.hasSavedRecords && savedAmount != null)
          Text(
            '$savedAmount saved on this device',
            style: theme.textTheme.bodySmall
                ?.copyWith(color: theme.colorScheme.onSurface),
          ),
        Text(
          targetAmount,
          style: theme.textTheme.bodySmall
              ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
        Text(
          readiness.message,
          style: theme.textTheme.bodySmall
              ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
      ],
    );
  }
}
