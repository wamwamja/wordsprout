import 'dart:math';

import 'host_store.dart';
import 'models.dart';
import 'pairing_code.dart';
import 'time.dart';
import 'uuid.dart';

class PairingResult {
  const PairingResult({
    required this.statusCode,
    required this.body,
    this.config,
  });

  final int statusCode;
  final Map<String, dynamic> body;
  final TvConfig? config;

  bool get paired => statusCode == 200 && config != null;
}

/// 配对协议本身（不碰网络），便于单测。
class PairingEngine {
  PairingEngine({
    required this.hostStore,
    required this.deviceName,
    NowMs? nowMs,
    Random? random,
  }) : _nowMs = nowMs ?? systemNowMs,
       _random = random ?? Random.secure() {
    challenge = _newChallenge();
  }

  final HostStore hostStore;
  final String deviceName;
  final NowMs _nowMs;
  final Random _random;

  late PairingChallenge challenge;
  bool _paired = false;

  bool get paired => _paired;
  int get failedAttempts => challenge.failedAttempts;
  bool get invalidated => challenge.invalidated;

  PairingChallenge _newChallenge() {
    return PairingChallenge.generate(
      nowMs: _nowMs(),
      random: _random,
      pairingId: Uuid7.generate(random: _random),
    );
  }

  PairingChallenge regenerate() {
    challenge = _newChallenge();
    return challenge;
  }

  Future<PairingResult> handle(Map<String, dynamic> body) async {
    if (_paired) {
      return const PairingResult(
        statusCode: 404,
        body: <String, dynamic>{'ok': false, 'error': 'not_pairing'},
      );
    }

    final suppliedCode = body['code'];
    final suppliedPairingId = body['pairing_id'];
    if (suppliedCode is! String || suppliedPairingId is! String) {
      return _badRequest();
    }

    final check = challenge.check(
      suppliedPairingId: suppliedPairingId,
      suppliedCode: suppliedCode,
      nowMs: _nowMs(),
    );
    switch (check.status) {
      case PairCheckStatus.notPairing:
        return const PairingResult(
          statusCode: 404,
          body: <String, dynamic>{'ok': false, 'error': 'not_pairing'},
        );
      case PairCheckStatus.expired:
        return const PairingResult(
          statusCode: 410,
          body: <String, dynamic>{
            'ok': false,
            'error': 'expired',
            'message': '配对码已过期，请在电视上重新开始',
          },
        );
      case PairCheckStatus.tooManyAttempts:
        return const PairingResult(
          statusCode: 410,
          body: <String, dynamic>{
            'ok': false,
            'error': 'too_many_attempts',
            'message': '配对码错误次数过多，请在电视上重新生成',
          },
        );
      case PairCheckStatus.badCode:
        return const PairingResult(
          statusCode: 403,
          body: <String, dynamic>{
            'ok': false,
            'error': 'bad_code',
            'message': '配对码不正确',
          },
        );
      case PairCheckStatus.ok:
        break;
    }

    // 码正确后才校验设备信息，避免错误码请求探测配置。
    final deviceId = _nonEmptyString(body['device_id']);
    final deviceToken = _nonEmptyString(body['device_token']);
    final desktopHost = _nonEmptyString(body['desktop_host']);
    final desktopPort = body['desktop_port'];
    if (deviceId == null ||
        deviceToken == null ||
        !_isToken(deviceToken) ||
        desktopHost == null ||
        desktopPort is! num ||
        desktopPort.toInt() < 1 ||
        desktopPort.toInt() > 65535) {
      return _badRequest();
    }

    final deviceName = _nonEmptyString(body['device_name']) ?? this.deviceName;
    final desktopName = _nonEmptyString(body['desktop_name']) ?? desktopHost;
    final desktopDeviceId = _nonEmptyString(body['desktop_device_id']) ?? '';

    final config = TvConfig(
      deviceId: deviceId,
      deviceName: deviceName,
      desktopDeviceId: desktopDeviceId,
      desktopName: desktopName,
      desktopHost: desktopHost,
      desktopPort: desktopPort.toInt(),
      deviceToken: deviceToken,
      pairedAtMs: _nowMs(),
    );

    try {
      await hostStore.savePaired(config);
    } on Object {
      return const PairingResult(
        statusCode: 500,
        body: <String, dynamic>{
          'ok': false,
          'error': 'storage_error',
          'message': '电视无法保存配对信息，请检查存储空间后重试',
        },
      );
    }

    _paired = true;
    return PairingResult(
      statusCode: 200,
      body: <String, dynamic>{
        'ok': true,
        'device_id': config.deviceId,
        'device_name': config.deviceName,
        'desktop_name': config.desktopName,
        'desktop_host': config.desktopHost,
        'desktop_port': config.desktopPort,
      },
      config: config,
    );
  }

  static PairingResult _badRequest() {
    return const PairingResult(
      statusCode: 400,
      body: <String, dynamic>{'ok': false, 'error': 'bad_request'},
    );
  }

  static bool _isToken(String value) =>
      RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(value);

  static String? _nonEmptyString(Object? value) {
    if (value is String && value.trim().isNotEmpty) return value.trim();
    return null;
  }
}
