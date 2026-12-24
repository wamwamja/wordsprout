import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../core/core_client.dart';
import '../models/models.dart';
import 'media_service.dart';
import 'platform_service.dart';

/// Why an illustration request could not produce a picture. The UI uses this
/// to decide whether to offer a shortcut to the API key settings.
enum IllustrationErrorKind {
  notConfigured,
  network,
  auth,
  rateLimited,
  rejected,
  invalidResponse,
  cancelled,
  other,
}

class IllustrationException implements Exception {
  const IllustrationException(this.kind, this.message);

  const IllustrationException.cancelled()
      : kind = IllustrationErrorKind.cancelled,
        message = '已取消生成配图';

  final IllustrationErrorKind kind;
  final String message;

  bool get isCancelled => kind == IllustrationErrorKind.cancelled;

  @override
  String toString() => message;
}

class IllustrationRequest {
  const IllustrationRequest({
    required this.term,
    this.meaningZh = '',
    this.description = '',
  });

  final String term;
  final String meaningZh;
  final String description;
}

class GeneratedIllustration {
  const GeneratedIllustration({
    required this.path,
    required this.term,
    required this.meaningZh,
  });

  /// Validated and, when needed, downscaled temporary image. The form owns it
  /// until it is either placed into the card or deleted on cancel/dispose.
  final String path;
  final String term;
  final String meaningZh;
}

class IllustrationReadiness {
  const IllustrationReadiness.ready()
      : ready = true,
        message = '';

  const IllustrationReadiness.blocked(this.message) : ready = false;

  final bool ready;
  final String message;
}

enum ImageApiFormat { openAiCompatible, siliconFlow }

/// A supported image-generation service. Endpoints and credential accounts live
/// in the Flutter client; the core only stores the provider id, model name and
/// the custom endpoint URL.
class IllustrationProvider {
  const IllustrationProvider({
    required this.id,
    required this.label,
    required this.defaultModel,
    required this.keyAccount,
    required this.keyLabel,
    required this.keyHint,
    required this.description,
    required this.timeout,
    this.endpoint,
    this.acceptsCustomEndpoint = false,
    this.apiFormat = ImageApiFormat.openAiCompatible,
  });

  final String id;
  final String label;
  final String defaultModel;

  /// Native credential account name. The service name is shared by all providers.
  final String keyAccount;
  final String keyLabel;
  final String keyHint;
  final String description;

  /// MiniMax H3 may take several minutes; its docs ask clients to wait 600 s.
  final Duration timeout;

  /// Fixed endpoint for built-in providers; null means the user supplies one.
  final Uri? endpoint;
  final bool acceptsCustomEndpoint;
  final ImageApiFormat apiFormat;

  static final IllustrationProvider openai = IllustrationProvider(
    id: 'openai',
    label: 'OpenAI',
    defaultModel: 'gpt-image-1',
    keyAccount: 'openai-images-api-key',
    keyLabel: 'OpenAI API Key',
    keyHint: 'sk-...',
    description: 'OpenAI Images API，默认模型 gpt-image-1。',
    timeout: const Duration(seconds: 120),
    endpoint: Uri.parse('https://api.openai.com/v1/images/generations'),
  );

  static final IllustrationProvider minimax = IllustrationProvider(
    id: 'minimax',
    label: 'MiniMax（国际版）',
    defaultModel: 'MiniMax-H3-Image',
    keyAccount: 'minimax-images-api-key',
    keyLabel: 'MiniMax API Key',
    keyHint: 'M Plan 订阅 Key 或按量 Key',
    description:
        'MiniMax H3 Image。国际版订阅的 Key 请选这一项；'
        'M Plan 订阅 Key 与按量计费的 Key 不通用，图片用量按 M Plan 每周额度计算。'
        '生成通常需要几十秒到几分钟。',
    timeout: const Duration(seconds: 600),
    endpoint: Uri.parse('https://api.minimax.io/v1/images/generations'),
  );

  static final IllustrationProvider minimaxCn = IllustrationProvider(
    id: 'minimax-cn',
    label: 'MiniMax（国内版）',
    defaultModel: 'MiniMax-H3-Image',
    keyAccount: 'minimax-cn-images-api-key',
    keyLabel: 'MiniMax API Key',
    keyHint: 'M Plan 订阅 Key 或按量 Key',
    description:
        'MiniMax H3 Image。国内版订阅的 Key 请选这一项；'
        'M Plan 订阅 Key 与按量计费的 Key 不通用，图片用量按 M Plan 每周额度计算。'
        '生成通常需要几十秒到几分钟。',
    timeout: const Duration(seconds: 600),
    endpoint: Uri.parse('https://api.minimax.cn/v1/images/generations'),
  );

  static final IllustrationProvider siliconFlow = IllustrationProvider(
    id: 'siliconflow',
    label: '硅基流动（Kolors）',
    defaultModel: 'Kwai-Kolors/Kolors',
    keyAccount: 'siliconflow-images-api-key',
    keyLabel: '硅基流动 API Key',
    keyHint: '硅基流动控制台提供的 Key',
    description: '硅基流动国内站，默认模型 Kwai-Kolors/Kolors。',
    timeout: const Duration(seconds: 120),
    endpoint: Uri.parse('https://api.siliconflow.cn/v1/images/generations'),
    apiFormat: ImageApiFormat.siliconFlow,
  );

  static final IllustrationProvider custom = IllustrationProvider(
    id: 'custom',
    label: '自定义（OpenAI 兼容）',
    defaultModel: 'gpt-image-1',
    keyAccount: 'custom-images-api-key',
    keyLabel: '自定义服务 API Key',
    keyHint: '服务商提供的 Key',
    description: '任何兼容 OpenAI Images API 的服务。接口地址必须是完整的 https:// 地址。',
    timeout: const Duration(seconds: 120),
    acceptsCustomEndpoint: true,
  );

  static final List<IllustrationProvider> values = [
    openai,
    minimax,
    minimaxCn,
    siliconFlow,
    custom,
  ];

  static IllustrationProvider? tryById(String id) {
    for (final provider in values) {
      if (provider.id == id) {
        return provider;
      }
    }
    return null;
  }
}

/// The card form only needs this small surface; tests replace it with a fake.
abstract class IllustrationGenerator {
  Future<IllustrationReadiness> readiness();

  Future<GeneratedIllustration> generate(IllustrationRequest request);

  Future<void> cancel();
}

/// Builds exactly the text that leaves the machine. Pure and deterministic so
/// the privacy promise (word + meaning + user description only) is testable.
class IllustrationPrompt {
  static const int maxTermLength = 100;
  static const int maxMeaningLength = 500;
  static const int maxDescriptionLength = 300;

  static String build(IllustrationRequest request) {
    final term = _clamp(request.term.trim(), maxTermLength);
    final meaning = _clamp(request.meaningZh.trim(), maxMeaningLength);
    final description =
        _clamp(request.description.trim(), maxDescriptionLength);
    final buffer = StringBuffer()
      ..write('Create one clear, simple illustration for a young child\'s '
          'English vocabulary flashcard. ')
      ..write('The main subject is the English word "$term"');
    if (meaning.isNotEmpty) {
      buffer.write(', whose Chinese meaning is "$meaning". '
          'Show that meaning, not the spelling. ');
    } else {
      buffer.write('. ');
    }
    if (description.isNotEmpty) {
      buffer.write('The user describes this picture as: $description. ');
    }
    buffer
      ..write('Keep the subject large, centered and easy to recognize at a '
          'glance. ')
      ..write('Use a plain, uncluttered background with only the few objects '
          'that make the meaning clear. ')
      ..write('Do not include any text, letters, numbers, Chinese characters, '
          'labels, captions, speech bubbles or watermarks anywhere in the '
          'image. ')
      ..write('Warm, friendly, flat illustration style suitable for a '
          'toddler.');
    return buffer.toString();
  }

  static String _clamp(String value, int max) {
    final runes = value.runes.toList(growable: false);
    if (runes.length <= max) {
      return value;
    }
    return String.fromCharCodes(runes.take(max));
  }
}

/// Thin provider boundary so the form can be tested without any network.
abstract class ImageApiClient {
  Future<Uint8List> generate({
    required String prompt,
    required String model,
    required String apiKey,
  });

  Future<void> cancel();
}

/// Shares HTTP, cancellation and image downloads across image API formats.
class HttpImageApiClient implements ImageApiClient {
  HttpImageApiClient({
    Uri? endpoint,
    this.timeout = const Duration(seconds: 120),
    this.format = ImageApiFormat.openAiCompatible,
    HttpClient Function()? httpClientFactory,
  }) : endpoint =
           endpoint ??
           Uri.parse('https://api.openai.com/v1/images/generations'),
       _httpClientFactory = httpClientFactory ?? HttpClient.new;

  HttpImageApiClient.forProvider(IllustrationProvider provider, Uri endpoint)
    : this(
        endpoint: endpoint,
        timeout: provider.timeout,
        format: provider.apiFormat,
      );

  static const int maxResponseBytes = 32 * 1024 * 1024;

  final Uri endpoint;
  final Duration timeout;
  final ImageApiFormat format;
  final HttpClient Function() _httpClientFactory;

  HttpClient? _active;
  bool _cancelled = false;

  @override
  Future<Uint8List> generate({
    required String prompt,
    required String model,
    required String apiKey,
  }) async {
    _cancelled = false;
    final client = _httpClientFactory();
    _active = client;
    try {
      final request = await client.postUrl(endpoint).timeout(timeout);
      // Never forward the Authorization header to a redirect target.
      request.followRedirects = false;
      request.headers.contentType = ContentType.json;
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $apiKey');
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      final payload = jsonEncode({
        'model': model,
        'prompt': prompt,
        if (format == ImageApiFormat.siliconFlow)
          'image_size': '1024x1024'
        else ...{
          'n': 1,
          'size': '1024x1024',
        },
      });
      request.add(utf8.encode(payload));
      final response = await request.close().timeout(timeout);
      final body = await _readBody(response).timeout(timeout);
      final text = utf8.decode(body, allowMalformed: true);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw _httpError(response.statusCode, text, apiKey);
      }
      return await _decodeResponse(text, apiKey);
    } catch (error) {
      if (_cancelled) {
        throw const IllustrationException.cancelled();
      }
      if (error is IllustrationException) {
        rethrow;
      }
      if (error is TimeoutException) {
        throw const IllustrationException(
          IllustrationErrorKind.network,
          '生成配图超时了，请检查网络后再试一次。',
        );
      }
      if (error is SocketException || error is HandshakeException) {
        throw const IllustrationException(
          IllustrationErrorKind.network,
          '无法连接生图服务，请检查网络后再试一次。',
        );
      }
      throw IllustrationException(
        IllustrationErrorKind.other,
        '生成配图失败：${redactSecret('$error', apiKey)}',
      );
    } finally {
      if (identical(_active, client)) {
        _active = null;
      }
      client.close(force: true);
    }
  }

  @override
  Future<void> cancel() async {
    _cancelled = true;
    final client = _active;
    _active = null;
    client?.close(force: true);
  }

  Future<Uint8List> _decodeResponse(String text, String apiKey) async {
    Object? parsed;
    try {
      parsed = jsonDecode(text);
    } on FormatException {
      parsed = null;
    }
    if (parsed is! Map) {
      throw const IllustrationException(
        IllustrationErrorKind.invalidResponse,
        '生图服务返回了无法识别的结果，请再试一次。',
      );
    }
    final data =
        parsed[format == ImageApiFormat.siliconFlow ? 'images' : 'data'];
    if (data is! List || data.isEmpty || data.first is! Map) {
      throw const IllustrationException(
        IllustrationErrorKind.invalidResponse,
        '生图服务没有返回图片，请再试一次。',
      );
    }
    final first = data.first as Map;
    final encoded = first['b64_json'];
    if (encoded is String && encoded.isNotEmpty) {
      try {
        return base64Decode(encoded);
      } on FormatException {
        throw const IllustrationException(
          IllustrationErrorKind.invalidResponse,
          '生图服务返回的图片数据不完整，请再试一次。',
        );
      }
    }
    final url = first['url'];
    if (url is String && url.isNotEmpty) {
      final uri = Uri.tryParse(url);
      if (uri == null ||
          (uri.scheme != 'https' && uri.scheme != 'http') ||
          uri.host.isEmpty) {
        throw const IllustrationException(
          IllustrationErrorKind.invalidResponse,
          '生图服务返回了无法识别的图片地址，请再试一次。',
        );
      }
      return _download(uri);
    }
    final imageError = first['error'];
    if (imageError is Map) {
      final message = imageError['message'];
      throw IllustrationException(
        IllustrationErrorKind.rejected,
        '生图服务没有生成这张图片'
        '${message is String && message.trim().isNotEmpty ? '：${redactSecret(message.trim(), apiKey)}' : '，请稍后再试。'}',
      );
    }
    throw const IllustrationException(
      IllustrationErrorKind.invalidResponse,
      '生图服务没有返回图片，请再试一次。',
    );
  }

  /// The signed download URL is a different host from the API. It never
  /// receives the API key.
  Future<Uint8List> _download(Uri url) async {
    final client = _httpClientFactory();
    _active = client;
    try {
      final request = await client.getUrl(url).timeout(timeout);
      final response = await request.close().timeout(timeout);
      final body = await _readBody(response).timeout(timeout);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw IllustrationException(
          IllustrationErrorKind.invalidResponse,
          '无法下载生成好的图片（HTTP ${response.statusCode}），请再试一次。',
        );
      }
      return body;
    } finally {
      if (identical(_active, client)) {
        _active = null;
      }
      client.close(force: true);
    }
  }

  Future<Uint8List> _readBody(HttpClientResponse response) async {
    final builder = BytesBuilder(copy: false);
    var total = 0;
    await for (final chunk in response) {
      total += chunk.length;
      if (total > maxResponseBytes) {
        throw const IllustrationException(
          IllustrationErrorKind.invalidResponse,
          '生图服务返回的图片太大，请换一个模型或稍后再试。',
        );
      }
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  IllustrationException _httpError(int status, String body, String apiKey) {
    String? serverMessage;
    try {
      final parsed = jsonDecode(body);
      if (parsed is Map) {
        final error = format == ImageApiFormat.siliconFlow
            ? parsed
            : parsed['error'];
        final message = error is Map ? error['message'] : null;
        if (message is String && message.trim().isNotEmpty) {
          serverMessage = redactSecret(message.trim(), apiKey);
        }
      }
    } on FormatException {
      // A non-JSON error body is not useful to show.
    }
    final detail = serverMessage == null ? '' : '：$serverMessage';
    if (status == 401 || status == 403) {
      return const IllustrationException(
        IllustrationErrorKind.auth,
        'API Key 无效或没有生成图片的权限，请检查家长区里的设置。',
      );
    }
    if (status == 402) {
      return IllustrationException(
        IllustrationErrorKind.rateLimited,
        '生图额度或余额不足，或当前套餐不支持这个模型'
        '（请到服务商控制台确认套餐、额度或余额）$detail',
      );
    }
    if (status == 429) {
      return IllustrationException(
        IllustrationErrorKind.rateLimited,
        '请求太频繁或套餐用量已达上限，请稍后再试$detail',
      );
    }
    if (status == 400 || status == 404 || status == 422) {
      return IllustrationException(
        IllustrationErrorKind.rejected,
        '生图服务拒绝了这次请求（HTTP $status）$detail',
      );
    }
    if (status >= 500) {
      return IllustrationException(
        IllustrationErrorKind.other,
        '生图服务暂时不可用（HTTP $status），请稍后再试。',
      );
    }
    return IllustrationException(
      IllustrationErrorKind.other,
      '生成配图失败（HTTP $status）$detail',
    );
  }
}

/// Removes a secret if a remote service or an exception message echoes it.
String redactSecret(String text, String secret) {
  if (secret.trim().isEmpty) {
    return text;
  }
  return text.replaceAll(secret, '***');
}

abstract class SecretStore {
  Future<String?> read(String account);

  Future<bool> save(String account, String value);

  Future<bool> delete(String account);
}

/// API keys live in the system credential store through the platform channel. Each
/// provider has its own account, so switching services never reuses a key.
/// Keys never enter the core database, a backup or a log line.
class PlatformSecretStore implements SecretStore {
  @override
  Future<String?> read(String account) => PlatformService.readSecret(account);

  @override
  Future<bool> save(String account, String value) =>
      PlatformService.saveSecret(account, value);

  @override
  Future<bool> delete(String account) => PlatformService.deleteSecret(account);
}

typedef ImageClientFactory = ImageApiClient Function(
  IllustrationProvider provider,
  Uri endpoint,
);

class ImageGenerationService implements IllustrationGenerator {
  ImageGenerationService({
    required CoreClient client,
    SecretStore? secrets,
    ImageClientFactory? clientFactory,
  }) : _client = client,
       _secrets = secrets ?? PlatformSecretStore(),
       _clientFactory = clientFactory ?? HttpImageApiClient.forProvider;

  final CoreClient _client;
  final SecretStore _secrets;
  final ImageClientFactory _clientFactory;

  int _request = 0;
  bool _cancelled = false;
  ImageApiClient? _activeClient;

  @override
  Future<IllustrationReadiness> readiness() async {
    try {
      final settings = _settings();
      final provider = _providerFor(settings);
      final key = await _secrets.read(provider.keyAccount);
      if (key == null || key.trim().isEmpty) {
        return IllustrationReadiness.blocked(
          '还没有配置 ${provider.keyLabel}。请到家长区 › 生成配图 里填写后再试。',
        );
      }
      if (settings.model.trim().isEmpty) {
        return const IllustrationReadiness.blocked(
          '还没有配置生图模型。请到家长区 › 生成配图 里填写后再试。',
        );
      }
      // Validates a custom endpoint before any request is attempted.
      _endpointFor(provider, settings);
      return const IllustrationReadiness.ready();
    } on IllustrationException catch (error) {
      return IllustrationReadiness.blocked(error.message);
    } catch (error) {
      return IllustrationReadiness.blocked('无法读取生成配图设置：$error');
    }
  }

  @override
  Future<GeneratedIllustration> generate(IllustrationRequest request) async {
    final token = ++_request;
    _cancelled = false;
    String? prepared;
    ImageApiClient? client;
    try {
      final settings = _settings();
      final provider = _providerFor(settings);
      final model = settings.model.trim();
      if (model.isEmpty) {
        throw const IllustrationException(
          IllustrationErrorKind.notConfigured,
          '还没有配置生图模型。请到家长区 › 生成配图 里填写后再试。',
        );
      }
      final endpoint = _endpointFor(provider, settings);
      final key = await _readKey(provider);
      _throwIfCancelled(token);
      client = _clientFactory(provider, endpoint);
      _activeClient = client;
      _throwIfCancelled(token);
      final bytes = await client.generate(
        prompt: IllustrationPrompt.build(request),
        model: model,
        apiKey: key,
      );
      _throwIfCancelled(token);
      prepared = await MediaService.prepareImageBytes(bytes);
      _throwIfCancelled(token);
      final path = prepared;
      prepared = null;
      return GeneratedIllustration(
        path: path,
        term: request.term.trim(),
        meaningZh: request.meaningZh.trim(),
      );
    } on IllustrationException {
      rethrow;
    } on MediaException catch (error) {
      throw IllustrationException(
        IllustrationErrorKind.invalidResponse,
        '生成结果不是可用的图片：${error.message}',
      );
    } catch (error) {
      if (_cancelled) {
        throw const IllustrationException.cancelled();
      }
      throw IllustrationException(IllustrationErrorKind.other, '生成配图失败：$error');
    } finally {
      if (identical(_activeClient, client)) {
        _activeClient = null;
      }
      if (prepared != null) {
        await _deleteTemporary(prepared);
      }
    }
  }

  @override
  Future<void> cancel() async {
    _cancelled = true;
    _request++;
    final client = _activeClient;
    _activeClient = null;
    await client?.cancel();
  }

  IllustrationSettings _settings() {
    try {
      return _client.illustrationConfig();
    } on CoreException catch (error) {
      throw IllustrationException(
        IllustrationErrorKind.other,
        '无法读取生图设置：${error.message}',
      );
    }
  }

  IllustrationProvider _providerFor(IllustrationSettings settings) {
    final id = settings.provider.trim();
    final provider = id.isEmpty
        ? IllustrationProvider.openai
        : IllustrationProvider.tryById(id);
    if (provider == null) {
      throw const IllustrationException(
        IllustrationErrorKind.notConfigured,
        '当前生图服务商设置无法识别，请到家长区 › 生成配图 里重新选择并保存。',
      );
    }
    return provider;
  }

  Uri _endpointFor(
    IllustrationProvider provider,
    IllustrationSettings settings,
  ) {
    final preset = provider.endpoint;
    if (preset != null) {
      return preset;
    }
    final raw = settings.baseUrl.trim();
    final uri = Uri.tryParse(raw);
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
      throw const IllustrationException(
        IllustrationErrorKind.notConfigured,
        '自定义生图接口地址无效。请到家长区 › 生成配图 里填写完整的 https:// 地址。',
      );
    }
    return uri;
  }

  Future<String> _readKey(IllustrationProvider provider) async {
    String? key;
    try {
      key = await _secrets.read(provider.keyAccount);
    } catch (error) {
      throw IllustrationException(
        IllustrationErrorKind.other,
        '无法读取 API Key（$error）',
      );
    }
    if (key == null || key.trim().isEmpty) {
      throw IllustrationException(
        IllustrationErrorKind.notConfigured,
        '还没有配置 ${provider.keyLabel}。请到家长区 › 生成配图 里填写后再试。',
      );
    }
    return key.trim();
  }

  void _throwIfCancelled(int token) {
    if (_cancelled || token != _request) {
      throw const IllustrationException.cancelled();
    }
  }

  Future<void> _deleteTemporary(String path) async {
    try {
      final file = File(path);
      if (await file.exists()) {
        await file.delete();
      }
      final parent = file.parent;
      if (parent.path.contains('wordsprout_img')) {
        try {
          await parent.delete(recursive: true);
        } catch (_) {}
      }
    } catch (_) {}
  }
}
