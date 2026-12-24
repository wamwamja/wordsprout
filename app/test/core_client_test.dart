import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wordsprout/core/core_client.dart';
import 'package:wordsprout/models/models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Dart FFI client runs the first-run flow against the C ABI', () {
    final root = Directory.current.path +
        '/build/ffi-test-' +
        DateTime.now().microsecondsSinceEpoch.toString();
    final client = CoreClient.open(
      dataRoot: root,
      libraryPath: '../build/core/libwordsprout.dylib',
    );
    try {
      final info = client.appInfo();
      expect(info.dataRoot, root);
      expect(info.localDate, isNotEmpty);

      final profile = client.createProfile(
        name: '小满',
        avatar: '🌱',
        mode: 'child',
      );
      expect(profile.name, '小满');
      expect(profile.isChild, isTrue);

      final group = client.createGroup(profile.id, '英语单词');
      expect(group.name, '英语单词');

      final card = client.addCard(
        profile.id,
        CardDraft(
          groupId: group.id,
          term: 'penguin',
          meaningZh: '企鹅',
          example: 'The penguin can swim.',
        ),
      );
      expect(card.term, 'penguin');
      expect(card.usable, isTrue);
      expect(card.prompt, 'meaning_to_word');

      final duplicate = client.addCard(
        profile.id,
        CardDraft(groupId: group.id, term: 'Penguin', meaningZh: '企鹅'),
      );
      fail('duplicate should throw, got ${duplicate.id}');
    } on CoreException catch (error) {
      expect(error.isDuplicate, isTrue);
      expect(error.detail, isNotEmpty);
    }

    try {
      final profiles = client.listProfiles();
      expect(profiles, hasLength(1));
      final profile = profiles.first.profile;
      final groups = client.listGroups(profile.id);
      expect(groups, hasLength(1));
      final group = groups.first.group;

      final home = client.home(profile.id, group.id);
      expect(home.availableNewCount, 1);
      expect(home.batchSize, 1);

      final plan = client.buildSession(profile.id, group.id);
      expect(plan.totalStart, 1);
      expect(plan.current.card.term, 'penguin');
      final revealed = client.reveal(plan.sessionId, plan.current.itemId);
      expect(revealed.card.term, 'penguin');

      final outcome = client.submit(
        plan.sessionId,
        plan.current.itemId,
        newUuid(),
        'good',
      );
      expect(outcome.completed, isTrue);
      expect(outcome.log.stateAfter, 'learning');

      final cards = client.listCards(profile.id, groupId: group.id);
      expect(cards, hasLength(1));
      expect(cards.first.state.state, 'learning');

      final garden = client.gardenSummary(profile.id);
      expect(garden.totalCount, 1);

      // v1.2 dictation is available from the C ABI and does not mutate the
      // learning state that was just persisted above.
      final available = client.dictation(profile.id, group.id, 0);
      expect(available.availableCount, 1);
      expect(available.cards, isEmpty);
      final round = client.dictation(profile.id, group.id, 3);
      expect(round.cards, hasLength(1));
      expect(round.cards.single.term, 'penguin');
      expect(client.getCard(profile.id, round.cards.single.id).state.state,
          'learning');

      final initialSync = client.syncStatus();
      expect(initialSync.enabled, isFalse);
      final sync = client.configureSync(
        enabled: true,
        port: 48123,
        profileId: profile.id,
        groupId: group.id,
      );
      expect(sync.enabled, isTrue);
      expect(sync.running, isTrue);
      expect(sync.groupId, group.id);
      final disabled = client.configureSync(enabled: false);
      expect(disabled.enabled, isFalse);
      expect(disabled.running, isFalse);

      final dictionaryPath = CoreClient.defaultDictionaryPath();
      final lookup = client.lookupWord('  BANK ');
      expect(lookup.available, dictionaryPath != null);
      if (dictionaryPath != null) {
        expect(lookup.query, 'BANK');
        expect(lookup.entries, isNotEmpty);
        final reverse = client.lookupWord('苹果');
        expect(reverse.isReverse, isTrue);
        expect(reverse.query, '苹果');
      }

      final snapshot = client.createSnapshot();
      expect(File(snapshot.path).existsSync(), isTrue);
      expect(client.listSnapshots(), isNotEmpty);
    } finally {
      client.close();
    }

    final reopened = CoreClient.open(
      dataRoot: root,
      libraryPath: '../build/core/libwordsprout.dylib',
    );
    try {
      final profiles = reopened.listProfiles();
      expect(profiles, hasLength(1));
      final cards = reopened.listCards(profiles.first.profile.id);
      expect(cards, hasLength(1));
      expect(cards.first.term, 'penguin');
      expect(cards.first.state.state, 'learning');
    } finally {
      reopened.close();
      Directory(root).deleteSync(recursive: true);
    }
  });

  test('a damaged database stays open and can restore a snapshot', () {
    final root = Directory.current.path +
        '/build/ffi-recovery-' +
        DateTime.now().microsecondsSinceEpoch.toString();
    const library = '../build/core/libwordsprout.dylib';

    final client = CoreClient.open(dataRoot: root, libraryPath: library);
    late String snapshotPath;
    late String generation;
    try {
      final info = client.appInfo();
      expect(info.degraded, isFalse);
      generation = info.generation;
      final profile =
          client.createProfile(name: '小满', avatar: '🌱', mode: 'child');
      final group = client.createGroup(profile.id, '英语单词');
      client.addCard(
        profile.id,
        CardDraft(groupId: group.id, term: 'penguin', meaningZh: '企鹅'),
      );
      snapshotPath = client.createSnapshot().path;
    } finally {
      client.close();
    }

    final db = File('$root/data/$generation/wordsprout.db');
    db.writeAsStringSync('this is not a sqlite database');
    for (final suffix in ['-wal', '-shm']) {
      final sidecar = File('${db.path}$suffix');
      if (sidecar.existsSync()) {
        sidecar.deleteSync();
      }
    }

    final broken = CoreClient.open(dataRoot: root, libraryPath: library);
    try {
      final info = broken.appInfo();
      expect(info.degraded, isTrue);
      expect(info.recoveryReason, isNotEmpty);
      expect(broken.listSnapshots(), isNotEmpty);
      // Other commands are refused instead of hitting a null connection.
      expect(() => broken.listProfiles(), throwsA(isA<CoreException>()));

      broken.restoreSnapshot(snapshotPath);
      expect(broken.appInfo().degraded, isFalse);
      final profiles = broken.listProfiles();
      expect(profiles, hasLength(1));
      final cards = broken.listCards(profiles.first.profile.id);
      expect(cards, hasLength(1));
      expect(cards.first.term, 'penguin');
    } finally {
      broken.close();
      Directory(root).deleteSync(recursive: true);
    }
  });

  test('backup export, preflight and restore run on a worker isolate',
      () async {
    final root = Directory.current.path +
        '/build/ffi-backup-bg-' +
        DateTime.now().microsecondsSinceEpoch.toString();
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

      final zipPath = '$root/backup.zip';
      final exported = await client.exportBackupInBackground(zipPath);
      expect(exported.valid, isTrue);
      expect(File(zipPath).existsSync(), isTrue);

      final preflight = await client.preflightBackupInBackground(zipPath);
      expect(preflight.valid, isTrue);
      expect(preflight.cardCount, 1);
      expect(preflight.missingCards, isEmpty);

      final restored = await client.restoreBackupInBackground(zipPath);
      expect(restored.valid, isTrue);
      expect(client.listProfiles(), hasLength(1));
    } finally {
      client.close();
      Directory(root).deleteSync(recursive: true);
    }
  });
}
