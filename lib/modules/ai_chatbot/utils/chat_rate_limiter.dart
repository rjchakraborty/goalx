import 'dart:collection';

/// Rate limiter to prevent chat spam.
///
/// This implements a sliding window rate limiter that tracks the number
/// of requests within a time window and rejects requests that exceed the limit.
///
/// Loophole L6 mitigation: Prevents users from spamming the AI chatbot.
class ChatRateLimiter {
  ChatRateLimiter({
    this.maxRequestsPerMinute = 10,
    this.maxRequestsPerHour = 60,
    this.burstLimit = 3,
    this.burstWindowSeconds = 5,
  });

  /// Maximum requests allowed per minute.
  final int maxRequestsPerMinute;

  /// Maximum requests allowed per hour.
  final int maxRequestsPerHour;

  /// Maximum requests in a short burst window.
  final int burstLimit;

  /// Burst window duration in seconds.
  final int burstWindowSeconds;

  /// Queue of request timestamps.
  final Queue<DateTime> _requestTimestamps = Queue<DateTime>();

  /// Check if a new request is allowed.
  ///
  /// Returns [RateLimitResult] indicating if the request is allowed
  /// and how long to wait if not.
  RateLimitResult checkRequest() {
    final now = DateTime.now();
    _pruneOldTimestamps(now);

    // Check burst limit (very short window)
    final burstCutoff = now.subtract(Duration(seconds: burstWindowSeconds));
    final recentBurstCount =
        _requestTimestamps.where((t) => t.isAfter(burstCutoff)).length;
    if (recentBurstCount >= burstLimit) {
      final oldestInBurst =
          _requestTimestamps.where((t) => t.isAfter(burstCutoff)).first;
      final waitUntil =
          oldestInBurst.add(Duration(seconds: burstWindowSeconds));
      return RateLimitResult(
        allowed: false,
        waitSeconds: waitUntil.difference(now).inSeconds + 1,
        reason: 'Too many requests. Please wait a moment.',
      );
    }

    // Check per-minute limit
    final minuteCutoff = now.subtract(const Duration(minutes: 1));
    final lastMinuteCount =
        _requestTimestamps.where((t) => t.isAfter(minuteCutoff)).length;
    if (lastMinuteCount >= maxRequestsPerMinute) {
      final oldestInMinute =
          _requestTimestamps.where((t) => t.isAfter(minuteCutoff)).first;
      final waitUntil = oldestInMinute.add(const Duration(minutes: 1));
      return RateLimitResult(
        allowed: false,
        waitSeconds: waitUntil.difference(now).inSeconds + 1,
        reason: 'Rate limit reached. Please wait before sending more messages.',
      );
    }

    // Check per-hour limit
    final hourCutoff = now.subtract(const Duration(hours: 1));
    final lastHourCount =
        _requestTimestamps.where((t) => t.isAfter(hourCutoff)).length;
    if (lastHourCount >= maxRequestsPerHour) {
      final oldestInHour =
          _requestTimestamps.where((t) => t.isAfter(hourCutoff)).first;
      final waitUntil = oldestInHour.add(const Duration(hours: 1));
      return RateLimitResult(
        allowed: false,
        waitSeconds: waitUntil.difference(now).inSeconds + 1,
        reason: 'Hourly limit reached. Please try again later.',
      );
    }

    return const RateLimitResult(allowed: true, waitSeconds: 0);
  }

  /// Record a successful request.
  void recordRequest() {
    _requestTimestamps.add(DateTime.now());
  }

  /// Prune timestamps older than 1 hour.
  void _pruneOldTimestamps(DateTime now) {
    final cutoff = now.subtract(const Duration(hours: 1));
    while (_requestTimestamps.isNotEmpty &&
        _requestTimestamps.first.isBefore(cutoff)) {
      _requestTimestamps.removeFirst();
    }
  }

  /// Reset the rate limiter (useful for testing).
  void reset() {
    _requestTimestamps.clear();
  }

  /// Get current request counts for debugging.
  Map<String, int> get stats {
    final now = DateTime.now();
    _pruneOldTimestamps(now);

    final burstCutoff = now.subtract(Duration(seconds: burstWindowSeconds));
    final minuteCutoff = now.subtract(const Duration(minutes: 1));
    final hourCutoff = now.subtract(const Duration(hours: 1));

    return {
      'burst': _requestTimestamps.where((t) => t.isAfter(burstCutoff)).length,
      'minute': _requestTimestamps.where((t) => t.isAfter(minuteCutoff)).length,
      'hour': _requestTimestamps.where((t) => t.isAfter(hourCutoff)).length,
    };
  }
}

/// Result of a rate limit check.
class RateLimitResult {
  const RateLimitResult({
    required this.allowed,
    required this.waitSeconds,
    this.reason,
  });

  /// Whether the request is allowed.
  final bool allowed;

  /// Seconds to wait before retrying (0 if allowed).
  final int waitSeconds;

  /// Human-readable reason for denial.
  final String? reason;
}
