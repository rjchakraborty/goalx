import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import '../models/clarification_question.dart';

class ClarificationQuestionCard extends StatefulWidget {
  const ClarificationQuestionCard({
    super.key,
    required this.question,
    required this.onAnswer,
    this.contextMessage,
    this.enabled = true,
    this.answerController,
    this.answerFocusNode,
    this.answerSuffix,
    this.answerError,
    this.onManualInput,
  });

  final ClarificationQuestion question;
  final Future<void> Function(String answer) onAnswer;
  final String? contextMessage;
  final bool enabled;
  final TextEditingController? answerController;
  final FocusNode? answerFocusNode;
  final Widget? answerSuffix;
  final String? answerError;
  final VoidCallback? onManualInput;

  @override
  State<ClarificationQuestionCard> createState() =>
      _ClarificationQuestionCardState();
}

class _ClarificationQuestionCardState extends State<ClarificationQuestionCard> {
  late TextEditingController _input;
  late FocusNode _focus;
  late bool _custom;
  String? _selected;
  bool _submitting = false;
  bool _updating = false;
  int _revision = 0;

  bool get _enabled => widget.enabled && !_submitting;
  String get _inputId => 'clarification-free-input';
  String get _answer {
    if (_input.text.trim().isNotEmpty) return _input.text.trim();
    for (final option in widget.question.options) {
      if (option.id == _selected) return option.value;
    }
    return '';
  }

  @override
  void initState() {
    super.initState();
    _input = widget.answerController ?? TextEditingController();
    _focus = widget.answerFocusNode ?? FocusNode();
    _custom = widget.question.options.isEmpty || _input.text.isNotEmpty;
    _input.addListener(_inputChanged);
  }

  void _inputChanged() {
    if (_updating || !mounted) return;
    setState(() {
      if (_input.text.isNotEmpty) {
        _selected = null;
        _custom = true;
      }
    });
  }

  void _update(VoidCallback change) {
    _updating = true;
    try {
      setState(change);
    } finally {
      _updating = false;
    }
  }

  @override
  void dispose() {
    _input.removeListener(_inputChanged);
    if (widget.answerController == null) _input.dispose();
    if (widget.answerFocusNode == null) _focus.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant ClarificationQuestionCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.answerController != widget.answerController) {
      _revision++;
      _input.removeListener(_inputChanged);
      if (oldWidget.answerController == null) _input.dispose();
      _input = widget.answerController ?? TextEditingController();
      _input.addListener(_inputChanged);
    }
    if (oldWidget.answerFocusNode != widget.answerFocusNode) {
      if (oldWidget.answerFocusNode == null) _focus.dispose();
      _focus = widget.answerFocusNode ?? FocusNode();
    }
    if (jsonEncode(oldWidget.question.toJson()) !=
        jsonEncode(widget.question.toJson())) {
      _revision++;
      _selected = null;
      _updating = true;
      _input.clear();
      _updating = false;
      _custom = widget.question.options.isEmpty;
    } else if (oldWidget.answerController != widget.answerController) {
      _selected = null;
      _custom = widget.question.options.isEmpty || _input.text.isNotEmpty;
    }
  }

  void _choose(String id) {
    if (!_enabled) return;
    widget.onManualInput?.call();
    FocusScope.of(context).unfocus();
    _update(() {
      _input.clear();
      _selected = id;
      _custom = false;
    });
  }

  void _openInput() {
    if (!_enabled) return;
    widget.onManualInput?.call();
    _update(() {
      _selected = null;
      _custom = true;
    });
    final revision = _revision;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _enabled && revision == _revision) _focus.requestFocus();
    });
  }

  Future<void> _pickDate() async {
    if (!_enabled) return;
    widget.onManualInput?.call();
    FocusScope.of(context).unfocus();
    final revision = _revision;
    final input = _input;
    final originalText = input.text;
    final parsed = DateTime.tryParse(_input.text);
    final initial = parsed != null && parsed.year >= 1900 && parsed.year <= 2100
        ? parsed
        : DateTime.now();
    final date = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(1900),
      lastDate: DateTime(2100, 12, 31),
    );
    if (!mounted ||
        !_enabled ||
        date == null ||
        revision != _revision ||
        !identical(input, _input) ||
        input.text != originalText) {
      return;
    }
    _update(() {
      _selected = null;
      _custom = true;
      _input.text =
          '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
    });
  }

  Future<void> _submit() async {
    final answer = _answer;
    if (!_enabled || answer.isEmpty) return;
    FocusScope.of(context).unfocus();
    setState(() => _submitting = true);
    try {
      await widget.onAnswer(answer);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final question = widget.question;
    final options = [
      ...question.options.where((o) => o.id == question.recommendedOptionId),
      ...question.options.where((o) => o.id != question.recommendedOptionId),
    ];
    final calendar = question.inputType == ClarificationInputType.date;
    String normalized(String text) => text
        .replaceAll('**', '')
        .replaceFirst(RegExp(r'^\s*Question:\s*', caseSensitive: false), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final contextMessage = widget.contextMessage?.trim() ?? '';
    final showContext = contextMessage.isNotEmpty &&
        normalized(contextMessage) != normalized(question.prompt);
    final label = switch (question.inputType) {
      ClarificationInputType.money => 'Amount',
      ClarificationInputType.percentage => 'Percentage',
      ClarificationInputType.number => 'Number',
      ClarificationInputType.date => 'Date',
      ClarificationInputType.duration => 'Duration',
      _ => 'Your answer',
    };
    return Semantics(
      container: true,
      explicitChildNodes: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showContext) ...[
            MarkdownBody(
              data: contextMessage,
              styleSheet: MarkdownStyleSheet.fromTheme(theme).copyWith(
                p: theme.textTheme.bodyMedium
                    ?.copyWith(color: theme.colorScheme.onSurface),
              ),
            ),
            const SizedBox(height: 12),
          ],
          Text(question.prompt, style: theme.textTheme.titleMedium),
          const SizedBox(height: 12),
          if (options.isNotEmpty)
            RadioGroup<String>(
              groupValue: _selected,
              onChanged: (value) {
                if (value != null) _choose(value);
              },
              child: Material(
                type: MaterialType.transparency,
                child: Column(children: [
                  for (final option in options)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: RadioListTile<String>(
                        key: ValueKey('clarification-option-${option.id}'),
                        value: option.id,
                        enabled: _enabled,
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 4),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                            side: BorderSide(
                                color: _selected == option.id
                                    ? theme.colorScheme.primary
                                    : theme.colorScheme.outlineVariant)),
                        title: Text(option.label),
                        subtitle: option.id == question.recommendedOptionId
                            ? Text('Recommended',
                                style: theme.textTheme.labelMedium
                                    ?.copyWith(color: theme.colorScheme.primary))
                            : null,
                      ),
                    ),
                ]),
              ),
            ),
          if (!_custom)
            TextButton.icon(
              key: const ValueKey('clarification-custom-answer'),
              onPressed: _enabled ? _openInput : null,
              icon: const Icon(Icons.edit_outlined),
              label: const Text('Write another answer'),
            ),
          if (_custom) ...[
            Semantics(
              container: true,
              identifier: _inputId,
              child: TextField(
                key: ValueKey(_inputId),
                controller: _input,
                focusNode: _focus,
                enabled: _enabled,
                onTapOutside: (_) => FocusScope.of(context).unfocus(),
                onChanged: (_) => widget.onManualInput?.call(),
                keyboardType: TextInputType.text,
                textInputAction: TextInputAction.done,
                minLines: 1,
                maxLines: 3,
                decoration: InputDecoration(
                  labelText: label,
                  suffixIcon: calendar
                      ? Row(mainAxisSize: MainAxisSize.min, children: [
                          IconButton(
                            tooltip: 'Choose a date',
                            onPressed: _enabled ? _pickDate : null,
                            icon: const Icon(Icons.calendar_today_outlined),
                          ),
                          if (widget.answerSuffix != null) widget.answerSuffix!,
                        ])
                      : widget.answerSuffix,
                  errorText: widget.answerError,
                ),
              ),
            ),
          ],
          const SizedBox(height: 12),
          FilledButton(
            key: const ValueKey('clarification-submit'),
            onPressed: _enabled && _answer.isNotEmpty ? _submit : null,
            child: _submitting
                ? const SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : const Text('Continue'),
          ),
        ],
      ),
    );
  }
}
