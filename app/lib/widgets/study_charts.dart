import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:wordsprout_study/records.dart';

import '../theme/theme.dart';

class RecordPanel extends StatelessWidget {
  const RecordPanel({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: paper,
      borderRadius: BorderRadius.circular(18),
      border: Border.all(color: SproutColors.border),
    ),
    child: child,
  );
}

class PanelTitle extends StatelessWidget {
  const PanelTitle(this.title, {super.key});
  final String title;
  @override
  Widget build(BuildContext context) => Text(
    title,
    style: const TextStyle(
      fontSize: 17,
      fontWeight: FontWeight.w700,
      color: SproutColors.ink,
    ),
  );
}

class DailyChart extends StatelessWidget {
  const DailyChart({
    super.key,
    required this.days,
    required this.index,
    required this.onSelect,
  });
  final List<StudyDay> days;
  final int index;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final max = days.map((d) => d.total).fold(1, math.max);
    final step = (max / 3).ceil();
    const height = 168.0;
    const style = TextStyle(fontSize: 12, color: SproutColors.inkSoft);
    return Padding(
      padding: const EdgeInsets.only(top: 22, right: 6, bottom: 2),
      child: LayoutBuilder(
        builder: (context, b) {
          final count = days.length;
          final ticks = math.min(
            count - 1,
            math.max(2, ((b.maxWidth - 36) / 70).floor()),
          );
          final labels = {
            for (int i = 0; i <= ticks; i++) (i * (count - 1) / ticks).round(),
          };
          return SizedBox(
            height: height + 34,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                for (int level = 0; level <= 3; level++)
                  Positioned(
                    left: 0,
                    right: 0,
                    top: (3 - level) * height / 3 - 10,
                    height: 20,
                    child: Row(
                      children: [
                        SizedBox(
                          width: 28,
                          child: FittedBox(
                            alignment: Alignment.centerRight,
                            fit: BoxFit.scaleDown,
                            child: Text('${level * step}', style: style),
                          ),
                        ),
                        const SizedBox(width: 8),
                        const Expanded(
                          child: Divider(
                            color: Color(0xffe7ece5),
                            thickness: 1,
                          ),
                        ),
                      ],
                    ),
                  ),
                Positioned(
                  left: 36,
                  right: 0,
                  top: 0,
                  height: height + 34,
                  child: LayoutBuilder(
                    builder: (context, chart) {
                      final w = chart.maxWidth / count;
                      void pick(double x) =>
                          onSelect((x / w).floor().clamp(0, count - 1));
                      return GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTapUp: (d) => pick(d.localPosition.dx),
                        onHorizontalDragUpdate: (d) => pick(d.localPosition.dx),
                        child: Stack(
                          clipBehavior: Clip.none,
                          children: [
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: List.generate(count, (i) {
                                final day = days[i];
                                final label =
                                    '${dayTitle(day.date)} · 新学 ${day.fresh} 次 · 复习 ${day.reviews} 次';
                                return Expanded(
                                  child: Semantics(
                                    label: label,
                                    button: true,
                                    selected: i == index,
                                    onTap: () => onSelect(i),
                                    child: Tooltip(
                                      message: label,
                                      excludeFromSemantics: true,
                                      child: Container(
                                        height: height,
                                        color: i == index
                                            ? sage
                                            : Colors.transparent,
                                        alignment: Alignment.bottomCenter,
                                        child: SizedBox(
                                          width: math.min(w * .72, 38),
                                          height:
                                              height * day.total / (3 * step),
                                          child: StudyBar(
                                            day,
                                            selected: i == index,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                );
                              }),
                            ),
                            Positioned(
                              left: ((index + .5) * w - 4).clamp(
                                0,
                                chart.maxWidth - 8,
                              ),
                              top: height + 2,
                              width: 8,
                              height: 3,
                              child: const ColoredBox(color: forest),
                            ),
                            for (final i in labels)
                              Positioned(
                                left: ((i + .5) * w - 18).clamp(
                                  -10,
                                  chart.maxWidth - 30,
                                ),
                                top: height + 8,
                                width: 36,
                                height: 20,
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text(
                                    count == 7
                                        ? weekday(days[i].date)
                                        : monthDay(days[i].date),
                                    style: style,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class StudyCalendar extends StatelessWidget {
  const StudyCalendar({
    super.key,
    required this.report,
    required this.selected,
    required this.older,
    required this.onFlip,
    required this.onSelect,
  });
  final StudyReport report;
  final int selected;
  final bool older;
  final VoidCallback onFlip;
  final ValueChanged<int> onSelect;
  static const colors = [
    Color(0xffedf0e9),
    Color(0xffcce3ce),
    Color(0xff94c6a5),
    leaf,
    forest,
  ];
  int _level(int n) => n == 0
      ? 0
      : n <= 5
      ? 1
      : n <= 10
      ? 2
      : n <= 20
      ? 3
      : 4;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, b) {
      final compact = b.maxWidth < 480;
      final cols = compact ? 13 : 26;
      final start =
          1 -
          report.today.weekday -
          (cols - 1) * 7 -
          (compact && older ? 91 : 0);
      final width = (b.maxWidth - 20) / cols;
      final height = width.clamp(18.0, 24.0);
      final monthStarts = [
        for (var i = 0; i < cols - 1; i++)
          if (report.day(start + i * 7).date.day <= 7) i,
      ];
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 12,
            runSpacing: 6,
            children: [
              const PanelTitle('学习日历'),
              if (compact)
                TextButton(
                  onPressed: onFlip,
                  child: Text(older ? '后 13 周 ›' : '‹ 前 13 周'),
                )
              else
                const Text('近 26 周'),
              Tooltip(
                message: '0、1–5、6–10、11–20、21 次及以上',
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('少'),
                    for (final color in colors)
                      Container(
                        margin: const EdgeInsets.symmetric(horizontal: 2),
                        width: 11,
                        height: 11,
                        decoration: BoxDecoration(
                          color: color,
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                    const Text('多'),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 25,
            child: Stack(
              children: [
                for (final i in monthStarts)
                  Positioned(
                    left: 20 + i * width,
                    width: width * 2,
                    height: 24,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        '${report.day(start + i * 7).date.month}月',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          for (int row = 0; row < 7; row++)
            SizedBox(
              height: height,
              child: Row(
                children: [
                  SizedBox(
                    width: 20,
                    child: row.isOdd
                        ? null
                        : FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              '一二三四五六日'[row],
                              style: const TextStyle(fontSize: 12),
                            ),
                          ),
                  ),
                  for (int i = 0; i < cols; i++)
                    Expanded(child: _cell(start + i * 7 + row)),
                ],
              ),
            ),
        ],
      );
    },
  );

  Widget _cell(int offset) {
    if (offset > 0) return const SizedBox.shrink();
    final day = report.day(offset);
    final label = '${dayTitle(day.date)} · ${day.total} 次';
    return Semantics(
      button: true,
      selected: selected == offset,
      label: label,
      child: Tooltip(
        message: label,
        excludeFromSemantics: true,
        child: InkWell(
          onTap: () => onSelect(offset),
          child: Container(
            margin: const EdgeInsets.all(2),
            decoration: BoxDecoration(
              color: colors[_level(day.total)],
              borderRadius: BorderRadius.circular(3),
              boxShadow: offset == selected
                  ? const [
                      BoxShadow(color: forest, spreadRadius: 2),
                      BoxShadow(color: paper, spreadRadius: 1),
                    ]
                  : null,
            ),
          ),
        ),
      ),
    );
  }
}

class Forecast extends StatelessWidget {
  const Forecast(this.days, {super.key});
  final List<StudyDay> days;
  @override
  Widget build(BuildContext context) {
    final max = days.map((d) => d.due).fold(1, math.max);
    final total = days.fold(0, (n, d) => n + d.due);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 14,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [const PanelTitle('未来 7 天到期'), Text('共 $total 张')],
        ),
        const SizedBox(height: 12),
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            for (final day in days)
              Expanded(
                child: Semantics(
                  excludeSemantics: true,
                  label: '${dayTitle(day.date)}到期 ${day.due} 张',
                  child: Column(
                    children: [
                      SizedBox(
                        height: 25,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text('${day.due}'),
                        ),
                      ),
                      FractionallySizedBox(
                        widthFactor: .55,
                        child: Container(
                          height: 95 * day.due / max,
                          decoration: const BoxDecoration(
                            color: sky,
                            borderRadius: BorderRadius.vertical(
                              top: Radius.circular(5),
                            ),
                          ),
                        ),
                      ),
                      SizedBox(
                        height: 26,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            day == days.first ? '明天' : weekday(day.date),
                            style: const TextStyle(fontSize: 13),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 10),
        const Text(
          '仅含当前已排期的卡，复习后会变化',
          style: TextStyle(fontSize: 12, color: SproutColors.inkSoft),
        ),
      ],
    );
  }
}
