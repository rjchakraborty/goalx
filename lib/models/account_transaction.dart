import 'package:uuid/uuid.dart';

enum TransactionType { credit, debit }

class AccountTransaction {
  int id = 0;

  // UUID for this transaction
  String uuid;

  // UUID-based foreign keys instead of numeric IDs
  String accountUuid;
  String goalUuid;

  // Keep the numeric ID for backward compatibility but don't use for relationships
  int accountId;

  String? accountName; // denormalized account name
  double amount;
  DateTime date;
  String type; // 'credit' or 'debit'
  String? note;

  /// Stable recurring-goal cycle key. Null keeps legacy date-based behaviour.
  String? goalOccurrenceKey;

  // Timestamp fields for sync/merge logic
  final DateTime created_at;
  DateTime updated_at;
  DateTime? deletedAt;
  // Versions 1-3 use source-account allocation effects; 4+ use deposits.
  // Preserve this on edit, sync and restore so historical reversals stay exact.
  int schemaVersion;

  AccountTransaction({
    this.id = 0,
    required this.accountId,
    required this.accountUuid,
    this.accountName,
    required this.amount,
    required this.date,
    required this.type,
    this.note,
    this.goalOccurrenceKey,
    required this.goalUuid,
    String? uuid,
    DateTime? created_at,
    DateTime? updated_at,
    this.deletedAt,
    this.schemaVersion = 4,
  })  : uuid = uuid ?? const Uuid().v4(),
        created_at = created_at ?? DateTime.now(),
        updated_at = updated_at ?? DateTime.now();

  // Update the updated_at timestamp
  void touch() {
    updated_at = DateTime.now();
  }

  AccountTransaction.fromJson(Map<String, dynamic> json)
      : id = 0, // Always use 0 for new objects during restore
        uuid = json['uuid'] ?? const Uuid().v4(),
        accountId = json['accountId'] ?? 0,
        accountUuid = json['accountUuid'] ?? '',
        accountName = json['accountName'],
        amount = (json['amount'] as num?)?.toDouble() ?? 0,
        date = DateTime.parse(json['date']),
        type = json['transactionType'] ?? 'credit',
        note = json['note'],
        goalOccurrenceKey = json['goalOccurrenceKey']?.toString(),
        goalUuid = json['goalUuid'] ?? '',
        created_at = json['created_at'] != null
            ? DateTime.parse(json['created_at'])
            : DateTime.now(),
        updated_at = json['updated_at'] != null
            ? DateTime.parse(json['updated_at'])
            : DateTime.now(),
        deletedAt = json['deletedAt'] != null
            ? DateTime.parse(json['deletedAt'])
            : null,
        schemaVersion = json['schemaVersion'] ?? 1;

  Map<String, dynamic> toJson() {
    return {
      'id': 0, // Always use 0 for backup
      'uuid': uuid,
      'accountId': accountId,
      'accountUuid': accountUuid,
      'accountName': accountName,
      'amount': amount,
      'date': date.toIso8601String(),
      'transactionType': type,
      'note': note,
      'goalOccurrenceKey': goalOccurrenceKey,
      'goalUuid': goalUuid,
      'created_at': created_at.toIso8601String(),
      'updated_at': updated_at.toIso8601String(),
      'deletedAt': deletedAt?.toIso8601String(),
      'schemaVersion': schemaVersion,
    };
  }
}
