import 'package:flutter/material.dart';
import '../services/account_deletion_request.dart';
import '../theme/design_tokens.dart';

/// Keeps the existing Navigator mounted, while hiding its data and semantics.
/// Neither a back gesture nor another route can reveal an uncertain owner.
class AccountDeletionRecoveryGate extends StatelessWidget {
  const AccountDeletionRecoveryGate(
      {super.key,
      required this.state,
      required this.busy,
      required this.onRetry,
      required this.child});
  final AccountDeletionResolution? state;
  final bool busy;
  final Future<void> Function()? onRetry;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final hold = state != null || busy;
    return Stack(fit: StackFit.expand, children: [
      ExcludeFocus(
          excluding: hold, child: Offstage(offstage: hold, child: child)),
      if (hold)
        AccountDeletionRecoveryScreen(
            accepted: state == AccountDeletionResolution.accepted,
            busy: busy,
            onRetry: onRetry),
    ]);
  }
}

class AccountDeletionRecoveryScreen extends StatefulWidget {
  const AccountDeletionRecoveryScreen(
      {super.key,
      required this.accepted,
      required this.busy,
      required this.onRetry});
  final bool accepted;
  final bool busy;
  final Future<void> Function()? onRetry;

  @override
  State<AccountDeletionRecoveryScreen> createState() =>
      _AccountDeletionRecoveryScreenState();
}

class _AccountDeletionRecoveryScreenState
    extends State<AccountDeletionRecoveryScreen> {
  bool _checking = false;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) FocusManager.instance.primaryFocus?.unfocus();
    });
  }

  Future<void> _retry() async {
    if (_checking || widget.busy || widget.onRetry == null) return;
    setState(() => _checking = true);
    try {
      await widget.onRetry!();
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final working = widget.busy || _checking;
    return Scaffold(
        body: SafeArea(
            child: Center(
                child: SingleChildScrollView(
      padding: const EdgeInsets.all(DesignTokens.spacingL),
      child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.shield_outlined,
                size: 36, color: Theme.of(context).colorScheme.primary),
            const SizedBox(height: DesignTokens.spacingL),
            Semantics(
                liveRegion: true,
                child: Text(
                    widget.accepted
                        ? 'Finish account cleanup'
                        : 'Deletion needs verification',
                    style: Theme.of(context).textTheme.headlineSmall,
                    textAlign: TextAlign.center)),
            const SizedBox(height: DesignTokens.spacingL),
            Text(
                widget.accepted
                    ? 'Your deletion request was accepted. Local cleanup has not '
                        'finished. Your records will stay closed until cleanup completes.'
                    : 'GoalX could not confirm your deletion request. Your records '
                        'will stay closed until the result is verified. Checking status '
                        'reuses the same request.',
                textAlign: TextAlign.center),
            const SizedBox(height: DesignTokens.spacingL),
            FilledButton(
                onPressed: working || widget.onRetry == null ? null : _retry,
                style: FilledButton.styleFrom(
                    minimumSize: const Size(0, DesignTokens.minTouchTarget)),
                child: working
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : Text(
                        widget.accepted ? 'Finish cleanup' : 'Check status')),
          ])),
    ))));
  }
}
