import 'package:flutter/material.dart';
import 'package:goal_x/theme/design_tokens.dart';

/// Uses the app theme and native text scaling; no birth date is collected.
class SaathiAdultDialog extends StatelessWidget {
  const SaathiAdultDialog({super.key});

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Before we chat'),
        content: const SingleChildScrollView(
          child: Text(
            'GoalX’s AI guidance is available to people aged 18 and over.\n\n'
            'Sara runs on-device using local models, keeping your messages and '
            'financial records on your device for educational guidance about your '
            'goals. Guidance can still be inaccurate—please don’t share passwords '
            'or bank login details.\n\n'
            'We save your age confirmation, not your birth date.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Not now'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.all(DesignTokens.spacingL),
              minimumSize: const Size(0, DesignTokens.minTouchTarget),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(DesignTokens.buttonRadius),
              ),
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('I am 18 or older', textAlign: TextAlign.center),
          ),
        ],
      );
}

class DeleteGoalXAccountDialog extends StatelessWidget {
  const DeleteGoalXAccountDialog({super.key});

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Delete GoalX account?'),
        content: const SingleChildScrollView(
          child: Text(
            'This permanently deletes your sign-in account, profile, synced finance '
            'records, conversations, AI usage and update registrations. Access is '
            'blocked when your request is accepted. Cloud erasure is normally completed '
            'within 24 hours. Records on this device are cleared; exported backups '
            'and copies on other devices remain under your control. Provider security '
            'logs and backups follow their own retention. We retain your account ID, '
            'deletion request IDs, minimal recovery records and completion time '
            'to prevent stale access and finish interrupted requests. '
            'This cannot be undone.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.all(DesignTokens.spacingL),
              minimumSize: const Size(0, DesignTokens.minTouchTarget),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(DesignTokens.buttonRadius),
              ),
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete account and data',
                textAlign: TextAlign.center),
          ),
        ],
      );
}
