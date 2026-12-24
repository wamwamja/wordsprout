import 'dart:async';

import 'package:flutter/widgets.dart';

import '../core/core_client.dart';
import '../models/models.dart';
import '../services/platform_service.dart';
import '../services/replication_service.dart';

enum AppPhase { loading, error, recovery, onboarding, profiles, home }

/// Garden view mode and sort, remembered per profile for this app run only
/// (product design 12.5).
class GardenPrefs {
  const GardenPrefs({required this.listView, required this.sort});

  final bool listView;
  final String sort;
}

class AppState extends ChangeNotifier {
  AppState({CoreClient? client, String? preferredDeviceName})
      : _client = client,
        _preferredDeviceName = preferredDeviceName;

  CoreClient? _client;
  ReplicationService? _replication;
  ReplicationService get replication =>
      _replication ??= ReplicationService(() => client, _onLibraryApplied);

  void beginLocalEditing() => _replication?.beginEditing();
  void endLocalEditing() => _replication?.endEditing();

  Future<void> _onLibraryApplied() async {
    profiles = client.listProfiles();
    final active = profiles.where((entry) => entry.profile.id == profile?.id);
    if (active.isNotEmpty) {
      profile = active.first.profile;
      await refreshAll();
    } else {
      profile = null;
      group = null;
      if (profiles.length == 1) {
        await enterProfile(profiles.single.profile, notify: false);
      } else {
        phase = profiles.isEmpty ? AppPhase.onboarding : AppPhase.profiles;
      }
      notifyListeners();
    }
  }
  /// Phone model / computer name fetched before bootstrap. Only used when the
  /// core still has the default display name, so a user rename always wins.
  final String? _preferredDeviceName;
  AppInfo? info;
  AppPhase phase = AppPhase.loading;
  String? fatalError;
  String? notice;
  bool busy = false;

  /// True when the core could not open the user database. The recovery screen
  /// then offers snapshot and backup restore instead of a dead end (6.8).
  bool recoveryNeeded = false;
  String recoveryReason = '';
  String recoveryNotice = '';

  List<ProfileSummary> profiles = const [];
  Profile? profile;
  List<GroupSummary> groups = const [];
  Group? group;
  HomeSummary? home;
  GardenSummary? garden;
  SyncStatus? sync;
  List<InboxDraft> inboxDrafts = const [];
  final Map<String, GardenPrefs> _gardenPrefs = {};

  CoreClient get client {
    final value = _client;
    if (value == null) {
      throw StateError('核心尚未打开');
    }
    return value;
  }

  int get inboxCount => inboxDrafts.length;

  /// Name shown to TVs in their host list.
  String get deviceName => info?.deviceName ?? '';

  Future<void> setDeviceName(String name) async {
    client.call('app.setDeviceName', {'name': name});
    info = client.appInfo();
    notifyListeners();
  }

  /// Child profiles start in the picture grid, adults in the compact list.
  GardenPrefs gardenPrefs(String profileId, {required bool child}) {
    return _gardenPrefs[profileId] ??
        GardenPrefs(listView: !child, sort: 'recent');
  }

  void rememberGardenPrefs(String profileId, GardenPrefs prefs) {
    _gardenPrefs[profileId] = prefs;
  }

  bool get isChild => profile?.isChild ?? true;
  bool get isAdult => profile?.mode == 'adult';
  bool get hasGroups => groups.isNotEmpty;

  List<Group> get activeGroups =>
      groups.map((summary) => summary.group).where((g) => !g.isArchived).toList();

  Future<void> bootstrap() async {
    phase = AppPhase.loading;
    notifyListeners();
    try {
      if (PlatformService.isAndroid) {
        await PlatformService.initialize();
      }
      if (_client == null) {
        // Android's Kotlin CoreHost owns the handle so TV sharing survives a
        // destroyed Flutter engine; macOS still opens it from Dart.
        final attach = PlatformService.isAndroid
            ? await PlatformService.acquireCore()
            : null;
        if (attach != null) {
          _client = CoreClient.attach(
            address: attach['address'] as int,
            dataRoot: '${attach['dataRoot']}',
          );
        } else {
          _client = CoreClient.open();
        }
      }
      info = client.appInfo();
      recoveryNeeded = info!.degraded;
      recoveryReason = info!.recoveryReason;
      if (recoveryNeeded) {
        phase = AppPhase.recovery;
        if (PlatformService.isWindows) {
          sync = null;
          _syncTvHostService();
        }
        notifyListeners();
        return;
      }
      if (info!.lastWarning.isNotEmpty) {
        notice = info!.lastWarning;
      }
      // A fresh install uses the phone model / computer name as the TV display
      // name; a name the user changed in TV sharing is left untouched.
      final preferred = _preferredDeviceName?.trim() ?? '';
      if (preferred.isNotEmpty && info!.deviceName == '词芽') {
        try {
          client.call('app.setDeviceName', {'name': preferred});
          info = client.appInfo();
        } catch (_) {}
      }
      profiles = client.listProfiles();
      if (PlatformService.isWindows) {
        sync = client.syncStatus();
        _syncTvHostService();
      }
      if (profiles.isEmpty) {
        phase = AppPhase.onboarding;
      } else if (profiles.length == 1) {
        await enterProfile(profiles.first.profile, notify: false);
      } else {
        phase = AppPhase.profiles;
      }
    } on CoreException catch (error) {
      fatalError = error.isInstanceLocked
          ? '词芽已经在另一个窗口中打开了。请先使用那个窗口。'
          : error.toString();
      phase = AppPhase.error;
    } catch (error) {
      fatalError = '无法打开本地数据：$error';
      phase = AppPhase.error;
    }
    notifyListeners();
  }

  /// Restores the newest automatic snapshot while the database is unreadable.
  Future<void> recoverFromLatestSnapshot() async {
    if (busy) {
      return;
    }
    busy = true;
    recoveryNotice = '';
    notifyListeners();
    try {
      final snapshots = client.listSnapshots();
      if (snapshots.isEmpty) {
        recoveryNotice = '还没有可用的自动快照。可以用备份文件恢复。';
        return;
      }
      client.restoreSnapshot(snapshots.first.path);
      await bootstrap();
    } catch (error) {
      recoveryNotice = error.toString();
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  /// Restores a user-selected ZIP backup while the database is unreadable.
  Future<void> recoverFromBackupFile(String path) async {
    if (busy) {
      return;
    }
    busy = true;
    recoveryNotice = '';
    notifyListeners();
    try {
      client.restoreBackup(path);
      await bootstrap();
    } catch (error) {
      recoveryNotice = error.toString();
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  /// Clears every profile and on-device backup, then starts over.
  Future<void> wipeLocalData(String confirm) async {
    client.wipeLocalData(confirm);
    profile = null;
    group = null;
    groups = const [];
    home = null;
    garden = null;
    inboxDrafts = const [];
    await bootstrap();
  }

  Future<void> refreshProfiles() async {
    profiles = client.listProfiles();
    notifyListeners();
  }

  Future<void> enterProfile(Profile target, {bool notify = true}) async {
    _setBusy(true);
    try {
      profile = target;
      final summaries = client.listGroups(target.id);
      groups = summaries;
      final active = summaries
          .map((summary) => summary.group)
          .where((candidate) => !candidate.isArchived)
          .toList();
      Group? selected;
      if (target.activeGroupId != null) {
        for (final candidate in active) {
          if (candidate.id == target.activeGroupId) {
            selected = candidate;
            break;
          }
        }
      }
      selected ??= active.isEmpty ? null : active.first;
      group = selected;
      if (selected != null && target.activeGroupId != selected.id) {
        profile = client.setActiveGroup(target.id, selected.id);
      }
      phase = AppPhase.home;
      await _refreshData();
    } finally {
      _setBusy(false, notify: notify);
    }
  }

  Future<void> selectProfile(Profile target) async {
    // The cached summary may predate the last group switch in this profile.
    // Re-read the profile so "last used group" comes from the core (6.7).
    var fresh = target;
    try {
      fresh = client.getProfile(target.id);
    } catch (_) {}
    _rememberProfile(fresh);
    await enterProfile(fresh);
  }

  /// Keeps the profile switcher's cached summaries in sync with the core.
  void _rememberProfile(Profile updated) {
    if (profiles.isEmpty) {
      return;
    }
    profiles = profiles
        .map((summary) => summary.profile.id == updated.id
            ? ProfileSummary(
                profile: updated,
                groupCount: summary.groupCount,
                cardCount: summary.cardCount,
              )
            : summary)
        .toList();
  }

  Future<void> backToProfiles() async {
    profile = null;
    group = null;
    groups = const [];
    home = null;
    garden = null;
    inboxDrafts = const [];
    profiles = client.listProfiles();
    phase = profiles.isEmpty ? AppPhase.onboarding : AppPhase.profiles;
    notifyListeners();
  }

  Future<void> refreshAll() async {
    if (profile == null) {
      profiles = client.listProfiles();
      notifyListeners();
      return;
    }
    _setBusy(true);
    try {
      await _refreshData();
    } finally {
      _setBusy(false);
    }
  }

  Future<void> _refreshData() async {
    final initialProfile = profile;
    if (initialProfile == null) {
      return;
    }
    Profile currentProfile = initialProfile;
    groups = client.listGroups(currentProfile.id);
    final activeGroups = groups
        .map((summary) => summary.group)
        .where((candidate) => !candidate.isArchived)
        .toList();
    final selectedGroups = activeGroups.where((candidate) => candidate.id == group?.id);
    group = selectedGroups.isEmpty ? null : selectedGroups.first;
    if (group == null && activeGroups.isNotEmpty) {
      // Archiving the current group makes the core move `active_group_id` to
      // another usable group; follow it instead of dead-ending on "create a
      // group" while groups still exist (product design 6.6).
      profiles = client.listProfiles();
      for (final summary in profiles) {
        if (summary.profile.id == currentProfile.id) {
          currentProfile = summary.profile;
          break;
        }
      }
      profile = currentProfile;
      Group? selected;
      if (currentProfile.activeGroupId != null) {
        for (final candidate in activeGroups) {
          if (candidate.id == currentProfile.activeGroupId) {
            selected = candidate;
            break;
          }
        }
      }
      group = selected ?? activeGroups.first;
    }
    if (group != null) {
      home = client.home(currentProfile.id, group!.id);
      garden = client.gardenSummary(currentProfile.id, groupId: group!.id);
    } else {
      home = null;
      garden = client.gardenSummary(currentProfile.id);
    }
    _loadInbox(currentProfile.id);
    sync = client.syncStatus();
    _syncTvHostService();
  }

  /// Keep the native TV host in step with the saved sharing state.
  void _syncTvHostService() {
    if (!PlatformService.isAndroid && !PlatformService.isWindows) {
      return;
    }
    final status = sync;
    if (status == null && !PlatformService.isWindows) {
      return;
    }
    if (status != null &&
        status.enabled &&
        !status.paused &&
        (!PlatformService.isWindows || status.running)) {
      unawaited(PlatformService.startTvHost());
    } else {
      unawaited(PlatformService.stopTvHost());
    }
  }

  /// Keeps the previous drafts when the inbox read fails so the home page can
  /// still render; the count is a convenience, not critical data.
  void _loadInbox(String profileId) {
    try {
      inboxDrafts = client.listInbox(profileId);
    } catch (_) {}
  }

  /// Refreshes just the inbox and notifies listeners; used after saving or
  /// converting a draft from the inbox screen.
  Future<void> refreshInbox() async {
    final currentProfile = profile;
    if (currentProfile == null) {
      return;
    }
    try {
      inboxDrafts = client.listInbox(currentProfile.id);
    } catch (_) {
      return;
    }
    notifyListeners();
  }

  /// Lightweight refresh for due counts while the home page stays open. It
  /// never toggles the busy state, so a timer cannot block the UI.
  Future<void> refreshCounts() async {
    final currentProfile = profile;
    if (currentProfile == null || phase != AppPhase.home) {
      return;
    }
    try {
      groups = client.listGroups(currentProfile.id);
      final activeIds = groups.map((summary) => summary.group.id).toSet();
      if (group != null && !activeIds.contains(group!.id)) {
        group = null;
      }
      if (group != null) {
        home = client.home(currentProfile.id, group!.id);
        garden = client.gardenSummary(currentProfile.id, groupId: group!.id);
      } else {
        home = null;
        garden = client.gardenSummary(currentProfile.id);
      }
      _loadInbox(currentProfile.id);
      sync = client.syncStatus();
      _syncTvHostService();
      notifyListeners();
    } catch (_) {
      // Keep the last good numbers if the core is briefly unavailable.
    }
  }

  Future<void> switchGroup(Group target) async {
    final currentProfile = profile;
    if (currentProfile == null) {
      return;
    }
    _setBusy(true);
    try {
      profile = client.setActiveGroup(currentProfile.id, target.id);
      _rememberProfile(profile!);
      group = target;
      await _refreshData();
    } finally {
      _setBusy(false);
    }
  }

  Future<Group> createGroup(String name) async {
    final currentProfile = profile;
    if (currentProfile == null) {
      throw const CoreException(12, '还没有选择档案');
    }
    final created = client.createGroup(currentProfile.id, name);
    profile = client.setActiveGroup(currentProfile.id, created.id);
    group = created;
    await refreshAll();
    return created;
  }

  Future<Profile> createProfile({
    required String name,
    required String avatar,
    required String mode,
  }) async {
    final created = client.createProfile(name: name, avatar: avatar, mode: mode);
    profiles = client.listProfiles();
    return created;
  }

  Future<void> refreshSync() async {
    applySyncStatus(client.syncStatus());
  }

  void applySyncStatus(SyncStatus status) {
    sync = status;
    if (PlatformService.isWindows) _syncTvHostService();
    notifyListeners();
  }

  Future<void> updateProfile(Profile updated) async {
    profile = client.updateProfile(updated);
    await refreshAll();
  }

  Future<void> saveSettings(ProfileSettings settings) async {
    final current = profile;
    if (current == null) {
      return;
    }
    profile = client.updateProfile(current.copyWith(settings: settings));
    await refreshAll();
  }

  Future<void> updateProfileDetails({
    required String name,
    required String avatar,
    required String mode,
  }) async {
    final current = profile;
    if (current == null) {
      return;
    }
    var updated = current.copyWith(name: name, avatar: avatar, mode: mode);
    if (mode != current.mode) {
      // Mode is a preset, not an age gate: apply the new defaults unless the
      // user later changes individual settings.
      final defaults = settingsForMode(mode);
      updated = updated.copyWith(settings: defaults);
    }
    profile = client.updateProfile(updated);
    await refreshAll();
  }

  Future<void> deleteCurrentProfile(String confirmName) async {
    final current = profile;
    if (current == null) {
      return;
    }
    client.deleteProfile(current.id, confirmName);
    await backToProfiles();
  }

  Future<void> refreshAfterCardChange() async {
    await refreshAll();
  }

  Future<void> completeOnboarding({Profile? createdProfile}) async {
    await refreshProfiles();
    if (createdProfile != null) {
      await enterProfile(createdProfile);
    } else if (profiles.length == 1) {
      await enterProfile(profiles.first.profile);
    } else {
      phase = AppPhase.profiles;
      notifyListeners();
    }
  }

  /// Dismisses the migration/restore warning everywhere. The close button
  /// used to only null the local string without notifying or clearing the
  /// core's `last_warning`, so the banner came back on the next refresh.
  void clearNotice() {
    notice = null;
    try {
      client.clearWarning();
    } catch (_) {
      // The warning is cosmetic; still hide it locally.
    }
    final value = info;
    if (value != null && value.lastWarning.isNotEmpty) {
      info = value.copyWith(lastWarning: '');
    }
    notifyListeners();
  }

  /// Pauses or resumes TV sharing from the home icon without touching the
  /// profile/group/port settings.
  Future<String?> toggleSyncSharing() async {
    final status = sync;
    if (status == null || !status.enabled) {
      return '电视共享还没有在设置里开启';
    }
    final pause = status.running;
    try {
      final next = client.setSyncPaused(pause);
      sync = next;
      if (PlatformService.isWindows) _syncTvHostService();
      if (!pause && !next.running && next.error.isNotEmpty) {
        notifyListeners();
        return next.error;
      }
      if (PlatformService.isAndroid) {
        if (pause) {
          await PlatformService.stopTvHost();
        } else {
          await PlatformService.requestNotificationPermission();
          await PlatformService.startTvHost();
        }
      }
      notifyListeners();
      return null;
    } catch (error) {
      notifyListeners();
      return describeError(error);
    }
  }

  void _setBusy(bool value, {bool notify = true}) {
    busy = value;
    if (notify) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _replication?.dispose();
    _client?.close();
    _client = null;
    super.dispose();
  }
}

class AppScope extends InheritedNotifier<AppState> {
  const AppScope({super.key, required AppState state, required super.child})
      : super(notifier: state);

  static AppState of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<AppScope>();
    assert(scope != null, 'AppScope is missing above this widget');
    return scope!.notifier!;
  }
}

String describeError(Object error) {
  if (error is CoreException) {
    return error.toString();
  }
  return error.toString();
}
