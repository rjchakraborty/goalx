import 'package:flutter/material.dart';

import '../services/legacy_finance_review.dart';
import '../theme/design_tokens.dart';

/// Collects an explicit choice only. The caller revalidates the bound review
/// and preserves an archive before replacing any financial records.
class LegacyFinanceReviewDialog extends StatelessWidget {
  const LegacyFinanceReviewDialog({
    super.key,
    required this.onChoice,
    required this.onCancel,
    this.review,
  });

  final ValueChanged<LegacyFinanceReviewChoice> onChoice;
  final VoidCallback onCancel;
  final LegacyFinanceReview? review;

  @override
  Widget build(BuildContext context) {
    final records = review?.snapshot;
    return AlertDialog(
      scrollable: true,
      title: const Text('Review older changes'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('Some older changes need your choice before syncing.'),
          if (records != null) ...[
            const SizedBox(height: DesignTokens.spacingS),
            Text('On this device:\nAccounts: ${records['accounts']!.length}\n'
                'Goals: ${records['savings_goals']!.length}\n'
                'Transactions: ${records['transactions']!.length}'),
          ],
          const SizedBox(height: DesignTokens.spacingL),
          OutlinedButton(
            key: const ValueKey('legacy-finance-use-cloud'),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, DesignTokens.minTouchTarget),
            ),
            onPressed: () => onChoice(LegacyFinanceReviewChoice.cloud),
            child: const Text('Use cloud records', textAlign: TextAlign.center),
          ),
          const SizedBox(height: DesignTokens.spacingS),
          const Text(
              'Replace this device’s financial records with the cloud records. '
              'Your current device records and pending changes will be kept in a protected archive.'),
          const SizedBox(height: DesignTokens.spacingL),
          OutlinedButton(
            key: const ValueKey('legacy-finance-use-device'),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, DesignTokens.minTouchTarget),
            ),
            onPressed: () => onChoice(LegacyFinanceReviewChoice.device),
            child: const Text('Use this device’s records',
                textAlign: TextAlign.center),
          ),
          const SizedBox(height: DesignTokens.spacingS),
          const Text(
              'Replace all cloud financial records with this device’s records as shown now. '
              'The previous cloud records will be retained.'),
        ],
      ),
      actions: [
        TextButton(
          key: const ValueKey('legacy-finance-cancel'),
          onPressed: onCancel,
          child: const Text('Cancel'),
        ),
      ],
    );
  }
}
