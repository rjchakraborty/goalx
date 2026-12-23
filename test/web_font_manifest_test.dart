import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('web font preparation retains every used style and original asset', () {
    final directory = Directory.systemTemp.createTempSync('web_fonts_');
    addTearDown(() => directory.deleteSync(recursive: true));
    Directory('${directory.path}/assets/fonts').createSync(recursive: true);
    final fonts = [
      for (var weight = 100; weight <= 900; weight += 100)
        for (final style in ['normal', 'italic'])
          {
            'weight': weight,
            'style': style,
            'asset': 'fonts/$weight-$style.ttf'
          },
    ];
    for (final font in fonts) {
      File('${directory.path}/assets/${font['asset']}')
          .writeAsStringSync('${font['weight']}-${font['style']}');
    }
    final manifest = File('${directory.path}/assets/FontManifest.json');
    final otherFamily = {
      'family': 'MaterialIcons',
      'fonts': [
        {'asset': 'icons.otf'}
      ]
    };
    manifest.writeAsStringSync(jsonEncode([
      {'family': 'Montserrat', 'fonts': fonts},
      otherFamily,
    ]));
    ProcessResult prepare() => Process.runSync(
        'python3', ['scripts/prepare_web_fonts.py', directory.path]);
    expect(prepare().exitCode, 0);
    final result = jsonDecode(manifest.readAsStringSync()) as List;
    expect(result, [otherFamily]);
    final deferred = File('${directory.path}/assets/DeferredFontManifest.json');
    expect(jsonDecode(deferred.readAsStringSync()).single['fonts'], fonts);
    final prepared = manifest.readAsBytesSync();
    expect(prepare().exitCode, 0);
    expect(manifest.readAsBytesSync(), prepared);
    for (final font in fonts) {
      expect(
          File('${directory.path}/assets/${font['asset']}').readAsStringSync(),
          '${font['weight']}-${font['style']}');
    }
    File('${directory.path}/assets/fonts/500-italic.ttf').deleteSync();
    expect(prepare().exitCode, isNot(0));
    expect(manifest.readAsBytesSync(), prepared);
  });
}
