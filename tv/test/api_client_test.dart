import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wordsprout_tv/src/core/api_client.dart';
import 'package:wordsprout_tv/src/core/models.dart';
import 'package:wordsprout_tv/src/core/errors.dart';

void main() {
  test(
    'ping uses the paired token and requires an explicit acknowledgement',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final api = HttpDesktopApi(
        config: TvConfig(
          deviceId: 'test-tv',
          deviceName: '客厅电视',
          desktopDeviceId: 'test-desktop',
          desktopName: 'Mac',
          desktopHost: server.address.address,
          desktopPort: server.port,
          deviceToken: 'test-token',
          pairedAtMs: 0,
        ),
      );
      addTearDown(api.close);

      var requests = 0;
      server.listen((request) async {
        expect(request.method, 'GET');
        expect(request.uri.path, '/v1/ping');
        expect(
          request.headers.value(HttpHeaders.authorizationHeader),
          'Bearer test-token',
        );
        request.response.write(++requests == 1 ? '{"ok":true}' : '{}');
        await request.response.close();
      });
      await api.ping();
      await expectLater(
        api.ping(),
        throwsA(
          isA<ApiException>().having((e) => e.code, 'code', 'invalid_response'),
        ),
      );
      expect(requests, 2);
    },
  );

  test('review uploads send the byte length required by the desktop', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final api = HttpDesktopApi(
      config: TvConfig(
        deviceId: 'test-tv',
        deviceName: '客厅电视',
        desktopDeviceId: 'test-desktop',
        desktopName: 'Mac',
        desktopHost: server.address.address,
        desktopPort: server.port,
        deviceToken: 'test-token',
        pairedAtMs: 0,
      ),
    );
    addTearDown(api.close);

    const leaseId = '复习批次';
    const event = ReviewEvent(
      eventId: 'event-1',
      cardId: 'card-1',
      itemId: 'item-1',
      prompt: 'meaning_to_word',
      promptVersion: 1,
      stateVersion: 2,
      schedulerVersion: 'sprout-srs-1',
      rating: 'good',
      reviewedAtMs: 3,
      elapsedMs: 200,
    );
    final exchange = server.first.then((request) async {
      final body = await utf8.decoder.bind(request).join();
      final length = request.contentLength;
      final response = request.response;
      response.headers.contentType = ContentType.json;
      if (length != utf8.encode(body).length) {
        response.statusCode = HttpStatus.badRequest;
        response.write('{"ok":false,"error":"bad_request"}');
      } else {
        response.write(
          '{"ok":true,"results":[{"event_id":"event-1","status":"applied"}]}',
        );
      }
      await response.close();
      return (request.uri.path, jsonDecode(body));
    });

    final upload = await api.submitReviews(leaseId, [event]);
    expect(upload.results.single.isConfirmed, isTrue);
    final (path, body) = await exchange;
    expect(path, '/v1/reviews');
    expect(body, {
      'lease_id': leaseId,
      'events': [event.toJson()],
    });
  });
}
