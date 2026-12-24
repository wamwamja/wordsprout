import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wordsprout/core/core_client.dart';
import 'package:wordsprout/screens/card_edit_screen.dart';
import 'package:wordsprout/state/app_state.dart';

/// Opens the card editor against the generated dictionary. Returns false when
/// the dictionary is absent (clean checkout), so the test can skip itself.
Future<bool> _pumpEditor(WidgetTester tester) async {
  final dictionaryPath = CoreClient.defaultDictionaryPath();
  if (dictionaryPath == null) {
    // The generated ECDICT file is gitignored; skip clean checkouts.
    return false;
  }
  await tester.binding.setSurfaceSize(const Size(1200, 1000));
  addTearDown(() => tester.binding.setSurfaceSize(null));

  final root =
      '${Directory.current.path}/build/lookup-test-'
      '${DateTime.now().microsecondsSinceEpoch}';
  final client = CoreClient.open(
    dataRoot: root,
    libraryPath: '../build/core/libwordsprout.dylib',
    dictionaryPath: dictionaryPath,
  );
  final state = AppState(client: client);
  final profile = client.createProfile(name: '小满', avatar: '🌱', mode: 'child');
  final group = client.createGroup(profile.id, '英语单词');
  state.profile = profile;
  state.group = group;
  addTearDown(() {
    state.dispose();
    Directory(root).deleteSync(recursive: true);
  });

  await tester.pumpWidget(
    AppScope(
      state: state,
      child: MaterialApp(
        home: CardEditScreen(profile: profile, group: group),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return true;
}

String _fieldText(WidgetTester tester, int index) {
  return tester
      .widget<TextFormField>(find.byType(TextFormField).at(index))
      .controller!
      .text;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('dictionary lookup fills the meaning and phonetic', (
    tester,
  ) async {
    if (!await _pumpEditor(tester)) {
      return;
    }

    await tester.enterText(find.byType(TextFormField).first, '  BANK  ');
    await tester.tap(find.text('查词'));
    await tester.pumpAndSettle();

    expect(find.text('查词：BANK'), findsOneWidget);
    expect(find.text('n. 银行, 堤, 岸'), findsOneWidget);

    await tester.tap(find.text('n. 银行, 堤, 岸'));
    await tester.pumpAndSettle();

    expect(find.widgetWithText(TextFormField, 'n. 银行, 堤, 岸'), findsOneWidget);
    expect(find.widgetWithText(TextFormField, 'bæŋk'), findsOneWidget);
  });

  testWidgets('Chinese reverse lookup fills the word and meaning', (
    tester,
  ) async {
    if (!await _pumpEditor(tester)) {
      return;
    }

    await tester.enterText(find.byType(TextFormField).first, '苹果');
    await tester.tap(find.text('查词'));
    await tester.pumpAndSettle();

    expect(find.text('反查：苹果'), findsOneWidget);
    expect(find.text('n. 苹果, 家伙'), findsOneWidget);

    await tester.tap(find.text('n. 苹果, 家伙'));
    await tester.pumpAndSettle();

    expect(_fieldText(tester, 0), 'apple');
    expect(_fieldText(tester, 1), 'n. 苹果, 家伙');
  });
}
