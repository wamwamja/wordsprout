import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../models/json.dart';
import 'replication_plan.dart';

const _api = '/replication/v1';
const _pairAlphabet = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';

String normalizePairCode(String input) {
  final value = input
      .toUpperCase()
      .replaceAll(RegExp(r'[\s-]'), '')
      .replaceAll('O', '0')
      .replaceAll('I', '1')
      .replaceAll('L', '1');
  if (value.length != 16 || !value.split('').every(_pairAlphabet.contains)) {
    throw const FormatException('请输入配对窗口显示的四组配对码。');
  }
  return value;
}

String _pairFingerprint(String pin) {
  final prefix = StringBuffer();
  var bits = 0;
  var value = 0;
  // The first 60 bits of the public-key SHA-256 are the first three groups.
  for (var index = 0; index < 16; index += 2) {
    value =
        (value << 8) | int.parse(pin.substring(index, index + 2), radix: 16);
    bits += 8;
    while (bits >= 5 && prefix.length < 12) {
      bits -= 5;
      prefix.write(_pairAlphabet[(value >> bits) & 31]);
    }
    value &= (1 << bits) - 1;
  }
  return prefix.toString();
}

String windowsEndpoint(String input) {
  final value = input.trim();
  final parts = value.split(':');
  final ip = InternetAddress.tryParse(parts.first);
  final port = parts.length == 1 ? 47840 : int.tryParse(parts.last);
  if (parts.length > 2 ||
      ip == null ||
      ip.type != InternetAddressType.IPv4 ||
      ip.address == '0.0.0.0' ||
      ip.rawAddress.first >= 224 ||
      port == null ||
      port < 1 ||
      port > 65535) {
    throw const FormatException('请输入配对窗口显示的服务器地址，例如 192.168.1.20:47840。');
  }
  return '${ip.address}:$port';
}

class SyncHttpError implements Exception {
  const SyncHttpError(this.code, this.body);

  final int code;
  final SyncJson body;

  @override
  String toString() => switch (body['error']) {
    'unauthorized' => '配对已失效，请重新配对。',
    'invalid_or_expired_invitation' => '邀请已过期或无效，请重新生成。',
    'invitation_used' => '这份邀请已经使用过了。',
    'invalid_pair_code' => '配对码不正确，请核对配对窗口显示的字符。',
    'pair_code_expired' => '配对码已过期，请在配对窗口换一个配对码。',
    'pair_code_locked' => '输入错误次数过多，请在配对窗口换一个配对码。',
    'library_or_epoch_changed' => '服务的词库或恢复代已变化，请重新核对配对。',
    'snapshot_required' => '服务端要求重新下载快照。',
    'blob_missing' => '服务端缺少本次变更的媒体。',
    'merge_conflict' => '有变更需要确认。',
    _ => '词库同步服务器返回 $code（${body['error'] ?? '请求失败'}）。',
  };
}

class SyncTransport {
  SyncTransport(this.connection, {String? pairingPrefix})
    : address = windowsEndpoint(asString(connection['address'])),
      _client = HttpClient(context: SecurityContext(withTrustedRoots: false)) {
    final pin = asString(connection['spki_sha256']).toLowerCase();
    if (pairingPrefix == null && !RegExp(r'^[a-f0-9]{64}$').hasMatch(pin)) {
      throw const FormatException('邀请缺少有效的公钥指纹。');
    }
    if (pairingPrefix != null &&
        (connection['device_token'] != null || pairingPrefix.length != 12)) {
      throw const FormatException('配对码指纹无效。');
    }
    _client.connectionTimeout = const Duration(seconds: 4);
    _client.findProxy = (_) => 'DIRECT';
    // No system roots are loaded. The callback is the sole trust decision.
    _client.badCertificateCallback = (certificate, host, port) {
      final now = DateTime.now();
      if (host != address.split(':').first ||
          port != int.parse(address.split(':').last) ||
          now.isBefore(certificate.startValidity) ||
          now.isAfter(certificate.endValidity)) {
        return false;
      }
      final actual = subjectKeyPin(certificate.der);
      if (actual == null) return false;
      if (pairingPrefix == null) return actual == pin;
      if (_authenticatedPin != null) return actual == _authenticatedPin;
      if (_pairFingerprint(actual) != pairingPrefix) return false;
      _authenticatedPin = actual;
      return true;
    };
  }

  final SyncJson connection;
  final String address;
  final HttpClient _client;
  String? _authenticatedPin;
  String? get authenticatedPin => _authenticatedPin;
  static const _timeout = Duration(seconds: 35);

  void close() => _client.close(force: true);

  Future<HttpClientRequest> _request(String method, String path) async {
    final request = await _client
        .openUrl(method, Uri.parse('https://$address$_api$path'))
        .timeout(_timeout);
    request.followRedirects = false;
    if (connection['device_token'] != null) {
      request.headers.set(
        HttpHeaders.authorizationHeader,
        'Bearer ${connection['device_token']}',
      );
      request.headers.set(
        'X-WordSprout-Library',
        asString(connection['library_id']),
      );
      request.headers.set('X-WordSprout-Epoch', asString(connection['epoch']));
    }
    return request;
  }

  Future<Uint8List> _bytes(HttpClientResponse response, int limit) async {
    final bytes = BytesBuilder(copy: false);
    await for (final data in response.timeout(_timeout)) {
      if (bytes.length + data.length > limit) {
        throw const FormatException('同步响应超过大小限制。');
      }
      bytes.add(data);
    }
    return bytes.takeBytes();
  }

  Future<SyncJson> json(
    String method,
    String path, {
    SyncJson? data,
    int code = 200,
  }) async {
    final request = await _request(method, path);
    if (data != null) {
      request.headers.contentType = ContentType.json;
      request.add(utf8.encode(jsonEncode(data)));
    }
    final response = await request.close().timeout(_timeout);
    final content = await _bytes(response, 64 * 1024 * 1024);
    SyncJson body;
    try {
      body = asMap(jsonDecode(utf8.decode(content)));
    } on FormatException {
      body = {};
    }
    if (response.statusCode != code) {
      throw SyncHttpError(response.statusCode, body);
    }
    if (body.isEmpty) throw const FormatException('词库同步服务器返回了无效的数据。');
    return body;
  }

  Future<void> upload(String hash, Uint8List bytes) async {
    if (sha256.convert(bytes).toString() != hash) {
      throw const FormatException('本机待上传媒体校验失败。');
    }
    final head = await (await _request(
      'HEAD',
      '/blobs/$hash',
    )).close().timeout(_timeout);
    await head.drain<void>().timeout(_timeout);
    if (head.statusCode == 200 && head.contentLength == bytes.length) return;
    if (head.statusCode != 404) throw SyncHttpError(head.statusCode, {});
    final put = await _request('PUT', '/blobs/$hash');
    put.contentLength = bytes.length;
    put.add(bytes);
    final response = await put.close().timeout(_timeout);
    await response.drain<void>().timeout(_timeout);
    if (response.statusCode != 204)
      throw SyncHttpError(response.statusCode, {});
  }

  Future<Uint8List> download(String hash, int size) async {
    final response = await (await _request(
      'GET',
      '/blobs/$hash',
    )).close().timeout(_timeout);
    final content = await _bytes(response, size);
    if (response.statusCode != 200)
      throw SyncHttpError(response.statusCode, {});
    if (content.length != size || sha256.convert(content).toString() != hash) {
      throw const FormatException('下载的媒体校验失败。');
    }
    return content;
  }
}

/// The Go service pins the DER SubjectPublicKeyInfo, so it can renew the
/// self-signed certificate without asking the user to pair again.
String? subjectKeyPin(Uint8List certificate) {
  try {
    final outer = _Der.read(certificate, 0);
    final tbs = _Der.read(certificate, outer.start);
    var at = tbs.start;
    if (certificate[at] == 0xa0) at = _Der.read(certificate, at).end;
    for (var field = 0; field < 5; field++) {
      at = _Der.read(certificate, at).end;
    }
    final key = _Der.read(certificate, at);
    if (certificate[at] != 0x30 || key.end > tbs.end) return null;
    return sha256
        .convert(Uint8List.sublistView(certificate, at, key.end))
        .toString();
  } on RangeError {
    return null;
  } on FormatException {
    return null;
  }
}

class _Der {
  const _Der(this.start, this.end);
  final int start;
  final int end;

  factory _Der.read(Uint8List bytes, int offset) {
    var at = offset + 1;
    var length = bytes[at++];
    if (length >= 128) {
      final count = length & 127;
      if (count == 0 || count > 4)
        throw const FormatException('Invalid DER length.');
      length = 0;
      for (var i = 0; i < count; i++) {
        length = (length << 8) | bytes[at++];
      }
    }
    if (at + length > bytes.length)
      throw const FormatException('Truncated DER.');
    return _Der(at, at + length);
  }
}
