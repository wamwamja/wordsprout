import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wordsprout/core/core_client.dart';
import 'package:wordsprout/models/models.dart';
import 'package:wordsprout/screens/garden_screen.dart';
import 'package:wordsprout/state/app_state.dart';
import 'package:wordsprout/theme/theme.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('tapping a card without a recording uses the local voice',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final calls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('wordsprout/platform'),
            (call) async {
      calls.add(call.method);
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('wordsprout/platform'), null);
    });

    final root = '${Directory.current.path}/build/garden-audio-'
        '${DateTime.now().microsecondsSinceEpoch}';
    final client = CoreClient.open(
      dataRoot: root,
      libraryPath: '../build/core/libwordsprout.dylib',
    );
    try {
      final profile =
          client.createProfile(name: '小满', avatar: '🌱', mode: 'child');
      final group = client.createGroup(profile.id, '英语单词');
      client.addCard(
        profile.id,
        CardDraft(groupId: group.id, term: 'penguin', meaningZh: '企鹅'),
      );
      final state = AppState(client: client);
      state.profile = client.getProfile(profile.id);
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

      await tester.tap(find.text('penguin').first);
      await tester.pumpAndSettle();

      expect(calls, contains('speak'));
    } finally {
      client.close();
      Directory(root).deleteSync(recursive: true);
    }
  });
}
