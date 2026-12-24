import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:wordsprout_study/records.dart';

import '../models/models.dart';
import '../state/app_state.dart';
import '../theme/theme.dart';
import '../widgets/review_history.dart';
import '../widgets/study_charts.dart';

Future<void> openStudyRecords(BuildContext context, {bool simple = false}) {
  return Navigator.of(context).push(
    MaterialPageRoute<void>(builder: (_) => StudyRecordsScreen(simple: simple)),
  );
}

class StudyRecordsScreen extends StatefulWidget {
  const StudyRecordsScreen({super.key, this.simple = false});
  final bool simple;
  @override
  State<StudyRecordsScreen> createState() => _StudyRecordsScreenState();
}

class _StudyRecordsScreenState extends State<StudyRecordsScreen>
    with WidgetsBindingObserver {
  final _detailKey = GlobalKey();
  final _chartFocus = FocusNode();
  late final Timer _ticker;
  StudyReport? _report;
  String? _group, _owner, _error;
  int _length = 30, _end = 0, _day = 0;
  bool _older = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _ticker = Timer.periodic(const Duration(seconds: 30), (_) => _refresh());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final state = AppScope.of(context);
    if (_owner != state.profile?.id ||
        (_group != null && !state.activeGroups.any((g) => g.id == _group))) {
      _owner = state.profile?.id;
      _group = state.group?.id;
      _reset();
    }
    _read(state);
  }

  void _reset() {
    _report = null;
    _end = _day = 0;
    _older = false;
  }

  void _read(AppState state) {
    final owner = _owner;
    if (owner == null) return;
    try {
      final next = StudyReport(
        state.client.studyStats(owner, _group, summaryOnly: widget.simple),
      );
      if (_report != null && next.today != _report!.today) _reset();
      _report = next;
      _error = null;
    } catch (e) {
      _error = describeError(e);
    }
  }

  void _refresh() {
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    final state = AppScope.of(context);
    if (_owner == state.profile?.id) setState(() => _read(state));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  @override
  void dispose() {
    _chartFocus.dispose();
    _ticker.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _select(int offset, {bool calendar = false}) {
    final min = -25 * 7 - (_report!.today.weekday - 1);
    if (offset > 0 || offset < math.min(min, _end - _length + 1)) return;
    setState(() {
      if (offset < _end - _length + 1 || offset > _end) {
        _end = calendar || offset < _day
            ? offset
            : math.min(0, offset + _length - 1);
      }
      _day = offset;
      _older = offset < -12 * 7 - (_report!.today.weekday - 1);
    });
    if (calendar) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final target = _detailKey.currentContext;
        if (target != null) Scrollable.ensureVisible(target, alignment: .3);
      });
    }
  }

  Future<void> _records(Profile profile, StudyDay day) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => _DayPage(profile: profile, group: _group, day: day),
      ),
    );
    _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final profile = state.profile;
    final report = _report;
    if (profile == null || profile.id != _owner || report == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('学习记录')),
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_error ?? '请先选择档案'),
              TextButton(onPressed: _refresh, child: const Text('重试')),
            ],
          ),
        ),
      );
    }
    final groups = state.activeGroups;
    final name =
        groups.where((g) => g.id == _group).firstOrNull?.name ?? '全部分组';
    if (widget.simple) {
      return WeeklyRecords(
        report: report,
        scope: '${profile.name} · $name',
        notice: _error == null ? null : '刷新失败，显示上次记录',
      );
    }
    final days = report.range(_end, _length);
    final chosen = report.day(_day);
    final wash = gardenHeaderColor(profile.avatar);
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    return Scaffold(
      backgroundColor: SproutColors.gardenCanvas,
      appBar: AppBar(
        backgroundColor: wash,
        scrolledUnderElevation: 0,
        title: const Text('学习记录'),
        actions: [
          IconButton(
            tooltip: '刷新',
            onPressed: _refresh,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: SingleChildScrollView(
          child: Column(
            children: [
              if (_error != null)
                TextButton(
                  onPressed: _refresh,
                  child: const Text('显示上次记录，点此重试'),
                ),
              Container(
                color: wash,
                width: double.infinity,
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1280),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Column(
                        children: [
                          LayoutBuilder(
                            builder: (context, box) => SizedBox(
                              width: box.maxWidth,
                              child: Wrap(
                                alignment: WrapAlignment.spaceBetween,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                spacing: 12,
                                runSpacing: 8,
                                children: [
                                  SizedBox(
                                    width: math.min(320, box.maxWidth),
                                    child: Row(
                                      children: [
                                        Flexible(
                                          child: Text(
                                            '${profile.avatar} ${profile.name}',
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              color: forest,
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                        ),
                                        const SizedBox(width: 12),
                                        Expanded(
                                          child: DropdownButtonHideUnderline(
                                            child: DropdownButton<String>(
                                              value: _group ?? '',
                                              isExpanded: true,
                                              items: [
                                                const DropdownMenuItem(
                                                  value: '',
                                                  child: Text(
                                                    '全部分组',
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                  ),
                                                ),
                                                for (final group in groups)
                                                  DropdownMenuItem(
                                                    value: group.id,
                                                    child: Text(
                                                      group.name,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                    ),
                                                  ),
                                              ],
                                              onChanged: (id) {
                                                if (id != null) {
                                                  setState(() {
                                                    _group = id.isEmpty
                                                        ? null
                                                        : id;
                                                    _reset();
                                                    _read(state);
                                                  });
                                                }
                                              },
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  DecoratedBox(
                                    decoration: BoxDecoration(
                                      color: paper,
                                      borderRadius: BorderRadius.circular(14),
                                    ),
                                    child: Padding(
                                      padding: const EdgeInsets.all(4),
                                      child: Wrap(
                                        children: [
                                          for (final length in [7, 30, 90])
                                            Semantics(
                                              selected: length == _length,
                                              child: TextButton(
                                                style: TextButton.styleFrom(
                                                  backgroundColor:
                                                      length == _length
                                                      ? forest
                                                      : paper,
                                                  foregroundColor:
                                                      length == _length
                                                      ? paper
                                                      : forest,
                                                  shape: RoundedRectangleBorder(
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                          10,
                                                        ),
                                                  ),
                                                ),
                                                onPressed: () => setState(() {
                                                  _length = length;
                                                  _end = _day = 0;
                                                  _older = false;
                                                }),
                                                child: Text('$length 天'),
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          _Metrics(days),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1280),
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: LayoutBuilder(
                    builder: (context, box) {
                      final wide = box.maxWidth >= 800 && scale <= 1.25;
                      Widget pair(Widget left, Widget right) => wide
                          ? Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(flex: 18, child: left),
                                const SizedBox(width: 14),
                                Expanded(flex: 10, child: right),
                              ],
                            )
                          : Column(
                              children: [
                                left,
                                const SizedBox(height: 14),
                                right,
                              ],
                            );
                      final min = -175 - report.today.weekday + 1;
                      return Column(
                        children: [
                          pair(
                            RecordPanel(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Wrap(
                                    spacing: 12,
                                    runSpacing: 6,
                                    crossAxisAlignment:
                                        WrapCrossAlignment.center,
                                    children: [
                                      const PanelTitle('每日学习'),
                                      Text(
                                        '${monthDay(days.first.date)} – ${monthDay(days.last.date)}',
                                      ),
                                      const RecordsLegend(),
                                      if (_end != 0)
                                        TextButton(
                                          onPressed: () => setState(() {
                                            _day = _end = 0;
                                            _older = false;
                                          }),
                                          child: const Text('回到今天'),
                                        ),
                                    ],
                                  ),
                                  if (days.every((day) => day.total == 0))
                                    Padding(
                                      padding: const EdgeInsets.only(top: 12),
                                      child: Text(
                                        _end == 0
                                            ? '完成第一次复习后，这里会留下记录'
                                            : '这段时间没有学习记录',
                                      ),
                                    ),
                                  Focus(
                                    focusNode: _chartFocus,
                                    autofocus: true,
                                    onKeyEvent: (_, event) {
                                      if (event is KeyUpEvent) {
                                        return KeyEventResult.ignored;
                                      }
                                      final key = event.logicalKey;
                                      if (key != LogicalKeyboardKey.arrowLeft &&
                                          key !=
                                              LogicalKeyboardKey.arrowRight) {
                                        return KeyEventResult.ignored;
                                      }
                                      _select(
                                        _day +
                                            (key == LogicalKeyboardKey.arrowLeft
                                                ? -1
                                                : 1),
                                      );
                                      return KeyEventResult.handled;
                                    },
                                    child: DailyChart(
                                      days: days,
                                      index: _day - _end + _length - 1,
                                      onSelect: (index) {
                                        _chartFocus.requestFocus();
                                        _select(index + _end - _length + 1);
                                      },
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            RecordPanel(
                              key: _detailKey,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: PanelTitle(
                                          '${dayTitle(chosen.date)} · ${_day == 0 ? "今天" : weekday(chosen.date)}',
                                        ),
                                      ),
                                      IconButton(
                                        tooltip: '上一天',
                                        onPressed:
                                            _day >
                                                math.min(
                                                  min,
                                                  _end - _length + 1,
                                                )
                                            ? () => _select(_day - 1)
                                            : null,
                                        icon: const Icon(Icons.chevron_left),
                                      ),
                                      IconButton(
                                        tooltip: '下一天',
                                        onPressed: _day < 0
                                            ? () => _select(_day + 1)
                                            : null,
                                        icon: const Icon(Icons.chevron_right),
                                      ),
                                    ],
                                  ),
                                  _DaySummary(chosen, profile.isChild),
                                  const SizedBox(height: 12),
                                  if (chosen.total != 0)
                                    SizedBox(
                                      width: double.infinity,
                                      child: FilledButton.tonal(
                                        onPressed: () =>
                                            _records(profile, chosen),
                                        child: Text(
                                          '查看记录 · ${chosen["cards"]} 张卡',
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(height: 14),
                          pair(
                            RecordPanel(
                              child: StudyCalendar(
                                report: report,
                                selected: _day,
                                older: _older,
                                onFlip: () => setState(() => _older = !_older),
                                onSelect: (offset) =>
                                    _select(offset, calendar: true),
                              ),
                            ),
                            RecordPanel(child: Forecast(report.range(7, 7))),
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Metrics extends StatelessWidget {
  const _Metrics(this.days);
  final List<StudyDay> days;
  @override
  Widget build(BuildContext context) {
    int sum(String key) => days.fold(0, (a, d) => a + d[key]);
    final first = sum('first'),
        remembered = sum('remembered'),
        timed = sum('timed'),
        total = sum('total');
    final recall = sum('recall_ms'), answer = sum('answer_ms');
    final entries = [
      ('学习天数', '${days.where((d) => d.total > 0).length} 天'),
      ('评分次数', '$total 次'),
      ('新学次数', '${sum("new")} 次'),
      ('复习首答记得率', first == 0 ? '—' : '${(100 * remembered / first).round()}%'),
    ];
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    return LayoutBuilder(
      builder: (context, b) {
        final scene = b.maxWidth > 860 && scale < 1.25;
        final width = b.maxWidth - (scene ? 210 : 0);
        final cols = width >= 610 * scale
            ? 4
            : width >= 236 * scale
            ? 2
            : 1;
        return Stack(
          children: [
            if (scene)
              const Positioned(right: 0, bottom: 0, child: GardenScene()),
            Padding(
              padding: EdgeInsets.only(
                top: 16,
                bottom: 16,
                right: scene ? 210 : 0,
              ),
              child: SizedBox(
                width: width,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      runSpacing: 12,
                      children: [
                        for (final entry in entries)
                          SizedBox(
                            width: width / cols,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (entry == entries.last)
                                  InkWell(
                                    onTap: () => showDialog<void>(
                                      context: context,
                                      builder: (context) => AlertDialog(
                                        title: const Text('复习首答记得率'),
                                        content: Text(
                                          '记得 $remembered / 首答 $first 次。每天每张卡只看首次有效评分，仅统计评分前已在复习阶段的卡。「忘了」或「再想想」以外的自评计为记得。',
                                        ),
                                        actions: [
                                          TextButton(
                                            onPressed: () =>
                                                Navigator.pop(context),
                                            child: const Text('知道了'),
                                          ),
                                        ],
                                      ),
                                    ),
                                    child: Wrap(
                                      crossAxisAlignment:
                                          WrapCrossAlignment.center,
                                      spacing: 4,
                                      children: [
                                        Text(
                                          entry.$1,
                                          style: const TextStyle(
                                            fontSize: 13,
                                            color: forest,
                                          ),
                                        ),
                                        const Icon(
                                          Icons.info_outline,
                                          color: forest,
                                          size: 16,
                                          semanticLabel: '查看计算方式',
                                        ),
                                      ],
                                    ),
                                  )
                                else
                                  Text(
                                    entry.$1,
                                    style: const TextStyle(fontSize: 13),
                                  ),
                                Text(
                                  entry.$2,
                                  style: TextStyle(
                                    color: forest,
                                    fontSize: cols == 4 ? 30 : 24,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 14,
                      runSpacing: 4,
                      children: [
                        Text(
                          '学习用时 ${timed == 0 ? "—" : durationLabel(recall + answer)}',
                          style: const TextStyle(
                            fontWeight: FontWeight.w600,
                            color: forest,
                          ),
                        ),
                        if (timed > 0) ...[
                          Text('回忆 ${durationLabel(recall)}'),
                          Text('核对 ${durationLabel(answer)}'),
                        ],
                        if (total > 0)
                          Text(
                            '有计时的 $timed / $total 次',
                            style: const TextStyle(color: SproutColors.inkSoft),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _DaySummary extends StatelessWidget {
  const _DaySummary(this.day, this.child);
  final StudyDay day;
  final bool child;
  @override
  Widget build(BuildContext context) {
    const colors = {
      'good': leaf,
      'easy': sky,
      'hard': gold,
      'again': SproutColors.coral,
    };
    final grades = colors.keys.where((k) => day[k] > 0);
    return Semantics(
      liveRegion: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${day.total} 次评分',
            style: const TextStyle(
              fontSize: 24,
              color: forest,
              fontWeight: FontWeight.bold,
            ),
          ),
          if (day.total == 0)
            const Text('这一天没有学习记录')
          else ...[
            Text('新学 ${day.fresh} 次 · 复习 ${day.reviews} 次'),
            const SizedBox(height: 12),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: Row(
                children: [
                  for (final k in grades)
                    Expanded(
                      flex: day[k],
                      child: Container(color: colors[k], height: 10),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 12,
              children: [
                for (final k in grades)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.square_rounded, color: colors[k], size: 13),
                      Flexible(
                        child: Text(
                          ' ${ratingLabel(k, child: child)} ${day[k]}',
                        ),
                      ),
                    ],
                  ),
              ],
            ),
            const SizedBox(height: 6),
            if (day['timed'] > 0)
              Text(
                '回忆 ${durationLabel(day["recall_ms"])} · 核对 ${durationLabel(day["answer_ms"])}',
                style: const TextStyle(fontSize: 13),
              ),
            if (day['timed'] < day.total)
              Text(
                '有计时的 ${day["timed"]} / ${day.total} 次',
                style: const TextStyle(fontSize: 13),
              ),
          ],
        ],
      ),
    );
  }
}

class _DayPage extends StatefulWidget {
  const _DayPage({
    required this.profile,
    required this.group,
    required this.day,
  });
  final Profile profile;
  final String? group;
  final StudyDay day;
  @override
  State<_DayPage> createState() => _DayPageState();
}

class _DayPageState extends State<_DayPage> {
  final _cards = <Map<String, dynamic>>[];
  int _total = 0;
  String? _error;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _cards.clear();
    _load();
  }

  void _load() {
    final state = AppScope.of(context);
    if (state.profile?.id != widget.profile.id) {
      _cards.clear();
      _error = '档案已切换';
      return;
    }
    try {
      final result = state.client.dayRecords(
        widget.profile.id,
        widget.group,
        dayKey(widget.day.date),
        _cards.length,
      );
      _cards.addAll((result['cards'] as List).cast<Map<String, dynamic>>());
      _total = result['total'] as int;
      _error = null;
    } catch (e) {
      _error = describeError(e);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text('${dayTitle(widget.day.date)} · $_total 张卡')),
    body: SafeArea(
      child: ListView.separated(
        itemCount: _cards.length + 1,
        separatorBuilder: (_, _) => const Divider(height: 1),
        itemBuilder: (context, i) {
          if (i == _cards.length) {
            if (_error != null) {
              return TextButton(
                onPressed: () => setState(_load),
                child: Text('$_error · 重试'),
              );
            }
            if (i < _total) {
              return TextButton(
                onPressed: () => setState(_load),
                child: const Text('加载更多'),
              );
            }
            return const SizedBox(height: 16);
          }
          final card = _cards[i];
          return ListTile(
            title: Text(
              '${card["term"]}  ·  ${card["group"]}${card["archived"] ? "（已归档）" : ""}',
            ),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final event in card['events'])
                  Text(
                    [
                      event['new'] ? '新学' : '复习',
                      ratingLabel(
                        event['rating'],
                        child: widget.profile.isChild,
                      ),
                      if (event['recall_ms'] != null)
                        '回忆 ${durationLabel(event["recall_ms"])}',
                      if (event['answer_ms'] != null)
                        '核对 ${durationLabel(event["answer_ms"])}',
                    ].join(' · '),
                  ),
              ],
            ),
            trailing: const Icon(Icons.history),
            onTap: () => showReviewHistory(
              context,
              widget.profile,
              card['id'],
              card['term'],
            ),
          );
        },
      ),
    ),
  );
}
