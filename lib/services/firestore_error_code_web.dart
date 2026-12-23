import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'firestore_error_code.dart' as common;

String? firestoreErrorCode(Object error) {
  final coded = common.firestoreErrorCode(error);
  if (coded != null) return coded;
  try {
    final value = (error as JSObject).getProperty<JSAny?>('code'.toJS);
    if (value == null || !value.typeofEquals('string')) return null;
    final code =
        (value as JSString).toDart.replaceFirst(RegExp(r'^firestore/'), '');
    return RegExp(r'^[a-z-]{1,64}$').hasMatch(code) ? code : null;
  } catch (_) {
    return null;
  }
}
