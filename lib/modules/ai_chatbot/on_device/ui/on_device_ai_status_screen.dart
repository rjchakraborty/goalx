import 'package:flutter/material.dart';

import '../../../../theme/design_tokens.dart';
import '../../../../theme/interaction_state_colors.dart';
import '../../../../theme/text_style_manager.dart';
import '../../../../utils/responsive_utils.dart';
import '../../../../widgets/premium/premium_widgets.dart';
import '../sync/sara_kb_sync_manager.dart';

/// Displays Sara's on-device search/NLU readiness, installed Indian finance
/// knowledge pack coverage, local storage footprint, and sync controls.
class OnDeviceAiStatusScreen extends StatelessWidget {
  const OnDeviceAiStatusScreen({
    super.key,
    required this.status,
    required this.onWifiOnlyChanged,
    required this.onCheckUpdates,
  });

  final SaraKbSyncStatus status;
  final ValueChanged<bool> onWifiOnlyChanged;
  final VoidCallback onCheckUpdates;

  /// Formats [bytes] in human-readable KB or MB units.
  static String formatStorageBytes(int bytes) {
    if (bytes <= 0) return '0 KB';
    const oneMb = 1024 * 1024;
    if (bytes < oneMb) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / oneMb).toStringAsFixed(1)} MB';
  }

  /// Maps a [SaraKbSyncStatus.syncStage] token to a concise human-readable label.
  static String formatSyncStage(String syncStage) {
    switch (syncStage) {
      case 'checking':
        return 'Checking for updates…';
      case 'downloadingPack':
        return 'Downloading knowledge pack…';
      case 'downloadingModel':
        return 'Downloading local model…';
      case 'verifying':
        return 'Verifying integrity…';
      case 'installing':
        return 'Installing on device…';
      case 'deferredWifi':
        return 'Waiting for Wi-Fi…';
      case 'upToDate':
        return 'Up to date';
      case 'failed':
        return 'Update failed';
      default:
        return 'Syncing…';
    }
  }

  /// Formats live byte transfer progress when downloading packs or models.
  static String? formatDownloadProgressBytes(
    int downloadedBytes,
    int totalBytes,
  ) {
    if (totalBytes > 0) {
      return '${formatStorageBytes(downloadedBytes)} / ${formatStorageBytes(totalBytes)}';
    }
    if (downloadedBytes > 0) {
      return '${formatStorageBytes(downloadedBytes)} downloaded';
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDesktop = ResponsiveUtils.isDesktop(context);

    return Scaffold(
      appBar: AppBar(
        title: Text(
          'On-Device AI & Knowledge',
          style: TextStyleManager.headerStyle(context).copyWith(
            color: theme.colorScheme.onSurface,
          ),
        ),
      ),
      body: SafeArea(
        child: isDesktop
            ? SingleChildScrollView(
                padding: const EdgeInsets.all(DesignTokens.spacingXl),
                child: Center(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: ResponsiveUtils.getContentMaxWidth(
                        ResponsiveContentKind.readable,
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              _EngineReadinessCard(status: status),
                              const SizedBox(height: DesignTokens.spacingL),
                              _KnowledgePackCard(status: status),
                            ],
                          ),
                        ),
                        const SizedBox(width: DesignTokens.spacingXl),
                        Expanded(
                          child: _SyncControlsCard(
                            status: status,
                            onWifiOnlyChanged: onWifiOnlyChanged,
                            onCheckUpdates: onCheckUpdates,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              )
            : ListView(
                padding: DesignTokens.screenPadding,
                children: [
                  _EngineReadinessCard(status: status),
                  const SizedBox(height: DesignTokens.spacingL),
                  _KnowledgePackCard(status: status),
                  const SizedBox(height: DesignTokens.spacingL),
                  _SyncControlsCard(
                    status: status,
                    onWifiOnlyChanged: onWifiOnlyChanged,
                    onCheckUpdates: onCheckUpdates,
                  ),
                ],
              ),
      ),
    );
  }
}

class _EngineReadinessCard extends StatelessWidget {
  const _EngineReadinessCard({required this.status});

  final SaraKbSyncStatus status;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final interactionColors = InteractionStateColors.of(context);
    final isNeural = status.isNeuralActive;

    final badgeBg = isNeural
        ? interactionColors.selectedBackground
        : interactionColors.unselectedBackground;
    final badgeFg = isNeural
        ? interactionColors.selectedForeground
        : interactionColors.unselectedForeground;
    final badgeBorder = isNeural
        ? interactionColors.selectedBorder
        : interactionColors.unselectedBorder;

    return PremiumCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.memory_rounded,
                size: DesignTokens.iconSizeMedium,
                color: theme.colorScheme.onSurface,
              ),
              const SizedBox(width: DesignTokens.spacingS),
              Expanded(
                child: Text(
                  'Sara On-Device Engine',
                  style: TextStyleManager.titleStyle(context).copyWith(
                    color: theme.colorScheme.onSurface,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: DesignTokens.spacingM),
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: DesignTokens.spacingM,
              vertical: DesignTokens.spacingS,
            ),
            decoration: BoxDecoration(
              color: badgeBg,
              borderRadius: BorderRadius.circular(DesignTokens.chipRadius),
              border: Border.all(
                color: badgeBorder,
                width: DesignTokens.borderWidthMedium,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  isNeural
                      ? Icons.auto_awesome_rounded
                      : Icons.bolt_rounded,
                  size: DesignTokens.iconSizeSmall,
                  color: badgeFg,
                ),
                const SizedBox(width: DesignTokens.spacingS),
                Flexible(
                  child: Text(
                    status.engineMode,
                    style: TextStyleManager.labelStyle(context).copyWith(
                      color: badgeFg,
                      fontWeight: DesignTokens.fontWeightSemiBold,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: DesignTokens.spacingM),
          Text(
            isNeural
                ? 'English on-device NLU, local semantic retrieval, and deterministic tool routing are active.'
                : 'Instant offline search across Indian finance topics and GoalX calculators is active on your device.',
            style: TextStyleManager.bodyStyle(context).copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: DesignTokens.spacingL),
          Container(
            padding: const EdgeInsets.all(DesignTokens.spacingM),
            decoration: BoxDecoration(
              color: interactionColors.informationBackground,
              borderRadius: BorderRadius.circular(DesignTokens.radius),
              border: Border.all(
                color: interactionColors.informationBorder,
                width: DesignTokens.borderWidthMedium,
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.lock_outline_rounded,
                  size: DesignTokens.iconSizeMedium,
                  color: interactionColors.informationForeground,
                ),
                const SizedBox(width: DesignTokens.spacingM),
                Expanded(
                  child: Text(
                    'Your financial data, queries, and local models stay on your device—never sent to cloud servers or third-party AI providers.',
                    style: TextStyleManager.bodyStyle(context).copyWith(
                      color: interactionColors.informationSecondaryForeground,
                      fontWeight: DesignTokens.fontWeightMedium,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _KnowledgePackCard extends StatelessWidget {
  const _KnowledgePackCard({required this.status});

  final SaraKbSyncStatus status;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final versionLabel = status.installedPackVersion > 0
        ? 'v${status.installedPackVersion}'
        : 'Not installed';
    final storageLabel =
        OnDeviceAiStatusScreen.formatStorageBytes(status.storageBytes);

    return PremiumCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.menu_book_outlined,
                size: DesignTokens.iconSizeMedium,
                color: theme.colorScheme.onSurface,
              ),
              const SizedBox(width: DesignTokens.spacingS),
              Expanded(
                child: Text(
                  'Indian Finance Knowledge',
                  style: TextStyleManager.titleStyle(context).copyWith(
                    color: theme.colorScheme.onSurface,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: DesignTokens.spacingM),
          _MetadataRow(
            label: 'Installed KB version',
            value: versionLabel,
          ),
          const SizedBox(height: DesignTokens.spacingS),
          _MetadataRow(
            label: 'Financial year coverage',
            value: status.effectiveFyCoverage,
          ),
          const SizedBox(height: DesignTokens.spacingS),
          _MetadataRow(
            label: 'Local storage used',
            value: '$storageLabel of 120 MB cap',
          ),
          if (status.installedModelId != null &&
              status.installedModelId!.trim().isNotEmpty) ...[
            const SizedBox(height: DesignTokens.spacingS),
            _MetadataRow(
              label: 'Local NLU model',
              value: status.installedModelId!.trim(),
            ),
          ],
          if (status.lastCheckedAt != null) ...[
            const SizedBox(height: DesignTokens.spacingS),
            _MetadataRow(
              label: 'Last checked',
              value: _formatTimestamp(status.lastCheckedAt!),
            ),
          ],
        ],
      ),
    );
  }

  static String _formatTimestamp(DateTime dt) {
    final local = dt.toLocal();
    final month = local.month.toString().padLeft(2, '0');
    final day = local.day.toString().padLeft(2, '0');
    final hour = local.hour.toString().padLeft(2, '0');
    final minute = local.minute.toString().padLeft(2, '0');
    return '${local.year}-$month-$day $hour:$minute';
  }
}

class _MetadataRow extends StatelessWidget {
  const _MetadataRow({
    required this.label,
    required this.value,
  });

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Text(
            label,
            style: TextStyleManager.bodyStyle(context).copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        const SizedBox(width: DesignTokens.spacingM),
        Flexible(
          child: Text(
            value,
            textAlign: TextAlign.end,
            style: TextStyleManager.labelStyle(context).copyWith(
              color: theme.colorScheme.onSurface,
              fontWeight: DesignTokens.fontWeightSemiBold,
            ),
          ),
        ),
      ],
    );
  }
}

class _SyncControlsCard extends StatelessWidget {
  const _SyncControlsCard({
    required this.status,
    required this.onWifiOnlyChanged,
    required this.onCheckUpdates,
  });

  final SaraKbSyncStatus status;
  final ValueChanged<bool> onWifiOnlyChanged;
  final VoidCallback onCheckUpdates;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final interactionColors = InteractionStateColors.of(context);
    final errorText = status.lastError?.trim();

    return PremiumCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.cloud_download_outlined,
                size: DesignTokens.iconSizeMedium,
                color: theme.colorScheme.onSurface,
              ),
              const SizedBox(width: DesignTokens.spacingS),
              Expanded(
                child: Text(
                  'Updates & Downloads',
                  style: TextStyleManager.titleStyle(context).copyWith(
                    color: theme.colorScheme.onSurface,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: DesignTokens.spacingS),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(
              'Wi-Fi-only model downloads',
              style: TextStyleManager.labelStyle(context).copyWith(
                color: theme.colorScheme.onSurface,
                fontWeight: DesignTokens.fontWeightSemiBold,
                fontSize: DesignTokens.fontSizeBodyLarge,
              ),
            ),
            subtitle: Padding(
              padding: const EdgeInsets.only(top: DesignTokens.spacingXs),
              child: Text(
                'Keep large neural model files on Wi-Fi. Knowledge updates under 2 MB can still sync on mobile data.',
                style: TextStyleManager.bodyStyle(context).copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            value: status.wifiOnlyModelDownload,
            onChanged: status.isSyncing ? null : onWifiOnlyChanged,
          ),
          if (status.isSyncing || status.progress != null) ...[
            const SizedBox(height: DesignTokens.spacingM),
            _SyncProgressSection(status: status),
          ] else if (status.syncStage == 'deferredWifi' &&
              (errorText == null || errorText.isEmpty)) ...[
            const SizedBox(height: DesignTokens.spacingS),
            Text(
              OnDeviceAiStatusScreen.formatSyncStage(status.syncStage),
              style: TextStyleManager.captionStyle(context).copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                fontWeight: DesignTokens.fontWeightMedium,
              ),
            ),
          ],
          if (errorText != null && errorText.isNotEmpty) ...[
            const SizedBox(height: DesignTokens.spacingM),
            Container(
              padding: const EdgeInsets.all(DesignTokens.spacingM),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerLow,
                borderRadius: BorderRadius.circular(DesignTokens.radius),
                border: Border.all(
                  color: theme.colorScheme.error,
                  width: DesignTokens.borderWidthThin,
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.error_outline_rounded,
                    size: DesignTokens.iconSizeMedium,
                    color: interactionColors.informationErrorForeground,
                  ),
                  const SizedBox(width: DesignTokens.spacingS),
                  Expanded(
                    child: Text(
                      errorText,
                      style: TextStyleManager.bodyStyle(context).copyWith(
                        color: interactionColors.informationErrorForeground,
                        fontWeight: DesignTokens.fontWeightMedium,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: DesignTokens.spacingL),
          PremiumButton.primary(
            label: status.isSyncing
                ? OnDeviceAiStatusScreen.formatSyncStage(status.syncStage)
                : 'Check for updates',
            icon: Icons.sync_rounded,
            isLoading: status.isSyncing,
            fullWidth: true,
            onPressed: status.isSyncing ? null : onCheckUpdates,
          ),
        ],
      ),
    );
  }
}

class _SyncProgressSection extends StatelessWidget {
  const _SyncProgressSection({required this.status});

  final SaraKbSyncStatus status;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final stageLabel = OnDeviceAiStatusScreen.formatSyncStage(status.syncStage);
    final bytesLabel = OnDeviceAiStatusScreen.formatDownloadProgressBytes(
      status.downloadedBytes,
      status.totalBytes,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Expanded(
              child: Text(
                stageLabel,
                style: TextStyleManager.labelStyle(context).copyWith(
                  color: theme.colorScheme.onSurface,
                  fontWeight: DesignTokens.fontWeightSemiBold,
                ),
              ),
            ),
            if (bytesLabel != null) ...[
              const SizedBox(width: DesignTokens.spacingS),
              Text(
                bytesLabel,
                style: TextStyleManager.captionStyle(context).copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                  fontWeight: DesignTokens.fontWeightMedium,
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: DesignTokens.spacingS),
        ClipRRect(
          borderRadius: BorderRadius.circular(DesignTokens.compactRadius),
          child: LinearProgressIndicator(
            value: status.progress,
            minHeight: 6,
            backgroundColor: theme.colorScheme.surfaceContainerHighest,
            color: theme.colorScheme.primary,
          ),
        ),
      ],
    );
  }
}
