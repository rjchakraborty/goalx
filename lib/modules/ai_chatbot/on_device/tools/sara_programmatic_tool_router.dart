import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/modules/ai_chatbot/models/chatbot_action.dart';
import 'package:goal_x/modules/ai_chatbot/models/clarification_question.dart';
import 'package:goal_x/modules/ai_chatbot/models/sara_tool_contract.dart';
import 'package:goal_x/modules/ai_chatbot/services/sara_finance_snapshot.dart';
import 'package:goal_x/modules/ai_chatbot/services/sara_read_tools.dart';
import 'package:goal_x/storage/storage_manager.dart';
import 'package:goal_x/utils/compact_amount_parser.dart';

import 'sara_local_slot_turn.dart';
import 'sara_slot_parsers.dart';

/// Output returned by [SaraProgrammaticToolRouter.route].
class SaraToolRouteResult {
  const SaraToolRouteResult({
    required this.handled,
    this.replyMessage = '',
    this.clarification,
    this.actions = const <ChatbotAction>[],
    this.nextSlotTurn,
    this.navigationDestination,
    this.navigationArgs,
    this.suggestions = const <String>[],
    this.resolvedTargetUuid,
    this.resolvedTargetTitle,
    this.resolvedParentUuid,
    this.resolvedParentKind,
  });

  const SaraToolRouteResult.unhandled() : this(handled: false);

  final bool handled;
  final String replyMessage;
  final ClarificationQuestion? clarification;
  final List<ChatbotAction> actions;
  final SaraLocalSlotTurn? nextSlotTurn;
  final SaraAppDestination? navigationDestination;
  final Map<String, dynamic>? navigationArgs;
  final List<String> suggestions;
  final String? resolvedTargetUuid;
  final String? resolvedTargetTitle;
  final String? resolvedParentUuid;
  final String? resolvedParentKind;
}

/// Deterministic, LLM-free router covering all 9 GoalX read/navigation tools
/// and 8 reviewed write actions with single-question slot filling.
class SaraProgrammaticToolRouter {
  const SaraProgrammaticToolRouter();

  static final RegExp _cancelPattern = RegExp(
    r'^(?:please\s+)?(?:cancel|never\s*mind|stop|forget\s+it|abort|'
    r'don\x27t\s+create|do\s+not\s+create|mat\s+banao|chhodo|rehne\s+do)\b',
    caseSensitive: false,
  );

  static final RegExp _correctionHint = RegExp(
    r'\b(?:instead|actually|make\s+it|change\s+(?:it|that|amount|date|name)|'
    r'nahi|badal\s+do|ki\s+jagah)\b',
    caseSensitive: false,
  );

  SaraToolRouteResult route({
    required String userQuery,
    required SaraFinanceSnapshot snapshot,
    required bool Function() isCurrent,
    SaraLocalSlotTurn? activeTurn,
    String language = 'English',
    String sourceKey = 'local_turn',
    DateTime? now,
    String? neuralIntent,
    double? neuralConfidence,
  }) {
    if (!isCurrent()) {
      return const SaraToolRouteResult(
        handled: true,
        replyMessage: 'Your records changed. Refresh and ask again.',
      );
    }

    final trimmed = userQuery.trim();
    if (trimmed.isEmpty) return const SaraToolRouteResult.unhandled();

    final clockNow = now ?? snapshot.asOf;
    final isHinglish = language.trim().toLowerCase() == 'hinglish';
    final currencyCode =
        (snapshot.preferences['currency'] ?? 'INR').toString();

    if (activeTurn != null) {
      if (_cancelPattern.hasMatch(trimmed)) {
        return SaraToolRouteResult(
          handled: true,
          replyMessage: isHinglish
              ? 'Theek hai, maine yeh request cancel kar di hai. Koi record save nahi hua hai.'
              : 'Cancelled. No records were changed.',
          nextSlotTurn: null,
          suggestions: isHinglish
              ? const ['Mere active goals dikhao', 'Mere accounts dikhao']
              : const ['Show my active goals', 'Show my active accounts'],
        );
      }
      final preemptNav = _tryNavigation(
        trimmed,
        snapshot: snapshot,
        isCurrent: isCurrent,
        isHinglish: isHinglish,
      );
      if (preemptNav != null) return preemptNav;

      final preemptRead = _tryReadTool(
        trimmed,
        snapshot: snapshot,
        isCurrent: isCurrent,
        isHinglish: isHinglish,
        currencyCode: currencyCode,
      );
      if (preemptRead != null) return preemptRead;

      return _continueActiveTurn(
        userQuery: trimmed,
        activeTurn: activeTurn,
        snapshot: snapshot,
        isCurrent: isCurrent,
        isHinglish: isHinglish,
        currencyCode: currencyCode,
        now: clockNow,
      );
    }

    // 1. Explicit navigation intents (open_app_destination).
    final navResult = _tryNavigation(
      trimmed,
      snapshot: snapshot,
      isCurrent: isCurrent,
      isHinglish: isHinglish,
    );
    if (navResult != null) return navResult;

    // 2. Read-only snapshot queries (8 read tools).
    final readResult = _tryReadTool(
      trimmed,
      snapshot: snapshot,
      isCurrent: isCurrent,
      isHinglish: isHinglish,
      currencyCode: currencyCode,
    );
    if (readResult != null) return readResult;

    // 3. Reviewed write proposals (8 write actions).
    final writeResult = _tryStartWriteAction(
      trimmed,
      snapshot: snapshot,
      isCurrent: isCurrent,
      isHinglish: isHinglish,
      currencyCode: currencyCode,
      sourceKey: sourceKey,
      now: clockNow,
    );
    if (writeResult != null) return writeResult;

    // 4. High-confidence neural NLU intent dispatch (>= 0.72).
    if (neuralIntent != null && (neuralConfidence ?? 0.0) >= 0.72) {
      final neuralResult = _dispatchNeuralIntent(
        neuralIntent: neuralIntent,
        query: trimmed,
        snapshot: snapshot,
        isCurrent: isCurrent,
        isHinglish: isHinglish,
        currencyCode: currencyCode,
        sourceKey: sourceKey,
        now: clockNow,
      );
      if (neuralResult != null) return neuralResult;
    }

    return const SaraToolRouteResult.unhandled();
  }

  // ─── Navigation (open_app_destination) ────────────────────────────────────

  SaraToolRouteResult? _tryNavigation(
    String query, {
    required SaraFinanceSnapshot snapshot,
    required bool Function() isCurrent,
    required bool isHinglish,
  }) {
    final lower = query.toLowerCase();
    final wantsNav = RegExp(
      r'^(?:please\s+)?(?:open|go\s+to|navigate\s+to|take\s+me\s+to|show\s+(?:the\s+)?page|kholo)\b',
      caseSensitive: false,
    ).hasMatch(lower);
    if (!wantsNav) return null;
    return _resolveNavigationDestination(
      query,
      snapshot: snapshot,
      isCurrent: isCurrent,
      isHinglish: isHinglish,
    );
  }

  SaraToolRouteResult? _resolveNavigationDestination(
    String query, {
    required SaraFinanceSnapshot snapshot,
    required bool Function() isCurrent,
    required bool isHinglish,
  }) {
    final lower = query.toLowerCase();

    if (RegExp(r'\b(?:dashboard|home)\b', caseSensitive: false).hasMatch(lower)) {
      return _navSuccess(
        SaraAppDestination.dashboard,
        isHinglish ? 'Dashboard khol rahi hoon.' : 'Opening your Dashboard.',
      );
    }
    if (RegExp(
      r'\b(?:bills?\s+radar|upcoming\s+bills?|12[- ]?month\s+bills?|obligations?\s+(?:radar|calendar))\b',
      caseSensitive: false,
    ).hasMatch(lower)) {
      return _navSuccess(
        SaraAppDestination.dashboard,
        isHinglish
            ? '12-Month Bills Radar khol rahi hoon.'
            : 'Opening 12-Month Bills Radar.',
        args: const {'homeDestination': 'plan', 'planSubRoute': 'billsRadar'},
      );
    }
    final simulateTool = _matchSimulateLabTool(lower);
    if (simulateTool != null ||
        RegExp(r'\b(?:simulate\s+lab|simulators?)\b', caseSensitive: false)
            .hasMatch(lower)) {
      return _navSuccess(
        SaraAppDestination.dashboard,
        isHinglish
            ? 'Plan & Simulate Lab khol rahi hoon.'
            : 'Opening Plan & Simulate Lab.',
        args: {
          'homeDestination': 'plan',
          'planSubRoute': 'simulateLab',
          if (simulateTool != null) 'simulator': simulateTool,
        },
      );
    }
    if (RegExp(r'\b(?:plan|payday\s+split|rhythm)\b', caseSensitive: false)
        .hasMatch(lower)) {
      return _navSuccess(
        SaraAppDestination.dashboard,
        isHinglish ? 'Plan tab khol rahi hoon.' : 'Opening Plan.',
        args: const {'homeDestination': 'plan'},
      );
    }
    if (RegExp(r'\b(?:settings|preferences)\b', caseSensitive: false)
        .hasMatch(lower)) {
      return _navSuccess(
        SaraAppDestination.settings,
        isHinglish ? 'Settings khol rahi hoon.' : 'Opening Settings.',
      );
    }
    if (RegExp(r'\b(?:billing|credits|ai\s+usage|knowledge\s+status|sync\s+status|on[- ]?device\s+status)\b',
            caseSensitive: false)
        .hasMatch(lower)) {
      return _navSuccess(
        SaraAppDestination.billing,
        isHinglish
            ? 'On-Device AI aur Knowledge Status screen khol rahi hoon.'
            : 'Opening On-Device AI & Knowledge Status.',
      );
    }

    if (RegExp(r'\b(?:activity|transactions?)\b', caseSensitive: false)
            .hasMatch(lower) &&
        RegExp(r'\bgoals?\b', caseSensitive: false).hasMatch(lower)) {
      final goalMatch = SaraSlotParsers.resolveGoalFromSnapshot(snapshot, query);
      if (goalMatch is UniqueMatch<SavingsGoal>) {
        return _navSuccess(
          SaraAppDestination.goalActivity,
          'Opening activity for ${_escapeMarkdown(goalMatch.record.title ?? 'your goal')}.',
          args: {'goalUuid': goalMatch.record.uuid},
        );
      }
      return _navSuccess(
        SaraAppDestination.goals,
        isHinglish ? 'Goals screen khol rahi hoon.' : 'Opening Goals.',
      );
    }

    final goalMatch = SaraSlotParsers.resolveGoalFromSnapshot(snapshot, query);
    if (goalMatch is UniqueMatch<SavingsGoal> &&
        RegExp(r'\b(?:details?|goal)\b', caseSensitive: false).hasMatch(lower)) {
      return _navSuccess(
        SaraAppDestination.goalDetails,
        'Opening details for ${_escapeMarkdown(goalMatch.record.title ?? 'your goal')}.',
        args: {'goalUuid': goalMatch.record.uuid},
      );
    }

    final accountMatch =
        SaraSlotParsers.resolveAccountFromSnapshot(snapshot, query);
    if (accountMatch is UniqueMatch<Account> &&
        RegExp(r'\b(?:details?|account)\b', caseSensitive: false)
            .hasMatch(lower)) {
      return _navSuccess(
        SaraAppDestination.accountDetails,
        'Opening details for ${_escapeMarkdown(accountMatch.record.name)}.',
        args: {'accountUuid': accountMatch.record.uuid},
      );
    }

    if (RegExp(r'\bgoals?\b', caseSensitive: false).hasMatch(lower)) {
      return _navSuccess(
        SaraAppDestination.goals,
        isHinglish ? 'Goals page khol rahi hoon.' : 'Opening Goals.',
      );
    }
    if (RegExp(r'\baccounts?\b', caseSensitive: false).hasMatch(lower)) {
      return _navSuccess(
        SaraAppDestination.accounts,
        isHinglish ? 'Accounts page khol rahi hoon.' : 'Opening Accounts.',
      );
    }
    return null;
  }

  static String? _matchSimulateLabTool(String lower) {
    if (RegExp(r'\baffordability\s+shield\b', caseSensitive: false)
        .hasMatch(lower)) {
      return 'affordability';
    }
    if (RegExp(r'\bfire\s+(?:calculator|simulator|roadmap)\b',
            caseSensitive: false)
        .hasMatch(lower)) {
      return 'fire';
    }
    if (RegExp(r'\bsip\s+step[- ]?up\s+(?:calculator|simulator)\b',
            caseSensitive: false)
        .hasMatch(lower)) {
      return 'sipStepUp';
    }
    if (RegExp(r'\bemi\s+prepayment\s+(?:calculator|simulator)\b',
            caseSensitive: false)
        .hasMatch(lower)) {
      return 'emiPrepayment';
    }
    if (RegExp(r'\bemergency\s+(?:runway|calculator|simulator)\b',
            caseSensitive: false)
        .hasMatch(lower)) {
      return 'emergencyRunway';
    }
    if (RegExp(r'\btax\s+regime\s+(?:calculator|simulator)\b',
            caseSensitive: false)
        .hasMatch(lower)) {
      return 'taxRegime';
    }
    return null;
  }

  SaraToolRouteResult _navSuccess(
    SaraAppDestination destination,
    String message, {
    Map<String, dynamic>? args,
  }) =>
      SaraToolRouteResult(
        handled: true,
        replyMessage: message,
        navigationDestination: destination,
        navigationArgs: args,
      );

  // ─── Read Tools (8 read tools) ────────────────────────────────────────────

  SaraToolRouteResult? _tryReadTool(
    String query, {
    required SaraFinanceSnapshot snapshot,
    required bool Function() isCurrent,
    required bool isHinglish,
    required String currencyCode,
  }) {
    final lower = query.toLowerCase();
    // Avoid hijacking write/create requests as reads.
    if (RegExp(
      r'\b(?:create|add|make|set\s+up|new|record|log|deposit|withdraw|'
      r'edit|update|rename|archive|restore|delete|remove|change|turn\s+off|turn\s+on|enable|disable|banao|jodo)\b',
      caseSensitive: false,
    ).hasMatch(lower)) {
      return null;
    }

    final reader = SaraReadTools.forSnapshot(
      snapshot,
      isCurrent: (_) => isCurrent(),
    );

    // 1. Preferences read (get_goal_preferences)
    if (RegExp(
      r'\b(?:what\s+is|what\x27s|show|check|tell\s+me)\b.{0,25}\b(?:display\s+currency|currency\s+setting|notification\s+settings?|smart\s+suggestions|preferences|settings)\b',
      caseSensitive: false,
    ).hasMatch(lower)) {
      return _executeGetGoalPreferences(
        reader: reader,
        isCurrent: isCurrent,
        isHinglish: isHinglish,
        fallbackCurrencyCode: currencyCode,
      );
    }

    // 2. Highest balance / total balance across active accounts (list_accounts summary)
    if (RegExp(
      r'\b(?:highest|largest|biggest|total|combined)\b.{0,30}\b(?:account|accounts|balance|balances)\b|'
      r'\b(?:which\s+(?:of\s+my\s+)?(?:active\s+)?accounts?)\b.{0,35}\b(?:highest|largest|most)\b',
      caseSensitive: false,
    ).hasMatch(lower)) {
      final hasUnsupportedQualifier = RegExp(
        r'\b(?:archived|above|below|under|over|last\s+year|yesterday|transfer|'
        r'exclude|pretend|three\s+decimal)\b',
        caseSensitive: false,
      ).hasMatch(lower);
      final currencyOverride = RegExp(r'\bin\s+([a-z]{3})\b', caseSensitive: false)
          .firstMatch(lower)
          ?.group(1)
          ?.toUpperCase();
      final configuredCurrency = _validatedCurrency(snapshot);
      if (!hasUnsupportedQualifier &&
          configuredCurrency != null &&
          (currencyOverride == null || currencyOverride == configuredCurrency)) {
        final highest = _executeHighestAccountBalance(
          reader: reader,
          query: query,
          isCurrent: isCurrent,
          isHinglish: isHinglish,
          currencyCode: configuredCurrency,
        );
        if (highest != null) return highest;
      }
      return null;
    }

    // 3. Goal schedule (get_goal_schedule)
    if (RegExp(r'\b(?:schedule|upcoming\s+cycles?|next\s+due|occurrences?)\b',
            caseSensitive: false)
        .hasMatch(lower)) {
      final goalMatch = SaraSlotParsers.resolveGoalFromSnapshot(snapshot, query);
      if (goalMatch is UniqueMatch<SavingsGoal>) {
        return _executeGetGoalSchedule(
          reader: reader,
          goal: goalMatch.record,
          isCurrent: isCurrent,
          currencyCode: currencyCode,
        );
      }
    }

    // 4. Activity / transaction history for a specific account or goal
    if (RegExp(r'\b(?:activity|history|transactions?|deposits?|withdrawals?)\b',
            caseSensitive: false)
        .hasMatch(lower)) {
      final account = _resolveFullSnapshotAccount(snapshot, query);
      if (account != null) {
        final isFilteredOrCompound = RegExp(
          r'\b(?:last\s+\d+|yesterday|today|last\s+(?:week|month|year)|'
          r'credits?|debits?|next\s+page|ignore\s+previous)\b',
          caseSensitive: false,
        ).hasMatch(lower);
        if (!isFilteredOrCompound) {
          return _formatAccountActivity(
            reader: reader,
            account: account,
            query: query,
            snapshot: snapshot,
            isCurrent: isCurrent,
            isHinglish: isHinglish,
          );
        }
        return null;
      }
      final goalMatch =
          SaraSlotParsers.resolveGoalFromSnapshot(snapshot, query, includeArchived: true);
      if (goalMatch is UniqueMatch<SavingsGoal>) {
        return _formatGoalActivity(
          reader: reader,
          goal: goalMatch.record,
          isCurrent: isCurrent,
          currencyCode: currencyCode,
          isHinglish: isHinglish,
        );
      }
    }

    // 5. Single account details (get_account) — supports account-first & possessive phrasing
    final hasHistoricalOrCompoundBalance = RegExp(
      r'\b(?:yesterday|last\s+(?:week|month|year)|ago|pretend|hypothetical)\b',
      caseSensitive: false,
    ).hasMatch(lower) ||
        lower.contains(' then ');
    if (!hasHistoricalOrCompoundBalance &&
        RegExp(r'\b(?:balance|details?|check|show|what\s+is|what\x27s|what’s)\b',
                caseSensitive: false)
            .hasMatch(lower)) {
      final uniqueAcct = _resolveFullSnapshotAccount(snapshot, query);
      if (uniqueAcct != null) {
        final balanceReply = _executeGetAccount(
          reader: reader,
          account: uniqueAcct,
          snapshot: snapshot,
          isCurrent: isCurrent,
          isHinglish: isHinglish,
        );
        if (balanceReply != null) return balanceReply;
      }

      // 6. Single goal details (get_goal)
      final goalMatch = SaraSlotParsers.resolveGoalFromSnapshot(snapshot, query);
      if (goalMatch is UniqueMatch<SavingsGoal>) {
        final goalReply = _executeGetGoal(
          reader: reader,
          goal: goalMatch.record,
          isCurrent: isCurrent,
          currencyCode: currencyCode,
        );
        if (goalReply != null) return goalReply;
      }
    }

    // 7. List accounts (list_accounts)
    if (RegExp(
      r'^(?:please\s+)?(?:show|list|view|get|mere)\b.{0,20}\baccounts?\b|'
      r'\bhow\s+many\s+(?:archived\s+|active\s+)?accounts?\b',
      caseSensitive: false,
    ).hasMatch(lower)) {
      final scope = lower.contains('archived')
          ? 'archived'
          : (lower.contains('all') ? 'all' : 'active');
      final hasFilter = RegExp(
        r'\b(?:above|below|under|over|last\s+year|yesterday|more)\b',
        caseSensitive: false,
      ).hasMatch(lower);
      if (!hasFilter) {
        return _executeListAccounts(
          reader: reader,
          snapshot: snapshot,
          scope: scope,
          isCurrent: isCurrent,
          includeCount: lower.contains('how many'),
        );
      }
    }

    // 8. List goals (list_goals)
    if (RegExp(
      r'^(?:please\s+)?(?:show|list|view|get|mere)\b.{0,20}\bgoals?\b|'
      r'\bhow\s+many\s+(?:archived\s+|completed\s+|active\s+)?goals?\b',
      caseSensitive: false,
    ).hasMatch(lower)) {
      final scope = lower.contains('archived')
          ? 'archived'
          : (lower.contains('completed')
              ? 'completed'
              : (lower.contains('all') ? 'all' : 'active'));
      return _executeListGoals(
        reader: reader,
        scope: scope,
        isCurrent: isCurrent,
        currencyCode: currencyCode,
        includeCount: lower.contains('how many'),
      );
    }

    return null;
  }

  SaraToolRouteResult? _executeGetGoalPreferences({
    required SaraReadTools reader,
    required bool Function() isCurrent,
    required bool isHinglish,
    required String fallbackCurrencyCode,
  }) {
    final res = reader.dispatch(SaraToolRequest(
      requestId: 'local_prefs_read',
      tool: SaraToolName.getGoalPreferences,
      arguments: const {'category': 'all'},
    ));
    if (res.outcome == SaraToolOutcome.stale || !isCurrent()) {
      return _staleResult();
    }
    if (res.outcome != SaraToolOutcome.success || res.data == null) {
      return null;
    }
    final prefs = res.data!['preferences'] as Map;
    final currency =
        (prefs['currency'] as Map?)?['value'] ?? fallbackCurrencyCode;
    final smart = prefs['smartSuggestions'] == true ? 'Enabled' : 'Disabled';
    final notifMap = prefs['notifications'] as Map?;
    final notif = notifMap?['enabled'] == true ? 'Enabled' : 'Disabled';
    return SaraToolRouteResult(
      handled: true,
      replyMessage: isHinglish
          ? 'Aapki current settings:\n- Display currency: $currency\n- Notifications: $notif\n- Smart suggestions: $smart'
          : 'Your current GoalX preferences:\n- Display currency: $currency\n- Notifications: $notif\n- Smart suggestions: $smart',
    );
  }

  SaraToolRouteResult? _executeHighestAccountBalance({
    required SaraReadTools reader,
    required String query,
    required bool Function() isCurrent,
    required bool isHinglish,
    required String currencyCode,
  }) {
    final res = reader.dispatch(SaraToolRequest(
      requestId: 'local_accounts_summary',
      tool: SaraToolName.listAccounts,
      arguments: const {'scope': 'active', 'pageSize': 5},
    ));
    if (res.outcome == SaraToolOutcome.stale || !isCurrent()) {
      return _staleResult();
    }
    final summary = res.data?['balanceSummary'];
    if (res.outcome != SaraToolOutcome.success ||
        summary is! Map ||
        summary['coversFullFilter'] != true) {
      return null;
    }
    final count = summary['highestBalanceCount'];
    final leaders = summary['highestBalanceAccounts'];
    if (count is! int || leaders is! List || count < leaders.length) {
      return null;
    }
    if (count == 0) {
      return SaraToolRouteResult(
        handled: true,
        replyMessage: isHinglish
            ? 'Abhi koi active account record nahi hai.'
            : 'You have no active accounts recorded.',
      );
    }
    if (leaders.isEmpty) return null;
    final lines = <String>[];
    for (final row in leaders) {
      if (row is! Map ||
          row['name'] is! String ||
          row['nameTruncated'] != false ||
          row['archived'] != false ||
          row['balance'] != summary['highestBalance']) {
        return null;
      }
      final name = (row['name'] as String).trim();
      if (name.isEmpty || _hasControlChars(name)) return null;
      final label = _escapeMarkdown(name);
      lines.add('- $label — $currencyCode ${row['balance']}');
    }

    final total = summary['totalBalance'] as String;
    final wantsShare = RegExp(
      r'\b(?:percentage|percent|share)\b',
      caseSensitive: false,
    ).hasMatch(query);
    var shareNote = '';
    if (wantsShare) {
      final percent = _percentage(summary['highestBalance'] as String, total);
      shareNote = percent == null
          ? '\n\nThe total recorded active-account balance is zero, so a '
              'percentage of that total is undefined.'
          : '\n\n${count == 1 ? 'This account represents' : 'Each tied account represents'} '
              '$percent% of the total recorded active-account balance '
              '($currencyCode $total).';
    } else {
      shareNote = isHinglish
          ? '\n\nKul active balance: $currencyCode $total'
          : '\n\nTotal active balance: $currencyCode $total';
    }

    if (!isCurrent()) return _staleResult();
    final header = isHinglish
        ? (count == 1
            ? 'Sabse zyada recorded balance:'
            : '$count active accounts ka sabse zyada balance barabar hai:')
        : (count == 1
            ? 'Highest recorded active-account balance:'
            : '$count active accounts tie for the highest recorded balance:');
    final truncatedNote = count > leaders.length
        ? '\nShowing ${leaders.length} of $count tied accounts.'
        : '';
    return SaraToolRouteResult(
      handled: true,
      replyMessage: '$header\n${lines.join('\n')}$truncatedNote$shareNote',
    );
  }

  SaraToolRouteResult? _executeGetGoalSchedule({
    required SaraReadTools reader,
    required SavingsGoal goal,
    required bool Function() isCurrent,
    required String currencyCode,
  }) {
    final goalList = reader.dispatch(SaraToolRequest(
      requestId: 'local_goal_sched_lookup',
      tool: SaraToolName.listGoals,
      arguments: {
        'scope': 'all',
        'query': goal.title ?? '',
        'pageSize': 5,
      },
    ));
    if (goalList.outcome == SaraToolOutcome.stale || !isCurrent()) {
      return _staleResult();
    }
    final items = goalList.data?['items'] as List?;
    final matched =
        items?.cast<Map>().where((m) => m['title'] == goal.title).toList();
    if (matched == null || matched.length != 1) return null;
    final sched = reader.dispatch(SaraToolRequest(
      requestId: 'local_goal_sched_read',
      tool: SaraToolName.getGoalSchedule,
      arguments: {'goalRef': matched.single['goalRef'], 'projectionCount': 6},
    ));
    if (sched.outcome == SaraToolOutcome.stale || !isCurrent()) {
      return _staleResult();
    }
    if (sched.outcome != SaraToolOutcome.success || sched.data == null) {
      return null;
    }
    final safeTitle = _escapeMarkdown(goal.title ?? 'This goal');
    final cycles = (sched.data!['upcoming'] as List?) ??
        (sched.data!['projectedCycles'] as List?) ??
        const [];
    if (cycles.isEmpty) {
      return SaraToolRouteResult(
        handled: true,
        replyMessage: '$safeTitle has no upcoming scheduled cycles.',
      );
    }
    final rows = cycles
        .take(5)
        .map((c) =>
            '- ${c['dueDate']} — $currencyCode ${c['targetAmount'] ?? c['plannedAmount']}')
        .join('\n');
    return SaraToolRouteResult(
      handled: true,
      replyMessage: 'Upcoming schedule for **$safeTitle**:\n$rows',
    );
  }

  SaraToolRouteResult? _executeGetAccount({
    required SaraReadTools reader,
    required Account account,
    required SaraFinanceSnapshot snapshot,
    required bool Function() isCurrent,
    required bool isHinglish,
  }) {
    final currencyCode = _validatedCurrency(snapshot);
    if (currencyCode == null) return null;
    final lookup = reader.dispatch(SaraToolRequest(
      requestId: 'local_get_acct_list',
      tool: SaraToolName.listAccounts,
      arguments: {'scope': 'all', 'query': account.name, 'pageSize': 50},
    ));
    if (lookup.outcome == SaraToolOutcome.stale || !isCurrent()) {
      return _staleResult();
    }
    final items = (lookup.data?['items'] as List?)
        ?.cast<Map>()
        .where((e) => e['name'] == account.name && e['nameTruncated'] == false)
        .toList();
    if (items == null || items.length != 1) return null;
    final ref = items.single['accountRef'];
    if (ref is! String ||
        reader.resolveReference(ref, kind: 'account')?.uuid != account.uuid) {
      return null;
    }
    final detail = reader.dispatch(SaraToolRequest(
      requestId: 'local_get_acct',
      tool: SaraToolName.getAccount,
      arguments: {'accountRef': ref},
    ));
    if (detail.outcome == SaraToolOutcome.stale || !isCurrent()) {
      return _staleResult();
    }
    final acct = detail.data?['account'] as Map?;
    if (acct == null || acct['archived'] == true || acct['nameTruncated'] != false) {
      return null;
    }
    final name = (acct['name'] as String?)?.trim() ?? '';
    final balanceStr = acct['balance'] as String?;
    final balanceVal = balanceStr == null ? null : double.tryParse(balanceStr);
    if (name.isEmpty ||
        _hasControlChars(name) ||
        balanceVal == null ||
        !balanceVal.isFinite) {
      return null;
    }
    if (!isCurrent()) return _staleResult();
    final safeName = _escapeMarkdown(name);
    return SaraToolRouteResult(
      handled: true,
      replyMessage: isHinglish
          ? '**$safeName** (${acct['type']}): recorded balance **$currencyCode $balanceStr**.'
          : '**$safeName** (${acct['type']}): recorded balance **$currencyCode $balanceStr**.',
    );
  }

  SaraToolRouteResult? _executeGetGoal({
    required SaraReadTools reader,
    required SavingsGoal goal,
    required bool Function() isCurrent,
    required String currencyCode,
  }) {
    final lookup = reader.dispatch(SaraToolRequest(
      requestId: 'local_get_goal_list',
      tool: SaraToolName.listGoals,
      arguments: {
        'scope': 'active',
        'query': goal.title ?? '',
        'pageSize': 5,
      },
    ));
    if (lookup.outcome == SaraToolOutcome.stale || !isCurrent()) {
      return _staleResult();
    }
    final items = (lookup.data?['items'] as List?)
        ?.cast<Map>()
        .where((e) => e['title'] == goal.title)
        .toList();
    if (items == null || items.length != 1) return null;
    final detail = reader.dispatch(SaraToolRequest(
      requestId: 'local_get_goal',
      tool: SaraToolName.getGoal,
      arguments: {'goalRef': items.single['goalRef']},
    ));
    if (detail.outcome == SaraToolOutcome.stale || !isCurrent()) {
      return _staleResult();
    }
    final g = detail.data?['goal'] as Map?;
    if (g == null) return null;
    final safeTitle = _escapeMarkdown((g['title'] ?? 'Goal').toString());
    return SaraToolRouteResult(
      handled: true,
      replyMessage:
          '**$safeTitle** (${g['mode']}): saved $currencyCode ${g['recordedNet']} / target $currencyCode ${g['targetAmount']}.',
    );
  }

  SaraToolRouteResult? _executeListAccounts({
    required SaraReadTools reader,
    required SaraFinanceSnapshot snapshot,
    required String scope,
    required bool Function() isCurrent,
    bool includeCount = false,
  }) {
    final currencyCode = _validatedCurrency(snapshot);
    if (currencyCode == null) return null;
    final res = reader.dispatch(SaraToolRequest(
      requestId: 'local_list_accounts',
      tool: SaraToolName.listAccounts,
      arguments: {'scope': scope, 'pageSize': 20},
    ));
    if (res.outcome == SaraToolOutcome.stale || !isCurrent()) {
      return _staleResult();
    }
    if (res.outcome != SaraToolOutcome.success || res.data == null) return null;
    final items = res.data!['items'] as List? ?? const [];
    if (items.isEmpty) {
      return SaraToolRouteResult(
        handled: true,
        replyMessage: scope == 'active'
            ? 'You have no active accounts recorded.'
            : 'No $scope accounts found in GoalX.',
      );
    }
    final lines = <String>[];
    for (final a in items) {
      if (a is! Map ||
          a['name'] is! String ||
          a['nameTruncated'] != false ||
          (scope == 'active' && a['archived'] != false) ||
          a['balance'] is! String) {
        return null;
      }
      final name = (a['name'] as String).trim();
      final balance = double.tryParse(a['balance'] as String);
      if (name.isEmpty ||
          _hasControlChars(name) ||
          balance == null ||
          !balance.isFinite) {
        return null;
      }
      lines.add(
          '- **${_escapeMarkdown(name)}** (${a['type']}) — $currencyCode ${a['balance']}');
    }
    if (!isCurrent()) return _staleResult();
    final total = (res.data!['total'] as int?) ?? items.length;
    final more = res.data!['nextCursor'] != null
        ? '\n\nShowing ${items.length} of $total $scope accounts.'
        : '';
    final header = includeCount
        ? 'You have $total $scope account${total == 1 ? '' : 's'}:'
        : 'Your $scope accounts:';
    return SaraToolRouteResult(
      handled: true,
      replyMessage: '$header\n${lines.join('\n')}$more',
    );
  }

  SaraToolRouteResult? _executeListGoals({
    required SaraReadTools reader,
    required String scope,
    required bool Function() isCurrent,
    required String currencyCode,
    bool includeCount = false,
  }) {
    final res = reader.dispatch(SaraToolRequest(
      requestId: 'local_list_goals',
      tool: SaraToolName.listGoals,
      arguments: {'scope': scope, 'pageSize': 20},
    ));
    if (res.outcome == SaraToolOutcome.stale || !isCurrent()) {
      return _staleResult();
    }
    if (res.outcome != SaraToolOutcome.success || res.data == null) return null;
    final items = res.data!['items'] as List? ?? const [];
    if (items.isEmpty) {
      return SaraToolRouteResult(
        handled: true,
        replyMessage: 'No $scope goals found in GoalX.',
      );
    }
    final total = (res.data!['total'] as int?) ?? items.length;
    final lines = items
        .map((g) =>
            '- **${_escapeMarkdown((g['title'] ?? 'Goal').toString())}** — $currencyCode ${g['recordedNet']} / $currencyCode ${g['targetAmount']}')
        .join('\n');
    final header = includeCount
        ? 'You have $total $scope goal${total == 1 ? '' : 's'}:'
        : 'Your $scope goals:';
    return SaraToolRouteResult(
      handled: true,
      replyMessage: '$header\n$lines',
    );
  }

  SaraToolRouteResult? _formatAccountActivity({
    required SaraReadTools reader,
    required Account account,
    required String query,
    required SaraFinanceSnapshot snapshot,
    required bool Function() isCurrent,
    required bool isHinglish,
  }) {
    final currencyCode = _validatedCurrency(snapshot);
    if (currencyCode == null) return null;
    final lookup = reader.dispatch(SaraToolRequest(
      requestId: 'local_acct_hist_lookup',
      tool: SaraToolName.listAccounts,
      arguments: {'scope': 'all', 'query': account.name, 'pageSize': 50},
    ));
    if (lookup.outcome == SaraToolOutcome.stale || !isCurrent()) {
      return _staleResult();
    }
    final items = (lookup.data?['items'] as List?)
        ?.cast<Map>()
        .where((e) => e['name'] == account.name && e['nameTruncated'] == false)
        .toList();
    if (items == null || items.length != 1) return null;
    final reference = items.single['accountRef'];
    if (reference is! String ||
        reader.resolveReference(reference, kind: 'account')?.uuid !=
            account.uuid) {
      return null;
    }

    final activity = reader.dispatch(SaraToolRequest(
      requestId: 'local_acct_hist_rows',
      tool: SaraToolName.listAccountActivity,
      arguments: {'accountRef': reference, 'pageSize': 20, 'type': 'all'},
    ));
    if (activity.outcome == SaraToolOutcome.stale || !isCurrent()) {
      return _staleResult();
    }
    final data = activity.data;
    if (activity.outcome != SaraToolOutcome.success ||
        data == null ||
        data['basis'] != 'recordedTransactions') {
      return null;
    }
    final rows = data['items'];
    if (rows is! List) return null;

    final safeName = _escapeMarkdown(account.name.trim());
    final mentionsOpeningBalance = RegExp(
      r'\b(?:distinguish|separate|opening\s+balance|balance\s+correction)\b',
      caseSensitive: false,
    ).hasMatch(query);
    final balanceNote = mentionsOpeningBalance
        ? 'Opening balances and balance corrections are separate from recorded transactions.'
        : '';

    if (rows.isEmpty) {
      final msg = isHinglish
          ? '**$safeName** mein abhi koi transaction record nahi hai.'
          : '$safeName has no recorded transactions.';
      return SaraToolRouteResult(
        handled: true,
        replyMessage: balanceNote.isEmpty ? msg : '$msg $balanceNote',
      );
    }

    final lines = <String>[];
    for (final r in rows) {
      if (r is! Map ||
          !const ['credit', 'debit'].contains(r['type']) ||
          r['amount'] is! String ||
          r['date'] is! String) {
        return null;
      }
      final amount = double.tryParse(r['amount'] as String);
      if (amount == null || !amount.isFinite || amount <= 0) return null;
      lines.add(
          '- ${r['date']} — ${r['type'] == 'credit' ? 'Credit' : 'Debit'} '
          '$currencyCode ${r['amount']}'
          '${r['futureRecorded'] == true ? ' (future recorded)' : ''}');
    }
    if (!isCurrent()) return _staleResult();
    final more = data['nextCursor'] != null
        ? '\n\nShowing the latest ${rows.length} entries.'
        : '';
    final noteSuffix = balanceNote.isEmpty ? '' : '\n\n$balanceNote';
    return SaraToolRouteResult(
      handled: true,
      replyMessage:
          'Recorded transactions for **$safeName**:\n${lines.join('\n')}$more$noteSuffix',
    );
  }

  SaraToolRouteResult? _formatGoalActivity({
    required SaraReadTools reader,
    required SavingsGoal goal,
    required bool Function() isCurrent,
    required String currencyCode,
    required bool isHinglish,
  }) {
    final lookup = reader.dispatch(SaraToolRequest(
      requestId: 'local_goal_hist_lookup',
      tool: SaraToolName.listGoals,
      arguments: {'scope': 'all', 'query': goal.title ?? '', 'pageSize': 20},
    ));
    if (lookup.outcome == SaraToolOutcome.stale || !isCurrent()) {
      return _staleResult();
    }
    final items = (lookup.data?['items'] as List?)
        ?.cast<Map>()
        .where((e) => e['title'] == goal.title)
        .toList();
    if (items == null || items.length != 1) return null;

    final activity = reader.dispatch(SaraToolRequest(
      requestId: 'local_goal_hist_rows',
      tool: SaraToolName.listGoalActivity,
      arguments: {
        'goalRef': items.single['goalRef'],
        'pageSize': 20,
        'type': 'all',
      },
    ));
    if (activity.outcome == SaraToolOutcome.stale || !isCurrent()) {
      return _staleResult();
    }
    final rows = activity.data?['items'] as List?;
    if (activity.outcome != SaraToolOutcome.success || rows == null) return null;
    final safeTitle = _escapeMarkdown((goal.title ?? 'Goal').trim());
    if (rows.isEmpty) {
      return SaraToolRouteResult(
        handled: true,
        replyMessage: isHinglish
            ? '**$safeTitle** mein abhi koi activity record nahi hai.'
            : 'No recorded activity found for **$safeTitle**.',
      );
    }
    final lines = rows
        .map((r) => '- ${r['date']} · ${r['type']} · $currencyCode ${r['amount']}')
        .join('\n');
    return SaraToolRouteResult(
      handled: true,
      replyMessage: 'Recorded activity for **$safeTitle**:\n$lines',
    );
  }

  // ─── Precision & Security Helpers ─────────────────────────────────────────

  static SaraToolRouteResult _staleResult() => const SaraToolRouteResult(
        handled: true,
        replyMessage: 'Your records changed. Refresh and ask again.',
      );

  static bool _hasControlChars(String value) =>
      RegExp(r'[\x00-\x1f\x7f]').hasMatch(value);

  static String _escapeMarkdown(String label) => label.replaceAllMapped(
      RegExp(r'[\\`*_{}\[\]<>]'), (match) => '\\${match[0]}');

  static String? _validatedCurrency(SaraFinanceSnapshot snapshot) {
    final currency = snapshot.preferences['currency'];
    if (currency is! String || !RegExp(r'^[A-Z]{3}$').hasMatch(currency)) {
      return null;
    }
    return currency;
  }

  /// Resolves a unique non-archived, non-deleted account from the full snapshot
  /// without partial token guessing; duplicate or archived name collisions return null.
  static Account? _resolveFullSnapshotAccount(
    SaraFinanceSnapshot snapshot,
    String query,
  ) {
    final matches = snapshot.accounts.where((account) {
      final name = account.name.trim();
      return account.deletedAt == null &&
          name.isNotEmpty &&
          RegExp(
            r'(^|[^\p{L}\p{N}_])' + RegExp.escape(name) + r'($|[^\p{L}\p{N}_])',
            caseSensitive: false,
            unicode: true,
          ).hasMatch(query);
    }).toList(growable: false);
    if (matches.length != 1 || matches.single.archived) return null;
    final account = matches.single;
    final name = account.name.trim();
    if (name.length > 200 ||
        _hasControlChars(name) ||
        !account.currentBalance.isFinite) {
      return null;
    }
    return account;
  }

  /// Canonical BigInt decimal percentage rounding (half-away-from-zero to 2 decimals).
  static String? _percentage(String amount, String total) {
    (BigInt, int) parts(String value) {
      if (!RegExp(r'^-?\d+(?:\.\d+)?$').hasMatch(value)) {
        throw const FormatException('Expected a canonical decimal');
      }
      final split = value.split('.');
      return (
        BigInt.parse(split.join()),
        split.length == 1 ? 0 : split[1].length,
      );
    }

    final (a, aScale) = parts(amount);
    final (b, bScale) = parts(total);
    if (b == BigInt.zero) return null;
    final numerator = a.abs() * BigInt.from(10).pow(bScale) * BigInt.from(10000);
    final denominator = b.abs() * BigInt.from(10).pow(aScale);
    final units =
        (numerator * BigInt.two + denominator) ~/ (denominator * BigInt.two);
    final digits = units.toString().padLeft(3, '0');
    final sign = units != BigInt.zero && a.isNegative != b.isNegative ? '-' : '';
    return '$sign${digits.substring(0, digits.length - 2)}.${digits.substring(digits.length - 2)}';
  }

  // ─── High-Confidence Neural Intent Dispatch ───────────────────────────────

  SaraToolRouteResult? _dispatchNeuralIntent({
    required String neuralIntent,
    required String query,
    required SaraFinanceSnapshot snapshot,
    required bool Function() isCurrent,
    required bool isHinglish,
    required String currencyCode,
    required String sourceKey,
    required DateTime now,
  }) {
    final reader = SaraReadTools.forSnapshot(
      snapshot,
      isCurrent: (_) => isCurrent(),
    );

    switch (neuralIntent) {
      case 'open_app_destination':
        return _resolveNavigationDestination(
          query,
          snapshot: snapshot,
          isCurrent: isCurrent,
          isHinglish: isHinglish,
        );
      case 'list_goals':
        final lower = query.toLowerCase();
        final scope = lower.contains('archived')
            ? 'archived'
            : (lower.contains('completed')
                ? 'completed'
                : (lower.contains('all') ? 'all' : 'active'));
        return _executeListGoals(
          reader: reader,
          scope: scope,
          isCurrent: isCurrent,
          currencyCode: currencyCode,
        );
      case 'get_goal':
        final goalMatch =
            SaraSlotParsers.resolveGoalFromSnapshot(snapshot, query);
        if (goalMatch is UniqueMatch<SavingsGoal>) {
          return _executeGetGoal(
            reader: reader,
            goal: goalMatch.record,
            isCurrent: isCurrent,
            currencyCode: currencyCode,
          );
        }
        return _executeListGoals(
          reader: reader,
          scope: 'active',
          isCurrent: isCurrent,
          currencyCode: currencyCode,
        );
      case 'get_goal_schedule':
        final goalMatch =
            SaraSlotParsers.resolveGoalFromSnapshot(snapshot, query);
        if (goalMatch is UniqueMatch<SavingsGoal>) {
          return _executeGetGoalSchedule(
            reader: reader,
            goal: goalMatch.record,
            isCurrent: isCurrent,
            currencyCode: currencyCode,
          );
        }
        return _executeListGoals(
          reader: reader,
          scope: 'active',
          isCurrent: isCurrent,
          currencyCode: currencyCode,
        );
      case 'list_goal_activity':
        final goalMatch = SaraSlotParsers.resolveGoalFromSnapshot(
            snapshot, query,
            includeArchived: true);
        if (goalMatch is UniqueMatch<SavingsGoal>) {
          return _formatGoalActivity(
            reader: reader,
            goal: goalMatch.record,
            isCurrent: isCurrent,
            currencyCode: currencyCode,
            isHinglish: isHinglish,
          );
        }
        return _executeListGoals(
          reader: reader,
          scope: 'active',
          isCurrent: isCurrent,
          currencyCode: currencyCode,
        );
      case 'list_accounts':
        final lower = query.toLowerCase();
        if (RegExp(r'\b(?:highest|largest|biggest|most|top|total|combined)\b')
            .hasMatch(lower)) {
          final configured = _validatedCurrency(snapshot);
          if (configured != null) {
            final highest = _executeHighestAccountBalance(
              reader: reader,
              query: query,
              isCurrent: isCurrent,
              isHinglish: isHinglish,
              currencyCode: configured,
            );
            if (highest != null) return highest;
          }
        }
        final scope = lower.contains('archived')
            ? 'archived'
            : (lower.contains('all') ? 'all' : 'active');
        return _executeListAccounts(
          reader: reader,
          snapshot: snapshot,
          scope: scope,
          isCurrent: isCurrent,
        );
      case 'get_account':
        final acct = _resolveFullSnapshotAccount(snapshot, query);
        if (acct != null) {
          return _executeGetAccount(
            reader: reader,
            account: acct,
            snapshot: snapshot,
            isCurrent: isCurrent,
            isHinglish: isHinglish,
          );
        }
        return _executeListAccounts(
          reader: reader,
          snapshot: snapshot,
          scope: 'active',
          isCurrent: isCurrent,
        );
      case 'list_account_activity':
        final acct = _resolveFullSnapshotAccount(snapshot, query);
        if (acct != null) {
          return _formatAccountActivity(
            reader: reader,
            account: acct,
            query: query,
            snapshot: snapshot,
            isCurrent: isCurrent,
            isHinglish: isHinglish,
          );
        }
        return _executeListAccounts(
          reader: reader,
          snapshot: snapshot,
          scope: 'active',
          isCurrent: isCurrent,
        );
      case 'get_goal_preferences':
        return _executeGetGoalPreferences(
          reader: reader,
          isCurrent: isCurrent,
          isHinglish: isHinglish,
          fallbackCurrencyCode: currencyCode,
        );
      case 'create_goal':
        return _startCreateGoal(
          query,
          isHinglish: isHinglish,
          currencyCode: currencyCode,
          sourceKey: sourceKey,
          now: now,
        );
      case 'update_goal':
        return _startUpdateGoal(
          query,
          snapshot: snapshot,
          isCurrent: isCurrent,
          isHinglish: isHinglish,
          sourceKey: sourceKey,
          now: now,
        );
      case 'create_account':
        return _startCreateAccount(
          query,
          isHinglish: isHinglish,
          currencyCode: currencyCode,
          sourceKey: sourceKey,
          now: now,
        );
      case 'update_account':
        return _startUpdateAccount(
          query,
          snapshot: snapshot,
          isCurrent: isCurrent,
          isHinglish: isHinglish,
          sourceKey: sourceKey,
          now: now,
        );
      case 'add_transaction':
        return _startAddTransaction(
          query,
          snapshot: snapshot,
          isHinglish: isHinglish,
          currencyCode: currencyCode,
          sourceKey: sourceKey,
          now: now,
        );
      case 'update_transaction':
        return _startDeleteOrUpdateTransaction(
          query,
          isDelete: false,
          snapshot: snapshot,
          isCurrent: isCurrent,
          isHinglish: isHinglish,
          currencyCode: currencyCode,
          sourceKey: sourceKey,
          now: now,
        );
      case 'delete_transaction':
        return _startDeleteOrUpdateTransaction(
          query,
          isDelete: true,
          snapshot: snapshot,
          isCurrent: isCurrent,
          isHinglish: isHinglish,
          currencyCode: currencyCode,
          sourceKey: sourceKey,
          now: now,
        );
      case 'update_preferences':
        final lower = query.toLowerCase();
        if (lower.contains('currency') ||
            lower.contains('smart suggestion') ||
            lower.contains('milestone') ||
            lower.contains('goal reminder') ||
            lower.contains('notification')) {
          return _buildPreferenceUpdate(
            query,
            isHinglish: isHinglish,
            sourceKey: sourceKey,
            now: now,
          );
        }
        return _askSlot(
          actionType: ChatbotActionType.updatePreferences,
          slots: {'rawIntentQuery': query},
          sourceKey: sourceKey,
          now: now,
          question: const ClarificationQuestion(
            prompt: 'Which GoalX preference would you like to update?',
            field: 'preferenceGroup',
            inputType: ClarificationInputType.choice,
            options: [
              ClarificationOption(
                id: 'currency',
                label: 'Display currency',
                value: 'change display currency',
              ),
              ClarificationOption(
                id: 'notifications',
                label: 'Notifications',
                value: 'enable notifications',
              ),
              ClarificationOption(
                id: 'smartSuggestions',
                label: 'Smart suggestions',
                value: 'enable smart suggestions',
              ),
            ],
          ),
        );
      default:
        return null;
    }
  }

  // ─── Write Action Starters (8 write actions) ──────────────────────────────

  SaraToolRouteResult? _tryStartWriteAction(
    String query, {
    required SaraFinanceSnapshot snapshot,
    required bool Function() isCurrent,
    required bool isHinglish,
    required String currencyCode,
    required String sourceKey,
    required DateTime now,
  }) {
    final lower = query.toLowerCase();

    // 1. Update Preferences (currency / smart suggestions / notifications)
    if (RegExp(
      r'\b(?:change|set|switch|update)\b.{0,25}\b(?:display\s+)?currency\b|'
      r'\b(?:turn\s+(?:on|off)|enable|disable)\b.{0,25}\b(?:smart\s+suggestions?|notifications?|goal\s+reminders?|milestones?)\b',
      caseSensitive: false,
    ).hasMatch(lower)) {
      return _buildPreferenceUpdate(
        query,
        isHinglish: isHinglish,
        sourceKey: sourceKey,
        now: now,
      );
    }

    // 2. Delete / Remove Transaction
    if (RegExp(
      r'\b(?:delete|remove)\b.{0,30}\b(?:transaction|activity|deposit|withdrawal|entry)\b',
      caseSensitive: false,
    ).hasMatch(lower)) {
      return _startDeleteOrUpdateTransaction(
        query,
        isDelete: true,
        snapshot: snapshot,
        isCurrent: isCurrent,
        isHinglish: isHinglish,
        currencyCode: currencyCode,
        sourceKey: sourceKey,
        now: now,
      );
    }

    // 3. Update / Correct Transaction
    if (RegExp(
      r'\b(?:edit|update|correct|fix|change)\b.{0,30}\b(?:transaction|activity|deposit|withdrawal|saving)\b|'
      r'\bthat\s+saving\s+was\b',
      caseSensitive: false,
    ).hasMatch(lower)) {
      return _startDeleteOrUpdateTransaction(
        query,
        isDelete: false,
        snapshot: snapshot,
        isCurrent: isCurrent,
        isHinglish: isHinglish,
        currencyCode: currencyCode,
        sourceKey: sourceKey,
        now: now,
      );
    }

    // 4. Add Transaction (deposit / withdrawal)
    if (RegExp(
      r'\b(?:add|record|log)\b.{0,25}\b(?:transaction|deposit|withdrawal|saving|credit|debit)\b|'
      r'\b(?:deposit|withdraw)\b.{0,25}\b(?:into|from|to|in)\b',
      caseSensitive: false,
    ).hasMatch(lower)) {
      return _startAddTransaction(
        query,
        snapshot: snapshot,
        isHinglish: isHinglish,
        currencyCode: currencyCode,
        sourceKey: sourceKey,
        now: now,
      );
    }

    // 5. Update Account (rename / archive / restore / remove)
    if (RegExp(
      r'\b(?:rename|archive|restore|delete|remove|edit|update)\b.{0,80}?\baccount\b',
      caseSensitive: false,
    ).hasMatch(lower)) {
      return _startUpdateAccount(
        query,
        snapshot: snapshot,
        isCurrent: isCurrent,
        isHinglish: isHinglish,
        sourceKey: sourceKey,
        now: now,
      );
    }

    // 6. Create Account
    if (RegExp(
      r'\b(?:create|add|open|make|set\s+up)\b.{0,40}\baccount\b',
      caseSensitive: false,
    ).hasMatch(lower)) {
      return _startCreateAccount(
        query,
        isHinglish: isHinglish,
        currencyCode: currencyCode,
        sourceKey: sourceKey,
        now: now,
      );
    }

    // 7. Update Goal (archive / restore / remove / edit)
    if (RegExp(
      r'\b(?:archive|restore|delete|remove|edit|update|rename)\b.{0,80}?\bgoal\b',
      caseSensitive: false,
    ).hasMatch(lower)) {
      return _startUpdateGoal(
        query,
        snapshot: snapshot,
        isCurrent: isCurrent,
        isHinglish: isHinglish,
        sourceKey: sourceKey,
        now: now,
      );
    }

    // 8. Create Goal (one-time or recurring + optional step-up)
    if (RegExp(
      r'\b(?:create|add|make|start|set\s+up)\b.{0,30}\b(?:savings?\s+|recurring\s+|sip\s+|emi\s+)?goal\b|'
      r'\bset\s+up\s+(?:a\s+)?(?:monthly|weekly|yearly|daily)\s+(?:saving|sip|emi)\b',
      caseSensitive: false,
    ).hasMatch(lower)) {
      return _startCreateGoal(
        query,
        isHinglish: isHinglish,
        currencyCode: currencyCode,
        sourceKey: sourceKey,
        now: now,
      );
    }

    return null;
  }

  // ─── Preference Updates ───────────────────────────────────────────────────

  SaraToolRouteResult? _buildPreferenceUpdate(
    String query, {
    required bool isHinglish,
    String sourceKey = 'local_turn',
    DateTime? now,
  }) {
    final lower = query.toLowerCase();

    if (lower.contains('currency')) {
      for (final currency in StorageManager.supportedCurrencies) {
        if (RegExp(r'\b' + RegExp.escape(currency.name.toLowerCase()) + r'\b')
                .hasMatch(lower) ||
            (currency.name == 'INR' && lower.contains('rupee')) ||
            (currency.name == 'USD' && lower.contains('dollar'))) {
          final action = ChatbotAction(
            type: ChatbotActionType.updatePreferences,
            title: 'Change display currency to ${currency.name}',
            payload: {
              'patch': {'currency': currency.name},
            },
          );
          return SaraToolRouteResult(
            handled: true,
            replyMessage: isHinglish
                ? 'Display currency ko **${currency.name}** (${currency.symbol}) mein badalne ka proposal tayyar hai. Save karne ke liye Review & Apply check karein.'
                : 'Prepared a settings update to change display currency to **${currency.name}** (${currency.symbol}). Use Review & Apply to save.',
            actions: [action],
          );
        }
      }
      return _askSlot(
        actionType: ChatbotActionType.updatePreferences,
        slots: {'rawIntentQuery': query},
        sourceKey: sourceKey,
        now: now ?? DateTime.now(),
        question: ClarificationQuestion(
          prompt: 'Choose your display currency (nominal amounts stay unchanged):',
          field: 'currency',
          inputType: ClarificationInputType.choice,
          options: StorageManager.supportedCurrencies
              .take(4)
              .map((c) => ClarificationOption(
                    id: c.name,
                    label: '${c.name} (${c.symbol})',
                    value: c.name,
                  ))
              .toList(growable: false),
        ),
      );
    }

    if (lower.contains('smart suggestion')) {
      final enable = !RegExp(r'\b(?:off|disable|stop)\b').hasMatch(lower);
      final action = ChatbotAction(
        type: ChatbotActionType.updatePreferences,
        title: '${enable ? 'Enable' : 'Disable'} smart suggestions',
        payload: {
          'patch': {'smartSuggestions': enable},
        },
      );
      return SaraToolRouteResult(
        handled: true,
        replyMessage:
            'Prepared a settings change to ${enable ? 'enable' : 'disable'} smart suggestions. Use Review & Apply to confirm.',
        actions: [action],
      );
    }

    final enableNotif = !RegExp(r'\b(?:off|disable|mute)\b').hasMatch(lower);
    final patch = <String, dynamic>{};
    if (lower.contains('milestone')) {
      patch['milestonesEnabled'] = enableNotif;
    } else if (lower.contains('goal reminder')) {
      patch['goalRemindersEnabled'] = enableNotif;
    } else {
      patch['notificationsEnabled'] = enableNotif;
    }
    return SaraToolRouteResult(
      handled: true,
      replyMessage:
          'Prepared a notification preference change. Use Review & Apply to save.',
      actions: [
        ChatbotAction(
          type: ChatbotActionType.updatePreferences,
          title: 'Update notification settings',
          payload: {'patch': patch},
        ),
      ],
    );
  }

  // ─── Create Goal Slot Machine ─────────────────────────────────────────────

  SaraToolRouteResult _startCreateGoal(
    String query, {
    required bool isHinglish,
    required String currencyCode,
    required String sourceKey,
    required DateTime now,
  }) {
    final lower = query.toLowerCase();
    final stepUp = SaraSlotParsers.extractStepUp(query);
    if (stepUp.hasUnsupported) {
      return SaraToolRouteResult(
        handled: true,
        replyMessage: stepUp.unsupportedConstraint!,
        clarification: const ClarificationQuestion(
          prompt:
              'Would you like a flat recurring plan or a yearly/monthly percentage step-up instead?',
          field: 'stepUpMode',
          inputType: ClarificationInputType.choice,
          options: [
            ClarificationOption(
                id: 'yearly_10', label: '10% yearly step-up', value: '10% yearly'),
            ClarificationOption(id: 'flat', label: 'Flat contribution', value: 'flat'),
          ],
        ),
        nextSlotTurn: SaraLocalSlotTurn(
          actionType: ChatbotActionType.createGoal,
          collectedSlots: _extractInitialGoalSlots(query, now: now),
          pendingField: 'stepUpMode',
          sourceKey: sourceKey,
          updatedAtIso: now.toUtc().toIso8601String(),
        ),
      );
    }

    final slots = _extractInitialGoalSlots(query, now: now);
    // Reject age-only end target ("until I am 60") without an exact date.
    if (RegExp(r'\buntil\s+(?:i\s+(?:am|turn)|age)\s+\d{2}\b',
            caseSensitive: false)
        .hasMatch(lower) &&
        slots['recurrenceEndDate'] == null) {
      slots['goalMode'] ??= 'recurringContribution';
      slots['recurrenceEndType'] = 'endDate';
      return _advanceCreateGoal(
        slots,
        isHinglish: isHinglish,
        currencyCode: currencyCode,
        sourceKey: sourceKey,
        now: now,
        overridePromptField: 'recurrenceEndDate',
        overridePrefix:
            'An approximate age is not an exact stopping date. Please share the exact inclusive end date (yyyy-MM-dd).',
      );
    }

    return _advanceCreateGoal(
      slots,
      isHinglish: isHinglish,
      currencyCode: currencyCode,
      sourceKey: sourceKey,
      now: now,
    );
  }

  Map<String, dynamic> _extractInitialGoalSlots(
    String query, {
    required DateTime now,
  }) {
    final lower = query.toLowerCase();
    final slots = <String, dynamic>{};

    final title = _extractGoalTitleFromPrompt(query);
    if (title != null) slots['title'] = title;

    final freq = SaraSlotParsers.extractRecurrenceFrequency(query);
    final isObligation = RegExp(
      r'\b(?:emi|rent|fee|fees|premium|bill|obligation)\b',
      caseSensitive: false,
    ).hasMatch(lower);
    final isRecurring = freq != null ||
        isObligation ||
        RegExp(r'\b(?:recurring|sip|rd|habit|step[- ]?up|top[- ]?up)\b',
                caseSensitive: false)
            .hasMatch(lower);

    if (isRecurring) {
      slots['goalMode'] =
          isObligation ? 'recurringObligation' : 'recurringContribution';
      if (freq != null) slots['recurrenceFrequency'] = freq;
    } else if (RegExp(
      r'\b(?:one[- ]?time|lump)\b|\btarget\b.{0,30}\bby\b',
      caseSensitive: false,
    ).hasMatch(lower)) {
      slots['goalMode'] = 'oneTime';
    }

    final amount = SaraSlotParsers.extractIndianAmount(query);
    final date = SaraSlotParsers.extractDate(query, now: now);
    if (!isRecurring &&
        slots['goalMode'] == null &&
        amount != null &&
        date != null) {
      slots['goalMode'] = 'oneTime';
    }

    if (amount != null) {
      if (slots['goalMode'] == 'oneTime') {
        slots['targetAmount'] = amount;
      } else if (isRecurring) {
        slots['cycleTargetAmount'] = amount;
      } else {
        slots['pendingAmount'] = amount;
      }
    }

    if (date != null) {
      if (isRecurring) {
        slots['recurrenceAnchorDate'] = date;
      } else if (slots['goalMode'] == 'oneTime') {
        slots['targetDate'] = date;
      } else {
        slots['pendingDate'] = date;
      }
    }

    final dur = SaraSlotParsers.extractDurationOrCount(query);
    if (dur.installmentCount != null) {
      slots['recurrenceEndType'] = 'occurrenceCount';
      slots['recurrenceCount'] = dur.installmentCount;
    } else if (RegExp(r'\bongoing\b', caseSensitive: false).hasMatch(lower)) {
      slots['recurrenceEndType'] = 'ongoing';
    }

    final stepUp = SaraSlotParsers.extractStepUp(query);
    if (stepUp.requestedFlat) {
      slots['stepUpRequested'] = false;
    } else if (stepUp.percent != null || stepUp.intervalMonths != null) {
      slots['stepUpRequested'] = true;
      if (stepUp.percent != null) slots['stepUpPercent'] = stepUp.percent;
      if (stepUp.intervalMonths != null) {
        slots['stepUpIntervalMonths'] = stepUp.intervalMonths;
      }
    }

    if (RegExp(r'\b(?:remind|reminder|reminders)\b', caseSensitive: false)
        .hasMatch(lower)) {
      slots['remindersEnabled'] = true;
    }

    return slots;
  }

  SaraToolRouteResult _advanceCreateGoal(
    Map<String, dynamic> slots, {
    required bool isHinglish,
    required String currencyCode,
    required String sourceKey,
    required DateTime now,
    String? overridePromptField,
    String? overridePrefix,
  }) {
    // 1. Goal title
    if ((slots['title'] ?? '').toString().trim().isEmpty) {
      return _askSlot(
        actionType: ChatbotActionType.createGoal,
        slots: slots,
        sourceKey: sourceKey,
        now: now,
        question: ClarificationQuestion(
          prompt: isHinglish
              ? 'Is savings goal ka naam ya maqsad kya rakhein?'
              : 'What would you like to name this goal (for example, Emergency Fund or Car SIP)?',
          field: 'title',
          inputType: ClarificationInputType.text,
        ),
      );
    }

    // 2. Goal mode (one-time vs recurring)
    if ((slots['goalMode'] ?? '').toString().isEmpty) {
      return _askSlot(
        actionType: ChatbotActionType.createGoal,
        slots: slots,
        sourceKey: sourceKey,
        now: now,
        question: ClarificationQuestion(
          prompt: isHinglish
              ? 'Kya yeh one-time target hai ya recurring contribution/bill?'
              : 'Is "${slots['title']}" a one-time target or a recurring schedule?',
          field: 'goalMode',
          inputType: ClarificationInputType.choice,
          options: const [
            ClarificationOption(
                id: 'oneTime', label: 'One-time goal', value: 'oneTime'),
            ClarificationOption(
                id: 'recurringContribution',
                label: 'Recurring saving / SIP',
                value: 'recurringContribution'),
            ClarificationOption(
                id: 'recurringObligation',
                label: 'Recurring bill / EMI',
                value: 'recurringObligation'),
          ],
        ),
      );
    }

    final mode = slots['goalMode'] as String;
    if (mode == 'oneTime') {
      if (slots['targetAmount'] == null && slots['pendingAmount'] != null) {
        slots['targetAmount'] = slots.remove('pendingAmount');
      }
      if (slots['targetDate'] == null && slots['pendingDate'] != null) {
        slots['targetDate'] = slots.remove('pendingDate');
      }
      if (slots['targetAmount'] == null) {
        return _askSlot(
          actionType: ChatbotActionType.createGoal,
          slots: slots,
          sourceKey: sourceKey,
          now: now,
          question: ClarificationQuestion(
            prompt: 'What is your target amount for "${slots['title']}" ($currencyCode)?',
            field: 'targetAmount',
            inputType: ClarificationInputType.money,
          ),
        );
      }
      if (slots['targetDate'] == null) {
        return _askSlot(
          actionType: ChatbotActionType.createGoal,
          slots: slots,
          sourceKey: sourceKey,
          now: now,
          question: ClarificationQuestion(
            prompt: 'What target date would you like for "${slots['title']}" (yyyy-MM-dd)?',
            field: 'targetDate',
            inputType: ClarificationInputType.date,
          ),
        );
      }

      final amount = (slots['targetAmount'] as num).toDouble();
      final payload = <String, dynamic>{
        'title': slots['title'],
        'goalMode': 'oneTime',
        'targetAmount': amount,
        'targetDate': slots['targetDate'],
        'priority': slots['priority'] ?? 'medium',
        'type': slots['type'] ?? 'custom',
      };
      return SaraToolRouteResult(
        handled: true,
        replyMessage:
            'Prepared a one-time goal proposal for **${_escapeMarkdown((slots['title'] ?? 'Goal').toString())}** ($currencyCode ${CompactAmountParser.format(amount)} by ${slots['targetDate']}). Use Review & Apply to save.',
        actions: [
          ChatbotAction(
            type: ChatbotActionType.createGoal,
            title: 'Create goal: ${slots['title']}',
            payload: payload,
          ),
        ],
      );
    }

    // Recurring goal path
    if (slots['cycleTargetAmount'] == null && slots['pendingAmount'] != null) {
      slots['cycleTargetAmount'] = slots.remove('pendingAmount');
    }
    if (slots['recurrenceAnchorDate'] == null && slots['pendingDate'] != null) {
      slots['recurrenceAnchorDate'] = slots.remove('pendingDate');
    }

    if (slots['cycleTargetAmount'] == null) {
      return _askSlot(
        actionType: ChatbotActionType.createGoal,
        slots: slots,
        sourceKey: sourceKey,
        now: now,
        question: ClarificationQuestion(
          prompt: 'How much do you plan per cycle for "${slots['title']}" ($currencyCode)?',
          field: 'cycleTargetAmount',
          inputType: ClarificationInputType.money,
        ),
      );
    }

    if (slots['recurrenceFrequency'] == null) {
      return _askSlot(
        actionType: ChatbotActionType.createGoal,
        slots: slots,
        sourceKey: sourceKey,
        now: now,
        question: const ClarificationQuestion(
          prompt: 'How often does this recurring schedule repeat?',
          field: 'recurrenceFrequency',
          inputType: ClarificationInputType.choice,
          options: [
            ClarificationOption(id: 'monthly', label: 'Monthly', value: 'monthly'),
            ClarificationOption(id: 'weekly', label: 'Weekly', value: 'weekly'),
            ClarificationOption(id: 'quarterly', label: 'Quarterly', value: 'quarterly'),
            ClarificationOption(id: 'yearly', label: 'Yearly', value: 'yearly'),
          ],
        ),
      );
    }

    if (slots['recurrenceAnchorDate'] == null) {
      return _askSlot(
        actionType: ChatbotActionType.createGoal,
        slots: slots,
        sourceKey: sourceKey,
        now: now,
        question: const ClarificationQuestion(
          prompt: 'What is the first contribution/due date (yyyy-MM-dd)?',
          field: 'recurrenceAnchorDate',
          inputType: ClarificationInputType.date,
        ),
      );
    }

    if (slots['recurrenceEndType'] == null) {
      return _askSlot(
        actionType: ChatbotActionType.createGoal,
        slots: slots,
        sourceKey: sourceKey,
        now: now,
        question: const ClarificationQuestion(
          prompt: 'When should this recurring plan end?',
          field: 'recurrenceEndType',
          inputType: ClarificationInputType.choice,
          options: [
            ClarificationOption(id: 'ongoing', label: 'Ongoing', value: 'ongoing'),
            ClarificationOption(
                id: 'occurrenceCount',
                label: 'After N cycles',
                value: 'occurrenceCount'),
            ClarificationOption(
                id: 'endDate', label: 'On an end date', value: 'endDate'),
          ],
        ),
      );
    }

    if (slots['recurrenceEndType'] == 'occurrenceCount' &&
        slots['recurrenceCount'] == null) {
      return _askSlot(
        actionType: ChatbotActionType.createGoal,
        slots: slots,
        sourceKey: sourceKey,
        now: now,
        question: const ClarificationQuestion(
          prompt: 'How many total cycles/contributions should this plan run for?',
          field: 'recurrenceCount',
          inputType: ClarificationInputType.number,
        ),
      );
    }

    if ((slots['recurrenceEndType'] == 'endDate' ||
            overridePromptField == 'recurrenceEndDate') &&
        slots['recurrenceEndDate'] == null) {
      return _askSlot(
        actionType: ChatbotActionType.createGoal,
        slots: slots,
        sourceKey: sourceKey,
        now: now,
        prefixMessage: overridePrefix,
        question: const ClarificationQuestion(
          prompt: 'What is the inclusive end date (yyyy-MM-dd)?',
          field: 'recurrenceEndDate',
          inputType: ClarificationInputType.date,
        ),
      );
    }

    if (slots['stepUpRequested'] == true) {
      if (slots['stepUpPercent'] == null) {
        return _askSlot(
          actionType: ChatbotActionType.createGoal,
          slots: slots,
          sourceKey: sourceKey,
          now: now,
          question: const ClarificationQuestion(
            prompt: 'By what percentage should the planned contribution increase (0.01–100%)?',
            field: 'stepUpPercent',
            inputType: ClarificationInputType.percentage,
          ),
        );
      }
      if (slots['stepUpIntervalMonths'] == null) {
        return _askSlot(
          actionType: ChatbotActionType.createGoal,
          slots: slots,
          sourceKey: sourceKey,
          now: now,
          question: const ClarificationQuestion(
            prompt: 'Should that step-up increase apply every year or every month?',
            field: 'stepUpIntervalMonths',
            inputType: ClarificationInputType.choice,
            options: [
              ClarificationOption(id: 'yearly', label: 'Every year', value: '12'),
              ClarificationOption(id: 'monthly', label: 'Every month', value: '1'),
            ],
          ),
        );
      }
    }

    final cycleAmt = (slots['cycleTargetAmount'] as num).toDouble();
    final hasStepUp = slots['stepUpRequested'] == true &&
        slots['stepUpPercent'] != null &&
        slots['stepUpIntervalMonths'] != null;
    final payload = <String, dynamic>{
      'title': slots['title'],
      'goalMode': mode,
      'cycleTargetAmount': cycleAmt,
      'recurrenceFrequency': slots['recurrenceFrequency'],
      'recurrenceInterval': 1,
      'recurrenceAnchorDate': slots['recurrenceAnchorDate'],
      'recurrenceEndType': slots['recurrenceEndType'],
      if (slots['recurrenceCount'] != null)
        'recurrenceCount': slots['recurrenceCount'],
      if (slots['recurrenceEndDate'] != null)
        'recurrenceEndDate': slots['recurrenceEndDate'],
      'fundingFrequency': 'manual',
      'carryForward': true,
      'remindersEnabled': slots['remindersEnabled'] == true,
      'priority': slots['priority'] ?? 'medium',
      'type': slots['type'] ?? 'custom',
      'stepUpPercent': hasStepUp ? slots['stepUpPercent'] : null,
      'stepUpIntervalMonths': hasStepUp ? slots['stepUpIntervalMonths'] : null,
    };

    final stepSummary = hasStepUp
        ? ' with a ${slots['stepUpPercent']}% ${slots['stepUpIntervalMonths'] == 12 ? 'yearly' : 'monthly'} planned step-up (manual saving, no auto-debit)'
        : '';

    return SaraToolRouteResult(
      handled: true,
      replyMessage:
          'Prepared a recurring goal proposal for **${_escapeMarkdown((slots['title'] ?? 'Goal').toString())}** ($currencyCode ${CompactAmountParser.format(cycleAmt)} ${slots['recurrenceFrequency']} starting ${slots['recurrenceAnchorDate']}$stepSummary). Use Review & Apply to save.',
      actions: [
        ChatbotAction(
          type: ChatbotActionType.createGoal,
          title: 'Create goal: ${slots['title']}',
          payload: payload,
        ),
      ],
    );
  }

  // ─── Create Account Slot Machine ──────────────────────────────────────────

  SaraToolRouteResult _startCreateAccount(
    String query, {
    required bool isHinglish,
    required String currencyCode,
    required String sourceKey,
    required DateTime now,
  }) {
    final slots = <String, dynamic>{};
    final name = _extractAccountNameFromPrompt(query);
    if (name != null) slots['name'] = name;
    final type = SaraSlotParsers.extractAccountType(query);
    if (type != null) slots['type'] = type;
    final balance = SaraSlotParsers.extractIndianAmount(query);
    if (balance != null) slots['balance'] = balance;

    return _advanceCreateAccount(
      slots,
      isHinglish: isHinglish,
      currencyCode: currencyCode,
      sourceKey: sourceKey,
      now: now,
    );
  }

  SaraToolRouteResult _advanceCreateAccount(
    Map<String, dynamic> slots, {
    required bool isHinglish,
    required String currencyCode,
    required String sourceKey,
    required DateTime now,
  }) {
    if ((slots['name'] ?? '').toString().trim().isEmpty) {
      return _askSlot(
        actionType: ChatbotActionType.createAccount,
        slots: slots,
        sourceKey: sourceKey,
        now: now,
        question: ClarificationQuestion(
          prompt: isHinglish
              ? 'Naye account ka naam kya rakhein?'
              : 'What would you like to name this account?',
          field: 'name',
          inputType: ClarificationInputType.text,
        ),
      );
    }

    if ((slots['type'] ?? '').toString().isEmpty) {
      return _askSlot(
        actionType: ChatbotActionType.createAccount,
        slots: slots,
        sourceKey: sourceKey,
        now: now,
        question: ClarificationQuestion(
          prompt: 'What type of account is "${slots['name']}"?',
          field: 'type',
          inputType: ClarificationInputType.choice,
          options: const [
            ClarificationOption(
                id: 'bankSavings', label: 'Bank savings', value: 'bankSavings'),
            ClarificationOption(
                id: 'fixedDeposit', label: 'Fixed deposit', value: 'fixedDeposit'),
            ClarificationOption(
                id: 'mutualFund', label: 'Mutual fund', value: 'mutualFund'),
            ClarificationOption(id: 'other', label: 'Other / Cash', value: 'other'),
          ],
        ),
      );
    }

    if (!slots.containsKey('balance')) {
      return _askSlot(
        actionType: ChatbotActionType.createAccount,
        slots: slots,
        sourceKey: sourceKey,
        now: now,
        question: ClarificationQuestion(
          prompt: 'What is the starting recorded balance for "${slots['name']}" ($currencyCode, 0 allowed)?',
          field: 'balance',
          inputType: ClarificationInputType.money,
        ),
      );
    }

    final balance = (slots['balance'] as num).toDouble();
    return SaraToolRouteResult(
      handled: true,
      replyMessage:
          'Prepared a new **${_escapeMarkdown((slots['type'] ?? '').toString())}** account "${_escapeMarkdown((slots['name'] ?? 'Account').toString())}" with recorded balance $currencyCode ${CompactAmountParser.format(balance)}. Use Review & Apply to save.',
      actions: [
        ChatbotAction(
          type: ChatbotActionType.createAccount,
          title: 'Create account: ${slots['name']}',
          payload: {
            'name': slots['name'],
            'type': slots['type'],
            'balance': balance,
          },
        ),
      ],
    );
  }

  // ─── Add Transaction Slot Machine ─────────────────────────────────────────

  SaraToolRouteResult _startAddTransaction(
    String query, {
    required SaraFinanceSnapshot snapshot,
    required bool isHinglish,
    required String currencyCode,
    required String sourceKey,
    required DateTime now,
  }) {
    final lower = query.toLowerCase();
    final slots = <String, dynamic>{};

    if (RegExp(r'\b(?:withdraw|withdrawal|debit|nikala|nikali)\b').hasMatch(lower)) {
      slots['txType'] = 'debit';
    } else if (RegExp(r'\b(?:deposit|credit|save|saved|jama|added)\b')
        .hasMatch(lower)) {
      slots['txType'] = 'credit';
    }

    final amount = SaraSlotParsers.extractIndianAmount(query);
    if (amount != null) slots['amount'] = amount;

    final date = SaraSlotParsers.extractDate(query, now: now);
    if (date != null) slots['date'] = date;

    final accountMatch = SaraSlotParsers.resolveAccountFromSnapshot(snapshot, query);
    if (accountMatch is UniqueMatch<Account>) {
      slots['accountUuid'] = accountMatch.record.uuid;
      slots['accountName'] = accountMatch.record.name;
    }

    final goalMatch = SaraSlotParsers.resolveGoalFromSnapshot(snapshot, query);
    if (goalMatch is UniqueMatch<SavingsGoal>) {
      slots['goalUuid'] = goalMatch.record.uuid;
      slots['goalTitle'] = goalMatch.record.title ?? '';
    }

    return _advanceAddTransaction(
      slots,
      snapshot: snapshot,
      isHinglish: isHinglish,
      currencyCode: currencyCode,
      sourceKey: sourceKey,
      now: now,
    );
  }

  SaraToolRouteResult _advanceAddTransaction(
    Map<String, dynamic> slots, {
    required SaraFinanceSnapshot snapshot,
    required bool isHinglish,
    required String currencyCode,
    required String sourceKey,
    required DateTime now,
  }) {
    if (slots['txType'] == null) {
      return _askSlot(
        actionType: ChatbotActionType.addTransaction,
        slots: slots,
        sourceKey: sourceKey,
        now: now,
        question: const ClarificationQuestion(
          prompt: 'Is this a deposit (credit) or a withdrawal (debit)?',
          field: 'txType',
          inputType: ClarificationInputType.choice,
          options: [
            ClarificationOption(id: 'credit', label: 'Deposit (credit)', value: 'credit'),
            ClarificationOption(
                id: 'debit', label: 'Withdrawal (debit)', value: 'debit'),
          ],
        ),
      );
    }

    if (slots['accountUuid'] == null) {
      final activeAccounts = snapshot.accounts
          .where((a) => a.deletedAt == null && !a.archived)
          .toList(growable: false);
      if (activeAccounts.isEmpty) {
        return const SaraToolRouteResult(
          handled: true,
          replyMessage:
              'You do not have an active account yet. Create an account first before recording a transaction.',
        );
      }
      return _askSlot(
        actionType: ChatbotActionType.addTransaction,
        slots: slots,
        sourceKey: sourceKey,
        now: now,
        question: ClarificationQuestion(
          prompt: 'Which account should this transaction be recorded under?',
          field: 'accountName',
          inputType: ClarificationInputType.choice,
          options: _accountChoiceOptions(activeAccounts.take(4).toList()),
        ),
      );
    }

    if (slots['goalUuid'] == null) {
      final activeGoals = snapshot.goals
          .where((g) => g.deletedAt == null && !g.archived && !g.completed)
          .toList(growable: false);
      if (activeGoals.isEmpty) {
        return const SaraToolRouteResult(
          handled: true,
          replyMessage:
              'You do not have an active goal yet. Create a goal first before recording a transaction.',
        );
      }
      return _askSlot(
        actionType: ChatbotActionType.addTransaction,
        slots: slots,
        sourceKey: sourceKey,
        now: now,
        question: ClarificationQuestion(
          prompt: 'Which goal is this transaction for?',
          field: 'goalTitle',
          inputType: ClarificationInputType.choice,
          options: _goalChoiceOptions(activeGoals.take(4).toList()),
        ),
      );
    }

    if (slots['amount'] == null) {
      return _askSlot(
        actionType: ChatbotActionType.addTransaction,
        slots: slots,
        sourceKey: sourceKey,
        now: now,
        question: ClarificationQuestion(
          prompt: 'What is the transaction amount ($currencyCode)?',
          field: 'amount',
          inputType: ClarificationInputType.money,
        ),
      );
    }

    final date = (slots['date'] as String?) ??
        SaraSlotParsers.extractDate('today', now: now)!;
    final amount = (slots['amount'] as num).toDouble();
    final txType = slots['txType'] as String;

    return SaraToolRouteResult(
      handled: true,
      replyMessage:
          'Prepared a $txType transaction of $currencyCode ${CompactAmountParser.format(amount)} on $date for **${_escapeMarkdown((slots['goalTitle'] ?? 'Goal').toString())}** using **${_escapeMarkdown((slots['accountName'] ?? 'Account').toString())}**. Use Review & Apply to save.',
      actions: [
        ChatbotAction(
          type: ChatbotActionType.addTransaction,
          title: '${txType == 'credit' ? 'Deposit' : 'Withdrawal'}: ${slots['goalTitle']}',
          payload: {
            'accountUuid': slots['accountUuid'],
            'accountName': slots['accountName'],
            'goalUuid': slots['goalUuid'],
            'goalTitle': slots['goalTitle'],
            'amount': amount,
            'date': date,
            'type': txType,
          },
        ),
      ],
    );
  }

  // ─── Update Account / Goal / Transaction / Delete Transaction ─────────────

  SaraToolRouteResult _startUpdateAccount(
    String query, {
    required SaraFinanceSnapshot snapshot,
    required bool Function() isCurrent,
    required bool isHinglish,
    required String sourceKey,
    required DateTime now,
  }) {
    final lower = query.toLowerCase();
    final includeArchived = lower.contains('restore');
    final match = SaraSlotParsers.resolveAccountFromSnapshot(
      snapshot,
      query,
      includeArchived: includeArchived,
    );
    if (match is! UniqueMatch<Account>) {
      final candidates = snapshot.accounts
          .where((a) => a.deletedAt == null && (includeArchived || !a.archived))
          .take(4)
          .toList(growable: false);
      if (candidates.isEmpty) {
        return const SaraToolRouteResult(
          handled: true,
          replyMessage: 'No matching account found to update.',
        );
      }
      return _askSlot(
        actionType: ChatbotActionType.updateAccount,
        slots: {'rawIntentQuery': query},
        sourceKey: sourceKey,
        now: now,
        question: ClarificationQuestion(
          prompt: 'Which account would you like to update?',
          field: 'accountSelection',
          inputType: ClarificationInputType.choice,
          options: _accountChoiceOptions(candidates),
        ),
      );
    }

    return _buildUpdateAccountAction(
      account: match.record,
      query: query,
      snapshot: snapshot,
      isCurrent: isCurrent,
      sourceKey: sourceKey,
      now: now,
    );
  }

  SaraToolRouteResult _buildUpdateAccountAction({
    required Account account,
    required String query,
    required SaraFinanceSnapshot snapshot,
    required bool Function() isCurrent,
    required String sourceKey,
    required DateTime now,
  }) {
    final lower = query.toLowerCase();
    final reader =
        SaraReadTools.forSnapshot(snapshot, isCurrent: (_) => isCurrent());
    final lookup = reader.dispatch(SaraToolRequest(
      requestId: 'local_upd_acct_lookup',
      tool: SaraToolName.listAccounts,
      arguments: {'scope': 'all', 'query': account.name, 'pageSize': 20},
    ));
    final items = (lookup.data?['items'] as List?)
        ?.cast<Map>()
        .where((e) {
          final ref = e['accountRef'] as String?;
          if (ref == null) return false;
          return reader.resolveReference(ref, kind: 'account')?.uuid ==
              account.uuid;
        })
        .toList();
    if (items == null || items.length != 1) {
      return const SaraToolRouteResult(
        handled: true,
        replyMessage: 'Could not uniquely resolve that account right now.',
      );
    }
    final accountRef = items.single['accountRef'] as String;

    final patch = <String, dynamic>{};
    if (lower.contains('archive')) {
      patch['archived'] = true;
    } else if (lower.contains('restore')) {
      patch['archived'] = false;
    } else if (lower.contains('delete') || lower.contains('remove')) {
      final hasActivity = snapshot.transactions
          .any((t) => t.accountUuid == account.uuid && t.deletedAt == null);
      if (hasActivity) {
        return SaraToolRouteResult(
          handled: true,
          replyMessage:
              '**${_escapeMarkdown(account.name)}** has linked transactions, so it cannot be deleted. You can archive it instead to preserve ledger history.',
          resolvedTargetUuid: account.uuid,
          resolvedTargetTitle: account.name,
          actions: [
            ChatbotAction(
              type: ChatbotActionType.updateAccount,
              title: 'Archive account: ${account.name}',
              payload: {
                'accountRef': accountRef,
                'patch': {'archived': true},
              },
            ),
          ],
        );
      }
      patch['remove'] = true;
    } else {
      final newName = _extractRenameTarget(query);
      if (newName == null) {
        return _askSlot(
          actionType: ChatbotActionType.updateAccount,
          slots: {
            'accountRef': accountRef,
            'accountUuid': account.uuid,
            'accountName': account.name,
          },
          sourceKey: sourceKey,
          now: now,
          question: ClarificationQuestion(
            prompt: 'What new name should "${account.name}" be updated to?',
            field: 'newName',
            inputType: ClarificationInputType.text,
          ),
        );
      }
      patch['name'] = newName;
    }

    return SaraToolRouteResult(
      handled: true,
      replyMessage:
          'Prepared an account update for **${_escapeMarkdown(account.name)}**. Use Review & Apply to confirm.',
      resolvedTargetUuid: account.uuid,
      resolvedTargetTitle: account.name,
      actions: [
        ChatbotAction(
          type: ChatbotActionType.updateAccount,
          title: 'Update account: ${account.name}',
          payload: {'accountRef': accountRef, 'patch': patch},
        ),
      ],
    );
  }

  SaraToolRouteResult _startUpdateGoal(
    String query, {
    required SaraFinanceSnapshot snapshot,
    required bool Function() isCurrent,
    required bool isHinglish,
    required String sourceKey,
    required DateTime now,
  }) {
    final lower = query.toLowerCase();
    final includeArchived = lower.contains('restore');
    final match = SaraSlotParsers.resolveGoalFromSnapshot(
      snapshot,
      query,
      includeArchived: includeArchived,
    );
    if (match is! UniqueMatch<SavingsGoal>) {
      final candidates = snapshot.goals
          .where((g) => g.deletedAt == null && (includeArchived || !g.archived))
          .take(4)
          .toList(growable: false);
      if (candidates.isEmpty) {
        return const SaraToolRouteResult(
          handled: true,
          replyMessage: 'No matching goal found to update.',
        );
      }
      return _askSlot(
        actionType: ChatbotActionType.updateGoal,
        slots: {'rawIntentQuery': query},
        sourceKey: sourceKey,
        now: now,
        question: ClarificationQuestion(
          prompt: 'Which goal would you like to update?',
          field: 'goalSelection',
          inputType: ClarificationInputType.choice,
          options: _goalChoiceOptions(candidates),
        ),
      );
    }

    return _buildUpdateGoalAction(
      goal: match.record,
      query: query,
      snapshot: snapshot,
      isCurrent: isCurrent,
      sourceKey: sourceKey,
      now: now,
    );
  }

  SaraToolRouteResult _buildUpdateGoalAction({
    required SavingsGoal goal,
    required String query,
    required SaraFinanceSnapshot snapshot,
    required bool Function() isCurrent,
    required String sourceKey,
    required DateTime now,
  }) {
    final lower = query.toLowerCase();
    final reader =
        SaraReadTools.forSnapshot(snapshot, isCurrent: (_) => isCurrent());
    final lookup = reader.dispatch(SaraToolRequest(
      requestId: 'local_upd_goal_lookup',
      tool: SaraToolName.listGoals,
      arguments: {'scope': 'all', 'query': goal.title ?? '', 'pageSize': 20},
    ));
    final items = (lookup.data?['items'] as List?)
        ?.cast<Map>()
        .where((e) {
          final ref = e['goalRef'] as String?;
          if (ref == null) return false;
          return reader.resolveReference(ref, kind: 'goal')?.uuid == goal.uuid;
        })
        .toList();
    if (items == null || items.length != 1) {
      return const SaraToolRouteResult(
        handled: true,
        replyMessage: 'Could not uniquely resolve that goal right now.',
      );
    }
    final goalRef = items.single['goalRef'] as String;
    final goalTitle = goal.title ?? 'Goal';
    final patch = <String, dynamic>{};
    if (lower.contains('archive')) {
      patch['archived'] = true;
    } else if (lower.contains('restore')) {
      patch['archived'] = false;
    } else if (lower.contains('delete') || lower.contains('remove')) {
      patch['remove'] = true;
    } else {
      final newAmount = SaraSlotParsers.extractIndianAmount(query);
      if (newAmount != null) {
        patch[goal.isRecurring ? 'cycleTargetAmount' : 'targetAmount'] =
            newAmount;
      } else {
        return _askSlot(
          actionType: ChatbotActionType.updateGoal,
          slots: {
            'goalRef': goalRef,
            'goalUuid': goal.uuid,
            'goalTitle': goalTitle,
            'isRecurring': goal.isRecurring,
          },
          sourceKey: sourceKey,
          now: now,
          question: ClarificationQuestion(
            prompt: 'What new target amount should "$goalTitle" have?',
            field: 'targetAmount',
            inputType: ClarificationInputType.money,
          ),
        );
      }
    }

    return SaraToolRouteResult(
      handled: true,
      replyMessage:
          'Prepared an update for **${_escapeMarkdown(goalTitle)}**. Use Review & Apply to confirm.',
      resolvedTargetUuid: goal.uuid,
      resolvedTargetTitle: goalTitle,
      actions: [
        ChatbotAction(
          type: ChatbotActionType.updateGoal,
          title: 'Update goal: $goalTitle',
          payload: {'goalRef': goalRef, 'patch': patch},
        ),
      ],
    );
  }

  SaraToolRouteResult _startDeleteOrUpdateTransaction(
    String query, {
    required bool isDelete,
    required SaraFinanceSnapshot snapshot,
    required bool Function() isCurrent,
    required bool isHinglish,
    required String currencyCode,
    required String sourceKey,
    required DateTime now,
  }) {
    final reader =
        SaraReadTools.forSnapshot(snapshot, isCurrent: (_) => isCurrent());
    final actionType = isDelete
        ? ChatbotActionType.deleteTransaction
        : ChatbotActionType.updateTransaction;

    final accountMatch = SaraSlotParsers.resolveAccountFromSnapshot(snapshot, query);
    final goalMatch = SaraSlotParsers.resolveGoalFromSnapshot(snapshot, query);

    List<Map>? rows;
    String? parentUuid;
    String? parentKind;
    String? parentTitle;
    if (accountMatch is UniqueMatch<Account>) {
      parentUuid = accountMatch.record.uuid;
      parentKind = 'account';
      parentTitle = accountMatch.record.name;
      final acctLookup = reader.dispatch(SaraToolRequest(
        requestId: 'local_tx_acct_lookup',
        tool: SaraToolName.listAccounts,
        arguments: {'scope': 'all', 'query': accountMatch.record.name, 'pageSize': 5},
      ));
      final accts = acctLookup.data?['items'] as List?;
      if (accts != null && accts.isNotEmpty) {
        final act = reader.dispatch(SaraToolRequest(
          requestId: 'local_tx_acct_rows',
          tool: SaraToolName.listAccountActivity,
          arguments: {'accountRef': accts.first['accountRef'], 'pageSize': 5},
        ));
        rows = (act.data?['items'] as List?)?.cast<Map>().toList();
      }
    } else if (goalMatch is UniqueMatch<SavingsGoal>) {
      parentUuid = goalMatch.record.uuid;
      parentKind = 'goal';
      parentTitle = goalMatch.record.title;
      final goalLookup = reader.dispatch(SaraToolRequest(
        requestId: 'local_tx_goal_lookup',
        tool: SaraToolName.listGoals,
        arguments: {'scope': 'all', 'query': goalMatch.record.title ?? '', 'pageSize': 5},
      ));
      final goals = goalLookup.data?['items'] as List?;
      if (goals != null && goals.isNotEmpty) {
        final act = reader.dispatch(SaraToolRequest(
          requestId: 'local_tx_goal_rows',
          tool: SaraToolName.listGoalActivity,
          arguments: {'goalRef': goals.first['goalRef'], 'pageSize': 5},
        ));
        rows = (act.data?['items'] as List?)?.cast<Map>().toList();
      }
    }

    if (rows == null || rows.isEmpty) {
      return SaraToolRouteResult(
        handled: true,
        replyMessage: isHinglish
            ? 'Pehle batayein yeh transaction kis account ya goal ka hai, taaki main sahi entry dikha sakun.'
            : 'Please name the goal or account for that activity first so I can select the exact transaction.',
      );
    }

    final uuidByRef = <String, String>{};
    for (final r in rows) {
      final ref = r['activityRef'] as String?;
      if (ref == null) continue;
      final resolved = reader.resolveReference(ref, kind: 'activity');
      if (resolved != null) {
        uuidByRef[ref] = resolved.uuid;
      }
    }

    if (rows.length > 1) {
      return _askSlot(
        actionType: actionType,
        slots: {
          'rawIntentQuery': query,
          if (parentUuid != null) 'parentUuid': parentUuid,
          if (parentKind != null) 'parentKind': parentKind,
          if (parentTitle != null) 'parentTitle': parentTitle,
          'activityUuidByRef': uuidByRef,
          'activityRefs': {
            for (final r in rows.take(4))
              r['activityRef'] as String:
                  '${r['date']} · ${r['type']} $currencyCode ${r['amount']}',
          },
        },
        sourceKey: sourceKey,
        now: now,
        question: ClarificationQuestion(
          prompt: isDelete
              ? 'Which activity entry should be removed?'
              : 'Which activity entry should be updated?',
          field: 'activityRef',
          inputType: ClarificationInputType.choice,
          options: rows
              .take(4)
              .map((r) => ClarificationOption(
                    id: r['activityRef'] as String,
                    label: '${r['date']} · $currencyCode ${r['amount']}',
                    value: r['activityRef'] as String,
                  ))
              .toList(growable: false),
        ),
      );
    }

    final ref = rows.single['activityRef'] as String;
    final txUuid = uuidByRef[ref];
    if (isDelete) {
      return SaraToolRouteResult(
        handled: true,
        replyMessage:
            'Prepared a request to remove that recorded activity. Use Review & Apply to confirm.',
        resolvedTargetUuid: txUuid,
        resolvedTargetTitle: parentTitle,
        resolvedParentUuid: parentUuid,
        resolvedParentKind: parentKind,
        actions: [
          ChatbotAction(
            type: ChatbotActionType.deleteTransaction,
            title: 'Remove activity',
            payload: {'activityRef': ref},
          ),
        ],
      );
    }

    final newAmt = SaraSlotParsers.extractIndianAmount(query);
    if (newAmt == null) {
      return _askSlot(
        actionType: ChatbotActionType.updateTransaction,
        slots: {
          'activityRef': ref,
          if (txUuid != null) 'activityUuid': txUuid,
          if (parentUuid != null) 'parentUuid': parentUuid,
          if (parentKind != null) 'parentKind': parentKind,
          if (parentTitle != null) 'parentTitle': parentTitle,
        },
        sourceKey: sourceKey,
        now: now,
        question: const ClarificationQuestion(
          prompt: 'What is the corrected transaction amount?',
          field: 'amount',
          inputType: ClarificationInputType.money,
        ),
      );
    }

    return SaraToolRouteResult(
      handled: true,
      replyMessage:
          'Prepared a transaction correction for $currencyCode ${CompactAmountParser.format(newAmt)}. Use Review & Apply to confirm.',
      resolvedTargetUuid: txUuid,
      resolvedTargetTitle: parentTitle,
      resolvedParentUuid: parentUuid,
      resolvedParentKind: parentKind,
      actions: [
        ChatbotAction(
          type: ChatbotActionType.updateTransaction,
          title: 'Update transaction',
          payload: {
            'activityRef': ref,
            'patch': {'amount': newAmt},
          },
        ),
      ],
    );
  }

  // ─── Active Slot Turn Continuation ────────────────────────────────────────

  SaraToolRouteResult _continueActiveTurn({
    required String userQuery,
    required SaraLocalSlotTurn activeTurn,
    required SaraFinanceSnapshot snapshot,
    required bool Function() isCurrent,
    required bool isHinglish,
    required String currencyCode,
    required DateTime now,
  }) {
    final slots = Map<String, dynamic>.from(activeTurn.collectedSlots);
    final field = activeTurn.pendingField;

    // Handle mid-turn corrections (e.g. "make it 6000 instead").
    if (_correctionHint.hasMatch(userQuery)) {
      final newAmt = SaraSlotParsers.extractIndianAmount(userQuery);
      if (newAmt != null) {
        if (slots['goalMode'] == 'oneTime') {
          slots['targetAmount'] = newAmt;
        } else if (activeTurn.actionType == ChatbotActionType.createGoal) {
          slots['cycleTargetAmount'] = newAmt;
        } else if (activeTurn.actionType == ChatbotActionType.addTransaction) {
          slots['amount'] = newAmt;
        } else if (activeTurn.actionType == ChatbotActionType.createAccount) {
          slots['balance'] = newAmt;
        }
      }
      final newFreq = SaraSlotParsers.extractRecurrenceFrequency(userQuery);
      if (newFreq != null &&
          activeTurn.actionType == ChatbotActionType.createGoal) {
        slots['recurrenceFrequency'] = newFreq;
      }
    }

    switch (activeTurn.actionType) {
      case ChatbotActionType.createGoal:
        _applyGoalSlotAnswer(slots, field, userQuery, now: now);
        return _advanceCreateGoal(
          slots,
          isHinglish: isHinglish,
          currencyCode: currencyCode,
          sourceKey: activeTurn.sourceKey,
          now: now,
        );
      case ChatbotActionType.createAccount:
        _applyAccountSlotAnswer(slots, field, userQuery);
        return _advanceCreateAccount(
          slots,
          isHinglish: isHinglish,
          currencyCode: currencyCode,
          sourceKey: activeTurn.sourceKey,
          now: now,
        );
      case ChatbotActionType.addTransaction:
        _applyTransactionSlotAnswer(slots, field, userQuery, snapshot, now: now);
        return _advanceAddTransaction(
          slots,
          snapshot: snapshot,
          isHinglish: isHinglish,
          currencyCode: currencyCode,
          sourceKey: activeTurn.sourceKey,
          now: now,
        );
      case ChatbotActionType.updateAccount:
        if (field == 'accountSelection') {
          final account = _resolveAccountChoice(
            snapshot,
            userQuery,
            includeArchived: true,
          );
          if (account != null) {
            return _buildUpdateAccountAction(
              account: account,
              query: (slots['rawIntentQuery'] ?? '').toString(),
              snapshot: snapshot,
              isCurrent: isCurrent,
              sourceKey: activeTurn.sourceKey,
              now: now,
            );
          }
        } else if (field == 'newName' && userQuery.isNotEmpty) {
          return SaraToolRouteResult(
            handled: true,
            replyMessage:
                'Prepared a rename for **${_escapeMarkdown((slots['accountName'] ?? 'Account').toString())}** to **${_escapeMarkdown(userQuery)}**. Use Review & Apply to confirm.',
            resolvedTargetUuid: slots['accountUuid'] as String?,
            resolvedTargetTitle: slots['accountName'] as String?,
            actions: [
              ChatbotAction(
                type: ChatbotActionType.updateAccount,
                title: 'Rename account: ${slots['accountName']}',
                payload: {
                  'accountRef': slots['accountRef'],
                  'patch': {'name': userQuery},
                },
              ),
            ],
          );
        }
        return _askSlot(
          actionType: activeTurn.actionType,
          slots: slots,
          sourceKey: activeTurn.sourceKey,
          now: now,
          question: ClarificationQuestion(
            prompt: 'Please provide a valid value for $field.',
            field: field,
            inputType: ClarificationInputType.text,
          ),
        );
      case ChatbotActionType.updateGoal:
        if (field == 'goalSelection') {
          final goal = _resolveGoalChoice(
            snapshot,
            userQuery,
            includeArchived: true,
          );
          if (goal != null) {
            return _buildUpdateGoalAction(
              goal: goal,
              query: (slots['rawIntentQuery'] ?? '').toString(),
              snapshot: snapshot,
              isCurrent: isCurrent,
              sourceKey: activeTurn.sourceKey,
              now: now,
            );
          }
        } else if (field == 'targetAmount') {
          final amt = SaraSlotParsers.extractIndianAmount(userQuery);
          if (amt != null) {
            final key = slots['isRecurring'] == true
                ? 'cycleTargetAmount'
                : 'targetAmount';
            return SaraToolRouteResult(
              handled: true,
              replyMessage:
                  'Prepared an amount update for **${_escapeMarkdown((slots['goalTitle'] ?? 'Goal').toString())}**. Use Review & Apply to confirm.',
              resolvedTargetUuid: slots['goalUuid'] as String?,
              resolvedTargetTitle: slots['goalTitle'] as String?,
              actions: [
                ChatbotAction(
                  type: ChatbotActionType.updateGoal,
                  title: 'Update goal: ${slots['goalTitle']}',
                  payload: {
                    'goalRef': slots['goalRef'],
                    'patch': {key: amt},
                  },
                ),
              ],
            );
          }
        }
        return const SaraToolRouteResult.unhandled();
      case ChatbotActionType.updateTransaction:
      case ChatbotActionType.deleteTransaction:
        final uuidMap = slots['activityUuidByRef'] is Map
            ? Map<String, dynamic>.from(slots['activityUuidByRef'] as Map)
            : const <String, dynamic>{};
        if (field == 'activityRef' && userQuery.startsWith('sr_')) {
          final resolvedTxUuid = uuidMap[userQuery] as String?;
          if (activeTurn.actionType == ChatbotActionType.deleteTransaction) {
            return SaraToolRouteResult(
              handled: true,
              replyMessage:
                  'Prepared a request to remove the selected activity. Use Review & Apply to confirm.',
              resolvedTargetUuid: resolvedTxUuid,
              resolvedTargetTitle: slots['parentTitle'] as String?,
              resolvedParentUuid: slots['parentUuid'] as String?,
              resolvedParentKind: slots['parentKind'] as String?,
              actions: [
                ChatbotAction(
                  type: ChatbotActionType.deleteTransaction,
                  title: 'Remove activity',
                  payload: {'activityRef': userQuery},
                ),
              ],
            );
          }
          slots['activityRef'] = userQuery;
          if (resolvedTxUuid != null) {
            slots['activityUuid'] = resolvedTxUuid;
          }
          final amt = SaraSlotParsers.extractIndianAmount(
              (slots['rawIntentQuery'] ?? '').toString());
          if (amt != null) {
            return SaraToolRouteResult(
              handled: true,
              replyMessage:
                  'Prepared a transaction update. Use Review & Apply to confirm.',
              resolvedTargetUuid: resolvedTxUuid,
              resolvedTargetTitle: slots['parentTitle'] as String?,
              resolvedParentUuid: slots['parentUuid'] as String?,
              resolvedParentKind: slots['parentKind'] as String?,
              actions: [
                ChatbotAction(
                  type: ChatbotActionType.updateTransaction,
                  title: 'Update transaction',
                  payload: {
                    'activityRef': userQuery,
                    'patch': {'amount': amt},
                  },
                ),
              ],
            );
          }
          return _askSlot(
            actionType: ChatbotActionType.updateTransaction,
            slots: slots,
            sourceKey: activeTurn.sourceKey,
            now: now,
            question: const ClarificationQuestion(
              prompt: 'What is the corrected transaction amount?',
              field: 'amount',
              inputType: ClarificationInputType.money,
            ),
          );
        }
        if (field == 'amount') {
          final amt = SaraSlotParsers.extractIndianAmount(userQuery);
          if (amt != null && slots['activityRef'] != null) {
            return SaraToolRouteResult(
              handled: true,
              replyMessage:
                  'Prepared a transaction correction. Use Review & Apply to confirm.',
              resolvedTargetUuid: slots['activityUuid'] as String?,
              resolvedTargetTitle: slots['parentTitle'] as String?,
              resolvedParentUuid: slots['parentUuid'] as String?,
              resolvedParentKind: slots['parentKind'] as String?,
              actions: [
                ChatbotAction(
                  type: ChatbotActionType.updateTransaction,
                  title: 'Update transaction',
                  payload: {
                    'activityRef': slots['activityRef'],
                    'patch': {'amount': amt},
                  },
                ),
              ],
            );
          }
        }
        return const SaraToolRouteResult.unhandled();
      case ChatbotActionType.updatePreferences:
        return _buildPreferenceUpdate('change currency to $userQuery',
                isHinglish: isHinglish) ??
            const SaraToolRouteResult.unhandled();
    }
  }

  void _applyGoalSlotAnswer(
    Map<String, dynamic> slots,
    String field,
    String answer, {
    required DateTime now,
  }) {
    final lower = answer.toLowerCase();
    switch (field) {
      case 'title':
        slots['title'] = answer.trim();
      case 'goalMode':
        if (lower.contains('obligation') || lower.contains('bill') || lower.contains('emi')) {
          slots['goalMode'] = 'recurringObligation';
        } else if (lower.contains('recurring') || lower.contains('sip')) {
          slots['goalMode'] = 'recurringContribution';
        } else if (lower.contains('one')) {
          slots['goalMode'] = 'oneTime';
        }
      case 'targetAmount':
        final amt = SaraSlotParsers.extractIndianAmount(answer);
        if (amt != null) slots['targetAmount'] = amt;
      case 'cycleTargetAmount':
        final amt = SaraSlotParsers.extractIndianAmount(answer);
        if (amt != null) slots['cycleTargetAmount'] = amt;
      case 'targetDate':
        final d = SaraSlotParsers.extractDate(answer, now: now);
        if (d != null) slots['targetDate'] = d;
      case 'recurrenceAnchorDate':
        final d = SaraSlotParsers.extractDate(answer, now: now);
        if (d != null) slots['recurrenceAnchorDate'] = d;
      case 'recurrenceFrequency':
        final f = SaraSlotParsers.extractRecurrenceFrequency(answer);
        if (f != null) slots['recurrenceFrequency'] = f;
      case 'recurrenceEndType':
        if (lower.contains('ongoing')) {
          slots['recurrenceEndType'] = 'ongoing';
        } else if (lower.contains('count') || lower.contains('cycle')) {
          slots['recurrenceEndType'] = 'occurrenceCount';
        } else if (lower.contains('date')) {
          slots['recurrenceEndType'] = 'endDate';
        }
      case 'recurrenceCount':
        final count = int.tryParse(answer.replaceAll(RegExp(r'[^0-9]'), ''));
        if (count != null && count > 0) slots['recurrenceCount'] = count;
      case 'recurrenceEndDate':
        final d = SaraSlotParsers.extractDate(answer, now: now);
        if (d != null) slots['recurrenceEndDate'] = d;
      case 'stepUpMode':
        final parsed = SaraSlotParsers.extractStepUp(answer);
        if (parsed.requestedFlat) {
          slots['stepUpRequested'] = false;
          slots.remove('stepUpPercent');
          slots.remove('stepUpIntervalMonths');
        } else {
          slots['stepUpRequested'] = true;
          if (parsed.percent != null) slots['stepUpPercent'] = parsed.percent;
          if (parsed.intervalMonths != null) {
            slots['stepUpIntervalMonths'] = parsed.intervalMonths;
          }
        }
      case 'stepUpPercent':
        final numVal = double.tryParse(
            answer.replaceAll('%', '').trim());
        if (numVal != null && numVal >= 0.01 && numVal <= 100.0) {
          slots['stepUpPercent'] = numVal;
        }
      case 'stepUpIntervalMonths':
        if (lower.contains('12') || lower.contains('year') || lower.contains('saal')) {
          slots['stepUpIntervalMonths'] = 12;
        } else if (lower.contains('1') || lower.contains('month') || lower.contains('mahin')) {
          slots['stepUpIntervalMonths'] = 1;
        }
    }
  }

  void _applyAccountSlotAnswer(
    Map<String, dynamic> slots,
    String field,
    String answer,
  ) {
    switch (field) {
      case 'name':
        if (answer.trim().isNotEmpty) slots['name'] = answer.trim();
      case 'type':
        final t = SaraSlotParsers.extractAccountType(answer);
        if (t != null) slots['type'] = t;
      case 'balance':
        final trimmed = answer.replaceAll(RegExp(r'[₹,\s]'), '');
        if (trimmed == '0' || trimmed == '0.0' || trimmed == '0.00') {
          slots['balance'] = 0.0;
        } else {
          final amt = SaraSlotParsers.extractIndianAmount(answer);
          if (amt != null) slots['balance'] = amt;
        }
    }
  }

  void _applyTransactionSlotAnswer(
    Map<String, dynamic> slots,
    String field,
    String answer,
    SaraFinanceSnapshot snapshot, {
    required DateTime now,
  }) {
    final lower = answer.toLowerCase();
    switch (field) {
      case 'txType':
        if (lower.contains('debit') || lower.contains('withdraw')) {
          slots['txType'] = 'debit';
        } else if (lower.contains('credit') || lower.contains('deposit')) {
          slots['txType'] = 'credit';
        }
      case 'accountName':
        final account = _resolveAccountChoice(snapshot, answer);
        if (account != null) {
          slots['accountUuid'] = account.uuid;
          slots['accountName'] = account.name;
        }
      case 'goalTitle':
        final goal = _resolveGoalChoice(snapshot, answer);
        if (goal != null) {
          slots['goalUuid'] = goal.uuid;
          slots['goalTitle'] = goal.title ?? '';
        }
      case 'amount':
        final amt = SaraSlotParsers.extractIndianAmount(answer);
        if (amt != null) slots['amount'] = amt;
      case 'date':
        final d = SaraSlotParsers.extractDate(answer, now: now);
        if (d != null) slots['date'] = d;
    }
  }

  SaraToolRouteResult _askSlot({
    required ChatbotActionType actionType,
    required Map<String, dynamic> slots,
    required String sourceKey,
    required DateTime now,
    required ClarificationQuestion question,
    String? prefixMessage,
  }) =>
      SaraToolRouteResult(
        handled: true,
        replyMessage: (prefixMessage != null && prefixMessage.trim().isNotEmpty)
            ? prefixMessage
            : question.prompt,
        clarification: question,
        nextSlotTurn: SaraLocalSlotTurn(
          actionType: actionType,
          collectedSlots: slots,
          pendingField: question.field,
          sourceKey: sourceKey,
          updatedAtIso: now.toUtc().toIso8601String(),
        ),
      );

  // ─── Label Extractors ─────────────────────────────────────────────────────

  static String? _extractGoalTitleFromPrompt(String query) {
    final quoted = RegExp(r'["“]([^"”]{2,80})["”]').firstMatch(query);
    if (quoted != null) return quoted.group(1)!.trim();

    final forMatch = RegExp(
      r'\b(?:for|named|called)\s+([A-Za-z][A-Za-z0-9 &_-]{1,50}?)'
      r'(?=\s+(?:(?:of|with|at|starting|from|every|monthly|weekly|yearly|daily|by|on|target|worth|amount|saving|corpus|budget|rs\.?|inr)\b|for\s+\d|₹|\d)|[.!?₹]|$)',
      caseSensitive: false,
    ).firstMatch(query);
    if (forMatch != null) {
      final candidate = forMatch.group(1)!.trim();
      if (!const {'me', 'my', 'a', 'the', 'saving', 'savings'}.contains(candidate.toLowerCase())) {
        return _titleCase(candidate);
      }
    }

    if (RegExp(r'\bemergency\b', caseSensitive: false).hasMatch(query)) {
      return 'Emergency Fund';
    }
    if (RegExp(r'\bsip\b', caseSensitive: false).hasMatch(query)) {
      return 'SIP Goal';
    }
    if (RegExp(r'\bemi\b', caseSensitive: false).hasMatch(query)) {
      return 'EMI Plan';
    }
    return null;
  }

  static String? _extractAccountNameFromPrompt(String query) {
    final quoted = RegExp(r'["“]([^"”]{2,60})["”]').firstMatch(query);
    if (quoted != null) return quoted.group(1)!.trim();

    final named = RegExp(
      r'\b(?:named|called)\s+([A-Za-z][A-Za-z0-9 &_-]{1,50}?)'
      r'(?=\s+(?:with|of|balance|type|in)\b|[.!?]|$)',
      caseSensitive: false,
    ).firstMatch(query);
    if (named != null) return named.group(1)!.trim();
    return null;
  }

  static String? _extractRenameTarget(String query) {
    final toMatch = RegExp(
      r'\bto\s+["“]?([A-Za-z][A-Za-z0-9 &_-]{1,50})["”]?[.!?]?$',
      caseSensitive: false,
    ).firstMatch(query.trim());
    return toMatch?.group(1)?.trim();
  }

  static List<ClarificationOption> _accountChoiceOptions(
      List<Account> accounts) {
    final counts = <String, int>{};
    for (final a in accounts) {
      final key = a.name.trim().toLowerCase();
      counts[key] = (counts[key] ?? 0) + 1;
    }
    return accounts.map((a) {
      final duplicate = (counts[a.name.trim().toLowerCase()] ?? 0) > 1;
      final label = duplicate ? '${a.name} (${a.accountType})' : a.name;
      return ClarificationOption(
        id: a.uuid,
        label: label,
        value: 'id:${a.uuid}',
      );
    }).toList(growable: false);
  }

  static List<ClarificationOption> _goalChoiceOptions(
      List<SavingsGoal> goals) {
    final counts = <String, int>{};
    for (final g in goals) {
      final key = (g.title ?? 'Goal').trim().toLowerCase();
      counts[key] = (counts[key] ?? 0) + 1;
    }
    return goals.map((g) {
      final title = g.title ?? 'Goal';
      final duplicate = (counts[title.trim().toLowerCase()] ?? 0) > 1;
      final label = duplicate ? '$title (${g.goalMode})' : title;
      return ClarificationOption(
        id: g.uuid,
        label: label,
        value: 'id:${g.uuid}',
      );
    }).toList(growable: false);
  }

  static Account? _resolveAccountChoice(
    SaraFinanceSnapshot snapshot,
    String answer, {
    bool includeArchived = false,
  }) {
    final trimmed = answer.trim();
    if (trimmed.startsWith('id:')) {
      final id = trimmed.substring(3).trim();
      final byId = snapshot.accounts.where((a) =>
          a.deletedAt == null &&
          (includeArchived || !a.archived) &&
          (a.uuid == id || a.id.toString() == id));
      if (byId.length == 1) return byId.single;
    }
    final match = SaraSlotParsers.resolveAccountFromSnapshot(
      snapshot,
      answer,
      includeArchived: includeArchived,
    );
    return match is UniqueMatch<Account> ? match.record : null;
  }

  static SavingsGoal? _resolveGoalChoice(
    SaraFinanceSnapshot snapshot,
    String answer, {
    bool includeArchived = false,
  }) {
    final trimmed = answer.trim();
    if (trimmed.startsWith('id:')) {
      final id = trimmed.substring(3).trim();
      final byId = snapshot.goals.where((g) =>
          g.deletedAt == null &&
          (includeArchived || !g.archived) &&
          (g.uuid == id || g.id.toString() == id));
      if (byId.length == 1) return byId.single;
    }
    final match = SaraSlotParsers.resolveGoalFromSnapshot(
      snapshot,
      answer,
      includeArchived: includeArchived,
    );
    return match is UniqueMatch<SavingsGoal> ? match.record : null;
  }

  static String _titleCase(String input) => input
      .split(RegExp(r'\s+'))
      .where((w) => w.isNotEmpty)
      .map((w) => '${w[0].toUpperCase()}${w.substring(1)}')
      .join(' ');
}
