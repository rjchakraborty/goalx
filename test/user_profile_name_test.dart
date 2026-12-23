import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/models/user_profile.dart';

void main() {
  UserProfile profile(String name, {String? email}) => UserProfile(
        firebaseUid: 'test-owner',
        name: name,
        email: email,
        preferredCurrency: 'USD',
        createdAt: DateTime.utc(2026),
      );

  test('blank signed-in name uses email safely for display and initials', () {
    final user = profile('  ', email: 'example@example.test');
    expect(user.displayName, 'example');
    expect(user.initials, 'E');
  });

  test('blank signed-in name without email uses safe fallback', () {
    final user = profile('');
    expect(user.displayName, 'User');
    expect(user.initials, 'U');
  });

  test('malformed email cannot leave initials empty', () {
    final user = profile('', email: '@example.test');
    expect(user.displayName, 'User');
    expect(user.initials, 'U');
  });

  test('initials use first two nonempty words', () {
    final user = profile('  Ada   Lovelace  ');
    expect(user.displayName, 'Ada   Lovelace');
    expect(user.initials, 'AL');
  });
}
