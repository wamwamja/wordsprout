import 'dart:convert';
import 'dart:math';

import '../models/json.dart';

typedef SyncJson = Map<String, dynamic>;

List<SyncJson> syncRows(dynamic raw) => asList(raw).map(asMap).toList();
String rowId(SyncJson row) => '${row['table']}|${asList(row['key']).join('|')}';
Map<String, SyncJson> rowIndex(Iterable<SyncJson> rows) => {
  for (final row in rows) rowId(row): row,
};
SyncJson rowValues(SyncJson row) => asMapOrNull(row['values']) ?? {};

bool equalSyncValue(dynamic a, dynamic b) => a == b;

const promptUnits = [
  'term',
  'meaning_zh',
  'image',
  'audio_path',
  'archived_at',
];

String syncUnit(String table, String field) {
  if (table == 'learning_states') return 'state';
  if (table == 'review_logs' &&
      (field == 'applied' || field == 'reverted_at')) {
    return 'application';
  }
  if (table == 'cards' || table == 'inbox_drafts') {
    if (field.startsWith('image_')) return 'image';
    if (field == 'term' || field == 'term_normalized') return 'term';
    if (table == 'inbox_drafts' && field.startsWith('audio_')) return 'audio';
  }
  return field;
}

String syncId() {
  final random = Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 15) | 64;
  bytes[8] = (bytes[8] & 63) | 128;
  final hex = bytes.map((n) => n.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
      '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}

String syncRowLabel(SyncJson row) {
  final values = rowValues(row);
  return asString(
    values['term'],
    asString(values['name'], asList(row['key']).join(' / ')),
  );
}

Set<String> changedUnits(
  SyncJson row,
  SyncJson previous, {
  bool importing = false,
}) {
  final old = rowValues(previous);
  final table = asString(row['table']);
  return {
    for (final entry in rowValues(row).entries)
      if (entry.key != 'updated_at' &&
          (!importing ||
              table != 'review_logs' ||
              !['applied', 'reverted_at'].contains(entry.key)) &&
          !equalSyncValue(entry.value, old[entry.key]))
        syncUnit(table, entry.key),
  };
}

String? _naturalKey(SyncJson row, Map<String, String> mapping) {
  final values = rowValues(row);
  if (row['deleted'] == true || values['archived_at'] != null) return null;
  String refer(String column) {
    final id = asString(values[column]);
    return mapping[id] ?? id;
  }

  return switch (row['table']) {
    'profiles' => 'profile:${values['name']}',
    'groups' => 'group:${refer('profile_id')}:${values['name']}',
    'cards' => 'card:${refer('group_id')}:${values['term_normalized']}',
    _ => null,
  };
}

SyncJson suggestMappings(List<SyncJson> local, List<SyncJson> remote) {
  final mapping = <String, String>{};
  final sameIds = rowIndex(remote);
  final localIds = rowIndex(local);
  final suggestions = <SyncJson>[];
  for (final table in ['profiles', 'groups', 'cards']) {
    final names = <String, List<SyncJson>>{};
    for (final row in remote.where((row) => row['table'] == table)) {
      final key = _naturalKey(row, {});
      if (key != null) names.putIfAbsent(key, () => []).add(row);
    }
    final used = <String>{};
    final candidates = local.where((row) => row['table'] == table).toList();
    final localNames = <String?, int>{};
    for (final row in candidates) {
      final name = _naturalKey(row, mapping);
      localNames[name] = (localNames[name] ?? 0) + 1;
    }
    for (final row in candidates) {
      if (sameIds.containsKey(rowId(row))) continue;
      final name = _naturalKey(row, mapping);
      final found = names[name];
      if (found == null ||
          found.length != 1 ||
          localNames[name] != 1 ||
          localIds.containsKey(rowId(found.single)))
        continue;
      final source = asList(row['key']).first as String;
      final target = asList(found.single['key']).first as String;
      if (!used.add(target)) continue;
      mapping[source] = target;
      suggestions.add({'table': table, 'label': syncRowLabel(row)});
    }
  }
  return {'ids': mapping, 'suggestions': suggestions};
}

List<SyncJson> remapSyncRows(List<SyncJson> rows, SyncJson mapping) {
  final remapped = <SyncJson>[];
  final ids = <String>{};
  for (final row in rows) {
    final values = Map<String, dynamic>.of(rowValues(row));
    final key = List.of(asList(row['key']));
    key[0] = mapping[key[0]] ?? key[0];
    final oldProfile = values['profile_id'];
    for (final column in ['profile_id', 'group_id', 'card_id']) {
      final target = mapping[values[column]];
      if (target != null) values[column] = target;
    }
    final newProfile = values['profile_id'];
    if (oldProfile != null && oldProfile != newProfile) {
      final prefix = 'media/$oldProfile/';
      for (final field in ['image_path', 'audio_path', 'relative_path']) {
        final path = asString(values[field]);
        if (path.startsWith(prefix)) {
          values[field] = 'media/$newProfile/${path.substring(prefix.length)}';
        }
      }
    }
    final mapped = {...row, 'key': key, 'values': values};
    if (!ids.add(rowId(mapped))) {
      throw const FormatException('多个本机条目指向同一个服务端条目，请分开合并。');
    }
    remapped.add(mapped);
  }
  return remapped;
}

Map<String, SyncJson> mediaRefs(List<SyncJson> rows) {
  final result = <String, SyncJson>{};
  void add(String path, String hash, int bytes) {
    if (path.isEmpty) return;
    final safe = RegExp(
      r'^media/[0-9a-fA-F-]{36}/(images|audio)/[0-9A-Za-z_-]+(\.[0-9A-Za-z_-]+)+$',
    );
    if (!safe.hasMatch(path) ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(hash) ||
        bytes <= 0 ||
        bytes > 10 * 1024 * 1024) {
      throw const FormatException('同步媒体的路径或校验信息无效。');
    }
    result[hash] = {'path': path, 'bytes': bytes};
  }

  for (final row in rows) {
    if (row['deleted'] == true) continue;
    final v = rowValues(row);
    if (row['table'] == 'media') {
      add(
        asString(v['relative_path']),
        asString(v['sha256']),
        asInt(v['bytes']),
      );
    } else if (row['table'] == 'inbox_drafts') {
      for (final kind in ['image', 'audio']) {
        add(
          asString(v['${kind}_path']),
          asString(v['${kind}_sha256']),
          asInt(v['${kind}_bytes']),
        );
      }
    }
  }
  return result;
}

SyncJson buildSyncBatch(
  SyncJson baseline,
  List<SyncJson> local, {
  required String mode,
  bool preferLocal = false,
}) {
  final changes = _syncChanges(baseline, local, mode, preferLocal: preferLocal);
  final changedMedia = {
    for (final change in changes)
      if (change['delete'] != true &&
          (change['table'] == 'media' || change['table'] == 'inbox_drafts'))
        rowId(change),
  };
  final blobs = mediaRefs([
    for (final row in local)
      if (changedMedia.contains(rowId(row))) row,
  ]);
  return {
    'op_id': syncId(),
    'mode': mode,
    'library_id': baseline['library_id'],
    'epoch': baseline['epoch'],
    'changes': changes,
    'blobs': {
      for (final entry in blobs.entries) entry.key: entry.value['bytes'],
    },
  };
}

String syncJoinMode(SyncJson remote) =>
    remote['seq'] == 0 && asList(remote['rows']).isEmpty ? 'seed' : 'merge';

({List<SyncJson> uploads, List<SyncJson> downloads}) syncJoinAdditions(
  SyncJson remote,
  List<SyncJson> mappedLocal, {
  required bool preferLocal,
}) {
  final local = rowIndex(mappedLocal);
  final changes = _syncChanges(
    remote,
    mappedLocal,
    syncJoinMode(remote),
    preferLocal: preferLocal,
  );
  return (
    uploads: changes.where((row) => row['create'] == true).toList(),
    downloads: syncRows(remote['rows'])
        .where(
          (row) => row['deleted'] != true && !local.containsKey(rowId(row)),
        )
        .toList(),
  );
}

List<SyncJson> _syncChanges(
  SyncJson baseline,
  List<SyncJson> local,
  String mode, {
  required bool preferLocal,
}) {
  final before = rowIndex(syncRows(baseline['rows']));
  final changes = <SyncJson>[];
  for (final row in local) {
    final table = asString(row['table']);
    if (table == 'daily_new_usage' && mode != 'seed') continue;
    final old = before[rowId(row)];
    final change = <String, dynamic>{'table': table, 'key': row['key']};
    if (old == null) {
      change['create'] = true;
      change['values'] = rowValues(row);
      if (mode == 'offline' && table == 'review_logs') {
        final card = rowValues(row)['card_id'];
        final versions = asMapOrNull(before['cards|$card']?['versions']) ?? {};
        change['prompt_base'] = {
          for (final key in promptUnits)
            if (versions[key] != null) key: versions[key],
        };
      }
    } else if (old['deleted'] == true) {
      if (mode == 'merge' && !preferLocal) continue;
      change['create'] = true;
      change['values'] = rowValues(row);
    } else {
      if (mode == 'merge' &&
          (!preferLocal || table == 'review_logs' || table == 'review_undos')) {
        continue;
      }
      final units = changedUnits(row, old, importing: mode == 'merge');
      if (units.isEmpty) continue;
      final versions = asMapOrNull(old['versions']) ?? {};
      change['base'] = {for (final unit in units) unit: versions[unit] ?? ''};
      change['values'] = {
        for (final entry in rowValues(row).entries)
          if (units.contains(syncUnit(table, entry.key)))
            entry.key: entry.value,
      };
    }
    changes.add(change);
  }

  if (mode == 'offline') {
    final incoming = rowIndex(local);
    for (final old in before.values) {
      if (old['deleted'] == true || incoming.containsKey(rowId(old))) continue;
      final key = asList(old['key']);
      if (old['table'] == 'daily_new_usage' &&
          incoming.containsKey('profiles|${key.first}')) {
        continue;
      }
      changes.add({
        'table': old['table'],
        'key': key,
        'delete': true,
        'base': {'*': asString(old['revision'])},
      });
    }
  }

  return changes;
}

/// An edit during an upload is compared with what was sent, using fresh
/// revisions only where the server still has the values that edit was based on.
SyncJson followupBaseline(SyncJson remote, List<SyncJson> sent) {
  final authoritative = rowIndex(syncRows(remote['rows']));
  final projected = <SyncJson>[];
  for (final old in sent) {
    final latest = authoritative[rowId(old)] ?? {};
    final versions = asMapOrNull(latest['versions']) ?? {};
    final differences = changedUnits(old, latest);
    projected.add({
      ...old,
      'revision': differences.isEmpty ? latest['revision'] : 'stale',
      'versions': {
        for (final unit in rowValues(
          old,
        ).keys.map((field) => syncUnit(asString(old['table']), field)).toSet())
          unit: differences.contains(unit)
              ? 'stale'
              : (versions[unit] ?? 'stale'),
      },
    });
  }
  return {...remote, 'rows': projected};
}

typedef SyncConflictKey = ({
  String operation,
  String row,
  String unit,
  String version,
});

SyncConflictKey syncConflictKey(String operation, SyncJson conflict) {
  final unit = asString(conflict['unit']);
  final current = asMapOrNull(conflict['current']) ?? {};
  final version = asMapOrNull(current['versions'])?[unit];
  return (
    operation: operation,
    row: rowId(conflict),
    unit: unit,
    version: asString(version, asString(current['revision'])),
  );
}

SyncJson resolveSyncBatch(
  SyncJson original,
  List<SyncJson> conflicts,
  Map<SyncConflictKey, bool> keepLocal,
) {
  final changes = syncRows(jsonDecode(jsonEncode(original['changes'])));
  for (final conflict in conflicts) {
    final key = syncConflictKey(asString(original['op_id']), conflict);
    final current = asMapOrNull(conflict['current']);
    if (conflict['reason'] != 'field_changed' ||
        key.unit.isEmpty ||
        current == null) {
      throw const FormatException('这条冲突需要回到词库修改后重新暂存。');
    }
    final keep = keepLocal[key];
    final index = changes.indexWhere((row) => rowId(row) == key.row);
    if (keep == null || index < 0) {
      throw const FormatException('请为当前每条冲突选择要保留的版本。');
    }
    final change = changes[index];
    final table = asString(change['table']);
    if (table == 'learning_states' &&
        changes.any(
          (row) =>
              row['table'] == 'review_logs' || row['table'] == 'review_undos',
        )) {
      throw const FormatException('这批评分和进度相关，请在复核后重新暂存。');
    }
    final base = asMap(change['base']);
    final values = asMap(change['values']);
    if (keep) {
      base[key.unit] = asMap(current['versions'])[key.unit];
    } else {
      values.removeWhere((field, _) => syncUnit(table, field) == key.unit);
      base.remove(key.unit);
    }
  }
  changes.removeWhere((row) => row['delete'] != true && rowValues(row).isEmpty);
  return {...original, 'op_id': syncId(), 'changes': changes};
}
