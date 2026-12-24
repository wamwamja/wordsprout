import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wordsprout/core/core_client.dart';
import 'package:wordsprout/models/models.dart';
import 'package:wordsprout/screens/card_edit_screen.dart';
import 'package:wordsprout/services/media_service.dart';
import 'package:wordsprout/state/app_state.dart';
import 'package:wordsprout/theme/theme.dart';
import 'package:wordsprout/widgets/image_crop_dialog.dart';
import 'package:wordsprout/widgets/image_source_sheet.dart';

/// 1x1 transparent PNG: enough for the crop dialog sizing tests.
final _pngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);

String _libraryPath() => '../build/core/libwordsprout.dylib';

String _tempRoot(String tag) =>
    '${Directory.current.path}/build/phone-edit-$tag-'
    '${DateTime.now().microsecondsSinceEpoch}';

({CoreClient client, String root}) _openCore(
  String tag, {
  String? dictionaryPath,
}) {
  final root = _tempRoot(tag);
  final client = CoreClient.open(
    dataRoot: root,
    libraryPath: _libraryPath(),
    dictionaryPath: dictionaryPath,
  );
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

void _useSurface(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
}

void _phoneTextScale(WidgetTester tester) {
  tester.binding.platformDispatcher.textScaleFactorTestValue = 1.3;
  addTearDown(tester.binding.platformDispatcher.clearTextScaleFactorTestValue);
}

Future<void> _pumpPhoneEditor(
  WidgetTester tester, {
  required Size size,
  required String tag,
  String? dictionaryPath,
}) async {
  _useSurface(tester, size);
  _phoneTextScale(tester);

  final opened = _openCore(tag, dictionaryPath: dictionaryPath);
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
        home: CardEditScreen(profile: profile, group: group),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final size in const [Size(360, 800), Size(411, 891)]) {
    final label = '${size.width.toInt()}x${size.height.toInt()}';
    testWidgets('phone card editor fits at $label with textScale 1.3', (
      tester,
    ) async {
      await _pumpPhoneEditor(tester, size: size, tag: 'editor-$label');

      expect(tester.takeException(), isNull);
      expect(
        MediaQuery.sizeOf(tester.element(find.byType(CardEditScreen))).width,
        size.width,
      );
      expect(find.text('记一个'), findsOneWidget);
      expect(find.text('英语单词'), findsOneWidget);
      expect(find.text('中文释义'), findsOneWidget);
      expect(find.byKey(const Key('image-source-button')), findsOneWidget);

      // The sticky save bar stays on screen and is the only save affordance
      // (the app bar action is desktop-only).
      final save = find.byKey(const Key('compact-save'));
      expect(save, findsOneWidget);
      expect(find.byKey(const Key('compact-save-bar')), findsOneWidget);
      final saveRect = tester.getRect(save);
      expect(saveRect.top, greaterThan(0));
      expect(saveRect.bottom, lessThanOrEqualTo(size.height));
      expect(
        find.descendant(
          of: find.byType(AppBar),
          matching: find.widgetWithText(FilledButton, '保存'),
        ),
        findsNothing,
      );

      // Scrolling the form keeps the bar pinned; every section can be reached
      // at 1.3x text without a RenderFlex overflow.
      await tester.ensureVisible(find.text('存到收件箱'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('compact-save-bar')), findsOneWidget);

      await tester.ensureVisible(find.text('更多信息'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('更多信息'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      await tester.ensureVisible(find.text('备注'));
      await tester.pumpAndSettle();
      expect(find.text('备注'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('image source sheet shows all four phone actions', (
    tester,
  ) async {
    _useSurface(tester, const Size(360, 800));
    _phoneTextScale(tester);

    ImageSourceAction? result;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildSproutTheme(),
        home: Scaffold(
          body: Center(
            child: Builder(
              builder: (context) => FilledButton(
                onPressed: () async {
                  result = await ImageSourceSheet.show(
                    context,
                    canTakePhoto: true,
                  );
                },
                child: const Text('打开来源'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开来源'));
    await tester.pumpAndSettle();

    final sheet = find.byType(ImageSourceSheet);
    expect(sheet, findsOneWidget);
    expect(
      find.descendant(of: sheet, matching: find.text('相册')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: sheet, matching: find.text('拍照')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: sheet, matching: find.text('粘贴')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: sheet, matching: find.text('生成配图')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);

    await tester.tap(find.descendant(of: sheet, matching: find.text('拍照')));
    await tester.pumpAndSettle();
    expect(result, ImageSourceAction.camera);
  });

  testWidgets('camera is hidden when the platform lacks takePhoto', (
    tester,
  ) async {
    _useSurface(tester, const Size(360, 800));

    await tester.pumpWidget(
      MaterialApp(
        theme: buildSproutTheme(),
        home: Scaffold(
          body: Center(
            child: Builder(
              builder: (context) => FilledButton(
                onPressed: () =>
                    ImageSourceSheet.show(context, canTakePhoto: false),
                child: const Text('打开来源'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开来源'));
    await tester.pumpAndSettle();

    final sheet = find.byType(ImageSourceSheet);
    expect(
      find.descendant(of: sheet, matching: find.text('相册')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: sheet, matching: find.text('粘贴')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: sheet, matching: find.text('生成配图')),
      findsOneWidget,
    );
    expect(find.descendant(of: sheet, matching: find.text('拍照')), findsNothing);
  });

  testWidgets('phone image action opens the source chooser', (tester) async {
    await _pumpPhoneEditor(
      tester,
      size: const Size(360, 800),
      tag: 'editor-sources',
    );

    await tester.tap(find.byKey(const Key('image-source-button')));
    await tester.pumpAndSettle();

    final sheet = find.byType(ImageSourceSheet);
    expect(sheet, findsOneWidget);
    expect(
      find.descendant(of: sheet, matching: find.text('相册')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: sheet, matching: find.text('粘贴')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: sheet, matching: find.text('生成配图')),
      findsOneWidget,
    );
    // The host test platform (macOS) reports no camera capability.
    expect(find.descendant(of: sheet, matching: find.text('拍照')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('phone editor keeps the form usable above the IME', (
    tester,
  ) async {
    await _pumpPhoneEditor(
      tester,
      size: const Size(360, 800),
      tag: 'editor-ime',
    );

    // The sticky bar steps aside while the keyboard is up; the scroll view
    // (not a clipped Column) keeps the fields reachable.
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('compact-save-bar')), findsNothing);
    await tester.ensureVisible(find.text('中文释义'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('中文释义'), findsOneWidget);
  });

  testWidgets('compact dictionary picker opens as a bottom sheet', (
    tester,
  ) async {
    final dictionaryPath = CoreClient.defaultDictionaryPath();
    if (dictionaryPath == null) {
      // The generated ECDICT file is gitignored; skip clean checkouts.
      return;
    }
    await _pumpPhoneEditor(
      tester,
      size: const Size(360, 800),
      tag: 'editor-lookup',
      dictionaryPath: dictionaryPath,
    );

    await tester.enterText(find.byType(TextFormField).first, 'BANK');
    await tester.tap(find.text('查词'));
    await tester.pumpAndSettle();

    expect(find.byType(BottomSheet), findsOneWidget);
    expect(find.text('查词：BANK'), findsOneWidget);
    expect(find.text('n. 银行, 堤, 岸'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('compact crop dialog uses presets, 44 dp handles and zoom', (
    tester,
  ) async {
    _useSurface(tester, const Size(360, 800));
    _phoneTextScale(tester);

    final path = await tester.runAsync(
      () => MediaService.writeTemporaryPng(_pngBytes),
    );
    expect(path, isNotNull);
    addTearDown(() {
      try {
        File(path!).parent.deleteSync(recursive: true);
      } catch (_) {}
    });

    String? result;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildSproutTheme(),
        home: Scaffold(
          body: Center(
            child: Builder(
              builder: (context) => FilledButton(
                onPressed: () async {
                  result = await ImageCropDialog.show(
                    context,
                    sourcePath: path!,
                  );
                },
                child: const Text('打开裁剪'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开裁剪'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    for (var i = 0; i < 30; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
      if (find.text('自由').evaluate().isNotEmpty) {
        break;
      }
    }
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('自由'), findsOneWidget);
    expect(find.text('1:1'), findsOneWidget);
    expect(find.text('4:3'), findsOneWidget);
    expect(find.text('16:9'), findsOneWidget);
    expect(find.byKey(const Key('crop-zoom')), findsOneWidget);

    final handle = find.byKey(const ValueKey('crop-handle-topLeft'));
    expect(handle, findsOneWidget);
    expect(tester.getSize(handle), const Size(44, 44));

    await tester.tap(find.text('1:1'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('使用原图'));
    await tester.pumpAndSettle();
    expect(result, path);
  });
}
