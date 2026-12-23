import 'dart:convert';

import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/services/goal_schedule_service.dart';
import 'package:goal_x/services/ledger_math.dart';
import 'package:uuid/uuid.dart';

import '../models/sara_tool_contract.dart';
import 'sara_finance_snapshot.dart';

/// App-internal resolution only. These identities must never enter tool JSON.
class SaraResolvedReference {
  const SaraResolvedReference._(this.kind, this.uuid);
  final String kind;
  final String uuid;
}

class _Page {
  const _Page(this.query, this.offset);
  final String query;
  final int offset;
}

/// Pure reads over one detached snapshot. A registry belongs to exactly one
/// owner/conversation/epoch/revision and must be discarded when it is replaced.
class SaraReadTools {
  SaraReadTools.forSnapshot(
    this._snapshot, {
    required bool Function(SaraFinanceSnapshot) isCurrent,
  }) : _isCurrent = isCurrent;

  final SaraFinanceSnapshot _snapshot;
  final bool Function(SaraFinanceSnapshot) _isCurrent;
  final Map<String, SaraResolvedReference> _references = {};
  final Map<String, String> _referenceKeys = {};
  final Map<String, _Page> _pages = {};

  bool get hasIssuedGoalReference =>
      _current() &&
      _references.values.any((reference) => reference.kind == 'goal');

  /// Private app journal only. Never include these identities in model output.
  Map<String, dynamic> exportState() {
    if (!_current() || _references.length > 1000 || _pages.length > 128) {
      throw StateError('Reference registry is unavailable');
    }
    final state = <String, dynamic>{
      'version': 1,
      'ownerUid': _snapshot.ownerUid,
      'conversationId': _snapshot.conversationId,
      'revision': _snapshot.revision,
      'references': {
        for (final entry in _references.entries)
          entry.key: {'kind': entry.value.kind, 'uuid': entry.value.uuid}
      },
      'pages': {
        for (final entry in _pages.entries)
          entry.key: {'query': entry.value.query, 'offset': entry.value.offset}
      },
    };
    if (utf8.encode(jsonEncode(state)).length > 192 * 1024) {
      throw StateError('Reference registry storage limit');
    }
    return state;
  }

  /// All-or-nothing restore into this process's current scoped snapshot. The
  /// old process epoch is intentionally absent; owner and revision still match.
  bool restoreState(Map<String, dynamic> state) {
    if (!_current()) return false;
    try {
      if (utf8.encode(jsonEncode(state)).length > 192 * 1024 ||
          state.length != 6 ||
          !state.keys.toSet().containsAll({
            'version',
            'ownerUid',
            'conversationId',
            'revision',
            'references',
            'pages'
          }) ||
          state['version'] is! int ||
          state['version'] != 1 ||
          state['ownerUid'] != _snapshot.ownerUid ||
          state['conversationId'] != _snapshot.conversationId ||
          state['revision'] != _snapshot.revision) {
        return false;
      }
      final refs = state['references'];
      final pages = state['pages'];
      if (refs is! Map ||
          pages is! Map ||
          refs.length > 1000 ||
          pages.length > 128) {
        return false;
      }
      final candidate =
          SaraReadTools.forSnapshot(_snapshot, isCurrent: _isCurrent);
      for (final entry in refs.entries) {
        if (!_registryToken(entry.key, 'sr_') || entry.value is! Map)
          return false;
        final value = entry.value as Map;
        if (value.length != 2 ||
            !value.containsKey('kind') ||
            !value.containsKey('uuid')) {
          return false;
        }
        final kind = value['kind'];
        final uuid = value['uuid'];
        if (uuid is! String ||
            uuid.isEmpty ||
            uuid.length > 256 ||
            RegExp(r'[\x00-\x1f\x7f]').hasMatch(uuid)) {
          return false;
        }
        final count = switch (kind) {
          'goal' => _snapshot.goals
              .where((g) => g.uuid == uuid && g.deletedAt == null)
              .length,
          'account' => _snapshot.accounts
              .where((a) => a.uuid == uuid && a.deletedAt == null)
              .length,
          'activity' => _snapshot.transactions
              .where((t) => t.uuid == uuid && t.deletedAt == null)
              .length,
          _ => 0,
        };
        if (count != 1 || candidate._referenceKeys.containsKey('$kind:$uuid'))
          return false;
        candidate._references[entry.key as String] =
            SaraResolvedReference._(kind as String, uuid);
        candidate._referenceKeys['$kind:$uuid'] = entry.key as String;
      }
      final restoredPages = <String, _Page>{};
      for (final entry in pages.entries) {
        if (!_registryToken(entry.key, 'sp_') || entry.value is! Map)
          return false;
        final value = entry.value as Map;
        if (value.length != 2 ||
            !value.containsKey('query') ||
            !value.containsKey('offset')) return false;
        final query = value['query'];
        final offset = value['offset'];
        if (query is! String ||
            utf8.encode(query).length > 8192 ||
            offset is! int ||
            offset < 1 ||
            offset > 1000000) {
          return false;
        }
        final raw = jsonDecode(query);
        if (raw is! Map) return false;
        final args = Map<String, dynamic>.from(raw);
        final tool = SaraToolName.parse(args.remove('tool'));
        if (!const {
              SaraToolName.listGoals,
              SaraToolName.listAccounts,
              SaraToolName.listGoalActivity,
              SaraToolName.listAccountActivity
            }.contains(tool) ||
            args.containsKey('cursor')) {
          return false;
        }
        final request = SaraToolRequest(
            requestId: 'registry_restore_01', tool: tool, arguments: args);
        if (jsonEncode(
                _canonical({'tool': tool.wireName, ...request.arguments})) !=
            query) return false;
        final total = candidate._read(request)['total'] as int;
        final size = request.pageSize ?? 20;
        if (offset >= total || offset % size != 0) return false;
        restoredPages[entry.key as String] = _Page(query, offset);
      }
      if (!_current()) return false;
      // Candidate validation may issue temporary refs while counting a page.
      // Commit only the exact persisted entries, not those temporary tokens.
      _references.clear();
      _referenceKeys.clear();
      for (final entry in refs.entries) {
        final value = entry.value as Map;
        _references[entry.key as String] = SaraResolvedReference._(
            value['kind'] as String, value['uuid'] as String);
        _referenceKeys['${value['kind']}:${value['uuid']}'] =
            entry.key as String;
      }
      _pages
        ..clear()
        ..addAll(restoredPages);
      return true;
    } catch (_) {
      return false;
    }
  }

  static bool _registryToken(Object? token, String prefix) =>
      token is String &&
      RegExp('^$prefix[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\$')
          .hasMatch(token);

  bool _current() {
    try {
      return _isCurrent(_snapshot);
    } catch (_) {
      return false;
    }
  }

  bool isBoundTo(SaraFinanceSnapshot snapshot) =>
      _current() &&
      snapshot.ownerUid == _snapshot.ownerUid &&
      snapshot.conversationId == _snapshot.conversationId &&
      snapshot.sessionEpoch == _snapshot.sessionEpoch &&
      snapshot.revision == _snapshot.revision;

  SaraResolvedReference? resolveReference(String reference,
      {required String kind}) {
    if (!_current()) return null;
    final resolved = _references[reference];
    return resolved?.kind == kind ? resolved : null;
  }

  String _reference(String kind, String uuid) {
    final key = '$kind:$uuid';
    return _referenceKeys.putIfAbsent(key, () {
      final token = 'sr_${const Uuid().v4()}';
      _references[token] = SaraResolvedReference._(kind, uuid);
      return token;
    });
  }

  SaraToolResult dispatch(SaraToolRequest request) {
    SaraToolResult result(SaraToolOutcome outcome,
            {Map<String, dynamic>? data, String? message}) =>
        SaraToolResult(
            requestId: request.requestId,
            tool: request.tool,
            outcome: outcome,
            data: data,
            message: message);
    if (!_current()) {
      return result(SaraToolOutcome.stale,
          message: 'Your records changed. Refresh before continuing.');
    }
    if (request.tool == SaraToolName.openAppDestination) {
      return result(SaraToolOutcome.unsupported,
          message: 'Opening a page is not available through this reader.');
    }
    try {
      final data = _read(request);
      if (!_current()) {
        return result(SaraToolOutcome.stale,
            message: 'Your records changed. Refresh before continuing.');
      }
      return result(SaraToolOutcome.success, data: {
        ...data,
        'asOf': _snapshot.asOf.toIso8601String(),
        'source': 'goalx_local_records',
        'bankConnected': false,
        'movesMoney': false,
        'currency': _snapshot.preferences['currency'],
      });
    } on ArgumentError {
      if (!_current()) {
        return result(SaraToolOutcome.stale,
            message: 'Your records changed. Refresh before continuing.');
      }
      return result(SaraToolOutcome.needsInput,
          message:
              'Choose a current result and valid filters, then try again.');
    } catch (_) {
      return result(SaraToolOutcome.failed,
          message: 'These records could not be read safely.');
    }
  }

  Map<String, dynamic> _read(SaraToolRequest request) {
    final args = request.arguments;
    switch (request.tool) {
      case SaraToolName.listGoals:
        final scope = args['scope'];
        if (!const {'active', 'completed', 'archived', 'all'}.contains(scope)) {
          throw ArgumentError('scope');
        }
        final goals = _snapshot.goals
            .where((g) =>
                g.deletedAt == null &&
                (scope == 'all' ||
                    (scope == 'archived'
                        ? g.archived
                        : scope == 'completed'
                            ? g.completed && !g.archived
                            : !g.completed && !g.archived)) &&
                _matches(g.title, args['query']))
            .toList()
          ..sort((a, b) => _compare(a.title, a.uuid, b.title, b.uuid));
        return _page(request, goals.map(_goal).toList());
      case SaraToolName.getGoal:
        return {'goal': _goal(_findGoal(args['goalRef']))};
      case SaraToolName.getGoalSchedule:
        return _schedule(_findGoal(args['goalRef']), args);
      case SaraToolName.listGoalActivity:
        final goal = _findGoal(args['goalRef']);
        return _activity(request, (t) => t.goalUuid == goal.uuid);
      case SaraToolName.listAccounts:
        final scope = args['scope'];
        if (!const {'active', 'archived', 'all'}.contains(scope)) {
          throw ArgumentError('scope');
        }
        final accounts = _snapshot.accounts
            .where((a) =>
                a.deletedAt == null &&
                (scope == 'all' ||
                    (scope == 'archived' ? a.archived : !a.archived)) &&
                _matches(a.name, args['query']))
            .toList()
          ..sort((a, b) => _compare(a.name, a.uuid, b.name, b.uuid));
        return {
          ..._page(request, accounts.map(_account).toList()),
          'balanceSummary': _accountBalanceSummary(accounts),
        };
      case SaraToolName.getAccount:
        return {'account': _account(_findAccount(args['accountRef']))};
      case SaraToolName.listAccountActivity:
        final account = _findAccount(args['accountRef']);
        return _activity(request, (t) => t.accountUuid == account.uuid);
      case SaraToolName.getGoalPreferences:
        final category = args['category'] ?? 'all';
        if (!const {'all', 'currency', 'notifications', 'smartSuggestions'}
            .contains(category)) {
          throw ArgumentError('category');
        }
        final prefs = _snapshot.preferences;
        return {
          'scope': 'thisDevice',
          'preferences': {
            if (category == 'all' || category == 'currency')
              'currency': {
                'value': prefs['currency'],
                'configured': prefs['currencyConfigured'] == true,
                'conversionSupported': false,
              },
            if (category == 'all' || category == 'notifications')
              'notifications': _notificationPreferences(prefs['notifications']),
            if (category == 'all' || category == 'smartSuggestions')
              'smartSuggestions': prefs['smartSuggestions'],
          }
        };
      case SaraToolName.openAppDestination:
        throw ArgumentError('unsupported');
    }
  }

  Map<String, dynamic> _notificationPreferences(dynamic raw) {
    final map = raw is Map ? raw : const {};
    return {
      for (final key in [
        'enabled',
        'goalReminders',
        'milestones',
        'permission'
      ])
        key: map[key]
    };
  }

  SavingsGoal _findGoal(dynamic reference) {
    final resolved =
        reference is String ? resolveReference(reference, kind: 'goal') : null;
    final found = _snapshot.goals
        .where((g) => g.deletedAt == null && g.uuid == resolved?.uuid)
        .toList();
    if (found.length != 1) throw ArgumentError('goalRef');
    return found.single;
  }

  Account _findAccount(dynamic reference) {
    final resolved = reference is String
        ? resolveReference(reference, kind: 'account')
        : null;
    final found = _snapshot.accounts
        .where((a) => a.deletedAt == null && a.uuid == resolved?.uuid)
        .toList();
    if (found.length != 1) throw ArgumentError('accountRef');
    return found.single;
  }

  Map<String, dynamic> _goal(SavingsGoal goal) {
    final transactions = _snapshot.transactions.where((t) =>
        t.goalUuid == goal.uuid &&
        t.deletedAt == null &&
        !t.date.isAfter(_snapshot.asOf));
    var progress = LedgerDecimal.zero;
    for (final t in transactions) {
      if (t.type != 'credit' && t.type != 'debit') throw StateError('type');
      progress = progress.addAmount(LedgerMath.effectOnGoalProgress(
          transactionType: t.type, amount: t.amount));
    }
    return {
      'goalRef': _reference('goal', goal.uuid),
      'title': goal.title == null ? null : _label(goal.title!),
      'titleTruncated': (goal.title?.runes.length ?? 0) > 250,
      'mode': goal.goalMode,
      'archived': goal.archived,
      'completed': goal.completed,
      'targetAmount': _money(goal.targetAmount),
      'recordedNet': progress.decimal,
      'targetDate': goal.targetDate == null ? null : _civil(goal.targetDate!),
      'remindersEnabled': !goal.remindersMuted,
      'stepUpPercent': goal.stepUpPercent,
      'stepUpIntervalMonths':
          goal.stepUpPercent == null ? null : goal.stepUpIntervalMonths,
      if (goal.isRecurring)
        'recurrence': {
          'cycleTargetAmount': _money(goal.effectiveCycleTarget),
          'overallTargetAmount': goal.overallTargetAmount == null
              ? null
              : _money(goal.overallTargetAmount!),
          'frequency': goal.recurrenceFrequency,
          'interval': goal.recurrenceInterval,
          'anchorDate': goal.recurrenceAnchorDate == null
              ? null
              : _civil(goal.recurrenceAnchorDate!),
          'endType': goal.recurrenceEndType,
          'endDate': goal.recurrenceEndDate == null
              ? null
              : _civil(goal.recurrenceEndDate!),
          'count': goal.recurrenceCount,
          'fundingFrequency': goal.fundingFrequency,
          'carryForward': goal.carryForward,
        },
    };
  }

  Map<String, dynamic> _account(Account account) => {
        'accountRef': _reference('account', account.uuid),
        'name': _label(account.name),
        'nameTruncated': account.name.runes.length > 250,
        'type': account.accountType,
        'balance': _money(account.currentBalance),
        'archived': account.archived,
        'goalAvailability': account.goalAvailability,
        'availableOn':
            account.availableOn == null ? null : _civil(account.availableOn!),
      };

  Map<String, dynamic> _accountBalanceSummary(List<Account> accounts) {
    var total = LedgerDecimal.zero;
    double? highest;
    final leaders = <Account>[];
    var leaderCount = 0;
    for (final account in accounts) {
      total = total.addAmount(account.currentBalance);
      if (highest == null || account.currentBalance > highest) {
        highest = account.currentBalance;
        leaders.clear();
        leaderCount = 0;
      }
      if (account.currentBalance == highest) {
        leaderCount++;
        if (leaders.length < 5) leaders.add(account);
      }
    }
    return {
      'coversFullFilter': true,
      'totalBalance': total.decimal,
      'highestBalance': highest == null ? null : _money(highest),
      'highestBalanceCount': leaderCount,
      'highestBalanceAccounts': leaders.map(_account).toList(),
    };
  }

  Map<String, dynamic> _activity(
      SaraToolRequest request, bool Function(AccountTransaction) matches) {
    final args = request.arguments;
    final type = args['type'] ?? 'all';
    if (!const {'all', 'credit', 'debit'}.contains(type)) {
      throw ArgumentError('type');
    }
    final from =
        args['fromDate'] == null ? null : _parseCivil(args['fromDate']);
    final to = args['toDate'] == null ? null : _parseCivil(args['toDate']);
    if (from != null && to != null && from.isAfter(to)) {
      throw ArgumentError('range');
    }
    final entityRows = _snapshot.transactions
        .where((t) => t.deletedAt == null && matches(t))
        .toList();
    if (entityRows.any((t) => t.type != 'credit' && t.type != 'debit')) {
      throw StateError('Unknown recorded transaction type');
    }
    final rows = entityRows.where((t) {
      final date = DateTime(t.date.year, t.date.month, t.date.day);
      return t.deletedAt == null &&
          matches(t) &&
          (type == 'all' || t.type == type) &&
          (from == null || !date.isBefore(from)) &&
          (to == null || !date.isAfter(to));
    }).toList()
      ..sort((a, b) {
        final date = b.date.compareTo(a.date);
        return date == 0 ? a.uuid.compareTo(b.uuid) : date;
      });
    final page = _page(
        request,
        rows
            .map((t) => <String, dynamic>{
                  'activityRef': _reference('activity', t.uuid),
                  'date': _civil(t.date),
                  'type': t.type,
                  'amount': _money(t.amount),
                  'futureRecorded': t.date.isAfter(_snapshot.asOf),
                })
            .toList());
    final selected = (page['items'] as List)
        .map((item) => _references[item['activityRef']]!.uuid)
        .toSet();
    return {
      ...page,
      'basis': 'recordedTransactions',
      'filteredTotals': _activityTotals(rows),
      'pageTotals':
          _activityTotals(rows.where((t) => selected.contains(t.uuid))),
    };
  }

  Map<String, dynamic> _activityTotals(Iterable<AccountTransaction> rows) {
    var credit = LedgerDecimal.zero;
    var debit = LedgerDecimal.zero;
    var balanceEffect = LedgerDecimal.zero;
    var future = 0;
    var count = 0;
    for (final t in rows) {
      count++;
      if (t.date.isAfter(_snapshot.asOf)) future++;
      if (t.type == 'credit') {
        credit = credit.addAmount(t.amount);
      } else {
        debit = debit.addAmount(t.amount);
      }
      balanceEffect = balanceEffect.addAmount(LedgerMath.accountEffect(
          transactionType: t.type,
          amount: t.amount,
          schemaVersion: t.schemaVersion));
    }
    return {
      'credit': credit.decimal,
      'debit': debit.decimal,
      'goalNet': credit.subtract(debit).decimal,
      'accountBalanceEffect': balanceEffect.decimal,
      'recordCount': count,
      'futureRecordedCount': future
    };
  }

  Map<String, dynamic> _schedule(SavingsGoal goal, Map<String, dynamic> args) {
    if (!goal.isRecurring) return {'recurring': false, 'upcoming': <dynamic>[]};
    if (GoalScheduleService.validate(goal) != null) {
      throw StateError('schedule');
    }
    final selectedDate =
        args['asOfDate'] == null ? null : _parseCivil(args['asOfDate']);
    final now = selectedDate == null
        ? _snapshot.asOf
        : DateTime(selectedDate.year, selectedDate.month, selectedDate.day + 1)
            .subtract(const Duration(microseconds: 1));
    final count = args['projectionCount'] ?? 12;
    if (count is! int || count < 1 || count > 60) throw ArgumentError('count');
    final current = GoalScheduleService.calculate(
        goal: goal,
        transactions: _snapshot.transactions,
        occurrences: _snapshot.occurrences,
        now: now);
    final upcoming = <Map<String, dynamic>>[];
    if (current != null && !current.window.scheduleEnded) {
      for (var i = current.window.index;
          i < current.window.index + count;
          i++) {
        final window = GoalScheduleService.windowForIndex(goal, i);
        if (window == null) break;
        upcoming.add({
          'number': i + 1,
          'dueDate': _civil(window.dueDate),
          'targetAmount': _money(
              GoalScheduleService.contributionTargetOn(goal, window.dueDate))
        });
      }
    }
    return {
      'recurring': true,
      'scheduleEnded': current?.window.scheduleEnded ?? true,
      'current': current == null
          ? null
          : {
              'dueDate': _civil(current.window.dueDate),
              'targetAmount': _money(current.targetAmount),
              'recordedAmount': _money(current.recordedAmount),
              'gap': _money(current.gap),
              'status': current.status.name,
              'lifetimeNetContributions':
                  _money(current.lifetimeNetContributions),
              'availableReserve': _money(current.availableReserve),
            },
      'upcoming': upcoming,
      'projectionOnly': true
    };
  }

  Map<String, dynamic> _page(
      SaraToolRequest request, List<Map<String, dynamic>> rows) {
    final size = request.arguments['pageSize'] ?? 20;
    if (size is! int || size < 1 || size > 50) throw ArgumentError('size');
    final query = jsonEncode(_canonical({
      'tool': request.tool.wireName,
      ...request.arguments,
    }));
    final cursor = request.arguments['cursor'];
    var offset = 0;
    if (cursor != null) {
      final page = _pages[cursor];
      if (page == null || page.query != query) throw ArgumentError('cursor');
      offset = page.offset;
    }
    final end = (offset + size).clamp(0, rows.length);
    String? next;
    if (end < rows.length) {
      next = 'sp_${const Uuid().v4()}';
      _pages[next] = _Page(query, end);
    }
    return {
      'items': rows.sublist(offset, end),
      'total': rows.length,
      'returnedCount': end - offset,
      if (request.arguments.containsKey('scope'))
        'requestedScope': request.arguments['scope'],
      if (request.arguments['query'] != null)
        'requestedQuery': request.arguments['query'],
      'nextCursor': next
    };
  }

  static dynamic _canonical(dynamic value) {
    if (value is Map) {
      final keys = value.keys
          .map((k) => k.toString())
          .where((k) => k != 'cursor')
          .toList()
        ..sort();
      return {for (final k in keys) k: _canonical(value[k])};
    }
    return value;
  }

  static bool _matches(String? title, dynamic query) =>
      query == null ||
      (title ?? '')
          .toLowerCase()
          .contains((query as String).trim().toLowerCase());
  static int _compare(String? a, String au, String? b, String bu) {
    final title = (a ?? '').toLowerCase().compareTo((b ?? '').toLowerCase());
    return title == 0 ? au.compareTo(bu) : title;
  }

  static String _money(double amount) =>
      LedgerDecimal.fromAmount(amount).decimal;
  static String _label(String value) =>
      String.fromCharCodes(value.runes.take(250));
  static String _civil(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-'
      '${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
  static DateTime _parseCivil(dynamic raw) {
    if (raw is! String || !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(raw)) {
      throw ArgumentError('date');
    }
    final date = DateTime.tryParse(raw);
    if (date == null || _civil(date) != raw) throw ArgumentError('date');
    return date;
  }
}
