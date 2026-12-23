import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/savings_goal.dart';
import '../theme/design_tokens.dart';

/// A form-aligned interval input with optional direct entry and step controls.
class RecurrenceIntervalField extends StatelessWidget {
  const RecurrenceIntervalField({
    super.key,
    required this.controller,
    required this.frequency,
    required this.semanticsIdentifier,
    required this.fieldKey,
    this.enabled = true,
    this.label = 'Repeat every',
    this.validator,
  });

  static const int minimum = 1;
  static const int maximum = 365;

  final TextEditingController controller;
  final RecurrenceFrequency frequency;
  final String semanticsIdentifier;
  final Key fieldKey;
  final bool enabled;
  final String label;
  final FormFieldValidator<String>? validator;

  String _unitFor(int? value) {
    final singular = switch (frequency) {
      RecurrenceFrequency.daily => 'day',
      RecurrenceFrequency.weekly => 'week',
      RecurrenceFrequency.monthly => 'month',
      RecurrenceFrequency.quarterly => 'quarter',
      RecurrenceFrequency.halfYearly => 'half-year',
      RecurrenceFrequency.yearly => 'year',
    };
    return value == 1 ? singular : '${singular}s';
  }

  void _setValue(int value) {
    final text = value.clamp(minimum, maximum).toString();
    HapticFeedback.selectionClick();
    controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: controller,
      builder: (context, editingValue, _) {
        final value = int.tryParse(editingValue.text.trim());
        final canDecrease = enabled && value != null && value > minimum;
        final canIncrease = enabled && (value == null || value < maximum);

        return Semantics(
          identifier: semanticsIdentifier,
          textField: true,
          child: TextFormField(
            key: fieldKey,
            controller: controller,
            enabled: enabled,
            keyboardType: TextInputType.number,
            textInputAction: TextInputAction.done,
            inputFormatters: [
              FilteringTextInputFormatter.digitsOnly,
              LengthLimitingTextInputFormatter(3),
            ],
            decoration: InputDecoration(
              labelText: label,
              prefixIcon: const Icon(Icons.repeat_one_rounded),
              suffixText: _unitFor(value),
              suffixStyle: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                    fontWeight: FontWeight.w500,
                  ),
              suffixIconConstraints: const BoxConstraints.tightFor(width: 96),
              suffixIcon: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    key: ValueKey('$semanticsIdentifier-decrease'),
                    onPressed: canDecrease ? () => _setValue(value - 1) : null,
                    tooltip: 'Decrease repeat interval',
                    icon: const Icon(
                      Icons.remove_rounded,
                      size: DesignTokens.iconSizeMedium,
                    ),
                  ),
                  IconButton(
                    key: ValueKey('$semanticsIdentifier-increase'),
                    onPressed: canIncrease
                        ? () => _setValue(value == null ? minimum : value + 1)
                        : null,
                    tooltip: 'Increase repeat interval',
                    icon: const Icon(
                      Icons.add_rounded,
                      size: DesignTokens.iconSizeMedium,
                    ),
                  ),
                ],
              ),
            ),
            validator: validator ??
                (value) {
                  final interval = int.tryParse(value?.trim() ?? '');
                  if (interval == null ||
                      interval < minimum ||
                      interval > maximum) {
                    return 'Use $minimum–$maximum';
                  }
                  return null;
                },
          ),
        );
      },
    );
  }
}
