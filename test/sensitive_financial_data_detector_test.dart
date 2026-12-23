import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/modules/ai_chatbot/services/sensitive_financial_data_detector.dart';

void main() {
  const detector = SensitiveFinancialDataDetector();

  group('SensitiveFinancialDataDetector', () {
    test('blocks Indian identity and contact identifiers', () {
      expect(detector.containsSensitiveData('PAN ABCDE1234F'), isTrue);
      expect(detector.containsSensitiveData('Aadhaar 2345 6789 1234'), isTrue);
      expect(
          detector.containsSensitiveData('Call me on +91 9876543210'), isTrue);
    });

    test('blocks contextual account and secret values', () {
      expect(
        detector
            .containsSensitiveData('My bank account number is 123456789012'),
        isTrue,
      );
      expect(detector.containsSensitiveData('OTP is 483921'), isTrue);
      expect(detector.containsSensitiveData('UPI PIN: 1234'), isTrue);
    });

    test('blocks valid payment card numbers', () {
      expect(
          detector.containsSensitiveData('Card 4111 1111 1111 1111'), isTrue);
    });

    test('allows normal Indian financial planning amounts', () {
      expect(
        detector.containsSensitiveData(
          'Income varies from Rs 30,000 to Rs 80,000 and expenses are Rs 25,000.',
        ),
        isFalse,
      );
      expect(
        detector.containsSensitiveData(
            'I want a Rs 1 crore retirement goal by 2045.'),
        isFalse,
      );
    });
  });
}
