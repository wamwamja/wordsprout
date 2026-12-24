import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

const leaf = Color(0xff468560);
const forest = Color(0xff235e40);
const sage = Color(0xffe7f1df);
const gold = Color(0xfff0bf57);
const sky = Color(0xff77a7be);
const paper = Color(0xfffffefa);

String dayKey(DateTime day) => day.toIso8601String().substring(0, 10);
String monthDay(DateTime day) => '${day.month}/${day.day}';
String weekday(DateTime day) => '周${'一二三四五六日'[day.weekday - 1]}';
String dayTitle(DateTime day) => '${day.month}月${day.day}日';

String durationLabel(int ms) {
  if (ms < 60000) return '${(ms / 1000).toStringAsFixed(1)} 秒';
  final seconds = ms ~/ 1000;
  if (seconds >= 3600) return '${seconds ~/ 3600} 小时 ${seconds ~/ 60 % 60} 分';
  return '${seconds ~/ 60} 分 ${seconds % 60} 秒';
}

class StudyDay {
  const StudyDay(this.date, this.values, this.due);
  final DateTime date;
  final Map<String, dynamic> values;
  final int due;
  int operator [](String key) => values[key] as int? ?? 0;
  int get total => this['total'];
  int get fresh => this['new'];
  int get reviews => total - fresh;
}

/// Calendar dates are UTC civil labels; never shift them by a local offset.
class StudyReport {
  StudyReport(Map<String, dynamic> json)
    : today = DateTime.parse("${json['today']}T00:00:00Z"),
      generatedAt = DateTime.fromMillisecondsSinceEpoch(
        json['generated_at'] as int,
      ),
      profileId = json['profile_id'] as String,
      groupId = json['group_id'] as String,
      _history = json['days'] as Map,
      _due = json['due'] as Map;
  final DateTime today, generatedAt;
  final String profileId, groupId;
  final Map _history, _due;
  StudyDay day(int offset) {
    final date = today.add(Duration(days: offset));
    final key = dayKey(date);
    return StudyDay(
      date,
      (_history[key] as Map?)?.cast<String, dynamic>() ?? const {},
      _due[key] as int? ?? 0,
    );
  }

  List<StudyDay> range(int end, int length) =>
      List.generate(length, (i) => day(end - length + 1 + i));
}

class GardenScene extends StatelessWidget {
  const GardenScene({super.key, this.width = 210});
  final double width;
  @override
  Widget build(BuildContext context) => CustomPaint(
    size: Size(width, width * .43),
    painter: const _GardenPainter(),
  );
}

class _GardenPainter extends CustomPainter {
  const _GardenPainter();
  @override
  void paint(Canvas c, Size size) {
    c.scale(size.width / 250, size.height / 110);
    final p = Paint();
    void dot(double x, double y, double r, Color color) =>
        c.drawCircle(Offset(x, y), r, p..color = color);
    void fill(Path path, Color color) => c.drawPath(path, p..color = color);
    dot(189, 28, 21, gold);
    for (final x in [45.0, 206.0]) {
      for (final dx in [-10.0, 0.0, 11.0]) {
        dot(x + dx, dx == 0 ? 32 : 36, dx == 0 ? 10 : 7, paper);
      }
    }
    fill(
      Path()
        ..moveTo(0, 110)
        ..quadraticBezierTo(54, 53, 142, 78)
        ..quadraticBezierTo(200, 91, 250, 56)
        ..lineTo(250, 110),
      const Color(0xffb6d7a4),
    );
    fill(
      Path()
        ..moveTo(90, 110)
        ..quadraticBezierTo(198, 67, 250, 79)
        ..lineTo(250, 110),
      const Color(0xff84bb8c),
    );
    fill(
      Path()
        ..moveTo(109, 83)
        ..quadraticBezierTo(114, 53, 98, 42)
        ..quadraticBezierTo(115, 51, 114, 83),
      forest,
    );
    fill(
      Path()
        ..moveTo(111, 59)
        ..quadraticBezierTo(77, 58, 76, 26)
        ..quadraticBezierTo(111, 27, 111, 59),
      const Color(0xff70ae63),
    );
    fill(
      Path()
        ..moveTo(111, 58)
        ..quadraticBezierTo(119, 20, 155, 24)
        ..quadraticBezierTo(150, 54, 111, 58),
      leaf,
    );
    fill(
      Path()
        ..moveTo(69, 110)
        ..quadraticBezierTo(110, 38, 155, 110),
      const Color(0xfff1b266),
    );
    for (final x in [102.0, 121.0]) {
      dot(x, 89, 2, forest);
    }
    fill(
      Path()
        ..moveTo(107, 91)
        ..quadraticBezierTo(112, 96, 116, 91)
        ..quadraticBezierTo(112, 100, 107, 91),
      forest,
    );
    fill(
      Path()
        ..moveTo(0, 110)
        ..quadraticBezierTo(50, 92, 119, 104)
        ..quadraticBezierTo(198, 110, 250, 85)
        ..lineTo(250, 110),
      leaf,
    );
    for (final o in const [Offset(42, 85), Offset(177, 91), Offset(218, 68)]) {
      c.drawLine(
        o,
        o + const Offset(0, 18),
        p
          ..color = forest
          ..strokeWidth = 2,
      );
      for (final d in const [
        Offset(-5, 0),
        Offset(5, 0),
        Offset(0, -5),
        Offset(0, 5),
      ]) {
        dot(o.dx + d.dx, o.dy + d.dy, 4, paper);
      }
      dot(o.dx, o.dy, 3, gold);
    }
  }

  @override
  bool shouldRepaint(_GardenPainter oldDelegate) => false;
}

class RecordsLegend extends StatelessWidget {
  const RecordsLegend({super.key, this.size = 14});
  final double size;
  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      for (final item in [(leaf, '复习'), (gold, '新学')]) ...[
        SizedBox(width: size * .6),
        Container(
          width: size * .72,
          height: size * .72,
          decoration: BoxDecoration(
            color: item.$1,
            borderRadius: BorderRadius.circular(3),
          ),
        ),
        SizedBox(width: size * .35),
        Text(
          item.$2,
          style: TextStyle(fontSize: size, color: forest),
        ),
      ],
    ],
  );
}

class StudyBar extends StatelessWidget {
  const StudyBar(
    this.day, {
    super.key,
    this.future = false,
    this.selected = false,
  });
  final StudyDay day;
  final bool future, selected;
  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: const BorderRadius.vertical(top: Radius.circular(5)),
    child: future
        ? const ColoredBox(color: sky)
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (day.fresh > 0)
                Expanded(
                  flex: day.fresh,
                  child: const ColoredBox(color: gold),
                ),
              if (day.reviews > 0)
                Expanded(
                  flex: day.reviews,
                  child: ColoredBox(color: selected ? forest : leaf),
                ),
            ],
          ),
  );
}

/// The child and TV views deliberately only consume the shared weekly totals.
class WeeklyRecords extends StatefulWidget {
  const WeeklyRecords({
    super.key,
    required this.report,
    required this.scope,
    this.tv = false,
    this.notice,
  });
  final StudyReport report;
  final String scope;
  final bool tv;
  final String? notice;
  @override
  State<WeeklyRecords> createState() => _WeeklyRecordsState();
}

class _WeeklyRecordsState extends State<WeeklyRecords> {
  bool _future = false;
  int _pastDay = 6, _nextDay = 0;
  int get _index => _future ? _nextDay : _pastDay;
  void _select(int i) => setState(() {
    if (_future) {
      _nextDay = i.clamp(0, 6);
    } else {
      _pastDay = i.clamp(0, 6);
    }
  });
  void _switch() => setState(() => _future = !_future);

  KeyEventResult _key(FocusNode node, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.arrowLeft ||
        k == LogicalKeyboardKey.arrowRight) {
      _select(_index + (k == LogicalKeyboardKey.arrowLeft ? -1 : 1));
    } else if ([
      LogicalKeyboardKey.select,
      LogicalKeyboardKey.enter,
      LogicalKeyboardKey.numpadEnter,
      LogicalKeyboardKey.gameButtonA,
      LogicalKeyboardKey.space,
    ].contains(k)) {
      if (e is KeyDownEvent) _switch();
    } else if ([
      LogicalKeyboardKey.escape,
      LogicalKeyboardKey.gameButtonB,
      LogicalKeyboardKey.browserBack,
    ].contains(k)) {
      if (e is KeyDownEvent) Navigator.maybePop(context);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final days = widget.report.range(_future ? 7 : 0, 7);
    final chosen = days[_index];
    int count(StudyDay day) => _future ? day.due : day.total;
    final peak = days.map(count).fold(1, (a, b) => a > b ? a : b);
    return Scaffold(
      backgroundColor: sage,
      body: SafeArea(
        child: Focus(
          autofocus: true,
          onKeyEvent: _key,
          child: LayoutBuilder(
            builder: (context, box) {
              final wide = box.maxWidth >= 670 && box.maxHeight >= 350;
              final u = wide
                  ? (box.maxWidth / 100).clamp(7.0, box.maxHeight / 50)
                  : 8.0;
              Widget label(
                String text,
                double size, {
                bool bold = false,
                Color color = forest,
              }) => FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  text,
                  style: TextStyle(
                    color: color,
                    fontSize: u * size,
                    fontWeight: bold ? FontWeight.bold : FontWeight.w500,
                  ),
                ),
              );
              final chart = Container(
                padding: EdgeInsets.all(wide ? u * 2.4 : 12),
                decoration: BoxDecoration(
                  color: paper,
                  borderRadius: BorderRadius.circular(22),
                ),
                child: Column(
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: label(
                            _future ? '未来 7 天到期' : '最近 7 天',
                            2.6,
                            bold: true,
                          ),
                        ),
                        const Spacer(),
                        if (!_future)
                          FittedBox(
                            child: RecordsLegend(size: wide ? u * 1.8 : 13),
                          ),
                      ],
                    ),
                    SizedBox(height: u * 2),
                    Expanded(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: List.generate(7, (i) {
                          final day = days[i], selected = _index == i;
                          return Expanded(
                            child: Semantics(
                              button: true,
                              selected: selected,
                              label:
                                  '${dayTitle(day.date)}，${count(day)}${_future ? "张" : "次"}',
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: () => _select(i),
                                child: Container(
                                  margin: EdgeInsets.symmetric(
                                    horizontal: u * .2,
                                  ),
                                  padding: EdgeInsets.symmetric(
                                    vertical: u,
                                    horizontal: u * .3,
                                  ),
                                  decoration: BoxDecoration(
                                    color: selected ? sage : null,
                                    border: Border.all(
                                      width: wide ? u * .32 : 2,
                                      color: selected
                                          ? forest
                                          : Colors.transparent,
                                    ),
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.end,
                                    children: [
                                      Expanded(
                                        child: LayoutBuilder(
                                          builder: (context, b) => Column(
                                            mainAxisAlignment:
                                                MainAxisAlignment.end,
                                            children: [
                                              SizedBox(
                                                height: b.maxHeight * .2,
                                                child: label(
                                                  '${count(day)}',
                                                  2.4,
                                                  bold: true,
                                                ),
                                              ),
                                              SizedBox(
                                                width: b.maxWidth * .68,
                                                height:
                                                    b.maxHeight *
                                                    .76 *
                                                    count(day) /
                                                    peak,
                                                child: StudyBar(
                                                  day,
                                                  future: _future,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                      SizedBox(height: u * .8),
                                      label(
                                        _future && i == 0
                                            ? '明天'
                                            : !_future && i == 6
                                            ? '今天'
                                            : weekday(day.date),
                                        1.85,
                                        bold: selected,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          );
                        }),
                      ),
                    ),
                  ],
                ),
              );
              final detail = Container(
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  color: forest,
                  borderRadius: BorderRadius.circular(22),
                ),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Positioned(
                      bottom: 0,
                      right: 0,
                      child: GardenScene(width: wide ? u * 25 : 145),
                    ),
                    Padding(
                      padding: EdgeInsets.fromLTRB(16, 8, 16, wide ? u * 9 : 8),
                      child: Align(
                        alignment: wide
                            ? Alignment.center
                            : Alignment.centerLeft,
                        child: Semantics(
                          liveRegion: true,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Column(
                              crossAxisAlignment: wide
                                  ? CrossAxisAlignment.center
                                  : CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                label(
                                  '${dayTitle(chosen.date)} · ${weekday(chosen.date)}',
                                  2.3,
                                  color: paper,
                                ),
                                label(
                                  '${count(chosen)} ${_future ? "张" : "次"}',
                                  wide ? 6.5 : 4.5,
                                  bold: true,
                                  color: paper,
                                ),
                                label(
                                  _future
                                      ? '按当前排程预计到期'
                                      : '新学 ${chosen.fresh} 次   复习 ${chosen.reviews} 次',
                                  2,
                                  color: paper,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              );
              final header = Row(
                children: [
                  if (!widget.tv)
                    const BackButton()
                  else
                    Icon(Icons.eco_rounded, color: forest, size: 4 * u),
                  Flexible(child: label('学习记录', wide ? 3.4 : 2.5, bold: true)),
                  SizedBox(width: 2 * u),
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: label(widget.scope, wide ? 2.2 : 1.8),
                    ),
                  ),
                ],
              );
              final footer = FittedBox(
                fit: BoxFit.scaleDown,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    if (widget.tv) ...[
                      label('← → 选日期', 1.9),
                      SizedBox(width: 3 * u),
                    ],
                    FilledButton(
                      onPressed: _switch,
                      style: FilledButton.styleFrom(backgroundColor: forest),
                      child: Padding(
                        padding: EdgeInsets.symmetric(vertical: u * .6),
                        child: label(
                          '${widget.tv ? "确认  " : ""}${_future ? "看学习记录" : "看未来到期"}',
                          1.9,
                          color: paper,
                        ),
                      ),
                    ),
                    if (widget.tv) ...[
                      SizedBox(width: 3 * u),
                      label('返回 退出', 1.9),
                    ],
                  ],
                ),
              );
              final top = [
                header,
                if (widget.notice != null) label(widget.notice!, 1.8),
                SizedBox(height: 2 * u),
              ];
              if (!wide)
                return ListView(
                  padding: const EdgeInsets.all(12),
                  children: [
                    ...top,
                    SizedBox(height: 260, child: chart),
                    const SizedBox(height: 12),
                    SizedBox(height: 158, child: detail),
                    const SizedBox(height: 16),
                    Center(child: footer),
                  ],
                );
              return Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: u * 5,
                  vertical: box.maxHeight * .05,
                ),
                child: Column(
                  children: [
                    ...top,
                    Expanded(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(flex: 2, child: chart),
                          SizedBox(width: 2 * u),
                          Expanded(child: detail),
                        ],
                      ),
                    ),
                    SizedBox(height: 2 * u),
                    footer,
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
