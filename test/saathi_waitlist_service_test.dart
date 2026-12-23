import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/modules/billing/services/saathi_waitlist_service.dart';

void main() {
  test('waitlist email validation accepts normal and alternate account emails',
      () {
    expect(isValidSaathiWaitlistEmail('person@example.com'), isTrue);
    expect(
        isValidSaathiWaitlistEmail('  person+saathi@example.co.in  '), isTrue);
  });

  test('waitlist email validation rejects malformed and oversized values', () {
    expect(isValidSaathiWaitlistEmail(''), isFalse);
    expect(isValidSaathiWaitlistEmail('person@example'), isFalse);
    expect(isValidSaathiWaitlistEmail('person @example.com'), isFalse);
    final oversized = '${List.filled(245, 'a').join()}@example.com';
    expect(isValidSaathiWaitlistEmail(oversized), isFalse);
  });
}
