import 'dart:convert';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart'; // For haptic feedback
import 'package:get/get.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:goal_x/storage/storage_manager.dart';
import 'package:goal_x/models/currency.dart';
import 'package:goal_x/theme/design_tokens.dart';
import 'package:goal_x/theme/interaction_state_colors.dart';
import 'package:goal_x/theme/text_style_manager.dart';
import 'package:goal_x/modules/backup_restore/backup_restore_manager.dart';
import 'package:goal_x/services/notification_service.dart';
import 'package:goal_x/services/goal_preferences_service.dart';
import 'package:goal_x/services/sync_outbox_service.dart';
import 'package:goal_x/firebase/firebase_controller.dart';
import 'package:share_plus/share_plus.dart';
import 'package:file_picker/file_picker.dart';
import 'package:universal_io/io.dart';
import 'package:goal_x/utils/common_utils.dart';
import 'package:goal_x/widgets/premium/premium_widgets.dart';
import 'package:goal_x/widgets/feedback_sheet.dart';
import 'package:goal_x/utils/datetime_utils.dart';
import 'package:goal_x/screens/guided_setup_screen.dart';
import 'package:goal_x/widgets/common_title_bar.dart';
import 'package:goal_x/widgets/saathi_mark.dart';
import 'package:goal_x/utils/responsive_utils.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, this.showAppBar = false});

  final bool showAppBar;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final StorageManager storageManager = StorageManager();
  final GoalPreferencesService _preferences = GoalPreferencesService.instance;
  final BackupRestoreManager _backupManager = BackupRestoreManager.instance;
  late Currency selectedCurrency;
  final List<Currency> currencies = StorageManager.supportedCurrencies;
  final RxnString lastBackupPath = RxnString();
  final RxString lastBackupName = RxString('No backup available');
  final RxBool isProcessing = false.obs;
  bool notificationsEnabled = false;
  bool goalRemindersEnabled = true;
  bool milestoneAlertsEnabled = true;
  bool aiSuggestionsEnabled = true;
  bool analyticsInsightsEnabled = true;
  NotificationCapabilityStatus? _notificationCapability;
  bool _checkingNotificationCapability = false;
  bool _notificationSettingsBusy = false;
  bool _simplePreferencesBusy = false;
  late ThemeMode currentThemeMode;
  late AnimationController _animationController;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    selectedCurrency = _readSelectedCurrency();
    currentThemeMode = storageManager.getThemeMode();
    notificationsEnabled =
        storageManager.readData<bool>('notifications_enabled') ?? false;
    goalRemindersEnabled =
        storageManager.readData<bool>('notifications_goal_reminders_enabled') ??
            true;
    milestoneAlertsEnabled =
        storageManager.readData<bool>('notifications_milestones_enabled') ??
            true;
    aiSuggestionsEnabled = storageManager.isAiSuggestionsEnabled();
    analyticsInsightsEnabled = !storageManager.isAnalyticsOptOut();
    _preferences.addListener(_refreshGoalPreferences);
    _loadLastBackupInfo();

    _animationController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 300),
    );
    _animationController.forward();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _refreshNotificationCapability();
    });
  }

  @override
  void dispose() {
    _preferences.removeListener(_refreshGoalPreferences);
    WidgetsBinding.instance.removeObserver(this);
    _animationController.dispose();
    super.dispose();
  }

  Currency _readSelectedCurrency() {
    final code = storageManager.getCurrency().name;
    return currencies.firstWhere((currency) => currency.name == code,
        orElse: () => currencies.first);
  }

  void _refreshGoalPreferences() {
    if (!mounted) return;
    final notifications = _preferences.readNotifications();
    final notificationChanged = notificationsEnabled != notifications.enabled ||
        goalRemindersEnabled != notifications.goalReminders ||
        milestoneAlertsEnabled != notifications.milestones;
    setState(() {
      selectedCurrency = _readSelectedCurrency();
      aiSuggestionsEnabled = storageManager.isAiSuggestionsEnabled();
    analyticsInsightsEnabled = !storageManager.isAnalyticsOptOut();
      notificationsEnabled = notifications.enabled;
      goalRemindersEnabled = notifications.goalReminders;
      milestoneAlertsEnabled = notifications.milestones;
    });
    if (notificationChanged) _refreshNotificationCapability();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refreshNotificationCapability();
    }
  }

  Future<void> _refreshNotificationCapability() async {
    if (kIsWeb || _checkingNotificationCapability) return;
    _checkingNotificationCapability = true;
    try {
      final status = await NotificationService.to.capabilityStatus();
      if (mounted) {
        setState(() => _notificationCapability = status);
      }
    } catch (error) {
      CommonUtils.printLog('Failed to refresh notification capability: $error');
    } finally {
      _checkingNotificationCapability = false;
    }
  }

  Future<void> _loadLastBackupInfo() async {
    try {
      final backups = await _backupManager.refreshBackupHistory();
      if (backups.isEmpty) {
        lastBackupPath.value = null;
        lastBackupName.value = 'No backup available';
        return;
      }

      final latest = backups.first;
      lastBackupPath.value = latest.filePath;
      final created = latest.createdAt;
      lastBackupName.value = DateTimeUtils.formatBackupDateTime(created);
    } catch (e) {
      CommonUtils.printLog('Error loading backup info: $e');
      lastBackupPath.value = null;
      lastBackupName.value = 'No backup available';
    }
  }

  Future<void> _createBackup() async {
    if (isProcessing.value) return;
    HapticFeedback.mediumImpact();
    isProcessing.value = true;
    try {
      final backupPath = await _backupManager.createBackup();
      await _loadLastBackupInfo();

      if (kIsWeb) {
        CommonUtils.showCommonToast(
            'Backup Ready', 'File downloaded via your browser downloads list.');
      } else {
        CommonUtils.showCommonToast('Backup Created', 'Saved to: $backupPath');
      }
    } catch (e) {
      CommonUtils.showCommonToast('Backup Failed', 'Error: ${e.toString()}');
    } finally {
      isProcessing.value = false;
    }
  }

  Future<void> _deleteBackup() async {
    final path = lastBackupPath.value;
    if (path == null) {
      CommonUtils.showCommonToast(
          'No Backup', 'Create a backup before attempting to delete.');
      return;
    }

    HapticFeedback.mediumImpact();
    final confirmed = await Get.dialog<bool>(AlertDialog(
      title: const Text('Delete Backup'),
      content:
          const Text('This will remove the selected backup entry. Continue?'),
      actions: [
        TextButton(
            onPressed: () => Get.back(result: false),
            child: const Text('Cancel')),
        TextButton(
            onPressed: () => Get.back(result: true),
            child: const Text('Delete')),
      ],
    ));

    if (confirmed != true) return;

    isProcessing.value = true;
    try {
      await _backupManager.removeBackup(path);
      await _loadLastBackupInfo();
      CommonUtils.showCommonToast(
          'Backup Removed', 'Backup entry deleted successfully.');
    } catch (e) {
      CommonUtils.showCommonToast('Delete Failed', 'Error: ${e.toString()}');
    } finally {
      isProcessing.value = false;
    }
  }

  Future<void> _shareBackup(BuildContext shareButtonContext) async {
    final path = lastBackupPath.value;
    if (path == null) {
      CommonUtils.showCommonToast('No Backup', 'Create a backup to share it.');
      return;
    }

    HapticFeedback.lightImpact();
    if (kIsWeb || path.startsWith('web-download://')) {
      CommonUtils.showCommonToast('Sharing Unavailable',
          'Use the downloaded file directly from your browser.');
      return;
    }

    final file = File(path);
    if (!await file.exists()) {
      CommonUtils.showCommonToast('File Missing',
          'The backup file is no longer available. Create a new backup.');
      await _loadLastBackupInfo();
      return;
    }

    if (!shareButtonContext.mounted) return;
    final shareButtonBox = shareButtonContext.findRenderObject();
    if (shareButtonBox is! RenderBox ||
        !shareButtonBox.hasSize ||
        shareButtonBox.size.isEmpty) {
      CommonUtils.showCommonToast(
          'Sharing Unavailable', 'Could not locate the Share backup button.');
      return;
    }
    final shareOrigin =
        shareButtonBox.localToGlobal(Offset.zero) & shareButtonBox.size;

    try {
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(file.path)],
          text: 'GoalX Backup File',
          sharePositionOrigin: shareOrigin,
        ),
      );
    } catch (e) {
      CommonUtils.showCommonToast('Share Failed', 'Error: ${e.toString()}');
    }
  }

  Future<PlatformFile?> _pickBackupFile() async {
    try {
      final file = await FilePicker.pickFile(
        type: FileType.any,
      );

      if (file == null) {
        return null;
      }

      final fileName = file.name.toLowerCase();
      if (!fileName.endsWith('.json')) {
        CommonUtils.showCommonToast('Invalid File Type',
            'Please select a JSON backup file (files ending with .json).');
        return null;
      }
      return file;
    } catch (e) {
      CommonUtils.printLog('File picker error: $e');
      CommonUtils.showCommonToast(
          'File Picker Error', 'Could not open file picker.');
      return null;
    }
  }

  void _showNoFileSelectedDialog() {
    Get.dialog(
      AlertDialog(
        title: const Text('No Backup File Selected'),
        content: Text(kIsWeb
            ? 'Select the JSON file you downloaded from GoalX backups using the file input above.'
            : 'To restore a backup:\n\n'
                '• Look for files starting with "goalx_backup_"\n'
                '• Files should end with .json extension\n'
                '• Check Downloads or the folder where you saved backups\n\n'
                'If files do not appear in the picker, try a different file manager or move the file to Documents.'),
        actions: [
          TextButton(onPressed: () => Get.back(), child: const Text('OK')),
        ],
      ),
    );
  }

  Widget _buildSettingsSwitch({
    required IconData icon,
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool>? onChanged,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    return SwitchListTile.adaptive(
      contentPadding: EdgeInsets.zero,
      secondary: Icon(
        icon,
        size: 20,
        color: colorScheme.onSurface.withValues(alpha: 0.7),
      ),
      title: Text(
        title,
        style: TextStyleManager.bodyStyle(context).copyWith(
          fontWeight: FontWeight.w600,
          fontSize: 14,
          color: colorScheme.onSurface,
        ),
      ),
      subtitle: Text(
        subtitle,
        style: TextStyleManager.captionStyle(context).copyWith(
          fontSize: 13,
          color: colorScheme.onSurface.withValues(alpha: 0.72),
        ),
      ),
      value: value,
      onChanged: onChanged,
    );
  }

  GoalNotificationPreferences get _currentNotificationPreferences =>
      GoalNotificationPreferences(
        enabled: notificationsEnabled,
        goalReminders: goalRemindersEnabled,
        milestones: milestoneAlertsEnabled,
      );

  Future<void> _updateNotificationSettings({
    bool? enabled,
    bool? goalReminders,
    bool? milestones,
  }) async {
    if (_notificationSettingsBusy) return;

    final previous = _currentNotificationPreferences;
    final next = GoalNotificationPreferences(
      enabled: enabled ?? previous.enabled,
      goalReminders: goalReminders ?? previous.goalReminders,
      milestones: milestones ?? previous.milestones,
    );

    HapticFeedback.lightImpact();
    setState(() {
      _notificationSettingsBusy = true;
      notificationsEnabled = next.enabled;
      goalRemindersEnabled = next.goalReminders;
      milestoneAlertsEnabled = next.milestones;
    });

    try {
      final outcome =
          await _preferences.setNotifications(next, expected: previous);
      if (!mounted) return;
      if (outcome == GoalNotificationApplyOutcome.permissionDenied) {
        setState(() => notificationsEnabled = false);
        _showNotificationFeedback(
          title: 'Notifications blocked',
          message:
              'Allow GoalX notifications in device settings to receive reminders.',
          actionLabel: 'Settings',
          onAction: () {
            NotificationService.to.openSystemNotificationSettings();
          },
        );
      }
    } catch (error) {
      CommonUtils.printLog('Failed to apply notification settings: $error');
      if (!mounted) return;
      final actual = _preferences.readNotifications();
      setState(() {
        notificationsEnabled = actual.enabled;
        goalRemindersEnabled = actual.goalReminders;
        milestoneAlertsEnabled = actual.milestones;
      });
      _showNotificationFeedback(
        title: error is UnsupportedError
            ? 'Notifications unavailable'
            : 'Change not saved',
        message: error is UnsupportedError
            ? 'Notifications are unavailable on this platform.'
            : error is GoalPreferenceWriteFailure && error.restored
                ? 'Your previous notification settings were restored. Try again.'
                : 'The change could not be confirmed. Review your current settings before retrying.',
        actionLabel: 'Retry',
        onAction: () => _updateNotificationSettings(
          enabled: next.enabled,
          goalReminders: next.goalReminders,
          milestones: next.milestones,
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _notificationSettingsBusy = false);
      }
      await _refreshNotificationCapability();
    }
  }

  void _showNotificationFeedback({
    required String title,
    required String message,
    String? actionLabel,
    VoidCallback? onAction,
  }) {
    if (!mounted) return;
    CommonUtils.showCommonToast(
      title,
      message,
      actionLabel: actionLabel,
      onAction: onAction,
    );
  }

  Future<void> _updateSimplePreference(Future<void> Function() apply,
      {String? confirmation}) async {
    if (_simplePreferencesBusy) return;
    HapticFeedback.lightImpact();
    setState(() => _simplePreferencesBusy = true);
    try {
      await apply();
      if (mounted && confirmation != null) {
        CommonUtils.showCommonToast('Setting saved', confirmation);
      }
    } catch (_) {
      if (mounted) {
        CommonUtils.showCommonToast('Change not saved',
            'The change could not be confirmed. Review your current settings before retrying.');
      }
    } finally {
      if (mounted) {
        setState(() {
          selectedCurrency = _readSelectedCurrency();
          aiSuggestionsEnabled = storageManager.isAiSuggestionsEnabled();
    analyticsInsightsEnabled = !storageManager.isAnalyticsOptOut();
          _simplePreferencesBusy = false;
        });
      }
    }
  }

  Widget _buildNotificationStatus() {
    final colorScheme = Theme.of(context).colorScheme;
    final capability = _notificationCapability;
    final isBlocked =
        notificationsEnabled && capability != null && !capability.canNotify;
    final isReady = notificationsEnabled && (capability?.canNotify ?? false);
    final icon = isBlocked
        ? Icons.warning_amber_rounded
        : isReady
            ? Icons.check_circle_outline_rounded
            : Icons.info_outline_rounded;
    final color = isBlocked
        ? colorScheme.error
        : isReady
            ? Theme.of(context).brightness == Brightness.dark
                ? const Color(0xFF81C784)
                : const Color(0xFF2E7D32)
            : colorScheme.onSurfaceVariant;
    final message = _notificationSettingsBusy
        ? 'Applying notification settings…'
        : !notificationsEnabled
            ? 'Reminders are off in GoalX.'
            : capability?.message ?? 'Checking device notification settings…';

    return Semantics(
      liveRegion: true,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(DesignTokens.radius),
          border: Border.all(color: color.withValues(alpha: 0.25)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: color, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                message,
                style: TextStyleManager.captionStyle(context).copyWith(
                  color: color,
                  height: 1.35,
                ),
              ),
            ),
            if (isBlocked)
              TextButton(
                onPressed: _notificationSettingsBusy
                    ? null
                    : () =>
                        NotificationService.to.openSystemNotificationSettings(
                          channel: capability.appAllowed &&
                              !capability.channelAllowed,
                        ),
                child: const Text('Settings'),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _restoreBackup() async {
    if (isProcessing.value) return;
    HapticFeedback.mediumImpact();
    isProcessing.value = true;
    try {
      if (!kIsWeb && Platform.isAndroid) {
        CommonUtils.showCommonToast(
          'File Selection',
          'Select your GoalX backup file (look for goalx_backup_*.json in Downloads).',
          duration: const Duration(seconds: 4),
        );
        await Future.delayed(const Duration(milliseconds: 1200));
      }

      final pickedFile = await _pickBackupFile();
      if (pickedFile == null) {
        _showNoFileSelectedDialog();
        return;
      }

      String? path = pickedFile.path;
      String? fileContent;
      int fileSizeBytes = 0;

      if (kIsWeb) {
        final bytes = await pickedFile.readAsBytes();
        fileSizeBytes = bytes.length;
        fileContent = utf8.decode(bytes);
      } else {
        if (path == null) {
          CommonUtils.showCommonToast(
              'Restore Failed', 'Unable to access the selected file path.');
          return;
        }
        final file = File(path);
        fileSizeBytes = await file.length();
      }

      if (fileSizeBytes > 10 * 1024 * 1024) {
        CommonUtils.showCommonToast(
            'Restore Failed', 'File is too large (max 10MB allowed).');
        return;
      }

      final firebaseUser = Get.isRegistered<FirebaseController>()
          ? FirebaseController.to.firebaseUser.value
          : null;
      final authoritativeRestoreUserId =
          firebaseUser != null && !firebaseUser.isAnonymous
              ? firebaseUser.uid
              : null;

      final confirmed = await Get.dialog<bool>(AlertDialog(
        title: const Text('Confirm Restore'),
        content: Text(authoritativeRestoreUserId == null
            ? 'Restoring will replace all current data on this device. This cannot be undone. Continue?'
            : 'Restoring will replace all current finance data on this device and in your synced GoalX cloud account when online. This cannot be undone. Continue?'),
        actions: [
          TextButton(
              onPressed: () => Get.back(result: false),
              child: const Text('Cancel')),
          TextButton(
              onPressed: () => Get.back(result: true),
              child: const Text('Replace & restore')),
        ],
      ));

      if (confirmed != true) return;

      BackupRestoreResult result;
      if (kIsWeb) {
        result = await _backupManager.restoreBackupFromContentResult(
          fileContent!,
          authoritativeRestoreUserId: authoritativeRestoreUserId,
        );
      } else {
        result = await _backupManager.restoreBackupResult(
          path!,
          authoritativeRestoreUserId: authoritativeRestoreUserId,
        );
      }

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
          );
        }
        setState(() {
          currentThemeMode = storageManager.getThemeMode();
        });
        await _loadLastBackupInfo();
      } else {
        CommonUtils.showCommonToast(
            'Restore Failed', 'Could not restore from the selected file.');
      }
    } catch (e) {
      final errorMessage = e.toString();
      if (!kIsWeb &&
          (errorMessage.contains('Permission denied') ||
              errorMessage.contains('Storage permission'))) {
        CommonUtils.showCommonToast(
          'Permission Required',
          'Storage permission is needed to access backup files. Please enable it in system settings.',
          duration: const Duration(seconds: 6),
        );
      } else {
        CommonUtils.showCommonToast('Restore Error', 'Error: $errorMessage');
      }
    } finally {
      isProcessing.value = false;
    }
  }

  void _updateThemeMode(ThemeMode newThemeMode) {
    HapticFeedback.lightImpact();
    setState(() {
      currentThemeMode = newThemeMode;
    });
    storageManager.setThemeMode(newThemeMode);
    Get.changeThemeMode(newThemeMode);
  }

  // Premium Card Widget
  Widget _buildPremiumCard({
    required Widget child,
    EdgeInsets? padding,
    int? animationDelay,
  }) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0.0, end: 1.0),
      duration: Duration(milliseconds: 400 + (animationDelay ?? 0)),
      curve: Curves.easeOutCubic,
      builder: (context, value, child) {
        return Transform.translate(
          offset: Offset(0, 20 * (1 - value)),
          child: Opacity(
            opacity: value,
            child: child,
          ),
        );
      },
      child: Card(
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(DesignTokens.radius),
          side: BorderSide(
            color: Theme.of(context).colorScheme.outline.withOpacity(0.2),
            width: 1,
          ),
        ),
        child: Padding(
          padding: padding ?? const EdgeInsets.all(16),
          child: child,
        ),
      ),
    );
  }

  // Section Header
  Widget _buildSectionHeader(
    String title,
    IconData icon, {
    Widget? customIcon,
  }) {
    return Padding(
      padding: const EdgeInsets.only(top: 24, bottom: 12, left: 4),
      child: Row(
        children: [
          customIcon ??
              Icon(
                icon,
                size: 20,
                color: Theme.of(context).colorScheme.primary,
              ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              title,
              style: TextStyleManager.headerStyle(context).copyWith(
                fontSize: 16,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // Premium Theme Selector
  Widget _buildThemeSelector() {
    return Column(
      children: [
        _buildThemeOption(
          title: 'System',
          subtitle: 'Follow device settings',
          icon: Icons.brightness_auto_outlined,
          value: ThemeMode.system,
          isFirst: true,
        ),
        const SizedBox(height: 8),
        _buildThemeOption(
          title: 'Light',
          subtitle: 'Always use light theme',
          icon: Icons.light_mode_outlined,
          value: ThemeMode.light,
        ),
        const SizedBox(height: 8),
        _buildThemeOption(
          title: 'Dark',
          subtitle: 'Always use dark theme',
          icon: Icons.dark_mode_outlined,
          value: ThemeMode.dark,
          isLast: true,
        ),
      ],
    );
  }

  Widget _buildThemeOption({
    required String title,
    required String subtitle,
    required IconData icon,
    required ThemeMode value,
    bool isFirst = false,
    bool isLast = false,
  }) {
    final isSelected = currentThemeMode == value;
    final interactionColors = InteractionStateColors.of(context);

    return Semantics(
      container: true,
      identifier: 'settings-theme-${value.name}',
      label: '$title theme. $subtitle',
      button: true,
      selected: isSelected,
      onTap: () => _updateThemeMode(value),
      child: ExcludeSemantics(
        // Keep selected fill and foreground in the same theme frame. An
        // independent fill tween can leave pale text on the old pale surface.
        child: Container(
          decoration: BoxDecoration(
            border: Border.all(
              color: isSelected
                  ? interactionColors.selectedBorder
                  : Theme.of(context).colorScheme.outline.withOpacity(0.2),
              width: isSelected ? 2 : 1,
            ),
            borderRadius: BorderRadius.circular(DesignTokens.radius),
            color: isSelected
                ? interactionColors.selectedBackground
                : Colors.transparent,
          ),
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: () => _updateThemeMode(value),
              borderRadius: BorderRadius.circular(DesignTokens.radius),
              // The splash starts before onTap changes selection/theme. Bound
              // its captured color so either theme's fill remains readable.
              overlayColor: WidgetStatePropertyAll(
                (isSelected
                        ? interactionColors.selectedForeground
                        : Theme.of(context).colorScheme.onSurface)
                    .withValues(alpha: 0.08),
              ),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: isSelected
                            ? interactionColors.selectedForeground
                                .withValues(alpha: 0.14)
                            : Theme.of(context)
                                .colorScheme
                                .surfaceContainerHighest,
                        borderRadius:
                            BorderRadius.circular(DesignTokens.radius),
                      ),
                      child: Icon(
                        icon,
                        size: 20,
                        color: isSelected
                            ? interactionColors.selectedForeground
                            : Theme.of(context)
                                .colorScheme
                                .onSurface
                                .withOpacity(0.6),
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            style: TextStyleManager.bodyStyle(context).copyWith(
                              color: isSelected
                                  ? interactionColors.selectedForeground
                                  : Theme.of(context).colorScheme.onSurface,
                              fontWeight: isSelected
                                  ? FontWeight.w600
                                  : FontWeight.w500,
                              fontSize: 16,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            subtitle,
                            style:
                                TextStyleManager.captionStyle(context).copyWith(
                              color: isSelected
                                  ? interactionColors
                                      .selectedSecondaryForeground
                                  : Theme.of(context)
                                      .colorScheme
                                      .onSurfaceVariant,
                              fontSize: 14,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                    AnimatedScale(
                      scale: isSelected ? 1.0 : 0.0,
                      duration: const Duration(milliseconds: 200),
                      curve: Curves.easeOutBack,
                      child: Icon(
                        Icons.check_circle_rounded,
                        color: interactionColors.selectedForeground,
                        size: 22,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final content = Stack(
      children: [
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: ResponsiveUtils.maxReadableContentWidth,
            ),
            child: ListView(
              padding: ResponsiveUtils.getResponsivePadding(context),
              children: [
                // Appearance Section
                _buildSectionHeader('Appearance', Icons.palette_outlined),
                _buildPremiumCard(
                  animationDelay: 0,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.brush_outlined,
                            size: 18,
                            color: Theme.of(context)
                                .colorScheme
                                .onSurface
                                .withOpacity(0.7),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            'Theme',
                            style: TextStyleManager.bodyStyle(context).copyWith(
                              fontWeight: FontWeight.w600,
                              fontSize: 14,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      _buildThemeSelector(),
                    ],
                  ),
                ),

                // Currency Section
                _buildSectionHeader('Currency', Icons.monetization_on_outlined),
                _buildPremiumCard(
                  animationDelay: 100,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.payments_outlined,
                            size: 18,
                            color: Theme.of(context)
                                .colorScheme
                                .onSurface
                                .withOpacity(0.7),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Select Currency',
                              style:
                                  TextStyleManager.bodyStyle(context).copyWith(
                                fontWeight: FontWeight.w600,
                                fontSize: 14,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Choose your preferred currency for goals and transactions',
                        style: TextStyleManager.captionStyle(context).copyWith(
                          fontSize: 13,
                        ),
                      ),
                      const SizedBox(height: 12),
                      PremiumDropdown<Currency>(
                        value: selectedCurrency,
                        items: currencies.map((currency) {
                          return DropdownMenuItem<Currency>(
                            value: currency,
                            child: Text(
                              '${currency.name} (${currency.symbol})',
                              style:
                                  TextStyleManager.bodyStyle(context).copyWith(
                                fontSize: 14,
                              ),
                            ),
                          );
                        }).toList(),
                        onChanged: (value) {
                          if (value != null) {
                            _updateSimplePreference(
                              () => _preferences.setDisplayCurrency(value),
                              confirmation:
                                  'Display currency changed to ${value.name}. Amounts were not converted.',
                            );
                          }
                        },
                      ),
                    ],
                  ),
                ),

                // Notifications Section
                _buildSectionHeader(
                    'Notifications', Icons.notifications_outlined),
                _buildPremiumCard(
                  animationDelay: 150,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _buildSettingsSwitch(
                        icon: Icons.notifications_active_outlined,
                        title: 'Enable notifications',
                        subtitle: 'Goal reminders and progress alerts',
                        value: notificationsEnabled,
                        onChanged: _notificationSettingsBusy
                            ? null
                            : (value) =>
                                _updateNotificationSettings(enabled: value),
                      ),
                      const SizedBox(height: 12),
                      Column(
                        children: [
                          _buildSettingsSwitch(
                            icon: Icons.event_note_outlined,
                            title: 'Goal reminders',
                            subtitle: 'Scheduled reminders near target dates',
                            value: notificationsEnabled && goalRemindersEnabled,
                            onChanged: notificationsEnabled &&
                                    !_notificationSettingsBusy
                                ? (value) => _updateNotificationSettings(
                                      goalReminders: value,
                                    )
                                : null,
                          ),
                          const SizedBox(height: 12),
                          _buildSettingsSwitch(
                            icon: Icons.emoji_events_outlined,
                            title: 'Milestone alerts',
                            subtitle:
                                'Celebrations when you hit savings milestones',
                            value:
                                notificationsEnabled && milestoneAlertsEnabled,
                            onChanged: notificationsEnabled &&
                                    !_notificationSettingsBusy
                                ? (value) => _updateNotificationSettings(
                                      milestones: value,
                                    )
                                : null,
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      _buildNotificationStatus(),
                    ],
                  ),
                ),

                // AI Assistant Section
                _buildSectionHeader(
                  'Sara',
                  Icons.auto_awesome_outlined,
                  customIcon: SaathiMark(
                    size: 20,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                ),
                _buildPremiumCard(
                  animationDelay: 175,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _buildSettingsSwitch(
                        icon: Icons.lightbulb_outline_rounded,
                        title: 'Smart suggestions',
                        subtitle: 'Contextual on-device follow-up suggestions',
                        value: aiSuggestionsEnabled,
                        onChanged: _simplePreferencesBusy
                            ? null
                            : (value) {
                                _updateSimplePreference(() =>
                                    _preferences.setSmartSuggestions(value));
                              },
                      ),
                      if (!aiSuggestionsEnabled) ...[
                        const SizedBox(height: 8),
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: Theme.of(context)
                                .colorScheme
                                .surfaceContainerHighest
                                .withOpacity(0.5),
                            borderRadius:
                                BorderRadius.circular(DesignTokens.radius),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                Icons.info_outline_rounded,
                                size: 16,
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'Using basic starter suggestions',
                                  style: TextStyleManager.captionStyle(context)
                                      .copyWith(
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      const Divider(height: 24),
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(
                          Icons.memory_rounded,
                          color: Theme.of(context).colorScheme.primary,
                        ),
                        title: Text(
                          'On-Device AI & Knowledge',
                          style: TextStyleManager.bodyStyle(context).copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        subtitle: Text(
                          'Offline search readiness, pack version, and sync',
                          style: TextStyleManager.captionStyle(context).copyWith(
                            color: Theme.of(context).colorScheme.onSurfaceVariant,
                          ),
                        ),
                        trailing: const Icon(Icons.chevron_right_rounded),
                        onTap: () => Get.toNamed('/billing'),
                      ),
                    ],
                  ),
                ),

                // Data Management Section
                _buildSectionHeader('Data Management', Icons.storage_outlined),
                _buildPremiumCard(
                  animationDelay: 200,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.backup_outlined,
                            size: 18,
                            color: Theme.of(context)
                                .colorScheme
                                .onSurface
                                .withOpacity(0.7),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            'Backup',
                            style: TextStyleManager.bodyStyle(context).copyWith(
                              fontWeight: FontWeight.w600,
                              fontSize: 14,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Create a backup of all your goals and settings',
                        style: TextStyleManager.captionStyle(context).copyWith(
                          fontSize: 13,
                        ),
                      ),
                      const SizedBox(height: 16),
                      Obx(() => PremiumButton.primary(
                            label: 'Create Backup',
                            icon: Icons.cloud_upload_outlined,
                            onPressed: _createBackup,
                            isLoading: isProcessing.value,
                            fullWidth: true,
                          )),
                      Obx(() {
                        if (lastBackupPath.value == null)
                          return const SizedBox();
                        return Column(
                          children: [
                            const SizedBox(height: 16),
                            Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: Theme.of(context)
                                    .colorScheme
                                    .surfaceContainerHighest,
                                borderRadius:
                                    BorderRadius.circular(DesignTokens.radius),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Icon(
                                        Icons.check_circle_outline_rounded,
                                        size: 16,
                                        color: Theme.of(context)
                                            .colorScheme
                                            .primary,
                                      ),
                                      const SizedBox(width: 6),
                                      Text(
                                        'Latest Backup',
                                        style:
                                            TextStyleManager.labelStyle(context)
                                                .copyWith(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    lastBackupName.value,
                                    style:
                                        TextStyleManager.captionStyle(context)
                                            .copyWith(
                                      fontSize: 12,
                                    ),
                                  ),
                                  const SizedBox(height: 12),
                                  Row(
                                    mainAxisAlignment: MainAxisAlignment.end,
                                    children: [
                                      IconButton(
                                        icon: const Icon(
                                            Icons.delete_outline_rounded,
                                            size: 20),
                                        onPressed: _deleteBackup,
                                        tooltip: 'Delete backup',
                                        style: IconButton.styleFrom(
                                          backgroundColor: Theme.of(context)
                                              .colorScheme
                                              .errorContainer
                                              .withOpacity(0.5),
                                          foregroundColor: Theme.of(context)
                                              .colorScheme
                                              .error,
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Builder(builder: (shareButtonContext) {
                                        return IconButton(
                                          icon: const Icon(Icons.share_outlined,
                                              size: 20),
                                          onPressed: () =>
                                              _shareBackup(shareButtonContext),
                                          tooltip: 'Share backup',
                                          style: IconButton.styleFrom(
                                            backgroundColor: Theme.of(context)
                                                .colorScheme
                                                .primaryContainer
                                                .withOpacity(0.5),
                                            foregroundColor: Theme.of(context)
                                                .colorScheme
                                                .primary,
                                          ),
                                        );
                                      }),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ],
                        );
                      }),
                    ],
                  ),
                ),

                const SizedBox(height: 12),

                // Restore Section
                _buildPremiumCard(
                  animationDelay: 300,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.restore_outlined,
                            size: 18,
                            color: Theme.of(context)
                                .colorScheme
                                .onSurface
                                .withOpacity(0.7),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            'Restore',
                            style: TextStyleManager.bodyStyle(context).copyWith(
                              fontWeight: FontWeight.w600,
                              fontSize: 14,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Restore your data from a backup file',
                        style: TextStyleManager.captionStyle(context).copyWith(
                          fontSize: 13,
                        ),
                      ),
                      const SizedBox(height: 16),
                      Obx(() => PremiumButton.primary(
                            label: 'Restore Data',
                            icon: Icons.restore_outlined,
                            onPressed: _restoreBackup,
                            isLoading: isProcessing.value,
                            fullWidth: true,
                          )),
                    ],
                  ),
                ),

                const SizedBox(height: 12),

                // Privacy & Experience Section
                _buildSectionHeader(
                  'Privacy & Experience',
                  Icons.shield_outlined,
                ),
                _buildPremiumCard(
                  animationDelay: 325,
                  child: _buildSettingsSwitch(
                    icon: Icons.insights_outlined,
                    title: 'Anonymous feature insights',
                    subtitle:
                        'Helps improve GoalX features. Never sends amounts, names, or chats.',
                    value: analyticsInsightsEnabled,
                    onChanged: (enabled) async {
                      await storageManager.setAnalyticsOptOut(!enabled);
                      if (mounted) {
                        setState(() => analyticsInsightsEnabled = enabled);
                      }
                    },
                  ),
                ),
                const SizedBox(height: 12),
                _buildPremiumCard(
                  animationDelay: 335,
                  child: Semantics(
                    container: true,
                    button: true,
                    child: ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.bolt_outlined),
                      title: const Text('Run 60-second setup'),
                      subtitle: const Text(
                        'Update your currency, payday rhythm, or starter goals.',
                      ),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => Get.to(() => const GuidedSetupScreen()),
                    ),
                  ),
                ),

                const SizedBox(height: 12),

                // About Section
                _buildSectionHeader('About', Icons.info_outline_rounded),
                _buildPremiumCard(
                  animationDelay: 350,
                  child: const _AboutSection(),
                ),
              ],
            ),
          ),
        ),

        // Loading overlay with backdrop blur effect
        Obx(() => isProcessing.value
            ? Container(
                color: Theme.of(context).colorScheme.surface.withOpacity(0.8),
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.all(24),
                    decoration: BoxDecoration(
                      color:
                          Theme.of(context).colorScheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(DesignTokens.radius),
                      border: Border.all(
                        color: Theme.of(context)
                            .colorScheme
                            .outline
                            .withOpacity(0.2),
                      ),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CircularProgressIndicator(
                          valueColor: AlwaysStoppedAnimation<Color>(
                            Theme.of(context).colorScheme.primary,
                          ),
                        ),
                        const SizedBox(height: 16),
                        Text(
                          'Processing...',
                          style: TextStyleManager.bodyStyle(context).copyWith(
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              )
            : const SizedBox.shrink()),
      ],
    );
    if (!widget.showAppBar) return content;
    return Scaffold(
      appBar: const CommonTitleBar(
        title: 'Settings',
        showProfileAction: false,
      ),
      body: SafeArea(child: content),
    );
  }
}

/// Widget displaying app version and feedback access.
class _AboutSection extends StatefulWidget {
  const _AboutSection();

  @override
  State<_AboutSection> createState() => _AboutSectionState();
}

class _AboutSectionState extends State<_AboutSection> {
  PackageInfo? _packageInfo;

  @override
  void initState() {
    super.initState();
    _loadPackageInfo();
  }

  Future<void> _loadPackageInfo() async {
    try {
      final info = await PackageInfo.fromPlatform();
      if (mounted) {
        setState(() => _packageInfo = info);
      }
    } catch (e) {
      CommonUtils.printLog('Failed to load package info: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final interactionColors = InteractionStateColors.of(context);
    final version = _packageInfo?.version ?? '...';
    final buildNumber = _packageInfo?.buildNumber ?? '';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // App Version Row
        Row(
          children: [
            Icon(
              Icons.smartphone_rounded,
              size: 18,
              color: colorScheme.onSurface.withOpacity(0.7),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'App Version',
                style: TextStyleManager.bodyStyle(context).copyWith(
                  fontWeight: FontWeight.w600,
                  fontSize: 14,
                ),
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: interactionColors.informationBackground,
                borderRadius: BorderRadius.circular(DesignTokens.radius),
                border: Border.all(
                  color: interactionColors.informationBorder,
                  width: DesignTokens.borderWidthThin,
                ),
              ),
              child: Text(
                'v$version${buildNumber.isNotEmpty ? ' ($buildNumber)' : ''}',
                style: TextStyleManager.labelStyle(context).copyWith(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: interactionColors.informationForeground,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),

        // Send Feedback Button
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            onPressed: () => FeedbackSheet.show(),
            icon: const Icon(Icons.send_outlined, size: 18),
            label: const Text('Send Feedback'),
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 12),
              side: BorderSide(color: colorScheme.primary),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(DesignTokens.radius),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
