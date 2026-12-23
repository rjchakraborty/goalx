import 'dart:convert';
import 'dart:js_interop';

import 'package:firebase_app_check/firebase_app_check.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:web/web.dart' as web;

import 'callable_stream_protocol.dart';
import 'flow_diagnostics.dart';

// The installed web callable SDK returns the terminal stream value as JS data.
// Keep this boundary conversion separate from response validation.
Object? callableStreamResult(Object? value) {
  if (value == null || value is Map) return value;
  return (value as JSAny).dartify();
}

/// Keep HTTP errors and incomplete streams observable to same-ID recovery.
/// The installed SDK's streaming path does not settle ordinary JSON errors.
Stream<Map<String, dynamic>> streamSaathiCallable({
  required Map<String, dynamic> parameters,
  required String region,
  required String expectedUid,
  required void Function() checkIdentity,
}) async* {
  final timing = FlowDiagnostics('sara.transport');
  checkIdentity();
  final user = FirebaseAuth.instance.currentUser;
  if (user == null || user.isAnonymous || user.uid != expectedUid) {
    throw StateError('Sara could not verify the request owner.');
  }
  final token = await loadCallableCredential(() => user.getIdToken());
  timing.event('auth_token_ready');
  checkIdentity();
  final appCheck =
      await loadCallableCredential(() => FirebaseAppCheck.instance.getToken());
  timing.event('app_check_ready');
  checkIdentity();
  final project = Firebase.app().options.projectId;
  final endpoint =
      Uri.https('$region-$project.cloudfunctions.net', '/generateSaathi');
  final controller = web.AbortController();
  web.ReadableStreamDefaultReader? reader;
  try {
    timing.event('fetch_started');
    final response = await web.window
        .fetch(
          endpoint.toString().toJS,
          web.RequestInit(
            method: 'POST',
            headers: web.Headers({
              'Content-Type': 'application/json',
              'Accept': 'text/event-stream',
              'Authorization': 'Bearer $token',
              'X-Firebase-AppCheck': appCheck,
            }.jsify() as JSObject),
            body: jsonEncode({'data': parameters}).toJS,
            signal: controller.signal,
          ),
        )
        .toDart;
    timing.event('headers_received');
    checkIdentity();
    if (response.body == null) {
      throw const FormatException('Sara returned an empty response.');
    }
    reader = response.body!.getReader() as web.ReadableStreamDefaultReader;
    final bytes = _readBytes(reader, checkIdentity);
    final contentType = response.headers
        .get('content-type')
        ?.split(';')
        .first
        .trim()
        .toLowerCase();
    if (response.status != 200 || contentType != 'text/event-stream') {
      final body = <int>[];
      await for (final part in bytes) {
        final remaining = callableStreamFrameLimit - body.length;
        body.addAll(part.take(remaining));
        if (part.length >= remaining) break;
      }
      throw callableRejectedResponse(response.status, body);
    }
    var firstFrame = true;
    var firstDraft = true;
    await for (final frame in decodeCallableStream(bytes)) {
      checkIdentity();
      if (firstFrame) {
        firstFrame = false;
        timing.event('first_frame');
      }
      final message = frame['message'];
      if (firstDraft &&
          message is Map &&
          message['message'] is String &&
          (message['message'] as String).trim().isNotEmpty) {
        firstDraft = false;
        timing.event('first_draft');
      }
      yield frame;
    }
    timing.event('stream_completed');
  } finally {
    controller.abort();
    if (reader != null) {
      try {
        await reader.cancel().toDart;
        reader.releaseLock();
      } catch (_) {
        // Transport cleanup must not replace the original outcome.
      }
    }
  }
}

Stream<List<int>> _readBytes(web.ReadableStreamDefaultReader reader,
    void Function() checkIdentity) async* {
  while (true) {
    final chunk = await reader.read().toDart;
    checkIdentity();
    if (chunk.done) return;
    final value = chunk.value;
    if (value == null) {
      throw const FormatException('Invalid Sara response chunk.');
    }
    yield (value as JSUint8Array).toDart;
  }
}
