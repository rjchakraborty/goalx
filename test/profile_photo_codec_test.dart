import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/services/profile_photo_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('profile image codec works on the selected Flutter platform', () async {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawRect(const ui.Rect.fromLTWH(0, 0, 32, 16),
        ui.Paint()..color = const ui.Color(0xff123456));
    final picture = recorder.endRecording();
    final original = await picture.toImage(32, 16);
    picture.dispose();
    final data = await original.toByteData(format: ui.ImageByteFormat.png);
    original.dispose();
    final png = await ProfilePhotoService.thumbnail(data!.buffer.asUint8List());
    expect(png.length, lessThanOrEqualTo(262144));
    final codec = await ui.instantiateImageCodec(png);
    final frame = await codec.getNextFrame();
    expect(frame.image.width, 192);
    expect(frame.image.height, 192);
    frame.image.dispose();
    codec.dispose();
  });
}
