import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/controllers/user_profile_controller.dart';
import 'package:goal_x/models/user_profile.dart';

// Controlled asynchronous boundary coverage; real Firebase/UI acceptance is
// separately required. No test claims that a held future is a provider reply.
void main() {
  UserProfile profile({String uid = 'owner', bool deleted = false}) =>
      UserProfile(
        firebaseUid: uid,
        name: 'Profile',
        preferredCurrency: 'USD',
        isDeleted: deleted,
        createdAt: DateTime.utc(2026),
      );

  test('manual sync waits for profile hydration despite an existing cache',
      () async {
    final hydration = Completer<void>();
    var financeStarts = 0;
    var loaded = profile();
    final waiting = UserProfileController.waitForProfileReadiness(
        hydration: hydration.future,
        ownerUid: 'owner',
        isCurrent: () => true,
        profile: () => loaded);
    final sync = waiting.then((ready) {
      if (ready) financeStarts++;
    });
    await Future<void>.delayed(Duration.zero);
    expect(financeStarts, 0);
    loaded = profile();
    hydration.complete();
    await sync;
    expect(financeStarts, 1);
  });

  test('owner/session change suppresses continuation and profile access',
      () async {
    final hydration = Completer<void>();
    var current = true;
    var profileReads = 0;
    final waiting = UserProfileController.waitForProfileReadiness(
        hydration: hydration.future,
        ownerUid: 'owner',
        isCurrent: () => current,
        profile: () {
          profileReads++;
          return profile();
        });
    current = false;
    hydration.complete();
    expect(await waiting, isFalse);
    expect(profileReads, 0);
  });

  test('same owner hydration failure blocks sync even with cached profile',
      () async {
    final hydration = Completer<void>();
    final failure = StateError('Profile server read failed');
    final waiting = UserProfileController.waitForProfileReadiness(
        hydration: hydration.future,
        ownerUid: 'owner',
        isCurrent: () => true,
        profile: () => profile());
    final assertion = expectLater(waiting, throwsA(same(failure)));
    hydration.completeError(failure);
    await assertion;
  });

  test('stale owner hydration failure does not show an error for new session',
      () async {
    final hydration = Completer<void>();
    var current = true;
    final waiting = UserProfileController.waitForProfileReadiness(
        hydration: hydration.future,
        ownerUid: 'owner',
        isCurrent: () => current,
        profile: () => profile(uid: 'new-owner'));
    current = false;
    hydration.completeError(StateError('Old owner read failed'));
    expect(await waiting, isFalse);
  });

  for (final state in ['absent', 'foreign', 'deleted']) {
    test('completed hydration rejects $state profile before financial sync',
        () async {
      final UserProfile? loaded = switch (state) {
        'foreign' => profile(uid: 'other'),
        'deleted' => profile(deleted: true),
        _ => null,
      };
      await expectLater(
          UserProfileController.waitForProfileReadiness(
              hydration: Future<void>.value(),
              ownerUid: 'owner',
              isCurrent: () => true,
              profile: () => loaded),
          throwsStateError);
    });
  }

  test('hung hydration times out without starting finance on late completion',
      () async {
    final hydration = Completer<void>();
    var financeStarts = 0;
    final waiting = UserProfileController.waitForProfileReadiness(
            hydration: hydration.future,
            ownerUid: 'owner',
            isCurrent: () => true,
            profile: () => profile(),
            timeout: const Duration(milliseconds: 10))
        .then((ready) {
      if (ready) financeStarts++;
    });
    await expectLater(waiting, throwsA(isA<TimeoutException>()));
    hydration.complete();
    await Future<void>.delayed(Duration.zero);
    expect(financeStarts, 0);
  });

  test(
      'same-owner refresh joins latest hydration without dropping original tap',
      () async {
    final originalRead = Completer<void>();
    final refreshedRead = Completer<void>();
    var generation = 1;
    var financeStarts = 0;
    final waiting = UserProfileController.waitForProfileReadiness(
        hydration: originalRead.future,
        ownerUid: 'owner',
        isCurrent: () => true,
        profile: () => profile(),
        hydrationGeneration: () => generation,
        latestHydration: () => refreshedRead.future);
    final completed = waiting.then((ready) {
      if (ready) financeStarts++;
    });
    generation = 2;
    originalRead.complete();
    await Future<void>.delayed(Duration.zero);
    expect(financeStarts, 0);
    refreshedRead.complete();
    await completed;
    expect(financeStarts, 1);
  });

  test('superseded read failure cannot hide latest same-owner failure',
      () async {
    final oldRead = Completer<void>();
    final latestRead = Completer<void>();
    var generation = 1;
    final latestFailure = StateError('Latest profile verification failed');
    final waiting = UserProfileController.waitForProfileReadiness(
        hydration: oldRead.future,
        ownerUid: 'owner',
        isCurrent: () => true,
        profile: () => profile(),
        hydrationGeneration: () => generation,
        latestHydration: () => latestRead.future);
    final assertion = expectLater(waiting, throwsA(same(latestFailure)));
    generation = 2;
    oldRead.completeError(StateError('Superseded read failed'));
    await Future<void>.delayed(Duration.zero);
    latestRead.completeError(latestFailure);
    await assertion;
  });

  test('refresh cannot extend overall hydration deadline', () async {
    final oldRead = Completer<void>();
    final latestRead = Completer<void>();
    var generation = 1;
    final waiting = UserProfileController.waitForProfileReadiness(
        hydration: oldRead.future,
        ownerUid: 'owner',
        isCurrent: () => true,
        profile: () => profile(),
        hydrationGeneration: () => generation,
        latestHydration: () => latestRead.future,
        timeout: const Duration(milliseconds: 20));
    final assertion = expectLater(waiting, throwsA(isA<TimeoutException>()));
    generation = 2;
    oldRead.complete();
    await assertion;
    latestRead.complete();
  });

  test('replacement wakes original tap while superseded SDK read stays hung',
      () async {
    final hungRead = Completer<void>();
    final latestRead = Completer<void>();
    var replacement = Completer<void>();
    var generation = 1;
    final waiting = UserProfileController.waitForProfileReadiness(
        hydration: hungRead.future,
        ownerUid: 'owner',
        isCurrent: () => true,
        profile: () => profile(),
        hydrationGeneration: () => generation,
        latestHydration: () => latestRead.future,
        hydrationReplacement: () => replacement.future);
    generation = 2;
    final priorSignal = replacement;
    replacement = Completer<void>();
    priorSignal.complete();
    latestRead.complete();
    expect(await waiting.timeout(const Duration(seconds: 1)), isTrue);
    expect(hungRead.isCompleted, isFalse);
    // A late old SDK failure must still have an observer after replacement.
    hungRead.completeError(StateError('Superseded delayed provider failure'));
    await Future<void>.delayed(Duration.zero);
  });

  test('replacement exposes latest failure without waiting for hung old read',
      () async {
    final hungRead = Completer<void>();
    final latestRead = Completer<void>();
    var replacement = Completer<void>();
    var generation = 1;
    final failure = StateError('Latest profile read failed');
    final waiting = UserProfileController.waitForProfileReadiness(
        hydration: hungRead.future,
        ownerUid: 'owner',
        isCurrent: () => true,
        profile: () => profile(),
        hydrationGeneration: () => generation,
        latestHydration: () => latestRead.future,
        hydrationReplacement: () => replacement.future);
    final assertion = expectLater(waiting, throwsA(same(failure)));
    generation = 2;
    final priorSignal = replacement;
    replacement = Completer<void>();
    priorSignal.complete();
    await Future<void>.delayed(Duration.zero);
    latestRead.completeError(failure);
    await assertion;
    expect(hungRead.isCompleted, isFalse);
  });
}
