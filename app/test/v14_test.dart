import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wordsprout/core/core_client.dart';
import 'package:wordsprout/models/models.dart';
import 'package:wordsprout/screens/card_edit_screen.dart';
import 'package:wordsprout/screens/parent/parent_screen.dart';
import 'package:wordsprout/services/illustration_service.dart';
import 'package:wordsprout/services/media_service.dart';
import 'package:wordsprout/services/platform_service.dart';
import 'package:wordsprout/state/app_state.dart';
import 'package:wordsprout/theme/theme.dart';

final _pngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);

String _libraryPath() => '../build/core/libwordsprout.dylib';

String _tempRoot(String tag) => '${Directory.current.path}/build/v14-$tag-'
    '${DateTime.now().microsecondsSinceEpoch}';

({CoreClient client, String root}) _openCore(String tag) {
  final root = _tempRoot(tag);
  final client = CoreClient.open(dataRoot: root, libraryPath: _libraryPath());
  return (client: client, root: root);
}

void _cleanup(CoreClient client, String root) {
  try {
    client.close();
  } catch (_) {}
  try {
    final directory = Directory(root);
    if (directory.existsSync()) {
      directory.deleteSync(recursive: true);
    }
  } catch (_) {}
}

Profile _createProfile(CoreClient client, String name) {
  return client.createProfile(name: name, avatar: '🌱', mode: 'child');
}

class _FakeGenerator implements IllustrationGenerator {
  _FakeGenerator(
    this.handler, {
    this.readinessResult = const IllustrationReadiness.ready(),
  });

  Future<GeneratedIllustration> Function(IllustrationRequest) handler;
  IllustrationReadiness readinessResult;
  int calls = 0;
  bool cancelled = false;
  IllustrationRequest? lastRequest;

  @override
  Future<IllustrationReadiness> readiness() async => readinessResult;

  @override
  Future<GeneratedIllustration> generate(IllustrationRequest request) {
    calls++;
    lastRequest = request;
    return handler(request);
  }

  @override
  Future<void> cancel() async {
    cancelled = true;
  }
}

class _ResultBox {
  CardEditResult? value;
}

class _EditHost extends StatelessWidget {
  const _EditHost({required this.screen, required this.box});

  final CardEditScreen screen;
  final _ResultBox box;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Builder(
          builder: (context) => FilledButton(
            onPressed: () async {
              box.value = await Navigator.of(context).push<CardEditResult>(
                MaterialPageRoute(builder: (_) => screen),
              );
            },
            child: const Text('打开录入'),
          ),
        ),
      ),
    );
  }
}

Future<_ResultBox> _pumpEdit(
  WidgetTester tester, {
  required AppState state,
  required Profile profile,
  required Group group,
  WordCard? existing,
  required IllustrationGenerator generator,
}) async {
  final box = _ResultBox();
  await tester.pumpWidget(
    AppScope(
      state: state,
      child: MaterialApp(
        theme: buildSproutTheme(),
        home: _EditHost(
          screen: CardEditScreen(
            profile: profile,
            group: group,
            existing: existing,
            illustrationGenerator: generator,
          ),
          box: box,
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开录入'));
  await tester.pumpAndSettle();
  return box;
}

Future<void> _openGenerateDialog(WidgetTester tester) async {
  await tester.tap(find.widgetWithText(OutlinedButton, '生成配图'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 250));
}

Future<void> _startGeneration(WidgetTester tester) async {
  await tester.tap(find.widgetWithText(FilledButton, '开始生成'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}

void main() {
  testWidgets('new card can generate while typing, preview and use the image',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1400, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final opened = _openCore('new');
    final client = opened.client;
    final profile = _createProfile(client, '小满');
    final group = client.createGroup(profile.id, '英语单词');
    final state = AppState(client: client);
    state.profile = profile;
    state.group = group;
    state.groups = client.listGroups(profile.id);
    addTearDown(() {
      state.dispose();
      _cleanup(client, opened.root);
    });

    final completer = Completer<GeneratedIllustration>();
    final generator = _FakeGenerator((request) => completer.future);
    final box = await _pumpEdit(
      tester,
      state: state,
      profile: profile,
      group: group,
      generator: generator,
    );

    await tester.enterText(find.byType(TextFormField).at(0), 'penguin');
    await tester.enterText(find.byType(TextFormField).at(1), '企鹅');
    await _openGenerateDialog(tester);
    expect(find.text('生成配图'), findsWidgets);
    expect(find.text('画面描述（可选）'), findsOneWidget);
    await tester.enterText(
      find.byKey(const Key('illustration-description')),
      '一只站在冰上的企鹅',
    );
    await _startGeneration(tester);

    expect(find.textContaining('正在生成配图'), findsOneWidget);
    expect(generator.lastRequest?.term, 'penguin');
    expect(generator.lastRequest?.meaningZh, '企鹅');
    expect(generator.lastRequest?.description, '一只站在冰上的企鹅');

    // The form stays editable while the request runs.
    await tester.enterText(find.byType(TextFormField).at(1), '企鹅（补充）');
    expect(find.text('企鹅（补充）'), findsOneWidget);

    final path = await tester.runAsync(
      () => MediaService.writeTemporaryPng(_pngBytes),
    );
    expect(path, isNotNull);
    completer.complete(GeneratedIllustration(
      path: path!,
      term: 'penguin',
      meaningZh: '企鹅',
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('生成结果预览'), findsOneWidget);
    expect(find.text('按「penguin · 企鹅」生成'), findsOneWidget);

    await tester.tap(find.text('使用此图'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.textContaining('已放入表单'), findsOneWidget);
    expect(find.text('生成结果预览'), findsNothing);

    await tester.tap(find.descendant(
      of: find.byType(AppBar),
      matching: find.widgetWithText(FilledButton, '保存'),
    ));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(box.value?.card, isNotNull, reason: '保存后应返回卡片');
    final saved = client.getCard(profile.id, box.value!.card!.id);
    expect(saved.imagePath, isNotNull);
    expect(saved.imageEmoji, isNull);
    expect(File(saved.imageAbsolutePath!).existsSync(), isTrue);
  });

  testWidgets('editing an existing card keeps its review progress when the '
      'generated image is saved', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1400, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final opened = _openCore('edit');
    final client = opened.client;
    final profile = _createProfile(client, '小满');
    final group = client.createGroup(profile.id, '英语单词');
    final card = client.addCard(
      profile.id,
      CardDraft(
        groupId: group.id,
        term: 'penguin',
        meaningZh: '企鹅',
        imageEmoji: '🐧',
      ),
    );
    final plan = client.buildSession(profile.id, group.id);
    client.reveal(plan.sessionId, plan.current.itemId);
    client.submit(plan.sessionId, plan.current.itemId, newUuid(), 'good');
    final before = client.getCard(profile.id, card.id);

    final state = AppState(client: client);
    state.profile = profile;
    state.group = group;
    state.groups = client.listGroups(profile.id);
    addTearDown(() {
      state.dispose();
      _cleanup(client, opened.root);
    });

    final path = await tester.runAsync(
      () => MediaService.writeTemporaryPng(_pngBytes),
    );
    expect(path, isNotNull);
    final generator = _FakeGenerator((request) async => GeneratedIllustration(
          path: path!,
          term: request.term,
          meaningZh: request.meaningZh,
        ));
    final box = await _pumpEdit(
      tester,
      state: state,
      profile: profile,
      group: group,
      existing: before,
      generator: generator,
    );

    await _openGenerateDialog(tester);
    await _startGeneration(tester);
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('生成结果预览'), findsOneWidget);

    await tester.tap(find.text('使用此图'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    // The card already has an emoji, so replacing it asks for confirmation.
    expect(find.text('替换已有图片？'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '替换'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('替换已有图片？'), findsNothing);

    await tester.ensureVisible(
        find.widgetWithText(FilledButton, '保存修改'));
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '保存修改'));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(box.value?.card, isNotNull);

    final after = client.getCard(profile.id, card.id);
    expect(after.imagePath, isNotNull);
    expect(after.imageEmoji, isNull);
    expect(after.state.state, before.state.state);
    expect(after.state.dueAt, before.state.dueAt);
    expect(after.state.intervalSeconds, before.state.intervalSeconds);
    expect(after.state.reps, before.state.reps);
    expect(after.state.ease, before.state.ease);
    expect(File(after.imageAbsolutePath!).existsSync(), isTrue);
  });

  testWidgets('a failed generation keeps the original image and draft fields',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1400, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final opened = _openCore('failure');
    final client = opened.client;
    final profile = _createProfile(client, '小满');
    final group = client.createGroup(profile.id, '英语单词');
    final card = client.addCard(
      profile.id,
      CardDraft(
        groupId: group.id,
        term: 'penguin',
        meaningZh: '企鹅',
        imageEmoji: '🐧',
      ),
    );
    final state = AppState(client: client);
    state.profile = profile;
    state.group = group;
    state.groups = client.listGroups(profile.id);
    addTearDown(() {
      state.dispose();
      _cleanup(client, opened.root);
    });

    final generator = _FakeGenerator((request) async {
      throw const IllustrationException(
        IllustrationErrorKind.rejected,
        '生图服务拒绝了这次请求（HTTP 400）：test',
      );
    });
    final box = await _pumpEdit(
      tester,
      state: state,
      profile: profile,
      group: group,
      existing: card,
      generator: generator,
    );

    await _openGenerateDialog(tester);
    await _startGeneration(tester);
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.textContaining('生图服务拒绝了这次请求'), findsOneWidget);
    expect(find.textContaining('原图和已经填写的内容都还在'), findsOneWidget);
    expect(find.text('生成结果预览'), findsNothing);
    expect(find.text('🐧'), findsWidgets);
    expect(find.text('企鹅'), findsWidgets);

    await tester.ensureVisible(
        find.widgetWithText(FilledButton, '保存修改'));
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '保存修改'));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(box.value?.card, isNotNull, reason: '保存后应返回卡片');
    final saved = client.getCard(profile.id, card.id);
    expect(saved.imageEmoji, '🐧');
    expect(saved.imagePath, isNull);
    expect(saved.meaningZh, '企鹅');
  });

  testWidgets('cancelling generation discards a late result', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1400, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final opened = _openCore('cancel');
    final client = opened.client;
    final profile = _createProfile(client, '小满');
    final group = client.createGroup(profile.id, '英语单词');
    final state = AppState(client: client);
    state.profile = profile;
    state.group = group;
    state.groups = client.listGroups(profile.id);
    addTearDown(() {
      state.dispose();
      _cleanup(client, opened.root);
    });

    final completer = Completer<GeneratedIllustration>();
    final generator = _FakeGenerator((request) => completer.future);
    await _pumpEdit(
      tester,
      state: state,
      profile: profile,
      group: group,
      generator: generator,
    );

    await tester.enterText(find.byType(TextFormField).at(0), 'penguin');
    await tester.enterText(find.byType(TextFormField).at(1), '企鹅');
    await _openGenerateDialog(tester);
    await _startGeneration(tester);
    expect(find.textContaining('正在生成配图'), findsOneWidget);

    await tester.tap(find.widgetWithText(OutlinedButton, '取消生成'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(generator.cancelled, isTrue);
    expect(find.textContaining('正在生成配图'), findsNothing);
    expect(find.text('生成结果预览'), findsNothing);

    final path = await tester.runAsync(
      () => MediaService.writeTemporaryPng(_pngBytes),
    );
    expect(path, isNotNull);
    completer.complete(GeneratedIllustration(
      path: path!,
      term: 'penguin',
      meaningZh: '企鹅',
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('生成结果预览'), findsNothing);
    
  });

  testWidgets('missing API key offers the illustration settings', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1400, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final opened = _openCore('missing-key');
    final client = opened.client;
    final profile = _createProfile(client, '小满');
    final group = client.createGroup(profile.id, '英语单词');
    final state = AppState(client: client);
    state.profile = profile;
    state.group = group;
    state.groups = client.listGroups(profile.id);
    addTearDown(() {
      state.dispose();
      _cleanup(client, opened.root);
    });

    final generator = _FakeGenerator(
      (request) async => throw StateError('should not be called'),
      readinessResult: const IllustrationReadiness.blocked(
        '还没有配置生图 API Key。请到家长区 › 生成配图 里填写后再试。',
      ),
    );
    await _pumpEdit(
      tester,
      state: state,
      profile: profile,
      group: group,
      generator: generator,
    );

    await tester.enterText(find.byType(TextFormField).at(0), 'penguin');
    await tester.enterText(find.byType(TextFormField).at(1), '企鹅');
    await _openGenerateDialog(tester);
    expect(find.text('还没有配置生成配图'), findsOneWidget);
    expect(find.text('去设置'), findsOneWidget);
    expect(find.text('稍后再说'), findsOneWidget);
    expect(generator.calls, 0);
    await tester.tap(find.text('稍后再说'));
    await tester.pumpAndSettle();
  });

  testWidgets(
    'parent illustration settings save the key and provider settings',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1400, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      const channel = MethodChannel('wordsprout/platform');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final storedKeys = <String, String>{};
      messenger.setMockMethodCallHandler(channel, (call) async {
        final arguments = call.arguments as Map?;
        final account = arguments?['account'] as String?;
        switch (call.method) {
          case 'keychainRead':
            return account == null ? null : storedKeys[account];
          case 'keychainSave':
            if (account != null) {
              storedKeys[account] = arguments!['value'] as String;
            }
            return true;
          case 'keychainDelete':
            if (account != null) {
              storedKeys.remove(account);
            }
            return true;
          default:
            return null;
        }
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final opened = _openCore('settings');
      final client = opened.client;
      final profile = _createProfile(client, '小满');
      final group = client.createGroup(profile.id, '英语单词');
      final state = AppState(client: client);
      state.profile = profile;
      state.group = group;
      state.groups = client.listGroups(profile.id);
      addTearDown(() {
        state.dispose();
        _cleanup(client, opened.root);
      });

      await tester.pumpWidget(
        AppScope(
          state: state,
          child: MaterialApp(
            theme: buildSproutTheme(),
            home: const ParentScreen(
              initialSection: ParentSection.illustration,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('生成配图'), findsWidgets);
      expect(find.text('OpenAI API Key'), findsOneWidget);
      expect(find.text('保存 API Key'), findsOneWidget);
      expect(find.textContaining('gpt-image-1'), findsWidgets);
      expect(
        find.textContaining(
          Platform.isWindows ? 'Windows 凭据管理器' : PlatformService.credentialStoreName,
        ),
        findsOneWidget,
      );

      await tester.ensureVisible(find.byType(TextField).at(1));
      await tester.enterText(find.byType(TextField).at(1), 'sk-test-1234');
      await tester.tap(find.widgetWithText(FilledButton, '保存 API Key'));
      await tester.pumpAndSettle();
      expect(storedKeys['openai-images-api-key'], 'sk-test-1234');
      expect(
        find.textContaining('API Key 已保存到 ${PlatformService.credentialStoreName}'),
        findsOneWidget,
      );
      expect(find.textContaining('••••1234'), findsOneWidget);

      await tester.ensureVisible(find.byType(TextField).at(1));
      await tester.enterText(find.byType(TextField).at(0), 'gpt-image-1-mini');
      await tester.ensureVisible(find.widgetWithText(FilledButton, '保存生图设置'));
      await tester.tap(find.widgetWithText(FilledButton, '保存生图设置'));
      await tester.pumpAndSettle();
      final saved = client.illustrationConfig();
      expect(saved.provider, 'openai');
      expect(saved.model, 'gpt-image-1-mini');

      await tester.ensureVisible(find.text('删除密钥'));
      await tester.tap(find.text('删除密钥'));
      await tester.pumpAndSettle();
      expect(find.text('删除本机的 API Key？'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, '删除'));
      await tester.pumpAndSettle();
      expect(storedKeys['openai-images-api-key'], isNull);
      expect(find.text('删除密钥'), findsNothing);
    },
  );

  testWidgets('parent illustration settings switch to MiniMax and Kolors', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1400, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    const channel = MethodChannel('wordsprout/platform');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final storedKeys = <String, String>{};
    messenger.setMockMethodCallHandler(channel, (call) async {
      final arguments = call.arguments as Map?;
      final account = arguments?['account'] as String?;
      switch (call.method) {
        case 'keychainRead':
          return account == null ? null : storedKeys[account];
        case 'keychainSave':
          if (account != null) {
            storedKeys[account] = arguments!['value'] as String;
          }
          return true;
        case 'keychainDelete':
          if (account != null) {
            storedKeys.remove(account);
          }
          return true;
        default:
          return null;
      }
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final opened = _openCore('settings-minimax');
    final client = opened.client;
    final profile = _createProfile(client, '小满');
    final group = client.createGroup(profile.id, '英语单词');
    final state = AppState(client: client);
    state.profile = profile;
    state.group = group;
    state.groups = client.listGroups(profile.id);
    addTearDown(() {
      state.dispose();
      _cleanup(client, opened.root);
    });

    await tester.pumpWidget(
      AppScope(
        state: state,
        child: MaterialApp(
          theme: buildSproutTheme(),
          home: const ParentScreen(initialSection: ParentSection.illustration),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('OpenAI'));
    await tester.tap(find.text('OpenAI'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('MiniMax（国际版）').last);
    await tester.pumpAndSettle();

    expect(find.text('MiniMax API Key'), findsOneWidget);
    expect(find.text('MiniMax-H3-Image'), findsWidgets);
    expect(find.textContaining('M Plan'), findsWidgets);
    expect(
      tester.widget<DropdownButton<String>>(
        find.byType(DropdownButton<String>),
      ).value,
      'minimax',
    );
    expect(
      tester.widget<TextField>(find.byType(TextField).at(1)).enabled,
      isFalse,
    );

    await tester.ensureVisible(find.widgetWithText(FilledButton, '保存生图设置'));
    await tester.tap(find.widgetWithText(FilledButton, '保存生图设置'));
    await tester.pumpAndSettle();
    final saved = client.illustrationConfig();
    expect(saved.provider, 'minimax');
    expect(saved.model, 'MiniMax-H3-Image');
    expect(saved.baseUrl, '');
    expect(
      tester.widget<TextField>(find.byType(TextField).at(1)).enabled,
      isTrue,
    );

    await tester.ensureVisible(find.byType(TextField).at(1));
    await tester.enterText(find.byType(TextField).at(1), 'mm-test-1234');
    await tester.tap(find.widgetWithText(FilledButton, '保存 API Key'));
    await tester.pumpAndSettle();
    expect(storedKeys['minimax-images-api-key'], 'mm-test-1234');
    expect(storedKeys.containsKey('openai-images-api-key'), isFalse);

    await tester.ensureVisible(find.text('MiniMax（国际版）'));
    await tester.tap(find.text('MiniMax（国际版）'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('硅基流动（Kolors）').last);
    await tester.pumpAndSettle();

    expect(find.text('硅基流动 API Key'), findsOneWidget);
    expect(find.text('接口地址'), findsNothing);
    expect(
      tester.widget<TextField>(find.byType(TextField).first).controller?.text,
      'Kwai-Kolors/Kolors',
    );
    await tester.ensureVisible(find.widgetWithText(FilledButton, '保存生图设置'));
    await tester.tap(find.widgetWithText(FilledButton, '保存生图设置'));
    await tester.pumpAndSettle();
    final kolors = client.illustrationConfig();
    expect(kolors.provider, 'siliconflow');
    expect(kolors.model, 'Kwai-Kolors/Kolors');
    expect(kolors.baseUrl, isEmpty);

    await tester.ensureVisible(find.byType(TextField).at(1));
    await tester.enterText(find.byType(TextField).at(1), 'sk-siliconflow-test');
    await tester.tap(find.widgetWithText(FilledButton, '保存 API Key'));
    await tester.pumpAndSettle();
    expect(storedKeys['siliconflow-images-api-key'], 'sk-siliconflow-test');
    expect(storedKeys['minimax-images-api-key'], 'mm-test-1234');
  });

  testWidgets('parent illustration settings accept a custom HTTPS endpoint', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1400, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    const channel = MethodChannel('wordsprout/platform');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'keychainRead') {
        return null;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final opened = _openCore('settings-custom');
    final client = opened.client;
    final profile = _createProfile(client, '小满');
    final group = client.createGroup(profile.id, '英语单词');
    final state = AppState(client: client);
    state.profile = profile;
    state.group = group;
    state.groups = client.listGroups(profile.id);
    addTearDown(() {
      state.dispose();
      _cleanup(client, opened.root);
    });

    await tester.pumpWidget(
      AppScope(
        state: state,
        child: MaterialApp(
          theme: buildSproutTheme(),
          home: const ParentScreen(initialSection: ParentSection.illustration),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('OpenAI'));
    await tester.tap(find.text('OpenAI'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('自定义（OpenAI 兼容）').last);
    await tester.pumpAndSettle();

    expect(find.text('接口地址'), findsOneWidget);
    await tester.enterText(
      find.byType(TextField).at(0),
      'https://images.example.com/v1/images/generations',
    );
    await tester.enterText(find.byType(TextField).at(1), 'my-image-model');
    await tester.ensureVisible(find.widgetWithText(FilledButton, '保存生图设置'));
    await tester.tap(find.widgetWithText(FilledButton, '保存生图设置'));
    await tester.pumpAndSettle();

    final saved = client.illustrationConfig();
    expect(saved.provider, 'custom');
    expect(saved.model, 'my-image-model');
    expect(saved.baseUrl, 'https://images.example.com/v1/images/generations');

    await tester.enterText(
      find.byType(TextField).at(0),
      'http://images.example.com/v1/images/generations',
    );
    await tester.ensureVisible(find.widgetWithText(FilledButton, '保存生图设置'));
    await tester.tap(find.widgetWithText(FilledButton, '保存生图设置'));
    await tester.pumpAndSettle();
    expect(find.text('请填写完整的 https:// 接口地址'), findsOneWidget);
    expect(
      client.illustrationConfig().baseUrl,
      'https://images.example.com/v1/images/generations',
    );
  });
}
