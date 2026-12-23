import 'dart:convert';

import 'sara_tool_contract.dart';

/// Private local recovery data. This is neither model input nor an execution
/// receipt, and no phase implies that a reply was published to the user.
class SaraToolTurn {
  SaraToolTurn._(this._encoded);

  factory SaraToolTurn.start({
    required String ownerUid,
    required String conversationId,
    required String sourceKey,
    required String snapshotRevision,
    required DateTime asOf,
    required String initialPrompt,
    int? reviewedActionContractVersion,
    bool requiresGoalRecordRead = false,
    Map<String, dynamic>? initialRegistry,
    Map<String, dynamic>? bootstrapGoalRead,
    Map<String, dynamic>? bootstrapAccountRead,
  }) =>
      SaraToolTurn.fromJson({
        'version': 1,
        'ownerUid': ownerUid,
        'conversationId': conversationId,
        'sourceKey': sourceKey,
        'snapshotRevision': snapshotRevision,
        'asOf': asOf.toIso8601String(),
        'initialPrompt': initialPrompt,
        'rounds': <dynamic>[],
        if (reviewedActionContractVersion != null)
          'reviewedActionContractVersion': reviewedActionContractVersion,
        if (requiresGoalRecordRead) ...{
          'requiresGoalRecordRead': true,
          'initialRegistry': initialRegistry,
          if (bootstrapGoalRead != null) 'bootstrapGoalRead': bootstrapGoalRead,
        },
        if (bootstrapAccountRead != null) ...{
          'bootstrapAccountRead': bootstrapAccountRead,
          'initialRegistry': initialRegistry,
        },
      });

  factory SaraToolTurn.fromJson(Object? value) {
    final map = _object(value);
    _keys(map, {
      'version',
      'ownerUid',
      'conversationId',
      'sourceKey',
      'snapshotRevision',
      'asOf',
      'initialPrompt',
      'rounds'
    }, optional: {'reviewedActionContractVersion', 'requiresGoalRecordRead', 'initialRegistry', 'bootstrapGoalRead', 'bootstrapAccountRead'});
    if (map.containsKey('reviewedActionContractVersion') &&
        !const [2, 3].contains(map['reviewedActionContractVersion'])) {
      throw const FormatException('Unsupported reviewed action contract');
    }
    if (map['version'] != 1 || map['version'] is! int) {
      throw const FormatException('Unsupported tool turn version');
    }
    for (final key in ['ownerUid', 'conversationId', 'sourceKey']) {
      final identity = _text(map[key], 256);
      if (identity.trim() != identity ||
          RegExp(r'[\x00-\x1f\x7f]').hasMatch(identity)) {
        throw const FormatException('Invalid private tool turn identity');
      }
    }
    if (map['snapshotRevision'] is! String ||
        !RegExp(r'^[a-f0-9]{64}$')
            .hasMatch(map['snapshotRevision'] as String)) {
      throw const FormatException('Invalid snapshot revision');
    }
    final asOf = _text(map['asOf'], 64);
    if (DateTime.tryParse(asOf)?.toIso8601String() != asOf) {
      throw const FormatException('Invalid tool turn timestamp');
    }
    _text(map['initialPrompt'], maxTextBytes);
    final rounds = map['rounds'];
    if (rounds is! List || rounds.length > maxRounds) {
      throw const FormatException('Tool turn round limit');
    }
    if (map.containsKey('requiresGoalRecordRead')) {
      if (map['requiresGoalRecordRead'] != true ||
          !const [2, 3].contains(map['reviewedActionContractVersion'])) {
        throw const FormatException('Invalid goal record-read protocol');
      }
    }
    if (map.containsKey('requiresGoalRecordRead') ||
        map.containsKey('bootstrapAccountRead')) {
      final needsInitial = rounds.isEmpty ||
          SaraToolRound.fromJson(rounds.first).toolResults == null;
      if (needsInitial != map.containsKey('initialRegistry')) {
        throw const FormatException('Initial reference registry phase mismatch');
      }
      if (needsInitial) _object(map['initialRegistry']);
    } else if (map.containsKey('initialRegistry')) {
      throw const FormatException('Initial registry requires a record-read protocol');
    }
    if (map.containsKey('bootstrapGoalRead')) {
      final read = SaraToolResult.fromJson(map['bootstrapGoalRead']);
      final items = read.data?['items'];
      if (map['requiresGoalRecordRead'] != true ||
          read.tool != SaraToolName.listGoals ||
          read.requestId != 'bootstrap_goals_01' ||
          read.outcome != SaraToolOutcome.success ||
          items is! List || items.length > 3) {
        throw const FormatException('Invalid initial goal lookup');
      }
    }
    if (map.containsKey('bootstrapAccountRead')) {
      final read = SaraToolResult.fromJson(map['bootstrapAccountRead']);
      final data = read.data;
      final items = data?['items'];
      final activeBalances = data?['requestedScope'] == 'active' &&
          !data!.containsKey('requestedQuery');
      if (map.containsKey('requiresGoalRecordRead') ||
          map.containsKey('bootstrapGoalRead') ||
          read.tool != SaraToolName.listAccounts ||
          read.requestId != 'bootstrap_accounts_01' ||
          read.outcome != SaraToolOutcome.success ||
          items is! List || items.length > 5) {
        throw const FormatException('Invalid initial account lookup');
      }
      if (activeBalances) {
        final summary = data['balanceSummary'];
        if (data['total'] is! int || (data['total'] as int) < items.length ||
            data['returnedCount'] != items.length ||
            summary is! Map || summary['coversFullFilter'] != true ||
            summary['totalBalance'] is! String ||
            items.any((item) => item is! Map || item['archived'] != false)) {
          throw const FormatException('Invalid initial active account balances');
        }
      } else {
        if (items.length != 1 || items.single is! Map ||
          items.single['nameTruncated'] != false ||
          data?['total'] != 1 || data?['returnedCount'] != 1 ||
          data?['nextCursor'] != null) {
          throw const FormatException('Invalid initial account lookup');
        }
        _text(data?['requestedQuery'], 800);
      }
    }
    for (var index = 0; index < rounds.length; index++) {
      final round = SaraToolRound.fromJson(rounds[index]);
      if (index < rounds.length - 1 && round.toolResults == null) {
        throw const FormatException('An unfinished round cannot be followed');
      }
    }
    final encoded = jsonEncode(_json(map));
    if (utf8.encode(encoded).length > maxBytes) {
      throw const FormatException('Tool turn storage limit');
    }
    return SaraToolTurn._(encoded);
  }

  static const maxRounds = 3;
  static const maxToolsPerRound = 2;
  static const maxTextBytes = 24576;
  static const maxBytes = 256 * 1024;
  final String _encoded;
  int get version => 1;
  Map<String, dynamic> toJson() => _object(jsonDecode(_encoded));
  String get ownerUid => toJson()['ownerUid'] as String;
  String get conversationId => toJson()['conversationId'] as String;
  String get sourceKey => toJson()['sourceKey'] as String;
  String get snapshotRevision => toJson()['snapshotRevision'] as String;
  DateTime get asOf => DateTime.parse(toJson()['asOf'] as String);
  String get initialPrompt => toJson()['initialPrompt'] as String;
  int? get reviewedActionContractVersion => toJson()['reviewedActionContractVersion'] as int?;
  bool get requiresGoalRecordRead => toJson()['requiresGoalRecordRead'] == true;
  Map<String, dynamic>? get initialRegistry =>
      toJson()['initialRegistry'] as Map<String, dynamic>?;
  SaraToolResult? get bootstrapGoalRead => toJson()['bootstrapGoalRead'] == null
      ? null : SaraToolResult.fromJson(toJson()['bootstrapGoalRead']);
  SaraToolResult? get bootstrapAccountRead => toJson()['bootstrapAccountRead'] == null
      ? null : SaraToolResult.fromJson(toJson()['bootstrapAccountRead']);
  List<SaraToolRound> get rounds => List.unmodifiable(
      (toJson()['rounds'] as List).map(SaraToolRound.fromJson));

  SaraToolTurn appendRound(String prompt) {
    final map = toJson();
    final entries = map['rounds'] as List;
    if (entries.length >= maxRounds ||
        (entries.isNotEmpty && rounds.last.toolResults == null)) {
      throw StateError('Finish the current round before continuing');
    }
    entries.add({'prompt': prompt});
    return SaraToolTurn.fromJson(map);
  }

  SaraToolTurn captureResponse(
    int roundIndex, {
    required String requestId,
    required String rawResponse,
    required String model,
    Map<String, dynamic>? usage,
  }) {
    final map = toJson();
    final round = _round(map, roundIndex);
    final response = {
      'requestId': requestId,
      'rawResponse': rawResponse,
      'model': model,
      if (usage != null) 'usage': usage
    };
    if (round.containsKey('rawResponse')) {
      if (jsonEncode(_json(response)) !=
          jsonEncode(_json({
            for (final key in response.keys) key: round[key],
          }))) {
        throw StateError('A recorded response cannot be replaced');
      }
      return this;
    }
    round.addAll(response);
    return SaraToolTurn.fromJson(map);
  }

  SaraToolTurn captureToolResults(
    int roundIndex, {
    required List<Map<String, dynamic>> results,
    required Map<String, dynamic> readerRegistry,
  }) {
    final map = toJson();
    final round = _round(map, roundIndex);
    if (!round.containsKey('rawResponse')) {
      throw StateError('Record the response before tool results');
    }
    if (round.containsKey('toolResults')) {
      if (jsonEncode(_json(round['toolResults'])) !=
              jsonEncode(_json(results)) ||
          jsonEncode(_json(round['readerRegistry'])) !=
              jsonEncode(_json(readerRegistry))) {
        throw StateError('Recorded results cannot be replaced');
      }
      return this;
    }
    round['toolResults'] = results;
    round['readerRegistry'] = readerRegistry;
    if (roundIndex == 0) map.remove('initialRegistry');
    return SaraToolTurn.fromJson(map);
  }

  static Map<String, dynamic> _round(Map<String, dynamic> map, int index) {
    final rounds = map['rounds'] as List;
    if (index < 0 || index >= rounds.length || index != rounds.length - 1) {
      throw StateError('Only the latest existing round can advance');
    }
    return rounds[index] as Map<String, dynamic>;
  }
}

class SaraToolRound {
  SaraToolRound._(this._encoded);
  factory SaraToolRound.fromJson(Object? value) {
    final map = _object(value);
    _keys(map, {
      'prompt'
    }, optional: {
      'requestId',
      'rawResponse',
      'model',
      'usage',
      'toolResults',
      'readerRegistry'
    });
    _text(map['prompt'], SaraToolTurn.maxTextBytes);
    final captured = map.containsKey('rawResponse');
    if (captured) {
      _text(map['rawResponse'], SaraToolTurn.maxTextBytes);
      _text(map['model'], 256);
      _text(map['requestId'], 128);
    } else if (map.keys.any((key) => key != 'prompt')) {
      throw const FormatException('Uncaptured response has later phase data');
    }
    if (map.containsKey('usage')) _object(map['usage']);
    if (map.containsKey('toolResults')) {
      final results = map['toolResults'];
      if (results is! List || results.length > SaraToolTurn.maxToolsPerRound) {
        throw const FormatException('Tool result count limit');
      }
      final ids = <String>{};
      for (final result in results) {
        final parsed = SaraToolResult.fromJson(result);
        if (!ids.add(parsed.requestId)) {
          throw const FormatException('Duplicate tool result');
        }
      }
      _object(map['readerRegistry']);
    } else if (map.containsKey('readerRegistry')) {
      throw const FormatException('Registry requires recorded tool results');
    }
    return SaraToolRound._(jsonEncode(_json(map)));
  }
  final String _encoded;
  Map<String, dynamic> toJson() => _object(jsonDecode(_encoded));
  String get prompt => toJson()['prompt'] as String;
  String? get requestId => toJson()['requestId'] as String?;
  String? get rawResponse => toJson()['rawResponse'] as String?;
  String? get model => toJson()['model'] as String?;
  Map<String, dynamic>? get usage => toJson()['usage'] as Map<String, dynamic>?;
  List<Map<String, dynamic>>? get toolResults =>
      (toJson()['toolResults'] as List?)?.map(_object).toList();
  Map<String, dynamic>? get readerRegistry =>
      toJson()['readerRegistry'] as Map<String, dynamic>?;
}

Map<String, dynamic> _object(Object? value) {
  if (value is! Map || value.keys.any((key) => key is! String)) {
    throw const FormatException('Expected a private tool turn object');
  }
  return Map<String, dynamic>.from(value);
}

void _keys(Map<String, dynamic> map, Set<String> required,
    {Set<String> optional = const {}}) {
  if (!map.keys.toSet().containsAll(required) ||
      map.keys
          .any((key) => !required.contains(key) && !optional.contains(key))) {
    throw const FormatException('Invalid private tool turn fields');
  }
}

String _text(Object? value, int maximum) {
  if (value is! String ||
      value.isEmpty ||
      utf8.encode(value).length > maximum) {
    throw const FormatException('Private tool turn text limit');
  }
  return value;
}

Object? _json(Object? value, [int depth = 0]) {
  if (depth > 16) {
    throw const FormatException('Private tool turn nesting limit');
  }
  if (value == null || value is String || value is bool) return value;
  if (value is num && value.isFinite) return value;
  if (value is List && value.length <= 2048) {
    return value.map((entry) => _json(entry, depth + 1)).toList();
  }
  if (value is Map && value.length <= 2048) {
    final map = _object(value);
    final keys = map.keys.toList()..sort();
    return {for (final key in keys) key: _json(map[key], depth + 1)};
  }
  throw const FormatException('Invalid private tool turn JSON');
}
