import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/application/campus_reminders.dart';
import 'package:superxd/domain/period_spans.dart';
import 'package:superxd/page/reminder_dialog.dart';
import 'package:superxd/page/calendar_export.dart';
import 'package:superxd/page/share_target_sheet.dart';
import 'package:superxd/domain/share_card.dart';
import 'package:superxd/social/social_service.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/campus_segmented.dart';
import 'package:superxd/theme/campus_smart_reach.dart';
import 'package:superxd/theme/native_glass.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/domain/campus_gateway.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/schedule_store.dart';
import 'package:superxd/domain/week.dart';
import 'package:superxd/page/course_cards.dart';
import 'package:superxd/page/date_rail.dart';
import 'package:superxd/page/schedule_calendar.dart';
import 'package:superxd/page/schedule_editor_page.dart';
import 'package:superxd/page/term_start_dialog.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/glass_panel.dart';
import 'package:superxd/domain/campus_log.dart';

enum ScheduleRange { day, term, year }

// 学期视图的左侧月份周次栏（界面页按 semesterRailFits 算推荐字号的上限，text_size_range.dart；textScaler 给了就按那个字号量，width 是课表页宽）。
// [人工决策-2026-10-28 00:18:15] 左侧栏收窄到刚好放得下最宽的一项（用户要求，取代固定的 112×字号）：按两位数周次「第88周」与四位数日期「88/88」
// 在当前字号、字体与粗体文本下量（月份与「本周」都比它们短），左右各留 12 的内边距（同 _tile）；同样的屏宽与字号下更多手机保留竖栏，最宽仍不超过屏宽的 34%。
double semesterRailWidth(BuildContext context, double width, {TextScaler? textScaler}) => math.min(
  24 + math.max(campusTextWidth(context, '第88周', style: const TextStyle(fontSize: 14), textScaler: textScaler), campusTextWidth(context, '88/88', style: const TextStyle(fontSize: 14), textScaler: textScaler)).ceilToDouble(),
  width * .34,
);

// [人工决策-2026-10-27 20:11:01] 窄屏、大字号下左边的月份周次栏会把课程卡挤得放不下「时刻列 + 课名」（用户 360dp 真机截图：课名一两个字一行）：
// 栏改成卡片上方的一行横条，结构同竖栏（点月份展开各周、所看的那周选中并滚到中间），卡片吃满整宽、保留时刻列（用户从两种实物中选定，
// 未选「保留左侧栏、卡片把时刻挪到内容第一行」）。放得下的标准是卡片内容区能并排时刻列与六个课名字（同 course_cards.dart 的三栏判断），放得下照旧竖栏。
// 页面左右各留 16、栏与卡片间隔 12。
bool semesterRailFits(BuildContext context, double width, {TextScaler? textScaler}) =>
    courseCardColumnsFit(context, width - 32 - semesterRailWidth(context, width, textScaler: textScaler) - 12, textScaler: textScaler);

// 课表顶栏放得下「今天」胶囊的标准：除标题外固定占 160（返回 48、两个圆钮 44 与间距），胶囊是图标 24、间距 8 与左右内边距 28 再加文字，
// 剩下的写得下标题；放不下时「今天」只留图标。界面页按它算推荐字号的上限（text_size_range.dart），textScaler 给了就按那个字号量。
bool scheduleTitleFits(BuildContext context, double width, {String title = '课表', TextScaler? textScaler}) =>
    width - 160 - (campusTextWidth(context, '今天', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w500), textScaler: textScaler) + 60) >= campusTextWidth(context, title, style: Theme.of(context).textTheme.titleLarge, textScaler: textScaler);

class ScheduleSelection {
  const ScheduleSelection({required this.range, required this.year, required this.date, this.month, this.week, this.detailKey});
  final ScheduleRange range;
  final String year;
  final String date;
  final int? month;
  final int? week;
  final String? detailKey;
  bool get yearOverview => range == ScheduleRange.year;
  bool get showRail => range == ScheduleRange.term;
  ScheduleSelection copy({ScheduleRange? range, String? year, String? date, int? month, int? week, String? detailKey, bool clearDetail = false, bool clearDrill = false}) => ScheduleSelection(
    range: range ?? this.range, year: year ?? this.year, date: date ?? this.date,
    month: clearDrill ? null : month ?? this.month, week: clearDrill ? null : week ?? this.week,
    detailKey: clearDetail ? null : detailKey ?? this.detailKey,
  );
}

// [人工决策-2026-12-05 14:02:06] 课表视图状态随当前会话代次暂存内存（见 AcademicHost）：同一账号会话内离开再进直接原位恢复，切换账号自动清空。
class ScheduleViewMemory {
  String? termKey;
  ScheduleSelection? selection;
}

class SchedulePage extends StatefulWidget {
  const SchedulePage({super.key, required this.gateway, this.reminders, this.openCalendar = openCalendarFile, this.social, this.onSync, this.memory});
  final CampusGateway gateway;
  // 「去同步」：回到今天页打开同步范围并预选这一学年（人工决策见 today_page.dart 的 TodaySyncRequest）；为空时只提示去今天页。
  final void Function(String? year)? onSync;
  // 为空时不显示“分享给好友”（未接入私信的环境）。
  final SocialService? social;
  // 为空时不显示课前提醒入口（测试与未接入提醒的环境）。
  final CampusReminders? reminders;
  final CalendarOpener openCalendar;
  final ScheduleViewMemory? memory;
  @override
  State<SchedulePage> createState() => _SchedulePageState();
}

class _SchedulePageState extends State<SchedulePage> with SingleTickerProviderStateMixin {
  List<TermRef> _terms = [];
  TermRef? _term;
  String? _start;
  List<BellPeriod> _bells = [];
  List<CourseRecord> _courses = [];
  final Map<String, List<PeriodSpan>> _byDay = {};
  late ScheduleSelection _selection = ScheduleSelection(range: ScheduleRange.day, year: '', date: campusToday());
  PageController? _pager;
  String? _first;
  String? _last;
  int _request = 0;
  int _recenterRequest = 0;
  int _weekCount = 1;
  bool _loading = true;
  bool _refreshingCurrent = false;
  bool _editingStart = false;
  bool _knownSchedule = false;
  String? _revisionId;
  Widget? _outgoingDay;
  late final _dayTransition = AnimationController(vsync: CampusFirstFrameVsync(this), duration: const Duration(milliseconds: 250), value: 1);
  late final _dayCurve = CurvedAnimation(parent: _dayTransition, curve: Curves.easeInOutCubic);

  @override
  void initState() {
    super.initState();
    _dayTransition.addStatusListener((status) { if (status == AnimationStatus.completed && mounted && _outgoingDay != null) setState(() => _outgoingDay = null); });
    _hydrateWarm();
    if (_loading) {
      _load();
    } else {
      // 热缓存已同步首帧直出：把本地 SQLite 核对延后到 360ms 推入转场落定后，避免冷推入课表途中与动画抢主线程。
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        await waitForCampusRouteSettle(context);
        if (mounted) await _load();
      });
    }
  }
  @override
  void dispose() {
    _remember();
    _pager?.dispose();
    _dayCurve.dispose();
    _dayTransition.dispose();
    _stripScroll.dispose();
    super.dispose();
  }

  void _remember() {
    final memory = widget.memory;
    if (memory == null || _term == null) return;
    memory.termKey = _term!.key;
    memory.selection = _selection.copy(clearDetail: true);
  }

  void _hydrateWarm() {
    final terms = widget.gateway.peekTerms();
    if (terms == null || terms.isEmpty) return;
    final savedTermKey = widget.memory?.termKey;
    final term = (savedTermKey == null ? null : terms.where((item) => item.key == savedTermKey).firstOrNull) ?? terms.first;
    final schedule = widget.gateway.peekSchedule(ScheduleScope.term(term));
    final bells = widget.gateway.peekBells(term);
    if (schedule == null || bells == null) return;
    _terms = terms;
    _term = term;
    _courses = schedule.courses;
    _knownSchedule = schedule.revisionId != null;
    _revisionId = schedule.revisionId;
    _start = schedule.termStartDate;
    _bells = bells.periods;
    final saved = widget.memory?.selection;
    if (saved != null && savedTermKey == term.key) {
      _selection = saved.copy(year: saved.year.isEmpty ? term.xn : saved.year, clearDetail: true);
      _rebuildCalendar();
      if (_selection.showRail && _selection.month == null) _selection = _drilled(_selection);
    } else {
      _selection = _selection.copy(year: term.xn, date: campusToday(), clearDrill: true, clearDetail: true);
      _rebuildCalendar();
      _selection = _drilled(_selection);
    }
    _loading = false;
  }

  Future<void> _load() async {
    try {
      final listed = await widget.gateway.listTerms();
      if (!mounted) return;
      if (!listed.ok || listed.data?.isNotEmpty != true) {
        setState(() => _loading = false);
        if (listed.ok) {
          await _offerSync('还没有同步课表');
        } else {
          await _notice(listed.error?.message ?? '课表读取失败');
        }
        return;
      }
      _terms = listed.data!;
      final savedTermKey = widget.memory?.termKey;
      final target = (savedTermKey == null ? null : _terms.where((item) => item.key == savedTermKey).firstOrNull) ?? _terms.first;
      final saved = savedTermKey == target.key ? widget.memory?.selection : null;
      await _loadTerm(target, date: saved?.date ?? campusToday(), restored: saved);
    } catch (error, stack) {
      campusLog('[Schedule] action=load errorType=${error.runtimeType}\n$stack');
      if (mounted) { setState(() => _loading = false); await _notice('读取本地课表失败'); }
    }
  }

  Future<void> _loadTerm(TermRef term, {String? date, ScheduleSelection? restored}) async {
    final request = ++_request;
    final hadHydrated = !_loading && _term?.key == term.key;
    if (!hadHydrated) {
      setState(() { _refreshingCurrent = _term?.key == term.key; _loading = true; });
    }
    try {
      final full = await widget.gateway.readSchedule(ScheduleScope.term(term));
      final bells = await widget.gateway.readBells(term);
      if (!mounted || request != _request) return;
      if (!full.ok || full.data == null) { setState(() => _loading = false); await _notice(full.error?.message ?? '课表读取失败'); return; }
      final nextBells = bells.data?.periods ?? const <BellPeriod>[];
      final sameData = hadHydrated &&
          _knownSchedule == (full.data!.revisionId != null) &&
          _revisionId == full.data!.revisionId &&
          _start == full.data!.termStartDate &&
          _sameCourses(_courses, full.data!.courses) &&
          _sameBells(_bells, nextBells);
      if (sameData) {
        if (_selection.showRail && _selection.month == null) {
          setState(() => _selection = _drilled(_selection));
        }
        _remember();
        if (!bells.ok) await _notice(bells.error?.message ?? '作息读取失败');
        return;
      }
      _term = term;
      _courses = full.data!.courses;
      _knownSchedule = full.data!.revisionId != null;
      _revisionId = full.data!.revisionId;
      _start = full.data!.termStartDate;
      _bells = nextBells;
      if (restored != null) {
        _selection = restored.copy(year: restored.year.isEmpty ? term.xn : restored.year, date: date ?? restored.date, clearDetail: true);
        _rebuildCalendar();
        if (_selection.showRail && _selection.month == null) _selection = _drilled(_selection);
      } else {
        _selection = _selection.copy(year: term.xn, date: date ?? _selection.date, clearDrill: true, clearDetail: true);
        _rebuildCalendar();
        _selection = _drilled(_selection);
      }
      _remember();
      setState(() => _loading = false);
      if (!bells.ok) await _notice(bells.error?.message ?? '作息读取失败');
    } catch (error, stack) {
      campusLog('[Schedule] action=load_term errorType=${error.runtimeType}\n$stack');
      if (mounted && request == _request) { setState(() => _loading = false); await _notice('课表读取失败'); }
    }
  }

  void _rebuildCalendar() {
    _byDay.clear();
    _weekCount = maxCourseWeek(_courses);
    final old = _pager;
    _pager = null;
    _first = _start;
    _last = _start == null ? null : weekRange(_start!, _weekCount).end;
    if (_first != null && _last != null) {
      var selected = _selection.date;
      if (selected.compareTo(_first!) < 0 || selected.compareTo(_last!) > 0) selected = _first!;
      _selection = _selection.copy(date: selected, clearDetail: true);
      _pager = PageController(initialPage: _indexOf(selected));
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => old?.dispose());
  }

  int _indexOf(String date) => parseIsoDate(date).difference(parseIsoDate(_first!)).inDays;
  String _dateAt(int index) => formatIsoDate(parseIsoDate(_first!).add(Duration(days: index)));
  List<PeriodSpan> _spans(String date) {
    final saved = _byDay[date];
    if (saved != null) return saved;
    final courses = visibleCourses(_courses, ScheduleScope.day(term: _term!, date: date, termStartDate: _start!));
    if (_byDay.length >= 5) _byDay.remove(_byDay.keys.first);
    return _byDay[date] = List.unmodifiable(periodSpans(courses, bells: _bells, termLastPeriod: maxCoursePeriod(_courses)));
  }

  void _selectDate(String date, {bool fromSwipe = false}) {
    if (_first == null || _last == null || date.compareTo(_first!) < 0 || date.compareTo(_last!) > 0) return;
    final week = weekIndex(_start!, date);
    if (date != _selection.date && !fromSwipe && !MediaQuery.disableAnimationsOf(context)) {
      _outgoingDay = IgnorePointer(child: CourseDayCards(key: ValueKey('outgoing-${_selection.date}'), spans: _spans(_selection.date), bells: _bells, date: _selection.date, bottomInset: 16 + MediaQuery.paddingOf(context).bottom));
      _dayTransition.forward(from: 0);
    }
    setState(() => _selection = _selection.copy(date: date, month: parseIsoDate(mondayOf(date)).month, week: week, clearDetail: true));
    _remember();
    // 显式目标一次提交，绝不经过中间月份。手势页自身移动，不反向驱动controller。
    if (!fromSwipe) {
      if (_pager?.hasClients == true) {
        _pager!.jumpToPage(_indexOf(date));
      } else {
        final old = _pager;
        _pager = PageController(initialPage: _indexOf(date));
        WidgetsBinding.instance.addPostFrameCallback((_) => old?.dispose());
      }
    }
  }

  void _selectRange(ScheduleRange range) {
    if (range == _selection.range) return;
    setState(() => _selection = _drilled(_selection.copy(
      range: range,
      year: range == ScheduleRange.year && _selection.year.isEmpty ? (_term?.xn ?? '') : null,
      clearDetail: true,
      clearDrill: true,
    )));
    _remember();
  }

  // [人工决策-2026-10-19 17:55:48] 学期视图一打开就展开所看日期的月份、选中那一周，本周的周次卡写「本周」；天视图标题旁写第几周（用户选定，
  // 同超级课表、WakeUp 把周次放在最显眼处）。自动展开的这一层不算钻取：返回键照常离开，不先收起它。
  int _monthOf(String date) => parseIsoDate(mondayOf(date)).month;
  ScheduleSelection _drilled(ScheduleSelection selection) => selection.range != ScheduleRange.term || _start == null
      ? selection
      : selection.copy(month: _monthOf(selection.date), week: weekIndex(_start!, selection.date));
  bool get _atHomeDrill => _start != null && _selection.month == _monthOf(_selection.date) && (_selection.week == null || _selection.week == weekIndex(_start!, _selection.date));
  int? get _shownWeek => _start == null || _first == null || _selection.date.compareTo(_first!) < 0 || _selection.date.compareTo(_last!) > 0 ? null : weekIndex(_start!, _selection.date);

  // [人工决策-2026-12-09 23:09:51] 从学年总览点进某个学期后，分段控件同步切换到「学期」与实际展示视图一致，不再停在「学年」。
  Future<void> _openTerm(TermRef term) async {
    final sameTerm = _term?.key == term.key;
    setState(() {
      final next = _selection.copy(range: ScheduleRange.term, year: term.xn, clearDrill: true, clearDetail: true);
      _selection = sameTerm ? _drilled(next) : next;
    });
    _remember();
    await _loadTerm(term);
  }

  Future<void> _today() async {
    if (_terms.isEmpty) return;
    if (_term?.key != _terms.first.key) await _loadTerm(_terms.first, date: campusToday());
    if (!mounted) return;
    if (_start == null) { await _notice('请先设置当前学期的开学日。'); return; }
    final date = campusToday();
    if (date.compareTo(_first!) < 0 || date.compareTo(_last!) > 0) { await _notice('今天不在课表的教学日期内'); return; }
    setState(() {
      if (_selection.range == ScheduleRange.year) {
        _selection = _selection.copy(range: ScheduleRange.term, clearDetail: true);
      }
      _recenterRequest++;
    });
    _selectDate(date);
  }

  Future<void> _editStart() async {
    final term = _term;
    if (term == null || _loading || _editingStart) return;
    _editingStart = true;
    try {
      final saved = await editTermStart(context, widget.gateway, term, _start);
      if (!mounted || saved == null || _term?.key != term.key) return;
      ++_request;
      _start = saved;
      _selection = _selection.copy(clearDrill: true, clearDetail: true);
      _rebuildCalendar();
      setState(() {});
    } finally {
      _editingStart = false;
    }
  }

  Future<void> _manage({CourseRecord? course, CourseMeeting? slot}) async {
    final term = _term;
    if (term == null || _loading) return;
    final selection = _selection;
    var editorChanged = false;
    final popped = await Navigator.push<bool>(context, CampusPageRoute(name: 'ScheduleEditorPage', builder: (context) => ScheduleEditorPage(
      gateway: widget.gateway, term: term, courseId: course == null ? null : courseKey(course), slot: slot,
      selectedWeek: _start == null ? null : weekIndex(_start!, _selection.date),
      onChanged: () => editorChanged = true,
    )));
    if (!mounted || (!editorChanged && popped != true)) return;
    await _loadTerm(term, date: selection.date);
    if (!mounted) return;
    final selectedDate = _selection.date;
    setState(() => _selection = selection.copy(date: selectedDate, clearDetail: true,
      clearDrill: selectedDate != selection.date || selection.week != null && selection.week! > _weekCount));
    _remember();
    if (selectedDate != selection.date) await _notice('已切换到课表的有效日期');
  }

  // [人工决策-2026-09-29 01:01:28] 无课时段预填当天星期与节次，周次仅本周，扩大周次须用户在时段里自选；可新增或安排已有课程，仅课表页，今天页保持只读。
  CourseMeeting _slot(String date, PeriodSpan span) => CourseMeeting(weekday: weekdayOf(date), periodStart: span.start, periodEnd: span.end, place: '', weeks: [weekIndex(_start!, date)]);

  Future<void> _arrange(String date, PeriodSpan span) async {
    final chosen = await showCampusDialog<CourseRecord>(context: context, builder: (context) => CampusGlassDialog(
      title: const Text('安排已有课程'),
      options: [for (final course in _courses) SimpleDialogOption(onPressed: () => Navigator.pop(context, course), child: DotSeparatedText(course.teacherName.isEmpty ? course.courseName : '${course.courseName} · ${course.teacherName}'))],
    ));
    if (mounted && chosen != null) await _manage(course: chosen, slot: _slot(date, span));
  }

  bool get _canPop => _selection.detailKey == null && (_selection.range != ScheduleRange.term || _selection.month == null || _atHomeDrill);
  void _back() {
    if (_selection.detailKey != null) { setState(() => _selection = _selection.copy(clearDetail: true)); return; }
    if (_selection.range == ScheduleRange.term && _selection.month != null && !_atHomeDrill) { setState(() => _selection = _drilled(_selection.copy(clearDrill: true))); return; }
    context.pop();
  }

  Future<void> _notice(String text) async {
    if (mounted) await showCampusNotice(context, text);
  }

  // 没同步时给去处：能回今天页同步的给「去同步」（预选这一学年），否则只说明去哪同步。
  Future<void> _offerSync(String title, {String? year}) async {
    final onSync = widget.onSync;
    if (onSync == null) {
      await _notice('$title，请在今天页同步。');
      return;
    }
    if (await showCampusConfirm(context, title: title, message: '回到今天页同步${year == null ? '' : '这一学年'}？', action: '去同步') && mounted) onSync(year);
  }

  Future<void> _more(BuildContext anchor) async {
    final action = await showCampusMenu<String>(anchor, items: [
      if (_term != null) const CampusMenuItem(value: 'start', label: '开学日', icon: CampusIcons.termStart),
      if (widget.reminders != null) const CampusMenuItem(value: 'reminder', label: '课前提醒', icon: CampusIcons.reminder),
      if (campusOhos && campusOhosApiVersion >= 18)
        const CampusMenuItem(value: 'widget', label: '添加课表桌面卡片', icon: CampusIcons.today),
      if (campusOhos && _term != null) const CampusMenuItem(value: 'syncCalendar', label: '写入系统日历', icon: CampusIcons.reminder),
      if (_term != null) const CampusMenuItem(value: 'export', label: '导出到日历', icon: CampusIcons.exportCalendar),
      if (campusOhos && _term != null) const CampusMenuItem(value: 'shareCalendar', label: '分享日历文件', icon: CampusIcons.share),
      if (_term != null && widget.social != null) const CampusMenuItem(value: 'share', label: '分享给好友', icon: CampusIcons.share),
    ]);
    if (!mounted) return;
    switch (action) {
      case 'start':
        await _editStart();
      case 'reminder':
        await showReminderSettings(context, gateway: widget.gateway, reminders: widget.reminders!);
      case 'widget':
        final opened = await CampusOhosWidget.openFormManager();
        if (!opened && mounted) showCampusToast(context, '请长按桌面图标添加今日课表卡片');
      case 'syncCalendar' || 'export' || 'shareCalendar' when !_knownSchedule:
        await _offerSync('这个学期还没有同步', year: _term?.xn);
      case 'syncCalendar':
        await syncTermToOhosCalendar(context, term: _term!, termStartDate: _start, bells: _bells, courses: _courses,
          fallbackOpen: widget.openCalendar);
      case 'export' || 'shareCalendar':
        await exportTermCalendar(context, term: _term!, termStartDate: _start, bells: _bells, courses: _courses,
          open: action == 'shareCalendar' ? (name, content) => shareCalendarFile(context, name, content) : widget.openCalendar);
      case 'share' when !_knownSchedule:
        await _offerSync('这个学期还没有同步', year: _term?.xn);
      // 分享当前所看学期的课表快照（含开学日与作息）：好友可查看、对比，确认后也能导入自己的课表（见 schedule_import.dart）。
      case 'share':
        await showShareSheet(context, social: widget.social!, card: ScheduleShare(term: _term!, termStartDate: _start, courses: _courses, bells: _bells));
    }
  }

  // 顶栏入口始终可用。鸿蒙仅在离开今天后额外提供单手入口。
  bool get _showReturn {
    if (!campusOhos || _terms.isEmpty || _selection.yearOverview || _first == null || _last == null) return false;
    final today = campusToday();
    return _selection.date != today &&
        (_term?.key != _terms.first.key || (today.compareTo(_first!) >= 0 && today.compareTo(_last!) <= 0));
  }

  Widget _withReturnButton(Widget content) {
    if (!campusOhos) return content;
    return Stack(fit: StackFit.expand, children: [
      content,
      if (_showReturn) Padding(
        padding: EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, MediaQuery.paddingOf(context).bottom + CampusGap.large),
        child: CampusSmartReachAnchor(
          child: CampusToastAnchor(child: CampusChrome(child: TextButton.icon(
            onPressed: _loading ? null : _today,
            icon: const CampusIcon(CampusIcons.jumpToday),
            label: const Text('回到今天'),
          ))),
        ),
      ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final motion = MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 300);
    return PopScope(canPop: _canPop, onPopInvokedWithResult: (didPop, _) { if (!didPop) _back(); }, child: CampusBackground(child: Scaffold(
      backgroundColor: Colors.transparent,
      // 滚动区一直铺到屏幕底边（同 iOS 列表滚到 Home 指示条下面），底部安全区留在各列表的末尾，不在指示条上方截成一条直线。
      body: SafeArea(bottom: false, top: false, child: Column(children: [
        // 返回图标对齐 16、标题从 56 起，同 AppBar（见 campus_theme.dart 的顶栏人工决策）。
        // 至少 56 高、标题放不下时按实际的高长，不按字号倍数放大（同 section_pages.dart 的 SectionTitleBar）。
        CampusTopBar(child: ConstrainedBox(constraints: const BoxConstraints(minHeight: 56), child: LayoutBuilder(builder: (context, constraints) {
          final years = _selection.yearOverview && _selection.year.isNotEmpty ? '${_selection.year}–${int.parse(_selection.year)+1}' : null;
          final titleStyle = Theme.of(context).textTheme.titleLarge;
          // 窄屏、大字号下标题放不下时「今天」只留图标（同右边两个圆钮），不把「课表」挤折行、不截掉第几周。
          final compact = !scheduleTitleFits(context, constraints.maxWidth, title: years ?? '课表');
          return Padding(padding: const EdgeInsets.symmetric(vertical: 4), child: Row(children: [
          const SizedBox(width: 4),
          IconButton(tooltip: '返回', onPressed: _back, icon: const CampusIcon(CampusIcons.back)),
          const SizedBox(width: 4),
          Expanded(child: years != null
              ? Text(years, maxLines: 2, style: titleStyle)
              : _titleWithWeek(context)),
          // [人工决策-2026-10-04 16:08:17] 课表顶栏只留“今天”胶囊与“管理课程”“⋯”玻璃圆按钮，开学日移入⋯菜单；用户实测确认。
          // 标题栏只留高频操作（同 iOS、鸿蒙标题栏）：“今天”是带图标的胶囊；每学期只设一次的开学日收进⋯菜单，空课表时页面里仍有“设置开学日”。
          compact
              ? CampusGlassCircleButton(label: '今天', size: 44, onPressed: _loading ? null : _today, icon: const CampusIcon(CampusIcons.jumpToday))
              : TextButton.icon(onPressed: _loading ? null : _today, icon: const CampusIcon(CampusIcons.jumpToday), label: const Text('今天')),
          const SizedBox(width: 4),
          CampusGlassCircleButton(label: '管理课程', size: 44, onPressed: _term == null || _loading ? null : _manage, icon: const CampusIcon(CampusIcons.manageSchedule)),
          const SizedBox(width: 4),
          Builder(builder: (anchor) => CampusGlassCircleButton(label: '更多操作', size: 44, onPressed: _loading || _term == null && widget.reminders == null ? null : () => _more(anchor), icon: const CampusIcon(CampusIcons.manage))),
          const SizedBox(width: 8),
          ]));
        }))),
        Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: CampusSegmented<ScheduleRange>(
          values: ScheduleRange.values, selected: _selection.range, onSelected: _selectRange,
          label: (range) => switch (range) { ScheduleRange.day => '天', ScheduleRange.term => '学期', ScheduleRange.year => '学年' },
        )),
        // 日期栏从不因钻取/范围改变被销毁。只在更换学期时替换其日期集合。
        SizedBox(height: DateRail.heightOf(context), child: _first == null || _last == null
            ? Center(child: Text(_term?.label ?? '课表', style: const TextStyle(fontSize: 14)))
            : DateRail(first: _first!, last: _last!, selected: _selection.date, recenterRequest: _recenterRequest, onSelect: _selectDate)),
        if (_loading && _refreshingCurrent) const CampusLoading(label: '正在更新课表', inline: true),
        Expanded(child: _withReturnButton(_loading && !_refreshingCurrent ? const Center(child: CampusLoading(label: '正在读取课表')) : AnimatedSwitcher(
          duration: motion,
          switchInCurve: Curves.easeOutCubic,
          switchOutCurve: Curves.easeInCubic,
          child: _selection.yearOverview
              ? RepaintBoundary(key: const ValueKey('years'), child: _years())
              : RepaintBoundary(key: ValueKey(_contentKey), child: _content(scale, motion)),
        ))),
      ])),
    )));
  }

  // 标题旁写第几周；窄屏、大字号下并排放不下时换到标题下面一行，不截成「第5」。
  // 并排时 18 号的「课表」与 14 号的「第5周」按行中线对齐（以前按基线，小一号的整体偏下约 1.5dp，11-26 同此刻条一起查出）。
  Widget _titleWithWeek(BuildContext context) {
    final title = Text('课表', maxLines: 1, style: Theme.of(context).textTheme.titleLarge);
    final week = _shownWeek;
    if (week == null || _loading) return title;
    final style = TextStyle(fontSize: 14, color: CampusPalette.of(context).onSurfaceVariant);
    final label = Text('第$week周', maxLines: 1, softWrap: false, style: style);
    return LayoutBuilder(builder: (context, constraints) {
      final fits = campusTextWidth(context, '课表', style: Theme.of(context).textTheme.titleLarge) + 8 + campusTextWidth(context, '第$week周', style: style) <= constraints.maxWidth;
      return fits
          ? Row(children: [title, const SizedBox(width: 8), label])
          : Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [title, label]);
    });
  }

  String get _contentKey => !_knownSchedule ? 'not-synced' : _start == null ? 'start' : 'calendar-body';

  Widget _years() {
    final years = _terms.map((term) => term.xn).toSet().toList()..sort();
    final index = years.indexOf(_selection.year);
    return CampusScrollFade(child: ListView(padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.paddingOf(context).bottom), children: [
      Row(children: [
        TextButton.icon(onPressed: index <= 0 ? null : () => setState(() => _selection = _selection.copy(year: years[index-1])), icon: const CampusIcon(CampusIcons.previous), label: const Text('上一年')),
        const Spacer(),
        // 图标在右，方向与文字一致。
        TextButton.icon(iconAlignment: IconAlignment.end, onPressed: index < 0 || index >= years.length-1 ? null : () => setState(() => _selection = _selection.copy(year: years[index+1])), icon: const CampusIcon(CampusIcons.next), label: const Text('下一年')),
      ]),
      const SizedBox(height: 4),
      // 学期卡同服务页入口：当前在看的学期高亮，正文色加右箭头，一眼看出可点进去。
      for (final term in _terms.where((term) => term.xn == _selection.year)) Padding(padding: const EdgeInsets.only(bottom: CampusGap.medium), child: Builder(builder: (context) {
        final active = term.key == _term?.key;
        final palette = CampusPalette.of(context);
        return CampusSurface(
          selected: active,
          onTap: () => _openTerm(term), padding: const EdgeInsets.all(20),
          child: Row(children: [
            Expanded(child: DotSeparatedText(term.label.isEmpty ? term.key : term.label, style: TextStyle(fontSize: CampusFontSize.body, color: active ? palette.primary : palette.onSurface))),
            CampusIcon(CampusIcons.next, color: active ? palette.primary : palette.onSurfaceVariant),
          ]),
        );
      })),
    ]));
  }

  Widget _content(double scale, Duration motion) {
    // 没同步的学期原地给下一步：回今天页同步这一学年（以前是只弹提示的按钮，提示又让人自己去今天页）。
    if (!_knownSchedule) {
      return Center(key: const ValueKey('not-synced'), child: Column(mainAxisSize: MainAxisSize.min, children: [
        const Text('这个学期还没有同步'),
        const SizedBox(height: 12),
        FilledButton.icon(style: campusProminent, onPressed: () => widget.onSync == null ? _notice('请在今天页同步这个学年。') : widget.onSync!(_term?.xn), icon: const CampusIcon(CampusIcons.sync), label: const Text('去同步')),
      ]));
    }
    if (_start == null) return Center(key: const ValueKey('start'), child: FilledButton.icon(style: campusProminent, onPressed: _editStart, icon: const CampusIcon(CampusIcons.termStart), label: const Text('设置开学日')));
    final showRail = _selection.showRail;
    // 各列表末尾留出底部安全区与 16 的边距：列表铺到屏幕底边，最后一项能滚到 Home 指示条上方。
    final bottom = CampusGap.large + MediaQuery.paddingOf(context).bottom +
        (_showReturn ? math.max(kMinInteractiveDimension, scale * kMinInteractiveDimension) + CampusGap.small : 0);
    return LayoutBuilder(key: const ValueKey('calendar-body'), builder: (context, constraints) {
      // 左侧栏多宽、放不放得下见 semesterRailWidth 与 semesterRailFits（两条 [人工决策] 在那里）；用横条还是左侧栏只看屏宽与字号。
      final railWidth = semesterRailWidth(context, constraints.maxWidth);
      final strip = !courseCardColumnsFit(context, constraints.maxWidth - 32 - railWidth - 12);
      final cards = CampusScrollFade(child: Stack(children: [
          FadeTransition(opacity: _dayCurve, child: PageView.builder(
          key: ValueKey('days-${_term!.key}-$_start'), controller: _pager,
          itemCount: _indexOf(_last!) + 1,
          onPageChanged: (index) { final date = _dateAt(index); if (date != _selection.date) _selectDate(date, fromSwipe: true); },
          itemBuilder: (context, index) {
            final date = _dateAt(index);
            return CourseDayCards(key: ValueKey(date), spans: _spans(date), bells: _bells, date: date, bottomInset: bottom,
              detailKey: date == _selection.date ? _selection.detailKey : null,
              onDetail: (key) => setState(() => _selection = _selection.copy(detailKey: key, clearDetail: key == null)),
              onEdit: (course) => _manage(course: course),
              // 单击有课卡看只读详情（同今天页），详情里可直接进编辑；长按照旧展开（人工决策见 course_cards.dart）。
              onOpen: (span) {
                HapticFeedback.selectionClick();
                showCourseDetail(context, span: span, courses: _courses, bells: _bells, onEdit: () => _manage(course: span.course!));
              },
              onCreate: (span) => _manage(slot: _slot(date, span)),
              onArrange: _courses.isEmpty ? null : (span) => _arrange(date, span),
            );
          },
        )),
          if (_outgoingDay != null) Positioned.fill(child: FadeTransition(opacity: ReverseAnimation(_dayCurve), child: _outgoingDay)),
        ]));
      // 横条同左侧栏一样跟着天、学期视图展开收起（以前直接出现、消失）：高度过渡，横条贴着顶边被收进去，下面的课程卡跟着移动；
      // 收起时留 16，同左侧栏版的顶边距。横条露出的高度按展开进度从 0 到整条，收起后整个藏住（以前按留下的 16 裁，
      // 横条上内边距只有 12，天视图里日期栏下面露出一排格子的顶边，10-31 用户 iPhone 截图）。
      if (strip) {
        final stripHeight = 12 + 44 * scale + 12;
        return Column(children: [
          TweenAnimationBuilder<double>(tween: Tween(end: showRail ? 1 : 0), duration: motion, curve: Curves.easeInOutCubic,
            child: RepaintBoundary(child: OverflowBox(alignment: Alignment.topCenter, minHeight: stripHeight, maxHeight: stripHeight, child: IgnorePointer(ignoring: !showRail, child: Padding(padding: const EdgeInsets.symmetric(vertical: 12), child: _monthStrip())))),
            builder: (context, shown, child) => SizedBox(height: 16 + (stripHeight - 16) * shown,
              child: Align(alignment: Alignment.topCenter, child: ClipRect(child: SizedBox(height: stripHeight * shown, child: child))))),
          Expanded(child: Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: cards)),
        ]);
      }
      return Padding(padding: const EdgeInsets.fromLTRB(16, 16, 16, 0), child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _RailSlot(
          open: showRail,
          duration: motion,
          builder: (context, shown, child) => child == null
              ? const SizedBox.shrink()
              : Padding(
                  padding: EdgeInsets.only(right: 12 * shown),
                  child: SizedBox(width: railWidth * shown, child: child),
                ),
          childBuilder: () => ClipRect(child: OverflowBox(alignment: Alignment.topLeft, minWidth: railWidth, maxWidth: railWidth, child: IgnorePointer(ignoring: !showRail, child: RepaintBoundary(child: CampusScrollFade(child: _months(scale, constraints.maxHeight, bottom)))))),
        ),
        Expanded(child: cards),
      ]));
    });
  }

  // 横条版的月份周次栏：同竖栏的结构（点月份展开这个月的各周、所看的那周选中），每项一行，打开时把选中的周滚进可见区。
  // 过渡同竖栏（以前是硬切）：点月份时这个月的各周横向展开、收起；选了别的周滑到中间；第一次排出横条时直接放到位。
  // 点了右边的月份时，左边原来展开的那个月收起会把点的这个月往左挤，挤出屏幕的就停在左边缘（本来就看得见不动）。
  // 跨月时滑动与展开收起同时开始、一起走完（11-01 用户：以前等展开完再另滑一段，中间停一下影响体验），见 _stripReveal。
  // 选中的周要等它那个月展开、格子建出来才滚得过去（天视图里各周收着）：所以按「建出来了、还没滚过」判断，收起后再展开会重新滚过去。
  // 每个月份、每一周各用一把固定的键找格子：以前一把键跟着选中项挪，行里新旧两项之间那段被拆掉重建，
  // 一侧的各周展开或收起没有过渡（10-31 用户 iPhone 上切月份没过渡）。
  final _stripMonthTiles = <int, GlobalKey>{};
  final _stripWeeks = <int, GlobalKey>{};
  final _stripWeekRows = <int, GlobalKey<_ExpandState>>{};
  final _stripScroll = _StripScroll();
  int? _stripShown;
  int? _stripMonth;
  bool _stripBuilt = false;
  Widget _monthStrip() {
    final months = monthsOfTerm(_start!, _weekCount);
    final thisWeek = weekIndex(_start!, campusToday());
    final motion = MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 300);
    // 横条第一次建出来时各周不做展开动画，直接放到位；之后月份变了，滑动跟着展开收起一起走。
    final built = _stripBuilt;
    _stripBuilt = true;
    final expanding = built && _stripMonth != _selection.month;
    _stripMonth = _selection.month;
    final week = _selection.week, month = _selection.month;
    final weekBuilt = week != null && month != null && weeksOfMonth(_start!, _weekCount, month).contains(week);
    if (weekBuilt && _stripShown != week) {
      _stripShown = week;
      WidgetsBinding.instance.addPostFrameCallback((_) => _stripReveal(_stripWeeks[week], built ? motion : Duration.zero, alignment: .5));
    } else if (expanding && month != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _stripReveal(_stripMonthTiles[month], motion, onlyIfBefore: true));
    }
    if (!weekBuilt) _stripShown = null;
    // 全部建出来（每学期不过十来项），选中的周才能滚进可见区；按需建的列表里离得远的项还没建。
    return SingleChildScrollView(scrollDirection: Axis.horizontal, controller: _stripScroll, padding: const EdgeInsets.symmetric(horizontal: 16), child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final month in months) ...[
        Padding(key: _stripMonthTiles.putIfAbsent(month, GlobalKey.new), padding: const EdgeInsets.only(right: 8), child: _tile('$month月', month == _selection.month, () => setState(() {
          _selection = month == _selection.month ? _selection.copy(clearDrill: true) : _selection.copy(month: month, clearDetail: true);
        }), minHeight: 0)),
        _Expand(key: _stripWeekRows.putIfAbsent(month, GlobalKey.new), open: month == _selection.month, axis: Axis.horizontal, duration: motion, child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          for (final week in weeksOfMonth(_start!, _weekCount, month)) Padding(
            key: _stripWeeks.putIfAbsent(week, GlobalKey.new),
            padding: const EdgeInsets.only(right: 8),
            child: _tile('${weekRailLabel(_start!, week).replaceAll('\n', ' ')}${week == thisWeek ? ' · 本周' : ''}', week == _selection.week, () => _selectDate(dayInWeek(termStartDate: _start!, week: week, today: campusToday())), minHeight: 0),
          ),
        ])),
      ],
    ]));
  }

  // 横条滑到要看的格子（alignment 0 是左边缘、.5 是正中；onlyIfBefore 只在它会落到左边缘外时才滑），在月份变了那一帧画完后调用。
  // 跨月时各段 _Expand 刚开始展开收起、各周已按整宽排好：终点按排完的位置算（排在目标前面的各段会把它挪动「终宽 − 现宽」），
  // 滑动不另起动画，由横条每次排版时按展开收起走到哪儿放到起点与终点之间的同一比例（_StripScroll），同一帧、同一条曲线，一起走完。
  void _stripReveal(GlobalKey? key, Duration duration, {double alignment = 0, bool onlyIfBefore = false}) {
    final target = key?.currentContext?.findRenderObject();
    if (target is! RenderBox || !target.attached || !_stripScroll.hasClients) return;
    final position = _stripScroll.position;
    // 目标属于横条那一行的哪一项（月份格子或某段各周），排在这一项前面的才算：按行里的先后判断，不按横坐标，
    // 刚开始展开的那段宽还是 0，里面的格子画在后面几项的位置上（11-01 模拟器上往左点回所看那周的月，把后面月份的收起也算了进去，没滑）。
    final line = _stripMonthTiles.values.first.currentContext?.findRenderObject()?.parent;
    if (line is! RenderFlex) return;
    RenderObject item = target;
    while (item.parent != line) {
      final parent = item.parent;
      if (parent == null) return;
      item = parent;
    }
    final preceding = <RenderObject>{};
    for (RenderBox? child = line.firstChild; child != null && child != item; child = line.childAfter(child)) {
      preceding.add(child);
    }
    var before = 0.0, total = 0.0;
    _ExpandState? moving;
    for (final row in _stripWeekRows.values) {
      final segment = row.currentState, box = row.currentContext?.findRenderObject();
      if (segment == null || box is! RenderBox) continue;
      final change = (segment.widget.open ? segment.contentWidth : 0) - box.size.width;
      total += change;
      // 跟着走的那一段要还在动（展开收起都同一时长同一曲线、同一帧开始，取哪段都一样）。
      if (change.abs() > .5 && segment.factor != (segment.widget.open ? 1 : 0)) moving ??= segment;
      if (preceding.contains(box)) before += change;
    }
    final to = RenderAbstractViewport.of(target).getOffsetToReveal(target, alignment).offset + before;
    if (onlyIfBefore && to >= position.pixels) return;
    if (duration > Duration.zero && moving != null) {
      // 终点夹进排完后的可滚范围（横条的滚动内容整块的宽加上各段的「终宽 − 现宽」），不然半途撞到边就停，比展开先走完。
      final content = line.parent! as RenderBox;
      _stripScroll.follow(to.clamp(position.minScrollExtent, math.max(position.minScrollExtent, content.size.width + total - position.viewportDimension)), moving);
    } else if (duration > Duration.zero) {
      position.animateTo(to.clamp(position.minScrollExtent, position.maxScrollExtent), duration: duration, curve: Curves.easeInOutCubic);
    } else {
      position.jumpTo(to.clamp(position.minScrollExtent, position.maxScrollExtent));
    }
  }

  Widget _months(double scale, double availableHeight, double bottom) {
    final months = monthsOfTerm(_start!, _weekCount);
    final gap = (availableHeight / 90).clamp(6.0, 12.0);
    final motion = MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 300);
    final thisWeek = weekIndex(_start!, campusToday());
    return ListView(padding: EdgeInsets.only(bottom: bottom), children: [for (final month in months) ...[
      Padding(padding: EdgeInsets.only(bottom: gap), child: _tile('$month月', month == _selection.month, () => setState(() {
        _selection = month == _selection.month ? _selection.copy(clearDrill: true) : _selection.copy(month: month, clearDetail: true);
      }), minHeight: 48 * scale)),
      _Expand(open: month == _selection.month, axis: Axis.vertical, duration: motion, child: Column(children: [
        for (final week in weeksOfMonth(_start!, _weekCount, month)) Padding(padding: EdgeInsets.only(bottom: gap), child: _tile('${weekRailLabel(_start!, week)}${week == thisWeek ? '\n本周' : ''}', week == _selection.week, () => _selectDate(dayInWeek(termStartDate: _start!, week: week, today: campusToday())), minHeight: 64 * scale)),
      ])),
    ]]);
  }

  Widget _tile(String label, bool selected, VoidCallback tap, {required double minHeight}) => Material(
    color: selected ? CampusPalette.of(context).surfaceSelected : CampusPalette.of(context).surface,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: BorderSide(color: selected ? CampusPalette.of(context).primary : CampusPalette.of(context).outlineSubtle)),
    child: InkWell(borderRadius: BorderRadius.circular(16), onTap: tap, child: ConstrainedBox(constraints: BoxConstraints(minHeight: minHeight), child: Padding(padding: const EdgeInsets.all(12), child: Align(alignment: Alignment.centerLeft, child: Text(label, style: TextStyle(fontSize: 14, color: selected ? CampusPalette.of(context).primary : CampusPalette.of(context).onSurfaceVariant)))))),
  );
}

// 月份下的各周展开收起（横条横向、竖栏纵向），同 Flutter ExpansionTile 的做法：自己持有动画，裁剪框按进度从 0 长到整段；
// 收起时各周照旧画着、跟着空位一起被裁掉收拢，收完才从树上拿掉（11-01 用户要求：以前用 AnimatedSize，一换子项各周就没了、只剩空位在收；
// 时长为 0 的 AnimatedSize 还会在自己的布局里报错）。减少动画时直接换；字号变了各周跟着重排，不另做动画。
class _Expand extends StatefulWidget {
  const _Expand({super.key, required this.open, required this.axis, required this.duration, required this.child});
  final bool open;
  final Axis axis;
  final Duration duration;
  final Widget child;

  @override
  State<_Expand> createState() => _ExpandState();
}

class _ExpandState extends State<_Expand> with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(vsync: CampusFirstFrameVsync(this), duration: widget.duration, value: widget.open ? 1 : 0);
  late final _factor = CurvedAnimation(parent: _controller, curve: Curves.easeInOutCubic);
  final _content = GlobalKey();

  // 此刻展开了多少（0 收起、1 展开），横条的滑动按它跟着走（_StripScroll，排版当中也能读）。
  double get factor => _factor.value;

  // 各周排开的整宽，横条算滑动终点用；收着时为 0，只在排版之外读。
  double get contentWidth => (_content.currentContext?.findRenderObject() as RenderBox?)?.size.width ?? 0;

  @override
  void didUpdateWidget(_Expand oldWidget) {
    super.didUpdateWidget(oldWidget);
    _controller.duration = widget.duration;
    if (widget.open != oldWidget.open) widget.open ? _controller.forward() : _controller.reverse();
  }

  @override
  void dispose() {
    _factor.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _factor,
    child: KeyedSubtree(key: _content, child: widget.child),
    builder: (context, child) => _controller.isDismissed
        ? const SizedBox.shrink()
        : ClipRect(child: Align(
            alignment: widget.axis == Axis.horizontal ? Alignment.centerLeft : Alignment.topCenter,
            widthFactor: widget.axis == Axis.horizontal ? _factor.value : null,
            heightFactor: widget.axis == Axis.vertical ? _factor.value : null,
            child: child,
          )),
  );
}

// 横条的滚动：跨月时滑动跟着各段展开收起走。follow 之后，横条每次排版报内容尺寸时，按跟着的那一段 _Expand 走到哪儿，
// 把滚动位置放到起点与终点之间的同一比例（夹在此刻的可滚范围内），同一帧校正、不另起动画，所以不会慢一帧、也不会越界
// （同 theme 的 CampusAnchoredScrollController 的做法）。走完、手指按住拖动或代码另外滚动时放开。
class _StripScroll extends ScrollController {
  (double, double, _ExpandState, double, double)? _follow;

  void follow(double to, _ExpandState moving) => _follow = (position.pixels, to, moving, moving.factor, moving.widget.open ? 1 : 0);

  @override
  ScrollPosition createScrollPosition(ScrollPhysics physics, ScrollContext context, ScrollPosition? oldPosition) =>
      _StripScrollPosition(controller: this, physics: physics, context: context, initialPixels: initialScrollOffset, keepScrollOffset: keepScrollOffset, oldPosition: oldPosition, debugLabel: debugLabel);
}

class _StripScrollPosition extends ScrollPositionWithSingleContext {
  _StripScrollPosition({required this.controller, required super.physics, required super.context, super.initialPixels, super.keepScrollOffset, super.oldPosition, super.debugLabel});
  final _StripScroll controller;

  @override
  bool applyContentDimensions(double minScrollExtent, double maxScrollExtent) {
    if (controller._follow case (final from, final to, final moving, final begin, final end)?) {
      final progress = moving.mounted ? ((moving.factor - begin) / (end - begin)).clamp(0.0, 1.0) : 1.0;
      if (progress >= 1) controller._follow = null;
      // 先校正再交给父类记下新的可滚范围（横条是单子滚动区，不会为校正再排一次，跳过父类范围就停在旧值）。
      final corrected = (from + (to - from) * progress).clamp(minScrollExtent, maxScrollExtent);
      if (corrected != pixels) correctPixels(corrected);
    }
    return super.applyContentDimensions(minScrollExtent, maxScrollExtent);
  }

  @override
  void beginActivity(ScrollActivity? newActivity) {
    if (newActivity is HoldScrollActivity || newActivity is DragScrollActivity || newActivity is DrivenScrollActivity) controller._follow = null;
    super.beginActivity(newActivity);
  }

  @override
  void jumpTo(double value) {
    controller._follow = null;
    super.jumpTo(value);
  }
}

// 天视图收着时不构建月份周次栏与额外滚动遮罩，避免首次推入课表页在首帧多排整列月份卡片；展开与收起途中保持挂载并包独立重绘边界。
class _RailSlot extends StatefulWidget {
  const _RailSlot({required this.open, required this.duration, required this.builder, required this.childBuilder});
  final bool open;
  final Duration duration;
  final Widget Function(BuildContext context, double shown, Widget? child) builder;
  final Widget Function() childBuilder;

  @override
  State<_RailSlot> createState() => _RailSlotState();
}

class _RailSlotState extends State<_RailSlot> with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(vsync: CampusFirstFrameVsync(this), duration: widget.duration, value: widget.open ? 1 : 0);
  late final _curve = CurvedAnimation(parent: _controller, curve: Curves.easeInOutCubic);

  late bool _mountedChild = widget.open;

  @override
  void initState() {
    super.initState();
    _controller.addStatusListener((status) {
      final shouldMount = !status.isDismissed || widget.open;
      if (shouldMount != _mountedChild && mounted) setState(() => _mountedChild = shouldMount);
    });
  }

  @override
  void didUpdateWidget(_RailSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    _controller.duration = widget.duration;
    if (widget.open) _mountedChild = true;
    if (widget.open != oldWidget.open) {
      if (widget.duration == Duration.zero) {
        _controller.value = widget.open ? 1 : 0;
        _mountedChild = widget.open;
      } else {
        widget.open ? _controller.forward() : _controller.reverse();
      }
    }
  }

  @override
  void dispose() {
    _curve.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _curve,
    child: _mountedChild ? widget.childBuilder() : null,
    builder: (context, child) => widget.builder(context, _curve.value, child),
  );
}

bool _sameBells(List<BellPeriod> a, List<BellPeriod> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    final left = a[i], right = b[i];
    if (left.period != right.period ||
        left.dayPart != right.dayPart ||
        left.dayPartCode != right.dayPartCode ||
        left.start != right.start ||
        left.end != right.end) {
      return false;
    }
  }
  return true;
}

bool _sameCourses(List<CourseRecord> a, List<CourseRecord> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    final left = a[i], right = b[i];
    if (left.courseCode != right.courseCode ||
        left.sectionId != right.sectionId ||
        left.courseName != right.courseName ||
        left.teacherName != right.teacherName ||
        left.credit != right.credit ||
        left.localId != right.localId ||
        left.meetings.length != right.meetings.length) {
      return false;
    }
    for (var j = 0; j < left.meetings.length; j++) {
      final lm = left.meetings[j], rm = right.meetings[j];
      if (lm.weekday != rm.weekday ||
          lm.periodStart != rm.periodStart ||
          lm.periodEnd != rm.periodEnd ||
          lm.place != rm.place ||
          lm.parity != rm.parity ||
          lm.weeks.length != rm.weeks.length) {
        return false;
      }
      for (var k = 0; k < lm.weeks.length; k++) {
        if (lm.weeks[k] != rm.weeks[k]) return false;
      }
    }
  }
  return true;
}
