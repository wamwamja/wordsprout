import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wordsprout/core/core_client.dart';
import 'package:wordsprout/models/json.dart';
import 'package:wordsprout/services/replication_plan.dart';
import 'package:wordsprout/services/replication_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('rechecks the base of edits made during a download', () {
    SyncJson record(String meaning, String note, String revision) => {
      'table': 'cards',
      'key': ['test'],
      'values': {'meaning_zh': meaning, 'note': note},
      'revision': revision,
      'versions': {'meaning_zh': revision, 'note': revision},
    };
    final remote = {
      'library_id': 'library',
      'epoch': 'epoch',
      'rows': [record('服务端新释义', '原备注', 'current')],
    };
    final sent = record('原释义', '原备注', 'sent');
    final revised = record('本机新释义', '本机新备注', 'later');
    final batch = buildSyncBatch(followupBaseline(remote, [sent]), [
      revised,
    ], mode: 'offline');
    final change = syncRows(batch['changes']).single;
    expect(change['base'], {'meaning_zh': 'stale', 'note': 'current'});
  });

  test('join additions follow the actual merge in both directions', () {
    SyncJson card(String id, {bool deleted = false}) => {
      'table': 'cards',
      'key': [id],
      'values': {'term': id},
      if (deleted) 'deleted': true,
    };
    final local = [card('local'), card('mapped'), card('deleted')];
    final remote = {
      'seq': 1,
      'rows': [card('server'), card('same'), card('deleted', deleted: true)],
    };
    final mapped = remapSyncRows(local, {'mapped': 'same'});
    final preview = syncJoinAdditions(remote, mapped, preferLocal: false);
    expect(preview.uploads.map(rowId), ['cards|local']);
    expect(preview.downloads.map(rowId), ['cards|server']);

    final restore = syncJoinAdditions(remote, mapped, preferLocal: true);
    expect(restore.uploads.map(rowId), ['cards|local', 'cards|deleted']);
    expect(restore.downloads.map(rowId), ['cards|server']);
    final batch = buildSyncBatch(
      remote,
      mapped,
      mode: syncJoinMode(remote),
      preferLocal: true,
    );
    expect(
      syncRows(batch['changes']).where((row) => row['create'] == true),
      restore.uploads,
    );
  });

  test('stale or missing conflict choices cannot resolve a new batch', () {
    final batch = {
      'op_id': 'next-batch',
      'changes': [
        {
          'table': 'cards',
          'key': ['example'],
          'base': {'meaning_zh': 'v1'},
          'values': {'meaning_zh': '本机释义'},
        },
      ],
    };
    final conflict = {
      'table': 'cards',
      'key': ['example'],
      'reason': 'field_changed',
      'unit': 'meaning_zh',
      'current': {
        'versions': {'meaning_zh': 'v2'},
      },
    };
    expect(
      () => resolveSyncBatch(
        batch,
        [conflict],
        {syncConflictKey('previous-batch', conflict): true},
      ),
      throwsFormatException,
    );
    expect(
      () => resolveSyncBatch(batch, [conflict], {}),
      throwsFormatException,
    );
    final resolved = resolveSyncBatch(
      batch,
      [conflict],
      {syncConflictKey('next-batch', conflict): true},
    );
    expect(syncRows(resolved['changes']).single['base'], {'meaning_zh': 'v2'});
  });

  final executable =
      Platform.environment['WORDSPROUT_REPLICATION_SERVER_BINARY'];
  final library = Platform.environment['WORDSPROUT_CORE_LIB'];

  test(
    'App sync pairs, joins, merges offline edits and resolves real conflicts',
    () async {
      final previousOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = previousOverrides);
      final directory = await Directory.systemTemp.createTemp(
        'wordsprout-flutter-sync-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = socket.port;
      await socket.close();

      const channel = MethodChannel('wordsprout/platform');
      final secrets = <String, String>{};
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            final args = asMapOrNull(call.arguments) ?? {};
            return switch (call.method) {
              'keychainSave' => (secrets[asString(args['account'])] = asString(
                args['value'],
              )).isNotEmpty,
              'keychainRead' => secrets[args['account']],
              'discoverSyncHosts' => <Object?>[],
              _ => null,
            };
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );

      final serverDir = '${directory.path}/server';
      final endpointFile = File('$serverDir/endpoint.json');
      Future<Process> startServer() async {
        final process = await Process.start(executable!, [
          'serve',
          '-data',
          serverDir,
          '-port',
          '$port',
        ]);
        unawaited(process.stdout.drain<void>());
        unawaited(process.stderr.drain<void>());
        for (var retry = 0; retry < 100; retry++) {
          if (await endpointFile.exists()) return process;
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }
        process.kill();
        fail('Test service did not start');
      }

      var process = await startServer();
      addTearDown(() async {
        process.kill();
        await process.exitCode;
      });
      final a = CoreClient.open(
        dataRoot: '${directory.path}/a',
        libraryPath: library,
      );
      final b = CoreClient.open(
        dataRoot: '${directory.path}/b',
        libraryPath: library,
      );
      addTearDown(() {
        a.close();
        b.close();
      });
      final mac = ReplicationService(() => a, () async {});
      final phone = ReplicationService(() => b, () async {});
      addTearDown(() {
        mac.dispose();
        phone.dispose();
      });

      Future<String> pairCode() async {
        final reply = await Process.run(executable!, [
          'pair-code',
          '-data',
          serverDir,
        ]);
        expect(reply.exitCode, 0);
        return asString(asMap(jsonDecode(reply.stdout as String))['code']);
      }

      SyncJson addProfile(CoreClient client) {
        final profile = asMap(client.call('profiles.create', {'name': '家庭'}));
        return asMap(
          client.call('groups.create', {
            'profile_id': profile['id'],
            'name': '水果',
          }),
        );
      }

      SyncJson save(
        CoreClient client,
        SyncJson group, {
        String? id,
        String? image,
        required String term,
        required String label,
        String note = '',
      }) {
        return asMap(
          client.call(id == null ? 'cards.add' : 'cards.update', {
            'profile_id': group['profile_id'],
            'group_id': group['id'],
            if (id != null) 'card_id': id,
            if (id != null) 'keep_existing_image': true,
            if (image != null) 'image_source_path': image,
            'term': term,
            'meaning_zh': label,
            'note': note,
          }),
        );
      }

      final group = addProfile(a);
      final image = File('${directory.path}/fig.png');
      await image.writeAsBytes(
        base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aGioAAAAASUVORK5CYII=',
        ),
      );
      final fig = save(a, group, term: 'fig', label: '无花果', image: image.path);
      final original = asString(fig['id']);
      final address = '127.0.0.1:$port';
      final code = await pairCode();
      final wrongKey =
          '${code.startsWith('0') ? '1' : '0'}${code.substring(1)}';
      await expectLater(
        mac.previewWithCode(wrongKey, address, 'Test Mac'),
        throwsA(isA<HandshakeException>()),
      );
      final previewA = await mac.previewWithCode(
        code.toLowerCase(),
        address,
        'Test Mac',
      );
      await mac.join(previewA, mapNames: false, preferLocal: false);
      expect(mac.connected, isTrue, reason: mac.error);

      final ownGroup = addProfile(b);
      save(b, ownGroup, term: 'apple', label: '苹果');
      final previewB = await phone.previewWithCode(
        await pairCode(),
        address,
        'Test Android',
      );
      expect(asList(previewB['suggestions']), hasLength(2));
      await phone.join(previewB, mapNames: true, preferLocal: false);
      expect(phone.connected, isTrue, reason: phone.error);
      expect(b.listProfiles(), hasLength(1));
      final copied = asMap(
        b.call('cards.get', {
          'profile_id': group['profile_id'],
          'card_id': original,
        }),
      );
      expect(copied['image_missing'], isFalse);
      expect(
        File(asString(copied['image_absolute_path'])).existsSync(),
        isTrue,
      );
      await mac.sync();
      expect(
        asList(a.call('cards.list', {'profile_id': group['profile_id']})),
        hasLength(2),
      );

      save(a, group, id: original, term: 'fig', label: '鲜无花果');
      save(b, group, id: original, term: 'fig', label: '无花果', note: '周五');
      await mac.sync();
      await phone.sync();
      expect(phone.conflicts, isEmpty);
      await mac.sync();
      final got = asMap(
        a.call('cards.get', {
          'profile_id': group['profile_id'],
          'card_id': original,
        }),
      );
      expect(got['meaning_zh'], '鲜无花果');
      expect(got['note'], '周五');

      save(a, group, id: original, term: 'fig', label: '服务端编辑', note: '周五');
      save(b, group, id: original, term: 'fig', label: '本机编辑', note: '周五');
      await mac.sync();
      await phone.sync();
      expect(phone.conflicts.single['unit'], 'meaning_zh', reason: phone.error);
      await phone.resolve({phone.conflictKey(phone.conflicts.single): true});
      expect(phone.conflicts, isEmpty, reason: phone.error);
      await mac.sync();
      expect(
        asMap(
          a.call('cards.get', {
            'profile_id': group['profile_id'],
            'card_id': original,
          }),
        )['meaning_zh'],
        '本机编辑',
      );

      process.kill();
      await process.exitCode;
      save(b, group, id: original, term: 'fig', label: '本机编辑', note: '断网时编辑');
      final owner = asString(group['profile_id']);
      final scope = asString(group['id']);
      final plan = b.buildSession(owner, scope);
      final question = b.reveal(plan.sessionId, plan.current.itemId);
      b.submit(
        plan.sessionId,
        question.itemId,
        syncId(),
        'good',
        recallMs: 8000,
        answerMs: 2000,
      );
      b.abandonSession(plan.sessionId);
      await phone.sync();
      expect(phone.pendingCount, greaterThan(0));
      process = await startServer();
      await phone.sync();
      expect(phone.pendingCount, 0, reason: phone.error);
      await mac.sync();
      expect(
        asMap(
          a.call('cards.get', {
            'profile_id': group['profile_id'],
            'card_id': original,
          }),
        )['note'],
        '断网时编辑',
      );
      final report = a.studyStats(owner, scope);
      final day = asMap(asMap(report['days']).values.single);
      expect(day['timed'], 1);
      expect(day['recall_ms'], 8000);
      expect(day['answer_ms'], 2000);
    },
    skip: executable == null || library == null,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
