import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:wordsprout/core/core_client.dart';
import 'package:wordsprout/services/illustration_service.dart';

/// 1x1 transparent PNG used as a stand-in for a generated picture.
final _pngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);

String _libraryPath() => '../build/core/libwordsprout.dylib';

String _tempRoot(String tag) =>
    '${Directory.current.path}/build/v14-$tag-'
    '${DateTime.now().microsecondsSinceEpoch}';

class _MemorySecretStore implements SecretStore {
  final Map<String, String> values = {};

  @override
  Future<String?> read(String account) async => values[account];

  @override
  Future<bool> save(String account, String value) async {
    values[account] = value;
    return true;
  }

  @override
  Future<bool> delete(String account) async {
    values.remove(account);
    return true;
  }
}

class _FakeImageClient implements ImageApiClient {
  _FakeImageClient({required this.bytes});

  final Uint8List bytes;
  String? prompt;
  String? model;
  String? apiKey;
  bool cancelled = false;

  @override
  Future<Uint8List> generate({
    required String prompt,
    required String model,
    required String apiKey,
  }) async {
    this.prompt = prompt;
    this.model = model;
    this.apiKey = apiKey;
    return bytes;
  }

  @override
  Future<void> cancel() async {
    cancelled = true;
  }
}

typedef _Handler = Future<void> Function(HttpRequest request);

class _FakeImageServer {
  late HttpServer _server;

  Uri get endpoint =>
      Uri.parse('http://127.0.0.1:${_server.port}/v1/images/generations');

  Future<void> start(_Handler handler) async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen((request) async {
      try {
        await handler(request);
      } catch (_) {
        try {
          await request.response.close();
        } catch (_) {}
      }
    });
  }

  Future<void> close() => _server.close(force: true);
}

Future<void> _respondJson(
  HttpRequest request,
  int status,
  Map<String, dynamic> body,
) async {
  request.response.statusCode = status;
  request.response.headers.contentType = ContentType.json;
  request.response.write(jsonEncode(body));
  await request.response.close();
}

Future<void> _deleteGenerated(String path) async {
  final file = File(path);
  if (await file.exists()) {
    await file.delete();
  }
  try {
    await file.parent.delete(recursive: true);
  } catch (_) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // flutter_test installs an HttpOverrides that turns every request into a
  // 400. These tests talk to a loopback HttpServer, so restore the real
  // HttpClient for this file.
  HttpOverrides.global = null;

  group('illustration prompt', () {
    test('sends only the word, meaning and scene description', () {
      final prompt = IllustrationPrompt.build(
        const IllustrationRequest(
          term: '  bank ',
          meaningZh: ' 河岸 ',
          description: '一条安静的河岸，有柳树和小船',
        ),
      );
      expect(prompt, contains('"bank"'));
      expect(prompt, contains('"河岸"'));
      expect(prompt, contains('一条安静的河岸，有柳树和小船'));
      expect(prompt, contains('Show that meaning, not the spelling'));
      expect(prompt.toLowerCase(), contains('do not include any text'));
      expect(prompt, isNot(contains('penguin')));
      expect(prompt, isNot(contains('备注')));
    });

    test('works without a meaning and clamps long descriptions', () {
      final prompt = IllustrationPrompt.build(
        IllustrationRequest(term: 'penguin', description: '画' * 400),
      );
      expect(prompt, contains('"penguin"'));
      expect(prompt, isNot(contains('画' * 301)));
      expect('画' * 300, contains('画'));
    });
  });

  group('provider registry', () {
    test('offers OpenAI, both MiniMax regions, SiliconFlow and custom', () {
      expect(
        IllustrationProvider.values.map((provider) => provider.id),
        containsAll(<String>[
          'openai',
          'minimax',
          'minimax-cn',
          'siliconflow',
          'custom',
        ]),
      );
      expect(IllustrationProvider.openai.defaultModel, 'gpt-image-1');
      expect(IllustrationProvider.minimax.defaultModel, 'MiniMax-H3-Image');
      expect(IllustrationProvider.minimax.keyAccount, 'minimax-images-api-key');
      expect(IllustrationProvider.minimax.timeout.inSeconds, 600);
      expect(IllustrationProvider.tryById('missing'), isNull);
    });
  });

  group('image HTTP client', () {
    test('sends one n=1 request and decodes b64_json', () async {
      final server = _FakeImageServer();
      String? body;
      String? authorization;
      String? path;
      await server.start((request) async {
        path = request.uri.path;
        authorization = request.headers.value(HttpHeaders.authorizationHeader);
        body = await utf8.decoder.bind(request).join();
        await _respondJson(request, 200, {
          'data': [
            {'b64_json': base64Encode(_pngBytes)},
          ],
        });
      });
      final client = HttpImageApiClient(
        endpoint: server.endpoint,
        timeout: const Duration(seconds: 5),
      );
      final bytes = await client.generate(
        prompt: 'draw a bank',
        model: 'gpt-image-1',
        apiKey: 'sk-test-secret',
      );
      expect(bytes, _pngBytes);
      expect(path, '/v1/images/generations');
      expect(authorization, 'Bearer sk-test-secret');
      final decoded = jsonDecode(body!) as Map<String, dynamic>;
      expect(decoded['model'], 'gpt-image-1');
      expect(decoded['prompt'], 'draw a bank');
      expect(decoded['n'], 1);
      expect(decoded['size'], '1024x1024');
      expect(body, isNot(contains('sk-test-secret')));
      await server.close();
    });

    test('accepts the MiniMax H3 response shape', () async {
      final server = _FakeImageServer();
      String? model;
      await server.start((request) async {
        final body = jsonDecode(
          await utf8.decoder.bind(request).join(),
        ) as Map<String, dynamic>;
        model = body['model'] as String?;
        await _respondJson(request, 200, {
          'created': 1792308678,
          'data': [
            {
              'b64_json': base64Encode(_pngBytes),
              'size': '1024x1024',
              'revised_prompt': 'a friendly penguin',
            },
          ],
          'output_format': 'jpeg',
        });
      });
      final client = HttpImageApiClient(
        endpoint: server.endpoint,
        timeout: const Duration(seconds: 5),
      );
      final bytes = await client.generate(
        prompt: 'draw',
        model: 'MiniMax-H3-Image',
        apiKey: 'mm-test-key',
      );
      expect(bytes, _pngBytes);
      expect(model, 'MiniMax-H3-Image');
      await server.close();
    });

    test('downloads url responses without the API key', () async {
      final server = _FakeImageServer();
      String? downloadAuthorization;
      await server.start((request) async {
        if (request.uri.path == '/image.png') {
          downloadAuthorization = request.headers.value(
            HttpHeaders.authorizationHeader,
          );
          await utf8.decoder.bind(request).join();
          request.response.headers.contentType = ContentType('image', 'png');
          request.response.add(_pngBytes);
          await request.response.close();
          return;
        }
        await utf8.decoder.bind(request).join();
        await _respondJson(request, 200, {
          'data': [
            {'url': 'http://127.0.0.1:${server.endpoint.port}/image.png'},
          ],
        });
      });
      final client = HttpImageApiClient(
        endpoint: server.endpoint,
        timeout: const Duration(seconds: 5),
      );
      final bytes = await client.generate(
        prompt: 'draw',
        model: 'dall-e-3',
        apiKey: 'sk-test-secret',
      );
      expect(bytes, _pngBytes);
      expect(downloadAuthorization, isNull);
      await server.close();
    });

    test('maps auth, quota, rate limit and rejected responses', () async {
      var status = 401;
      final server = _FakeImageServer();
      await server.start((request) async {
        await utf8.decoder.bind(request).join();
        await _respondJson(request, status, {
          'error': {'message': 'server said sk-test-secret is wrong'},
        });
      });
      final client = HttpImageApiClient(
        endpoint: server.endpoint,
        timeout: const Duration(seconds: 5),
      );
      await expectLater(
        client.generate(prompt: 'p', model: 'm', apiKey: 'sk-test-secret'),
        throwsA(
          isA<IllustrationException>().having(
            (e) => e.kind,
            'kind',
            IllustrationErrorKind.auth,
          ),
        ),
      );
      status = 402;
      try {
        await client.generate(
          prompt: 'p',
          model: 'm',
          apiKey: 'sk-test-secret',
        );
        fail('expected a quota response');
      } on IllustrationException catch (error) {
        expect(error.kind, IllustrationErrorKind.rateLimited);
        expect(error.message, contains('套餐'));
      }
      status = 429;
      await expectLater(
        client.generate(prompt: 'p', model: 'm', apiKey: 'sk-test-secret'),
        throwsA(
          isA<IllustrationException>().having(
            (e) => e.kind,
            'kind',
            IllustrationErrorKind.rateLimited,
          ),
        ),
      );
      status = 400;
      try {
        await client.generate(
          prompt: 'p',
          model: 'm',
          apiKey: 'sk-test-secret',
        );
        fail('expected a rejected response');
      } on IllustrationException catch (error) {
        expect(error.kind, IllustrationErrorKind.rejected);
        expect(error.message, contains('server said'));
        expect(error.message, contains('***'));
        expect(error.message, isNot(contains('sk-test-secret')));
      }
      status = 422;
      try {
        await client.generate(
          prompt: 'p',
          model: 'm',
          apiKey: 'sk-test-secret',
        );
        fail('expected a rejected response');
      } on IllustrationException catch (error) {
        expect(error.kind, IllustrationErrorKind.rejected);
      }
      await server.close();
    });

    test('redacts secrets in SiliconFlow error messages', () async {
      const apiKey = 'sk-siliconflow-test';
      final server = _FakeImageServer();
      await server.start((request) async {
        await utf8.decoder.bind(request).join();
        await _respondJson(request, 400, {
          'code': 20012,
          'message': 'Invalid request for $apiKey',
        });
      });
      addTearDown(server.close);
      final provider = IllustrationProvider.siliconFlow;
      final client = HttpImageApiClient.forProvider(provider, server.endpoint);
      await expectLater(
        client.generate(
          prompt: 'draw',
          model: provider.defaultModel,
          apiKey: apiKey,
        ),
        throwsA(
          isA<IllustrationException>()
              .having(
                (error) => error.kind,
                'kind',
                IllustrationErrorKind.rejected,
              )
              .having(
                (error) => error.message,
                'message',
                endsWith('Invalid request for ***'),
              ),
        ),
      );
    });

    test('rejects malformed responses and supports cancellation', () async {
      final server = _FakeImageServer();
      var malformed = true;
      final gate = Completer<void>();
      await server.start((request) async {
        await utf8.decoder.bind(request).join();
        if (malformed) {
          await _respondJson(request, 200, {'data': []});
          return;
        }
        await gate.future;
        await _respondJson(request, 200, {
          'data': [
            {'b64_json': base64Encode(_pngBytes)},
          ],
        });
      });
      final client = HttpImageApiClient(
        endpoint: server.endpoint,
        timeout: const Duration(seconds: 10),
      );
      await expectLater(
        client.generate(prompt: 'p', model: 'm', apiKey: 'k'),
        throwsA(
          isA<IllustrationException>().having(
            (e) => e.kind,
            'kind',
            IllustrationErrorKind.invalidResponse,
          ),
        ),
      );
      malformed = false;
      final pending = client.generate(
        prompt: 'p',
        model: 'm',
        apiKey: 'sk-test-secret',
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));
      await client.cancel();
      await expectLater(
        pending,
        throwsA(
          isA<IllustrationException>().having(
            (e) => e.kind,
            'kind',
            IllustrationErrorKind.cancelled,
          ),
        ),
      );
      await server.close();
    });

    test('reports a per-image error instead of a broken response', () async {
      final server = _FakeImageServer();
      await server.start((request) async {
        await utf8.decoder.bind(request).join();
        await _respondJson(request, 200, {
          'data': [
            {
              'error': {
                'code': '1027',
                'message': 'output image failed content safety check',
              },
            },
          ],
        });
      });
      final client = HttpImageApiClient(
        endpoint: server.endpoint,
        timeout: const Duration(seconds: 5),
      );
      try {
        await client.generate(
          prompt: 'p',
          model: 'MiniMax-H3-Image',
          apiKey: 'mm-key',
        );
        fail('expected a rejected image');
      } on IllustrationException catch (error) {
        expect(error.kind, IllustrationErrorKind.rejected);
        expect(error.message, contains('content safety'));
      }
      await server.close();
    });
  });

  group('generation service', () {
    test(
      'requires a key, uses the configured model and validates the image',
      () async {
        final root = _tempRoot('service');
        final core = CoreClient.open(
          dataRoot: root,
          libraryPath: _libraryPath(),
        );
        final secrets = _MemorySecretStore();
        final server = _FakeImageServer();
        String? sentModel;
        await server.start((request) async {
          final body = jsonDecode(
            await utf8.decoder.bind(request).join(),
          ) as Map<String, dynamic>;
          sentModel = body['model'] as String?;
          await _respondJson(request, 200, {
            'data': [
              {'b64_json': base64Encode(_pngBytes)},
            ],
          });
        });
        final service = ImageGenerationService(
          client: core,
          secrets: secrets,
          clientFactory: (provider, endpoint) => HttpImageApiClient(
            endpoint: server.endpoint,
            timeout: const Duration(seconds: 5),
          ),
        );
        try {
          final blocked = await service.readiness();
          expect(blocked.ready, isFalse);
          expect(blocked.message, contains('API Key'));
          await expectLater(
            service.generate(const IllustrationRequest(term: 'penguin')),
            throwsA(
              isA<IllustrationException>().having(
                (e) => e.kind,
                'kind',
                IllustrationErrorKind.notConfigured,
              ),
            ),
          );

          secrets.values[IllustrationProvider.openai.keyAccount] =
              'sk-test-secret';
          core.configureIllustration(
            provider: 'openai',
            model: 'test-image-model',
          );
          final ready = await service.readiness();
          expect(ready.ready, isTrue);
          final generated = await service.generate(
            const IllustrationRequest(
              term: 'penguin',
              meaningZh: '企鹅',
              description: '一只站在冰上的企鹅',
            ),
          );
          expect(File(generated.path).existsSync(), isTrue);
          expect(generated.term, 'penguin');
          expect(generated.meaningZh, '企鹅');
          expect(sentModel, 'test-image-model');
          await _deleteGenerated(generated.path);
        } finally {
          await server.close();
          try {
            core.close();
          } catch (_) {}
          final directory = Directory(root);
          if (directory.existsSync()) {
            directory.deleteSync(recursive: true);
          }
        }
      },
    );

    test('uses the MiniMax endpoint and its own keychain account', () async {
      final root = _tempRoot('minimax');
      final core = CoreClient.open(dataRoot: root, libraryPath: _libraryPath());
      final secrets = _MemorySecretStore()
        ..values[IllustrationProvider.openai.keyAccount] = 'sk-openai';
      core.configureIllustration(
        provider: 'minimax',
        model: 'MiniMax-H3-Image',
      );
      final server = _FakeImageServer();
      String? authorization;
      String? model;
      await server.start((request) async {
        authorization = request.headers.value(HttpHeaders.authorizationHeader);
        final body = jsonDecode(
          await utf8.decoder.bind(request).join(),
        ) as Map<String, dynamic>;
        model = body['model'] as String?;
        await _respondJson(request, 200, {
          'data': [
            {'b64_json': base64Encode(_pngBytes)},
          ],
        });
      });
      IllustrationProvider? selected;
      Uri? endpoint;
      final service = ImageGenerationService(
        client: core,
        secrets: secrets,
        clientFactory: (provider, uri) {
          selected = provider;
          endpoint = uri;
          return HttpImageApiClient(
            endpoint: server.endpoint,
            timeout: const Duration(seconds: 5),
          );
        },
      );
      try {
        final blocked = await service.readiness();
        expect(blocked.ready, isFalse);
        expect(blocked.message, contains('MiniMax API Key'));

        secrets.values[IllustrationProvider.minimax.keyAccount] = 'mm-key';
        final ready = await service.readiness();
        expect(ready.ready, isTrue);

        final generated = await service.generate(
          const IllustrationRequest(term: 'penguin', meaningZh: '企鹅'),
        );
        expect(selected?.id, 'minimax');
        expect(
          endpoint.toString(),
          'https://api.minimax.io/v1/images/generations',
        );
        expect(authorization, 'Bearer mm-key');
        expect(model, 'MiniMax-H3-Image');
        expect(File(generated.path).existsSync(), isTrue);
        await _deleteGenerated(generated.path);
      } finally {
        await server.close();
        try {
          core.close();
        } catch (_) {}
        final directory = Directory(root);
        if (directory.existsSync()) {
          directory.deleteSync(recursive: true);
        }
      }
    });

    test(
      'uses the SiliconFlow protocol and downloads the Kolors image',
      () async {
        final root = _tempRoot('siliconflow');
        final core = CoreClient.open(
          dataRoot: root,
          libraryPath: _libraryPath(),
        );
        addTearDown(() {
          core.close();
          Directory(root).deleteSync(recursive: true);
        });
        final provider = IllustrationProvider.siliconFlow;
        final config = core.configureIllustration(
          provider: provider.id,
          model: provider.defaultModel,
        );
        expect(config.defaultModel, 'Kwai-Kolors/Kolors');
        final secrets = _MemorySecretStore()
          ..values[IllustrationProvider.openai.keyAccount] = 'sk-openai';

        final server = _FakeImageServer();
        const apiKey = 'sk-siliconflow-test';
        Object? requestBody;
        String? authorization;
        String? downloadAuthorization;
        String? downloadMethod;
        await server.start((request) async {
          if (request.uri.path == '/image.png') {
            downloadAuthorization = request.headers.value(
              HttpHeaders.authorizationHeader,
            );
            downloadMethod = request.method;
            request.response.headers.contentType = ContentType('image', 'png');
            request.response.add(_pngBytes);
            await request.response.close();
            return;
          }
          authorization = request.headers.value(
            HttpHeaders.authorizationHeader,
          );
          requestBody = jsonDecode(await utf8.decoder.bind(request).join());
          await _respondJson(request, 200, {
            'images': [
              {'url': server.endpoint.replace(path: '/image.png').toString()},
            ],
          });
        });
        addTearDown(server.close);

        Uri? selectedEndpoint;
        final service = ImageGenerationService(
          client: core,
          secrets: secrets,
          clientFactory: (selected, endpoint) {
            selectedEndpoint = endpoint;
            return HttpImageApiClient.forProvider(selected, server.endpoint);
          },
        );
        expect((await service.readiness()).ready, isFalse);
        await secrets.save(provider.keyAccount, apiKey);
        expect((await service.readiness()).ready, isTrue);

        const request = IllustrationRequest(term: 'penguin', meaningZh: '企鹅');
        final generated = await service.generate(request);
        addTearDown(() => _deleteGenerated(generated.path));
        expect(
          selectedEndpoint.toString(),
          'https://api.siliconflow.cn/v1/images/generations',
        );
        expect(requestBody, {
          'model': 'Kwai-Kolors/Kolors',
          'prompt': IllustrationPrompt.build(request),
          'image_size': '1024x1024',
        });
        expect(authorization, 'Bearer $apiKey');
        expect(downloadMethod, 'GET');
        expect(downloadAuthorization, isNull);
        expect(File(generated.path).existsSync(), isTrue);
      },
    );

    test(
      'custom provider uses the saved HTTPS endpoint and its own key',
      () async {
        final root = _tempRoot('custom');
        final core = CoreClient.open(
          dataRoot: root,
          libraryPath: _libraryPath(),
        );
        final secrets = _MemorySecretStore()
          ..values[IllustrationProvider.custom.keyAccount] = 'custom-key';
        core.configureIllustration(
          provider: 'custom',
          model: 'my-image-model',
          baseUrl: 'https://images.example.com/v1/images/generations',
        );
        final client = _FakeImageClient(bytes: _pngBytes);
        IllustrationProvider? selected;
        Uri? endpoint;
        final service = ImageGenerationService(
          client: core,
          secrets: secrets,
          clientFactory: (provider, uri) {
            selected = provider;
            endpoint = uri;
            return client;
          },
        );
        try {
          final generated = await service.generate(
            const IllustrationRequest(term: 'penguin', meaningZh: '企鹅'),
          );
          expect(selected?.id, 'custom');
          expect(
            endpoint.toString(),
            'https://images.example.com/v1/images/generations',
          );
          expect(client.apiKey, 'custom-key');
          expect(client.model, 'my-image-model');
          expect(client.prompt, contains('"penguin"'));
          expect(File(generated.path).existsSync(), isTrue);
          await _deleteGenerated(generated.path);
        } finally {
          try {
            core.close();
          } catch (_) {}
          final directory = Directory(root);
          if (directory.existsSync()) {
            directory.deleteSync(recursive: true);
          }
        }
      },
    );

    test('cancelling the service reports a cancelled request', () async {
      final root = _tempRoot('cancel');
      final core = CoreClient.open(dataRoot: root, libraryPath: _libraryPath());
      final secrets = _MemorySecretStore()
        ..values[IllustrationProvider.openai.keyAccount] = 'sk-test-secret';
      final server = _FakeImageServer();
      final gate = Completer<void>();
      await server.start((request) async {
        await utf8.decoder.bind(request).join();
        await gate.future;
        await _respondJson(request, 200, {
          'data': [
            {'b64_json': base64Encode(_pngBytes)},
          ],
        });
      });
      final service = ImageGenerationService(
        client: core,
        secrets: secrets,
        clientFactory: (provider, endpoint) => HttpImageApiClient(
          endpoint: server.endpoint,
          timeout: const Duration(seconds: 10),
        ),
      );
      try {
        final pending = service.generate(
          const IllustrationRequest(term: 'penguin'),
        );
        await Future<void>.delayed(const Duration(milliseconds: 30));
        await service.cancel();
        await expectLater(
          pending,
          throwsA(
            isA<IllustrationException>().having(
              (e) => e.kind,
              'kind',
              IllustrationErrorKind.cancelled,
            ),
          ),
        );
      } finally {
        await server.close();
        try {
          core.close();
        } catch (_) {}
        final directory = Directory(root);
        if (directory.existsSync()) {
          directory.deleteSync(recursive: true);
        }
      }
    });
  });
}
