/// Only supported internal pages may survive startup and authentication.
/// The destination belongs to one launch; it is never saved in user storage.
String startupDestination(Object? value) => switch (value) {
      '/sara' || '/saathi' => '/sara',
      _ => '/home',
    };
