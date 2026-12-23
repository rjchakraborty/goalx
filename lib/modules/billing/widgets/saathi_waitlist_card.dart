import 'package:flutter/material.dart';

import 'package:goal_x/modules/billing/services/saathi_waitlist_service.dart';
import 'package:goal_x/theme/design_tokens.dart';
import 'package:goal_x/theme/interaction_state_colors.dart';
import 'package:goal_x/theme/text_style_manager.dart';
import 'package:goal_x/widgets/premium/premium_widgets.dart';

class SaathiWaitlistCard extends StatefulWidget {
  const SaathiWaitlistCard({
    super.key,
    required this.allowanceExhausted,
    this.service,
  });

  final bool allowanceExhausted;
  final SaathiWaitlistService? service;

  @override
  State<SaathiWaitlistCard> createState() => _SaathiWaitlistCardState();
}

class _SaathiWaitlistCardState extends State<SaathiWaitlistCard> {
  late final SaathiWaitlistService _service;
  late final TextEditingController _emailController;
  SaathiWaitlistEntry? _entry;
  bool _loading = true;
  bool _saving = false;
  bool _editing = false;
  bool _loadFailed = false;
  String? _statusError;
  String? _validationError;

  @override
  void initState() {
    super.initState();
    _service = widget.service ?? SaathiWaitlistService();
    _emailController = TextEditingController(
      text: _service.accountEmail?.trim() ?? '',
    );
    _load();
  }

  @override
  void dispose() {
    _emailController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadFailed = false;
      _statusError = null;
    });
    try {
      final entry = await _service.load();
      if (!mounted) return;
      _entry = entry;
      if (entry != null) _emailController.text = entry.email;
    } catch (_) {
      if (!mounted) return;
      _loadFailed = true;
      _statusError = 'Could not check your waitlist status. Try again.';
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _join() async {
    final email = _emailController.text.trim();
    if (!isValidSaathiWaitlistEmail(email)) {
      setState(() => _validationError = 'Enter a valid email address.');
      return;
    }
    setState(() {
      _saving = true;
      _loadFailed = false;
      _statusError = null;
      _validationError = null;
    });
    try {
      final entry = await _service.join(
        email: email,
        source: widget.allowanceExhausted ? 'allowance_exhausted' : 'ai_usage',
      );
      if (!mounted) return;
      setState(() {
        _entry = entry;
        _editing = false;
      });
    } on SaathiWaitlistException catch (error) {
      if (mounted) setState(() => _statusError = error.message);
    } catch (_) {
      if (mounted) {
        setState(() => _statusError =
            'Could not join the waitlist. Check your connection and try again.');
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _leave() async {
    setState(() {
      _saving = true;
      _statusError = null;
    });
    try {
      final entry = await _service.leave();
      if (!mounted) return;
      setState(() {
        _entry = entry;
        _editing = false;
      });
    } on SaathiWaitlistException catch (error) {
      if (mounted) setState(() => _statusError = error.message);
    } catch (_) {
      if (mounted) {
        setState(() => _statusError =
            'Could not leave the waitlist. Check your connection and try again.');
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _editEmail() {
    setState(() {
      _editing = true;
      _statusError = null;
      _validationError = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final interactionColors = InteractionStateColors.of(context);
    final joined = _entry?.active == true;

    return PremiumCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                joined ? Icons.mark_email_read_outlined : Icons.auto_awesome,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      joined
                          ? 'You’re on the Sara waitlist'
                          : widget.allowanceExhausted
                              ? 'Need more Sara credits?'
                              : 'Want more from Sara?',
                      style: TextStyleManager.subtitleStyle(context),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      joined
                          ? 'We’ll email you when higher daily limits and subscriptions launch.'
                          : 'Join the waitlist for higher daily limits. We’ll email you when subscriptions launch.',
                      style: TextStyleManager.bodyStyle(context),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          if (_loading)
            const Center(
              child: Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: CircularProgressIndicator(),
              ),
            )
          else if (joined && !_editing) ...[
            Semantics(
              liveRegion: true,
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: interactionColors.informationBackground,
                  borderRadius: BorderRadius.circular(DesignTokens.radius),
                  border: Border.all(
                    color: interactionColors.informationBorder,
                    width: DesignTokens.borderWidthMedium,
                  ),
                ),
                child: Text(
                  'Launch updates will go to ${_entry!.email}',
                  style: TextStyleManager.bodyStyle(context).copyWith(
                    color: interactionColors.informationForeground,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                TextButton(
                  key: const ValueKey('saathi-waitlist-change-email'),
                  onPressed: _saving ? null : _editEmail,
                  child: const Text('Change email'),
                ),
                TextButton(
                  key: const ValueKey('saathi-waitlist-leave'),
                  onPressed: _saving ? null : _leave,
                  child: const Text('Leave waitlist'),
                ),
              ],
            ),
          ] else ...[
            Semantics(
              identifier: 'saathi-waitlist-email',
              textField: true,
              child: TextField(
                key: const ValueKey('saathi-waitlist-email'),
                controller: _emailController,
                enabled: !_saving,
                keyboardType: TextInputType.emailAddress,
                textInputAction: TextInputAction.done,
                autofillHints: const [AutofillHints.email],
                autocorrect: false,
                enableSuggestions: false,
                onChanged: (_) {
                  if (_validationError != null || _statusError != null) {
                    setState(() {
                      _loadFailed = false;
                      _statusError = null;
                      _validationError = null;
                    });
                  }
                },
                onSubmitted: (_) {
                  if (!_saving) _join();
                },
                decoration: InputDecoration(
                  labelText: 'Notification email',
                  hintText: 'you@example.com',
                  errorText: _validationError,
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'This can differ from your GoalX sign-in email. It won’t change your account.',
              style: TextStyleManager.captionStyle(context),
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                key: const ValueKey('saathi-waitlist-join'),
                onPressed: _saving ? null : _join,
                child: _saving
                    ? const SizedBox.square(
                        dimension: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Text(
                        joined
                            ? 'Update notification email'
                            : 'Notify me when subscriptions launch',
                        textAlign: TextAlign.center,
                      ),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'By joining, you agree to receive a Sara subscription launch update at this email. No payment is required.',
              style: TextStyleManager.captionStyle(context),
            ),
            if (_entry != null && !_entry!.active) ...[
              const SizedBox(height: 8),
              Text(
                'You previously left the waitlist. Joining again restores email consent.',
                style: TextStyleManager.captionStyle(context),
              ),
            ],
          ],
          if (_statusError != null) ...[
            const SizedBox(height: 8),
            Semantics(
              liveRegion: true,
              child: Text(
                _statusError!,
                style: TextStyleManager.bodyStyle(context).copyWith(
                  color: interactionColors.informationErrorForeground,
                ),
              ),
            ),
            if (_loadFailed)
              TextButton.icon(
                onPressed: _saving ? null : _load,
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('Try again'),
              ),
          ],
        ],
      ),
    );
  }
}
