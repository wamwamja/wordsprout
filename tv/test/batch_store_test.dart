import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wordsprout_tv/src/core/app_storage.dart';
import 'package:wordsprout_tv/src/core/batch_store.dart';
import 'package:wordsprout_tv/src/core/models.dart';

TvCard card(String id) => TvCard(
      itemId: 'item-$id',
      cardId: id,
      term: 'term-$id',
      reading: 'r',
      meaningZh: '释义',
      imageEmoji: '🐧',
      prompt: 'meaning_to_word',
      promptVersion: 10,
      stateVersion: 20,
      schedulerVersion: 'sprout-srs-1',
      state: 'review',
      dueAtMs: 30,
      image: null,
      audio: null,
    );

CachedBatch cached() => CachedBatch(
      lease: const LeaseRef(id: 'lease-1', expiresAtMs: 999999),
      profile: const Profile(id: 'p', name: '小满', avatar: '🌱', mode: 'child'),
      group: const GroupRef(id: 'g', name: '英语单词'),
      batch: BatchPayload(
        batchId: 'b1',
        dueCount: 2,
        newCount: 0,
        cards: [card('c1'), card('c2')],
      ),
      savedAtMs: 123,
      ratedCardIds: const <String>{},
    );

void main() {
  test('batch cache round trips and markRated persists progress', () async {
    final root = Directory.systemTemp.createTempSync('tv-batch-');
    addTearDown(() => root.deleteSync(recursive: true));
    final storage = AppStorage(root);
    await storage.ensure();
    final store = BatchStore(storage);

    await store.save(cached());
    final loaded = await store.load();
    expect(loaded, isNotNull);
    expect(loaded!.batch.cards, hasLength(2));
    expect(loaded.profile.name, '小满');
    expect(await store.remainingCount(), 2);

    final updated = await store.markRated('c1');
    expect(updated!.ratedCardIds, {'c1'});
    expect(await store.remainingCount(), 1);

    await store.clear();
    expect(await store.load(), isNull);
  });

  test('batch cache is isolated per host with a legacy path fallback', () async {
    final root = Directory.systemTemp.createTempSync('tv-batch-hosts-');
    addTearDown(() => root.deleteSync(recursive: true));
    final storage = AppStorage(root);
    await storage.ensure();
    final hostA = BatchStore(storage, hostId: 'host-a');
    final hostB = BatchStore(storage, hostId: 'host-b');

    await hostA.save(cached());
    expect(await hostA.load(), isNotNull);
    expect(await hostB.load(), isNull);
    expect(
      storage.batchFileForHost('host-a').path,
      contains('cache/hosts/host-a/batch.json'),
    );
    expect(
      storage.batchFileForHost('..').path,
      endsWith('cache/hosts/host/batch.json'),
    );
    expect(await storage.batchFileForHost('host-a').exists(), isTrue);
    expect(await storage.legacyBatchFile.exists(), isFalse);

    // 旧版 cache/batch.json 仍能被主机批次读取（测试/旧数据回退）。
    await storage.legacyBatchFile.parent.create(recursive: true);
    await storage.legacyBatchFile.writeAsString(
      jsonEncode(cached().toJson()),
    );
    final fallback = await hostB.load();
    expect(fallback, isNotNull);
    expect(fallback!.lease.id, 'lease-1');
    expect(await storage.batchFileForHost('host-b').exists(), isFalse);

    // 启动迁移：旧文件移动到 host-b 的批次路径并删除旧文件。
    expect(await hostB.migrateLegacy(), isTrue);
    expect(await storage.batchFileForHost('host-b').exists(), isTrue);
    expect(await storage.legacyBatchFile.exists(), isFalse);
    expect(await hostB.load(), isNotNull);
    expect(await hostB.migrateLegacy(), isFalse);
  });

  test('a host path takes precedence over stale legacy data', () async {
    final root = Directory.systemTemp.createTempSync('tv-batch-precedence-');
    addTearDown(() => root.deleteSync(recursive: true));
    final storage = AppStorage(root);
    await storage.ensure();
    final store = BatchStore(storage, hostId: 'host-a');
    await store.save(cached());
    await storage.legacyBatchFile.writeAsString(
      jsonEncode(cached().toJson()),
    );

    expect(await store.load(), isNotNull);
    expect(await store.migrateLegacy(), isFalse);
    expect(await storage.legacyBatchFile.exists(), isFalse);
    expect(await storage.batchFileForHost('host-a').exists(), isTrue);
  });
}
