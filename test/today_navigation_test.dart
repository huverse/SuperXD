import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/campus_gateway.dart';
import 'package:superxd/domain/schedule_store.dart';
import 'package:superxd/domain/week.dart';
import 'package:superxd/local/display_settings.dart';
import 'package:superxd/page/course_cards.dart';
import 'package:superxd/page/live_clock.dart';
import 'package:superxd/page/schedule_week_grid.dart';
import 'package:superxd/page/today_date_transition.dart';
import 'package:superxd/page/today_page.dart';
import 'package:superxd/theme/campus_marquee.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_rolling_text.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/glass_panel.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';

import 'button_action_support.dart';
import 'fixture_campus_gateway.dart';

const _term = TermRef(xn: '2026', xq: '0');
const _student = SessionView(loginId: 'fixture', name: '', className: '');
final _initial = DateTime.utc(2026, 9, 25, 4);
GatewayResult<T> _ok<T>(T data) =>
    GatewayResult(ok: true, source: 'local', fetchedAt: 'fixture', data: data);

class _Gateway extends FixtureCampusGateway {
  _Gateway({
    this.empty = false,
    this.start = '2026-09-01',
    this.weeks = 8,
    this.periods = 8,
  }) : super(readText: (name) => File('assets/fixtures/$name').readAsString());
  final bool empty;
  String? start;
  final int weeks;
  final int periods;
  bool known = true;
  String revision = 'rev-test';
  bool failed = false;
  int? emptyWeekday;
  Set<int> emptyWeekdays = {};
  int reads = 0;
  int network = 0;
  Completer<GatewayResult<ScheduleView>>? pending;
  @override
  Future<GatewayResult<List<TermRef>>> listTerms() async => _ok([_term]);
  @override
  Future<GatewayResult<ScheduleView>> readSchedule(ScheduleScope scope) async {
    reads++;
    if (scope.kind != 'term') throw StateError('翻日不应逐日读库');
    final delayed = pending;
    if (delayed != null) {
      pending = null;
      return delayed.future;
    }
    if (failed) {
      return const GatewayResult(
        ok: false,
        source: 'local',
        fetchedAt: '',
        error: GatewayError(code: 'READ_FAILED', message: '读取失败'),
      );
    }
    return result();
  }

  GatewayResult<ScheduleView> result() => _ok(
    ScheduleView(
      term: _term,
      student: _student,
      termStartDate: start,
      message: known ? '' : '还没有课表',
      revisionId: known ? revision : null,
      courses: [
        if (!empty && known)
          for (var weekday = 1; weekday <= 7; weekday++)
            if (weekday != emptyWeekday && !emptyWeekdays.contains(weekday))
              CourseRecord(
                courseCode: 'C$weekday',
                courseName: '星期$weekday的课',
                sectionId: 'S$weekday',
                credit: 1,
                teacherName: '老师',
                meetings: [
                  CourseMeeting(
                    weekday: weekday,
                    periodStart: 1,
                    periodEnd: 2,
                    place: '教室',
                    weeks: List.generate(weeks, (index) => index + 1),
                  ),
                  if (periods > 8)
                    CourseMeeting(
                      weekday: weekday,
                      periodStart: periods - 1,
                      periodEnd: periods,
                      place: '晚课教室',
                      weeks: List.generate(weeks, (index) => index + 1),
                    ),
                ],
              ),
      ],
    ),
  );
  @override
  Future<GatewayResult<BellsView>> readBells(TermRef term) async => _ok(
    BellsView(
      empty: false,
      message: '',
      term: term,
      periods: [
        for (var period = 1; period <= periods; period++)
          BellPeriod(
            period: period,
            dayPart: '',
            dayPartCode: period <= 4
                ? 'morning'
                : period <= 8
                ? 'afternoon'
                : 'evening',
            start: '${7 + period}:00',
            end: '${7 + period}:45',
          ),
      ],
    ),
  );
  @override
  Future<GatewayResult<List<TermRef>>> syncTerms() async {
    network++;
    return listTerms();
  }

  @override
  Future<GatewayResult<ScheduleView>> syncSchedule(TermRef term) async {
    network++;
    return result();
  }
}

Future<void> _mount(
  WidgetTester tester,
  _Gateway gateway, {
  DateTime Function()? now,
  bool reduced = false,
  double scale = 1,
  Size size = const Size(390, 850),
  ValueNotifier<bool>? active,
  double bottomPadding = 0,
}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final page = TodayPage(gateway: gateway, now: now ?? () => _initial);
  await tester.pumpWidget(
    MaterialApp(
      theme: campusTheme(),
      home: MediaQuery(
        data: MediaQueryData(
          size: size,
          padding: EdgeInsets.only(bottom: bottomPadding),
          textScaler: TextScaler.linear(scale),
          disableAnimations: reduced,
        ),
        child: Scaffold(
          body: active == null
              ? page
              : ValueListenableBuilder(
                  valueListenable: active,
                  builder: (context, enabled, child) =>
                      TickerMode(enabled: enabled, child: child!),
                  child: page,
                ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

// 拨好的时钟挂在今天页上（改 clock.value 就换此刻卡的状态，同一份页面状态）；给了 display 时套上显示设置。
Future<ValueNotifier<DateTime>> _mountWithClock(WidgetTester tester, DateTime at, {DisplaySettings? display, TextScaler textScaler = TextScaler.noScaling}) async {
  final clock = ValueNotifier(at);
  addTearDown(clock.dispose);
  await tester.binding.setSurfaceSize(const Size(390, 850));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  // 带上安卓的触摸阈值（约 8，真机上 MediaQuery 里有系统的手势设置；测试默认没有、各识别器都按 18 认，真机上谁先认拖动的差别看不出来）。
  final app = MaterialApp(theme: campusTheme(), home: MediaQuery(
    data: MediaQueryData(size: const Size(390, 850), textScaler: textScaler, gestureSettings: const DeviceGestureSettings(touchSlop: 8)),
    child: Scaffold(body: LiveClock.fixed(clock, child: TodayPage(gateway: _Gateway(), now: () => clock.value))),
  ));
  await tester.pumpWidget(display == null ? app : DisplayScope(settings: display, child: app));
  await tester.pumpAndSettle();
  return clock;
}

// 此刻卡的剩余时长按显示的样子拼出来（数字与单位）。
String _remaining(WidgetTester tester) => tester
    .widget<Row>(find.descendant(of: find.byKey(const ValueKey('class-now-remaining')), matching: find.byType(Row), matchRoot: true).first)
    .children
    .map((child) => child is CampusRollingText ? child.text : (child as Text).data!)
    .join();

Finder _date(String value) => find.byKey(ValueKey('today-date-$value'));
Finder _spoken(String label) => find.byWidgetPredicate((widget) => widget is Semantics && widget.properties.label == label);
Finder _frame(String value) => find.byKey(ValueKey('today-frame-$value'));
double _offset(WidgetTester tester, String value) => tester.widget<Transform>(find.byKey(ValueKey('today-offset-$value'))).transform.getTranslation().y;
Future<void> _swipeDate(
  WidgetTester tester,
  String date,
  double distance, {
  bool settle = true,
}) async {
  // 多次 move 模拟真正拖动，第一段由手势识别消耗触摸阈值。
  final gesture = await tester.startGesture(tester.getCenter(_date(date)));
  await gesture.moveBy(Offset(0, -distance.sign * 24));
  await tester.pump();
  await gesture.moveBy(Offset(0, -distance));
  await tester.pump(const Duration(milliseconds: 16));
  await gesture.up();
  await tester.pump();
  if (settle) await tester.pumpAndSettle();
}

void main() {
  testWidgets('上滑明天下滑昨天，日期课程同步渐变，回今天且翻日不读库联网', (tester) async {
    final gateway = _Gateway();
    await _mount(tester, gateway);
    expect(_date('2026-09-25'), findsOneWidget);
    final reads = gateway.reads;
    await _swipeDate(tester, '2026-09-25', 100, settle: false);
    await tester.pump(const Duration(milliseconds: 32));
    expect(
      find.byKey(const ValueKey('today-frame-2026-09-25')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('today-frame-2026-09-26')),
      findsOneWidget,
    );
    for (final key in ['today-frame-2026-09-25', 'today-frame-2026-09-26', 'today-header-2026-09-25', 'today-header-2026-09-26']) {
      final fade = tester.widget<FadeTransition>(find.descendant(of: find.byKey(ValueKey(key)), matching: find.byType(FadeTransition)).first);
      expect(fade.opacity.value, inInclusiveRange(0, 1));
    }
    expect(_offset(tester, '2026-09-25'), lessThan(0));
    expect(_offset(tester, '2026-09-26'), greaterThan(0));
    await tester.pumpAndSettle();
    expect(_date('2026-09-26'), findsOneWidget);
    expect(find.text('星期6的课'), findsOneWidget);
    expect(find.textContaining('下一节'), findsNothing);
    expect(find.textContaining('后上课'), findsNothing);
    // 回今天是底栏上方水平居中的胶囊，箭头指向今天所在方向；日期下注明相对天数。
    final width = tester.getSize(find.byType(TodayPage)).width;
    expect(tester.getCenter(find.byKey(const ValueKey('today-reset'))).dx, closeTo(width / 2, 1));
    // 正文包滚动边缘渐隐（同另外三个根页），「今天」玻璃胶囊不在遮罩里（遮罩下玻璃取不到背景）。
    expect(find.ancestor(of: find.text('星期6的课'), matching: find.byType(ScrollEdgeFade)), findsOneWidget);
    expect(find.ancestor(of: find.byKey(const ValueKey('today-reset')), matching: find.byType(ScrollEdgeFade)), findsNothing);
    expect(find.text('第4周 · 明天'), findsOneWidget);
    expect(tester.widget<AnimatedRotation>(find.descendant(of: find.byKey(const ValueKey('today-reset')), matching: find.byType(AnimatedRotation))).turns, 0);
    await _swipeDate(tester, '2026-09-26', 100);
    expect(_date('2026-09-27'), findsOneWidget);
    expect(find.text('第4周 · 后天'), findsOneWidget);
    await _swipeDate(tester, '2026-09-27', -100);
    expect(_date('2026-09-26'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('today-reset')));
    await tester.pumpAndSettle();
    await _swipeDate(tester, '2026-09-25', -100);
    await _swipeDate(tester, '2026-09-24', -100);
    await _swipeDate(tester, '2026-09-23', -100);
    expect(find.text('第4周 · 3天前'), findsOneWidget);
    expect(tester.widget<AnimatedRotation>(find.descendant(of: find.byKey(const ValueKey('today-reset')), matching: find.byType(AnimatedRotation))).turns, .5);
    tapThroughSemantics(tester, '回今天');
    await tester.pumpAndSettle();
    expect(find.semantics.byLabel('回今天'), findsNothing);
    expect(_date('2026-09-25'), findsOneWidget);
    expect(gateway.reads, reads);
    expect(gateway.network, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('连续快速切日和反向最多两帧，回今天覆盖待达目标', (tester) async {
    await _mount(tester, _Gateway());
    await _swipeDate(tester, '2026-09-25', 100, settle: false);
    await tester.pump(const Duration(milliseconds: 60));
    for (var index = 0; index < 3; index++) {
      await _swipeDate(tester, '2026-09-26', 100, settle: false);
      await tester.pump(const Duration(milliseconds: 24));
      expect(
        find.byType(CourseDayCards).evaluate().length,
        lessThanOrEqualTo(2),
      );
    }
    await _swipeDate(tester, '2026-09-26', -100, settle: false);
    await tester.pumpAndSettle();
    expect(_date('2026-09-28'), findsOneWidget);
    await _swipeDate(tester, '2026-09-28', 100, settle: false);
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tap(find.byKey(const ValueKey('today-reset')).hitTestable());
    await tester.pumpAndSettle();
    expect(_date('2026-09-25'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('未达阈值、取消和水平滑动都不切日', (tester) async {
    await _mount(tester, _Gateway());
    await _swipeDate(tester, '2026-09-25', 20);
    expect(_date('2026-09-25'), findsOneWidget);
    final gesture = await tester.startGesture(
      tester.getCenter(_date('2026-09-25')),
    );
    await gesture.moveBy(const Offset(0, 24));
    await gesture.moveBy(const Offset(0, 100));
    await tester.pump();
    await gesture.cancel();
    await tester.pumpAndSettle();
    expect(_date('2026-09-25'), findsOneWidget);
    await tester.drag(_date('2026-09-25'), const Offset(130, 0));
    await tester.pumpAndSettle();
    expect(_date('2026-09-25'), findsOneWidget);
  });

  testWidgets('顶下拉前一天，长列表中间滚动和惯性不切日，底上推下一天', (tester) async {
    // 空档合成一行后内容变短，放大字号仍构成需要滚动的长列表。
    await _mount(tester, _Gateway(periods: 12), size: const Size(390, 670), scale: 1.6);
    Finder list() => find.descendant(
      of: find.byType(CourseDayCards),
      matching: find.byType(ListView),
    );
    ScrollPosition position() => tester
        .state<ScrollableState>(
          find.descendant(of: list(), matching: find.byType(Scrollable)),
        )
        .position;
    await tester.drag(list(), const Offset(0, -170));
    await tester.pumpAndSettle();
    expect(position().pixels, greaterThan(0));
    expect(_date('2026-09-25'), findsOneWidget);
    await tester.fling(list(), const Offset(0, -100), 4000);
    await tester.pumpAndSettle();
    expect(_date('2026-09-25'), findsOneWidget);
    position().jumpTo(position().maxScrollExtent);
    await tester.pump();
    final gesture = await tester.startGesture(tester.getCenter(list()));
    await gesture.moveBy(const Offset(0, -24));
    await gesture.moveBy(const Offset(0, -100));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(_date('2026-09-26'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('today-reset')));
    await tester.pumpAndSettle();
    expect(position().pixels, 0);
    final down = await tester.startGesture(tester.getCenter(list()));
    await down.moveBy(const Offset(0, 24));
    await down.moveBy(const Offset(0, 100));
    await tester.pump();
    await down.up();
    await tester.pumpAndSettle();
    expect(_date('2026-09-24'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('短列表和空日直接切换，课程区拖动取消不提交', (tester) async {
    await _mount(
      tester,
      _Gateway()..emptyWeekday = 6,
      size: const Size(600, 1000),
    );
    final list = find.descendant(
      of: find.byType(CourseDayCards),
      matching: find.byType(ListView),
    );
    final scroll = tester
        .state<ScrollableState>(
          find.descendant(of: list, matching: find.byType(Scrollable)),
        )
        .position;
    expect(scroll.maxScrollExtent, 0);
    var gesture = await tester.startGesture(tester.getCenter(list));
    await gesture.moveBy(const Offset(0, -24));
    await gesture.moveBy(const Offset(0, -100));
    await tester.pump();
    await gesture.cancel();
    await tester.pumpAndSettle();
    expect(_date('2026-09-25'), findsOneWidget);
    gesture = await tester.startGesture(tester.getCenter(list));
    await gesture.moveBy(const Offset(0, -24));
    await gesture.moveBy(const Offset(0, -100));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(_date('2026-09-26'), findsOneWidget);
    expect(find.textContaining('这天没课'), findsOneWidget);
    // 空日中间是空白，从空白处拖也能切日。
    gesture = await tester.startGesture(tester.getCenter(find.byType(CourseDayCards)));
    await gesture.moveBy(const Offset(0, 24));
    await gesture.moveBy(const Offset(0, 100));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(_date('2026-09-25'), findsOneWidget);
  });

  testWidgets('局部刷新保留日期，范围变化不静默归位', (tester) async {
    final active = ValueNotifier(true);
    addTearDown(active.dispose);
    final gateway = _Gateway();
    await _mount(tester, gateway, active: active);
    await _swipeDate(tester, '2026-09-25', 100);
    gateway.start = '2026-10-01';
    active.value = false;
    await tester.pump();
    active.value = true;
    await tester.pumpAndSettle();
    expect(_date('2026-09-26'), findsOneWidget);
    expect(find.text('这天不在已知课表范围内'), findsOneWidget);
    expect(find.textContaining('这天没课'), findsNothing);
  });

  // 切回今天页会重读本地；读到的课表版本、开学日与作息都没变时不换内容版本（不整页重排），版本变了照常刷新。
  testWidgets('切回今天页：本地数据没变不刷新内容，课表出了新版本照常刷新', (tester) async {
    final active = ValueNotifier(true);
    addTearDown(active.dispose);
    final gateway = _Gateway();
    await _mount(tester, gateway, active: active);
    int revision() => tester.widget<TodayDateTransition>(find.byType(TodayDateTransition)).revision;
    Future<void> reactivate() async {
      active.value = false;
      await tester.pump();
      active.value = true;
      await tester.pumpAndSettle();
    }
    final shown = revision(), reads = gateway.reads;
    await reactivate();
    expect(gateway.reads, reads + 1);
    expect(revision(), shown);
    gateway.revision = 'rev-edited';
    await reactivate();
    expect(revision(), greaterThan(shown));
  });

  testWidgets('转场保持出场列表的滚动位置，反向拖回不误切日', (tester) async {
    // 空档合成一行后内容变短，放大字号仍构成需要滚动的长列表。
    await _mount(tester, _Gateway(periods: 12), size: const Size(390, 670), scale: 1.6);
    final list = find.descendant(
      of: find.byType(CourseDayCards),
      matching: find.byType(ListView),
    );
    final scroll = tester
        .state<ScrollableState>(
          find.descendant(of: list, matching: find.byType(Scrollable)),
        )
        .position;
    scroll.jumpTo(150);
    await tester.pump();
    await _swipeDate(tester, '2026-09-25', 100, settle: false);
    await tester.pump(const Duration(milliseconds: 32));
    final outgoing = find.byKey(const ValueKey('today-frame-2026-09-25'));
    final oldPosition = tester
        .state<ScrollableState>(
          find.descendant(of: outgoing, matching: find.byType(Scrollable)),
        )
        .position;
    expect(identical(scroll, oldPosition), isTrue);
    expect(oldPosition.pixels, 150);
    await tester.pumpAndSettle();
    final gesture = await tester.startGesture(
      tester.getCenter(_date('2026-09-26')),
    );
    await gesture.moveBy(const Offset(0, 24));
    await gesture.moveBy(const Offset(0, 100));
    await gesture.moveBy(const Offset(0, -85));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(_date('2026-09-26'), findsOneWidget);
  });

  testWidgets('课程区慢拖连续预览不丢手势，松手正确提交且新旧页有课空日互换', (tester) async {
    final gateway = _Gateway()..emptyWeekdays = {6};
    await _mount(tester, gateway);
    final cards = find.byType(CourseDayCards);
    final gesture = await tester.startGesture(tester.getCenter(cards));
    await gesture.moveBy(const Offset(0, -24));await tester.pump();
    for (var index = 0; index < 6; index++) { await gesture.moveBy(const Offset(0, -24));await tester.pump(const Duration(milliseconds:16)); }
    expect(_frame('2026-09-26'), findsOneWidget);
    await gesture.up();await tester.pumpAndSettle();
    expect(_date('2026-09-26'), findsOneWidget);expect(_frame('2026-09-25'), findsNothing);
    expect(find.textContaining('这天没课'), findsOneWidget);
    final reverse = await tester.startGesture(tester.getCenter(find.byType(CourseDayCards)));
    await reverse.moveBy(const Offset(0,24));await tester.pump();
    for(var index=0;index<6;index++){await reverse.moveBy(const Offset(0,24));await tester.pump(const Duration(milliseconds:16));}
    await reverse.up();await tester.pumpAndSettle();
    expect(_date('2026-09-25'),findsOneWidget);expect(gateway.network,0);
  });

  testWidgets('分支返回与前后台保留浏览日，午夜仅跟随今天者换日', (tester) async {
    var now = _initial;
    final active = ValueNotifier(true);
    addTearDown(active.dispose);
    final gateway = _Gateway();
    await _mount(tester, gateway, now: () => now, active: active);
    await _swipeDate(tester, '2026-09-25', -100);
    active.value = false;
    await tester.pump();
    active.value = true;
    await tester.pumpAndSettle();
    expect(_date('2026-09-24'), findsOneWidget);
    now = DateTime.utc(2026, 9, 25, 16, 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(_date('2026-09-24'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('today-reset')));
    await tester.pumpAndSettle();
    expect(_date('2026-09-26'), findsOneWidget);
    now = DateTime.utc(2026, 9, 26, 16, 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(_date('2026-09-27'), findsOneWidget);
    expect(gateway.network, 0);
  });

  testWidgets('迟到的读取不覆盖新快照，也不弹旧错误', (tester) async {
    final gateway = _Gateway();
    final delayed = Completer<GatewayResult<ScheduleView>>();
    gateway.pending = delayed;
    final active = ValueNotifier(true);
    addTearDown(active.dispose);
    await _mount(tester, gateway, active: active);
    active.value = false;
    await tester.pump();
    active.value = true;
    await tester.pumpAndSettle();
    expect(_date('2026-09-25'), findsOneWidget);
    delayed.complete(
      const GatewayResult(
        ok: false,
        source: 'local',
        fetchedAt: '',
        error: GatewayError(code: 'STALE', message: '旧错误'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('旧错误'), findsNothing);
    expect(_date('2026-09-25'), findsOneWidget);
  });

  testWidgets('学期边界不越界，今天范围外仍可归位，不把未知当无课', (tester) async {
    await _mount(tester, _Gateway(start: '2026-09-01', weeks: 1));
    expect(find.text('这天不在已知课表范围内'), findsOneWidget);
    expect(find.textContaining('这天没课'), findsNothing);
    await tester.tap(find.text('查看已知课表'));
    await tester.pumpAndSettle();
    expect(_date('2026-09-06'), findsOneWidget);
    await _swipeDate(tester, '2026-09-06', 100);
    expect(_date('2026-09-06'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('today-reset')));
    await tester.pumpAndSettle();
    expect(_date('2026-09-25'), findsOneWidget);
  });

  testWidgets('缺开学日与未同步、空学期、读取失败分别展示', (tester) async {
    await _mount(tester, _Gateway(start: null));
    expect(find.text('设置开学日'), findsOneWidget);
    expect(find.textContaining('这天没课'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await _mount(tester, _Gateway()..known = false);
    expect(find.text('尚未同步课表'), findsOneWidget);
    // 空状态原地给下一步：正中的「同步课表」打开同步范围。
    await tester.tap(find.widgetWithText(FilledButton, '同步课表'));
    await tester.pumpAndSettle();
    expect(find.text('同步范围'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
    await _mount(tester, _Gateway(empty: true));
    expect(find.text('当前学期暂无课程'), findsOneWidget);
    expect(find.textContaining('这天没课'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await _mount(tester, _Gateway()..failed = true);
    await tester.tap(find.text('知道了'));
    await tester.pumpAndSettle();
    expect(find.text('读取失败'), findsOneWidget);
    expect(find.textContaining('这天没课'), findsNothing);
  });

  testWidgets('空日只在顶部卡片说一次没课：今天与以后的日子预告下一节，过去的日子不预告、不伪造实时摘要', (tester) async {
    await _mount(tester, _Gateway()..emptyWeekdays = {4,5,6});
    // 今天没课时大字写状态、下面预告下一节，跳过同样没课的周六；中间不再另写一遍没课。
    expect(_spoken('今天没课，下一节后天 8:00，星期7的课，教室'), findsOneWidget);
    expect(find.text('星期7的课'), findsOneWidget);
    expect(find.textContaining('这天没课'), findsNothing);
    expect(find.textContaining('放假'), findsNothing);
    await _swipeDate(tester, '2026-09-25', 100);
    // 以后没课的日子也预告，哪天按离今天多远写。
    expect(_spoken('这天没课，下一节后天 8:00，星期7的课，教室'), findsOneWidget);
    expect(find.textContaining('今天没课'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('today-reset')));await tester.pumpAndSettle();
    await _swipeDate(tester, '2026-09-25', -100);
    expect(_spoken('这天没课'), findsOneWidget);
    expect(find.textContaining('下一节'), findsNothing);
    expect(find.textContaining('后上课'), findsNothing);
  });

  testWidgets('窄屏大字号下顶栏日期放不下一行时星期换到第二行，不截字', (tester) async {
    // 11-23 起顶栏去掉了「今天」大字、日期居中（两侧各一个圆钮），1.6 倍时一行放得下，换成 2.0 倍才放不下。
    await _mount(tester, _Gateway(), size: const Size(360, 740), scale: 2.0);
    // 一行放不下「9月25日 周五」：日期一行、星期与周次一行，两行都完整。
    expect(find.text('9月25日'), findsOneWidget);
    expect(find.text('周五 · 第4周'), findsOneWidget);
    expect(find.text('9月25日 周五'), findsNothing);
    await _swipeDate(tester, '2026-09-25', 100);
    expect(find.text('周六 · 第4周 · 明天'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    // 放得下时照旧一行，周次另起一行。
    await _mount(tester, _Gateway());
    expect(find.text('9月25日 周五'), findsOneWidget);
    expect(find.text('第4周'), findsOneWidget);
  });

  // 人工决策见 shell_page.dart 底栏 11-25 那条：顶栏不再按 56 × 字号倍数放大（两侧圆钮固定 44，放大只多出留白）。
  testWidgets('顶栏按两行日期量出的高：标准字号下 56，大字号下看别的日子多出一行也不跳、不裁字', (tester) async {
    final bar = find.byType(CampusTopBar);
    await _mount(tester, _Gateway());
    expect(tester.getSize(bar).height, 56);
    for (final scale in [1.3, 2.0]) {
      await tester.pumpWidget(const SizedBox());
      await _mount(tester, _Gateway(), size: const Size(360, 740), scale: scale);
      final today = tester.getSize(bar).height;
      expect(today, lessThan(56 * scale), reason: '原来是 56 × $scale');
      await _swipeDate(tester, '2026-09-25', 100);
      expect(tester.getSize(bar).height, today, reason: '多出离今天多远那一行，顶栏不跳');
      final lines = find.descendant(of: _date('2026-09-26'), matching: find.byType(Text));
      expect(tester.getRect(lines.last).bottom, lessThanOrEqualTo(tester.getRect(bar).bottom - 4), reason: '第二行完整放在顶栏里');
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('预告跨到下周的课写「下周一」，不只写星期', (tester) async {
    // 今天周五，周六、周日也没课，下一节是下周一：以前写「周一」，分不清是哪周。
    await _mount(tester, _Gateway()..emptyWeekdays = {5, 6, 7});
    expect(_spoken('今天没课，下一节下周一 8:00，星期1的课，教室'), findsOneWidget);
  });

  testWidgets('此刻卡：上课中按小时分钟显示剩余与起止进度条，课前显示下一节，下课后提示课上完了', (tester) async {
    var now = DateTime.utc(2026, 9, 25, 0, 20);
    await _mount(tester, _Gateway(), now: () => now);
    // 读屏整卡一句，标为按钮。
    expect(_spoken('上课中，第1–2节，星期5的课，教室，老师，1小时25分后下课'), findsOneWidget);
    final node = tester.getSemantics(find.bySemanticsLabel('上课中，第1–2节，星期5的课，教室，老师，1小时25分后下课'));
    expect(node, isSemantics(isButton: true, hasTapAction: true));
    // 整卡一句自成节点，范围就是这张卡，不并进外层列表。
    expect(node.rect.size, tester.getSize(find.ancestor(of: find.text('上课中\u00A0· '), matching: find.byType(CampusSurface))));
    expect(find.text('8:00'), findsNWidgets(2));
    expect(find.text('9:45'), findsWidgets);
    expect(find.textContaining('距离'), findsNothing);
    // 窄屏特大字号时右侧时长不挤爆课名。
    await tester.pumpWidget(const SizedBox());
    await _mount(tester, _Gateway(), now: () => now, size: const Size(320, 640), scale: 1.4);
    expect(find.text('上课中\u00A0· '), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    now = DateTime.utc(2026, 9, 24, 23, 15);
    await _mount(tester, _Gateway(), now: () => now);
    expect(_spoken('下一节，第1–2节，星期5的课，教室，老师，45分钟后上课'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    now = DateTime.utc(2026, 9, 25, 2);
    await _mount(tester, _Gateway(), now: () => now);
    // 课上完后大字写状态，下面一行“下一节 · 哪天 时刻”、一行课名与教室，不放右侧大号时刻（不像课程卡）；明天第 1 节写“明天早八”。
    expect(_spoken('今天的课上完了，下一节明天早八 8:00，星期6的课，教室'), findsOneWidget);
    expect(tester.widget<Text>(find.text('今天的课上完了')).style!.fontSize, 20);
    expect(find.text('明天早八 8:00'), findsOneWidget);
    expect(tester.widget<Text>(find.text('星期6的课')).style!.fontSize, 16);
    expect(find.descendant(of: find.ancestor(of: find.text('今天的课上完了'), matching: find.byType(CampusSurface)).first, matching: find.text('老师')), findsNothing);
    // 单击课程卡弹只读详情：当天时段与这门课的全部上课时段，不出编辑入口。
    await tester.tap(find.text('星期5的课'));
    await tester.pumpAndSettle();
    expect(find.text('上课时段'), findsOneWidget);
    expect(find.byWidgetPredicate((widget) => widget is Semantics && widget.properties.label == '周五 第1–2节 · 第1–8周 · 教室'), findsOneWidget);
    expect(find.text('编辑课程'), findsNothing);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(find.text('上课时段'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('开课前 15 分钟内倒计时转激活色，更早保持正文色', (tester) async {
    var now = DateTime.utc(2026, 9, 24, 23, 44);
    Color? color() => tester.widget<AnimatedDefaultTextStyle>(find.ancestor(of: find.byKey(const ValueKey('class-now-remaining')), matching: find.byType(AnimatedDefaultTextStyle)).first).style.color;
    await _mount(tester, _Gateway(), now: () => now);
    final palette = CampusPalette.of(tester.element(find.byType(TodayPage)));
    expect(_spoken('下一节，第1–2节，星期5的课，教室，老师，16分钟后上课'), findsOneWidget);
    expect(color(), palette.onSurface);
    await tester.pumpWidget(const SizedBox());
    now = DateTime.utc(2026, 9, 24, 23, 45);
    await _mount(tester, _Gateway(), now: () => now);
    expect(_spoken('下一节，第1–2节，星期5的课，教室，老师，15分钟后上课'), findsOneWidget);
    expect(color(), palette.accentText);
    expect(tester.takeException(), isNull);
  });

  testWidgets('开课前 5 分钟内按秒倒数，更早按分钟（拨好的时钟不自己走）；上课中此刻点定时漾开，减少动画时不动', (tester) async {
    // 校园时间 7:56:30，8:00 开课：还剩 3 分 30 秒，带单位写（「3:30」会和「1:29」这种时分混淆，人工决策见 today_page.dart 的 _ClassNow）。
    await _mount(tester, _Gateway(), now: () => DateTime.utc(2026, 9, 24, 23, 56, 30));
    expect(_remaining(tester), '3分30秒');
    await tester.pump(const Duration(seconds: 5));
    expect(_remaining(tester), '3分30秒');
    expect(_spoken('下一节，第1–2节，星期5的课，教室，老师，4分钟后上课'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await _mount(tester, _Gateway(), now: () => DateTime.utc(2026, 9, 24, 23, 54, 30));
    expect(_remaining(tester), '6分钟');
    for (final reduced in [false, true]) {
      await tester.pumpWidget(const SizedBox());
      await _mount(tester, _Gateway(), now: () => DateTime.utc(2026, 9, 25, 0, 20), reduced: reduced);
      // 停稳后只有此刻点的漾开还会定时出帧：按共用节拍每 50ms 一步（同云雾，[人工决策] 见 today_page.dart 的 _TimeTrack），
      // 一圈 1.4 秒走 28 步、停 1 秒，不按屏幕刷新率出帧，也不拖住 pumpAndSettle。
      final track = tester.widget<CustomPaint>(find.byWidgetPredicate((widget) => widget is CustomPaint && widget.painter.runtimeType.toString() == '_TimeTrackPainter')).painter!;
      var repaints = 0;
      void count() => repaints++;
      track.addListener(count);
      var vsync = false;
      for (var step = 0; step < 48; step++) {
        await tester.pump(const Duration(milliseconds: 50));
        if (tester.binding.transientCallbackCount > 0) vsync = true;
      }
      track.removeListener(count);
      expect(repaints, reduced ? 0 : inInclusiveRange(27, 30), reason: reduced ? '减少动画时此刻点不漾' : '上课中此刻点定时漾开，一圈约 28 步');
      expect(vsync, isFalse, reason: '漾开不挂屏幕刷新的回调');
      await tester.pumpAndSettle();
    }
    expect(tester.takeException(), isNull);
  });

  // 人工决策见 today_page.dart 的 _ClassNow（11-26 傍晚：去掉把手；没有跳转的卡点一下展开收起，有跳转的照旧跳转、在卡片上滑动展开收起）。
  testWidgets('此刻卡单击：上课中点一下收成一条、再点展开，不再看详情（详情只在课程卡上）；课上完后点了照旧跳到下一节那天', (tester) async {
    final display = DisplaySettings.memory();
    addTearDown(display.dispose);
    final strip = find.text(' · 教室');
    // 校园时间 8:20，上课中。
    await _mountWithClock(tester, DateTime.utc(2026, 9, 25, 0, 20), display: display);
    expect(find.byKey(const ValueKey('class-now-grabber')), findsNothing, reason: '没有把手');
    final node = tester.getSemantics(find.bySemanticsLabel('上课中，第1–2节，星期5的课，教室，老师，1小时25分后下课'));
    expect(node, isSemantics(isButton: true, hasTapAction: true));
    await tester.tap(find.text('上课中 · '));
    await tester.pumpAndSettle();
    expect((strip.evaluate().length, display.classNowCollapsed.value, find.text('上课时段').evaluate().length), (1, true, 0));
    await tester.tap(strip);
    await tester.pumpAndSettle();
    expect((strip.evaluate().length, display.classNowCollapsed.value, find.text('上课中 · ').evaluate().length), (0, false, 1));
    // 课程卡照旧点了看详情。
    await tester.tap(find.text('星期5的课').last);
    await tester.pumpAndSettle();
    expect((find.text('上课时段').evaluate().length, find.text('编辑课程').evaluate().length), (1, 0));
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    // 校园时间 10:00，课上完：点卡片跳到下一节那天，不收起。
    await tester.pumpWidget(const SizedBox());
    await _mountWithClock(tester, DateTime.utc(2026, 9, 25, 2), display: display);
    await tester.tap(find.text('明天早八 8:00'));
    await tester.pumpAndSettle();
    expect((_date('2026-09-26').evaluate().length, display.classNowCollapsed.value), (1, false));
    expect(tester.takeException(), isNull);
  });

  // 人工决策见 today_page.dart 的 _ClassNow（11-26 晚：卡片的上下滑改成长按，上下滑一律归页面切日）。
  testWidgets('此刻卡长按展开收起（所有状态）；卡片上的上下滑一律是切日，不展开不收起', (tester) async {
    final display = DisplaySettings.memory();
    addTearDown(display.dispose);
    final strip = find.text(' · 教室');
    final card = find.text('上课中 · ');
    await _mountWithClock(tester, DateTime.utc(2026, 9, 25, 0, 20), display: display);
    await tester.longPress(card);
    await tester.pumpAndSettle();
    expect((strip.evaluate().length, display.classNowCollapsed.value), (1, true), reason: '长按收起');
    expect(tester.getSemantics(find.bySemanticsLabel('上课中，第1–2节，星期5的课，教室，老师，1小时25分后下课')), isSemantics(hasLongPressAction: true));
    await tester.longPress(strip);
    await tester.pumpAndSettle();
    expect((strip.evaluate().length, display.classNowCollapsed.value), (0, false), reason: '长按展开');
    // 像真机一样一次挪几个像素地往上滑：是下一天，不是收起。
    Future<void> drag(Finder from, double dy) async {
      final gesture = await tester.startGesture(tester.getCenter(from));
      for (var index = 0; index < 40; index++) {
        await gesture.moveBy(Offset(0, dy / 40));
        await tester.pump(const Duration(milliseconds: 8));
      }
      await gesture.up();
      await tester.pumpAndSettle();
    }
    await drag(card, -120);
    expect((_date('2026-09-26').evaluate().length, display.classNowCollapsed.value), (1, false), reason: '卡片上往上滑是下一天');
    await tester.tap(find.byKey(const ValueKey('today-reset')));
    await tester.pumpAndSettle();
    await drag(card, 120);
    expect((_date('2026-09-24').evaluate().length, display.classNowCollapsed.value), (1, false), reason: '卡片上往下拉是前一天');
    await tester.tap(find.byKey(const ValueKey('today-reset')));
    await tester.pumpAndSettle();
    // 收着时条上往下拉也是前一天，不展开。
    await tester.longPress(card);
    await tester.pumpAndSettle();
    await drag(strip, 120);
    expect((_date('2026-09-24').evaluate().length, display.classNowCollapsed.value), (1, true), reason: '条上往下拉是前一天');
    expect(tester.takeException(), isNull);
  });

  testWidgets('课上完的卡：点一下跳转，长按收成一条、再长按展开；读屏里收起与展开另是卡片的动作', (tester) async {
    final display = DisplaySettings.memory();
    addTearDown(display.dispose);
    const label = '今天的课上完了，下一节明天早八 8:00，星期6的课，教室';
    // 读屏的自定义动作按名字取（长按的提示另占一个没有名字的）。
    Iterable<String?> actions() => tester.getSemantics(find.bySemanticsLabel(label)).getSemanticsData().customSemanticsActionIds!.map((id) => CustomSemanticsAction.getAction(id)?.label);
    await _mountWithClock(tester, DateTime.utc(2026, 9, 25, 2), display: display);
    expect(tester.getSemantics(find.bySemanticsLabel(label)), isSemantics(isButton: true, hasTapAction: true, hasLongPressAction: true));
    expect(actions(), contains('收起成一条'));
    await tester.longPress(find.text('今天的课上完了'));
    await tester.pumpAndSettle();
    expect((find.text('星期6的课').evaluate().length, display.classNowCollapsed.value, _date('2026-09-25').evaluate().length), (0, true, 1), reason: '长按收起，不跳转');
    expect(actions(), contains('展开'));
    await tester.longPress(find.text('今天的课上完了'));
    await tester.pumpAndSettle();
    expect((find.text('星期6的课').evaluate().length, display.classNowCollapsed.value), (1, false));
    // 收着时点条也是跳转。
    await tester.longPress(find.text('今天的课上完了'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('明天早八 8:00'));
    await tester.pumpAndSettle();
    expect(_date('2026-09-26'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('此刻卡收着时：开课前 5 分钟自动展开一次显示秒级倒数，这时再收起、这节课开始前不再展开；上课后照旧是条，下课前 5 分钟条里也按秒倒数', (tester) async {
    final display = DisplaySettings.memory();
    addTearDown(display.dispose);
    await display.setClassNowCollapsed(true);
    final card = find.text('下一节\u00A0· ');
    final strip = find.text(' · 教室');
    // 校园时间 7:50：离 8:00 开课还有 10 分钟，是条。
    final clock = await _mountWithClock(tester, DateTime.utc(2026, 9, 24, 23, 50), display: display);
    expect((strip.evaluate().length, _remaining(tester)), (1, '10分钟'));
    clock.value = DateTime.utc(2026, 9, 24, 23, 56, 30);
    await tester.pumpAndSettle();
    expect((card.evaluate().length, _remaining(tester)), (1, '3分30秒'), reason: '开课前 5 分钟自动展开');
    await tester.tap(card);
    await tester.pumpAndSettle();
    clock.value = DateTime.utc(2026, 9, 24, 23, 57);
    await tester.pumpAndSettle();
    expect((strip.evaluate().length, _remaining(tester)), (1, '3分00秒'), reason: '再收起后这节课开始前不再展开');
    clock.value = DateTime.utc(2026, 9, 25, 0, 20);
    await tester.pumpAndSettle();
    expect((strip.evaluate().length, find.text('上课中\u00A0· ').evaluate().length), (1, 0), reason: '上课不自动展开');
    // 9:41:30，下课前 3 分 30 秒。
    clock.value = DateTime.utc(2026, 9, 25, 1, 41, 30);
    await tester.pumpAndSettle();
    expect((strip.evaluate().length, _remaining(tester), find.text('后下课').evaluate().length), (1, '3分30秒', 1));
    expect(display.classNowCollapsed.value, isTrue, reason: '自动展开与再收起都不改记下的选择');
    expect(tester.takeException(), isNull);
  });

  // 11-27 用户截图「大学体育…」：条里「课名 · 教室」放不下时滚动播放（人工决策见 theme 的 campus_marquee.dart），放得下照旧两段。
  testWidgets('此刻条放不下「课名 · 教室」时停 3 秒后整段滚动，放得下照旧两段不滚', (tester) async {
    final display = DisplaySettings.memory();
    addTearDown(display.dispose);
    await display.setClassNowCollapsed(true);
    final whole = find.text('星期5的课 · 教室');
    // 校园时间 7:50：离开课 10 分钟；标准字号放得下。
    await _mountWithClock(tester, DateTime.utc(2026, 9, 24, 23, 50), display: display);
    expect((find.text(' · 教室').evaluate().length, whole.evaluate().length), (1, 0));
    await tester.pumpWidget(const SizedBox());
    // 两倍字号放不下：原文两份首尾接上，停 3 秒后往左滚。
    await _mountWithClock(tester, DateTime.utc(2026, 9, 24, 23, 50), display: display, textScaler: const TextScaler.linear(2));
    expect((find.text(' · 教室').evaluate().length, whole.evaluate().length), (0, 2));
    final viewport = find.descendant(of: find.byType(CampusMarquee), matching: find.byType(SingleChildScrollView));
    double offset() => tester.widget<SingleChildScrollView>(viewport).controller!.offset;
    expect(offset(), 0);
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(milliseconds: 500));
    expect(offset(), greaterThan(0));
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  // 11-26 用户截图：条里「49秒 后上课」的「秒」比「后上课」低（数字连单位按基线、整组被大数字撑高后和「后上课」各自居中）。
  testWidgets('此刻条右边：数字、单位与「后上课」同一条基线，「后上课」与课名按行中线对齐（分钟、秒级与上课中都是）', (tester) async {
    final display = DisplaySettings.memory();
    addTearDown(display.dispose);
    await display.setClassNowCollapsed(true);
    // 照段落的参数复排一份取第一行的基线（布局之外不能问 RenderBox 的基线）。
    double baseline(Element element) {
      final paragraph = element.renderObject! as RenderParagraph;
      final painter = TextPainter(text: paragraph.text, textDirection: paragraph.textDirection, textScaler: paragraph.textScaler, strutStyle: paragraph.strutStyle, textHeightBehavior: paragraph.textHeightBehavior)..layout();
      final line = painter.computeLineMetrics().first.baseline;
      painter.dispose();
      return paragraph.localToGlobal(Offset(0, line)).dy;
    }
    void expectAligned(String suffix, String reason) {
      final remaining = find.byKey(const ValueKey('class-now-remaining'));
      final strip = find.ancestor(of: remaining, matching: find.byType(CampusSurface));
      final after = find.descendant(of: strip, matching: find.text(suffix));
      final parts = find.descendant(of: remaining, matching: find.byType(RichText)).evaluate().toList();
      expect(parts.length, greaterThan(1), reason: reason);
      expect([for (final part in parts) baseline(part)], everyElement(closeTo(baseline(after.evaluate().single), .01)), reason: '$reason：同一条基线');
      expect(tester.getCenter(after).dy, closeTo(tester.getCenter(find.descendant(of: strip, matching: find.text('星期5的课'))).dy, .01), reason: '$reason：与课名按中线对齐');
    }
    // 校园时间 7:50：离开课 10 分钟。
    final clock = await _mountWithClock(tester, DateTime.utc(2026, 9, 24, 23, 50), display: display);
    expectAligned('后上课', '分钟倒数');
    // 7:59:11：秒级倒数会自动展开一次，点一下收回条。
    clock.value = DateTime.utc(2026, 9, 24, 23, 59, 11);
    await tester.pumpAndSettle();
    await tester.tap(find.text('下一节 · '));
    await tester.pumpAndSettle();
    expect(_remaining(tester), '49秒');
    expectAligned('后上课', '秒级倒数');
    clock.value = DateTime.utc(2026, 9, 25, 0, 20);
    await tester.pumpAndSettle();
    expectAligned('后下课', '上课中');
    expect(tester.takeException(), isNull);
  });

  testWidgets('到点换状态：卡片高度平滑收起，旧内容先淡出、新内容后淡入不叠影；减少动画时直接到位', (tester) async {
    for (final reduced in [false, true]) {
      // 校园时间 9:44，最后一节课还剩 1 分钟；拨到 9:46 课上完。
      final clock = ValueNotifier(DateTime.utc(2026, 9, 25, 1, 44));
      addTearDown(clock.dispose);
      await tester.binding.setSurfaceSize(const Size(390, 850));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: MediaQuery(
        data: MediaQueryData(size: const Size(390, 850), disableAnimations: reduced),
        child: Scaffold(body: LiveClock.fixed(clock, child: TodayPage(key: ValueKey(reduced), gateway: _Gateway(), now: () => clock.value))),
      )));
      await tester.pumpAndSettle();
      // 今天页只有此刻卡用 AnimatedSize。
      double height() => tester.getSize(find.byType(AnimatedSize)).height;
      final before = reduced ? 0.0 : height();
      clock.value = DateTime.utc(2026, 9, 25, 1, 46);
      await tester.pump();
      if (reduced) {
        expect(find.text('上课中\u00A0· '), findsNothing);
        expect(find.text('今天的课上完了'), findsOneWidget);
        continue;
      }
      await tester.pump(const Duration(milliseconds: 90));
      double opacity(String text) => tester.widget<FadeTransition>(find.ancestor(of: find.text(text), matching: find.byType(FadeTransition)).first).opacity.value;
      // 前半段只有旧内容在淡出，新内容还没出现，两段文字不同时可见。
      expect(opacity('上课中\u00A0· '), inExclusiveRange(0, 1));
      expect(opacity('今天的课上完了'), 0);
      final middle = height();
      await tester.pump(const Duration(milliseconds: 180));
      expect(opacity('今天的课上完了'), greaterThan(0));
      await tester.pumpAndSettle();
      expect(find.text('上课中\u00A0· '), findsNothing);
      final after = height();
      expect(after, lessThan(before));
      expect(middle, lessThan(before));
      expect(middle, greaterThan(after));
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('看别的日子时“今天”胶囊不压最后一节课：底栏占位下静止时末卡在胶囊之上', (tester) async {
    // 底部留白模拟悬浮底栏的占位（各页的底部安全区）。
    await _mount(tester, _Gateway(periods: 12), size: const Size(390, 580), bottomPadding: 100);
    await _swipeDate(tester, '2026-09-25', 100);
    expect(_date('2026-09-26'), findsOneWidget);
    final last = find.byWidgetPredicate((widget) => widget.key is ValueKey<String> && (widget.key! as ValueKey<String>).value.startsWith('course-card-') && (widget.key! as ValueKey<String>).value.contains(':11-12'));
    expect(tester.getRect(last).bottom, lessThanOrEqualTo(tester.getRect(find.byKey(const ValueKey('today-reset'))).top));
    expect(tester.takeException(), isNull);
  });

  testWidgets('日期同栏且不再创建独立切日胶囊，预览不提交', (tester) async {
    await _mount(tester, _Gateway());
    expect(tester.getCenter(_date('2026-09-25')).dy, closeTo(tester.getCenter(find.byTooltip('同步')).dy, 1), reason: '日期和顶栏的圆钮同一行');
    final gesture = await tester.startGesture(tester.getCenter(_date('2026-09-25')));
    await gesture.moveBy(const Offset(0, -24)); await tester.pump();
    await gesture.moveBy(const Offset(0, -40)); await tester.pump();
    expect(_frame('2026-09-26'), findsOneWidget);
    expect(_offset(tester, '2026-09-25'), lessThan(0));
    expect(_offset(tester, '2026-09-26'), greaterThan(0));
    expect(find.byKey(const ValueKey('today-pull-next-shape')), findsNothing);
    expect(find.byKey(const ValueKey('today-pull-previous-shape')), findsNothing);
    await gesture.cancel();await tester.pumpAndSettle();
    expect(_frame('2026-09-26'), findsNothing);
    expect(_date('2026-09-25'), findsOneWidget);
  });

  for (final configuration in [(size: const Size(390, 850), scale: 1.0), (size: const Size(320, 640), scale: 1.4), (size: const Size(740, 420), scale: 1.0)]) {
    testWidgets('交接不重排原课程，取消恢复位置 ${configuration.size} ${configuration.scale}', (tester) async {
      await _mount(tester, _Gateway(), size: configuration.size, scale: configuration.scale);
      final cards = find.descendant(of: _frame('2026-09-25'), matching: find.byType(CourseDayCards));
      final before = tester.getSize(cards);final element = tester.element(cards);
      final gesture = await tester.startGesture(tester.getCenter(_date('2026-09-25')));
      await gesture.moveBy(const Offset(0, 24)); await tester.pump();
      await gesture.moveBy(const Offset(0, 40)); await tester.pump();
      expect(identical(tester.element(cards), element), isTrue);
      expect(tester.getSize(cards), before);
      expect(_offset(tester, '2026-09-25'), greaterThan(0));
      expect(_offset(tester, '2026-09-24'), lessThan(0));
      await gesture.cancel();await tester.pumpAndSettle();
      expect(_offset(tester, '2026-09-25'), 0);expect(_frame('2026-09-24'), findsNothing);expect(tester.takeException(),isNull);
    });
  }

  testWidgets('拖动达到阈值后进入后台，恢复与松手不提交旧手势', (tester) async {
    await _mount(tester, _Gateway());
    final gesture = await tester.startGesture(tester.getCenter(_date('2026-09-25')));
    await gesture.moveBy(const Offset(0, -24));
    await gesture.moveBy(const Offset(0, -80));
    await tester.pump(); await tester.pump(const Duration(milliseconds: 80));
    expect(_frame('2026-09-26'), findsOneWidget);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    await gesture.up(); await tester.pumpAndSettle();
    expect(_date('2026-09-25'), findsOneWidget);
    expect(find.byKey(const ValueKey('today-pull-next-shape')), findsNothing);
    expect(find.byKey(const ValueKey('today-pull-previous-shape')), findsNothing);
  });

  testWidgets('窄屏大字号与减少动画可操作，不溢出', (tester) async {
    await _mount(
      tester,
      _Gateway(),
      reduced: true,
      scale: 1.4,
      size: const Size(320, 640),
    );
    await _swipeDate(tester, '2026-09-25', 100);
    expect(_date('2026-09-26'), findsOneWidget);
    expect(find.byType(CourseDayCards), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('today-reset')));
    await tester.pump();
    expect(_date('2026-09-25'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final date in ['2026-09-30', '2026-12-31', '2028-02-28']) {
    testWidgets('$date连续日期跨月年和闰日', (tester) async {
      final instant = parseIsoDate(date).add(const Duration(hours: 4));
      final gateway = _Gateway(
        start: formatIsoDate(instant.subtract(const Duration(days: 7))),
      );
      await _mount(tester, gateway, now: () => instant);
      await _swipeDate(tester, date, 100);
      final next = formatIsoDate(instant.add(const Duration(days: 1)));
      expect(_date(next), findsOneWidget);
      expect(gateway.network, 0);
    });
  }

  // [人工决策-2026-12-09 23:09:51] 今天页顶栏显示周次，长按激活罗盘：下半圆滑转切换日程/周课表，上半圆滑转切换周次。
  testWidgets('长按顶栏激活罗盘：单指下滑右转切周课表并持久化、上滑旋转切周次、死区松手留驻交互与取消', (tester) async {
    final display = DisplaySettings.memory();
    addTearDown(display.dispose);
    await _mountWithClock(tester, _initial, display: display);
    expect(find.text('9月25日 周五'), findsOneWidget);
    expect(find.text('第4周'), findsOneWidget);
    expect(find.byType(CourseDayCards), findsOneWidget);
    expect(find.byType(ScheduleWeekGrid), findsNothing);

    // 1. 单指长按激活罗盘：上方悬浮读数 HUD 位于罗盘之上不挡视线，罗盘居中远离顶边；直接向下右划切到垂直周课表并持久化。
    final origin = tester.getCenter(_date('2026-09-25'));
    var gesture = await tester.startGesture(origin);
    await tester.pump(const Duration(milliseconds: 420));
    expect(find.byKey(const ValueKey('today-compass-dial')), findsOneWidget);
    expect(find.byKey(const ValueKey('today-compass-hud')), findsOneWidget);
    final hudRect = tester.getRect(find.byKey(const ValueKey('today-compass-hud')));
    final initialDialRect = tester.getRect(find.byKey(const ValueKey('today-compass-dial')));
    expect(hudRect.bottom, lessThan(initialDialRect.top), reason: '悬浮读数 HUD 固定在罗盘上方，不与手指操作区重叠');
    expect(initialDialRect.top, greaterThan(origin.dy + 120), reason: '罗盘处于屏幕中段，远离顶部状态栏防断触');
    expect(campusOverlayDepth.value, 1);
    await gesture.moveTo(origin + const Offset(48, 72));
    await tester.pump();
    expect(find.byKey(const ValueKey('today-compass-title')), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(const ValueKey('today-compass-title'))).data, '周课表');
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('today-compass-dial')), findsNothing);
    expect(campusOverlayDepth.value, 0);
    expect(display.todayScheduleMode.value, 'week');
    expect(find.byType(ScheduleWeekGrid), findsOneWidget);
    expect(find.byType(CourseDayCards), findsNothing);

    // 周课表里点击一门课弹出只读详情（无编辑入口）。
    await tester.tap(find.textContaining('星期5的课').first);
    await tester.pumpAndSettle();
    expect(find.text('上课时段'), findsOneWidget);
    expect(find.text('编辑课程'), findsNothing);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();

    // 2. 长按顶栏水平向左划（无需向上顶到顶部边缘）→ 切到第 1 周，松手生效并出现回今天胶囊。
    final origin2 = tester.getCenter(_date('2026-09-25'));
    gesture = await tester.startGesture(origin2);
    await tester.pump(const Duration(milliseconds: 420));
    await gesture.moveTo(origin2 + const Offset(-90, 4));
    await tester.pump();
    expect(tester.widget<Text>(find.byKey(const ValueKey('today-compass-title'))).data, '第1周');
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.textContaining('第1周'), findsWidgets);
    expect(find.byKey(const ValueKey('today-reset')), findsOneWidget);

    // 点回今天回到第 4 周的今天。
    await tester.tap(find.byKey(const ValueKey('today-reset')));
    await tester.pumpAndSettle();
    expect(_date('2026-09-25'), findsOneWidget);
    expect(find.text('第4周'), findsOneWidget);

    // 3. 周课表下点星期表头切到同周另一天（周二 9月22日）。
    await tester.tap(find.text('22'));
    await tester.pumpAndSettle();
    expect(_date('2026-09-22'), findsOneWidget);

    // 4. 长按后系统边缘触发 PointerCancel（模拟断触）：罗盘不卡死、自动切入居中留驻态，可继续旋转滑出圆环选周并生效。
    final originCancel = tester.getCenter(_date('2026-09-22'));
    gesture = await tester.startGesture(originCancel);
    await tester.pump(const Duration(milliseconds: 420));
    await gesture.cancel();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('today-compass-dial')), findsOneWidget);
    final liveDialRect = tester.getRect(find.byKey(const ValueKey('today-compass-dial')));
    // 从罗盘上半圆起手并滑出圆环外（大半径细腻控周）仍不断触，切到第 1 周。
    final pan = await tester.startGesture(liveDialRect.center + Offset(0, -liveDialRect.height * .32));
    await pan.moveTo(liveDialRect.center + Offset(-liveDialRect.width * .68, -20));
    await tester.pump();
    expect(tester.widget<Text>(find.byKey(const ValueKey('today-compass-title'))).data, '第1周');
    await pan.up();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('today-compass-dial')), findsNothing);
    expect(find.textContaining('第1周'), findsWidgets);

    // 5. 长按后在中心死区直接松手 → 罗盘留驻打开，再在下半圆左扇区点选切回日程卡片。
    final origin3 = tester.getCenter(_date('2026-09-01'));
    gesture = await tester.startGesture(origin3);
    await tester.pump(const Duration(milliseconds: 420));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('today-compass-dial')), findsOneWidget);
    final dialRect = tester.getRect(find.byKey(const ValueKey('today-compass-dial')));
    await tester.tapAt(dialRect.center + Offset(-dialRect.width * .26, dialRect.height * .26));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('today-compass-dial')), findsNothing);
    expect(display.todayScheduleMode.value, 'daily');
    expect(find.byType(CourseDayCards), findsOneWidget);

    // 6. 长按划出又退回中心死区松手 → 取消关闭、不改模式和周次。
    final origin4 = tester.getCenter(_date('2026-09-01'));
    gesture = await tester.startGesture(origin4);
    await tester.pump(const Duration(milliseconds: 420));
    await gesture.moveTo(origin4 + const Offset(50, 70));
    await tester.pump();
    await gesture.moveTo(origin4);
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('today-compass-dial')), findsNothing);
    expect(display.todayScheduleMode.value, 'daily');
    expect(_date('2026-09-01'), findsOneWidget);

    // 7. 罗盘打开状态下页面被卸载（模拟切账号/重建路由）：deactivate 不在 build 期触发通知异常，且遮罩层计数归零。
    final origin5 = tester.getCenter(_date('2026-09-01'));
    gesture = await tester.startGesture(origin5);
    await tester.pump(const Duration(milliseconds: 420));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('today-compass-dial')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    expect(campusOverlayDepth.value, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('读屏自定义动作可不依赖手势切换周课表与上下周', (tester) async {
    final display = DisplaySettings.memory();
    addTearDown(display.dispose);
    await _mountWithClock(tester, _initial, display: display);
    final semantics = tester.widget<Semantics>(_date('2026-09-25'));
    final actions = semantics.properties.customSemanticsActions!;
    final switchAction = actions.entries.firstWhere((e) => e.key.label == '切换到周课表').value;
    switchAction();
    await tester.pumpAndSettle();
    expect(display.todayScheduleMode.value, 'week');
    expect(find.byType(ScheduleWeekGrid), findsOneWidget);
    final nextWeek = tester.widget<Semantics>(_date('2026-09-25')).properties.customSemanticsActions!.entries.firstWhere((e) => e.key.label == '下一周').value;
    nextWeek();
    await tester.pumpAndSettle();
    expect(find.textContaining('第5周'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('P2-2 开学日非周一时，第一周日期栏展示开学日前日期但不可点击，不会切入范围外空白页', (tester) async {
    final display = DisplaySettings.memory();
    addTearDown(display.dispose);
    await display.setTodayScheduleMode('week');
    // _Gateway 默认开学日 2026-09-01 为周二，第 1 周网格周一为 2026-08-31（早于开学日）。
    final week1Tuesday = DateTime.utc(2026, 9, 1, 2, 0);
    await _mountWithClock(
      tester,
      week1Tuesday,
      display: display,
    );
    expect(find.byType(ScheduleWeekGrid), findsOneWidget);
    expect(find.text('31'), findsOneWidget);

    // 点击开学日前的周一 31：保持在第 1 周周课表，不进入「这天不在已知课表范围内」空白页。
    await tester.tap(find.text('31'));
    await tester.pumpAndSettle();
    expect(find.byType(ScheduleWeekGrid), findsOneWidget);
    expect(find.text('这天不在已知课表范围内'), findsNothing);
    expect(_date('2026-09-01'), findsOneWidget);

    // 点击范围内的周三 2026-09-02：正常切换选中日期。
    await tester.tap(find.bySemanticsLabel('2026-09-02 周三'));
    await tester.pumpAndSettle();
    expect(_date('2026-09-02'), findsOneWidget);
    expect(find.byType(ScheduleWeekGrid), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
