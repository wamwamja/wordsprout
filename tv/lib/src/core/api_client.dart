import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'errors.dart';
import 'models.dart';

class MediaDownload {
  const MediaDownload({required this.bytes, required this.contentLength});

  final List<int> bytes;
  final int? contentLength;
}

/// 桌面 API。UI 测试注入假实现；生产环境使用 [HttpDesktopApi]。
abstract class DesktopApi {
  Future<SessionSnapshot> fetchSession();
  Future<Map<String, dynamic>> fetchStudyStats();

  Future<LeaseBundle> acquireLease({bool force = false});

  /// Draws a random picture-practice round; no lease is created (12.6).
  Future<PracticeBundle> fetchPractice({int count = 5});

  Future<void> releaseLease(String leaseId);

  Future<ReviewUploadResult> submitReviews(
    String leaseId,
    List<ReviewEvent> events,
  );

  Future<MediaDownload> downloadMedia(MediaRef media);

  Future<void> ping();

  void close();
}

/// 局域网 HTTP/1.1 + JSON 客户端。只依赖 dart:io。
class HttpDesktopApi implements DesktopApi {
  HttpDesktopApi({
    required this.config,
    HttpClient? client,
    this.timeout = const Duration(seconds: 12),
  }) : _client = client ?? HttpClient(),
       _ownsClient = client == null {
    _client.connectionTimeout = const Duration(seconds: 6);
  }

  final TvConfig config;
  final Duration timeout;
  final HttpClient _client;
  final bool _ownsClient;

  static const int _maxJsonBytes = 2 * 1024 * 1024;
  static const int _maxMediaBytes = 64 * 1024 * 1024;

  Uri _uri(String path) {
    final normalized = path.startsWith('/') ? path : '/$path';
    return Uri.parse('${config.baseUrl}$normalized');
  }

  @override
  Future<Map<String, dynamic>> fetchStudyStats() => _json('GET', '/v1/study-stats');

  @override
  Future<SessionSnapshot> fetchSession() async {
    final json = await _json('GET', '/v1/session');
    return SessionSnapshot.fromJson(json);
  }

  @override
  Future<LeaseBundle> acquireLease({bool force = false}) async {
    final json = await _json(
      'POST',
      '/v1/lease',
      body: <String, dynamic>{'force': force},
    );
    return LeaseBundle.fromJson(json);
  }

  @override
  Future<PracticeBundle> fetchPractice({int count = 5}) async {
    final json = await _json(
      'POST',
      '/v1/practice',
      body: <String, dynamic>{'count': count},
    );
    return PracticeBundle.fromJson(json);
  }

  @override
  Future<void> releaseLease(String leaseId) async {
    await _json(
      'POST',
      '/v1/lease/release',
      body: <String, dynamic>{'lease_id': leaseId},
    );
  }

  @override
  Future<ReviewUploadResult> submitReviews(
    String leaseId,
    List<ReviewEvent> events,
  ) async {
    final json = await _json(
      'POST',
      '/v1/reviews',
      body: <String, dynamic>{
        'lease_id': leaseId,
        'events': events.map((event) => event.toJson()).toList(growable: false),
      },
    );
    return ReviewUploadResult.fromJson(json);
  }

  @override
  Future<MediaDownload> downloadMedia(MediaRef media) async {
    try {
      final request = await _client.openUrl('GET', _uri(media.url)).timeout(
        timeout,
      );
      _authorize(request);
      final response = await request.close().timeout(timeout);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        final body = await _readAll(
          response,
          maxBytes: _maxJsonBytes,
        ).timeout(timeout);
        final json = _decodeJson(body);
        throw apiExceptionFromResponse(response.statusCode, json);
      }

      final declared = response.contentLength;
      final contentLength = declared >= 0 ? declared : null;
      final bytes = await _readAll(
        response,
        maxBytes: _maxMediaBytes,
      ).timeout(timeout);

      if (contentLength != null && contentLength != bytes.length) {
        throw ApiException(
          code: 'media_incomplete',
          message: '图片或录音下载不完整，请检查网络后重试。',
        );
      }
      if (media.bytes > 0 && media.bytes != bytes.length) {
        throw ApiException(
          code: 'media_size_mismatch',
          message: '图片或录音和主机记录的大小不一致，已跳过。',
        );
      }
      return MediaDownload(bytes: bytes, contentLength: contentLength);
    } on ApiException {
      rethrow;
    } on SocketException {
      throw ApiException(
        code: 'network',
        message: '下载图片或录音时断网了，请检查网络。',
      );
    } on TimeoutException {
      throw ApiException(
        code: 'timeout',
        message: '下载图片或录音超时，请检查网络。',
      );
    } on HttpException {
      throw ApiException(
        code: 'network',
        message: '下载图片或录音时连接中断了。',
      );
    }
  }

  @override
  Future<void> ping() async {
    final reply = await _json('GET', '/v1/ping');
    if (reply['ok'] != true) {
      throw ApiException(code: 'invalid_response', message: '主机没有确认连接。');
    }
  }

  Future<Map<String, dynamic>> _json(
    String method,
    String path, {
    Map<String, dynamic>? body,
  }) async {
    try {
      final request = await _client.openUrl(method, _uri(path)).timeout(timeout);
      _authorize(request);
      request.headers.set(
        HttpHeaders.acceptHeader,
        'application/json',
      );
      if (body != null) {
        final bytes = utf8.encode(jsonEncode(body));
        request.headers.contentType = ContentType(
          'application',
          'json',
          charset: 'utf-8',
        );
        // The desktop HTTP server reads request bodies using Content-Length.
        request.contentLength = bytes.length;
        request.add(bytes);
      }

      final response = await request.close().timeout(timeout);
      final bytes = await _readAll(
        response,
        maxBytes: _maxJsonBytes,
      ).timeout(timeout);
      final json = _decodeJson(bytes);

      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw apiExceptionFromResponse(response.statusCode, json);
      }
      if (json == null) {
        throw ApiException(
          code: 'invalid_response',
          message: '主机返回的数据看不懂，请确认电视和主机版本一致。',
        );
      }
      if (json['ok'] == false) {
        throw apiExceptionFromResponse(response.statusCode, json);
      }
      return json;
    } on ApiException {
      rethrow;
    } on SocketException {
      throw ApiException(
        code: 'network',
        message: '无法连接主机，请确认电视和主机在同一个 Wi-Fi。',
      );
    } on TimeoutException {
      throw ApiException(
        code: 'timeout',
        message: '连接主机超时，请检查网络后重试。',
      );
    } on HttpException {
      throw ApiException(
        code: 'network',
        message: '和主机的连接中断了，请重试。',
      );
    } on FormatException {
      throw ApiException(
        code: 'invalid_response',
        message: '主机返回的数据看不懂，请确认电视和主机版本一致。',
      );
    }
  }

  void _authorize(HttpClientRequest request) {
    request.headers.set(
      HttpHeaders.authorizationHeader,
      'Bearer ${config.deviceToken}',
    );
  }

  static Map<String, dynamic>? _decodeJson(List<int> bytes) {
    if (bytes.isEmpty) return null;
    try {
      final decoded = jsonDecode(utf8.decode(bytes, allowMalformed: true));
      if (decoded is Map<String, dynamic>) return decoded;
      if (decoded is Map) return decoded.cast<String, dynamic>();
      return null;
    } on FormatException {
      return null;
    }
  }

  static Future<List<int>> _readAll(
    HttpClientResponse response, {
    required int maxBytes,
  }) async {
    final buffer = <int>[];
    await for (final chunk in response) {
      buffer.addAll(chunk);
      if (buffer.length > maxBytes) {
        throw ApiException(
          code: 'response_too_large',
          message: '主机返回的内容太大，请稍后重试。',
        );
      }
    }
    return buffer;
  }

  @override
  void close() {
    if (_ownsClient) {
      _client.close(force: true);
    }
  }
}

/// 测试和纯 Dart 层使用的小工具：从错误 JSON 里读出 code。
String? errorCodeOf(Map<String, dynamic>? json) {
  final code = json?['error'];
  return code is String ? code : null;
}

/// 仅用于配对后快速确认桌面可达。
Future<bool> canReachDesktop(DesktopApi api) async {
  try {
    await api.ping();
    return true;
  } on ApiException {
    return false;
  }
}
