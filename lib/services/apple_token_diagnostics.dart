import 'dart:convert';

/// Inspect only comparison results. Never return token claims or credentials.
Map<String, bool> appleTokenChecks({
  required String token,
  required String expectedAudience,
  required String expectedNonce,
  required bool hasAuthorizationCode,
  DateTime? now,
}) {
  final checks = <String, bool>{
    'apple_token_decodable': false,
    'apple_authorization_code_present': hasAuthorizationCode,
  };
  try {
    final parts = token.split('.');
    if (parts.length != 3) return checks;
    final claims = jsonDecode(utf8.decode(base64Url.decode(
      base64Url.normalize(parts[1]),
    ))) as Map<String, dynamic>;
    final current = (now ?? DateTime.now()).millisecondsSinceEpoch ~/ 1000;
    final expiry = claims['exp'];
    final issued = claims['iat'];
    checks.addAll({
      'apple_token_decodable': true,
      'apple_audience_matches': claims['aud'] == expectedAudience,
      'apple_nonce_matches': claims['nonce'] == expectedNonce,
      'apple_issuer_matches': claims['iss'] == 'https://appleid.apple.com',
      'apple_token_current': expiry is num &&
          issued is num &&
          expiry > current &&
          issued <= current + 120,
      'apple_email_present':
          claims['email'] is String && (claims['email'] as String).isNotEmpty,
    });
  } catch (_) {
    // Diagnostic parsing is not authentication or signature verification.
  }
  return checks;
}
