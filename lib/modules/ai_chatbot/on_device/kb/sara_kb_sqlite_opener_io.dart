import 'dart:io';
import 'dart:typed_data';

import 'package:sqlite3/common.dart';
import 'package:sqlite3/sqlite3.dart' as ffi_sqlite;

CommonDatabase? openSqliteInMemory() => ffi_sqlite.sqlite3.openInMemory();

CommonDatabase? openSqliteFile(String path) => ffi_sqlite.sqlite3.open(path);

Uint8List decodeGzipBytes(Uint8List bytes) =>
    Uint8List.fromList(gzip.decode(bytes));
