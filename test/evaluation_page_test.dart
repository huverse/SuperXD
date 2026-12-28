import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/campus_gateway.dart';
import 'package:superxd/domain/evaluation.dart';
import 'package:superxd/page/academic_page.dart';
import 'package:superxd/page/evaluation_detail_page.dart';
import 'package:superxd/page/evaluation_page.dart';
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
  EvaluationForm Function(EvaluationCourse course)? formBuilder;
  Future<GatewayResult<EvaluationWriteOutcome>> Function(EvaluationForm form, EvaluationDraft draft, bool tempSave)? onSubmit;
  int submitCount = 0;
  int tempSaveCount = 0;
  bool failRoundsOnce = false;

  @override
  bool get canEvaluate => supported;

  @override
  Future<GatewayResult<List<EvaluationRound>>> listEvaluationRounds({EduCancelToken? cancel}) async {
    if (failRoundsOnce) {
      failRoundsOnce = false;
      return const GatewayResult(ok: false, source: 'edu', fetchedAt: '2026-12-28T00:00:00Z', error: GatewayError(code: 'NETWORK_FAILED', message: '无法连接教务系统'));
    }
    return GatewayResult(ok: true, source: 'edu', fetchedAt: '2026-12-28T00:00:00Z', data: rounds);
  }

  @override
  Future<GatewayResult<List<EvaluationCourse>>> listEvaluationCourses(EvaluationRound round, {EduCancelToken? cancel}) async =>
      GatewayResult(ok: true, source: 'edu', fetchedAt: '2026-12-28T00:00:00Z', data: courses);

  @override
  Future<GatewayResult<EvaluationForm>> fetchEvaluationForm(EvaluationRound round, EvaluationCourse course, {EduCancelToken? cancel}) async =>
      GatewayResult(ok: true, source: 'edu', fetchedAt: '2026-12-28T00:00:00Z', data: formBuilder?.call(course) ?? _sampleForm(round, course));

  @override
  Future<GatewayResult<EvaluationWriteOutcome>> submitEvaluation(EvaluationForm form, EvaluationDraft draft, {bool tempSave = false, EduCancelToken? cancel}) async {
    if (tempSave) {
      tempSaveCount++;
    } else {
      submitCount++;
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
    expect(find.text('—'), findsOneWidget);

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
    expect(find.text('—'), findsOneWidget);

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
    expect(popResult, EvaluationDetailResult.submitted);

    // 已评只读态：无快捷填分、无底栏按钮、直接显示文字结果。
    final done = _sampleCourse('C2', '编译原理', teacher: '合成教师丁', evaluated: true);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(_app(EvaluationDetailPage(gateway: gw, round: round, course: done)));
    await tester.pumpAndSettle();
    expect(find.text('满分'), findsNothing);
    expect(find.text('暂存'), findsNothing);
    expect(find.text('提交'), findsNothing);
    expect(find.text('5 / 5'), findsOneWidget);
    expect(find.text('讲授条理清楚'), findsOneWidget);
  });

  testWidgets('多屏宽 × 两档字号 × 深浅色布局无溢出、无截断异常', (tester) async {
    await loadCampusFonts(tester);
    final gw = _EvalGateway(supported: true)
      ..rounds = [_openRound(), _openRound(code: '2026002', label: '2026-2027学年实践环节教学评价')]
      ..courses = [
        _sampleCourse('C1', '面向对象程序设计及企业级应用综合课程设计', teacher: '合成教师甲 · 合成教师乙', tempSaved: true),
        _sampleCourse('C2', '人工智能导论', teacher: '合成教师丙'),
        _sampleCourse('C3', '操作系统原理', teacher: '合成教师丁', evaluated: true, scoreText: '96'),
      ];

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
