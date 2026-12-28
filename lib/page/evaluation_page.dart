import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:superxd/application/campus_evaluation.dart';
import 'package:superxd/domain/campus_gateway.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/evaluation.dart';
import 'package:superxd/domain/gateway_code.dart';
import 'package:superxd/page/evaluation_detail_page.dart';
import 'package:superxd/page/schedule_merge_view.dart';
import 'package:superxd/theme/campus_empty.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_rolling_text.dart';
import 'package:superxd/theme/campus_section_header.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';

// [人工决策-2026-12-28 17:45:00] 教学评价仅驻留内存、不写本机库，因此打开「教学评价」即主动联网读取开放轮次与课程列表
// （例外于「仅点同步才访教务」的课表/成绩离线原则）；刷新、切换轮次与退出均通过操作级 EduCancelToken 隔离取消。
class EvaluationPage extends StatefulWidget {
  const EvaluationPage({
    super.key,
    required this.gateway,
    this.isAccountCurrent,
    this.onSessionExpired,
    this.now,
  });

  final CampusGateway gateway;
  final bool Function()? isAccountCurrent;
  final Future<void> Function()? onSessionExpired;
  final DateTime Function()? now;

  @override
  State<EvaluationPage> createState() => _EvaluationPageState();
}

class _BatchConfig {
  const _BatchConfig({
    required this.preset,
    required this.customRatio,
    required this.commentText,
    required this.courses,
  });

  final EvaluationPreset preset;
  final double customRatio;
  final String commentText;
  final List<EvaluationCourse> courses;
}

class _EvaluationPageState extends State<EvaluationPage> {
  late final _runner = CampusEvaluationRunner(widget.gateway);
  EduCancelToken? _loadCancel;
  int _loadEpoch = 0;

  List<EvaluationRound>? _rounds;
  EvaluationRound? _selectedRound;
  List<EvaluationCourse>? _courses;

  bool _loadingRounds = true;
  bool _loadingCourses = false;
  bool _refreshing = false;
  String? _roundError;
  String? _courseError;

  bool _runningBatch = false;
  EvaluationBatchProgress? _batchProgress;
  EvaluationBatchOutcome? _batchOutcome;
  _BatchConfig? _lastBatchConfig;

  bool get _active => mounted && (widget.isAccountCurrent?.call() ?? true);
  DateTime get _now => (widget.now ?? DateTime.now)();

  List<EvaluationCourse> get _pendingCourses =>
      [for (final c in _courses ?? const <EvaluationCourse>[]) if (!c.evaluated) c];
  List<EvaluationCourse> get _evaluatedCourses =>
      [for (final c in _courses ?? const <EvaluationCourse>[]) if (c.evaluated) c];

  @override
  void initState() {
    super.initState();
    unawaited(_loadInitial());
  }

  @override
  void dispose() {
    _loadCancel?.cancel();
    _runner.abortImmediately();
    super.dispose();
  }

  Future<bool> _handleGatewayError(GatewayError? error) async {
    final code = error?.code;
    if (code == GatewayCode.sessionExpired || code == GatewayCode.passwordChangeRequired) {
      await widget.onSessionExpired?.call();
      return true;
    }
    return false;
  }

  Future<void> _loadInitial() async {
    final epoch = ++_loadEpoch;
    _loadCancel?.cancel();
    final cancel = _loadCancel = EduCancelToken();
    setState(() {
      _loadingRounds = true;
      _roundError = null;
      _courseError = null;
      _batchProgress = null;
      _batchOutcome = null;
    });
    try {
      final result = await widget.gateway.listEvaluationRounds(cancel: cancel);
      if (!_active || epoch != _loadEpoch) return;
      if (!result.ok || result.data == null) {
        if (await _handleGatewayError(result.error)) return;
        setState(() {
          _loadingRounds = false;
          _roundError = result.error?.message ?? '读取评教轮次失败';
        });
        return;
      }
      final rounds = result.data!;
      final preferred = _pickDefaultRound(rounds);
      setState(() {
        _rounds = rounds;
        _selectedRound = preferred;
        _courses = preferred == null ? const [] : null;
        _loadingRounds = false;
      });
      if (preferred != null) {
        await _loadCourses(preferred, epoch: epoch, cancel: cancel, keepExisting: false);
      }
    } catch (error, stack) {
      campusLog('[EvaluationPage] action=loadRounds errorType=${error.runtimeType}\n$stack');
      if (_active && epoch == _loadEpoch) {
        setState(() {
          _loadingRounds = false;
          _roundError = '读取评教失败，请重试';
        });
      }
    }
  }

  EvaluationRound? _pickDefaultRound(List<EvaluationRound> rounds) {
    if (rounds.isEmpty) return null;
    final currentCode = _selectedRound?.roundCode;
    if (currentCode != null) {
      final same = rounds.where((r) => r.roundCode == currentCode).firstOrNull;
      if (same != null) return same;
    }
    return rounds.where((r) => r.open).firstOrNull ?? rounds.first;
  }

  Future<void> _loadCourses(
    EvaluationRound round, {
    required int epoch,
    required EduCancelToken cancel,
    required bool keepExisting,
  }) async {
    if (!keepExisting) {
      setState(() {
        _loadingCourses = true;
        _courseError = null;
        _courses = null;
        _batchProgress = null;
        _batchOutcome = null;
      });
    }
    try {
      final result = await widget.gateway.listEvaluationCourses(round, cancel: cancel);
      if (!mounted || !_active || epoch != _loadEpoch) return;
      if (!result.ok || result.data == null) {
        if (await _handleGatewayError(result.error)) return;
        if (!mounted || !_active || epoch != _loadEpoch) return;
        if (keepExisting) {
          showCampusToast(context, result.error?.message ?? '刷新失败，请重试');
        } else {
          setState(() {
            _loadingCourses = false;
            _courseError = result.error?.message ?? '读取评教课程失败';
          });
        }
        return;
      }
      setState(() {
        _courses = result.data!;
        _loadingCourses = false;
        _courseError = null;
        _batchProgress = null;
        _batchOutcome = null;
      });
    } catch (error, stack) {
      campusLog('[EvaluationPage] action=loadCourses errorType=${error.runtimeType}\n$stack');
      if (mounted && _active && epoch == _loadEpoch) {
        if (keepExisting) {
          showCampusToast(context, '刷新失败，请重试');
        } else {
          setState(() {
            _loadingCourses = false;
            _courseError = '读取评教课程失败，请重试';
          });
        }
      }
    }
  }

  Future<void> _refresh() async {
    if (_runningBatch || _loadingRounds || _refreshing) return;
    if (_rounds == null) return _loadInitial();
    final epoch = ++_loadEpoch;
    _loadCancel?.cancel();
    final cancel = _loadCancel = EduCancelToken();
    setState(() => _refreshing = true);
    try {
      final roundsRes = await widget.gateway.listEvaluationRounds(cancel: cancel);
      if (!mounted || !_active || epoch != _loadEpoch) return;
      if (!roundsRes.ok || roundsRes.data == null) {
        if (await _handleGatewayError(roundsRes.error)) return;
        if (mounted && _active && epoch == _loadEpoch) {
          showCampusToast(context, roundsRes.error?.message ?? '刷新失败，请重试');
        }
        return;
      }
      final rounds = roundsRes.data!;
      final nextRound = _pickDefaultRound(rounds);
      setState(() {
        _rounds = rounds;
        _selectedRound = nextRound;
      });
      if (nextRound == null) {
        setState(() {
          _courses = const [];
          _batchProgress = null;
          _batchOutcome = null;
        });
        return;
      }
      await _loadCourses(nextRound, epoch: epoch, cancel: cancel, keepExisting: _courses != null);
    } catch (error, stack) {
      campusLog('[EvaluationPage] action=refresh errorType=${error.runtimeType}\n$stack');
      if (mounted && _active && epoch == _loadEpoch) {
        showCampusToast(context, '刷新失败，请重试');
      }
    } finally {
      if (mounted && epoch == _loadEpoch) setState(() => _refreshing = false);
    }
  }

  Future<void> _selectRound(String roundCode) async {
    final rounds = _rounds;
    if (rounds == null || _runningBatch) return;
    final target = rounds.where((r) => r.roundCode == roundCode).firstOrNull;
    if (target == null || target.roundCode == _selectedRound?.roundCode) return;
    final epoch = ++_loadEpoch;
    _loadCancel?.cancel();
    final cancel = _loadCancel = EduCancelToken();
    setState(() => _selectedRound = target);
    await _loadCourses(target, epoch: epoch, cancel: cancel, keepExisting: false);
  }

  Future<void> _openCourse(EvaluationCourse course) async {
    final round = _selectedRound;
    if (round == null || _runningBatch || _refreshing) return;
    final status = _batchProgress?.items[course.key]?.status;
    if (status == EvaluationBatchItemStatus.uncertain) {
      showCampusToast(context, '该课程结果未确认，请先刷新核对');
      return;
    }
    final result = await Navigator.of(context).push<EvaluationDetailResult>(
      CampusPageRoute<EvaluationDetailResult>(
        name: 'EvaluationDetailPage',
        builder: (_) => EvaluationDetailPage(
          gateway: widget.gateway,
          round: round,
          course: course,
          isAccountCurrent: widget.isAccountCurrent,
          onSessionExpired: widget.onSessionExpired,
        ),
      ),
    );
    if (!mounted || !_active) return;
    if (result == EvaluationDetailResult.submitted) {
      showCampusToast(context, '已提交');
      await _refresh();
    } else if (result == EvaluationDetailResult.tempSaved || result == EvaluationDetailResult.needsRefresh) {
      await _refresh();
    }
  }

  Future<void> _openBatchSheet() async {
    final round = _selectedRound;
    final pending = _pendingCourses;
    if (round == null || !round.open || pending.isEmpty || _runningBatch) return;
    final config = await showCampusSheet<_BatchConfig>(
      context: context,
      builder: (context) => _BatchConfigSheet(courses: pending),
    );
    if (!_active || config == null) return;
    await _runBatch(round, config);
  }

  Future<void> _retryFailed() async {
    final round = _selectedRound;
    final outcome = _batchOutcome;
    final last = _lastBatchConfig;
    if (round == null || outcome == null || last == null || _runningBatch) return;
    final retryable = outcome.retryableCourses;
    if (retryable.isEmpty) return;
    final confirmed = await showCampusConfirm(
      context,
      title: '重试 ${retryable.length} 门评价？',
      message: '按「${_presetSummaryLabel(last.preset, last.customRatio)}」评分，提交后不能修改。',
      action: '确认提交',
      cancel: '取消',
      destructive: true,
    );
    if (!_active || !confirmed) return;
    await _runBatch(
      round,
      _BatchConfig(
        preset: last.preset,
        customRatio: last.customRatio,
        commentText: last.commentText,
        courses: retryable,
      ),
    );
  }

  Future<void> _runBatch(EvaluationRound round, _BatchConfig config) async {
    setState(() {
      _runningBatch = true;
      _batchOutcome = null;
      _lastBatchConfig = config;
    });
    try {
      final outcome = await _runner.run(
        round: round,
        courses: config.courses,
        preset: config.preset,
        customRatio: config.customRatio,
        commentText: config.commentText,
        isActive: () => _active,
        onProgress: (progress) {
          if (mounted) setState(() => _batchProgress = progress);
        },
      );
      if (!mounted || !_active) return;
      if (outcome.confirmedCount > 0) {
        unawaited(HapticFeedback.mediumImpact());
      }
      setState(() {
        _runningBatch = false;
        _batchOutcome = outcome;
      });
      if (outcome.needsLogin) {
        await widget.onSessionExpired?.call();
      } else if (outcome.accountChanged) {
        showCampusToast(context, '账号已变化，已停止评教');
      } else if (outcome.busy) {
        showCampusToast(context, outcome.haltMessage);
      }
    } catch (error, stack) {
      campusLog('[EvaluationPage] action=batch errorType=${error.runtimeType}\n$stack');
      if (mounted) {
        setState(() => _runningBatch = false);
        showCampusToast(context, '批量评教中断，请刷新核对结果');
      }
    }
  }

  void _requestStop() {
    if (!_runningBatch || _runner.stopping) return;
    _runner.requestGracefulStop();
    setState(() {});
  }

  Future<void> _handleBack() async {
    if (!_runningBatch) {
      Navigator.pop(context);
      return;
    }
    final leave = await _confirmLeaveRunning();
    if (leave && mounted) Navigator.pop(context);
  }

  Future<bool> _confirmLeaveRunning() async {
    final leave = await showCampusConfirm(
      context,
      title: '停止评教？',
      message: '已提交的不能撤回，正在提交的需回来核对。',
      action: '停止并离开',
      cancel: '继续评教',
      destructive: true,
    );
    if (leave) _runner.abortImmediately();
    return leave;
  }

  String _formatDateRange(EvaluationRound round) {
    final start = round.startAt;
    final end = round.endAt;
    final parts = <String>[];
    if (start != null && end != null) {
      parts.add('${start.month}月${start.day}日至${end.month}月${end.day}日');
    } else if (round.startTime.isNotEmpty || round.endTime.isNotEmpty) {
      parts.add('${round.startTime} 至 ${round.endTime}');
    }
    if (round.isEnded(_now)) {
      parts.add('已截止');
    } else if (round.isUpcoming(_now)) {
      parts.add('未开始');
    } else if (round.remainingDays(_now) case final days?) {
      parts.add('剩 $days 天');
    }
    return parts.join(' · ');
  }

  String _batchOutcomeSummary(EvaluationBatchOutcome outcome) {
    final parts = <String>[
      if (outcome.confirmedCount > 0) '成功 ${outcome.confirmedCount}',
      if (outcome.rejectedCount > 0) '失败 ${outcome.rejectedCount}',
      if (outcome.uncertainCount > 0) '未确认 ${outcome.uncertainCount}',
      if (outcome.skippedCount > 0) '需单独评价 ${outcome.skippedCount}',
      if (outcome.notRunCount > 0) '未处理 ${outcome.notRunCount}',
    ];
    return parts.isEmpty ? '本次未提交任何课程' : parts.join(' · ');
  }

  Widget? _buildBottomBar() {
    final round = _selectedRound;
    if (round == null || _courses == null || _courses!.isEmpty) return null;

    Widget? button;
    if (_runningBatch) {
      button = SizedBox(
        width: double.infinity,
        child: OutlinedButton.icon(
          onPressed: _runner.stopping ? null : _requestStop,
          icon: const CampusIcon(CampusIcons.stop, size: 20),
          label: Text(_runner.stopping ? '正在停止' : '停止'),
        ),
      );
    } else if (_batchOutcome case final outcome?) {
      if (outcome.uncertainCount > 0) {
        button = SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            style: campusProminent,
            onPressed: _refreshing ? null : _refresh,
            icon: const CampusIcon(CampusIcons.sync, size: 20),
            label: const Text('刷新核对'),
          ),
        );
      } else if (outcome.rateLimited) {
        button = null;
      } else if (outcome.retryableCourses.isNotEmpty) {
        button = SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            style: campusProminent,
            onPressed: _retryFailed,
            icon: const CampusIcon(CampusIcons.sync, size: 20),
            label: Text('重试 ${outcome.retryableCourses.length} 门'),
          ),
        );
      } else if (round.open && _remainingActionablePendingCount() > 0) {
        button = SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            style: campusProminent,
            onPressed: _openBatchSheet,
            icon: const CampusIcon(CampusIcons.selectMultiple, size: 20),
            label: const Text('一键评教'),
          ),
        );
      }
    } else if (round.open && _pendingCourses.isNotEmpty) {
      button = SizedBox(
        width: double.infinity,
        child: FilledButton.icon(
          style: campusProminent,
          onPressed: _openBatchSheet,
          icon: const CampusIcon(CampusIcons.selectMultiple, size: 20),
          label: const Text('一键评教'),
        ),
      );
    }

    if (button == null) return null;
    return CampusToastAnchor(
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.small, CampusGap.large, CampusGap.large),
          child: button,
        ),
      ),
    );
  }

  int _remainingActionablePendingCount() {
    final items = _batchProgress?.items;
    if (items == null) return _pendingCourses.length;
    return _pendingCourses.where((c) => items[c.key]?.status != EvaluationBatchItemStatus.confirmed).length;
  }

  Widget _roundHeading(String title, TextStyle style) {
    final match = RegExp(r'^(.+学年)(第.+学期.*)$').firstMatch(title);
    if (match == null) return DotSeparatedText(title, style: style);
    return Semantics(
      label: title,
      excludeSemantics: true,
      child: Wrap(
        children: [
          Text(match.group(1)!, style: style),
          BalancedText(match.group(2)!, style: style),
        ],
      ),
    );
  }

  Widget _buildSummaryCard(EvaluationRound round, List<EvaluationCourse> courses) {
    final palette = CampusPalette.of(context);
    final secondary = TextStyle(fontSize: CampusFontSize.secondary, color: palette.onSurfaceVariant);
    final titleStyle = TextStyle(fontSize: CampusFontSize.title, fontWeight: FontWeight.w600, color: palette.onSurface);
    final heroStyle = TextStyle(
      fontSize: CampusFontSize.headline,
      fontWeight: FontWeight.w600,
      height: 1.15,
      color: palette.onSurface,
      fontFeatures: const [FontFeature.tabularFigures()],
    );

    if (_runningBatch) {
      final progress = _batchProgress;
      final processed = progress?.processed ?? 0;
      final total = progress?.total ?? _lastBatchConfig?.courses.length ?? 0;
      final heading = progress?.currentCourse != null
          ? '正在提交 · ${progress!.currentCourse!.courseName}'
          : '准备提交评价';
      return CampusSurface(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DotSeparatedText(heading, style: titleStyle),
            const SizedBox(height: CampusGap.large),
            Semantics(
              liveRegion: true,
              label: '已处理 $processed，共 $total 门',
              child: ExcludeSemantics(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    CampusRollingText('$processed', style: heroStyle),
                    Text(' / $total', style: secondary),
                  ],
                ),
              ),
            ),
            const SizedBox(height: CampusGap.small),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: total > 0 ? processed / total : null,
                minHeight: 6,
                backgroundColor: palette.outlineSubtle,
                color: palette.primary,
              ),
            ),
          ],
        ),
      );
    }

    if (_batchOutcome case final outcome?) {
      return CampusSurface(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _roundHeading(round.displayTitle, titleStyle),
            const SizedBox(height: CampusGap.tight),
            DotSeparatedText(_batchOutcomeSummary(outcome), style: secondary),
            if (outcome.rateLimited) ...[
              const SizedBox(height: CampusGap.small),
              Text('教务限流，已停止', style: TextStyle(fontSize: CampusFontSize.secondary, color: palette.danger)),
            ],
          ],
        ),
      );
    }

    final pendingCount = _pendingCourses.length;
    final evaluatedCount = _evaluatedCourses.length;
    final dateText = _formatDateRange(round);
    return CampusSurface(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _roundHeading(round.displayTitle, titleStyle),
          if (dateText.isNotEmpty) ...[
            const SizedBox(height: CampusGap.tight),
            DotSeparatedText(dateText, style: secondary),
          ],
          const SizedBox(height: CampusGap.large),
          if (pendingCount == 0 && courses.isNotEmpty)
            Text('已全部评完', style: TextStyle(fontSize: CampusFontSize.body, fontWeight: FontWeight.w600, color: palette.primary))
          else ...[
            LayoutBuilder(builder: (context, constraints) {
              final rightLabel = '已评 $evaluatedCount / ${courses.length}';
              final left = Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Text('$pendingCount', style: heroStyle),
                  const SizedBox(width: CampusGap.tight),
                  Text('门待评', style: secondary),
                ],
              );
              final leftWidth = campusTextWidth(context, '$pendingCount', style: heroStyle) +
                  CampusGap.tight +
                  campusTextWidth(context, '门待评', style: secondary);
              final rightWidth = campusTextWidth(context, rightLabel, style: secondary);
              if (leftWidth + CampusGap.medium + rightWidth <= constraints.maxWidth) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    left,
                    const Spacer(),
                    Text(rightLabel, style: secondary),
                  ],
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  left,
                  const SizedBox(height: CampusGap.tight),
                  Text(rightLabel, style: secondary),
                ],
              );
            }),
            const SizedBox(height: CampusGap.small),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: courses.isEmpty ? 0 : evaluatedCount / courses.length,
                minHeight: 6,
                backgroundColor: palette.outlineSubtle,
                color: palette.primary,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildCourseGroup(String title, List<EvaluationCourse> courses) => SliverMainAxisGroup(
    slivers: [
      SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
        sliver: SliverToBoxAdapter(child: CampusSectionHeader(title: title, count: courses.length)),
      ),
      SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
        sliver: CampusSliverCard(
          sliver: SliverList.builder(
            itemCount: courses.length,
            itemBuilder: (context, index) => CampusCardRow(
              first: index == 0,
              last: index == courses.length - 1,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (index > 0)
                    Divider(height: 1, indent: CampusGap.large, color: CampusPalette.of(context).outlineSubtle),
                  _buildCourseRow(courses[index]),
                ],
              ),
            ),
          ),
        ),
      ),
    ],
  );

  Widget _buildCourseRow(EvaluationCourse course) {
    final palette = CampusPalette.of(context);
    final batchItem = _batchProgress?.items[course.key];
    final bodyStyle = TextStyle(fontSize: CampusFontSize.body, fontWeight: FontWeight.w600, height: 1.3, color: palette.onSurface);
    final secondary = TextStyle(fontSize: CampusFontSize.secondary, height: 1.3, color: palette.onSurfaceVariant);

    String subtitle = [
      if (course.teacherName.isNotEmpty) course.teacherName,
      if (course.categoryName.isNotEmpty && course.categoryName != '讲解') course.categoryName,
    ].join(' · ');

    String? statusText;
    Color statusColor = palette.onSurfaceVariant;
    Widget? leadingStatusIcon;
    var showChevron = !_runningBatch;

    if (batchItem != null) {
      showChevron = !_runningBatch && batchItem.status != EvaluationBatchItemStatus.confirmed && batchItem.status != EvaluationBatchItemStatus.uncertain;
      switch (batchItem.status) {
        case EvaluationBatchItemStatus.waiting:
          statusText = '等待';
        case EvaluationBatchItemStatus.running:
          leadingStatusIcon = const CampusProgressRing(size: 20, child: SizedBox.shrink());
        case EvaluationBatchItemStatus.confirmed:
          leadingStatusIcon = CampusIcon(CampusIcons.success, size: 20, color: palette.primary);
          statusText = '已提交';
          statusColor = palette.primary;
        case EvaluationBatchItemStatus.rejected:
          statusText = '失败';
          statusColor = palette.danger;
          if (batchItem.message.isNotEmpty) subtitle = batchItem.message;
        case EvaluationBatchItemStatus.uncertain:
          statusText = '未确认';
          statusColor = palette.attentionText;
          subtitle = '请刷新核对';
        case EvaluationBatchItemStatus.skipped:
          statusText = '需单独评价';
          if (batchItem.message.isNotEmpty) subtitle = batchItem.message;
        case EvaluationBatchItemStatus.notRun:
          statusText = '未处理';
      }
    } else if (course.evaluated) {
      if (course.scoreText.isNotEmpty) statusText = course.scoreText;
    } else if (course.tempSaved) {
      statusText = '已暂存';
    }

    final clickable = !_runningBatch && !_refreshing;
    final semanticsParts = [
      course.courseName,
      if (subtitle.isNotEmpty) subtitle.replaceAll(' · ', '，'),
      if (statusText != null && statusText.isNotEmpty) statusText,
    ];

    Widget? trailing;
    if (leadingStatusIcon != null || statusText != null || showChevron) {
      trailing = LayoutBuilder(builder: (context, box) {
        return ConstrainedBox(
          constraints: BoxConstraints(maxWidth: math.max(96, MediaQuery.sizeOf(context).width * .38)),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ?leadingStatusIcon,
              if (leadingStatusIcon != null && statusText != null) const SizedBox(width: CampusGap.tight),
              if (statusText != null)
                Flexible(
                  child: Text(
                    statusText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: CampusFontSize.secondary, color: statusColor),
                  ),
                ),
              if (showChevron) ...[
                const SizedBox(width: CampusGap.tight),
                CampusIcon(CampusIcons.next, size: 20, color: palette.onSurfaceVariant),
              ],
            ],
          ),
        );
      });
    }

    return Semantics(
      button: clickable,
      label: semanticsParts.join('，'),
      onTap: clickable ? () => _openCourse(course) : null,
      excludeSemantics: true,
      child: InkWell(
        onTap: clickable ? () => _openCourse(course) : null,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 64),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.medium, CampusGap.medium, CampusGap.medium),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      BalancedText(course.courseName, style: bodyStyle),
                      if (subtitle.isNotEmpty) ...[
                        const SizedBox(height: CampusGap.hairline),
                        DotSeparatedText(subtitle, style: secondary),
                      ],
                    ],
                  ),
                ),
                if (trailing != null) ...[
                  const SizedBox(width: CampusGap.medium),
                  trailing,
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBody(bool hasBottomBar) {
    if (_loadingRounds && _rounds == null) {
      return const CampusLoading(label: '正在读取评教', network: true);
    }
    if (_roundError != null && _rounds == null) {
      return CampusLoadError(message: _roundError!, onRetry: _loadInitial);
    }
    final rounds = _rounds ?? const <EvaluationRound>[];
    if (rounds.isEmpty || _selectedRound == null) {
      return const CampusActivityEmpty(icon: CampusIcons.evaluation, title: '还没有开放评教');
    }
    final round = _selectedRound!;
    final showRoundPicker = rounds.length > 1;

    Widget content;
    if (_loadingCourses && _courses == null) {
      content = const SliverFillRemaining(
        hasScrollBody: false,
        child: CampusLoading(label: '正在读取课程', network: true),
      );
    } else if (_courseError != null && _courses == null) {
      content = SliverFillRemaining(
        hasScrollBody: false,
        child: CampusLoadError(
          message: _courseError!,
          onRetry: () {
            final epoch = ++_loadEpoch;
            _loadCancel?.cancel();
            final cancel = _loadCancel = EduCancelToken();
            unawaited(_loadCourses(round, epoch: epoch, cancel: cancel, keepExisting: false));
          },
        ),
      );
    } else {
      final courses = _courses ?? const <EvaluationCourse>[];
      if (courses.isEmpty) {
        final start = round.startAt;
        final emptyTitle = round.isUpcoming(_now) && start != null
            ? '${start.month}月${start.day}日开始评教'
            : '这一轮没有要评的课';
        content = SliverFillRemaining(
          hasScrollBody: false,
          child: CampusActivityEmpty(icon: CampusIcons.evaluation, title: emptyTitle),
        );
      } else {
        final pending = _pendingCourses;
        final evaluated = _evaluatedCourses;
        content = SliverMainAxisGroup(
          slivers: [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(CampusGap.large, showRoundPicker ? CampusGap.medium : CampusGap.large, CampusGap.large, 0),
              sliver: SliverToBoxAdapter(child: _buildSummaryCard(round, courses)),
            ),
            if (pending.isNotEmpty) _buildCourseGroup('待评', pending),
            if (evaluated.isNotEmpty) _buildCourseGroup('已评', evaluated),
          ],
        );
      }
    }

    return CampusReloadGuard(
      loading: _refreshing,
      child: CampusScrollFade(
        child: CustomScrollView(
          slivers: [
            if (showRoundPicker)
              SliverPadding(
                padding: EdgeInsets.fromLTRB(CampusGap.large, campusFieldGap(context), CampusGap.large, 0),
                sliver: SliverToBoxAdapter(
                  child: CampusMenuField<String>(
                    label: '评教轮次',
                    value: round.roundCode,
                    items: [
                      for (final r in rounds)
                        CampusMenuItem(value: r.roundCode, label: r.displayTitle),
                    ],
                    onChanged: _runningBatch || _refreshing ? null : _selectRound,
                  ),
                ),
              ),
            content,
            const SliverToBoxAdapter(child: SizedBox(height: CampusGap.section)),
            if (!hasBottomBar) const CampusScrollTail(),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bottomBar = _buildBottomBar();
    return PopScope(
      canPop: !_runningBatch,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop || !_runningBatch) return;
        final leave = await _confirmLeaveRunning();
        if (leave && context.mounted) Navigator.of(context).pop();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(tooltip: '返回', onPressed: _handleBack, icon: const CampusIcon(CampusIcons.back)),
          title: const Text('教学评价'),
          actions: [
            Padding(
              padding: const EdgeInsets.only(right: CampusGap.medium),
              child: CampusRefreshButton(
                label: '刷新',
                busy: _refreshing,
                onPressed: _runningBatch || _loadingRounds ? null : _refresh,
              ),
            ),
          ],
        ),
        body: SafeArea(
          bottom: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: _buildBody(bottomBar != null)),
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

String _presetSummaryLabel(EvaluationPreset preset, double customRatio) => preset == EvaluationPreset.custom
    ? '自定义 ${(customRatio * 100).round()}%'
    : preset.label;

class _BatchConfigSheet extends StatefulWidget {
  const _BatchConfigSheet({required this.courses});

  final List<EvaluationCourse> courses;

  @override
  State<_BatchConfigSheet> createState() => _BatchConfigSheetState();
}

class _BatchConfigSheetState extends State<_BatchConfigSheet> {
  EvaluationPreset? _preset;
  double _customRatio = 0.9;
  final _comment = TextEditingController();
  late final Set<String> _selected = {
    for (final c in widget.courses)
      // 已暂存的课程默认不勾选，避免静默覆盖用户手填草稿。
      if (!c.tempSaved) c.key,
  };

  @override
  void dispose() {
    _comment.dispose();
    super.dispose();
  }

  String _presetHint(EvaluationPreset preset) => switch (preset) {
    EvaluationPreset.full => '全部按最高分填写；学校禁止全满分时自动跳过',
    EvaluationPreset.excellentVaried => '多数满分，末项略低，避开全同限制',
    EvaluationPreset.good => '每项按约 85% 比例填写',
    EvaluationPreset.custom => '按所选比例换算每项分数',
  };

  Future<void> _confirmSubmit() async {
    final preset = _preset;
    final picked = [for (final c in widget.courses) if (_selected.contains(c.key)) c];
    if (preset == null || picked.isEmpty) return;
    final confirmed = await showCampusConfirm(
      context,
      title: '提交 ${picked.length} 门评价？',
      message: '按「${_presetSummaryLabel(preset, _customRatio)}」评分，提交后不能修改。',
      action: '确认提交',
      cancel: '取消',
      destructive: true,
    );
    if (!mounted || !confirmed) return;
    Navigator.pop(
      context,
      _BatchConfig(
        preset: preset,
        customRatio: _customRatio,
        commentText: _comment.text.trim(),
        courses: picked,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final secondary = TextStyle(fontSize: CampusFontSize.secondary, color: palette.onSurfaceVariant);
    final allSelected = _selected.length == widget.courses.length;
    final count = _selected.length;
    final canSubmit = _preset != null && count > 0;
    final submitLabel = _preset == null
        ? '先选评分方式'
        : count == 0
        ? '先选课程'
        : '提交 $count 门评价';

    return CampusSheetPanel(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, CampusGap.hairline, CampusGap.small, CampusGap.hairline),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(top: CampusGap.medium),
                    child: Text('一键评教', style: Theme.of(context).textTheme.titleLarge),
                  ),
                ),
                IconButton(tooltip: '关闭', onPressed: () => Navigator.pop(context), icon: const CampusIcon(CampusIcons.close)),
              ],
            ),
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, CampusGap.small, 20, CampusGap.large),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(child: Text('评分方式', style: Theme.of(context).textTheme.titleMedium)),
                      if (_preset == EvaluationPreset.custom)
                        Text(
                          '${(_customRatio * 100).round()}%',
                          style: TextStyle(
                            fontSize: CampusFontSize.body,
                            fontWeight: FontWeight.w600,
                            color: palette.primary,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: CampusGap.small),
                  Wrap(
                    spacing: CampusGap.small,
                    runSpacing: CampusGap.small,
                    children: [
                      for (final preset in EvaluationPreset.values)
                        CampusGlassChip(
                          label: preset.label,
                          selected: _preset == preset,
                          onSelected: (_) => setState(() => _preset = preset),
                        ),
                    ],
                  ),
                  if (_preset == EvaluationPreset.custom) ...[
                    const SizedBox(height: CampusGap.small),
                    CampusSlider(
                      value: ((_customRatio - 0.6) / 0.4).clamp(0.0, 1.0),
                      label: '自定义比例 ${(_customRatio * 100).round()}%',
                      onChanged: (v) {
                        final snapped = (0.6 + (v * 8).round() * 0.05).clamp(0.6, 1.0);
                        setState(() => _customRatio = snapped);
                      },
                    ),
                  ] else if (_preset case final chosen?) ...[
                    const SizedBox(height: CampusGap.small),
                    Text(_presetHint(chosen), style: secondary),
                  ],
                  const SizedBox(height: CampusGap.large),
                  Text('评语（选填）', style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: CampusGap.small),
                  TextField(
                    controller: _comment,
                    minLines: 1,
                    maxLines: 3,
                    maxLength: 500,
                    decoration: const InputDecoration(
                      hintText: '用于必填的文字题',
                      counterText: '',
                    ),
                  ),
                  const SizedBox(height: CampusGap.large),
                  Row(
                    children: [
                      Expanded(
                        child: Text('已选 $count / ${widget.courses.length}', style: Theme.of(context).textTheme.titleMedium),
                      ),
                      TextButton(
                        onPressed: () => setState(() {
                          if (allSelected) {
                            _selected.clear();
                          } else {
                            _selected.addAll(widget.courses.map((c) => c.key));
                          }
                        }),
                        child: Text(allSelected ? '全不选' : '全选'),
                      ),
                    ],
                  ),
                  const SizedBox(height: CampusGap.small),
                  CampusSurface(
                    padding: EdgeInsets.zero,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final (index, course) in widget.courses.indexed) ...[
                          if (index > 0) Divider(height: 1, indent: CampusGap.large, color: palette.outlineSubtle),
                          MergeCheckRow(
                            value: _selected.contains(course.key),
                            onTap: () => setState(() {
                              if (!_selected.remove(course.key)) _selected.add(course.key);
                            }),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                BalancedText(
                                  course.courseName,
                                  style: TextStyle(fontSize: CampusFontSize.body, fontWeight: FontWeight.w600, color: palette.onSurface),
                                ),
                                if (course.teacherName.isNotEmpty || course.tempSaved) ...[
                                  const SizedBox(height: CampusGap.hairline),
                                  DotSeparatedText(
                                    [
                                      if (course.teacherName.isNotEmpty) course.teacherName,
                                      if (course.tempSaved) '已暂存',
                                    ].join(' · '),
                                    style: secondary,
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          Divider(height: 1, color: palette.outlineSubtle),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, CampusGap.medium, 20, CampusGap.large),
            child: FilledButton(
              style: campusProminent,
              onPressed: canSubmit ? _confirmSubmit : null,
              child: Text(submitLabel),
            ),
          ),
        ],
      ),
    );
  }
}
