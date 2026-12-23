import 'dart:async';
import 'dart:convert';
import 'flow_diagnostics.dart';
import 'callable_stream_protocol.dart';
import 'callable_stream_result.dart'
    if (dart.library.js_interop) 'callable_stream_result_web.dart';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:crypto/crypto.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:goal_x/services/firebase_app_check_service.dart';
import 'package:goal_x/services/finance_owner_guard.dart';
import 'package:goal_x/storage/key_value_store.dart';
import 'package:goal_x/services/saathi_eligibility_service.dart';
import 'package:uuid/uuid.dart';

/// One request ID is kept until its result has been handled by the caller.
/// The provider prompt and generated text are never stored in this index.
class SaathiPendingRequest {
  const SaathiPendingRequest({
    required this.requestId,
    required this.feature,
    required this.sourceKey,
    required this.requestHash,
    required this.createdAtMillis,
  });

  final String requestId;
  final String feature;
  final String sourceKey;
  final String requestHash;
  final int createdAtMillis;

  Map<String, Object> toJson() => {
        'requestId': requestId,
        'feature': feature,
        'sourceKey': sourceKey,
        'requestHash': requestHash,
        'createdAtMillis': createdAtMillis,
      };

  static SaathiPendingRequest? fromJson(dynamic value) {
    if (value is! Map) return null;
    final id = value['requestId'];
    final feature = value['feature'];
    final sourceKey = value['sourceKey'];
    final requestHash = value['requestHash'];
    final created = value['createdAtMillis'];
    if (id is! String ||
        !Uuid.isValidUUID(fromString: id) ||
        feature is! String ||
        sourceKey is! String ||
        requestHash is! String ||
        requestHash.length != 64 ||
        created is! int) {
      return null;
    }
    return SaathiPendingRequest(
      requestId: id,
      feature: feature,
      sourceKey: sourceKey,
      requestHash: requestHash,
      createdAtMillis: created,
    );
  }
}

class SaathiPendingRequestStore {
  SaathiPendingRequestStore({GoalXKeyValueStore? storage})
      : _storage = storage ?? GoalXKeyValueStore();

  final GoalXKeyValueStore _storage;
  Future<void> _tail = Future<void>.value();

  String _key(String uid) => 'saathi_pending_requests_v1_$uid';

  List<SaathiPendingRequest> forUser(String uid) {
    final raw = _storage.read(_key(uid));
    if (raw == null) return const [];
    if (raw is! List) {
      throw const FormatException('Invalid saved Sara request state.');
    }
    final requests = raw.map(SaathiPendingRequest.fromJson).toList();
    if (requests.any((request) => request == null)) {
      throw const FormatException('Invalid saved Sara request state.');
    }
    return requests.cast<SaathiPendingRequest>();
  }

  Future<T> _serialized<T>(Future<T> Function() body) async {
    final previous = _tail;
    final done = Completer<void>();
    _tail = done.future;
    await previous;
    try {
      return await body();
    } finally {
      done.complete();
    }
  }

  Future<void> clearUser(String uid) =>
      _serialized(() => _storage.remove(_key(uid)));

  Future<({SaathiPendingRequest request, bool created})> getOrCreate({
    required String uid,
    required String feature,
    required String sourceKey,
    required String requestHash,
  }) =>
      _serialized(() async {
        final current = forUser(uid);
        for (final item in current) {
          if (item.feature == feature &&
              item.sourceKey == sourceKey &&
              item.requestHash == requestHash) {
            return (request: item, created: false);
          }
          if (item.feature == feature && item.sourceKey == sourceKey) {
            throw SaathiRequestPending(item.requestId);
          }
        }
        final created = SaathiPendingRequest(
          requestId: const Uuid().v4(),
          feature: feature,
          sourceKey: sourceKey,
          requestHash: requestHash,
          createdAtMillis: DateTime.now().millisecondsSinceEpoch,
        );
        final saved =
            [...current, created].map((item) => item.toJson()).toList();
        if (kIsWeb) {
          try {
            await _storage.writeDurableBatch({_key(uid): saved});
          } catch (_) {
            throw const SaathiRequestStorageUnavailable();
          }
        } else {
          await _storage.write(_key(uid), saved);
        }
        return (request: created, created: true);
      });

  Future<void> remove(String uid, String requestId) => _serialized(() async {
        final retained = forUser(uid)
            .where((item) => item.requestId != requestId)
            .map((item) => item.toJson())
            .toList();
        if (retained.isEmpty) {
          await _storage.remove(_key(uid));
        } else {
          await _storage.write(_key(uid), retained);
        }
      });
}

class SaathiAllowanceSnapshot {
  const SaathiAllowanceSnapshot({
    required this.dayKey,
    required this.limit,
    required this.remaining,
    required this.reserved,
    required this.spent,
    required this.resetAt,
    this.dailyAvailable,
    this.durableAvailable,
  });

  final String dayKey;
  final int limit;
  final int remaining;
  final int reserved;
  final int spent;
  final DateTime resetAt;
  final int? dailyAvailable;
  final int? durableAvailable;
  int get dailyRemaining => dailyAvailable ?? remaining;
  int get durableRemaining => durableAvailable ?? 0;

  factory SaathiAllowanceSnapshot.fromJson(Map<String, dynamic> json) {
    final dayKey = json['dayKey'];
    final limit = json['limit'];
    final remaining = json['remaining'];
    final reserved = json['reserved'];
    final spent = json['spent'];
    final resetAt = json['resetAt'];
    final version = json['creditContractVersion'];
    final hasBuckets = version == 2;
    const maxSafeInteger = 9007199254740991;
    if (version != null && !hasBuckets) {
      throw const FormatException('Unsupported Sara credit contract.');
    }
    if (dayKey is! String ||
        !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(dayKey) ||
        limit is! int ||
        limit < 50 ||
        limit > (hasBuckets ? maxSafeInteger : 100000) ||
        remaining is! int ||
        reserved is! int ||
        spent is! int ||
        remaining < 0 ||
        remaining > limit ||
        reserved < 0 ||
        spent < 0 ||
        remaining + reserved + spent != limit ||
        resetAt is! String) {
      throw const FormatException('Invalid Sara allowance response.');
    }
    final parsedReset = DateTime.tryParse(resetAt);
    if (parsedReset == null || !parsedReset.isUtc) {
      throw const FormatException('Invalid Sara reset time.');
    }
    int? dailyAvailable;
    int? durableAvailable;
    if (hasBuckets) {
      final daily = json['daily'];
      final durable = json['durable'];
      bool validBucket(dynamic value, String grantKey) {
        if (value is! Map) return false;
        for (final key in [grantKey, 'remaining', 'reserved', 'spent']) {
          if (value[key] is! int || value[key] < 0 ||
              value[key] > maxSafeInteger) {
            return false;
          }
        }
        return value['remaining'] + value['reserved'] + value['spent'] ==
            value[grantKey];
      }
      if (!validBucket(daily, 'limit') || !validBucket(durable, 'granted') ||
          daily['limit'] < 50 || daily['limit'] > 100000 ||
          daily['limit'] + durable['granted'] != limit ||
          daily['remaining'] + durable['remaining'] != remaining ||
          daily['reserved'] + durable['reserved'] != reserved ||
          daily['spent'] + durable['spent'] != spent) {
        throw const FormatException('Invalid Sara credit buckets.');
      }
      dailyAvailable = daily['remaining'] as int;
      durableAvailable = durable['remaining'] as int;
    }
    return SaathiAllowanceSnapshot(
      dayKey: dayKey,
      limit: limit,
      remaining: remaining,
      reserved: reserved,
      spent: spent,
      resetAt: parsedReset,
      dailyAvailable: dailyAvailable,
      durableAvailable: durableAvailable,
    );
  }
}

class SaathiGenerationResult {
  const SaathiGenerationResult({
    required this.requestId,
    required this.dayKey,
    required this.text,
    required this.model,
    required this.creditsSpent,
    required this.remaining,
    required this.usage,
  });

  final String requestId;
  final String dayKey;
  final String text;
  final String model;
  final int creditsSpent;
  final int remaining;
  final Map<String, int> usage;

  factory SaathiGenerationResult.fromJson(Map<String, dynamic> json) {
    final rawUsage = _asMap(json['usage']);
    final usage = <String, int>{};
    for (final field in const [
      'promptTokens',
      'outputTokens',
      'thinkingTokens',
      'totalTokens',
    ]) {
      final value = rawUsage[field];
      if (value is! int || value < 0) {
        throw const FormatException('Invalid Sara usage response.');
      }
      usage[field] = value;
    }
    final id = json['requestId'];
    final dayKey = json['dayKey'];
    final text = json['text'];
    final model = json['model'];
    final spent = json['creditsSpent'];
    final remaining = json['remaining'];
    if (id is! String ||
        (json['creditContractVersion'] != null && json['creditContractVersion'] != 2) ||
        !Uuid.isValidUUID(fromString: id) ||
        dayKey is! String ||
        text is! String ||
        text.trim().isEmpty ||
        model is! String ||
        spent is! int ||
        spent < 1 ||
        remaining is! int ||
        remaining < 0 ||
        remaining > (json['creditContractVersion'] == 2 ? 9007199254740991 : 100000)) {
      throw const FormatException('Invalid Sara generation response.');
    }
    return SaathiGenerationResult(
      requestId: id,
      dayKey: dayKey,
      text: text,
      model: model,
      creditsSpent: spent,
      remaining: remaining,
      usage: usage,
    );
  }
}

class SaathiRecovery {
  const SaathiRecovery._(this.status, this.result,
      {this.dayKey, this.creditsSpent});

  final String status;
  final SaathiGenerationResult? result;
  final String? dayKey;
  final int? creditsSpent;

  factory SaathiRecovery.fromJson(Map<String, dynamic> json) {
    final status = json['status'];
    if (status == 'completed') {
      return SaathiRecovery._(
        'completed',
        SaathiGenerationResult.fromJson(_asMap(json['result'])),
      );
    }
    if (status == 'pending' || status == 'refunded') {
      return SaathiRecovery._(status as String, null);
    }
    if (status == 'expired' || status == 'failed') {
      final dayKey = json['dayKey'];
      final creditsSpent = json['creditsSpent'];
      if (dayKey is! String ||
          !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(dayKey) ||
          creditsSpent is! int ||
          creditsSpent < 1) {
        throw const FormatException('Invalid charged Sara response.');
      }
      return SaathiRecovery._(status as String, null,
          dayKey: dayKey, creditsSpent: creditsSpent);
    }
    throw const FormatException('Invalid Sara recovery response.');
  }
}

class SaathiRequestStorageUnavailable implements Exception {
  const SaathiRequestStorageUnavailable();
}

class SaathiRequestPending implements Exception {
  const SaathiRequestPending(this.requestId);
  final String requestId;
}

class SaathiRequestRefunded implements Exception {
  const SaathiRequestRefunded();
}

class SaathiRequestExpired implements Exception {
  const SaathiRequestExpired({this.dayKey, this.creditsSpent});
  final String? dayKey;
  final int? creditsSpent;
}

class SaathiRequestFailed implements Exception {
  const SaathiRequestFailed({this.dayKey, this.creditsSpent});
  final String? dayKey;
  final int? creditsSpent;
}

class SaathiRequestNotFound implements Exception {
  const SaathiRequestNotFound();
}

class SaathiServiceUnavailable implements Exception {
  const SaathiServiceUnavailable();
}

class SaathiAllowanceExhausted implements Exception {
  const SaathiAllowanceExhausted();
}

class SaathiAttemptLimitReached implements Exception {
  const SaathiAttemptLimitReached();
}

class SaathiGenerationRateLimited implements Exception {
  const SaathiGenerationRateLimited();
}

class SaathiRequestTooExpensive implements Exception {
  const SaathiRequestTooExpensive();
}

class SaathiIdentityChanged implements Exception {
  const SaathiIdentityChanged();
}

Map<String, dynamic> _asMap(dynamic value) {
  if (value is! Map) {
    throw const FormatException('Invalid Sara server response.');
  }
  return value.map((key, data) => MapEntry(key.toString(), data));
}

/// All model generation must pass through this authenticated/App Check callable.
class SaathiCallableClient {
  SaathiCallableClient._({FinanceOwnerGuard? ownerGuard})
      : _ownerGuard = ownerGuard ?? FinanceOwnerGuard.instance;

  @visibleForTesting
  SaathiCallableClient.forTesting({required FinanceOwnerGuard ownerGuard})
      : this._(ownerGuard: ownerGuard);

  final FinanceOwnerGuard _ownerGuard;

  static final SaathiCallableClient instance = SaathiCallableClient._();
  // Keep generation and recovery on their existing native endpoint.
  static const region = kIsWeb ? 'asia-south2' : 'us-central1';
  static const _features = {
    'chat',
    'final_plan',
    'suggestions',
    'conversation_summary',
  };

  static void _validateToolContractVersion(String feature, int? version) {
    if (version != null && (version != 1 || feature != 'chat')) {
      throw ArgumentError('Unsupported Sara tool contract.');
    }
  }

  static String _requestHash({
    required String feature,
    required String prompt,
    String? tier,
    int? toolContractVersion,
    int? reviewedActionContractVersion,
  }) {
    _validateToolContractVersion(feature, toolContractVersion);
    _validateReviewedContract(
        feature, toolContractVersion, reviewedActionContractVersion);
    final input = reviewedActionContractVersion != null
        ? 'GoalX:Sara:reviewed-actions\u0000${jsonEncode({
                'reviewedActionContractVersion': reviewedActionContractVersion,
                'toolContractVersion': toolContractVersion,
                'feature': feature,
                'tier': tier,
                'prompt': prompt,
              })}'
        : toolContractVersion == null
            ? '$feature\u0000${tier ?? ''}\u0000$prompt'
            : 'GoalX:Sara:tools\u0000${jsonEncode({
                    'toolContractVersion': toolContractVersion,
                    'feature': feature,
                    'tier': tier,
                    'prompt': prompt,
                  })}';
    return sha256.convert(utf8.encode(input)).toString();
  }

  @visibleForTesting
  static String requestHashForTesting({
    required String feature,
    required String prompt,
    String? tier,
    int? toolContractVersion,
    int? reviewedActionContractVersion,
  }) =>
      _requestHash(
          feature: feature,
          prompt: prompt,
          tier: tier,
          toolContractVersion: toolContractVersion,
          reviewedActionContractVersion: reviewedActionContractVersion);

  static void _validateReviewedContract(
      String feature, int? tools, int? reviewed) {
    if (reviewed != null &&
        (!const [2, 3].contains(reviewed) || feature != 'chat' || tools != 1)) {
      throw ArgumentError('Unsupported Sara reviewed action contract.');
    }
  }

  final SaathiPendingRequestStore pending = SaathiPendingRequestStore();
  final Map<String, String> _requestOwners = {};
  FirebaseFunctions get _functions =>
      FirebaseFunctions.instanceFor(region: region);

  FirebaseAuth get _auth => FirebaseAuth.instance;

  String get _uid {
    final user = _auth.currentUser;
    if (user == null || user.isAnonymous) {
      throw StateError('Sign in to use Sara AI.');
    }
    if (!FirebaseAppCheckService.isActivated) {
      throw StateError(FirebaseAppCheckService.unavailableMessage);
    }
    return user.uid;
  }

  Future<SaathiAllowanceSnapshot> getAllowance() async {
    final uid = _uid;
    // Keep allowance reads beside Firestore without moving generation/recovery.
    final result = await FirebaseFunctions.instanceFor(region: 'asia-south2')
        .httpsCallable('getSaathiAllowance')
        .call({'expectedUid': uid});
    if (_auth.currentUser?.uid != uid) {
      throw const SaathiIdentityChanged();
    }
    return SaathiAllowanceSnapshot.fromJson(_asMap(result.data));
  }

  Future<SaathiGenerationResult> generate({
    required String feature,
    required String prompt,
    required String sourceKey,
    String? tier,
    int? toolContractVersion,
    int? reviewedActionContractVersion,
    void Function(String stage, String? draft)? onProgress,
  }) async {
    _validateToolContractVersion(feature, toolContractVersion);
    _validateReviewedContract(
        feature, toolContractVersion, reviewedActionContractVersion);
    final uid = _uid;
    if (!_features.contains(feature) || sourceKey.trim().isEmpty) {
      throw ArgumentError('Invalid Sara request.');
    }
    if (prompt.trim().isEmpty || utf8.encode(prompt).length > 24576) {
      throw const SaathiRequestTooExpensive();
    }
    if (tier != null && tier != 'basic' && tier != 'advanced') {
      throw ArgumentError('Invalid Sara tier.');
    }
    final timing = kIsWeb ? FlowDiagnostics('sara.client_preparation') : null;
    if (kIsWeb && feature == 'chat') onProgress?.call('preparing', '');
    await SaathiEligibilityService.instance.ensureAdult(uid);
    timing?.event('eligibility_ready');
    if (_auth.currentUser?.uid != uid) throw const SaathiIdentityChanged();
    final requestHash = _requestHash(
        feature: feature,
        prompt: prompt,
        tier: tier,
        toolContractVersion: toolContractVersion,
        reviewedActionContractVersion: reviewedActionContractVersion);
    final existing = pending.forUser(uid);
    final conflict = existing.where((item) =>
        item.feature == feature &&
        item.sourceKey == sourceKey &&
        item.requestHash != requestHash);
    if (conflict.isNotEmpty) {
      // The original prompt changed while a request was unresolved. A new ID
      // could charge the same user action twice, so wait for explicit recovery.
      throw SaathiRequestPending(conflict.first.requestId);
    }
    final stored = await pending.getOrCreate(
      uid: uid,
      feature: feature,
      sourceKey: sourceKey,
      requestHash: requestHash,
    );
    final request = stored.request;
    timing?.event('request_persisted');
    _requestOwners[request.requestId] = uid;
    if (_auth.currentUser?.uid != uid) {
      // Local persistence may yield while the account changes. Never send A's
      // prompt with B's callable credentials; keep A's ID for later recovery.
      throw const SaathiIdentityChanged();
    }
    if (!stored.created) {
      return _recoverGeneration(uid, request.requestId);
    }

    try {
      final parameters = {
        'expectedUid': uid,
        'requestId': request.requestId,
        'feature': feature,
        'prompt': prompt,
        if (tier != null) 'tier': tier,
        if (toolContractVersion != null)
          'toolContractVersion': toolContractVersion,
        if (reviewedActionContractVersion != null)
          'reviewedActionContractVersion': reviewedActionContractVersion,
      };
      final callable = _functions.httpsCallable('generateSaathi');
      Map<String, dynamic>? terminal;
      timing?.event('transport_started');
      if (kIsWeb && feature == 'chat' && onProgress != null) {
        await for (final event in streamSaathiCallable(
          parameters: parameters,
          region: region,
          expectedUid: uid,
          checkIdentity: () {
            if (_auth.currentUser?.uid != uid) {
              throw const SaathiIdentityChanged();
            }
          },
        )) {
          if (_auth.currentUser?.uid != uid) {
            throw const SaathiIdentityChanged();
          }
          if (event.containsKey('message')) {
            final progress = parseProgress(event['message']);
            if (progress != null && terminal == null) {
              onProgress(progress.stage, progress.draft);
            }
          } else if (event.containsKey('result')) {
            if (terminal != null) {
              throw const FormatException(
                  'Sara returned more than one result.');
            }
            terminal = _asMap(callableStreamResult(event['result']));
          }
        }
        if (terminal == null) throw SaathiRequestPending(request.requestId);
      } else {
        final response = await callable.call(parameters);
        terminal = _asMap(response.data);
      }
      final generated = SaathiGenerationResult.fromJson(terminal);
      if (generated.requestId != request.requestId) {
        throw const FormatException('Sara request ID did not match.');
      }
      if (_auth.currentUser?.uid != uid) {
        throw const SaathiIdentityChanged();
      }
      return generated;
    } on CallableRequestNotSent {
      // This new request never left the browser. Existing IDs take recovery
      // before reaching this block; ambiguous post-dispatch failures keep theirs.
      if (_auth.currentUser?.uid != uid) {
        throw const SaathiIdentityChanged();
      }
      await pending.remove(uid, request.requestId);
      throw StateError(
          'Sara AI could not verify this browser or account. No AI request was sent. Check your connection and try again later.');
    } on FirebaseFunctionsException catch (error, stack) {
      FlowDiagnostics('saathi.generate')
          .event('callable_failed', error: error, stackTrace: stack);
      if (error.code == 'resource-exhausted') {
        final details = error.details;
        final reason = details is Map ? details['reason'] : null;
        if (reason == 'allowance-exhausted') {
          await pending.remove(uid, request.requestId);
          throw const SaathiAllowanceExhausted();
        }
        if (reason == 'attempt-limit') {
          await pending.remove(uid, request.requestId);
          throw const SaathiAttemptLimitReached();
        }
        if (reason == 'generation-burst-limit' ||
            reason == 'read-admission-limit' &&
                details is Map && details['operation'] == 'generation') {
          // A racing invocation may already own this ID. Confirm its outcome
          // before releasing the durable request or offering a fresh attempt.
          try {
            return await _recoverGeneration(uid, request.requestId);
          } on SaathiRequestNotFound {
            throw const SaathiGenerationRateLimited();
          }
        }
        if (reason == 'request-too-expensive') {
          await pending.remove(uid, request.requestId);
          throw const SaathiRequestTooExpensive();
        }
        // Infrastructure capacity errors do not establish a request's outcome.
        // Keep its durable identity until recovery confirms the server state.
        return _recoverGeneration(uid, request.requestId);
      }
      if (error.code == 'invalid-argument') {
        await pending.remove(uid, request.requestId);
        rethrow;
      }
      if (error.code == 'not-found') {
        await pending.remove(uid, request.requestId);
        throw const SaathiServiceUnavailable();
      }
      if (error.code == 'failed-precondition' &&
          error.details is Map &&
          (error.details as Map)['reason'] == 'response-expired') {
        await pending.remove(uid, request.requestId);
        throw const SaathiRequestExpired();
      }
      if (error.code == 'unauthenticated' ||
          error.code == 'permission-denied') {
        final details = error.details;
        final reason = details is Map ? details['reason'] : null;
        if (reason == 'account-mismatch' || _auth.currentUser?.uid != uid) {
          // A token switch may have happened inside the callable SDK. The
          // server rejected it before generation; keep A's ID until A returns.
          throw const SaathiIdentityChanged();
        }
        await pending.remove(uid, request.requestId);
        throw StateError(
            'Sara AI could not verify your account or app. Please restart and try again.');
      }
      return _recoverGeneration(uid, request.requestId);
    } catch (error, stack) {
      FlowDiagnostics('saathi.generate')
          .event('recovery_required', error: error, stackTrace: stack);
      return _recoverGeneration(uid, request.requestId);
    }
  }

  @visibleForTesting
  static ({String stage, String? draft})? parseProgress(Object? value) {
    if (value is! Map ||
        value.keys.any((key) => key != 'stage' && key != 'message') ||
        !const {'preparing', 'generating', 'validating'}
            .contains(value['stage'])) {
      return null;
    }
    final draft = value['message'];
    if (value.containsKey('message') &&
        (draft is! String || draft.length > 8000)) {
      return null;
    }
    return (stage: value['stage'] as String, draft: draft as String?);
  }

  Future<SaathiGenerationResult> _recoverGeneration(
    String uid,
    String requestId,
  ) async {
    try {
      final recovered = await recover(requestId, expectedUid: uid);
      if (recovered.status == 'completed') {
        if (_auth.currentUser?.uid != uid) {
          throw const SaathiIdentityChanged();
        }
        return recovered.result!;
      }
      if (recovered.status == 'refunded') {
        await pending.remove(uid, requestId);
        throw const SaathiRequestRefunded();
      }
      if (recovered.status == 'expired') {
        await pending.remove(uid, requestId);
        throw SaathiRequestExpired(
            dayKey: recovered.dayKey, creditsSpent: recovered.creditsSpent);
      }
      if (recovered.status == 'failed') {
        await pending.remove(uid, requestId);
        throw SaathiRequestFailed(
            dayKey: recovered.dayKey, creditsSpent: recovered.creditsSpent);
      }
    } on SaathiRequestRefunded {
      rethrow;
    } on SaathiRequestExpired {
      rethrow;
    } on SaathiRequestFailed {
      rethrow;
    } on SaathiRequestNotFound {
      await pending.remove(uid, requestId);
      rethrow;
    } catch (_) {
      // Keep the ID on disk until the server can confirm its outcome.
    }
    throw SaathiRequestPending(requestId);
  }

  Future<SaathiRecovery> recover(String requestId,
      {String? expectedUid}) async {
    final uid = _uid;
    if (expectedUid != null && expectedUid != uid) {
      throw const SaathiIdentityChanged();
    }
    _requestOwners[requestId] = uid;
    final epoch = _ownerGuard.sessionEpoch;
    final invalidated = Completer<void>();
    void invalidate() {
      if (!invalidated.isCompleted) invalidated.complete();
    }
    void requireSameIdentity() {
      if (invalidated.isCompleted || _auth.currentUser?.uid != uid ||
          _ownerGuard.sessionEpoch != epoch) {
        throw const SaathiIdentityChanged();
      }
    }
    final subscription = _auth.authStateChanges().listen((user) {
      if (user?.uid != uid || user?.isAnonymous != false) invalidate();
    }, onError: (Object _) => invalidate());
    try {
      late final HttpsCallableResult response;
      try {
        Future<HttpsCallableResult> call() =>
            _functions.httpsCallable('recoverSaathiRequest').call({
              'requestId': requestId,
              'expectedUid': uid,
            });
        try {
          response = await call();
        } on FirebaseFunctionsException catch (error) {
          final details = error.details;
          final delay = details is Map ? details['retryAfterMillis'] : null;
          if (error.code != 'resource-exhausted' ||
              details is! Map || details['reason'] != 'read-admission-limit' ||
              details['operation'] != 'recovery' ||
              delay is! num || !delay.isFinite || delay != delay.roundToDouble() ||
              delay < 1 || delay > 5000) {
            rethrow;
          }
          response = await _retryRecovery(uid, epoch,
              Duration(milliseconds: delay.toInt()), invalidated, call);
        }
      } on FirebaseFunctionsException catch (error) {
        requireSameIdentity();
        final details = error.details;
        if (error.code == 'permission-denied' &&
            details is Map &&
            details['reason'] == 'account-mismatch') {
          throw const SaathiIdentityChanged();
        }
        if (error.code == 'not-found') throw const SaathiRequestNotFound();
        rethrow;
      }
      requireSameIdentity();
      final recovered = SaathiRecovery.fromJson(_asMap(response.data));
      if (recovered.result != null && recovered.result!.requestId != requestId) {
        throw const FormatException('Sara recovery ID did not match.');
      }
      return recovered;
    } finally {
      await subscription.cancel();
    }
  }

  Future<HttpsCallableResult> _retryRecovery(String uid, int epoch,
      Duration delay, Completer<void> invalidated,
      Future<HttpsCallableResult> Function() call) async {
    final ready = Completer<void>();
    void requireSameSession() {
      if (invalidated.isCompleted || _auth.currentUser?.uid != uid ||
          _auth.currentUser?.isAnonymous != false ||
          _ownerGuard.sessionEpoch != epoch || !_ownerGuard.isActiveFor(uid)) {
        throw const SaathiIdentityChanged();
      }
    }
    requireSameSession();
    final timer = Timer(delay, () {
      if (!ready.isCompleted) ready.complete();
    });
    try {
      await Future.any([ready.future, invalidated.future]);
      requireSameSession();
      // No finance lease is held while waiting or performing this read.
      try {
        return await call();
      } finally {
        // A failed read is also an outcome: a stale not-found response must
        // never release another session's durable pending identity.
        requireSameSession();
      }
    } finally {
      timer.cancel();
    }
  }

  Future<void> acknowledge(String requestId, {String? ownerUid}) async {
    final owner = ownerUid ?? _requestOwners[requestId];
    if (owner == null || _auth.currentUser?.uid != owner) return;
    _requestOwners.remove(requestId);
    await pending.remove(owner, requestId);
  }
}
