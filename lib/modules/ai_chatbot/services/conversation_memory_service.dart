import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:get/get.dart';
import 'package:goal_x/data/local/hive/hive_initializer.dart';
import 'package:goal_x/data/local/hive/data_sources/conversation_local_data_source.dart';
import 'package:goal_x/firebase/firebase_controller.dart';
import 'package:goal_x/models/conversation_state.dart';
import 'package:goal_x/modules/ai_chatbot/services/conversation_insights_service.dart';
import 'package:goal_x/services/finance_owner_guard.dart';
import 'package:goal_x/utils/common_utils.dart';
import 'conversation_firebase_service.dart';
import 'package:goal_x/services/flow_diagnostics.dart';
import '../models/sara_tool_turn.dart';
import '../models/sara_tool_journal_bank.dart';
import 'package:uuid/uuid.dart';

class ConversationMemoryService {
  ConversationMemoryService()
      : _firestore = FirebaseFirestore.instance,
        _firebaseController = Get.isRegistered<FirebaseController>()
            ? FirebaseController.to
            : null,
        _ownerUid = Get.isRegistered<FirebaseController>()
            ? FirebaseController.to.firebaseUser.value?.uid
            : null,
        _ownerEpoch = FinanceOwnerGuard.instance.sessionEpoch;

  final FirebaseFirestore _firestore;
  late final ConversationLocalDataSource _conversations =
      ConversationLocalDataSource(HiveInitializer.instance.conversationBox);
  final FirebaseController? _firebaseController;
  final String? _ownerUid;
  final int _ownerEpoch;
  bool _invalidated = false;
  Future<void> _localOperations = Future<void>.value();

  ConversationContext? _context;

  static const String _legacyHistoryKey = 'history';
  static const String _transcriptKey = 'transcript';
  static const String guideProfileKey = 'guide_profile';
  static const String saraToolTurnKey = '_saraToolTurn';
  static const String saraToolTurnsKey = '_saraToolTurns';
  static const String saraLookupRetirementsKey = '_saraLookupRetirements';

  /// Paid prompts and opaque-reference registries are device-local recovery
  /// state. Ordinary conversation sync must never publish this journal.
  static Map<String, dynamic> cloudCollectedData(Map<String, dynamic> data) =>
      Map<String, dynamic>.from(data)
        ..remove(saraToolTurnKey)
        ..remove(saraToolTurnsKey)
        ..remove(saraLookupRetirementsKey);

  static Map<String, dynamic> cloudContextPayload(
          ConversationContext context) =>
      {
        ...context.toJson(),
        'collectedData':
            jsonEncode(cloudCollectedData(context.collectedDataMap)),
      };

  Future<bool> setSaraToolTurn(Map<String, dynamic>? state,
      {bool Function()? isCurrent,
      Set<String> protectedSourceKeys = const {}}) {
    final turn = state == null ? null : SaraToolTurn.fromJson(state);
    if (turn != null && turn.ownerUid != _ownerUid) return Future.value(false);
    final detached = turn?.toJson();
    bool current() {
      try {
        return isCurrentSession && isCurrent?.call() != false;
      } catch (_) {
        return false;
      }
    }

    return _mutate((context) {
      final data = context.collectedDataMap;
      var bank = SaraToolJournalBank.fromLocal(data[saraToolTurnsKey],
          ownerUid: _ownerUid!, legacyTurn: data[saraToolTurnKey]);
      if (turn != null) {
        final binding = data['_conversationBinding'];
        if (binding is! Map ||
            binding['ownerUid'] != turn.ownerUid ||
            binding['conversationId'] != turn.conversationId) {
          throw StateError('Tool turn no longer belongs to this conversation');
        }
        data[saraToolTurnKey] = detached;
        bank = bank.withTurn(turn, protectedSourceKeys: protectedSourceKeys);
      } else {
        data.remove(saraToolTurnKey);
        final binding = data['_conversationBinding'];
        if (binding is Map && binding['conversationId'] is String) {
          bank = bank.withoutConversation(binding['conversationId'] as String);
        }
      }
      if (bank.isEmpty) {
        data.remove(saraToolTurnsKey);
      } else {
        data[saraToolTurnsKey] = bank.toJson();
      }
      context.replaceCollectedData(data);
    }, syncToCloud: false, isCurrent: current)
        .then((saved) => saved && current());
  }

  static List<Map<String, dynamic>> _retirementRecords(
      Object? raw, String owner) {
    if (raw == null) return [];
    if (raw is! Map ||
        raw.length != 3 ||
        raw['version'] != 1 ||
        raw['ownerUid'] != owner ||
        raw['records'] is! List ||
        (raw['records'] as List).length > 512) {
      throw const FormatException('Invalid local Sara lookup outcomes.');
    }
    final records = <Map<String, dynamic>>[];
    final ids = <String>{};
    for (final item in raw['records'] as List) {
      if (item is! Map ||
          item.length != 5 ||
          item['status'] != 'completed_nonfinancial_retired' ||
          item['requestId'] is! String ||
          !Uuid.isValidUUID(fromString: item['requestId'] as String) ||
          !ids.add(item['requestId'] as String) ||
          item['sourceKey'] is! String ||
          (item['sourceKey'] as String).isEmpty ||
          (item['sourceKey'] as String).length > 512 ||
          [item['requestHash'], item['resultHash']].any((hash) =>
              hash is! String || !RegExp(r'^[a-f0-9]{64}$').hasMatch(hash))) {
        throw const FormatException('Invalid local Sara lookup outcome.');
      }
      records.add(Map<String, dynamic>.from(item));
    }
    return records;
  }

  static bool hasSaraLookupRetirement(
    Map<String, dynamic> data, {
    required String ownerUid,
    required String requestId,
    required String sourceKey,
    required String requestHash,
    required String resultHash,
  }) {
    try {
      return _retirementRecords(data[saraLookupRetirementsKey], ownerUid).any(
          (row) =>
              row['requestId'] == requestId &&
              row['sourceKey'] == sourceKey &&
              row['requestHash'] == requestHash &&
              row['resultHash'] == resultHash);
    } on FormatException {
      return false;
    }
  }

  Future<bool> recordSaraLookupRetirement({
    required String ownerUid,
    required String requestId,
    required String sourceKey,
    required String requestHash,
    required String resultHash,
    required bool Function() isCurrent,
    Set<String> protectedRequestIds = const {},
  }) {
    if (ownerUid != _ownerUid) return Future.value(false);
    final record = <String, dynamic>{
      'status': 'completed_nonfinancial_retired',
      'requestId': requestId,
      'sourceKey': sourceKey,
      'requestHash': requestHash,
      'resultHash': resultHash
    };
    return _mutate((context) {
      final data = context.collectedDataMap;
      final rows = _retirementRecords(data[saraLookupRetirementsKey], ownerUid);
      final existing =
          rows.where((row) => row['requestId'] == requestId).firstOrNull;
      if (existing != null) {
        if (!record.entries
            .every((entry) => existing[entry.key] == entry.value)) {
          throw const FormatException('Sara lookup outcome changed.');
        }
        return;
      }
      rows.add(record);
      while (rows.length > 128) {
        final removable = rows.indexWhere((row) =>
            row['requestId'] != requestId &&
            !protectedRequestIds.contains(row['requestId']));
        if (removable < 0) break;
        rows.removeAt(removable);
      }
      final payload = {'version': 1, 'ownerUid': ownerUid, 'records': rows};
      _retirementRecords(payload, ownerUid);
      data[saraLookupRetirementsKey] = payload;
      context.replaceCollectedData(data);
    }, syncToCloud: false, isCurrent: isCurrent);
  }

  Map<String, dynamic> _localSaraState(ConversationContext context) {
    final data = context.collectedDataMap;
    final bank = SaraToolJournalBank.fromLocal(data[saraToolTurnsKey],
        ownerUid: _ownerUid!, legacyTurn: data[saraToolTurnKey]);
    final records =
        _retirementRecords(data[saraLookupRetirementsKey], _ownerUid);
    return {
      if (!bank.isEmpty) saraToolTurnsKey: bank.toJson(),
      if (records.isNotEmpty)
        saraLookupRetirementsKey: {
          'version': 1,
          'ownerUid': _ownerUid,
          'records': records,
        },
    };
  }

  Future<bool> forgetSaraToolConversation(String conversationId,
          {required bool Function() isCurrent}) =>
      _mutate((context) {
        final data = context.collectedDataMap;
        final bank = SaraToolJournalBank.fromLocal(data[saraToolTurnsKey],
                ownerUid: _ownerUid!, legacyTurn: data[saraToolTurnKey])
            .withoutConversation(conversationId);
        if (bank.isEmpty) {
          data.remove(saraToolTurnsKey);
        } else {
          data[saraToolTurnsKey] = bank.toJson();
        }
        final active = data[saraToolTurnKey];
        if (active != null &&
            SaraToolTurn.fromJson(active).conversationId == conversationId) {
          data.remove(saraToolTurnKey);
        }
        context.replaceCollectedData(data);
      }, syncToCloud: false, isCurrent: isCurrent);

  bool get isCurrentSession {
    final guard = FinanceOwnerGuard.instance;
    return !_invalidated &&
        guard.sessionEpoch == _ownerEpoch &&
        !guard.isTransitioning &&
        _firebaseController?.firebaseUser.value?.uid == _ownerUid &&
        (_ownerUid == null
            ? guard.activeOwnerUid == null
            : guard.isActiveFor(_ownerUid));
  }

  bool get _canStore => _ownerUid != null && isCurrentSession;

  void invalidate() {
    _invalidated = true;
    _context = null;
  }

  Future<Map<String, dynamic>> hydrate() =>
      _read(<String, dynamic>{}, (context) => context.collectedDataMap);

  Map<String, dynamic> get snapshot =>
      isCurrentSession ? (_context?.collectedDataMap ?? {}) : {};

  Future<ConversationContext?> hydrateContext() =>
      _read<ConversationContext?>(null, _copy);

  Future<bool> applyInsights(ConversationInsightsResult insights) =>
      _mutate((context) {
        context
          ..title = insights.title
          ..description = insights.description
          ..tags = insights.tags
          ..summaryHash = insights.summaryHash
          ..syncedWithVector = insights.syncedWithVector
          ..embeddingDocPath = insights.embeddingDocPath
          ..touch();

        // Also add a minimal copy into collectedData so the assistant can use it
        // as part of its memory snapshot without needing to parse transcript.
        final metadata = <String, dynamic>{
          'conversation_title': insights.title,
          'conversation_tags': insights.tags,
        };
        context.mergeCollectedData(metadata);
      });

  Future<bool> persist(
    Map<String, dynamic> data,
    ConversationState state, {
    String? currentQuestionId,
    bool syncToCloud = true,
  }) {
    // Normalize: transcript is stored on the ConversationContext itself, not inside collectedData.
    final normalized = Map<String, dynamic>.from(data);
    final rawTranscript = normalized.remove(_transcriptKey) ??
        normalized.remove(_legacyHistoryKey);
    return _mutate((context) {
      if (rawTranscript != null) {
        try {
          if (rawTranscript is String) {
            context.transcript = rawTranscript;
            context.touch();
          } else if (rawTranscript is List) {
            context.transcript = jsonEncode(rawTranscript);
            context.touch();
          }
        } catch (_) {
          // Best-effort; never block persistence.
        }
      }

      if (normalized.isNotEmpty) {
        context.mergeCollectedData(normalized);
      }

      if (currentQuestionId != null && currentQuestionId.isNotEmpty) {
        context.currentQuestionId = currentQuestionId;
      }

      context.currentState = state;
    }, syncToCloud: syncToCloud);
  }

  Future<String> hydrateTranscript() =>
      _read('[]', (context) => context.transcript);

  Map<String, String> get guideProfile {
    final raw = snapshot[guideProfileKey];
    if (raw is! Map) return const <String, String>{};
    return raw.map(
      (key, value) => MapEntry(key.toString(), value.toString()),
    );
  }

  Future<bool> saveGuidePreferences(Map<String, String> preferences) {
    if (preferences.isEmpty) return Future.value(isCurrentSession);
    final additions = Map<String, String>.from(preferences);
    return _mutate((context) {
      final raw = context.collectedDataMap[guideProfileKey];
      final merged = <String, String>{
        if (raw is Map)
          ...raw
              .map((key, value) => MapEntry(key.toString(), value.toString())),
        ...additions,
      };
      context.mergeCollectedData({guideProfileKey: merged});
    });
  }

  Future<bool> clearGuidePreferences() => _mutate((context) {
        final retained = context.collectedDataMap..remove(guideProfileKey);
        context.replaceCollectedData(retained);
      });

  Future<bool> reset(
          {bool preserveGuideProfile = true, bool syncToCloud = true}) =>
      _mutate((context) {
        final profile = context.collectedDataMap[guideProfileKey];
        final retained = <String, dynamic>{
          if (preserveGuideProfile && profile is Map && profile.isNotEmpty)
            guideProfileKey: profile,
          ..._localSaraState(context),
        };

        context
          ..currentQuestionId = null
          ..replaceCollectedData(retained)
          ..transcript = '[]'
          ..currentState = ConversationState.listening;
      }, syncToCloud: syncToCloud);

  /// Installs a selected conversation in one local commit, retaining only the
  /// owner's guide preferences and device-local recovery journals. Remote memory
  /// cannot inject recovery authority into this local state.
  Future<bool> replaceConversation(
      Map<String, dynamic> data, ConversationState state,
      {required bool Function() isCurrent}) {
    final replacement = jsonDecode(jsonEncode(data)) as Map<String, dynamic>;
    final transcript = replacement.remove(_transcriptKey) as String;
    replacement.remove(saraToolTurnKey);
    replacement.remove(saraToolTurnsKey);
    replacement.remove(saraLookupRetirementsKey);
    return _mutate((context) {
      final profile = context.collectedDataMap[guideProfileKey];
      final localSara = _localSaraState(context);
      final bank = SaraToolJournalBank.fromLocal(localSara[saraToolTurnsKey],
          ownerUid: _ownerUid!);
      final binding = replacement['_conversationBinding'];
      final selectedTurn = binding is Map &&
              binding['ownerUid'] == _ownerUid &&
              binding['conversationId'] is String
          ? bank.forConversation(binding['conversationId'] as String)
          : null;
      context
        ..replaceCollectedData({
          if (profile is Map && profile.isNotEmpty) guideProfileKey: profile,
          ...replacement,
          ...localSara,
          if (selectedTurn != null) saraToolTurnKey: selectedTurn.toJson(),
        })
        ..transcript = transcript
        ..currentQuestionId = null
        ..currentState = state;
    }, syncToCloud: false, isCurrent: isCurrent);
  }

  Future<void> refreshSnapshotFromStorage() async {
    await _read<ConversationContext?>(null, _copy, forceReload: true);
  }

  Future<void> syncSnapshotToCloud() async {
    final context = _context;
    if (!_canStore || context == null) return;
    await _pushToFirebase(_copy(context));
  }

  /// Resume an interrupted upload without opening Sara or selecting a chat.
  /// Capture only existing durable data under the owner lease; network work
  /// runs after that lease is released. The normal chat writer acknowledges
  /// pending entries, avoiding a second writer racing its in-memory snapshot.
  Future<void> replayPendingTranscriptOnStartup() async {
    if (_firebaseController?.firebaseUser.value?.isAnonymous != false) return;
    try {
      final source = await _local<PendingConversationPublication?>(null, () async {
        final history = await _conversations.fetchAll();
        if (!_canStore) return null;
        for (final context in history) {
          if (context.userId == _ownerUid) {
            return PendingConversationPublication.fromLocal(
                ownerUid: _ownerUid!,
                ownerEpoch: _ownerEpoch,
                data: context.collectedDataMap);
          }
        }
        return null;
      });
      if (source == null || !_canStore) return;
      await ConversationFirebaseService.instance.publishPendingTranscript(source);
    } catch (error) {
      FlowDiagnostics('conversation.pending_publication')
          .event('startup_retained', code: error.runtimeType.toString());
    }
  }

  /// Hand off only the journal already committed locally. The publisher keeps
  /// the captured owner/epoch fence after this screen's service is invalidated.
  Future<void> publishPendingTranscriptOnClose() async {
    final context = _context;
    if (!_canStore ||
        context == null ||
        _firebaseController?.firebaseUser.value?.isAnonymous != false) {
      return;
    }
    try {
      final source = PendingConversationPublication.fromLocal(
          ownerUid: _ownerUid!,
          ownerEpoch: _ownerEpoch,
          data: context.collectedDataMap);
      if (source == null) return;
      await ConversationFirebaseService.instance
          .publishPendingTranscript(source);
    } catch (error) {
      // The durable pending payload is retained for the normal restart replay.
      FlowDiagnostics('conversation.pending_publication')
          .event('retained', code: error.runtimeType.toString());
      CommonUtils.printLog(
          'Conversation publication remains pending: ${error.runtimeType}');
    }
  }

  // Serialize local read/modify/write work only. An offline SDK acknowledgement
  // must never keep the owner lease or the local-operation queue occupied.
  Future<T> _local<T>(T unavailable, Future<T> Function() operation) {
    final result = _localOperations.then((_) {
      if (!_canStore) return Future<T>.value(unavailable);
      // Chat journals need the owner lease and their own serialized Hive writes,
      // not the finance queue held across remote account synchronization.
      return FinanceOwnerGuard.instance.runOwned(_ownerUid!, () async {
        await HiveInitializer.instance.init();
        if (!_canStore) return unavailable;
        return operation();
      });
    });
    _localOperations =
        result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return result;
  }

  Future<T> _read<T>(T unavailable, T Function(ConversationContext) read,
      {bool forceReload = false}) async {
    try {
      final result = await _local(unavailable, () async {
        final context = await _ensureContext(forceReload: forceReload);
        return context == null || !_canStore ? unavailable : read(context);
      });
      return isCurrentSession ? result : unavailable;
    } catch (e) {
      CommonUtils.printLog('Failed to load conversation context: $e');
      return unavailable;
    }
  }

  Future<bool> _mutate(void Function(ConversationContext) change,
      {bool syncToCloud = true, bool Function()? isCurrent}) async {
    try {
      final saved = await _local<ConversationContext?>(null, () async {
        if (isCurrent?.call() == false) return null;
        final current = await _ensureContext();
        if (current == null || !_canStore || isCurrent?.call() == false) {
          return null;
        }
        // Hive and the owner archive may retain the old object. Never mutate
        // that shared object from a retained service or a caller's read result.
        final next = _copy(current);
        change(next);
        final saved = await _conversations.upsert(next);
        if (!_canStore) return null;
        _context = _copy(saved);
        return _copy(saved);
      });
      if (saved == null || !_canStore) return false;
      if (syncToCloud) await _pushToFirebase(saved);
      return isCurrentSession;
    } catch (e) {
      CommonUtils.printLog('Failed to save conversation context: $e');
      return false;
    }
  }

  ConversationContext _copy(ConversationContext context) =>
      ConversationContext.fromJson(context.toJson())..id = context.id;

  Future<ConversationContext?> _ensureContext(
      {bool forceReload = false}) async {
    if (!_canStore) return null;
    if (!forceReload && _context != null && _context!.userId == _ownerUid) {
      return _context;
    }

    final history = await _conversations.fetchAll();
    if (!_canStore) return null;
    ConversationContext? existing;
    for (final ctx in history) {
      if (ctx.userId == _ownerUid) {
        existing = ctx;
        break;
      }
    }

    var context = existing == null
        ? ConversationContext(userId: _ownerUid!)
        : _copy(existing);

    // Migration: older versions stored chat history in collectedData['history'] or collectedData['transcript'].
    // Move it into the dedicated ConversationContext.transcript field and remove it from collectedData.
    final collected = context.collectedDataMap;
    final legacyTranscript =
        collected.remove(_transcriptKey) ?? collected.remove(_legacyHistoryKey);
    final shouldMigrateTranscript =
        (context.transcript.isEmpty || context.transcript == '[]') &&
            legacyTranscript is String;
    if (shouldMigrateTranscript) {
      context.transcript = legacyTranscript;
      context.replaceCollectedData(collected);
    }
    if (context.id == 0 || shouldMigrateTranscript) {
      context = await _conversations.upsert(context);
    }
    if (!_canStore) return null;
    _context = _copy(context);
    return _context;
  }

  Future<void> _pushToFirebase(ConversationContext context) async {
    final user = _firebaseController?.firebaseUser.value;
    if (!_canStore ||
        user == null ||
        user.isAnonymous ||
        context.userId != _ownerUid) {
      return;
    }

    try {
      await _firestore
          .collection('users')
          .doc(_ownerUid)
          .collection('conversation_memory')
          .doc(context.uuid)
          .set(
        {
          ...cloudContextPayload(context),
          'syncedAt': DateTime.now().toIso8601String(),
        },
        SetOptions(merge: true),
      );
    } catch (e) {
      CommonUtils.printLog('Failed to sync conversation context: $e');
    }
  }
}
