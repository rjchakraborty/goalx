import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:sqlite3/common.dart';

CommonDatabase? openSqliteInMemory() => null;

CommonDatabase? openSqliteFile(String path) => null;

Uint8List decodeGzipBytes(Uint8List bytes) =>
    Uint8List.fromList(GZipDecoder().decodeBytes(bytes));
