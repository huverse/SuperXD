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

    test('parseEvaluationCourses 识别同课多教师、逆序操作链接、未知状态标记、JS Unicode 转义与分页校验', () {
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
      final rowUnknown = {
        ...row1,
        'kcdm': 'C103',
        'yhdm': 'C103',
        'kcmc': '合成未知状态课',
        'ypflag': '9',
        'yptwflag': '2',
      };
      // R1-03：故意把「删除暂存」(mode=1) 放在「评价」(mode=0) 之前，验证按语义选 mode=0。
      // R1-08：JS Unicode 转义 \u5408\u6210 必须解码为「合成」而非丢失反斜杠变成 u5408u6210。
      const unicodeLink = '''<a href="javascript:void(0)" onclick='parent.jxpj("{\\"kcdm\\":\\"C104\\",\\"yhdm\\":\\"C104\\",\\"kcmc\\":\\"\\u5408\\u6210\\x41\\",\\"jsid\\":\\"T04\\",\\"gh\\":\\"T04\\",\\"xm\\":\\"\\u6559\\u5e08\\",\\"skbjdm\\":\\"CLS04\\",\\"xf\\":\\"2\\",\\"pjlb_m\\":\\"01\\",\\"pjlbmc\\":\\"讲解\\",\\"sfzjjs\\":\\"1\\",\\"pjzt_m\\":\\"20\\",\\"zbmb_m\\":\\"001\\",\\"ypflag\\":\\"0\\",\\"yptwflag\\":\\"0\\"}","0")'>评价</a>''';
      final html = '''
      <table>
        <tr><td>1</td><td>${jxpjLink(row1, '1', '删除暂存')} ${jxpjLink(row1, '0', '评价')}</td></tr>
        <tr><td>2</td><td>${jxpjLink(row2, '0', '评价')}</td></tr>
        <tr><td>3</td><td name="pjdf">98</td><td>${jxpjLink(row3, '2', '查看')}</td></tr>
        <tr><td>4</td><td>${jxpjLink(rowUnknown, '0', '评价')}</td></tr>
        <tr><td>5</td><td>$unicodeLink</td></tr>
      </table>
      ''';
      final courses = parseEvaluationCourses(html, _round());
      expect(courses, hasLength(5));
      expect(courses[0].key, isNot(courses[1].key));
      expect((courses[0].tempSaved, courses[0].evaluated, courses[0].mode, courses[0].canEvaluate), (true, false, '0', true));
      expect((courses[1].tempSaved, courses[1].evaluated, courses[1].canEvaluate), (false, false, true));
      expect((courses[2].evaluated, courses[2].scoreText, courses[2].mode), (true, '98', '2'));
      expect((courses[3].statusKnown, courses[3].canEvaluate), (false, false));
      expect((courses[4].courseName, courses[4].teacherName), ('合成A', '教师'));

      expect(parseEvaluationCourses('<table><tr><td>没有检索到记录</td></tr></table>', _round()), isEmpty);
      // R1-08：仅表头、维护/无权页、残缺课程行、HTML 标签分隔分页总数、子串与字母后缀 tableId 及空态非零冲突均必须抛 FormatException。
      expect(() => parseEvaluationCourses('<table><tr><th>课程</th></tr></table>', _round()), throwsFormatException);
      expect(() => parseEvaluationCourses('<div>暂时维护中，暂无权限</div>', _round()), throwsFormatException);
      expect(() => parseEvaluationCourses('<div>暂无评教权限</div>', _round()), throwsFormatException);
      expect(() => parseEvaluationCourses('<div>暂无评教记录，共 12 条</div>', _round()), throwsFormatException);
      expect(() => parseEvaluationCourses('<div>暂无评教记录，共 012 条</div>', _round()), throwsFormatException);
      expect(() => parseEvaluationCourses('<div>暂无评教记录，共计 12 条</div>', _round()), throwsFormatException);
      expect(() => parseEvaluationCourses('<div>暂无评教记录，第 1/2 页</div>', _round()), throwsFormatException);
      expect(() => parseEvaluationCourses('<div>共计 0 条，页次：1/2</div>', _round()), throwsFormatException);
      expect(() => parseEvaluationCourses('<div>暂无评教记录，页次：1/2</div>', _round()), throwsFormatException);
      expect(() => parseEvaluationCourses('<table><tr><td>${jxpjLink({...row2, 'kcdm': ''}, '0', '评价')}</td></tr></table>', _round()), throwsFormatException);
      expect(() => parseEvaluationCourses('<table><tr><td>${jxpjLink(row2, '0', '评价')}</td></tr></table><span>共 <b>12</b> 条</span>', _round()), throwsFormatException);
      expect(() => parseEvaluationCourses('<table><tr><td>${jxpjLink(row2, '0', '评价')}</td></tr></table><span>第 1 / 2 页</span>', _round()), throwsFormatException);
      // R1-07：课程行归属其他轮次与跨轮次构造 GET 均抛 FormatException。
      expect(() => parseEvaluationCourses('<table><tr><td>${jxpjLink({...row2, 'pjlc': 'OTHER_ROUND'}, '0', '评价')}</td></tr></table>', _round()), throwsFormatException);
      expect(() => buildEvaluationFormQuery(_round(), _course()), returnsNormally);
      expect(() => buildEvaluationFormQuery(const EvaluationRound(xn: '2026', xq: '0', roundCode: 'OTHER', shortName: '', fullName: '', label: '', startTime: '', endTime: '', open: true, hasIndicator: true, hasQuestionnaire: false), _course()), throwsFormatException);
      // R1-03：缺失 yptwflag、缺失 mode 参数、同课冲突链接（未评+已评）均标记 statusKnown=false 禁止评价。
      final missingTempKey = Map<String, Object?>.from(row2)..remove('yptwflag');
      expect(parseEvaluationCourses('<table><tr><td>${jxpjLink(missingTempKey, '0', '评价')}</td></tr></table>', _round()).single.canEvaluate, isFalse);
      final escapedRow2 = jsonEncode(row2).replaceAll(r'\', r'\\').replaceAll('"', r'\"');
      expect(parseEvaluationCourses('''<table><tr><td><a onclick='parent.jxpj("$escapedRow2")'>评价</a></td></tr></table>''', _round()).single.canEvaluate, isFalse);
      expect(parseEvaluationCourses('<table><tr><td>${jxpjLink(row2, '0', '评价')} ${jxpjLink({...row2, 'ypflag': '1'}, '2', '查看')}</td></tr></table>', _round()).single.canEvaluate, isFalse);
      // R1-08：缺失 SetRootPath 配置、未知 tableId、数字/字母/小数后缀及前缀污染 tableId 均抛 FormatException。
      expect(() => resolveEvaluationTableId(_entryHtml, ''), throwsFormatException);
      expect(() => resolveEvaluationTableId('<script>getPjlcInfo.action; tableId=99999</script>', "G_SCHOOL_CODE='13322';G_Appraise_Method='false';"), throwsFormatException);
      expect(() => resolveEvaluationTableId('<script>getPjlcInfo.action; tableId=500589&fre=1</script>', "G_SCHOOL_CODE='13322';G_Appraise_Method='false';"), throwsFormatException);
      expect(() => resolveEvaluationTableId('<script>getPjlcInfo.action; tableId=50058abc&fre=1</script>', "G_SCHOOL_CODE='13322';G_Appraise_Method='false';"), throwsFormatException);
      expect(() => resolveEvaluationTableId('<script>getPjlcInfo.action; tableId=50058.0&fre=1</script>', "G_SCHOOL_CODE='13322';G_Appraise_Method='false';"), throwsFormatException);
      expect(() => resolveEvaluationTableId('<script>getPjlcInfo.action; tableId=50058-x&fre=1</script>', "G_SCHOOL_CODE='13322';G_Appraise_Method='false';"), throwsFormatException);
      expect(() => resolveEvaluationTableId('<script>getPjlcInfo.action; tableId=50058%31&fre=1</script>', "G_SCHOOL_CODE='13322';G_Appraise_Method='false';"), throwsFormatException);
      expect(() => resolveEvaluationTableId('<script>getPjlcInfo.action; ?tableId=50058,1&fre=1</script>', "G_SCHOOL_CODE='13322';G_Appraise_Method='false';"), throwsFormatException);
      expect(() => resolveEvaluationTableId('<script>getPjlcInfo.action; ?x=tableId=50058&fre=1</script>', "G_SCHOOL_CODE='13322';G_Appraise_Method='false';"), throwsFormatException);
      expect(() => resolveEvaluationTableId('<script>getPjlcInfo.action; other_tableId=50058&fre=1</script>', "G_SCHOOL_CODE='13322';G_Appraise_Method='false';"), throwsFormatException);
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

    test('parseEvaluationForm 校验评价对象绑定、模板、残缺题目与冲突 tmpsave 隐藏字段（R1-03/09）', () {
      final base = _sampleFormHtml();
      final wrongRound = parseEvaluationForm(base.replaceFirst('value="2026001"', 'value="9999999"'), _round(), _course(), formReferer: '/pj');
      expect((wrongRound.formIntegrityValid, wrongRound.canSubmit), (false, false));

      final wrongTemplate = parseEvaluationForm(base.replaceFirst('id="zbmb" name="zbmb" value="001"', 'id="zbmb" name="zbmb" value="999"'), _round(), _course(), formReferer: '/pj');
      expect((wrongTemplate.formIntegrityValid, wrongTemplate.canSubmit), (false, false));

      final wrongTeacher = parseEvaluationForm(
        base.replaceFirst('<input type="hidden" name="xn" value="2026">', '<input type="hidden" name="xn" value="2026"><input type="hidden" name="jsid" value="T_OTHER">'),
        _round(),
        _course(),
        formReferer: '/pj',
      );
      expect((wrongTeacher.formIntegrityValid, wrongTeacher.canSubmit), (false, false));

      final wrongClass = parseEvaluationForm(
        base.replaceFirst('<input type="hidden" name="xn" value="2026">', '<input type="hidden" name="xn" value="2026"><input type="hidden" name="skbjdm" value="CLS_OTHER">'),
        _round(),
        _course(),
        formReferer: '/pj',
      );
      expect((wrongClass.formIntegrityValid, wrongClass.canSubmit), (false, false));

      final missingIndicator = parseEvaluationForm(base.replaceFirst('id="pjxx2"', 'id="removed_pjxx2"'), _round(), _course(), formReferer: '/pj');
      expect((missingIndicator.formIntegrityValid, missingIndicator.canSubmit), (false, false));

      final missingQuestion = parseEvaluationForm(base.replaceFirst('id="td1"', 'id="removed_td1"'), _round(), _course(), formReferer: '/pj');
      expect((missingQuestion.formIntegrityValid, missingQuestion.canSubmit), (false, false));

      // R1-03 深化：追加冲突 pjlc、删除 #zbmb、非法 btflag="9"、低报 wjSize 隐匿第 3 题均必须阻断。
      final dupRoundConflict = parseEvaluationForm(
        base.replaceFirst('<input type="hidden" name="pjlc" value="2026001">', '<input type="hidden" name="pjlc" value="2026001"><input type="hidden" name="pjlc" value="OLD">'),
        _round(),
        _course(),
        formReferer: '/pj',
      );
      expect((dupRoundConflict.formIntegrityValid, dupRoundConflict.canSubmit), (false, false));

      final missingZbmb = parseEvaluationForm(base.replaceFirst('<input type="hidden" id="zbmb" name="zbmb" value="001">', ''), _round(), _course(), formReferer: '/pj');
      expect((missingZbmb.formIntegrityValid, missingZbmb.canSubmit), (false, false));

      final invalidBtflag = parseEvaluationForm(base.replaceFirst('btflag="0" maxlength="200"', 'btflag="9" maxlength="200"'), _round(), _course(), formReferer: '/pj');
      expect((invalidBtflag.formIntegrityValid, invalidBtflag.canSubmit), (false, false));

      final underReportedWj = parseEvaluationForm(
        base.replaceFirst('</tbody></table>\n\n  <input type="button" id="butSave"', '<tr id="tr2"><td>3. 附件</td></tr><tr><td id="td2" type="file"><input type="file" btflag="1"></td></tr></tbody></table>\n\n  <input type="button" id="butSave"'),
        _round(),
        _course(),
        formReferer: '/pj',
      );
      expect((underReportedWj.formIntegrityValid, underReportedWj.canSubmit), (false, false));

      // R1-03 追加：重复 id="td1" 掩盖第三道必填文件题、追加同名 zbmb=OLD、动态评分框占用 pjlc / totalcj 均阻断。
      final dupTdId = parseEvaluationForm(
        base.replaceFirst('</tbody></table>\n\n  <input type="button" id="butSave"', '<tr id="tr2"><td>3. 附件</td></tr><tr><td id="td1" type="file"><input type="file" btflag="1"></td></tr></tbody></table>\n\n  <input type="button" id="butSave"'),
        _round(),
        _course(),
        formReferer: '/pj',
      );
      expect((dupTdId.formIntegrityValid, dupTdId.canSubmit), (false, false));

      final dupTemplateConflict = parseEvaluationForm(
        base.replaceFirst('<input type="hidden" id="zbmb" name="zbmb" value="001">', '<input type="hidden" id="zbmb" name="zbmb" value="001"><input type="hidden" name="zbmb" value="OLD">'),
        _round(),
        _course(),
        formReferer: '/pj',
      );
      expect((dupTemplateConflict.formIntegrityValid, dupTemplateConflict.canSubmit), (false, false));

      // R1-03 深化：空模板冲突（zbmb=001 + zbmb=""；wjmb="" + wjmb=OLD）、动态控件占 jsgh/ypflag、重复业务题号 zbdm/tmbh 均阻断；
      // 真实青果初始空 wspjZbpjWjdcForm.zbmb_m="" 允许通过并由 overrides 填值。
      final emptyZbmbConflict = parseEvaluationForm(
        base.replaceFirst('<input type="hidden" id="zbmb" name="zbmb" value="001">', '<input type="hidden" id="zbmb" name="zbmb" value="001"><input type="hidden" name="zbmb" value="">'),
        _round(),
        _course(),
        formReferer: '/pj',
      );
      expect((emptyZbmbConflict.formIntegrityValid, emptyZbmbConflict.canSubmit), (false, false));

      final emptyWjmbConflict = parseEvaluationForm(
        base.replaceFirst('<input type="hidden" id="wjmb" name="wjmb" value="003">', '<input type="hidden" id="wjmb" name="wjmb" value=""><input type="hidden" name="wjmb" value="OLD">'),
        _round(),
        _course(),
        formReferer: '/pj',
      );
      expect((emptyWjmbConflict.formIntegrityValid, emptyWjmbConflict.canSubmit), (false, false));

      final normalEmptyOverride = parseEvaluationForm(
        base.replaceFirst('<input type="hidden" id="zbmb" name="zbmb" value="001">', '<input type="hidden" id="zbmb" name="zbmb" value="001"><input type="hidden" name="wspjZbpjWjdcForm.zbmb_m" value="">'),
        _round(),
        _course(),
        formReferer: '/pj',
      );
      expect((normalEmptyOverride.formIntegrityValid, normalEmptyOverride.canSubmit), (true, true));

      final scoreAsJsgh = parseEvaluationForm(base.replaceFirst('name="sel_scorecj0"', 'name="jsgh"'), _round(), _course(), formReferer: '/pj');
      expect((scoreAsJsgh.formIntegrityValid, scoreAsJsgh.canSubmit), (false, false));

      final scoreAsYpflag = parseEvaluationForm(base.replaceFirst('name="sel_scorecj0"', 'name="ypflag"'), _round(), _course(), formReferer: '/pj');
      expect((scoreAsYpflag.formIntegrityValid, scoreAsYpflag.canSubmit), (false, false));

      final dupIndicatorCode = parseEvaluationForm(base.replaceFirst('zbdm="0003"', 'zbdm="0001"'), _round(), _course(), formReferer: '/pj');
      expect((dupIndicatorCode.formIntegrityValid, dupIndicatorCode.canSubmit), (false, false));

      final dupQuestionCode = parseEvaluationForm(base.replaceFirst('tmbh="0012"', 'tmbh="0011"'), _round(), _course(), formReferer: '/pj');
      expect((dupQuestionCode.formIntegrityValid, dupQuestionCode.canSubmit), (false, false));

      final conflictingOptionCode = parseEvaluationForm(
        base.replaceFirst('id="wjr0_1" name="radio0" tmbh="0011"', 'id="wjr0_1" name="radio0" tmbh="0012"'),
        _round(),
        _course(),
        formReferer: '/pj',
      );
      expect((conflictingOptionCode.formIntegrityValid, conflictingOptionCode.canSubmit), (false, false));

      final scoreAsMode = parseEvaluationForm(base.replaceFirst('name="sel_scorecj0"', 'name="mode"'), _round(), _course(), formReferer: '/pj');
      expect((scoreAsMode.formIntegrityValid, scoreAsMode.canSubmit), (false, false));

      final scoreAsPjlc = parseEvaluationForm(base.replaceFirst('name="sel_scorecj0"', 'name="pjlc"'), _round(), _course(), formReferer: '/pj');
      expect((scoreAsPjlc.formIntegrityValid, scoreAsPjlc.canSubmit), (false, false));

      final scoreAsTotal = parseEvaluationForm(base.replaceFirst('name="sel_scorecj0"', 'name="totalcj"'), _round(), _course(), formReferer: '/pj');
      expect((scoreAsTotal.formIntegrityValid, scoreAsTotal.canSubmit), (false, false));

      // R1-09：上游表单若带冲突 tmpsave=1 隐藏字段或动态评分控件占用保留名，均标冲突禁提交，且序列化边界直接拒绝保留名。
      final conflictHtml = base.replaceFirst(
        '<input type="hidden" name="xn" value="2026">',
        '<input type="hidden" name="xn" value="2026"><input type="hidden" name="wspjZbpjWjdcForm.tmpsave" value="1">',
      );
      final conflictForm = parseEvaluationForm(conflictHtml, _round(), _course(), formReferer: '/pj');
      expect((conflictForm.hasConflictingTempSaveField, conflictForm.canSubmit), (true, false));
      const draft = EvaluationDraft(indicatorScores: {0: 5, 2: 4.5}, indicatorOptions: {1: '5@0002@01'}, questionSelections: {0: {'001'}});
      expect(validateEvaluationDraft(conflictForm, draft, tempSave: false).valid, isFalse);
      expect(buildEvaluationSubmitFields(conflictForm, draft, tempSave: false).where((e) => e.key.contains('tmpsave')), isEmpty);
      expect(buildEvaluationSubmitFields(conflictForm, draft, tempSave: true).where((e) => e.key == 'wspjZbpjWjdcForm.tmpsave'), hasLength(1));

      final injectedControlHtml = base.replaceFirst('name="sel_scorecj0"', 'name="wspjZbpjWjdcForm.tmpsave"');
      final injectedForm = parseEvaluationForm(injectedControlHtml, _round(), _course(), formReferer: '/pj');
      expect((injectedForm.hasConflictingTempSaveField, injectedForm.canSubmit), (true, false));
      expect(() => buildEvaluationSubmitFields(injectedForm, draft, tempSave: false), throwsFormatException);
      expect(() => buildEvaluationSubmitFields(scoreAsPjlc, draft, tempSave: false), throwsFormatException);
      expect(() => buildEvaluationSubmitFields(scoreAsTotal, draft, tempSave: false), throwsFormatException);
    });

    test('buildEvaluationSubmitFields 独立固定字节向量核对控件原顺序、选项间隐藏字段与特殊字符（R1-09）', () {
      const interleavedHtml = '''
      <form id="ActionForm">
        <input type="hidden" name="a" value="1">
        <input type="hidden" id="zbSize" name="zbSize" value="1">
        <input type="hidden" id="zbmb" name="zbmb" value="001">
        <input type="hidden" id="wjSize" name="wjSize" value="3">
        <input type="hidden" id="wjmb" name="wjmb" value="003">
        <table><tbody>
          <tr><td>1. 教学态度</td></tr>
          <tr><td id="pjxx0">
            <input type="hidden" name="mid" value="inCell">
            <input type="text" id="sel_scorecj0" name="sel_scorecj0" pjfs="01" zbdm="0001" djdm=" " mf="5" value="">
          </td></tr>
        </tbody></table>
        <input type="hidden" name="mid" value="x">
        <table><tbody>
          <tr id="tr0"><td>1. 单选</td></tr>
          <tr><td id="td0" type="radio">
            <input type="radio" id="r0_0" name="radio0" value="001" tmbh="0011" btflag="1"><label for="r0_0">甲</label>
            <input type="hidden" name="radio0" value="mid">
            <input type="radio" id="r0_1" name="radio0" value="002" tmbh="0011" btflag="1"><label for="r0_1">乙</label>
          </td></tr>
          <tr id="tr1"><td>2. 多选</td></tr>
          <tr><td id="td1" type="cbox">
            <input type="checkbox" id="c1_0" name="cbox1" value="01" tmbh="0013" btflag="0"><label for="c1_0">一</label>
            <input type="hidden" name="cbox1" value="between">
            <input type="checkbox" id="c1_1" name="cbox1" value="02" tmbh="0013" btflag="0"><label for="c1_1">二</label>
          </td></tr>
          <tr id="tr2"><td>3. 评语</td></tr>
          <tr><td id="td2" type="area"><textarea id="area2" name="area2" tmbh="0012" btflag="0" maxlength="200"></textarea></td></tr>
        </tbody></table>
        <input type="hidden" name="tail" value="z">
        <input type="button" id="butSave" value="提交">
      </form>
      ''';
      final form = parseEvaluationForm(interleavedHtml, _round(), _course(), formReferer: '/pj');
      const draft = EvaluationDraft(
        indicatorScores: {0: 4.5},
        questionSelections: {0: {'002'}, 1: {'01', '02'}},
        questionTexts: {2: 'A@#@B;C'},
      );
      // 100% 静态固定编码字节向量（零动态拼接编码），核对选项间隐藏字段原位顺序：radio0=mid&radio0=002 与 cbox1=01&cbox1=between&cbox1=02。
      const expectedSubmit =
          'a=1&zbSize=1&zbmb=001&wjSize=3&wjmb=003'
          '&mid=inCell&sel_scorecj0=4.5&mid=x'
          '&radio0=mid&radio0=002'
          '&cbox1=01&cbox1=between&cbox1=02'
          '&area2=A%40%23%40B%3BC&tail=z'
          '&wspjZbpjWjdcForm.commitZB=4.5%400001%40+%3B'
          '&wspjZbpjWjdcForm.commitWJSelect=0011%40%23%40002%3B0013%40%23%4001%3B0013%40%23%4002%3B'
          '&wspjZbpjWjdcForm.commitWJText=0012%40%23%40A%2540%2523%2540B%253BC%3B'
          '&wspjZbpjWjdcForm.zbmb_m=001&wspjZbpjWjdcForm.wjmb_m=003&totalcj=4.5';
      expect(encodeOrderedForm(buildEvaluationSubmitFields(form, draft, tempSave: false)), expectedSubmit);
      expect(
        encodeOrderedForm(buildEvaluationSubmitFields(form, draft, tempSave: true)),
        '$expectedSubmit&wspjZbpjWjdcForm.tmpsave=1',
      );

      // R1-09 回归验证：含空值未选单选/多选节点（value=""）时绝不触发整组回退造成重复字段。
      const emptyOptionHtml = '''
      <form id="ActionForm">
        <input type="hidden" id="zbSize" name="zbSize" value="1">
        <input type="hidden" id="zbmb" name="zbmb" value="001">
        <input type="hidden" id="wjSize" name="wjSize" value="2">
        <input type="hidden" id="wjmb" name="wjmb" value="003">
        <table><tbody>
          <tr><td>1. 教学态度</td></tr>
          <tr><td id="pjxx0"><input type="text" id="sel_scorecj0" name="sel_scorecj0" pjfs="01" zbdm="0001" djdm=" " mf="5" value=""></td></tr>
        </tbody></table>
        <table><tbody>
          <tr id="tr0"><td>1. 单选含空值</td></tr>
          <tr><td id="td0" type="radio">
            <input type="radio" id="r0_0" name="radio0" value="001" tmbh="0011" btflag="1"><label for="r0_0">5分</label>
            <input type="hidden" name="radio0" value="mid">
            <input type="radio" id="r0_1" name="radio0" value="" tmbh="0011" btflag="1"><label for="r0_1">无</label>
          </td></tr>
          <tr id="tr1"><td>2. 多选含空值</td></tr>
          <tr><td id="td1" type="cbox">
            <input type="checkbox" id="c1_0" name="cbox1" value="01" tmbh="0013" btflag="0"><label for="c1_0">一</label>
            <input type="checkbox" id="c1_1" name="cbox1" value="" tmbh="0013" btflag="0"><label for="c1_1">空</label>
          </td></tr>
        </tbody></table>
        <input type="button" id="butSave" value="提交">
      </form>
      ''';
      final emptyOptForm = parseEvaluationForm(emptyOptionHtml, _round(), _course(), formReferer: '/pj');
      const emptyOptDraft = EvaluationDraft(
        indicatorScores: {0: 5},
        questionSelections: {0: {'001'}, 1: {'01'}},
      );
      expect(
        encodeOrderedForm(buildEvaluationSubmitFields(emptyOptForm, emptyOptDraft, tempSave: false)),
        'zbSize=1&zbmb=001&wjSize=2&wjmb=003&sel_scorecj0=5&radio0=001&radio0=mid&cbox1=01'
        '&wspjZbpjWjdcForm.commitZB=5%400001%40+%3B'
        '&wspjZbpjWjdcForm.commitWJSelect=0011%40%23%40001%3B0013%40%23%4001%3B'
        '&wspjZbpjWjdcForm.commitWJText=&wspjZbpjWjdcForm.zbmb_m=001&wspjZbpjWjdcForm.wjmb_m=003&totalcj=5',
      );
    });

    test('parseEvaluationSaveResponse 严格白名单与可重试判定（R1-01 + P2-04）', () {
      final ok = parseEvaluationSaveResponse('{"status":"200","message":"操作成功!"}', tempSave: false);
      expect((ok.status, ok.canRetry, ok.terminal, ok.terminalReason), (EvaluationWriteStatus.confirmed, false, false, null));

      for (final doneMsg in ['该课程已评过', '该课程已完成评价', '不能重复评价']) {
        final alreadyDone = parseEvaluationSaveResponse('{"status":"500","message":"$doneMsg"}', tempSave: false);
        expect(
          (alreadyDone.status, alreadyDone.canRetry, alreadyDone.terminal, alreadyDone.terminalReason),
          (EvaluationWriteStatus.rejected, false, true, EvaluationTerminalReason.alreadyEvaluated),
          reason: doneMsg,
        );
      }

      final closed = parseEvaluationSaveResponse('{"status":"403","message":"评价已截止"}', tempSave: false);
      expect((closed.status, closed.canRetry, closed.terminal, closed.terminalReason), (EvaluationWriteStatus.rejected, false, true, EvaluationTerminalReason.roundClosed));

      final outOfRange = parseEvaluationSaveResponse('{"status":"500","message":"评分不在允许范围内"}', tempSave: false);
      expect((outOfRange.status, outOfRange.canRetry, outOfRange.terminal), (EvaluationWriteStatus.rejected, true, false));

      final retryableReject = parseEvaluationSaveResponse('{"status":"400","message":"学号20260001参数不能为空"}', tempSave: false);
      expect((retryableReject.status, retryableReject.canRetry), (EvaluationWriteStatus.rejected, true));
      expect(retryableReject.message, isNot(contains('20260001')));

      for (final ambiguous in [
        '{}',
        '{"status":"200","message":null}',
        '{"message":"无状态码"}',
        '{"status":"999","message":"未知状态"}',
        '{"status":"500","message":""}',
        '{"status":"500","message":"提交成功但回调失败"}',
        '{"status":"500","message":"已保存，返回结果超时"}',
        '{"status":"500","message":"事务结果未知"}',
        '{"status":"500","message":"评价已入库，返回参数异常"}',
        '{"status":"500","message":"写入完成，响应格式错误"}',
        '{"status":"500","message":"评价已落库：回执编号不能为空"}',
        '{"status":"500","message":"评价已生效,通知收件人不能为空"}',
        '{"status":"500","message":"评价结果不确定：评语未填"}',
        '{"status":"500","message":{"state":"unknown"}}',
        '<html>截断响应',
        '',
      ]) {
        final out = parseEvaluationSaveResponse(ambiguous, tempSave: false);
        expect((out.status, out.canRetry), (EvaluationWriteStatus.uncertain, false), reason: ambiguous);
      }
    });

    test('预设与校规：禁止静默降分、拦截 4.99 绕过、校端草稿保护与评语仅填必填题（R1-04/05 + L1-5 + P2-02）', () {
      final forbidTop = parseEvaluationForm(_sampleFormHtml(forbidAllTop: true), _round(), _course(), formReferer: '/pj');
      expect(forbidTop.forbidAllTop, isTrue);
      expect(evaluationPresetBlockedReason(forbidTop, EvaluationPreset.full), isNotNull);
      expect(evaluationPresetBlockedReason(forbidTop, EvaluationPreset.custom, customRatio: 1.0), isNotNull);
      expect(buildEvaluationDraft(forbidTop, EvaluationPreset.full).ok, isFalse);
      // R1-04：自定义 100% 遇禁止全优绝不静默降分，必须跳过。
      expect(buildEvaluationDraft(forbidTop, EvaluationPreset.custom, customRatio: 1.0).ok, isFalse);
      // R1-04：手填 4.99、5、5 必须被精度校验阻断，不得四舍五入成 5 绕过防全优。
      const bypassDraft = EvaluationDraft(
        indicatorScores: {0: 4.99, 2: 5.0},
        indicatorOptions: {1: '5@0002@01'},
        questionSelections: {0: {'001'}},
      );
      expect(validateEvaluationDraft(forbidTop, bypassDraft, tempSave: false).valid, isFalse);
      // 非有限值阻断。
      const nanDraft = EvaluationDraft(
        indicatorScores: {0: double.nan, 2: double.infinity},
        indicatorOptions: {1: '5@0002@01'},
        questionSelections: {0: {'001'}},
      );
      expect(validateEvaluationDraft(forbidTop, nanDraft, tempSave: false).valid, isFalse);

      // R1-04：禁止全同下，混合数值 5 与等级 5分也必须检出全同。
      final forbidSame = parseEvaluationForm(_sampleFormHtml(forbidAllSame: true), _round(), _course(), formReferer: '/pj');
      const mixedAllSame = EvaluationDraft(
        indicatorScores: {0: 5.0, 2: 5.0},
        indicatorOptions: {1: '5@0002@01'},
        questionSelections: {0: {'001'}},
      );
      expect(validateEvaluationDraft(forbidSame, mixedAllSame, tempSave: false).valid, isFalse);
      final varied = buildEvaluationDraft(forbidTop, EvaluationPreset.excellentVaried);
      expect(varied.ok, isTrue);
      expect(varied.draft!.indicatorScores[2], 4.5);
      expect(varied.draft!.totalScore(forbidTop), 14.5);

      // R1-04 深化：非整数上限 5.4（步长 1）精确满分 5.4；滑块上限 5 步长 0.7 不可达满分跳过；
      // 等级选项 4.99@0002@01 精度异常或缺失 djdm="01" 编码不一致均阻断提交。
      final fracMaxHtml = _sampleFormHtml().replaceFirst('onblur="Blur_me(5,1,0)"', 'onblur="Blur_me(5.4,1,0)"');
      final fracMaxForm = parseEvaluationForm(fracMaxHtml, _round(), _course(), formReferer: '/pj');
      final fracDraft = buildEvaluationDraft(fracMaxForm, EvaluationPreset.full);
      expect(fracDraft.ok, isTrue);
      expect(fracDraft.draft!.indicatorScores[0], 5.4);
      expect(fracDraft.draft!.totalScore(fracMaxForm), 15.4);

      final oddStepHtml = _sampleFormHtml().replaceFirst('step="0.5"', 'step="0.7"');
      final oddStepForm = parseEvaluationForm(oddStepHtml, _round(), _course(), formReferer: '/pj');
      expect(buildEvaluationDraft(oddStepForm, EvaluationPreset.full).ok, isFalse);

      final badRadioScore = parseEvaluationForm(_sampleFormHtml().replaceFirst('value="5@0002@01"', 'value="4.99@0002@01"'), _round(), _course(), formReferer: '/pj');
      expect((badRadioScore.formIntegrityValid, badRadioScore.canSubmit), (false, false));

      final missingDjdmHtml = _sampleFormHtml(forbidAllTop: true).replaceFirst('djdm="01" value="5@0002@01"', 'djdm="" value="5@0002@01"');
      final missingDjdmForm = parseEvaluationForm(missingDjdmHtml, _round(), _course(), formReferer: '/pj');
      expect((missingDjdmForm.formIntegrityValid, missingDjdmForm.canSubmit), (false, false));

      // R1-04 严格三段等级值：残缺编码、缺失分值、尾随空格、超精度小数与溢出巨值均阻断，绝不回退标签文本（5分）或触发十分位溢出。
      for (final brokenValue in ['5@OLD', '5@@01', '5@0002@', '@0002@01', '5.0 @0002@01', '5.00000001@0002@01', '10000000000000000000@0002@01']) {
        final brokenForm = parseEvaluationForm(
          _sampleFormHtml().replaceFirst('value="5@0002@01"', 'value="$brokenValue"'),
          _round(),
          _course(),
          formReferer: '/pj',
        );
        expect((brokenForm.formIntegrityValid, brokenForm.canSubmit), (false, false), reason: brokenValue);
      }

      // R1-05：列表未标暂存但校端表单已有暂存回显时，未经授权覆盖必须跳过。
      final echoForm = parseEvaluationForm(_sampleFormHtml(tempSavedEcho: true), _round(), _course(tempSaved: false), formReferer: '/pj');
      expect(buildEvaluationDraft(echoForm, EvaluationPreset.full, allowOverwriteDraft: false).ok, isFalse);
      expect(buildEvaluationDraft(echoForm, EvaluationPreset.full, allowOverwriteDraft: true).ok, isTrue);

      // R1-05 & L1-5：同时含必填和选填文字题时，评语仅填必填题、不写选填题、按原文拒收超长（含尾空格不裁剪）。
      final mixedTextHtml = _sampleFormHtml(includeRequiredText: false).replaceFirst(
        '</tbody></table>\n\n  <input type="button" id="butSave"',
        '''
        <tr id="tr2"><td>3. 必填收获(必填)</td></tr>
        <tr><td id="td2" type="area"><textarea id="area2" name="area2" tmbh="0015" btflag="1" maxlength="10"></textarea></td></tr>
        </tbody></table>\n\n  <input type="button" id="butSave"''',
      ).replaceFirst('id="wjSize" name="wjSize" value="2"', 'id="wjSize" name="wjSize" value="3"');
      final mixedForm = parseEvaluationForm(mixedTextHtml, _round(), _course(), formReferer: '/pj');
      final builtWithComment = buildEvaluationDraft(mixedForm, EvaluationPreset.full, commentText: '收获很多');
      expect(builtWithComment.ok, isTrue);
      expect(builtWithComment.draft!.questionTexts[2], '收获很多');
      expect(builtWithComment.draft!.questionTexts[1], isNull);
      final overLong = buildEvaluationDraft(mixedForm, EvaluationPreset.full, commentText: '这是一段超过十个字限制的评语');
      expect(overLong.ok, isFalse);
      final overLongWithTrailingSpace = buildEvaluationDraft(mixedForm, EvaluationPreset.full, commentText: '${'赞' * 10} ');
      expect(overLongWithTrailingSpace.ok, isFalse);

      // P2-02：剩余 24 小时 30 分钟按分钟向上取整显示 2 天。
      final roundWithTime = _round();
      expect(roundWithTime.remainingDays(DateTime(2027, 1, 7, 19, 30)), 2);
      expect(roundWithTime.remainingDays(DateTime(2027, 1, 8, 19, 30)), 1);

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
    test('直接 406 与跳转 406、超 4MiB 响应、合法回显含登录词与取消回收限流槽（R1-01/10/13 + P2-03）', () async {
      final form = parseEvaluationForm(_sampleFormHtml(), _round(), _course(), formReferer: '/pj');
      final draft = buildEvaluationDraft(form, EvaluationPreset.full).draft!;

      // 直接 406 与跳转 406 在读、暂存、提交路径均识别 RATE_LIMITED。
      for (final resp in [
        http.Response('too frequent', 406),
        http.Response('', 302, headers: {'location': '/jwweb/frame/errors/406.jsp'}),
      ]) {
        final c = KingoClient(school: _school, client: MockClient((_) async => resp));
        addTearDown(c.dispose);
        await expectLater(
          () => c.fetchEvaluationCourses(_round()),
          throwsA(isA<KingoCallException>().having((e) => e.failure.code, 'code', GatewayCode.rateLimited)),
        );
        final tmp = await c.submitEvaluation(form, draft, tempSave: true);
        expect((tmp.status, tmp.gatewayCode), (EvaluationWriteStatus.rejected, GatewayCode.rateLimited));
        final sub = await c.submitEvaluation(form, draft, tempSave: false);
        expect((sub.status, sub.gatewayCode), (EvaluationWriteStatus.rejected, GatewayCode.rateLimited));
      }

      // R1-01：已派发后响应超过 4 MiB（CampusHttpTooLarge -> FormatException）必须归类 uncertain 禁止重试。
      final hugeBytes = List<int>.filled(KingoClient.pageLimit + 1024, 0x20);
      final hugeClient = KingoClient(
        school: _school,
        client: MockClient((_) async => http.Response.bytes(hugeBytes, 200)),
      );
      addTearDown(hugeClient.dispose);
      final hugeRes = await hugeClient.submitEvaluation(form, draft, tempSave: false);
      expect((hugeRes.status, hugeRes.canRetry), (EvaluationWriteStatus.uncertain, false));

      // R1-10：合法评价表单暂存评语含「请重新登录」以及两段合法脚本之间的普通正文含「如遇异常请重新登录」均不得误判会话失效；
      // 真正登录失效页（含 location.replace / location.assign / 无引号登录 action）仍抛 SESSION_EXPIRED。
      final echoLoginWordHtml = _sampleFormHtml(tempSavedEcho: true).replaceFirst('示例意见', '如果系统提示请重新登录请刷新');
      final crossScriptBenignHtml = '<script>var a=1;</script><p>如遇异常请重新登录</p>${_sampleFormHtml()}<script>var b=2;</script>';
      final benignOnloadAlertHtml = _sampleFormHtml().replaceFirst('<body>', '<body onload="alert(\'如遇异常请重新登录\')">');
      for (final benign in [echoLoginWordHtml, crossScriptBenignHtml, benignOnloadAlertHtml]) {
        final benignClient = KingoClient(
          school: _school,
          client: MockClient((_) async => http.Response.bytes(
            utf8.encode(benign),
            200,
            headers: {'content-type': 'text/html; charset=utf-8'},
          )),
        );
        addTearDown(benignClient.dispose);
        final parsed = await benignClient.fetchEvaluationForm(_round(), _course());
        expect(parsed.indicators, hasLength(3));
      }

      for (final expiredHtml in [
        "<html><script>alert('请重新登录');location.href='/cas/login';</script></html>",
        "<html><script>alert('请重新登录');location.href='/cas/login';</script><form id='ActionForm'></form></html>",
        "<html><script>location.replace('/cas/login');</script><form id='ActionForm'></form></html>",
        "<html><script>location.assign('/cas/logon');</script><form id='ActionForm'></form></html>",
        "<html><body onload=\"location.href='/cas/login'\"><form id='ActionForm'></form></body></html>",
        "<html><meta http-equiv='refresh' content='0;url=/cas/login'><form id='ActionForm'></form></html>",
        "<html><form id='ActionForm' action='/cas/logon.action'></form></html>",
        "<html><form action=/cas/logon.action></form><form id='ActionForm'></form></html>",
      ]) {
        final expiredClient = KingoClient(
          school: _school,
          client: MockClient((_) async => http.Response.bytes(
            utf8.encode(expiredHtml),
            200,
            headers: {'content-type': 'text/html; charset=utf-8'},
          )),
        );
        addTearDown(expiredClient.dispose);
        await expectLater(
          () => expiredClient.fetchEvaluationForm(_round(), _course()),
          throwsA(isA<KingoCallException>().having((e) => e.failure.code, 'code', GatewayCode.sessionExpired)),
          reason: expiredHtml,
        );
      }

      // P2-03：排队中被取消的请求必须回收预约槽，不让第三次请求多等一个窗口。
      var now = Duration.zero;
      final waits = <Duration>[];
      final waitGate = Completer<void>();
      final pacingClient = KingoClient(
        school: const SchoolProfile(
          id: 'synthetic.pacing',
          name: '合成学院',
          adapterId: 'builtin.kingo',
          origin: 'https://jw.synthetic.example',
          options: {'dataQuota': 1, 'dataWindowMs': 5000, 'supportsEvaluation': true},
        ),
        elapsed: () => now,
        waitForPacing: (d) async {
          waits.add(d);
          if (waits.length == 1) return waitGate.future;
          now += d;
        },
        client: MockClient((_) async => http.Response.bytes(
          utf8.encode('<table><tr><td>没有检索到记录</td></tr></table>'),
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        )),
      );
      addTearDown(pacingClient.dispose);
      await pacingClient.fetchEvaluationCourses(_round());
      final cancelSecond = EduCancelToken();
      final second = pacingClient.fetchEvaluationCourses(_round(), cancel: cancelSecond);
      await Future<void>.delayed(Duration.zero);
      cancelSecond.cancel();
      await expectLater(second, throwsA(isA<http.RequestAbortedException>()));
      // 第三次只应等待剩余 1 个窗口（5s），而非被取消请求占走的 10s。
      await pacingClient.fetchEvaluationCourses(_round());
      expect(waits, [const Duration(seconds: 5), const Duration(seconds: 5)]);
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
