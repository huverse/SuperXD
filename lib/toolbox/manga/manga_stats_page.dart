import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';

import 'package:superxd/domain/manga_maintenance_models.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';

class MangaStatsPage extends StatefulWidget {
  const MangaStatsPage({super.key, required this.service});

  final MangaService service;

  @override
  State<MangaStatsPage> createState() => _MangaStatsPageState();
}

String _duration(int milliseconds) {
  final d = Duration(milliseconds: milliseconds);
  final minutes = d.inMinutes.remainder(60);
  final seconds = d.inSeconds.remainder(60);
  if (d.inHours > 0) return '${d.inHours} 小时 $minutes 分';
  if (minutes > 0) return '$minutes 分 $seconds 秒';
  return milliseconds > 0 && seconds == 0 ? '不到 1 秒' : '$seconds 秒';
}

class _MangaStatsPageState extends State<MangaStatsPage> {
  Future<MangaReadingHeatmap>? _data;

  @override
  Widget build(BuildContext context) => MangaToolPage(
    title: '阅读统计',
    future: _data ??= readMangaData(() => widget.service.workspace.readingHeatmap()),
    retry: () => setState(() {
      _data = null;
    }),
    content: (data) {
      final metrics = {
        '阅读页数': '${data.totalPagesRead}',
        '完成章节': '${data.totalChaptersCompleted}',
        '活跃天数': '${data.activeDays}',
        '当前连续': '${data.currentStreak} 天',
      };
      final theme = Theme.of(context).textTheme;
      final secondary = TextStyle(fontSize: CampusFontSize.secondary, color: CampusPalette.of(context).onSurfaceVariant);
      return ListView(
        padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
        children: [
          CampusSurface(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('累计阅读时长', style: secondary),
                Text(_duration(data.totalDurationMs), style: theme.headlineMedium),
                const SizedBox(height: CampusGap.large),
                LayoutBuilder(
                  builder: (context, box) {
                    final label = campusTextWidth(context, '完成章节', style: secondary);
                    final needed = metrics.values.fold(label, (width, value) =>
                        math.max(width, campusTextWidth(context, value, style: theme.titleMedium)));
                    final count = [4, 2, 1].firstWhere(
                      (n) => n * needed + (n - 1) * CampusGap.small <= box.maxWidth || n == 1,
                    );
                    return Wrap(
                      spacing: CampusGap.small,
                      runSpacing: CampusGap.medium,
                      children: [
                        for (final metric in metrics.entries)
                          SizedBox(
                            width: (box.maxWidth - CampusGap.small * (count - 1)) / count,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(metric.key, style: secondary),
                                Text(metric.value, style: theme.titleMedium),
                              ],
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ],
            ),
          ),
          const SizedBox(height: CampusGap.section),
          Text('近 ${data.days.length} 天（北京时间）', style: theme.titleMedium),
          const SizedBox(height: CampusGap.small),
          if (data.days.isNotEmpty)
            CampusSurface(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _Calendar(days: data.days),
                  const SizedBox(height: CampusGap.small),
                  Text('最长连续 ${data.longestStreak} 天', style: secondary),
                ],
              ),
            ),
        ],
      );
    },
  );
}

class _Calendar extends StatefulWidget {
  const _Calendar({required this.days});
  final List<MangaDailyReading> days;

  @override
  State<_Calendar> createState() => _CalendarState();
}

class _CalendarState extends State<_Calendar> {
  late int _selected = widget.days.length - 1;
  final _weeks = ScrollController();

  @override
  void dispose() {
    _weeks.dispose();
    super.dispose();
  }

  Widget _fade(BuildContext context, Widget? child) => ShaderMask(
    blendMode: BlendMode.dstIn,
    shaderCallback: (bounds) {
      // reverse 使最新一周在右边。绘制时再读滚动范围，初次布局及窗口变化都能取到正确尺寸。
      if (!_weeks.hasClients || !_weeks.position.hasContentDimensions || bounds.width <= 0) {
        return const LinearGradient(colors: [Colors.white, Colors.white]).createShader(bounds);
      }
      final position = _weeks.position;
      final reversed = position.axisDirection == AxisDirection.left;
      Color edge(double remaining) =>
          Colors.white.withValues(alpha: 1 - (remaining / (bounds.width * .08)).clamp(0.0, 1.0));
      return LinearGradient(
        stops: const [0, .08, .92, 1],
        colors: [
          edge(reversed ? position.extentAfter : position.extentBefore),
          Colors.white,
          Colors.white,
          edge(reversed ? position.extentBefore : position.extentAfter),
        ],
      ).createShader(bounds);
    },
    child: child,
  );

  void _select(int index) {
    if (index >= 0 && index < widget.days.length) setState(() => _selected = index);
  }

  @override
  Widget build(BuildContext context) {
    final days = widget.days;
    final selected = days[_selected];
    final palette = CampusPalette.of(context);
    final colors = [
      palette.outlineSubtle.withValues(alpha: .4),
      for (final weight in [.28, .52, .76, 1.0]) Color.lerp(palette.surface, palette.accentText, weight)!,
    ];
    // 366 天从周日起算会跨 54 个自然周。仅此时采用周日为首列第一格，保留全部日期和 53 列。
    final weekday = DateTime.parse('${days.first.day}T00:00:00Z').weekday;
    final start = weekday == DateTime.sunday ? 0 : weekday - 1;
    final labels = weekday == DateTime.sunday ? '日一二三四五六' : '一二三四五六日';
    final weeks = (days.length + start + 6) ~/ 7;
    final cell = math.max(28.0, campusTextHeight(context, '日').ceilToDouble());
    final width = weeks * cell;
    final grid = _Heatmap(days, colors, cell, start, _selected, _select);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Column(
              children: [
                for (final label in labels.split(''))
                  SizedBox(
                    height: cell,
                    child: Center(child: Text(label)),
                  ),
              ],
            ),
            const SizedBox(width: CampusGap.small),
            Expanded(
              child: LayoutBuilder(
                builder: (context, box) => ListenableBuilder(
                  listenable: _weeks,
                  builder: (context, child) {
                    final visibleLeft = _weeks.hasClients && _weeks.position.hasContentDimensions
                        ? (_weeks.position.axisDirection == AxisDirection.left
                            ? math.max(0.0, width - _weeks.position.viewportDimension - _weeks.offset)
                            : _weeks.offset)
                        : math.max(0.0, width - box.maxWidth);
                    return _fade(
                      context,
                      SingleChildScrollView(
                        controller: _weeks,
                        scrollDirection: Axis.horizontal,
                        reverse: true,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SizedBox(
                              width: width,
                              height: campusTextHeight(context, '12月') + CampusGap.tight,
                              child: Stack(
                                children: [
                                  for (var i = 0; i < days.length; i++)
                                    if (days[i].day.endsWith('-01'))
                                      if (((i + start) ~/ 7) * cell >= visibleLeft - 2)
                                        Positioned(
                                          left: ((i + start) ~/ 7) * cell,
                                          child: Text('${int.parse(days[i].day.substring(5, 7))}月'),
                                        ),
                                ],
                              ),
                            ),
                            child!,
                          ],
                        ),
                      ),
                    );
                  },
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    excludeFromSemantics: true,
                    onTapUp: (event) {
                      final p = event.localPosition;
                      _select((p.dx ~/ cell) * 7 + (p.dy ~/ cell) - start);
                    },
                    child: CustomPaint(key: const ValueKey('manga-heatmap'), painter: grid, size: Size(width, cell * 7)),
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: CampusGap.small),
        Wrap(
          spacing: CampusGap.tight,
          runSpacing: CampusGap.tight,
          alignment: WrapAlignment.end,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            const Text('少'),
            for (final color in colors)
              DecoratedBox(
                decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(CampusGap.tight)),
                child: const SizedBox.square(dimension: CampusGap.large),
              ),
            const Text('多'),
          ],
        ),
        const SizedBox(height: CampusGap.medium),
        Text(selected.day, style: Theme.of(context).textTheme.titleMedium),
        Text(_detail(selected)),
      ],
    );
  }
}

String _detail(MangaDailyReading day) => '${_duration(day.durationMs)}，${day.pagesRead} 页，完成 ${day.chaptersCompleted} 章';

class _Heatmap extends CustomPainter {
  _Heatmap(this.days, this.colors, this.cell, this.start, this.selected, this.select);
  final List<MangaDailyReading> days;
  final List<Color> colors;
  final double cell;
  final int start;
  final int selected;
  final ValueChanged<int> select;

  Rect _bounds(int index) => Rect.fromLTWH(((index + start) ~/ 7) * cell, ((index + start) % 7) * cell, cell, cell);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint();
    final border = Paint()
      ..color = colors.last
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    final clip = canvas.getLocalClipBounds();
    for (var i = 0; i < days.length; i++) {
      final rect = _bounds(i);
      if (!clip.overlaps(rect)) continue;
      final shape = RRect.fromRectAndRadius(rect.deflate(i == selected ? 5 : 2), const Radius.circular(4));
      canvas.drawRRect(shape, paint..color = colors[days[i].level]);
      if (i == selected) canvas.drawRRect(shape.inflate(3), border);
    }
  }

  @override
  SemanticsBuilderCallback get semanticsBuilder =>
      (_) => [
        for (var i = 0; i < days.length; i++)
          CustomPainterSemantics(
            key: ValueKey(days[i].day),
            rect: _bounds(i),
            properties: SemanticsProperties(
              label: '${days[i].day} ${_detail(days[i])}',
              textDirection: TextDirection.ltr,
              selected: selected == i,
              button: true,
              onTap: () => select(i),
            ),
          ),
      ];

  @override
  bool shouldRepaint(_Heatmap old) =>
      selected != old.selected || days != old.days || cell != old.cell || colors.last != old.colors.last;
}
