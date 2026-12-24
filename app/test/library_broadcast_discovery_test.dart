import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:wordsprout/services/library_broadcast_discovery.dart';

const _server = '018f164e-6989-7e28-8c4a-a04b91854741';
const _transaction = 1234;

Uint8List _reply({String address = '192.168.1.20', String port = '47839'}) {
  final txt = [
    for (final item in [
      'proto=1',
      'ipv4=$address',
      'port=$port',
      'server_id=$_server',
    ]) ...[item.length, ...item.codeUnits],
  ];
  return Uint8List.fromList([
    _transaction >> 8,
    _transaction & 0xff,
    0x84,
    0,
    0,
    1,
    0,
    1,
    0,
    0,
    0,
    0,
    for (final label in ['_wordsprout-sync', '_tcp', 'local']) ...[
      label.length,
      ...label.codeUnits,
    ],
    0,
    0,
    12,
    0,
    1,
    0xc0,
    12,
    0,
    16,
    0,
    1,
    0,
    0,
    0,
    120,
    0,
    txt.length,
    ...txt,
  ]);
}

void main() {
  final source = InternetAddress('192.168.1.20');

  test('reads the advertised service and pins its address to the sender', () {
    expect(parseLibraryDiscoveryReply(_reply(), source, _transaction), {
      'name': 'wordsprout-018f164e',
      'address': '192.168.1.20:47839',
      'server_id': _server,
    });
    expect(
      parseLibraryDiscoveryReply(
        _reply(address: '192.168.1.10'),
        source,
        _transaction,
      ),
      isNull,
    );
  });

  test('ignores mismatched, invalid and truncated discovery replies', () {
    final reply = _reply();
    expect(parseLibraryDiscoveryReply(reply, source, 1), isNull);
    expect(
      parseLibraryDiscoveryReply(_reply(port: '65536'), source, _transaction),
      isNull,
    );
    for (var end = 0; end < reply.length; end++) {
      expect(
        parseLibraryDiscoveryReply(
          Uint8List.sublistView(reply, 0, end),
          source,
          _transaction,
        ),
        isNull,
        reason: 'Reply truncated to $end bytes',
      );
    }
  });
}
