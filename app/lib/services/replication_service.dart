import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/widgets.dart';

import '../core/core_client.dart';
import '../models/json.dart';
import 'platform_service.dart';
import 'replication_plan.dart';
import 'replication_transport.dart';

const _secretAccount = 'library-replication-v1';

class ReplicationService extends ChangeNotifier with WidgetsBindingObserver {
  ReplicationService(this._core, this._onApplied);

  final CoreClient Function() _core;
  final Future<void> Function() _onApplied;
  SyncJson? _connection;
  SyncJson? _joining;
  Timer? _timer;
  bool _disposed = false;
  bool _foreground = true;
  bool _started = false;
  int _editors = 0;
  String _pendingOperation = '';
  bool _offline = false;
  bool busy = false;
  String? error;
  bool connected = false;
  bool joining = false;
  List<SyncJson> conflicts = [];
  Map<String, SyncJson> pendingChanges = {};
  DateTime? lastSync;
  int pendingCount = 0;
  bool get editing => _editors != 0;
  bool get offline => _offline;
  bool get canPreview => _joining != null;
  String get address => asString((_connection ?? _joining)?['address']);
  SyncConflictKey conflictKey(SyncJson conflict) =>
      syncConflictKey(_pendingOperation, conflict);

  Future<void> start() async {
    if (_started || _disposed) return;
    _started = true;
    WidgetsBinding.instance.addObserver(this);
    _timer = Timer.periodic(const Duration(seconds: 18), (_) {
      if (_foreground && (connected || joining)) unawaited(sync());
    });
    try {
      final saved = await PlatformService.readSecret(_secretAccount);
      if (_disposed) return;
      if (saved != null && saved.isNotEmpty) {
        _connection = asMap(jsonDecode(saved));
        _readStatus(_capture());
        if (connected || joining) unawaited(sync());
      }
    } catch (failure) {
      _error(failure);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (_foreground && (connected || joining)) unawaited(sync());
  }

  void beginEditing() => _editors++;

  void endEditing() {
    if (_editors > 0) _editors--;
    if (!editing && connected && _foreground) unawaited(sync());
  }

  SyncJson _capture() => asMap(_core().call('replication.capture'));
  SyncJson _state(SyncJson capture) => asMap(capture['state']);

  void _readStatus(SyncJson capture) {
    final state = _state(capture);
    final pending = asMapOrNull(state['pending']);
    bool matches(dynamic candidate) {
      final base = asMapOrNull(candidate);
      return base != null &&
          _connection != null &&
          base['library_id'] == _connection!['library_id'] &&
          base['epoch'] == _connection!['epoch'];
    }

    connected = matches(state['base']);
    joining = !connected && matches(pending?['base']);
    conflicts = syncRows(state['conflicts']);
    final batch = asMapOrNull(pending?['batch']);
    _pendingOperation = asString(batch?['op_id']);
    final changes = syncRows(batch?['changes']);
    pendingChanges = rowIndex(changes);
    pendingCount = changes.length;
    if (!connected) {
      lastSync = null;
    } else if (state['last_sync'] case final int timestamp) {
      final saved = DateTime.fromMillisecondsSinceEpoch(timestamp);
      if (lastSync == null || saved.isAfter(lastSync!)) lastSync = saved;
    }
    _notify();
  }

  void _commit(SyncJson capture, SyncJson state, {List<SyncJson>? rows}) {
    if (_disposed) throw StateError('同步页面已关闭。');
    _core().call('replication.commit', {
      'expected': capture['digest'],
      'state': state,
      if (rows != null) 'rows': rows,
    });
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void _error(Object failure) {
    _offline = failure is SocketException || failure is TimeoutException;
    if (_offline) {
      error = '暂时连不上词库同步服务器。连接恢复后会自动重试。';
    } else if (failure is HandshakeException) {
      error = '无法验证词库同步服务器的 HTTPS 证书，请核对服务器地址。';
    } else {
      error = failure.toString().replaceFirst('FormatException: ', '');
    }
    _notify();
  }

  Future<SyncJson> preview(
    String invitation,
    String host,
    String deviceName,
  ) async {
    final invite = asMap(jsonDecode(invitation.trim()));
    if (invite['protocol'] != 1 ||
        asInt(invite['expires_at']) <= DateTime.now().millisecondsSinceEpoch) {
      throw const FormatException('邀请已过期或版本不兼容，请重新生成。');
    }
    final address = windowsEndpoint(
      host.isEmpty ? asString(invite['address']) : host,
    );
    final connection = <String, dynamic>{
      'address': address,
      'server_id': invite['server_id'],
      'library_id': invite['library_id'],
      'spki_sha256': invite['spki_sha256'],
    };
    final transport = SyncTransport(connection);
    try {
      final response = await transport.json(
        'POST',
        '/pair',
        code: 201,
        data: {
          'server_id': invite['server_id'],
          'library_id': invite['library_id'],
          'code': invite['code'],
          'expires_at': invite['expires_at'],
          'device_name': deviceName.trim().isEmpty ? '词芽' : deviceName,
        },
      );
      if (response['protocol'] != 1 ||
          response['server_id'] != connection['server_id'] ||
          response['library_id'] != connection['library_id'] ||
          asString(response['device_token']).isEmpty) {
        throw const FormatException('配对服务与邀请信息不一致。');
      }
      _joining = {...connection, ...response};
      return await refreshPreview();
    } finally {
      transport.close();
    }
  }

  Future<SyncJson> previewWithCode(
    String input,
    String host,
    String deviceName,
  ) async {
    final code = normalizePairCode(input);
    final address = windowsEndpoint(host);
    final transport = SyncTransport({
      'address': address,
    }, pairingPrefix: code.substring(0, 12));
    try {
      final response = await transport.json(
        'POST',
        '/pair-code',
        code: 201,
        data: {
          'code': code.substring(12),
          'device_name': deviceName.trim().isEmpty ? '词芽' : deviceName,
        },
      );
      final pin = transport.authenticatedPin;
      if (response['protocol'] != 1 ||
          pin == null ||
          [
            'device_token',
            'device_id',
            'server_id',
            'library_id',
            'epoch',
          ].any((field) => asString(response[field]).isEmpty)) {
        throw const FormatException('配对服务返回了无效的凭据。');
      }
      _joining = {'address': address, 'spki_sha256': pin, ...response};
      return await refreshPreview();
    } finally {
      transport.close();
    }
  }

  Future<SyncJson> refreshPreview() async {
    final connection = _joining;
    if (connection == null) throw const FormatException('请先与词库同步服务器配对。');
    final transport = SyncTransport(connection);
    try {
      final remote = await _snapshot(transport);
      final local = _capture();
      final mappings = suggestMappings(
        syncRows(local['rows']),
        syncRows(remote['rows']),
      );
      return {'remote': remote, 'local': local, ...mappings};
    } finally {
      transport.close();
    }
  }

  Future<void> join(
    SyncJson preview, {
    required bool mapNames,
    required bool preferLocal,
  }) async {
    final connection = _joining;
    if (busy || connection == null) return;
    busy = true;
    error = null;
    _offline = false;
    final previous = _connection;
    var storedNewSecret = false;
    var committed = false;
    _notify();
    try {
      final local = asMap(preview['local']);
      final remote = asMap(preview['remote']);
      final mapping = mapNames ? asMap(preview['ids']) : <String, dynamic>{};
      final rows = syncRows(local['rows']);
      final mapped = remapSyncRows(rows, mapping);
      final batch = buildSyncBatch(
        remote,
        mapped,
        mode: syncJoinMode(remote),
        preferLocal: preferLocal,
      );
      await _cacheUploads(local, batch, rows);
      final transport = SyncTransport(connection);
      try {
        final now = await _snapshot(transport);
        if (now['seq'] != remote['seq']) {
          throw const FormatException('服务端词库刚刚变化，请刷新合并预览再确认。');
        }
      } finally {
        transport.close();
      }
      if (!await PlatformService.saveSecret(
        _secretAccount,
        jsonEncode(connection),
      )) {
        throw const FormatException('无法安全保存配对凭据。');
      }
      storedNewSecret = true;
      _commit(local, {
        'pending': _pending(remote, rows, batch, mapping: mapping),
      });
      committed = true;
      _connection = connection;
      _joining = null;
      _readStatus(_capture());
    } catch (failure) {
      if (storedNewSecret && !committed) {
        if (previous == null) {
          await PlatformService.deleteSecret(_secretAccount);
        } else {
          await PlatformService.saveSecret(
            _secretAccount,
            jsonEncode(previous),
          );
        }
      }
      _error(failure);
      rethrow;
    } finally {
      busy = false;
      _notify();
    }
    await sync();
  }

  SyncJson _pending(
    SyncJson base,
    List<SyncJson> local,
    SyncJson batch, {
    SyncJson mapping = const {},
  }) => {
    'base': base,
    'local': local,
    'batch': batch,
    if (mapping.isNotEmpty) 'mapping': mapping,
  };

  Future<void> sync() async {
    if (_disposed ||
        busy ||
        editing ||
        _connection == null ||
        conflicts.isNotEmpty)
      return;
    busy = true;
    error = null;
    _offline = false;
    _notify();
    SyncTransport? transport;
    try {
      var capture = _capture();
      var state = _state(capture);
      var pending = asMapOrNull(state['pending']);
      final base = asMapOrNull(state['base']) ?? asMapOrNull(pending?['base']);
      if (base == null) {
        _readStatus(capture);
        return;
      }
      if (pending == null) {
        final local = syncRows(capture['rows']);
        final batch = buildSyncBatch(base, local, mode: 'offline');
        if (asList(batch['changes']).isNotEmpty) {
          await _cacheUploads(capture, batch, local);
          pending = _pending(base, local, batch);
          _commit(capture, {...state, 'pending': pending});
          capture = _capture();
          state = _state(capture);
        }
      }
      transport = await _connect();
      if (pending != null) {
        final batch = asMap(pending['batch']);
        if (asList(batch['changes']).isNotEmpty) {
          await _upload(transport, capture, batch);
          try {
            await transport.json('POST', '/push', data: batch);
          } on SyncHttpError catch (failure) {
            if (failure.code == 409 &&
                failure.body['error'] == 'merge_conflict') {
              final latest = _capture();
              _commit(latest, {
                ..._state(latest),
                'conflicts': syncRows(failure.body['conflicts']),
              });
              _readStatus(_capture());
              return;
            }
            if (failure.code == 409 &&
                asString(failure.body['error'])
                    .startsWith('constraint_violation')) {
              final latest = _capture();
              _commit(latest, {
                ..._state(latest),
                'conflicts': [
                  {'reason': failure.body['error'], 'table': '', 'key': []},
                ],
              });
              _readStatus(_capture());
              return;
            }
            rethrow;
          }
        }
      }
      final remote = await _pull(transport, base);
      if (pending == null && remote['seq'] == base['seq']) {
        lastSync = DateTime.now();
        return;
      }
      final remoteRows = syncRows(remote['rows'])
          .where((row) => row['deleted'] != true)
          .toList();
      await _download(transport, capture, remoteRows);
      if (editing || !_foreground) return;
      final latest = _capture();
      if (latest['media_root'] != capture['media_root']) return;
      final sent = pending == null
          ? syncRows(capture['rows'])
          : syncRows(pending['local']);
      final mapping = asMapOrNull(pending?['mapping']) ?? {};
      final subsequent = buildSyncBatch(
        followupBaseline(remote, remapSyncRows(sent, mapping)),
        remapSyncRows(syncRows(latest['rows']), mapping),
        mode: 'offline',
      );
      if (asList(subsequent['changes']).isNotEmpty) {
        await _cacheUploads(latest, subsequent, syncRows(latest['rows']));
        _commit(latest, {
          'base': remote,
          'last_sync': _state(latest)['last_sync'],
          'pending': _pending(
            remote,
            syncRows(latest['rows']),
            subsequent,
            mapping: mapping,
          ),
        });
      } else {
        // A valid snapshot may contain a tombstone, but the live client
        // database only receives the active projection.
        _commit(latest, {
          'base': remote,
          'last_sync': DateTime.now().millisecondsSinceEpoch,
        }, rows: remoteRows);
        await _onApplied();
      }
      _readStatus(_capture());
    } catch (failure) {
      _error(failure);
      if (!_disposed) {
        try {
          _readStatus(_capture());
        } catch (_) {}
      }
    } finally {
      transport?.close();
      busy = false;
      _notify();
    }
  }

  Future<void> resolve(Map<SyncConflictKey, bool> decisions) async {
    if (busy || conflicts.isEmpty) return;
    final capture = _capture();
    final state = _state(capture);
    final current = syncRows(state['conflicts']);
    if (current.isEmpty) {
      _readStatus(capture);
      return;
    }
    final pending = asMap(state['pending']);
    final batch = resolveSyncBatch(asMap(pending['batch']), current, decisions);
    _commit(capture, {
      ...state,
      'conflicts': [],
      'pending': {...pending, 'batch': batch},
    });
    _readStatus(_capture());
    await sync();
  }

  Future<void> restage() async {
    if (busy || conflicts.isEmpty) return;
    final capture = _capture();
    final state = _state(capture);
    if (state['base'] == null) {
      final old = asMap(state['pending']);
      _joining = _connection;
      _commit(capture, {});
      _readStatus(_capture());
      if (old['base'] == null) _joining = null;
      return;
    }
    _commit(capture, {...state, 'conflicts': [], 'pending': null});
    _readStatus(_capture());
    await sync();
  }

  Future<void> updateAddress(String value) async {
    final connection = _connection;
    if (connection == null) throw const FormatException('请先配对词库同步服务器。');
    if (busy) throw const FormatException('同步进行中，请稍后再更改地址。');
    final test = {...connection, 'address': windowsEndpoint(value)};
    final transport = SyncTransport(test);
    busy = true;
    _notify();
    try {
      await _checkInfo(transport);
      if (!await PlatformService.saveSecret(_secretAccount, jsonEncode(test))) {
        throw const FormatException('无法保存服务地址。');
      }
      _connection = test;
    } finally {
      transport.close();
      busy = false;
      _notify();
    }
    await sync();
  }

  Future<SyncTransport> _connect() async {
    final connection = _connection!;
    final known = SyncTransport(connection);
    try {
      await _checkInfo(known);
      return known;
    } on SyncHttpError {
      known.close();
      rethrow;
    } catch (_) {
      known.close();
    }
    final services = await PlatformService.discoverSyncHosts();
    for (final host in services) {
      if (asString(host['server_id']).isNotEmpty &&
          host['server_id'] != connection['server_id']) {
        continue;
      }
      final candidate = {...connection, 'address': host['address']};
      final probe = SyncTransport(candidate);
      try {
        await _checkInfo(probe);
        if (await PlatformService.saveSecret(
          _secretAccount,
          jsonEncode(candidate),
        )) {
          _connection = candidate;
        }
        return probe;
      } catch (_) {
        probe.close();
      }
    }
    throw const SocketException('Sync host unavailable');
  }

  Future<void> _checkInfo(SyncTransport transport) async {
    final data = await transport.json('GET', '/info');
    _verifyScope(data, transport.connection);
    if (data['device_id'] != transport.connection['device_id']) {
      throw const FormatException('服务返回的设备身份不一致。');
    }
  }

  Future<SyncJson> _snapshot(SyncTransport transport) async {
    final remote = await transport.json('POST', '/bootstrap');
    _verifyScope(remote, transport.connection);
    return remote;
  }

  void _verifyScope(SyncJson remote, SyncJson connection) {
    if (remote['server_id'] != connection['server_id'] ||
        remote['library_id'] != connection['library_id'] ||
        remote['epoch'] != connection['epoch']) {
      throw const FormatException('服务器的词库或恢复代已变化，请确认当前服务器。');
    }
  }

  Future<SyncJson> _pull(SyncTransport transport, SyncJson base) async {
    _verifyScope(base, transport.connection);
    var seq = asInt(base['seq']);
    final rows = rowIndex(syncRows(base['rows']));
    while (true) {
      final page = await transport.json('GET', '/pull?after=$seq');
      if (page['after'] != seq) throw const FormatException('增量同步游标无效。');
      final commits = syncRows(page['commits']);
      if (commits.isEmpty) break;
      for (final commit in commits) {
        final next = asInt(commit['seq']);
        if (next <= seq) throw const FormatException('词库同步服务器返回了乱序变更。');
        seq = next;
        for (final row in syncRows(commit['rows'])) {
          rows[rowId(row)] = row;
        }
      }
      if (page['next'] != seq) throw const FormatException('增量同步游标不一致。');
    }
    return {...base, 'seq': seq, 'rows': rows.values.toList()};
  }

  Future<void> _cacheUploads(
    SyncJson capture,
    SyncJson batch,
    List<SyncJson> rows,
  ) async {
    final refs = mediaRefs(rows);
    for (final entry in asMap(batch['blobs']).entries) {
      final hash = entry.key;
      final size = asInt(entry.value);
      if (await _cached(capture, hash, size) != null) continue;
      final path = asString(refs[hash]?['path']);
      if (path.isEmpty) throw const FormatException('无法找到待同步的本机媒体。');
      final file = File('${capture['media_root']}/$path');
      if (!await file.exists() || await file.length() != size) {
        throw const FormatException('本机媒体变更或缺失，请检查卡片后再试。');
      }
      final bytes = await file.readAsBytes();
      if (bytes.length != size || sha256.convert(bytes).toString() != hash) {
        throw const FormatException('本机媒体已变更，请重新同步。');
      }
      await _store(capture, hash, bytes);
    }
  }

  Future<Uint8List?> _cached(SyncJson capture, String hash, int size) async {
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(hash) ||
        size < 1 ||
        size > 10 * 1024 * 1024) {
      throw const FormatException('媒体校验参数无效。');
    }
    final file = File('${capture['blob_dir']}/$hash');
    if (!await file.exists() || await file.length() != size) return null;
    final bytes = await file.readAsBytes();
    return sha256.convert(bytes).toString() == hash ? bytes : null;
  }

  Future<void> _store(SyncJson capture, String hash, Uint8List bytes) async {
    final folder = Directory(asString(capture['blob_dir']));
    await folder.create(recursive: true);
    final temp = File('${folder.path}/.$hash-${syncId()}');
    try {
      await temp.writeAsBytes(bytes, flush: true);
      await temp.rename('${folder.path}/$hash');
    } finally {
      if (await temp.exists()) await temp.delete();
    }
  }

  Future<void> _upload(
    SyncTransport transport,
    SyncJson capture,
    SyncJson batch,
  ) async {
    for (final entry in asMap(batch['blobs']).entries) {
      final bytes = await _cached(capture, entry.key, asInt(entry.value));
      if (bytes == null) throw const FormatException('本机待上传媒体已经不可读取。');
      await transport.upload(entry.key, bytes);
    }
  }

  Future<void> _download(
    SyncTransport transport,
    SyncJson capture,
    List<SyncJson> rows,
  ) async {
    for (final entry in mediaRefs(rows).entries) {
      final size = asInt(entry.value['bytes']);
      if (await _cached(capture, entry.key, size) != null) continue;
      final local = File('${capture['media_root']}/${entry.value['path']}');
      if (await local.exists() && await local.length() == size) {
        final bytes = await local.readAsBytes();
        if (bytes.length == size &&
            sha256.convert(bytes).toString() == entry.key) {
          await _store(capture, entry.key, bytes);
          continue;
        }
      }
      await _store(
        capture,
        entry.key,
        await transport.download(entry.key, size),
      );
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    if (_started) WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}
