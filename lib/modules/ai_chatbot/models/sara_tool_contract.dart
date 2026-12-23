import 'dart:convert';

/// Read/navigation capabilities are separate from reviewed financial actions.
enum SaraToolName {
  listGoals,
  getGoal,
  getGoalSchedule,
  listGoalActivity,
  listAccounts,
  getAccount,
  listAccountActivity,
  getGoalPreferences,
  openAppDestination;

  String get wireName => const {
        listGoals: 'list_goals',
        getGoal: 'get_goal',
        getGoalSchedule: 'get_goal_schedule',
        listGoalActivity: 'list_goal_activity',
        listAccounts: 'list_accounts',
        getAccount: 'get_account',
        listAccountActivity: 'list_account_activity',
        getGoalPreferences: 'get_goal_preferences',
        openAppDestination: 'open_app_destination',
      }[this]!;

  static SaraToolName parse(Object? value) {
    for (final tool in values) {
      if (tool.wireName == value) return tool;
    }
    throw const FormatException('Unsupported Sara tool');
  }
}

enum SaraToolKind { read, navigation }

enum SaraGoalScope { active, completed, archived, all }

enum SaraAccountScope { active, archived, all }

enum SaraActivityType { all, credit, debit }

enum SaraPreferenceCategory { all, currency, notifications, smartSuggestions }

enum SaraAppDestination {
  dashboard,
  goals,
  accounts,
  settings,
  goalDetails,
  goalActivity,
  accountDetails,
  billing,
}

enum SaraToolOutcome {
  success,
  needsInput,
  unavailable,
  unsupported,
  stale,
  failed
}

class SaraToolDefinition {
  SaraToolDefinition._(this.name, Map<String, dynamic> schema)
      : argumentSchema = _jsonObject(schema);

  final SaraToolName name;
  final Map<String, dynamic> argumentSchema;
  SaraToolKind get kind => name == SaraToolName.openAppDestination
      ? SaraToolKind.navigation
      : SaraToolKind.read;
}

/// Schema metadata and argument validation share one allowlist.
class SaraToolCatalog {
  SaraToolCatalog._();
  static const version = 1;
  static const defaultPageSize = 20;
  static const maxPageSize = 50;
  static const defaultProjectionCount = 12;
  static const maxProjectionCount = 60;
  static const maxOpaqueLength = 256;

  static final List<SaraToolDefinition> definitions = List.unmodifiable([
    for (final tool in SaraToolName.values)
      SaraToolDefinition._(tool, _argumentSchema(tool)),
  ]);

  static Map<String, dynamic> schemaFor(SaraToolName tool) =>
      definitions.singleWhere((entry) => entry.name == tool).argumentSchema;

  static Map<String, dynamic> get requestJsonSchema => _jsonObject({
        'anyOf': [
          for (final definition in definitions)
            _objectSchema({
              'version': {
                'type': 'integer',
                'enum': [version]
              },
              'requestId': {
                'type': 'string',
                'pattern': r'^[A-Za-z0-9][A-Za-z0-9_-]{7,63}$',
                'minLength': 8,
                'maxLength': 64,
              },
              'tool': {
                'type': 'string',
                'enum': [definition.name.wireName]
              },
              'arguments': definition.argumentSchema,
            }, [
              'version',
              'requestId',
              'tool',
              'arguments'
            ]),
        ],
      });

  static Map<String, dynamic> get resultJsonSchema =>
      _jsonObject(_objectSchema({
        'version': {
          'type': 'integer',
          'enum': [version]
        },
        'requestId': {
          'type': 'string',
          'pattern': r'^[A-Za-z0-9][A-Za-z0-9_-]{7,63}$',
          'minLength': 8,
          'maxLength': 64,
        },
        'tool': {
          'type': 'string',
          'enum': SaraToolName.values.map((v) => v.wireName).toList(),
        },
        'outcome': {
          'type': 'string',
          'enum': SaraToolOutcome.values.map((v) => v.name).toList(),
        },
        'data': {
          'type': ['object', 'null']
        },
        'message': {
          'type': ['string', 'null'],
          'maxLength': 4000
        },
      }, [
        'version',
        'requestId',
        'tool',
        'outcome'
      ]));
}

class SaraToolRequest {
  factory SaraToolRequest({
    required String requestId,
    required SaraToolName tool,
    required Map<String, dynamic> arguments,
    int version = SaraToolCatalog.version,
  }) {
    _version(version);
    _requestId(requestId);
    return SaraToolRequest._(requestId, tool, _arguments(tool, arguments));
  }

  const SaraToolRequest._(this.requestId, this.tool, this.arguments);

  factory SaraToolRequest.fromJson(Object? value) {
    final map = _object(value);
    _fields(map, {'version', 'requestId', 'tool', 'arguments'},
        required: {'version', 'requestId', 'tool', 'arguments'});
    _version(map['version']);
    return SaraToolRequest(
      requestId: _requestId(map['requestId']),
      tool: SaraToolName.parse(map['tool']),
      arguments: _object(map['arguments']),
    );
  }

  int get version => SaraToolCatalog.version;
  final String requestId;
  final SaraToolName tool;

  /// Normalized, immutable, tool-specific arguments. No identity is authoritative
  /// until the dispatcher resolves an app-issued reference in its current scope.
  final Map<String, dynamic> arguments;
  Map<String, dynamic> get argumentsMap => arguments;
  String? get goalRef => arguments['goalRef'] as String?;
  String? get accountRef => arguments['accountRef'] as String?;
  String? get cursor => arguments['cursor'] as String?;
  String? get query => arguments['query'] as String?;
  int? get pageSize => arguments['pageSize'] as int?;
  int? get projectionCount => arguments['projectionCount'] as int?;
  String? get asOfDate => arguments['asOfDate'] as String?;
  String? get fromDate => arguments['fromDate'] as String?;
  String? get toDate => arguments['toDate'] as String?;
  SaraGoalScope? get goalScope => tool == SaraToolName.listGoals
      ? SaraGoalScope.values.byName(arguments['scope'] as String)
      : null;
  SaraAccountScope? get accountScope => tool == SaraToolName.listAccounts
      ? SaraAccountScope.values.byName(arguments['scope'] as String)
      : null;
  SaraActivityType? get activityType => arguments.containsKey('type')
      ? SaraActivityType.values.byName(arguments['type'] as String)
      : null;
  SaraPreferenceCategory? get preferenceCategory => arguments
          .containsKey('category')
      ? SaraPreferenceCategory.values.byName(arguments['category'] as String)
      : null;
  SaraAppDestination? get destination => arguments.containsKey('destination')
      ? SaraAppDestination.values.byName(arguments['destination'] as String)
      : null;

  Map<String, dynamic> toJson() => {
        'version': version,
        'requestId': requestId,
        'tool': tool.wireName,
        'arguments': arguments,
      };
}

/// A parsed result is data, never permission to execute a model-produced claim.
class SaraToolResult {
  factory SaraToolResult({
    required String requestId,
    required SaraToolName tool,
    required SaraToolOutcome outcome,
    Map<String, dynamic>? data,
    String? message,
    int version = SaraToolCatalog.version,
  }) {
    _version(version);
    _requestId(requestId);
    final copied = data == null ? null : _jsonObject(data);
    if (copied != null && utf8.encode(jsonEncode(copied)).length > 65536) {
      throw const FormatException('Sara tool result is too large');
    }
    if (message != null && message.length > 4000) {
      throw const FormatException('Sara tool result message is too long');
    }
    return SaraToolResult._(requestId, tool, outcome, copied, message);
  }

  const SaraToolResult._(
      this.requestId, this.tool, this.outcome, this.data, this.message);

  factory SaraToolResult.fromJson(Object? value) {
    final map = _object(value);
    _fields(map, {'version', 'requestId', 'tool', 'outcome', 'data', 'message'},
        required: {'version', 'requestId', 'tool', 'outcome'});
    _version(map['version']);
    final outcome = _enumValue(map['outcome'],
        SaraToolOutcome.values.map((v) => v.name).toList(), 'outcome');
    if (map['message'] != null && map['message'] is! String) {
      throw const FormatException('Sara tool result message must be text');
    }
    return SaraToolResult(
      requestId: _requestId(map['requestId']),
      tool: SaraToolName.parse(map['tool']),
      outcome: SaraToolOutcome.values.byName(outcome),
      data: map['data'] == null ? null : _object(map['data']),
      message: map['message'] as String?,
    );
  }

  int get version => SaraToolCatalog.version;
  final String requestId;
  final SaraToolName tool;
  final SaraToolOutcome outcome;
  final Map<String, dynamic>? data;
  final String? message;

  Map<String, dynamic> toJson() => {
        'version': version,
        'requestId': requestId,
        'tool': tool.wireName,
        'outcome': outcome.name,
        if (data != null) 'data': data,
        if (message != null) 'message': message,
      };
}

Map<String, dynamic> _properties(SaraToolName tool) {
  final paging = {
    'pageSize': {
      'type': ['integer', 'null'],
      'minimum': 1,
      'maximum': 50,
      'default': 20
    },
    'cursor': {
      'type': ['string', 'null'],
      'minLength': 1,
      'maxLength': 256
    },
  };
  final activity = {
    'fromDate': {
      'type': ['string', 'null'],
      'pattern': r'^\d{4}-\d{2}-\d{2}$'
    },
    'toDate': {
      'type': ['string', 'null'],
      'pattern': r'^\d{4}-\d{2}-\d{2}$'
    },
    'type': {
      'type': ['string', 'null'],
      'enum': ['all', 'credit', 'debit', null],
      'default': 'all'
    },
    ...paging,
  };
  final goalRef = {'type': 'string', 'minLength': 1, 'maxLength': 256};
  final accountRef = {'type': 'string', 'minLength': 1, 'maxLength': 256};
  switch (tool) {
    case SaraToolName.listGoals:
    case SaraToolName.listAccounts:
      return {
        'scope': {
          'type': 'string',
          'enum': tool == SaraToolName.listGoals
              ? SaraGoalScope.values.map((v) => v.name).toList()
              : SaraAccountScope.values.map((v) => v.name).toList()
        },
        'query': {
          'type': ['string', 'null'],
          'maxLength': 200
        },
        ...paging,
      };
    case SaraToolName.getGoal:
      return {'goalRef': goalRef};
    case SaraToolName.getAccount:
      return {'accountRef': accountRef};
    case SaraToolName.getGoalSchedule:
      return {
        'goalRef': goalRef,
        'asOfDate': {
          'type': ['string', 'null'],
          'pattern': r'^\d{4}-\d{2}-\d{2}$'
        },
        'projectionCount': {
          'type': ['integer', 'null'],
          'minimum': 1,
          'maximum': 60,
          'default': 12
        },
      };
    case SaraToolName.listGoalActivity:
      return {'goalRef': goalRef, ...activity};
    case SaraToolName.listAccountActivity:
      return {'accountRef': accountRef, ...activity};
    case SaraToolName.getGoalPreferences:
      return {
        'category': {
          'type': ['string', 'null'],
          'enum': [...SaraPreferenceCategory.values.map((v) => v.name), null],
          'default': 'all'
        }
      };
    case SaraToolName.openAppDestination:
      return {
        'destination': {
          'type': 'string',
          'enum': SaraAppDestination.values.map((v) => v.name).toList()
        },
        'goalRef': goalRef,
        'accountRef': accountRef,
      };
  }
}

List<String> _required(SaraToolName tool) => switch (tool) {
      SaraToolName.listGoals || SaraToolName.listAccounts => ['scope'],
      SaraToolName.getGoal ||
      SaraToolName.getGoalSchedule ||
      SaraToolName.listGoalActivity =>
        ['goalRef'],
      SaraToolName.getAccount || SaraToolName.listAccountActivity => [
          'accountRef'
        ],
      SaraToolName.getGoalPreferences => [],
      SaraToolName.openAppDestination => ['destination'],
    };

Map<String, dynamic> _argumentSchema(SaraToolName tool) {
  final properties = _properties(tool);
  if (tool != SaraToolName.openAppDestination) {
    return _objectSchema(properties, _required(tool));
  }
  return {
    'anyOf': [
      _objectSchema({
        'destination': {
          'type': 'string',
          'enum': ['dashboard', 'goals', 'accounts', 'settings', 'billing']
        }
      }, [
        'destination'
      ]),
      _objectSchema({
        'destination': {
          'type': 'string',
          'enum': ['goalDetails', 'goalActivity']
        },
        'goalRef': properties['goalRef']
      }, [
        'destination',
        'goalRef'
      ]),
      _objectSchema({
        'destination': {
          'type': 'string',
          'enum': ['accountDetails']
        },
        'accountRef': properties['accountRef']
      }, [
        'destination',
        'accountRef'
      ]),
    ],
  };
}

Map<String, dynamic> _objectSchema(
        Map<String, dynamic> properties, List<String> required) =>
    {
      'type': 'object',
      'additionalProperties': false,
      'properties': properties,
      'required': required
    };

Map<String, dynamic> _arguments(SaraToolName tool, Map<String, dynamic> raw) {
  final properties = _properties(tool);
  _fields(raw, properties.keys.toSet(), required: _required(tool).toSet());
  final result = <String, dynamic>{};
  for (final entry in properties.entries) {
    final rule = entry.value as Map;
    var value = raw[entry.key];
    if (value == null && rule.containsKey('default')) value = rule['default'];
    if (value == null && !_required(tool).contains(entry.key)) continue;
    final types = rule['type'] is List ? rule['type'] as List : [rule['type']];
    if (types.contains('integer') && value is int) {
      if (value < (rule['minimum'] as int) ||
          value > (rule['maximum'] as int)) {
        throw FormatException('Invalid Sara tool range: ${entry.key}');
      }
    } else if (types.contains('string') && value is String) {
      if (value.length > (rule['maxLength'] as int? ?? 4000)) {
        throw FormatException('Sara tool argument too long: ${entry.key}');
      }
      value = value.trim();
      if (value.length < (rule['minLength'] as int? ?? 0) ||
          RegExp(r'[\x00-\x1f\x7f]').hasMatch(value)) {
        throw FormatException('Invalid Sara tool text: ${entry.key}');
      }
      if (entry.key.endsWith('Date')) _civilDate(value);
      if (entry.key == 'query' && value.isEmpty) continue;
    } else {
      throw FormatException('Invalid Sara tool argument type: ${entry.key}');
    }
    if (rule.containsKey('enum')) {
      value = _enumValue(value, rule['enum'] as List, entry.key);
    }
    result[entry.key] = value;
  }
  if (result['fromDate'] != null &&
      result['toDate'] != null &&
      (result['fromDate'] as String).compareTo(result['toDate'] as String) >
          0) {
    throw const FormatException('Sara tool date range is reversed');
  }
  if (tool == SaraToolName.openAppDestination) {
    final destination = result['destination'];
    final goal = destination == 'goalDetails' || destination == 'goalActivity';
    final account = destination == 'accountDetails';
    if ((goal && result['goalRef'] == null) ||
        (account && result['accountRef'] == null) ||
        (!goal && raw.containsKey('goalRef')) ||
        (!account && raw.containsKey('accountRef'))) {
      throw const FormatException('Sara destination references do not match');
    }
  }
  return Map.unmodifiable(result);
}

void _civilDate(String value) {
  if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(value)) {
    throw const FormatException('Expected a civil date');
  }
  final year = int.parse(value.substring(0, 4));
  final month = int.parse(value.substring(5, 7));
  final day = int.parse(value.substring(8, 10));
  final date = DateTime.utc(year, month, day);
  if (year < 1 || date.year != year || date.month != month || date.day != day) {
    throw const FormatException('Invalid civil date');
  }
}

void _version(Object? value) {
  if (value is! int || value != SaraToolCatalog.version) {
    throw const FormatException('Unsupported Sara tool contract version');
  }
}

String _requestId(Object? value) {
  if (value is! String ||
      !RegExp(r'^[A-Za-z0-9][A-Za-z0-9_-]{7,63}$').hasMatch(value)) {
    throw const FormatException('Invalid Sara tool request ID');
  }
  return value;
}

String _enumValue(Object? value, List allowed, String field) {
  if (value is! String || !allowed.contains(value)) {
    throw FormatException('Unsupported Sara tool value: $field');
  }
  return value;
}

Map<String, dynamic> _object(Object? value) {
  if (value is! Map || value.keys.any((key) => key is! String)) {
    throw const FormatException('Expected a Sara tool object');
  }
  return Map<String, dynamic>.from(value);
}

void _fields(Map<String, dynamic> map, Set<String> allowed,
    {Set<String> required = const {}}) {
  if (map.keys.any((key) => !allowed.contains(key)) ||
      required.any((key) => !map.containsKey(key))) {
    throw const FormatException('Unknown or missing Sara tool fields');
  }
}

Map<String, dynamic> _jsonObject(Map<String, dynamic> value) =>
    _json(value, 0) as Map<String, dynamic>;

Object? _json(Object? value, int depth) {
  if (depth > 16) throw const FormatException('Sara tool JSON is too deep');
  if (value == null || value is bool || value is String) return value;
  if (value is num && value.isFinite) return value;
  if (value is List && value.length <= 1000) {
    return List.unmodifiable(value.map((v) => _json(v, depth + 1)));
  }
  if (value is Map && value.length <= 1000) {
    final map = _object(value);
    final keys = map.keys.toList()..sort();
    return Map<String, dynamic>.unmodifiable({
      for (final key in keys) key: _json(map[key], depth + 1),
    });
  }
  throw const FormatException('Unsupported Sara tool JSON value');
}
