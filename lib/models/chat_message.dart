import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

/// Represents a message in the chat conversation
class ChatMessage {
  /// Stable identity shared by local transcript and Firestore document.
  final String storageId;

  /// The text content of the message
  final String text;

  /// Whether the message is from the bot (true) or user (false)
  final bool isBot;

  /// The type of message (text, options, result, etc.)
  final MessageType type;

  /// Optional response options for the user to select from
  final List<ChatOption>? options;

  /// Optional data for result visualization
  final Map<String, dynamic>? resultData;

  /// Optional timestamp of when the message was created
  final DateTime timestamp;

  ChatMessage({
    String? storageId,
    required this.text,
    required this.isBot,
    this.type = MessageType.text,
    this.options,
    this.resultData,
    DateTime? timestamp,
  })  : storageId = storageId ?? const Uuid().v4(),
        timestamp = timestamp ?? DateTime.now();

  /// Create a copy of this message with modified fields
  ChatMessage copyWith({
    String? storageId,
    String? text,
    bool? isBot,
    MessageType? type,
    List<ChatOption>? options,
    Map<String, dynamic>? resultData,
    DateTime? timestamp,
  }) {
    // If options are provided but type isn't, set type to options
    MessageType updatedType = type ?? this.type;
    if (options != null &&
        options.isNotEmpty &&
        updatedType != MessageType.options) {
      updatedType = MessageType.options;
    }

    return ChatMessage(
      storageId: storageId ?? this.storageId,
      text: text ?? this.text,
      isBot: isBot ?? this.isBot,
      type: updatedType,
      options: options ?? this.options,
      resultData: resultData ?? this.resultData,
      timestamp: timestamp ?? this.timestamp,
    );
  }

  /// Convert the message to a map for storage
  Map<String, dynamic> toMap() {
    return {
      'storageId': storageId,
      'text': text,
      'isBot': isBot,
      'type': type.index,
      'timestamp': timestamp.millisecondsSinceEpoch,
      if (resultData != null) 'resultData': resultData,
      if (options != null)
        'options': options!.map((option) => option.toMap()).toList(),
    };
  }

  /// Create a message from a map
  factory ChatMessage.fromMap(Map<String, dynamic> map) {
    return ChatMessage(
      storageId: map['storageId'] as String?,
      text: map['text'] as String,
      isBot: map['isBot'] as bool,
      type: MessageType.values[(map['type'] as int?) ?? 0],
      timestamp: DateTime.fromMillisecondsSinceEpoch(
          (map['timestamp'] as int?) ?? DateTime.now().millisecondsSinceEpoch),
      resultData: map['resultData'] as Map<String, dynamic>?,
      options: map['options'] != null
          ? (map['options'] as List)
              .map((option) =>
                  ChatOption.fromMap(option as Map<String, dynamic>))
              .toList()
          : null,
    );
  }

  // Factory constructor for creating a message with loan options
  factory ChatMessage.withLoanOptions({
    required String text,
    required bool isBot,
    MessageType type = MessageType.options,
  }) {
    return ChatMessage(
      text: text,
      isBot: isBot,
      type: type,
      options: [
        ChatOption(
            text: "Home Loan",
            icon: Icons.home_rounded,
            description:
                "For purchasing, constructing, or renovating property"),
        ChatOption(
            text: "Car Loan",
            icon: Icons.directions_car_rounded,
            description: "For purchasing new or used vehicles"),
        ChatOption(
            text: "Student Loan",
            icon: Icons.school_rounded,
            description: "For education expenses and tuition fees"),
        ChatOption(
            text: "Credit Card EMI",
            icon: Icons.credit_card_rounded,
            description: "Convert credit card purchases into EMIs"),
        ChatOption(
            text: "Personal Loan",
            icon: Icons.account_circle_rounded,
            description: "For personal expenses with no specific collateral"),
      ],
    );
  }

  factory ChatMessage.fromJson(Map<String, dynamic> json) => ChatMessage(
        storageId: json['storage_id'] as String?,
        text: json['text'],
        isBot: json['is_bot'],
        type: MessageType.values.byName(json['type']),
        options: json['options'] != null
            ? (json['options'] as List)
                .map((o) => ChatOption.fromJson(o))
                .toList()
            : null,
        resultData: json['result_data'],
        timestamp: DateTime.parse(json['timestamp']),
      );

  Map<String, dynamic> toJson() => {
        'storage_id': storageId,
        'text': text,
        'is_bot': isBot,
        'type': type.name,
        if (options != null)
          'options': options!.map((o) => o.toJson()).toList(),
        if (resultData != null) 'result_data': resultData,
        'timestamp': timestamp.toIso8601String(),
      };
}

/// Represents an option button in the chat
class ChatOption {
  /// The text to display on the option button
  final String text;

  /// An optional icon to display alongside the text
  final IconData? icon;

  /// An optional description for the option
  final String? description;

  /// An optional category for the option
  final String? category;

  ChatOption({required this.text, this.icon, this.description, this.category});

  /// Convert the option to a map for storage
  Map<String, dynamic> toMap() {
    return {
      'text': text,
      if (icon != null) 'icon': icon!.codePoint,
      if (icon != null) 'iconFontFamily': 'MaterialIcons',
    };
  }

  /// Create an option from a map
  /// Note: Icons are not deserialized to allow tree-shaking. Use constant icon fallback.
  factory ChatOption.fromMap(Map<String, dynamic> map) {
    return ChatOption(
      text: map['text'] as String,
      // Use constant icon to enable tree-shaking (dynamic IconData prevents it)
      icon: map['icon'] != null ? Icons.check_circle_outline_rounded : null,
    );
  }

  factory ChatOption.fromJson(Map<String, dynamic> json) => ChatOption(
        text: json['text'],
        icon: json['icon'],
        description: json['description'],
        category: json['category'],
      );

  Map<String, dynamic> toJson() => {
        'text': text,
        if (icon != null) 'icon': icon!.codePoint,
        if (icon != null) 'iconFontFamily': 'MaterialIcons',
        if (description != null) 'description': description,
        if (category != null) 'category': category,
      };
}

/// Specialized loan options for the EMI calculator
class LoanOption extends ChatOption {
  final String loanType;
  final List<String> keywords;
  final double typicalMinAmount;
  final double typicalMaxAmount;
  final double typicalMinRate;
  final double typicalMaxRate;
  final int typicalMinTenureMonths;
  final int typicalMaxTenureMonths;

  LoanOption({
    required String text,
    required this.loanType,
    IconData? icon,
    String? description,
    required this.keywords,
    required this.typicalMinAmount,
    required this.typicalMaxAmount,
    required this.typicalMinRate,
    required this.typicalMaxRate,
    required this.typicalMinTenureMonths,
    required this.typicalMaxTenureMonths,
  }) : super(
            text: text, icon: icon, description: description, category: 'Loan');

  // Helper function to get typical range as string
  String get amountRangeText =>
      "${typicalMinAmount.toStringAsFixed(0)} - ${typicalMaxAmount.toStringAsFixed(0)}";
  String get rateRangeText =>
      "${typicalMinRate.toStringAsFixed(1)}% - ${typicalMaxRate.toStringAsFixed(1)}%";
  String get tenureRangeYears =>
      "${(typicalMinTenureMonths / 12).toStringAsFixed(0)} - ${(typicalMaxTenureMonths / 12).toStringAsFixed(0)} years";
}

/// Represents the type of message in the chat
enum MessageType {
  text,
  numeric,
  options,
  result,
  form,
  error,
  htmlPreview,
}
