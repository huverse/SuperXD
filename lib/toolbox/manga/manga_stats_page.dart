import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals, precisionErrorTolerance;
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';

import 'package:superxd/domain/manga_maintenance_models.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/manga/manga_metrics.dart';
import 'package:superxd/toolbox/manga/manga_parts.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';

class MangaStatsPage extends StatefulWidget {
  const MangaStatsPage({super.key, required this.service, this.onLibrary});

  final MangaService service;
  final VoidCallback? onLibrary;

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
  // [人工决策-2026-12-31 22:13:32] D8 在架、完读与章节汇总独立于阅读日历，零活跃日也展示。
  Future<MangaStatsSummary>? _summary;
  Future<MangaReadingHeatmap>? _activity;

  @override
  void didUpdateWidget(MangaStatsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.service != widget.service) {
      _summary = null;
      _activity = null;
    }
  }

  Widget _section<T extends Object>(Future<T> future, String label, VoidCallback retry, Widget Function(T) build) =>
      FutureBuilder<T>(
        key: ObjectKey(future),
        future: future,
        builder: (context, snapshot) {
          if (snapshot.hasError) return CampusLoadError(message: '读取$label失败', onRetry: retry);
          final data = snapshot.data;
          return data == null ? CampusLoading(label: '读取$label') : build(data);
        },
      );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: mangaAppBar(context, '阅读统计', incognito: false, onBack: () => Navigator.pop(context)),
    body: CampusScrollFade(
      child: SafeArea(
        bottom: false,
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: SingleChildScrollView(
              padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _section(
                    _summary ??= readMangaData(widget.service.workspace.statsSummary),
                    '藏书汇总',
                    () => setState(() {
                      _summary = null;
                    }),
                    (summary) => CampusSurface(
                      padding: const EdgeInsets.all(CampusGap.medium),
                      child: mangaMetrics(context, [
                        ('在架', '${summary.books}', null),
                        ('已读完', '${summary.finished}', null),
                        ('总章节', '${summary.chapters}', null),
                        ('已读章节', '${summary.readChapters}', null),
                      ]),
                    ),
                  ),
                  _section(
                    _activity ??= readMangaData(widget.service.workspace.readingHeatmap),
                    '阅读记录',
                    () => setState(() {
                      _activity = null;
                    }),
                    _reading,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );

  Widget _reading(MangaReadingHeatmap data) {
    // 工作区会补齐区间内所有日期，空书库也有一整年的格子。
    if (data.activeDays == 0 || data.days.isEmpty) {
      final onLibrary = widget.onLibrary;
      return mangaActivityEmpty(
        context,
        CampusIcons.weekGrid,
        data.days.isEmpty ? '暂无阅读记录' : '近 ${data.days.length} 天暂无阅读记录',
        subtitle: '无痕阅读不计入统计',
        action: onLibrary == null
            ? null
            : mangaAction('去书架', CampusIcons.library, () {
                Navigator.pop(context);
                onLibrary();
              }, primary: true),
      );
    }
    final theme = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        MangaDateHeader('近 ${data.days.length} 天（北京时间）'),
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
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: CampusGap.small,
          runSpacing: CampusGap.tight,
          children: [
            const MangaDateHeader('全年概览'),
            Padding(
              padding: const EdgeInsets.only(top: CampusGap.section, bottom: CampusGap.small),
              child: Text('最长连续 ${data.longestStreak} 天', style: theme.bodyMedium),
            ),
          ],
        ),
        _Calendar(days: data.days),
      ],
    );
  }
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

  // [人工决策-2026-12-31 22:13:32] D7 概览按周定位，逐日点击及读屏仍在大网格内完成。
  Widget _overview(List<Color> colors, int start, int weeks, double cell) => LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.maxWidth;
      final rows = width / weeks >= 10 ? 1 : 2;
      final columns = (weeks + rows - 1) ~/ rows;
      final step = width / columns;
      // 外框向上取整，避免小数余量延续到下方逐日网格的触区坐标。
      final height = (rows * 7 * step + (rows - 1) * CampusGap.medium).ceilToDouble();
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onTapUp: (event) {
          final p = event.localPosition;
          if (!(Offset.zero & Size(width, height)).contains(p) || !_weeks.hasClients) return;
          final row = rows == 1 || p.dy < height / 2 ? 0 : 1;
          final week = math.min(weeks - 1, row * columns + (p.dx ~/ step));
          final position = _weeks.position;
          if (!position.hasContentDimensions) return;
          // 绘制坐标从左往右，反向横滚的零点在最右侧。尽量让所点周居中。
          final fromStart = position.axisDirection == AxisDirection.left ? weeks - 1 - week : week;
          final target = (fromStart + .5) * cell - position.viewportDimension / 2;
          _weeks.jumpTo(target.clamp(position.minScrollExtent, position.maxScrollExtent));
        },
        child: CustomPaint(
          key: const ValueKey('manga-heatmap-overview'),
          size: Size(width, height),
          painter: _Heatmap(widget.days, colors, step, start, columns),
        ),
      );
    },
  );

  @override
  Widget build(BuildContext context) {
    final days = widget.days;
    final selected = days[_selected];
    final palette = CampusPalette.of(context);
    final colors = [
      // 预合成实底，避免透明卡片后方的壁纸影响未读格与阅读描边的对比度。
      Color.alphaBlend(palette.outlineSubtle.withValues(alpha: .4), palette.surface),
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

    final grid = _Heatmap(days, colors, cell, start, weeks, selected: _selected, select: _select);
    final gridSize = Size(width, cell * 7);
    final detail = Column(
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
                decoration: BoxDecoration(
                  color: color,
                  borderRadius: BorderRadius.circular(CampusGap.tight),
                  border: color == colors.first ? null : Border.all(color: palette.accentText),
                ),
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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        CampusSurface(child: _overview(colors, start, weeks, cell)),
        const MangaDateHeader('阅读日历'),
        CampusSurface(child: detail),
      ],
    );
  }
}

String _detail(MangaDailyReading day) => '${_duration(day.durationMs)}，${day.pagesRead} 页，完成 ${day.chaptersCompleted} 章';

class _Heatmap extends CustomPainter {
  _Heatmap(this.days, this.colors, this.cell, this.start, this.columns, {this.selected, this.select});
  final List<MangaDailyReading> days;
  final List<Color> colors;
  final double cell;
  final int start;
  final int columns;
  final int? selected;
  final ValueChanged<int>? select;

  Rect _bounds(int index) {
    final week = (index + start) ~/ 7;
    final row = week ~/ columns;
    final x = (week % columns) * cell;
    final y = row * (cell * 7 + CampusGap.medium) + ((index + start) % 7) * cell;
    return Rect.fromLTWH(x, y, cell, cell);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint();
    final border = Paint()
      ..color = colors.last
      ..style = PaintingStyle.stroke;
    final overview = select == null;
    final radius = Radius.circular(overview ? 2 : 4);
    final clip = canvas.getLocalClipBounds();
    for (var i = 0; i < days.length; i++) {
      final rect = _bounds(i);
      if (!clip.overlaps(rect)) continue;
      final inset = overview ? 1.0 : i == selected ? 5.0 : 2.0;
      final shape = RRect.fromRectAndRadius(rect.deflate(inset), radius);
      final level = days[i].level;
      canvas.drawRRect(shape, paint..color = colors[level]);
      if (level > 0) canvas.drawRRect(shape.deflate(.5), border..strokeWidth = 1);
      if (i == selected) canvas.drawRRect(shape.inflate(3), border..strokeWidth = 2);
    }
  }

  @override
  SemanticsBuilderCallback? get semanticsBuilder {
    final onTap = select;
    if (onTap == null) return null;
    return (_) => [
      for (var i = 0; i < days.length; i++)
        CustomPainterSemantics(
          key: ValueKey(days[i].day),
          rect: _bounds(i),
          properties: SemanticsProperties(
            label: '${days[i].day} ${_detail(days[i])}',
            textDirection: TextDirection.ltr,
            selected: selected == i,
            button: true,
            onTap: () => onTap(i),
          ),
        ),
    ];
  }

  @override
  bool shouldRepaint(_Heatmap old) =>
      selected != old.selected || days != old.days || cell != old.cell || columns != old.columns ||
      !listEquals(colors, old.colors);
}
