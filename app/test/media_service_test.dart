import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:wordsprout/services/media_service.dart';

// 1x1 transparent PNG.
final _pngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('prepareImage always returns a temporary copy, never the source file',
      () async {
    final directory = await Directory.systemTemp.createTemp('wordsprout-test');
    final source = File('${directory.path}/screenshot.png');
    await source.writeAsBytes(_pngBytes);
    String? prepared;
    try {
      prepared = await MediaService.prepareImage(source.path);
      expect(prepared, isNot(source.path));
      expect(File(prepared).existsSync(), isTrue);
      expect(await File(prepared).length(), greaterThan(0));
      // The original screenshot is left untouched for the user.
      expect(await source.exists(), isTrue);
      expect(await source.length(), _pngBytes.length);
    } finally {
      if (prepared != null) {
        final file = File(prepared);
        if (await file.exists()) {
          await file.delete();
        }
        final parent = file.parent;
        if (parent.path.contains('wordsprout_img')) {
          try {
            await parent.delete(recursive: true);
          } catch (_) {}
        }
      }
      await directory.delete(recursive: true);
    }
  });

  test('prepareThumbnail shrinks to 320 px on the long edge', () async {
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.drawRect(
      const ui.Rect.fromLTWH(0, 0, 800, 400),
      ui.Paint()..color = const ui.Color(0xFF44AA66),
    );
    final picture = recorder.endRecording();
    final image = await picture.toImage(800, 400);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    final path = await MediaService.prepareThumbnailBytes(
        data!.buffer.asUint8List());
    String? generated;
    try {
      generated = path;
      final codec =
          await ui.instantiateImageCodec(await File(path).readAsBytes());
      final frame = await codec.getNextFrame();
      expect(frame.image.width, 320);
      expect(frame.image.height, 160);
      frame.image.dispose();
      codec.dispose();
    } finally {
      if (generated != null) {
        final file = File(generated);
        if (await file.exists()) {
          final parent = file.parent;
          await file.delete();
          if (parent.path.contains('wordsprout_img')) {
            try {
              await parent.delete(recursive: true);
            } catch (_) {}
          }
        }
      }
    }
  });

  test('prepareImage rejects empty and unreadable images', () async {
    final directory = await Directory.systemTemp.createTemp('wordsprout-test');
    try {
      final empty = File('${directory.path}/empty.png');
      await empty.writeAsBytes(const []);
      await expectLater(
        MediaService.prepareImage(empty.path),
        throwsA(isA<MediaException>()),
      );
      final bad = File('${directory.path}/bad.png');
      await bad.writeAsBytes(utf8.encode('not an image'));
      await expectLater(
        MediaService.prepareImage(bad.path),
        throwsA(isA<MediaException>()),
      );
    } finally {
      await directory.delete(recursive: true);
    }
  });
}
