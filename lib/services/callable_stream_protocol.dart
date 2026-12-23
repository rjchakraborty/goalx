import 'dart:convert';

import 'package:cloud_functions/cloud_functions.dart';

const callableStreamFrameLimit = 65536;

/// Only thrown while obtaining credentials, before dispatching a new request.
class CallableRequestNotSent implements Exception {
  const CallableRequestNotSent();
}

Future<String> loadCallableCredential(Future<String?> Function() load) async {
  try {
    final value = await load();
    if (value != null && value.isNotEmpty) return value;
  } catch (_) {
    // Credential errors can contain provider details; keep them out of chat.
  }
  throw const CallableRequestNotSent();
}

const _errorCodes = {
  'INVALID_ARGUMENT': 'invalid-argument',
  'UNAUTHENTICATED': 'unauthenticated',
  'PERMISSION_DENIED': 'permission-denied',
  'NOT_FOUND': 'not-found',
  'ALREADY_EXISTS': 'already-exists',
  'FAILED_PRECONDITION': 'failed-precondition',
  'ABORTED': 'aborted',
  'RESOURCE_EXHAUSTED': 'resource-exhausted',
  'CANCELLED': 'cancelled',
  'OUT_OF_RANGE': 'out-of-range',
  'UNIMPLEMENTED': 'unimplemented',
  'DATA_LOSS': 'data-loss',
  'UNKNOWN': 'unknown',
  'INTERNAL': 'internal',
  'UNAVAILABLE': 'unavailable',
  'DEADLINE_EXCEEDED': 'deadline-exceeded',
};

/// Some callable rejections precede SSE headers and arrive as text/html.
/// Only an error may cross this boundary; never accept a result or progress.
FirebaseFunctionsException callableRejectedResponse(
    int status, List<int> bytes) {
  Object? body;
  try {
    if (bytes.length >= callableStreamFrameLimit) {
      throw const FormatException('Sara error response is too large.');
    }
    final text = utf8.decode(bytes).trim();
    body =
        jsonDecode(text.startsWith('data:') ? text.substring(5).trim() : text);
  } on FormatException {
    // Infrastructure HTML and malformed envelopes are never displayed.
  }
  final error = body is Map && body.length == 1 ? body['error'] : null;
  if (status == 200 &&
      (error is! Map || !_errorCodes.containsKey(error['status']))) {
    throw const FormatException('Sara did not return a response stream.');
  }
  return callableStreamError(status, error is Map ? {'error': error} : null);
}

FirebaseFunctionsException callableStreamError(int status, Object? body) {
  final error = body is Map ? body['error'] : null;
  final fallback = switch (status) {
    400 => 'invalid-argument',
    401 => 'unauthenticated',
    403 => 'permission-denied',
    404 => 'not-found',
    409 => 'aborted',
    429 => 'resource-exhausted',
    501 => 'unimplemented',
    503 => 'unavailable',
    504 => 'deadline-exceeded',
    _ => 'internal',
  };
  return FirebaseFunctionsException(
    code: error is Map ? _errorCodes[error['status']] ?? fallback : fallback,
    message: 'Sara could not complete this request.',
    details: error is Map ? error['details'] : null,
  );
}

/// Callable SSE frames contain progress or a terminal result, never raw HTML.
/// The caller still validates progress, owner identity and the complete result.
Stream<Map<String, dynamic>> decodeCallableStream(
    Stream<List<int>> bytes) async* {
  var pending = '';
  var completed = false;
  Map<String, dynamic>? frame(String line) {
    if (line.length > callableStreamFrameLimit) {
      throw const FormatException('Sara stream frame is too large.');
    }
    if (!line.startsWith('data:')) return null;
    final value = jsonDecode(line.substring(5).trim());
    if (value is! Map<String, dynamic> ||
        value.length != 1 ||
        !const {'message', 'result', 'error'}.contains(value.keys.single)) {
      throw const FormatException('Invalid Sara stream frame.');
    }
    if (value.containsKey('error')) throw callableStreamError(500, value);
    if (value.containsKey('result')) {
      if (completed) {
        throw const FormatException('Sara returned more than one result.');
      }
      completed = true;
    }
    return value;
  }

  await for (final text in bytes.transform(utf8.decoder)) {
    pending += text;
    var newline = pending.indexOf('\n');
    while (newline >= 0) {
      final value = frame(pending.substring(0, newline).trimRight());
      pending = pending.substring(newline + 1);
      if (value != null) yield value;
      newline = pending.indexOf('\n');
    }
    if (pending.length > callableStreamFrameLimit) {
      throw const FormatException('Sara stream frame is too large.');
    }
  }
  if (pending.isNotEmpty) {
    final value = frame(pending.trimRight());
    if (value != null) yield value;
  }
  if (!completed) {
    throw const FormatException('Sara stream ended without a result.');
  }
}
