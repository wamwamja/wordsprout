import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wordsprout_tv/src/core/app_storage.dart';
import 'package:wordsprout_tv/src/core/models.dart';
import 'package:wordsprout_tv/src/core/pending_store.dart';

ReviewEvent event(String id, String card) => ReviewEvent(
      eventId: id,
      cardId: card,
      itemId: 'item-$id',
      prompt: 'meaning_to_word',
      promptVersion: 100,
      stateVersion: 200,
      schedulerVersion: 'sprout-srs-1',
      rating: 'good',
      reviewedAtMs: 300,
      elapsedMs: 1200,
      recallMs: 8000,
      answerMs: 1100,
    );

void main() {
  test('pending events keep order and deduplicate by event id', () async {
    final root = Directory.systemTemp.createTempSync('tv-pending-');
    addTearDown(() => root.deleteSync(recursive: true));
    final storage = AppStorage(root);
    await storage.ensure();
    final store = PendingStore(storage);

    expect(await store.append(PendingReview(leaseId: 'lease-a', event: event('e1', 'c1'))), isTrue);
    expect(await store.append(PendingReview(leaseId: 'lease-a', event: event('e2', 'c2'))), isTrue);
    expect(await store.append(PendingReview(leaseId: 'lease-a', event: event('e1', 'c1'))), isFalse);
    expect(await store.append(PendingReview(leaseId: 'lease-b', event: event('e3', 'c3'))), isTrue);

    final loaded = await store.load();
    expect(loaded.first.event.recallMs, 8000);
    expect(loaded.first.event.answerMs, 1100);
    expect(loaded.map((item) => item.event.eventId), ['e1', 'e2', 'e3']);
    final grouped = await store.groupedByLease();
    expect(grouped['lease-a']!.map((item) => item.eventId), ['e1', 'e2']);
    expect(grouped['lease-b']!.single.cardId, 'c3');
    expect(await store.cardIdsForLease('lease-a'), {'c1', 'c2'});

    expect(await store.removeEventIds({'e1', 'e3'}), 2);
    expect((await store.load()).single.event.eventId, 'e2');
    await store.clear();
    expect(await store.count(), 0);
  });

  test('pending events are isolated by host', () async {
    final root = Directory.systemTemp.createTempSync('tv-pending-hosts-');
    addTearDown(() => root.deleteSync(recursive: true));
    final storage = AppStorage(root);
    await storage.ensure();
    final store = PendingStore(storage);

    await store.append(
      PendingReview(
        hostId: 'host-a',
        leaseId: 'lease-a',
        event: event('e1', 'c1'),
      ),
    );
    await store.append(
      PendingReview(
        hostId: 'host-a',
        leaseId: 'lease-a',
        event: event('e2', 'c2'),
      ),
    );
    await store.append(
      PendingReview(
        hostId: 'host-b',
        leaseId: 'lease-b',
        event: event('e3', 'c3'),
      ),
    );

    expect((await store.loadForHost('host-a')).length, 2);
    expect((await store.loadForHost('host-b')).single.event.eventId, 'e3');
    expect(await store.countForHost('host-a'), 2);
    expect(await store.countForHost('host-b'), 1);
    final grouped = await store.groupedByLease(hostId: 'host-a');
    expect(grouped.keys, ['lease-a']);
    expect(grouped['lease-a']!.map((item) => item.eventId), ['e1', 'e2']);
    expect(
      await store.cardIdsForLease('lease-a', hostId: 'host-a'),
      {'c1', 'c2'},
    );
    expect(await store.cardIdsForLease('lease-a', hostId: 'host-b'), isEmpty);

    expect(await store.removeForHost('host-a'), 2);
    expect(await store.countForHost('host-a'), 0);
    expect(await store.countForHost('host-b'), 1);
    expect((await store.load()).single.event.eventId, 'e3');
  });

  test('legacy pending entries are assigned to the migrated host', () async {
    final root = Directory.systemTemp.createTempSync('tv-pending-legacy-');
    addTearDown(() => root.deleteSync(recursive: true));
    final storage = AppStorage(root);
    await storage.ensure();
    await storage.pendingFile.writeAsString(
      jsonEncode({
        'version': 1,
        'events': [
          {'lease_id': 'lease-old', ...event('e1', 'c1').toJson()},
          {
            'lease_id': 'lease-old',
            'host_id': 'host-b',
            ...event('e2', 'c2').toJson(),
          },
        ],
      }),
    );
    final store = PendingStore(storage);

    expect(await store.migrateLegacy('host-a'), 1);
    expect(await store.migrateLegacy('host-a'), 0);
    expect(
      (await store.loadForHost('host-a')).single.event.eventId,
      'e1',
    );
    expect(
      (await store.loadForHost('host-b')).single.event.eventId,
      'e2',
    );
  });
}
