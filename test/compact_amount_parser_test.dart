import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/utils/compact_amount_parser.dart';

void main() {
  group('CompactAmountParser exact decimal formatting', () {
    test('groups exact totals without losing small fractional records', () {
      expect(CompactAmountParser.formatDecimal('999999999999.0000000000001'),
          '9,99,99,99,99,999.0000000000001');
      expect(CompactAmountParser.formatDecimal('0.0000000000001'),
          '0.0000000000001');
      expect(CompactAmountParser.formatDecimal('20000.000'), '20,000');
      expect(CompactAmountParser.formatDecimal('0.000'), '0');
      expect(CompactAmountParser.formatDecimal('1234.56700'), '1,234.567');
    });

    test('exact entry point requires an ungrouped non-negative decimal', () {
      for (final value in [
        '-0.1',
        '1e-13',
        'NaN',
        'Infinity',
        '1,000',
        '',
        '1.'
      ]) {
        expect(() => CompactAmountParser.formatDecimal(value),
            throwsArgumentError);
      }
    });

    test('existing double formatter retains grouping and scientific expansion',
        () {
      expect(CompactAmountParser.format(20000), '20,000');
      expect(CompactAmountParser.format(1e-13), '0.0000000000001');
      expect(CompactAmountParser.format(1.2345678901234e-7),
          '0.00000012345678901234');
      expect(
          CompactAmountParser.format(1e20), '10,00,00,00,00,00,00,00,00,000');
      expect(() => CompactAmountParser.format(-1), throwsArgumentError);
      expect(() => CompactAmountParser.format(double.infinity),
          throwsArgumentError);
    });
  });

  group('CompactAmountParser.parse', () {
    test('parses plain and grouped numeric amounts', () {
      expect(CompactAmountParser.parse('50000'), 50000);
      expect(CompactAmountParser.parse('50,000'), 50000);
      expect(CompactAmountParser.parse('1,20,00,000'), 12000000);
      expect(CompactAmountParser.parse('12,000,000'), 12000000);
    });

    test('parses supported suffixes case-insensitively', () {
      expect(CompactAmountParser.parse('50k'), 50000);
      expect(CompactAmountParser.parse('1.2 L'), 120000);
      expect(CompactAmountParser.parse('3.2 lakh'), 320000);
      expect(CompactAmountParser.parse('1.2 cr'), 12000000);
      expect(CompactAmountParser.parse('10 billion'), 10000000000);
    });

    test('rejects unknown, ambiguous, and malformed input', () {
      expect(CompactAmountParser.parse('1.2 crore rupees'), isNull);
      expect(CompactAmountParser.parse('1.2x'), isNull);
      expect(CompactAmountParser.parse('1,2,3'), isNull);
      expect(CompactAmountParser.parse('1..2 cr'), isNull);
      expect(CompactAmountParser.parse('-10k'), isNull);
      expect(CompactAmountParser.parse('NaN'), isNull);
    });
  });

  group('CompactAmountParser.normalize', () {
    test('expands shorthand and applies Indian grouping', () {
      expect(CompactAmountParser.normalize('50k'), '50,000');
      expect(CompactAmountParser.normalize('1.2 L'), '1,20,000');
      expect(CompactAmountParser.normalize('1.2 cr'), '1,20,00,000');
      expect(CompactAmountParser.normalize('3.2 lakh'), '3,20,000');
    });

    test('keeps decimal precision', () {
      expect(CompactAmountParser.normalize('1234.567'), '1,234.567');
    });

    test('preserves significant trailing zeroes after shorthand expansion', () {
      expect(CompactAmountParser.normalize('20k'), '20,000');
      expect(CompactAmountParser.normalize('45K'), '45,000');
      expect(CompactAmountParser.normalize('50K'), '50,000');
      expect(CompactAmountParser.normalize('2 L'), '2,00,000');
      expect(CompactAmountParser.normalize('1 cr'), '1,00,00,000');
    });
  });
}
