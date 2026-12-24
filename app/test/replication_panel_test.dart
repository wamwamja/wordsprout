import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wordsprout/core/core_client.dart';
import 'package:wordsprout/screens/parent/parent_screen.dart';
import 'package:wordsprout/screens/replication_panel.dart';
import 'package:wordsprout/services/replication_plan.dart';
import 'package:wordsprout/services/replication_service.dart';
import 'package:wordsprout/state/app_state.dart';
import 'package:wordsprout/theme/theme.dart';

class _SyncFixture extends ReplicationService {
  _SyncFixture()
    : super(() => throw StateError('Unexpected network call'), () async {});

  static const endpoint = '192.0.2.8:47840';
  String operation = 'first-batch';
  bool isOffline = false;
  SyncJson? mergePreview;
  Map<SyncConflictKey, bool>? submitted;

  @override
  String get address => endpoint;
  @override
  bool get offline => isOffline;
  @override
  bool get canPreview => mergePreview != null;
  @override
  SyncConflictKey conflictKey(SyncJson conflict) =>
      syncConflictKey(operation, conflict);
  @override
  Future<SyncJson> refreshPreview() async => mergePreview!;

  @override
  Future<void> updateAddress(String value) async {
    throw const FormatException('无法连接这个测试地址。');
  }

  @override
  Future<void> resolve(Map<SyncConflictKey, bool> decisions) async {
    submitted = Map.of(decisions);
    conflicts = [];
    notifyListeners();
  }
}

class _TestState extends AppState {
  _TestState(this.replication, {super.client});
  @override
  final _SyncFixture replication;

  @override
  void dispose() {
    replication.dispose();
    super.dispose();
  }
}

SyncJson _card(String word, {bool deleted = false}) => {
  'table': 'cards',
  'key': [word],
  'values': {'term': word, 'meaning_zh': '测试释义'},
  if (deleted) 'deleted': true,
};

SyncJson _conflict(String word) => {
  ..._card(word),
  'reason': 'field_changed',
  'unit': 'meaning_zh',
  'current': {
    ..._card(word),
    'versions': {'meaning_zh': 'remote-v2'},
  },
};

Future<void> _pump(
  WidgetTester tester,
  _TestState state, {
  required TargetPlatform platform,
  required Size size,
  Widget page = const Scaffold(
    body: SingleChildScrollView(
      padding: EdgeInsets.all(16),
      child: ReplicationPanel(),
    ),
  ),
}) async {
  debugDefaultTargetPlatformOverride = platform;
  addTearDown(() => debugDefaultTargetPlatformOverride = null);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  addTearDown(state.dispose);
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel('wordsprout/platform'),
    (call) async => <Object?>[],
  );
  addTearDown(() {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('wordsprout/platform'),
      null,
    );
  });
  await tester.pumpWidget(
    AppScope(
      state: state,
      child: MaterialApp(theme: buildSproutTheme(), home: page),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  for (final platform in [TargetPlatform.macOS, TargetPlatform.android]) {
    testWidgets('$platform aligns the pairing actions', (tester) async {
      final desktop = platform == TargetPlatform.macOS;
      tester.binding.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(
        tester.binding.platformDispatcher.clearTextScaleFactorTestValue,
      );
      await _pump(
        tester,
        _TestState(_SyncFixture()),
        platform: platform,
        size: desktop ? const Size(1120, 740) : const Size(360, 780),
      );
      Rect bounds(String label) => tester.getRect(
        find.ancestor(
          of: find.text(label),
          matching: find.byWidgetPredicate(
            (widget) => widget is ButtonStyleButton,
          ),
        ),
      );
      final pair = bounds('配对并预览');
      final manual = bounds('手动输入地址');
      final search = bounds('重新搜索');
      if (desktop) {
        expect(pair.center.dy, manual.center.dy);
        expect(manual.center.dy, search.center.dy);
      } else {
        expect(pair.left, manual.left);
        expect(manual.left, search.left);
        expect(pair.width, manual.width);
        expect(manual.width, search.width);
        expect(manual.top, greaterThan(pair.bottom));
        expect(search.top, greaterThan(manual.bottom));
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('$platform shows sync status before connection actions', (
      tester,
    ) async {
      final directory = Directory.systemTemp.createTempSync(
        'wordsprout-sync-panel-',
      );
      final core = CoreClient.open(
        dataRoot: directory.path,
        libraryPath: '../build/core/libwordsprout.dylib',
      );
      final service = _SyncFixture()
        ..connected = true
        ..lastSync = DateTime(2026, 12, 13, 12, 15);
      final state = _TestState(service, client: core);
      state.profile = core.createProfile(
        name: '演示档案',
        avatar: '🌱',
        mode: 'adult',
      );
      addTearDown(() => directory.deleteSync(recursive: true));

      final desktop = platform == TargetPlatform.macOS;
      await _pump(
        tester,
        state,
        platform: platform,
        size: desktop ? const Size(1120, 740) : const Size(360, 780),
        page: const ParentScreen(initialSection: ParentSection.replication),
      );
      if (!desktop) {
        final section = find.byKey(
          const ValueKey('parent-section-replication'),
        );
        await tester.ensureVisible(section);
        await tester.tap(section);
        await tester.pumpAndSettle();
      }
      final status = find.text('已同步');
      expect(status.hitTestable(), findsOneWidget);
      expect(tester.getTopLeft(status).dy, lessThan(150));
      expect(find.textContaining('上次成功同步'), findsOneWidget);
      expect(find.text(_SyncFixture.endpoint), findsNothing);
      expect(find.text('更改地址'), findsNothing);
      expect(find.text('重新配对'), findsNothing);

      await tester.tap(find.text('连接详情'));
      await tester.pumpAndSettle();
      expect(find.text(_SyncFixture.endpoint), findsOneWidget);
      expect(find.text('重新配对'), findsOneWidget);
      expect(
        tester.getCenter(find.text('更改地址')).dy,
        closeTo(tester.getCenter(find.text('重新配对')).dy, 1),
      );
      await tester.tap(find.text('更改地址'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '连接'));
      await tester.pumpAndSettle();
      expect(find.text('无法连接这个测试地址。'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.text('无法连接这个测试地址。'), findsNothing);

      service.isOffline = true;
      service.error = '暂时连不上词库同步服务器。';
      service.notifyListeners();
      await tester.pumpAndSettle();
      expect(find.text('离线，等待重试'), findsOneWidget);
      expect(status, findsNothing);
      expect(find.textContaining('上次成功同步'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Android preview separates incoming and outgoing cards', (
    tester,
  ) async {
    final service = _SyncFixture()
      ..mergePreview = {
        'local': {
          'rows': [_card('local'), _card('matches')],
        },
        'remote': {
          'seq': 1,
          'rows': [
            _card('server-1'),
            _card('server-2'),
            _card('server-3'),
            _card('same'),
            _card('deleted', deleted: true),
          ],
        },
        'ids': {'matches': 'same'},
        'suggestions': [
          {'table': 'cards', 'label': 'matched'},
        ],
      };
    tester.binding.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(
      tester.binding.platformDispatcher.clearTextScaleFactorTestValue,
    );
    await _pump(
      tester,
      _TestState(service),
      platform: TargetPlatform.android,
      size: const Size(360, 780),
    );
    await tester.tap(find.text('重新预览'));
    await tester.pumpAndSettle();
    expect(find.text('本机将收到 4 张卡片 · 0 条草稿'), findsOneWidget);
    expect(find.text('词库同步服务器将收到 2 张卡片 · 0 条草稿'), findsOneWidget);
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pumpAndSettle();
    expect(find.text('本机将收到 3 张卡片 · 0 条草稿'), findsOneWidget);
    expect(find.text('词库同步服务器将收到 1 张卡片 · 0 条草稿'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'a new conflict batch never inherits a choice at the same position',
    (tester) async {
      final service = _SyncFixture()
        ..connected = true
        ..conflicts = [_conflict('same-word')];
      await _pump(
        tester,
        _TestState(service),
        platform: TargetPlatform.android,
        size: const Size(360, 780),
      );

      final picker = find.byType(DropdownButton<bool>);
      final save = find.widgetWithText(FilledButton, '保存选择并同步');
      expect(tester.widget<DropdownButton<bool>>(picker).value, isNull);
      expect(tester.widget<FilledButton>(save).onPressed, isNull);
      tester.widget<DropdownButton<bool>>(picker).onChanged!(true);
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(save).onPressed, isNotNull);

      service.operation = 'second-batch';
      service.conflicts = [_conflict('same-word')];
      service.notifyListeners();
      await tester.pumpAndSettle();
      expect(tester.widget<DropdownButton<bool>>(picker).value, isNull);
      expect(tester.widget<FilledButton>(save).onPressed, isNull);

      tester.widget<DropdownButton<bool>>(picker).onChanged!(false);
      await tester.pumpAndSettle();
      await tester.ensureVisible(save);
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(service.submitted, {
        syncConflictKey('second-batch', _conflict('same-word')): false,
      });
      expect(tester.takeException(), isNull);
    },
  );
}
