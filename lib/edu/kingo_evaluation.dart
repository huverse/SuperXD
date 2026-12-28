part of 'package:superxd/edu/kingo_client.dart';

// 青果 S902 教学评价协议实现（复用 KingoClient 的 CampusHttp、GBK/UTF-8 解码、同源检查与 10 秒 6 次滑动限流窗口）。
extension KingoClientEvaluation on KingoClient {
  static const _entryPath = '/student/wspj_tjzbpj_wjdcb.jsp?pjzt_m=20';

  Future<List<EvaluationRound>> fetchEvaluationRounds({EduCancelToken? cancel}) async {
    final token = cancel ?? EduCancelToken();
    final entry = await _get(_entryPath, referer: '/frame/homes.html', accept: 'text/html,*/*;q=0.8', cancel: token);
    _throwIfEvaluationExpired(entry.body);
    final rootPath = await _get('/custom/js/SetRootPath.jsp', referer: _entryPath, accept: '*/*', cancel: token);
    _throwIfEvaluationExpired(rootPath.body);
    final tableId = resolveEvaluationTableId(entry.body, rootPath.body);
    final roundsResp = await _post(
      '/jw/wspjZbpjWjdc/getPjlcInfo.action',
      'pjzt_m=20',
      referer: _entryPath,
      accept: 'text/plain, */*; q=0.01',
      cancel: token,
    );
    _throwIfEvaluationExpired(roundsResp.body);
    final body = roundsResp.body;
    return KingoClient._offMain(body, (html) => parseEvaluationRounds(html, tableId: tableId));
  }

  Future<List<EvaluationCourse>> fetchEvaluationCourses(EvaluationRound round, {EduCancelToken? cancel}) async {
    final token = cancel ?? EduCancelToken();
    // 复用既有数据查询滑动限流窗口（data: true），避免批量/刷新触发青果 406。
    final formBody = encodeOrderedForm([
      MapEntry('xn', round.xn),
      MapEntry('xq', round.xq),
      MapEntry('pjlc', round.roundCode),
      const MapEntry('selJS', ''),
      MapEntry('sfzbpj', round.hasIndicator ? '1' : '0'),
      MapEntry('sfwjpj', round.hasQuestionnaire ? '1' : '0'),
      MapEntry('pjzt_m', round.subjectCode),
      MapEntry('pjfsbz', round.scoreMode),
      const MapEntry('qyxjkc', ''),
      const MapEntry('zysx', ''),
      const MapEntry('djs', ''),
      MapEntry('sfbd', round.noticeRequired ? '1' : '0'),
      const MapEntry('kgz', '0'),
      const MapEntry('records', ''),
      const MapEntry('menucode', 'S902'),
      const MapEntry('hidKey', ''),
      const MapEntry('zbmbdm', ''),
      const MapEntry('wjmbdm', ''),
    ]);
    final resp = await _post(
      '/taglib/DataTable.jsp?tableId=${Uri.encodeQueryComponent(round.tableId)}&fre=1',
      formBody,
      referer: _entryPath,
      accept: 'text/html,*/*;q=0.8',
      data: true,
      cancel: token,
    );
    _throwIfEvaluationExpired(resp.body);
    final body = resp.body;
    return KingoClient._offMain(body, (html) => parseEvaluationCourses(html, round));
  }

  Future<EvaluationForm> fetchEvaluationForm(EvaluationRound round, EvaluationCourse course, {EduCancelToken? cancel}) async {
    final token = cancel ?? EduCancelToken();
    final query = buildEvaluationFormQuery(round, course);
    final path = '/student/wspj_tjzbpj_wjdcb_pj.jsp?$query';
    final resp = await _get(
      path,
      referer: _entryPath,
      accept: 'text/html,*/*;q=0.8',
      data: true,
      cancel: token,
    );
    _throwIfEvaluationExpired(resp.body);
    final body = resp.body;
    return KingoClient._offMain(body, (html) => parseEvaluationForm(html, round, course, formReferer: path));
  }

  // 非幂等写入操作：通过 dispatched 精确区分「发送前取消/拒收（确认未生效）」与「发送后超时/断连/超限/取消/畸形回执（结果未确认）」。
  Future<EvaluationWriteOutcome> submitEvaluation(
    EvaluationForm form,
    EvaluationDraft draft, {
    bool tempSave = false,
    EduCancelToken? cancel,
  }) async {
    final token = cancel ?? EduCancelToken();
    final fields = buildEvaluationSubmitFields(form, draft, tempSave: tempSave);
    final body = encodeOrderedForm(fields);
    var dispatched = false;
    try {
      final resp = await _send(
        'POST',
        '/jw/wspjZbpjWjdc/save.action',
        body,
        referer: form.formReferer.isEmpty ? _entryPath : form.formReferer,
        accept: 'application/json, text/plain, */*; q=0.01',
        data: true,
        cancel: token,
        onDispatch: () => dispatched = true,
      );
      if (_looksLikeSessionExpiredHtml(resp.body)) {
        return EvaluationWriteOutcome(
          status: EvaluationWriteStatus.rejected,
          message: '教务登录已失效，需要重新登录',
          gatewayCode: GatewayCode.sessionExpired,
          tempSave: tempSave,
        );
      }
      return parseEvaluationSaveResponse(resp.body, tempSave: tempSave);
    } on KingoCallException catch (error) {
      if (error.failure.code == GatewayCode.sessionExpired || error.failure.code == GatewayCode.rateLimited) {
        return EvaluationWriteOutcome(
          status: EvaluationWriteStatus.rejected,
          message: error.failure.message,
          gatewayCode: error.failure.code,
          tempSave: tempSave,
        );
      }
      final status = error.status;
      if (!dispatched || (status != null && status >= 400 && status < 500)) {
        return EvaluationWriteOutcome(
          status: EvaluationWriteStatus.rejected,
          message: error.failure.message,
          gatewayCode: error.failure.code,
          tempSave: tempSave,
          retryable: !dispatched,
        );
      }
      return EvaluationWriteOutcome(
        status: EvaluationWriteStatus.uncertain,
        message: tempSave ? '暂存结果未确认，请刷新核对' : '提交结果未确认，请刷新核对',
        gatewayCode: error.failure.code,
        tempSave: tempSave,
      );
    } on http.RequestAbortedException {
      return EvaluationWriteOutcome(
        status: dispatched ? EvaluationWriteStatus.uncertain : EvaluationWriteStatus.notRun,
        message: dispatched
            ? (tempSave ? '暂存已发出但被中断，请刷新核对' : '提交已发出但被中断，请刷新核对')
            : '已取消',
        tempSave: tempSave,
      );
    } on TimeoutException {
      return EvaluationWriteOutcome(
        status: dispatched ? EvaluationWriteStatus.uncertain : EvaluationWriteStatus.rejected,
        message: dispatched
            ? (tempSave ? '暂存超时，结果未确认，请刷新核对' : '提交超时，结果未确认，请刷新核对')
            : '教务请求超时',
        gatewayCode: GatewayCode.networkTimeout,
        tempSave: tempSave,
        retryable: !dispatched,
      );
    } on FormatException {
      // 响应超限（CampusHttpTooLarge）或非同源/编码错误：若请求已发出，服务端可能已落库，严禁归类可重试（R1-01）。
      return EvaluationWriteOutcome(
        status: dispatched ? EvaluationWriteStatus.uncertain : EvaluationWriteStatus.rejected,
        message: dispatched
            ? (tempSave ? '暂存响应异常，结果未确认，请刷新核对' : '提交响应异常，结果未确认，请刷新核对')
            : '教务响应格式异常',
        gatewayCode: GatewayCode.upstreamFormat,
        tempSave: tempSave,
        retryable: false,
      );
    } on IOException {
      return EvaluationWriteOutcome(
        status: dispatched ? EvaluationWriteStatus.uncertain : EvaluationWriteStatus.rejected,
        message: dispatched
            ? (tempSave ? '网络中断，暂存结果未确认，请刷新核对' : '网络中断，提交结果未确认，请刷新核对')
            : '无法连接教务系统',
        gatewayCode: GatewayCode.networkFailed,
        tempSave: tempSave,
        retryable: !dispatched,
      );
    } on http.ClientException {
      return EvaluationWriteOutcome(
        status: dispatched ? EvaluationWriteStatus.uncertain : EvaluationWriteStatus.rejected,
        message: dispatched
            ? (tempSave ? '网络中断，暂存结果未确认，请刷新核对' : '网络中断，提交结果未确认，请刷新核对')
            : '无法连接教务系统',
        gatewayCode: GatewayCode.networkFailed,
        tempSave: tempSave,
        retryable: !dispatched,
      );
    }
  }

  // 结构化失效判定（R1-10）：先剥离用户回显（textarea / input value），再优先检出明确登录表单 action 与失效跳转脚本
  // （防止含失效脚本拼接在 ActionForm 前或登录表单复用 id="ActionForm" 时漏判），最后才放行合法评教业务表单。
  void _throwIfEvaluationExpired(String html) {
    if (_looksLikeSessionExpiredHtml(html)) {
      throw KingoCallException(const LoginFailure(code: GatewayCode.sessionExpired, message: '教务登录已失效，需要重新登录'));
    }
  }

  static bool _looksLikeSessionExpiredHtml(String body) {
    final trimmed = body.trimLeft();
    if (trimmed.startsWith('{')) return false;
    final stripped = trimmed
        .replaceAll(RegExp(r'<textarea\b[^>]*>[\s\S]*?</textarea>', caseSensitive: false), '')
        .replaceAll(RegExp(r'''\bvalue\s*=\s*(?:"[^"]*"|'[^']*')''', caseSensitive: false), '');
    final hasExplicitLoginAction = RegExp(
      r'''<form\b[^>]*\baction\s*=\s*['"][^'"]*(?:/cas/logon|/cas/login|Logon\.do)''',
      caseSensitive: false,
    ).hasMatch(stripped);
    final hasExplicitRedirect = RegExp(
      r'''location(?:\.href)?\s*=\s*['"][^'"]*(?:cas/login|cas/logon|Logon\.do)''',
      caseSensitive: false,
    ).hasMatch(stripped);
    final hasExpiredScript = RegExp(
      r'<script\b[^>]*>[\s\S]*?(?:请重新登录|登录超时|会话已失效)[\s\S]*?</script>',
      caseSensitive: false,
    ).hasMatch(stripped);
    if (hasExplicitLoginAction || hasExplicitRedirect || hasExpiredScript) return true;

    final hasEvaluationPayload = RegExp(r'''<form\b[^>]*(?:id|name)\s*=\s*['"]ActionForm['"]''', caseSensitive: false).hasMatch(stripped) ||
        RegExp(r'''<option\b[^>]*value\s*=\s*['"]\s*\{''', caseSensitive: false).hasMatch(trimmed) ||
        stripped.contains('parent.jxpj(');
    if (hasEvaluationPayload) return false;
    final failure = explainPage(stripped);
    if (failure?.code == GatewayCode.sessionExpired) return true;
    return stripped.contains('/cas/logon.action');
  }
}
