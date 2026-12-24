import 'json.dart';

class ProfileSettings {
  const ProfileSettings({
    this.direction = 'image_to_word',
    this.newPerDay = 2,
    this.sessionChunk = 8,
    this.autoPlayAudio = true,
    this.extraGrades = false,
    this.maxIntervalDays = 180,
    this.reduceMotion = false,
    this.systemTts = true,
  });

  final String direction;
  final int newPerDay;
  final int sessionChunk;
  final bool autoPlayAudio;
  final bool extraGrades;
  final int maxIntervalDays;
  final bool reduceMotion;
  final bool systemTts;

  factory ProfileSettings.fromJson(Map<String, dynamic> json) {
    return ProfileSettings(
      direction: asString(json['direction'], 'image_to_word'),
      newPerDay: asInt(json['new_per_day'], 2).clamp(0, 10),
      sessionChunk: asInt(json['session_chunk'], 8).clamp(4, 20),
      autoPlayAudio: asBool(json['auto_play_audio'], true),
      extraGrades: asBool(json['extra_grades'], false),
      maxIntervalDays: asInt(json['max_interval_days'], 180).clamp(7, 3650),
      reduceMotion: asBool(json['reduce_motion'], false),
      systemTts: asBool(json['system_tts'], true),
    );
  }

  Map<String, dynamic> toJson() => {
        'direction': direction,
        'new_per_day': newPerDay,
        'session_chunk': sessionChunk,
        'auto_play_audio': autoPlayAudio,
        'extra_grades': extraGrades,
        'max_interval_days': maxIntervalDays,
        'reduce_motion': reduceMotion,
        'system_tts': systemTts,
      };

  ProfileSettings copyWith({
    String? direction,
    int? newPerDay,
    int? sessionChunk,
    bool? autoPlayAudio,
    bool? extraGrades,
    int? maxIntervalDays,
    bool? reduceMotion,
    bool? systemTts,
  }) {
    return ProfileSettings(
      direction: direction ?? this.direction,
      newPerDay: newPerDay ?? this.newPerDay,
      sessionChunk: sessionChunk ?? this.sessionChunk,
      autoPlayAudio: autoPlayAudio ?? this.autoPlayAudio,
      extraGrades: extraGrades ?? this.extraGrades,
      maxIntervalDays: maxIntervalDays ?? this.maxIntervalDays,
      reduceMotion: reduceMotion ?? this.reduceMotion,
      systemTts: systemTts ?? this.systemTts,
    );
  }
}

class IllustrationSettings {
  const IllustrationSettings({
    this.provider = 'openai',
    this.model = 'gpt-image-1',
    this.baseUrl = '',
    this.defaultModel = 'gpt-image-1',
    this.defaultProvider = 'openai',
  });

  /// The selected provider id.
  /// The matching API key is kept in the platform credential store and deliberately never
  /// crosses the C ABI.
  final String provider;

  /// The image generation model the user configured for this provider.
  final String model;

  /// Full HTTPS endpoint, only used by the `custom` provider.
  final String baseUrl;
  final String defaultModel;
  final String defaultProvider;

  factory IllustrationSettings.fromJson(Map<String, dynamic> json) {
    return IllustrationSettings(
      provider: asString(json['provider'], 'openai'),
      model: asString(json['model'], 'gpt-image-1'),
      baseUrl: asString(json['base_url'], ''),
      defaultModel: asString(json['default_model'], 'gpt-image-1'),
      defaultProvider: asString(json['default_provider'], 'openai'),
    );
  }
}

class Profile {
  const Profile({
    required this.id,
    required this.name,
    required this.avatar,
    required this.mode,
    required this.settings,
    this.activeGroupId,
    this.createdAt = 0,
    this.updatedAt = 0,
    this.archivedAt,
  });

  final String id;
  final String name;
  final String avatar;
  final String mode;
  final ProfileSettings settings;
  final String? activeGroupId;
  final int createdAt;
  final int updatedAt;
  final int? archivedAt;

  bool get isChild => mode == 'child';
  bool get isArchived => archivedAt != null;

  factory Profile.fromJson(Map<String, dynamic> json) {
    return Profile(
      id: asString(json['id']),
      name: asString(json['name']),
      avatar: asString(json['avatar'], '🌱'),
      mode: asString(json['mode'], 'child'),
      settings: ProfileSettings.fromJson(
        asMapOrNull(json['settings']) ?? const {},
      ),
      activeGroupId: asStringOrNull(json['active_group_id']),
      createdAt: asInt(json['created_at']),
      updatedAt: asInt(json['updated_at']),
      archivedAt: asIntOrNull(json['archived_at']),
    );
  }

  Profile copyWith({
    String? name,
    String? avatar,
    String? mode,
    ProfileSettings? settings,
    String? activeGroupId,
    bool clearActiveGroup = false,
  }) {
    return Profile(
      id: id,
      name: name ?? this.name,
      avatar: avatar ?? this.avatar,
      mode: mode ?? this.mode,
      settings: settings ?? this.settings,
      activeGroupId:
          clearActiveGroup ? null : (activeGroupId ?? this.activeGroupId),
      createdAt: createdAt,
      updatedAt: updatedAt,
      archivedAt: archivedAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'avatar': avatar,
        'mode': mode,
        'active_group_id': activeGroupId,
        'settings': settings.toJson(),
      };
}

class ProfileSummary {
  const ProfileSummary({
    required this.profile,
    this.groupCount = 0,
    this.cardCount = 0,
  });

  final Profile profile;
  final int groupCount;
  final int cardCount;

  factory ProfileSummary.fromJson(Map<String, dynamic> json) {
    return ProfileSummary(
      profile: Profile.fromJson(asMap(json['profile'])),
      groupCount: asInt(json['group_count']),
      cardCount: asInt(json['card_count']),
    );
  }
}

class Group {
  const Group({
    required this.id,
    required this.profileId,
    required this.name,
    required this.learningType,
    this.createdAt = 0,
    this.updatedAt = 0,
    this.archivedAt,
  });

  final String id;
  final String profileId;
  final String name;
  final String learningType;
  final int createdAt;
  final int updatedAt;
  final int? archivedAt;

  bool get isArchived => archivedAt != null;

  factory Group.fromJson(Map<String, dynamic> json) {
    return Group(
      id: asString(json['id']),
      profileId: asString(json['profile_id']),
      name: asString(json['name']),
      learningType: asString(json['learning_type'], 'en_word'),
      createdAt: asInt(json['created_at']),
      updatedAt: asInt(json['updated_at']),
      archivedAt: asIntOrNull(json['archived_at']),
    );
  }
}

class GroupSummary {
  const GroupSummary({
    required this.group,
    this.cardCount = 0,
    this.dueCount = 0,
  });

  final Group group;
  final int cardCount;
  final int dueCount;

  factory GroupSummary.fromJson(Map<String, dynamic> json) {
    return GroupSummary(
      group: Group.fromJson(asMap(json['group'])),
      cardCount: asInt(json['card_count']),
      dueCount: asInt(json['due_count']),
    );
  }
}

class StudyState {
  const StudyState({
    this.state = 'new',
    this.dueAt,
    this.pausedAt,
    this.intervalSeconds = 0,
    this.ease = 2.5,
    this.step = 0,
    this.reps = 0,
    this.lapses = 0,
    this.lastReviewedAt,
    this.schedulerVersion = 'sprout-srs-1',
  });

  final String state;
  final int? dueAt;
  final int? pausedAt;
  final int intervalSeconds;
  final double ease;
  final int step;
  final int reps;
  final int lapses;
  final int? lastReviewedAt;
  final String schedulerVersion;

  bool get isPaused => pausedAt != null;
  bool get isNew => state == 'new';

  factory StudyState.fromJson(Map<String, dynamic> json) {
    return StudyState(
      state: asString(json['state'], 'new'),
      dueAt: asIntOrNull(json['due_at']),
      pausedAt: asIntOrNull(json['paused_at']),
      intervalSeconds: asInt(json['interval_seconds']),
      ease: asDouble(json['ease'], 2.5),
      step: asInt(json['step']),
      reps: asInt(json['reps']),
      lapses: asInt(json['lapses']),
      lastReviewedAt: asIntOrNull(json['last_reviewed_at']),
      schedulerVersion: asString(json['scheduler_version'], 'sprout-srs-1'),
    );
  }
}

class WordCard {
  const WordCard({
    required this.id,
    required this.profileId,
    required this.groupId,
    required this.term,
    this.reading = '',
    this.meaningZh = '',
    this.example = '',
    this.source = '',
    this.note = '',
    this.imagePath,
    this.imageEmoji,
    this.audioPath,
    this.imageAbsolutePath,
    this.imageThumbAbsolutePath,
    this.audioAbsolutePath,
    this.imageMissing = false,
    this.audioMissing = false,
    this.usable = true,
    this.prompt = 'word_to_meaning',
    this.stage = 'seed',
    this.paused = false,
    this.needsCare = false,
    this.state = const StudyState(),
    this.createdAt = 0,
    this.updatedAt = 0,
    this.archivedAt,
  });

  final String id;
  final String profileId;
  final String groupId;
  final String term;
  final String reading;
  final String meaningZh;
  final String example;
  final String source;
  final String note;
  final String? imagePath;
  final String? imageEmoji;
  final String? audioPath;
  final String? imageAbsolutePath;

  /// 320px thumbnail stored next to the image (product design 10.5).
  final String? imageThumbAbsolutePath;
  final String? audioAbsolutePath;
  final bool imageMissing;
  final bool audioMissing;
  final bool usable;
  final String prompt;
  final String stage;
  final bool paused;
  final bool needsCare;
  final StudyState state;
  final int createdAt;
  final int updatedAt;
  final int? archivedAt;

  bool get isArchived => archivedAt != null;
  bool get hasImage =>
      imageEmoji != null ||
      (imageAbsolutePath != null && !imageMissing);

  factory WordCard.fromJson(Map<String, dynamic> json) {
    return WordCard(
      id: asString(json['id']),
      profileId: asString(json['profile_id']),
      groupId: asString(json['group_id']),
      term: asString(json['term']),
      reading: asString(json['reading']),
      meaningZh: asString(json['meaning_zh']),
      example: asString(json['example']),
      source: asString(json['source']),
      note: asString(json['note']),
      imagePath: asStringOrNull(json['image_path']),
      imageEmoji: asStringOrNull(json['image_emoji']),
      audioPath: asStringOrNull(json['audio_path']),
      imageAbsolutePath: asStringOrNull(json['image_absolute_path']),
      imageThumbAbsolutePath: asStringOrNull(json['image_thumb_absolute_path']),
      audioAbsolutePath: asStringOrNull(json['audio_absolute_path']),
      imageMissing: asBool(json['image_missing']),
      audioMissing: asBool(json['audio_missing']),
      usable: asBool(json['usable'], true),
      prompt: asString(json['prompt'], 'word_to_meaning'),
      stage: asString(json['stage'], 'seed'),
      paused: asBool(json['paused']),
      needsCare: asBool(json['needs_care']),
      state: StudyState.fromJson(asMapOrNull(json['state']) ?? const {}),
      createdAt: asInt(json['created_at']),
      updatedAt: asInt(json['updated_at']),
      archivedAt: asIntOrNull(json['archived_at']),
    );
  }
}

class HomeSummary {
  const HomeSummary({
    this.dueCount = 0,
    this.availableNewCount = 0,
    this.batchSize = 0,
    this.totalCards = 0,
    this.estimatedMinutes = 0,
    this.backlogged = false,
    this.allowanceExhausted = false,
    this.hasAnyCards = false,
    this.state = 'empty',
  });

  final int dueCount;
  final int availableNewCount;
  final int batchSize;
  final int totalCards;
  final int estimatedMinutes;
  final bool backlogged;
  final bool allowanceExhausted;
  final bool hasAnyCards;
  final String state;

  factory HomeSummary.fromJson(Map<String, dynamic> json) {
    return HomeSummary(
      dueCount: asInt(json['due_count']),
      availableNewCount: asInt(json['available_new_count']),
      batchSize: asInt(json['batch_size']),
      totalCards: asInt(json['total_cards']),
      estimatedMinutes: asInt(json['estimated_minutes']),
      backlogged: asBool(json['backlogged']),
      allowanceExhausted: asBool(json['allowance_exhausted']),
      hasAnyCards: asBool(json['has_any_cards']),
      state: asString(json['state'], 'empty'),
    );
  }
}

class DictationPlan {
  const DictationPlan({
    this.availableCount = 0,
    this.cards = const [],
  });

  final int availableCount;
  final List<WordCard> cards;

  bool get isEmpty => cards.isEmpty;

  factory DictationPlan.fromJson(Map<String, dynamic> json) {
    return DictationPlan(
      availableCount: asInt(json['available_count']),
      cards: asList(json['cards'])
          .map((item) => WordCard.fromJson(asMap(item)))
          .toList(),
    );
  }
}

class GardenSummary {
  const GardenSummary({
    this.totalCount = 0,
    this.sproutingCount = 0,
    this.bloomingCount = 0,
    this.needsCareCount = 0,
  });

  final int totalCount;
  final int sproutingCount;
  final int bloomingCount;
  final int needsCareCount;

  factory GardenSummary.fromJson(Map<String, dynamic> json) {
    return GardenSummary(
      totalCount: asInt(json['total_count']),
      sproutingCount: asInt(json['sprouting_count']),
      bloomingCount: asInt(json['blooming_count']),
      needsCareCount: asInt(json['needs_care_count']),
    );
  }
}

/// One page of the v1.4.1 garden browser plus the counts the toolbar needs.
class GardenPage {
  const GardenPage({
    this.cards = const [],
    this.total = 0,
    this.scopeTotal = 0,
    this.letters = const {},
  });

  final List<WordCard> cards;

  /// Cards matching every filter, including the selected letter.
  final int total;

  /// Cards in the chosen group scope before search/stage/letter.
  final int scopeTotal;

  /// Uppercase A-Z or `#` to counts under the current search/stage filters.
  final Map<String, int> letters;

  int countFor(String key) => letters[key] ?? 0;
}

class ReviewLog {
  const ReviewLog({
    required this.id,
    required this.cardId,
    required this.rating,
    required this.reviewedAt,
    required this.stateBefore,
    required this.stateAfter,
    required this.intervalBefore,
    required this.intervalAfter,
    required this.easeBefore,
    required this.easeAfter,
    required this.promptKind,
    this.dueAfter = 0,
    this.applied = true,
    this.revertedAt,
    this.recallMs,
    this.answerMs,
  });

  final String id;
  final String cardId;
  final String rating;
  final int reviewedAt;
  final String stateBefore;
  final String stateAfter;
  final int intervalBefore;
  final int intervalAfter;
  final double easeBefore;
  final double easeAfter;
  final String promptKind;
  final int dueAfter;

  /// v1.3: a review that was undone keeps its original log row but is no
  /// longer counted as an effective rating.
  final bool applied;
  final int? revertedAt;
  final int? recallMs;
  final int? answerMs;

  bool get isReverted => !applied && revertedAt != null;

  factory ReviewLog.fromJson(Map<String, dynamic> json) {
    return ReviewLog(
      id: asString(json['id']),
      cardId: asString(json['card_id']),
      rating: asString(json['rating']),
      reviewedAt: asInt(json['reviewed_at']),
      stateBefore: asString(json['state_before']),
      stateAfter: asString(json['state_after']),
      intervalBefore: asInt(json['interval_before']),
      intervalAfter: asInt(json['interval_after']),
      easeBefore: asDouble(json['ease_before'], 2.5),
      easeAfter: asDouble(json['ease_after'], 2.5),
      promptKind: asString(json['prompt_kind']),
      dueAfter: asInt(json['due_after']),
      // Older backups do not carry these columns, so keep them optional.
      applied: asBool(json['applied'], true),
      revertedAt: asIntOrNull(json['reverted_at']),
      recallMs: asIntOrNull(json['recall_ms']),
      answerMs: asIntOrNull(json['answer_ms']),
    );
  }
}

/// A saved inbox draft. Drafts stay out of the garden and the review queue
/// until they are converted into a real card.
class InboxDraft {
  const InboxDraft({
    required this.id,
    required this.profileId,
    required this.term,
    this.groupId,
    this.reading = '',
    this.meaningZh = '',
    this.imageEmoji,
    this.example = '',
    this.source = '',
    this.note = '',
    this.imageAbsolutePath,
    this.audioAbsolutePath,
    this.imageMissing = false,
    this.audioMissing = false,
    this.createdAt = 0,
    this.updatedAt = 0,
  });

  final String id;
  final String profileId;
  final String? groupId;
  final String term;
  final String reading;
  final String meaningZh;
  final String? imageEmoji;
  final String example;
  final String source;
  final String note;
  final String? imageAbsolutePath;
  final String? audioAbsolutePath;
  final bool imageMissing;
  final bool audioMissing;
  final int createdAt;
  final int updatedAt;

  bool get hasMeaning => meaningZh.isNotEmpty;
  bool get hasImage =>
      (imageEmoji != null && imageEmoji!.isNotEmpty) ||
      (imageAbsolutePath != null && !imageMissing);
  bool get hasAudio => audioAbsolutePath != null && !audioMissing;

  /// A draft only needs an English word to be saved, but it has to gain a
  /// meaning or a picture before it can become a card.
  bool get needsDetails => !hasMeaning && !hasImage;

  factory InboxDraft.fromJson(Map<String, dynamic> json) {
    return InboxDraft(
      id: asString(json['id']),
      profileId: asString(json['profile_id']),
      groupId: asStringOrNull(json['group_id']),
      term: asString(json['term']),
      reading: asString(json['reading']),
      meaningZh: asString(json['meaning_zh']),
      imageEmoji: asStringOrNull(json['image_emoji']),
      example: asString(json['example']),
      source: asString(json['source']),
      note: asString(json['note']),
      imageAbsolutePath: asStringOrNull(json['image_absolute_path']),
      audioAbsolutePath: asStringOrNull(json['audio_absolute_path']),
      imageMissing: asBool(json['image_missing']),
      audioMissing: asBool(json['audio_missing']),
      createdAt: asInt(json['created_at']),
      updatedAt: asInt(json['updated_at']),
    );
  }
}

/// Request payload for `inbox.save`. Omitting [draftId] creates a new draft;
/// omitting [groupId] clears the suggested group on the server.
class InboxDraftInput {
  const InboxDraftInput({
    this.draftId,
    this.groupId,
    required this.term,
    this.reading = '',
    this.meaningZh = '',
    this.imageEmoji = '',
    this.imageSourcePath,
    this.audioSourcePath,
    this.keepExistingImage = false,
    this.keepExistingAudio = false,
    this.example = '',
    this.source = '',
    this.note = '',
  });

  final String? draftId;
  final String? groupId;
  final String term;
  final String reading;
  final String meaningZh;
  final String imageEmoji;
  final String? imageSourcePath;
  final String? audioSourcePath;
  final bool keepExistingImage;
  final bool keepExistingAudio;
  final String example;
  final String source;
  final String note;

  Map<String, dynamic> toJson() => {
        if (draftId != null) 'draft_id': draftId,
        'group_id': groupId,
        'term': term,
        'reading': reading,
        'meaning_zh': meaningZh,
        'image_emoji': imageEmoji,
        'image_source_path': imageSourcePath,
        'audio_source_path': audioSourcePath,
        'keep_existing_image': keepExistingImage,
        'keep_existing_audio': keepExistingAudio,
        'example': example,
        'source': source,
        'note': note,
      };
}

/// Result of `study.undo`: the reverted log plus the item parked back on the
/// answer side so the UI can re-rate it without another `study.reveal`.
class ReviewUndoOutcome {
  const ReviewUndoOutcome({
    required this.log,
    required this.item,
    required this.card,
    this.reviewedCount = 0,
    this.remaining = 0,
    this.distinctCards = 0,
    this.bloomedCards = 0,
    this.completed = false,
  });

  final ReviewLog log;
  final SessionItem item;
  final WordCard card;
  final int reviewedCount;
  final int remaining;
  final int distinctCards;
  final int bloomedCards;
  final bool completed;

  factory ReviewUndoOutcome.fromJson(Map<String, dynamic> json) {
    return ReviewUndoOutcome(
      log: ReviewLog.fromJson(asMap(json['log'])),
      item: SessionItem.fromJson(asMap(json['item'])),
      card: WordCard.fromJson(asMap(json['card'])),
      reviewedCount: asInt(json['reviewed_count']),
      remaining: asInt(json['remaining']),
      distinctCards: asInt(json['distinct_cards']),
      bloomedCards: asInt(json['bloomed_cards']),
      completed: asBool(json['completed']),
    );
  }
}

class SessionItem {
  const SessionItem({
    required this.itemId,
    required this.cardId,
    required this.prompt,
    required this.card,
  });

  final String itemId;
  final String cardId;
  final String prompt;
  final WordCard card;

  factory SessionItem.fromJson(Map<String, dynamic> json) {
    return SessionItem(
      itemId: asString(json['item_id']),
      cardId: asString(json['card_id']),
      prompt: asString(json['prompt'], 'word_to_meaning'),
      card: WordCard.fromJson(asMap(json['card'])),
    );
  }
}

class SessionPlan {
  const SessionPlan({
    required this.sessionId,
    required this.current,
    this.totalStart = 0,
    this.dueCount = 0,
    this.newCount = 0,
    this.position = 1,
  });

  final String sessionId;
  final SessionItem current;
  final int totalStart;
  final int dueCount;
  final int newCount;
  final int position;

  factory SessionPlan.fromJson(Map<String, dynamic> json) {
    return SessionPlan(
      sessionId: asString(json['session_id']),
      current: SessionItem.fromJson(asMap(json['current'])),
      totalStart: asInt(json['total_start']),
      dueCount: asInt(json['due_count']),
      newCount: asInt(json['new_count']),
      position: asInt(json['position'], 1),
    );
  }
}

class ReviewOutcome {
  const ReviewOutcome({
    required this.log,
    required this.card,
    this.duplicate = false,
    this.next,
    this.reviewedCount = 0,
    this.remaining = 0,
    this.distinctCards = 0,
    this.bloomedCards = 0,
    this.completed = false,
  });

  final ReviewLog log;
  final WordCard card;
  final bool duplicate;
  final SessionItem? next;
  final int reviewedCount;
  final int remaining;
  final int distinctCards;
  final int bloomedCards;
  final bool completed;

  factory ReviewOutcome.fromJson(Map<String, dynamic> json) {
    final next = asMapOrNull(json['next']);
    return ReviewOutcome(
      log: ReviewLog.fromJson(asMap(json['log'])),
      card: WordCard.fromJson(asMap(json['card'])),
      duplicate: asBool(json['duplicate']),
      next: next == null ? null : SessionItem.fromJson(next),
      reviewedCount: asInt(json['reviewed_count']),
      remaining: asInt(json['remaining']),
      distinctCards: asInt(json['distinct_cards']),
      bloomedCards: asInt(json['bloomed_cards']),
      completed: asBool(json['completed']),
    );
  }
}

class ParentOverview {
  const ParentOverview({
    this.totalCount = 0,
    this.dueCount = 0,
    this.pendingCount = 0,
    this.addedThisWeek = 0,
    this.needsCareCount = 0,
    this.backlogCount = 0,
    this.suggestedDays = 0,
    this.recent = const [],
    this.needsCare = const [],
  });

  final int totalCount;
  final int dueCount;
  final int pendingCount;
  final int addedThisWeek;
  final int needsCareCount;
  final int backlogCount;
  final int suggestedDays;
  final List<WordCard> recent;
  final List<WordCard> needsCare;

  factory ParentOverview.fromJson(Map<String, dynamic> json) {
    return ParentOverview(
      totalCount: asInt(json['total_count']),
      dueCount: asInt(json['due_count']),
      pendingCount: asInt(json['pending_count']),
      addedThisWeek: asInt(json['added_this_week']),
      needsCareCount: asInt(json['needs_care_count']),
      backlogCount: asInt(json['backlog_count']),
      suggestedDays: asInt(json['suggested_days']),
      recent: asList(json['recent'])
          .map((item) => WordCard.fromJson(asMap(item)))
          .toList(),
      needsCare: asList(json['needs_care'])
          .map((item) => WordCard.fromJson(asMap(item)))
          .toList(),
    );
  }
}

class BackupSnapshot {
  const BackupSnapshot({
    required this.path,
    this.createdAt = 0,
    this.bytes = 0,
  });

  final String path;
  final int createdAt;
  final int bytes;

  factory BackupSnapshot.fromJson(Map<String, dynamic> json) {
    return BackupSnapshot(
      path: asString(json['path']),
      createdAt: asInt(json['created_at']),
      bytes: asInt(json['bytes']),
    );
  }
}

class BackupPreflight {
  const BackupPreflight({
    this.valid = false,
    this.source = '',
    this.createdAt = 0,
    this.schemaVersion = 0,
    this.profileCount = 0,
    this.cardCount = 0,
    this.mediaCount = 0,
    this.profileNames = const [],
    this.missingMedia = const [],
    this.missingCards = const [],
    this.warnings = const [],
    this.path,
  });

  final bool valid;
  final String source;
  final int createdAt;
  final int schemaVersion;
  final int profileCount;
  final int cardCount;
  final int mediaCount;
  final List<String> profileNames;
  final List<String> missingMedia;
  final List<String> missingCards;
  final List<String> warnings;
  final String? path;

  factory BackupPreflight.fromJson(Map<String, dynamic> json) {
    return BackupPreflight(
      valid: asBool(json['valid']),
      source: asString(json['source']),
      createdAt: asInt(json['created_at']),
      schemaVersion: asInt(json['schema_version']),
      profileCount: asInt(json['profile_count']),
      cardCount: asInt(json['card_count']),
      mediaCount: asInt(json['media_count']),
      profileNames: asList(json['profile_names'])
          .map((item) => item.toString())
          .toList(),
      missingMedia: asList(json['missing_media'])
          .map((item) => item.toString())
          .toList(),
      missingCards: asList(json['missing_cards'])
          .map((item) => item.toString())
          .toList(),
      warnings:
          asList(json['warnings']).map((item) => item.toString()).toList(),
      path: asStringOrNull(json['path']),
    );
  }
}

/// Dictation compares only leading/trailing whitespace and English case.
/// Word-internal punctuation and letters still have to match exactly.
bool dictationAnswerMatches(String expected, String answer) {
  return expected.trim().toLowerCase() == answer.trim().toLowerCase();
}

String stageLabel(String stage) {
  switch (stage) {
    case 'seed':
      return '新芽';
    case 'sprout':
      return '发芽';
    case 'leaf':
      return '长叶';
    case 'bloom':
      return '开花';
    default:
      return '新芽';
  }
}

String stageEmoji(String stage) {
  switch (stage) {
    case 'seed':
      return '🌱';
    case 'sprout':
      return '🌿';
    case 'leaf':
      return '🍃';
    case 'bloom':
      return '🌼';
    default:
      return '🌱';
  }
}

String ratingLabel(String rating, {required bool child}) {
  switch (rating) {
    case 'again':
      return child ? '再想想' : '忘了';
    case 'hard':
      return '有点难';
    case 'good':
      return child ? '记住了' : '记得';
    case 'easy':
      return '太简单';
    default:
      return '';
  }
}

class CardDraft {
  const CardDraft({
    required this.groupId,
    required this.term,
    this.reading = '',
    this.meaningZh = '',
    this.imageEmoji = '',
    this.imageSourcePath,
    this.imageThumbSourcePath,
    this.audioSourcePath,
    this.keepExistingImage = false,
    this.keepExistingAudio = false,
    this.example = '',
    this.source = '',
    this.note = '',
  });

  final String groupId;
  final String term;
  final String reading;
  final String meaningZh;
  final String imageEmoji;
  final String? imageSourcePath;
  final String? imageThumbSourcePath;
  final String? audioSourcePath;
  final bool keepExistingImage;
  final bool keepExistingAudio;
  final String example;
  final String source;
  final String note;

  Map<String, dynamic> toJson() => {
        'group_id': groupId,
        'term': term,
        'reading': reading,
        'meaning_zh': meaningZh,
        'image_emoji': imageEmoji,
        'image_source_path': imageSourcePath,
        'image_thumb_source_path': imageThumbSourcePath,
        'audio_source_path': audioSourcePath,
        'keep_existing_image': keepExistingImage,
        'keep_existing_audio': keepExistingAudio,
        'example': example,
        'source': source,
        'note': note,
      };
}

/// What CardEditScreen hands back: either a real card, an inbox draft, or a
/// draft that was explicitly stored in the inbox.
class CardEditResult {
  const CardEditResult({this.card, this.draft, this.savedToInbox = false});

  const CardEditResult.card(WordCard card) : this(card: card);

  const CardEditResult.savedDraft(InboxDraft draft)
      : this(draft: draft, savedToInbox: true);

  final WordCard? card;
  final InboxDraft? draft;
  final bool savedToInbox;
}

ProfileSettings settingsForMode(String mode) {
  if (mode == 'adult') {
    return const ProfileSettings(
      direction: 'word_to_meaning',
      newPerDay: 5,
      sessionChunk: 12,
      extraGrades: true,
      maxIntervalDays: 365,
    );
  }
  return const ProfileSettings(
    direction: 'image_to_word',
    newPerDay: 2,
    sessionChunk: 8,
    extraGrades: false,
    maxIntervalDays: 180,
  );
}

class DictionarySense {
  const DictionarySense({
    required this.word,
    this.phonetic = '',
    this.translation = '',
    this.meanings = const [],
    this.definition = '',
  });

  final String word;
  final String phonetic;
  final String translation;
  final List<String> meanings;
  final String definition;

  factory DictionarySense.fromJson(Map<String, dynamic> json) {
    return DictionarySense(
      word: asString(json['word']),
      phonetic: asString(json['phonetic']),
      translation: asString(json['translation']),
      meanings: asList(json['meanings']).map((item) => asString(item)).toList(),
      definition: asString(json['definition']),
    );
  }
}

class DictionaryLookup {
  const DictionaryLookup({
    this.available = false,
    this.path = '',
    this.reason = '',
    this.query = '',
    this.direction = 'en-zh',
    this.entries = const [],
  });

  final bool available;
  final String path;
  final String reason;
  final String query;

  /// `en-zh` for a headword lookup, `zh-en` when the query contains CJK.
  final String direction;
  final List<DictionarySense> entries;

  bool get isReverse => direction == 'zh-en';

  factory DictionaryLookup.fromJson(Map<String, dynamic> json) {
    return DictionaryLookup(
      available: asBool(json['available']),
      path: asString(json['path']),
      reason: asString(json['reason']),
      query: asString(json['query']),
      direction: asString(json['direction'], 'en-zh'),
      entries: asList(json['entries'])
          .map((item) => DictionarySense.fromJson(asMap(item)))
          .toList(),
    );
  }
}

class SyncDevice {
  const SyncDevice({
    required this.id,
    required this.name,
    this.pairedAt = 0,
    this.lastSeenAt = 0,
    this.revokedAt,
  });

  final String id;
  final String name;
  final int pairedAt;
  final int lastSeenAt;
  final int? revokedAt;

  bool get isRevoked => revokedAt != null;

  factory SyncDevice.fromJson(Map<String, dynamic> json) {
    return SyncDevice(
      id: asString(json['id']),
      name: asString(json['name'], '电视'),
      pairedAt: asInt(json['paired_at']),
      lastSeenAt: asInt(json['last_seen_at']),
      revokedAt: asIntOrNull(json['revoked_at']),
    );
  }
}

class SyncLease {
  const SyncLease({
    required this.id,
    this.deviceId = '',
    this.createdAt = 0,
    this.expiresAt = 0,
    this.cardCount = 0,
  });

  final String id;
  final String deviceId;
  final int createdAt;
  final int expiresAt;
  final int cardCount;

  bool get isExpired => expiresAt > 0 && expiresAt < DateTime.now().millisecondsSinceEpoch;

  factory SyncLease.fromJson(Map<String, dynamic> json) {
    return SyncLease(
      id: asString(json['id']),
      deviceId: asString(json['device_id']),
      createdAt: asInt(json['created_at']),
      expiresAt: asInt(json['expires_at']),
      cardCount: asInt(json['card_count']),
    );
  }
}

class SyncStatus {
  const SyncStatus({
    this.enabled = false,
    this.running = false,
    this.paused = false,
    this.port = 47820,
    this.host = '',
    this.deviceName = '',
    this.hosts = const [],
    this.profileId,
    this.groupId,
    this.profileName = '',
    this.groupName = '',
    this.devices = const [],
    this.activeLease,
    this.batchCardCount = 0,
    this.error = '',
  });

  final bool enabled;
  final bool running;
  /// True when the user paused sharing from the home toggle. The saved
  /// settings stay enabled so the icon can resume without reconfiguring.
  final bool paused;
  final int port;
  final String host;
  final String deviceName;
  final List<String> hosts;
  final String? profileId;
  final String? groupId;
  final String profileName;
  final String groupName;
  final List<SyncDevice> devices;
  final SyncLease? activeLease;
  final int batchCardCount;
  final String error;

  String get address => host.isEmpty ? '—' : '$host:$port';

  SyncDevice? deviceById(String id) {
    for (final device in devices) {
      if (device.id == id) {
        return device;
      }
    }
    return null;
  }

  factory SyncStatus.fromJson(Map<String, dynamic> json) {
    return SyncStatus(
      enabled: asBool(json['enabled']),
      running: asBool(json['running']),
      paused: asBool(json['paused']),
      port: asInt(json['port'], 47820),
      host: asString(json['host']),
      deviceName: asString(json['device_name']),
      hosts: asList(json['hosts']).map((item) => asString(item)).toList(),
      profileId: asStringOrNull(json['profile_id']),
      groupId: asStringOrNull(json['group_id']),
      profileName: asString(json['profile_name']),
      groupName: asString(json['group_name']),
      devices: asList(json['devices'])
          .map((item) => SyncDevice.fromJson(asMap(item)))
          .toList(),
      activeLease: asMapOrNull(json['active_lease']) == null
          ? null
          : SyncLease.fromJson(asMap(json['active_lease'])),
      batchCardCount: asInt(json['batch_card_count']),
      error: asString(json['error']),
    );
  }
}

class DiscoveredTv {
  const DiscoveredTv({
    required this.pairingId,
    required this.name,
    required this.host,
    required this.port,
    this.expiresAt = 0,
  });

  final String pairingId;
  final String name;
  final String host;
  final int port;
  final int expiresAt;

  factory DiscoveredTv.fromJson(Map<String, dynamic> json) {
    return DiscoveredTv(
      pairingId: asString(json['pairing_id']),
      name: asString(json['name'], '电视'),
      host: asString(json['host']),
      port: asInt(json['port'], 47831),
      expiresAt: asInt(json['expires_at']),
    );
  }
}
