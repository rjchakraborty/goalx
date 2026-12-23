import '../models/gemini_response.dart';
import '../models/sara_tool_contract.dart';
import '../models/sara_tool_turn.dart';
import 'sara_tool_session.dart';
import 'sara_finance_snapshot.dart';
import 'package:goal_x/services/saathi_callable_client.dart';

typedef SaraToolGenerate = Future<SaathiGenerationResult> Function(
    String prompt, String sourceKey);
typedef SaraToolParse = GeminiResponse Function(
    String text, String model, Map<String, dynamic> usage, String requestId);

/// Bounded conversation continuation. Completed paid rounds and exact prompts
/// are saved before progressing, so recovery reuses the original request IDs.
/// Only read/navigation capabilities can run here; financial actions are returned
/// to the existing review path and are never executed by this loop.
class SaraToolConversation {
  static bool needsActiveAccountBalances(String input) =>
      RegExp(r'\bactive accounts\b', caseSensitive: false).hasMatch(input) &&
      RegExp(r'\bbalances?\b', caseSensitive: false).hasMatch(input) &&
      RegExp(r'\b(?:highest|largest|total|percentage|percent)\b',
              caseSensitive: false).hasMatch(input);

  static String? initialAccountQuery(SaraFinanceSnapshot snapshot, String input) {
    if (!RegExp(r'\b(?:history|activity|transactions)\b', caseSensitive: false)
        .hasMatch(input)) {
      return null;
    }
    final accounts = snapshot.accounts.where((a) => a.deletedAt == null).toList();
    final matches = accounts.where((account) {
      final name = account.name.trim();
      return name.isNotEmpty && name.length <= 200 &&
          !RegExp(r'[\x00-\x1f\x7f]').hasMatch(name) &&
          RegExp(r'(^|[^\p{L}\p{N}_])' + RegExp.escape(name) +
              r'($|[^\p{L}\p{N}_])', caseSensitive: false, unicode: true)
              .hasMatch(input);
    }).toList();
    if (matches.length != 1) {
      return null;
    }
    final query = matches.single.name.trim();
    if (accounts.where((a) => a.name.toLowerCase()
        .contains(query.toLowerCase())).length != 1) {
      return null;
    }
    return query;
  }

  static String? initialGoalQuery(SaraFinanceSnapshot snapshot, String input) {
    final goals = snapshot.goals.where((goal) => goal.deletedAt == null).toList();
    final matches = goals.where((goal) {
      final name = goal.title?.trim() ?? '';
      return name.isNotEmpty && name.length <= 200 &&
          !RegExp(r'[\x00-\x1f\x7f]').hasMatch(name) &&
          RegExp(r'(^|[^\p{L}\p{N}_])' + RegExp.escape(name) +
              r'($|[^\p{L}\p{N}_])', caseSensitive: false, unicode: true)
              .hasMatch(input);
    }).toList();
    if (matches.length != 1) return null;
    final query = matches.single.title!.trim();
    // The read tool uses substring filtering. Avoid narrowing an ambiguous
    // title or hiding similarly named records behind a bootstrap cursor.
    if (goals.where((goal) => (goal.title ?? '').toLowerCase()
        .contains(query.toLowerCase())).length != 1) {
      return null;
    }
    return query;
  }

  static Future<GeminiResponse> run({
    required SaraToolSession session,
    required String sourceKey,
    required String Function(List<Map<String, dynamic>>) buildPrompt,
    required SaraToolGenerate generate,
    required SaraToolParse parse,
    required Future<void> Function(SaraToolTurn) persist,
    SaraToolTurn? previous,
    int? reviewedActionContractVersion,
    bool requiresGoalRecordRead = false,
    bool bootstrapGoalsBeforeGeneration = false,
    String? bootstrapGoalQuery,
    String? bootstrapAccountQuery,
    bool bootstrapActiveAccountBalances = false,
  }) async {
    final snapshot = session.snapshot;
    var turn = previous;
    final sameConversation = turn != null &&
        turn.ownerUid == snapshot.ownerUid &&
        turn.conversationId == snapshot.conversationId;
    final sameSource = sameConversation && turn.sourceKey == sourceKey;
    final sameRevision =
        sameConversation && turn.snapshotRevision == snapshot.revision;
    final results = <SaraToolResult>[];

    List<String> ids() =>
        turn?.rounds
            .map((round) => round.requestId)
            .whereType<String>()
            .toSet()
            .toList() ??
        [];
    GeminiResponse local(String message) => GeminiResponse(
        mode: GeminiResponseMode.chat,
        message: message,
        rawText: '',
        modelUsed: 'local',
        handledRequestIds: List.unmodifiable(ids()),
        toolResults: List.unmodifiable(results));
    if (sameSource && !sameRevision) {
      return local(
          'Your records changed. Please ask again using the current records.');
    }
    if (sameRevision) {
      final saved = turn.rounds.reversed
          .where((round) => round.readerRegistry != null)
          .firstOrNull;
      final registry = saved?.readerRegistry ?? turn.initialRegistry;
      if (registry != null &&
          !session.restoreRegistry(registry) &&
          sameSource) {
        return local(
            'Your saved selection is no longer available. Please choose it again.');
      }
    }
    SaraToolRequest bootstrapRequest(String? query) => SaraToolRequest(
        requestId: 'bootstrap_goals_01', tool: SaraToolName.listGoals,
        arguments: {'scope': 'all', 'pageSize': 3,
          if (query != null) 'query': query});
    Map<String, dynamic> bootstrapExchange(SaraToolResult result) => {
      'round': 0,
      'source': 'app_snapshot_bootstrap',
      'requests': [bootstrapRequest(result.data?['requestedQuery'] as String?).toJson()],
      'results': [result.toJson()],
    };
    SaraToolRequest accountRequest(String? query, {String scope = 'all'}) => SaraToolRequest(
        requestId: 'bootstrap_accounts_01', tool: SaraToolName.listAccounts,
        arguments: {'scope': scope, 'pageSize': 5,
          if (query != null) 'query': query});
    Map<String, dynamic> accountExchange(SaraToolResult result) => {
      'round': 0,
      'source': 'app_snapshot_bootstrap',
      'requests': [accountRequest(result.data!['requestedQuery'] as String?,
          scope: result.data!['requestedScope'] as String).toJson()],
      'results': [result.toJson()],
    };
    if (!sameSource) {
      SaraToolResult? bootstrap;
      SaraToolResult? accountBootstrap;
      if (bootstrapGoalsBeforeGeneration && requiresGoalRecordRead) {
        bootstrap = await session.execute(bootstrapRequest(bootstrapGoalQuery));
        if (bootstrap.outcome != SaraToolOutcome.success ||
            !await session.validateCurrentSnapshot()) {
          return local('I could not read your current goals. Please try again after your records are ready.');
        }
      }
      if (!requiresGoalRecordRead &&
          (bootstrapAccountQuery != null || bootstrapActiveAccountBalances)) {
        final balances = bootstrapAccountQuery == null && bootstrapActiveAccountBalances;
        accountBootstrap = await session.execute(accountRequest(bootstrapAccountQuery,
            scope: balances ? 'active' : 'all'));
        if (accountBootstrap.outcome != SaraToolOutcome.success ||
            (!balances && (accountBootstrap.data?['total'] != 1 ||
                accountBootstrap.data?['nextCursor'] != null)) ||
            !await session.validateCurrentSnapshot()) {
          return local('I could not read that account safely. Please try again after your records are ready.');
        }
      }
      turn = SaraToolTurn.start(
          ownerUid: snapshot.ownerUid,
          conversationId: snapshot.conversationId,
          sourceKey: sourceKey,
          snapshotRevision: snapshot.revision,
          asOf: snapshot.asOf,
          initialPrompt: buildPrompt([
            if (bootstrap != null) bootstrapExchange(bootstrap),
            if (accountBootstrap != null) accountExchange(accountBootstrap),
          ]),
          reviewedActionContractVersion: reviewedActionContractVersion,
          requiresGoalRecordRead: requiresGoalRecordRead,
          initialRegistry: requiresGoalRecordRead || accountBootstrap != null
              ? session.exportRegistry() : null,
          bootstrapGoalRead: bootstrap?.toJson(),
          bootstrapAccountRead: accountBootstrap?.toJson());
    }
    var current = turn;
    if (current.bootstrapGoalRead != null) results.add(current.bootstrapGoalRead!);
    if (current.bootstrapAccountRead != null) results.add(current.bootstrapAccountRead!);
    final exchanges = <Map<String, dynamic>>[
      if (current.bootstrapGoalRead != null)
        bootstrapExchange(current.bootstrapGoalRead!),
      if (current.bootstrapAccountRead != null)
        accountExchange(current.bootstrapAccountRead!),
    ];
    for (var index = 0; index < SaraToolTurn.maxRounds; index++) {
      if (!session.isCurrent) {
        return local('This conversation changed. Please try again.');
      }
      if (current.rounds.length == index) {
        current = current.appendRound(
            index == 0 ? current.initialPrompt : buildPrompt(exchanges));
        turn = current;
        await persist(current);
      }
      var round = current.rounds[index];
      if (round.rawResponse == null) {
        if (!await session.validateCurrentSnapshot()) {
          return local(
              'Your records changed. Please ask again using the current records.');
        }
        final generated = await generate(
            round.prompt, index == 0 ? sourceKey : '$sourceKey:tool:$index');
        current = current.captureResponse(index,
            requestId: generated.requestId,
            rawResponse: generated.text,
            model: generated.model,
            usage: generated.usage);
        turn = current;
        if (!session.isCurrent) {
          return local('This conversation changed. Please try again.');
        }
        await persist(current);
        round = current.rounds[index];
      }
      if (!await session.validateCurrentSnapshot()) {
        return local(
            'Your records changed. Please ask again using the current records.');
      }
      final response = parse(round.rawResponse!, round.model!,
          round.usage ?? const {}, round.requestId!);
      if (response.toolRequests.isEmpty) {
        if (round.toolResults == null) {
          current = current.captureToolResults(index,
              results: const [], readerRegistry: session.exportRegistry());
          turn = current;
          await persist(current);
        }
        if (!await session.validateCurrentSnapshot()) {
          return local(
              'Your records changed. Please ask again using the current records.');
        }
        return response.withToolHistory(requestIds: ids(), results: results);
      }

      final navigation = response.toolRequests.singleOrNull?.tool ==
          SaraToolName.openAppDestination;
      List<SaraToolResult> currentResults;
      // Reopening the same nonfinancial destination after an interrupted reply
      // is safe only while the exact original intent and snapshot remain bound.
      if (round.toolResults != null && !navigation) {
        currentResults =
            round.toolResults!.map(SaraToolResult.fromJson).toList();
        if (currentResults.length != response.toolRequests.length ||
            !session.restoreRegistry(round.readerRegistry!)) {
          return local(
              'Your saved selection is no longer available. Please choose it again.');
        }
        for (var toolIndex = 0;
            toolIndex < currentResults.length;
            toolIndex++) {
          if (currentResults[toolIndex].requestId !=
                  response.toolRequests[toolIndex].requestId ||
              currentResults[toolIndex].tool !=
                  response.toolRequests[toolIndex].tool) {
            return local(
                'Your saved request could not be restored safely. Please ask again.');
          }
        }
      } else {
        currentResults = [];
        for (final request in response.toolRequests) {
          currentResults.add(await session.execute(request));
          if (!session.isCurrent) {
            return local('This conversation changed. Please try again.');
          }
        }
        if (round.toolResults == null) {
          current = current.captureToolResults(index,
              results: currentResults.map((result) => result.toJson()).toList(),
              readerRegistry: session.exportRegistry());
          turn = current;
          await persist(current);
        }
      }
      results.addAll(currentResults);
      if (navigation) {
        return local(currentResults.single.outcome == SaraToolOutcome.success
            ? 'Opening the requested page.'
            : 'I could not open that page. Please try again.');
      }
      if (currentResults
          .any((result) => result.outcome == SaraToolOutcome.stale)) {
        return local(
            'Your records changed. Please ask again using the current records.');
      }
      exchanges.add({
        'round': index + 1,
        'requests':
            response.toolRequests.map((request) => request.toJson()).toList(),
        'results': currentResults.map((result) => result.toJson()).toList(),
      });
    }
    return local(
        'I could not finish checking all of that in one request. Please ask about one goal or account at a time.');
  }
}
