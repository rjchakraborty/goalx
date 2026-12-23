import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/modules/ai_chatbot/utils/chat_rate_limiter.dart';

void main() {
  group('ChatRateLimiter', () {
    late ChatRateLimiter limiter;

    setUp(() {
      limiter = ChatRateLimiter(
        maxRequestsPerMinute: 5,
        maxRequestsPerHour: 20,
        burstLimit: 2,
        burstWindowSeconds: 3,
      );
    });

    test('allows first request', () {
      final result = limiter.checkRequest();
      expect(result.allowed, isTrue);
      expect(result.waitSeconds, equals(0));
    });

    test('allows requests within burst limit', () {
      limiter.recordRequest();
      final result = limiter.checkRequest();
      expect(result.allowed, isTrue);
    });

    test('blocks requests exceeding burst limit', () {
      limiter.recordRequest();
      limiter.recordRequest();

      final result = limiter.checkRequest();
      expect(result.allowed, isFalse);
      expect(result.waitSeconds, greaterThan(0));
      expect(result.reason, contains('Too many requests'));
    });

    test('allows requests after burst window expires', () async {
      limiter = ChatRateLimiter(
        burstLimit: 1,
        burstWindowSeconds: 1,
        maxRequestsPerMinute: 100,
        maxRequestsPerHour: 1000,
      );

      limiter.recordRequest();

      // Should be blocked immediately
      var result = limiter.checkRequest();
      expect(result.allowed, isFalse);

      // Wait for burst window to expire
      await Future.delayed(const Duration(seconds: 2));

      result = limiter.checkRequest();
      expect(result.allowed, isTrue);
    });

    test('blocks requests exceeding per-minute limit', () {
      limiter = ChatRateLimiter(
        maxRequestsPerMinute: 3,
        maxRequestsPerHour: 100,
        burstLimit: 10,
        burstWindowSeconds: 1,
      );

      limiter.recordRequest();
      limiter.recordRequest();
      limiter.recordRequest();

      final result = limiter.checkRequest();
      expect(result.allowed, isFalse);
      expect(result.reason, contains('Rate limit'));
    });

    test('reset clears all timestamps', () {
      limiter.recordRequest();
      limiter.recordRequest();

      limiter.reset();

      final stats = limiter.stats;
      expect(stats['burst'], equals(0));
      expect(stats['minute'], equals(0));
      expect(stats['hour'], equals(0));
    });

    test('stats returns correct counts', () {
      limiter.recordRequest();
      limiter.recordRequest();
      limiter.recordRequest();

      final stats = limiter.stats;
      expect(stats['burst'], greaterThanOrEqualTo(2));
      expect(stats['minute'], equals(3));
      expect(stats['hour'], equals(3));
    });
  });

  group('RateLimitResult', () {
    test('allowed result has zero wait time', () {
      const result = RateLimitResult(allowed: true, waitSeconds: 0);
      expect(result.allowed, isTrue);
      expect(result.waitSeconds, equals(0));
      expect(result.reason, isNull);
    });

    test('denied result has positive wait time', () {
      const result = RateLimitResult(
        allowed: false,
        waitSeconds: 30,
        reason: 'Rate limit exceeded',
      );
      expect(result.allowed, isFalse);
      expect(result.waitSeconds, equals(30));
      expect(result.reason, equals('Rate limit exceeded'));
    });
  });
}
