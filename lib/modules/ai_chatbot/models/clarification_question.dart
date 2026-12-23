enum ClarificationInputType {
  choice,
  money,
  percentage,
  number,
  date,
  duration,
  text
}

class ClarificationOption {
  const ClarificationOption(
      {required this.id, required this.label, required this.value});
  final String id;
  final String label;
  final String value;

  Map<String, dynamic> toJson() => {'id': id, 'label': label, 'value': value};
}

/// Presentation and answer context only. A question never authorizes a record
/// mutation; the completed proposal still goes through financial review.
class ClarificationQuestion {
  const ClarificationQuestion({
    required this.prompt,
    required this.inputType,
    required this.field,
    this.options = const [],
    this.recommendedOptionId,
  });

  final String prompt;
  final ClarificationInputType inputType;
  final String field;
  final List<ClarificationOption> options;
  final String? recommendedOptionId;

  factory ClarificationQuestion.fromJson(Map<String, dynamic> json) {
    String text(Object? value, int limit) {
      if (value is! String || value.trim().isEmpty || value.length > limit) {
        throw const FormatException('Invalid clarification text.');
      }
      return value.trim();
    }

    final rawOptions = json['options'] ?? const [];
    if (rawOptions is! List || rawOptions.length > 4) {
      throw const FormatException('Invalid clarification options.');
    }
    final ids = <String>{};
    final labels = <String>{};
    final values = <String>{};
    String normalized(String value) =>
        value.replaceAll(RegExp(r'\s+'), ' ').toLowerCase();
    final options = <ClarificationOption>[];
    for (final raw in rawOptions) {
      if (raw is! Map) {
        throw const FormatException('Invalid clarification option.');
      }
      final id = text(raw['id'], 50);
      if (!ids.add(id)) {
        throw const FormatException('Duplicate clarification option.');
      }
      final label = text(raw['label'], 80);
      final value = text(raw['value'], 200);
      if (!labels.add(normalized(label)) || !values.add(normalized(value))) {
        throw const FormatException(
            'Clarification alternatives must be distinct.');
      }
      options.add(ClarificationOption(id: id, label: label, value: value));
    }
    final recommended = json['recommendedOptionId'];
    if (recommended != null &&
        (recommended is! String || !ids.contains(recommended))) {
      throw const FormatException('Invalid recommended option.');
    }
    return ClarificationQuestion(
      prompt: text(json['prompt'], 300),
      field: text(json['field'], 80),
      inputType: ClarificationInputType.values.firstWhere(
        (type) => type.name == json['inputType'],
        orElse: () => ClarificationInputType.text,
      ),
      options: List.unmodifiable(options),
      recommendedOptionId: recommended as String?,
    );
  }

  Map<String, dynamic> toJson() => {
        'prompt': prompt,
        'field': field,
        'inputType': inputType.name,
        'options': options.map((option) => option.toJson()).toList(),
        if (recommendedOptionId != null)
          'recommendedOptionId': recommendedOptionId,
      };
}
