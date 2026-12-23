import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:goal_x/services/flow_log_store_io.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('local breadcrumbs rotate and preserve the newest event', () async {
    final directory = await Directory.systemTemp.createTemp('flow-log-test-');
    final original = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(directory.path);
    addTearDown(() async {
      PathProviderPlatform.instance = original;
      await directory.delete(recursive: true);
    });
    final file = File('${directory.path}/goalx_flow.jsonl');
    await file.writeAsString(List.generate(2000,
            (i) => '{"flow":"old","stage":"event_$i","padding":"${'x' * 100}"}')
        .join('\n'));
    await writeFlowBreadcrumb(
        '{"flow":"auth.screen","stage":"home_navigation_requested"}');
    final lines = await file.readAsLines();
    expect(lines.length, 251);
    expect(lines.first, contains('event_1750'));
    expect(lines.last, contains('home_navigation_requested'));
    expect(await file.length(), lessThan(128 * 1024));
  });
}

class _Paths extends PathProviderPlatform {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}
