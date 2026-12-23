import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/utils/startup_destination.dart';

void main() {
  test('supported launch destinations are normalized', () {
    expect(startupDestination('/sara'), '/sara');
    expect(startupDestination('/saathi'), '/sara');
    for (final url in ['https://goalx.web.app/#/sara',
      'https://goalx.web.app/app#/sara']) {
      expect(startupDestination(Uri.parse(url).fragment), '/sara');
    }
  });
  test('unrecognized destinations cannot redirect outside the allowlist', () {
    for (final value in [null, '', '/home', '/auth', '/billing', '//evil.example',
      'https://evil.example', '/sara?next=/evil', '/sara/../auth',
      '%2Fsara', {'route': '/sara'}]) {
      expect(startupDestination(value), '/home', reason: '$value');
    }
  });
}
