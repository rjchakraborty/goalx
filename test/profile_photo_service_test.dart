import 'dart:typed_data';
import 'dart:ui' as ui;
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/firebase_options.dart';
import 'package:goal_x/services/profile_photo_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('custom photo must belong to this owner and configured bucket', () {
    final bucket = DefaultFirebaseOptions.currentPlatform.storageBucket;
    final base =
        'https://firebasestorage.googleapis.com/v0/b/$bucket/o/';
    expect(
        ProfilePhotoService.isCustomPhoto(
            '${base}profile_photos%2Fowner%2Favatar.png?alt=media', 'owner'),
        isTrue);
    expect(
        ProfilePhotoService.isCustomPhoto(
            '${base}profile_photos%2Fother%2Favatar.png', 'owner'),
        isFalse);
    expect(
        ProfilePhotoService.isCustomPhoto(
            'https://example.test/avatar.png', 'owner'),
        isFalse);
    for (final url in [
      null,
      '',
      '${base.replaceFirst(bucket!, "another-project.firebasestorage.app")}profile_photos%2Fowner%2Favatar.png',
      '${base.replaceFirst("https:", "http:")}profile_photos%2Fowner%2Favatar.png',
      '${base}profile_photos%2Fowner%2Fother.png'
    ]) {
      expect(ProfilePhotoService.isCustomPhoto(url, 'owner'), isFalse);
    }
  });
  test('actual image decode produces bounded square PNG', () async {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawRect(const ui.Rect.fromLTWH(0, 0, 32, 16),
        ui.Paint()..color = const ui.Color(0xff123456));
    final picture = recorder.endRecording();
    final image = await picture.toImage(32, 16);
    final original = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    picture.dispose();
    final bytes =
        await ProfilePhotoService.thumbnail(original!.buffer.asUint8List());
    final directory = await Directory.systemTemp.createTemp('profile-photo-');
    try {
      final file = File('${directory.path}/photo.png');
      await file.writeAsBytes(original.buffer.asUint8List());
      final fromFile = await ProfilePhotoService.readPhoto(file.openRead(),
          size: await file.length());
      expect(fromFile, bytes);
      await file.writeAsBytes(Uint8List(5 * 1024 * 1024 + 1));
      var opened = false;
      Stream<List<int>> observedRead() async* {
        opened = true;
        yield* file.openRead();
      }

      await expectLater(
          ProfilePhotoService.readPhoto(observedRead(),
              size: await file.length()),
          throwsFormatException);
      expect(opened, isFalse);
      await expectLater(
          ProfilePhotoService.readPhoto(file.openRead(), size: 1),
          throwsFormatException);
    } finally {
      await directory.delete(recursive: true);
    }
    expect(bytes.length, lessThanOrEqualTo(262144));
    final codec = await ui.instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();
    expect(frame.image.width, 192);
    expect(frame.image.height, 192);
    frame.image.dispose();
    codec.dispose();
    await expectLater(
        ProfilePhotoService.thumbnail(Uint8List(5 * 1024 * 1024 + 1)),
        throwsFormatException);
    await expectLater(
        ProfilePhotoService.thumbnail(Uint8List.fromList([1, 2, 3])),
        throwsException);
    await expectLater(
        ProfilePhotoService.thumbnail(Uint8List(64)), throwsException);
  });
}
