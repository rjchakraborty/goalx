import 'dart:convert';

/// Shipped product documentation, independent of user records and tool authority.
class SaraAppHelp {
  static const version = '2026-10-21.1';
  static const _documents = <_HelpDocument>[
    _HelpDocument('record-keeping', 'Manual records',
        'bank connect transfer automatic money payment debit',
        'GoalX records savings and financial activity manually. It does not connect to banks, transfer money or make automatic payments.'),
    _HelpDocument('currency', 'Display currency',
        'currency currencies rupee dollar usd inr convert exchange',
        'Settings lets you choose the display currency. This changes the display preference; existing nominal amounts are not converted using exchange rates.'),
    _HelpDocument('notifications', 'Reminders and device permission',
        'notification notifications reminder reminders alert alerts permission muted',
        'Settings contains Enable notifications, Goal reminders and Milestone alerts. Device permission is separate from the saved preference. Reminders need both permission and enabled app settings. A goal can also mute its reminders.', mobileOnly: true),
    _HelpDocument('notifications-web', 'Web notification availability',
        'notification notifications reminder reminders alert alerts permission muted',
        'GoalX notifications are unavailable on web. Use the mobile app and its device notification permission for reminders.', webOnly: true),
    _HelpDocument('suggestions', 'Smart suggestions',
        'smart suggestions suggestion credits allowance',
        'Settings contains Smart suggestions for on-device follow-up suggestions. Suggestions run locally on your device without cloud servers or AI credits. You can turn them off anytime in Settings.'),
    _HelpDocument('account-archive', 'Accounts with activity',
        'account accounts archive archived delete remove restore',
        'An account with linked activity cannot be deleted. Archive it to remove it from active use while preserving its history. An archived account can be restored to active use.'),
    _HelpDocument('goal-schedule', 'Future recurring plans',
        'recurring future schedule cycle cycles contribution step growth edit',
        'A pristine, unfunded future recurring plan can be edited without skipping its first cycle. Funded or due cycles retain their resolution safeguards. Review the first date, remaining count and growth rule before applying an edit.'),
    _HelpDocument('review', 'Review before saving',
        'review apply save saved confirmation undo proposal',
        'Sara proposals require Review & Apply. A proposal or a reply is not proof that a change was saved. If a save is interrupted, its original operation must be reconciled before retrying.'),
    _HelpDocument('navigation', 'Find records from chat',
        'where find view show activity history goals accounts navigate page',
        'Ask Sara to list goals or accounts, inspect a selected record and its activity, or open its page. Similar names require a choice. A limited results page does not imply other records are absent.'),
  ];

  static List<Map<String, String>> retrieve(String query, {required bool isWeb}) {
    final terms = _tokens(query);
    if (!terms.any(const {'how', 'what', 'where', 'why', 'can', 'help',
      'explain', 'does', 'do', 'is', 'are',
      'kya', 'kaise', 'kyun', 'kyu', 'samjhao', 'batao'}.contains)) {
      return const [];
    }
    final scored = <(_HelpDocument, int)>[];
    for (final document in _documents) {
      if (isWeb && document.mobileOnly || !isWeb && document.webOnly) continue;
      final keywords = _tokens(document.keywords);
      final score = terms.intersection(keywords).length;
      if (score > 0) scored.add((document, score));
    }
    scored.sort((a, b) {
      final byScore = b.$2.compareTo(a.$2);
      return byScore == 0 ? a.$1.id.compareTo(b.$1.id) : byScore;
    });
    final results = <Map<String, String>>[];
    for (final (document, _) in scored.take(2)) {
      final row = {'source': 'goalx-help/${document.id}@$version',
        'title': document.title, 'text': document.text};
      if (utf8.encode(jsonEncode([...results, row])).length > 1100) break;
      results.add(Map.unmodifiable(row));
    }
    return List.unmodifiable(results);
  }

  static Set<String> _tokens(String input) => RegExp(r'[a-z0-9]+')
      .allMatches(input.toLowerCase()).map((match) => match.group(0)!).toSet();
}

class _HelpDocument {
  const _HelpDocument(this.id, this.title, this.keywords, this.text,
      {this.mobileOnly = false, this.webOnly = false});
  final String id;
  final String title;
  final String keywords;
  final String text;
  final bool mobileOnly;
  final bool webOnly;
}
