enum FieldType { text, number, date, dropdown, slider, currency }

enum QuestionCategory {
  retirementPlanning,
  emergencyFund,
  debtManagement,
  investmentStrategy,
  fireCalculation,
  savingsGoals
}

class FormSchema {
  final String id;
  final String title;
  final List<FormField> fields;
  final Map<String, dynamic> validationRules;

  FormSchema({
    required this.id,
    required this.title,
    required this.fields,
    this.validationRules = const {},
  });

  factory FormSchema.fromJson(Map<String, dynamic> json) => FormSchema(
        id: json['id'],
        title: json['title'],
        fields:
            (json['fields'] as List).map((f) => FormField.fromJson(f)).toList(),
        validationRules: json['validationRules'] ?? {},
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'fields': fields.map((f) => f.toJson()).toList(),
        'validationRules': validationRules,
      };
}

class FormField {
  final String id;
  final String label;
  final FieldType type;
  final bool required;
  final String? placeholder;
  final dynamic defaultValue;
  final Map<String, dynamic> validation;
  final List<DropdownOption>? options; // For dropdown fields

  FormField({
    required this.id,
    required this.label,
    required this.type,
    this.required = false,
    this.placeholder,
    this.defaultValue,
    this.validation = const {},
    this.options,
  });

  factory FormField.fromJson(Map<String, dynamic> json) => FormField(
        id: json['id'],
        label: json['label'],
        type: FieldType.values.byName(json['type']),
        required: json['required'] ?? false,
        placeholder: json['placeholder'],
        defaultValue: json['defaultValue'],
        validation: json['validation'] ?? {},
        options: json['options'] != null
            ? (json['options'] as List)
                .map((o) => DropdownOption.fromJson(o))
                .toList()
            : null,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'label': label,
        'type': type.name,
        'required': required,
        'placeholder': placeholder,
        'defaultValue': defaultValue,
        'validation': validation,
        if (options != null)
          'options': options!.map((o) => o.toJson()).toList(),
      };
}

class DropdownOption {
  final String value;
  final String label;
  final String? description;

  DropdownOption({
    required this.value,
    required this.label,
    this.description,
  });

  factory DropdownOption.fromJson(Map<String, dynamic> json) => DropdownOption(
        value: json['value'],
        label: json['label'],
        description: json['description'],
      );

  Map<String, dynamic> toJson() => {
        'value': value,
        'label': label,
        if (description != null) 'description': description,
      };
}

class FinancialQuestion {
  final String id;
  final String title;
  final String description;
  final QuestionCategory category;
  final List<String> keywords;
  final FormSchema formSchema;

  FinancialQuestion({
    required this.id,
    required this.title,
    required this.description,
    required this.category,
    required this.keywords,
    required this.formSchema,
  });

  factory FinancialQuestion.fromJson(Map<String, dynamic> json) =>
      FinancialQuestion(
        id: json['id'],
        title: json['title'],
        description: json['description'],
        category: QuestionCategory.values.byName(json['category']),
        keywords: List<String>.from(json['keywords']),
        formSchema: FormSchema.fromJson(json['formSchema']),
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'description': description,
        'category': category.name,
        'keywords': keywords,
        'formSchema': formSchema.toJson(),
      };
}

class InputRequirement {
  final String fieldId;
  final String label;
  final String description;
  final bool isSatisfied;

  const InputRequirement({
    required this.fieldId,
    required this.label,
    required this.description,
    this.isSatisfied = false,
  });

  InputRequirement copyWith({bool? isSatisfied}) {
    return InputRequirement(
      fieldId: fieldId,
      label: label,
      description: description,
      isSatisfied: isSatisfied ?? this.isSatisfied,
    );
  }

  factory InputRequirement.fromJson(Map<String, dynamic> json) {
    return InputRequirement(
      fieldId: json['fieldId'] as String,
      label: json['label'] as String,
      description: json['description'] as String,
      isSatisfied: json['isSatisfied'] as bool? ?? false,
    );
  }

  Map<String, dynamic> toJson() => {
        'fieldId': fieldId,
        'label': label,
        'description': description,
        'isSatisfied': isSatisfied,
      };
}
