import 'dart:async';
import 'dart:math' as math;

// 评教协议与业务纯领域模型（无 Flutter/IO/HTML 依赖）：
// 覆盖青果 S902「提交教学评价表」（指标式评价 + 问卷式评价），全部数据仅驻留内存会话态，不入本机 SQLite。

const evaluationMaxIndicators = 200;
const evaluationMaxQuestions = 200;
const evaluationMaxOptionsPerItem = 50;

// 轻量单次操作取消信号：同步传播取消状态（消除微任务竞态 R1-02），支持可解除监听与 dispose() 解绑（消除 R2-01 内存滞留）。
class EduCancelToken {
  bool _cancelled = false;
  Completer<void>? _completer;
  final Set<void Function()> _listeners = {};
  final List<void Function()> _unlinks = [];

  bool get isCancelled => _cancelled;

  Future<void> get future {
    if (_cancelled) return Future<void>.value();
    return (_completer ??= Completer<void>()).future;
  }

  void Function() addListener(void Function() listener) {
    if (_cancelled) {
      listener();
      return _noop;
    }
    _listeners.add(listener);
    return () => _listeners.remove(listener);
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    final listeners = _listeners.toList(growable: false);
    _listeners.clear();
    for (final listener in listeners) {
      listener();
    }
    final completer = _completer;
    if (completer != null && !completer.isCompleted) completer.complete();
    dispose();
  }

  // 操作结束时在 finally 调用，解除与父令牌的监听关联，让已完成请求与答案字节立即可被 GC 回收。
  void dispose() {
    final unlinks = _unlinks.toList(growable: false);
    _unlinks.clear();
    for (final unlink in unlinks) {
      unlink();
    }
  }

  // 合并两个取消信号：任一父令牌取消即同步置位，不依赖微任务调度；调用方在 finally 中调用 dispose() 解绑。
  static EduCancelToken link(EduCancelToken a, EduCancelToken? b) {
    final combined = EduCancelToken();
    if (a.isCancelled || (b?.isCancelled ?? false)) {
      combined.cancel();
      return combined;
    }
    void propagate() => combined.cancel();
    combined._unlinks.add(a.addListener(propagate));
    if (b != null) {
      combined._unlinks.add(b.addListener(propagate));
    }
    return combined;
  }

  static void _noop() {}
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
    final minutes = end.difference(now).inMinutes;
    return math.max(1, (minutes / (24 * 60)).ceil());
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
    this.statusKnown = true,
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
  // 状态标记与操作模式是否全部落在已核实白名单内（ypflag in 0/1、yptwflag in ''/0/1、mode 有效）。
  final bool statusKnown;

  String get key => '$roundCode|$courseCode|$classCode|$teacherId|$categoryCode';
  bool get canEvaluate => statusKnown && !evaluated && mode == '0';

  EvaluationCourse copyWith({bool? evaluated, bool? tempSaved, String? scoreText, String? mode, bool? statusKnown}) => EvaluationCourse(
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
    mode: mode ?? this.mode,
    scoreText: scoreText ?? this.scoreText,
    statusKnown: statusKnown ?? this.statusKnown,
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

// 表单原始 DOM 控件顺序槽位：用于按浏览器 serialize() 的真实顺序生成 POST 载荷（保留交错同名隐藏字段与动态控件位置）。
enum EvaluationControlSlotKind { hidden, indicator, question }

class EvaluationControlSlot {
  const EvaluationControlSlot.hidden(this.name, this.value)
      : kind = EvaluationControlSlotKind.hidden,
        index = -1,
        optionValue = null;
  const EvaluationControlSlot.indicator(this.index, {this.optionValue})
      : kind = EvaluationControlSlotKind.indicator,
        name = '',
        value = '';
  const EvaluationControlSlot.question(this.index, {this.optionValue})
      : kind = EvaluationControlSlotKind.question,
        name = '',
        value = '';

  final EvaluationControlSlotKind kind;
  final String name;
  final String value;
  final int index;
  // 非空表示单个 radio/checkbox DOM 节点（含空值选项 value=""）；null 表示合成表单整组回退槽（R1-09）。
  final String? optionValue;
}

// 单门评价表完整结构（含绑定账号代次、会话修订与对象完整性标志，防跨会话/跨账号/错对象提交）。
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
    this.controlSlots = const [],
    this.forbidAllTop = false,
    this.forbidAllSame = false,
    this.readOnly = false,
    this.unsupportedRequiredCount = 0,
    this.formIntegrityValid = true,
    this.integrityError,
    this.hasConflictingTempSaveField = false,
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
  final List<EvaluationControlSlot> controlSlots;
  final bool forbidAllTop;
  final bool forbidAllSame;
  final bool readOnly;
  final int unsupportedRequiredCount;
  final bool formIntegrityValid;
  final String? integrityError;
  final bool hasConflictingTempSaveField;
  final int? accountGeneration;
  final int? sessionRevision;

  bool get canSubmit =>
      round.open &&
      !readOnly &&
      course.canEvaluate &&
      formIntegrityValid &&
      !hasConflictingTempSaveField &&
      unsupportedRequiredCount == 0;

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
    controlSlots: controlSlots,
    forbidAllTop: forbidAllTop,
    forbidAllSame: forbidAllSame,
    readOnly: readOnly,
    unsupportedRequiredCount: unsupportedRequiredCount,
    formIntegrityValid: formIntegrityValid,
    integrityError: integrityError,
    hasConflictingTempSaveField: hasConflictingTempSaveField,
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

// 检查预设与当前学校规则是否冲突（例如学校禁止全优时禁用「满分」或自定义 100%，绝不静默篡改用户选择）。
String? evaluationPresetBlockedReason(EvaluationForm form, EvaluationPreset preset, {double customRatio = 0.9}) {
  if (form.indicators.length <= 1) return null;
  if (preset == EvaluationPreset.full || (preset == EvaluationPreset.custom && customRatio >= 0.999)) {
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
    var sumTenths = 0;
    for (final item in form.indicators) {
      if (item.type == EvaluationIndicatorType.radio) {
        final selected = indicatorOptions[item.index];
        if (selected == null || selected.isEmpty) continue;
        final match = item.options.where((o) => o.value == selected).firstOrNull;
        if (match?.numericScore case final score? when isValidEvaluationScoreNumber(score)) {
          sumTenths += (score * 10).round();
          hasAny = true;
        }
      } else {
        final score = indicatorScores[item.index];
        if (score != null && isValidEvaluationScoreNumber(score)) {
          sumTenths += (score * 10).round();
          hasAny = true;
        }
      }
    }
    return hasAny ? sumTenths / 10.0 : null;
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

// 严格校验分值有限性、合法范围（0–1000）与小数精度（至多一位小数），防止 4.99/5.00000001 绕过校规与十分位整数溢出（R1-04）。
bool isValidEvaluationScoreNumber(double value) {
  if (!value.isFinite || value.isNaN || value < 0 || value > 1000) return false;
  final scaled = value * 10;
  return (scaled - scaled.roundToDouble()).abs() < 1e-9;
}

// 格式化青果指标分值：整数去小数点（5.0 -> "5"），最多保留 1 位小数（4.5 -> "4.5"）。
String formatEvaluationScore(double value) {
  if (!value.isFinite) return '';
  final rounded = (value * 10).round() / 10;
  if ((rounded - rounded.roundToDouble()).abs() < 1e-6) {
    return '${rounded.round()}';
  }
  return rounded.toStringAsFixed(1);
}

double _quantizeScore(double raw, double minScore, double maxScore, double step) {
  final clamped = raw.clamp(minScore, maxScore);
  final safeStep = step > 0 && step.isFinite ? step : 1.0;
  final steps = ((clamped - minScore) / safeStep).round();
  final snapped = (minScore + steps * safeStep).clamp(minScore, maxScore);
  return (snapped * 10).round() / 10;
}

EvaluationOption? _pickScoredOption(List<EvaluationOption> options, double ratio, {bool nudgeDownOne = false}) {
  final scored = options.where((o) => o.numericScore != null && o.numericScore!.isFinite).toList();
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

bool _matchesRangeStep(double value, double minScore, double step) {
  if (step <= 0 || !step.isFinite) return true;
  final offset = (value - minScore) / step;
  return (offset - offset.roundToDouble()).abs() <= 1e-4;
}

String _radioValueGradeCode(String value) {
  final parts = value.split('@');
  return parts.length >= 3 ? parts[2].trim() : '';
}

// 批量与单门快捷填分共用指标填分算法：
// - 满分/自定义 100% 必须精确匹配 item.maxScore，无法按协议精度或滑块步长表示时明确拒绝（绝不静默降分，R1-04）；
// - 仅明确选择「高分微调」时主动调低末项。
({Map<int, double> scores, Map<int, String> options, int filledCount, String? error}) _fillIndicatorsForPreset(
  EvaluationForm form,
  EvaluationPreset preset, {
  required double customRatio,
  EvaluationDraft? baseDraft,
}) {
  final ratio = switch (preset) {
    EvaluationPreset.full => 1.0,
    EvaluationPreset.excellentVaried => 1.0,
    EvaluationPreset.good => 0.85,
    EvaluationPreset.custom => customRatio.clamp(0.6, 1.0),
  };
  final shouldVaryLast = preset == EvaluationPreset.excellentVaried && form.indicators.length > 1;
  final scores = Map<int, double>.from(baseDraft?.indicatorScores ?? const {});
  final indOpts = Map<int, String>.from(baseDraft?.indicatorOptions ?? const {});
  var filled = 0;

  for (var i = 0; i < form.indicators.length; i++) {
    final item = form.indicators[i];
    final isLastVaried = shouldVaryLast && i == form.indicators.length - 1;
    if (item.type == EvaluationIndicatorType.radio) {
      final picked = _pickScoredOption(item.options, ratio, nudgeDownOne: isLastVaried);
      if (picked == null) {
        return (scores: scores, options: indOpts, filledCount: filled, error: '指标选项无法识别分值顺序，需单独评价');
      }
      if (picked.numericScore != null && !isValidEvaluationScoreNumber(picked.numericScore!)) {
        return (scores: scores, options: indOpts, filledCount: filled, error: '指标选项分值精度异常，需单独评价');
      }
      indOpts[item.index] = picked.value;
      filled++;
    } else if (ratio >= 0.999 && !isLastVaried) {
      // 满分或自定义 100% 必须精确给出最高分；若上限本身超精度或滑块步长不可达，跳过而非静默降分（R1-04）。
      if (!isValidEvaluationScoreNumber(item.maxScore)) {
        return (scores: scores, options: indOpts, filledCount: filled, error: '满分分值无法按一位小数表示，需单独评价');
      }
      if (item.type == EvaluationIndicatorType.range && !_matchesRangeStep(item.maxScore, item.minScore, item.step)) {
        return (scores: scores, options: indOpts, filledCount: filled, error: '滑块步长无法精确取到满分，需单独评价');
      }
      scores[item.index] = (item.maxScore * 10).round() / 10;
      filled++;
    } else {
      final raw = ratio >= 0.999 ? item.maxScore : item.minScore + (item.maxScore - item.minScore) * ratio;
      var value = _quantizeScore(raw, item.minScore, item.maxScore, item.step);
      if (isLastVaried && item.maxScore > item.minScore) {
        final step = item.step > 0 && item.step.isFinite ? item.step : 1.0;
        final lower = _quantizeScore(item.maxScore - step, item.minScore, item.maxScore, step);
        value = lower < item.maxScore ? lower : _quantizeScore(value - 0.5, item.minScore, item.maxScore, 0.5);
      }
      if (!isValidEvaluationScoreNumber(value)) {
        return (scores: scores, options: indOpts, filledCount: filled, error: '自动算分精度异常，需单独评价');
      }
      if (item.type == EvaluationIndicatorType.range && !_matchesRangeStep(value, item.minScore, item.step)) {
        return (scores: scores, options: indOpts, filledCount: filled, error: '滑块步长不匹配，需单独评价');
      }
      scores[item.index] = value;
      filled++;
    }
  }
  return (scores: scores, options: indOpts, filledCount: filled, error: null);
}

// 按预设为单门评价表生成完整草稿：
// - 以最新单门表单的初始答案为依据保护校端草稿（未授权覆盖时返回跳过，绝不静默清空/覆盖）；
// - 批量评语仅填入必填文字题且不静默截断，绝不触碰选填文字题；
// - 仅「高分微调」主动调低末项，其他预设与校规冲突时直接跳过而非静默改分。
EvaluationDraftBuildResult buildEvaluationDraft(
  EvaluationForm form,
  EvaluationPreset preset, {
  double customRatio = 0.9,
  String commentText = '',
  bool fillScoredQuestions = true,
  bool allowOverwriteDraft = false,
  EvaluationDraft? baseDraft,
}) {
  if (!form.round.open) return const EvaluationDraftBuildResult(skipReason: '当前不在评价时间内');
  if (form.readOnly || form.course.evaluated) return const EvaluationDraftBuildResult(skipReason: '该课程已完成评价');
  if (!form.course.canEvaluate) return const EvaluationDraftBuildResult(skipReason: '课程评价状态异常，需单独核对');
  if (!form.formIntegrityValid || form.hasConflictingTempSaveField) {
    return EvaluationDraftBuildResult(skipReason: form.integrityError ?? '评价表结构校验未通过，需单独核对');
  }
  if (form.unsupportedRequiredCount > 0) return const EvaluationDraftBuildResult(skipReason: '含暂不支持的必填题型');

  final existingServerDraft = EvaluationDraft.fromForm(form);
  if (!allowOverwriteDraft && !existingServerDraft.isEmpty) {
    return const EvaluationDraftBuildResult(skipReason: '校端已有暂存内容，需单独评价');
  }

  final blocked = evaluationPresetBlockedReason(form, preset, customRatio: customRatio);
  if (blocked != null) return EvaluationDraftBuildResult(skipReason: blocked);

  final ratio = switch (preset) {
    EvaluationPreset.full => 1.0,
    EvaluationPreset.excellentVaried => 1.0,
    EvaluationPreset.good => 0.85,
    EvaluationPreset.custom => customRatio.clamp(0.6, 1.0),
  };

  final indResult = _fillIndicatorsForPreset(form, preset, customRatio: customRatio, baseDraft: baseDraft);
  if (indResult.error != null) return EvaluationDraftBuildResult(skipReason: indResult.error);

  final qSel = <int, Set<String>>{
    for (final entry in (baseDraft?.questionSelections ?? const <int, Set<String>>{}).entries)
      entry.key: Set<String>.from(entry.value),
  };
  final qTxt = Map<int, String>.from(baseDraft?.questionTexts ?? const {});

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
          // 批量评语严格只写入必填文字题，按原文校验长度与写入（不静默截短或裁剪尾空白），绝不覆写选填文字题（R1-05）。
          if (!q.required) break;
          if (commentText.trim().isEmpty) {
            if (qTxt[q.index]?.trim().isEmpty ?? true) {
              return const EvaluationDraftBuildResult(skipReason: '含必填文字题，请填评语或单独评价');
            }
          } else if (commentText.length > q.maxLength) {
            return EvaluationDraftBuildResult(skipReason: '评语超出本题 ${q.maxLength} 字上限，需单独评价');
          } else {
            qTxt[q.index] = commentText;
          }
      }
    }
  }

  final draft = EvaluationDraft(
    indicatorScores: indResult.scores,
    indicatorOptions: indResult.options,
    questionSelections: qSel,
    questionTexts: qTxt,
  );
  final validation = validateEvaluationDraft(form, draft, tempSave: false);
  if (!validation.valid) {
    return EvaluationDraftBuildResult(skipReason: validation.firstMessage ?? '评价表校验未通过，需单独评价');
  }
  return EvaluationDraftBuildResult(draft: draft);
}

// 单门评价页的快捷填分：复用指标填分算法，另填带明确分值标签的问卷单选题，保留用户的文字评语、多选与非分值选项。
({EvaluationDraft draft, int filledCount})? quickFillEvaluationDraft(
  EvaluationForm form,
  EvaluationDraft current,
  EvaluationPreset preset,
) {
  if (!form.canSubmit) return null;
  if (evaluationPresetBlockedReason(form, preset) != null) return null;
  final indResult = _fillIndicatorsForPreset(form, preset, customRatio: 0.9, baseDraft: current);
  if (indResult.error != null) return null;

  final ratio = switch (preset) {
    EvaluationPreset.full => 1.0,
    EvaluationPreset.excellentVaried => 1.0,
    EvaluationPreset.good => 0.85,
    EvaluationPreset.custom => 0.9,
  };
  final qSel = <int, Set<String>>{
    for (final entry in current.questionSelections.entries) entry.key: Set<String>.from(entry.value),
  };
  var filled = indResult.filledCount;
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

  final next = EvaluationDraft(
    indicatorScores: indResult.scores,
    indicatorOptions: indResult.options,
    questionSelections: qSel,
    questionTexts: Map<int, String>.from(current.questionTexts),
  );
  return (draft: next, filledCount: filled);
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
  if (!form.course.canEvaluate) {
    issues['form'] = '课程评价状态异常，请刷新核对';
    return EvaluationValidationResult(issues: issues);
  }
  if (!form.formIntegrityValid || form.hasConflictingTempSaveField) {
    issues['form'] = form.integrityError ?? '评价表结构校验未通过，请在教务网页核对';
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
  String? firstSameKey;

  for (final item in form.indicators) {
    final key = 'zb:${item.index}';
    if (item.code.trim().isEmpty) {
      issues[key] = '评价项编号缺失';
      continue;
    }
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
      if (opt.numericScore != null && !isValidEvaluationScoreNumber(opt.numericScore!)) {
        issues[key] = '选项分值格式异常';
        continue;
      }
      final embeddedGrade = _radioValueGradeCode(opt.value);
      final isOptTop = opt.isTopGrade ||
          opt.gradeCode == '01' ||
          embeddedGrade == '01' ||
          (opt.numericScore != null && item.maxScore > item.minScore && (opt.numericScore! - item.maxScore).abs() <= 1e-6);
      if (!isOptTop) allTop = false;
      // 混合数值与等级题统一优先按分值比对，避免数值 5 与等级 5分被判成不同值漏检防全同。
      final cmp = opt.numericScore != null
          ? 'score:${formatEvaluationScore(opt.numericScore!)}'
          : 'grade:${opt.gradeCode.isNotEmpty ? opt.gradeCode : (embeddedGrade.isNotEmpty ? embeddedGrade : opt.value)}';
      firstSameKey ??= cmp;
      if (firstSameKey != cmp) allSame = false;
    } else {
      final score = draft.indicatorScores[item.index];
      if (score == null) {
        if (!tempSave) issues[key] = '还没填';
        allTop = false;
        allSame = false;
        continue;
      }
      if (!isValidEvaluationScoreNumber(score)) {
        issues[key] = '最多保留一位小数';
        continue;
      }
      if (score < item.minScore - 1e-6 || score > item.maxScore + 1e-6) {
        issues[key] = '请填 ${formatEvaluationScore(item.minScore)} 到 ${formatEvaluationScore(item.maxScore)}';
        continue;
      }
      if (item.type == EvaluationIndicatorType.range && item.step > 0) {
        final offset = (score - item.minScore) / item.step;
        if ((offset - offset.roundToDouble()).abs() > 1e-4) {
          issues[key] = '请按步长 ${formatEvaluationScore(item.step)} 选择';
          continue;
        }
      }
      final formatted = formatEvaluationScore(score);
      if ((score - item.maxScore).abs() > 1e-6) allTop = false;
      final cmp = 'score:$formatted';
      firstSameKey ??= cmp;
      if (firstSameKey != cmp) allSame = false;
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
    if (q.code.trim().isEmpty) {
      issues[key] = '问卷题号缺失';
      continue;
    }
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

// 写操作四态契约（Stage 01 路线预审 P0-1 + R1-01）：明确区分已确认成功、明确未生效（含可否重试）、结果未知与尚未执行，
// 防止超时/断连/发送后取消/超限/未知回执被误归入「可重试失败」。
enum EvaluationWriteStatus {
  confirmed,
  rejected,
  uncertain,
  notRun,
}

enum EvaluationTerminalReason {
  alreadyEvaluated,
  roundClosed,
}

class EvaluationWriteOutcome {
  const EvaluationWriteOutcome({
    required this.status,
    this.message = '',
    this.gatewayCode,
    this.tempSave = false,
    this.retryable = false,
    this.terminalReason,
  });

  final EvaluationWriteStatus status;
  final String message;
  final String? gatewayCode;
  final bool tempSave;
  // 仅当 status == rejected 且远端明确未生效且非终态时为 true。
  final bool retryable;
  // 远端明确告知该课程已评或已截止等结构化终态原因，避免 UI 靠展示文案子串判定业务状态（R1-01）。
  final EvaluationTerminalReason? terminalReason;

  bool get terminal => terminalReason != null;
  bool get confirmed => status == EvaluationWriteStatus.confirmed;
  bool get uncertain => status == EvaluationWriteStatus.uncertain;
  bool get canRetry => status == EvaluationWriteStatus.rejected && retryable && !terminal;
}
