import 'dart:convert';

import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:superxd/domain/evaluation.dart';

// 青果 S902（提交教学评价表）纯协议解析与表单序列化。
// 严格遵循 Stage 01 P0-5 与 R1-01/03/08/09：
// - 只接受已核实的 tableId 分支，缺 SetRootPath 配置或未知分支明确报错；
// - 正确反转义 HTML 实体 → JS 字符串（含 \uXXXX / \xXX）→ JSON，按操作语义选链接并校验状态白名单；
// - 严格校验单门表单对象绑定、题目完整性、控件原顺序与 tmpsave 控制字段唯一性；
// - 保存回执按白名单确认成功与明确拒收，其余一律归类 uncertain。

const _customNonDataTableSchools = {'10403', '12768', '11330'};
const _altTable5529056Schools = {'10843', '13791', '11305'};
const _verifiedTableIds = {'50058', '5529021', '5529056'};
const _validYpFlags = {'0', '1'};
const _validTempFlags = {'', '0', '1'};
const _validModes = {'0', '1', '2'};
const _validBtFlags = {'', '0', '1'};
const _reservedControlNames = {'wspjZbpjWjdcForm.tmpsave', 'tmpsave'};
const _reservedDynamicControlNames = {
  'wspjZbpjWjdcForm.tmpsave',
  'tmpsave',
  'wspjZbpjWjdcForm.commitZB',
  'wspjZbpjWjdcForm.commitWJSelect',
  'wspjZbpjWjdcForm.commitWJText',
  'wspjZbpjWjdcForm.zbmb_m',
  'wspjZbpjWjdcForm.wjmb_m',
  'wspjZbpjWjdcForm.pjlc',
  'wspjZbpjWjdcForm.xn',
  'wspjZbpjWjdcForm.xq',
  'wspjZbpjWjdcForm.kcdm',
  'wspjZbpjWjdcForm.jsid',
  'wspjZbpjWjdcForm.jsgh',
  'wspjZbpjWjdcForm.skbjdm',
  'wspjZbpjWjdcForm.pjlb_m',
  'wspjZbpjWjdcForm.pjzt_m',
  'wspjZbpjWjdcForm.ypflag',
  'wspjZbpjWjdcForm.yptwflag',
  'wspjZbpjWjdcForm.mode',
  'pjlc',
  'xn',
  'xq',
  'kcdm',
  'jsid',
  'jsgh',
  'skbjdm',
  'pjlb_m',
  'pjzt_m',
  'ypflag',
  'yptwflag',
  'sfyp',
  'mode',
  'zbmb',
  'wjmb',
  'zbmbdm',
  'wjmbdm',
  'zbSize',
  'wjSize',
  'totalcj',
  'menucode',
  'hidKey',
};

final _strictScoreToken = RegExp(r'^\d+(?:\.\d)?$');

String resolveEvaluationTableId(String entryHtml, String rootPathJs) {
  if (!entryHtml.contains('getPjlcInfo.action') && !entryHtml.contains('wspj_tjzbpj_wjdcb')) {
    throw const FormatException('教务评教入口页格式无法识别');
  }
  final schoolCode = RegExp(r'''G_SCHOOL_CODE\s*=\s*['"]([^'"]+)['"]''').firstMatch(rootPathJs)?.group(1)?.trim() ?? '';
  if (schoolCode.isEmpty) {
    throw const FormatException('缺少学校评教配置（G_SCHOOL_CODE）');
  }
  final appraiseMatch = RegExp(r'''G_Appraise_Method\s*=\s*['"]([^'"]+)['"]''').firstMatch(rootPathJs);
  final appraiseMethod = appraiseMatch?.group(1)?.trim().toLowerCase() ?? 'false';
  if (appraiseMethod != 'true' && appraiseMethod != 'false') {
    throw const FormatException('未识别的评教模式配置（G_Appraise_Method）');
  }

  if (_customNonDataTableSchools.contains(schoolCode)) {
    throw const FormatException('此学校使用定制评教页面，暂不支持');
  }
  String target;
  if (appraiseMethod == 'true') {
    target = '5529021';
  } else if (_altTable5529056Schools.contains(schoolCode)) {
    target = '5529056';
  } else {
    target = '50058';
  }
  final exactTableId = RegExp(
    r'''(?:^|[?&\s'"])tableId=''' + RegExp.escape(target) + r'''(?:$|[&'"\s;<>])''',
  ).hasMatch(entryHtml);
  if (!_verifiedTableIds.contains(target) || !exactTableId) {
    throw FormatException('未识别的评教表格配置（$target）');
  }
  return target;
}

List<EvaluationRound> parseEvaluationRounds(String body, {required String tableId}) {
  final trimmed = body.trim();
  if (trimmed.isEmpty || trimmed.contains('未定义评价轮次')) return const [];
  final fragment = html_parser.parseFragment(trimmed);
  final options = fragment.querySelectorAll('option');
  if (options.isEmpty) {
    throw const FormatException('评价轮次列表格式异常');
  }
  final rounds = <EvaluationRound>[];
  for (final opt in options) {
    final rawValue = (opt.attributes['value'] ?? '').trim();
    if (rawValue.isEmpty) continue;
    final decoded = _decodeJsonMap(rawValue);
    if (decoded == null) throw const FormatException('评价轮次数据格式异常');
    final roundCode = _str(decoded['lcdm']);
    final xn = _str(decoded['xn']);
    final xq = _str(decoded['xq_m']);
    if (roundCode.isEmpty || xn.isEmpty) continue;
    rounds.add(EvaluationRound(
      xn: xn,
      xq: xq,
      roundCode: roundCode,
      shortName: _str(decoded['lcjc']),
      fullName: _str(decoded['lcqc']),
      label: opt.text.trim(),
      startTime: _str(decoded['qsrq']),
      endTime: _str(decoded['jsrq']),
      open: _str(decoded['sfkpsj']) == '1',
      hasIndicator: _str(decoded['sfzbpj']) == '1',
      hasQuestionnaire: _str(decoded['sfwjpj']) == '1',
      scoreMode: _str(decoded['pjfsbz'], fallback: '0'),
      noticeRequired: _str(decoded['sfbd']) == '1',
      noticeSeconds: int.tryParse(_str(decoded['djs'])) ?? 0,
      tableId: tableId,
    ));
  }
  return rounds;
}

List<EvaluationCourse> parseEvaluationCourses(String body, EvaluationRound round) {
  final trimmed = body.trim();
  if (trimmed.isEmpty) throw const FormatException('评教课程列表为空响应');
  final doc = html_parser.parse(trimmed);
  final domText = (doc.body?.text ?? trimmed).replaceAll(RegExp(r'\s+'), ' ').trim();
  final links = doc.querySelectorAll('a[onclick*="jxpj("]');
  if (links.isEmpty) {
    final looksLikeError = domText.contains('维护') ||
        domText.contains('无权') ||
        domText.contains('权限') ||
        domText.contains('系统忙') ||
        domText.contains('出错') ||
        domText.contains('异常');
    // 统一先执行总数与分页冲突检查，避免「共 012 条」「共计 12 条」「第 1/2 页」被空态分支提前放行（R1-08）。
    final hasNonZeroTotal = RegExp(r'(?:总共|共计|共)\s*0*[1-9][0-9]*\s*(?:条|门)').hasMatch(domText);
    final hasMultiPage = RegExp(
      r'(?:第\s*[0-9]+\s*/\s*|页次[:：]\s*[0-9]+\s*/\s*)0*(?:[2-9][0-9]*|1[0-9]+)(?:\s*页)?|(?:总共|共计|共)\s*0*(?:[2-9][0-9]*|1[0-9]+)\s*页',
    ).hasMatch(domText);
    final hasExplicitEmpty = !looksLikeError &&
        !hasNonZeroTotal &&
        !hasMultiPage &&
        (domText.contains('没有检索到记录') ||
            domText.contains('暂无评价记录') ||
            domText.contains('暂无待评课程') ||
            domText.contains('暂无评教') ||
            RegExp(r'(?:总共|共计|共)\s*0+\s*(?:条|门)').hasMatch(domText));
    if (hasExplicitEmpty) return const [];
    throw const FormatException('评教课程列表数据不完整或格式异常');
  }

  // 按稳定课程键聚合同一行的多个操作链接（如「评价」「删除暂存」「查看」），按操作语义择优，同时拦截缺失字段、冲突状态与跨轮次混行（R1-03/07/08）。
  final orderedKeys = <String>[];
  final chosenByKey = <String, ({EvaluationCourse course, int priority})>{};
  final ypStatesByKey = <String, Set<String>>{};

  for (final link in links) {
    final onclick = link.attributes['onclick'] ?? '';
    final parsed = _extractJxpjCall(onclick);
    if (parsed == null) throw const FormatException('评教课程行参数无法解析');
    final (jsonMap, mode) = parsed;
    final courseCode = _str(jsonMap['kcdm']);
    final teacherId = _str(jsonMap['jsid']);
    final courseName = _str(jsonMap['kcmc']);
    if (courseCode.isEmpty || courseName.isEmpty || teacherId.isEmpty) {
      throw const FormatException('评教课程行缺少必要标识字段');
    }

    final rowRound = _str(jsonMap['pjlc']);
    final rowXn = _str(jsonMap['xn']);
    final rowXq = _str(jsonMap['xq']);
    if ((rowRound.isNotEmpty && rowRound != round.roundCode) ||
        (rowXn.isNotEmpty && rowXn != round.xn) ||
        (rowXq.isNotEmpty && rowXq != round.xq)) {
      throw const FormatException('评教课程列表归属轮次与当前轮次不一致');
    }

    final linkText = link.text.trim();
    final isDeleteDraftLink = linkText.contains('删除') || linkText.contains('撤销');

    final ypRaw = _str(jsonMap['ypflag']);
    final hasTempKey = jsonMap.containsKey('yptwflag');
    final tempRaw = hasTempKey ? _str(jsonMap['yptwflag']) : '';
    final statusKnown = _validYpFlags.contains(ypRaw) &&
        hasTempKey &&
        _validTempFlags.contains(tempRaw) &&
        mode != null &&
        _validModes.contains(mode) &&
        !isDeleteDraftLink;

    final row = link.parent?.parent;
    var scoreText = '';
    if (row != null) {
      for (final td in row.querySelectorAll('td')) {
        final name = (td.attributes['name'] ?? '').toLowerCase();
        if (name == 'pjdf' || name == 'pjjg' || name == 'score') {
          scoreText = td.text.trim();
          break;
        }
      }
    }

    final evaluated = ypRaw == '1';
    final tempSaved = tempRaw == '1';
    final course = EvaluationCourse(
      roundCode: rowRound.isNotEmpty ? rowRound : round.roundCode,
      xn: rowXn.isNotEmpty ? rowXn : round.xn,
      xq: rowXq.isNotEmpty ? rowXq : round.xq,
      courseCode: courseCode,
      displayCode: _str(jsonMap['yhdm']),
      courseName: courseName,
      teacherId: teacherId,
      teacherWorkNo: _str(jsonMap['gh']),
      teacherName: _str(jsonMap['xm']),
      classCode: _str(jsonMap['skbjdm']),
      credit: _str(jsonMap['xf']),
      categoryCode: _str(jsonMap['pjlb_m']),
      categoryName: _str(jsonMap['pjlbmc']),
      isLeadTeacher: _str(jsonMap['sfzjjs'], fallback: '1'),
      subjectCode: _str(jsonMap['pjzt_m'], fallback: round.subjectCode),
      templateCode: _str(jsonMap['zbmb_m']),
      evaluated: evaluated,
      tempSaved: tempSaved,
      mode: mode ?? '',
      scoreText: scoreText,
      statusKnown: statusKnown,
    );

    if (ypRaw.isNotEmpty) {
      ypStatesByKey.putIfAbsent(course.key, () => <String>{}).add(ypRaw);
    }

    final priority = isDeleteDraftLink
        ? 0
        : (!evaluated && mode == '0' && statusKnown && (linkText.contains('评价') || linkText.isEmpty))
        ? 30
        : (evaluated && statusKnown && (linkText.contains('查看') || mode == '2' || mode == '1'))
        ? 25
        : statusKnown
        ? 15
        : 5;

    final existing = chosenByKey[course.key];
    if (existing == null) {
      orderedKeys.add(course.key);
      chosenByKey[course.key] = (course: course, priority: priority);
    } else if (priority > existing.priority) {
      chosenByKey[course.key] = (course: course, priority: priority);
    }
  }

  final courses = [
    for (final key in orderedKeys)
      // 同一课程同时出现未评与已评冲突链接时，标记 statusKnown=false 禁止写入（R1-03）。
      (ypStatesByKey[key]?.length ?? 0) > 1
          ? chosenByKey[key]!.course.copyWith(statusKnown: false)
          : chosenByKey[key]!.course,
  ];

  // 分页与总数完整性核查基于 DOM 纯文本（可穿透 <b>12</b> 等标签，R1-08）。
  final totalMatch = RegExp(r'(?:总共|共)\s*(\d+)\s*(?:条|门)').firstMatch(domText);
  if (totalMatch != null) {
    final declaredTotal = int.tryParse(totalMatch.group(1)!) ?? 0;
    if (declaredTotal > courses.length) {
      throw const FormatException('评教课程列表存在未加载分页，暂不支持提交');
    }
  }
  final pageMatch = RegExp(r'第\s*(\d+)\s*/\s*(\d+)\s*页|页次[:：]\s*(\d+)\s*/\s*(\d+)').firstMatch(domText);
  if (pageMatch != null) {
    final totalPages = int.tryParse(pageMatch.group(2) ?? pageMatch.group(4) ?? '1') ?? 1;
    if (totalPages > 1) {
      throw const FormatException('评教课程列表超过一页，暂不支持部分加载');
    }
  }

  return courses;
}

String buildEvaluationFormQuery(EvaluationRound round, EvaluationCourse course) {
  if (course.roundCode != round.roundCode || course.xn != round.xn || course.xq != round.xq) {
    throw const FormatException('课程与当前评价轮次不匹配，已阻止读取评价表');
  }
  final pairs = <MapEntry<String, String>>[
    MapEntry('jsid', course.teacherId),
    MapEntry('sfzjjs', course.isLeadTeacher),
    MapEntry('jsgh', course.teacherWorkNo),
    MapEntry('jsxm', course.teacherName),
    MapEntry('pjlb_m', course.categoryCode),
    MapEntry('pjlbmc', course.categoryName),
    MapEntry('xn', course.xn),
    MapEntry('xq', course.xq),
    MapEntry('pjlc', course.roundCode),
    MapEntry('kcdm', course.courseCode),
    MapEntry('kcmc', course.courseName),
    MapEntry('xf', course.credit),
    MapEntry('sfzbpj', round.hasIndicator ? '1' : '0'),
    MapEntry('sfwjpj', round.hasQuestionnaire ? '1' : '0'),
    MapEntry('pjzt_m', course.subjectCode),
    MapEntry('pjfsbz', round.scoreMode),
    MapEntry('ypflag', course.evaluated ? '1' : '0'),
    MapEntry('mode', course.mode),
    MapEntry('yhdm', course.displayCode),
    MapEntry('skbjdm', course.classCode),
    const MapEntry('zbmbdm', ''),
    const MapEntry('wjmbdm', ''),
  ];
  return encodeOrderedForm(pairs);
}

EvaluationForm parseEvaluationForm(
  String body,
  EvaluationRound round,
  EvaluationCourse course, {
  required String formReferer,
}) {
  final doc = html_parser.parse(body);
  final formEl = doc.querySelector('form#ActionForm') ?? doc.querySelector('form[name="ActionForm"]');
  if (formEl == null) {
    throw const FormatException('教学评价表缺少主表单');
  }

  final hiddenFields = <MapEntry<String, String>>[];
  final hiddenValuesByName = <String, List<String>>{};
  var hasConflictingTempSaveField = false;
  for (final input in formEl.querySelectorAll('input')) {
    final type = (input.attributes['type'] ?? 'text').toLowerCase();
    final name = input.attributes['name'] ?? '';
    if (type != 'hidden' || name.isEmpty || input.attributes.containsKey('disabled')) continue;
    final val = input.attributes['value'] ?? '';
    if (_reservedControlNames.contains(name)) {
      if (val.trim().isNotEmpty && val.trim() != '0') {
        hasConflictingTempSaveField = true;
      }
      continue;
    }
    hiddenFields.add(MapEntry(name, val));
    hiddenValuesByName.putIfAbsent(name, () => <String>[]).add(val.trim());
  }

  final zbMbEl = formEl.querySelector('#zbmb');
  final wjMbEl = formEl.querySelector('#wjmb');
  final zbTemplateCode = zbMbEl?.attributes['value']?.trim() ?? '';
  final wjTemplateCode = wjMbEl?.attributes['value']?.trim() ?? '';

  // 核对单门评价表返回的全部同名隐藏身份字段与所请求轮次/课程/教师/教学班/类别/模板是否一致，拒绝重复冲突与缺失模板（R1-03）。
  var formIntegrityValid = true;
  String? integrityError;
  void failIntegrity(String reason) {
    if (formIntegrityValid) {
      formIntegrityValid = false;
      integrityError = reason;
    }
  }

  void expectHiddenMatch(List<String> names, String expected, String label) {
    final want = expected.trim();
    if (want.isEmpty) return;
    final observed = <String>{};
    for (final name in names) {
      for (final actual in hiddenValuesByName[name] ?? const <String>[]) {
        if (actual.isEmpty) continue;
        observed.add(actual);
        if (actual != want) {
          failIntegrity('评价表$label与所选课程不一致，已阻止提交');
          return;
        }
      }
    }
    if (observed.length > 1) {
      failIntegrity('评价表$label存在多个冲突值，已阻止提交');
    }
  }

  expectHiddenMatch(const ['pjlc', 'wspjZbpjWjdcForm.pjlc'], round.roundCode, '轮次');
  if (course.roundCode.isNotEmpty && course.roundCode != round.roundCode) {
    failIntegrity('课程与评价轮次不一致，已阻止提交');
  }
  expectHiddenMatch(const ['xn', 'wspjZbpjWjdcForm.xn'], course.xn, '学年');
  expectHiddenMatch(const ['xq', 'wspjZbpjWjdcForm.xq'], course.xq, '学期');
  expectHiddenMatch(const ['kcdm', 'wspjZbpjWjdcForm.kcdm'], course.courseCode, '课程');
  expectHiddenMatch(const ['jsid', 'wspjZbpjWjdcForm.jsid'], course.teacherId, '教师');
  expectHiddenMatch(const ['skbjdm', 'wspjZbpjWjdcForm.skbjdm'], course.classCode, '教学班');
  expectHiddenMatch(const ['pjlb_m', 'wspjZbpjWjdcForm.pjlb_m'], course.categoryCode, '评价类别');
  void checkTemplateUnique(String primaryName, String overrideName, String expected, String label) {
    final primaryRaw = hiddenValuesByName[primaryName] ?? const <String>[];
    if (primaryRaw.isNotEmpty) {
      final distinctPrimary = primaryRaw.toSet();
      if (distinctPrimary.length > 1 || distinctPrimary.any((v) => v != expected)) {
        failIntegrity('评价表$label存在多个冲突值，已阻止提交');
        return;
      }
    }
    // 真实青果表单允许 wspjZbpjWjdcForm.zbmb_m/wjmb_m 初始为空（提交时由 overrides 统一回填），但非空值必须与主模板一致。
    for (final val in hiddenValuesByName[overrideName] ?? const <String>[]) {
      if (val.isNotEmpty && val != expected) {
        failIntegrity('评价表$label存在多个冲突值，已阻止提交');
        return;
      }
    }
  }
  checkTemplateUnique('zbmb', 'wspjZbpjWjdcForm.zbmb_m', zbTemplateCode, '指标模板');
  checkTemplateUnique('wjmb', 'wspjZbpjWjdcForm.wjmb_m', wjTemplateCode, '问卷模板');
  if ((round.hasIndicator || course.templateCode.trim().isNotEmpty) && zbMbEl == null) {
    failIntegrity('评价表缺少指标模板标识，已阻止提交');
  } else if (course.templateCode.trim().isNotEmpty && zbTemplateCode != course.templateCode.trim()) {
    failIntegrity('评价表模板与列表不一致，已阻止提交');
  }

  final forbidAllTop = _isActiveLiteralGuard(body, 'dj1flag');
  final forbidAllSame = _isActiveLiteralGuard(body, 'sameflag');
  var unsupportedRequiredCount = 0;

  // 第一部分：指标式评价（zbtable）
  final indicators = <EvaluationIndicator>[];
  final rawZbSize = formEl.querySelector('#zbSize')?.attributes['value']?.trim();
  final parsedZbSize = rawZbSize == null || rawZbSize.isEmpty ? 0 : int.tryParse(rawZbSize);
  if (parsedZbSize == null) {
    failIntegrity('评价指标数量格式异常');
  }
  final zbSize = parsedZbSize ?? 0;
  if (zbSize < 0 || zbSize > evaluationMaxIndicators) {
    failIntegrity('评价指标数量超出安全上限');
  }
  if (zbTemplateCode.isNotEmpty && zbSize == 0) {
    failIntegrity('指标模板存在但缺少评价指标');
  }
  final safeZbSize = zbSize.clamp(0, evaluationMaxIndicators);
  final seenIndicatorCodes = <String>{};
  for (var i = 0; i < safeZbSize; i++) {
    final cell = formEl.querySelector('#pjxx$i');
    if (cell == null) {
      failIntegrity('评价指标项缺失，已阻止提交');
      continue;
    }
    final title = _cleanQuestionTitle(_precedingRowText(cell));
    final inputs = cell.querySelectorAll('input').where((el) => (el.attributes['type'] ?? 'text').toLowerCase() != 'hidden').toList();
    if (inputs.isEmpty) {
      unsupportedRequiredCount++;
      continue;
    }
    final first = inputs.first;
    final pjfs = (first.attributes['pjfs'] ?? '').trim();
    if (pjfs == '01' || pjfs == '03' || first.attributes['type'] == 'text' || first.attributes['type'] == 'range') {
      final scoreInput = formEl.querySelector('#sel_scorecj$i') ?? first;
      final inputName = scoreInput.attributes['name'] ?? 'sel_scorecj$i';
      if (_reservedControlNames.contains(inputName)) {
        hasConflictingTempSaveField = true;
      }
      if (_reservedDynamicControlNames.contains(inputName)) {
        failIntegrity('评价表控件名称与系统字段冲突，已阻止提交');
      }
      final inputType = (scoreInput.attributes['type'] ?? 'text').toLowerCase() == 'range'
          ? EvaluationIndicatorType.range
          : EvaluationIndicatorType.score;
      final mf = double.tryParse(scoreInput.attributes['mf']?.trim() ?? '') ?? 5.0;
      var minScore = double.tryParse(scoreInput.attributes['min']?.trim() ?? '') ?? 0.0;
      var maxScore = double.tryParse(scoreInput.attributes['max']?.trim() ?? '') ?? mf;
      final blur = RegExp(r'Blur_me\(\s*([0-9.]+)\s*,\s*([0-9.]+)\s*,').firstMatch(scoreInput.attributes['onblur'] ?? '');
      if (blur != null) {
        maxScore = double.tryParse(blur.group(1)!) ?? maxScore;
        minScore = double.tryParse(blur.group(2)!) ?? minScore;
      }
      if (!minScore.isFinite || !maxScore.isFinite || minScore < 0 || maxScore < minScore || maxScore > 1000) {
        failIntegrity('评价指标分值范围异常');
      }
      final step = double.tryParse(scoreInput.attributes['step']?.trim() ?? '') ?? 1.0;
      final rawVal = (scoreInput.attributes['value'] ?? '').trim();
      final initialScore = rawVal.isEmpty ? null : double.tryParse(rawVal);
      final code = (scoreInput.attributes['zbdm'] ?? '').trim();
      if (code.isEmpty) {
        failIntegrity('评价指标缺少编号');
      } else if (!seenIndicatorCodes.add(code)) {
        failIntegrity('评价指标编号重复，已阻止提交');
      }
      indicators.add(EvaluationIndicator(
        index: i,
        code: code,
        gradeCode: scoreInput.attributes['djdm'] ?? ' ',
        pjfs: pjfs.isEmpty ? '01' : pjfs,
        title: title,
        inputName: inputName,
        type: inputType,
        minScore: minScore,
        maxScore: maxScore,
        step: step > 0 && step.isFinite ? step : 1.0,
        initialScore: initialScore != null && initialScore.isFinite ? initialScore : null,
      ));
    } else {
      final radios = inputs.where((el) => (el.attributes['type'] ?? '').toLowerCase() == 'radio').toList();
      if (radios.isEmpty) {
        unsupportedRequiredCount++;
        continue;
      }
      if (radios.length > evaluationMaxOptionsPerItem) {
        failIntegrity('评价指标选项数量超出上限');
      }
      final inputName = radios.first.attributes['name'] ?? 'pjxx$i';
      if (_reservedControlNames.contains(inputName)) {
        hasConflictingTempSaveField = true;
      }
      if (_reservedDynamicControlNames.contains(inputName)) {
        failIntegrity('评价表控件名称与系统字段冲突，已阻止提交');
      }
      final code = (radios.first.attributes['zbdm'] ?? '').trim();
      if (code.isEmpty) {
        failIntegrity('评价指标缺少编号');
      } else if (!seenIndicatorCodes.add(code)) {
        failIntegrity('评价指标编号重复，已阻止提交');
      }
      final options = <EvaluationOption>[];
      String? initialSelected;
      for (final radio in radios.take(evaluationMaxOptionsPerItem)) {
        final id = radio.attributes['id'] ?? '';
        final labelEl = id.isEmpty ? null : formEl.querySelector('label[for="$id"]');
        final labelText = (labelEl?.text ?? '').trim();
        final value = radio.attributes['value'] ?? '';
        final djdm = (radio.attributes['djdm'] ?? '').trim();
        final radioCode = (radio.attributes['zbdm'] ?? '').trim();
        if (radioCode.isNotEmpty && code.isNotEmpty && radioCode != code) {
          failIntegrity('评价指标选项编号不一致，已阻止提交');
        }
        // R1-04：等级选项必须满足严格三段编码（十进制分值@zbdm@djdm），校验原文十进制格式与 0–1000 范围防止精度偏差与溢出。
        final valueParts = value.split('@');
        double? numericScore;
        if (valueParts.length != 3) {
          failIntegrity('评价指标选项格式异常，已阻止提交');
        } else {
          final rawScore = valueParts[0];
          final embeddedCode = valueParts[1].trim();
          final embeddedGrade = valueParts[2].trim();
          final parsedScore = _strictScoreToken.hasMatch(rawScore) ? double.tryParse(rawScore) : null;
          if (parsedScore == null || !isValidEvaluationScoreNumber(parsedScore)) {
            failIntegrity('评价指标选项分值异常，已阻止提交');
          } else {
            numericScore = parsedScore;
          }
          if (embeddedCode.isEmpty || (code.isNotEmpty && embeddedCode != code)) {
            failIntegrity('评价指标选项编号不一致，已阻止提交');
          }
          if (embeddedGrade.isEmpty || djdm.isEmpty || djdm != embeddedGrade) {
            failIntegrity('评价指标选项等级编码不一致，已阻止提交');
          }
        }
        if (radio.attributes.containsKey('checked')) initialSelected = value;
        options.add(EvaluationOption(
          value: value,
          label: labelText.isNotEmpty ? labelText : value,
          gradeCode: djdm,
          numericScore: numericScore,
          isTopGrade: djdm == '01',
        ));
      }
      final maxOpt = options.map((o) => o.numericScore).whereType<double>().fold<double>(0.0, (a, b) => a > b ? a : b);
      final minOpt = options.map((o) => o.numericScore).whereType<double>().fold<double>(maxOpt, (a, b) => a < b ? a : b);
      indicators.add(EvaluationIndicator(
        index: i,
        code: code,
        gradeCode: (radios.first.attributes['djdm'] ?? '').trim(),
        pjfs: pjfs.isEmpty ? '02' : pjfs,
        title: title,
        inputName: inputName,
        type: EvaluationIndicatorType.radio,
        minScore: minOpt,
        maxScore: maxOpt,
        options: options,
        initialOptionValue: initialSelected,
      ));
    }
  }

  // 第二部分：问卷式评价（wjtable）
  final questions = <EvaluationQuestion>[];
  final rawWjSize = formEl.querySelector('#wjSize')?.attributes['value']?.trim();
  final parsedWjSize = rawWjSize == null || rawWjSize.isEmpty ? 0 : int.tryParse(rawWjSize);
  if (parsedWjSize == null) {
    failIntegrity('问卷题目数量格式异常');
  }
  final wjSize = parsedWjSize ?? 0;
  if (wjSize < 0 || wjSize > evaluationMaxQuestions) {
    failIntegrity('问卷题目数量超出安全上限');
  }
  if (wjTemplateCode.isNotEmpty && wjSize == 0) {
    failIntegrity('问卷模板存在但缺少题目');
  }
  final safeWjSize = wjSize.clamp(0, evaluationMaxQuestions);
  final seenQuestionCodes = <String>{};
  for (var i = 0; i < safeWjSize; i++) {
    final td = formEl.querySelector('#td$i');
    if (td == null) {
      failIntegrity('问卷题目项缺失，已阻止提交');
      continue;
    }
    final tdType = (td.attributes['type'] ?? '').trim().toLowerCase();
    final titleRow = formEl.querySelector('#tr$i');
    final rawTitle = titleRow?.text ?? _precedingRowText(td);
    final title = _cleanQuestionTitle(rawTitle);

    if (tdType == 'area') {
      final area = formEl.querySelector('#area$i') ?? td.querySelector('textarea');
      if (area == null) {
        unsupportedRequiredCount++;
        continue;
      }
      final inputName = area.attributes['name'] ?? 'area$i';
      if (_reservedControlNames.contains(inputName)) {
        hasConflictingTempSaveField = true;
      }
      if (_reservedDynamicControlNames.contains(inputName)) {
        failIntegrity('评价表控件名称与系统字段冲突，已阻止提交');
      }
      final btRaw = (area.attributes['btflag'] ?? '').trim();
      if (!_validBtFlags.contains(btRaw)) {
        failIntegrity('问卷必填标记异常，已阻止提交');
      }
      final required = btRaw == '1';
      final maxLen = int.tryParse(area.attributes['maxlength']?.trim() ?? '') ?? 500;
      final code = (area.attributes['tmbh'] ?? '').trim();
      if (code.isEmpty) {
        failIntegrity('问卷文字题缺少题号');
      } else if (!seenQuestionCodes.add(code)) {
        failIntegrity('问卷题号重复，已阻止提交');
      }
      questions.add(EvaluationQuestion(
        index: i,
        code: code,
        title: title,
        type: EvaluationQuestionType.text,
        required: required,
        inputName: inputName,
        maxLength: maxLen > 0 ? maxLen : 500,
        initialText: area.text,
      ));
    } else if (tdType == 'radio' || tdType == 'cbox') {
      final inputs = td.querySelectorAll('input').where((el) => (el.attributes['type'] ?? 'text').toLowerCase() != 'hidden').toList();
      if (inputs.isEmpty) {
        unsupportedRequiredCount++;
        continue;
      }
      if (inputs.length > evaluationMaxOptionsPerItem) {
        failIntegrity('问卷题目选项数量超出上限');
      }
      final inputName = inputs.first.attributes['name'] ?? '$tdType$i';
      if (_reservedControlNames.contains(inputName)) {
        hasConflictingTempSaveField = true;
      }
      if (_reservedDynamicControlNames.contains(inputName)) {
        failIntegrity('评价表控件名称与系统字段冲突，已阻止提交');
      }
      final options = <EvaluationOption>[];
      final selected = <String>{};
      var required = false;
      var code = '';
      for (final inp in inputs.take(evaluationMaxOptionsPerItem)) {
        final id = inp.attributes['id'] ?? '';
        final labelEl = id.isEmpty ? null : formEl.querySelector('label[for="$id"]');
        final labelText = (labelEl?.text ?? '').trim();
        final value = inp.attributes['value'] ?? '';
        final btRaw = (inp.attributes['btflag'] ?? '').trim();
        if (!_validBtFlags.contains(btRaw)) {
          failIntegrity('问卷必填标记异常，已阻止提交');
        }
        if (btRaw == '1') required = true;
        final inpCode = (inp.attributes['tmbh'] ?? '').trim();
        if (inpCode.isNotEmpty) {
          if (code.isEmpty) {
            code = inpCode;
          } else if (inpCode != code) {
            failIntegrity('问卷题目选项题号不一致，已阻止提交');
          }
        }
        if (inp.attributes.containsKey('checked')) selected.add(value);
        options.add(EvaluationOption(
          value: value,
          label: labelText.isNotEmpty ? labelText : value,
          numericScore: _parseScoreLabel(labelText),
        ));
      }
      if (code.isEmpty) {
        failIntegrity('问卷选择题缺少题号');
      } else if (!seenQuestionCodes.add(code)) {
        failIntegrity('问卷题号重复，已阻止提交');
      }
      questions.add(EvaluationQuestion(
        index: i,
        code: code,
        title: title,
        type: tdType == 'cbox' ? EvaluationQuestionType.checkbox : EvaluationQuestionType.radio,
        required: required,
        inputName: inputName,
        options: options,
        initialSelected: selected,
      ));
    } else {
      if (td.innerHtml.contains("btflag='1'") || td.innerHtml.contains('btflag="1"') || td.querySelectorAll('input,select,textarea').isNotEmpty) {
        unsupportedRequiredCount++;
      }
    }
  }

  // 双向 DOM 完整性核对（R1-03）：同时校验单元格总数、题号唯一性与连续性，阻断重复 id（如两个 td1）或低报题数掩盖必填题。
  var actualZbNodes = 0;
  var actualWjNodes = 0;
  final actualZbIndices = <int>{};
  final actualWjIndices = <int>{};
  for (final td in formEl.querySelectorAll('td[id]')) {
    final id = td.attributes['id'] ?? '';
    if (id.startsWith('pjxx')) {
      final idx = int.tryParse(id.substring(4));
      if (idx != null) {
        actualZbNodes++;
        actualZbIndices.add(idx);
      }
    } else if (id.startsWith('td')) {
      final idx = int.tryParse(id.substring(2));
      if (idx != null) {
        actualWjNodes++;
        actualWjIndices.add(idx);
      }
    }
  }
  if (actualZbNodes != zbSize || actualZbIndices.length != zbSize) {
    failIntegrity('评价指标数量与声明不一致，已阻止提交');
  }
  if (actualWjNodes != wjSize || actualWjIndices.length != wjSize) {
    failIntegrity('问卷题目数量与声明不一致，已阻止提交');
  }

  if (indicators.isEmpty && questions.isEmpty) {
    throw const FormatException('教学评价表未包含任何评价题目');
  }
  if (round.hasIndicator && zbSize > 0 && indicators.length != zbSize) {
    failIntegrity('评价指标解析不完整');
  }
  if (round.hasQuestionnaire && wjSize > 0 && questions.length != wjSize) {
    failIntegrity('问卷题目解析不完整');
  }

  // 逐个成功控件记录原始 DOM 顺序（含题目单元格内嵌隐藏字段），并拒绝动态控件占用保留字段名（R1-09）。
  final controlSlots = _collectControlSlots(formEl, indicators, questions);

  final saveButton = formEl.querySelector('#butSave');
  final readOnly = course.evaluated || saveButton == null || saveButton.attributes.containsKey('disabled');

  return EvaluationForm(
    round: round,
    course: course,
    zbTemplateCode: zbTemplateCode,
    wjTemplateCode: wjTemplateCode,
    indicators: indicators,
    questions: questions,
    hiddenFields: hiddenFields,
    formReferer: formReferer,
    controlSlots: controlSlots,
    forbidAllTop: forbidAllTop,
    forbidAllSame: forbidAllSame,
    readOnly: readOnly,
    unsupportedRequiredCount: unsupportedRequiredCount,
    formIntegrityValid: formIntegrityValid,
    integrityError: integrityError,
    hasConflictingTempSaveField: hasConflictingTempSaveField,
  );
}

List<EvaluationControlSlot> _collectControlSlots(
  Element formEl,
  List<EvaluationIndicator> indicators,
  List<EvaluationQuestion> questions,
) {
  final indicatorByIndex = {for (final item in indicators) item.index: item};
  final questionByIndex = {for (final q in questions) q.index: q};
  final emittedInd = <int>{};
  final emittedQ = <int>{};
  final slots = <EvaluationControlSlot>[];

  void walk(Element el, {int? inIndicator, int? inQuestion}) {
    final tag = el.localName?.toLowerCase();
    final id = el.attributes['id'] ?? '';
    var nextInd = inIndicator;
    var nextQ = inQuestion;
    if (tag == 'td' && id.startsWith('pjxx')) {
      final idx = int.tryParse(id.substring(4));
      if (idx != null && indicatorByIndex.containsKey(idx)) nextInd = idx;
    } else if (tag == 'td' && id.startsWith('td')) {
      final idx = int.tryParse(id.substring(2));
      if (idx != null && questionByIndex.containsKey(idx)) nextQ = idx;
    }

    if (tag == 'input') {
      final type = (el.attributes['type'] ?? 'text').toLowerCase();
      final name = el.attributes['name'] ?? '';
      if (type == 'hidden') {
        if (name.isNotEmpty && !el.attributes.containsKey('disabled') && !_reservedControlNames.contains(name)) {
          slots.add(EvaluationControlSlot.hidden(name, el.attributes['value'] ?? ''));
        }
        return;
      }
      if (nextInd != null) {
        final item = indicatorByIndex[nextInd]!;
        if (item.type == EvaluationIndicatorType.radio && type == 'radio') {
          emittedInd.add(nextInd);
          slots.add(EvaluationControlSlot.indicator(nextInd, optionValue: el.attributes['value'] ?? ''));
        } else if (emittedInd.add(nextInd)) {
          slots.add(EvaluationControlSlot.indicator(nextInd));
        }
      } else if (nextQ != null) {
        final q = questionByIndex[nextQ]!;
        if ((q.type == EvaluationQuestionType.radio && type == 'radio') ||
            (q.type == EvaluationQuestionType.checkbox && type == 'checkbox')) {
          emittedQ.add(nextQ);
          slots.add(EvaluationControlSlot.question(nextQ, optionValue: el.attributes['value'] ?? ''));
        } else if (emittedQ.add(nextQ)) {
          slots.add(EvaluationControlSlot.question(nextQ));
        }
      }
      return;
    }
    if (tag == 'textarea') {
      if (nextQ != null && emittedQ.add(nextQ)) {
        slots.add(EvaluationControlSlot.question(nextQ));
      }
      return;
    }
    for (final child in el.children) {
      walk(child, inIndicator: nextInd, inQuestion: nextQ);
    }
  }

  walk(formEl);
  for (final item in indicators) {
    if (emittedInd.add(item.index)) slots.add(EvaluationControlSlot.indicator(item.index));
  }
  for (final q in questions) {
    if (emittedQ.add(q.index)) slots.add(EvaluationControlSlot.question(q.index));
  }
  return slots;
}

// 构造与 wspj_tjzbpj_wjdcb_pj.jsp 的 save()/saveSub() 一致的有序表单字段列表：
// 按原始 DOM 控件顺序输出，强制剥离上游 tmpsave 并由 tempSave 参数唯一决定控制字段（R1-09）。
List<MapEntry<String, String>> buildEvaluationSubmitFields(
  EvaluationForm form,
  EvaluationDraft draft, {
  required bool tempSave,
}) {
  final zbBuf = StringBuffer();
  var totalTenths = 0;
  for (final item in form.indicators) {
    if (item.type == EvaluationIndicatorType.radio) {
      final value = draft.indicatorOptions[item.index] ?? '';
      if (value.isNotEmpty) {
        zbBuf.write('$value;');
        final opt = item.options.where((o) => o.value == value).firstOrNull;
        if (opt?.numericScore case final score? when isValidEvaluationScoreNumber(score)) {
          totalTenths += (score * 10).round();
        }
      }
    } else {
      final score = draft.indicatorScores[item.index];
      if (score != null && isValidEvaluationScoreNumber(score)) {
        final formatted = formatEvaluationScore(score);
        zbBuf.write('$formatted@${item.code}@${item.gradeCode};');
        totalTenths += (score * 10).round();
      }
    }
  }

  final wjSelectBuf = StringBuffer();
  final wjTextBuf = StringBuffer();
  for (final q in form.questions) {
    switch (q.type) {
      case EvaluationQuestionType.radio:
      case EvaluationQuestionType.checkbox:
        final selected = draft.questionSelections[q.index] ?? const <String>{};
        for (final opt in q.options) {
          if (selected.contains(opt.value)) {
            wjSelectBuf.write('${q.code}@#@${opt.value};');
          }
        }
      case EvaluationQuestionType.text:
        final text = draft.questionTexts[q.index] ?? '';
        final encoded = text.isEmpty ? '' : Uri.encodeComponent(text);
        wjTextBuf.write('${q.code}@#@$encoded;');
    }
  }

  final commitZB = zbBuf.toString();
  final commitWJSelect = wjSelectBuf.toString();
  final commitWJText = wjTextBuf.toString();
  final totalText = totalTenths == 0 && commitZB.isEmpty ? '' : formatEvaluationScore(totalTenths / 10.0);

  final overrides = <String, String>{
    'wspjZbpjWjdcForm.commitZB': commitZB,
    'wspjZbpjWjdcForm.commitWJSelect': commitWJSelect,
    'wspjZbpjWjdcForm.commitWJText': commitWJText,
    'wspjZbpjWjdcForm.zbmb_m': form.zbTemplateCode,
    'wspjZbpjWjdcForm.wjmb_m': form.wjTemplateCode,
    'totalcj': totalText,
  };

  final fields = <MapEntry<String, String>>[];
  final seenOverride = <String>{};
  final indicatorByIndex = {for (final item in form.indicators) item.index: item};
  final questionByIndex = {for (final q in form.questions) q.index: q};

  void emitHidden(String name, String value) {
    if (_reservedControlNames.contains(name)) return;
    if (overrides.containsKey(name)) {
      if (seenOverride.add(name)) {
        fields.add(MapEntry(name, overrides[name]!));
      }
    } else {
      fields.add(MapEntry(name, value));
    }
  }

  void emitIndicator(EvaluationIndicator item, {String? optionValue}) {
    if (_reservedDynamicControlNames.contains(item.inputName)) {
      throw const FormatException('评价表动态控件名称与系统字段冲突');
    }
    if (item.type == EvaluationIndicatorType.radio) {
      final value = draft.indicatorOptions[item.index] ?? '';
      if (optionValue != null) {
        if (value.isNotEmpty && value == optionValue) fields.add(MapEntry(item.inputName, optionValue));
      } else if (value.isNotEmpty) {
        fields.add(MapEntry(item.inputName, value));
      }
    } else {
      final score = draft.indicatorScores[item.index];
      fields.add(MapEntry(item.inputName, score == null ? '' : formatEvaluationScore(score)));
    }
  }

  void emitQuestion(EvaluationQuestion q, {String? optionValue}) {
    if (_reservedDynamicControlNames.contains(q.inputName)) {
      throw const FormatException('评价表动态控件名称与系统字段冲突');
    }
    switch (q.type) {
      case EvaluationQuestionType.radio:
      case EvaluationQuestionType.checkbox:
        final selected = draft.questionSelections[q.index] ?? const <String>{};
        if (optionValue != null) {
          if (selected.contains(optionValue)) {
            fields.add(MapEntry(q.inputName, optionValue));
          }
        } else {
          for (final opt in q.options) {
            if (selected.contains(opt.value)) {
              fields.add(MapEntry(q.inputName, opt.value));
            }
          }
        }
      case EvaluationQuestionType.text:
        fields.add(MapEntry(q.inputName, draft.questionTexts[q.index] ?? ''));
    }
  }

  if (form.controlSlots.isNotEmpty) {
    for (final slot in form.controlSlots) {
      switch (slot.kind) {
        case EvaluationControlSlotKind.hidden:
          emitHidden(slot.name, slot.value);
        case EvaluationControlSlotKind.indicator:
          final item = indicatorByIndex[slot.index];
          if (item != null) emitIndicator(item, optionValue: slot.optionValue);
        case EvaluationControlSlotKind.question:
          final q = questionByIndex[slot.index];
          if (q != null) emitQuestion(q, optionValue: slot.optionValue);
      }
    }
  } else {
    for (final entry in form.hiddenFields) {
      emitHidden(entry.key, entry.value);
    }
    for (final item in form.indicators) {
      emitIndicator(item);
    }
    for (final q in form.questions) {
      emitQuestion(q);
    }
  }

  for (final entry in overrides.entries) {
    if (seenOverride.add(entry.key)) {
      fields.add(entry);
    }
  }

  if (tempSave) {
    fields.add(const MapEntry('wspjZbpjWjdcForm.tmpsave', '1'));
  }
  return fields;
}

String encodeOrderedForm(List<MapEntry<String, String>> fields) => fields
    .map((entry) => '${Uri.encodeQueryComponent(entry.key)}=${Uri.encodeQueryComponent(entry.value)}')
    .join('&');

// 保存回执严格白名单判定（R1-01 + P2-04）：
// - 仅 status == "200"（且显式 message 为字符串或省略）确认成功；
// - 先匹配明确锚定的已评终态（防止「该课程已完成评价」被「完成」抢先归为 uncertain），再拦截一切含入库/落库/写入/生效/不确定/超时/返回/响应语义的回执；
// - 仅精确锚定的前置校验字段模板归类可重试 rejected，杜绝任意前缀误重试。
const _ambiguousWriteHints = [
  '入库',
  '落库',
  '写入',
  '生效',
  '完成',
  '成功',
  '已保存',
  '已提交',
  '已写入',
  '超时',
  '未知',
  '不确定',
  '事务',
  '回调',
  '响应',
  '返回',
];

final _alreadyEvaluatedPattern = RegExp(
  r'^(?:该课程|此课程|当前课程|本课程)?(?:已|重复|不能再次|无需再次|不能重复)(?:完成)?评[价教][!！。]?$|^(?:该课程|此课程|当前课程|本课程)?已评过[!！。]?$|^重复提交[!！。]?$',
);
final _roundClosedPattern = RegExp(r'^(?:当前)?(?:评[价教](?:时间)?已(?:截止|结束|关闭)|不在评[价教]时间内|未开放评[价教]|评[价教]未(?:开始|开放))[!！。]?$');
final _definitePreCommitRejectPatterns = [
  RegExp(r'^(?:提交|请求)?参数(?:错误|异常|无效|不合法|缺失)[!！。]?$'),
  RegExp(r'^(?:数据|表单|评分|评价|参数)?(?:校验|验证)(?:失败|未通过)[!！。]?$'),
  RegExp(r'^(?:请填写|请先填写|请输入|请选择|存在)?(?:评价指标|评价项|指标|评分|分数|总分|分值|等级|评语|意见|建议|选项|问卷|必填项|题目|参数|学号[0-9]{1,20}参数)(?:不能为空|为必填项|必填|未填|未选)[!！。]?$'),
  RegExp(r'^(?:评分|分数|总分|分值|评语)(?:格式错误|不合法|超出范围|不在允许范围内|不能全为满分|不能全优|不能相同|超出字数限制|过长)[!！。]?$'),
];

EvaluationWriteOutcome parseEvaluationSaveResponse(String body, {required bool tempSave}) {
  final trimmed = body.trim();
  final uncertainMsg = tempSave ? '暂存结果未确认，请刷新核对' : '提交结果未确认，请刷新核对';
  if (trimmed.isEmpty) {
    return EvaluationWriteOutcome(status: EvaluationWriteStatus.uncertain, message: uncertainMsg, tempSave: tempSave);
  }
  try {
    final decoded = jsonDecode(trimmed);
    if (decoded is! Map) {
      return EvaluationWriteOutcome(status: EvaluationWriteStatus.uncertain, message: uncertainMsg, tempSave: tempSave);
    }
    final statusObj = decoded['status'];
    final status = statusObj == null ? '' : '$statusObj'.trim();
    final hasMessageKey = decoded.containsKey('message');
    final msgObj = decoded['message'];
    if (hasMessageKey && msgObj is! String) {
      return EvaluationWriteOutcome(status: EvaluationWriteStatus.uncertain, message: uncertainMsg, tempSave: tempSave);
    }
    final rawMessage = (msgObj as String? ?? '').trim();
    if (status == '200') {
      return EvaluationWriteOutcome(
        status: EvaluationWriteStatus.confirmed,
        message: tempSave ? '已暂存' : '已提交',
        tempSave: tempSave,
      );
    }
    if (status == '400' || status == '403' || status == '500') {
      if (_alreadyEvaluatedPattern.hasMatch(rawMessage)) {
        return EvaluationWriteOutcome(
          status: EvaluationWriteStatus.rejected,
          message: '该课程已完成评价，请刷新核对',
          tempSave: tempSave,
          retryable: false,
          terminalReason: EvaluationTerminalReason.alreadyEvaluated,
        );
      }
      if (_ambiguousWriteHints.any(rawMessage.contains)) {
        return EvaluationWriteOutcome(
          status: EvaluationWriteStatus.uncertain,
          message: uncertainMsg,
          tempSave: tempSave,
        );
      }
      if (_roundClosedPattern.hasMatch(rawMessage)) {
        return EvaluationWriteOutcome(
          status: EvaluationWriteStatus.rejected,
          message: '当前不在评价时间内',
          tempSave: tempSave,
          retryable: false,
          terminalReason: EvaluationTerminalReason.roundClosed,
        );
      }
      if (rawMessage.isNotEmpty && _definitePreCommitRejectPatterns.any((p) => p.hasMatch(rawMessage))) {
        return EvaluationWriteOutcome(
          status: EvaluationWriteStatus.rejected,
          message: tempSave ? '教务未接受暂存，请核对内容后重试' : '教务未接受本次评价，请重试',
          tempSave: tempSave,
          retryable: true,
        );
      }
    }
    return EvaluationWriteOutcome(
      status: EvaluationWriteStatus.uncertain,
      message: uncertainMsg,
      tempSave: tempSave,
    );
  } on FormatException {
    return EvaluationWriteOutcome(
      status: EvaluationWriteStatus.uncertain,
      message: uncertainMsg,
      tempSave: tempSave,
    );
  }
}

Map<String, Object?>? _decodeJsonMap(String raw) {
  try {
    final decoded = jsonDecode(raw);
    return decoded is Map ? decoded.cast<String, Object?>() : null;
  } catch (_) {
    return null;
  }
}

// 正确解析 JS 字符串字面量（含 \uXXXX、\xXX、\"、\'、\\、\n 等转义，R1-08）。
String _unescapeJsString(String raw) {
  final buf = StringBuffer();
  for (var i = 0; i < raw.length; i++) {
    final ch = raw[i];
    if (ch != r'\' || i + 1 >= raw.length) {
      buf.write(ch);
      continue;
    }
    final next = raw[++i];
    switch (next) {
      case 'u' when i + 4 < raw.length:
        final hex = raw.substring(i + 1, i + 5);
        final code = int.tryParse(hex, radix: 16);
        if (code != null) {
          buf.writeCharCode(code);
          i += 4;
        } else {
          buf.write(r'\u');
        }
      case 'x' when i + 2 < raw.length:
        final hex = raw.substring(i + 1, i + 3);
        final code = int.tryParse(hex, radix: 16);
        if (code != null) {
          buf.writeCharCode(code);
          i += 2;
        } else {
          buf.write(r'\x');
        }
      case 'n':
        buf.write('\n');
      case 'r':
        buf.write('\r');
      case 't':
        buf.write('\t');
      case '"':
      case "'":
      case r'\':
      case '/':
        buf.write(next);
      default:
        buf.write(next);
    }
  }
  return buf.toString();
}

(Map<String, Object?>, String?)? _extractJxpjCall(String onclick) {
  final start = onclick.indexOf('jxpj(');
  if (start < 0) return null;
  final args = onclick.substring(start + 5);
  if (args.isEmpty) return null;
  final quote = args[0];
  if (quote != '"' && quote != "'") return null;
  final rawJs = StringBuffer();
  var i = 1;
  var escaped = false;
  for (; i < args.length; i++) {
    final ch = args[i];
    if (escaped) {
      rawJs..write(r'\')..write(ch);
      escaped = false;
      continue;
    }
    if (ch == r'\') {
      escaped = true;
      continue;
    }
    if (ch == quote) {
      i++;
      break;
    }
    rawJs.write(ch);
  }
  final unescaped = _unescapeJsString(rawJs.toString());
  final jsonMap = _decodeJsonMap(unescaped);
  if (jsonMap == null) return null;
  final rest = args.substring(i);
  final modeMatch = RegExp(r'''^\s*,\s*['"]?([^'")\s]+)['"]?''').firstMatch(rest);
  final mode = modeMatch?.group(1);
  return (jsonMap, mode);
}

String _precedingRowText(Element cell) {
  final row = cell.parent;
  final tableBody = row?.parent;
  if (row == null || tableBody == null) return '';
  final rows = tableBody.children;
  final idx = rows.indexOf(row);
  if (idx <= 0) return '';
  return rows[idx - 1].text;
}

String _cleanQuestionTitle(String raw) {
  var text = raw.replaceAll('\u2002', ' ').replaceAll('\u00A0', ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
  text = text.replaceAll(RegExp(r'\(\s*必填\s*\)'), '').trim();
  text = text.replaceFirst(RegExp(r'^\d+\.\s*'), '').trim();
  return text;
}

double? _parseScoreLabel(String label) {
  final match = RegExp(r'^\s*(\d+(?:\.\d+)?)\s*分?\s*$').firstMatch(label);
  return match == null ? null : double.tryParse(match.group(1)!);
}

bool _isActiveLiteralGuard(String html, String flagName) {
  final pattern = RegExp(r'if\s*\(\s*' + flagName + r'\s*&&\s*\(?([^)\n{]+)\)?\s*\)');
  for (final match in pattern.allMatches(html)) {
    final cond = match.group(1) ?? '';
    for (final eq in RegExp(r'''['"]([^'"]*)['"]\s*==\s*['"]([^'"]*)['"]''').allMatches(cond)) {
      if (eq.group(1) == eq.group(2)) return true;
    }
  }
  return false;
}

String _str(Object? value, {String fallback = ''}) {
  if (value == null) return fallback;
  final text = '$value'.trim();
  return text.isEmpty ? fallback : text;
}
