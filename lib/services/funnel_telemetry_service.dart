import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:goal_x/services/flow_diagnostics.dart';
import 'package:goal_x/storage/storage_manager.dart';

/// Privacy-safe funnel events for measuring product adoption without capturing
/// currency amounts, goal/account titles, notes, or user-identifiable data.
enum FunnelEvent {
  onboardingStarted,
  onboardingCompleted,
  onboardingSkipped,
  paydaySplitOpened,
  paydaySplitCommitted,
  quickLogCommitted,
  planTabOpened,
  insightActionTapped,
  insightDismissed,
  settingsOpenedFromProfile,
  saraQuickPromptLaunched,
  billsRadarOpened,
  forecastToggled,
  simulatorOpened,
  simulatorConvertedToGoal,
  simulatorAskedSara,
}

@immutable
class RecordedFunnelEvent {
  const RecordedFunnelEvent({
    required this.event,
    required this.properties,
    required this.recordedAt,
  });

  final FunnelEvent event;
  final Map<String, Object> properties;
  final DateTime recordedAt;
}

class FunnelTelemetryService {
  FunnelTelemetryService._();
  static final FunnelTelemetryService instance = FunnelTelemetryService._();

  static const int _maxBufferSize = 50;
  static const Set<String> _allowedPropertyKeys = {
    'bucket_count',
    'goal_count',
    'account_count',
    'insight_kind',
    'source',
    'step',
    'simulator',
    'enabled',
  };

  static final RegExp _currencySymbolPattern =
      RegExp(r'[\$₹€£¥₩₱₫₽₺₴]|(?:\b(?:INR|USD|EUR|GBP)\b)', caseSensitive: false);
  static final RegExp _longDigitRunPattern = RegExp(r'\d{4,}');
  static final RegExp _safeTokenPattern = RegExp(r'^[a-zA-Z0-9_.-]{1,48}$');

  final ListQueue<RecordedFunnelEvent> _buffer =
      ListQueue<RecordedFunnelEvent>();

  List<RecordedFunnelEvent> get recentEvents =>
      List<RecordedFunnelEvent>.unmodifiable(_buffer);

  @visibleForTesting
  void clearBuffer() => _buffer.clear();

  /// Records a privacy-sanitized funnel event if telemetry is not opted out.
  void track(
    FunnelEvent event, {
    Map<String, Object> properties = const <String, Object>{},
    bool? optOutOverride,
  }) {
    final optedOut = optOutOverride ?? StorageManager().isAnalyticsOptOut();
    if (optedOut) return;

    final sanitized = sanitizeProperties(properties);
    final recorded = RecordedFunnelEvent(
      event: event,
      properties: sanitized,
      recordedAt: DateTime.now().toUtc(),
    );

    if (_buffer.length >= _maxBufferSize) {
      _buffer.removeFirst();
    }
    _buffer.addLast(recorded);

    final diagnostics = FlowDiagnostics('funnel.${event.name}');
    diagnostics.event(
      'recorded',
      checks: {
        if (sanitized.containsKey('bucket_count'))
          'has_buckets': (sanitized['bucket_count'] as int? ?? 0) > 0,
      },
    );
  }

  /// Strips unknown keys and rejects values that resemble currency figures,
  /// free-form names, or PII.
  @visibleForTesting
  static Map<String, Object> sanitizeProperties(Map<String, Object> raw) {
    final out = <String, Object>{};
    for (final entry in raw.entries) {
      if (!_allowedPropertyKeys.contains(entry.key)) continue;
      final value = entry.value;
      if (value is int) {
        if (value >= 0 && value <= 999) {
          out[entry.key] = value;
        }
      } else if (value is bool) {
        out[entry.key] = value;
      } else if (value is String) {
        final trimmed = value.trim();
        if (trimmed.isEmpty) continue;
        if (_currencySymbolPattern.hasMatch(trimmed)) continue;
        if (_longDigitRunPattern.hasMatch(trimmed)) continue;
        if (!_safeTokenPattern.hasMatch(trimmed)) continue;
        out[entry.key] = trimmed;
      }
    }
    return Map<String, Object>.unmodifiable(out);
  }
}
