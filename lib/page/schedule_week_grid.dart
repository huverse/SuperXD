import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_gateway.dart';
import 'package:superxd/domain/schedule_edit.dart';
import 'package:superxd/domain/schedule_store.dart';
import 'package:superxd/domain/week.dart';
import 'package:superxd/page/live_clock.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_tone.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';

// [人工决策-2026-12-09 23:09:51] 垂直周课表视图（今天页周课表模式与好友分享课表共用）：
// 借鉴 WakeUp 与主流日历周视图，采用固定顶部月/星期/日期栏 + 左侧节次作息时间轴 + OKLCH 感知等亮课程色块
// （顶部色条 + 柔和底色 + 高对比同色系文字，深浅四套配色均 ≥ 4.5:1），支持非本周淡显、重叠课角标与选择弹层、
// 午/晚分段细线与当日实时时间线。
// [人工决策-2026-12-10 13:10:00] 周课表节数与行高自适应（用户实测反馈固定 10 节导致下方空行难看）：
// 不再按学校作息表最大节数强行撑满，改为按本周实际课程的最大节次动态确定行数（至少 4 节保留上午骨架；整周无课时
// 退回非本周或 4–8 节紧凑网格），且仅渲染落在该范围内的非本周课以防已结课晚课撑出空排。
// [人工决策-2026-12-10 18:10:00] 周课表一屏尽览与黄金卡高比（用户反馈课程块纵向偏高，要求遵循「尽量无须额外滑动
// 即可看全当页」原则并结合人机工程与主流课表最佳实践优化）：
// 1）单节行高采用紧凑可读下限（约 48dp）与视觉均衡上限（约 62dp，两节连排卡高 ~121dp、宽高比 ~2.4:1，消除拉长感
//    与卡内大块留白），常规手机上 4–12 节均可一屏完整展示无须上滑（仅超小屏或特大字号自动回退滚动）；
// 2）学期课程按名称稳定排序后依次分配 10 组高分离度 OKLCH 色相，杜绝相邻课程撞成同色青蓝，整学期同课色不变；
// 3）适度收紧卡片内边距与字号比例减少五字课名孤字换行，当日实时时间线改柔透实线 + 左端圆点不压正文笔画。

// 周课表是 7 列高密度时间网格，内部字号按网格紧凑口径（相对标准 14px 下探并随系统缩放柔和夹紧），点开详情仍用全应用正文尺寸。
const _kHeaderWeekdaySize = CampusFontSize.secondary - 2;
const _kHeaderDaySize = CampusFontSize.secondary - 1;
const _kAxisPeriodSize = CampusFontSize.secondary - 1.5;
const _kAxisTimeSize = CampusFontSize.secondary - 4;
const _kBlockTitleSize = CampusFontSize.secondary - 2.5;
const _kBlockMetaSize = CampusFontSize.secondary - 3.5;
const _kBadgeSize = CampusFontSize.secondary - 4;

// 10 组高分离度 OKLCH 色相角（天蓝、暖杏、薄荷绿、薰衣草、珊瑚粉、湖青、琥珀黄、钴紫、青翠、玫瑰橙），
// 按最大视觉跨度交错排布，避免相邻课程落在相近冷色调，深浅模式明度均匀且对比度均 ≥ 4.5:1。
const _courseHues = <double>[
  220,
  34,
  158,
  292,
  350,
  192,
  76,
  258,
  132,
  14,
];

class WeekCourseTone {
  const WeekCourseTone({
    required this.fill,
    required this.accent,
    required this.title,
    required this.subtitle,
    required this.border,
  });
  final Color fill;
  final Color accent;
  final Color title;
  final Color subtitle;
  final Color border;
}

// 稳定 FNV-1a 32 位哈希：避免 String.hashCode 跨进程随机导致同门课颜色漂移。
int _stableCourseHash(String text) {
  var hash = 0x811c9dc5;
  for (final unit in text.codeUnits) {
    hash ^= unit;
    hash = (hash * 0x01000193) & 0x7fffffff;
  }
  return hash;
}

WeekCourseTone _weekCourseToneForHue(double hue, {required bool isDark}) {
  final tone = CampusTone.degrees(hue);
  if (isDark) {
    final accent = tone.pick(.68, .125);
    return WeekCourseTone(
      fill: tone.pick(.285, .048),
      accent: accent,
      title: tone.pick(.93, .03),
      subtitle: tone.pick(.82, .05),
      border: accent.withValues(alpha: .32),
    );
  }
  final accent = tone.pick(.66, .125);
  return WeekCourseTone(
    fill: tone.pick(.935, .036),
    accent: accent,
    title: tone.pick(.30, .085),
    subtitle: tone.pick(.40, .075),
    border: accent.withValues(alpha: .28),
  );
}

// 按课程名稳定取 OKLCH 同色系色组（fill / accent / title / subtitle / border）。
// 浅色 L=0.935 配深字 L=0.30/0.40（对比度 > 6:1）；深色 L=0.28 配亮字 L=0.92/0.82（对比度 > 7:1）。
WeekCourseTone weekCourseTone(String seed, {required bool isDark}) {
  final normalized = seed.trim();
  final hue = _courseHues[_stableCourseHash(normalized) % _courseHues.length];
  return _weekCourseToneForHue(hue, isDark: isDark);
}

// 为整学期课程分配互不撞色的稳定色组：对课程名去重排序后按高分离度色相表轮转分配，
// 10 门以内每门课必得独立色相、且跨周颜色始终一致。
Map<String, WeekCourseTone> buildWeekCourseTones(
  List<CourseRecord> courses, {
  required bool isDark,
}) {
  final names = {
    for (final course in courses) course.courseName.trim(),
  }.toList()
    ..sort();
  return {
    for (final (index, name) in names.indexed)
      name: _weekCourseToneForHue(_courseHues[index % _courseHues.length], isDark: isDark),
  };
}

class WeekCourseEntry {
  const WeekCourseEntry({required this.course, required this.meeting, required this.inCurrentWeek});
  final CourseRecord course;
  final CourseMeeting meeting;
  final bool inCurrentWeek;
}

class WeekGridBlock {
  const WeekGridBlock({
    required this.weekday,
    required this.start,
    required this.end,
    required this.inCurrentWeek,
    required this.entries,
  });
  final int weekday;
  final int start;
  final int end;
  final bool inCurrentWeek;
  final List<WeekCourseEntry> entries;

  WeekCourseEntry get primary => entries.first;
  int get overlapCount => entries.length;
}

// 将整周的课程会议按星期分桶并合并重叠时段，保证网格内绝不互相遮挡文字；
// showNonCurrentWeek 为真时，在完全空余的节次以低存在感展示非本周课程，方便核对单双周排课。
List<WeekGridBlock> layoutWeekBlocks({
  required List<CourseRecord> courses,
  required int week,
  required List<int> weekdays,
  bool showNonCurrentWeek = true,
}) {
  final allowedDays = weekdays.toSet();
  final activeByDay = <int, List<WeekCourseEntry>>{};
  final inactiveByDay = <int, List<WeekCourseEntry>>{};

  for (final course in courses) {
    for (final meeting in course.meetings) {
      if (!allowedDays.contains(meeting.weekday) || meeting.weeks.isEmpty) continue;
      if (meeting.weeks.contains(week)) {
        activeByDay.putIfAbsent(meeting.weekday, () => []).add(
          WeekCourseEntry(course: course, meeting: meeting, inCurrentWeek: true),
        );
      } else if (showNonCurrentWeek) {
        inactiveByDay.putIfAbsent(meeting.weekday, () => []).add(
          WeekCourseEntry(course: course, meeting: meeting, inCurrentWeek: false),
        );
      }
    }
  }

  List<WeekGridBlock> mergeDay(int weekday, List<WeekCourseEntry> entries, {required bool inCurrentWeek}) {
    if (entries.isEmpty) return const [];
    entries.sort((a, b) {
      final startCmp = a.meeting.periodStart.compareTo(b.meeting.periodStart);
      if (startCmp != 0) return startCmp;
      final spanCmp = (b.meeting.periodEnd - b.meeting.periodStart).compareTo(a.meeting.periodEnd - a.meeting.periodStart);
      if (spanCmp != 0) return spanCmp;
      return a.course.courseName.compareTo(b.course.courseName);
    });
    final blocks = <WeekGridBlock>[];
    var group = <WeekCourseEntry>[entries.first];
    var minStart = entries.first.meeting.periodStart;
    var maxEnd = entries.first.meeting.periodEnd;
    for (var i = 1; i < entries.length; i++) {
      final entry = entries[i];
      if (entry.meeting.periodStart <= maxEnd) {
        group.add(entry);
        if (entry.meeting.periodEnd > maxEnd) maxEnd = entry.meeting.periodEnd;
      } else {
        blocks.add(WeekGridBlock(
          weekday: weekday,
          start: minStart,
          end: maxEnd,
          inCurrentWeek: inCurrentWeek,
          entries: List.unmodifiable(group),
        ));
        group = [entry];
        minStart = entry.meeting.periodStart;
        maxEnd = entry.meeting.periodEnd;
      }
    }
    blocks.add(WeekGridBlock(
      weekday: weekday,
      start: minStart,
      end: maxEnd,
      inCurrentWeek: inCurrentWeek,
      entries: List.unmodifiable(group),
    ));
    return blocks;
  }

  final result = <WeekGridBlock>[];
  for (final day in weekdays) {
    final activeBlocks = mergeDay(day, activeByDay[day] ?? const [], inCurrentWeek: true);
    result.addAll(activeBlocks);
    if (!showNonCurrentWeek) continue;
    final busyPeriods = <int>{};
    for (final block in activeBlocks) {
      for (var p = block.start; p <= block.end; p++) {
        busyPeriods.add(p);
      }
    }
    final freeInactive = <WeekCourseEntry>[
      for (final entry in inactiveByDay[day] ?? const <WeekCourseEntry>[])
        if (!_overlapsBusy(entry.meeting.periodStart, entry.meeting.periodEnd, busyPeriods)) entry,
    ];
    result.addAll(mergeDay(day, freeInactive, inCurrentWeek: false));
  }
  return result;
}

bool _overlapsBusy(int start, int end, Set<int> busy) {
  for (var p = start; p <= end; p++) {
    if (busy.contains(p)) return true;
  }
  return false;
}

// 按本周实际有课的最大节次自适应行数，避免被作息表 10/12 节或已结课的非本周晚课撑出下方空排。
int resolveAdaptivePeriodCount({
  required List<WeekGridBlock> blocks,
  required List<BellPeriod> bells,
  int? fixedPeriodCount,
  int minPeriods = 4,
}) {
  if (fixedPeriodCount != null && fixedPeriodCount > 0) return fixedPeriodCount;
  var activeMax = 0;
  var anyMax = 0;
  for (final block in blocks) {
    if (block.end > anyMax) anyMax = block.end;
    if (block.inCurrentWeek && block.end > activeMax) activeMax = block.end;
  }
  if (activeMax > 0) return math.max(activeMax, minPeriods);
  if (anyMax > 0) return math.max(anyMax, minPeriods);
  var bellMax = 0;
  for (final bell in bells) {
    if (bell.period > bellMax) bellMax = bell.period;
  }
  if (bellMax > 0) return bellMax.clamp(minPeriods, 8);
  return 8;
}

// 计算单节自适应行高：
// - 节数较多（10–12 节）时在可读下限之上自动贴合可视区，尽量一屏完整展示无须上滑；
// - 节数较少（4–8 节）时封顶在视觉黄金比例上限（~62dp，两节卡高 ~121dp），避免课程块被过度拉高出现大块空底。
double resolveAdaptiveRowHeight({
  required int periods,
  required double minRowHeight,
  required double maxRowHeight,
  double? availableHeight,
}) {
  if (availableHeight == null || !availableHeight.isFinite || periods <= 0) {
    return minRowHeight;
  }
  final fitted = availableHeight / periods;
  return fitted.clamp(minRowHeight, math.max(minRowHeight, maxRowHeight)).floorToDouble();
}

// 窄网格内的课名均衡换行：纯汉字按字数均分（避免「数据结/构」孤字）；仅在每行至少 2 字时主动分行，避免 7 字在 2 字宽下强拆出孤字。
final _hanOnly = RegExp(r'^[\u3400-\u9fff]+$');
String balanceWeekCourseName(BuildContext context, String name, TextStyle style, double width, {TextScaler? textScaler}) {
  if (!_hanOnly.hasMatch(name) || width <= 0) return name;
  final chars = name.characters.toList();
  if (chars.length <= 2) return name;
  final fullWidth = campusTextWidth(context, name, style: style, textScaler: textScaler);
  if (fullWidth <= width) return name;
  final perLine = (width / (fullWidth / chars.length)).floor();
  if (perLine < 2 || perLine >= chars.length) return name;
  final lines = (chars.length / perLine).ceil();
  final base = chars.length ~/ lines, extra = chars.length % lines;
  if (base < 2) return name;
  final rows = <String>[];
  var start = 0;
  for (var line = 0; line < lines; line++) {
    final count = base + (line < extra ? 1 : 0);
    rows.add(chars.sublist(start, start + count).join());
    start += count;
  }
  return rows.join('\n');
}

class ScheduleWeekGrid extends StatefulWidget {
  const ScheduleWeekGrid({
    super.key,
    required this.courses,
    required this.bells,
    required this.week,
    this.termStartDate,
    this.weekdays = const [1, 2, 3, 4, 5, 6, 7],
    this.periodCount,
    this.today,
    this.selectedDate,
    this.showNonCurrentWeek = true,
    this.embedded = false,
    this.physics,
    this.bottomInset = 0,
    this.obscuredBottom = 0,
    this.onOpenCourse,
    this.onSelectDate,
    this.now,
  });

  final List<CourseRecord> courses;
  final List<BellPeriod> bells;
  final int week;
  final String? termStartDate;
  final List<int> weekdays;
  final int? periodCount;
  final String? today;
  final String? selectedDate;
  final bool showNonCurrentWeek;
  // 为真时作为非滚动整块嵌入外层滚动列表（如好友课表页）；为假时顶部星期行吸顶、主体独立纵向滚动并带渐隐边缘（如今天页）。
  final bool embedded;
  final ScrollPhysics? physics;
  final double bottomInset;
  final double obscuredBottom;
  final void Function(CourseRecord course, CourseMeeting meeting)? onOpenCourse;
  final ValueChanged<String>? onSelectDate;
  final DateTime Function()? now;

  @override
  State<ScheduleWeekGrid> createState() => _ScheduleWeekGridState();
}

class _ScheduleWeekGridState extends State<ScheduleWeekGrid> {
  final _scroll = ScrollController();
  final _topFade = ValueNotifier<double>(0);
  final _fallbackTime = ValueNotifier<DateTime>(DateTime.now());
  ValueNotifier<DateTime>? _clock;
  bool _active = true;
  late List<WeekGridBlock> _blocks = _computeBlocks();

  List<WeekGridBlock> _computeBlocks() => layoutWeekBlocks(
    courses: widget.courses,
    week: widget.week,
    weekdays: widget.weekdays,
    showNonCurrentWeek: widget.showNonCurrentWeek,
  );

  void _syncTopFade() {
    final next = !widget.embedded && _scroll.hasClients
        ? quantizeScrollFade(_scroll.offset.clamp(0.0, 20.0))
        : 0.0;
    if (_topFade.value != next) _topFade.value = next;
  }

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_syncTopFade);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final clock = LiveClock.maybeOf(context);
    final active = TickerMode.valuesOf(context).enabled;
    if (clock != _clock || active != _active) {
      _clock?.removeListener(_tick);
      _clock = clock;
      _active = active;
      if (_active) _clock?.addListener(_tick);
    }
    if (_active) _tick();
  }

  void _tick() {
    if (!_active) return;
    _fallbackTime.value = widget.now?.call() ?? _clock?.value ?? DateTime.now();
  }

  @override
  void didUpdateWidget(ScheduleWeekGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.courses, widget.courses) ||
        oldWidget.week != widget.week ||
        oldWidget.weekdays.length != widget.weekdays.length ||
        oldWidget.showNonCurrentWeek != widget.showNonCurrentWeek) {
      _blocks = _computeBlocks();
    }
    if (oldWidget.embedded != widget.embedded || oldWidget.obscuredBottom != widget.obscuredBottom) {
      _syncTopFade();
    }
    if (oldWidget.now != widget.now || oldWidget.today != widget.today) {
      _tick();
    }
  }

  @override
  void deactivate() {
    _clock?.removeListener(_tick);
    _clock = null;
    super.deactivate();
  }

  @override
  void dispose() {
    _clock?.removeListener(_tick);
    _scroll.removeListener(_syncTopFade);
    _topFade.dispose();
    _fallbackTime.dispose();
    _scroll.dispose();
    super.dispose();
  }

  int _resolvePeriodCount() => resolveAdaptivePeriodCount(
    blocks: _blocks,
    bells: widget.bells,
    fixedPeriodCount: widget.periodCount,
  );

  // 计算第 week 周各星期的 ISO 日期（有开学日时）；缺开学日返回空列表。
  Map<int, String> _weekDateMap() {
    final start = widget.termStartDate;
    if (start == null || start.isEmpty) return const {};
    final monday = parseIsoDate(mondayOf(start)).add(Duration(days: (widget.week - 1) * 7));
    return {
      for (final day in widget.weekdays)
        day: formatIsoDate(monday.add(Duration(days: day - 1))),
    };
  }

  // 找出上午/下午/晚上作息分段交界的节次（在那一节下方画略深的横线，让一日作息一目了然）。
  Set<int> _sectionBreaks(Map<int, BellPeriod> bellsByPeriod, int periods) {
    final breaks = <int>{};
    String? previousPart;
    for (var p = 1; p <= periods; p++) {
      final part = bellsByPeriod[p]?.dayPartCode;
      if (part != null && part.isNotEmpty) {
        if (previousPart != null && part != previousPart) {
          breaks.add(p - 1);
        }
        previousPart = part;
      }
    }
    return breaks;
  }

  // 计算当前时刻在周网格中的纵坐标（单位：节次浮点偏移 0..periods），不在当天作息范围内返回 null。
  double? _nowRowPosition(DateTime instant, Map<int, BellPeriod> bellsByPeriod, int periods) {
    if (bellsByPeriod.isEmpty) return null;
    final now = campusInstant(instant);
    final minutes = now.hour * 60 + now.minute + now.second / 60.0;
    final parsed = <(int, double, double)>[];
    for (var p = 1; p <= periods; p++) {
      final bell = bellsByPeriod[p];
      if (bell == null) continue;
      final s = clockMinutes(bell.start);
      final e = clockMinutes(bell.end);
      if (s != null && e != null && e > s) {
        parsed.add((p, s.toDouble(), e.toDouble()));
      }
    }
    if (parsed.isEmpty) return null;
    if (minutes < parsed.first.$2 - 15 || minutes > parsed.last.$3 + 15) return null;
    if (minutes <= parsed.first.$2) return (parsed.first.$1 - 1).toDouble();
    for (var i = 0; i < parsed.length; i++) {
      final (period, start, end) = parsed[i];
      if (minutes <= end) {
        final fraction = ((minutes - start) / (end - start)).clamp(0.0, 1.0);
        return (period - 1) + fraction;
      }
      if (i + 1 < parsed.length) {
        final next = parsed[i + 1];
        if (minutes < next.$2) {
          final gapFraction = ((minutes - end) / (next.$2 - end)).clamp(0.0, 1.0);
          return period + (next.$1 - 1 - period) * gapFraction;
        }
      }
    }
    return parsed.last.$1.toDouble();
  }

  void _handleBlockTap(WeekGridBlock block, Map<String, WeekCourseTone> toneMap) {
    final open = widget.onOpenCourse;
    if (open == null) return;
    HapticFeedback.selectionClick();
    if (block.entries.length == 1) {
      final entry = block.primary;
      open(entry.course, entry.meeting);
      return;
    }
    _showOverlapSheet(block, open, toneMap);
  }

  Future<void> _showOverlapSheet(
    WeekGridBlock block,
    void Function(CourseRecord course, CourseMeeting meeting) open,
    Map<String, WeekCourseTone> toneMap,
  ) {
    return showCampusSheet<void>(
      context: context,
      builder: (sheetContext) {
        final palette = CampusPalette.of(sheetContext);
        final secondary = TextStyle(fontSize: CampusFontSize.secondary, color: palette.onSurfaceVariant);
        return CampusSheetPanel(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 8, 4),
                child: Row(children: [
                  Expanded(
                    child: Text(
                      '周${weekdayLabel(block.weekday)} ${periodLabel(block.start, block.end)}',
                      style: Theme.of(sheetContext).textTheme.titleLarge,
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.pop(sheetContext),
                    icon: const CampusIcon(CampusIcons.close),
                  ),
                ]),
              ),
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                  itemCount: block.entries.length,
                  separatorBuilder: (_, _) => const SizedBox(height: CampusGap.small),
                  itemBuilder: (context, index) {
                    final entry = block.entries[index];
                    final tone = toneMap[entry.course.courseName.trim()] ??
                        weekCourseTone(entry.course.courseName, isDark: palette.isDark);
                    final place = entry.meeting.place;
                    final meta = [
                      periodLabel(entry.meeting.periodStart, entry.meeting.periodEnd),
                      if (place.isNotEmpty) place,
                      if (!entry.inCurrentWeek) '非本周',
                    ].join(' · ');
                    return CampusSurface(
                      padding: const EdgeInsets.all(CampusGap.medium),
                      onTap: () {
                        Navigator.pop(sheetContext);
                        open(entry.course, entry.meeting);
                      },
                      child: Row(children: [
                        Container(
                          width: 4,
                          height: 36,
                          decoration: BoxDecoration(
                            color: entry.inCurrentWeek ? tone.accent : palette.outline,
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                        const SizedBox(width: CampusGap.medium),
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            BalancedText(
                              entry.course.courseName,
                              style: TextStyle(fontSize: CampusFontSize.body, fontWeight: FontWeight.w600, color: palette.onSurface),
                            ),
                            const SizedBox(height: CampusGap.hairline),
                            DotSeparatedText(meta, style: secondary),
                          ]),
                        ),
                        CampusIcon(CampusIcons.next, color: palette.onSurfaceVariant),
                      ]),
                    );
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final rawScale = MediaQuery.textScalerOf(context).scale(CampusFontSize.secondary) / CampusFontSize.secondary;
    // 周课表是 7 列密集排版：随系统适度放大同时封顶在 1.12×，保证 360dp 窄屏每列仍可排下约 3 个汉字不致碎行。
    final gridScale = rawScale.clamp(.85, 1.12);
    final gridScaler = TextScaler.linear(gridScale);
    final periods = _resolvePeriodCount();
    final bellsByPeriod = <int, BellPeriod>{
      for (final bell in widget.bells) bell.period: bell,
    };
    final dateMap = _weekDateMap();
    final days = widget.weekdays;
    final dayIndex = <int, int>{for (final (index, day) in days.indexed) day: index};
    final sectionBreaks = _sectionBreaks(bellsByPeriod, periods);
    final toneMap = buildWeekCourseTones(widget.courses, isDark: palette.isDark);

    const tabular = [FontFeature.tabularFigures()];
    final axisTimeStyle = TextStyle(
      fontSize: _kAxisTimeSize,
      height: 1.08,
      color: palette.onSurfaceVariant,
      fontFeatures: tabular,
    );
    final axisPeriodStyle = TextStyle(
      fontSize: _kAxisPeriodSize,
      fontWeight: FontWeight.w600,
      height: 1.1,
      color: palette.onSurface,
      fontFeatures: tabular,
    );

    final measuredTimeWidth = campusTextWidth(context, '00:00', style: axisTimeStyle, textScaler: gridScaler);
    final axisWidth = (measuredTimeWidth + 6).clamp(32.0, 48.0).ceilToDouble();
    final periodTextHeight = campusTextHeight(context, '12', style: axisPeriodStyle, textScaler: gridScaler);
    final timeTextHeight = campusTextHeight(context, '08:00', style: axisTimeStyle, textScaler: gridScaler);
    final axisTextStack = periodTextHeight + (bellsByPeriod.isNotEmpty ? timeTextHeight * 2 + 2 : 0);
    // 紧凑可读下限（常规字号约 48dp）保证 10–12 节也能一屏看完无须上滑；
    // 均衡上限（常规字号约 62dp，两节连排卡约 121dp）避免 6–8 节时卡片纵向拉得过高。
    final minRowHeight = math.max(widget.embedded ? 46.0 : 48.0, axisTextStack + 6.0).ceilToDouble();
    final maxRowHeight = math.max(62.0, (minRowHeight * 1.28).ceilToDouble());
    final headerWeekdayStyle = TextStyle(fontSize: _kHeaderWeekdaySize, fontWeight: FontWeight.w500, height: 1.15);
    final headerDayStyle = TextStyle(fontSize: _kHeaderDaySize, fontWeight: FontWeight.w600, height: 1.15);
    final estimatedHeaderHeight = campusTextHeight(context, '周三', style: headerWeekdayStyle, textScaler: gridScaler) +
        (dateMap.isNotEmpty
            ? math.max(22.0, campusTextHeight(context, '31', style: headerDayStyle, textScaler: gridScaler) + 4.0) + CampusGap.hairline + 4.0
            : 0.0) +
        14.0;
    // 只绘制落在自适应节数范围内的课程块（已结课且超出本周末节的非本周课不溢到底部）。
    final visibleBlocks = [
      for (final block in _blocks)
        if (block.inCurrentWeek || block.end <= periods) block,
    ];

    // 左上角月份标签：优先取所选日（或周一）的月份。
    String? monthLabel;
    if (dateMap.isNotEmpty) {
      final anchorIso = widget.selectedDate != null && dateMap.values.contains(widget.selectedDate)
          ? widget.selectedDate!
          : dateMap[days.first]!;
      monthLabel = '${parseIsoDate(anchorIso).month}月';
    }

    int? todayColumn;
    int? selectedColumn;
    if (dateMap.isNotEmpty) {
      for (final (index, day) in days.indexed) {
        final iso = dateMap[day];
        if (iso == widget.today) todayColumn = index;
        if (iso == widget.selectedDate && iso != widget.today) selectedColumn = index;
      }
    }

    return MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: gridScaler),
      child: LayoutBuilder(builder: (context, constraints) {
        final totalWidth = constraints.maxWidth;
        final columnWidth = math.max(24.0, (totalWidth - axisWidth) / days.length);
        // 今天页非嵌入模式：尽量让整周 4–12 节一屏尽览无须上滑，同时将单节行高封顶在舒适比例上限，
        // 不扣临时「回今天」胶囊高以保持切周行高稳定。
        final availableBody = !widget.embedded && constraints.maxHeight.isFinite
            ? (constraints.maxHeight - estimatedHeaderHeight - widget.obscuredBottom - CampusGap.medium - 2.0)
                .clamp(0.0, double.infinity)
            : null;
        final rowHeight = widget.embedded
            ? math.max(52.0, minRowHeight)
            : resolveAdaptiveRowHeight(
                periods: periods,
                minRowHeight: minRowHeight,
                maxRowHeight: maxRowHeight,
                availableHeight: availableBody,
              );

        final header = _WeekHeader(
          axisWidth: axisWidth,
          columnWidth: columnWidth,
          monthLabel: monthLabel,
          days: days,
          dateMap: dateMap,
          today: widget.today,
          selectedDate: widget.selectedDate,
          onSelectDate: widget.onSelectDate,
        );

        Widget buildGridCanvas(DateTime instant) {
          final nowRow = todayColumn == null ? null : _nowRowPosition(instant, bellsByPeriod, periods);
          final todayOngoing = todayColumn == null ? null : _ongoingBlocks(instant, bellsByPeriod, days[todayColumn]);
          final gridHeight = rowHeight * periods;
          return SizedBox(
            height: gridHeight,
            width: totalWidth,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned.fill(
                  child: RepaintBoundary(
                    child: CustomPaint(
                      painter: _WeekGridBackdropPainter(
                        axisWidth: axisWidth,
                        columnWidth: columnWidth,
                        rowHeight: rowHeight,
                        columns: days.length,
                        periods: periods,
                        sectionBreaks: sectionBreaks,
                        todayColumn: todayColumn,
                        selectedColumn: selectedColumn,
                        palette: palette,
                      ),
                    ),
                  ),
                ),
                // 左侧节次与作息时间列。
                for (var period = 1; period <= periods; period++)
                  Positioned(
                    left: 0,
                    top: rowHeight * (period - 1),
                    width: axisWidth,
                    height: rowHeight,
                    child: _PeriodAxisCell(
                      period: period,
                      bell: bellsByPeriod[period],
                      periodStyle: axisPeriodStyle,
                      timeStyle: axisTimeStyle,
                    ),
                  ),
                // 课程色块（先画非本周、再画本周，确保当前周课程视觉层级始终优先）。
                for (final block in visibleBlocks.where((item) => !item.inCurrentWeek))
                  _positionedBlock(
                    context,
                    block: block,
                    columnIndex: dayIndex[block.weekday]!,
                    axisWidth: axisWidth,
                    columnWidth: columnWidth,
                    rowHeight: rowHeight,
                    gridScaler: gridScaler,
                    palette: palette,
                    toneMap: toneMap,
                    ongoing: false,
                    finished: false,
                  ),
                for (final block in visibleBlocks.where((item) => item.inCurrentWeek))
                  _positionedBlock(
                    context,
                    block: block,
                    columnIndex: dayIndex[block.weekday]!,
                    axisWidth: axisWidth,
                    columnWidth: columnWidth,
                    rowHeight: rowHeight,
                    gridScaler: gridScaler,
                    palette: palette,
                    toneMap: toneMap,
                    ongoing: todayOngoing?.ongoing.contains(block) ?? false,
                    finished: todayOngoing?.finished.contains(block) ?? false,
                  ),
                if (nowRow != null && todayColumn != null)
                  Positioned.fill(
                    child: IgnorePointer(
                      child: RepaintBoundary(
                        child: CustomPaint(
                          painter: _WeekNowLinePainter(
                            axisWidth: axisWidth,
                            columnWidth: columnWidth,
                            todayColumn: todayColumn,
                            y: (nowRow * rowHeight).clamp(2.0, gridHeight - 2.0),
                            accent: palette.accent,
                            surface: palette.surface,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          );
        }

        final liveGrid = ValueListenableBuilder<DateTime>(
          valueListenable: _fallbackTime,
          builder: (context, instant, _) => buildGridCanvas(instant),
        );

        if (widget.embedded) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              header,
              const SizedBox(height: CampusGap.tight),
              liveGrid,
            ],
          );
        }

        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _syncTopFade();
        });

        final surfaceFill = campusSurfaceFill(context);
        return Column(
          children: [
            // 顶部月/星期/日期栏固定不滚，贴合整体磨砂卡片语言；顶圆角描边与底分隔线分开画，避免 Flutter 非等色 Border 与 borderRadius 冲突。
            DecoratedBox(
              decoration: BoxDecoration(
                color: surfaceFill,
                borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
                border: Border.all(color: palette.surfaceBorder),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: header,
                  ),
                  Divider(
                    height: 1,
                    thickness: .6,
                    color: palette.outlineSubtle.withValues(alpha: palette.isDark ? .38 : .55),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ValueListenableBuilder<double>(
                valueListenable: _topFade,
                builder: (context, topFade, child) => ScrollEdgeFade(
                  top: topFade,
                  bottom: widget.obscuredBottom,
                  child: child!,
                ),
                child: SingleChildScrollView(
                  controller: _scroll,
                  physics: widget.physics,
                  padding: EdgeInsets.only(bottom: widget.bottomInset + widget.obscuredBottom + CampusGap.medium),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: surfaceFill.withValues(alpha: (surfaceFill.a * .82).clamp(0.0, 1.0)),
                      borderRadius: const BorderRadius.vertical(bottom: Radius.circular(20)),
                      border: Border.all(color: palette.surfaceBorder),
                    ),
                    child: ClipRRect(
                      borderRadius: const BorderRadius.vertical(bottom: Radius.circular(20)),
                      child: liveGrid,
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      }),
    );
  }

  ({Set<WeekGridBlock> ongoing, Set<WeekGridBlock> finished}) _ongoingBlocks(
    DateTime instant,
    Map<int, BellPeriod> bellsByPeriod,
    int todayWeekday,
  ) {
    final now = campusInstant(instant);
    final minutes = now.hour * 60 + now.minute;
    final ongoing = <WeekGridBlock>{};
    final finished = <WeekGridBlock>{};
    for (final block in _blocks) {
      if (!block.inCurrentWeek || block.weekday != todayWeekday) continue;
      final startBell = bellsByPeriod[block.start];
      final endBell = bellsByPeriod[block.end];
      if (startBell == null || endBell == null) continue;
      final s = clockMinutes(startBell.start);
      final e = clockMinutes(endBell.end);
      if (s == null || e == null) continue;
      if (minutes >= s && minutes < e) {
        ongoing.add(block);
      } else if (minutes >= e) {
        finished.add(block);
      }
    }
    return (ongoing: ongoing, finished: finished);
  }

  Widget _positionedBlock(
    BuildContext context, {
    required WeekGridBlock block,
    required int columnIndex,
    required double axisWidth,
    required double columnWidth,
    required double rowHeight,
    required TextScaler gridScaler,
    required CampusPalette palette,
    required Map<String, WeekCourseTone> toneMap,
    required bool ongoing,
    required bool finished,
  }) {
    const gap = 1.25;
    final blockWidth = math.max(16.0, columnWidth - gap * 2);
    final blockHeight = math.max(24.0, rowHeight * (block.end - block.start + 1) - gap * 2);
    final entry = block.primary;
    final course = entry.course;
    final place = entry.meeting.place;
    final tone = toneMap[course.courseName.trim()] ?? weekCourseTone(course.courseName, isDark: palette.isDark);
    final isCurrent = block.inCurrentWeek;

    final fillColor = isCurrent
        ? tone.fill
        : palette.surface.withValues(alpha: palette.isDark ? .62 : .72);
    final titleColor = isCurrent ? tone.title : palette.onSurfaceVariant;
    final metaColor = isCurrent ? tone.subtitle : palette.onSurfaceVariant;
    final borderColor = ongoing
        ? palette.accent
        : isCurrent
        ? tone.border
        : palette.outlineSubtle.withValues(alpha: .65);

    final titleStyle = TextStyle(
      fontSize: _kBlockTitleSize,
      fontWeight: FontWeight.w600,
      height: 1.18,
      color: titleColor,
    );
    final metaStyle = TextStyle(
      fontSize: _kBlockMetaSize,
      fontWeight: FontWeight.w500,
      height: 1.15,
      color: metaColor,
    );

    final innerWidth = math.max(10.0, blockWidth - 5);
    final balancedTitle = balanceWeekCourseName(
      context,
      course.courseName,
      DefaultTextStyle.of(context).style.merge(titleStyle),
      innerWidth,
      textScaler: gridScaler,
    );

    final spoken = [
      '周${weekdayLabel(block.weekday)}',
      periodLabel(block.start, block.end),
      course.courseName,
      if (place.isNotEmpty) place,
      if (!isCurrent) '非本周',
      if (block.overlapCount > 1) '共${block.overlapCount}门课',
    ].join('，');

    const radius = BorderRadius.all(Radius.circular(10));
    final nonWeekBadgeH = isCurrent ? 0.0 : 16.0;
    final usableHeight = math.max(14.0, blockHeight - 3 - 6 - nonWeekBadgeH);
    final mergedTitleStyle = DefaultTextStyle.of(context).style.merge(titleStyle);
    final mergedMetaStyle = DefaultTextStyle.of(context).style.merge(metaStyle);
    final titleLineH = campusTextHeight(context, '课', style: mergedTitleStyle, textScaler: gridScaler);
    final metaLineH = campusTextHeight(context, '@楼', style: mergedMetaStyle, textScaler: gridScaler);
    final titlePainter = campusTextPainter(context, balancedTitle, style: mergedTitleStyle, textScaler: gridScaler, maxWidth: innerWidth);
    final neededTitleLines = math.max(1, titlePainter.computeLineMetrics().length);
    titlePainter.dispose();

    final maxTitleOnlyLines = math.max(1, (usableHeight / titleLineH).floor());
    final reserveForPlace = place.isNotEmpty && usableHeight >= titleLineH + metaLineH + 2;
    final maxTitleWithPlace = reserveForPlace
        ? math.max(1, ((usableHeight - metaLineH - 2) / titleLineH).floor())
        : maxTitleOnlyLines;
    // 尽量留出至少 2 行给教室（若课名能放得下）；否则保证课名完整优先并至少给教室 1 行。
    final maxTitlePreferTwoPlace = place.isNotEmpty && usableHeight >= titleLineH * 2 + metaLineH * 2 + 2
        ? math.max(1, ((usableHeight - metaLineH * 2 - 2) / titleLineH).floor())
        : maxTitleWithPlace;
    final titleMaxLines = neededTitleLines <= maxTitlePreferTwoPlace
        ? neededTitleLines
        : math.min(neededTitleLines, maxTitleWithPlace);
    final remainingForPlace = usableHeight - titleMaxLines * titleLineH - 2;
    final placeMaxLines = place.isEmpty || remainingForPlace < metaLineH
        ? 0
        : math.max(1, (remainingForPlace / metaLineH).floor());

    final cardContent = Stack(
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 顶部色条（不占用窄列横向宽度，同时在视觉上快速区分不同课程与非本周状态）。
            Container(
              height: 3,
              color: isCurrent ? tone.accent : palette.outlineSubtle,
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(2.5, 2.5, 2.5, 2.5),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (!isCurrent)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 2),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 1),
                          decoration: BoxDecoration(
                            color: palette.outlineSubtle.withValues(alpha: palette.isDark ? .45 : .55),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerLeft,
                            child: Text(
                              '非本周',
                              maxLines: 1,
                              softWrap: false,
                              style: TextStyle(fontSize: _kBadgeSize, fontWeight: FontWeight.w600, height: 1.05, color: palette.onSurfaceVariant),
                            ),
                          ),
                        ),
                      ),
                    Text(
                      balancedTitle,
                      overflow: TextOverflow.ellipsis,
                      maxLines: titleMaxLines,
                      style: titleStyle,
                    ),
                    if (placeMaxLines > 0) ...[
                      const SizedBox(height: CampusGap.hairline),
                      Text(
                        '@$place',
                        overflow: TextOverflow.ellipsis,
                        maxLines: placeMaxLines,
                        style: metaStyle,
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
        if (block.overlapCount > 1)
          Positioned(
            bottom: 3,
            right: 3,
            child: Container(
              constraints: const BoxConstraints(minWidth: 15, minHeight: 15),
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: isCurrent ? tone.accent : palette.outline,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                '${block.overlapCount}',
                maxLines: 1,
                style: const TextStyle(fontSize: _kBadgeSize, fontWeight: FontWeight.w700, height: 1.05, color: Colors.white),
              ),
            ),
          ),
      ],
    );

    final body = Opacity(
      opacity: finished ? .72 : 1.0,
      child: Material(
        color: fillColor,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(color: borderColor, width: ongoing ? 1.5 : .75),
        ),
        clipBehavior: Clip.antiAlias,
        child: widget.onOpenCourse == null
            ? cardContent
            : InkWell(
                onTap: () => _handleBlockTap(block, toneMap),
                borderRadius: radius,
                child: cardContent,
              ),
      ),
    );

    return Positioned(
      left: axisWidth + columnIndex * columnWidth + gap,
      top: rowHeight * (block.start - 1) + gap,
      width: blockWidth,
      height: blockHeight,
      child: Semantics(
        key: ValueKey('week-block-${block.weekday}-${block.start}-${courseKey(course)}-${isCurrent ? 'cur' : 'other'}'),
        label: spoken,
        button: widget.onOpenCourse != null,
        excludeSemantics: true,
        child: body,
      ),
    );
  }
}

class _WeekHeader extends StatelessWidget {
  const _WeekHeader({
    required this.axisWidth,
    required this.columnWidth,
    required this.monthLabel,
    required this.days,
    required this.dateMap,
    required this.today,
    required this.selectedDate,
    required this.onSelectDate,
  });

  final double axisWidth;
  final double columnWidth;
  final String? monthLabel;
  final List<int> days;
  final Map<int, String> dateMap;
  final String? today;
  final String? selectedDate;
  final ValueChanged<String>? onSelectDate;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    const tabular = [FontFeature.tabularFigures()];
    final weekdayStyle = TextStyle(fontSize: _kHeaderWeekdaySize, fontWeight: FontWeight.w500, height: 1.15, color: palette.onSurfaceVariant);
    final dayStyle = TextStyle(fontSize: _kHeaderDaySize, fontWeight: FontWeight.w600, height: 1.15, color: palette.onSurface, fontFeatures: tabular);

    return Row(
      children: [
        SizedBox(
          width: axisWidth,
          child: monthLabel == null
              ? null
              : Text(
                  monthLabel!,
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: _kHeaderWeekdaySize,
                    fontWeight: FontWeight.w600,
                    color: palette.onSurfaceVariant,
                    fontFeatures: tabular,
                  ),
                ),
        ),
        for (final day in days)
          SizedBox(
            width: columnWidth,
            child: _dayCell(context, day, palette, weekdayStyle, dayStyle),
          ),
      ],
    );
  }

  Widget _dayCell(
    BuildContext context,
    int day,
    CampusPalette palette,
    TextStyle weekdayStyle,
    TextStyle dayStyle,
  ) {
    final iso = dateMap[day];
    final isToday = iso != null && iso == today;
    final isSelected = iso != null && iso == selectedDate && !isToday;
    final parsed = iso == null ? null : parseIsoDate(iso);
    final dayLabel = parsed == null ? null : (parsed.day == 1 ? '${parsed.month}/1' : '${parsed.day}');

    final content = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          dateMap.isEmpty ? '周${weekdayLabel(day)}' : weekdayLabel(day),
          maxLines: 1,
          style: isToday
              ? weekdayStyle.copyWith(color: palette.navAccent, fontWeight: FontWeight.w700)
              : isSelected
              ? weekdayStyle.copyWith(color: palette.primary, fontWeight: FontWeight.w600)
              : weekdayStyle,
        ),
        if (dayLabel != null) ...[
          const SizedBox(height: CampusGap.hairline),
          Container(
            constraints: const BoxConstraints(minWidth: 24, minHeight: 22),
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
            alignment: Alignment.center,
            decoration: isToday
                ? BoxDecoration(color: palette.accent, borderRadius: BorderRadius.circular(8))
                : isSelected
                ? BoxDecoration(
                    color: palette.selectedFill,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: palette.accentText.withValues(alpha: .45)),
                  )
                : null,
            child: Text(
              dayLabel,
              maxLines: 1,
              style: isToday
                  ? dayStyle.copyWith(color: Colors.white, fontWeight: FontWeight.w700)
                  : isSelected
                  ? dayStyle.copyWith(color: palette.primary)
                  : dayStyle.copyWith(color: palette.onSurfaceVariant),
            ),
          ),
        ],
      ],
    );

    if (iso == null || onSelectDate == null) return Center(child: content);
    return Semantics(
      button: true,
      selected: isToday || isSelected,
      label: '$iso 周${weekdayLabel(day)}${isToday ? ' 今天' : ''}',
      excludeSemantics: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () {
          HapticFeedback.selectionClick();
          onSelectDate!(iso);
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Center(child: content),
        ),
      ),
    );
  }
}

class _PeriodAxisCell extends StatelessWidget {
  const _PeriodAxisCell({
    required this.period,
    required this.bell,
    required this.periodStyle,
    required this.timeStyle,
  });

  final int period;
  final BellPeriod? bell;
  final TextStyle periodStyle;
  final TextStyle timeStyle;

  @override
  Widget build(BuildContext context) {
    final bell = this.bell;
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text('$period', maxLines: 1, style: periodStyle),
        if (bell != null) ...[
          const SizedBox(height: 1),
          Text(bell.start, maxLines: 1, softWrap: false, style: timeStyle),
          Text(bell.end, maxLines: 1, softWrap: false, style: timeStyle),
        ],
      ],
    );
  }
}

// 单遍绘制网格背景列高亮与纵横分割线（路径合并，Impeller 下零循环小图元提交开销）。
class _WeekGridBackdropPainter extends CustomPainter {
  const _WeekGridBackdropPainter({
    required this.axisWidth,
    required this.columnWidth,
    required this.rowHeight,
    required this.columns,
    required this.periods,
    required this.sectionBreaks,
    required this.todayColumn,
    required this.selectedColumn,
    required this.palette,
  });

  final double axisWidth;
  final double columnWidth;
  final double rowHeight;
  final int columns;
  final int periods;
  final Set<int> sectionBreaks;
  final int? todayColumn;
  final int? selectedColumn;
  final CampusPalette palette;

  @override
  void paint(Canvas canvas, Size size) {
    if (todayColumn != null) {
      final left = axisWidth + todayColumn! * columnWidth;
      canvas.drawRect(
        Rect.fromLTWH(left, 0, columnWidth, size.height),
        Paint()..color = palette.accent.withValues(alpha: palette.isDark ? .085 : .045),
      );
    }
    if (selectedColumn != null) {
      final left = axisWidth + selectedColumn! * columnWidth;
      canvas.drawRect(
        Rect.fromLTWH(left, 0, columnWidth, size.height),
        Paint()..color = palette.primary.withValues(alpha: palette.isDark ? .055 : .03),
      );
    }

    final subtlePath = Path();
    final breakPath = Path();
    for (var p = 1; p < periods; p++) {
      final y = p * rowHeight;
      if (sectionBreaks.contains(p)) {
        breakPath
          ..moveTo(0, y)
          ..lineTo(size.width, y);
      } else {
        subtlePath
          ..moveTo(axisWidth, y)
          ..lineTo(size.width, y);
      }
    }
    final verticalPath = Path()
      ..moveTo(axisWidth, 0)
      ..lineTo(axisWidth, size.height);
    for (var c = 1; c < columns; c++) {
      final x = axisWidth + c * columnWidth;
      verticalPath
        ..moveTo(x, 0)
        ..lineTo(x, size.height);
    }

    canvas.drawPath(
      subtlePath,
      Paint()
        ..color = palette.outlineSubtle.withValues(alpha: palette.isDark ? .26 : .42)
        ..strokeWidth = .6
        ..style = PaintingStyle.stroke,
    );
    canvas.drawPath(
      verticalPath,
      Paint()
        ..color = palette.outlineSubtle.withValues(alpha: palette.isDark ? .18 : .28)
        ..strokeWidth = .6
        ..style = PaintingStyle.stroke,
    );
    if (sectionBreaks.isNotEmpty) {
      canvas.drawPath(
        breakPath,
        Paint()
          ..color = palette.outline.withValues(alpha: palette.isDark ? .42 : .38)
          ..strokeWidth = 1.0
          ..style = PaintingStyle.stroke,
      );
    }
  }

  @override
  bool shouldRepaint(_WeekGridBackdropPainter oldDelegate) =>
      oldDelegate.axisWidth != axisWidth ||
      oldDelegate.columnWidth != columnWidth ||
      oldDelegate.rowHeight != rowHeight ||
      oldDelegate.columns != columns ||
      oldDelegate.periods != periods ||
      oldDelegate.todayColumn != todayColumn ||
      oldDelegate.selectedColumn != selectedColumn ||
      oldDelegate.palette != palette;
}

class _WeekNowLinePainter extends CustomPainter {
  const _WeekNowLinePainter({
    required this.axisWidth,
    required this.columnWidth,
    required this.todayColumn,
    required this.y,
    required this.accent,
    required this.surface,
  });

  final double axisWidth;
  final double columnWidth;
  final int todayColumn;
  final double y;
  final Color accent;
  final Color surface;

  @override
  void paint(Canvas canvas, Size size) {
    final left = axisWidth + todayColumn * columnWidth;
    final right = left + columnWidth;
    // 全行极轻指引线 + 当日列半透柔线与左端实心定位点（不压住上课中卡片的汉字笔画）。
    canvas.drawLine(
      Offset(axisWidth, y),
      Offset(size.width, y),
      Paint()
        ..color = accent.withValues(alpha: .16)
        ..strokeWidth = 1,
    );
    canvas.drawLine(
      Offset(left + 3, y),
      Offset(right, y),
      Paint()
        ..color = accent.withValues(alpha: .62)
        ..strokeWidth = 1.5,
    );
    canvas.drawCircle(Offset(left, y), 3.6, Paint()..color = accent);
    canvas.drawCircle(Offset(left, y), 1.5, Paint()..color = surface);
  }

  @override
  bool shouldRepaint(_WeekNowLinePainter oldDelegate) =>
      oldDelegate.y != y ||
      oldDelegate.todayColumn != todayColumn ||
      oldDelegate.axisWidth != axisWidth ||
      oldDelegate.columnWidth != columnWidth ||
      oldDelegate.accent != accent ||
      oldDelegate.surface != surface;
}
