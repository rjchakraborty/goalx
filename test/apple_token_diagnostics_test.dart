import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/services/apple_token_diagnostics.dart';

void main() {
  final now = DateTime.utc(2026, 10, 18);
  final seconds = now.millisecondsSinceEpoch ~/ 1000;
  String token(Map<String, Object> claims) =>
      'header.${base64Url.encode(utf8.encode(jsonEncode(claims)))}.signature';
  Map<String, Object> claims() => {
        'aud': 'com.goal.finance',
        'nonce': 'expected-hash',
        'iss': 'https://appleid.apple.com',
        'iat': seconds,
        'exp': seconds + 300,
        'email': 'private@example.com',
        'sub': 'private-apple-subject',
      };
  Map<String, bool> inspect(Map<String, Object> payload) => appleTokenChecks(
        token: token(payload),
        expectedAudience: 'com.goal.finance',
        expectedNonce: 'expected-hash',
        hasAuthorizationCode: true,
        now: now,
      );

  test('only comparison booleans leave token inspection', () {
    final result = inspect(claims());
    expect(result.values, everyElement(isTrue));
    expect(jsonEncode(result), isNot(contains('private')));
    expect(jsonEncode(result), isNot(contains('expected-hash')));
    expect(jsonEncode(result), isNot(contains('com.goal.finance')));
  });
  test('distinguishes audience, nonce, issuer and clock rejection', () {
    final result = inspect({
      ...claims(),
      'aud': 'wrong-app',
      'nonce': 'wrong',
      'iss': 'wrong-issuer',
      'exp': seconds - 1
    });
    for (final key in [
      'apple_audience_matches',
      'apple_nonce_matches',
      'apple_issuer_matches',
      'apple_token_current'
    ]) {
      expect(result[key], isFalse, reason: key);
    }
    expect(result['apple_token_decodable'], isTrue);
  });
  test('malformed and future-issued tokens cannot look healthy', () {
    expect(
        appleTokenChecks(
            token: 'malformed',
            expectedAudience: 'app',
            expectedNonce: 'nonce',
            hasAuthorizationCode: false)['apple_token_decodable'],
        isFalse);
    expect(inspect({...claims(), 'iat': seconds + 600})['apple_token_current'],
        isFalse);
  });
}
