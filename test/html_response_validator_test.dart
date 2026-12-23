import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/modules/ai_chatbot/services/html_response_validator.dart';

void main() {
  final validator = HtmlResponseValidator();
  String document(String body, {String head = '<title>Plan</title>'}) =>
      '<!doctype html><html><head>$head</head><body>$body</body></html>';

  test('accepts and canonicalizes shared passive table and CSS chart', () {
    final fixture =
        File('test/fixtures/passive_plan.html')
            .readAsStringSync();
    final result = validator.validate(fixture);

    expect(result.isValid, isTrue, reason: result.errorCode);
    expect(result.sanitizedHtml, contains('<table>'));
    expect(result.sanitizedHtml, contains('linear-gradient'));
    expect(result.sanitizedHtml, contains('aria-label="Two sample bars"'));
    expect(validator.validate(result.sanitizedHtml).isValid, isTrue);
  });

  test('requires explicit html, head, and body tags', () {
    expect(
        validator.validate('<html><body>Plan</body></html>').isValid, isFalse);
    expect(
        validator.validate('<head></head><body>Plan</body>').isValid, isFalse);
    expect(validator.validate(null).errorCode, 'EMPTY_CONTENT');
    expect(
        validator
            .validate('<html><head></head><body>Plan</body></html>')
            .isValid,
        isTrue);
  });

  test('rejects spaced event handlers and forbidden URLs', () {
    for (final body in [
      '<div onerror = "alert(1)">Plan</div>',
      '<a href="javascript:void(0)">Open</a>',
      '<img src="https://example.test/pixel">',
      '<div style="background: url(https://example.test/x)">Plan</div>',
      '<div style="background: u&#x72;l(https://example.test/x)">Plan</div>',
      '<div style="background-image: image-set(url(x) 1x)">Plan</div>',
    ]) {
      final result = validator.validate(document(body));
      expect(result.isValid, isFalse, reason: body);
      expect(result.sanitizedHtml, isEmpty, reason: body);
    }
  });

  test('rejects malformed, commented, and resource-loading markup', () {
    for (final html in [
      document('<!-- hidden --><p>Plan</p>'),
      document('<div><p>Unexpected end</span></div>'),
      document('<script>alert(1)</script>'),
      document('<svg><script>alert(1)</script></svg>'),
      document('<iframe src="https://example.test"></iframe>'),
      document('<p>Plan</p>',
          head:
              '<meta http-equiv="refresh" content="0;url=https://example.test">'),
      document('<p>Plan</p>',
          head: '<link rel="stylesheet" href="https://example.test/x.css">'),
    ]) {
      expect(validator.validate(html).isValid, isFalse, reason: html);
    }
  });

  test('rejects active or ambiguous CSS without stripping it', () {
    for (final css in [
      'body { background: url(https://example.test/x); }',
      'body { background: u\\72l(https://example.test/x); }',
      '@import url(https://example.test/x.css);',
      'body { color: red; /* hidden */ }',
      'body { filter: expression(alert(1)); }',
      ':root { color: red; }',
      'body { --custom: red; }',
      'script { color: red; }',
      'body { font-family: "Montserrat", sans-serif; }',
      '* { box-sizing: border-box; }',
      'tr:nth-child(2) { color: blue; }',
      'body { color: var(--text); }',
      'body { position: relative; }',
    ]) {
      final result = validator
          .validate(document('<p>Plan</p>', head: '<style>$css</style>'));
      expect(result.isValid, isFalse, reason: css);
      expect(result.sanitizedHtml, isEmpty, reason: css);
    }
  });

  test('rejects empty CSS and invalid passive attribute values', () {
    for (final html in [
      document('<p style="">Plan</p>'),
      document('<p>Plan</p>', head: '<style></style>'),
      document('<p id="bad value">Plan</p>'),
      document('<p class="safe bad/value">Plan</p>'),
      document('<p dir="javascript">Plan</p>'),
      document('<p role="img" aria-label="bad\u0000value">Plan</p>'),
    ]) {
      expect(validator.validate(html).isValid, isFalse, reason: html);
    }
  });

  test('allows passive border side and descendant selectors', () {
    expect(
        validator
            .validate(document('<p style="border-top-color: #fff">Plan</p>'))
            .isValid,
        isTrue);
    expect(
        validator
            .validate(document('<p>Plan</p>',
                head:
                    '<style>table > tr .cell { border-left-width: 1px; }</style>'))
            .isValid,
        isTrue);
    final result = validator.validate(document(
      '<table><tr><td class="cell" style="border-top-color: #fff">'
      'Plan</td></tr></table>',
      head: '<style>table > tr .cell { border-left-width: 1px; }</style>',
    ));
    expect(result.isValid, isTrue, reason: result.errorCode);
  });

  test('keeps escaped text inert', () {
    final result =
        validator.validate(document('<p>&lt;script&gt; is text</p>'));
    expect(result.isValid, isTrue, reason: result.errorCode);
    expect(result.sanitizedHtml, contains('&lt;script&gt;'));
  });
}
