import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

class MediaService {
  MediaService._();

  static const int maxInputBytes = 10 * 1024 * 1024;
  static const int maxDimension = 1600;
  static const int thumbnailDimension = 320;

  /// Shrinks still images to 1600 px and preserves GIFs within that limit.
  /// Returns a temporary path the core can import. The original file is never
  /// modified, and callers can safely delete the returned temporary file after
  /// saving the card.
  static Future<String> prepareImage(String sourcePath) async {
    final file = File(sourcePath);
    if (!await file.exists()) {
      throw const MediaException('选择的图片无法读取');
    }
    final bytes = await file.readAsBytes();
    return prepareImageBytes(bytes);
  }

  /// Same validation and shrinking as [prepareImage], for images that did not
  /// come from a file (for example a generated illustration). The caller owns
  /// the returned temporary file.
  static Future<String> prepareImageBytes(Uint8List bytes) async {
    if (bytes.isEmpty) {
      throw const MediaException('图片是空的');
    }
    if (bytes.length > maxInputBytes) {
      throw const MediaException('图片超过 10 MB，请换一张更小的图片');
    }
    final signature =
        bytes.length >= 10 ? String.fromCharCodes(bytes, 0, 6) : '';
    final isGif = signature == 'GIF87a' || signature == 'GIF89a';
    if (isGif) {
      // Check the logical canvas before allocating a decoded frame.
      final header = ByteData.sublistView(bytes);
      final width = header.getUint16(6, Endian.little);
      final height = header.getUint16(8, Endian.little);
      if (width > maxDimension || height > maxDimension) {
        throw const MediaException(
          'GIF 最长边不能超过 $maxDimension 像素，请缩小后再导入',
        );
      }
    }
    ui.Codec? codec;
    try {
      codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      final image = frame.image;
      final width = image.width;
      final height = image.height;
      final longest = width > height ? width : height;
      if (isGif || longest <= maxDimension) {
        image.dispose();
        return await _writeTemporaryImage(bytes, isGif ? 'gif' : 'png');
      }
      image.dispose();
      final scale = maxDimension / longest;
      final targetWidth = (width * scale).round().clamp(1, maxDimension);
      final targetHeight = (height * scale).round().clamp(1, maxDimension);
      codec.dispose();
      codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: targetWidth,
        targetHeight: targetHeight,
      );
      final scaledFrame = await codec.getNextFrame();
      final scaled = scaledFrame.image;
      final data = await scaled.toByteData(format: ui.ImageByteFormat.png);
      scaled.dispose();
      if (data == null) {
        throw const MediaException('无法处理这张图片');
      }
      return await writeTemporaryPng(data.buffer.asUint8List());
    } on MediaException {
      rethrow;
    } catch (_) {
      throw const MediaException('这张图片无法读取，请换一张 PNG、JPEG、WebP 或 GIF');
    } finally {
      codec?.dispose();
    }
  }

  /// Builds the 320px thumbnail the core stores next to the image (10.5).
  /// The caller owns the returned temporary file.
  static Future<String> prepareThumbnail(String sourcePath) async {
    final file = File(sourcePath);
    if (!await file.exists()) {
      throw const MediaException('选择的图片无法读取');
    }
    return prepareThumbnailBytes(await file.readAsBytes());
  }

  static Future<String> prepareThumbnailBytes(Uint8List bytes) async {
    if (bytes.isEmpty) {
      throw const MediaException('图片是空的');
    }
    ui.Codec? codec;
    try {
      codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      final image = frame.image;
      final longest = image.width > image.height ? image.width : image.height;
      if (longest <= thumbnailDimension) {
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        image.dispose();
        if (data == null) {
          throw const MediaException('无法处理这张图片');
        }
        return await writeTemporaryPng(data.buffer.asUint8List());
      }
      final scale = thumbnailDimension / longest;
      final targetWidth = (image.width * scale).round().clamp(1, thumbnailDimension);
      final targetHeight = (image.height * scale).round().clamp(1, thumbnailDimension);
      image.dispose();
      codec.dispose();
      codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: targetWidth,
        targetHeight: targetHeight,
      );
      final scaledFrame = await codec.getNextFrame();
      final scaled = scaledFrame.image;
      final data = await scaled.toByteData(format: ui.ImageByteFormat.png);
      scaled.dispose();
      if (data == null) {
        throw const MediaException('无法处理这张图片');
      }
      return await writeTemporaryPng(data.buffer.asUint8List());
    } on MediaException {
      rethrow;
    } catch (_) {
      throw const MediaException('这张图片无法生成缩略图');
    } finally {
      codec?.dispose();
    }
  }

  /// Writes a temporary PNG for the catalog/crop flow. The caller owns the
  /// returned file and may delete it once the card has been saved.
  static Future<String> writeTemporaryPng(Uint8List bytes) =>
      _writeTemporaryImage(bytes, 'png');

  static Future<String> _writeTemporaryImage(
    Uint8List bytes,
    String extension,
  ) async {
    final directory = await Directory.systemTemp.createTemp('wordsprout_img');
    final output = File('${directory.path}/image.$extension');
    await output.writeAsBytes(bytes, flush: true);
    return output.path;
  }

  static Future<Uint8List?> readSmallFile(String path) async {
    final file = File(path);
    if (!await file.exists()) {
      return null;
    }
    return file.readAsBytes();
  }
}

class MediaException implements Exception {
  const MediaException(this.message);
  final String message;

  @override
  String toString() => message;
}
