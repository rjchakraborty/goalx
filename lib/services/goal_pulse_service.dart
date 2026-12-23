import '../models/account_transaction.dart';
import '../models/savings_goal.dart';
import 'ledger_math.dart';

class GoalPulseSnapshot {
  const GoalPulseSnapshot({
    required this.monthStart,
    required this.monthOpeningProgress,
    required this.monthTarget,
    required this.currentMonthActual,
    required this.gap,
    required this.recommendedFuturePace,
  });

  final DateTime monthStart;
  final double monthOpeningProgress;
  final double monthTarget;
  final double currentMonthActual;
  final double gap;
  final double recommendedFuturePace;

  bool get achieved => monthTarget > 0 && gap <= 0;
}

class GoalPulseService {
  const GoalPulseService._();

  static GoalPulseSnapshot calculate({
    required SavingsGoal goal,
    required Iterable<AccountTransaction> transactions,
    required DateTime now,
  }) {
    final monthStart = DateTime(now.year, now.month);
    final relevant = transactions.where(
      (transaction) =>
          transaction.goalUuid == goal.uuid &&
          transaction.deletedAt == null &&
          !transaction.date.isAfter(now),
    );

    var opening = 0.0;
    var thisMonth = 0.0;
    for (final transaction in relevant) {
      final effect = transaction.type == TransactionType.credit.name
          ? transaction.amount
          : -transaction.amount;
      if (transaction.date.isBefore(monthStart)) {
        opening = LedgerMath.addAmounts(opening, effect);
      } else {
        thisMonth = LedgerMath.addAmounts(thisMonth, effect);
      }
    }

    final commitment = goal.monthlyCommitment ?? 0;
    final remainingAtOpening =
        LedgerMath.subtractAmounts(goal.targetAmount, opening)
            .clamp(0, double.infinity);
    final monthTarget = commitment.clamp(0, remainingAtOpening).toDouble();
    final gap = LedgerMath.subtractAmounts(monthTarget, thisMonth)
        .clamp(0, double.infinity)
        .toDouble();
    final currentProgress = LedgerMath.addAmounts(opening, thisMonth);
    final remainingNow =
        LedgerMath.subtractAmounts(goal.targetAmount, currentProgress)
            .clamp(0, double.infinity)
            .toDouble();
    final remainingMonths = _inclusiveMonths(now, goal.targetDate);

    return GoalPulseSnapshot(
      monthStart: monthStart,
      monthOpeningProgress: opening,
      monthTarget: monthTarget,
      currentMonthActual: thisMonth,
      gap: gap,
      recommendedFuturePace:
          remainingMonths > 0 ? remainingNow / remainingMonths : remainingNow,
    );
  }

  static int _inclusiveMonths(DateTime from, DateTime? target) {
    if (target == null || target.isBefore(from)) return 0;
    return ((target.year - from.year) * 12) + target.month - from.month + 1;
  }
}
