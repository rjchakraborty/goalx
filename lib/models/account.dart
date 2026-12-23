import 'package:uuid/uuid.dart';

enum AccountType { mutualFund, bankSavings, fixedDeposit, piggyBank, other }

enum GoalAvailability { availableNow, availableFromDate, trackingOnly }

class Account {
  int id = 0;

  // Stable UUID for relationship mapping
  String uuid;

  String name;
  String accountType; // stored as AccountType name
  double currentBalance;

  String goalAvailability;
  DateTime? availableOn;
  String? note;
  bool archived;
  DateTime? deletedAt;
  int schemaVersion;
  // Changes after an authoritative restore; stale queued operations must stop.
  String? syncGeneration;

  // Existing optional parameters
  int? lockingPeriod; // in months (for mutual funds)
  DateTime? maturityDate; // for fixed deposit

  // Additional optional parameters based on real-case scenario:
  // Mutual Fund specific
  String? schemeCode; // mutual fund scheme code from API
  double? averageReturn; // e.g., average annual return percentage
  double? expenseRatio; // fund's expense ratio

  // Bank Savings & Fixed Deposit
  double? interestRate; // applicable interest rate

  // Fixed Deposit specific
  double? penalty; // penalty percentage on early withdrawal

  // New timestamp fields
  final DateTime created_at;

  DateTime updated_at;

  Account({
    required this.name,
    required this.accountType,
    required this.currentBalance,
    this.goalAvailability = 'availableNow',
    this.availableOn,
    this.note,
    this.archived = false,
    this.deletedAt,
    this.schemaVersion = 2,
    this.syncGeneration,
    String? uuid,
    this.lockingPeriod,
    this.maturityDate,
    this.schemeCode,
    this.averageReturn,
    this.expenseRatio,
    this.interestRate,
    this.penalty,
    DateTime? created_at,
    DateTime? updated_at,
  })  : uuid = uuid ?? const Uuid().v4(),
        created_at = created_at ?? DateTime.now(),
        updated_at = updated_at ?? DateTime.now();

  // Update the updated_at timestamp
  void touch() {
    updated_at = DateTime.now();
  }

  Map<String, dynamic> toJson() {
    return {
      'id': 0, // Always use 0 for backup
      'uuid': uuid,
      'name': name,
      'accountType': accountType,
      'currentBalance': currentBalance,
      'goalAvailability': goalAvailability,
      'availableOn': availableOn?.toIso8601String(),
      'note': note,
      'archived': archived,
      'deletedAt': deletedAt?.toIso8601String(),
      'schemaVersion': schemaVersion,
      if (syncGeneration != null) 'syncGeneration': syncGeneration,
      if (lockingPeriod != null) 'lockingPeriod': lockingPeriod,
      if (maturityDate != null) 'maturityDate': maturityDate!.toIso8601String(),
      if (schemeCode != null) 'schemeCode': schemeCode,
      if (averageReturn != null) 'averageReturn': averageReturn,
      if (expenseRatio != null) 'expenseRatio': expenseRatio,
      if (interestRate != null) 'interestRate': interestRate,
      if (penalty != null) 'penalty': penalty,
      'created_at': created_at.toIso8601String(),
      'updated_at': updated_at.toIso8601String(),
    };
  }

  factory Account.fromJson(Map<String, dynamic> json) {
    return Account(
      name: json['name'],
      accountType: json['accountType'],
      currentBalance: (json['currentBalance'] as num).toDouble(),
      goalAvailability:
          json['goalAvailability'] ?? GoalAvailability.availableNow.name,
      availableOn: json['availableOn'] != null
          ? DateTime.parse(json['availableOn'])
          : null,
      note: json['note'],
      archived: json['archived'] ?? false,
      deletedAt:
          json['deletedAt'] != null ? DateTime.parse(json['deletedAt']) : null,
      schemaVersion: json['schemaVersion'] ?? 1,
      syncGeneration: json['syncGeneration'],
      uuid: json['uuid'],
      lockingPeriod: (json['lockingPeriod'] as num?)?.toInt(),
      maturityDate: json['maturityDate'] != null
          ? DateTime.parse(json['maturityDate'])
          : null,
      schemeCode: json['schemeCode']?.toString(),
      averageReturn: (json['averageReturn'] as num?)?.toDouble(),
      expenseRatio: (json['expenseRatio'] as num?)?.toDouble(),
      interestRate: (json['interestRate'] as num?)?.toDouble(),
      penalty: (json['penalty'] as num?)?.toDouble(),
      created_at: json['created_at'] != null
          ? DateTime.parse(json['created_at'])
          : null,
      updated_at: json['updated_at'] != null
          ? DateTime.parse(json['updated_at'])
          : null,
    );
  }
}
