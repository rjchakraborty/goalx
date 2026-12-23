import 'package:flutter/material.dart';
import 'package:goal_x/utils/common_utils.dart';
import 'package:get/get.dart';
import 'package:goal_x/theme/design_tokens.dart';
import 'package:goal_x/theme/interaction_state_colors.dart';
import 'package:goal_x/theme/text_style_manager.dart';
import 'package:goal_x/widgets/premium/premium_widgets.dart';
import 'package:url_launcher/url_launcher.dart';

/// A feedback bottom sheet for users to submit feedback.
///
/// Shows a simple form with feedback type selection, description field,
/// and optional contact info for follow-up.
class FeedbackSheet extends StatefulWidget {
  const FeedbackSheet({super.key});

  /// Shows the feedback sheet as a bottom sheet.
  static Future<void> show() async {
    await Get.bottomSheet(
      const FeedbackSheet(),
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
    );
  }

  @override
  State<FeedbackSheet> createState() => _FeedbackSheetState();
}

class _FeedbackSheetState extends State<FeedbackSheet> {
  final TextEditingController _feedbackController = TextEditingController();
  final TextEditingController _contactController = TextEditingController();
  final RxBool isSubmitting = false.obs;
  final Rx<FeedbackType> selectedType = FeedbackType.suggestion.obs;

  @override
  void dispose() {
    _feedbackController.dispose();
    _contactController.dispose();
    super.dispose();
  }

  Future<void> _submitFeedback() async {
    final feedback = _feedbackController.text.trim();
    if (feedback.isEmpty) {
      CommonUtils.showCommonToast(
        'Missing Feedback',
        'Please describe your feedback before submitting.',
      );
      return;
    }

    isSubmitting.value = true;

    try {
      // Build email content
      final contact = _contactController.text.trim();
      final typeLabel = selectedType.value.label;
      final emailBody = '''
Feedback Type: $typeLabel

Feedback:
$feedback

${contact.isNotEmpty ? 'Contact: $contact' : '(No contact provided)'}
''';

      // Launch email client
      final emailUri = Uri(
        scheme: 'mailto',
        path: 'feedback@goalx.app',
        queryParameters: {
          'subject': 'GoalX Feedback: $typeLabel',
          'body': emailBody,
        },
      );

      if (await canLaunchUrl(emailUri)) {
        await launchUrl(emailUri);
        Get.back();
        CommonUtils.showCommonToast(
          'Thank You!',
          'Your feedback helps us improve GoalX.',
        );
      } else {
        // Fallback: copy to clipboard or show alternative
        CommonUtils.showCommonToast(
          'Email Unavailable',
          'Please email your feedback to feedback@goalx.app',
          duration: const Duration(seconds: 5),
        );
      }
    } catch (e) {
      CommonUtils.showCommonToast(
        'Error',
        'Could not send feedback. Please try again.',
      );
    } finally {
      isSubmitting.value = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final interactionColors = InteractionStateColors.of(context);
    final bottomPadding = MediaQuery.of(context).viewInsets.bottom;

    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.85,
      ),
      decoration: BoxDecoration(
        color: colorScheme.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: SingleChildScrollView(
        child: Padding(
          padding: EdgeInsets.only(
            left: 20,
            right: 20,
            top: 20,
            bottom: 20 + bottomPadding,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Handle
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: colorScheme.outline.withOpacity(0.3),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 20),

              // Header
              Row(
                children: [
                  Icon(
                    Icons.feedback_outlined,
                    color: colorScheme.primary,
                    size: 28,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Send Feedback',
                          style: TextStyleManager.titleStyle(context).copyWith(
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        Text(
                          'Help us improve GoalX',
                          style: TextStyleManager.captionStyle(context),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 24),

              // Feedback Type Selection
              Text(
                'What type of feedback?',
                style: TextStyleManager.bodyStyle(context).copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 12),
              Obx(() => Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: FeedbackType.values.map((type) {
                      final isSelected = selectedType.value == type;
                      return ChoiceChip(
                        label: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              type.icon,
                              size: 16,
                              color: isSelected
                                  ? interactionColors.selectedForeground
                                  : colorScheme.onSurfaceVariant,
                            ),
                            const SizedBox(width: 6),
                            Text(type.label),
                          ],
                        ),
                        selected: isSelected,
                        onSelected: (_) => selectedType.value = type,
                        selectedColor: interactionColors.selectedBackground,
                        backgroundColor: colorScheme.surfaceContainerHighest,
                        labelStyle: TextStyle(
                          color: isSelected
                              ? interactionColors.selectedForeground
                              : colorScheme.onSurfaceVariant,
                          fontWeight:
                              isSelected ? FontWeight.w600 : FontWeight.normal,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius:
                              BorderRadius.circular(DesignTokens.radius),
                          side: BorderSide(
                            color: isSelected
                                ? interactionColors.selectedBorder
                                : Colors.transparent,
                          ),
                        ),
                      );
                    }).toList(),
                  )),
              const SizedBox(height: 20),

              // Feedback Input
              Text(
                'Describe your feedback',
                style: TextStyleManager.bodyStyle(context).copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _feedbackController,
                maxLines: 4,
                maxLength: 1000,
                textInputAction: TextInputAction.newline,
                decoration: InputDecoration(
                  hintText: 'Tell us what you think...',
                  hintStyle: TextStyleManager.captionStyle(context),
                  filled: true,
                  fillColor: colorScheme.surfaceContainerHighest,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(DesignTokens.radius),
                    borderSide: BorderSide.none,
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(DesignTokens.radius),
                    borderSide: BorderSide(
                      color: colorScheme.primary,
                      width: 1.5,
                    ),
                  ),
                  contentPadding: const EdgeInsets.all(16),
                ),
              ),
              const SizedBox(height: 16),

              // Contact Info (Optional)
              Text(
                'Contact for follow-up (optional)',
                style: TextStyleManager.bodyStyle(context).copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _contactController,
                keyboardType: TextInputType.emailAddress,
                decoration: InputDecoration(
                  hintText: 'Email or other contact',
                  hintStyle: TextStyleManager.captionStyle(context),
                  filled: true,
                  fillColor: colorScheme.surfaceContainerHighest,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(DesignTokens.radius),
                    borderSide: BorderSide.none,
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(DesignTokens.radius),
                    borderSide: BorderSide(
                      color: colorScheme.primary,
                      width: 1.5,
                    ),
                  ),
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 14,
                  ),
                  prefixIcon: Icon(
                    Icons.email_outlined,
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              const SizedBox(height: 24),

              // Submit Button
              Obx(() => PremiumButton.primary(
                    label: 'Submit Feedback',
                    icon: Icons.send_outlined,
                    onPressed: _submitFeedback,
                    isLoading: isSubmitting.value,
                    fullWidth: true,
                  )),
              const SizedBox(height: 12),

              // Privacy Note
              Center(
                child: Text(
                  'Your feedback may be used to improve the app.',
                  style: TextStyleManager.captionStyle(context).copyWith(
                    fontSize: 11,
                  ),
                  textAlign: TextAlign.center,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Types of feedback users can submit.
enum FeedbackType {
  bug('Bug Report', Icons.bug_report_outlined),
  suggestion('Suggestion', Icons.lightbulb_outline_rounded),
  feature('Feature Request', Icons.add_circle_outline_rounded),
  other('Other', Icons.help_outline_rounded);

  const FeedbackType(this.label, this.icon);

  final String label;
  final IconData icon;
}
