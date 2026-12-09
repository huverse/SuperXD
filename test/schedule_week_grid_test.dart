import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/campus_gateway.dart';
import 'package:superxd/domain/schedule_store.dart';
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
  // 非本周课程（仅第 3 周有课，第 2 周应淡显在空闲格）。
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
}
