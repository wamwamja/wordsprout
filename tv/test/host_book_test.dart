import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wordsprout_tv/src/core/app_storage.dart';
import 'package:wordsprout_tv/src/core/batch_store.dart';
import 'package:wordsprout_tv/src/core/host_store.dart';
import 'package:wordsprout_tv/src/core/models.dart';
import 'package:wordsprout_tv/src/core/pending_store.dart';

TvConfig host(
  String id, {
  String name = '爸爸的手机',
  String address = '192.168.1.8',
  int port = 47820,
  int pairedAt = 100,
  int? lastUsedAt,
  int? lastSeenAt,
  bool needsRepair = false,
}) {
  return TvConfig(
    deviceId: 'tv-$id',
    deviceName: '客厅电视',
    desktopDeviceId: id,
    desktopName: name,
    desktopHost: address,
    desktopPort: port,
    deviceToken: 'a' * 64,
    pairedAtMs: pairedAt,
    lastUsedAtMs: lastUsedAt,
    lastSeenAtMs: lastSeenAt,
    needsRepair: needsRepair,
  );
}

Map<String, dynamic> legacyConfig({String? desktopDeviceId}) =>
    <String, dynamic>{
      'device_id': 'tv-legacy',
      'device_name': '客厅电视',
      'desktop_device_id': desktopDeviceId,
      'desktop_name': '旧 Mac',
      'desktop_host': '192.168.1.9',
      'desktop_port': 47820,
      'device_token': 'b' * 64,
      'paired_at': 321,
    };

ReviewEvent reviewEvent(String id) => ReviewEvent(
  eventId: id,
  cardId: 'card-$id',
  itemId: 'item-$id',
  prompt: 'meaning_to_word',
  promptVersion: 1,
  stateVersion: 2,
  schedulerVersion: 'sprout-srs-1',
  rating: 'good',
  reviewedAtMs: 3,
  elapsedMs: 200,
);

void main() {
  test(
    'host book upserts, switches, repairs and removes without losing hosts',
    () {
      final a = host('host-a', name: '爸爸的手机', lastUsedAt: 10);
      final b = host('host-b', name: '妈妈的手机', pairedAt: 20);
      final book = HostBook(hosts: [a, b], activeHostId: 'host-a');

      expect(book.hosts, hasLength(2));
      expect(book.activeHost!.desktopName, '爸爸的手机');
      expect(book.hostById('host-b')!.desktopName, '妈妈的手机');

      final c = host('host-c', name: '客厅 Mac', pairedAt: 30);
      book.upsert(c);
      expect(book.hosts, hasLength(3));
      expect(book.activeHostId, 'host-c');
      expect(book.activeHost!.desktopName, '客厅 Mac');

      book.setActive('host-a', usedAtMs: 50);
      expect(book.activeHostId, 'host-a');
      expect(book.hostById('host-a')!.lastUsedAtMs, 50);

      expect(book.markNeedsRepair('host-c'), isTrue);
      expect(book.hostById('host-c')!.needsRepair, isTrue);
      expect(book.hostById('host-b')!.needsRepair, isFalse);

      // 移除 active 后优先切到健康且最近使用的主机。
      expect(book.remove('host-a'), isTrue);
      expect(book.hosts, hasLength(2));
      expect(book.activeHostId, isNot('host-a'));
      expect(book.hostById('host-a'), isNull);

      final decoded = HostBook.fromJson(
        jsonDecode(jsonEncode(book.toJson())) as Map<String, dynamic>,
      );
      expect(decoded.activeHostId, book.activeHostId);
      expect(decoded.hosts, hasLength(2));
      expect(decoded.hostById('host-c')!.needsRepair, isTrue);
      expect(decoded.toJson()['version'], 1);
    },
  );

  test(
    'host store migrates legacy config.json into a single-host book',
    () async {
      final root = Directory.systemTemp.createTempSync('tv-hosts-migrate-');
      addTearDown(() => root.deleteSync(recursive: true));
      final storage = AppStorage(root);
      await storage.ensure();
      await storage.configFile.writeAsString(
        jsonEncode(legacyConfig(desktopDeviceId: 'desktop-legacy')),
      );

      final store = HostStore(storage);
      final book = await store.load();

      expect(book.hosts, hasLength(1));
      expect(book.activeHostId, 'desktop-legacy');
      expect(book.activeHost!.desktopName, '旧 Mac');
      expect(book.activeHost!.pairedAtMs, 321);
      expect(await storage.hostsFile.exists(), isTrue);
      expect(await storage.configFile.exists(), isFalse);
      expect(store.lastWarning, contains('迁移'));

      final again = await HostStore(storage).load();
      expect(again.hosts, hasLength(1));
      expect(again.activeHostId, 'desktop-legacy');
    },
  );

  test(
    'legacy config without desktop_device_id gets a stable host id',
    () async {
      final root = Directory.systemTemp.createTempSync('tv-hosts-legacy-id-');
      addTearDown(() => root.deleteSync(recursive: true));
      final storage = AppStorage(root);
      await storage.ensure();
      await storage.configFile.writeAsString(jsonEncode(legacyConfig()));

      final store = HostStore(storage);
      final book = await store.load();

      final migrated = book.activeHost!;
      expect(migrated.hostId, 'legacy-192.168.1.9-47820');
      expect(migrated.desktopDeviceId, migrated.hostId);
      expect(store.lastWarning, contains('重新配对'));
    },
  );

  test('corrupt or empty local files degrade to needs pairing', () async {
    final root = Directory.systemTemp.createTempSync('tv-hosts-corrupt-');
    addTearDown(() => root.deleteSync(recursive: true));
    final storage = AppStorage(root);
    await storage.ensure();
    await storage.hostsFile.writeAsString('{not json');

    final corruptStore = HostStore(storage);
    final corrupt = await corruptStore.load();
    expect(corrupt.isEmpty, isTrue);
    expect(corruptStore.lastWarning, isNotNull);

    // 损坏的 hosts.json 仍能从旧 config.json 恢复。
    await storage.configFile.writeAsString(
      jsonEncode(legacyConfig(desktopDeviceId: 'desktop-recovered')),
    );
    final recoveredStore = HostStore(storage);
    final recovered = await recoveredStore.load();
    expect(recovered.hosts, hasLength(1));
    expect(recovered.activeHostId, 'desktop-recovered');
    expect(recoveredStore.lastWarning, contains('恢复'));

    // 空数组且没有旧配置：正常回到配对页，不崩溃。
    await storage.hostsFile.writeAsString(
      '{"version":1,"active_host_id":null,"hosts":[]}',
    );
    final empty = await HostStore(storage).load();
    expect(empty.isEmpty, isTrue);
  });

  test('pairing a new host appends it and makes it active', () async {
    final root = Directory.systemTemp.createTempSync('tv-hosts-pair-');
    addTearDown(() => root.deleteSync(recursive: true));
    final storage = AppStorage(root);
    final store = HostStore(storage);

    final first = await store.savePaired(
      host('host-a', name: '爸爸的手机', pairedAt: 100),
    );
    expect(first.activeHostId, 'host-a');

    final second = await store.savePaired(
      host('host-b', name: '妈妈的手机', pairedAt: 200),
    );
    expect(second.hosts, hasLength(2));
    expect(second.activeHostId, 'host-b');

    // 同一 desktop_device_id 的重新配对替换旧条目，不新增。
    final repaired = await store.savePaired(
      host('host-a', name: '爸爸的新手机', address: '192.168.1.20', pairedAt: 300),
    );
    expect(repaired.hosts, hasLength(2));
    expect(repaired.activeHostId, 'host-a');
    expect(repaired.hostById('host-a')!.desktopName, '爸爸的新手机');
    expect(repaired.hostById('host-a')!.desktopHost, '192.168.1.20');
    expect(repaired.hostById('host-b')!.desktopName, '妈妈的手机');
  });

  test(
    'removing a host deletes its cached batch and pending ratings',
    () async {
      final root = Directory.systemTemp.createTempSync('tv-hosts-remove-');
      addTearDown(() => root.deleteSync(recursive: true));
      final storage = AppStorage(root);
      final store = HostStore(storage);
      await store.savePaired(host('host-a', name: '爸爸的手机'));
      await store.savePaired(host('host-b', name: '妈妈的手机'));

      final pending = PendingStore(storage);
      await pending.append(
        PendingReview(
          hostId: 'host-a',
          leaseId: 'lease-a',
          event: reviewEvent('e1'),
        ),
      );
      await pending.append(
        PendingReview(
          hostId: 'host-b',
          leaseId: 'lease-b',
          event: reviewEvent('e2'),
        ),
      );
      final batchFile = storage.batchFileForHost('host-a');
      await batchFile.parent.create(recursive: true);
      await batchFile.writeAsString('{}');

      final remaining = await store.removeHost('host-a');

      expect(remaining.hosts, hasLength(1));
      expect(remaining.hostById('host-a'), isNull);
      expect(remaining.activeHostId, 'host-b');
      expect(await pending.countForHost('host-a'), 0);
      expect(await pending.countForHost('host-b'), 1);
      expect(await batchFile.exists(), isFalse);
    },
  );

  test(
    'boot migration assigns legacy pending and batch to the active host',
    () async {
      final root = Directory.systemTemp.createTempSync('tv-hosts-boot-');
      addTearDown(() => root.deleteSync(recursive: true));
      final storage = AppStorage(root);
      await storage.ensure();
      await storage.configFile.writeAsString(
        jsonEncode(legacyConfig(desktopDeviceId: 'desktop-boot')),
      );
      await storage.pendingFile.writeAsString(
        jsonEncode({
          'version': 1,
          'events': [
            {'lease_id': 'lease-old', ...reviewEvent('legacy-e1').toJson()},
          ],
        }),
      );
      await storage.legacyBatchFile.parent.create(recursive: true);
      await storage.legacyBatchFile.writeAsString('{}');

      final book = await HostStore(storage).load();
      final hostId = book.activeHostId!;
      expect(hostId, 'desktop-boot');

      final pending = PendingStore(storage);
      expect(await pending.migrateLegacy(hostId), 1);
      expect(await pending.countForHost(hostId), 1);

      final batch = BatchStore(storage, hostId: hostId);
      expect(await batch.migrateLegacy(), isTrue);
      expect(await storage.legacyBatchFile.exists(), isFalse);
      expect(await storage.batchFileForHost(hostId).exists(), isTrue);
    },
  );
}
