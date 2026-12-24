import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:wordsprout_tv/src/core/host_directory.dart';

Map<String, dynamic> presence({
  String service = 'wordsprout-host',
  Object? proto = 1,
  String id = 'host-a',
  String name = '爸爸的手机',
  int port = 47820,
  int ts = 1000,
}) => <String, dynamic>{
  'service': service,
  'proto': proto,
  'desktop_device_id': id,
  'name': name,
  'port': port,
  'ts': ts,
};

void main() {
  test('parses wordsprout-host packets for known hosts', () {
    var now = 1000;
    final directory = HostDirectory(nowMs: () => now);
    addTearDown(directory.dispose);
    directory.setKnownHosts(<String>['host-a']);

    expect(
      directory.handlePacket(
        utf8.encode(jsonEncode(presence())),
        sender: '192.168.1.8',
      ),
      isTrue,
    );
    final first = directory.presenceFor('host-a')!;
    expect(first.address, '192.168.1.8');
    expect(first.port, 47820);
    expect(first.name, '爸爸的手机');
    expect(first.lastSeenAtMs, 1000);
    expect(directory.isOnline('host-a'), isTrue);
    expect(directory.hasPresence('host-a'), isTrue);

    now = 6000;
    expect(directory.isOnline('host-a'), isTrue);
    expect(
      directory.handlePacket(
        utf8.encode(jsonEncode(presence(name: '妈妈手机', port: 47821))),
        sender: '192.168.1.9',
      ),
      isTrue,
    );
    final updated = directory.presenceFor('host-a')!;
    expect(updated.address, '192.168.1.9');
    expect(updated.port, 47821);
    expect(updated.name, '妈妈手机');
    expect(updated.lastSeenAtMs, 6000);
  });

  test('ignores malformed packets, unknown services and unknown hosts', () {
    final directory = HostDirectory(nowMs: () => 1000);
    addTearDown(directory.dispose);
    directory.setKnownHosts(<String>['host-a']);

    expect(
      directory.handlePacket(<int>[1, 2, 3], sender: '192.168.1.8'),
      isFalse,
    );
    expect(
      directory.handlePacket(
        utf8.encode(jsonEncode(presence(service: 'other-service'))),
        sender: '192.168.1.8',
      ),
      isFalse,
    );
    expect(
      directory.handlePacket(
        utf8.encode(jsonEncode(presence(proto: 2))),
        sender: '192.168.1.8',
      ),
      isFalse,
    );
    expect(
      directory.handlePacket(
        utf8.encode(jsonEncode(presence(port: 0))),
        sender: '192.168.1.8',
      ),
      isFalse,
    );
    expect(
      directory.handlePacket(
        utf8.encode(jsonEncode(presence(id: 'unknown'))),
        sender: '192.168.1.8',
      ),
      isFalse,
    );
    expect(
      directory.handlePacket(
        utf8.encode(jsonEncode(presence(name: 'x'))),
        sender: '',
      ),
      isFalse,
    );
    expect(directory.presenceFor('host-a'), isNull);
  });

  test('known host goes offline after eight seconds and notifies once', () {
    var now = 0;
    final directory = HostDirectory(nowMs: () => now);
    addTearDown(directory.dispose);
    directory.setKnownHosts(<String>['host-a']);
    directory.handlePacket(
      utf8.encode(jsonEncode(presence(id: 'host-a'))),
      sender: '192.168.1.8',
    );

    var notifications = 0;
    directory.addListener(() => notifications++);

    now = 7999;
    directory.refresh();
    expect(directory.isOnline('host-a'), isTrue);
    expect(notifications, 0);

    now = 8000;
    directory.refresh();
    expect(directory.isOnline('host-a'), isFalse);
    expect(notifications, 1);

    directory.refresh();
    expect(notifications, 1);

    // 8 秒内收到下一包会重新上线并通知。
    directory.handlePacket(
      utf8.encode(jsonEncode(presence(id: 'host-a'))),
      sender: '192.168.1.8',
    );
    expect(directory.isOnline('host-a'), isTrue);
    expect(notifications, 2);
  });

  test('removing a known host also drops its presence', () {
    final directory = HostDirectory(nowMs: () => 1000);
    addTearDown(directory.dispose);
    directory.setKnownHosts(<String>['host-a']);
    directory.handlePacket(
      utf8.encode(jsonEncode(presence(id: 'host-a'))),
      sender: '192.168.1.8',
    );
    expect(directory.presenceFor('host-a'), isNotNull);

    directory.setKnownHosts(<String>[]);
    expect(directory.presenceFor('host-a'), isNull);
    expect(directory.isOnline('host-a'), isFalse);
  });
}
