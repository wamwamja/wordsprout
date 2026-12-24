import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'time.dart';

/// 一台主机的最近一次存在广播。
class HostPresence {
  const HostPresence({
    required this.hostId,
    required this.address,
    required this.port,
    required this.name,
    required this.lastSeenAtMs,
  });

  final String hostId;
  final String address;
  final int port;
  final String name;
  final int lastSeenAtMs;

  HostPresence copyWith({
    String? address,
    int? port,
    String? name,
    int? lastSeenAtMs,
  }) {
    return HostPresence(
      hostId: hostId,
      address: address ?? this.address,
      port: port ?? this.port,
      name: name ?? this.name,
      lastSeenAtMs: lastSeenAtMs ?? this.lastSeenAtMs,
    );
  }
}

const MethodChannel _platformChannel = MethodChannel(
  'com.wordsprout.tv/platform',
);

/// 请求 Android 的 MulticastLock，提高锁屏/省电时收到 UDP 广播的概率。
/// 非 Android/测试环境没有该通道，静默忽略。
Future<void> requestMulticastLock() async {
  try {
    await _platformChannel.invokeMethod<void>('acquireMulticastLock');
  } on MissingPluginException {
    // 桌面/测试环境没有 Kotlin 实现。
  } on PlatformException {
    // 没有 Wi-Fi 或系统拒绝时，仍可使用已保存的地址。
  } on Object {
    // 平台通道偶发失败不影响已保存地址。
  }
}

Future<void> releaseMulticastLock() async {
  try {
    await _platformChannel.invokeMethod<void>('releaseMulticastLock');
  } on MissingPluginException {
    // 忽略。
  } on PlatformException {
    // 忽略。
  } on Object {
    // 忽略。
  }
}

/// 监听 UDP 47830 上的 `wordsprout-host` 存在包。
///
/// 广播只用于发现和更新地址/在线状态，不携带 token；认证仍靠配对 token。
/// 只记录 [setKnownHosts] 声明过的主机，未知设备直接忽略。8 秒没收到下一包
/// 即视为离线；时间由 [NowMs] 注入，便于测试。
class HostDirectory extends ChangeNotifier {
  HostDirectory({
    this.port = 47830,
    NowMs? nowMs,
    this.timeout = const Duration(seconds: 8),
    this.refreshInterval = const Duration(seconds: 1),
  }) : _nowMs = nowMs ?? systemNowMs;

  final int port;
  final Duration timeout;
  final Duration refreshInterval;
  final NowMs _nowMs;

  RawDatagramSocket? _socket;
  Timer? _ticker;
  String? _error;
  bool _started = false;
  bool _disposed = false;

  final Set<String> _knownHosts = <String>{};
  final Map<String, HostPresence> _presence = <String, HostPresence>{};
  final Map<String, bool> _online = <String, bool>{};
  final StreamController<HostPresence> _updates =
      StreamController<HostPresence>.broadcast();

  bool get isRunning => _socket != null;

  String? get error => _error;

  Iterable<String> get knownHostIds => _knownHosts;

  /// 已收到过广播的主机（即使当前已离线）。
  Iterable<HostPresence> get presences => _presence.values;

  /// 每次在线状态或地址/名字变化时推送一条。
  Stream<HostPresence> get updates => _updates.stream;

  Future<void> start() async {
    if (_disposed || _started) return;
    _started = true;
    try {
      final socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        port,
        reuseAddress: true,
      );
      if (_disposed) {
        socket.close();
        return;
      }
      socket.broadcastEnabled = true;
      _socket = socket;
      _error = null;
      socket.listen(
        (event) {
          if (event != RawSocketEvent.read) return;
          while (true) {
            final datagram = socket.receive();
            if (datagram == null) break;
            handlePacket(datagram.data, sender: datagram.address.address);
          }
        },
        onError: (Object failure) {
          _error = '监听主机广播失败：$failure';
        },
        cancelOnError: false,
      );
      _ticker = Timer.periodic(refreshInterval, (_) => refresh());
    } on SocketException catch (failure) {
      _started = false;
      _socket?.close();
      _socket = null;
      _error = '无法监听 UDP $port：${failure.message}';
    } on Object catch (failure) {
      _started = false;
      _socket?.close();
      _socket = null;
      _error = '无法监听主机广播：$failure';
    }
  }

  Future<void> stop() async {
    _ticker?.cancel();
    _ticker = null;
    final socket = _socket;
    _socket = null;
    _started = false;
    socket?.close();
  }

  /// 声明电视记住的主机；移除的主机会同时丢掉在线记录。
  void setKnownHosts(Iterable<String> hostIds) {
    final next = hostIds.where((id) => id.isNotEmpty).toSet();
    final removed = _knownHosts.difference(next);
    _knownHosts
      ..clear()
      ..addAll(next);
    var changed = false;
    for (final id in removed) {
      changed = _presence.remove(id) != null || changed;
      changed = _online.remove(id) != null || changed;
    }
    if (changed) _notify();
  }

  HostPresence? presenceFor(String hostId) => _presence[hostId];

  bool hasPresence(String hostId) => _presence.containsKey(hostId);

  bool isOnline(String hostId) {
    final presence = _presence[hostId];
    if (presence == null) return false;
    return _isOnlineAt(presence, _nowMs());
  }

  bool _isOnlineAt(HostPresence presence, int nowMs) {
    return nowMs - presence.lastSeenAtMs < timeout.inMilliseconds;
  }

  /// 解析一条 UDP payload。测试可直接调用；返回是否接受并更新了记录。
  bool handlePacket(List<int> bytes, {String sender = ''}) {
    if (_disposed) return false;
    final address = sender.trim();
    if (address.isEmpty) return false;

    Map<String, dynamic>? json;
    try {
      final decoded = jsonDecode(utf8.decode(bytes, allowMalformed: true));
      if (decoded is Map) {
        json = decoded.cast<String, dynamic>();
      }
    } on Object {
      return false;
    }
    if (json == null) return false;
    if (json['service'] != 'wordsprout-host') return false;

    final proto = json['proto'];
    if (proto is! num || proto.toInt() != 1) return false;

    final rawId = json['desktop_device_id'];
    if (rawId is! String || rawId.trim().isEmpty) return false;
    final hostId = rawId.trim();
    if (!_knownHosts.contains(hostId)) return false;

    final rawPort = json['port'];
    if (rawPort is! num) return false;
    final port = rawPort.toInt();
    if (port < 1 || port > 65535) return false;

    final rawName = json['name'];
    if (rawName != null && rawName is! String) return false;
    final name = rawName is String ? rawName.trim() : '';
    final rawTs = json['ts'];
    if (rawTs != null && rawTs is! num) return false;

    final now = _nowMs();
    final previous = _presence[hostId];
    final wasOnline = previous != null && _isOnlineAt(previous, now);
    final presence = HostPresence(
      hostId: hostId,
      address: address,
      port: port,
      name: name.isEmpty ? (previous?.name ?? '') : name,
      lastSeenAtMs: now,
    );
    _presence[hostId] = presence;
    _online[hostId] = true;

    final changed =
        previous == null ||
        !wasOnline ||
        previous.address != presence.address ||
        previous.port != presence.port ||
        previous.name != presence.name;
    if (changed) {
      _updates.add(presence);
      _notify();
    }
    return true;
  }

  /// 由内部定时器调用；也可在测试里手动推进。只在线状态变化时通知。
  void refresh() {
    if (_disposed) return;
    final now = _nowMs();
    var changed = false;
    for (final presence in _presence.values) {
      final online = _isOnlineAt(presence, now);
      if (_online[presence.hostId] != online) {
        _online[presence.hostId] = online;
        changed = true;
      }
    }
    if (changed) _notify();
  }

  void _notify() {
    if (_disposed) return;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(stop());
    unawaited(_updates.close());
    super.dispose();
  }
}
