import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:file_picker/file_picker.dart';
import 'package:firebase_storage/firebase_storage.dart';
import '../firebase_options.dart';
import 'flow_diagnostics.dart';

class ProfilePhotoService {
  // Enable only after Storage rules and account-erasure acceptance.
  static const enabled = bool.fromEnvironment('PROFILE_PHOTO_UPLOAD_ENABLED');
  static bool isCustomPhoto(String? url, String uid) {
    final uri = Uri.tryParse(url ?? '');
    return uri?.scheme == 'https' &&
        uri?.host == 'firebasestorage.googleapis.com' &&
        uri?.pathSegments.length == 5 &&
        uri?.pathSegments[0] == 'v0' &&
        uri?.pathSegments[1] == 'b' &&
        uri?.pathSegments[2] ==
            DefaultFirebaseOptions.currentPlatform.storageBucket &&
        uri?.pathSegments[3] == 'o' &&
        uri?.pathSegments[4] == 'profile_photos/$uid/avatar.png';
  }

  static Future<Uint8List?> pickPhoto() async {
    final result = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: ['jpg', 'jpeg', 'png', 'webp']);
    if (result == null) return null;
    return readPhoto(result.readAsByteStream(), size: await result.length());
  }

  static Future<Uint8List> readPhoto(Stream<List<int>> stream,
      {required int size}) async {
    final flow = FlowDiagnostics('profile.photo_read');
    if (size <= 0 || size > 5 * 1024 * 1024) {
      throw const FormatException('Choose a photo smaller than 5 MB.');
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk
        in stream.timeout(const Duration(seconds: 15))) {
      if (bytes.length + chunk.length > 5 * 1024 * 1024) {
        throw const FormatException('Choose a photo smaller than 5 MB.');
      }
      bytes.add(chunk);
    }
    flow.event('read_complete');
    return thumbnail(bytes.takeBytes());
  }

  static Future<Uint8List> thumbnail(Uint8List bytes) async {
    final flow = FlowDiagnostics('profile.photo_resize');
    if (bytes.isEmpty || bytes.length > 5 * 1024 * 1024) {
      throw const FormatException('Choose a photo smaller than 5 MB.');
    }
    if (bytes.length < 12) {
      throw const FormatException('Choose a valid image.');
    }
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    // ImageDescriptor dimensions are unavailable on web. This API owns buffer
    // disposal and supplies dimensions on both web and native platforms.
    final codec = await ui.instantiateImageCodecWithSize(buffer,
        getTargetSize: (width, height) {
      if (width > 8192 || height > 8192) {
        throw const FormatException('Choose a smaller photo.');
      }
      flow.event('dimensions_ready');
      final scale = 192 / (width > height ? width : height);
      return ui.TargetImageSize(
          width: (width * scale).round().clamp(1, 192),
          height: (height * scale).round().clamp(1, 192));
    });
    try {
      final frame = await codec.getNextFrame();
      flow.event('frame_ready');
      final source = frame.image;
      try {
        final side =
            source.width < source.height ? source.width : source.height;
        final recorder = ui.PictureRecorder();
        final canvas = ui.Canvas(recorder);
        canvas.drawImageRect(
            source,
            ui.Rect.fromLTWH((source.width - side) / 2,
                (source.height - side) / 2, side.toDouble(), side.toDouble()),
            const ui.Rect.fromLTWH(0, 0, 192, 192),
            ui.Paint());
        final picture = recorder.endRecording();
        late ui.Image image;
        try {
          image = await picture.toImage(192, 192);
        } finally {
          picture.dispose();
        }
        try {
          final data = await image.toByteData(format: ui.ImageByteFormat.png);
          flow.event('encoded');
          if (data == null || data.lengthInBytes > 256 * 1024) {
            throw const FormatException('This photo could not be resized.');
          }
          return data.buffer
              .asUint8List(data.offsetInBytes, data.lengthInBytes);
        } finally {
          image.dispose();
        }
      } finally {
        source.dispose();
      }
    } finally {
      codec.dispose();
    }
  }

  static Future<String> upload(String uid, Uint8List bytes) async {
    final ref = FirebaseStorage.instance.ref('profile_photos/$uid/avatar.png');
    final task = ref.putData(
        bytes,
        SettableMetadata(
            contentType: 'image/png', cacheControl: 'private,max-age=3600'));
    try {
      await task.timeout(const Duration(seconds: 45));
    } on TimeoutException {
      await task.cancel().timeout(const Duration(seconds: 5));
      rethrow;
    }
    final url = Uri.parse(
        await ref.getDownloadURL().timeout(const Duration(seconds: 15)));
    return url.replace(queryParameters: {
      ...url.queryParameters,
      'v': DateTime.now().millisecondsSinceEpoch.toString()
    }).toString();
  }
}
