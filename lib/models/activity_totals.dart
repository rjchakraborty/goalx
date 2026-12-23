import 'account_transaction.dart';
import '../services/ledger_math.dart';

/// Recorded goal activity, independent of account-effect schema and pagination.
class ActivityTotals {
  const ActivityTotals({required this.saved, required this.tookOut})
      : _savedExact = null,
        _tookOutExact = null;

  ActivityTotals._(LedgerDecimal saved, LedgerDecimal tookOut)
      : _savedExact = saved,
        _tookOutExact = tookOut,
        saved = saved.toDouble(),
        tookOut = tookOut.toDouble();

  // Compatibility values; presentation uses the exact values below.
  final double saved;
  final double tookOut;
  final LedgerDecimal? _savedExact;
  final LedgerDecimal? _tookOutExact;

  LedgerDecimal get savedExact =>
      _savedExact ?? LedgerDecimal.fromAmount(saved);
  LedgerDecimal get tookOutExact =>
      _tookOutExact ?? LedgerDecimal.fromAmount(tookOut);
  LedgerDecimal get netRecordedChangeExact => savedExact.subtract(tookOutExact);

  double get netRecordedChange => netRecordedChangeExact.toDouble();

  /// The caller supplies the complete filtered set, rather than a visible page.
  factory ActivityTotals.fromTransactions(
      Iterable<AccountTransaction> transactions) {
    var saved = LedgerDecimal.zero;
    var tookOut = LedgerDecimal.zero;
    for (final transaction in transactions) {
      if (transaction.deletedAt != null) continue;
      switch (transaction.type) {
        case 'credit':
          saved = saved.addAmount(transaction.amount);
        case 'debit':
          tookOut = tookOut.addAmount(transaction.amount);
      }
    }
    return ActivityTotals._(saved, tookOut);
  }
}
