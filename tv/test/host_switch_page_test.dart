import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wordsprout_tv/src/core/models.dart';
import 'package:wordsprout_tv/src/ui/host_switch_page.dart';
import 'package:wordsprout_tv/src/ui/material.dart';
import 'package:wordsprout_tv/src/ui/tv_ui.dart';

TvConfig buildHost(
  String id, {
  required String name,
  int lastUsedAt = 1000,
  bool needsRepair = false,
}) => TvConfig(
  deviceId: 'tv-$id',
  deviceName: '客厅电视',
  desktopDeviceId: id,
  desktopName: name,
  desktopHost: '192.168.1.8',
  desktopPort: 47820,
  deviceToken: 'a' * 64,
  pairedAtMs: 500,
  lastUsedAtMs: lastUsedAt,
  needsRepair: needsRepair,
);

HostSwitchEntry entry(
  String id, {
  required String name,
  int pending = 0,
  int lastUsedAt = 1000,
  bool needsRepair = false,
}) => HostSwitchEntry(
  host: buildHost(
    id,
    name: name,
    lastUsedAt: lastUsedAt,
    needsRepair: needsRepair,
  ),
  pendingCount: pending,
);

HostSwitchSnapshot defaultSnapshot() {
  return HostSwitchSnapshot(
    entries: <HostSwitchEntry>[
      entry('host-a', name: '爸爸的手机', pending: 0, lastUsedAt: 9000),
      entry('host-b', name: '妈妈的手机', pending: 2, lastUsedAt: 8000),
    ],
    activeHostId: 'host-a',
  );
}

void main() {
  testWidgets('host switch page lists hosts with state and pending counts', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(960, 540));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final switches = <String>[];

    await tester.pumpWidget(
      MaterialApp(
        theme: TvTheme.data,
        home: HostSwitchPage(
          loadEntries: () async => defaultSnapshot(),
          isOnline: (hostId) => hostId == 'host-a',
          unfinishedBatchCount: () async => 0,
          nowMs: () => 10000,
          onSwitch: (hostId, {required finishBatch}) async {
            switches.add(hostId);
            return true;
          },
          onAddHost: () async {},
          onRemoveHost: (hostId) async {},
          onRepairCurrent: () async {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('切换主机'), findsOneWidget);
    expect(find.text('爸爸的手机'), findsOneWidget);
    expect(find.text('妈妈的手机'), findsOneWidget);
    expect(find.text('当前主机'), findsOneWidget);
    expect(find.text('在线'), findsOneWidget);
    expect(find.text('离线'), findsOneWidget);
    expect(find.textContaining('待同步 2 条'), findsOneWidget);
    expect(find.text('添加主机').hitTestable(), findsOneWidget);

    // 遥控器：当前行自动聚焦，向下到第二行，中键切换。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    expect(switches, <String>['host-b']);
  });

  testWidgets('switching with an unfinished batch asks to finish it', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(960, 540));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final switches = <(String, bool)>[];

    await tester.pumpWidget(
      MaterialApp(
        theme: TvTheme.data,
        home: HostSwitchPage(
          loadEntries: () async => defaultSnapshot(),
          isOnline: (hostId) => true,
          unfinishedBatchCount: () async => 2,
          nowMs: () => 10000,
          onSwitch: (hostId, {required finishBatch}) async {
            switches.add((hostId, finishBatch));
            return true;
          },
          onAddHost: () async {},
          onRemoveHost: (hostId) async {},
          onRepairCurrent: () async {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('妈妈的手机'));
    await tester.pumpAndSettle();
    expect(find.text('结束本批并切换？'), findsOneWidget);
    expect(find.textContaining('当前还有 2 张卡片没复习'), findsOneWidget);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(switches, isEmpty);

    await tester.tap(find.text('妈妈的手机'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('结束本批并切换'));
    await tester.pumpAndSettle();
    expect(switches, <(String, bool)>[('host-b', true)]);
  });

  testWidgets('removing the active host warns about unsynced ratings', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(960, 540));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final removed = <String>[];
    var hostRemoved = false;

    await tester.pumpWidget(
      MaterialApp(
        theme: TvTheme.data,
        home: HostSwitchPage(
          loadEntries: () async {
            if (!hostRemoved) {
              return HostSwitchSnapshot(
                entries: <HostSwitchEntry>[
                  entry('host-a', name: '爸爸的手机', pending: 3, lastUsedAt: 9000),
                  entry('host-b', name: '妈妈的手机', lastUsedAt: 8000),
                ],
                activeHostId: 'host-a',
              );
            }
            return HostSwitchSnapshot(
              entries: <HostSwitchEntry>[
                entry('host-b', name: '妈妈的手机', lastUsedAt: 8000),
              ],
              activeHostId: 'host-b',
            );
          },
          isOnline: (hostId) => true,
          unfinishedBatchCount: () async => 0,
          nowMs: () => 10000,
          onSwitch: (hostId, {required finishBatch}) async => true,
          onAddHost: () async {},
          onRemoveHost: (hostId) async {
            removed.add(hostId);
            hostRemoved = true;
          },
          onRepairCurrent: () async {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('移除选中主机'));
    await tester.pumpAndSettle();
    expect(find.text('移除「爸爸的手机」？'), findsOneWidget);
    expect(find.textContaining('3 条未同步评分'), findsOneWidget);

    await tester.tap(find.text('移除主机'));
    await tester.pumpAndSettle();
    expect(removed, <String>['host-a']);
    expect(find.text('爸爸的手机'), findsNothing);
    expect(find.text('妈妈的手机'), findsOneWidget);
    expect(find.text('当前主机'), findsOneWidget);
  });

  testWidgets('add host and re-pair current host are offered', (tester) async {
    await tester.binding.setSurfaceSize(const Size(960, 540));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var added = 0;
    var repaired = 0;

    await tester.pumpWidget(
      MaterialApp(
        theme: TvTheme.data,
        home: HostSwitchPage(
          loadEntries: () async => defaultSnapshot(),
          isOnline: (hostId) => true,
          unfinishedBatchCount: () async => 0,
          nowMs: () => 10000,
          onSwitch: (hostId, {required finishBatch}) async => true,
          onAddHost: () async => added++,
          onRemoveHost: (hostId) async {},
          onRepairCurrent: () async => repaired++,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('添加主机'));
    await tester.pumpAndSettle();
    expect(added, 1);

    await tester.tap(find.text('为当前主机重新配对'));
    await tester.pumpAndSettle();
    expect(repaired, 1);
  });
}
