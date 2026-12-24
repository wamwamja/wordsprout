import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wordsprout_tv/src/core/app_storage.dart';
import 'package:wordsprout_tv/src/core/pairing_service.dart';

void main() {
  test(
    'successful pairing returns JSON the released Mac client can read',
    () async {
      final root = await Directory.systemTemp.createTemp('tv-pairing-');
      addTearDown(() => root.delete(recursive: true));
      final storage = AppStorage(root);
      await storage.ensure();

      final loopback = InternetAddress.loopbackIPv4;
      final reservation = await ServerSocket.bind(loopback, 0);
      final port = reservation.port;
      await reservation.close();
      final service = PairingService(storage: storage, port: port);
      addTearDown(service.dispose);
      await service.start();
      expect(service.state.phase, PairingPhase.waiting);

      final requestBody = jsonEncode({
        'pairing_id': service.state.pairingId,
        'code': service.state.code,
        'device_id': 'test-tv',
        'device_token': 'a' * 64,
        'desktop_host': loopback.address,
        'desktop_port': 47820,
      });
      final socket = await Socket.connect(loopback, port);
      addTearDown(socket.destroy);
      socket.write(
        'POST /v1/pair HTTP/1.1\r\n'
        'Host: ${loopback.address}:$port\r\n'
        'Content-Type: application/json\r\n'
        'Content-Length: ${utf8.encode(requestBody).length}\r\n'
        'Connection: close\r\n\r\n'
        '$requestBody',
      );
      final wireResponse = await utf8.decoder
          .bind(socket)
          .join()
          .timeout(const Duration(seconds: 5));
      final separator = wireResponse.indexOf('\r\n\r\n');
      expect(separator, greaterThan(0));
      final headers = wireResponse.substring(0, separator).toLowerCase();
      final body = wireResponse.substring(separator + 4);
      expect(headers, startsWith('http/1.1 200 '));
      expect(headers, contains('content-length: ${utf8.encode(body).length}'));
      expect(headers, isNot(contains('transfer-encoding:')));
      expect(jsonDecode(body), containsPair('ok', true));
      expect(jsonDecode(body), containsPair('device_name', '客厅电视'));
    },
  );
}
