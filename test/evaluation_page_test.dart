import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/campus_gateway.dart';
import 'package:superxd/domain/evaluation.dart';
import 'package:superxd/domain/gateway_code.dart';
import 'package:superxd/page/academic_page.dart';
import 'package:superxd/page/evaluation_detail_page.dart';
import 'package:superxd/page/evaluation_page.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_theme.dart';

import 'fixture_campus_gateway.dart';
import 'form_layout_support.dart';
import 'page_fixture_support.dart';

class _EvalGateway extends FixtureCampusGateway implements EvaluationPort {
  _EvalGateway({this.supported = true})
      : super(readText: (name) async => pageFixtures()[name]!);

  final bool supported;
  List<EvaluationRound> rounds = const [];
  List<EvaluationCourse> courses = const [];
  Future<GatewayResult<List<EvaluationRound>>> Function()? onListRounds;
  Future<GatewayResult<List<EvaluationCourse>>> Function(EvaluationRound round)? onListCourses;
  Future<GatewayResult<EvaluationForm>> Function(EvaluationRound round, EvaluationCourse course)? onFetchForm;
  EvaluationForm Function(EvaluationCourse course)? formBuilder;
  Future<GatewayResult<EvaluationWriteOutcome>> Function(EvaluationForm form, EvaluationDraft draft, bool tempSave)? onSubmit;
  int submitCount = 0;
  int tempSaveCount = 0;
  int fetchFormCount = 0;
  final List<String> submittedCourseCodes = [];
  bool failRoundsOnce = false;

  @override
  bool get canEvaluate => supported;
  @override
  bool get evaluationBusy => false;

  @override
  Future<GatewayResult<List<EvaluationRound>>> listEvaluationRounds({EduCancelToken? cancel}) async {
    if (onListRounds != null) return onListRounds!();
    if (failRoundsOnce) {
      failRoundsOnce = false;
      return const GatewayResult(ok: false, source: 'edu', fetchedAt: '2026-12-28T00:00:00Z', error: GatewayError(code: 'NETWORK_FAILED', message: '无法连接教务系统'));
    }
    return GatewayResult(ok: true, source: 'edu', fetchedAt: '2026-12-28T00:00:00Z', data: rounds);
  }

  @override
  Future<GatewayResult<List<EvaluationCourse>>> listEvaluationCourses(EvaluationRound round, {EduCancelToken? cancel}) async {
    if (onListCourses != null) return onListCourses!(round);
    return GatewayResult(ok: true, source: 'edu', fetchedAt: '2026-12-28T00:00:00Z', data: courses);
  }

  @override
  Future<GatewayResult<EvaluationForm>> fetchEvaluationForm(EvaluationRound round, EvaluationCourse course, {EduCancelToken? cancel}) async {
    fetchFormCount++;
    if (onFetchForm != null) return onFetchForm!(round, course);
    return GatewayResult(ok: true, source: 'edu', fetchedAt: '2026-12-28T00:00:00Z', data: formBuilder?.call(course) ?? _sampleForm(round, course));
  }

  @override
  Future<GatewayResult<EvaluationWriteOutcome>> submitEvaluation(EvaluationForm form, EvaluationDraft draft, {bool tempSave = false, EduCancelToken? cancel}) async {
    if (tempSave) {
      tempSaveCount++;
    } else {
      submitCount++;
      submittedCourseCodes.add(form.course.courseCode);
    }
    if (onSubmit != null) return onSubmit!(form, draft, tempSave);
    return GatewayResult(
      ok: true,
      source: 'edu',
      fetchedAt: '2026-12-28T00:00:00Z',
      data: EvaluationWriteOutcome(status: EvaluationWriteStatus.confirmed, message: '操作成功!', tempSave: tempSave),
    );
  }
}

EvaluationRound _openRound({bool open = true, String start = '2026-12-25 00:00', String end = '2027-01-08 20:00', String code = '2026001', String label = '2026-2027学年第一学期学生评教'}) =>
    EvaluationRound(
      xn: '2026',
      xq: '0',
      roundCode: code,
      shortName: '学生评教',
      fullName: label,
      label: label,
      startTime: start,
      endTime: end,
      open: open,
      hasIndicator: true,
      hasQuestionnaire: true,
    );

EvaluationCourse _sampleCourse(
  String code,
  String name, {
  String teacher = '合成教师甲',
  bool evaluated = false,
  bool tempSaved = false,
  String scoreText = '',
}) => EvaluationCourse(
  roundCode: '2026001',
  xn: '2026',
  xq: '0',
  courseCode: code,
  displayCode: code,
  courseName: name,
  teacherId: 'T$code',
  teacherWorkNo: 'T$code',
  teacherName: teacher,
  classCode: 'CLS$code',
  credit: '2',
  categoryCode: '01',
  categoryName: '讲解',
  isLeadTeacher: '1',
  subjectCode: '20',
  templateCode: '001',
  evaluated: evaluated,
  tempSaved: tempSaved,
  scoreText: scoreText,
);

EvaluationForm _sampleForm(EvaluationRound round, EvaluationCourse course, {bool readOnly = false}) => EvaluationForm(
  round: round,
  course: course,
  zbTemplateCode: '001',
  wjTemplateCode: '003',
  readOnly: readOnly || course.evaluated,
  indicators: [
    EvaluationIndicator(
      index: 0,
      code: '0001',
      gradeCode: ' ',
      pjfs: '01',
      title: '教学态度认真，备课充分，讲解清晰有条理',
      inputName: 'sel_scorecj0',
      type: EvaluationIndicatorType.score,
      minScore: 0,
      maxScore: 5,
      initialScore: readOnly || course.evaluated || course.tempSaved ? 5 : null,
    ),
    EvaluationIndicator(
      index: 1,
      code: '0002',
      gradeCode: ' ',
      pjfs: '02',
      title: '注重课堂互动与思维启发',
      inputName: 'sel_score1',
      type: EvaluationIndicatorType.radio,
      minScore: 0,
      maxScore: 5,
      options: const [
        EvaluationOption(value: '5@0002@01', label: '优秀（5分）', gradeCode: '01', numericScore: 5, isTopGrade: true),
        EvaluationOption(value: '4@0002@02', label: '良好（4分）', gradeCode: '02', numericScore: 4),
      ],
      initialOptionValue: readOnly || course.evaluated || course.tempSaved ? '5@0002@01' : null,
    ),
  ],
  questions: [
    EvaluationQuestion(
      index: 0,
      code: '0011',
      title: '课程内容组织与整体满意度',
      type: EvaluationQuestionType.radio,
      required: true,
      inputName: 'radio0',
      options: const [
        EvaluationOption(value: '001', label: '5分', numericScore: 5, isTopGrade: true),
        EvaluationOption(value: '002', label: '4分', numericScore: 4),
        EvaluationOption(value: '003', label: '3分', numericScore: 3),
      ],
      initialSelected: readOnly || course.evaluated || course.tempSaved ? const {'001'} : const {},
    ),
    EvaluationQuestion(
      index: 1,
      code: '0012',
      title: '其他建议',
      type: EvaluationQuestionType.text,
      required: false,
      inputName: 'area1',
      maxLength: 200,
      initialText: readOnly || course.evaluated ? '讲授条理清楚' : '',
    ),
  ],
  hiddenFields: const [MapEntry('xn', '2026')],
  formReferer: '/pj',
);

Widget _app(Widget child, {ThemeData? theme, double scale = 1.0}) => MaterialApp(
  theme: theme ?? campusTheme(),
  builder: (context, inner) => MediaQuery(
    data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
    child: inner!,
  ),
  home: child,
);

void main() {
  testWidgets('学业页按 gateway.canEvaluate 精准显隐「教学评价」入口', (tester) async {
    final unsupported = _EvalGateway(supported: false);
    await tester.pumpWidget(_app(AcademicPage(gateway: unsupported)));
    await tester.pumpAndSettle();
    expect(find.text('课表'), findsOneWidget);
    expect(find.text('成绩'), findsOneWidget);
    expect(find.text('教学评价'), findsNothing);

    final supported = _EvalGateway(supported: true);
    await tester.pumpWidget(_app(AcademicPage(gateway: supported)));
    await tester.pumpAndSettle();
    expect(find.text('教学评价'), findsOneWidget);
  });

  testWidgets('列表页空态、未开始、首错重试与一键评教完整流（含暂存默认不选、二次确认与未确认锁定）', (tester) async {
    final gw = _EvalGateway(supported: true)..failRoundsOnce = true;
    await tester.pumpWidget(_app(EvaluationPage(gateway: gw, now: () => DateTime(2026, 12, 28))));
    await tester.pumpAndSettle();
    expect(find.text('无法连接教务系统'), findsOneWidget);

    // 首错重试 -> 空轮次。
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('还没有开放评教'), findsOneWidget);

    // 开放轮次 + 1 门普通待评 + 1 门已暂存 + 1 门已评。
    final c1 = _sampleCourse('C1', '高等数学（一）', teacher: '合成教师甲');
    final c2 = _sampleCourse('C2', '数据结构与算法设计', teacher: '合成教师乙', tempSaved: true);
    final c3 = _sampleCourse('C3', '大学物理实验', teacher: '合成教师丙', evaluated: true, scoreText: '98');
    gw
      ..rounds = [_openRound()]
      ..courses = [c1, c2, c3];
    await tester.tap(find.byTooltip('刷新'));
    await tester.pumpAndSettle();
    expect(find.text('待评'), findsOneWidget);
    expect(find.text('已评'), findsOneWidget);
    expect(find.text('已暂存'), findsOneWidget);
    expect(find.text('一键评教'), findsOneWidget);

    // 打开一键评教配置弹层：默认未选评分方式、已暂存课程默认不勾（仅勾选 1 / 2）。
    await tester.tap(find.text('一键评教'));
    await tester.pumpAndSettle();
    expect(find.text('先选评分方式'), findsOneWidget);
    expect(find.text('已选 1 / 2'), findsOneWidget);

    // 选择「满分」后出现「提交 1 门评价」，点击弹不可逆确认框。
    await tester.tap(find.text('满分'));
    await tester.pumpAndSettle();
    expect(find.text('提交 1 门评价'), findsOneWidget);
    await tester.tap(find.text('提交 1 门评价'));
    await tester.pumpAndSettle();
    expect(find.text('提交 1 门评价？'), findsOneWidget);

    // 取消确认返回弹层且选择仍在。
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('提交 1 门评价'), findsOneWidget);

    // 模拟未确认写入结果：验证底部切换为「刷新核对」，绝不出现重试。
    gw.onSubmit = (_, _, _) async => const GatewayResult(
      ok: true,
      source: 'edu',
      fetchedAt: '2026-12-28T00:00:00Z',
      data: EvaluationWriteOutcome(status: EvaluationWriteStatus.uncertain, message: '提交超时'),
    );
    await tester.tap(find.text('提交 1 门评价'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认提交'));
    await tester.pumpAndSettle();
    expect(find.text('未确认'), findsOneWidget);
    expect(find.text('请刷新核对'), findsOneWidget);
    expect(find.text('刷新核对'), findsOneWidget);
    expect(find.textContaining('重试'), findsNothing);
  });

  testWidgets('单门评价页快捷填分与撤销、暂存、提交确认与已评只读态', (tester) async {
    final gw = _EvalGateway(supported: true);
    final round = _openRound();
    final pending = _sampleCourse('C1', '软件工程实践', teacher: '合成教师甲');

    EvaluationDetailResult? popResult;
    await tester.pumpWidget(_app(
      Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: FilledButton(
              onPressed: () async {
                popResult = await Navigator.of(context).push<EvaluationDetailResult>(
                  MaterialPageRoute(builder: (_) => EvaluationDetailPage(gateway: gw, round: round, course: pending)),
                );
              },
              child: const Text('打开单门'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('打开单门'));
    await tester.pumpAndSettle();
    expect(find.text('评价课程'), findsOneWidget);
    // L1-4：空表单未聚焦即显示「/ 5」满分提示与「—」占位，不出现像 0 分的「0」。
    expect(find.text('/ 5'), findsOneWidget);
    expect(find.text('0'), findsNothing);
    expect(find.text('—'), findsNWidgets(2));

    // P2-7：非法两位小数整次输入被格式器拒绝，合法一位小数正常写入。
    final scoreField = find.byType(TextField).first;
    await tester.enterText(scoreField, '4.55');
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(scoreField).controller!.text, '');
    await tester.enterText(scoreField, '4.5');
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(scoreField).controller!.text, '4.5');
    await tester.enterText(scoreField, '');
    await tester.pumpAndSettle();

    // R1-05：单门文字题粘贴超长文本不得静默截断，保留原文且直接禁用暂存/提交按钮（零保存请求），快捷填分亦不清除超限提示。
    final textField = find.byType(TextField).last;
    await tester.ensureVisible(textField);
    await tester.pumpAndSettle();
    final over201 = '好' * 201;
    await tester.enterText(textField, over201);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(textField).controller!.text.length, 201);
    expect(find.text('不能超过 200 个字'), findsOneWidget);
    final tempBtnOver = tester.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, '暂存'));
    final submitBtnOver = tester.widget<FilledButton>(find.widgetWithText(FilledButton, '提交'));
    expect(tempBtnOver.onPressed, isNull);
    expect(submitBtnOver.onPressed, isNull);
    await tester.tap(find.text('暂存'), warnIfMissed: false);
    await tester.tap(find.text('提交'), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(gw.tempSaveCount, 0);
    expect(gw.submitCount, 0);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 600));
    await tester.pumpAndSettle();
    await tester.tap(find.text('满分'));
    await tester.pumpAndSettle();
    // 快捷填分后文字题超限仍阻止暂存与提交；先撤销快捷填分再清空超限文本回到空表状态。
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, '提交')).onPressed, isNull);
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(textField);
    await tester.pumpAndSettle();
    await tester.enterText(textField, '');
    await tester.pumpAndSettle();
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 600));
    await tester.pumpAndSettle();

    // 未填直接点提交 -> 阻断提交并滚动到首错。
    await tester.tap(find.text('提交'));
    await tester.pumpAndSettle();
    expect(gw.submitCount, 0);
    expect(find.text('还没填'), findsOneWidget);

    // 滚回顶部再点「满分」快捷填分 -> 总分立即变成 10，支持「撤销」回退。
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 300));
    await tester.pumpAndSettle();
    await tester.tap(find.text('满分'));
    await tester.pumpAndSettle();
    expect(find.text('10'), findsOneWidget);
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(find.text('—'), findsNWidgets(2));

    // 重新点「满分」-> 暂存成功留在本页。
    await tester.tap(find.text('满分'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('暂存'));
    await tester.pumpAndSettle();
    expect(gw.tempSaveCount, 1);
    expect(find.text('已暂存'), findsWidgets);

    // 点提交 -> 二次确认 -> 确认提交 -> 正常出栈并返回 submitted。
    await tester.tap(find.text('提交'));
    await tester.pumpAndSettle();
    expect(find.text('提交这门评价？'), findsOneWidget);
    await tester.tap(find.text('确认提交'));
    await tester.pumpAndSettle();
    expect(gw.submitCount, 1);
    expect(popResult?.courseStatus, EvaluationDetailCourseStatus.submitted);

    // 已评只读态：无快捷填分、无底栏按钮、直接显示文字结果与「已评」。
    final done = _sampleCourse('C2', '编译原理', teacher: '合成教师丁', evaluated: true);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(_app(EvaluationDetailPage(gateway: gw, round: round, course: done)));
    await tester.pumpAndSettle();
    expect(find.text('满分'), findsNothing);
    expect(find.text('暂存'), findsNothing);
    expect(find.text('提交'), findsNothing);
    expect(find.textContaining('已评'), findsOneWidget);
    expect(find.text('5 / 5'), findsOneWidget);
    expect(find.text('讲授条理清楚'), findsOneWidget);
  });

  testWidgets('L1-1/R1-06：系统返回保留已暂存与未确认保护，刷新失败仍锁定且两批连续提交不重发', (tester) async {
    final c1 = _sampleCourse('C1', '软件工程', teacher: '合成教师甲');
    final c2 = _sampleCourse('C2', '计算机网络', teacher: '合成教师乙');
    final gw = _EvalGateway(supported: true)
      ..rounds = [_openRound()]
      ..courses = [c1, c2];

    await tester.pumpWidget(_app(EvaluationPage(gateway: gw, now: () => DateTime(2026, 12, 28))));
    await tester.pumpAndSettle();

    // 1) 进 C1 暂存后走系统返回（handlePopRoute），即使父页刷新失败，C1 仍保持已暂存且一键评教默认不勾。
    await tester.tap(find.text('软件工程'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('满分'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('暂存'));
    await tester.pumpAndSettle();

    gw.failRoundsOnce = true;
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('已暂存'), findsOneWidget);

    await tester.tap(find.text('一键评教'));
    await tester.pumpAndSettle();
    expect(find.text('已选 1 / 2'), findsOneWidget);
    // 手动勾上 C1 触发覆盖提醒（P2-3）。
    await tester.tap(find.text('全选'));
    await tester.pumpAndSettle();
    expect(find.text('已选 2 / 2'), findsOneWidget);
    await tester.tap(find.text('满分'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('提交 2 门评价'));
    await tester.pumpAndSettle();
    expect(find.textContaining('将覆盖 1 门已暂存'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();

    // 2) 进 C2 触发未确认后走系统返回，父页刷新失败时 C2 仍标「未确认」、不可进入、不进批量、底栏「刷新核对」。
    gw.onSubmit = (_, _, _) async => const GatewayResult(
      ok: true,
      source: 'edu',
      fetchedAt: '2026-12-28T00:00:00Z',
      data: EvaluationWriteOutcome(status: EvaluationWriteStatus.uncertain, message: '提交超时'),
    );
    await tester.tap(find.text('计算机网络'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('满分'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('提交'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认提交'));
    await tester.pumpAndSettle();

    gw.failRoundsOnce = true;
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('未确认'), findsOneWidget);
    expect(find.text('刷新核对'), findsOneWidget);
    expect(find.text('一键评教'), findsNothing);
    // 尝试点击未确认行不会打开详情页。
    await tester.tap(find.text('计算机网络'));
    await tester.pumpAndSettle();
    expect(find.text('评价课程'), findsNothing);

    // 3) 刷新成功后恢复，测试两批连续提交（先只勾 C1 提交，再点一键评教仅剩 C2，绝不重复提交 C1）。
    gw.onSubmit = null;
    gw.submittedCourseCodes.clear();
    await tester.tap(find.text('刷新核对'));
    await tester.pumpAndSettle();
    expect(find.text('一键评教'), findsOneWidget);

    await tester.tap(find.text('一键评教'));
    await tester.pumpAndSettle();
    // 取消勾 C2，只提交 C1。
    final c2InSheet = find.text('计算机网络').last;
    await tester.ensureVisible(c2InSheet);
    await tester.pumpAndSettle();
    await tester.tap(c2InSheet);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('满分'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('满分'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('提交 1 门评价'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认提交'));
    await tester.pumpAndSettle();
    expect(gw.submittedCourseCodes, ['C1']);

    // 第二批点一键评教：C1 已排除，仅剩 C2（已选 1 / 1）。
    await tester.tap(find.text('一键评教'));
    await tester.pumpAndSettle();
    expect(find.text('已选 1 / 1'), findsOneWidget);
    await tester.tap(find.text('满分'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('提交 1 门评价'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认提交'));
    await tester.pumpAndSettle();
    expect(gw.submittedCourseCodes, ['C1', 'C2']);
  });

  testWidgets('L1-2/L1-3/R1-07/R1-13：未确认核对态与失败提示、截止未评不标已评、跨轮次原子刷新与 406 禁立即重试', (tester) async {
    final gw = _EvalGateway(supported: true);
    final openRound = _openRound();
    final pending = _sampleCourse('C1', '离散数学', teacher: '合成教师甲');

    // L1-2 + L1 R2-1：单门未确认锁定 -> 摘要常驻「未确认」、慢响应显示「核对中」防连点、失败提示保持锁定；
    // 核对先拉课程列表：若已评 -> 切换「已评」（绝不显示「暂不能评价」），返回 submitted；若未评 -> 解锁继续提交。
    gw.courses = [pending];
    gw.onSubmit = (_, _, _) async => const GatewayResult(
      ok: true,
      source: 'edu',
      fetchedAt: '2026-12-28T00:00:00Z',
      data: EvaluationWriteOutcome(status: EvaluationWriteStatus.uncertain, message: '提交超时'),
    );
    EvaluationDetailResult? verifiedPopResult;
    await tester.pumpWidget(_app(
      Builder(
        builder: (context) => Scaffold(
          body: FilledButton(
            onPressed: () async {
              verifiedPopResult = await Navigator.of(context).push<EvaluationDetailResult>(
                MaterialPageRoute(builder: (_) => EvaluationDetailPage(gateway: gw, round: openRound, course: pending)),
              );
            },
            child: const Text('进入详情'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('进入详情'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('满分'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('提交'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认提交'));
    await tester.pumpAndSettle();
    expect(find.text('未确认'), findsOneWidget);
    expect(find.text('刷新核对'), findsOneWidget);
    // P2-8：锁定时等级题以清晰只读文字呈现所选项「优秀（5分）」。
    expect(find.text('优秀（5分）'), findsOneWidget);

    final verifyListGate = Completer<GatewayResult<List<EvaluationCourse>>>();
    var listCalls = 0;
    gw.onListCourses = (_) {
      listCalls++;
      return verifyListGate.future;
    };
    await tester.tap(find.text('刷新核对'));
    await tester.pump();
    expect(find.text('核对中'), findsOneWidget);
    await tester.tap(find.text('核对中'));
    await tester.pump();
    expect(listCalls, 1);
    verifyListGate.complete(const GatewayResult(
      ok: false,
      source: 'edu',
      fetchedAt: '2026-12-28T00:00:00Z',
      error: GatewayError(code: GatewayCode.networkFailed, message: '核对连接失败'),
    ));
    await tester.pumpAndSettle();
    expect(find.text('核对连接失败'), findsOneWidget);
    expect(find.text('未确认'), findsOneWidget);
    expect(find.text('刷新核对'), findsOneWidget);

    // L1 P2 #1：核对列表返回同键 statusKnown=false 时保持锁定，绝不误解锁或误标暂不能评价。
    gw.onListCourses = (_) async => GatewayResult(
      ok: true,
      source: 'edu',
      fetchedAt: '2026-12-28T00:00:00Z',
      data: [pending.copyWith(statusKnown: false)],
    );
    await tester.tap(find.text('刷新核对'));
    await tester.pumpAndSettle();
    expect(find.text('未确认'), findsOneWidget);
    expect(find.text('刷新核对'), findsOneWidget);

    // 核对结果 1：教务已登记 evaluated=true -> 摘要变「已评」（绝不写「暂不能评价」），返回 submitted。
    gw.onListCourses = (_) async => GatewayResult(
      ok: true,
      source: 'edu',
      fetchedAt: '2026-12-28T00:00:00Z',
      data: [pending.copyWith(evaluated: true)],
    );
    await tester.tap(find.text('刷新核对'));
    await tester.pumpAndSettle();
    expect(find.textContaining('已评'), findsOneWidget);
    expect(find.textContaining('暂不能评价'), findsNothing);
    expect(find.text('未确认'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(verifiedPopResult?.courseStatus, EvaluationDetailCourseStatus.submitted);

    // 核对结果 2：教务尚未登记 evaluated=false -> 解锁可编辑，返回 needsRefresh。
    verifiedPopResult = null;
    gw.onListCourses = (_) async => GatewayResult(
      ok: true,
      source: 'edu',
      fetchedAt: '2026-12-28T00:00:00Z',
      data: [pending],
    );
    await tester.tap(find.text('进入详情'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('满分'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('提交'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认提交'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('刷新核对'));
    await tester.pumpAndSettle();
    expect(find.text('未确认'), findsNothing);
    expect(find.text('提交'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(verifiedPopResult?.courseStatus, EvaluationDetailCourseStatus.unchanged);
    expect(verifiedPopResult?.needsRefresh, isTrue);
    gw.onListCourses = null;

    // L1-3：截止未评写「已截止」，开放但只读保存禁用写「暂不能评价」，均不得写「已评」。
    final endedRound = _openRound(open: false, start: '2026-12-01 00:00', end: '2026-12-20 20:00');
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(_app(EvaluationDetailPage(
      gateway: gw,
      round: endedRound,
      course: pending,
      now: () => DateTime(2026, 12, 28),
    )));
    await tester.pumpAndSettle();
    expect(find.textContaining('已截止'), findsOneWidget);
    expect(find.textContaining('已评'), findsNothing);

    gw.formBuilder = (c) => _sampleForm(openRound, c, readOnly: true);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(_app(EvaluationDetailPage(gateway: gw, round: openRound, course: pending)));
    await tester.pumpAndSettle();
    expect(find.textContaining('暂不能评价'), findsOneWidget);
    expect(find.textContaining('已评'), findsNothing);
    gw.formBuilder = null;

    // R1-07：刷新时轮次 [A, C] 变为 [B] 且 B 取课失败，不仅冻结轮次甲写入口，而且轮次下拉被禁用、不可靠切到丙解除冻结。
    final roundA = _openRound(code: 'A', label: '2026-2027学年第一学期轮次甲');
    final roundC = _openRound(code: 'C', label: '2026-2027学年第一学期轮次丙');
    final roundB = _openRound(code: 'B', label: '2026-2027学年第一学期轮次乙');
    final courseA = _sampleCourse('CA', '轮次甲课程');
    gw
      ..rounds = [roundA, roundC]
      ..courses = [courseA]
      ..onListRounds = null
      ..onListCourses = null;
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(_app(EvaluationPage(gateway: gw, now: () => DateTime(2026, 12, 28))));
    await tester.pumpAndSettle();
    expect(find.text('轮次甲课程'), findsOneWidget);

    gw.rounds = [roundB];
    gw.onListCourses = (r) async => const GatewayResult(
      ok: false,
      source: 'edu',
      fetchedAt: '2026-12-28T00:00:00Z',
      error: GatewayError(code: GatewayCode.networkFailed, message: '轮次乙读取失败'),
    );
    await tester.tap(find.byTooltip('刷新'));
    await tester.pumpAndSettle();
    // 仍保持原一致快照（轮次甲 + 轮次甲课程），且冻结轮次甲写入口与轮次下拉（点击轮次下拉无弹出项，点击课程不发请求）。
    expect(find.textContaining('第一学期轮次乙'), findsNothing);
    expect(find.textContaining('第一学期轮次甲'), findsWidgets);
    expect(find.text('轮次甲课程'), findsOneWidget);
    expect(find.text('一键评教'), findsNothing);
    expect(find.text('重新刷新'), findsOneWidget);
    final staleMenu = find.byType(CampusMenuField<String>);
    expect(tester.widget<CampusMenuField<String>>(staleMenu).onChanged, isNull);
    await tester.tap(staleMenu);
    await tester.pumpAndSettle();
    expect(find.text('2026-2027学年第一学期轮次丙'), findsNothing);
    final fetchBeforeStaleTap = gw.fetchFormCount;
    await tester.tap(find.text('轮次甲课程'));
    await tester.pumpAndSettle();
    expect(gw.fetchFormCount, fetchBeforeStaleTap);

    // R1-07 追加：当前轮次甲仍有效但非当前轮次丙消失或关闭，且甲拉课失败 -> 同样冻结旧菜单，不可切换旧丙。
    gw
      ..rounds = [roundA, roundC]
      ..courses = [courseA]
      ..onListRounds = null
      ..onListCourses = null;
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(_app(EvaluationPage(gateway: gw, now: () => DateTime(2026, 12, 28))));
    await tester.pumpAndSettle();
    gw.rounds = [roundA];
    gw.onListCourses = (_) async => const GatewayResult(
      ok: false,
      source: 'edu',
      fetchedAt: '2026-12-28T00:00:00Z',
      error: GatewayError(code: GatewayCode.networkFailed, message: '轮次甲读取失败'),
    );
    await tester.tap(find.byTooltip('刷新'));
    await tester.pumpAndSettle();
    expect(tester.widget<CampusMenuField<String>>(find.byType(CampusMenuField<String>)).onChanged, isNull);
    expect(find.text('重新刷新'), findsOneWidget);

    // R1-05：批量评语粘贴 500 字 + 1 尾空格（501 字）不静默截断或 trim，显示超限并禁用提交（零保存）。
    gw
      ..rounds = [openRound]
      ..courses = [pending]
      ..onListRounds = null
      ..onListCourses = null
      ..onSubmit = null
      ..submitCount = 0;
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(_app(EvaluationPage(gateway: gw, now: () => DateTime(2026, 12, 28))));
    await tester.pumpAndSettle();
    await tester.tap(find.text('一键评教'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('满分'));
    await tester.pumpAndSettle();
    final batchCommentField = find.byType(TextField).last;
    await tester.enterText(batchCommentField, '${'赞' * 500} ');
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(batchCommentField).controller!.text.length, 501);
    expect(find.text('评语超出字数上限'), findsOneWidget);
    final batchSubmitBtn = tester.widget<FilledButton>(find.widgetWithText(FilledButton, '评语超出字数上限'));
    expect(batchSubmitBtn.onPressed, isNull);
    await tester.tap(find.text('评语超出字数上限'), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(gw.submitCount, 0);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();

    // R1-06：单门提交后即使切换轮次再切回、或服务端先返回已评后抖动返回待评，该门仍保持已提交保护，不进批量。
    final roundOther = _openRound(code: '2026002', label: '2026-2027学年实践评教');
    final otherCourse = EvaluationCourse(
      roundCode: '2026002',
      xn: '2026',
      xq: '0',
      courseCode: 'P2',
      displayCode: 'P2',
      courseName: '实践课',
      teacherId: 'T-P2',
      teacherWorkNo: 'T-P2',
      teacherName: '合成教师乙',
      classCode: 'CLS-P2',
      credit: '1.0',
      categoryCode: '01',
      categoryName: '实践',
      isLeadTeacher: '1',
      subjectCode: '20',
      templateCode: '001',
      evaluated: false,
      tempSaved: false,
    );
    var openRoundEvaluatedEcho = false;
    gw
      ..rounds = [openRound, roundOther]
      ..courses = [pending]
      ..onListCourses = ((r) async => GatewayResult(
        ok: true,
        source: 'edu',
        fetchedAt: '2026-12-28T00:00:00Z',
        data: r.roundCode == openRound.roundCode
            ? [pending.copyWith(evaluated: openRoundEvaluatedEcho, scoreText: openRoundEvaluatedEcho ? '98' : '')]
            : [otherCourse],
      ))
      ..submitCount = 0;
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(_app(EvaluationPage(gateway: gw, now: () => DateTime(2026, 12, 28))));
    await tester.pumpAndSettle();
    await tester.tap(find.text('离散数学'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('满分'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('提交'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认提交'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(gw.submitCount, 1);
    expect(find.text('已提交'), findsOneWidget);
    expect(find.text('一键评教'), findsNothing);
    // L1 P2 #1：刷新到教务明确返回已评时，展示分数且允许只读查看；切轮次再切回遇抖动待评时仍保持已提交写保护！
    openRoundEvaluatedEcho = true;
    await tester.tap(find.byTooltip('刷新'));
    await tester.pumpAndSettle();
    expect(find.text('98'), findsOneWidget);
    await tester.tap(find.text('离散数学'));
    await tester.pumpAndSettle();
    expect(find.textContaining('已评'), findsOneWidget);
    expect(find.text('提交'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.byType(CampusMenuField<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('2026-2027学年实践评教').last);
    await tester.pumpAndSettle();
    expect(find.text('实践课'), findsOneWidget);
    openRoundEvaluatedEcho = false;
    await tester.tap(find.byType(CampusMenuField<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text(openRound.displayTitle).last);
    await tester.pumpAndSettle();
    expect(find.text('已提交'), findsOneWidget);
    expect(find.text('一键评教'), findsNothing);

    // R1-06 追加：未确认课程刷新核对得到已评后升级为持久保护，后续服务端抖动回待评也不得再次进批量！
    var flapEvaluated = false;
    final cFlap = _sampleCourse('FL1', '抖动保护课');
    gw
      ..rounds = [openRound]
      ..courses = [cFlap]
      ..onListCourses = ((_) async => GatewayResult(
        ok: true,
        source: 'edu',
        fetchedAt: '2026-12-28T00:00:00Z',
        data: [cFlap.copyWith(evaluated: flapEvaluated, scoreText: flapEvaluated ? '95' : '')],
      ))
      ..onSubmit = ((_, _, _) async => const GatewayResult(
        ok: true,
        source: 'edu',
        fetchedAt: '2026-12-28T00:00:00Z',
        data: EvaluationWriteOutcome(status: EvaluationWriteStatus.uncertain, message: '提交超时'),
      ));
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(_app(EvaluationPage(gateway: gw, now: () => DateTime(2026, 12, 28))));
    await tester.pumpAndSettle();
    await tester.tap(find.text('抖动保护课'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('满分'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('提交'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认提交'));
    await tester.pumpAndSettle();
    // 回到父页触发刷新核对：即使中途轮次列表短暂清空，再刷新教务报已评仍升级为持久保护，抖回待评后仍显示已提交且不开放一键评教。
    gw.rounds = const [];
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    gw.rounds = [openRound];
    flapEvaluated = true;
    await tester.tap(find.byTooltip('刷新'));
    await tester.pumpAndSettle();
    expect(find.text('95'), findsOneWidget);
    flapEvaluated = false;
    await tester.tap(find.byTooltip('刷新'));
    await tester.pumpAndSettle();
    expect(find.text('已提交'), findsOneWidget);
    expect(find.text('一键评教'), findsNothing);
    gw
      ..onListCourses = null
      ..onSubmit = null;

    // R1-13：单门暂存后提交遇 406 返回父页不触发自动刷新，且课程行、轮次切换与刷新均停止立即重试。
    var roundRefreshCalls = 0;
    gw
      ..rounds = [openRound, _openRound(code: '2026002', label: '2026-2027学年实践评教')]
      ..courses = [_sampleCourse('RL1', '编译原理实验')]
      ..onListRounds = () async {
        roundRefreshCalls++;
        return GatewayResult(ok: true, source: 'edu', fetchedAt: '2026-12-28T00:00:00Z', data: gw.rounds);
      }
      ..onSubmit = (_, _, tempSave) async => tempSave
          ? const GatewayResult(ok: true, source: 'edu', fetchedAt: '2026-12-28T00:00:00Z', data: EvaluationWriteOutcome(status: EvaluationWriteStatus.confirmed, message: '已暂存', tempSave: true))
          : const GatewayResult(ok: false, source: 'edu', fetchedAt: '2026-12-28T00:00:00Z', error: GatewayError(code: GatewayCode.rateLimited, message: '教务提示请求太过频繁，请稍后再试'));
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(_app(EvaluationPage(gateway: gw, now: () => DateTime(2026, 12, 28))));
    await tester.pumpAndSettle();
    await tester.tap(find.text('编译原理实验'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('满分'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('暂存'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('提交'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认提交'));
    await tester.pumpAndSettle();
    final roundsBeforeBack = roundRefreshCalls;
    final formsBeforeBack = gw.fetchFormCount;
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    // 返回父页未自动刷新，保留已暂存标记，且点击课程不再发起拉表。
    expect(roundRefreshCalls, roundsBeforeBack);
    expect(find.text('已暂存'), findsOneWidget);
    expect(find.text('一键评教'), findsNothing);
    await tester.tap(find.text('编译原理实验'));
    await tester.pumpAndSettle();
    expect(gw.fetchFormCount, formsBeforeBack);

    // R1-13：406 限流在列表首屏读取与单门写入后均不显示立即重试入口。
    gw.onListRounds = () async => const GatewayResult(
      ok: false,
      source: 'edu',
      fetchedAt: '2026-12-28T00:00:00Z',
      error: GatewayError(code: GatewayCode.rateLimited, message: '教务提示请求太过频繁，请稍后再试'),
    );
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(_app(EvaluationPage(gateway: gw, now: () => DateTime(2026, 12, 28))));
    await tester.pumpAndSettle();
    expect(find.text('教务提示请求太过频繁，请稍后再试'), findsOneWidget);
    expect(find.text('重试'), findsNothing);

    gw
      ..onListRounds = null
      ..onListCourses = null
      ..onSubmit = (_, _, _) async => const GatewayResult(
        ok: false,
        source: 'edu',
        fetchedAt: '2026-12-28T00:00:00Z',
        error: GatewayError(code: GatewayCode.rateLimited, message: '教务提示请求太过频繁，请稍后再试'),
      );
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(_app(EvaluationDetailPage(gateway: gw, round: openRound, course: pending)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('满分'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('暂存'));
    await tester.pumpAndSettle();
    expect(find.text('暂存'), findsNothing);
    expect(find.text('提交'), findsNothing);
    expect(find.text('教务提示请求太过频繁，请稍后再试'), findsWidgets);

    // L1 P1 + L2 P0/P1（R1-13 + R1-01 截止终态）：
    // 1) 提交未确认与暂存未确认 -> 点击刷新核对遇 406 -> 系统返回父页：
    //    保留「未确认」且零新增请求；推进 61 秒冷却到期后自动恢复底栏「刷新核对」，该行仍锁且不进批量；刷新成功后才恢复。
    for (final viaTempSave in [false, true]) {
      var fakeClock = DateTime(2026, 12, 28, 12, 0, 0);
      var roundsCount = 0;
      var verifyHit406 = true;
      final cUnc = _sampleCourse(viaTempSave ? 'UT1' : 'US1', viaTempSave ? '暂存未确认课' : '提交未确认课');
      gw
        ..rounds = [openRound]
        ..courses = [cUnc]
        ..onListRounds = () async {
          roundsCount++;
          return GatewayResult(ok: true, source: 'edu', fetchedAt: '2026-12-28T00:00:00Z', data: gw.rounds);
        }
        ..onListCourses = ((_) async => verifyHit406
            ? const GatewayResult(ok: false, source: 'edu', fetchedAt: '2026-12-28T00:00:00Z', error: GatewayError(code: GatewayCode.rateLimited, message: '教务提示请求太过频繁，请稍后再试'))
            : GatewayResult(ok: true, source: 'edu', fetchedAt: '2026-12-28T00:00:00Z', data: [cUnc]))
        ..onSubmit = ((_, _, _) async => GatewayResult(
          ok: true,
          source: 'edu',
          fetchedAt: '2026-12-28T00:00:00Z',
          data: EvaluationWriteOutcome(status: EvaluationWriteStatus.uncertain, message: '结果未确认', tempSave: viaTempSave),
        ));
      // 首次拉课允许成功，进入详情后再切为 406。
      verifyHit406 = false;
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(_app(EvaluationPage(gateway: gw, now: () => fakeClock)));
      await tester.pumpAndSettle();
      await tester.tap(find.text(cUnc.courseName));
      await tester.pumpAndSettle();
      await tester.tap(find.text('满分'));
      await tester.pumpAndSettle();
      if (viaTempSave) {
        await tester.tap(find.text('暂存'));
        await tester.pumpAndSettle();
      } else {
        await tester.tap(find.text('提交'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('确认提交'));
        await tester.pumpAndSettle();
      }
      verifyHit406 = true;
      await tester.tap(find.text('刷新核对'));
      await tester.pumpAndSettle();
      final roundsBeforePop = roundsCount;
      final formsBeforePop = gw.fetchFormCount;
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      // 返回列表立刻保留「未确认」且零新增请求。
      expect(roundsCount, roundsBeforePop);
      expect(find.text('未确认'), findsOneWidget);
      expect(find.text('一键评教'), findsNothing);
      // 推进假时钟 61 秒并触发冷却到期定时器：底栏自动恢复为「刷新核对」，该行仍不可进、不进批量。
      fakeClock = fakeClock.add(const Duration(seconds: 61));
      await tester.pump(const Duration(seconds: 61));
      await tester.pumpAndSettle();
      expect(find.text('未确认'), findsOneWidget);
      expect(find.text('刷新核对'), findsOneWidget);
      expect(find.text('一键评教'), findsNothing);
      await tester.tap(find.text(cUnc.courseName));
      await tester.pumpAndSettle();
      expect(gw.fetchFormCount, formsBeforePop);
      // 刷新成功后恢复为正常待评。
      verifyHit406 = false;
      await tester.tap(find.text('刷新核对'));
      await tester.pumpAndSettle();
      expect(find.text('未确认'), findsNothing);
      expect(find.text('一键评教'), findsOneWidget);
    }

    // 2) R1-13：核对列表已返回 evaluated=true，但随后拉只读表遇 406 -> 保留已提交且禁止父页立即刷新。
    var clock2 = DateTime(2026, 12, 28, 13, 0, 0);
    var rounds2 = 0;
    final cEval406 = _sampleCourse('E406', '核对已评限流课');
    var formHit406 = false;
    var courseEvaluatedNow = false;
    gw
      ..rounds = [openRound]
      ..courses = [cEval406]
      ..onListRounds = () async {
        rounds2++;
        return GatewayResult(ok: true, source: 'edu', fetchedAt: '2026-12-28T00:00:00Z', data: gw.rounds);
      }
      ..onListCourses = ((_) async => GatewayResult(
        ok: true,
        source: 'edu',
        fetchedAt: '2026-12-28T00:00:00Z',
        data: [cEval406.copyWith(evaluated: courseEvaluatedNow)],
      ))
      ..onFetchForm = ((r, c) async => formHit406
          ? const GatewayResult(ok: false, source: 'edu', fetchedAt: '2026-12-28T00:00:00Z', error: GatewayError(code: GatewayCode.rateLimited, message: '教务提示请求太过频繁，请稍后再试'))
          : GatewayResult(ok: true, source: 'edu', fetchedAt: '2026-12-28T00:00:00Z', data: _sampleForm(r, c)))
      ..onSubmit = ((_, _, _) async => const GatewayResult(
        ok: true,
        source: 'edu',
        fetchedAt: '2026-12-28T00:00:00Z',
        data: EvaluationWriteOutcome(status: EvaluationWriteStatus.uncertain, message: '结果未确认'),
      ));
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(_app(EvaluationPage(gateway: gw, now: () => clock2)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('核对已评限流课'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('满分'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('提交'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认提交'));
    await tester.pumpAndSettle();
    courseEvaluatedNow = true;
    formHit406 = true;
    final roundsBeforeEval406 = rounds2;
    await tester.tap(find.text('刷新核对'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    // 直接弹出回父页、记为已提交、且因限流绝不发起父页自动刷新！
    expect(rounds2, roundsBeforeEval406);
    expect(find.text('已提交'), findsOneWidget);
    expect(find.text('一键评教'), findsNothing);
    // 清理冷却定时器。
    clock2 = clock2.add(const Duration(seconds: 61));
    await tester.pump(const Duration(seconds: 61));
    gw.onFetchForm = null;

    // 3) R1-01：详情提交或暂存收到「评价已截止」终态 -> 返回列表持久锁定「暂不能评」，滞后刷新亦不重新开放批量。
    for (final viaTemp in [false, true]) {
      final cClosed = _sampleCourse(viaTemp ? 'CL_T' : 'CL_S', viaTemp ? '暂存截止课' : '提交截止课');
      gw
        ..rounds = [openRound]
        ..courses = [cClosed]
        ..onListRounds = null
        ..onListCourses = null
        ..onSubmit = (_, _, tempSave) async => GatewayResult(
          ok: true,
          source: 'edu',
          fetchedAt: '2026-12-28T00:00:00Z',
          data: EvaluationWriteOutcome(
            status: EvaluationWriteStatus.rejected,
            message: '当前不在评价时间内',
            tempSave: tempSave,
            retryable: false,
            terminalReason: EvaluationTerminalReason.roundClosed,
          ),
        );
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(_app(EvaluationPage(gateway: gw, now: () => DateTime(2026, 12, 28))));
      await tester.pumpAndSettle();
      await tester.tap(find.text(cClosed.courseName));
      await tester.pumpAndSettle();
      await tester.tap(find.text('满分'));
      await tester.pumpAndSettle();
      if (viaTemp) {
        await tester.tap(find.text('暂存'));
        await tester.pumpAndSettle();
      } else {
        await tester.tap(find.text('提交'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('确认提交'));
        await tester.pumpAndSettle();
      }
      // 详情立即锁定为只读，无底栏写入按钮，且摘要常驻显示「已截止」。
      expect(find.text('提交'), findsNothing);
      expect(find.text('暂存'), findsNothing);
      expect(find.textContaining('已截止'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      // 即使父页刷新返回滞后开放列表，仍持久显示「暂不能评」且不开放一键评教。
      expect(find.text('暂不能评'), findsOneWidget);
      expect(find.text('一键评教'), findsNothing);
    }
  });

  testWidgets('多屏宽 × 两档字号 × 深浅色与 360dp 分数框左右排布局校验（P2-1/P2-10）', (tester) async {
    await loadCampusFonts(tester);
    final gw = _EvalGateway(supported: true)
      ..rounds = [_openRound(), _openRound(code: '2026002', label: '2026-2027学年实践环节教学评价')]
      ..courses = [
        _sampleCourse('C1', '面向对象程序设计及企业级应用综合课程设计', teacher: '合成教师甲 · 合成教师乙', tempSaved: true),
        _sampleCourse('C2', '人工智能导论', teacher: '合成教师丙'),
        _sampleCourse('C3', '操作系统原理', teacher: '合成教师丁', evaluated: true, scoreText: '96'),
      ];

    // L1 R2-2 & P2-1：满分 5 / 10 / 100 分别填 4.5 / 9.5 / 99.5，在 1.0× 与 1.3× 下无裁切，且 360dp 1.0× 10 分题保持左右排。
    final multiMaxCourse = _sampleCourse('M1', '数值分析');
    gw.formBuilder = (c) => EvaluationForm(
      round: gw.rounds.first,
      course: c,
      zbTemplateCode: '001',
      wjTemplateCode: '',
      indicators: const [
        EvaluationIndicator(index: 0, code: '0001', gradeCode: ' ', pjfs: '01', title: '教学态度认真，讲解清晰', inputName: 'sel_scorecj0', type: EvaluationIndicatorType.score, minScore: 0, maxScore: 5, initialScore: 4.5),
        EvaluationIndicator(index: 1, code: '0002', gradeCode: ' ', pjfs: '01', title: '注重课堂互动与启发', inputName: 'sel_scorecj1', type: EvaluationIndicatorType.score, minScore: 0, maxScore: 10, initialScore: 9.5),
        EvaluationIndicator(index: 2, code: '0003', gradeCode: ' ', pjfs: '01', title: '课程综合表现评分', inputName: 'sel_scorecj2', type: EvaluationIndicatorType.score, minScore: 0, maxScore: 100, initialScore: 99.5),
      ],
      questions: const [],
      hiddenFields: const [MapEntry('xn', '2026')],
      formReferer: '/pj',
    );
    await tester.binding.setSurfaceSize(const Size(360, 800));
    for (final scale in [1.0, 1.3]) {
      await tester.pumpWidget(_app(EvaluationDetailPage(gateway: gw, round: gw.rounds.first, course: multiMaxCourse), scale: scale));
      await tester.pumpAndSettle();
      final fields = find.byType(TextField);
      expect(fields, findsNWidgets(3));
      final editableRects = [for (var i = 0; i < 3; i++) tester.getRect(find.descendant(of: fields.at(i), matching: find.byType(EditableText)))];
      final samples = ['4.5', '9.5', '99.5'];
      for (var i = 0; i < 3; i++) {
        final editable = tester.widget<EditableText>(find.descendant(of: fields.at(i), matching: find.byType(EditableText)));
        final tp = TextPainter(text: TextSpan(text: samples[i], style: editable.style), textDirection: TextDirection.ltr, textScaler: TextScaler.linear(scale))..layout();
        expect(editableRects[i].width, greaterThanOrEqualTo(tp.width), reason: 'scale=$scale sample=${samples[i]}');
      }
      if (scale == 1.0) {
        final titleRect10 = tester.getRect(find.textContaining('注重课堂互动与启发'));
        final fieldRect10 = tester.getRect(fields.at(1));
        expect(fieldRect10.left, greaterThan(titleRect10.right - 2));
        expect((fieldRect10.center.dy - titleRect10.center.dy).abs(), lessThan(24));
      }
    }
    gw.formBuilder = null;

    for (final width in [320.0, 360.0, 392.0, 840.0]) {
      for (final scale in [1.0, 1.3]) {
        for (final dark in [false, true]) {
          await tester.binding.setSurfaceSize(Size(width, 800));
          await tester.pumpWidget(_app(
            EvaluationPage(gateway: gw, now: () => DateTime(2026, 12, 28)),
            theme: campusTheme(palette: CampusPalette.byId('mist', brightness: dark ? Brightness.dark : Brightness.light)),
            scale: scale,
          ));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: 'list width=$width scale=$scale dark=$dark');

          await tester.pumpWidget(_app(
            EvaluationDetailPage(gateway: gw, round: gw.rounds.first, course: gw.courses.first),
            theme: campusTheme(palette: CampusPalette.byId('mist', brightness: dark ? Brightness.dark : Brightness.light)),
            scale: scale,
          ));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: 'detail width=$width scale=$scale dark=$dark');
        }
      }
    }
    await tester.binding.setSurfaceSize(null);
  });
}
