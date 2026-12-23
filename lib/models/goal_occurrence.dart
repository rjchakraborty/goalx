import 'dart:convert';

import 'package:crypto/crypto.dart';

enum GoalOccurrenceStatus { open, funded, fulfilled, partial, skipped, overdue }

/// Persisted state for one recurring goal cycle.
///
/// Future cycles are calculated by GoalScheduleService and are only persisted
/// when the user records a cycle-specific action or the cycle becomes current.
class GoalOccurrence {
  GoalOccurrence({
    required this.goalUuid,
    required this.cycleKey,
    required this.windowStart,
    required this.dueDate,
    required this.targetAmount,
    this.id = 0,
    String? uuid,
    this.status = 'open',
    this.fulfilledAmount = 0,
    this.fulfilledAt,
    this.note,
    this.scheduleVersion = 1,
    this.deletedAt,
    DateTime? createdAt,
    DateTime? updatedAt,
  })  : uuid = uuid ??
            deterministicUuid(
              goalUuid: goalUuid,
              scheduleVersion: scheduleVersion,
              cycleKey: cycleKey,
            ),
        createdAt = createdAt ?? DateTime.now(),
        updatedAt = updatedAt ?? DateTime.now();

  int id;
  String uuid;
  String goalUuid;
  String cycleKey;
  DateTime windowStart;
  DateTime dueDate;
  double targetAmount;
  String status;
  double fulfilledAmount;
  DateTime? fulfilledAt;
  String? note;
  int scheduleVersion;
  DateTime? deletedAt;
  final DateTime createdAt;
  DateTime updatedAt;

  GoalOccurrenceStatus get resolvedStatus =>
      GoalOccurrenceStatus.values.firstWhere(
        (value) => value.name == status,
        orElse: () => GoalOccurrenceStatus.open,
      );

  bool get isClosed => const {
        GoalOccurrenceStatus.fulfilled,
        GoalOccurrenceStatus.skipped,
      }.contains(resolvedStatus);

  /// Cross-device stable UUID for a logical goal cycle.
  static String deterministicUuid({
    required String goalUuid,
    required int scheduleVersion,
    required String cycleKey,
  }) {
    final raw = sha256
        .convert(utf8.encode('$goalUuid|$scheduleVersion|$cycleKey'))
        .toString()
        .substring(0, 32)
        .split('');
    raw[12] = '5';
    raw[16] = '8';
    final compact = raw.join();
    return '${compact.substring(0, 8)}-'
        '${compact.substring(8, 12)}-'
        '${compact.substring(12, 16)}-'
        '${compact.substring(16, 20)}-'
        '${compact.substring(20)}';
  }

  void touch() => updatedAt = DateTime.now();

  factory GoalOccurrence.fromJson(Map<String, dynamic> json) => GoalOccurrence(
        id: (json['id'] as num?)?.toInt() ?? 0,
        uuid: json['uuid']?.toString(),
        goalUuid: json['goalUuid']?.toString() ?? '',
        cycleKey: json['cycleKey']?.toString() ?? '',
        windowStart: DateTime.parse(json['windowStart'].toString()),
        dueDate: DateTime.parse(json['dueDate'].toString()),
        targetAmount: (json['targetAmount'] as num?)?.toDouble() ?? 0,
        status: json['status']?.toString() ?? GoalOccurrenceStatus.open.name,
        fulfilledAmount: (json['fulfilledAmount'] as num?)?.toDouble() ?? 0,
        fulfilledAt: _tryParseDate(json['fulfilledAt']),
        note: json['note']?.toString(),
        scheduleVersion: (json['scheduleVersion'] as num?)?.toInt() ?? 1,
        deletedAt: _tryParseDate(json['deletedAt']),
        createdAt: _tryParseDate(json['createdAt']),
        updatedAt: _tryParseDate(json['updatedAt']),
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'uuid': uuid,
        'goalUuid': goalUuid,
        'cycleKey': cycleKey,
        'windowStart': windowStart.toIso8601String(),
        'dueDate': dueDate.toIso8601String(),
        'targetAmount': targetAmount,
        'status': status,
        'fulfilledAmount': fulfilledAmount,
        'fulfilledAt': fulfilledAt?.toIso8601String(),
        'note': note,
        'scheduleVersion': scheduleVersion,
        'deletedAt': deletedAt?.toIso8601String(),
        'createdAt': createdAt.toIso8601String(),
        'updatedAt': updatedAt.toIso8601String(),
      };
}

DateTime? _tryParseDate(Object? value) {
  if (value == null) return null;
  return DateTime.tryParse(value.toString());
}
