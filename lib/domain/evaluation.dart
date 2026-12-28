import 'dart:async';
import 'dart:math' as math;

// 评教协议与业务纯领域模型（无 Flutter/IO/HTML 依赖）：
// 覆盖青果 S902「提交教学评价表」（指标式评价 + 问卷式评价），全部数据仅驻留内存会话态，不入本机 SQLite。

// 轻量单次操作取消信号：隔离单次评教/批量任务取消，不误伤同一账号的其他教务操作。
class EduCancelToken {
  final Completer<void> _completer = Completer<void>();

  bool get isCancelled => _completer.isCompleted;
  Future<void> get future => _completer.future;

  void cancel() {
    if (!_completer.isCompleted) _completer.complete();
  }
}

// 评价轮次（如「2026-2027学年第一学期学生评教」）。
class EvaluationRound {
  const EvaluationRound({
    required this.xn,
    required this.xq,
    required this.roundCode,
    required this.shortName,
    required this.fullName,
    required this.label,
    required this.startTime,
    required this.endTime,
    required this.open,
    required this.hasIndicator,
    required this.hasQuestionnaire,
    this.scoreMode = '0',
    this.noticeRequired = false,
    this.noticeSeconds = 0,
    this.tableId = '50058',
    this.subjectCode = '20',
  });

  final String xn;
  final String xq;
  final String roundCode;
  final String shortName;
  final String fullName;
  final String label;
  final String startTime;
  final String endTime;
  final bool open;
  final bool hasIndicator;
  final bool hasQuestionnaire;
  final String scoreMode;
  final bool noticeRequired;
  final int noticeSeconds;
  final String tableId;
  final String subjectCode;

  String get displayTitle => label.isNotEmpty
      ? label
      : [fullName, shortName].where((part) => part.isNotEmpty).join(' · ');

  DateTime? get startAt => _parseKingoDateTime(startTime);
  DateTime? get endAt => _parseKingoDateTime(endTime);

  bool isUpcoming(DateTime now) {
    final start = startAt;
    return !open && start != null && now.isBefore(start);
  }

  bool isEnded(DateTime now) {
    final end = endAt;
    return !open && end != null && now.isAfter(end);
  }

  int? remainingDays(DateTime now) {
    final end = endAt;
    if (!open || end == null || !end.isAfter(now)) return null;
    final hours = end.difference(now).inHours;
    return math.max(1, (hours / 24).ceil());
  }

  static DateTime? _parseKingoDateTime(String raw) {
    final match = RegExp(r'^(\d{4})-(\d{1,2})-(\d{1,2})(?:\s+(\d{1,2}):(\d{1,2})(?::(\d{1,2}))?)?$').firstMatch(raw.trim());
    if (match == null) return null;
    return DateTime(
      int.parse(match.group(1)!),
      int.parse(match.group(2)!),
      int.parse(match.group(3)!),
      int.tryParse(match.group(4) ?? '0') ?? 0,
      int.tryParse(match.group(5) ?? '0') ?? 0,
      int.tryParse(match.group(6) ?? '0') ?? 0,
    );
  }
}

// 待评/已评课程条目：按轮次、课程代码、上课班级、教师与评价类别组合唯一键，支持同课多教师与多教学班。
class EvaluationCourse {
  const EvaluationCourse({
    required this.roundCode,
    required this.xn,
    required this.xq,
    required this.courseCode,
    required this.displayCode,
    required this.courseName,
    required this.teacherId,
    required this.teacherWorkNo,
    required this.teacherName,
    required this.classCode,
    required this.credit,
    required this.categoryCode,
    required this.categoryName,
    required this.isLeadTeacher,
    required this.subjectCode,
    required this.templateCode,
    required this.evaluated,
    required this.tempSaved,
    this.mode = '0',
    this.scoreText = '',
  });

  final String roundCode;
  final String xn;
  final String xq;
  final String courseCode;
  final String displayCode;
  final String courseName;
  final String teacherId;
  final String teacherWorkNo;
  final String teacherName;
  final String classCode;
  final String credit;
  final String categoryCode;
  final String categoryName;
  final String isLeadTeacher;
  final String subjectCode;
  final String templateCode;
  final bool evaluated;
  final bool tempSaved;
  final String mode;
  final String scoreText;

  String get key => '$roundCode|$courseCode|$classCode|$teacherId|$categoryCode';
  bool get canEvaluate => !evaluated;

  EvaluationCourse copyWith({bool? evaluated, bool? tempSaved, String? scoreText}) => EvaluationCourse(
    roundCode: roundCode,
    xn: xn,
    xq: xq,
    courseCode: courseCode,
    displayCode: displayCode,
    courseName: courseName,
    teacherId: teacherId,
    teacherWorkNo: teacherWorkNo,
    teacherName: teacherName,
    classCode: classCode,
    credit: credit,
    categoryCode: categoryCode,
    categoryName: categoryName,
    isLeadTeacher: isLeadTeacher,
    subjectCode: subjectCode,
    templateCode: templateCode,
    evaluated: evaluated ?? this.evaluated,
    tempSaved: tempSaved ?? this.tempSaved,
    mode: mode,
    scoreText: scoreText ?? this.scoreText,
  );
}

enum EvaluationIndicatorType { score, radio, range }

enum EvaluationQuestionType { radio, checkbox, text }

class EvaluationOption {
  const EvaluationOption({
    required this.value,
    required this.label,
    this.gradeCode = '',
    this.numericScore,
    this.isTopGrade = false,
  });

  final String value;
  final String label;
  final String gradeCode;
  // 从标签（如「5分」）或值（如「5@0001@01」）解析出的明确数值；无法可靠识别好坏顺序时为 null，一键评教绝不瞎猜。
  final double? numericScore;
  final bool isTopGrade;
}

class EvaluationIndicator {
  const EvaluationIndicator({
    required this.index,
    required this.code,
    required this.gradeCode,
    required this.pjfs,
    required this.title,
    required this.inputName,
    required this.type,
    required this.minScore,
    required this.maxScore,
    this.step = 1.0,
    this.options = const [],
    this.initialScore,
    this.initialOptionValue,
  });

  final int index;
  final String code;
  final String gradeCode;
  final String pjfs;
  final String title;
  final String inputName;
  final EvaluationIndicatorType type;
  final double minScore;
  final double maxScore;
  final double step;
  final List<EvaluationOption> options;
  final double? initialScore;
  final String? initialOptionValue;
}

class EvaluationQuestion {
  const EvaluationQuestion({
    required this.index,
    required this.code,
    required this.title,
    required this.type,
    required this.required,
    required this.inputName,
    this.options = const [],
    this.maxLength = 500,
    this.initialSelected = const {},
    this.initialText = '',
  });

  final int index;
  final String code;
  final String title;
  final EvaluationQuestionType type;
  final bool required;
  final String inputName;
  final List<EvaluationOption> options;
  final int maxLength;
  final Set<String> initialSelected;
  final String initialText;
}

// 单门评价表完整结构（含绑定账号代次与会话修订，防跨会话/跨账号提交旧表单）。
class EvaluationForm {
  const EvaluationForm({
    required this.round,
    required this.course,
    required this.zbTemplateCode,
    required this.wjTemplateCode,
    required this.indicators,
    required this.questions,
    required this.hiddenFields,
    required this.formReferer,
    this.forbidAllTop = false,
    this.forbidAllSame = false,
    this.readOnly = false,
    this.unsupportedRequiredCount = 0,
    this.accountGeneration,
    this.sessionRevision,
  });

  final EvaluationRound round;
  final EvaluationCourse course;
  final String zbTemplateCode;
  final String wjTemplateCode;
  final List<EvaluationIndicator> indicators;
  final List<EvaluationQuestion> questions;
  // 按原始 DOM 顺序保留多值隐藏字段，避免单值 Map 吞掉重复字段。
  final List<MapEntry<String, String>> hiddenFields;
  final String formReferer;
  final bool forbidAllTop;
  final bool forbidAllSame;
  final bool readOnly;
  final int unsupportedRequiredCount;
  final int? accountGeneration;
  final int? sessionRevision;

  bool get canSubmit => round.open && !readOnly && !course.evaluated && unsupportedRequiredCount == 0;

  double get maxTotalScore {
    var sum = 0.0;
    for (final item in indicators) {
      if (item.type == EvaluationIndicatorType.radio) {
        final scores = item.options.map((o) => o.numericScore).whereType<double>();
        if (scores.isNotEmpty) sum += scores.reduce(math.max);
      } else {
        sum += item.maxScore;
      }
    }
    return sum;
  }

  EvaluationForm bindContext({required int accountGeneration, required int sessionRevision}) => EvaluationForm(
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
    accountGeneration: accountGeneration,
    sessionRevision: sessionRevision,
  );
}

enum EvaluationPreset {
  full,
  excellentVaried,
  good,
  custom,
}

extension EvaluationPresetInfo on EvaluationPreset {
  String get label => switch (this) {
    EvaluationPreset.full => '满分',
    EvaluationPreset.excellentVaried => '高分微调',
    EvaluationPreset.good => '良好',
    EvaluationPreset.custom => '自定义',
  };

  String get description => switch (this) {
    EvaluationPreset.full => '全部指标与分值题按最高分填写',
    EvaluationPreset.excellentVaried => '多数满分，最后一项降低一档以防全同限制',
    EvaluationPreset.good => '每项按约 85% 比例打分',
    EvaluationPreset.custom => '按自定义比例（60%–100%）换算每项分数',
  };
}

// 检查预设与当前学校规则是否冲突（例如学校禁止全优时禁用「满分」并给明确原因，不静默篡改用户选择）。
String? evaluationPresetBlockedReason(EvaluationForm form, EvaluationPreset preset) {
  if (preset == EvaluationPreset.full && form.indicators.length > 1) {
    if (form.forbidAllTop) return '学校不允许全部打满分，请改选「高分微调」';
    if (form.forbidAllSame) return '学校不允许所有指标同分，请改选「高分微调」';
  }
  return null;
}

class EvaluationDraft {
  const EvaluationDraft({
    this.indicatorScores = const {},
    this.indicatorOptions = const {},
    this.questionSelections = const {},
    this.questionTexts = const {},
  });

  final Map<int, double> indicatorScores;
  final Map<int, String> indicatorOptions;
  final Map<int, Set<String>> questionSelections;
  final Map<int, String> questionTexts;

  factory EvaluationDraft.fromForm(EvaluationForm form) {
    final scores = <int, double>{};
    final indOpts = <int, String>{};
    for (final item in form.indicators) {
      if (item.initialScore != null) scores[item.index] = item.initialScore!;
      if (item.initialOptionValue != null && item.initialOptionValue!.isNotEmpty) {
        indOpts[item.index] = item.initialOptionValue!;
      }
    }
    final qSel = <int, Set<String>>{};
    final qTxt = <int, String>{};
    for (final q in form.questions) {
      if (q.initialSelected.isNotEmpty) qSel[q.index] = Set<String>.from(q.initialSelected);
      if (q.initialText.isNotEmpty) qTxt[q.index] = q.initialText;
    }
    return EvaluationDraft(
      indicatorScores: scores,
      indicatorOptions: indOpts,
      questionSelections: qSel,
      questionTexts: qTxt,
    );
  }

  EvaluationDraft copyWith({
    Map<int, double>? indicatorScores,
    Map<int, String>? indicatorOptions,
    Map<int, Set<String>>? questionSelections,
    Map<int, String>? questionTexts,
  }) => EvaluationDraft(
    indicatorScores: indicatorScores ?? this.indicatorScores,
    indicatorOptions: indicatorOptions ?? this.indicatorOptions,
    questionSelections: questionSelections ?? this.questionSelections,
    questionTexts: questionTexts ?? this.questionTexts,
  );

  bool get isEmpty =>
      indicatorScores.isEmpty &&
      indicatorOptions.isEmpty &&
      questionSelections.values.every((set) => set.isEmpty) &&
      questionTexts.values.every((text) => text.trim().isEmpty);

  int filledIndicatorCount(EvaluationForm form) {
    var count = 0;
    for (final item in form.indicators) {
      if (item.type == EvaluationIndicatorType.radio) {
        if ((indicatorOptions[item.index] ?? '').isNotEmpty) count++;
      } else {
        if (indicatorScores.containsKey(item.index)) count++;
      }
    }
    return count;
  }

  int filledQuestionCount(EvaluationForm form) {
    var count = 0;
    for (final q in form.questions) {
      if (q.type == EvaluationQuestionType.text) {
        if ((questionTexts[q.index] ?? '').trim().isNotEmpty) count++;
      } else {
        if ((questionSelections[q.index] ?? const <String>{}).isNotEmpty) count++;
      }
    }
    return count;
  }

  double? totalScore(EvaluationForm form) {
    if (form.indicators.isEmpty) return null;
    var hasAny = false;
    var sum = 0.0;
    for (final item in form.indicators) {
      if (item.type == EvaluationIndicatorType.radio) {
        final selected = indicatorOptions[item.index];
        if (selected == null || selected.isEmpty) continue;
        final match = item.options.where((o) => o.value == selected).firstOrNull;
        if (match?.numericScore case final score?) {
          sum += score;
          hasAny = true;
        }
      } else {
        final score = indicatorScores[item.index];
        if (score != null) {
          sum += score;
          hasAny = true;
        }
      }
    }
    return hasAny ? (sum * 100).round() / 100 : null;
  }

  bool matches(EvaluationDraft other) {
    if (indicatorScores.length != other.indicatorScores.length ||
        indicatorOptions.length != other.indicatorOptions.length ||
        questionTexts.length != other.questionTexts.length ||
        questionSelections.length != other.questionSelections.length) {
      return false;
    }
    for (final entry in indicatorScores.entries) {
      if (other.indicatorScores[entry.key] != entry.value) return false;
    }
    for (final entry in indicatorOptions.entries) {
      if (other.indicatorOptions[entry.key] != entry.value) return false;
    }
    for (final entry in questionTexts.entries) {
      if (other.questionTexts[entry.key] != entry.value) return false;
    }
    for (final entry in questionSelections.entries) {
      final otherSet = other.questionSelections[entry.key];
      if (otherSet == null || otherSet.length != entry.value.length || !otherSet.containsAll(entry.value)) {
        return false;
      }
    }
    return true;
  }
}

class EvaluationDraftBuildResult {
  const EvaluationDraftBuildResult({this.draft, this.skipReason});
  final EvaluationDraft? draft;
  final String? skipReason;
  bool get ok => draft != null && skipReason == null;
}

// 格式化青果指标分值：整数去小数点（5.0 -> "5"），最多保留 1 位小数（4.5 -> "4.5"）。
String formatEvaluationScore(double value) {
  final rounded = (value * 10).round() / 10;
  if ((rounded - rounded.roundToDouble()).abs() < 1e-6) {
    return '${rounded.round()}';
  }
  return rounded.toStringAsFixed(1);
}

double _quantizeScore(double raw, double minScore, double maxScore, double step) {
  final clamped = raw.clamp(minScore, maxScore);
  final safeStep = step > 0 ? step : 1.0;
  final steps = ((clamped - minScore) / safeStep).round();
  final snapped = (minScore + steps * safeStep).clamp(minScore, maxScore);
  return (snapped * 10).round() / 10;
}

EvaluationOption? _pickScoredOption(List<EvaluationOption> options, double ratio, {bool nudgeDownOne = false}) {
  final scored = options.where((o) => o.numericScore != null).toList();
  if (scored.length != options.length || scored.isEmpty) return null;
  scored.sort((a, b) => b.numericScore!.compareTo(a.numericScore!));
  if (ratio >= 0.999) {
    if (nudgeDownOne && scored.length > 1) return scored[1];
    return scored.first;
  }
  final maxScore = scored.first.numericScore!;
  final minScore = scored.last.numericScore!;
  final target = minScore + (maxScore - minScore) * ratio.clamp(0.0, 1.0);
  var best = scored.first;
  var bestDiff = (best.numericScore! - target).abs();
  for (final option in scored.skip(1)) {
    final diff = (option.numericScore! - target).abs();
    if (diff < bestDiff) {
      best = option;
      bestDiff = diff;
    }
  }
  if (nudgeDownOne) {
    final idx = scored.indexOf(best);
    if (idx >= 0 && idx + 1 < scored.length) return scored[idx + 1];
    if (idx > 0) return scored[idx - 1];
  }
  return best;
}

// 按预设为单门评价表生成完整草稿（含必填校验，无法可靠自动作答的题目返回 skipReason 而不是胡乱填写）。
EvaluationDraftBuildResult buildEvaluationDraft(
  EvaluationForm form,
  EvaluationPreset preset, {
  double customRatio = 0.9,
  String commentText = '',
  bool fillScoredQuestions = true,
  EvaluationDraft? baseDraft,
}) {
  if (!form.round.open) return const EvaluationDraftBuildResult(skipReason: '当前不在评价时间内');
  if (form.readOnly || form.course.evaluated) return const EvaluationDraftBuildResult(skipReason: '该课程已完成评价');
  if (form.unsupportedRequiredCount > 0) return const EvaluationDraftBuildResult(skipReason: '含暂不支持的必填题型');

  final blocked = evaluationPresetBlockedReason(form, preset);
  if (blocked != null) return EvaluationDraftBuildResult(skipReason: blocked);

  final ratio = switch (preset) {
    EvaluationPreset.full => 1.0,
    EvaluationPreset.excellentVaried => 1.0,
    EvaluationPreset.good => 0.85,
    EvaluationPreset.custom => customRatio.clamp(0.6, 1.0),
  };
  final shouldVaryLast = preset == EvaluationPreset.excellentVaried ||
      (form.forbidAllSame && form.indicators.length > 1) ||
      (form.forbidAllTop && ratio >= 0.999 && form.indicators.length > 1);

  final scores = Map<int, double>.from(baseDraft?.indicatorScores ?? const {});
  final indOpts = Map<int, String>.from(baseDraft?.indicatorOptions ?? const {});

  for (var i = 0; i < form.indicators.length; i++) {
    final item = form.indicators[i];
    final isLastVaried = shouldVaryLast && i == form.indicators.length - 1;
    if (item.type == EvaluationIndicatorType.radio) {
      final picked = _pickScoredOption(item.options, ratio, nudgeDownOne: isLastVaried);
      if (picked == null) {
        return const EvaluationDraftBuildResult(skipReason: '指标选项无法识别分值顺序，需单独评价');
      }
      indOpts[item.index] = picked.value;
    } else {
      var raw = ratio >= 0.999 ? item.maxScore : item.minScore + (item.maxScore - item.minScore) * ratio;
      var value = _quantizeScore(raw, item.minScore, item.maxScore, item.step);
      if (isLastVaried && item.maxScore > item.minScore) {
        final step = item.step > 0 ? item.step : 1.0;
        final lower = _quantizeScore(value - step, item.minScore, item.maxScore, step);
        value = lower < value ? lower : _quantizeScore(value + step, item.minScore, item.maxScore, step);
      }
      scores[item.index] = value;
    }
  }

  final qSel = <int, Set<String>>{
    for (final entry in (baseDraft?.questionSelections ?? const <int, Set<String>>{}).entries)
      entry.key: Set<String>.from(entry.value),
  };
  final qTxt = Map<int, String>.from(baseDraft?.questionTexts ?? const {});
  final trimmedComment = commentText.trim();

  if (fillScoredQuestions) {
    for (var i = 0; i < form.questions.length; i++) {
      final q = form.questions[i];
      switch (q.type) {
        case EvaluationQuestionType.radio:
          final isLastVaried = preset == EvaluationPreset.excellentVaried && i == form.questions.length - 1;
          final picked = _pickScoredOption(q.options, ratio, nudgeDownOne: isLastVaried);
          if (picked != null) {
            qSel[q.index] = {picked.value};
          } else if (q.required && (qSel[q.index]?.isEmpty ?? true)) {
            return const EvaluationDraftBuildResult(skipReason: '问卷单选题非分值选项，需单独评价');
          }
        case EvaluationQuestionType.checkbox:
          if (q.required && (qSel[q.index]?.isEmpty ?? true)) {
            return const EvaluationDraftBuildResult(skipReason: '含必填多选题，需单独评价');
          }
        case EvaluationQuestionType.text:
          if (trimmedComment.isNotEmpty) {
            qTxt[q.index] = trimmedComment.length > q.maxLength ? trimmedComment.substring(0, q.maxLength) : trimmedComment;
          } else if (q.required && (qTxt[q.index]?.trim().isEmpty ?? true)) {
            return const EvaluationDraftBuildResult(skipReason: '含必填文字题，请填评语或单独评价');
          }
      }
    }
  }

  final draft = EvaluationDraft(
    indicatorScores: scores,
    indicatorOptions: indOpts,
    questionSelections: qSel,
    questionTexts: qTxt,
  );
  final validation = validateEvaluationDraft(form, draft, tempSave: false);
  if (!validation.valid) {
    return EvaluationDraftBuildResult(skipReason: validation.firstMessage ?? '评价表校验未通过，需单独评价');
  }
  return EvaluationDraftBuildResult(draft: draft);
}

// 单门评价页的快捷填分：仅填第一部分评分项与带明确分值标签的问卷单选题，保留用户的文字评语、多选与非分值选项。
({EvaluationDraft draft, int filledCount})? quickFillEvaluationDraft(
  EvaluationForm form,
  EvaluationDraft current,
  EvaluationPreset preset,
) {
  if (!form.canSubmit) return null;
  if (evaluationPresetBlockedReason(form, preset) != null) return null;
  final ratio = switch (preset) {
    EvaluationPreset.full => 1.0,
    EvaluationPreset.excellentVaried => 1.0,
    EvaluationPreset.good => 0.85,
    EvaluationPreset.custom => 0.9,
  };
  final shouldVaryLast = preset == EvaluationPreset.excellentVaried ||
      (form.forbidAllSame && form.indicators.length > 1) ||
      (form.forbidAllTop && ratio >= 0.999 && form.indicators.length > 1);
  final scores = Map<int, double>.from(current.indicatorScores);
  final indOpts = Map<int, String>.from(current.indicatorOptions);
  var filled = 0;

  for (var i = 0; i < form.indicators.length; i++) {
    final item = form.indicators[i];
    final isLastVaried = shouldVaryLast && i == form.indicators.length - 1;
    if (item.type == EvaluationIndicatorType.radio) {
      final picked = _pickScoredOption(item.options, ratio, nudgeDownOne: isLastVaried);
      if (picked != null) {
        indOpts[item.index] = picked.value;
        filled++;
      }
    } else {
      final raw = ratio >= 0.999 ? item.maxScore : item.minScore + (item.maxScore - item.minScore) * ratio;
      var value = _quantizeScore(raw, item.minScore, item.maxScore, item.step);
      if (isLastVaried && item.maxScore > item.minScore) {
        final step = item.step > 0 ? item.step : 1.0;
        final lower = _quantizeScore(value - step, item.minScore, item.maxScore, step);
        value = lower < value ? lower : _quantizeScore(value + step, item.minScore, item.maxScore, step);
      }
      scores[item.index] = value;
      filled++;
    }
  }

  final qSel = <int, Set<String>>{
    for (final entry in current.questionSelections.entries) entry.key: Set<String>.from(entry.value),
  };
  for (var i = 0; i < form.questions.length; i++) {
    final q = form.questions[i];
    if (q.type != EvaluationQuestionType.radio) continue;
    final isLastVaried = preset == EvaluationPreset.excellentVaried && i == form.questions.length - 1;
    final picked = _pickScoredOption(q.options, ratio, nudgeDownOne: isLastVaried);
    if (picked != null) {
      qSel[q.index] = {picked.value};
      filled++;
    }
  }

  return (
    draft: EvaluationDraft(
      indicatorScores: scores,
      indicatorOptions: indOpts,
      questionSelections: qSel,
      questionTexts: Map<int, String>.from(current.questionTexts),
    ),
    filledCount: filled,
  );
}

class EvaluationValidationResult {
  const EvaluationValidationResult({this.issues = const {}, this.emptyForTempSave = false});

  final Map<String, String> issues;
  final bool emptyForTempSave;

  bool get valid => issues.isEmpty && !emptyForTempSave;
  String? get firstKey => issues.keys.firstOrNull;
  String? get firstMessage => emptyForTempSave ? '还没有可暂存的填写内容' : issues.values.firstOrNull;
}

// 单门页与一键批量共用的唯一领域校验逻辑。
EvaluationValidationResult validateEvaluationDraft(
  EvaluationForm form,
  EvaluationDraft draft, {
  required bool tempSave,
}) {
  final issues = <String, String>{};
  if (!form.round.open) {
    issues['form'] = '当前不在评价时间范围内';
    return EvaluationValidationResult(issues: issues);
  }
  if (form.readOnly || form.course.evaluated) {
    issues['form'] = '该课程已完成评价，不可重复提交';
    return EvaluationValidationResult(issues: issues);
  }
  if (form.unsupportedRequiredCount > 0) {
    issues['form'] = '此评价表含暂不支持的必填题型，请在教务网页完成';
    return EvaluationValidationResult(issues: issues);
  }
  if (tempSave && draft.isEmpty) {
    return const EvaluationValidationResult(emptyForTempSave: true);
  }

  var allTop = form.indicators.isNotEmpty;
  var allSame = form.indicators.length > 1;
  String? firstKeyValue;

  for (final item in form.indicators) {
    final key = 'zb:${item.index}';
    if (item.type == EvaluationIndicatorType.radio) {
      final selected = draft.indicatorOptions[item.index] ?? '';
      if (selected.isEmpty) {
        if (!tempSave) issues[key] = '还没选';
        allTop = false;
        allSame = false;
        continue;
      }
      final opt = item.options.where((o) => o.value == selected).firstOrNull;
      if (opt == null) {
        issues[key] = '选项无效';
        continue;
      }
      if (!opt.isTopGrade && opt.gradeCode != '01') allTop = false;
      final cmp = opt.gradeCode.isNotEmpty ? opt.gradeCode : opt.value;
      firstKeyValue ??= cmp;
      if (firstKeyValue != cmp) allSame = false;
    } else {
      final score = draft.indicatorScores[item.index];
      if (score == null) {
        if (!tempSave) issues[key] = '还没填';
        allTop = false;
        allSame = false;
        continue;
      }
      final formatted = formatEvaluationScore(score);
      if (!RegExp(r'^\d{1,9}(?:\.\d)?$').hasMatch(formatted)) {
        issues[key] = '最多保留一位小数';
        continue;
      }
      if (score < item.minScore - 1e-6 || score > item.maxScore + 1e-6) {
        issues[key] = '请填 ${formatEvaluationScore(item.minScore)} 到 ${formatEvaluationScore(item.maxScore)}';
        continue;
      }
      if ((score - item.maxScore).abs() > 1e-6) allTop = false;
      firstKeyValue ??= formatted;
      if (firstKeyValue != formatted) allSame = false;
    }
  }

  if (!tempSave && issues.isEmpty && form.indicators.isNotEmpty) {
    if (form.forbidAllTop && allTop) {
      issues['form'] = '学校不允许全部指标打满分，请调低至少一项';
    } else if (form.forbidAllSame && form.indicators.length > 1 && allSame) {
      issues['form'] = '学校不允许所有指标同分，请调整至少一项';
    }
  }

  for (final q in form.questions) {
    final key = 'wj:${q.index}';
    switch (q.type) {
      case EvaluationQuestionType.radio:
        final selected = draft.questionSelections[q.index] ?? const <String>{};
        if (selected.isEmpty) {
          if (!tempSave && q.required) issues[key] = '还没选';
        } else if (selected.length > 1 || !q.options.any((o) => o.value == selected.first)) {
          issues[key] = '选项无效';
        }
      case EvaluationQuestionType.checkbox:
        final selected = draft.questionSelections[q.index] ?? const <String>{};
        if (selected.isEmpty) {
          if (!tempSave && q.required) issues[key] = '至少选一项';
        } else if (selected.any((v) => !q.options.any((o) => o.value == v))) {
          issues[key] = '选项无效';
        }
      case EvaluationQuestionType.text:
        final text = draft.questionTexts[q.index] ?? '';
        if (!tempSave && q.required && text.trim().isEmpty) {
          issues[key] = '还没填';
        } else if (text.length > q.maxLength) {
          issues[key] = '不能超过 ${q.maxLength} 个字';
        }
    }
  }

  return EvaluationValidationResult(issues: issues);
}

// 写操作四态契约（Stage 01 路线预审 P0-1）：明确区分已确认成功、已确认未生效、结果未知与尚未执行，
// 防止超时/断连/发送后取消/畸形回执被误归入「可重试失败」。
enum EvaluationWriteStatus {
  confirmed,
  rejected,
  uncertain,
  notRun,
}

class EvaluationWriteOutcome {
  const EvaluationWriteOutcome({
    required this.status,
    this.message = '',
    this.gatewayCode,
    this.tempSave = false,
  });

  final EvaluationWriteStatus status;
  final String message;
  final String? gatewayCode;
  final bool tempSave;

  bool get confirmed => status == EvaluationWriteStatus.confirmed;
  bool get uncertain => status == EvaluationWriteStatus.uncertain;
}
