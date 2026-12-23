import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/firebase/apple_credential.dart';
import 'package:sign_in_with_apple/sign_in_with_apple.dart';

void main() {
  AuthorizationCredentialAppleID response(String? token) =>
      AuthorizationCredentialAppleID(
        userIdentifier: 'subject',
        givenName: 'First',
        familyName: 'Last',
        email: 'private@example.com',
        identityToken: token,
        authorizationCode: 'authorization-code',
        state: null,
      );

  test('routes Apple ID tokens through the dedicated native credential branch',
      () {
    final old = OAuthProvider('apple.com')
        .credential(idToken: 'identity-token', rawNonce: 'raw-nonce');
    final corrected =
        appleFirebaseCredential(response('identity-token'), 'raw-nonce');
    // FlutterFire selects different native constructors using signInMethod.
    expect(old.signInMethod, 'oauth');
    expect(corrected.signInMethod, 'apple.com');
    final payload = corrected.asMap();
    expect(payload['idToken'], 'identity-token');
    expect(payload['rawNonce'], 'raw-nonce');
    expect(payload['accessToken'], isNull);
    expect(payload['givenName'], 'First');
    expect(payload['familyName'], 'Last');
    expect(payload.toString(), isNot(contains('authorization-code')));
    expect(payload.toString(), isNot(contains('private@example.com')));
  });
  test('rejects missing tokens before a Firebase request', () {
    for (final token in [null, '']) {
      expect(() => appleFirebaseCredential(response(token), 'nonce'),
          throwsFormatException);
    }
  });
}
