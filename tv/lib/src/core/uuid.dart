import 'dart:math';

/// UUIDv7：48 位毫秒时间戳 + 版本/变体位 + 随机位。
///
/// TV 的配对 ID 和每条评分事件 ID 都由这里生成，保证稳定且不重复。
class Uuid7 {
  Uuid7._();

  static String generate({Random? random, DateTime? now}) {
    final rnd = random ?? Random.secure();
    final millis = (now ?? DateTime.now()).toUtc().millisecondsSinceEpoch;

    final bytes = List<int>.filled(16, 0);

    // bytes[0..5]：48 位大端毫秒时间戳。
    for (var i = 0; i < 6; i++) {
      bytes[i] = (millis >> (8 * (5 - i))) & 0xff;
    }

    // bytes[6] 高 4 位是版本 7，低 4 位 + bytes[7] 是 12 位随机数。
    final randA = rnd.nextInt(1 << 12);
    bytes[6] = 0x70 | ((randA >> 8) & 0x0f);
    bytes[7] = randA & 0xff;

    // bytes[8] 高 2 位是 RFC 4122 变体，其余 62 位随机。
    bytes[8] = 0x80 | rnd.nextInt(1 << 6);
    for (var i = 9; i < 16; i++) {
      bytes[i] = rnd.nextInt(256);
    }

    final hex = bytes
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-${hex.substring(16, 20)}-'
        '${hex.substring(20)}';
  }

  static bool isValid(String value) {
    return RegExp(
      r'^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
      caseSensitive: false,
    ).hasMatch(value);
  }
}
