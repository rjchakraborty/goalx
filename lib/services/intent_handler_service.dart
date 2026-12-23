import 'dart:convert';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:goal_x/modules/backup_restore/backup_restore_manager.dart';
import 'package:goal_x/firebase/firebase_controller.dart';
import 'package:goal_x/services/sync_outbox_service.dart';
import 'package:goal_x/utils/common_utils.dart';
import 'package:goal_x/utils/datetime_utils.dart';
import 'package:universal_io/io.dart';

class IntentHandlerService extends GetxService {
  static const platform = MethodChannel('com.goal.finance/intent_handler');

  static IntentHandlerService get to => Get.find();

  @override
  void onInit() {
    super.onInit();
    if (kIsWeb || !Platform.isAndroid) {
      CommonUtils.printLog('IntentHandlerService is available only on Android');
      return;
    }
    _setupIntentHandler();
  }

  void _setupIntentHandler() {
    platform.setMethodCallHandler(_handleMethodCall);

    // Check for initial intent (app launched via shared file)
    _checkInitialIntent();
  }

  Future<void> _checkInitialIntent() async {
    try {
      final result = await platform.invokeMethod('getInitialIntent');
      if (result != null) {
        await _handleSharedFile(result);
      }
    } catch (e) {
      CommonUtils.printLog('Error checking initial intent: $e');
    }
  }

  Future<dynamic> _handleMethodCall(MethodCall call) async {
    switch (call.method) {
      case 'handleSharedFile':
        await _handleSharedFile(call.arguments);
        break;
      default:
        throw PlatformException(
          code: 'Unimplemented',
          details: 'Method ${call.method} not implemented',
        );
    }
  }

  Future<void> _handleSharedFile(dynamic arguments) async {
    try {
      if (kIsWeb) {
        CommonUtils.printLog('Shared file handling is not supported on web');
        return;
      }
      if (arguments == null || arguments['filePath'] == null) {
        CommonUtils.printLog('No file path in shared intent');
        return;
      }

      final filePath = arguments['filePath'] as String;
      final fileName =
          arguments['fileName'] as String? ?? filePath.split('/').last;

      CommonUtils.printLog('Received shared file: $fileName at $filePath');

      // A cold ACTION_SEND can arrive while SplashScreen still owns '/'.
      // Wait before showing either a review or validation feedback.
      await _waitForReviewRoute();

      // Validate it's a JSON file
      if (!fileName.toLowerCase().endsWith('.json')) {
        CommonUtils.showCommonToast(
          'Invalid File Type',
          'GoalX can only import JSON backup files',
          duration: const Duration(seconds: 3),
        );
        return;
      }

      // Check if file exists and is readable
      final file = File(filePath);
      if (!await file.exists()) {
        CommonUtils.showCommonToast(
          'File Not Found',
          'The shared file could not be accessed',
          duration: const Duration(seconds: 3),
        );
        return;
      }

      // Try to validate it's a backup file
      await _validateAndOfferRestore(filePath, fileName);
    } catch (e) {
      CommonUtils.printLog('Error handling shared file: $e');
      CommonUtils.showCommonToast(
        'Error',
        'Failed to process shared file: ${e.toString()}',
        duration: const Duration(seconds: 4),
      );
    }
  }

  Future<void> _validateAndOfferRestore(
      String filePath, String fileName) async {
    try {
      if (kIsWeb) {
        CommonUtils.printLog(
            'Backup validation via intents is not supported on web');
        return;
      }
      // Read and validate the backup file
      final file = File(filePath);
      final content = await file.readAsString();

      // Basic validation - check if it's valid JSON
      Map<String, dynamic> backupData;
      try {
        backupData = jsonDecode(content);
      } catch (e) {
        CommonUtils.showCommonToast(
          'Invalid Backup File',
          'The shared file is not a valid JSON backup file',
          duration: const Duration(seconds: 3),
        );
        return;
      }

      // Validate backup structure
      if (!_validateBackupStructure(backupData)) {
        CommonUtils.showCommonToast(
          'Invalid Backup Format',
          'This JSON file is not a valid GoalX backup file',
          duration: const Duration(seconds: 4),
        );
        return;
      }

      // Extract backup details for display
      final backupDetails = _extractBackupDetails(backupData, fileName);

      await _showRestoreConfirmationDialog(filePath, fileName, backupDetails);
    } catch (e) {
      CommonUtils.printLog('Error validating shared backup file: $e');
      CommonUtils.showCommonToast(
        'Validation Error',
        'Could not validate the backup file: ${e.toString()}',
        duration: const Duration(seconds: 4),
      );
    }
  }

  Future<void> _waitForReviewRoute() async {
    String? stableRoute;
    var stableChecks = 0;
    for (var attempt = 0; attempt < 100; attempt++) {
      final route = Get.currentRoute;
      final ready = route.isNotEmpty &&
          route != '/' &&
          Get.overlayContext != null &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
      if (ready) {
        stableChecks = route == stableRoute ? stableChecks + 1 : 1;
        stableRoute = route;
        if (stableChecks >= 3) {
          CommonUtils.printLog('Shared backup review ready on $route');
          return;
        }
      } else {
        stableRoute = null;
        stableChecks = 0;
      }
      await Future.delayed(const Duration(milliseconds: 100));
    }
    throw StateError('The app is still opening. Share the backup again.');
  }

  bool _validateBackupStructure(Map<String, dynamic> data) {
    // Check required sections
    if (!data.containsKey('storage') || !data.containsKey('database')) {
      return false;
    }

    // Validate storage section
    final storageSection = data['storage'];
    if (storageSection is! Map) return false;

    // Validate database section
    final dbSection = data['database'];
    if (dbSection is! Map) return false;

    return true;
  }

  Map<String, String> _extractBackupDetails(
      Map<String, dynamic> backupData, String fileName) {
    final details = <String, String>{};

    // Extract basic info
    details['fileName'] = fileName;

    // Extract timestamp if available
    if (backupData.containsKey('timestamp')) {
      try {
        final timestamp = DateTime.parse(backupData['timestamp']);
        details['createdDate'] = DateTimeUtils.formatTargetDate(timestamp);
        details['createdTime'] = DateTimeUtils.formatBackupDateTime(timestamp);
      } catch (e) {
        details['createdDate'] = 'Unknown';
      }
    } else {
      details['createdDate'] = 'Unknown';
    }

    // Extract version
    details['version'] = backupData['version']?.toString() ?? 'Unknown';

    // Count database items
    final database = backupData['database'] as Map<String, dynamic>?;
    if (database != null) {
      final goalsCount = (database['goals'] as List?)?.length ?? 0;
      final archivedGoalsCount =
          (database['archivedGoals'] as List?)?.length ?? 0;
      final accountsCount = (database['accounts'] as List?)?.length ?? 0;
      final transactionsCount =
          (database['transactions'] as List?)?.length ?? 0;

      details['totalGoals'] = '${goalsCount + archivedGoalsCount}';
      details['activeGoals'] = goalsCount.toString();
      details['archivedGoals'] = archivedGoalsCount.toString();
      details['accounts'] = accountsCount.toString();
      details['transactions'] = transactionsCount.toString();
    }

    // Extract currency if available
    final storage = backupData['storage'] as Map<String, dynamic>?;
    if (storage != null && storage['currency'] != null) {
      final currency = storage['currency'] as Map<String, dynamic>;
      details['currency'] = '${currency['name']} (${currency['symbol']})';
    }

    return details;
  }

  Future<void> _showRestoreConfirmationDialog(
      String filePath, String fileName, Map<String, String> details) async {
    final firebaseUser = Get.isRegistered<FirebaseController>()
        ? FirebaseController.to.firebaseUser.value
        : null;
    final authoritativeRestoreUserId =
        firebaseUser != null && !firebaseUser.isAnonymous
            ? firebaseUser.uid
            : null;
    final confirmed = await Get.dialog<bool>(
      AlertDialog(
        title: const Text('Restore Backup?'),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Do you want to restore from this backup file?\n',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              Text(
                authoritativeRestoreUserId == null
                    ? '⚠️ This will replace all current data on this device!\n'
                    : '⚠️ This will replace finance data on this device and in your synced GoalX cloud account when online!\n',
                style: const TextStyle(
                    color: Colors.orange, fontWeight: FontWeight.bold),
              ),
              const Divider(),
              const Text('Backup Details:',
                  style: TextStyle(fontWeight: FontWeight.bold)),
              const SizedBox(height: 8),
              ...details.entries.map(
                (entry) => Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 100,
                        child: Text(
                          '${_formatLabel(entry.key)}:',
                          style: const TextStyle(fontWeight: FontWeight.w500),
                        ),
                      ),
                      Expanded(child: Text(entry.value)),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Get.back(result: false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Get.back(result: true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.orange,
              foregroundColor: Colors.white,
            ),
            child: const Text('Replace & restore'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      await _performRestore(
        filePath,
        authoritativeRestoreUserId: authoritativeRestoreUserId,
      );
    }
  }

  String _formatLabel(String key) {
    switch (key) {
      case 'fileName':
        return 'File Name';
      case 'createdDate':
        return 'Created Date';
      case 'createdTime':
        return 'Created Time';
      case 'version':
        return 'Version';
      case 'totalGoals':
        return 'Total Goals';
      case 'activeGoals':
        return 'Active Goals';
      case 'archivedGoals':
        return 'Archived Goals';
      case 'accounts':
        return 'Accounts';
      case 'transactions':
        return 'Transactions';
      case 'currency':
        return 'Currency';
      default:
        return key;
    }
  }

  Future<void> _performRestore(
    String filePath, {
    String? authoritativeRestoreUserId,
  }) async {
    try {
      // Show loading
      Get.dialog(
        AlertDialog(
          content: Row(
            children: [
              CircularProgressIndicator(
                valueColor: AlwaysStoppedAnimation<Color>(
                  Get.theme.brightness == Brightness.dark
                      ? Colors.lightBlue[300]!
                      : Get.theme.colorScheme.primary,
                ),
              ),
              const SizedBox(width: 16),
              const Text('Restoring backup...'),
            ],
          ),
        ),
        barrierDismissible: false,
      );

      final result = await BackupRestoreManager.instance.restoreBackupResult(
        filePath,
        authoritativeRestoreUserId: authoritativeRestoreUserId,
      );

      // Close loading dialog
      Get.back();

      if (result.financeRestored) {
        bool cloudUpdatePending = authoritativeRestoreUserId != null;
        if (cloudUpdatePending && Get.isRegistered<SyncOutboxService>()) {
          try {
            cloudUpdatePending =
                await SyncOutboxService.to.hasPendingAuthoritativeRestore();
          } catch (e) {
            CommonUtils.printLog('Could not confirm restore sync state: $e');
          }
        }
        if (result.warning != null) {
          CommonUtils.showCommonToast(
            'Restore completed with warnings',
            'Finance data was restored. ${result.warning}${cloudUpdatePending ? ' Cloud update still needs confirmation.' : ''}',
            duration: const Duration(seconds: 6),
          );
        } else {
          CommonUtils.showCommonToast(
            'Restore Successful',
            cloudUpdatePending
                ? 'Restored on this device. The cloud update will retry automatically when online.'
                : authoritativeRestoreUserId == null
                    ? 'Your data has been restored on this device.'
                    : 'Your device and synced cloud finance data now match this backup.',
            duration: const Duration(seconds: 4),
          );
        }

        // Navigate to home or refresh current screen
        Get.offAllNamed('/home');
      } else {
        CommonUtils.showCommonToast(
          'Restore Failed',
          'Could not restore from the backup file',
          duration: const Duration(seconds: 4),
        );
      }
    } catch (e) {
      // Close loading dialog if still open
      if (Get.isDialogOpen ?? false) {
        Get.back();
      }

      CommonUtils.printLog('Error during restore: $e');
      CommonUtils.showCommonToast(
        'Restore Error',
        'An error occurred during restore: ${e.toString()}',
        duration: const Duration(seconds: 4),
      );
    }
  }
}
