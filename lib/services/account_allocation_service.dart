import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/services/ledger_math.dart';

/// Cash-truth allocation breakdown for a single active account.
class AccountAllocationSummary {
  const AccountAllocationSummary({
    required this.account,
    required this.totalBalance,
    required this.goalAllocated,
    required this.unallocatedFreeCash,
  });

  final Account account;
  final double totalBalance;
  final double goalAllocated;
  final double unallocatedFreeCash;

  bool get isOverAllocated => unallocatedFreeCash < -0.0001;
  double get overAllocatedBy => isOverAllocated ? -unallocatedFreeCash : 0.0;
}

/// Aggregated cash-truth allocation across all visible active accounts.
class PortfolioAllocationSummary {
  const PortfolioAllocationSummary({
    required this.totalBalance,
    required this.totalAllocated,
    required this.totalFreeCash,
    required this.overAllocatedCount,
    required this.byAccountUuid,
  });

  final double totalBalance;
  final double totalAllocated;
  final double totalFreeCash;
  final int overAllocatedCount;
  final Map<String, AccountAllocationSummary> byAccountUuid;

  bool get hasOverAllocation => overAllocatedCount > 0;
}

/// Computes exact cash allocated to active goals vs unallocated free cash per
/// account using [LedgerMath] decimal arithmetic.
class AccountAllocationService {
  const AccountAllocationService._();

  static PortfolioAllocationSummary summarize({
    required Iterable<Account> accounts,
    required Iterable<SavingsGoal> goals,
    required Iterable<AccountTransaction> transactions,
  }) {
    final activeGoalUuids = <String>{
      for (final goal in goals)
        if (goal.deletedAt == null && !goal.archived) goal.uuid,
    };

    // Accumulate net (credit - debit) per account -> per active goal.
    final perAccountGoalNet = <String, Map<String, double>>{};
    for (final tx in transactions) {
      if (tx.deletedAt != null) continue;
      if (!activeGoalUuids.contains(tx.goalUuid)) continue;
      if (tx.type != TransactionType.credit.name &&
          tx.type != TransactionType.debit.name) {
        continue;
      }
      final accountGoals =
          perAccountGoalNet.putIfAbsent(tx.accountUuid, () => <String, double>{});
      final delta = tx.type == TransactionType.credit.name
          ? tx.amount
          : -tx.amount;
      accountGoals[tx.goalUuid] =
          LedgerMath.addAmounts(accountGoals[tx.goalUuid] ?? 0.0, delta);
    }

    var totalBalance = 0.0;
    var totalAllocated = 0.0;
    var overAllocatedCount = 0;
    final byAccount = <String, AccountAllocationSummary>{};

    for (final account in accounts) {
      if (account.deletedAt != null || account.archived) continue;
      final goalNets = perAccountGoalNet[account.uuid] ?? const <String, double>{};
      var allocated = 0.0;
      for (final net in goalNets.values) {
        if (net > 0) {
          allocated = LedgerMath.addAmounts(allocated, net);
        }
      }
      final freeCash =
          LedgerMath.subtractAmounts(account.currentBalance, allocated);
      final summary = AccountAllocationSummary(
        account: account,
        totalBalance: account.currentBalance,
        goalAllocated: allocated,
        unallocatedFreeCash: freeCash,
      );
      byAccount[account.uuid] = summary;

      totalBalance = LedgerMath.addAmounts(totalBalance, account.currentBalance);
      totalAllocated = LedgerMath.addAmounts(totalAllocated, allocated);
      if (summary.isOverAllocated) {
        overAllocatedCount++;
      }
    }

    final totalFreeCash =
        LedgerMath.subtractAmounts(totalBalance, totalAllocated);

    return PortfolioAllocationSummary(
      totalBalance: totalBalance,
      totalAllocated: totalAllocated,
      totalFreeCash: totalFreeCash,
      overAllocatedCount: overAllocatedCount,
      byAccountUuid: Map<String, AccountAllocationSummary>.unmodifiable(byAccount),
    );
  }
}
