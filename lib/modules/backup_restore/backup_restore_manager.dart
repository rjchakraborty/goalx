import 'dart:convert';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:get/get.dart';
import 'package:goal_x/utils/common_utils.dart';
import 'package:path_provider/path_provider.dart';
import 'package:universal_io/io.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/models/goal_occurrence.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/conversation_state.dart';
import 'package:goal_x/models/currency.dart';
import 'package:goal_x/data/local/hive/data_sources/conversation_local_data_source.dart';
import 'package:goal_x/data/local/hive/hive_box_names.dart';
import 'package:goal_x/modules/ai_chatbot/services/conversation_memory_service.dart';
import 'package:hive/hive.dart';
import 'package:goal_x/storage/storage_manager.dart';
import 'package:goal_x/database/DBHelper.dart';
import 'package:goal_x/services/app_refresh_service.dart';
import 'package:goal_x/services/ledger_service.dart';
import 'package:goal_x/services/notification_service.dart';
import 'package:goal_x/services/sync_outbox_service.dart';
import 'helpers/web_backup_helper_stub.dart'
    if (dart.library.html) 'helpers/web_backup_helper_web.dart';

class BackupInfo {
  final String filePath;
  final String fileName;
  final DateTime createdAt;

  BackupInfo({
    required this.filePath,
    required this.fileName,
    required this.createdAt,
  });

  Map<String, dynamic> toJson() => {
        'filePath': filePath,
        'fileName': fileName,
        'createdAt': createdAt.toIso8601String(),
      };

  factory BackupInfo.fromJson(Map<String, dynamic> json) => BackupInfo(
        filePath: json['filePath'],
        fileName: json['fileName'],
        createdAt: DateTime.parse(json['createdAt']),
      );
}

class BackupRestoreResult {
  const BackupRestoreResult({
    required this.financeRestored,
    this.warning,
  });

  final bool financeRestored;
  final String? warning;

  static const failed = BackupRestoreResult(financeRestored: false);
}

class BackupRestoreManager {
  static final BackupRestoreManager instance = BackupRestoreManager._internal();
  BackupRestoreManager._internal() {
    _initializeStorage();
  }

  final StorageManager _storageManager = StorageManager();
  List<BackupInfo> _backupHistory = [];
  bool _initialized = false;

  // Generate a user-friendly, chronological filename for backups
  String _generateBackupFileName(String prefix) {
    final now = DateTime.now();
    return '${prefix}_${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}_${now.hour.toString().padLeft(2, '0')}-${now.minute.toString().padLeft(2, '0')}-${now.second.toString().padLeft(2, '0')}.json';
  }

  // Get the list of backup file information
  List<BackupInfo> get backupHistory => List.from(_backupHistory);

  // Check if we can access storage for backup creation (only needed for writing to Downloads)
  Future<bool> checkStoragePermissionsForBackup() async {
    if (!Platform.isAndroid) return true;

    try {
      // For backup creation, we need to write to Downloads folder
      // Test if we can write to the downloads directory
      final downloadsPath = await _getDownloadsPath();
      final testFile = File('$downloadsPath/.goalx_write_test');

      try {
        await testFile.writeAsString('test');
        await testFile.delete();
        return true;
      } catch (e) {
        CommonUtils.printLog('Cannot write to downloads directory: $e');
        return false;
      }
    } catch (e) {
      CommonUtils.printLog('Error checking write access: $e');
      return false;
    }
  }

  // For file restoration, we don't need any special permissions
  // The file picker uses Storage Access Framework which handles permissions
  Future<bool> checkStoragePermissionsForRestore() async {
    // File picker doesn't require any special permissions on modern Android
    // It uses Storage Access Framework (SAF) which handles file access
    return true;
  }

  // Initialize storage and load backup history
  Future<void> _initializeStorage() async {
    try {
      await _loadBackupHistory();
      _initialized = true;
      CommonUtils.printLog(
          'Backup manager initialized. Found ${_backupHistory.length} backups.');
    } catch (e) {
      CommonUtils.printLog('Error initializing backup storage: $e');
    }
  }

  // Get the most recent backup if available
  BackupInfo? getLastBackup() {
    if (_backupHistory.isEmpty) return null;
    return _backupHistory.first; // Already sorted with newest first
  }

  // Initialize by loading backup history
  Future<void> _loadBackupHistory() async {
    try {
      CommonUtils.printLog('Loading backup history...');
      final historyData = _storageManager.getBackupHistory();

      if (historyData.isEmpty) {
        CommonUtils.printLog('No backup history found');
        _backupHistory = [];
        return;
      }

      List<BackupInfo> loadedBackups = [];
      for (var item in historyData) {
        try {
          final backupInfo = BackupInfo.fromJson(item);
          loadedBackups.add(backupInfo);
        } catch (e) {
          CommonUtils.printLog('Error parsing backup entry: $e');
        }
      }

      _backupHistory = loadedBackups;

      // Validate that the files still exist
      _backupHistory = await _validateBackupFiles(_backupHistory);
      CommonUtils.printLog('Loaded ${_backupHistory.length} valid backups');
    } catch (e) {
      CommonUtils.printLog('Error loading backup history: $e');
      _backupHistory = [];
    }
  }

  // Force a refresh of the backup history (useful for UI updates)
  Future<List<BackupInfo>> refreshBackupHistory() async {
    await _loadBackupHistory();
    return backupHistory;
  }

  // Save the current backup history to persistent storage
  Future<void> _saveBackupHistory() async {
    try {
      final List<Map<String, dynamic>> jsonList =
          _backupHistory.map((info) => info.toJson()).toList();
      CommonUtils.printLog('Saving ${jsonList.length} backups to history');
      await _storageManager.saveBackupHistory(jsonList);
    } catch (e) {
      CommonUtils.printLog('Error saving backup history: $e');
    }
  }

  // Add a backup file to history
  Future<void> _addBackupToHistory(String filePath) async {
    try {
      final fileName = filePath.split('/').last;
      final backupInfo = BackupInfo(
        filePath: filePath,
        fileName: fileName,
        createdAt: DateTime.now(),
      );

      // Remove any existing backup with the same path
      _backupHistory.removeWhere((backup) => backup.filePath == filePath);
      _backupHistory.add(backupInfo);

      // Sort backups by creation date (newest first)
      _backupHistory.sort((a, b) => b.createdAt.compareTo(a.createdAt));

      // Keep only the last 10 backups in history
      if (_backupHistory.length > 10) {
        _backupHistory = _backupHistory.sublist(0, 10);
      }

      await _saveBackupHistory();
      CommonUtils.printLog('Added backup to history: $fileName');
    } catch (e) {
      CommonUtils.printLog('Error adding backup to history: $e');
    }
  }

  // Remove a backup from history
  Future<void> removeBackup(String filePath) async {
    try {
      if (!kIsWeb) {
        // Remove from file system
        final file = File(filePath);
        if (await file.exists()) {
          await file.delete();
        }
      }

      // Remove from history
      _backupHistory.removeWhere((backup) => backup.filePath == filePath);
      await _saveBackupHistory();
    } catch (e) {
      CommonUtils.printLog('Error removing backup: $e');
    }
  }

  // Filter out backup files that no longer exist. iOS may move the app's
  // Documents directory to a new container after an app update.
  Future<List<BackupInfo>> _validateBackupFiles(
      List<BackupInfo> backups) async {
    if (kIsWeb) {
      return backups;
    }
    final validBackups = <BackupInfo>[];
    String? documentsPath;
    if (Platform.isIOS) {
      try {
        documentsPath = (await getApplicationDocumentsDirectory()).path;
      } catch (e) {
        CommonUtils.printLog('Cannot locate iOS backup directory: $e');
      }
    }
    final nameCounts = <String, int>{};
    for (final backup in backups) {
      nameCounts.update(backup.fileName, (count) => count + 1,
          ifAbsent: () => 1);
    }
    final claimedPaths = backups.map((backup) => backup.filePath).toSet();

    for (final backup in backups) {
      try {
        final file = File(backup.filePath);
        if (await file.exists()) {
          validBackups.add(backup);
          continue;
        }
        if (documentsPath != null && nameCounts[backup.fileName] == 1) {
          final moved =
              await _recoverMovedIosBackup(backup, documentsPath, claimedPaths);
          if (moved != null) {
            validBackups.add(moved);
            claimedPaths.add(moved.filePath);
          }
        }
      } catch (e) {
        CommonUtils.printLog(
            'Error validating backup file: ${backup.filePath}, $e');
      }
    }

    // Keep the legacy record unchanged in storage. It can be recovered again
    // on the next launch without racing a concurrent backup-history write.
    return validBackups;
  }

  Future<BackupInfo?> _recoverMovedIosBackup(
      BackupInfo backup, String documentsPath, Set<String> claimedPaths) async {
    final fileName = backup.fileName;
    if (!RegExp(r'^goalx_backup_\d{4}-\d{2}-\d{2}_\d{2}-\d{2}-\d{2}\.json$')
        .hasMatch(fileName)) {
      return null;
    }
    final oldFile = File(backup.filePath);
    if (oldFile.uri.pathSegments.last != fileName) return null;

    final containerPattern = RegExp(
        r'^(.*/Containers/Data/Application/)[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}/Documents$');
    final oldContainer = containerPattern.firstMatch(oldFile.parent.path);
    final currentContainer = containerPattern.firstMatch(documentsPath);
    if (oldContainer == null ||
        currentContainer == null ||
        oldContainer.group(1) != currentContainer.group(1) ||
        oldFile.parent.path == documentsPath) {
      return null;
    }

    final currentPath = '$documentsPath/$fileName';
    if (claimedPaths.contains(currentPath) ||
        await FileSystemEntity.type(currentPath, followLinks: false) !=
            FileSystemEntityType.file) {
      return null;
    }
    final currentFile = File(currentPath);
    final size = await currentFile.length();
    if (size == 0 || size > 10 * 1024 * 1024) return null;
    final contents = jsonDecode(await currentFile.readAsString());
    if (contents is! Map<String, dynamic> || !_validateBackupData(contents)) {
      return null;
    }
    // An old absolute path alone cannot identify a same-named file. Locally
    // created backups record their creation time in the JSON payload.
    final backupTime = DateTime.tryParse('${contents['timestamp']}');
    if (backupTime == null ||
        backupTime.difference(backup.createdAt).abs() >
            const Duration(minutes: 1)) {
      return null;
    }
    return BackupInfo(
        filePath: currentPath, fileName: fileName, createdAt: backup.createdAt);
  }

  // Create a backup JSON file and return its path.
  Future<String> createBackup() async {
    try {
      // Ensure we're initialized
      if (!_initialized) {
        await _initializeStorage();
      }
      await _settleLedgerBeforeBackupBoundary();

      // Check if we can write to storage for Android backup creation
      if (Platform.isAndroid) {
        final hasWriteAccess = await checkStoragePermissionsForBackup();
        if (!hasWriteAccess) {
          throw Exception(
              'Cannot write to Downloads folder. Backup will be saved to app documents directory instead (may not be visible to file pickers).');
        }
      }

      // Fetch all data from storage manager
      final currency = _storageManager.getCurrency();
      final storageData = _storageManager.getAllStorageData();

      // Fetch all database entities
      final goals = await DBHelper.mInstance.getAllGoals();
      final archivedGoals = await DBHelper.mInstance.getAllArchivedGoals();
      final accounts = await DBHelper.mInstance.getAllAccounts();
      final transactions = await DBHelper.mInstance.fetchTransactions();
      final includedAccountUuids =
          accounts.map((account) => account.uuid).toSet();
      final balanceEvents = (await DBHelper.mInstance.getAccountBalanceEvents())
          .where((event) => includedAccountUuids.contains(event['accountUuid']))
          .toList(growable: false);
      final includedGoalUuids = {
        ...goals.map((goal) => goal.uuid),
        ...archivedGoals.map((goal) => goal.uuid),
      };
      final goalOccurrences =
          (await DBHelper.mInstance.getAllGoalOccurrences(includeDeleted: true))
              .where((occurrence) =>
                  occurrence.deletedAt == null &&
                  includedGoalUuids.contains(occurrence.goalUuid))
              .toList(growable: false);

      final conversationsPayload = await _exportLocalConversations();

      final backupData = {
        'version': 5,
        'timestamp': DateTime.now().toIso8601String(),
        'storage': {
          'currency': currency.toJson(),
          'preferences': storageData,
        },
        'database': {
          'goals': goals.map((g) => g.toJson()).toList(),
          'archivedGoals': archivedGoals.map((g) => g.toJson()).toList(),
          'accounts': accounts.map((a) => a.toJson()).toList(),
          'transactions': transactions.map((t) => t.toJson()).toList(),
          'accountBalanceEvents': balanceEvents,
          'goalOccurrences':
              goalOccurrences.map((item) => item.toJson()).toList(),
          if (conversationsPayload.isNotEmpty)
            'conversations': conversationsPayload,
        }
      };

      final jsonString = jsonEncode(backupData);

      if (kIsWeb) {
        final fileName = _generateBackupFileName('goalx_backup');
        await WebBackupHelper.triggerDownload(fileName, jsonString);
        final pseudoPath = 'web-download://$fileName';
        await _addBackupToHistory(pseudoPath);
        return pseudoPath;
      }

      // Get the appropriate directory path based on permissions
      String savePath;
      String filePath;

      if (Platform.isAndroid) {
        // For Android, try to save to public Downloads folder for better file picker compatibility
        savePath = await _getDownloadsPath();
        final fileName = _generateBackupFileName('goalx_backup');
        filePath = '$savePath/$fileName';

        // Create the directory if it doesn't exist
        final directory = Directory(savePath);
        if (!await directory.exists()) {
          await directory.create(recursive: true);
        }

        // Log where the file is being saved for debugging
        if (savePath.contains('/Android/data/')) {
          CommonUtils.printLog(
              'WARNING: Saving to app-private directory. File may not be visible in file pickers.');
        } else {
          CommonUtils.printLog(
              'Saving to public Downloads directory for file picker compatibility.');
        }

        // Write the backup file
        final file = File(filePath);
        await file.writeAsString(jsonString);

        // Verify the file was created successfully
        if (!await file.exists()) {
          throw Exception('Failed to create backup file at $filePath');
        }

        final fileSize = await file.length();
        CommonUtils.printLog('Backup created successfully at: $filePath');
        CommonUtils.printLog('File size: $fileSize bytes');

        // Verify the file is readable
        try {
          final testRead = await file.readAsString();
          if (testRead.length != jsonString.length) {
            CommonUtils.printLog(
                'Warning: File read test failed - size mismatch');
          } else {
            CommonUtils.printLog(
                'File read test passed - backup is accessible');
          }
        } catch (e) {
          CommonUtils.printLog('Warning: File read test failed: $e');
        }

        // Try to make file readable by other apps by setting proper permissions
        try {
          await Process.run('chmod', ['644', filePath]);
          CommonUtils.printLog('File permissions set to 644');
        } catch (e) {
          CommonUtils.printLog(
              'Could not set file permissions (this is normal on modern Android): $e');
          // This is not critical, continue anyway
        }

        // On Android, also try to trigger media scanner to make file visible
        if (Platform.isAndroid) {
          try {
            // This might help make the file visible to other apps
            await Process.run('am', [
              'broadcast',
              '-a',
              'android.intent.action.MEDIA_SCANNER_SCAN_FILE',
              '-d',
              'file://$filePath'
            ]);
            CommonUtils.printLog('Media scanner triggered for backup file');
          } catch (e) {
            CommonUtils.printLog('Could not trigger media scanner: $e');
          }
        }
      } else {
        // For other platforms, use documents directory
        final docsDir = await getApplicationDocumentsDirectory();
        savePath = docsDir.path;
        final fileName = _generateBackupFileName('goalx_backup');
        filePath = '$savePath/$fileName';

        final file = File(filePath);
        await file.writeAsString(jsonString);
      }

      // Add to backup history
      await _addBackupToHistory(filePath);

      // Force a refresh of the backup history to ensure it's properly loaded
      await refreshBackupHistory();

      return filePath;
    } catch (e) {
      CommonUtils.printLog('Error in createBackup: $e');
      throw Exception('Failed to create backup: $e');
    }
  }

  // Get public downloads directory path (the one accessible by file pickers)
  Future<String> _getDownloadsPath() async {
    if (Platform.isAndroid) {
      // Try to find the public Downloads directory that's accessible by file pickers
      final List<String> publicDownloadsPaths = [
        '/storage/emulated/0/Download',
        '/storage/emulated/0/Downloads',
      ];

      for (String path in publicDownloadsPaths) {
        final directory = Directory(path);
        if (await directory.exists()) {
          try {
            // Test if we can write to this directory
            final testFile = File('$path/.goalx_write_test');
            await testFile.writeAsString('test');
            await testFile.delete();
            CommonUtils.printLog('Using public Downloads directory: $path');
            return path;
          } catch (e) {
            CommonUtils.printLog('Cannot write to public downloads $path: $e');
            continue;
          }
        }
      }

      // If we can't access public Downloads, try path_provider's getDownloadsDirectory
      try {
        final directory = await getDownloadsDirectory();
        if (directory != null && await directory.exists()) {
          // Test write access
          try {
            final testFile = File('${directory.path}/.goalx_write_test');
            await testFile.writeAsString('test');
            await testFile.delete();
            CommonUtils.printLog(
                'Using path_provider Downloads directory: ${directory.path}');
            return directory.path;
          } catch (e) {
            CommonUtils.printLog(
                'Cannot write to path_provider downloads directory: $e');
          }
        }
      } catch (e) {
        CommonUtils.printLog(
            'Error getting downloads directory from path_provider: $e');
      }

      // Try to navigate from external storage to public Downloads
      try {
        final externalDir = await getExternalStorageDirectory();
        if (externalDir != null) {
          // External dir is usually /storage/emulated/0/Android/data/package/files
          // We need to navigate to /storage/emulated/0/Download
          String externalPath = externalDir.path;

          // Find the base storage path (usually /storage/emulated/0)
          if (externalPath.contains('/Android/')) {
            String basePath = externalPath.split('/Android/')[0];

            for (String downloadFolder in ['Download', 'Downloads']) {
              String publicDownloadPath = '$basePath/$downloadFolder';
              final downloadDir = Directory(publicDownloadPath);

              if (await downloadDir.exists()) {
                try {
                  // Test if we can write to this directory
                  final testFile =
                      File('$publicDownloadPath/.goalx_write_test');
                  await testFile.writeAsString('test');
                  await testFile.delete();
                  CommonUtils.printLog(
                      'Found public Downloads via external storage: $publicDownloadPath');
                  return publicDownloadPath;
                } catch (e) {
                  CommonUtils.printLog(
                      'Cannot write to derived downloads path $publicDownloadPath: $e');
                  continue;
                }
              }
            }
          }
        }
      } catch (e) {
        CommonUtils.printLog(
            'Error navigating from external storage to Downloads: $e');
      }

      // If all else fails, warn user and use app documents directory
      CommonUtils.printLog(
          'WARNING: Cannot access public Downloads directory. Using app documents directory.');
      CommonUtils.printLog(
          'Files saved here may not be visible to file pickers.');

      final docsDir = await getApplicationDocumentsDirectory();
      return docsDir.path;
    } else {
      // For iOS and other platforms, use documents directory
      final directory = await getApplicationDocumentsDirectory();
      return directory.path;
    }
  }

  // Restore backup from the given file path.
  Future<bool> restoreBackup(
    String filePath, {
    String? authoritativeRestoreUserId,
  }) async =>
      (await restoreBackupResult(
        filePath,
        authoritativeRestoreUserId: authoritativeRestoreUserId,
      ))
          .financeRestored;

  Future<BackupRestoreResult> restoreBackupResult(
    String filePath, {
    String? authoritativeRestoreUserId,
  }) async {
    if (kIsWeb) {
      throw Exception('Use restoreBackupFromContent when running on web.');
    }
    try {
      final file = File(filePath);
      if (!await file.exists()) {
        throw Exception('Backup file does not exist');
      }

      final jsonString = await file.readAsString();
      return await _restoreFromJson(
        jsonString,
        authoritativeRestoreUserId: authoritativeRestoreUserId,
      );
    } catch (e) {
      CommonUtils.printLog('Restore error: $e');
      return BackupRestoreResult.failed;
    }
  }

  Future<bool> restoreBackupFromContent(
    String jsonString, {
    String? authoritativeRestoreUserId,
  }) async =>
      (await restoreBackupFromContentResult(
        jsonString,
        authoritativeRestoreUserId: authoritativeRestoreUserId,
      ))
          .financeRestored;

  Future<BackupRestoreResult> restoreBackupFromContentResult(
    String jsonString, {
    String? authoritativeRestoreUserId,
  }) async {
    return _restoreFromJson(
      jsonString,
      authoritativeRestoreUserId: authoritativeRestoreUserId,
    );
  }

  Future<BackupRestoreResult> _restoreFromJson(
    String jsonString, {
    String? authoritativeRestoreUserId,
  }) async {
    var financeCommitted = false;
    try {
      final backupData = jsonDecode(jsonString);

      // Validate backup structure
      if (!_validateBackupData(backupData)) {
        throw Exception('Invalid backup file format');
      }

      try {
        if (authoritativeRestoreUserId != null &&
            Get.isRegistered<SyncOutboxService>()) {
          // Wait for any in-flight drain before replacing its backing boxes.
          await SyncOutboxService.to.drain();
        }
        await _settleLedgerBeforeBackupBoundary();
        final backupVersion = backupData['version'] as int;
        if (backupVersion < 4) {
          final localOccurrences =
              await DBHelper.mInstance.getAllGoalOccurrences(
            includeDeleted: true,
          );
          final localBalanceEvents =
              await DBHelper.mInstance.getAccountBalanceEventsForSync();
          if (localOccurrences.isNotEmpty || localBalanceEvents.isNotEmpty) {
            throw Exception(
                'This older backup cannot preserve current account or recurring-cycle history. Export the current data before restoring it.');
          }
        }
        final storageSection = backupData['storage'];

        // Restore database entities before preferences so a failed data restore
        // cannot leave the app with a partially replaced configuration.
        final dbSection = backupData['database'];
        if (dbSection != null) {
          // Convert database entities
          final goals = dbSection['goals'] != null
              ? (dbSection['goals'] as List).map((g) {
                  // Force ID to 0 for new inserts to avoid sequence errors
                  g['id'] = 0;
                  return SavingsGoal.fromJson(g);
                }).toList()
              : <SavingsGoal>[];

          final archivedGoals = dbSection['archivedGoals'] != null
              ? (dbSection['archivedGoals'] as List).map((g) {
                  // Force ID to 0 for new inserts to avoid sequence errors
                  g['id'] = 0;
                  return SavingsGoal.fromJson(g);
                }).toList()
              : <SavingsGoal>[];

          final allGoals = [...goals, ...archivedGoals];

          final accounts = dbSection['accounts'] != null
              ? (dbSection['accounts'] as List).map((a) {
                  // Force ID to 0 for new inserts to avoid sequence errors
                  a['id'] = 0;
                  return Account.fromJson(a);
                }).toList()
              : <Account>[];

          final transactions = dbSection['transactions'] != null
              ? (dbSection['transactions'] as List).map((t) {
                  // Force ID to 0 for new inserts to avoid sequence errors
                  t['id'] = 0;
                  return AccountTransaction.fromJson(t);
                }).toList()
              : <AccountTransaction>[];

          final balanceEvents = dbSection['accountBalanceEvents'] is List
              ? (dbSection['accountBalanceEvents'] as List)
                  .map((event) => Map<String, dynamic>.from(event as Map))
                  .toList()
              : <Map<String, dynamic>>[];
          final goalOccurrences = dbSection['goalOccurrences'] is List
              ? (dbSection['goalOccurrences'] as List)
                  .map((item) => GoalOccurrence.fromJson(
                      Map<String, dynamic>.from(item as Map)))
                  .toList()
              : <GoalOccurrence>[];

          // Batch save all entities
          final success = await DBHelper.mInstance.restoreBackupData(
            allGoals,
            accounts,
            transactions,
            balanceEvents: balanceEvents,
            goalOccurrences: goalOccurrences,
            authoritativeRestoreUserId: authoritativeRestoreUserId,
          );

          if (!success) {
            throw Exception('Failed to save restored data');
          }
          financeCommitted = true;
        } else {
          throw Exception('No database section in backup');
        }

        final warnings = <String>[];
        try {
          final rawConvs = dbSection['conversations'];
          if (rawConvs is List && rawConvs.isNotEmpty) {
            await _restoreLocalConversations(rawConvs);
          }
        } catch (e) {
          CommonUtils.printLog(
              'Conversations after finance restore failed: $e');
          warnings.add('Some saved Sara chats could not be restored.');
        }

        try {
          if (storageSection != null) {
            if (storageSection['currency'] != null) {
              final currency = Currency.fromJson(storageSection['currency']);
              await _storageManager.restoreCurrency(currency);
            }
            if (storageSection['preferences'] is Map) {
              await _storageManager
                  .restorePreferences(storageSection['preferences']);
            }
          }
        } catch (e) {
          CommonUtils.printLog('Preferences after finance restore failed: $e');
          warnings
              .add('Some settings may not have been saved. Review Settings.');
        }

        // Trigger app-wide data refresh after successful restoration
        try {
          if (Get.isRegistered<AppRefreshService>()) {
            await AppRefreshService.to.triggerCompleteRefresh(
              reason: 'Backup restoration completed',
            );
          } else {
            CommonUtils.printLog(
                'AppRefreshService not registered, skipping app refresh');
          }
        } catch (e) {
          CommonUtils.printLog('App refresh after finance restore failed: $e');
          warnings.add('Restart the app to refresh restored data.');
        }

        if (Get.isRegistered<NotificationService>()) {
          try {
            await NotificationService.to.rescheduleAllGoalReminders();
          } catch (e) {
            CommonUtils.printLog(
              'Goal reminder reconciliation after restore failed: $e',
            );
            warnings.add('Reminder settings may need to be checked.');
          }
        }

        if (authoritativeRestoreUserId != null &&
            Get.isRegistered<SyncOutboxService>()) {
          // Failure is intentionally represented by the durable marker still
          // being present; the local restore itself remains successful.
          try {
            await SyncOutboxService.to.drain();
          } catch (e) {
            CommonUtils.printLog('Cloud sync after finance restore failed: $e');
            warnings
                .add('The cloud update is pending; retry sync when online.');
          }
        }

        return BackupRestoreResult(
          financeRestored: true,
          warning: warnings.isEmpty ? null : warnings.join(' '),
        );
      } catch (e) {
        throw Exception('Failed to restore: $e');
      }
    } catch (e) {
      CommonUtils.printLog('Restore error: $e');
      if (financeCommitted) {
        return const BackupRestoreResult(
          financeRestored: true,
          warning:
              'Some settings or refresh steps may not have finished. Review Settings and restart the app.',
        );
      }
      return BackupRestoreResult.failed;
    }
  }

  Future<void> _settleLedgerBeforeBackupBoundary() async {
    if (Get.isRegistered<LedgerService>()) {
      await LedgerService.to.recoverPendingMutations();
    }
    if ((await DBHelper.mInstance.getLedgerMutations()).isNotEmpty) {
      throw StateError(
        'A financial update is still being recovered. Try again shortly.',
      );
    }
  }

  // Validate the backup data format
  bool _validateBackupData(Map<String, dynamic> data) {
    final version = data['version'];
    if (version is! int || version < 1 || version > 5) return false;
    // Check required sections
    if (!data.containsKey('storage') || !data.containsKey('database')) {
      return false;
    }

    // Validate storage section
    final storageSection = data['storage'];
    if (storageSection is! Map) return false;
    if (version >= 4 &&
        (data['timestamp'] is! String ||
            DateTime.tryParse(data['timestamp']) == null ||
            storageSection['currency'] is! Map ||
            storageSection['preferences'] is! Map)) {
      return false;
    }

    // Validate currency if present
    if (storageSection.containsKey('currency')) {
      try {
        Currency.fromJson(storageSection['currency']);
      } catch (e) {
        return false;
      }
    }

    // Validate database section
    final dbSection = data['database'];
    if (dbSection is! Map) return false;
    const requiredFields = [
      'goals',
      'archivedGoals',
      'accounts',
      'transactions',
    ];
    if (requiredFields.any((field) => dbSection[field] is! List)) {
      return false;
    }
    if (version >= 4 &&
        (dbSection['accountBalanceEvents'] is! List ||
            dbSection['goalOccurrences'] is! List)) {
      return false;
    }

    // Check entity lists are valid if they exist
    if (dbSection.containsKey('goals') && dbSection['goals'] is! List)
      return false;
    if (dbSection.containsKey('archivedGoals') &&
        dbSection['archivedGoals'] is! List) return false;
    if (dbSection.containsKey('accounts') && dbSection['accounts'] is! List)
      return false;
    if (dbSection.containsKey('transactions') &&
        dbSection['transactions'] is! List) return false;
    if (dbSection.containsKey('accountBalanceEvents') &&
        dbSection['accountBalanceEvents'] is! List) return false;
    if (dbSection.containsKey('goalOccurrences') &&
        dbSection['goalOccurrences'] is! List) return false;
    if (dbSection.containsKey('conversations') &&
        dbSection['conversations'] is! List) return false;
    if (version >= 4 && !dbSection.containsKey('goalOccurrences')) return false;

    return true;
  }

  Future<List<Map<String, dynamic>>> _exportLocalConversations() async {
    try {
      if (!Hive.isBoxOpen(HiveBoxNames.conversations)) {
        return const <Map<String, dynamic>>[];
      }
      final source = ConversationLocalDataSource(
        Hive.box<ConversationContext>(HiveBoxNames.conversations),
      );
      final items = await source.fetchAll();
      return items
          .map(ConversationMemoryService.cloudContextPayload)
          .toList(growable: false);
    } catch (e) {
      CommonUtils.printLog('Skipping local conversation export: $e');
      return const <Map<String, dynamic>>[];
    }
  }

  Future<void> _restoreLocalConversations(List<dynamic> rawConvs) async {
    if (!Hive.isBoxOpen(HiveBoxNames.conversations)) return;
    final source = ConversationLocalDataSource(
      Hive.box<ConversationContext>(HiveBoxNames.conversations),
    );
    for (final raw in rawConvs) {
      if (raw is! Map) continue;
      final ctx =
          ConversationContext.fromJson(Map<String, dynamic>.from(raw));
      await source.upsert(ctx);
    }
  }

  // Check if a backup file exists at the given path
  Future<bool> backupExists(String filePath) async {
    try {
      if (kIsWeb) {
        return false;
      }
      final file = File(filePath);
      return await file.exists();
    } catch (e) {
      CommonUtils.printLog('Error checking if backup exists: $e');
      return false;
    }
  }

  // Import an external backup file and add it to history
  Future<bool> importBackup(String sourcePath) async {
    try {
      if (kIsWeb) {
        throw Exception('Importing backups is not supported on web.');
      }
      // Check if the source file exists
      final sourceFile = File(sourcePath);
      if (!await sourceFile.exists()) {
        return false;
      }

      // Validate it's a proper backup file
      final content = await sourceFile.readAsString();
      final data = jsonDecode(content);
      if (!_validateBackupData(data)) {
        return false;
      }

      // Create a copy in the app's backup directory
      final docsDir = await getApplicationDocumentsDirectory();
      final fileName = _generateBackupFileName('goalx_imported');
      final destPath = '${docsDir.path}/$fileName';

      // Copy the file
      await sourceFile.copy(destPath);

      // Add to backup history
      await _addBackupToHistory(destPath);

      return true;
    } catch (e) {
      CommonUtils.printLog('Error importing backup: $e');
      return false;
    }
  }

  // Get backup files information for troubleshooting
  Future<Map<String, dynamic>> getBackupDiagnostics() async {
    Map<String, dynamic> diagnostics = {};

    try {
      if (kIsWeb) {
        diagnostics['platform'] = 'web';
        diagnostics['note'] =
            'Local file backup helpers are limited on web builds.';
        diagnostics['downloadHistory'] = _backupHistory
            .map((b) => {
                  'fileName': b.fileName,
                  'webDownload': b.filePath.startsWith('web-download://'),
                })
            .toList();
        return diagnostics;
      }
      // Check permissions
      if (Platform.isAndroid) {
        diagnostics['canWriteToDownloads'] =
            await checkStoragePermissionsForBackup();
        diagnostics['canRestoreFiles'] =
            await checkStoragePermissionsForRestore();
      }

      // Check Downloads path
      final downloadsPath = await _getDownloadsPath();
      diagnostics['downloadsPath'] = downloadsPath;
      diagnostics['downloadsExists'] = await Directory(downloadsPath).exists();
      diagnostics['isPublicDownloads'] =
          !downloadsPath.contains('/Android/data/');

      if (downloadsPath.contains('/Android/data/')) {
        diagnostics['pathWarning'] =
            'Using app-private directory - files may not be visible to file pickers';
      } else {
        diagnostics['pathInfo'] =
            'Using public Downloads directory - files should be visible to file pickers';
      }

      // List files in Downloads (if accessible)
      try {
        final downloadsDir = Directory(downloadsPath);
        if (await downloadsDir.exists()) {
          final files = await downloadsDir.list().toList();
          final backupFiles = files
              .where((f) => f is File && f.path.contains('goalx_backup_'))
              .map((f) => f.path.split('/').last)
              .toList();
          diagnostics['backupFilesInDownloads'] = backupFiles;

          // Additional diagnostic - check if files are readable
          if (backupFiles.isNotEmpty) {
            List<Map<String, dynamic>> fileDetails = [];
            for (final fileName in backupFiles) {
              final filePath = '$downloadsPath/$fileName';
              final file = File(filePath);
              try {
                final stat = await file.stat();
                fileDetails.add({
                  'name': fileName,
                  'size': stat.size,
                  'readable': await file.exists(),
                  'path': filePath,
                });
              } catch (e) {
                fileDetails.add({
                  'name': fileName,
                  'error': e.toString(),
                  'path': filePath,
                });
              }
            }
            diagnostics['fileDetails'] = fileDetails;
          }
        }
      } catch (e) {
        diagnostics['downloadsListError'] = e.toString();
      }

      // Check backup history
      diagnostics['backupHistoryCount'] = _backupHistory.length;
      diagnostics['backupHistory'] = _backupHistory
          .map((b) => {
                'fileName': b.fileName,
                'exists': File(b.filePath).existsSync(),
                'path': b.filePath,
              })
          .toList();

      // Test file picker functionality
      diagnostics['filePickerNote'] =
          'File picker uses Storage Access Framework (SAF) which should show all accessible files regardless of app permissions';
    } catch (e) {
      diagnostics['error'] = e.toString();
    }

    return diagnostics;
  }
}
