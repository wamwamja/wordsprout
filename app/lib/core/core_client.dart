import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:ffi/ffi.dart';

import '../models/json.dart';
import '../models/models.dart';
import 'ffi_bindings.dart';

export 'ffi_bindings.dart' show CoreException;

class AppInfo {
  const AppInfo({
    required this.version,
    required this.deviceId,
    required this.deviceName,
    required this.dataRoot,
    required this.generation,
    required this.now,
    required this.localDate,
    required this.lastWarning,
    this.degraded = false,
    this.recoveryReason = '',
  });

  final String version;
  final String deviceId;
  final String deviceName;
  final String dataRoot;
  final String generation;
  final int now;
  final String localDate;
  final String lastWarning;

  /// True when the user database could not be opened. The client can still
  /// list snapshots and restore a snapshot or backup file (product design 6.8).
  final bool degraded;
  final String recoveryReason;

  AppInfo copyWith({String? lastWarning}) {
    return AppInfo(
      version: version,
      deviceId: deviceId,
      deviceName: deviceName,
      dataRoot: dataRoot,
      generation: generation,
      now: now,
      localDate: localDate,
      lastWarning: lastWarning ?? this.lastWarning,
      degraded: degraded,
      recoveryReason: recoveryReason,
    );
  }

  factory AppInfo.fromJson(Map<String, dynamic> json) {
    return AppInfo(
      version: asString(json['version']),
      deviceId: asString(json['device_id']),
      deviceName: asString(json['device_name']),
      dataRoot: asString(json['data_root']),
      generation: asString(json['generation']),
      now: asInt(json['now']),
      localDate: asString(json['local_date']),
      lastWarning: asString(json['last_warning']),
      degraded: json['degraded'] == true,
      recoveryReason: asString(json['recovery_reason']),
    );
  }
}

/// A C ABI call prepared for another isolate. The handle address stays valid
/// because the owning [CoreClient] is not closed while the call runs.
class _BackgroundCall {
  const _BackgroundCall(this.address, this.libraryPath, this.method, this.payload);

  final int address;
  final String? libraryPath;
  final String method;
  final String payload;
}

String _runBackgroundCall(_BackgroundCall call) {
  final bindings = CoreBindings.load(explicitPath: call.libraryPath);
  final core = Pointer<WsCore>.fromAddress(call.address);
  return CoreClient._invokeRaw(bindings, core, call.method, call.payload);
}

class CoreClient {
  CoreClient._(this._bindings, this._core, this.dataRoot, this._libraryPath,
      {bool attached = false})
      : _attached = attached;

  final CoreBindings _bindings;
  final Pointer<WsCore> _core;
  final String dataRoot;
  final String? _libraryPath;
  final bool _attached;
  bool _closed = false;

  static String defaultDataRoot() {
    final override = Platform.environment['WORDSPROUT_DATA_DIR'];
    if (override != null && override.isNotEmpty) {
      return override;
    }
    if (Platform.isWindows) {
      final localAppData = Platform.environment['LOCALAPPDATA'];
      if (localAppData == null || localAppData.isEmpty) {
        throw const CoreException(9, '无法确定 Windows 本地应用数据目录');
      }
      return '$localAppData/WordSprout';
    }
    final home = Platform.environment['HOME'];
    if (home == null || home.isEmpty) {
      throw const CoreException(9, '无法确定用户目录');
    }
    return '$home/Library/Application Support/WordSprout';
  }

  /// Finds the read-only ECDICT database next to the app or in the repository.
  /// Returning null keeps manual entry available, exactly like a missing file.
  static String? defaultDictionaryPath() {
    final override = Platform.environment['WORDSPROUT_ECDICT'];
    if (override != null && override.isNotEmpty && File(override).existsSync()) {
      return override;
    }
    final executable = File(Platform.resolvedExecutable);
    final candidates = <String>[
      if (Platform.isWindows)
        '${executable.parent.path}/data/ecdict/ecdict.sqlite',
      '${executable.parent.parent.path}/Resources/ecdict/ecdict.sqlite',
      '${executable.parent.parent.path}/Resources/ecdict.sqlite',
      '${Directory.current.path}/../resources/ecdict/ecdict.sqlite',
      '${Directory.current.path}/resources/ecdict/ecdict.sqlite',
    ];
    for (final candidate in candidates) {
      if (File(candidate).existsSync()) {
        return File(candidate).absolute.path;
      }
    }
    return null;
  }

  factory CoreClient.open({
    String? dataRoot,
    String? libraryPath,
    String? dictionaryPath,
  }) {
    final root = dataRoot ?? defaultDataRoot();
    Directory(root).createSync(recursive: true);
    final bindings = CoreBindings.load(explicitPath: libraryPath);
    final rootPointer = root.toNativeUtf8();
    final versionPointer = '1.6.4'.toNativeUtf8();
    final dictionary = dictionaryPath ?? defaultDictionaryPath();
    final dictionaryPointer = dictionary == null || dictionary.isEmpty
        ? nullptr.cast<Utf8>()
        : dictionary.toNativeUtf8();
    final error = calloc<WsError>();
    try {
      final core = bindings.openV2(
          rootPointer, versionPointer, dictionaryPointer, error);
      if (core.address == 0) {
        throw _readError(error);
      }
      return CoreClient._(bindings, core, root, libraryPath);
    } finally {
      malloc.free(rootPointer);
      malloc.free(versionPointer);
      if (dictionaryPointer.address != 0) {
        malloc.free(dictionaryPointer);
      }
      bindings.errorFree(error);
      calloc.free(error);
    }
  }

  /// Attaches to a core that a native host (Android's Kotlin CoreHost) already
  /// opened. The handle stays alive while the process lives, so closing the
  /// client only detaches: TV sharing must survive the Flutter engine.
  factory CoreClient.attach({
    required int address,
    required String dataRoot,
    String? libraryPath,
  }) {
    if (address == 0) {
      throw const CoreException(12, '核心尚未打开');
    }
    final bindings = CoreBindings.load(explicitPath: libraryPath);
    return CoreClient._(
        bindings, Pointer<WsCore>.fromAddress(address), dataRoot, libraryPath,
        attached: true);
  }

  String get coreVersion => _bindings.versionString;

  /// The device display name reported by the core (used by the TV host list).
  String get deviceName =>
      asString(asMap(call('app.info'))['device_name']);

  dynamic call(String method, [Map<String, dynamic>? request]) {
    if (_closed) {
      throw const CoreException(12, '核心已经关闭');
    }
    return jsonDecode(
        _invokeRaw(_bindings, _core, method, jsonEncode(request ?? const {})));
  }

  /// Runs a command on a worker isolate. Backup export, preflight and restore
  /// touch many files and must not freeze the UI (product design 10.3).
  Future<dynamic> callInBackground(
      String method, Map<String, dynamic> request) async {
    if (_closed) {
      throw const CoreException(12, '核心已经关闭');
    }
    final call = _BackgroundCall(
        _core.address, _libraryPath, method, jsonEncode(request));
    final text = await Isolate.run(() => _runBackgroundCall(call));
    return jsonDecode(text);
  }

  static String _invokeRaw(CoreBindings bindings, Pointer<WsCore> core,
      String method, String payload) {
    final methodPointer = method.toNativeUtf8();
    final requestPointer = payload.toNativeUtf8();
    final error = calloc<WsError>();
    try {
      final result = bindings.call(core, methodPointer, requestPointer, error);
      if (result.address == 0) {
        throw _readError(error);
      }
      final text = result.toDartString();
      bindings.stringFree(result);
      return text;
    } finally {
      malloc.free(methodPointer);
      malloc.free(requestPointer);
      bindings.errorFree(error);
      calloc.free(error);
    }
  }

  static CoreException _readError(Pointer<WsError> error) {
    final code = error.ref.code;
    final message =
        error.ref.message.address == 0 ? '核心调用失败' : error.ref.message.toDartString();
    final detail =
        error.ref.detail.address == 0 ? '' : error.ref.detail.toDartString();
    return CoreException(code, message, detail);
  }

  AppInfo appInfo() => AppInfo.fromJson(asMap(call('app.info')));

  /// Clears every on-device profile, card, media file, snapshot and backup.
  /// `confirm` must be the literal `删除`.
  void wipeLocalData(String confirm) {
    call('app.wipeLocalData', {'confirm': confirm});
  }

  Profile getProfile(String profileId) {
    return Profile.fromJson(
        asMap(call('profiles.get', {'profile_id': profileId})));
  }

  List<ProfileSummary> listProfiles() {
    return asList(call('profiles.list'))
        .map((item) => ProfileSummary.fromJson(asMap(item)))
        .toList();
  }

  Profile createProfile({
    required String name,
    required String avatar,
    required String mode,
  }) {
    return Profile.fromJson(asMap(call('profiles.create', {
      'name': name,
      'avatar': avatar,
      'mode': mode,
    })));
  }

  Profile updateProfile(Profile profile) {
    final request = profile.toJson();
    request['profile_id'] = profile.id;
    request['settings'] = profile.settings.toJson();
    request['active_group_id'] = profile.activeGroupId;
    return Profile.fromJson(asMap(call('profiles.update', request)));
  }

  Profile setActiveGroup(String profileId, String? groupId) {
    return Profile.fromJson(asMap(call('profiles.setActiveGroup', {
      'profile_id': profileId,
      'group_id': groupId,
    })));
  }

  void deleteProfile(String profileId, String confirmName) {
    call('profiles.delete', {
      'profile_id': profileId,
      'confirm_name': confirmName,
    });
  }

  List<GroupSummary> listGroups(String profileId,
      {bool includeArchived = false}) {
    return asList(call('groups.list', {
      'profile_id': profileId,
      'include_archived': includeArchived,
    }))
        .map((item) => GroupSummary.fromJson(asMap(item)))
        .toList();
  }

  Group createGroup(String profileId, String name) {
    return Group.fromJson(asMap(call('groups.create', {
      'profile_id': profileId,
      'name': name,
    })));
  }

  Group renameGroup(String profileId, String groupId, String name) {
    return Group.fromJson(asMap(call('groups.rename', {
      'profile_id': profileId,
      'group_id': groupId,
      'name': name,
    })));
  }

  void archiveGroup(String profileId, String groupId) {
    call('groups.archive', {'profile_id': profileId, 'group_id': groupId});
  }

  void restoreGroup(String profileId, String groupId) {
    call('groups.restore', {'profile_id': profileId, 'group_id': groupId});
  }

  void deleteGroup(String profileId, String groupId) {
    call('groups.delete', {'profile_id': profileId, 'group_id': groupId});
  }

  List<WordCard> listCards(
    String profileId, {
    String? groupId,
    String search = '',
    String? stage,
    bool needsCare = false,
    bool includeArchived = false,
    bool archivedOnly = false,
    bool pausedOnly = false,
    String sort = 'recent',
    int limit = 100,
    int offset = 0,
  }) {
    return asList(call('cards.list', {
      'profile_id': profileId,
      if (groupId != null) 'group_id': groupId,
      'search': search,
      if (stage != null) 'stage': stage,
      'needs_care': needsCare,
      'include_archived': includeArchived,
      'archived_only': archivedOnly,
      'paused_only': pausedOnly,
      'sort': sort,
      'limit': limit,
      'offset': offset,
    }))
        .map((item) => WordCard.fromJson(asMap(item)))
        .toList();
  }

  GardenPage browseCards(
    String profileId, {
    String? groupId,
    String search = '',
    String? stage,
    String? letter,
    bool needsCare = false,
    bool includeArchived = false,
    bool archivedOnly = false,
    bool pausedOnly = false,
    String sort = 'recent',
    int limit = 60,
    int offset = 0,
  }) {
    final json = asMap(call('garden.browse', {
      'profile_id': profileId,
      if (groupId != null) 'group_id': groupId,
      'search': search,
      if (stage != null) 'stage': stage,
      if (letter != null) 'letter': letter,
      'needs_care': needsCare,
      'include_archived': includeArchived,
      'archived_only': archivedOnly,
      'paused_only': pausedOnly,
      'sort': sort,
      'limit': limit,
      'offset': offset,
    }));
    final letters = <String, int>{};
    final rawLetters = asMapOrNull(json['letters']);
    if (rawLetters != null) {
      for (final entry in rawLetters.entries) {
        letters[entry.key] = asInt(entry.value);
      }
    }
    return GardenPage(
      cards: asList(json['cards'])
          .map((item) => WordCard.fromJson(asMap(item)))
          .toList(growable: false),
      total: asInt(json['total']),
      scopeTotal: asInt(json['scope_total']),
      letters: letters,
    );
  }

  WordCard getCard(String profileId, String cardId,
      {bool includeArchived = true}) {
    return WordCard.fromJson(asMap(call('cards.get', {
      'profile_id': profileId,
      'card_id': cardId,
      'include_archived': includeArchived,
    })));
  }

  WordCard addCard(String profileId, CardDraft draft) {
    return WordCard.fromJson(asMap(call('cards.add', {
      'profile_id': profileId,
      ...draft.toJson(),
    })));
  }

  WordCard updateCard(String profileId, String cardId, CardDraft draft) {
    return WordCard.fromJson(asMap(call('cards.update', {
      'profile_id': profileId,
      'card_id': cardId,
      ...draft.toJson(),
    })));
  }

  void archiveCard(String profileId, String cardId) =>
      call('cards.archive', {'profile_id': profileId, 'card_id': cardId});

  void restoreCard(String profileId, String cardId) =>
      call('cards.restore', {'profile_id': profileId, 'card_id': cardId});

  void pauseCard(String profileId, String cardId) =>
      call('cards.pause', {'profile_id': profileId, 'card_id': cardId});

  void resumeCard(String profileId, String cardId) =>
      call('cards.resume', {'profile_id': profileId, 'card_id': cardId});

  void resetCard(String profileId, String cardId) =>
      call('cards.reset', {'profile_id': profileId, 'card_id': cardId});

  void deleteCard(String profileId, String cardId) =>
      call('cards.delete', {'profile_id': profileId, 'card_id': cardId});

  /// Copies a card's shared content (word, meaning, media, reading, example
  /// and source) into another profile's group. Personal notes, review history
  /// and study progress deliberately stay with the source card.
  WordCard copyCard(
    String profileId,
    String cardId, {
    required String targetProfileId,
    required String targetGroupId,
  }) {
    return WordCard.fromJson(asMap(call('cards.copy', {
      'profile_id': profileId,
      'card_id': cardId,
      'target_profile_id': targetProfileId,
      'target_group_id': targetGroupId,
    })));
  }

  List<InboxDraft> listInbox(String profileId) {
    return asList(call('inbox.list', {'profile_id': profileId}))
        .map((item) => InboxDraft.fromJson(asMap(item)))
        .toList();
  }

  InboxDraft saveInboxDraft(String profileId, InboxDraftInput draft) {
    return InboxDraft.fromJson(asMap(call('inbox.save', {
      'profile_id': profileId,
      ...draft.toJson(),
    })));
  }

  void deleteInboxDraft(String profileId, String draftId) =>
      call('inbox.delete', {'profile_id': profileId, 'draft_id': draftId});

  WordCard convertInboxDraft(
          String profileId, String draftId, String groupId) =>
      WordCard.fromJson(asMap(call('inbox.convert', {
        'profile_id': profileId,
        'draft_id': draftId,
        'group_id': groupId,
      })));

  List<ReviewLog> cardHistory(String profileId, String cardId,
      {int limit = 50}) {
    return asList(call('cards.history', {
      'profile_id': profileId,
      'card_id': cardId,
      'limit': limit,
    }))
        .map((item) => ReviewLog.fromJson(asMap(item)))
        .toList();
  }

  HomeSummary home(String profileId, String groupId) {
    return HomeSummary.fromJson(asMap(call('study.home', {
      'profile_id': profileId,
      'group_id': groupId,
    })));
  }

  DictationPlan dictation(String profileId, String groupId, int count) {
    return DictationPlan.fromJson(asMap(call('study.dictation', {
      'profile_id': profileId,
      'group_id': groupId,
      'count': count,
    })));
  }

  SessionPlan buildSession(String profileId, String groupId,
      {String? cardId, bool force = false}) {
    return SessionPlan.fromJson(asMap(call('study.buildSession', {
      'profile_id': profileId,
      'group_id': groupId,
      if (cardId != null) 'card_id': cardId,
      'force': force,
    })));
  }

  SessionItem reveal(String sessionId, String itemId) {
    return SessionItem.fromJson(asMap(call('study.reveal', {
      'session_id': sessionId,
      'item_id': itemId,
    })));
  }

  ReviewOutcome submit(
    String sessionId,
    String itemId,
    String eventId,
    String rating, {
    bool explicitExtra = false,
    int? elapsedMs,
    int? recallMs,
    int? answerMs,
  }) {
    return ReviewOutcome.fromJson(asMap(call('study.submit', {
      'session_id': sessionId,
      'item_id': itemId,
      'event_id': eventId,
      'rating': rating,
      'explicit_extra': explicitExtra,
      if (elapsedMs != null) 'elapsed_ms': elapsedMs,
      if (recallMs != null) 'recall_ms': recallMs,
      if (answerMs != null) 'answer_ms': answerMs,
    })));
  }

  void abandonSession(String sessionId) =>
      call('study.abandon', {'session_id': sessionId});

  /// Reverts the most recently saved rating of the current batch. On success
  /// the returned item is already on its answer side and can be rated again
  /// without calling [reveal].
  ReviewUndoOutcome undoLastReview(String sessionId) {
    return ReviewUndoOutcome.fromJson(
        asMap(call('study.undo', {'session_id': sessionId})));
  }

  Map<String, dynamic> studyStats(String profileId, String? groupId, {bool summaryOnly = false}) =>
      asMap(call('study.stats', {
        'profile_id': profileId,
        if (groupId != null) 'group_id': groupId,
        'summary_only': summaryOnly,
      }));

  Map<String, dynamic> dayRecords(String profileId, String? groupId, String date, int offset) =>
      asMap(call('study.dayRecords', {
        'profile_id': profileId,
        if (groupId != null) 'group_id': groupId,
        'date': date,
        'offset': offset,
      }));

  GardenSummary gardenSummary(String profileId, {String? groupId}) {
    return GardenSummary.fromJson(asMap(call('garden.summary', {
      'profile_id': profileId,
      if (groupId != null) 'group_id': groupId,
    })));
  }

  ParentOverview parentOverview(String profileId, {String? groupId}) {
    return ParentOverview.fromJson(asMap(call('parent.overview', {
      'profile_id': profileId,
      if (groupId != null) 'group_id': groupId,
    })));
  }

  List<BackupSnapshot> listSnapshots() {
    return asList(call('backup.snapshots'))
        .map((item) => BackupSnapshot.fromJson(asMap(item)))
        .toList();
  }

  BackupSnapshot createSnapshot() {
    return BackupSnapshot.fromJson(asMap(call('backup.createSnapshot')));
  }

  Future<BackupSnapshot> createSnapshotInBackground() async {
    return BackupSnapshot.fromJson(
        asMap(await callInBackground('backup.createSnapshot', const {})));
  }

  Future<BackupPreflight> exportBackupInBackground(String destination) async {
    return BackupPreflight.fromJson(asMap(await callInBackground(
        'backup.export', {'destination': destination})));
  }

  Future<BackupPreflight> preflightBackupInBackground(String zipPath) async {
    return BackupPreflight.fromJson(asMap(
        await callInBackground('backup.preflight', {'zip_path': zipPath})));
  }

  Future<BackupPreflight> preflightSnapshotInBackground(
      String snapshotPath) async {
    return BackupPreflight.fromJson(asMap(await callInBackground(
        'backup.preflightSnapshot', {'snapshot_path': snapshotPath})));
  }

  Future<BackupPreflight> restoreBackupInBackground(String zipPath) async {
    return BackupPreflight.fromJson(asMap(
        await callInBackground('backup.restore', {'zip_path': zipPath})));
  }

  Future<BackupPreflight> restoreSnapshotInBackground(
      String snapshotPath) async {
    return BackupPreflight.fromJson(asMap(await callInBackground(
        'backup.restoreSnapshot', {'snapshot_path': snapshotPath})));
  }

  BackupPreflight exportBackup(String destination) {
    return BackupPreflight.fromJson(
        asMap(call('backup.export', {'destination': destination})));
  }

  BackupPreflight preflightBackup(String zipPath) {
    return BackupPreflight.fromJson(
        asMap(call('backup.preflight', {'zip_path': zipPath})));
  }

  BackupPreflight preflightSnapshot(String snapshotPath) {
    return BackupPreflight.fromJson(asMap(
        call('backup.preflightSnapshot', {'snapshot_path': snapshotPath})));
  }

  BackupPreflight restoreBackup(String zipPath) {
    return BackupPreflight.fromJson(
        asMap(call('backup.restore', {'zip_path': zipPath})));
  }

  int cleanupOrphanMedia() {
    return asInt(asMap(call('backup.cleanupMedia'))['removed']);
  }

  BackupPreflight restoreSnapshot(String snapshotPath) {
    return BackupPreflight.fromJson(asMap(
        call('backup.restoreSnapshot', {'snapshot_path': snapshotPath})));
  }

  DictionaryLookup lookupWord(String word) {
    return DictionaryLookup.fromJson(
        asMap(call('dictionary.lookup', {'word': word})));
  }

  /// v1.4: app-wide illustration settings. The API key intentionally lives in
  /// the platform credential store, never in the core database or backups.
  IllustrationSettings illustrationConfig() {
    return IllustrationSettings.fromJson(asMap(call('illustration.config')));
  }

  IllustrationSettings configureIllustration({
    required String provider,
    required String model,
    String baseUrl = '',
  }) {
    return IllustrationSettings.fromJson(asMap(call('illustration.configure', {
      'provider': provider,
      'model': model,
      'base_url': baseUrl,
    })));
  }

  SyncStatus syncStatus() => SyncStatus.fromJson(asMap(call('sync.status')));

  SyncStatus setSyncPaused(bool paused) {
    return SyncStatus.fromJson(
        asMap(call('sync.setPaused', {'paused': paused})));
  }

  /// Dismisses the one-shot restore/migration warning in the core.
  void clearWarning() => call('app.clearWarning');

  SyncStatus configureSync({
    bool? enabled,
    int? port,
    String? profileId,
    String? groupId,
  }) {
    return SyncStatus.fromJson(asMap(call('sync.configure', {
      if (enabled != null) 'enabled': enabled,
      if (port != null) 'port': port,
      if (profileId != null) 'profile_id': profileId,
      if (groupId != null) 'group_id': groupId,
    })));
  }

  List<DiscoveredTv> discoverTvs() {
    return asList(call('sync.discover'))
        .map((item) => DiscoveredTv.fromJson(asMap(item)))
        .toList();
  }

  SyncDevice pairTv(String pairingId, String code) {
    final result = asMap(call('sync.pair', {
      'pairing_id': pairingId,
      'code': code,
    }));
    return SyncDevice.fromJson(asMap(result['device']));
  }

  void revokeTv(String deviceId) =>
      call('sync.revokeDevice', {'device_id': deviceId});

  void endTvLease() => call('sync.endLease');

  void close() {
    if (_closed) {
      return;
    }
    _closed = true;
    if (_attached) {
      // The native host owns the handle; never close it from Dart.
      return;
    }
    _bindings.close(_core);
  }
}

String newUuid() {
  final random = Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex =
      bytes.map((value) => value.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
      '${hex.substring(12, 16)}-${hex.substring(16, 20)}-'
      '${hex.substring(20, 32)}';
}
