import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/campus_gateway.dart';
import 'package:superxd/domain/schedule_store.dart';
import 'package:superxd/domain/share_card.dart';
import 'package:superxd/page/friend_schedule_page.dart';
import 'package:superxd/page/live_clock.dart';
import 'package:superxd/page/schedule_week_grid.dart';
import 'package:superxd/page/today_compass.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_theme.dart';

double _contrast(Color a, Color b) {
  final first = a.computeLuminance();
  final second = b.computeLuminance();
  return (math.max(first, second) + .05) / (math.min(first, second) + .05);
}

const _bells = [
  BellPeriod(period: 1, dayPart: '上午', dayPartCode: 'morning', start: '08:00', end: '08:45'),
  BellPeriod(period: 2, dayPart: '上午', dayPartCode: 'morning', start: '08:55', end: '09:40'),
  BellPeriod(period: 3, dayPart: '上午', dayPartCode: 'morning', start: '10:00', end: '10:45'),
  BellPeriod(period: 4, dayPart: '上午', dayPartCode: 'morning', start: '10:55', end: '11:40'),
  BellPeriod(period: 5, dayPart: '下午', dayPartCode: 'afternoon', start: '14:00', end: '14:45'),
  BellPeriod(period: 6, dayPart: '下午', dayPartCode: 'afternoon', start: '14:55', end: '15:40'),
  BellPeriod(period: 7, dayPart: '下午', dayPartCode: 'afternoon', start: '16:00', end: '16:45'),
  BellPeriod(period: 8, dayPart: '下午', dayPartCode: 'afternoon', start: '16:55', end: '17:40'),
  BellPeriod(period: 9, dayPart: '晚上', dayPartCode: 'evening', start: '19:00', end: '19:45'),
  BellPeriod(period: 10, dayPart: '晚上', dayPartCode: 'evening', start: '19:55', end: '20:40'),
];

List<CourseRecord> _sampleCourses() => [
  CourseRecord(
    courseCode: 'CS101',
    courseName: '数据结构',
    sectionId: 'S1',
    credit: 4,
    teacherName: '陈老师',
    meetings: [
      CourseMeeting(weekday: 1, periodStart: 1, periodEnd: 2, place: '明德楼302', weeks: [1, 2, 3, 4]),
      CourseMeeting(weekday: 3, periodStart: 3, periodEnd: 4, place: '实验楼405', weeks: [1, 2, 3, 4]),
    ],
  ),
  // 与周一第 1–2 节重叠的课程（测试重叠角标与选择弹层）。
  CourseRecord(
    courseCode: 'EL201',
    courseName: '学术写作指导',
    sectionId: 'S2',
    credit: 2,
    teacherName: '林老师',
    meetings: [
      CourseMeeting(weekday: 1, periodStart: 1, periodEnd: 2, place: '博学楼210', weeks: [2]),
    ],
  ),
  // 第 2 周有效课程，使本周自适应节数落到第 6 节（而非作息表的 10 节）。
  CourseRecord(
    courseCode: 'CS204',
    courseName: '计算机网络',
    sectionId: 'S5',
    credit: 3,
    teacherName: '赵老师',
    meetings: [
      CourseMeeting(weekday: 4, periodStart: 5, periodEnd: 6, place: '知行楼408', weeks: [2]),
    ],
  ),
  // 非本周课程（落在 1–6 节范围内，第 2 周应淡显在空闲格）。
  CourseRecord(
    courseCode: 'MA202',
    courseName: '概率论与数理统计',
    sectionId: 'S3',
    credit: 3,
    teacherName: '周老师',
    meetings: [
      CourseMeeting(weekday: 2, periodStart: 5, periodEnd: 6, place: '致远楼506', weeks: [3]),
    ],
  ),
  // 非本周晚课（第 9–10 节）：第 2 周本周无晚课，不应把第 2 周撑出空排 7–10 节。
  CourseRecord(
    courseCode: 'GE301',
    courseName: '科技史导论',
    sectionId: 'S6',
    credit: 1,
    teacherName: '孙老师',
    meetings: [
      CourseMeeting(weekday: 5, periodStart: 9, periodEnd: 10, place: '阶梯教室101', weeks: [3]),
    ],
  ),
  // 非本周课程但与本周课冲突：不应覆盖本周课。
  CourseRecord(
    courseCode: 'PH101',
    courseName: '大学物理实验',
    sectionId: 'S4',
    credit: 1,
    teacherName: '吴老师',
    meetings: [
      CourseMeeting(weekday: 3, periodStart: 3, periodEnd: 4, place: '物理楼102', weeks: [3]),
    ],
  ),
];

void main() {
  test('周课表 OKLCH 课程色组在深浅模式下所有色相正文与副标题对比度均 ≥ 4.5:1', () {
    final seeds = [for (var i = 0; i < 40; i++) '合成课程名称_$i'];
    for (final isDark in [false, true]) {
      for (final seed in seeds) {
        final tone = weekCourseTone(seed, isDark: isDark);
        expect(_contrast(tone.title, tone.fill), greaterThanOrEqualTo(4.5), reason: 'dark=$isDark $seed title');
        expect(_contrast(tone.subtitle, tone.fill), greaterThanOrEqualTo(4.5), reason: 'dark=$isDark $seed subtitle');
        expect(tone.fill, weekCourseTone(seed, isDark: isDark).fill, reason: '同课名颜色稳定一致');
      }
    }
  });

  test('layoutWeekBlocks 正确合并重叠课程并仅在空位保留非本周课程', () {
    final blocks = layoutWeekBlocks(
      courses: _sampleCourses(),
      week: 2,
      weekdays: const [1, 2, 3, 4, 5, 6, 7],
    );
    final monday = blocks.singleWhere((b) => b.weekday == 1);
    expect(monday.inCurrentWeek, isTrue);
    expect(monday.overlapCount, 2);
    expect(monday.entries.map((e) => e.course.courseName), containsAll(['数据结构', '学术写作指导']));

    final tuesday = blocks.singleWhere((b) => b.weekday == 2);
    expect(tuesday.inCurrentWeek, isFalse);
    expect(tuesday.primary.course.courseName, '概率论与数理统计');

    // 周三第 3–4 节已有本周课「数据结构」，非本周课「大学物理实验」不压上去。
    final wednesday = blocks.where((b) => b.weekday == 3).toList();
    expect(wednesday, hasLength(1));
    expect(wednesday.single.inCurrentWeek, isTrue);
    expect(wednesday.single.primary.course.courseName, '数据结构');
  });

  test('resolveAdaptivePeriodCount 按本周实际节数自适应，不被作息表 10 节或非本周晚课撑空排', () {
    // 第 2 周本周最高到第 6 节（尽管作息表有 10 节、且第 3 周有 9–10 节非本周课）：只展示 6 节。
    final week2Blocks = layoutWeekBlocks(
      courses: _sampleCourses(),
      week: 2,
      weekdays: const [1, 2, 3, 4, 5, 6, 7],
    );
    expect(resolveAdaptivePeriodCount(blocks: week2Blocks, bells: _bells), 6);

    // 第 3 周实际有第 9–10 节晚课：自动扩展到 10 节。
    final week3Blocks = layoutWeekBlocks(
      courses: _sampleCourses(),
      week: 3,
      weekdays: const [1, 2, 3, 4, 5, 6, 7],
    );
    expect(resolveAdaptivePeriodCount(blocks: week3Blocks, bells: _bells), 10);

    // 仅第 1–2 节有课时保留 4 节上午骨架；完全空课周按作息夹紧至 8 节。
    final morningOnly = [
      WeekGridBlock(
        weekday: 1,
        start: 1,
        end: 2,
        inCurrentWeek: true,
        entries: [
          WeekCourseEntry(
            course: _sampleCourses().first,
            meeting: _sampleCourses().first.meetings.first,
            inCurrentWeek: true,
          ),
        ],
      ),
    ];
    expect(resolveAdaptivePeriodCount(blocks: morningOnly, bells: _bells), 4);
    expect(resolveAdaptivePeriodCount(blocks: const [], bells: _bells), 8);
    expect(resolveAdaptivePeriodCount(blocks: morningOnly, bells: _bells, fixedPeriodCount: 12), 12);
  });

  test('resolveAdaptiveRowHeight 兼顾 4–12 节一屏尽览与卡片比例上限，buildWeekCourseTones 同组课程不撞色', () {
    // 标准手机可视网格高度约 588dp：4–8 节封顶 62dp 避免课程块纵向过长，10–12 节自动贴合可视区一屏看完无须上滑。
    for (final periods in [4, 6, 8, 9, 10, 11, 12]) {
      final rowH = resolveAdaptiveRowHeight(
        periods: periods,
        minRowHeight: 48,
        maxRowHeight: 62,
        availableHeight: 588,
      );
      expect(rowH, inInclusiveRange(48, 62), reason: '$periods 节行高落在舒适区间');
      expect(rowH * periods, lessThanOrEqualTo(588), reason: '$periods 节在标准屏可一屏尽览');
    }
    // 6 节与 8 节不再被拉到 80–92dp 导致两节卡过高。
    expect(resolveAdaptiveRowHeight(periods: 6, minRowHeight: 48, maxRowHeight: 62, availableHeight: 640), 62);
    expect(resolveAdaptiveRowHeight(periods: 8, minRowHeight: 48, maxRowHeight: 62, availableHeight: 640), 62);
    // 超矮屏不低于最小可读行高（自然回退滚动）。
    expect(resolveAdaptiveRowHeight(periods: 12, minRowHeight: 48, maxRowHeight: 62, availableHeight: 420), 48);

    // 同组 8 门不同课程在深浅模式下均分配互异底色且对比度全部 ≥ 4.5:1。
    final distinctCourses = [
      for (var i = 0; i < 8; i++)
        CourseRecord(
          courseCode: 'K$i',
          courseName: '合成课程$i',
          sectionId: 'S$i',
          credit: 2,
          teacherName: '教师$i',
          meetings: const [],
        ),
    ];
    for (final isDark in [false, true]) {
      final tones = buildWeekCourseTones(distinctCourses, isDark: isDark);
      expect(tones.values.map((t) => t.fill).toSet(), hasLength(8), reason: 'dark=$isDark 8 门课互不撞色');
      for (final tone in tones.values) {
        expect(_contrast(tone.title, tone.fill), greaterThanOrEqualTo(4.5));
        expect(_contrast(tone.subtitle, tone.fill), greaterThanOrEqualTo(4.5));
      }
    }
  });

  test('罗盘人机布局、赤道滞回与顶栏水平防断触选周', () {
    // 1. 屏幕中段布局与上方无遮挡 HUD 间距检查（竖屏标准、紧凑与横屏）。
    for (final (size, padding, anchor) in [
      (const Size(390, 844), const EdgeInsets.only(top: 48, bottom: 34), const Rect.fromLTWH(64, 48, 262, 56)),
      (const Size(360, 640), EdgeInsets.zero, const Rect.fromLTWH(56, 4, 248, 56)),
      (const Size(740, 420), EdgeInsets.zero, const Rect.fromLTWH(120, 4, 500, 56)),
    ]) {
      final layout = computeCompassLayout(overlaySize: size, safePadding: padding, anchorRect: anchor);
      expect(layout.hudRect.bottom, lessThanOrEqualTo(layout.dialRect.top - 10), reason: 'HUD 固定在罗盘上方不重叠 $size');
      expect(layout.dialRect.top, greaterThanOrEqualTo(anchor.bottom + 80), reason: '罗盘远离顶部状态栏与顶栏 $size');
      expect(layout.dialRect.bottom, lessThanOrEqualTo(size.height - padding.bottom), reason: '罗盘不超出底部安全区 $size');
    }

    // 2. 赤道滞回：在上半圆滑至左端第 1 周或右端末周略向下偏（dy=+18），仍稳定锁定选周，不误跳视图切换。
    final edgeLeftDip = resolveCompassVector(
      delta: const Offset(-100, 18),
      deadzone: 18,
      weekCount: 18,
      currentWeek: 10,
      currentMode: TodayViewMode.daily,
      previousZone: CompassZone.upperWeek,
      previousMode: TodayViewMode.daily,
    );
    final edgeRightDip = resolveCompassVector(
      delta: const Offset(100, 18),
      deadzone: 18,
      weekCount: 18,
      currentWeek: 10,
      currentMode: TodayViewMode.daily,
      previousZone: CompassZone.upperWeek,
      previousMode: TodayViewMode.daily,
    );
    expect((edgeLeftDip.zone, edgeLeftDip.week), (CompassZone.upperWeek, 1));
    expect((edgeRightDip.zone, edgeRightDip.week), (CompassZone.upperWeek, 18));

    // 明显滑入下半圆扇区后，正常切换至视图模式。
    final deepLower = resolveCompassVector(
      delta: const Offset(48, 64),
      deadzone: 18,
      weekCount: 18,
      currentWeek: 10,
      currentMode: TodayViewMode.daily,
      previousZone: CompassZone.upperWeek,
      previousMode: TodayViewMode.daily,
    );
    expect((deepLower.zone, deepLower.mode), (CompassZone.lowerMode, TodayViewMode.week));

    // 3. 顶栏连续长按水平左右滑即可选周（dy=0 或轻微下偏 +10，无需向上顶入状态栏）。
    final layout = computeCompassLayout(
      overlaySize: const Size(390, 844),
      safePadding: const EdgeInsets.only(top: 48, bottom: 34),
      anchorRect: const Rect.fromLTWH(64, 48, 262, 56),
    );
    const origin = Offset(195, 76);
    final horizRight = resolveHoldCompassVector(
      origin: origin,
      globalPosition: origin + const Offset(54, 6),
      layout: layout,
      capturedByDial: false,
      weekCount: 20,
      currentWeek: 12,
      currentMode: TodayViewMode.daily,
      previousZone: CompassZone.neutral,
      previousMode: TodayViewMode.daily,
    );
    expect(horizRight.zone, CompassZone.upperWeek);
    expect(horizRight.week, greaterThan(12));

    // 4. 手指直接滑入居中罗盘上半圆时，1:1 按视觉圆心映射周次。
    final onDialUpper = resolveHoldCompassVector(
      origin: origin,
      globalPosition: layout.dialCenter + const Offset(-88, -24),
      layout: layout,
      capturedByDial: true,
      weekCount: 20,
      currentWeek: 12,
      currentMode: TodayViewMode.daily,
      previousZone: CompassZone.neutral,
      previousMode: TodayViewMode.daily,
    );
    expect((onDialUpper.zone, onDialUpper.week), (CompassZone.upperWeek, 1));
  });

  test('罗盘向量解析：死区、上半圆单调选周、下半圆切换与单周兜底', () {
    // 死区内保持 neutral。
    final idle = resolveCompassVector(
      delta: const Offset(4, 6),
      deadzone: 18,
      weekCount: 18,
      currentWeek: 10,
      currentMode: TodayViewMode.daily,
      previousZone: CompassZone.neutral,
      previousMode: TodayViewMode.daily,
    );
    expect(idle.zone, CompassZone.neutral);

    // 上半圆从左到右单调映射到 1..18 周。
    final leftWeek = resolveCompassVector(
      delta: const Offset(-100, -25),
      deadzone: 18,
      weekCount: 18,
      currentWeek: 10,
      currentMode: TodayViewMode.daily,
      previousZone: CompassZone.neutral,
      previousMode: TodayViewMode.daily,
    );
    final midWeek = resolveCompassVector(
      delta: const Offset(0, -60),
      deadzone: 18,
      weekCount: 18,
      currentWeek: 10,
      currentMode: TodayViewMode.daily,
      previousZone: CompassZone.upperWeek,
      previousMode: TodayViewMode.daily,
    );
    final rightWeek = resolveCompassVector(
      delta: const Offset(100, -25),
      deadzone: 18,
      weekCount: 18,
      currentWeek: 10,
      currentMode: TodayViewMode.daily,
      previousZone: CompassZone.upperWeek,
      previousMode: TodayViewMode.daily,
    );
    expect((leftWeek.zone, leftWeek.week), (CompassZone.upperWeek, 1));
    expect(midWeek.week, inInclusiveRange(9, 10));
    expect(rightWeek.week, 18);

    // 下半圆：左日程、右周课表，正下拉默认切换至另一视图。
    final lowerRight = resolveCompassVector(
      delta: const Offset(40, 60),
      deadzone: 18,
      weekCount: 18,
      currentWeek: 10,
      currentMode: TodayViewMode.daily,
      previousZone: CompassZone.neutral,
      previousMode: TodayViewMode.daily,
    );
    final lowerLeft = resolveCompassVector(
      delta: const Offset(-40, 60),
      deadzone: 18,
      weekCount: 18,
      currentWeek: 10,
      currentMode: TodayViewMode.week,
      previousZone: CompassZone.neutral,
      previousMode: TodayViewMode.week,
    );
    final straightDown = resolveCompassVector(
      delta: const Offset(0, 60),
      deadzone: 18,
      weekCount: 18,
      currentWeek: 10,
      currentMode: TodayViewMode.daily,
      previousZone: CompassZone.neutral,
      previousMode: TodayViewMode.daily,
    );
    expect((lowerRight.zone, lowerRight.mode), (CompassZone.lowerMode, TodayViewMode.week));
    expect((lowerLeft.zone, lowerLeft.mode), (CompassZone.lowerMode, TodayViewMode.daily));
    expect((straightDown.zone, straightDown.mode), (CompassZone.lowerMode, TodayViewMode.week));

    // 单周学期不除零。
    final singleWeek = resolveCompassVector(
      delta: const Offset(20, -40),
      deadzone: 18,
      weekCount: 1,
      currentWeek: 1,
      currentMode: TodayViewMode.daily,
      previousZone: CompassZone.neutral,
      previousMode: TodayViewMode.daily,
    );
    expect((singleWeek.zone, singleWeek.week), (CompassZone.upperWeek, 1));
    expect(weekAngleOnCompass(1, 1), closeTo(-math.pi / 2, 1e-6));
  });

  testWidgets('ScheduleWeekGrid 重叠课点开选择弹层、非本周可点，窄屏大字深浅色不溢出', (tester) async {
    final opened = <String>[];
    for (final (palette, size, scale) in [
      (CampusPalette.byId('mist'), const Size(360, 740), 1.3),
      (CampusPalette.byId('dusk', brightness: Brightness.dark), const Size(390, 844), 1.0),
      (CampusPalette.byId('oat'), const Size(360, 740), 2.0),
    ]) {
      await tester.binding.setSurfaceSize(size);
      await tester.pumpWidget(MaterialApp(
        theme: campusTheme(palette: palette),
        home: MediaQuery(
          data: MediaQueryData(size: size, textScaler: TextScaler.linear(scale)),
          child: Scaffold(
            body: ScheduleWeekGrid(
              courses: _sampleCourses(),
              bells: _bells,
              week: 2,
              termStartDate: '2026-09-07',
              today: '2026-09-16',
              selectedDate: '2026-09-16',
              now: () => DateTime.utc(2026, 9, 16, 2, 20), // 10:20 校园时间，第 3 节上课中
              onOpenCourse: (course, _) => opened.add(course.courseName),
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: '${palette.id} ${palette.brightness} ×$scale');
      expect(find.text('非本周'), findsOneWidget);
      expect(find.text('2'), findsWidgets);
      // 第 2 周本周课程只到第 6 节：时间轴自适应为 6 节，不再画出空排 9–10 节与超出范围的非本周晚课。
      expect(find.text('19:00'), findsNothing);
      expect(find.text('科技史导论'), findsNothing);
    }

    // 点重叠槽位（周一第 1–2 节）弹出课程列表，选「学术写作指导」回调正确。
    opened.clear();
    await tester.tap(find.bySemanticsLabel(RegExp('周一，第1–2节')));
    await tester.pumpAndSettle();
    expect(find.text('数据结构'), findsWidgets);
    await tester.tap(find.text('学术写作指导').last);
    await tester.pumpAndSettle();
    expect(opened, ['学术写作指导']);

    // 点非本周槽位（周二第 5–6 节）直接打开详情回调。
    await tester.tap(find.bySemanticsLabel(RegExp('周二，第5–6节.*非本周')));
    await tester.pumpAndSettle();
    expect(opened.last, '概率论与数理统计');
    await tester.binding.setSurfaceSize(null);
  });

  testWidgets('P2-1 读屏语义：周课表课程块与可选日期格均具备可执行 SemanticsAction.tap，不可选日期无点击语义', (tester) async {
    final handle = tester.ensureSemantics();
    final opened = <String>[];
    final selectedDates = <String>[];
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: Scaffold(
        body: ScheduleWeekGrid(
          courses: _sampleCourses(),
          bells: _bells,
          week: 1,
          // 开学日周二 2026-09-01：周一 2026-08-31 不在教学范围内。
          termStartDate: '2026-09-01',
          today: '2026-09-02',
          selectedDate: '2026-09-02',
          canSelectDate: (iso) => iso.compareTo('2026-09-01') >= 0,
          onSelectDate: selectedDates.add,
          onOpenCourse: (course, _) => opened.add(course.courseName),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    // 1. 课程块节点具有 SemanticsAction.tap，且直接通过读屏动作可触发回调。
    final courseNode = tester.getSemantics(find.bySemanticsLabel(RegExp('周一，第1–2节，数据结构')));
    expect(courseNode.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    tester.semantics.tap(find.semantics.byLabel(RegExp('周一，第1–2节，数据结构')));
    await tester.pumpAndSettle();
    expect(opened, ['数据结构']);

    // 2. 合法日期格（周三 2026-09-02）具有 SemanticsAction.tap，读屏点击可回调选中日期。
    final validDateNode = tester.getSemantics(find.bySemanticsLabel(RegExp('2026-09-02 周三')));
    expect(validDateNode.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    tester.semantics.tap(find.semantics.byLabel(RegExp('2026-09-02 周三')));
    await tester.pumpAndSettle();
    expect(selectedDates, ['2026-09-02']);

    // 3. 开学日前的周一（2026-08-31）保留展示但无 tap 语义，点击不会触发回调。
    final outOfRangeFinder = find.bySemanticsLabel(RegExp('2026-08-31 周一'));
    final outOfRangeNode = tester.getSemantics(outOfRangeFinder);
    expect(outOfRangeNode.getSemanticsData().hasAction(SemanticsAction.tap), isFalse);
    await tester.tap(find.text('31'));
    await tester.pumpAndSettle();
    expect(selectedDates, ['2026-09-02']);
    handle.dispose();
  });

  testWidgets('P2-3 好友课表跨午夜后今日列高亮、实时时间线与上课中状态同步切换到新一天', (tester) async {
    final handle = tester.ensureSemantics();
    // 校园时间周四 2026-09-10 08:20（UTC 00:20）→ 推进到周五 2026-09-11 08:20（UTC 00:20）。
    final clock = ValueNotifier<DateTime>(DateTime.utc(2026, 9, 10, 0, 20));
    addTearDown(clock.dispose);
    await tester.binding.setSurfaceSize(const Size(390, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final share = ScheduleShare(
      term: const TermRef(xn: '2026', xq: '0', label: '2026-2027 第一学期'),
      termStartDate: '2026-09-07',
      bells: _bells,
      courses: [
        CourseRecord(
          courseCode: 'THU1',
          courseName: '周四早课',
          sectionId: '1',
          credit: 2,
          teacherName: '教师甲',
          meetings: [
            CourseMeeting(weekday: 4, periodStart: 1, periodEnd: 2, place: '教学楼101', weeks: [1, 2]),
          ],
        ),
        CourseRecord(
          courseCode: 'FRI1',
          courseName: '周五早课',
          sectionId: '2',
          credit: 2,
          teacherName: '教师乙',
          meetings: [
            CourseMeeting(weekday: 5, periodStart: 1, periodEnd: 2, place: '教学楼202', weeks: [1, 2]),
          ],
        ),
      ],
    );

    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: LiveClock.fixed(
        clock,
        child: FriendSchedulePage(
          friendName: '同学甲',
          share: share,
          sharedAt: '2026-09-09T08:00:00.000Z',
          outgoing: true,
        ),
      ),
    ));
    await tester.pumpAndSettle();

    double borderWidthOf(String courseName) {
      final block = find.bySemanticsLabel(RegExp(courseName));
      final material = tester.widget<Material>(find.descendant(of: block, matching: find.byType(Material)).first);
      return (material.shape! as RoundedRectangleBorder).side.width;
    }

    // 初始为周四（2026-09-10 08:20）：日期栏「今天」落在周四，且周四早课高亮为上课中（1.5px 边框）、周五早课为普通边框（0.75px）。
    expect(find.bySemanticsLabel('2026-09-10 周四 今天'), findsOneWidget);
    expect(find.bySemanticsLabel('2026-09-11 周五 今天'), findsNothing);
    expect(borderWidthOf('周四早课'), closeTo(1.5, 1e-6));
    expect(borderWidthOf('周五早课'), closeTo(.75, 1e-6));

    // 时钟跨午夜推进到周五上午 08:20：无需父页重建，今日列与上课中状态同步切到周五。
    clock.value = DateTime.utc(2026, 9, 11, 0, 20);
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('2026-09-10 周四 今天'), findsNothing);
    expect(find.bySemanticsLabel('2026-09-11 周五 今天'), findsOneWidget);
    expect(borderWidthOf('周四早课'), closeTo(.75, 1e-6));
    expect(borderWidthOf('周五早课'), closeTo(1.5, 1e-6));
    expect(tester.takeException(), isNull);
    handle.dispose();
  });

  testWidgets('调大字号时周课表网格外框高度随之自适应长高，保障课程块信息完整不挤裁', (tester) async {
    Future<double> measureGridHeight(double textScale) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      await tester.pumpWidget(MaterialApp(
        theme: campusTheme(),
        home: MediaQuery(
          data: MediaQueryData(size: const Size(390, 844), textScaler: TextScaler.linear(textScale)),
          child: Scaffold(
            body: ScheduleWeekGrid(
              courses: _sampleCourses(),
              bells: _bells,
              week: 2,
              termStartDate: '2026-09-07',
              today: '2026-09-16',
              selectedDate: '2026-09-16',
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'scale=$textScale');
      final scroll = find.byType(SingleChildScrollView);
      final decorated = find.descendant(of: scroll, matching: find.byType(ClipRRect)).first;
      return tester.getSize(decorated).height;
    }

    final smallH = await measureGridHeight(0.85);
    final normalH = await measureGridHeight(1.0);
    final largeH = await measureGridHeight(1.3);
    expect(normalH, greaterThan(smallH), reason: '1.0× 外框应高于 0.85×');
    expect(largeH, greaterThan(normalH + 40), reason: '调大至 1.3× 时周课表外框应明显长高以容纳大号课名与地点');
    await tester.binding.setSurfaceSize(null);
  });
}
