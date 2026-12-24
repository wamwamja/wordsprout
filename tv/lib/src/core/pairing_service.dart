import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'app_storage.dart';
import 'host_store.dart';
import 'errors.dart';
import 'models.dart';
import 'pairing_engine.dart';
import 'time.dart';

enum PairingPhase { starting, waiting, paired, expired, invalidated, error }

class PairingViewState {
  const PairingViewState({
    required this.phase,
    required this.deviceName,
    this.code,
    this.pairingId,
    this.expiresAtMs,
    this.secondsRemaining = 0,
    this.message,
    this.warning,
    this.config,
    this.serverRunning = false,
  });

  static const Object _unset = Object();

  final PairingPhase phase;
  final String deviceName;
  final String? code;
  final String? pairingId;
  final int? expiresAtMs;
  final int secondsRemaining;
  final String? message;
  final String? warning;
  final TvConfig? config;
  final bool serverRunning;

  bool get isActive => phase == PairingPhase.waiting;
  String get formattedCode => code == null ? '' : formatPairingCode(code!);

  PairingViewState copyWith({
    PairingPhase? phase,
    String? code,
    String? pairingId,
    int? expiresAtMs,
    int? secondsRemaining,
    Object? message = _unset,
    Object? warning = _unset,
    Object? config = _unset,
    bool? serverRunning,
  }) {
    return PairingViewState(
      phase: phase ?? this.phase,
      deviceName: deviceName,
      code: code ?? this.code,
      pairingId: pairingId ?? this.pairingId,
      expiresAtMs: expiresAtMs ?? this.expiresAtMs,
      secondsRemaining: secondsRemaining ?? this.secondsRemaining,
      message: identical(message, _unset) ? this.message : message as String?,
      warning: identical(warning, _unset) ? this.warning : warning as String?,
      config: identical(config, _unset) ? this.config : config as TvConfig?,
      serverRunning: serverRunning ?? this.serverRunning,
    );
  }
}

abstract class PairingController implements Listenable {
  PairingViewState get state;

  Future<void> start();

  Future<void> regenerate();

  Future<void> retry();

  void dispose();
}

/// 电视端配对服务：
/// - 绑定 47831 处理 POST /v1/pair；
/// - 每 1.5 秒向 255.255.255.255:47830 广播发现包；
/// - 成功后把主机追加到 hosts.json（并设为 active）后停止广播。
class PairingService extends ChangeNotifier implements PairingController {
  PairingService({
    required AppStorage storage,
    this.deviceName = '客厅电视',
    this.port = 47831,
    this.discoveryPort = 47830,
    NowMs? nowMs,
    Random? random,
  }) : _storage = storage,
       _nowMs = nowMs ?? systemNowMs,
       _random = random ?? Random.secure();

  final AppStorage _storage;
  final String deviceName;
  final int port;
  final int discoveryPort;
  final NowMs _nowMs;
  final Random _random;

  PairingViewState _state = const PairingViewState(
    phase: PairingPhase.starting,
    deviceName: '客厅电视',
  );

  @override
  PairingViewState get state => _state;

  PairingEngine? _engine;
  HttpServer? _server;
  RawDatagramSocket? _udp;
  Timer? _ticker;
  Timer? _broadcastTimer;
  bool _disposed = false;
  bool _running = false;
  bool _pairedLocally = false;

  bool get isRunning => _running;

  @override
  Future<void> start() async {
    if (_disposed || _running || _pairedLocally) return;
    _running = true;
    _engine = PairingEngine(
      hostStore: HostStore(_storage),
      deviceName: deviceName,
      nowMs: _nowMs,
      random: _random,
    );
    await _openServer();
    if (_server == null) {
      _running = false;
      return;
    }
    _setState(_waitingState());
    _startTicker();
    _startBroadcast();
  }

  @override
  Future<void> regenerate() async {
    if (_disposed) return;
    await _teardownNetwork();
    _running = false;
    _pairedLocally = false;
    _setState(
      PairingViewState(phase: PairingPhase.starting, deviceName: deviceName),
    );
    await start();
  }

  @override
  Future<void> retry() => regenerate();

  PairingViewState _waitingState({String? message}) {
    final challenge = _engine!.challenge;
    return PairingViewState(
      phase: PairingPhase.waiting,
      deviceName: deviceName,
      code: challenge.code,
      pairingId: challenge.pairingId,
      expiresAtMs: challenge.expiresAtMs,
      secondsRemaining: challenge.secondsRemaining(_nowMs()),
      message: message,
      serverRunning: _server != null,
    );
  }

  Future<void> _openServer() async {
    try {
      final server = await HttpServer.bind(InternetAddress.anyIPv4, port);
      _server = server;
      server.listen(
        (request) => unawaited(_handleRequest(request)),
        onError: (Object error) {
          // 单个连接错误不关闭配对页。
          if (error is SocketException) {
            _setState(
              _state.copyWith(
                warning: '网络连接有波动，配对页仍可继续。',
                serverRunning: _server != null,
              ),
            );
          }
        },
        cancelOnError: false,
      );
    } on SocketException {
      _server = null;
      _setState(
        _state.copyWith(
          phase: PairingPhase.error,
          serverRunning: false,
          message: '配对端口 $port 被占用，暂时不能配对。请关闭其他投屏或配对应用，然后点“重试”。',
        ),
      );
    } on Object catch (error) {
      _server = null;
      _setState(
        _state.copyWith(
          phase: PairingPhase.error,
          serverRunning: false,
          message: '电视无法启动配对服务：${describeError(error)}',
        ),
      );
    }
  }

  void _startTicker() {
    _ticker?.cancel();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_disposed) return;
      final challenge = _engine?.challenge;
      if (challenge == null) return;
      if (_state.phase == PairingPhase.waiting) {
        if (challenge.isLocked) {
          _setState(
            _state.copyWith(
              phase: PairingPhase.invalidated,
              secondsRemaining: 0,
              message: '配对码错误次数过多，已经失效。请重新生成。',
            ),
          );
          _stopBroadcast();
          return;
        }
        final now = _nowMs();
        final remaining = challenge.secondsRemaining(now);
        if (remaining <= 0) {
          _setState(
            _state.copyWith(
              phase: PairingPhase.expired,
              secondsRemaining: 0,
              message: '配对码已过期，请点“重新生成配对码”。',
            ),
          );
          _stopBroadcast();
        } else {
          _setState(_state.copyWith(secondsRemaining: remaining));
        }
      }
    });
  }

  void _startBroadcast() {
    _broadcastTimer?.cancel();
    _sendBroadcast();
    _broadcastTimer = Timer.periodic(const Duration(milliseconds: 1500), (_) {
      _sendBroadcast();
    });
  }

  Future<void> _ensureUdp() async {
    if (_udp != null) return;
    final socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    socket.broadcastEnabled = true;
    _udp = socket;
  }

  void _sendBroadcast() {
    if (_disposed || !_state.isActive) return;
    final engine = _engine;
    if (engine == null) return;

    unawaited(() async {
      try {
        await _ensureUdp();
        final payload = utf8.encode(
          jsonEncode(<String, dynamic>{
            'service': 'wordsprout-tv',
            'proto': 1,
            'pairing_id': engine.challenge.pairingId,
            'name': deviceName,
            'port': port,
            'expires_at': engine.challenge.expiresAtMs,
          }),
        );
        _udp?.send(payload, InternetAddress('255.255.255.255'), discoveryPort);
        if (_state.warning != null) {
          _setState(_state.copyWith(warning: null));
        }
      } on Object {
        _setState(
          _state.copyWith(warning: '没有检测到可用网络。请确认电视已连接 Wi-Fi，配对页会继续重试。'),
        );
      }
    }());
  }

  Future<void> _handleRequest(HttpRequest request) async {
    final response = request.response;
    response.headers.contentType = ContentType(
      'application',
      'json',
      charset: 'utf-8',
    );

    Future<void> sendJson(int statusCode, Map<String, dynamic> body) {
      final bytes = utf8.encode(jsonEncode(body));
      response.statusCode = statusCode;
      // 已发布的 Mac 客户端直接解析响应正文，需要固定长度的 JSON。
      response.contentLength = bytes.length;
      response.add(bytes);
      return response.close();
    }

    try {
      if (request.method != 'POST' || request.uri.path != '/v1/pair') {
        await sendJson(404, {
          'ok': false,
          'error': 'not_found',
          'message': '没有这个接口',
        });
        return;
      }

      // 协议限制请求体 1 MB。
      const maxBytes = 1024 * 1024;
      final chunks = <int>[];
      var tooLarge = false;
      await for (final chunk in request) {
        if (tooLarge) continue;
        chunks.addAll(chunk);
        if (chunks.length > maxBytes) {
          tooLarge = true;
          chunks.clear();
        }
      }
      if (tooLarge) {
        await sendJson(413, {
          'ok': false,
          'error': 'too_large',
          'message': '请求体超过 1 MB',
        });
        return;
      }

      Map<String, dynamic>? body;
      try {
        final decoded = jsonDecode(utf8.decode(chunks));
        if (decoded is Map) body = decoded.cast<String, dynamic>();
      } on FormatException {
        body = null;
      }

      if (body == null) {
        await sendJson(400, {'ok': false, 'error': 'bad_request'});
        return;
      }

      // 用配对请求的来源地址作为电脑地址，比桌面自报的网卡地址更可靠
      // （电脑可能有 VPN、虚拟网卡或多个 Wi-Fi 接口）。
      final remote = request.connectionInfo?.remoteAddress.address;
      if (remote != null && remote.isNotEmpty && !remote.startsWith('127.')) {
        body['desktop_host'] = remote;
      }

      final engine = _engine;
      if (engine == null) {
        await sendJson(500, {
          'ok': false,
          'error': 'internal_error',
          'message': '配对服务尚未准备好',
        });
        return;
      }

      final result = await engine.handle(body);
      await sendJson(result.statusCode, result.body);

      if (result.paired && result.config != null) {
        await _onPaired(result.config!);
        return;
      }

      final challenge = engine.challenge;
      if (challenge.invalidated) {
        _setState(
          _state.copyWith(
            phase: PairingPhase.invalidated,
            secondsRemaining: 0,
            message: '配对码错误次数过多，已经失效。请重新生成。',
          ),
        );
        _stopBroadcast();
      } else if (result.body['error'] == 'bad_code') {
        final left = 5 - challenge.failedAttempts;
        _setState(
          _state.copyWith(
            message: left > 0 ? '配对码不正确，还可以再试 $left 次。' : '配对码已失效。',
            secondsRemaining: challenge.secondsRemaining(_nowMs()),
          ),
        );
      } else if (result.body['error'] == 'expired') {
        _setState(
          _state.copyWith(
            phase: PairingPhase.expired,
            secondsRemaining: 0,
            message: '配对码已过期，请点“重新生成配对码”。',
          ),
        );
        _stopBroadcast();
      }
    } on Object catch (error) {
      try {
        await sendJson(500, {
          'ok': false,
          'error': 'internal_error',
          'message': '电视处理配对请求失败：${describeError(error)}',
        });
      } on Object {
        // 连接可能已经断开，忽略。
      }
    }
  }

  Future<void> _onPaired(TvConfig config) async {
    if (_disposed) return;
    _pairedLocally = true;
    _setState(
      PairingViewState(
        phase: PairingPhase.paired,
        deviceName: deviceName,
        code: _engine?.challenge.code,
        pairingId: _engine?.challenge.pairingId,
        expiresAtMs: _engine?.challenge.expiresAtMs,
        message: '配对成功',
        config: config,
        serverRunning: true,
      ),
    );
    _stopBroadcast();
    _ticker?.cancel();
    _ticker = null;
    // 留一点时间把 200 响应发送完，再关闭监听。
    unawaited(
      Future<void>.delayed(const Duration(milliseconds: 250), () async {
        final server = _server;
        _server = null;
        if (server != null) await server.close(force: true);
      }),
    );
  }

  void _stopBroadcast() {
    _broadcastTimer?.cancel();
    _broadcastTimer = null;
    _udp?.close();
    _udp = null;
  }

  Future<void> _teardownNetwork() async {
    _ticker?.cancel();
    _ticker = null;
    _stopBroadcast();
    final server = _server;
    _server = null;
    if (server != null) {
      await server.close(force: true);
    }
  }

  void _setState(PairingViewState next) {
    if (_disposed) return;
    _state = next;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _ticker?.cancel();
    _broadcastTimer?.cancel();
    unawaited(_server?.close(force: true));
    _server = null;
    _udp?.close();
    _udp = null;
    super.dispose();
  }
}
