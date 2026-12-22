import 'dart:math' as math;

import 'package:flutter/foundation.dart' show precisionErrorTolerance;
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';

import 'package:superxd/domain/manga_maintenance_models.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/manga/manga_history_view.dart' show mangaActivityEmpty;
import 'package:superxd/toolbox/manga/manga_metrics.dart';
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
      // 工作区会补齐区间内所有日期，空书库也有一整年的格子。
      if (data.activeDays == 0 || data.days.isEmpty) {
        return CustomScrollView(
          slivers: [
            SliverFillRemaining(
              hasScrollBody: false,
              child: mangaActivityEmpty(
                context,
                CampusIcons.weekGrid,
                data.days.isEmpty ? '暂无阅读记录' : '近 ${data.days.length} 天暂无阅读记录',
                subtitle: '无痕阅读不计入统计',
              ),
            ),
            const CampusScrollTail(),
          ],
        );
      }
      final theme = Theme.of(context).textTheme;
      return ListView(
        padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
        children: [
          BalancedText('近 ${data.days.length} 天（北京时间）', style: theme.titleMedium),
          const SizedBox(height: CampusGap.small),
          CampusSurface(
            child: Column(
              children: [
                Text('累计阅读时长', style: theme.bodyMedium),
                const SizedBox(height: CampusGap.tight),
                BalancedText(
                  _duration(data.totalDurationMs),
                  style: theme.headlineMedium,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: CampusGap.large),
                mangaMetrics(context, [
                  ('阅读页数', '${data.totalPagesRead}', null),
                  ('完成章节', '${data.totalChaptersCompleted}', null),
                  ('活跃天数', '${data.activeDays}', null),
                  ('当前连续', '${data.currentStreak} 天', null),
                ]),
              ],
            ),
          ),
          const SizedBox(height: CampusGap.section),
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: CampusGap.small,
            runSpacing: CampusGap.tight,
            children: [
              Text('阅读日历', style: theme.titleMedium),
              Text('最长连续 ${data.longestStreak} 天', style: theme.bodyMedium),
            ],
          ),
          const SizedBox(height: CampusGap.small),
          CampusSurface(child: _Calendar(days: data.days)),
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

  // 切换高对比度只改遮罩，保持横向滚动节点和 _weeks 的单一绑定。
  Widget _fade(bool highContrast, Widget child) => ShaderMask(
    blendMode: BlendMode.dstIn,
    shaderCallback: (bounds) {
      // reverse 使最新一周在右边。绘制时再读滚动范围，初次布局及窗口变化都能取到正确尺寸。
      if (highContrast || !_weeks.hasClients || !_weeks.position.hasContentDimensions || bounds.width <= 0) {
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
    // 触摸和逐日语义共用同一套坐标，格子放不下时仍可横向滚动。
    final cell = math.max(kMinInteractiveDimension, campusTextHeight(context, '日').ceilToDouble());
    final width = weeks * cell;
    // 末月可能只占一列，标签按实际文字宽度向左让位，横拖时只检查月界。
    final months = <(double, String, double)>[];
    for (var i = 0; i < days.length; i++) {
      if (i != 0 && !days[i].day.endsWith('-01')) continue;
      final label = '${int.parse(days[i].day.substring(5, 7))}月';
      final size = campusTextWidth(context, label).ceilToDouble();
      final x = ((i + start) ~/ 7) * cell;
      months.add((math.min(x, width - size), label, size));
    }

    // 窄屏只容得下约一个月。月初滑出屏幕后把月名留在左缘，直到下一月接替。
    List<Widget> monthLabels(double left, double right) {
      final result = <Widget>[];
      for (final (index, (x, label, size)) in months.indexed) {
        final end = index + 1 < months.length ? months[index + 1].$1 - CampusGap.tight : width;
        final position = math.max(x, left);
        if (position + size <= math.min(end, right) + precisionErrorTolerance) {
          result.add(Positioned(left: position, child: Text(label)));
        }
      }
      return result;
    }

    final grid = _Heatmap(days, colors, cell, start, _selected, _select);
    final gridSize = Size(width, cell * 7);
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
                            ? math.max(0.0, width - box.maxWidth - _weeks.offset)
                            : _weeks.offset)
                        : math.max(0.0, width - box.maxWidth);
                    return _fade(
                      MediaQuery.highContrastOf(context),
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
                              child: Stack(children: monthLabels(
                                visibleLeft > 0 ? visibleLeft + box.maxWidth * .08 : 0,
                                visibleLeft + box.maxWidth,
                              )),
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
                      if (!(Offset.zero & gridSize).contains(p)) return;
                      _select((p.dx ~/ cell) * 7 + (p.dy ~/ cell) - start);
                    },
                    child: CustomPaint(key: const ValueKey('manga-heatmap'), painter: grid, size: gridSize),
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
        BalancedText(selected.day, style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: CampusGap.tight),
        BalancedText(_detail(selected), style: Theme.of(context).textTheme.bodyMedium),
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
