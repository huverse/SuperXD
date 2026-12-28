import 'package:superxd/domain/campus_gateway.dart';
import 'package:superxd/domain/evaluation.dart';
import 'package:superxd/domain/gateway_code.dart';

// 批量一键评教编排层（仅依赖 domain 与 gateway）：
// - 复用 EduSyncLease.withSyncAdapter 固定账号上下文，防止批处理间隙切换账号误写入新号；
// - 区分「点停止（等当前门自然返回后停，避免制造结果未确认）」与「立即中断（退页/换号立刻 cancel）」；
// - 严格遵守四态结果契约，绝不把「未确认（uncertain）」塞进可重试失败集合。

enum EvaluationBatchItemStatus {
  waiting,
  running,
  confirmed,
  rejected,
  uncertain,
  skipped,
  notRun,
}

class EvaluationBatchItemResult {
  const EvaluationBatchItemResult({
    required this.course,
    required this.status,
    this.message = '',
    this.retryable = false,
    this.terminalReason,
  });

  final EvaluationCourse course;
  final EvaluationBatchItemStatus status;
  final String message;
  final bool retryable;
  final EvaluationTerminalReason? terminalReason;

  bool get terminal => terminalReason != null;

  EvaluationBatchItemResult copyWith({
    EvaluationBatchItemStatus? status,
    String? message,
    bool? retryable,
    EvaluationTerminalReason? terminalReason,
  }) => EvaluationBatchItemResult(
    course: course,
    status: status ?? this.status,
    message: message ?? this.message,
    retryable: retryable ?? this.retryable,
    terminalReason: terminalReason ?? this.terminalReason,
  );
}

class EvaluationBatchProgress {
  const EvaluationBatchProgress({
    required this.total,
    required this.processed,
    required this.confirmed,
    required this.rejected,
    required this.uncertain,
    required this.skipped,
    required this.currentCourse,
    required this.stopping,
    required this.items,
  });

  final int total;
  final int processed;
  final int confirmed;
  final int rejected;
  final int uncertain;
  final int skipped;
  final EvaluationCourse? currentCourse;
  final bool stopping;
  final Map<String, EvaluationBatchItemResult> items;
}

class EvaluationBatchOutcome {
  const EvaluationBatchOutcome({
    required this.items,
    this.stopped = false,
    this.rateLimited = false,
    this.needsLogin = false,
    this.accountChanged = false,
    this.busy = false,
    this.haltMessage = '',
  });

  final List<EvaluationBatchItemResult> items;
  final bool stopped;
  final bool rateLimited;
  final bool needsLogin;
  final bool accountChanged;
  final bool busy;
  final String haltMessage;

  int get confirmedCount => items.where((e) => e.status == EvaluationBatchItemStatus.confirmed).length;
  int get rejectedCount => items.where((e) => e.status == EvaluationBatchItemStatus.rejected).length;
  int get uncertainCount => items.where((e) => e.status == EvaluationBatchItemStatus.uncertain).length;
  int get skippedCount => items.where((e) => e.status == EvaluationBatchItemStatus.skipped).length;
  int get notRunCount => items.where((e) => e.status == EvaluationBatchItemStatus.notRun).length;

  // 仅包含已确认未生效且明确可重试的失败课程；绝不包含结果未确认（uncertain）或终态（如已评/截止）课程（R1-01）。
  List<EvaluationCourse> get retryableCourses => [
    for (final item in items)
      if (item.status == EvaluationBatchItemStatus.rejected && item.retryable) item.course,
  ];
}

class CampusEvaluationRunner {
  CampusEvaluationRunner(this.gateway);

  static int activeRuns = 0;

  final CampusGateway gateway;
  bool _running = false;
  bool _gracefulStop = false;
  bool _aborted = false;
  EduCancelToken? _activeCancel;

  bool get running => _running;
  bool get stopping => _gracefulStop || _aborted;

  // 点「停止」：等当前正在提交的那一门自然返回再停，不主动制造「结果未确认」。
  void requestGracefulStop() {
    if (!_running) return;
    _gracefulStop = true;
  }

  // 退页确认离开 / 账号切换 / 页面销毁：立即取消在途请求并中止队列。
  void abortImmediately() {
    if (!_running) return;
    _aborted = true;
    _gracefulStop = true;
    _activeCancel?.cancel();
  }

  Future<EvaluationBatchOutcome> run({
    required EvaluationRound round,
    required List<EvaluationCourse> courses,
    required EvaluationPreset preset,
    double customRatio = 0.9,
    String commentText = '',
    Set<String> overwriteDraftKeys = const {},
    bool Function()? isActive,
    void Function(EvaluationBatchProgress progress)? onProgress,
  }) async {
    if (_running) return const EvaluationBatchOutcome(items: [], busy: true, haltMessage: '评教进行中，请稍候');
    if (courses.isEmpty) return const EvaluationBatchOutcome(items: []);
    _running = true;
    activeRuns++;
    _gracefulStop = false;
    _aborted = false;

    Future<EvaluationBatchOutcome> execute() async {
      final results = <String, EvaluationBatchItemResult>{
        for (final course in courses)
          course.key: EvaluationBatchItemResult(course: course, status: EvaluationBatchItemStatus.waiting),
      };
      var confirmed = 0;
      var rejected = 0;
      var uncertain = 0;
      var skipped = 0;
      var processed = 0;
      var rateLimited = false;
      var needsLogin = false;
      var accountChanged = false;
      var haltMessage = '';

      void emit(EvaluationCourse? current) {
        onProgress?.call(EvaluationBatchProgress(
          total: courses.length,
          processed: processed,
          confirmed: confirmed,
          rejected: rejected,
          uncertain: uncertain,
          skipped: skipped,
          currentCourse: current,
          stopping: _gracefulStop || _aborted,
          items: Map<String, EvaluationBatchItemResult>.unmodifiable(results),
        ));
      }

      bool active() => !_aborted && (isActive?.call() ?? true);

      void markRemainingNotRun(int startIndex, {String reason = ''}) {
        for (var j = startIndex; j < courses.length; j++) {
          final key = courses[j].key;
          if (results[key]?.status == EvaluationBatchItemStatus.waiting) {
            results[key] = EvaluationBatchItemResult(course: courses[j], status: EvaluationBatchItemStatus.notRun, message: reason);
          }
        }
      }

      emit(null);
      for (var i = 0; i < courses.length; i++) {
        final course = courses[i];
        if (!active() || _gracefulStop) {
          markRemainingNotRun(i);
          break;
        }
        if (course.evaluated) {
          results[course.key] = EvaluationBatchItemResult(course: course, status: EvaluationBatchItemStatus.skipped, message: '已评过');
          skipped++;
          processed++;
          emit(null);
          continue;
        }

        final token = EduCancelToken();
        _activeCancel = token;
        if (_aborted) token.cancel();
        results[course.key] = EvaluationBatchItemResult(course: course, status: EvaluationBatchItemStatus.running);
        emit(course);

        // 1) 拉取最新单门表单（读操作允许网关自动恢复一次会话）。
        final formResult = await gateway.fetchEvaluationForm(round, course, cancel: token);
        if (_aborted || token.isCancelled || !active()) {
          results[course.key] = EvaluationBatchItemResult(course: course, status: EvaluationBatchItemStatus.notRun);
          markRemainingNotRun(i + 1);
          break;
        }
        if (!formResult.ok || formResult.data == null) {
          final code = formResult.error?.code;
          final msg = formResult.error?.message ?? '读取评价表失败';
          if (code == GatewayCode.accountChanged) {
            accountChanged = true;
            haltMessage = msg;
            results[course.key] = EvaluationBatchItemResult(course: course, status: EvaluationBatchItemStatus.notRun, message: msg);
            markRemainingNotRun(i + 1);
            break;
          }
          if (code == GatewayCode.sessionExpired || code == GatewayCode.passwordChangeRequired) {
            needsLogin = true;
            haltMessage = msg;
            results[course.key] = EvaluationBatchItemResult(course: course, status: EvaluationBatchItemStatus.notRun, message: msg);
            markRemainingNotRun(i + 1);
            break;
          }
          if (code == GatewayCode.rateLimited) {
            rateLimited = true;
            haltMessage = msg;
            results[course.key] = EvaluationBatchItemResult(course: course, status: EvaluationBatchItemStatus.notRun, message: msg);
            markRemainingNotRun(i + 1);
            break;
          }
          if (code == GatewayCode.syncBusy) {
            results[course.key] = EvaluationBatchItemResult(course: course, status: EvaluationBatchItemStatus.rejected, message: msg, retryable: true);
            rejected++;
            processed++;
            markRemainingNotRun(i + 1);
            haltMessage = msg;
            break;
          }
          results[course.key] = EvaluationBatchItemResult(course: course, status: EvaluationBatchItemStatus.rejected, message: msg, retryable: true);
          rejected++;
          processed++;
          emit(null);
          continue;
        }

        final form = formResult.data!;
        if (_gracefulStop || !active()) {
          // 拉表后尚未发出写请求，可直接安全停下且不会留下未确认态。
          results[course.key] = EvaluationBatchItemResult(course: course, status: EvaluationBatchItemStatus.notRun);
          markRemainingNotRun(i + 1);
          break;
        }

        // 2) 生成并校验草稿（校端已有暂存内容未经授权不覆盖；无法自动处理的必填项标 skipped 跳过）。
        final built = buildEvaluationDraft(
          form,
          preset,
          customRatio: customRatio,
          commentText: commentText,
          fillScoredQuestions: true,
          allowOverwriteDraft: overwriteDraftKeys.contains(course.key),
        );
        if (!built.ok) {
          results[course.key] = EvaluationBatchItemResult(
            course: course,
            status: EvaluationBatchItemStatus.skipped,
            message: built.skipReason ?? '需单独评价',
          );
          skipped++;
          processed++;
          emit(null);
          continue;
        }

        // 3) 非幂等正式提交（recover: false，由网关与 KingoClient 精确区分 confirmed/rejected/uncertain/notRun）。
        final writeResult = await gateway.submitEvaluation(form, built.draft!, tempSave: false, cancel: token);
        _activeCancel = null;

        if (!writeResult.ok || writeResult.data == null) {
          final code = writeResult.error?.code;
          final msg = writeResult.error?.message ?? '提交结果未确认，请刷新核对';
          if (code == GatewayCode.accountChanged) {
            accountChanged = true;
            haltMessage = msg;
            results[course.key] = EvaluationBatchItemResult(course: course, status: EvaluationBatchItemStatus.uncertain, message: '账号已变化，请核对');
            uncertain++;
            processed++;
            markRemainingNotRun(i + 1);
            break;
          }
          if (code == GatewayCode.sessionExpired || code == GatewayCode.passwordChangeRequired) {
            needsLogin = true;
            haltMessage = msg;
            results[course.key] = EvaluationBatchItemResult(course: course, status: EvaluationBatchItemStatus.notRun, message: msg);
            markRemainingNotRun(i + 1);
            break;
          }
          if (code == GatewayCode.rateLimited) {
            rateLimited = true;
            haltMessage = msg;
            results[course.key] = EvaluationBatchItemResult(course: course, status: EvaluationBatchItemStatus.notRun, message: msg);
            markRemainingNotRun(i + 1);
            break;
          }
          if (code == GatewayCode.syncBusy) {
            results[course.key] = EvaluationBatchItemResult(course: course, status: EvaluationBatchItemStatus.rejected, message: msg, retryable: true);
            rejected++;
            processed++;
            haltMessage = msg;
            markRemainingNotRun(i + 1);
            break;
          }
          // 非幂等写入返回未经分类的网关错误（如 UPSTREAM_FORMAT/超时/断连/操作异常）一律归类 uncertain，禁止重试（R1-01）。
          results[course.key] = EvaluationBatchItemResult(
            course: course,
            status: EvaluationBatchItemStatus.uncertain,
            message: '提交结果未确认，请刷新核对',
          );
          uncertain++;
          processed++;
          emit(null);
          continue;
        }

        final outcome = writeResult.data!;
        switch (outcome.status) {
          case EvaluationWriteStatus.confirmed:
            results[course.key] = EvaluationBatchItemResult(course: course, status: EvaluationBatchItemStatus.confirmed, message: outcome.message);
            confirmed++;
            processed++;
            if (outcome.gatewayCode == GatewayCode.accountChanged) {
              accountChanged = true;
              haltMessage = '账号已变化，请核对当前账号';
              markRemainingNotRun(i + 1);
              emit(null);
              return EvaluationBatchOutcome(
                items: [for (final c in courses) results[c.key]!],
                stopped: true,
                rateLimited: rateLimited,
                needsLogin: needsLogin,
                accountChanged: accountChanged,
                haltMessage: haltMessage,
              );
            }
          case EvaluationWriteStatus.rejected:
            results[course.key] = EvaluationBatchItemResult(
              course: course,
              status: EvaluationBatchItemStatus.rejected,
              message: outcome.message,
              retryable: outcome.canRetry,
              terminalReason: outcome.terminalReason,
            );
            rejected++;
            processed++;
          case EvaluationWriteStatus.uncertain:
            results[course.key] = EvaluationBatchItemResult(course: course, status: EvaluationBatchItemStatus.uncertain, message: outcome.message);
            uncertain++;
            processed++;
            if (outcome.gatewayCode == GatewayCode.accountChanged) {
              accountChanged = true;
              haltMessage = outcome.message;
              markRemainingNotRun(i + 1);
              emit(null);
              return EvaluationBatchOutcome(
                items: [for (final c in courses) results[c.key]!],
                stopped: true,
                rateLimited: rateLimited,
                needsLogin: needsLogin,
                accountChanged: accountChanged,
                haltMessage: haltMessage,
              );
            }
          case EvaluationWriteStatus.notRun:
            results[course.key] = EvaluationBatchItemResult(course: course, status: EvaluationBatchItemStatus.notRun, message: outcome.message);
            markRemainingNotRun(i + 1);
            emit(null);
            return EvaluationBatchOutcome(
              items: [for (final c in courses) results[c.key]!],
              stopped: true,
              rateLimited: rateLimited,
              needsLogin: needsLogin,
              accountChanged: accountChanged,
              haltMessage: haltMessage,
            );
        }
        emit(null);

        if (_aborted || _gracefulStop || !active()) {
          markRemainingNotRun(i + 1);
          break;
        }
      }

      emit(null);
      return EvaluationBatchOutcome(
        items: [for (final c in courses) results[c.key]!],
        stopped: _gracefulStop || _aborted,
        rateLimited: rateLimited,
        needsLogin: needsLogin,
        accountChanged: accountChanged,
        haltMessage: haltMessage,
      );
    }

    try {
      return gateway is EduSyncLease
          ? await (gateway as EduSyncLease).withSyncAdapter(execute)
          : await execute();
    } finally {
      _activeCancel = null;
      _running = false;
      activeRuns--;
      _gracefulStop = false;
      _aborted = false;
    }
  }
}
