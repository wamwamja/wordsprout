import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wordsprout/app.dart';
import 'package:wordsprout/core/core_client.dart';
import 'package:wordsprout/state/app_state.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('home sharing icon pauses and resumes TV sharing', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1400, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final root = '${Directory.current.path}/build/v161-sharing-'
        '${DateTime.now().microsecondsSinceEpoch}';
    final client = CoreClient.open(
      dataRoot: root,
      libraryPath: '../build/core/libwordsprout.dylib',
    );
    addTearDown(() {
      client.close();
      Directory(root).deleteSync(recursive: true);
    });
    final profile = client.createProfile(
        name: '小满', avatar: '🌱', mode: 'child');
    final group = client.createGroup(profile.id, '英语单词');
    client.configureSync(
      enabled: true,
      port: 48996,
      profileId: profile.id,
      groupId: group.id,
    );
    final state = AppState(client: client);
    await state.bootstrap();
    expect(state.phase, AppPhase.home);
    expect(state.sync?.enabled, true);
    expect(state.sync?.running, true);

    await tester.pumpWidget(WordSproutApp(state: state));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.connected_tv_rounded), findsOneWidget);

    await tester.tap(find.byIcon(Icons.connected_tv_rounded));
    await tester.pumpAndSettle();
    expect(state.sync?.enabled, true);
    expect(state.sync?.paused, true);
    expect(find.byIcon(Icons.tv_off_rounded), findsOneWidget);

    await tester.tap(find.byIcon(Icons.tv_off_rounded));
    await tester.pumpAndSettle();
    expect(state.sync?.paused, false);
    expect(find.byIcon(Icons.connected_tv_rounded), findsOneWidget);

    // The compact header keeps the same toggle and must not overflow at 360 dp.
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.connected_tv_rounded), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('restore warning can be dismissed permanently', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1400, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final root = '${Directory.current.path}/build/v161-warning-'
        '${DateTime.now().microsecondsSinceEpoch}';
    final client = CoreClient.open(
      dataRoot: root,
      libraryPath: '../build/core/libwordsprout.dylib',
    );
    addTearDown(() {
      client.close();
      Directory(root).deleteSync(recursive: true);
    });
    final profile = client.createProfile(
        name: '小满', avatar: '🌱', mode: 'child');
    client.createGroup(profile.id, '英语单词');
    final state = AppState(client: client);
    await state.bootstrap();
    state.notice = '已从备份恢复副本';
    state.info = state.info!.copyWith(lastWarning: '已从备份恢复副本');
    await tester.pumpWidget(WordSproutApp(state: state));
    await tester.pumpAndSettle();
    expect(find.text('已从备份恢复副本'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pumpAndSettle();
    expect(find.text('已从备份恢复副本'), findsNothing);
    expect(state.notice, isNull);
    expect(state.info!.lastWarning, isEmpty);
  });
}
