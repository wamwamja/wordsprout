import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

const _port = 47840;
final _question = <int>[
  for (final label in ['_wordsprout-sync', '_tcp', 'local']) ...[
    label.length,
    ...label.codeUnits,
  ],
  0, 0, 12, 0, 1, // Root label, PTR type, IN class.
];
final _uuid = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
  caseSensitive: false,
);

int _addressBits(InternetAddress address) =>
    ByteData.sublistView(address.rawAddress).getUint32(0);

/// Browses the same directed UDP/DNS-SD endpoint as the Android fallback.
Future<List<Map<String, String>>> discoverLibraryBroadcast(
  Iterable<Map<Object?, Object?>> adapters,
) async {
  final sources = <String, int>{};
  for (final adapter in adapters) {
    final address = InternetAddress.tryParse('${adapter['address']}');
    final netmask = InternetAddress.tryParse('${adapter['netmask']}');
    if (address?.type != InternetAddressType.IPv4 ||
        netmask?.type != InternetAddressType.IPv4) {
      continue;
    }
    final mask = _addressBits(netmask!);
    if (mask == 0 || mask >= 0xfffffffe) continue;
    sources[address!.address] = mask;
  }
  final matches = await Future.wait([
    for (final source in sources.entries) _browse(source.key, source.value),
  ]);
  return {
    for (final hosts in matches)
      for (final host in hosts) host['address']: host,
  }.values.toList();
}

Future<List<Map<String, String>>> _browse(String source, int mask) async {
  final local = InternetAddress(source);
  final network = _addressBits(local) & mask;
  final destination = ByteData(4)..setUint32(0, network | (mask ^ 0xffffffff));
  final broadcast = InternetAddress.fromRawAddress(
    destination.buffer.asUint8List(),
  );
  final id = 1 + Random.secure().nextInt(65535);
  final query = Uint8List(12 + _question.length)..setAll(12, _question);
  ByteData.sublistView(query)
    ..setUint16(0, id)
    ..setUint16(4, 1);

  final hosts = <String, Map<String, String>>{};
  RawDatagramSocket? socket;
  try {
    final bound = socket = await RawDatagramSocket.bind(local, 0);
    bound.broadcastEnabled = true;
    bound.writeEventsEnabled = false;
    bound.listen((event) {
      if (event != RawSocketEvent.read) return;
      Datagram? reply;
      while ((reply = bound.receive()) != null) {
        final incoming = reply!;
        if (incoming.port != _port ||
            incoming.address.type != InternetAddressType.IPv4 ||
            (_addressBits(incoming.address) & mask) != network) {
          continue;
        }
        final host = parseLibraryDiscoveryReply(
          incoming.data,
          incoming.address,
          id,
        );
        if (host != null) hosts[host['address']!] = host;
      }
    }, onError: (Object _) {});
    for (var attempt = 0; attempt < 2; attempt++) {
      bound.send(query, broadcast, _port);
      await Future<void>.delayed(const Duration(milliseconds: 550));
      if (hosts.isNotEmpty) break;
    }
  } on SocketException {
    // An unavailable adapter must not hide replies from the other adapters.
  } finally {
    socket?.close();
  }
  return hosts.values.toList();
}

Map<String, String>? parseLibraryDiscoveryReply(
  Uint8List packet,
  InternetAddress source,
  int id,
) {
  if (packet.length < 12 + _question.length || packet.length > 1232) {
    return null;
  }
  final bytes = ByteData.sublistView(packet);
  if (bytes.getUint16(0) != id ||
      (bytes.getUint16(2) & 0xff0f) != 0x8400 ||
      bytes.getUint16(4) != 1) {
    return null;
  }
  final answers = bytes.getUint16(6);
  final records = answers + bytes.getUint16(8) + bytes.getUint16(10);
  if (answers == 0 || records > 16) return null;
  for (var i = 0; i < _question.length; i++) {
    if (packet[12 + i] != _question[i]) return null;
  }

  var offset = 12 + _question.length;
  for (var index = 0; index < records; index++) {
    // Names may use DNS compression. The reply only needs their lengths.
    while (offset < packet.length) {
      final size = packet[offset++];
      if (size == 0) break;
      if ((size & 0xc0) == 0xc0) {
        offset++;
        break;
      }
      if (size > 63) return null;
      offset += size;
    }
    if (offset + 10 > packet.length) return null;
    final type = bytes.getUint16(offset);
    final dnsClass = bytes.getUint16(offset + 2);
    final ttl = bytes.getUint32(offset + 4);
    final end = offset + 10 + bytes.getUint16(offset + 8);
    offset += 10;
    if (end > packet.length) return null;

    if (type == 16 && (dnsClass & 0x7fff) == 1 && ttl > 0) {
      final values = <String, String>{};
      while (offset < end) {
        final size = packet[offset++];
        if (offset + size > end) return null;
        final item = utf8.decode(
          Uint8List.sublistView(packet, offset, offset + size),
          allowMalformed: true,
        );
        final separator = item.indexOf('=');
        if (separator > 0) {
          values[item.substring(0, separator)] = item.substring(separator + 1);
        }
        offset += size;
      }
      final port = int.tryParse(values['port'] ?? '');
      final server = values['server_id']?.toLowerCase();
      if (values['proto'] != '1' ||
          values['ipv4'] != source.address ||
          port == null ||
          port < 1 ||
          port > 65535 ||
          server == null ||
          !_uuid.hasMatch(server)) {
        return null;
      }
      return {
        'name': 'wordsprout-${server.substring(0, 8)}',
        'address': '${source.address}:$port',
        'server_id': server,
      };
    }
    offset = end;
  }
  return null;
}
