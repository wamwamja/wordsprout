import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wordsprout/core/core_client.dart';
import 'package:wordsprout/state/app_state.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('archiving the current group falls back to another usable group',
      () async {
    final root = '${Directory.current.path}/build/app-state-'
        '${DateTime.now().microsecondsSinceEpoch}';
    final client = CoreClient.open(
      dataRoot: root,
      libraryPath: '../build/core/libwordsprout.dylib',
    );
    try {
      final profile =
          client.createProfile(name: '小满', avatar: '🌱', mode: 'child');
      final pictureBook = client.createGroup(profile.id, '绘本');
      final textbook = client.createGroup(profile.id, '课本');
      client.setActiveGroup(profile.id, textbook.id);

      final state = AppState(client: client);
      await state.bootstrap();
      expect(state.phase, AppPhase.home);
      expect(state.group?.id, textbook.id);

      client.archiveGroup(profile.id, textbook.id);
      await state.refreshAll();

      // The core moves active_group_id to the remaining group; the shell must
      // follow it instead of showing "create a group" (product design 6.6).
      expect(state.group, isNotNull);
      expect(state.group?.id, pictureBook.id);
      expect(state.profile?.activeGroupId, pictureBook.id);
      expect(state.home, isNotNull);
    } finally {
      client.close();
      Directory(root).deleteSync(recursive: true);
    }
  });

  test('switching back to a profile restores its last used group', () async {
    final root = '${Directory.current.path}/build/app-state-switch-'
        '${DateTime.now().microsecondsSinceEpoch}';
    final client = CoreClient.open(
      dataRoot: root,
      libraryPath: '../build/core/libwordsprout.dylib',
    );
    try {
      final mom = client.createProfile(name: '小满', avatar: '🌱', mode: 'child');
      final kid = client.createProfile(name: '小禾', avatar: '🌿', mode: 'child');
      final first = client.createGroup(mom.id, '绘本');
      final second = client.createGroup(mom.id, '课本');
      client.createGroup(kid.id, '英语单词');

      final state = AppState(client: client);
      await state.bootstrap();
      expect(state.phase, AppPhase.profiles);

      await state.selectProfile(mom);
      await state.switchGroup(second);
      expect(state.group?.id, second.id);

      await state.selectProfile(kid);
      expect(state.profile?.id, kid.id);

      await state.selectProfile(mom);
      expect(state.group?.id, second.id);
      expect(state.group?.id, isNot(first.id));
    } finally {
      client.close();
      Directory(root).deleteSync(recursive: true);
    }
  });
}
