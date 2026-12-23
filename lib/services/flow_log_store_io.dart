import 'dart:io';

import 'package:path_provider/path_provider.dart';

Future<void> _pending = Future<void>.value();

/// Bounded, app-private copies of already sanitized diagnostic events.
Future<void> writeFlowBreadcrumb(String message) {
  _pending = _pending.then((_) async {
    final directory = await getApplicationSupportDirectory();
    await directory.create(recursive: true);
    final file = File('${directory.path}/goalx_flow.jsonl');
    if (await file.exists() && await file.length() > 128 * 1024) {
      final lines = await file.readAsLines();
      await file.writeAsString(
        '${lines.skip(lines.length > 250 ? lines.length - 250 : 0).join('\n')}\n',
        flush: true,
      );
    }
    await file.writeAsString('$message\n', mode: FileMode.append, flush: true);
  }).catchError((Object _) {
    // Storage or platform-channel failure must never alter authentication.
  });
  return _pending;
}
