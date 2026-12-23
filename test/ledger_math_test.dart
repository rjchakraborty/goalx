import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/services/ledger_math.dart';

void main() {
  group('LedgerDecimal summary arithmetic', () {
    test('keeps mixed scales until the final compatibility conversion', () {
      final saved = LedgerDecimal.zero.addAmount(999999999999).addAmount(1e-13);
      final out = LedgerDecimal.fromAmount(999999999999);
      expect(saved.decimal, '999999999999.0000000000001');
      expect(saved.subtract(out).decimal, '0.0000000000001');
      expect(out.subtract(saved).decimal, '-0.0000000000001');
      expect(saved.subtract(out).toDouble(), 1e-13);
      expect(out.subtract(saved).absoluteDecimal, '0.0000000000001');
    });

    test('expands stored exponents and normalizes exact cancellation', () {
      expect(LedgerDecimal.fromAmount(1e20).decimal, '100000000000000000000');
      expect(LedgerDecimal.fromAmount(1.234e-7).decimal, '0.0000001234');
      final zero = LedgerDecimal.fromAmount(-0.1).addAmount(0.1);
      expect(zero.decimal, '0');
      expect(zero.isNegative, isFalse);
      expect(LedgerDecimal.fromAmount(-0.0).decimal, '0');
    });

    test('finite inputs can have an exact total beyond double range', () {
      expect(LedgerDecimal.fromAmount(1e308).addAmount(1e308).decimal,
          '2${'0' * 308}');
      expect(
          () => LedgerDecimal.fromAmount(double.infinity), throwsArgumentError);
      expect(() => LedgerDecimal.fromAmount(double.nan), throwsArgumentError);
    });
  });

  group('LedgerMath', () {
    test(
        'decimal arithmetic preserves fractional precision and small exponents',
        () {
      expect(LedgerMath.addAmounts(0.1, 0.2), 0.3);
      expect(LedgerMath.subtractAmounts(0.3, 0.1), 0.2);
      expect(LedgerMath.addAmounts(100.125, 0.005), 100.13);
      expect(LedgerMath.subtractAmounts(1e-7, 9e-8), 1e-8);
      expect(LedgerMath.addAmounts(1e20, 1e20), 2e20);
      expect(LedgerMath.subtractAmounts(-0.1, 0.2), -0.3);
      expect(LedgerMath.addAmounts(double.infinity, 1), double.infinity);
      expect(LedgerMath.multiplyByCount(0.1, 3), 0.3);
      expect(LedgerMath.multiplyByCount(-0.005, 3), -0.015);
      expect(LedgerMath.multiplyByCount(0.1, 0), 0);
    });

    test('saving adds new money even when it exceeds the account balance', () {
      expect(
        LedgerMath.applyToAccountBalance(
          balance: 45,
          transactionType: 'credit',
          amount: 20000,
        ),
        20045,
      );
    });

    test('taking money out reduces the account balance', () {
      expect(
        LedgerMath.applyToAccountBalance(
          balance: 7500,
          transactionType: 'debit',
          amount: 1000,
        ),
        6500,
      );
    });

    test('reversal exactly undoes either transaction direction', () {
      for (final type in ['credit', 'debit']) {
        final applied = LedgerMath.applyToAccountBalance(
          balance: 10000,
          transactionType: type,
          amount: 1250,
        );
        expect(
          LedgerMath.reverseFromAccountBalance(
            balance: applied,
            transactionType: type,
            amount: 1250,
          ),
          10000,
        );
      }
    });

    test('changing a contribution to a withdrawal uses the correct sign', () {
      expect(
        LedgerMath.replaceOnAccountBalance(
          balance: 900,
          oldTransactionType: 'credit',
          oldAmount: 100,
          newTransactionType: 'debit',
          newAmount: 50,
        ),
        750,
      );
    });

    test('legacy allocations retain their original reversal and edit signs',
        () {
      for (final version in [1, 2, 3]) {
        expect(
            LedgerMath.reverseFromAccountBalance(
                balance: 900,
                transactionType: 'credit',
                amount: 100,
                schemaVersion: version),
            1000);
        expect(
            LedgerMath.replaceOnAccountBalance(
                balance: 900,
                oldTransactionType: 'credit',
                oldAmount: 100,
                newTransactionType: 'debit',
                newAmount: 50,
                schemaVersion: version),
            1050);
      }
    });

    test('goal progress is contributions minus withdrawals', () {
      expect(
        LedgerMath.goalProgress([
          (type: 'credit', amount: 5000),
          (type: 'debit', amount: 1200),
          (type: 'credit', amount: 700),
        ]),
        4500,
      );
    });
  });
}
