import 'package:flutter/material.dart';

import 'package:goal_x/modules/ai_chatbot/on_device/sara_on_device_engine.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/sync/sara_kb_sync_manager.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/ui/on_device_ai_status_screen.dart';

/// Displays Sara's on-device AI readiness, Indian finance knowledge coverage,
/// local storage usage, and delta-pack sync controls.
class BillingScreen extends StatefulWidget {
  const BillingScreen({super.key, this.engine});

  final SaraOnDeviceEngine? engine;

  @override
  State<BillingScreen> createState() => _BillingScreenState();
}

class _BillingScreenState extends State<BillingScreen> {
  late final SaraOnDeviceEngine _engine;

  @override
  void initState() {
    super.initState();
    _engine = widget.engine ?? SaraOnDeviceEngine.instance;
    _engine.ensureInitialized();
  }

  @override
  Widget build(BuildContext context) {
    final syncManager = _engine.syncManager;
    return ValueListenableBuilder<SaraKbSyncStatus>(
      valueListenable: syncManager.statusListenable,
      builder: (context, status, _) {
        return OnDeviceAiStatusScreen(
          status: status,
          onWifiOnlyChanged: syncManager.setWifiOnlyModelDownload,
          onCheckUpdates: () {
            syncManager.checkForUpdates(includeModelDownload: true);
          },
        );
      },
    );
  }
}
