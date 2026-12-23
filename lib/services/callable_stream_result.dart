Object? callableStreamResult(Object? value) => value;

Stream<Map<String, dynamic>> streamSaathiCallable({
  required Map<String, dynamic> parameters,
  required String region,
  required String expectedUid,
  required void Function() checkIdentity,
}) =>
    throw UnsupportedError('This transport is only used by web chat.');
