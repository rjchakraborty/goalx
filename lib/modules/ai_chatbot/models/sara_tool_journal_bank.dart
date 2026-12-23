import 'dart:convert';

import 'sara_tool_turn.dart';

/// Device-local journals survive selecting another conversation. The pending
/// request index determines which turns cannot be evicted from this bounded bank.
class SaraToolJournalBank {
  SaraToolJournalBank._(this.ownerUid, this._turns);

  static const recentLimit = 8;
  static const maximumEntries = 32;
  static const maximumBytes = 2 * 1024 * 1024;
  final String ownerUid;
  final List<SaraToolTurn> _turns;

  bool get isEmpty => _turns.isEmpty;

  factory SaraToolJournalBank.fromLocal(Object? raw,
      {required String ownerUid, Object? legacyTurn}) {
    final turns = <SaraToolTurn>[];
    if (raw != null) {
      if (raw is! Map ||
          raw.length != 3 ||
          raw['version'] != 1 ||
          raw['ownerUid'] != ownerUid ||
          raw['turns'] is! List ||
          (raw['turns'] as List).length > maximumEntries ||
          utf8.encode(jsonEncode(raw)).length > maximumBytes) {
        throw const FormatException('Invalid local Sara journal bank.');
      }
      turns.addAll((raw['turns'] as List).map(SaraToolTurn.fromJson));
    }
    if (turns.any((turn) => turn.ownerUid != ownerUid) ||
        turns.map((turn) => turn.conversationId).toSet().length !=
            turns.length) {
      throw const FormatException(
          'Sara journal owner or conversation mismatch.');
    }
    if (legacyTurn != null) {
      final legacy = SaraToolTurn.fromJson(legacyTurn);
      if (legacy.ownerUid != ownerUid) {
        throw const FormatException('Sara journal owner mismatch.');
      }
      if (!turns.any((turn) => turn.conversationId == legacy.conversationId)) {
        turns.add(legacy);
      }
    }
    final bank = SaraToolJournalBank._(ownerUid, List.unmodifiable(turns));
    bank._checkBounds();
    return bank;
  }

  SaraToolTurn? forConversation(String conversationId) {
    for (final turn in _turns) {
      if (turn.conversationId == conversationId) return turn;
    }
    return null;
  }

  static bool sourceBelongs(String source, String pending) =>
      pending == source ||
      pending == '$source:tool:1' ||
      pending == '$source:tool:2';

  SaraToolJournalBank withTurn(SaraToolTurn turn,
      {Set<String> protectedSourceKeys = const {}}) {
    if (turn.ownerUid != ownerUid) {
      throw const FormatException('Sara journal owner mismatch.');
    }
    final turns = [
      ..._turns.where((prior) => prior.conversationId != turn.conversationId),
      turn
    ];
    bool protected(SaraToolTurn entry) =>
        identical(entry, turn) ||
        protectedSourceKeys
            .any((source) => sourceBelongs(entry.sourceKey, source));
    while (turns.length > recentLimit ||
        utf8.encode(jsonEncode(_payload(turns))).length > maximumBytes) {
      final removable = turns.indexWhere((entry) => !protected(entry));
      if (removable < 0) break;
      turns.removeAt(removable);
    }
    final bank = SaraToolJournalBank._(ownerUid, List.unmodifiable(turns));
    bank._checkBounds();
    return bank;
  }

  SaraToolJournalBank withoutConversation(String conversationId) =>
      SaraToolJournalBank._(
          ownerUid,
          List.unmodifiable(
              _turns.where((turn) => turn.conversationId != conversationId)));

  Map<String, dynamic> _payload(List<SaraToolTurn> turns) => {
        'version': 1,
        'ownerUid': ownerUid,
        'turns': turns.map((turn) => turn.toJson()).toList(),
      };

  Map<String, dynamic> toJson() => _payload(_turns);

  void _checkBounds() {
    if (_turns.length > maximumEntries ||
        utf8.encode(jsonEncode(toJson())).length > maximumBytes) {
      throw const FormatException(
          'Pending Sara recovery data exceeds its local limit.');
    }
  }
}
