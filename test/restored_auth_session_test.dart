import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/firebase/restored_auth_session.dart';

class _User extends Fake implements User {
  _User(this.uid, [this.operation]);
  @override
  final String uid;
  final Future<void> Function()? operation;
  int reloads = 0;
  @override
  Future<void> reload() async {
    reloads++;
    await operation?.call();
  }
}

class _Auth extends Fake implements FirebaseAuth {
  _Auth(this.user);
  User? user;
  final _tokens = StreamController<User?>.broadcast();
  int signOuts = 0;
  @override
  User? get currentUser => user;
  @override
  Stream<User?> authStateChanges() => Stream.value(user);
  @override
  Stream<User?> idTokenChanges() async* {
    yield user;
    yield* _tokens.stream;
  }

  void replaceSession(User replacement) {
    user = replacement;
    _tokens.add(replacement);
  }

  void failTokenStream() => _tokens.addError(StateError('Token stream failed'));

  @override
  Future<void> signOut() async {
    signOuts++;
    user = null;
  }
}

void main() {
  test('signed-out startup performs no sign-out or account lookup', () async {
    final auth = _Auth(null);
    expect(await resolveRestoredAuthSession(auth), isNull);
    expect(auth.signOuts, 0);
  });

  test('valid restored owner is reloaded once and retained', () async {
    final user = _User('owner');
    final auth = _Auth(user);
    expect(await resolveRestoredAuthSession(auth), same(user));
    expect(user.reloads, 1);
    expect(auth.signOuts, 0);
  });

  for (final code in ['user-not-found', 'user-disabled']) {
    test('$code invalidates only the matching cached owner', () async {
      final user =
          _User('owner', () => Future.error(FirebaseAuthException(code: code)));
      final auth = _Auth(user);
      expect(await resolveRestoredAuthSession(auth), isNull);
      expect(auth.signOuts, 1);
    });
  }

  test('SDK-owned invalidation does not request another sign-out', () async {
    late _Auth auth;
    final user = _User('owner', () async {
      auth.user = null;
      throw FirebaseAuthException(code: 'user-not-found');
    });
    auth = _Auth(user);
    expect(await resolveRestoredAuthSession(auth), isNull);
    expect(auth.signOuts, 0);
  });

  for (final code in ['user-token-expired', 'invalid-user-token']) {
    test('$code accepts an already-cleared SDK session', () async {
      late _Auth auth;
      final user = _User('owner', () async {
        auth.user = null;
        throw FirebaseAuthException(code: code);
      });
      auth = _Auth(user);
      expect(await resolveRestoredAuthSession(auth), isNull);
      expect(auth.signOuts, 0);
    });

    for (final replacement in [false, true]) {
      test('$code preserves a present session (replacement: $replacement)',
          () async {
        late _Auth auth;
        final newUser = _User('replacement');
        final user = _User('owner', () async {
          if (replacement) {
            auth.user = newUser;
          }
          throw FirebaseAuthException(code: code);
        });
        auth = _Auth(user);
        await expectLater(
          resolveRestoredAuthSession(auth),
          throwsA(isA<FirebaseAuthException>()
              .having((error) => error.code, 'code', code)),
        );
        expect(auth.currentUser, same(replacement ? newUser : user));
        expect(auth.signOuts, 0);
      });
    }
  }

  test('unrelated error with a cleared SDK session still fails startup',
      () async {
    late _Auth auth;
    auth = _Auth(_User('owner', () async {
      auth.user = null;
      throw FirebaseAuthException(code: 'internal-error');
    }));
    await expectLater(
      resolveRestoredAuthSession(auth),
      throwsA(isA<FirebaseAuthException>()
          .having((error) => error.code, 'code', 'internal-error')),
    );
    expect(auth.signOuts, 0);
    expect(auth.currentUser, isNull);
  });

  test('a replacement identity is never signed out by an old result', () async {
    late _Auth auth;
    final replacement = _User('replacement');
    final user = _User('owner', () async {
      auth.user = replacement;
      throw FirebaseAuthException(code: 'user-not-found');
    });
    auth = _Auth(user);
    expect(await resolveRestoredAuthSession(auth), same(replacement));
    expect(auth.signOuts, 0);
  });

  test('network failure preserves the cached owner for offline access',
      () async {
    final user = _User(
        'owner',
        () => Future.error(
            FirebaseAuthException(code: 'network-request-failed')));
    final auth = _Auth(user);
    expect(await resolveRestoredAuthSession(auth), same(user));
    expect(auth.signOuts, 0);
  });

  test('unclassified verification errors remain retryable startup failures',
      () async {
    final auth = _Auth(_User('owner',
        () => Future.error(FirebaseAuthException(code: 'internal-error'))));
    await expectLater(resolveRestoredAuthSession(auth),
        throwsA(isA<FirebaseAuthException>()));
    expect(auth.signOuts, 0);
    expect(auth.currentUser, isNotNull);
  });

  testWidgets('bounded offline wait still handles a late invalidation',
      (tester) async {
    final reload = Completer<void>();
    final user = _User('owner', () => reload.future);
    final auth = _Auth(user);
    final startup = resolveRestoredAuthSession(auth);
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    expect(await startup, same(user));
    expect(auth.signOuts, 0);
    reload.completeError(FirebaseAuthException(code: 'user-not-found'));
    await tester.pump();
    expect(auth.currentUser, isNull);
    expect(auth.signOuts, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('late invalidation preserves a replacement owner',
      (tester) async {
    final reload = Completer<void>();
    final auth = _Auth(_User('owner', () => reload.future));
    final startup = resolveRestoredAuthSession(auth);
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    await startup;
    final replacement = _User('replacement');
    auth.user = replacement;
    reload.completeError(FirebaseAuthException(code: 'user-disabled'));
    await tester.pump();
    expect(auth.currentUser, same(replacement));
    expect(auth.signOuts, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('late transport failure is observed without an uncaught error',
      (tester) async {
    final reload = Completer<void>();
    final user = _User('owner', () => reload.future);
    final auth = _Auth(user);
    final startup = resolveRestoredAuthSession(auth);
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    expect(await startup, same(user));
    reload.completeError(FirebaseAuthException(code: 'internal-error'));
    await tester.pump();
    expect(auth.currentUser, same(user));
    expect(auth.signOuts, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('late old verification cannot sign out a new same-UID session',
      (tester) async {
    final reload = Completer<void>();
    final auth = _Auth(_User('owner', () => reload.future));
    final startup = resolveRestoredAuthSession(auth);
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    await startup;
    final reauthenticated = _User('owner');
    auth.replaceSession(reauthenticated);
    await tester.pump();
    reload.completeError(FirebaseAuthException(code: 'user-not-found'));
    await tester.pump();
    expect(auth.currentUser, same(reauthenticated));
    expect(auth.signOuts, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('token tracking error is an observed retryable startup failure',
      (tester) async {
    final reload = Completer<void>();
    final user = _User('owner', () => reload.future);
    final auth = _Auth(user);
    final startup = resolveRestoredAuthSession(auth);
    final failure = expectLater(startup, throwsStateError);
    await tester.pump();
    auth.failTokenStream();
    await tester.pump();
    reload.completeError(FirebaseAuthException(code: 'network-request-failed'));
    await tester.pump();
    await failure;
    expect(auth.currentUser, same(user));
    expect(auth.signOuts, 0);
    expect(tester.takeException(), isNull);
  });
}
