part of 'package:superxd/edu/kingo_client.dart';

// 青果 S902 教学评价协议实现（复用 KingoClient 的 CampusHttp、GBK/UTF-8 解码、同源检查与 10 秒 6 次滑动限流窗口）。
extension KingoClientEvaluation on KingoClient {
  static const _entryPath = '/student/wspj_tjzbpj_wjdcb.jsp?pjzt_m=20';

  Future<List<EvaluationRound>> fetchEvaluationRounds({EduCancelToken? cancel}) async {
    final entry = await _get(_entryPath, referer: '/frame/homes.html', accept: 'text/html,*/*;q=0.8', cancel: cancel);
    _throwIfExpired(entry.body);
    final rootPath = await _get('/custom/js/SetRootPath.jsp', referer: _entryPath, accept: '*/*', cancel: cancel);
    _throwIfExpired(rootPath.body);
    final tableId = resolveEvaluationTableId(entry.body, rootPath.body);
    final roundsResp = await _post(
      '/jw/wspjZbpjWjdc/getPjlcInfo.action',
      'pjzt_m=20',
      referer: _entryPath,
      accept: 'text/plain, */*; q=0.01',
      cancel: cancel,
    );
    _throwIfExpired(roundsResp.body);
    final body = roundsResp.body;
    return KingoClient._offMain(body, (html) => parseEvaluationRounds(html, tableId: tableId));
  }

  Future<List<EvaluationCourse>> fetchEvaluationCourses(EvaluationRound round, {EduCancelToken? cancel}) async {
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
      cancel: cancel,
    );
    _throwIfExpired(resp.body);
    final body = resp.body;
    return KingoClient._offMain(body, (html) => parseEvaluationCourses(html, round));
  }

  Future<EvaluationForm> fetchEvaluationForm(EvaluationRound round, EvaluationCourse course, {EduCancelToken? cancel}) async {
    final query = buildEvaluationFormQuery(round, course);
    final path = '/student/wspj_tjzbpj_wjdcb_pj.jsp?$query';
    final resp = await _get(
      path,
      referer: _entryPath,
      accept: 'text/html,*/*;q=0.8',
      data: true,
      cancel: cancel,
    );
    _throwIfExpired(resp.body);
    final body = resp.body;
    return KingoClient._offMain(body, (html) => parseEvaluationForm(html, round, course, formReferer: path));
  }

  // 非幂等写入操作：通过 dispatched 精确区分「发送前取消/拒收（确认未生效）」与「发送后超时/断连/取消/畸形回执（结果未确认）」。
  Future<EvaluationWriteOutcome> submitEvaluation(
    EvaluationForm form,
    EvaluationDraft draft, {
    bool tempSave = false,
    EduCancelToken? cancel,
  }) async {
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
        cancel: cancel,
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
      // 4xx 客户端拒收且未达业务成功视为 rejected；5xx 服务端异常在已发出后视为结果未知。
      final status = error.status;
      if (!dispatched || (status != null && status >= 400 && status < 500)) {
        return EvaluationWriteOutcome(
          status: EvaluationWriteStatus.rejected,
          message: error.failure.message,
          gatewayCode: error.failure.code,
          tempSave: tempSave,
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
      );
    } on IOException {
      return EvaluationWriteOutcome(
        status: dispatched ? EvaluationWriteStatus.uncertain : EvaluationWriteStatus.rejected,
        message: dispatched
            ? (tempSave ? '网络中断，暂存结果未确认，请刷新核对' : '网络中断，提交结果未确认，请刷新核对')
            : '无法连接教务系统',
        gatewayCode: GatewayCode.networkFailed,
        tempSave: tempSave,
      );
    } on http.ClientException {
      return EvaluationWriteOutcome(
        status: dispatched ? EvaluationWriteStatus.uncertain : EvaluationWriteStatus.rejected,
        message: dispatched
            ? (tempSave ? '网络中断，暂存结果未确认，请刷新核对' : '网络中断，提交结果未确认，请刷新核对')
            : '无法连接教务系统',
        gatewayCode: GatewayCode.networkFailed,
        tempSave: tempSave,
      );
    }
  }

  // 仅当响应是 HTML 登录页/脚本提示而非 JSON 时判定会话失效，避免评语文本中的词句误触发。
  static bool _looksLikeSessionExpiredHtml(String body) {
    final trimmed = body.trimLeft();
    if (trimmed.startsWith('{')) return false;
    final failure = explainPage(trimmed);
    if (failure?.code == GatewayCode.sessionExpired) return true;
    return trimmed.contains('/cas/logon.action') ||
        RegExp(r'''location(?:\.href)?\s*=\s*['"][^'"]*cas/login''').hasMatch(trimmed) ||
        (trimmed.contains('<script') && trimmed.contains('请重新登录'));
  }
}
