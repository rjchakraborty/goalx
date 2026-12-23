import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Firebase module hints match the resolved SDK without early execution', () {
    final config = File('.dart_tool/package_config.json');
    final packages = jsonDecode(config.readAsStringSync())['packages'] as List;
    final core = packages.singleWhere((p) => p['name'] == 'firebase_core_web');
    final root = Directory.fromUri(config.absolute.uri.resolve(core['rootUri'] as String)).uri;
    final source = File.fromUri(root.resolve('lib/src/firebase_sdk_version.dart'))
        .readAsStringSync();
    final version = RegExp(r"supportedFirebaseJsSdkVersion\s*=\s*'([^']+)'")
        .firstMatch(source)!.group(1)!;
    final html = File('web/index.html').readAsStringSync();
    final hints = RegExp(r'<link rel="modulepreload"[^>]+>').allMatches(html)
        .map((m) => m.group(0)!).toList();
    expect(hints.length, 6);
    for (final service in ['app', 'auth', 'firestore-pipelines', 'functions', 'app-check', 'storage']) {
      expect(hints.where((h) => h.contains('firebasejs/$version/firebase-$service.js') && h.contains('crossorigin')), hasLength(1));
    }
    expect(RegExp(r'<script[^>]+firebasejs/').hasMatch(html), isFalse);
  });

  Directory releaseFixture() {
    final directory = Directory.systemTemp.createTempSync('web_release_');
    addTearDown(() => directory.deleteSync(recursive: true));
    File('${directory.path}/main.dart.js').writeAsStringSync('console.log(1);');
    File('${directory.path}/flutter_bootstrap.js')
        .writeAsStringSync('{"mainJsPath":"main.dart.js"};'
            'const config = /* goalx-static-config */ {};');
    Directory('${directory.path}/assets').createSync();
    File('${directory.path}/assets/FontManifest.json').writeAsStringSync('[]');
    Directory('${directory.path}/canvaskit').createSync();
    File('${directory.path}/canvaskit/canvaskit.wasm').writeAsBytesSync([0, 1]);
    File('${directory.path}/index.html').writeAsStringSync(
        '<link rel="preload" href="main.dart.js" as="script">'
        '<script src="flutter_bootstrap.js"></script>');
    return directory;
  }

  ProcessResult prepare(Directory directory) => Process.runSync(
        'python3',
        ['scripts/prepare_web_release.py', directory.path],
      );

  test(
      'preload and loader share a content URL and repeated preparation is stable',
      () {
    final directory = releaseFixture();
    final main = File('${directory.path}/main.dart.js');
    final bootstrap = File('${directory.path}/flutter_bootstrap.js');
    final index = File('${directory.path}/index.html');
    final mainBytes = main.readAsBytesSync();
    expect(prepare(directory).exitCode, 0);
    final mainUrl = 'main.dart.js?v=${sha256.convert(mainBytes)}';
    expect(bootstrap.readAsStringSync(), contains('"mainJsPath":"$mainUrl"'));
    expect(index.readAsStringSync(), contains('href="$mainUrl"'));
    expect(
        index.readAsStringSync(),
        contains(
            'src="flutter_bootstrap.js?v=${sha256.convert(bootstrap.readAsBytesSync())}"'));
    final before = [bootstrap.readAsStringSync(), index.readAsStringSync()];
    expect(prepare(directory).exitCode, 0);
    expect([bootstrap.readAsStringSync(), index.readAsStringSync()], before);
    expect(main.readAsBytesSync(), mainBytes);
  });

  test('new main bytes update preload, loader and bootstrap URLs together', () {
    final directory = releaseFixture();
    expect(prepare(directory).exitCode, 0);
    final index = File('${directory.path}/index.html');
    final before = index.readAsStringSync();
    final main = File('${directory.path}/main.dart.js')
      ..writeAsStringSync('console.log(2);');
    expect(prepare(directory).exitCode, 0);
    final hash = sha256.convert(main.readAsBytesSync()).toString();
    expect(index.readAsStringSync(), contains('href="main.dart.js?v=$hash"'));
    expect(index.readAsStringSync(), isNot(before));
    expect(File('${directory.path}/flutter_bootstrap.js').readAsStringSync(),
        contains('main.dart.js?v=$hash'));
  });

  test('static content has stable separate URLs and preserves original paths',
      () {
    final directory = releaseFixture();
    expect(prepare(directory).exitCode, 0);
    final bootstrap = File('${directory.path}/flutter_bootstrap.js');
    String url(String key) => jsonDecode(RegExp(
          r'/\* goalx-static-config \*/\s*(\{[^{}]*\})',
        ).firstMatch(bootstrap.readAsStringSync())!.group(1)!)[key] as String;
    final assets = url('assetBase');
    final renderer = url('canvasKitBaseUrl');
    expect(renderer, startsWith('_static/'));
    final staticFile =
        File('${directory.path}/${assets}assets/FontManifest.json');
    expect(staticFile.readAsStringSync(), '[]');
    expect(
        File('${directory.path}/$renderer' 'canvaskit.wasm').readAsBytesSync(),
        [0, 1]);
    expect(prepare(directory).exitCode, 0);
    expect(url('assetBase'), assets);
    expect(url('canvasKitBaseUrl'), renderer);
    File('${directory.path}/assets/FontManifest.json')
        .writeAsStringSync('[{}]');
    expect(prepare(directory).exitCode, 0);
    expect(url('assetBase'), isNot(assets));
    expect(url('canvasKitBaseUrl'), renderer);
    expect(staticFile.readAsStringSync(), '[]');
    expect(
        File('${directory.path}/assets/FontManifest.json').readAsStringSync(),
        '[{}]');
    File('${directory.path}/canvaskit/canvaskit.wasm').writeAsBytesSync([0, 2]);
    expect(prepare(directory).exitCode, 0);
    expect(url('canvasKitBaseUrl'), isNot(renderer));
  });

  test('corrupt versioned resources fail before modifying entry scripts', () {
    final directory = releaseFixture();
    expect(prepare(directory).exitCode, 0);
    final bootstrap = File('${directory.path}/flutter_bootstrap.js');
    final before = bootstrap.readAsStringSync();
    final versionedFont = Directory('${directory.path}/_static')
        .listSync(recursive: true)
        .whereType<File>()
        .singleWhere((file) => file.path.endsWith('FontManifest.json'));
    versionedFont.writeAsStringSync('corrupt');
    expect(prepare(directory).exitCode, isNot(0));
    expect(bootstrap.readAsStringSync(), before);
  });

  test(
      'unknown or duplicate entry declarations leave every generated file intact',
      () {
    for (final variant in [
      'missing-preload',
      'duplicate-preload',
      'missing-bootstrap',
      'duplicate-main',
      'missing-static-config',
      'duplicate-static-config',
      'missing-renderer'
    ]) {
      final directory = releaseFixture();
      final index = File('${directory.path}/index.html');
      final bootstrap = File('${directory.path}/flutter_bootstrap.js');
      if (variant == 'missing-preload') {
        index.writeAsStringSync('<script src="flutter_bootstrap.js"></script>');
      } else if (variant == 'duplicate-preload') {
        index.writeAsStringSync(
            '${index.readAsStringSync()}<link as="script" rel="preload" href="main.dart.js">');
      } else if (variant == 'missing-bootstrap') {
        index.writeAsStringSync(
            '<link as="script" rel="preload" href="main.dart.js">');
      } else if (variant == 'duplicate-main') {
        bootstrap.writeAsStringSync(
            '{"mainJsPath":"main.dart.js","mainJsPath":"main.dart.js"}');
      } else if (variant == 'missing-static-config') {
        bootstrap.writeAsStringSync('{"mainJsPath":"main.dart.js"}');
      } else if (variant == 'duplicate-static-config') {
        bootstrap.writeAsStringSync('${bootstrap.readAsStringSync()}'
            'const other = /* goalx-static-config */ {};');
      } else {
        Directory('${directory.path}/canvaskit').deleteSync(recursive: true);
      }
      final before = [bootstrap.readAsStringSync(), index.readAsStringSync()];
      expect(prepare(directory).exitCode, isNot(0), reason: variant);
      expect([bootstrap.readAsStringSync(), index.readAsStringSync()], before,
          reason: variant);
      expect(Directory('${directory.path}/_static').existsSync(), isFalse,
          reason: variant);
    }
  });

  test('web shell provides branded feedback before Flutter starts', () {
    final index = File('web/index.html').readAsStringSync();

    expect(index, contains('id="splash"'));
    expect(index, contains('aria-label="Loading GoalX"'));
    expect(index, contains('class="splash-title">GoalX</div>'));
    expect(index, contains('font-size: 48px'));
    expect(index, contains('class="splash-spinner"'));
    expect(index, isNot(contains('class="splash-logo"')));
    expect(index, isNot(contains('#0054C7')));
    expect(index, contains('id="splash-retry"'));
    expect(index, contains('href="main.dart.js"'));
  });

  test('web shell declares cache-versioned browser favicons', () {
    final index = File('web/index.html').readAsStringSync();

    expect(index, contains('href="favicon.ico?v=2"'));
    expect(index, contains('href="favicon-32x32.png?v=2"'));
    expect(index, contains('href="favicon-16x16.png?v=2"'));
    expect(File('web/favicon.ico').existsSync(), isTrue);
    expect(File('web/favicon-32x32.png').existsSync(), isTrue);
    expect(File('web/favicon-16x16.png').existsSync(), isTrue);
  });

  test('web bootstrap removes the shell only after the app runs', () {
    final bootstrap = File('web/flutter_bootstrap.js').readAsStringSync();
    final runApp = bootstrap.indexOf('await appRunner.runApp()');
    final removeSplash = bootstrap.indexOf('removeSplashFromWeb', runApp);

    expect(bootstrap, contains('onEntrypointLoaded'));
    expect(bootstrap, contains('showSplashError()'));
    expect(bootstrap, contains('retireLegacyFlutterServiceWorker'));
    expect(bootstrap, contains('registration.unregister()'));
    expect(bootstrap, contains('name.startsWith("flutter-")'));
    expect(bootstrap, isNot(contains('serviceWorkerSettings')));
    expect(runApp, greaterThan(-1));
    expect(removeSplash, greaterThan(runApp));
  });

  test('web release self-hosts the renderer and preconnects Firebase SDK host',
      () {
    final deployScript = File('scripts/deploy_web.sh').readAsStringSync();
    final index = File('web/index.html').readAsStringSync();

    expect(deployScript, contains('--no-web-resources-cdn'));
    expect(
      index,
      contains(
          '<link rel="preconnect" href="https://www.gstatic.com" crossorigin>'),
    );
    expect(index, isNot(contains('https://www.gstatic.com/flutter-canvaskit')));
  });

  test('web startup does not eagerly load the native Google Sign-In client',
      () {
    final controller =
        File('lib/firebase/firebase_controller.dart').readAsStringSync();

    expect(
      controller,
      isNot(contains("package:google_sign_in/google_sign_in.dart")),
    );
    expect(controller, contains('GoogleAuthProvider()'));
    expect(controller, contains('signInWithProvider(provider)'));
  });

  test('Safari receives a Flutter frame before async services initialize', () {
    final mainSource = File('lib/main.dart').readAsStringSync();
    final firebaseService =
        File('lib/firebase/firebase_service.dart').readAsStringSync();

    expect(mainSource, contains('void main()'));
    expect(mainSource, contains('runApp(const GoalXBootstrap())'));
    expect(mainSource, contains('FutureBuilder<void>'));
    expect(firebaseService, isNot(contains('Firebase.apps.')));
    expect(firebaseService, contains('Firebase.initializeApp('));
  });

  test('web preferences use synchronous local storage', () {
    final webStore =
        File('lib/storage/key_value_store_web.dart').readAsStringSync();
    final storageManager =
        File('lib/storage/storage_manager.dart').readAsStringSync();

    expect(webStore, contains('localStorage.getItem'));
    expect(webStore, contains('localStorage.setItem'));
    expect(storageManager, contains('GoalXKeyValueStore()'));
    expect(storageManager, isNot(contains('GetStorage()')));
  });
}
