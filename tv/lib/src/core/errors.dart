import 'dart:async';
import 'dart:io';

/// 所有网络/协议错误都收敛成这个类型，UI 直接展示 [message]。
class ApiException implements Exception {
  ApiException({
    required this.code,
    required this.message,
    this.statusCode,
    this.serverError,
    this.leaseId,
  });

  final String code;
  final String message;
  final int? statusCode;

  /// 桌面返回的原始错误码，例如 `lease_active`。
  final String? serverError;

  /// `lease_active` 时桌面附带的当前租约。
  final String? leaseId;

  bool get unauthorized => code == 'unauthorized';
  bool get leaseActive => code == 'lease_active';
  bool get notConfigured => code == 'not_configured';
  bool get busy => code == 'busy';
  bool get isNetwork => code == 'network' || code == 'timeout';
  bool get isMedia => code.startsWith('media_');

  @override
  String toString() => 'ApiException($code, $statusCode): $message';
}

class StorageException implements Exception {
  StorageException(this.message);

  final String message;

  @override
  String toString() => 'StorageException: $message';
}

class MediaException implements Exception {
  MediaException(this.message);

  final String message;

  @override
  String toString() => 'MediaException: $message';
}

/// 把 HTTP 状态码和桌面错误 JSON 映射成可读中文。
ApiException apiExceptionFromResponse(
  int statusCode,
  Map<String, dynamic>? body,
) {
  final serverError = body?['error'];
  final serverCode = serverError is String ? serverError : null;
  final bodyMessage = body?['message'];
  final message = bodyMessage is String && bodyMessage.isNotEmpty
      ? bodyMessage
      : null;
  final lease = body?['lease'];
  final leaseId = lease is Map ? lease['id'] as String? : null;

  switch (serverCode) {
    case 'unauthorized':
      return ApiException(
        code: 'unauthorized',
        statusCode: statusCode,
        serverError: serverCode,
        message: '电视已被主机移除，请重新配对。',
      );
    case 'lease_active':
      return ApiException(
        code: 'lease_active',
        statusCode: statusCode,
        serverError: serverCode,
        leaseId: leaseId,
        message: message ?? '主机上正在复习这一组，请等这一批结束再来。',
      );
    case 'not_configured':
      return ApiException(
        code: 'not_configured',
        statusCode: statusCode,
        serverError: serverCode,
        message: message ?? '主机还没有选择共享的档案和分组，请回主机设置。',
      );
    case 'busy':
      return ApiException(
        code: 'busy',
        statusCode: statusCode,
        serverError: serverCode,
        message: message ?? '主机正忙，请稍后重试。',
      );
    case 'bad_code':
      return ApiException(
        code: 'bad_code',
        statusCode: statusCode,
        serverError: serverCode,
        message: message ?? '配对码不正确。',
      );
    case 'expired':
      return ApiException(
        code: 'expired',
        statusCode: statusCode,
        serverError: serverCode,
        message: message ?? '配对码已过期，请在电视上重新开始。',
      );
    case 'not_pairing':
      return ApiException(
        code: 'not_pairing',
        statusCode: statusCode,
        serverError: serverCode,
        message: message ?? '电视已经不在配对状态，请重新开始。',
      );
    case 'media_missing':
      return ApiException(
        code: 'media_missing',
        statusCode: statusCode,
        serverError: serverCode,
        message: '主机上找不到这个图片或录音。',
      );
    case 'rejected':
      return ApiException(
        code: 'rejected',
        statusCode: statusCode,
        serverError: serverCode,
        message: message ?? '这张卡在主机上已经变化，这一批先结束。',
      );
  }

  switch (statusCode) {
    case 401:
      return ApiException(
        code: 'unauthorized',
        statusCode: statusCode,
        serverError: serverCode,
        message: '电视已被主机移除，请重新配对。',
      );
    case 403:
      return ApiException(
        code: 'bad_code',
        statusCode: statusCode,
        serverError: serverCode,
        message: message ?? '配对码不正确。',
      );
    case 404:
      return ApiException(
        code: 'not_found',
        statusCode: statusCode,
        serverError: serverCode,
        message: message ?? '主机上找不到共享内容，请回主机检查。',
      );
    case 409:
      return ApiException(
        code: serverCode ?? 'conflict',
        statusCode: statusCode,
        serverError: serverCode,
        message: message ?? '主机上的共享状态有变化，请稍后重试。',
      );
    case 410:
      return ApiException(
        code: 'expired',
        statusCode: statusCode,
        serverError: serverCode,
        message: message ?? '内容已过期，请刷新后重试。',
      );
    case 413:
      return ApiException(
        code: 'too_large',
        statusCode: statusCode,
        serverError: serverCode,
        message: '这次请求太大，请刷新后重试。',
      );
    case 503:
      return ApiException(
        code: 'busy',
        statusCode: statusCode,
        serverError: serverCode,
        message: message ?? '主机正忙，请稍后重试。',
      );
  }

  return ApiException(
    code: serverCode ?? 'http_$statusCode',
    statusCode: statusCode,
    serverError: serverCode,
    message: message ?? '主机返回了错误（HTTP $statusCode），请稍后重试。',
  );
}

/// 把任意异常转换成给家长看的中文提示。
String describeError(Object error) {
  if (error is ApiException) return error.message;
  if (error is MediaException) return error.message;
  if (error is StorageException) return error.message;
  if (error is SocketException) {
    return '无法连接主机，请确认电视和主机在同一个 Wi-Fi。';
  }
  if (error is TimeoutException) {
    return '连接主机超时，请检查网络后重试。';
  }
  if (error is HttpException) {
    return '和主机的连接中断了，请重试。';
  }
  if (error is FormatException) {
    return '主机返回的数据看不懂，请确认电视和主机版本一致。';
  }
  return '出了点问题，请稍后重试。';
}
