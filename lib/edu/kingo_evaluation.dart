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

  // 结构化失效判定（R1-10）：按 DOM 逐个检查 <form action> 与独立 <script> 元素文本，
  // 杜绝跨脚本正则误匹配正文提示，并完整覆盖无引号登录 action 与 location.replace/assign 跳转。
  void _throwIfEvaluationExpired(String htmlBody) {
    if (_looksLikeSessionExpiredHtml(htmlBody)) {
      throw KingoCallException(const LoginFailure(code: GatewayCode.sessionExpired, message: '教务登录已失效，需要重新登录'));
    }
  }

  static final _loginActionPattern = RegExp(r'(?:/cas/logon|/cas/login|Logon\.do)', caseSensitive: false);
  static final _scriptRedirectPattern = RegExp(
    r'''location(?:\.href)?\s*=\s*['"][^'"]*(?:cas/login|cas/logon|Logon\.do)|location\.(?:replace|assign)\s*\(\s*['"][^'"]*(?:cas/login|cas/logon|Logon\.do)''',
    caseSensitive: false,
  );
  static final _scriptExpiredPattern = RegExp(r'请重新登录|登录超时|会话已失效');

  static bool _looksLikeSessionExpiredHtml(String body) {
    final trimmed = body.trimLeft();
    if (trimmed.startsWith('{')) return false;
    final doc = html.parse(trimmed);
    var hasEvaluationForm = false;
    for (final form in doc.querySelectorAll('form')) {
      final action = (form.attributes['action'] ?? '').trim();
      if (action.isNotEmpty && _loginActionPattern.hasMatch(action)) {
        return true;
      }
      final id = (form.attributes['id'] ?? '').trim();
      final name = (form.attributes['name'] ?? '').trim();
      if (id.toLowerCase() == 'actionform' || name.toLowerCase() == 'actionform') {
        hasEvaluationForm = true;
      }
    }
    for (final script in doc.querySelectorAll('script')) {
      final text = script.text;
      if (_scriptRedirectPattern.hasMatch(text) || _scriptExpiredPattern.hasMatch(text)) {
        return true;
      }
    }
    // 同样按 DOM 检查自动执行的 onload 登录跳转与 meta refresh（R1-10），避免跨脚本或用户回显误判。
    for (final el in doc.querySelectorAll('[onload]')) {
      final handler = el.attributes['onload'] ?? '';
      if (_scriptRedirectPattern.hasMatch(handler) || _scriptExpiredPattern.hasMatch(handler)) {
        return true;
      }
    }
    for (final meta in doc.querySelectorAll('meta[http-equiv]')) {
      if ((meta.attributes['http-equiv'] ?? '').trim().toLowerCase() == 'refresh') {
        final content = meta.attributes['content'] ?? '';
        if (_loginActionPattern.hasMatch(content)) return true;
      }
    }
    final hasRoundOptions = doc.querySelectorAll('option').any((opt) => (opt.attributes['value'] ?? '').trimLeft().startsWith('{'));
    final stripped = trimmed
        .replaceAll(RegExp(r'<textarea\b[^>]*>[\s\S]*?</textarea>', caseSensitive: false), '')
        .replaceAll(RegExp(r'''\bvalue\s*=\s*(?:"[^"]*"|'[^']*')''', caseSensitive: false), '');
    final hasEvaluationPayload = hasEvaluationForm || hasRoundOptions || stripped.contains('parent.jxpj(');
    if (hasEvaluationPayload) return false;
    final failure = explainPage(stripped);
    if (failure?.code == GatewayCode.sessionExpired) return true;
    return stripped.contains('/cas/logon.action');
  }
}
