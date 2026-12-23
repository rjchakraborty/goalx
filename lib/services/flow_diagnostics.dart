import 'dart:async';
import 'dart:convert';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:flutter/foundation.dart';
import 'flow_log_store_stub.dart' if (dart.library.io) 'flow_log_store_io.dart'
    as local_log;

/// Production breadcrumbs contain stages and timings, never user payloads.
class FlowDiagnostics {
  FlowDiagnostics(this.flow)
      : id = '${DateTime.now().millisecondsSinceEpoch}-${++_sequence}' {
    event('started');
  }

  static int _sequence = 0;
  static int _failureSequence = 0;
  static bool _remoteReady = false;
  static Future<void> _pending = Future<void>.value();
  static final List<Future<void> Function()> _earlyReports = [];

  /// Install after Firebase core, before App Check, auth and storage consumers.
  static Future<void> initializeRemote() async {
    if (kIsWeb || kDebugMode || _remoteReady) return;
    try {
      final crashlytics = FirebaseCrashlytics.instance;
      await crashlytics.setCrashlyticsCollectionEnabled(true);
      await crashlytics.setCustomKey('diagnostic_schema', 3);
      _remoteReady = true;
      for (final report in List.of(_earlyReports)) {
        _enqueue(report);
      }
      _earlyReports.clear();
      await _pending;
    } catch (error, stack) {
      FlowDiagnostics('diagnostics')
          .event('remote_unavailable', error: error, stackTrace: stack);
    }
  }

  static void _enqueue(Future<void> Function() report) {
    _pending = _pending.then((_) => report()).catchError((Object _) {
      // Reporting must never change an application outcome.
    });
  }

  final String flow;
  final String id;
  final Stopwatch _clock = Stopwatch()..start();
  final List<String> _stages = [];
  final Map<String, bool> _checks = {};

  /// Bounded context survives exports that omit native breadcrumb logs.
  @visibleForTesting
  String failureSnapshot(String message) {
    final event = jsonDecode(message) as Map<String, dynamic>;
    final stages = List<String>.of(_stages);
    String encode() => jsonEncode({
          ...event,
          'at': DateTime.now().toUtc().toIso8601String(),
          'checks': _checks,
          'stages': stages,
        });
    var snapshot = encode();
    while (utf8.encode(snapshot).length > 1000 && stages.isNotEmpty) {
      stages.removeAt(0);
      snapshot = encode();
    }
    // Guard future callers with unusually long identifiers, without truncating JSON.
    return utf8.encode(snapshot).length <= 1000
        ? snapshot
        : jsonEncode({'trace': id, 'context_oversized': true});
  }

  void event(String stage,
      {Object? error,
      StackTrace? stackTrace,
      String? code,
      bool fatal = false,
      Map<String, bool> checks = const {}}) {
    code = error is FirebaseException ? error.code : code;
    final safeCode =
        code != null && RegExp(r'^[a-zA-Z0-9_-]{1,64}$').hasMatch(code)
            ? code
            : null;
    _stages.add(stage);
    if (_stages.length > 12) _stages.removeAt(0);
    _checks.addEntries(
        checks.entries.where((entry) => _allowedChecks.contains(entry.key)));
    final message = jsonEncode({
      'flow': flow,
      'trace': id,
      'stage': stage,
      'elapsedMs': _clock.elapsedMilliseconds,
      if (error != null) 'errorType': error.runtimeType.toString(),
      if (safeCode != null) 'code': safeCode,
      if (fatal) 'fatal': true,
      for (final entry in checks.entries)
        if (_allowedChecks.contains(entry.key)) entry.key: entry.value,
    });
    // Unlike debug-only logs, these sanitized breadcrumbs remain in releases.
    debugPrintSynchronously('GoalXFlow $message');
    unawaited(local_log.writeFlowBreadcrumb(message));
    if (!kIsWeb && !kDebugMode) {
      final snapshot = error == null ? null : failureSnapshot(message);
      Future<void> report() => _recordNative(
          message, stage, error, safeCode, fatal, stackTrace, snapshot);
      if (_remoteReady) {
        _enqueue(report);
      } else {
        if (_earlyReports.length == 100) _earlyReports.removeAt(0);
        _earlyReports.add(report);
      }
    }
  }

  static const _allowedChecks = {
    'apple_token_decodable',
    'apple_audience_matches',
    'apple_nonce_matches',
    'apple_issuer_matches',
    'apple_token_current',
    'apple_email_present',
    'apple_authorization_code_present',
  };

  Future<void> _recordNative(
      String message,
      String stage,
      Object? error,
      String? code,
      bool fatal,
      StackTrace? stackTrace,
      String? snapshot) async {
    try {
      if (Firebase.apps.isEmpty) return;
      final crashlytics = FirebaseCrashlytics.instance;
      await crashlytics.log('GoalXFlow $message');
      if (error != null) {
        // Fixed slots avoid unbounded keys. Each value carries its own trace/time;
        // native SDK custom keys can reflect later session state on export.
        await crashlytics.setCustomKey(
            'goalx_failure_${_failureSequence++ % 8}', snapshot!);
        // Do not forward exception messages: provider URLs can contain tokens.
        await crashlytics.recordError(
          StateError('$flow.$stage:${code ?? error.runtimeType}'),
          stackTrace,
          reason: 'GoalX $flow.$stage',
          information: [message],
          fatal: fatal,
        );
      }
    } catch (_) {
      // Diagnostics must never change the outcome of authentication or storage.
    }
  }
}
