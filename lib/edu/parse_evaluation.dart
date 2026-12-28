import 'dart:convert';

import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:superxd/domain/evaluation.dart';

// 青果 S902（提交教学评价表）纯协议解析与表单序列化。
// 严格遵循 Stage 01 路线预审 P0-5：有序多值字段、不盲用固定 tableId、不吞重复字段、未识别页面明确抛 FormatException。

const _customNonDataTableSchools = {'10403', '12768', '11330'};
const _altTable5529056Schools = {'10843', '13791', '11305'};

// 按 wspj_tjzbpj_wjdcb.jsp 与 SetRootPath.jsp 决定课程列表的 DataTable tableId；
// 遇不支持的定制学校 JSP 分支或无法识别的入口页时明确报错，绝不盲猜 50058。
String resolveEvaluationTableId(String entryHtml, String rootPathJs) {
  if (!entryHtml.contains('getPjlcInfo.action') && !entryHtml.contains('wspj_tjzbpj_wjdcb')) {
    throw const FormatException('教务评教入口页格式无法识别');
  }
  final schoolCode = RegExp(r'''G_SCHOOL_CODE\s*=\s*['"]([^'"]+)['"]''').firstMatch(rootPathJs)?.group(1)?.trim() ?? '';
  final appraiseMethod = RegExp(r'''G_Appraise_Method\s*=\s*['"]([^'"]+)['"]''').firstMatch(rootPathJs)?.group(1)?.trim().toLowerCase() ?? 'false';

  if (_customNonDataTableSchools.contains(schoolCode)) {
    throw const FormatException('此学校使用定制评教页面，暂不支持');
  }
  if (appraiseMethod == 'true') {
    if (entryHtml.contains('tableId=5529021')) return '5529021';
    throw const FormatException('未识别的评教表格配置（5529021）');
  }
  if (_altTable5529056Schools.contains(schoolCode)) {
    if (entryHtml.contains('tableId=5529056')) return '5529056';
    throw const FormatException('未识别的评教表格配置（5529056）');
  }
  if (entryHtml.contains('tableId=50058')) return '50058';
  final fallback = RegExp(r'DataTable\.jsp\?tableId=(\d+)').firstMatch(entryHtml)?.group(1);
  if (fallback != null && fallback.isNotEmpty) return fallback;
  throw const FormatException('未能识别学校评教课程列表接口');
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
  final hasHeader = doc.querySelector('#head_kc') != null ||
      trimmed.contains('课程/环节') ||
      trimmed.contains('DataTable.js');
  final links = doc.querySelectorAll('a[onclick*="jxpj("]');
  if (links.isEmpty) {
    if (hasHeader || trimmed.contains('没有检索到记录') || trimmed.contains('暂无')) {
      return const [];
    }
    throw const FormatException('评教课程列表格式异常');
  }

  final courses = <EvaluationCourse>[];
  final seen = <String>{};
  for (final link in links) {
    final onclick = link.attributes['onclick'] ?? '';
    final parsed = _extractJxpjCall(onclick);
    if (parsed == null) throw const FormatException('评教课程行参数无法解析');
    final (jsonMap, mode) = parsed;
    final courseCode = _str(jsonMap['kcdm']);
    final teacherId = _str(jsonMap['jsid']);
    final courseName = _str(jsonMap['kcmc']);
    if (courseCode.isEmpty || courseName.isEmpty) continue;

    // 尝试读取同行已有分数（若有评教分数列，仅作展示用）。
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

    final course = EvaluationCourse(
      roundCode: _str(jsonMap['pjlc'], fallback: round.roundCode),
      xn: _str(jsonMap['xn'], fallback: round.xn),
      xq: _str(jsonMap['xq'], fallback: round.xq),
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
      evaluated: _str(jsonMap['ypflag']) == '1',
      tempSaved: _str(jsonMap['yptwflag']) == '1',
      mode: mode,
      scoreText: scoreText,
    );
    if (seen.add(course.key)) {
      courses.add(course);
    }
  }
  return courses;
}

String buildEvaluationFormQuery(EvaluationRound round, EvaluationCourse course) {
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
  for (final input in formEl.querySelectorAll('input')) {
    final type = (input.attributes['type'] ?? 'text').toLowerCase();
    final name = input.attributes['name'] ?? '';
    if (type != 'hidden' || name.isEmpty || input.attributes.containsKey('disabled')) continue;
    hiddenFields.add(MapEntry(name, input.attributes['value'] ?? ''));
  }

  final zbTemplateCode = formEl.querySelector('#zbmb')?.attributes['value']?.trim() ?? course.templateCode;
  final wjTemplateCode = formEl.querySelector('#wjmb')?.attributes['value']?.trim() ?? '';

  // 从页面内联脚本检测防全优（dj1flag）与防全同（sameflag）条件在当前学校是否激活。
  final forbidAllTop = _isActiveLiteralGuard(body, 'dj1flag');
  final forbidAllSame = _isActiveLiteralGuard(body, 'sameflag');

  var unsupportedRequiredCount = 0;

  // 第一部分：指标式评价（zbtable）
  final indicators = <EvaluationIndicator>[];
  final zbSize = int.tryParse(formEl.querySelector('#zbSize')?.attributes['value']?.trim() ?? '') ?? 0;
  for (var i = 0; i < zbSize; i++) {
    final cell = formEl.querySelector('#pjxx$i');
    if (cell == null) continue;
    final title = _cleanQuestionTitle(_precedingRowText(cell));
    final inputs = cell.querySelectorAll('input');
    if (inputs.isEmpty) {
      unsupportedRequiredCount++;
      continue;
    }
    final first = inputs.first;
    final pjfs = (first.attributes['pjfs'] ?? '').trim();
    if (pjfs == '01' || pjfs == '03' || first.attributes['type'] == 'text' || first.attributes['type'] == 'range') {
      final scoreInput = formEl.querySelector('#sel_scorecj$i') ?? first;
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
      final step = double.tryParse(scoreInput.attributes['step']?.trim() ?? '') ?? 1.0;
      final rawVal = (scoreInput.attributes['value'] ?? '').trim();
      final initialScore = rawVal.isEmpty ? null : double.tryParse(rawVal);
      indicators.add(EvaluationIndicator(
        index: i,
        code: (scoreInput.attributes['zbdm'] ?? '').trim(),
        gradeCode: scoreInput.attributes['djdm'] ?? ' ',
        pjfs: pjfs.isEmpty ? '01' : pjfs,
        title: title,
        inputName: scoreInput.attributes['name'] ?? 'sel_scorecj$i',
        type: inputType,
        minScore: minScore,
        maxScore: maxScore,
        step: step > 0 ? step : 1.0,
        initialScore: initialScore,
      ));
    } else {
      final radios = inputs.where((el) => (el.attributes['type'] ?? '').toLowerCase() == 'radio').toList();
      if (radios.isEmpty) {
        unsupportedRequiredCount++;
        continue;
      }
      final options = <EvaluationOption>[];
      String? initialSelected;
      for (final radio in radios) {
        final id = radio.attributes['id'] ?? '';
        final labelEl = id.isEmpty ? null : formEl.querySelector('label[for="$id"]');
        final labelText = (labelEl?.text ?? '').trim();
        final value = radio.attributes['value'] ?? '';
        final djdm = (radio.attributes['djdm'] ?? '').trim();
        final valueScore = double.tryParse(value.split(',').first.split('@').first.trim());
        final numericScore = valueScore ?? _parseScoreLabel(labelText);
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
        code: (radios.first.attributes['zbdm'] ?? '').trim(),
        gradeCode: (radios.first.attributes['djdm'] ?? '').trim(),
        pjfs: pjfs.isEmpty ? '02' : pjfs,
        title: title,
        inputName: radios.first.attributes['name'] ?? 'pjxx$i',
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
  final wjSize = int.tryParse(formEl.querySelector('#wjSize')?.attributes['value']?.trim() ?? '') ?? 0;
  for (var i = 0; i < wjSize; i++) {
    final td = formEl.querySelector('#td$i');
    if (td == null) continue;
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
      final required = (area.attributes['btflag'] ?? '').trim() == '1';
      final maxLen = int.tryParse(area.attributes['maxlength']?.trim() ?? '') ?? 500;
      questions.add(EvaluationQuestion(
        index: i,
        code: (area.attributes['tmbh'] ?? '').trim(),
        title: title,
        type: EvaluationQuestionType.text,
        required: required,
        inputName: area.attributes['name'] ?? 'area$i',
        maxLength: maxLen > 0 ? maxLen : 500,
        initialText: area.text,
      ));
    } else if (tdType == 'radio' || tdType == 'cbox') {
      final inputs = td.querySelectorAll('input');
      if (inputs.isEmpty) {
        unsupportedRequiredCount++;
        continue;
      }
      final options = <EvaluationOption>[];
      final selected = <String>{};
      var required = false;
      var code = '';
      for (final inp in inputs) {
        final id = inp.attributes['id'] ?? '';
        final labelEl = id.isEmpty ? null : formEl.querySelector('label[for="$id"]');
        final labelText = (labelEl?.text ?? '').trim();
        final value = inp.attributes['value'] ?? '';
        if ((inp.attributes['btflag'] ?? '').trim() == '1') required = true;
        if (code.isEmpty) code = (inp.attributes['tmbh'] ?? '').trim();
        if (inp.attributes.containsKey('checked')) selected.add(value);
        options.add(EvaluationOption(
          value: value,
          label: labelText.isNotEmpty ? labelText : value,
          numericScore: _parseScoreLabel(labelText),
        ));
      }
      questions.add(EvaluationQuestion(
        index: i,
        code: code,
        title: title,
        type: tdType == 'cbox' ? EvaluationQuestionType.checkbox : EvaluationQuestionType.radio,
        required: required,
        inputName: inputs.first.attributes['name'] ?? '$tdType$i',
        options: options,
        initialSelected: selected,
      ));
    } else {
      if (td.innerHtml.contains("btflag='1'") || td.innerHtml.contains('btflag="1"')) {
        unsupportedRequiredCount++;
      }
    }
  }

  if (indicators.isEmpty && questions.isEmpty) {
    throw const FormatException('教学评价表未包含任何评价题目');
  }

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
    forbidAllTop: forbidAllTop,
    forbidAllSame: forbidAllSame,
    readOnly: readOnly,
    unsupportedRequiredCount: unsupportedRequiredCount,
  );
}

// 构造与 wspj_tjzbpj_wjdcb_pj.jsp 的 save()/saveSub() 一致的有序表单字段列表（保留重复字段与精确分隔符）。
List<MapEntry<String, String>> buildEvaluationSubmitFields(
  EvaluationForm form,
  EvaluationDraft draft, {
  required bool tempSave,
}) {
  final zbBuf = StringBuffer();
  var totalCj = 0.0;
  for (final item in form.indicators) {
    if (item.type == EvaluationIndicatorType.radio) {
      final value = draft.indicatorOptions[item.index] ?? '';
      if (value.isNotEmpty) {
        zbBuf.write('$value;');
        final opt = item.options.where((o) => o.value == value).firstOrNull;
        if (opt?.numericScore case final score?) totalCj += score;
      }
    } else {
      final score = draft.indicatorScores[item.index];
      if (score != null) {
        final formatted = formatEvaluationScore(score);
        zbBuf.write('$formatted@${item.code}@${item.gradeCode};');
        totalCj += score;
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
        final clipped = text.length > q.maxLength ? text.substring(0, q.maxLength) : text;
        final encoded = clipped.isEmpty ? '' : Uri.encodeComponent(clipped);
        wjTextBuf.write('${q.code}@#@$encoded;');
    }
  }

  final commitZB = zbBuf.toString();
  final commitWJSelect = wjSelectBuf.toString();
  final commitWJText = wjTextBuf.toString();
  final totalText = totalCj == 0 && commitZB.isEmpty ? '' : formatEvaluationScore(totalCj);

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
  for (final entry in form.hiddenFields) {
    if (overrides.containsKey(entry.key)) {
      fields.add(MapEntry(entry.key, overrides[entry.key]!));
      seenOverride.add(entry.key);
    } else {
      fields.add(entry);
    }
  }
  for (final entry in overrides.entries) {
    if (!seenOverride.contains(entry.key)) {
      fields.add(entry);
    }
  }

  for (final item in form.indicators) {
    if (item.type == EvaluationIndicatorType.radio) {
      final value = draft.indicatorOptions[item.index] ?? '';
      if (value.isNotEmpty) fields.add(MapEntry(item.inputName, value));
    } else {
      final score = draft.indicatorScores[item.index];
      fields.add(MapEntry(item.inputName, score == null ? '' : formatEvaluationScore(score)));
    }
  }

  for (final q in form.questions) {
    switch (q.type) {
      case EvaluationQuestionType.radio:
      case EvaluationQuestionType.checkbox:
        final selected = draft.questionSelections[q.index] ?? const <String>{};
        for (final opt in q.options) {
          if (selected.contains(opt.value)) {
            fields.add(MapEntry(q.inputName, opt.value));
          }
        }
      case EvaluationQuestionType.text:
        final text = draft.questionTexts[q.index] ?? '';
        fields.add(MapEntry(q.inputName, text.length > q.maxLength ? text.substring(0, q.maxLength) : text));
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

EvaluationWriteOutcome parseEvaluationSaveResponse(String body, {required bool tempSave}) {
  final trimmed = body.trim();
  if (trimmed.isEmpty) {
    return EvaluationWriteOutcome(
      status: EvaluationWriteStatus.uncertain,
      message: tempSave ? '暂存结果未确认，请刷新核对' : '提交结果未确认，请刷新核对',
      tempSave: tempSave,
    );
  }
  try {
    final decoded = jsonDecode(trimmed);
    if (decoded is! Map) {
      return EvaluationWriteOutcome(
        status: EvaluationWriteStatus.uncertain,
        message: tempSave ? '暂存结果未确认，请刷新核对' : '提交结果未确认，请刷新核对',
        tempSave: tempSave,
      );
    }
    final status = '${decoded['status'] ?? ''}'.trim();
    final message = '${decoded['message'] ?? ''}'.trim();
    if (status == '200') {
      return EvaluationWriteOutcome(
        status: EvaluationWriteStatus.confirmed,
        message: message.isEmpty ? (tempSave ? '已暂存' : '已提交') : message,
        tempSave: tempSave,
      );
    }
    return EvaluationWriteOutcome(
      status: EvaluationWriteStatus.rejected,
      message: message.isEmpty ? (tempSave ? '暂存失败' : '教务未接受本次评价') : message,
      tempSave: tempSave,
    );
  } on FormatException {
    return EvaluationWriteOutcome(
      status: EvaluationWriteStatus.uncertain,
      message: tempSave ? '暂存结果未确认，请刷新核对' : '提交结果未确认，请刷新核对',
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

(Map<String, Object?>, String)? _extractJxpjCall(String onclick) {
  final start = onclick.indexOf('jxpj(');
  if (start < 0) return null;
  final args = onclick.substring(start + 5);
  if (args.isEmpty) return null;
  final quote = args[0];
  if (quote != '"' && quote != "'") return null;
  final buf = StringBuffer();
  var i = 1;
  var escaped = false;
  for (; i < args.length; i++) {
    final ch = args[i];
    if (escaped) {
      buf.write(ch);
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
    buf.write(ch);
  }
  final jsonMap = _decodeJsonMap(buf.toString());
  if (jsonMap == null) return null;
  final rest = args.substring(i);
  final modeMatch = RegExp(r'''^\s*,\s*['"]?([^'")\s]+)['"]?''').firstMatch(rest);
  final mode = modeMatch?.group(1) ?? '0';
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
