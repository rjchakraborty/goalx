import '../models/sara_tool_contract.dart';
import 'sara_finance_snapshot.dart';
import 'sara_read_tools.dart';

/// Formats complete read-only answers from the same projection used by tools.
/// The caller must revalidate the snapshot before publishing the reply.
class SaraLocalRecordReply {
  const SaraLocalRecordReply._();

  static final _highestBalanceQuestion = RegExp(
    r'^(?:please\s+)?(?:among (?:my|the) active accounts,\s*which|'
    r'which (?:of my active accounts|active account)) (?:has|holds) the '
    r'(?:highest|largest) (?:recorded )?balance[?!.]?'
    r'(?:\s+give (?:only )?(?:its|the) name(?:,| and)\s+(?:recorded )?balance'
    r'(?<share>,? and (?:its )?(?:percentage|share) of (?:the )?total '
    r'active-account balance(?: rounded to two decimal places)?)?[.!]?)?'
    r'(?:\s+do not change (?:any|my) records[.!]?)?$',
    caseSensitive: false,
  );

  static String? highestAccountBalance({
    required SaraFinanceSnapshot snapshot,
    required String query,
    required bool Function() isCurrent,
    Object? preferredLanguage,
  }) {
    if (preferredLanguage != null &&
        (preferredLanguage is! String ||
            !const {'english', 'en'}.contains(preferredLanguage.trim().toLowerCase()))) {
      return null;
    }
    final match = _highestBalanceQuestion.firstMatch(query.trim());
    if (match == null) return null;
    try {
      if (!isCurrent()) return null;
      final currency = snapshot.preferences['currency'];
      if (currency is! String || !RegExp(r'^[A-Z]{3}$').hasMatch(currency)) {
        return null;
      }
      final reader = SaraReadTools.forSnapshot(snapshot,
          isCurrent: (_) => isCurrent());
      final result = reader.dispatch(SaraToolRequest(
          requestId: 'local_highest_balance', tool: SaraToolName.listAccounts,
          arguments: const {'scope': 'active', 'pageSize': 5}));
      final summary = result.data?['balanceSummary'];
      if (result.outcome != SaraToolOutcome.success || summary is! Map ||
          summary['coversFullFilter'] != true) {
        return null;
      }
      final count = summary['highestBalanceCount'];
      final leaders = summary['highestBalanceAccounts'];
      if (count is! int || leaders is! List || count < leaders.length) return null;
      if (count == 0) {
        return isCurrent() ? 'You have no active accounts recorded.' : null;
      }
      if (leaders.isEmpty) return null;
      final lines = <String>[];
      for (final row in leaders) {
        if (row is! Map || row['name'] is! String ||
            row['nameTruncated'] != false || row['archived'] != false ||
            row['balance'] != summary['highestBalance']) {
          return null;
        }
        final name = (row['name'] as String).trim();
        if (name.isEmpty || RegExp(r'[\x00-\x1f\x7f]').hasMatch(name)) return null;
        final label = name.replaceAllMapped(
            RegExp(r'[\\`*_{}\[\]<>]'), (m) => '\\${m[0]}');
        lines.add('- $label — $currency ${row['balance']}');
      }
      var share = '';
      if (match.namedGroup('share') != null) {
        final total = summary['totalBalance'] as String;
        final percent = _percentage(summary['highestBalance'] as String, total);
        share = percent == null
            ? '\n\nThe total recorded active-account balance is zero, so a '
                'percentage of that total is undefined.'
            : '\n\n${count == 1 ? 'This account represents' : 'Each tied account represents'} '
                '$percent% of the total recorded active-account balance '
                '($currency $total).';
      }
      if (!isCurrent()) return null;
      return '${count == 1 ? 'Highest recorded active-account balance:' : '$count active accounts tie for the highest recorded balance:'}'
          '\n${lines.join('\n')}'
          '${count > leaders.length ? '\nShowing ${leaders.length} of $count tied accounts.' : ''}'
          '$share';
    } catch (_) {
      return null;
    }
  }

  // Canonical tool decimals retain precision through rounding, including ties.
  static String? _percentage(String amount, String total) {
    (BigInt, int) parts(String value) {
      if (!RegExp(r'^-?\d+(?:\.\d+)?$').hasMatch(value)) {
        throw const FormatException('Expected a canonical decimal');
      }
      final split = value.split('.');
      return (BigInt.parse(split.join()), split.length == 1 ? 0 : split[1].length);
    }
    final (a, aScale) = parts(amount);
    final (b, bScale) = parts(total);
    if (b == BigInt.zero) return null;
    final numerator = a.abs() * BigInt.from(10).pow(bScale) * BigInt.from(10000);
    final denominator = b.abs() * BigInt.from(10).pow(aScale);
    final units = (numerator * BigInt.two + denominator) ~/ (denominator * BigInt.two);
    final digits = units.toString().padLeft(3, '0');
    final sign = units != BigInt.zero && a.isNegative != b.isNegative ? '-' : '';
    return '$sign${digits.substring(0, digits.length - 2)}.${digits.substring(digits.length - 2)}';
  }

  static String? accounts({
    required SaraFinanceSnapshot snapshot,
    required String query,
    required bool Function() isCurrent,
  }) {
    if (!RegExp(r'^(?:show(?: me)?|list) (?:my |the )?(?:active )?accounts[.!?]?$',
            caseSensitive: false)
        .hasMatch(query.trim())) return null;
    try {
      if (!isCurrent()) return null;
      final currency = snapshot.preferences['currency'];
      if (currency is! String || !RegExp(r'^[A-Z]{3}$').hasMatch(currency)) {
        return null;
      }
      final reader = SaraReadTools.forSnapshot(snapshot,
          isCurrent: (_) => isCurrent());
      final result = reader.dispatch(SaraToolRequest(
          requestId: 'local_accounts',
          tool: SaraToolName.listAccounts,
          arguments: const {'scope': 'active', 'pageSize': 20}));
      final data = result.data;
      if (result.outcome != SaraToolOutcome.success || data == null ||
          data['nextCursor'] != null) return null;
      final rows = data['items'];
      if (rows is! List || rows.length > 20 ||
          data['total'] != rows.length || data['returnedCount'] != rows.length) {
        return null;
      }
      final lines = <String>[];
      for (final row in rows) {
        if (row is! Map || row['name'] is! String ||
            row['nameTruncated'] != false || row['archived'] != false ||
            row['balance'] is! String) return null;
        final name = (row['name'] as String).trim();
        final balance = double.tryParse(row['balance'] as String);
        if (name.isEmpty || RegExp(r'[\x00-\x1f\x7f]').hasMatch(name) ||
            balance == null || !balance.isFinite) return null;
        final label = name.replaceAllMapped(
            RegExp(r'[\\`*_{}\[\]<>]'), (match) => '\\${match[0]}');
        lines.add('- $label — $currency ${row['balance']}');
      }
      if (!isCurrent()) return null;
      return rows.isEmpty
          ? 'You have no active accounts recorded.'
          : 'Your recorded active accounts:\n${lines.join('\n')}';
    } catch (_) {
      return null;
    }
  }

  static String? accountHistory({
    required SaraFinanceSnapshot snapshot,
    required String query,
    required bool Function() isCurrent,
  }) {
    try {
      if (!isCurrent()) return null;
      final currency = snapshot.preferences['currency'];
      if (currency is! String || !RegExp(r'^[A-Z]{3}$').hasMatch(currency)) {
        return null;
      }
      final matches = snapshot.accounts.where((account) {
        final name = account.name.trim();
        return account.deletedAt == null &&
            name.isNotEmpty &&
            RegExp(
                    r'(^|[^\p{L}\p{N}_])' +
                        RegExp.escape(name) +
                        r'($|[^\p{L}\p{N}_])',
                    caseSensitive: false,
                    unicode: true)
                .hasMatch(query);
      }).toList(growable: false);
      if (matches.length != 1 || matches.single.archived) return null;
      final account = matches.single;
      final name = account.name.trim();
      if (name.length > 200 || RegExp(r'[\x00-\x1f\x7f]').hasMatch(name)) {
        return null;
      }
      final question = RegExp(
        r'''^(?:show(?: me)?|list) (?:the )?(?:recorded )?(?:transaction history|transaction activity|transactions|account activity|activity) (?:of|for) (?:my )?(?:account (?:named )?)?["“]?''' +
            RegExp.escape(name) +
            r'''["”]?[?.!]?(?<balanceNote>\s+distinguish (?:its|the) opening balance from transactions[.!]?)?(?:\s+do not (?:change any records|create or change anything)[.!]?)?$''',
        caseSensitive: false,
      );
      final match = question.firstMatch(query.trim());
      if (match == null) return null;

      // This reader is private to the local reply. It cannot consume the live
      // tool session's operation budget or change its reference/page registry.
      final reader =
          SaraReadTools.forSnapshot(snapshot, isCurrent: (_) => isCurrent());
      final lookup = reader.dispatch(SaraToolRequest(
        requestId: 'local_history_account',
        tool: SaraToolName.listAccounts,
        arguments: {'scope': 'all', 'query': name, 'pageSize': 50},
      ));
      if (lookup.outcome != SaraToolOutcome.success) return null;
      final accounts = (lookup.data?['items'] as List?)
          ?.where((item) =>
              item is Map &&
              item['name'] == account.name &&
              item['nameTruncated'] == false)
          .toList();
      if (accounts == null || accounts.length != 1) return null;
      final reference = accounts.single['accountRef'];
      if (reference is! String ||
          reader.resolveReference(reference, kind: 'account')?.uuid !=
              account.uuid) {
        return null;
      }
      final activity = reader.dispatch(SaraToolRequest(
        requestId: 'local_history_rows',
        tool: SaraToolName.listAccountActivity,
        arguments: {'accountRef': reference, 'pageSize': 20, 'type': 'all'},
      ));
      final data = activity.data;
      if (activity.outcome != SaraToolOutcome.success ||
          data == null ||
          data['nextCursor'] != null ||
          data['basis'] != 'recordedTransactions') {
        return null; // Larger/filtered histories retain the existing paged flow.
      }
      final rows = data['items'];
      if (rows is! List ||
          data['total'] != rows.length ||
          data['returnedCount'] != rows.length ||
          rows.length > 20) {
        return null;
      }
      final label = name.replaceAllMapped(
          RegExp(r'[\\`*_{}\[\]<>]'), (match) => '\\${match[0]}');
      final lines = <String>[];
      for (final row in rows) {
        if (row is! Map ||
            !const ['credit', 'debit'].contains(row['type']) ||
            row['amount'] is! String ||
            row['date'] is! String) {
          return null;
        }
        final amount = double.tryParse(row['amount'] as String);
        if (amount == null || !amount.isFinite || amount <= 0) return null;
        lines.add(
            '- ${row['date']} — ${row['type'] == 'credit' ? 'Credit' : 'Debit'} '
            '$currency ${row['amount']}'
            '${row['futureRecorded'] == true ? ' (future recorded)' : ''}');
      }
      if (!isCurrent()) return null;
      final balanceNote = match.namedGroup('balanceNote') == null
          ? ''
          : ' Opening balances and balance corrections are separate from '
              'recorded transactions.';
      return rows.isEmpty
          ? '$label has no recorded transactions.$balanceNote'
          : 'Recorded transactions for $label:\n${lines.join('\n')}'
              '${balanceNote.isEmpty ? '' : '\n\n${balanceNote.trimLeft()}'}';
    } catch (_) {
      return null;
    }
  }
}
