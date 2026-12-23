import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/services/firebase_app_check_service.dart';

void main() {
  test('allows only configured App Check web hosts by default', () {
    expect(FirebaseAppCheckService.isTrustedWebHost('goalx.web.app'), isTrue);
    expect(
      FirebaseAppCheckService.isTrustedWebHost('GOALX.FIREBASEAPP.COM'),
      isTrue,
    );
    expect(FirebaseAppCheckService.isTrustedWebHost('localhost'), isTrue);
    expect(FirebaseAppCheckService.isTrustedWebHost('127.0.0.1'), isTrue);

    expect(
      FirebaseAppCheckService.isTrustedWebHost(
        'goalx--release-preview.web.app',
      ),
      isFalse,
    );
    expect(FirebaseAppCheckService.isTrustedWebHost('attacker.example'), isFalse);
  });
}
