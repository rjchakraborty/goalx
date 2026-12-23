import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;

class HtmlValidationResult {
  const HtmlValidationResult({
    required this.isValid,
    required this.sanitizedHtml,
    this.errorMessage,
    this.errorCode,
  });

  final bool isValid;
  final String sanitizedHtml;
  final String? errorMessage;
  final String? errorCode;
}

/// Accepts only self-contained, passive plan markup before it reaches a view
/// or exported HTML file. Invalid content is rejected, never silently repaired.
class HtmlResponseValidator {
  static const _allowedTags = <String>{
    'html',
    'head',
    'title',
    'meta',
    'style',
    'body',
    'main',
    'header',
    'footer',
    'section',
    'article',
    'div',
    'p',
    'span',
    'h1',
    'h2',
    'h3',
    'h4',
    'h5',
    'h6',
    'strong',
    'em',
    'b',
    'i',
    'small',
    'br',
    'hr',
    'ul',
    'ol',
    'li',
    'table',
    'caption',
    'thead',
    'tbody',
    'tfoot',
    'tr',
    'th',
    'td',
    'colgroup',
    'col',
  };
  static final _allowedSelectorTags = _allowedTags.difference(
    const {'head', 'title', 'meta', 'style'},
  );

  static const _cssProperties = <String>{
    'color',
    'background',
    'background-color',
    'background-image',
    'display',
    'width',
    'min-width',
    'max-width',
    'height',
    'min-height',
    'max-height',
    'margin',
    'margin-top',
    'margin-right',
    'margin-bottom',
    'margin-left',
    'padding',
    'padding-top',
    'padding-right',
    'padding-bottom',
    'padding-left',
    'box-sizing',
    'gap',
    'row-gap',
    'column-gap',
    'flex',
    'flex-direction',
    'flex-wrap',
    'flex-grow',
    'flex-shrink',
    'flex-basis',
    'align-items',
    'align-self',
    'justify-content',
    'grid-template-columns',
    'grid-template-rows',
    'grid-column',
    'grid-row',
    'overflow',
    'overflow-x',
    'overflow-y',
    'font-family',
    'font-size',
    'font-weight',
    'font-style',
    'line-height',
    'letter-spacing',
    'text-align',
    'text-decoration',
    'text-transform',
    'white-space',
    'word-break',
    'overflow-wrap',
    'border',
    'border-top',
    'border-top-width',
    'border-top-style',
    'border-top-color',
    'border-right',
    'border-right-width',
    'border-right-style',
    'border-right-color',
    'border-bottom',
    'border-bottom-width',
    'border-bottom-style',
    'border-bottom-color',
    'border-left',
    'border-left-width',
    'border-left-style',
    'border-left-color',
    'border-color',
    'border-width',
    'border-style',
    'border-radius',
    'box-shadow',
    'opacity',
    'vertical-align',
    'list-style-type',
    'border-collapse',
    'border-spacing',
    'table-layout',
  };

  static const _cssFunctions = <String>{
    'rgb',
    'rgba',
    'hsl',
    'hsla',
    'linear-gradient',
    'radial-gradient',
    'repeating-linear-gradient',
    'repeating-radial-gradient',
    'calc',
    'min',
    'max',
    'clamp',
    'repeat',
  };

  static final _cssForbidden =
      RegExp(r'''[\\@!'"<\x00-\x08\x0B\x0C\x0E-\x1F\x7F]''');
  static final _cssValue = RegExp(r'^[a-zA-Z0-9 #.%(),/+*\-_\s]+$');
  static final _cssFunction = RegExp(r'([a-zA-Z][a-zA-Z0-9-]*)\(');
  static final _cssForbiddenWord = RegExp(
    r'\b(?:url|image-set|expression|var|attr|behavior|binding)\b',
    caseSensitive: false,
  );
  static final _selectorAtom =
      r'(?:[a-zA-Z][a-zA-Z0-9-]*|[.#][a-zA-Z_][a-zA-Z0-9_-]*)'
      r'(?:[.#][a-zA-Z_][a-zA-Z0-9_-]*)*';
  static final _selector = RegExp(
    '^$_selectorAtom(?:(?:\\s+|\\s*>\\s*)$_selectorAtom)*\$',
  );

  HtmlValidationResult validate(String? html) {
    if (html == null || html.trim().isEmpty) {
      return _reject('Response did not contain plan content.', 'EMPTY_CONTENT');
    }

    final parser = html_parser.HtmlParser(html.trim(), generateSpans: true);
    late final dom.Document document;
    try {
      document = parser.parse();
    } catch (_) {
      return _reject('Plan content contains malformed HTML.', 'MALFORMED_HTML');
    }

    // HTML parsers insert missing elements and repair malformed input. An
    // omitted doctype is the only parse diagnostic permitted here.
    if (parser.errors.any(
        (error) => error.errorCode != 'expected-doctype-but-got-start-tag')) {
      return _reject('Plan content contains malformed HTML.', 'MALFORMED_HTML');
    }

    final root = document.documentElement;
    final head = document.head;
    final body = document.body;
    if (root == null ||
        head == null ||
        body == null ||
        !_wasExplicit(root, 'html') ||
        !_wasExplicit(head, 'head') ||
        !_wasExplicit(body, 'body')) {
      return _reject(
          'Plan content is missing required structure.', 'MISSING_STRUCTURE');
    }
    if (!_validNode(document, parentTag: null)) {
      return _reject(
          'Plan content contains unsupported or unsafe HTML.', 'UNSAFE_HTML');
    }
    return HtmlValidationResult(
      isValid: true,
      sanitizedHtml: document.outerHtml,
    );
  }

  static HtmlValidationResult _reject(String message, String code) =>
      HtmlValidationResult(
        isValid: false,
        sanitizedHtml: '',
        errorMessage: message,
        errorCode: code,
      );

  static bool _wasExplicit(dom.Element element, String tag) {
    final source = element.sourceSpan?.text;
    return source != null &&
        RegExp('^<$tag(?:\\s|>)', caseSensitive: false).hasMatch(source);
  }

  static bool _validNode(dom.Node node, {required String? parentTag}) {
    if (node is dom.Document) {
      var roots = 0;
      var doctypes = 0;
      for (final child in node.nodes) {
        if (child is dom.Element && child.localName == 'html') roots++;
        if (child is dom.DocumentType) doctypes++;
        if (!_validNode(child, parentTag: null)) return false;
      }
      return roots == 1 && doctypes <= 1;
    }
    if (node is dom.DocumentType) {
      return parentTag == null &&
          node.name?.toLowerCase() == 'html' &&
          node.publicId == null &&
          node.systemId == null;
    }
    if (node is dom.Text) {
      return (parentTag != null && parentTag != 'head') ||
          node.data.trim().isEmpty;
    }
    if (node is! dom.Element) return false; // Comments and PI are forbidden.

    final tag = node.localName;
    if (tag == null ||
        !_allowedTags.contains(tag) ||
        node.namespaceUri != 'http://www.w3.org/1999/xhtml') {
      return false;
    }
    if (tag == 'html' && parentTag != null) return false;
    if ((tag == 'head' || tag == 'body') && parentTag != 'html') return false;
    if ((tag == 'meta' || tag == 'title' || tag == 'style') &&
        parentTag != 'head') {
      return false;
    }
    if (parentTag == 'html' && tag != 'head' && tag != 'body') return false;
    if (parentTag == 'head' &&
        tag != 'meta' &&
        tag != 'title' &&
        tag != 'style') {
      return false;
    }
    if (tag == 'meta' && node.nodes.isNotEmpty) return false;
    if (tag == 'title' && node.nodes.any((child) => child is! dom.Text)) {
      return false;
    }
    if (!_validAttributes(node)) return false;
    if (tag == 'style') {
      if (node.nodes.any((child) => child is! dom.Text)) return false;
      return _validStyleSheet(
          node.nodes.cast<dom.Text>().map((child) => child.data).join());
    }

    for (final child in node.nodes) {
      if (!_validNode(child, parentTag: tag)) {
        return false;
      }
    }
    return true;
  }

  static bool _validAttributes(dom.Element element) {
    final tag = element.localName!;
    final attrs = element.attributes;
    if (tag == 'meta') {
      if (attrs.length == 1 && attrs['charset']?.toLowerCase() == 'utf-8') {
        return true;
      }
      if (attrs.length == 2 && attrs['name']?.toLowerCase() == 'viewport') {
        return RegExp(r'^width=device-width,\s*initial-scale=1(?:\.0)?$',
                caseSensitive: false)
            .hasMatch(attrs['content'] ?? '');
      }
      return false;
    }
    if (tag == 'style') {
      return attrs.isEmpty ||
          (attrs.length == 1 && attrs['type'] == 'text/css');
    }
    for (final entry in attrs.entries) {
      if (entry.key is! String) return false;
      final name = entry.key as String;
      if (name == 'style') {
        if (!_validDeclarations(entry.value)) return false;
      } else if (name == 'id') {
        if (entry.value.length > 128 || !_validIdentifier(entry.value)) {
          return false;
        }
      } else if (name == 'class') {
        if (entry.value.length > 256 ||
            !entry.value.trim().split(RegExp(r'\s+')).every(_validIdentifier)) {
          return false;
        }
      } else if (name == 'lang') {
        if (!RegExp(r'^[a-z]{2,8}(?:-[a-z0-9]{1,8})*$', caseSensitive: false)
            .hasMatch(entry.value)) {
          return false;
        }
      } else if (name == 'dir') {
        if (!const {'ltr', 'rtl', 'auto'}.contains(entry.value)) return false;
      } else if (name == 'role') {
        if (!RegExp(r'^[a-z-]{1,40}$').hasMatch(entry.value)) return false;
      } else if (RegExp(r'^aria-[a-z][a-z0-9-]*$').hasMatch(name)) {
        if (entry.value.length > 512 ||
            RegExp(r'[\x00-\x1f\x7f]').hasMatch(entry.value)) {
          return false;
        }
      } else if ((tag == 'td' || tag == 'th') &&
          (name == 'colspan' || name == 'rowspan') &&
          RegExp(r'^[1-9][0-9]{0,2}$').hasMatch(entry.value)) {
      } else if (tag == 'th' &&
          name == 'scope' &&
          const {'row', 'col', 'rowgroup', 'colgroup'}
              .contains(entry.value.toLowerCase())) {
      } else {
        return false;
      }
    }
    return true;
  }

  static bool _validIdentifier(String value) =>
      RegExp(r'^[a-z_][a-z0-9_-]*$', caseSensitive: false).hasMatch(value);

  static bool _validStyleSheet(String css) {
    if (css.trim().isEmpty || _unsafeCssSyntax(css)) return false;
    var cursor = 0;
    while (cursor < css.length) {
      while (cursor < css.length && _isCssWhitespace(css.codeUnitAt(cursor))) {
        cursor++;
      }
      if (cursor == css.length) break;
      final open = css.indexOf('{', cursor);
      if (open < 0) return false;
      final selector = css.substring(cursor, open).trim();
      final close = css.indexOf('}', open + 1);
      if (close < 0 ||
          css.substring(open + 1, close).contains('{') ||
          !_validSelectorList(selector) ||
          !_validDeclarations(css.substring(open + 1, close))) {
        return false;
      }
      cursor = close + 1;
    }
    return true;
  }

  static bool _validSelectorList(String selectors) {
    if (selectors.isEmpty) return false;
    for (final part in selectors.split(',')) {
      final selector = part.trim();
      if (selector.isEmpty || !_selector.hasMatch(selector)) return false;
      for (final atom in selector.split(RegExp(r'\s+|\s*>\s*'))) {
        if (atom.isEmpty) continue;
        final type = RegExp(r'^[a-zA-Z][a-zA-Z0-9-]*').firstMatch(atom);
        if (type != null &&
            !_allowedSelectorTags.contains(type.group(0)!.toLowerCase())) {
          return false;
        }
      }
    }
    return true;
  }

  static bool _validDeclarations(String css) {
    if (css.trim().isEmpty ||
        _unsafeCssSyntax(css) ||
        css.contains('{') ||
        css.contains('}')) {
      return false;
    }
    final parts = css.split(';');
    for (var i = 0; i < parts.length; i++) {
      final declaration = parts[i].trim();
      if (declaration.isEmpty) {
        if (i == parts.length - 1) continue;
        return false;
      }
      final colon = declaration.indexOf(':');
      if (colon <= 0 || declaration.indexOf(':', colon + 1) >= 0) return false;
      final property = declaration.substring(0, colon).trim().toLowerCase();
      final value = declaration.substring(colon + 1).trim();
      if (!_cssProperties.contains(property) || !_validCssValue(value)) {
        return false;
      }
    }
    return true;
  }

  static bool _unsafeCssSyntax(String css) =>
      _cssForbidden.hasMatch(css) ||
      css.contains('/*') ||
      css.contains('*/') ||
      css.runes.any((code) => code > 0x7e);

  static bool _isCssWhitespace(int code) =>
      code == 0x20 || code == 0x09 || code == 0x0a || code == 0x0d;

  static bool _validCssValue(String value) {
    if (value.isEmpty ||
        !_cssValue.hasMatch(value) ||
        _cssForbiddenWord.hasMatch(value)) {
      return false;
    }

    final opens = <int>{};
    for (final match in _cssFunction.allMatches(value)) {
      if (!_cssFunctions.contains(match.group(1)!.toLowerCase())) return false;
      opens.add(match.end - 1);
    }
    var depth = 0;
    for (var i = 0; i < value.length; i++) {
      final code = value.codeUnitAt(i);
      if (code == 0x28) {
        if (!opens.contains(i)) return false;
        depth++;
      } else if (code == 0x29) {
        if (--depth < 0) return false;
      }
    }
    return depth == 0;
  }
}
