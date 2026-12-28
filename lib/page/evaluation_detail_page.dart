import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:superxd/domain/campus_gateway.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/evaluation.dart';
import 'package:superxd/domain/gateway_code.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_section_header.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';

enum EvaluationDetailCourseStatus { unchanged, submitted, uncertain, terminalClosed }

// 详情页结构化返回契约（L1 P1 + R1-01/R1-13）：独立携带课程结果、暂存状态、刷新需求与共享限流截止时间，
// 避免未确认态或已评核对遇 406 限流时被互斥枚举覆盖丢失保护或触发父页立即刷新。
class EvaluationDetailResult {
  const EvaluationDetailResult({
    this.courseStatus = EvaluationDetailCourseStatus.unchanged,
    this.tempSaved = false,
    this.needsRefresh = false,
    this.rateLimitedUntil,
  });

  final EvaluationDetailCourseStatus courseStatus;
  final bool tempSaved;
  final bool needsRefresh;
  final DateTime? rateLimitedUntil;

  bool get isEmpty =>
      courseStatus == EvaluationDetailCourseStatus.unchanged &&
      !tempSaved &&
      !needsRefresh &&
      rateLimitedUntil == null;
}

class EvaluationDetailPage extends StatefulWidget {
  const EvaluationDetailPage({
    super.key,
    required this.gateway,
    required this.round,
    required this.course,
    this.isAccountCurrent,
    this.onSessionExpired,
    this.now,
    this.initialRateLimitedUntil,
  });

  final CampusGateway gateway;
  final EvaluationRound round;
  final EvaluationCourse course;
  final bool Function()? isAccountCurrent;
  final Future<void> Function()? onSessionExpired;
  final DateTime Function()? now;
  final DateTime? initialRateLimitedUntil;

  @override
  State<EvaluationDetailPage> createState() => _EvaluationDetailPageState();
}

class _EvaluationDetailPageState extends State<EvaluationDetailPage> {
  EduCancelToken? _activeCancel;
  Timer? _rateLimitTimer;
  int _loadEpoch = 0;

  late EvaluationCourse _course = widget.course;
  EvaluationForm? _form;
  EvaluationDraft _initialDraft = const EvaluationDraft();
  EvaluationDraft _draft = const EvaluationDraft();
  EvaluationPreset? _quickPreset;

  bool _loading = true;
  bool _verifyingUncertain = false;
  bool _savingTemp = false;
  bool _submitting = false;
  bool _uncertainLocked = false;
  bool _terminalLocked = false;
  bool _terminalClosed = false;
  bool _tempSavedOnce = false;
  bool _verifiedSubmitted = false;
  bool _verifiedNeedsRefresh = false;
  DateTime? _rateLimitedUntil;
  String? _error;
  Map<String, String> _issues = const {};

  // 长表单输入控制器与定位键统一由页面状态持有，滚出屏幕绝不丢内容。
  final Map<int, TextEditingController> _scoreControllers = {};
  final Map<int, TextEditingController> _textControllers = {};
  final Map<String, GlobalKey> _itemKeys = {};

  bool get _active => mounted && (widget.isAccountCurrent?.call() ?? true);
  DateTime get _now => (widget.now ?? DateTime.now)();
  bool get _isRateLimited => _rateLimitedUntil != null && _now.isBefore(_rateLimitedUntil!);
  bool get _busy => _savingTemp || _submitting;
  bool get _readOnly => _form == null || !_form!.canSubmit || _course.evaluated || _terminalLocked;
  bool get _dirty => !_readOnly && !_uncertainLocked && !_draft.matches(_initialDraft);
  bool get _hasOverLimitText {
    final form = _form;
    if (form == null) return false;
    for (final q in form.questions) {
      if (q.type != EvaluationQuestionType.text || q.maxLength <= 0) continue;
      if ((_draft.questionTexts[q.index]?.length ?? 0) > q.maxLength) return true;
    }
    return false;
  }
  bool get _hasPendingReturn =>
      _uncertainLocked || _terminalClosed || _tempSavedOnce || _verifiedSubmitted || _verifiedNeedsRefresh || _isRateLimited;

  void _markRateLimited({DateTime? until}) {
    final target = until ?? _now.add(const Duration(seconds: 60));
    if (_rateLimitedUntil == null || target.isAfter(_rateLimitedUntil!)) {
      _rateLimitedUntil = target;
    }
    _scheduleRateLimitReset();
  }

  void _clearRateLimited() {
    _rateLimitTimer?.cancel();
    _rateLimitTimer = null;
    _rateLimitedUntil = null;
  }

  void _scheduleRateLimitReset() {
    _rateLimitTimer?.cancel();
    final until = _rateLimitedUntil;
    if (until == null) return;
    final remaining = until.difference(_now);
    if (remaining <= Duration.zero) {
      _rateLimitedUntil = null;
      return;
    }
    _rateLimitTimer = Timer(remaining + const Duration(milliseconds: 50), () {
      if (!mounted) return;
      setState(() {
        if (!_isRateLimited) _rateLimitedUntil = null;
      });
    });
  }

  @override
  void initState() {
    super.initState();
    if (widget.initialRateLimitedUntil != null && _now.isBefore(widget.initialRateLimitedUntil!)) {
      _markRateLimited(until: widget.initialRateLimitedUntil);
    }
    unawaited(_loadForm());
  }

  @override
  void dispose() {
    _rateLimitTimer?.cancel();
    _activeCancel?.cancel();
    for (final c in _scoreControllers.values) {
      c.dispose();
    }
    for (final c in _textControllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _syncControllersFromDraft(EvaluationForm form, EvaluationDraft draft) {
    final validScoreIndices = <int>{};
    for (final item in form.indicators) {
      if (item.type != EvaluationIndicatorType.score) continue;
      validScoreIndices.add(item.index);
      final text = draft.indicatorScores[item.index] != null ? formatEvaluationScore(draft.indicatorScores[item.index]!) : '';
      final controller = _scoreControllers.putIfAbsent(item.index, () => TextEditingController(text: text));
      if (controller.text != text) {
        controller.value = TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length));
      }
    }
    for (final stale in _scoreControllers.keys.where((k) => !validScoreIndices.contains(k)).toList()) {
      _scoreControllers.remove(stale)?.dispose();
    }

    final validTextIndices = <int>{};
    for (final q in form.questions) {
      if (q.type != EvaluationQuestionType.text) continue;
      validTextIndices.add(q.index);
      final text = draft.questionTexts[q.index] ?? '';
      final controller = _textControllers.putIfAbsent(q.index, () => TextEditingController(text: text));
      if (controller.text != text) {
        controller.value = TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length));
      }
    }
    for (final stale in _textControllers.keys.where((k) => !validTextIndices.contains(k)).toList()) {
      _textControllers.remove(stale)?.dispose();
    }
  }

  GlobalKey _keyFor(String id) => _itemKeys.putIfAbsent(id, GlobalKey.new);

  Future<bool> _handleGatewayError(GatewayError? error) async {
    final code = error?.code;
    if (code == GatewayCode.sessionExpired || code == GatewayCode.passwordChangeRequired) {
      await widget.onSessionExpired?.call();
      return true;
    }
    return false;
  }

  Future<void> _loadForm({bool verifyingUncertain = false}) async {
    if (verifyingUncertain && (_verifyingUncertain || _isRateLimited)) return;
    final epoch = ++_loadEpoch;
    _activeCancel?.cancel();
    final cancel = _activeCancel = EduCancelToken();
    setState(() {
      if (verifyingUncertain) {
        _verifyingUncertain = true;
      } else {
        _loading = true;
        _clearRateLimited();
        _error = null;
        _issues = const {};
      }
    });
    try {
      var targetCourse = _course;
      // L1 R2-1 + L1 P2 #1：未确认态刷新核对时，必须先重读课程列表同步最新 evaluated 与 statusKnown 状态，
      // 找不到或状态冲突时保持锁定，绝不误解锁或误标「暂不能评价」。
      if (verifyingUncertain) {
        final coursesRes = await widget.gateway.listEvaluationCourses(widget.round, cancel: cancel);
        if (!mounted || !_active || epoch != _loadEpoch) return;
        if (!coursesRes.ok || coursesRes.data == null) {
          if (await _handleGatewayError(coursesRes.error)) return;
          if (!mounted || !_active || epoch != _loadEpoch) return;
          final isLimited = coursesRes.error?.code == GatewayCode.rateLimited;
          setState(() {
            _verifyingUncertain = false;
            if (isLimited) _markRateLimited();
          });
          showCampusToast(context, coursesRes.error?.message ?? '核对失败，请重试');
          return;
        }
        final matched = coursesRes.data!.where((c) => c.key == _course.key).firstOrNull;
        if (matched == null || !matched.statusKnown) {
          setState(() => _verifyingUncertain = false);
          showCampusToast(context, '未核对到明确状态，请返回列表刷新');
          return;
        }
        targetCourse = matched;
      }

      final result = await widget.gateway.fetchEvaluationForm(widget.round, targetCourse, cancel: cancel);
      if (!mounted || !_active || epoch != _loadEpoch) return;
      if (!result.ok || result.data == null) {
        if (await _handleGatewayError(result.error)) return;
        if (!mounted || !_active || epoch != _loadEpoch) return;
        final isLimited = result.error?.code == GatewayCode.rateLimited;
        if (verifyingUncertain) {
          if (targetCourse.evaluated) {
            // 列表已确认教务登记完成：同步保留限流截止时间（若读表 406，父页收到后记已提交且禁自动刷新）。
            setState(() {
              _course = targetCourse;
              _verifiedSubmitted = true;
              _uncertainLocked = false;
              _verifyingUncertain = false;
              if (isLimited) _markRateLimited();
            });
            Navigator.pop(context, _buildReturnResult());
            return;
          }
          setState(() {
            _verifyingUncertain = false;
            if (isLimited) _markRateLimited();
          });
          showCampusToast(context, result.error?.message ?? '核对失败，请重试');
        } else {
          setState(() {
            _loading = false;
            if (isLimited) _markRateLimited();
            _error = result.error?.message ?? '读取评价表失败';
          });
        }
        return;
      }
      final form = result.data!;
      final initial = EvaluationDraft.fromForm(form);
      _syncControllersFromDraft(form, initial);
      setState(() {
        _course = targetCourse;
        _form = form;
        _initialDraft = initial;
        _draft = initial;
        _quickPreset = null;
        if (verifyingUncertain) {
          if (targetCourse.evaluated) {
            _verifiedSubmitted = true;
          } else {
            _verifiedNeedsRefresh = true;
          }
        }
        _uncertainLocked = false;
        _verifyingUncertain = false;
        _clearRateLimited();
        _loading = false;
        _error = null;
      });
      if (verifyingUncertain && targetCourse.evaluated) {
        showCampusToast(context, '已确认提交成功');
      }
    } catch (error, stack) {
      campusLog('[EvaluationDetailPage] action=load errorType=${error.runtimeType}\n$stack');
      if (mounted && _active && epoch == _loadEpoch) {
        if (verifyingUncertain) {
          setState(() => _verifyingUncertain = false);
          showCampusToast(context, '核对失败，请重试');
        } else {
          setState(() {
            _loading = false;
            _error = '读取评价表失败，请重试';
          });
        }
      }
    } finally {
      if (identical(_activeCancel, cancel)) _activeCancel = null;
    }
  }

  void _applyQuickFill(EvaluationPreset preset) {
    final form = _form;
    if (form == null || _readOnly || _busy || _uncertainLocked) return;
    final blocked = evaluationPresetBlockedReason(form, preset);
    if (blocked != null) {
      showCampusToast(context, blocked);
      return;
    }
    final previousDraft = _draft;
    final previousPreset = _quickPreset;
    final filled = quickFillEvaluationDraft(form, _draft, preset);
    if (filled == null) return;
    _syncControllersFromDraft(form, filled.draft);
    // 保留已有文字题超限报错（R1-05），避免快捷填分清掉字数提示。
    final preservedTextIssues = <String, String>{};
    for (final q in form.questions) {
      if (q.type != EvaluationQuestionType.text || q.maxLength <= 0) continue;
      final text = filled.draft.questionTexts[q.index] ?? '';
      if (text.length > q.maxLength) {
        preservedTextIssues['wj:${q.index}'] = '不能超过 ${q.maxLength} 个字';
      }
    }
    setState(() {
      _draft = filled.draft;
      _quickPreset = preset;
      _issues = preservedTextIssues;
    });
    showCampusToast(
      context,
      '已填 ${filled.filledCount} 项',
      action: '撤销',
      onAction: () {
        if (!mounted || _form == null) return;
        _syncControllersFromDraft(_form!, previousDraft);
        setState(() {
          _draft = previousDraft;
          _quickPreset = previousPreset;
        });
      },
    );
  }

  void _updateIndicatorScore(EvaluationIndicator item, String raw) {
    final trimmed = raw.trim();
    final nextScores = Map<int, double>.from(_draft.indicatorScores);
    final nextIssues = Map<String, String>.from(_issues);
    final key = 'zb:${item.index}';
    if (trimmed.isEmpty) {
      nextScores.remove(item.index);
      nextIssues.remove(key);
    } else {
      final parsed = double.tryParse(trimmed);
      if (parsed == null || !parsed.isFinite) {
        nextScores.remove(item.index);
        nextIssues[key] = '请输入有效数字';
      } else if (!isValidEvaluationScoreNumber(parsed)) {
        nextScores[item.index] = parsed;
        nextIssues[key] = '最多保留一位小数';
      } else if (parsed < item.minScore - 1e-6 || parsed > item.maxScore + 1e-6) {
        nextScores[item.index] = parsed;
        nextIssues[key] = '请填 ${formatEvaluationScore(item.minScore)} 到 ${formatEvaluationScore(item.maxScore)}';
      } else {
        nextScores[item.index] = parsed;
        nextIssues.remove(key);
      }
    }
    setState(() {
      _draft = _draft.copyWith(indicatorScores: nextScores);
      _quickPreset = null;
      _issues = nextIssues;
    });
  }

  void _updateIndicatorRange(EvaluationIndicator item, double sliderValue) {
    final span = item.maxScore - item.minScore;
    final step = item.step > 0 ? item.step : 1.0;
    final steps = span > 0 ? ((sliderValue * span) / step).round() : 0;
    final snapped = (item.minScore + steps * step).clamp(item.minScore, item.maxScore);
    final nextScores = Map<int, double>.from(_draft.indicatorScores)..[item.index] = (snapped * 10).round() / 10;
    final nextIssues = Map<String, String>.from(_issues)..remove('zb:${item.index}');
    setState(() {
      _draft = _draft.copyWith(indicatorScores: nextScores);
      _quickPreset = null;
      _issues = nextIssues;
    });
  }

  void _updateIndicatorRadio(EvaluationIndicator item, String value) {
    final nextOpts = Map<int, String>.from(_draft.indicatorOptions)..[item.index] = value;
    final nextIssues = Map<String, String>.from(_issues)..remove('zb:${item.index}');
    setState(() {
      _draft = _draft.copyWith(indicatorOptions: nextOpts);
      _quickPreset = null;
      _issues = nextIssues;
    });
  }

  void _updateQuestionRadio(EvaluationQuestion q, String value) {
    final next = <int, Set<String>>{
      for (final e in _draft.questionSelections.entries) e.key: Set<String>.from(e.value),
    }..[q.index] = {value};
    final nextIssues = Map<String, String>.from(_issues)..remove('wj:${q.index}');
    setState(() {
      _draft = _draft.copyWith(questionSelections: next);
      if (q.options.every((o) => o.numericScore != null)) _quickPreset = null;
      _issues = nextIssues;
    });
  }

  void _toggleQuestionCheckbox(EvaluationQuestion q, String value) {
    final next = <int, Set<String>>{
      for (final e in _draft.questionSelections.entries) e.key: Set<String>.from(e.value),
    };
    final set = next.putIfAbsent(q.index, () => <String>{});
    if (!set.remove(value)) set.add(value);
    final nextIssues = Map<String, String>.from(_issues)..remove('wj:${q.index}');
    setState(() {
      _draft = _draft.copyWith(questionSelections: next);
      _issues = nextIssues;
    });
  }

  void _updateQuestionText(EvaluationQuestion q, String value) {
    final next = Map<int, String>.from(_draft.questionTexts)..[q.index] = value;
    final nextIssues = Map<String, String>.from(_issues);
    final key = 'wj:${q.index}';
    if (q.maxLength > 0 && value.length > q.maxLength) {
      nextIssues[key] = '不能超过 ${q.maxLength} 个字';
    } else {
      nextIssues.remove(key);
    }
    setState(() {
      _draft = _draft.copyWith(questionTexts: next);
      _issues = nextIssues;
    });
  }

  void _scrollToFirstIssue(String key) {
    final ctx = _itemKeys[key]?.currentContext;
    if (ctx == null) return;
    unawaited(Scrollable.ensureVisible(
      ctx,
      duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
      alignment: 0.2,
    ));
  }

  Future<void> _saveTemp() async {
    final form = _form;
    if (form == null || _readOnly || _busy || _uncertainLocked || _isRateLimited || _hasOverLimitText) return;
    FocusScope.of(context).unfocus();
    final check = validateEvaluationDraft(form, _draft, tempSave: true);
    if (!check.valid) {
      if (check.issues.isNotEmpty) {
        setState(() => _issues = check.issues);
        if (check.firstKey case final key?) _scrollToFirstIssue(key);
      }
      showCampusToast(context, check.firstMessage ?? '还没有可暂存的内容');
      return;
    }
    setState(() => _savingTemp = true);
    final cancel = _activeCancel = EduCancelToken();
    try {
      final result = await widget.gateway.submitEvaluation(form, _draft, tempSave: true, cancel: cancel);
      if (!mounted || !_active) return;
      if (!result.ok || result.data == null) {
        if (await _handleGatewayError(result.error)) return;
        if (!mounted || !_active) return;
        if (result.error?.code == GatewayCode.rateLimited) {
          setState(_markRateLimited);
        }
        showCampusToast(context, result.error?.message ?? '暂存失败，请重试');
        return;
      }
      final outcome = result.data!;
      switch (outcome.status) {
        case EvaluationWriteStatus.confirmed:
          setState(() {
            _initialDraft = _draft;
            _tempSavedOnce = true;
            _issues = const {};
          });
          showCampusToast(context, '已暂存');
        case EvaluationWriteStatus.uncertain:
          setState(() => _uncertainLocked = true);
          showCampusToast(context, outcome.message.isEmpty ? '暂存结果未确认，请刷新核对' : outcome.message);
        case EvaluationWriteStatus.rejected:
          _applyTerminalOutcome(outcome.terminalReason);
          showCampusToast(context, outcome.message.isEmpty ? '暂存未生效，请重试' : outcome.message);
        case EvaluationWriteStatus.notRun:
          showCampusToast(context, outcome.message.isEmpty ? '暂存未生效，请重试' : outcome.message);
      }
    } catch (error, stack) {
      campusLog('[EvaluationDetailPage] action=tmpsave errorType=${error.runtimeType}\n$stack');
      if (mounted && _active) showCampusToast(context, '暂存失败，请重试');
    } finally {
      if (identical(_activeCancel, cancel)) _activeCancel = null;
      if (mounted) setState(() => _savingTemp = false);
    }
  }

  void _applyTerminalOutcome(EvaluationTerminalReason? reason) {
    if (reason == null) return;
    setState(() {
      _terminalLocked = true;
      _verifiedNeedsRefresh = true;
      if (reason == EvaluationTerminalReason.alreadyEvaluated) {
        _course = _course.copyWith(evaluated: true);
        _verifiedSubmitted = true;
      } else if (reason == EvaluationTerminalReason.roundClosed) {
        _terminalClosed = true;
      }
    });
  }

  Future<void> _submit() async {
    final form = _form;
    if (form == null || _readOnly || _busy || _uncertainLocked || _isRateLimited || _hasOverLimitText) return;
    FocusScope.of(context).unfocus();
    final check = validateEvaluationDraft(form, _draft, tempSave: false);
    if (!check.valid) {
      setState(() => _issues = check.issues);
      if (check.firstKey case final key?) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _scrollToFirstIssue(key);
        });
      }
      final formIssue = check.issues['form'];
      showCampusToast(context, formIssue ?? '还有 ${check.issues.length} 项未完成');
      return;
    }
    final confirmed = await showCampusConfirm(
      context,
      title: '提交这门评价？',
      message: '提交后不能修改。',
      action: '确认提交',
      cancel: '取消',
      destructive: true,
    );
    if (!_active || !confirmed) return;
    setState(() => _submitting = true);
    final cancel = _activeCancel = EduCancelToken();
    try {
      final result = await widget.gateway.submitEvaluation(form, _draft, tempSave: false, cancel: cancel);
      if (!mounted || !_active) return;
      if (!result.ok || result.data == null) {
        if (await _handleGatewayError(result.error)) return;
        if (!mounted || !_active) return;
        if (result.error?.code == GatewayCode.rateLimited) {
          setState(_markRateLimited);
        }
        showCampusToast(context, result.error?.message ?? '提交失败，请重试');
        return;
      }
      final outcome = result.data!;
      switch (outcome.status) {
        case EvaluationWriteStatus.confirmed:
          unawaited(HapticFeedback.mediumImpact());
          Navigator.pop(context, const EvaluationDetailResult(courseStatus: EvaluationDetailCourseStatus.submitted));
        case EvaluationWriteStatus.uncertain:
          setState(() => _uncertainLocked = true);
          showCampusToast(context, outcome.message.isEmpty ? '提交结果未确认，请刷新核对' : outcome.message);
        case EvaluationWriteStatus.rejected:
          _applyTerminalOutcome(outcome.terminalReason);
          showCampusToast(context, outcome.message.isEmpty ? '提交未生效，请重试' : outcome.message);
        case EvaluationWriteStatus.notRun:
          showCampusToast(context, outcome.message.isEmpty ? '提交未生效，请重试' : outcome.message);
      }
    } catch (error, stack) {
      campusLog('[EvaluationDetailPage] action=submit errorType=${error.runtimeType}\n$stack');
      if (mounted && _active) showCampusToast(context, '提交失败，请重试');
    } finally {
      if (identical(_activeCancel, cancel)) _activeCancel = null;
      if (mounted) setState(() => _submitting = false);
    }
  }

  EvaluationDetailResult? _buildReturnResult() {
    final status = _verifiedSubmitted
        ? EvaluationDetailCourseStatus.submitted
        : _terminalClosed
            ? EvaluationDetailCourseStatus.terminalClosed
            : _uncertainLocked
                ? EvaluationDetailCourseStatus.uncertain
                : EvaluationDetailCourseStatus.unchanged;
    final res = EvaluationDetailResult(
      courseStatus: status,
      tempSaved: _tempSavedOnce,
      needsRefresh: _verifiedNeedsRefresh,
      rateLimitedUntil: _isRateLimited ? _rateLimitedUntil : null,
    );
    return res.isEmpty ? null : res;
  }

  Future<void> _handleBack() async {
    if (_busy || _verifyingUncertain) return;
    if (_dirty) {
      final discard = await _confirmDiscard();
      if (!discard || !mounted) return;
    }
    if (!mounted) return;
    Navigator.pop(context, _buildReturnResult());
  }

  Future<bool> _confirmDiscard() => showCampusConfirm(
    context,
    title: '放弃修改？',
    message: '这次填的不会保留。',
    action: '放弃',
    cancel: '继续填写',
    destructive: true,
  );

  Widget _buildSummaryCard(EvaluationForm form) {
    final palette = CampusPalette.of(context);
    final titleStyle = TextStyle(fontSize: CampusFontSize.title, fontWeight: FontWeight.w600, color: palette.onSurface);
    final secondary = TextStyle(fontSize: CampusFontSize.secondary, color: palette.onSurfaceVariant);
    final totalStyle = TextStyle(
      fontSize: CampusFontSize.headline,
      fontWeight: FontWeight.w600,
      height: 1.15,
      color: palette.onSurface,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final total = _draft.totalScore(form);
    final totalText = total == null ? '—' : formatEvaluationScore(total);

    // 摘要状态严格区分原因（L1-2 + L1-3）：仅 _course.evaluated 为真写「已评」，未确认常驻 attentionText。
    String? statusLabel;
    Color statusColor = palette.onSurfaceVariant;
    if (_uncertainLocked) {
      statusLabel = '未确认';
      statusColor = palette.attentionText;
    } else if (_course.evaluated) {
      statusLabel = '已评';
    } else if (!form.round.open) {
      if (form.round.isEnded(_now)) {
        statusLabel = '已截止';
      } else if (form.round.isUpcoming(_now)) {
        statusLabel = '未开始';
      } else {
        statusLabel = '暂不能评价';
      }
    } else if (!form.canSubmit) {
      statusLabel = '暂不能评价';
    } else if (_course.tempSaved || _tempSavedOnce) {
      statusLabel = '已暂存';
    }

    final hasTeacher = _course.teacherName.isNotEmpty;
    return CampusSurface(
      padding: const EdgeInsets.all(20),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                BalancedText(_course.courseName, style: titleStyle),
                if (hasTeacher || statusLabel != null) ...[
                  const SizedBox(height: CampusGap.tight),
                  if (_uncertainLocked && statusLabel != null)
                    Wrap(
                      spacing: CampusGap.tight,
                      runSpacing: CampusGap.hairline,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (hasTeacher) Text(_course.teacherName, style: secondary),
                        if (hasTeacher) Text('·', style: secondary),
                        Text(
                          statusLabel,
                          style: TextStyle(
                            fontSize: CampusFontSize.secondary,
                            fontWeight: FontWeight.w600,
                            color: statusColor,
                          ),
                        ),
                      ],
                    )
                  else
                    DotSeparatedText(
                      [
                        if (hasTeacher) _course.teacherName,
                        ?statusLabel,
                      ].join(' · '),
                      style: secondary,
                    ),
                ],
              ],
            ),
          ),
          if (form.indicators.isNotEmpty) ...[
            const SizedBox(width: CampusGap.large),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(totalText, style: totalStyle),
                Text('总分', style: secondary),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildQuickFillBar(EvaluationForm form) {
    const presets = [EvaluationPreset.full, EvaluationPreset.excellentVaried, EvaluationPreset.good];
    final fullBlocked = evaluationPresetBlockedReason(form, EvaluationPreset.full);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: CampusGap.small,
          runSpacing: CampusGap.small,
          children: [
            for (final preset in presets)
              CampusGlassChip(
                label: preset.label,
                selected: _quickPreset == preset,
                unavailable: evaluationPresetBlockedReason(form, preset) != null,
                onSelected: _busy || _uncertainLocked ? null : (_) => _applyQuickFill(preset),
              ),
          ],
        ),
        if (fullBlocked != null) ...[
          const SizedBox(height: CampusGap.tight),
          Text(fullBlocked, style: TextStyle(fontSize: CampusFontSize.secondary, color: CampusPalette.of(context).onSurfaceVariant)),
        ],
      ],
    );
  }

  Widget _buildIndicatorRow(EvaluationIndicator item) {
    final palette = CampusPalette.of(context);
    final bodyStyle = TextStyle(fontSize: CampusFontSize.body, height: 1.4, color: palette.onSurface);
    final secondary = TextStyle(fontSize: CampusFontSize.secondary, color: palette.onSurfaceVariant);
    final keyId = 'zb:${item.index}';
    final issue = _issues[keyId];
    final numberPrefix = '${item.index + 1}. ';

    Widget titleRow({Widget? trailing}) => Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(numberPrefix, style: bodyStyle),
        Expanded(child: BalancedText(item.title, style: bodyStyle)),
        if (trailing != null) ...[
          const SizedBox(width: CampusGap.medium),
          trailing,
        ],
      ],
    );

    // 只读态与未确认锁定态统一显示对齐题干的已选/已填文本，避免禁用态色块丢失选中反馈（P2-8 + P2-9）。
    if (_readOnly || _uncertainLocked) {
      final valueText = switch (item.type) {
        EvaluationIndicatorType.radio => item.options.where((o) => o.value == _draft.indicatorOptions[item.index]).firstOrNull?.label ?? '—',
        _ => _draft.indicatorScores[item.index] != null
            ? '${formatEvaluationScore(_draft.indicatorScores[item.index]!)} / ${formatEvaluationScore(item.maxScore)}'
            : '—',
      };
      return Padding(
        key: _keyFor(keyId),
        padding: const EdgeInsets.all(CampusGap.large),
        child: LayoutBuilder(builder: (innerContext, _) {
          final indent = campusTextWidth(innerContext, numberPrefix, style: bodyStyle);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              titleRow(),
              const SizedBox(height: CampusGap.small),
              Padding(
                padding: EdgeInsets.only(left: indent),
                child: Text(valueText, style: TextStyle(fontSize: CampusFontSize.body, fontWeight: FontWeight.w600, color: palette.primary)),
              ),
            ],
          );
        }),
      );
    }

    Widget control;
    switch (item.type) {
      case EvaluationIndicatorType.score:
        final suffix = '/ ${formatEvaluationScore(item.maxScore)}';
        final controller = _scoreControllers.putIfAbsent(
          item.index,
          () => TextEditingController(
            text: _draft.indicatorScores[item.index] != null ? formatEvaluationScore(_draft.indicatorScores[item.index]!) : '',
          ),
        );
        final inputStyle = TextStyle(
          fontSize: CampusFontSize.body,
          color: palette.onSurface,
          fontFeatures: const [FontFeature.tabularFigures()],
        );
        final maxLabel = formatEvaluationScore(item.maxScore);
        final belowMax = item.maxScore > item.minScore
            ? formatEvaluationScore(((item.maxScore - 0.1).clamp(item.minScore, item.maxScore) * 10).round() / 10)
            : maxLabel;
        // 在 LayoutBuilder 内部 context 量取 maxLabel 与 max-0.1 两者较宽者（L1 R2-2），并预留内边距与光标余量，
        // 保证 4.5/5、9.5/10、99.5/100 均不裁切且 360dp 1.0× 保持左右排；以 suffixIcon 常驻展示满分上限（L1-4）。
        control = LayoutBuilder(builder: (innerContext, constraints) {
          final valueWidth = math.max(
            campusTextWidth(innerContext, maxLabel, style: inputStyle),
            campusTextWidth(innerContext, belowMax, style: inputStyle),
          );
          final suffixWidth = campusTextWidth(innerContext, suffix, style: secondary);
          final fieldWidth = math.max(96.0, valueWidth + suffixWidth + CampusGap.large * 2 + CampusGap.medium + 4);
          final scoreField = SizedBox(
            width: fieldWidth,
            child: TextField(
              controller: controller,
              enabled: !_busy && !_uncertainLocked,
              textAlign: TextAlign.end,
              style: inputStyle,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: [
                TextInputFormatter.withFunction((oldValue, newValue) {
                  if (newValue.text.isEmpty) return newValue;
                  return RegExp(r'^\d{0,4}(?:\.\d?)?$').hasMatch(newValue.text) ? newValue : oldValue;
                }),
              ],
              decoration: InputDecoration(
                isDense: true,
                contentPadding: const EdgeInsets.fromLTRB(CampusGap.medium, CampusGap.small, CampusGap.tight, CampusGap.small),
                hintText: '—',
                hintStyle: secondary,
                suffixIcon: Padding(
                  padding: const EdgeInsets.only(right: CampusGap.medium),
                  child: Text(suffix, style: secondary),
                ),
                suffixIconConstraints: const BoxConstraints(minWidth: 0, minHeight: 0),
                errorText: null,
              ),
              onChanged: (val) => _updateIndicatorScore(item, val),
            ),
          );
          final scale = MediaQuery.textScalerOf(innerContext).scale(14) / 14;
          final sideBySide = constraints.maxWidth - fieldWidth - CampusGap.medium >= 160 * scale;
          if (sideBySide) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(child: titleRow()),
                const SizedBox(width: CampusGap.medium),
                scoreField,
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              titleRow(),
              const SizedBox(height: CampusGap.medium),
              Align(alignment: AlignmentDirectional.centerEnd, child: scoreField),
            ],
          );
        });
      case EvaluationIndicatorType.radio:
        final selected = _draft.indicatorOptions[item.index];
        control = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            titleRow(),
            const SizedBox(height: CampusGap.medium),
            Wrap(
              spacing: CampusGap.small,
              runSpacing: CampusGap.small,
              children: [
                for (final opt in item.options)
                  CampusGlassChip(
                    label: opt.label,
                    selected: selected == opt.value,
                    onSelected: _busy || _uncertainLocked ? null : (_) => _updateIndicatorRadio(item, opt.value),
                  ),
              ],
            ),
          ],
        );
      case EvaluationIndicatorType.range:
        final current = _draft.indicatorScores[item.index];
        final span = item.maxScore - item.minScore;
        final normalized = current == null || span <= 0 ? 0.0 : ((current - item.minScore) / span).clamp(0.0, 1.0);
        final valueLabel = current == null ? '未评' : formatEvaluationScore(current);
        control = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            titleRow(
              trailing: Text(
                valueLabel,
                style: TextStyle(
                  fontSize: CampusFontSize.body,
                  fontWeight: FontWeight.w600,
                  color: current == null ? palette.onSurfaceVariant : palette.primary,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            const SizedBox(height: CampusGap.small),
            CampusSlider(
              value: normalized,
              label: '${item.title}，$valueLabel',
              onChanged: _busy || _uncertainLocked ? null : (v) => _updateIndicatorRange(item, v),
            ),
          ],
        );
    }

    return Padding(
      key: _keyFor(keyId),
      padding: const EdgeInsets.all(CampusGap.large),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          control,
          if (issue != null) ...[
            const SizedBox(height: CampusGap.small),
            Text(issue, style: TextStyle(fontSize: CampusFontSize.secondary, color: palette.danger)),
          ],
        ],
      ),
    );
  }

  Widget _buildQuestionRow(EvaluationQuestion q) {
    final palette = CampusPalette.of(context);
    final bodyStyle = TextStyle(fontSize: CampusFontSize.body, height: 1.4, color: palette.onSurface);
    final keyId = 'wj:${q.index}';
    final issue = _issues[keyId];
    final tags = [
      if (q.type == EvaluationQuestionType.checkbox) '多选',
      if (!q.required) '选填',
    ];
    final titleText = tags.isEmpty ? q.title : '${q.title}（${tags.join('、')}）';

    final numberPrefix = '${q.index + 1}. ';
    Widget heading = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(numberPrefix, style: bodyStyle),
        Expanded(child: BalancedText(titleText, style: bodyStyle)),
      ],
    );

    if (_readOnly || _uncertainLocked) {
      final selected = _draft.questionSelections[q.index] ?? const <String>{};
      final valueText = q.type == EvaluationQuestionType.text
          ? ((_draft.questionTexts[q.index] ?? '').trim().isEmpty ? '未填' : _draft.questionTexts[q.index]!.trim())
          : [
              for (final opt in q.options)
                if (selected.contains(opt.value)) opt.label,
            ].join('、');
      return Padding(
        key: _keyFor(keyId),
        padding: const EdgeInsets.all(CampusGap.large),
        child: LayoutBuilder(builder: (innerContext, _) {
          final indent = campusTextWidth(innerContext, numberPrefix, style: bodyStyle);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              heading,
              const SizedBox(height: CampusGap.small),
              Padding(
                padding: EdgeInsets.only(left: indent),
                child: Text(
                  valueText.isEmpty ? '未选' : valueText,
                  style: TextStyle(fontSize: CampusFontSize.body, fontWeight: FontWeight.w600, color: palette.primary),
                ),
              ),
            ],
          );
        }),
      );
    }

    final highContrast = MediaQuery.highContrastOf(context);
    final selected = _draft.questionSelections[q.index] ?? const <String>{};

    Widget body;
    switch (q.type) {
      case EvaluationQuestionType.radio:
        body = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final opt in q.options) ...[
              const SizedBox(height: CampusGap.tight),
              _RadioOptionRow(
                label: opt.label,
                selected: selected.contains(opt.value),
                highContrast: highContrast,
                enabled: !_busy && !_uncertainLocked,
                onTap: () => _updateQuestionRadio(q, opt.value),
              ),
            ],
          ],
        );
      case EvaluationQuestionType.checkbox:
        body = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final opt in q.options)
              InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: _busy || _uncertainLocked ? null : () => _toggleQuestionCheckbox(q, opt.value),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 48),
                  child: Row(
                    children: [
                      Checkbox(
                        value: selected.contains(opt.value),
                        onChanged: _busy || _uncertainLocked ? null : (_) => _toggleQuestionCheckbox(q, opt.value),
                      ),
                      Expanded(child: Text(opt.label, style: bodyStyle)),
                    ],
                  ),
                ),
              ),
          ],
        );
      case EvaluationQuestionType.text:
        final controller = _textControllers.putIfAbsent(
          q.index,
          () => TextEditingController(text: _draft.questionTexts[q.index] ?? ''),
        );
        body = TextField(
          controller: controller,
          enabled: !_busy && !_uncertainLocked,
          minLines: 3,
          maxLines: 6,
          maxLength: q.maxLength > 0 ? q.maxLength : null,
          maxLengthEnforcement: MaxLengthEnforcement.none,
          decoration: const InputDecoration(hintText: '填写评价内容'),
          onChanged: (val) => _updateQuestionText(q, val),
        );
    }

    return Padding(
      key: _keyFor(keyId),
      padding: const EdgeInsets.all(CampusGap.large),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          heading,
          const SizedBox(height: CampusGap.medium),
          body,
          if (issue != null) ...[
            const SizedBox(height: CampusGap.small),
            Text(issue, style: TextStyle(fontSize: CampusFontSize.secondary, color: palette.danger)),
          ],
        ],
      ),
    );
  }

  Widget? _buildBottomBar(bool keyboardOpen) {
    final form = _form;
    if (form == null || _readOnly || keyboardOpen) return null;
    if (_isRateLimited) {
      return CampusToastAnchor(
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.small, CampusGap.large, CampusGap.large),
            child: Text(
              '教务提示请求太过频繁，请稍后再试',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: CampusFontSize.secondary, color: CampusPalette.of(context).danger),
            ),
          ),
        ),
      );
    }
    if (_uncertainLocked) {
      return CampusToastAnchor(
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.small, CampusGap.large, CampusGap.large),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton(
                style: campusProminent,
                onPressed: _verifyingUncertain ? null : () => _loadForm(verifyingUncertain: true),
                child: CampusBusyContent(
                  busy: _verifyingUncertain,
                  label: '刷新核对',
                  busyLabel: '核对中',
                  icon: const CampusIcon(CampusIcons.sync, size: 20),
                ),
              ),
            ),
          ),
        ),
      );
    }
    final disabledWrite = _busy || _hasOverLimitText;
    return CampusToastAnchor(
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.small, CampusGap.large, CampusGap.large),
          child: LayoutBuilder(builder: (context, constraints) {
            final tempBtn = OutlinedButton(
              onPressed: disabledWrite ? null : _saveTemp,
              child: CampusBusyContent(
                busy: _savingTemp,
                label: '暂存',
                busyLabel: '暂存中',
                icon: const CampusIcon(CampusIcons.saveDraft, size: 20),
              ),
            );
            final submitBtn = FilledButton(
              style: campusProminent,
              onPressed: disabledWrite ? null : _submit,
              child: CampusBusyContent(
                busy: _submitting,
                label: '提交',
                busyLabel: '提交中',
                icon: const CampusIcon(CampusIcons.check, size: 20),
              ),
            );
            final tempNeeded = campusTextWidth(context, '暂存中') + 64;
            final submitNeeded = campusTextWidth(context, '提交中') + 64;
            final rowAvailable = constraints.maxWidth - CampusGap.medium;
            final fitsRow = rowAvailable * 0.4 >= tempNeeded && rowAvailable * 0.6 >= submitNeeded;
            if (fitsRow) {
              return Row(
                children: [
                  Expanded(flex: 2, child: tempBtn),
                  const SizedBox(width: CampusGap.medium),
                  Expanded(flex: 3, child: submitBtn),
                ],
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                submitBtn,
                const SizedBox(height: CampusGap.small),
                tempBtn,
              ],
            );
          }),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // 键盘高度在 Scaffold 外层读取（规格 §3），避免 Scaffold 自己消耗 viewInsets 后感知不到键盘。
    final keyboardOpen = MediaQuery.viewInsetsOf(context).bottom > 0;
    final palette = CampusPalette.of(context);
    final secondary = TextStyle(fontSize: CampusFontSize.secondary, color: palette.onSurfaceVariant);
    final bottomBar = _buildBottomBar(keyboardOpen);
    final form = _form;

    Widget body;
    if (_loading && form == null) {
      body = const CampusLoading(label: '正在读取评价表', network: true);
    } else if (_error != null && form == null) {
      body = _isRateLimited
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(CampusGap.section),
                child: Text(
                  _error!,
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: CampusFontSize.body, color: palette.danger),
                ),
              ),
            )
          : CampusLoadError(message: _error!, onRetry: _loadForm);
    } else if (form != null) {
      final filledInd = _draft.filledIndicatorCount(form);
      final filledQ = _draft.filledQuestionCount(form);
      final blockedNotice = !form.canSubmit && !_course.evaluated && form.round.open
          ? (form.integrityError ??
              (form.unsupportedRequiredCount > 0 ? '含暂不支持的必填题型，请在教务网页完成' : null))
          : null;
      // 仅在网络写/核对中拦截触摸，未确认锁定态允许自由滚动查看已填内容（P2-8），各控件本身已禁用。
      body = CampusReloadGuard(
        loading: _busy || _verifyingUncertain,
        child: CampusScrollFade(
          child: CustomScrollView(
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.large, CampusGap.large, 0),
                sliver: SliverToBoxAdapter(child: _buildSummaryCard(form)),
              ),
              if (blockedNotice != null)
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.medium, CampusGap.large, 0),
                  sliver: SliverToBoxAdapter(
                    child: Text(blockedNotice, style: TextStyle(fontSize: CampusFontSize.secondary, color: palette.danger)),
                  ),
                ),
              if (!_readOnly && !_uncertainLocked)
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.medium, CampusGap.large, 0),
                  sliver: SliverToBoxAdapter(child: _buildQuickFillBar(form)),
                ),
              if (_issues['form'] case final formError?)
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.medium, CampusGap.large, 0),
                  sliver: SliverToBoxAdapter(
                    child: Text(formError, style: TextStyle(fontSize: CampusFontSize.secondary, color: palette.danger)),
                  ),
                ),
              if (form.indicators.isNotEmpty) ...[
                SliverPadding(
                  padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
                  sliver: SliverToBoxAdapter(
                    child: CampusSectionHeader(
                      title: '评分',
                      trailing: _readOnly
                          ? Text('${form.indicators.length} 项', style: secondary)
                          : Text('已填 $filledInd / ${form.indicators.length}', style: secondary),
                    ),
                  ),
                ),
                SliverPadding(
                  padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
                  sliver: CampusSliverCard(
                    sliver: SliverList.builder(
                      itemCount: form.indicators.length,
                      itemBuilder: (context, index) => CampusCardRow(
                        first: index == 0,
                        last: index == form.indicators.length - 1,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (index > 0) Divider(height: 1, indent: CampusGap.large, color: palette.outlineSubtle),
                            _buildIndicatorRow(form.indicators[index]),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
              if (form.questions.isNotEmpty) ...[
                SliverPadding(
                  padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
                  sliver: SliverToBoxAdapter(
                    child: CampusSectionHeader(
                      title: '问卷',
                      trailing: _readOnly
                          ? Text('${form.questions.length} 题', style: secondary)
                          : Text('已填 $filledQ / ${form.questions.length}', style: secondary),
                    ),
                  ),
                ),
                SliverPadding(
                  padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
                  sliver: CampusSliverCard(
                    sliver: SliverList.builder(
                      itemCount: form.questions.length,
                      itemBuilder: (context, index) => CampusCardRow(
                        first: index == 0,
                        last: index == form.questions.length - 1,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (index > 0) Divider(height: 1, indent: CampusGap.large, color: palette.outlineSubtle),
                            _buildQuestionRow(form.questions[index]),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
              const SliverToBoxAdapter(child: SizedBox(height: CampusGap.section)),
              if (bottomBar == null) const CampusScrollTail(),
            ],
          ),
        ),
      );
    } else {
      body = const SizedBox.shrink();
    }

    return PopScope(
      canPop: !_dirty && !_busy && !_verifyingUncertain && !_hasPendingReturn,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        unawaited(_handleBack());
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(tooltip: '返回', onPressed: _handleBack, icon: const CampusIcon(CampusIcons.back)),
          title: const Text('评价课程'),
        ),
        body: SafeArea(
          bottom: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: body),
                  ?bottomBar,
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RadioOptionRow extends StatelessWidget {
  const _RadioOptionRow({
    required this.label,
    required this.selected,
    required this.highContrast,
    required this.enabled,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final bool highContrast;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    return MergeSemantics(
      child: Semantics(
        inMutuallyExclusiveGroup: true,
        selected: selected,
        button: true,
        child: Material(
          color: selected ? palette.selectedFill : Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: selected ? palette.selectedEdge() : BorderSide.none,
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: enabled ? onTap : null,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: CampusGap.medium, vertical: CampusGap.small),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        label,
                        style: TextStyle(
                          fontSize: CampusFontSize.body,
                          fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                          color: selected ? palette.primary : palette.onSurface,
                        ),
                      ),
                    ),
                    if (selected && highContrast) ...[
                      const SizedBox(width: CampusGap.small),
                      CampusIcon(CampusIcons.check, size: 18, color: palette.primary),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
