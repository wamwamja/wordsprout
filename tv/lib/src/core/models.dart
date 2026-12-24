import 'json_utils.dart';

/// 一台已配对主机（手机或主机）。同时是旧 `config.json` 的单主机视图。
///
/// `hostId` 用主机在配对时给出的 `desktop_device_id`；旧版配置缺少该字段时
/// 退回 `host:port` 生成稳定 id，并提示重新配对以恢复广播匹配。
class TvConfig {
  const TvConfig({
    required this.deviceId,
    required this.deviceName,
    required this.desktopDeviceId,
    required this.desktopName,
    required this.desktopHost,
    required this.desktopPort,
    required this.deviceToken,
    required this.pairedAtMs,
    this.lastUsedAtMs,
    this.lastSeenAtMs,
    this.needsRepair = false,
  });

  final String deviceId;
  final String deviceName;
  final String desktopDeviceId;
  final String desktopName;
  final String desktopHost;
  final int desktopPort;
  final String deviceToken;
  final int pairedAtMs;
  final int? lastUsedAtMs;
  final int? lastSeenAtMs;

  /// 401 后只标记这一台主机；不会清空其他主机。
  final bool needsRepair;

  String get baseUrl => 'http://$desktopHost:$desktopPort';

  /// 主机身份：优先 `desktop_device_id`，旧配置用 `host:port` 生成稳定 id。
  String get hostId {
    final id = desktopDeviceId.trim();
    if (id.isNotEmpty) return id;
    return 'legacy-$desktopHost-$desktopPort';
  }

  String get displayName {
    final name = desktopName.trim();
    return name.isEmpty ? desktopHost : name;
  }

  factory TvConfig.fromJson(Map<String, dynamic> json) {
    final host = requireString(json, 'desktop_host');
    final name = optionalString(json, 'desktop_name')?.trim();
    final port = requireInt(json, 'desktop_port');
    if (port < 1 || port > 65535) {
      throw const FormatException('desktop_port 超出范围');
    }
    return TvConfig(
      deviceId: requireString(json, 'device_id'),
      deviceName: requireString(json, 'device_name'),
      desktopDeviceId: optionalString(json, 'desktop_device_id') ?? '',
      desktopName: name == null || name.isEmpty ? host : name,
      desktopHost: host,
      desktopPort: port,
      deviceToken: requireString(json, 'device_token'),
      pairedAtMs: optionalInt(json, 'paired_at') ?? 0,
      lastUsedAtMs: optionalInt(json, 'last_used_at'),
      lastSeenAtMs: optionalInt(json, 'last_seen_at'),
      needsRepair: optionalBool(json, 'needs_repair') ?? false,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'device_id': deviceId,
    'device_name': deviceName,
    'desktop_device_id': desktopDeviceId,
    'desktop_name': desktopName,
    'desktop_host': desktopHost,
    'desktop_port': desktopPort,
    'device_token': deviceToken,
    'paired_at': pairedAtMs,
    'last_used_at': lastUsedAtMs,
    'last_seen_at': lastSeenAtMs,
    'needs_repair': needsRepair,
  };

  TvConfig copyWith({
    String? deviceId,
    String? deviceName,
    String? desktopDeviceId,
    String? desktopName,
    String? desktopHost,
    int? desktopPort,
    String? deviceToken,
    int? pairedAtMs,
    int? lastUsedAtMs,
    int? lastSeenAtMs,
    bool? needsRepair,
  }) {
    return TvConfig(
      deviceId: deviceId ?? this.deviceId,
      deviceName: deviceName ?? this.deviceName,
      desktopDeviceId: desktopDeviceId ?? this.desktopDeviceId,
      desktopName: desktopName ?? this.desktopName,
      desktopHost: desktopHost ?? this.desktopHost,
      desktopPort: desktopPort ?? this.desktopPort,
      deviceToken: deviceToken ?? this.deviceToken,
      pairedAtMs: pairedAtMs ?? this.pairedAtMs,
      lastUsedAtMs: lastUsedAtMs ?? this.lastUsedAtMs,
      lastSeenAtMs: lastSeenAtMs ?? this.lastSeenAtMs,
      needsRepair: needsRepair ?? this.needsRepair,
    );
  }
}

/// 电视记住的所有主机；同一时间只有一台 active（当前主机）。
///
/// 配对新主机调用 [upsert]（追加并设为 active）；同一 `desktop_device_id`
/// 的重新配对会替换旧条目。切换只改 active，不删除其他主机。
class HostBook {
  HostBook({List<TvConfig> hosts = const <TvConfig>[], String? activeHostId})
    : _hosts = hosts
          .map(
            (host) => host.desktopDeviceId.trim().isEmpty
                ? host.copyWith(desktopDeviceId: host.hostId)
                : host,
          )
          .toList(),
      _activeHostId = activeHostId {
    _deduplicate();
    if (_hosts.isNotEmpty &&
        (_activeHostId == null || hostById(_activeHostId!) == null)) {
      _activeHostId = _hosts.first.hostId;
    }
  }

  factory HostBook.empty() => HostBook();

  static const int version = 1;

  final List<TvConfig> _hosts;
  String? _activeHostId;

  List<TvConfig> get hosts => List<TvConfig>.unmodifiable(_hosts);

  String? get activeHostId => _activeHostId;

  bool get isEmpty => _hosts.isEmpty;

  /// 在保存失败时保留原对象，避免内存状态与 hosts.json 不一致。
  HostBook copy() => HostBook(hosts: _hosts, activeHostId: _activeHostId);

  TvConfig? get activeHost {
    final id = _activeHostId;
    if (id == null) return null;
    return hostById(id);
  }

  TvConfig? hostById(String hostId) {
    for (final host in _hosts) {
      if (host.hostId == hostId) return host;
    }
    return null;
  }

  void setActive(String hostId, {int? usedAtMs}) {
    final index = _hosts.indexWhere((host) => host.hostId == hostId);
    if (index < 0) {
      throw ArgumentError.value(hostId, 'hostId', '电视上没有这台主机');
    }
    _activeHostId = hostId;
    if (usedAtMs != null) {
      _hosts[index] = _hosts[index].copyWith(lastUsedAtMs: usedAtMs);
    }
  }

  /// 配对/修复后的主机：追加或替换，并默认设为当前主机。
  ///
  /// 目录广播更新地址/名称时请用 [replace]，不要意外切换当前主机。
  void upsert(TvConfig host, {int? usedAtMs, bool activate = true}) {
    final normalized = _normalize(host, usedAtMs: usedAtMs);
    final index = _hosts.indexWhere((item) => item.hostId == normalized.hostId);
    if (index >= 0) {
      _hosts[index] = normalized;
    } else {
      _hosts.add(normalized);
    }
    if (activate) {
      _activeHostId = normalized.hostId;
    } else if (_activeHostId == null) {
      _activeHostId = normalized.hostId;
    }
  }

  /// 只更新已有条目（例如广播带来的地址/名称），不改变 active。
  bool replace(TvConfig host) {
    final index = _hosts.indexWhere((item) => item.hostId == host.hostId);
    if (index < 0) return false;
    _hosts[index] = host;
    return true;
  }

  bool markNeedsRepair(String hostId, {bool needsRepair = true}) {
    final index = _hosts.indexWhere((host) => host.hostId == hostId);
    if (index < 0) return false;
    _hosts[index] = _hosts[index].copyWith(needsRepair: needsRepair);
    return true;
  }

  /// 移除主机。被移除的是 active 时，优先选最近使用且不需要修复的主机。
  bool remove(String hostId) {
    final index = _hosts.indexWhere((host) => host.hostId == hostId);
    if (index < 0) return false;
    _hosts.removeAt(index);
    if (_activeHostId == hostId) {
      _activeHostId = _pickFallbackHost()?.hostId;
    }
    return true;
  }

  TvConfig? _pickFallbackHost() {
    if (_hosts.isEmpty) return null;
    final healthy = _hosts.where((host) => !host.needsRepair).toList();
    final pool = healthy.isEmpty ? _hosts : healthy;
    pool.sort(_byRecentUse);
    return pool.first;
  }

  TvConfig _normalize(TvConfig host, {int? usedAtMs}) {
    final withId = host.desktopDeviceId.trim().isEmpty
        ? host.copyWith(desktopDeviceId: host.hostId)
        : host;
    return withId.copyWith(
      lastUsedAtMs: usedAtMs ?? withId.lastUsedAtMs ?? withId.pairedAtMs,
    );
  }

  void _deduplicate() {
    final seen = <String>{};
    final unique = <TvConfig>[];
    for (final host in _hosts) {
      if (seen.add(host.hostId)) {
        unique.add(host);
      } else {
        final index = unique.indexWhere((item) => item.hostId == host.hostId);
        if (index >= 0) unique[index] = host;
      }
    }
    _hosts
      ..clear()
      ..addAll(unique);
  }

  static int _byRecentUse(TvConfig a, TvConfig b) {
    final aTime = a.lastUsedAtMs ?? a.pairedAtMs;
    final bTime = b.lastUsedAtMs ?? b.pairedAtMs;
    return bTime.compareTo(aTime);
  }

  factory HostBook.fromJson(Map<String, dynamic> json) {
    final rawHosts = json['hosts'];
    if (rawHosts is! List) {
      throw const FormatException('hosts 不是数组');
    }
    final hosts = <TvConfig>[];
    for (final raw in rawHosts) {
      try {
        final host = TvConfig.fromJson(requireJsonObject(raw, 'hosts[]'));
        final index = hosts.indexWhere((item) => item.hostId == host.hostId);
        if (index >= 0) {
          hosts[index] = host;
        } else {
          hosts.add(host);
        }
      } on FormatException {
        // 单条损坏只丢弃该主机，不影响其他主机。
      }
    }
    final active = optionalString(json, 'active_host_id');
    return HostBook(hosts: hosts, activeHostId: active);
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'version': version,
    'active_host_id': _activeHostId,
    'hosts': _hosts.map((host) => host.toJson()).toList(growable: false),
  };
}

class Profile {
  const Profile({
    required this.id,
    required this.name,
    required this.avatar,
    required this.mode,
  });

  final String id;
  final String name;
  final String avatar;
  final String mode;

  factory Profile.fromJson(Map<String, dynamic> json) {
    return Profile(
      id: requireString(json, 'id'),
      name: requireString(json, 'name'),
      avatar: optionalString(json, 'avatar') ?? '',
      mode: optionalString(json, 'mode') ?? '',
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'name': name,
    'avatar': avatar,
    'mode': mode,
  };
}

class GroupRef {
  const GroupRef({required this.id, required this.name});

  final String id;
  final String name;

  factory GroupRef.fromJson(Map<String, dynamic> json) {
    return GroupRef(
      id: requireString(json, 'id'),
      name: requireString(json, 'name'),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{'id': id, 'name': name};
}

class Garden {
  const Garden({
    required this.totalCount,
    required this.sproutingCount,
    required this.bloomingCount,
  });

  final int totalCount;
  final int sproutingCount;
  final int bloomingCount;

  factory Garden.fromJson(Map<String, dynamic> json) {
    final total = optionalInt(json, 'total_count') ?? 0;
    return Garden(
      totalCount: total,
      sproutingCount: optionalInt(json, 'sprouting_count') ?? 0,
      bloomingCount: optionalInt(json, 'blooming_count') ?? 0,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'total_count': totalCount,
    'sprouting_count': sproutingCount,
    'blooming_count': bloomingCount,
  };
}

class LeaseRef {
  const LeaseRef({required this.id, required this.expiresAtMs});

  final String id;
  final int expiresAtMs;

  factory LeaseRef.fromJson(Map<String, dynamic> json) {
    return LeaseRef(
      id: requireString(json, 'id'),
      expiresAtMs: requireInt(json, 'expires_at'),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'expires_at': expiresAtMs,
  };
}

class SessionSnapshot {
  const SessionSnapshot({
    required this.desktopName,
    required this.serverTimeMs,
    required this.profile,
    required this.group,
    required this.dueCount,
    this.availableNewCount = 0,
    this.supportsStats = false,
    required this.totalCount,
    required this.garden,
    required this.activeLease,
  });

  final String desktopName;
  final int serverTimeMs;
  final Profile profile;
  final GroupRef group;
  final int dueCount;
  final int availableNewCount;
  final bool supportsStats;
  final int totalCount;
  final Garden garden;
  final LeaseRef? activeLease;

  int get reviewCount => dueCount + availableNewCount;

  factory SessionSnapshot.fromJson(Map<String, dynamic> json) {
    final leaseJson = optionalJsonObject(json['active_lease'], 'active_lease');
    // v1 hosts include available new cards in the Start button count so that
    // older TVs can start a new-only batch too.
    final count = optionalInt(json, 'due_count') ?? 0;
    final fresh = optionalInt(json, 'available_new_count') ?? 0;
    return SessionSnapshot(
      desktopName: optionalString(json, 'desktop_name') ?? '主机',
      serverTimeMs: optionalInt(json, 'server_time') ?? 0,
      profile: Profile.fromJson(requireJsonObject(json['profile'], 'profile')),
      group: GroupRef.fromJson(requireJsonObject(json['group'], 'group')),
      dueCount: count - fresh,
      availableNewCount: fresh,
      supportsStats: json['study_stats_v1'] == true,
      totalCount: optionalInt(json, 'total_count') ?? 0,
      garden: Garden.fromJson(
        optionalJsonObject(json['garden'], 'garden') ?? const {},
      ),
      activeLease: leaseJson == null ? null : LeaseRef.fromJson(leaseJson),
    );
  }
}

class MediaRef {
  const MediaRef({
    required this.url,
    required this.sha256,
    required this.mime,
    required this.bytes,
  });

  final String url;
  final String sha256;
  final String mime;
  final int bytes;

  factory MediaRef.fromJson(Map<String, dynamic> json) {
    return MediaRef(
      url: requireString(json, 'url'),
      sha256: requireString(json, 'sha256'),
      mime: optionalString(json, 'mime') ?? '',
      bytes: requireInt(json, 'bytes'),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'url': url,
    'sha256': sha256,
    'mime': mime,
    'bytes': bytes,
  };
}

/// 题面类型。协议首版会出现三种；未知值按可用的提示降级。
class PromptKind {
  static const imageToWord = 'image_to_word';
  static const meaningToWord = 'meaning_to_word';
  static const wordToMeaning = 'word_to_meaning';
}

class TvCard {
  const TvCard({
    required this.itemId,
    required this.cardId,
    required this.term,
    required this.reading,
    required this.meaningZh,
    required this.imageEmoji,
    required this.prompt,
    required this.promptVersion,
    required this.stateVersion,
    required this.schedulerVersion,
    required this.state,
    required this.dueAtMs,
    required this.image,
    required this.audio,
    this.speech,
  });

  final String itemId;
  final String cardId;
  final String term;
  final String? reading;
  final String? meaningZh;
  final String? imageEmoji;
  final String prompt;
  final int promptVersion;
  final int stateVersion;
  final String schedulerVersion;
  final String state;
  final int dueAtMs;
  final MediaRef? image;
  final MediaRef? audio;

  /// Mac-generated offline speech when the card has no recording.
  final MediaRef? speech;

  bool get hasEmoji => imageEmoji != null && imageEmoji!.isNotEmpty;
  bool get hasMeaning => meaningZh != null && meaningZh!.isNotEmpty;
  bool get hasReading => reading != null && reading!.isNotEmpty;

  factory TvCard.fromJson(Map<String, dynamic> json) {
    final image = optionalJsonObject(json['image'], 'image');
    final audio = optionalJsonObject(json['audio'], 'audio');
    final speech = optionalJsonObject(json['speech'], 'speech');
    return TvCard(
      itemId: requireString(json, 'item_id'),
      cardId: requireString(json, 'card_id'),
      term: requireString(json, 'term'),
      reading: optionalString(json, 'reading'),
      meaningZh: optionalString(json, 'meaning_zh'),
      imageEmoji: optionalString(json, 'image_emoji'),
      prompt: requireString(json, 'prompt'),
      promptVersion: requireInt(json, 'prompt_version'),
      stateVersion: optionalInt(json, 'state_version') ?? 0,
      schedulerVersion: requireString(json, 'scheduler_version'),
      state: optionalString(json, 'state') ?? 'review',
      dueAtMs: optionalInt(json, 'due_at') ?? 0,
      image: image == null ? null : MediaRef.fromJson(image),
      audio: audio == null ? null : MediaRef.fromJson(audio),
      speech: speech == null ? null : MediaRef.fromJson(speech),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'item_id': itemId,
    'card_id': cardId,
    'term': term,
    'reading': reading,
    'meaning_zh': meaningZh,
    'image_emoji': imageEmoji,
    'prompt': prompt,
    'prompt_version': promptVersion,
    'state_version': stateVersion,
    'scheduler_version': schedulerVersion,
    'state': state,
    'due_at': dueAtMs,
    'image': image?.toJson(),
    'audio': audio?.toJson(),
    'speech': speech?.toJson(),
  };
}

class BatchPayload {
  const BatchPayload({
    required this.batchId,
    required this.dueCount,
    required this.newCount,
    required this.cards,
  });

  final String batchId;
  final int dueCount;
  final int newCount;
  final List<TvCard> cards;

  factory BatchPayload.fromJson(Map<String, dynamic> json) {
    final cards = requireList(json, 'cards')
        .map((card) => TvCard.fromJson(requireJsonObject(card, 'cards[]')))
        .toList(growable: false);
    return BatchPayload(
      batchId: requireString(json, 'batch_id'),
      dueCount: optionalInt(json, 'due_count') ?? cards.length,
      newCount: optionalInt(json, 'new_count') ?? 0,
      cards: cards,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'batch_id': batchId,
    'due_count': dueCount,
    'new_count': newCount,
    'cards': cards.map((card) => card.toJson()).toList(growable: false),
  };
}

/// A random picture-practice round from `/v1/practice` (12.6).
class PracticeBundle {
  const PracticeBundle({
    required this.practiceId,
    required this.profile,
    required this.group,
    required this.cards,
  });

  final String practiceId;
  final Profile profile;
  final GroupRef group;
  final List<TvCard> cards;

  factory PracticeBundle.fromJson(Map<String, dynamic> json) {
    final cards = requireList(json, 'cards')
        .map((card) => TvCard.fromJson(requireJsonObject(card, 'cards[]')))
        .toList(growable: false);
    return PracticeBundle(
      practiceId: requireString(json, 'practice_id'),
      profile: Profile.fromJson(requireJsonObject(json['profile'], 'profile')),
      group: GroupRef.fromJson(requireJsonObject(json['group'], 'group')),
      cards: cards,
    );
  }
}

class LeaseBundle {
  const LeaseBundle({
    required this.serverTimeMs,
    required this.lease,
    required this.profile,
    required this.group,
    required this.batch,
  });

  final int serverTimeMs;
  final LeaseRef lease;
  final Profile profile;
  final GroupRef group;
  final BatchPayload batch;

  factory LeaseBundle.fromJson(Map<String, dynamic> json) {
    return LeaseBundle(
      serverTimeMs: optionalInt(json, 'server_time') ?? 0,
      lease: LeaseRef.fromJson(requireJsonObject(json['lease'], 'lease')),
      profile: Profile.fromJson(requireJsonObject(json['profile'], 'profile')),
      group: GroupRef.fromJson(requireJsonObject(json['group'], 'group')),
      batch: BatchPayload.fromJson(requireJsonObject(json['batch'], 'batch')),
    );
  }
}

class ReviewEvent {
  const ReviewEvent({
    required this.eventId,
    required this.cardId,
    required this.itemId,
    required this.prompt,
    required this.promptVersion,
    required this.stateVersion,
    required this.schedulerVersion,
    required this.rating,
    required this.reviewedAtMs,
    required this.elapsedMs,
    this.recallMs,
    this.answerMs,
  });

  final String eventId;
  final String cardId;
  final String itemId;
  final String prompt;
  final int promptVersion;
  final int stateVersion;
  final String schedulerVersion;

  /// 首版只允许 `again | good`。
  final String rating;
  final int reviewedAtMs;
  final int elapsedMs;
  final int? recallMs;
  final int? answerMs;

  factory ReviewEvent.fromJson(Map<String, dynamic> json) {
    return ReviewEvent(
      eventId: requireString(json, 'event_id'),
      cardId: requireString(json, 'card_id'),
      itemId: requireString(json, 'item_id'),
      prompt: requireString(json, 'prompt'),
      promptVersion: requireInt(json, 'prompt_version'),
      stateVersion: optionalInt(json, 'state_version') ?? 0,
      schedulerVersion: requireString(json, 'scheduler_version'),
      rating: requireString(json, 'rating'),
      reviewedAtMs: requireInt(json, 'reviewed_at'),
      elapsedMs: optionalInt(json, 'elapsed_ms') ?? 0,
      recallMs: optionalInt(json, 'recall_ms'),
      answerMs: optionalInt(json, 'answer_ms'),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'event_id': eventId,
    'card_id': cardId,
    'item_id': itemId,
    'prompt': prompt,
    'prompt_version': promptVersion,
    'state_version': stateVersion,
    'scheduler_version': schedulerVersion,
    'rating': rating,
    'reviewed_at': reviewedAtMs,
    'elapsed_ms': elapsedMs,
    if (recallMs != null) 'recall_ms': recallMs,
    if (answerMs != null) 'answer_ms': answerMs,
  };
}

class ReviewResult {
  const ReviewResult({
    required this.eventId,
    required this.status,
    required this.duplicate,
    this.dueAtMs,
    this.state,
    this.message,
  });

  final String eventId;
  final String status;
  final bool duplicate;
  final int? dueAtMs;
  final String? state;
  final String? message;

  /// applied / history_only / duplicate 都视为已确认，可以从本地队列移除。
  bool get isConfirmed =>
      status == 'applied' || status == 'history_only' || duplicate;

  bool get isHistoryOnly => status == 'history_only';
  bool get isRejected => status == 'rejected';

  factory ReviewResult.fromJson(Map<String, dynamic> json) {
    return ReviewResult(
      eventId: requireString(json, 'event_id'),
      status: requireString(json, 'status'),
      duplicate: optionalBool(json, 'duplicate') ?? false,
      dueAtMs: optionalInt(json, 'due_at'),
      state: optionalString(json, 'state'),
      message: optionalString(json, 'message'),
    );
  }
}

class ReviewUploadResult {
  const ReviewUploadResult({
    required this.serverTimeMs,
    required this.results,
  });

  final int serverTimeMs;
  final List<ReviewResult> results;

  factory ReviewUploadResult.fromJson(Map<String, dynamic> json) {
    final results = requireList(json, 'results')
        .map((item) => ReviewResult.fromJson(requireJsonObject(item, 'results[]')))
        .toList(growable: false);
    return ReviewUploadResult(
      serverTimeMs: optionalInt(json, 'server_time') ?? 0,
      results: results,
    );
  }
}

/// TV 本地缓存的当前批次；`ratedCardIds` 防止崩溃后同一张卡重复评分。
class CachedBatch {
  const CachedBatch({
    required this.lease,
    required this.profile,
    required this.group,
    required this.batch,
    required this.savedAtMs,
    required this.ratedCardIds,
  });

  final LeaseRef lease;
  final Profile profile;
  final GroupRef group;
  final BatchPayload batch;
  final int savedAtMs;
  final Set<String> ratedCardIds;

  List<TvCard> get allCards => batch.cards;

  /// 尚未在本地评分的卡（不含 pending 事件，调用方可叠加）。
  List<TvCard> get remainingCards => batch.cards
      .where((card) => !ratedCardIds.contains(card.cardId))
      .toList(growable: false);

  CachedBatch copyWith({Set<String>? ratedCardIds, int? savedAtMs}) {
    return CachedBatch(
      lease: lease,
      profile: profile,
      group: group,
      batch: batch,
      savedAtMs: savedAtMs ?? this.savedAtMs,
      ratedCardIds: ratedCardIds ?? this.ratedCardIds,
    );
  }

  factory CachedBatch.fromJson(Map<String, dynamic> json) {
    final rated = optionalList(json, 'rated_card_ids') ?? const <dynamic>[];
    return CachedBatch(
      lease: LeaseRef.fromJson(requireJsonObject(json['lease'], 'lease')),
      profile: Profile.fromJson(requireJsonObject(json['profile'], 'profile')),
      group: GroupRef.fromJson(requireJsonObject(json['group'], 'group')),
      batch: BatchPayload.fromJson(requireJsonObject(json['batch'], 'batch')),
      savedAtMs: optionalInt(json, 'saved_at') ?? 0,
      ratedCardIds: rated.whereType<String>().toSet(),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'version': 1,
    'saved_at': savedAtMs,
    'lease': lease.toJson(),
    'profile': profile.toJson(),
    'group': group.toJson(),
    'batch': batch.toJson(),
    'rated_card_ids': ratedCardIds.toList(growable: false),
  };
}
