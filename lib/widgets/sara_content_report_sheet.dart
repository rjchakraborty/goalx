import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:goal_x/models/chat_message.dart';

/// Sends only the selected response and the explanation approved in this sheet.
class SaraContentReportSheet extends StatefulWidget {
  const SaraContentReportSheet({super.key, required this.message});

  final ChatMessage message;

  static Future<void> show(BuildContext context, ChatMessage message) =>
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (_) => SaraContentReportSheet(message: message),
      );

  @override
  State<SaraContentReportSheet> createState() => _SaraContentReportSheetState();
}

class _SaraContentReportSheetState extends State<SaraContentReportSheet> {
  final _form = GlobalKey<FormState>();
  final _details = TextEditingController();
  final _owner = FirebaseAuth.instance.currentUser?.uid;
  DocumentReference<Map<String, dynamic>>? _report;
  String? _submittedDetails;
  bool _sending = false;
  bool _sent = false;
  String? _error;

  String get _response => widget.message.text.length > 16000
      ? widget.message.text.substring(0, 16000)
      : widget.message.text;

  @override
  void dispose() {
    _details.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_sending || _sent || !_form.currentState!.validate()) return;
    final user = FirebaseAuth.instance.currentUser;
    if (_owner == null || user?.uid != _owner || user!.isAnonymous) {
      setState(() => _error = 'Sign in again before sending this report.');
      return;
    }
    final details = _submittedDetails ??= _details.text.trim();
    final report = _report ??= FirebaseFirestore.instance
        .collection('users')
        .doc(_owner)
        .collection('ai_content_reports')
        .doc();
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      // Online transactions acknowledge server acceptance and reuse one report
      // identity on retry. They never enqueue an unacknowledged success offline.
      await FirebaseFirestore.instance.runTransaction((transaction) async {
        if (FirebaseAuth.instance.currentUser?.uid != _owner) {
          throw StateError('The signed-in account changed.');
        }
        final existing = await transaction.get(report);
        if (existing.exists) return;
        transaction.set(report, {
          'messageId': widget.message.storageId,
          'response': _response,
          'responseTruncated': widget.message.text.length > 16000,
          'details': details,
          'createdAt': FieldValue.serverTimestamp(),
        });
      });
      if (mounted) setState(() => _sent = true);
    } catch (_) {
      if (mounted) {
        setState(() => _error =
            'Report not confirmed. Check your connection and try again.');
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
            24, 24, 24, 24 + MediaQuery.viewInsetsOf(context).bottom),
        child: Form(
          key: _form,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_sent ? 'Report received' : 'Report Sara response',
                  style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 16),
              if (_sent)
                const Text('Your report was sent to GoalX support for review.')
              else ...[
                const Text(
                    'Report harmful, offensive or misleading content. Sending shares the selected response and your explanation with GoalX support. Other messages are not included.'),
                const SizedBox(height: 12),
                ExpansionTile(
                  title: const Text('Selected response'),
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(12),
                      child: SelectableText(
                        _response,
                        semanticsLabel: kIsWeb ? _response : null,
                      ),
                    )
                  ],
                ),
                if (widget.message.text.length > 16000)
                  const Text(
                      'Only the first 16,000 characters will be included.'),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _details,
                  autovalidateMode: AutovalidateMode.onUserInteraction,
                  enabled: !_sending && _report == null,
                  minLines: 2,
                  maxLines: 4,
                  maxLength: 1000,
                  decoration: const InputDecoration(
                      labelText: 'What is wrong with this response?'),
                  validator: (value) => (value ?? '').trim().isEmpty
                      ? 'Explain what you want to report.'
                      : null,
                ),
                if (_error != null)
                  Text(_error!,
                      style: TextStyle(
                          color: Theme.of(context).colorScheme.error)),
                const SizedBox(height: 12),
                FilledButton(
                  onPressed: _sending ? null : _submit,
                  child: Text(_sending ? 'Sending report…' : 'Send report'),
                ),
              ],
              TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: Text(_sent ? 'Done' : 'Close')),
            ],
          ),
        ),
      );
}
