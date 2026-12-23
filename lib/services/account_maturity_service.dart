import 'package:goal_x/models/account.dart';
import 'package:goal_x/utils/datetime_utils.dart';

class AccountMaturityInfo {
  const AccountMaturityInfo({
    this.annualYieldPercent,
    this.daysToMaturity,
    this.lockEndDate,
    this.isLocked = false,
    this.summaryBadge,
  });

  final double? annualYieldPercent;
  final int? daysToMaturity;
  final DateTime? lockEndDate;
  final bool isLocked;
  final String? summaryBadge;
}

class AccountMaturityReminder {
  const AccountMaturityReminder({
    required this.daysBefore,
    required this.when,
  });

  final int daysBefore;
  final DateTime when;
}

/// Evaluates yield, maturity, lock-in state, and 30d/7d reminder schedules
/// from persisted [Account] metadata without mutating account balances.
class AccountMaturityService {
  const AccountMaturityService._();

  static DateTime _dateOnly(DateTime date) {
    final local = date.toLocal();
    return DateTime(local.year, local.month, local.day);
  }

  static DateTime _addMonths(DateTime date, int months) {
    final totalMonths = (date.year * 12) + (date.month - 1) + months;
    final targetYear = totalMonths ~/ 12;
    final targetMonth = (totalMonths % 12) + 1;
    final lastDay = DateTime(targetYear, targetMonth + 1, 0).day;
    final targetDay = date.day <= lastDay ? date.day : lastDay;
    return DateTime(targetYear, targetMonth, targetDay);
  }

  static double? annualYieldOf(Account account) =>
      account.interestRate ?? account.averageReturn;

  static double defaultYieldForType(String accountType) => switch (accountType) {
        'mutualFund' => 10.0,
        'fixedDeposit' => 6.5,
        'bankSavings' => 3.5,
        _ => 0.0,
      };

  static AccountMaturityInfo evaluate(Account account, DateTime now) {
    final today = _dateOnly(now);
    final yieldPercent = annualYieldOf(account);
    final maturity =
        account.maturityDate != null ? _dateOnly(account.maturityDate!) : null;
    final daysToMaturity = maturity?.difference(today).inDays;

    final lockEndDate =
        account.lockingPeriod != null && account.lockingPeriod! > 0
            ? _addMonths(_dateOnly(account.created_at), account.lockingPeriod!)
            : null;
    final isLocked = lockEndDate != null && lockEndDate.isAfter(today);

    final parts = <String>[];
    if (yieldPercent != null && yieldPercent > 0) {
      final isMutual = account.accountType == AccountType.mutualFund.name ||
          (account.interestRate == null && account.averageReturn != null);
      final rateLabel = yieldPercent == yieldPercent.roundToDouble()
          ? yieldPercent.toStringAsFixed(0)
          : yieldPercent.toStringAsFixed(1);
      parts.add(isMutual ? '$rateLabel% est. p.a.' : '$rateLabel% p.a.');
    }

    if (daysToMaturity != null) {
      if (daysToMaturity < 0) {
        parts.add('Matured');
      } else if (daysToMaturity == 0) {
        parts.add('Matures today');
      } else if (daysToMaturity <= 365) {
        parts.add('Matures in ${daysToMaturity}d');
      } else {
        parts.add('Matures ${DateTimeUtils.formatTargetDate(maturity!)}');
      }
    }

    final lockedUntil = isLocked ? lockEndDate : null;
    if (lockedUntil != null) {
      final lockText = 'Locked until ${DateTimeUtils.formatTargetDate(lockedUntil)}';
      if (account.penalty != null && account.penalty! > 0) {
        final penaltyText = account.penalty == account.penalty!.roundToDouble()
            ? account.penalty!.toStringAsFixed(0)
            : account.penalty!.toStringAsFixed(1);
        parts.add('$lockText · $penaltyText% penalty');
      } else {
        parts.add(lockText);
      }
    } else if (account.penalty != null && account.penalty! > 0) {
      final penaltyText = account.penalty == account.penalty!.roundToDouble()
          ? account.penalty!.toStringAsFixed(0)
          : account.penalty!.toStringAsFixed(1);
      parts.add('$penaltyText% early penalty');
    }

    return AccountMaturityInfo(
      annualYieldPercent: yieldPercent,
      daysToMaturity: daysToMaturity,
      lockEndDate: lockEndDate,
      isLocked: isLocked,
      summaryBadge: parts.isEmpty ? null : parts.join(' · '),
    );
  }

  /// Returns valid future 09:00 local reminder instants (30d and 7d before maturity).
  static List<AccountMaturityReminder> reminderDates(
    DateTime maturityDate,
    DateTime now,
  ) {
    final maturity = _dateOnly(maturityDate);
    final morning = DateTime(maturity.year, maturity.month, maturity.day, 9);
    final candidates = <AccountMaturityReminder>[
      AccountMaturityReminder(
        daysBefore: 30,
        when: morning.subtract(const Duration(days: 30)),
      ),
      AccountMaturityReminder(
        daysBefore: 7,
        when: morning.subtract(const Duration(days: 7)),
      ),
    ];
    return candidates
        .where((c) => !c.when.isBefore(now))
        .toList(growable: false);
  }
}
