import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wordsprout/core/core_client.dart';
import 'package:wordsprout/screens/garden_screen.dart';
import 'package:wordsprout/state/app_state.dart';
import 'package:wordsprout/theme/theme.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('an empty learner garden offers a record button', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final root = '${Directory.current.path}/build/garden-empty-'
        '${DateTime.now().microsecondsSinceEpoch}';
    final client = CoreClient.open(
      dataRoot: root,
      libraryPath: '../build/core/libwordsprout.dylib',
    );
    try {
      final profile =
          client.createProfile(name: '小满', avatar: '🌱', mode: 'child');
      final group = client.createGroup(profile.id, '英语单词');
      final state = AppState(client: client);
      state.profile = profile;
      state.group = group;
      state.groups = client.listGroups(profile.id);

      await tester.pumpWidget(
        AppScope(
          state: state,
          child: MaterialApp(
            theme: buildSproutTheme(),
            home: const GardenScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('花园还是空的'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, '记一个'), findsOneWidget);
    } finally {
      client.close();
      Directory(root).deleteSync(recursive: true);
    }
  });
}
