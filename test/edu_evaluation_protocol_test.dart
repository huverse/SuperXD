import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:superxd/domain/evaluation.dart';
import 'package:superxd/domain/gateway_code.dart';
import 'package:superxd/domain/school_profile.dart';
import 'package:superxd/edu/kingo_client.dart';
import 'package:superxd/edu/parse_evaluation.dart';

const _school = SchoolProfile(
  id: 'synthetic.kingo',
  name: '合成学院',
  adapterId: 'builtin.kingo',
  origin: 'https://jw.synthetic.example/jwweb',
  options: {
    'userAgent': 'Synthetic-UA',
    'dataQuota': 6,
    'dataWindowMs': 10000,
    'supportsEvaluation': true,
  },
);

const _entryHtml = '''
<script>
// getPjlcInfo.action
if(G_Appraise_Method == 'true'){
  url = '../taglib/DataTable.jsp?tableId=5529021&fre=1';
}else if(G_SCHOOL_CODE == '10843'){
  url = '../taglib/DataTable.jsp?tableId=5529056&fre=1';
}else{
  url = '../taglib/DataTable.jsp?tableId=50058&fre=1';
}
</script>
''';

EvaluationRound _round({bool open = true, String tableId = '50058'}) => EvaluationRound(
  xn: '2026',
  xq: '0',
  roundCode: '2026001',
  shortName: '学生评教',
  fullName: '2026-2027学年第一学期学生评教',
  label: '2026-2027学年第一学期学生评教',
  startTime: '2026-12-25 00:00',
  endTime: '2027-01-08 20:00',
  open: open,
  hasIndicator: true,
  hasQuestionnaire: true,
  tableId: tableId,
);

EvaluationCourse _course({
  String code = 'C101',
  String name = '合成程序设计',
  String teacherId = 'T01',
  String teacherName = '合成教师甲',
  String classCode = 'CLS01',
  bool evaluated = false,
  bool tempSaved = false,
}) => EvaluationCourse(
  roundCode: '2026001',
  xn: '2026',
  xq: '0',
  courseCode: code,
  displayCode: code,
  courseName: name,
  teacherId: teacherId,
  teacherWorkNo: teacherId,
  teacherName: teacherName,
  classCode: classCode,
  credit: '3.0',
  categoryCode: '01',
  categoryName: '讲解',
  isLeadTeacher: '1',
  subjectCode: '20',
  templateCode: '001',
  evaluated: evaluated,
  tempSaved: tempSaved,
);

String _sampleFormHtml({
  bool forbidAllTop = false,
  bool forbidAllSame = false,
  bool readOnly = false,
  bool tempSavedEcho = false,
  bool includeNonScoredRadio = false,
  bool includeRequiredCheckbox = false,
  bool includeRequiredText = false,
  bool includeUnsupportedRequired = false,
}) {
  final extraQuestions = <String>[];
  var nextQ = 2;
  if (includeNonScoredRadio) {
    final i = nextQ++;
    extraQuestions.add('''
      <tr id="tr$i"><td>${i + 1}. 偏好授课方式(必填)</td></tr>
      <tr><td id="td$i" type="radio">
        <input type="radio" id="r${i}_0" name="radio$i" tmbh="0013" btflag="1" value="A"><label for="r${i}_0">板书为主</label>
        <input type="radio" id="r${i}_1" name="radio$i" tmbh="0013" btflag="1" value="B"><label for="r${i}_1">课件为主</label>
      </td></tr>
    ''');
  }
  if (includeRequiredCheckbox) {
    final i = nextQ++;
    extraQuestions.add('''
      <tr id="tr$i"><td>${i + 1}. 课程亮点(必填)</td></tr>
      <tr><td id="td$i" type="cbox">
        <input type="checkbox" id="c${i}_0" name="cbox$i" tmbh="0014" btflag="1" value="01"><label for="c${i}_0">案例丰富</label>
        <input type="checkbox" id="c${i}_1" name="cbox$i" tmbh="0014" btflag="1" value="02"><label for="c${i}_1">节奏清晰</label>
      </td></tr>
    ''');
  }
  if (includeUnsupportedRequired) {
    final i = nextQ++;
    extraQuestions.add('''
      <tr id="tr$i"><td>${i + 1}. 附件上传(必填)</td></tr>
      <tr><td id="td$i" type="file"><input type="file" btflag="1" name="file$i"></td></tr>
    ''');
  }

  return '''
<html>
<head>
<script>
if(dj1flag && ('${forbidAllTop ? '1' : '0'}' == '1')){ alert('不能全优'); }
if(sameflag && ('${forbidAllSame ? '1' : '0'}' == '1')){ alert('不能全同'); }
</script>
</head>
<body>
<form id="ActionForm" name="ActionForm">
  <input type="hidden" name="xn" value="2026">
  <input type="hidden" name="xq" value="0">
  <input type="hidden" name="pjlc" value="2026001">
  <input type="hidden" name="dupField" value="first">
  <input type="hidden" name="dupField" value="second">
  <input type="hidden" id="zbSize" name="zbSize" value="3">
  <input type="hidden" id="zbmb" name="zbmb" value="001">
  <input type="hidden" id="wjSize" name="wjSize" value="$nextQ">
  <input type="hidden" id="wjmb" name="wjmb" value="003">

  <table id="zbtable"><tbody>
    <tr><td>1. 教学态度认真，准备充分</td></tr>
    <tr><td id="pjxx0">
      <input type="text" id="sel_scorecj0" name="sel_scorecj0" pjfs="01" zbdm="0001" djdm=" " mf="5" value="${tempSavedEcho ? '5' : ''}" onblur="Blur_me(5,1,0)" ${readOnly ? 'readonly' : ''}>
    </td></tr>

    <tr><td>2. 课堂互动与启发性</td></tr>
    <tr><td id="pjxx1">
      <input type="radio" id="zbr1_0" name="pjxx1" pjfs="02" zbdm="0002" djdm="01" value="5@0002@01" ${tempSavedEcho ? 'checked' : ''} ${readOnly ? 'disabled' : ''}><label for="zbr1_0">优秀(5分)</label>
      <input type="radio" id="zbr1_1" name="pjxx1" pjfs="02" zbdm="0002" djdm="02" value="4@0002@02" ${readOnly ? 'disabled' : ''}><label for="zbr1_1">良好(4分)</label>
    </td></tr>

    <tr><td>3. 作业批改与答疑</td></tr>
    <tr><td id="pjxx2">
      <input type="range" id="sel_scorecj2" name="sel_scorecj2" pjfs="03" zbdm="0003" djdm=" " min="0" max="5" step="0.5" value="${tempSavedEcho ? '4.5' : ''}" ${readOnly ? 'disabled' : ''}>
    </td></tr>
  </tbody></table>

  <table id="wjtable"><tbody>
    <tr id="tr0"><td>1. 总体讲授清晰度(必填)</td></tr>
    <tr><td id="td0" type="radio">
      <input type="radio" id="wjr0_0" name="radio0" tmbh="0011" btflag="1" value="001" ${tempSavedEcho ? 'checked' : ''} ${readOnly ? 'disabled' : ''}><label for="wjr0_0">5分</label>
      <input type="radio" id="wjr0_1" name="radio0" tmbh="0011" btflag="1" value="002" ${readOnly ? 'disabled' : ''}><label for="wjr0_1">4分</label>
      <input type="radio" id="wjr0_2" name="radio0" tmbh="0011" btflag="1" value="003" ${readOnly ? 'disabled' : ''}><label for="wjr0_2">3分</label>
    </td></tr>

    <tr id="tr1"><td>2. 其他建议</td></tr>
    <tr><td id="td1" type="area">
      <textarea id="area1" name="area1" tmbh="0012" btflag="${includeRequiredText ? '1' : '0'}" maxlength="200" ${readOnly ? 'readonly' : ''}>${tempSavedEcho ? '示例意见' : ''}</textarea>
    </td></tr>
    ${extraQuestions.join('\n')}
  </tbody></table>

  ${readOnly ? '' : '<input type="button" id="butSave" value="提交">'}
</form>
</body>
</html>
''';
}

void main() {
  group('S902 协议解析与保序编码', () {
    test('resolveEvaluationTableId 严格覆盖各学校分支，不支持定制校与未知页抛 FormatException', () {
      expect(resolveEvaluationTableId(_entryHtml, "G_SCHOOL_CODE='13322';G_Appraise_Method='false';"), '50058');
      expect(resolveEvaluationTableId(_entryHtml, "G_SCHOOL_CODE='13322';G_Appraise_Method='true';"), '5529021');
      expect(resolveEvaluationTableId(_entryHtml, "G_SCHOOL_CODE='10843';G_Appraise_Method='false';"), '5529056');
      expect(
        () => resolveEvaluationTableId(_entryHtml, "G_SCHOOL_CODE='10403';G_Appraise_Method='false';"),
        throwsFormatException,
      );
      expect(
        () => resolveEvaluationTableId('<html><body>无配置</body></html>', "G_SCHOOL_CODE='99999';"),
        throwsFormatException,
      );
    });

    test('parseEvaluationRounds 解析开放与关闭轮次、空轮次并拒绝畸形响应', () {
      final opt1 = jsonEncode({
        'xn': '2026',
        'xq_m': '0',
        'lcdm': '2026001',
        'lcjc': '学生评教',
        'lcqc': '2026-2027学年第一学期学生评教',
        'qsrq': '2026-12-25 00:00',
        'jsrq': '2027-01-08 20:00',
        'sfkpsj': '1',
        'sfzbpj': '1',
        'sfwjpj': '1',
        'pjfsbz': '0',
      });
      final opt2 = jsonEncode({
        'xn': '2025',
        'xq_m': '1',
        'lcdm': '2025002',
        'lcjc': '上学期评教',
        'lcqc': '2025-2026学年第二学期学生评教',
        'qsrq': '2026-06-01 00:00',
        'jsrq': '2026-06-20 20:00',
        'sfkpsj': '0',
        'sfzbpj': '1',
        'sfwjpj': '0',
      });
      final html = "<option value='$opt1'>2026-2027学年第一学期学生评教</option><option value='$opt2'>上学期评教</option>";
      final rounds = parseEvaluationRounds(html, tableId: '50058');
      expect(rounds, hasLength(2));
      expect(rounds.first.open, isTrue);
      expect(rounds.first.tableId, '50058');
      expect(rounds.last.open, isFalse);
      expect(parseEvaluationRounds('未定义评价轮次', tableId: '50058'), isEmpty);
      expect(() => parseEvaluationRounds('<html>error</html>', tableId: '50058'), throwsFormatException);
    });

    test('parseEvaluationCourses 识别同课多教师、已暂存与已评并保留模式与分数', () {
      String jxpjLink(Map<String, Object?> payload, String mode, String label) {
        final escaped = jsonEncode(payload).replaceAll(r'\', r'\\').replaceAll('"', r'\"');
        return '''<a href="javascript:void(0)" onclick='parent.jxpj("$escaped","$mode")'>$label</a>''';
      }

      final row1 = {
        'kcdm': 'C101',
        'yhdm': 'C101',
        'kcmc': '合成程序设计',
        'jsid': 'T01',
        'gh': 'T01',
        'xm': '合成教师甲',
        'skbjdm': 'CLS01',
        'xf': '3',
        'pjlb_m': '01',
        'pjlbmc': '讲解',
        'sfzjjs': '1',
        'pjzt_m': '20',
        'zbmb_m': '001',
        'ypflag': '0',
        'yptwflag': '1',
      };
      final row2 = {
        ...row1,
        'jsid': 'T02',
        'gh': 'T02',
        'xm': '合成教师乙',
        'skbjdm': 'CLS02',
        'ypflag': '0',
        'yptwflag': '0',
      };
      final row3 = {
        ...row1,
        'kcdm': 'C102',
        'yhdm': 'C102',
        'kcmc': '合成线性代数',
        'ypflag': '1',
        'yptwflag': '0',
      };
      final html = '''
      <table>
        <tr><td>1</td><td>${jxpjLink(row1, '0', '评价')} ${jxpjLink(row1, '1', '删除暂存')}</td></tr>
        <tr><td>2</td><td>${jxpjLink(row2, '0', '评价')}</td></tr>
        <tr><td>3</td><td name="pjdf">98</td><td>${jxpjLink(row3, '2', '查看')}</td></tr>
      </table>
      ''';
      final courses = parseEvaluationCourses(html, _round());
      expect(courses, hasLength(3));
      expect(courses[0].key, isNot(courses[1].key));
      expect((courses[0].tempSaved, courses[0].evaluated), (true, false));
      expect((courses[1].tempSaved, courses[1].evaluated), (false, false));
      expect((courses[2].evaluated, courses[2].scoreText, courses[2].mode), (true, '98', '2'));
      expect(parseEvaluationCourses('<table><tr><td>没有检索到记录</td></tr></table>', _round()), isEmpty);
    });

    test('parseEvaluationForm 解析三种指标、问卷题型、暂存回显、只读与不支持必填项', () {
      final form = parseEvaluationForm(_sampleFormHtml(tempSavedEcho: true), _round(), _course(), formReferer: '/pj');
      expect(form.indicators, hasLength(3));
      expect(form.indicators[0].type, EvaluationIndicatorType.score);
      expect(form.indicators[0].initialScore, 5.0);
      expect(form.indicators[1].type, EvaluationIndicatorType.radio);
      expect(form.indicators[1].initialOptionValue, '5@0002@01');
      expect(form.indicators[2].type, EvaluationIndicatorType.range);
      expect(form.indicators[2].initialScore, 4.5);
      expect(form.questions, hasLength(2));
      expect(form.questions[0].initialSelected, {'001'});
      expect(form.questions[1].initialText, '示例意见');
      expect(form.hiddenFields.where((e) => e.key == 'dupField').map((e) => e.value), ['first', 'second']);

      final draft = EvaluationDraft.fromForm(form);
      expect(draft.totalScore(form), 14.5);

      final roForm = parseEvaluationForm(_sampleFormHtml(readOnly: true, tempSavedEcho: true), _round(), _course(evaluated: true), formReferer: '/pj');
      expect(roForm.readOnly, isTrue);
      expect(roForm.canSubmit, isFalse);

      final unsupported = parseEvaluationForm(_sampleFormHtml(includeUnsupportedRequired: true), _round(), _course(), formReferer: '/pj');
      expect(unsupported.unsupportedRequiredCount, 1);
      expect(unsupported.canSubmit, isFalse);
    });

    test('buildEvaluationSubmitFields 保序保留重复隐藏字段并精确拼装 commitZB/WJ/tmpsave', () {
      final form = parseEvaluationForm(_sampleFormHtml(includeRequiredCheckbox: true), _round(), _course(), formReferer: '/pj');
      const draft = EvaluationDraft(
        indicatorScores: {0: 5.0, 2: 4.5},
        indicatorOptions: {1: '5@0002@01'},
        questionSelections: {0: {'001'}, 2: {'01', '02'}},
        questionTexts: {1: '讲课清晰\n节奏合适'},
      );
      final submitFields = buildEvaluationSubmitFields(form, draft, tempSave: false);
      expect(submitFields.where((e) => e.key == 'dupField').map((e) => e.value), ['first', 'second']);
      expect(submitFields.firstWhere((e) => e.key == 'wspjZbpjWjdcForm.commitZB').value, '5@0001@ ;5@0002@01;4.5@0003@ ;');
      expect(submitFields.firstWhere((e) => e.key == 'wspjZbpjWjdcForm.commitWJSelect').value, '0011@#@001;0014@#@01;0014@#@02;');
      expect(submitFields.firstWhere((e) => e.key == 'totalcj').value, '14.5');
      expect(submitFields.any((e) => e.key == 'wspjZbpjWjdcForm.tmpsave'), isFalse);
      // 多选重复字段全部保留，不被单值 Map 吞掉。
      expect(submitFields.where((e) => e.key == 'cbox2').map((e) => e.value), ['01', '02']);

      final tempFields = buildEvaluationSubmitFields(form, draft, tempSave: true);
      expect(tempFields.firstWhere((e) => e.key == 'wspjZbpjWjdcForm.tmpsave').value, '1');
      final encoded = encodeOrderedForm(tempFields);
      expect(encoded, contains('dupField=first&dupField=second'));
      expect(encoded, contains('cbox2=01&cbox2=02'));
      expect(encoded, contains('wspjZbpjWjdcForm.tmpsave=1'));
    });

    test('parseEvaluationSaveResponse 严格区分 confirmed / rejected / uncertain', () {
      expect(parseEvaluationSaveResponse('{"status":"200","message":"操作成功!"}', tempSave: false).status, EvaluationWriteStatus.confirmed);
      expect(parseEvaluationSaveResponse('{"status":"500","message":"已评过"}', tempSave: false).status, EvaluationWriteStatus.rejected);
      expect(parseEvaluationSaveResponse('<html>截断响应', tempSave: false).status, EvaluationWriteStatus.uncertain);
      expect(parseEvaluationSaveResponse('', tempSave: true).status, EvaluationWriteStatus.uncertain);
    });

    test('预设规则：禁止全优时阻断满分，不静默降分；非分值必填问卷与无评语必填文字题均跳过', () {
      final forbidTop = parseEvaluationForm(_sampleFormHtml(forbidAllTop: true), _round(), _course(), formReferer: '/pj');
      expect(forbidTop.forbidAllTop, isTrue);
      expect(evaluationPresetBlockedReason(forbidTop, EvaluationPreset.full), isNotNull);
      expect(buildEvaluationDraft(forbidTop, EvaluationPreset.full).ok, isFalse);
      final varied = buildEvaluationDraft(forbidTop, EvaluationPreset.excellentVaried);
      expect(varied.ok, isTrue);
      expect(varied.draft!.indicatorScores[2], 4.5);

      final nonScored = parseEvaluationForm(_sampleFormHtml(includeNonScoredRadio: true), _round(), _course(), formReferer: '/pj');
      expect(buildEvaluationDraft(nonScored, EvaluationPreset.full).ok, isFalse);

      final reqText = parseEvaluationForm(_sampleFormHtml(includeRequiredText: true), _round(), _course(), formReferer: '/pj');
      expect(buildEvaluationDraft(reqText, EvaluationPreset.full).ok, isFalse);
      expect(buildEvaluationDraft(reqText, EvaluationPreset.full, commentText: '讲授清晰').ok, isTrue);

      final quick = quickFillEvaluationDraft(reqText, const EvaluationDraft(), EvaluationPreset.full);
      expect(quick, isNotNull);
      expect(quick!.filledCount, 4);
      expect(quick.draft.questionTexts[1], isNull);
    });
  });

  group('KingoClientEvaluation 网络边界与局部取消', () {
    test('直接 406 与跳转 406 均识别 RATE_LIMITED，评语含登录词的 JSON 不误判失效', () async {
      final client406 = KingoClient(
        school: _school,
        client: MockClient((_) async => http.Response('too frequent', 406)),
      );
      addTearDown(client406.dispose);
      final form = parseEvaluationForm(_sampleFormHtml(), _round(), _course(), formReferer: '/pj');
      final draft = buildEvaluationDraft(form, EvaluationPreset.full).draft!;
      final res406 = await client406.submitEvaluation(form, draft, tempSave: false);
      expect(res406.status, EvaluationWriteStatus.rejected);
      expect(res406.gatewayCode, GatewayCode.rateLimited);

      final clientJson = KingoClient(
        school: _school,
        client: MockClient((_) async => http.Response.bytes(
          utf8.encode('{"status":"200","message":"操作成功!（含请重新登录字样）"}'),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        )),
      );
      addTearDown(clientJson.dispose);
      final okRes = await clientJson.submitEvaluation(form, draft, tempSave: false);
      expect(okRes.status, EvaluationWriteStatus.confirmed);
    });

    test('局部取消在排队前不发包且不伤及并行请求；发送后取消标 uncertain 且迟到 Cookie 不污染 jar', () async {
      final slowStart = Completer<void>();
      final slowFinish = Completer<http.Response>();
      var saveHits = 0;
      final client = KingoClient(
        school: const SchoolProfile(
          id: 'synthetic.quota',
          name: '合成学院',
          adapterId: 'builtin.kingo',
          origin: 'https://jw.synthetic.example',
          options: {'dataQuota': 1, 'dataWindowMs': 5000, 'supportsEvaluation': true},
        ),
        client: MockClient((req) async {
          if (req.url.path.contains('DataTable.jsp')) {
            if (!slowStart.isCompleted) slowStart.complete();
            return slowFinish.future;
          }
          if (req.url.path.contains('save.action')) {
            saveHits++;
            return http.Response('{"status":"200"}', 200);
          }
          return http.Response.bytes(
            utf8.encode('<table><tr><td>没有检索到记录</td></tr></table>'),
            200,
            headers: {'content-type': 'text/html; charset=utf-8'},
          );
        }),
      );
      addTearDown(client.dispose);

      // 占满 1/5s 的滑动窗口。
      final firstToken = EduCancelToken();
      final first = client.fetchEvaluationCourses(_round(), cancel: firstToken);
      await slowStart.future;
      slowFinish.complete(http.Response.bytes(
        utf8.encode('<table><tr><td>没有检索到记录</td></tr></table>'),
        200,
        headers: {'content-type': 'text/html; charset=utf-8'},
      ));
      await first;

      // 第二个请求排队中被局部取消：绝不发包，且后续正常请求仍可继续。
      final queuedCancel = EduCancelToken();
      final form = parseEvaluationForm(_sampleFormHtml(), _round(), _course(), formReferer: '/pj');
      final draft = buildEvaluationDraft(form, EvaluationPreset.full).draft!;
      final queued = client.submitEvaluation(form, draft, tempSave: false, cancel: queuedCancel);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      queuedCancel.cancel();
      final queuedOutcome = await queued;
      expect(queuedOutcome.status, EvaluationWriteStatus.notRun);
      expect(saveHits, 0);

      // 发送后中止：返回 uncertain 且迟到 Set-Cookie 不改 jar。
      final lateCookieFinish = Completer<http.Response>();
      final dispatchedClient = KingoClient(
        school: _school,
        client: MockClient((req) async => lateCookieFinish.future),
      );
      addTearDown(dispatchedClient.dispose);
      final sendCancel = EduCancelToken();
      final inflight = dispatchedClient.submitEvaluation(form, draft, tempSave: false, cancel: sendCancel);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      sendCancel.cancel();
      final inflightOutcome = await inflight;
      expect(inflightOutcome.status, EvaluationWriteStatus.uncertain);
      lateCookieFinish.complete(http.Response('{"status":"200"}', 200, headers: {'set-cookie': 'POISON=1; Path=/'}));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(dispatchedClient.jar.containsKey('POISON'), isFalse);

      // 底层连接异常在已发包后也必须归类 uncertain，不归入可重试 rejected。
      final ioClient = KingoClient(
        school: _school,
        client: MockClient((_) async => throw const SocketException('reset')),
      );
      addTearDown(ioClient.dispose);
      final ioOutcome = await ioClient.submitEvaluation(form, draft, tempSave: false);
      expect(ioOutcome.status, EvaluationWriteStatus.uncertain);
    });
  });
}
