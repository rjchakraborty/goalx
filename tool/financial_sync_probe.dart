import 'dart:convert';
import 'dart:io';

import 'package:goal_x/services/financial_sync_operation.dart';

/// Runs the production conflict resolver for the Firestore emulator tests.
/// Native SDK, authentication and installed-app acceptance remain separate.
Future<void> main() async {
  final data = jsonDecode(await stdin.transform(utf8.decoder).join()) as Map;
  final result = FinancialSyncOperation.resolve(data['intent'] as Map,
      ownerUid: data['ownerUid'] as String,
      remoteAccount: Map<String, dynamic>.from(data['remoteAccount']),
      remoteTransaction: data['remoteTransaction'] == null
          ? null
          : Map<String, dynamic>.from(data['remoteTransaction']),
      existingEvent: data['existingEvent'] == null
          ? null
          : Map<String, dynamic>.from(data['existingEvent']));
  stdout.write(jsonEncode({
    'account': result.account,
    'transaction': result.transaction,
    'event': result.event,
    'alreadyApplied': result.alreadyApplied,
  }));
}
