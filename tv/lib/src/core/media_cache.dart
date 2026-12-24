import 'dart:io';

import 'api_client.dart';
import 'app_storage.dart';
import 'errors.dart';
import 'file_utils.dart';
import 'models.dart';

/// cache/media/{sha256} 的路径与写入规则。
class MediaCache {
  MediaCache(this.storage);

  final AppStorage storage;

  Directory get directory => storage.mediaDirectory;

  static final RegExp _sha256Pattern = RegExp(r'^[0-9a-fA-F]{64}$');

  static String sanitizeSegment(String value) {
    final cleaned = value.replaceAll(RegExp(r'[^0-9a-zA-Z._-]'), '_');
    return cleaned.isEmpty ? 'media' : cleaned;
  }

  /// 媒体按桌面给的 sha256 命名；异常缺失时退回 `{cardId}_{kind}`。
  String fileNameFor(
    MediaRef ref, {
    required String cardId,
    required String kind,
  }) {
    if (_sha256Pattern.hasMatch(ref.sha256)) {
      return ref.sha256.toLowerCase();
    }
    return '${sanitizeSegment(cardId)}_${sanitizeSegment(kind)}';
  }

  File fileFor(MediaRef ref, {required String cardId, required String kind}) {
    return File(
      joinPath(storage.mediaDirectory.path, [
        fileNameFor(ref, cardId: cardId, kind: kind),
      ]),
    );
  }

  /// 已缓存且字节数匹配时直接复用，避免重复下载。
  Future<File?> existingValid(
    MediaRef ref, {
    required String cardId,
    required String kind,
  }) async {
    final file = fileFor(ref, cardId: cardId, kind: kind);
    if (!await file.exists()) return null;
    if (ref.bytes <= 0) return file;
    final length = await file.length();
    return length == ref.bytes ? file : null;
  }

  Future<File> store(
    MediaRef ref,
    List<int> bytes, {
    required String cardId,
    required String kind,
  }) async {
    if (ref.bytes > 0 && ref.bytes != bytes.length) {
      throw MediaException('${kind == 'image' ? '图片' : '录音'}长度和主机记录不一致，已跳过。');
    }
    final file = fileFor(ref, cardId: cardId, kind: kind);
    await storage.mediaDirectory.create(recursive: true);
    await writeBytesAtomic(file, bytes);
    return file;
  }

  Future<int> cacheCard(DesktopApi api, TvCard card) async {
    var failures = 0;
    for (final (ref, kind) in [
      if (card.image case final ref?) (ref, 'image'),
      if (card.audio case final ref?) (ref, 'audio'),
      if (card.speech case final ref?) (ref, 'speech'),
    ]) {
      try {
        final existing = await existingValid(
          ref,
          cardId: card.cardId,
          kind: kind,
        );
        if (existing != null) continue;
        final download = await api.downloadMedia(ref);
        await store(ref, download.bytes, cardId: card.cardId, kind: kind);
      } on ApiException catch (error) {
        if (error.unauthorized) rethrow;
        failures++;
      } on Exception {
        failures++;
      }
    }
    return failures;
  }

  File? cachedFile(
    MediaRef? ref, {
    required String cardId,
    required String kind,
  }) {
    if (ref == null) return null;
    final file = fileFor(ref, cardId: cardId, kind: kind);
    try {
      if (!file.existsSync()) return null;
      return ref.bytes <= 0 || file.lengthSync() == ref.bytes ? file : null;
    } on FileSystemException {
      return null;
    }
  }

  File? imageFor(TvCard card) =>
      cachedFile(card.image, cardId: card.cardId, kind: 'image');

  File? audioFor(TvCard card) =>
      cachedFile(card.audio, cardId: card.cardId, kind: 'audio') ??
      cachedFile(card.speech, cardId: card.cardId, kind: 'speech');
}
