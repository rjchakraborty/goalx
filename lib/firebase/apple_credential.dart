import 'package:firebase_auth/firebase_auth.dart';
import 'package:sign_in_with_apple/sign_in_with_apple.dart';

OAuthCredential appleFirebaseCredential(
    AuthorizationCredentialAppleID apple, String rawNonce) {
  final token = apple.identityToken;
  if (token == null || token.isEmpty) {
    throw const FormatException('Apple did not return an identity token.');
  }
  // The generic OAuth iOS bridge can turn a missing access token into an empty
  // string. The dedicated Apple path sends the ID token and nonce without it.
  return AppleAuthProvider.credentialWithIDToken(
    token,
    rawNonce,
    AppleFullPersonName(
        givenName: apple.givenName, familyName: apple.familyName),
  );
}
