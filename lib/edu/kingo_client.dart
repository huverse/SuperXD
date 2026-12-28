import 'dart:async';
import 'dart:convert';
import 'dart:io' show IOException;
import 'dart:isolate';

import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;
import 'package:enough_convert/enough_convert.dart';
import 'package:http/http.dart' as http;

import 'package:superxd/edu/kingo_codec.dart';
import 'package:superxd/edu/builtin_schools.dart';
import 'package:superxd/domain/school_profile.dart';
import 'package:superxd/edu/login_rules.dart';
import 'package:superxd/edu/parse_bells.dart';
import 'package:superxd/edu/parse_grades.dart';
import 'package:superxd/domain/grades.dart';
import 'package:superxd/edu/parse_schedule.dart';
import 'package:superxd/edu/parse_terms.dart';
import 'package:superxd/domain/campus_gateway.dart' show PasswordChangeView, PasswordPolicy, CaptchaView;
import 'package:superxd/domain/campus_http.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/evaluation.dart';
import 'package:superxd/domain/gateway_code.dart';
import 'package:superxd/edu/parse_evaluation.dart';

part 'package:superxd/edu/kingo_password.dart';
part 'package:superxd/edu/kingo_evaluation.dart';

// 保留协议工具的旧入口；配置的唯一权威定义在 builtin_schools.dart。
const kingoBase = builtinKingoOrigin;
const kingoUserAgent = builtinKingoUserAgent;

class KingoClient {
  KingoClient({http.Client? client, SchoolProfile school = builtinKingoSchool, String? base, String? userAgent, this.requestTimeout = const Duration(seconds: 25), this.idleTimeout = const Duration(seconds: 10), int? dataQuota, Duration? dataWindow, this.elapsed, this.waitForPacing})
      : base = base ?? school.origin,
        casLoginUrl = school.options['casLoginUrl'] as String?,
        casSafeBase = school.options['casSafeBase'] as String?,
        userAgent = userAgent ?? school.options['userAgent'] as String? ?? kingoUserAgent,
        bellsSchoolName = school.options['bellsSchoolName'] as String? ?? school.name,
        dataQuota = dataQuota ?? school.options['dataQuota'] as int? ?? 6,
        dataWindow = dataWindow ?? Duration(milliseconds: school.options['dataWindowMs'] as int? ?? 10000),
        _http = CampusHttp('edu', client: client);
  final String userAgent;
  final String bellsSchoolName;

  final Duration requestTimeout;
  // 多久没有进展就放弃（连不上、发出去没回应、响应体中途停住都算）：学校在部分移动网络下整个不回应，原来每个请求要等满 requestTimeout 才报错。
  final Duration idleTimeout;
  // [人工决策-2026-09-30 15:18:51] 教务在几秒内连续约10次数据查询（课表、成绩数据页）后跳转406“请求太过频繁”，其他页面不受限；数据查询按滑动窗口排队，任意dataWindow内最多dataQuota次（实测10秒内7次、15秒内10次均未被拒）。仍被拒报RATE_LIMITED，同步停止，不自动重试。
  // [人工决策-2026-11-16 17:26:21] 成绩改走导出接口、不再排队（用户确认改上一条）：11-16 实测成绩数据页每 0.5 秒一次第 10 次就跳 406，导出接口每 0.25 秒连发 30 次都不限、
  // 耗时与数据页一样（约 50 毫秒）、给的是同一份成绩 HTML；排队只管课表（与导出回空时退回的那次数据页）。遇 406 照旧停下、不自动重试。
  final int dataQuota;
  final Duration dataWindow;
  final Duration Function()? elapsed;
  final Future<void> Function(Duration)? waitForPacing;
  final Stopwatch _clock = Stopwatch()..start();
  final List<Duration> _dataSlots = [];

  // 成绩之外的页面的响应上限：同成绩数据接口（真实页面远小于它），只防异常响应占满内存。
  static const pageLimit = 4 * 1024 * 1024;

  final CampusHttp _http;
  final String base;
  final String? casLoginUrl, casSafeBase;
  late final String baseOrigin = Uri.parse(base).origin;
  late final String? casOrigin = casLoginUrl == null ? null : Uri.parse(casLoginUrl!).origin;
  final _casCookies = <({String path, String name}), String>{};
  _CasForm? _captchaForm;
  _ForcedChange? _forced;
  _SafeChange? _safe;
  bool get canRefreshCaptcha => pageSession.isNotEmpty || _captchaForm != null;

  void clearSession() {
    cancelPasswordChange();
    _captchaForm = null;
    jar.clear();
    pageSession = '';
  }

  void cancelPasswordChange() {
    _forced = null;
    _safe = null;
    _casCookies.clear();
  }

  Future<KingoLoginResult> completeForcedPasswordChange(String newPassword) => _completeForced(newPassword);
  Future<PasswordChangeView?> changePassword({required String account, required String oldPassword, required String newPassword}) =>
      _changePassword(account, oldPassword, newPassword);
  Future<PasswordChangeView?> submitPasswordChangeCaptcha(String code) => _submitSafe(code);
  Future<CaptchaView> refreshPasswordChangeCaptcha() => _safeImage();

  final Map<String, String> jar = {};
  String pageSession = '';
  final Set<({Completer<void> abort, bool isolated})> _requests = {};
  int _requestEpoch = 0;
  int _syncEpoch = 0;
  bool _disposed = false;
  // 一个会话里只取一次：成绩查询页给的入学年级（账号不变就不变）、作息查询前要先打开的公开课表页。重新登录与 dispose 时清掉。
  ({String rxnj, String nj})? _gradeForm;
  bool _timetableOpened = false;

  // 导出与继承滑动限流窗口内未过期的剩余预约偏移（供自动重登更换客户端时保持同一限流预算，R1-13）。
  List<Duration> exportRemainingDataSlots() {
    final now = elapsed?.call() ?? _clock.elapsed;
    _dataSlots.removeWhere((slot) => slot <= now - dataWindow);
    return [for (final slot in _dataSlots) slot - now];
  }

  void importRemainingDataSlots(List<Duration> offsets) {
    final now = elapsed?.call() ?? _clock.elapsed;
    for (final offset in offsets) {
      final slot = now + offset;
      if (slot > now - dataWindow) _dataSlots.add(slot);
    }
    _dataSlots.sort();
  }

  void cancelRequests() {
    _requestEpoch++;
    _syncEpoch++;
    for (final request in _requests) {
      if (!request.abort.isCompleted) request.abort.complete();
    }
  }

  // 仅中断非隔离的常规教务同步请求（如后台自动同步被系统叫停），不误伤同账号独立运行的前台评教操作（R1-12）。
  void cancelSyncRequests() {
    _syncEpoch++;
    for (final request in _requests) {
      if (!request.isolated && !request.abort.isCompleted) request.abort.complete();
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    cancelRequests();
    _http.close();
    clearSession();
    _gradeForm = null;
    _timetableOpened = false;
  }

  Future<KingoLoginResult> login(String username, String password, {String captcha = ''}) async {
    _gradeForm = null;
    _timetableOpened = false;
    if (captcha.isEmpty) clearSession();
    if (casLoginUrl != null && (captcha.isEmpty || _captchaForm != null)) {
      final result = await _loginCas(username, password, captcha);
      if (result != null) return result;
      clearSession();
    }
    return _loginDirect(username, password, captcha: captcha);
  }

  Future<({String deskey, String timestamp, String salt})> _keys(String referer, {bool login = false}) async {
    final rand = '${DateTime.now().microsecondsSinceEpoch}';
    await _get('/custom/js/GetKingoEncypt.jsp?random=$rand', referer: referer);
    final script = await _get('/custom/js/SetKingoEncypt.jsp?random=$rand', referer: referer);
    final salt = login && script.body.contains('getEncParams_salt')
        ? (await _get('/frame/homepage?method=getTempSalt', referer: referer)).body.trim()
        : '';
    final deskey = (await _get('/frame/homepage?method=getTempDeskey', referer: referer)).body.trim();
    final timestamp = (await _get('/frame/homepage?method=getTempNowtime', referer: referer)).body.trim();
    if (deskey.isEmpty || timestamp.isEmpty) throw StateError('临时密钥或时间戳为空');
    return (deskey: deskey, timestamp: timestamp, salt: salt);
  }

  Future<KingoLoginResult> _loginDirect(String username, String password, {required String captcha}) async {
    if (pageSession.isEmpty) {
      final page = await _get('/cas/login.action');
      pageSession = RegExp(r'_ssessionid\s*=\s*"([^"]+)"').firstMatch(page.body)?.group(1) ?? jar['JSESSIONID'] ?? '';
      if (pageSession.isEmpty) throw StateError('login.action 没有会话');
    }
    final (:deskey, :timestamp, :salt) = await _keys('/cas/login.action', login: true);
    final plain = buildLoginPlain(username, password, pageSession, captcha);
    final token = salt.isEmpty ? loginToken(plain, timestamp) : saltedLoginToken(plain, timestamp, salt);
    final body = 'params=${encryptLoginParams(plain, deskey)}&token=$token&timestamp=$timestamp&deskey=&ssessionid=$pageSession';
    final posted = await _post('/cas/logon.action', body, referer: '/cas/login.action');
    Map<String, Object?>? data;
    try {
      data = (jsonDecode(posted.body) as Map).cast<String, Object?>();
    } catch (error, stack) {
      campusLog('[KingoClient] action=login_decode errorType=${error.runtimeType}\n$stack');
      data = null;
    }
    final status = data?['status'];
    final message = data?['message'];
    final needsCaptcha = captchaRequired(status, message);
    CaptchaViewData? captchaView;
    if (needsCaptcha) {
      final image = await _getBytes('/cas/genValidateCode?v=${DateTime.now().millisecondsSinceEpoch % 100 + 1}', accept: 'image/jpeg,image/*');
      captchaView = CaptchaViewData(
        prompt: '请输入图中的验证码',
        hint: captchaHint(status, message),
        contentType: (image.headers['content-type'] ?? 'image/jpeg').split(';').first,
        imageBase64: base64Encode(image.bodyBytes),
      );
    }
    if (data != null && '$status' == '200' && data['result'] != null) {
      var location = '${data['result']}';
      if (!location.startsWith('http')) {
        location = location.startsWith('/')
            ? '${Uri.parse(base).origin}$location'
            : '$base/$location';
      }
      await _get(location, referer: '/cas/login.action');
      return _finishKingo(location, password);
    }
    return KingoLoginResult(
      ok: false, needsCaptcha: needsCaptcha, captcha: captchaView,
      failure: needsCaptcha ? null : explainLogin(status, message, posted.body),
    );
  }

  Future<KingoLoginResult> _finishKingo(String location, String password, {bool changed = false}) async {
    final info = await _get('/frame/home/js/SetMainInfo.jsp', referer: location);
    _throwIfExpired(info.body);
    final profile = _profileOf(info.body);
    final flag = RegExp(r"_isPasswordPolicy\s*=\s*'([^']*)'").firstMatch(info.body)?.group(1);
    if (!changed && (flag == '0' || flag == '2')) {
      final fields = await _kingoFields(forced: true);
      if (profile.loginId.isNotEmpty && fields['loginId'] != profile.loginId) {
        throw const FormatException('教务改密账号不一致');
      }
      return _challenge(_ForcedChange(password, PasswordPolicy.kingoDefault, kingo: fields));
    }
    final listed = await listTerms();
    return KingoLoginResult(
      ok: true, needsCaptcha: false, loginId: profile.loginId, userCode: profile.userCode,
      currentXn: profile.xn, currentXq: profile.xq,
      terms: listed.terms.map((term) => (xn: term.xn, xq: term.xq, label: term.label)).toList(),
    );
  }

  Future<CaptchaViewData> fetchCaptcha() async {
    if (_captchaForm case final form?) return _casImage(form);
    final image = await _getBytes('/cas/genValidateCode?v=${DateTime.now().millisecondsSinceEpoch % 100 + 1}', accept: 'image/jpeg,image/*');
    return CaptchaViewData(
      prompt: '请输入图中的验证码',
      hint: '请输入图中的验证码',
      contentType: (image.headers['content-type'] ?? 'image/jpeg').split(';').first,
      imageBase64: base64Encode(image.bodyBytes),
    );
  }

  Future<KingoProfile> fetchProfile() async {
    final info = await _get('/frame/home/js/SetMainInfo.jsp', referer: '/frame/homes.action');
    _throwIfExpired(info.body);
    final profile = _profileOf(info.body);
    if (profile.userCode.isEmpty || profile.xn.isEmpty || profile.xq.isEmpty) {
      throw KingoCallException(const LoginFailure(code: GatewayCode.upstreamFormat, message: '教务身份信息格式异常'));
    }
    return profile;
  }

  Future<({List<ParsedTerm> terms, ({String xn, String xq})? published})> listTerms() async {
    final shell = await _get('/public/SchoolTimetable.jsp', accept: 'text/html');
    _timetableOpened = true;
    final posted = await _post(
      '/frame/droplist/getDropLists.action',
      'comboBoxName=MsXnxqDxDesc&paramValue=&isYXB=0&isCDDW=0&isXQ=0&isDJKSLB=0&isZY=0',
      referer: '/public/SchoolTimetable.jsp',
      accept: 'application/json',
    );
    // 学期下拉要登录着的会话：失效时教务回一段「凭证已失效，请重新登录」的脚本而不是 JSON（11-18 用户诊断包，547 字节），
    // 先按会话失效抛出、交给上层自动重登并重放；以前直接当 JSON 解析，报成格式错误、登录过期后每次同步都卡在这一步。
    _throwIfExpired(posted.body);
    return (terms: parseTerms(jsonDecode(posted.body) as List<Object?>), published: parsePublicCurrent(shell.body));
  }

  Future<ParsedSchedule> fetchSchedule({required String xn, required String xq, required String userCode}) async {
    final plain = 'xn=$xn&xq=$xq&xh=$userCode';
    final params = Uri.encodeQueryComponent(utf8Base64(plain));
    final page = await _get('/wsxk/xkjg.ckdgxsxdkchj_data10319.jsp?params=$params', referer: '/student/xkjg.wdkb.jsp?menucode=S20301', data: true);
    _throwIfExpired(page.body);
    try {
      return await _offMain(page.body, parseScheduleHtml);
    } on ScheduleParseException catch (error, stack) {
      campusLog('[KingoClient] action=schedule_parse term=$xn-$xq reason=${error.message}\n$stack');
      throw KingoCallException(LoginFailure(code: GatewayCode.upstreamFormat, message: '课表解析失败：${error.message}，未覆盖已有缓存'));
    }
  }

  Future<({String rxnj, String nj})> fetchGradeForm() async {
    if (_gradeForm case final form?) return form;
    final page = await _get('/student/xscj.stuckcj.jsp?menucode=S40303', referer: '/frame/homes.action');
    _throwIfExpired(page.body);
    final rxnj = RegExp(r'id="rxnj"[^>]*value="([^"]*)"').firstMatch(page.body)?.group(1) ?? '';
    final nj = RegExp(r'id="nj"[^>]*value="([^"]*)"').firstMatch(page.body)?.group(1) ?? '';
    if (rxnj.isEmpty) {
      throw KingoCallException(const LoginFailure(code: GatewayCode.upstreamFormat, message: '教务成绩查询页格式异常'));
    }
    return _gradeForm = (rxnj: rxnj, nj: nj.isEmpty ? rxnj : nj);
  }

  Future<({ParsedGrades effective, ParsedGrades original})> fetchGrades({
    required String xn,
    required String xq,
    required String rxnj,
    required String nj,
  }) async {
    final effective = await _grades('yxcj', xn: xn, xq: xq, rxnj: rxnj, nj: nj);
    final original = await _grades('yscj', xn: xn, xq: xq, rxnj: rxnj, nj: nj);
    return (effective: effective, original: original);
  }

  Future<ParsedBells> fetchBells({required String xn, required String xq}) async {
    if (!_timetableOpened) {
      await _get('/public/SchoolTimetable.jsp', accept: 'text/html');
      _timetableOpened = true;
    }
    final page = await _post(
      '/public/SchoolTimetable.show.jsp',
      'menucode=&xn=$xn&xq_m=$xq&is_ssxq=0&btnQry=%BC%EC%CB%F7',
      referer: '/public/SchoolTimetable.jsp',
      accept: 'text/html',
    );
    _throwIfExpired(page.body);
    if (!page.body.contains('作息时间')) throw const FormatException('作息页面结构无法识别');
    final schoolName = bellsSchoolName;
    final parsed = await _offMain(page.body, (html) => parseBellsHtml(html, schoolName: schoolName));
    if (parsed.periods.isEmpty && !page.body.contains('未设置作息时间')) throw const FormatException('作息页面缺少时间数据');
    return parsed;
  }

  // 成绩走页面上「导出」用的导出接口（人工决策见 dataQuota 上方 11-16 那条）：数据页对部分校外来源回空正文（200、content-length:0，
  // 学校服务器自己回的；11-15 起用户校外网络上有效成绩每次都这样，11-16 本机校外网络复现），导出接口照常给同一份成绩 HTML
  // （有效、原始两种逐门逐项与合计都和数据页一致，探针核对过），而且不受数据查询限流。真没成绩时学校给的是不带抬头的空成绩页、
  // 不会是 0 字节，所以导出接口回空正文时才退回数据页（那次照常排队）。
  Future<ParsedGrades> _grades(String kind, {required String xn, required String xq, required String rxnj, required String nj}) async {
    const referer = '/student/xscj.stuckcj.jsp?menucode=S40303';
    final body = buildGradeBody(kind: kind, xn: xn, xq: xq, rxnj: rxnj, nj: nj);
    var page = await _post('/student/xscj.stuckcj_data_exp.jsp', body, referer: referer);
    if (page.bodyBytes.isEmpty) {
      campusLog('[KingoClient] action=grades_data_fallback kind=$kind');
      page = await _post('/student/xscj.stuckcj_data.jsp', body, referer: referer, data: true);
    }
    _throwIfExpired(page.body);
    return _offMain(page.body, kind == 'yscj' ? parseOriginalGrades : parseEffectiveGrades);
  }

  // 课表、作息与成绩页要建整棵 DOM（package:html），放到后台 isolate 里解析，不占主线程的帧（11-18 性能审查 P2-3）；
  // 进出只有页面字符串与解析结果（都是纯数据），解析抛的 FormatException 原样带回来。静态方法：闭包只带上页面与解析函数，不带客户端本身。
  static Future<T> _offMain<T>(String html, T Function(String html) parse) => Isolate.run(() => parse(html));

  KingoProfile _profileOf(String html) {
    var userCode = RegExp(r"G_USER_CODE\s*=\s*'([^']*)'").firstMatch(html)?.group(1) ?? '';
    if (userCode == 'kingo.guest') userCode = '';
    return KingoProfile(
      userCode: userCode,
      xn: RegExp(r"_currentXn\s*=\s*'([^']*)'").firstMatch(html)?.group(1) ?? '',
      xq: RegExp(r"_currentXq\s*=\s*'([^']*)'").firstMatch(html)?.group(1) ?? '',
      loginId: RegExp(r"_loginid\s*=\s*'([^']*)'").firstMatch(html)?.group(1) ?? '',
    );
  }

  void _throwIfExpired(String html) {
    final failure = explainPage(html);
    if (failure?.code == GatewayCode.sessionExpired) throw KingoCallException(failure!);
    if (html.contains('请重新登录') || html.contains('/cas/logon.action') || RegExp(r'''location(?:\.href)?\s*=\s*['"][^'"]*cas/login''').hasMatch(html)) {
      throw KingoCallException(const LoginFailure(code: GatewayCode.sessionExpired, message: '教务登录已失效，需要重新登录'));
    }
  }

  Future<KingoResponse> _get(String path, {String? referer, String accept = 'text/plain, */*; q=0.01', bool data = false, EduCancelToken? cancel}) {
    return _send('GET', path, null, referer: referer, accept: accept, data: data, cancel: cancel);
  }

  Future<KingoResponse> _getBytes(String path, {required String accept}) {
    return _send('GET', path, null, accept: accept);
  }

  Future<KingoResponse> _post(String path, String body, {String? referer, String accept = 'text/html, */*; q=0.01', bool data = false, EduCancelToken? cancel}) {
    return _send('POST', path, body, referer: referer, accept: accept, data: data, cancel: cancel);
  }

  Future<KingoResponse> _send(
    String method,
    String path,
    String? body, {
    String? referer,
    required String accept,
    bool data = false,
    bool redirects = false,
    EduCancelToken? cancel,
    void Function()? onDispatch,
  }) async {
    final uri = Uri.parse(path.startsWith('http') ? path : '$base$path');
    if (_disposed || (cancel?.isCancelled ?? false)) throw http.RequestAbortedException(uri);
    final cas = uri.scheme == 'https' && uri.origin == casOrigin && uri.origin != baseOrigin;
    if (!cas && uri.origin != baseOrigin) throw const FormatException('教务返回了非同源地址');
    final cookie = cas ? _casCookieHeader(uri) : jar.entries.map((e) => '${e.key}=${e.value}').join('; ');
    final isolated = cancel != null;
    final epoch = _requestEpoch;
    final syncEpoch = _syncEpoch;
    final entry = (abort: Completer<void>(), isolated: isolated);
    _requests.add(entry);
    // 用可解除监听将 cancel 桥接到本请求独立的 entry.abort，在 finally 彻底解绑，防止长生命周期令牌滞留已结束请求与答案字节（R2-01）。
    final unlinkCancel = cancel?.addListener(() {
      if (!entry.abort.isCompleted) entry.abort.complete();
    });
    final stopFuture = entry.abort.future;
    bool aborted() =>
        _disposed ||
        epoch != _requestEpoch ||
        (!isolated && syncEpoch != _syncEpoch) ||
        (cancel?.isCancelled ?? false);
    late final http.Response response;
    Duration? reservedSlot;
    var dispatched = false;
    try {
      if (data) {
        // 按调用先后预约发出时刻，保证任意dataWindow内至多dataQuota次；排队中可被cancelRequests或局部cancel立即打断且回收未派发预约槽。
        final now = elapsed?.call() ?? _clock.elapsed;
        _dataSlots.removeWhere((slot) => slot <= now - dataWindow);
        var slot = _dataSlots.isNotEmpty && _dataSlots.last > now ? _dataSlots.last : now;
        if (_dataSlots.length >= dataQuota && _dataSlots[_dataSlots.length - dataQuota] + dataWindow > slot) {
          slot = _dataSlots[_dataSlots.length - dataQuota] + dataWindow;
        }
        _dataSlots.add(slot);
        reservedSlot = slot;
        if (slot > now) await Future.any([(waitForPacing ?? Future<void>.delayed)(slot - now), stopFuture]);
        if (aborted()) throw http.RequestAbortedException(uri);
      }
      if (aborted()) throw http.RequestAbortedException(uri);
      final grades = uri.path.endsWith('/xscj.stuckcj_data.jsp') || uri.path.endsWith('/xscj.stuckcj_data_exp.jsp');
      dispatched = true;
      onDispatch?.call();
      // 超时管到读完响应体、到点或 cancelRequests/局部 cancel 都中断连接、响应边读边限长，都在共用内核 CampusHttp；
      // 开发者模式下的请求记录也由它记（从真正发出算起，不含限流排队）。
      response = await _http.send(
        method,
        uri,
        logUri: uri.path.contains(';') ? uri.replace(path: uri.path.split(';').first) : null,
        timeout: requestTimeout,
        idleTimeout: idleTimeout,
        limit: grades ? gradePayloadLimit : pageLimit,
        headers: {
          'User-Agent': userAgent,
          'Accept': accept,
          if (cookie.isNotEmpty) 'Cookie': cookie,
          if (referer != null) 'Referer': referer.startsWith('http') ? referer : '$base$referer',
          if (body != null) 'Content-Type': 'application/x-www-form-urlencoded; charset=UTF-8',
        },
        body: body,
        followRedirects: false,
        cancel: stopFuture,
        collect: grades ? _gradeBody : null,
      );
    } on CampusHttpTooLarge catch (_, stack) {
      Error.throwWithStackTrace(const FormatException('教务响应超过容量上限'), stack);
    } on TimeoutException catch (_, stack) {
      Error.throwWithStackTrace(TimeoutException('教务请求超时', requestTimeout), stack);
    } finally {
      unlinkCancel?.call();
      if (!dispatched && reservedSlot != null) _dataSlots.remove(reservedSlot);
      _requests.remove(entry);
    }
    // 即使测试传输或平台未响应 abort，取消后的迟到响应也不能改写 cookie。
    if (aborted()) throw http.RequestAbortedException(uri);
    if (redirects && response.statusCode >= 300 && response.statusCode < 400 && response.headers['location'] != null) {
      final target = uri.resolve(response.headers['location']!);
      if ((target.scheme != 'http' && target.scheme != 'https') ||
          (target.origin != baseOrigin && !(target.scheme == 'https' && target.origin == casOrigin))) {
        throw const FormatException('教务返回了非同源地址');
      }
    }
    if (response.statusCode >= 300 && response.statusCode < 400 && (response.headers['location'] ?? '').contains('/cas/login')) {
      throw KingoCallException(const LoginFailure(code: GatewayCode.sessionExpired, message: '教务登录已失效，需要重新登录'));
    }
    // 教务的频率限制页（含 302 跳转 /frame/errors/406 与直接 HTTP 406）：不是登录失效，报 RATE_LIMITED 让同步/评教停下，不自动重试。
    if (response.statusCode == 406 || (response.statusCode >= 300 && response.statusCode < 400 && (response.headers['location'] ?? '').contains('/frame/errors/406'))) {
      throw KingoCallException(const LoginFailure(code: GatewayCode.rateLimited, message: '教务提示请求太过频繁，请约1分钟后再同步'));
    }
    final redirect = redirects && const {301, 302, 303, 307, 308}.contains(response.statusCode);
    if (!redirect && (response.statusCode < 200 || response.statusCode >= 300)) {
      throw KingoCallException(LoginFailure(code: GatewayCode.upstreamHttp, message: '教务请求失败（HTTP ${response.statusCode}）'), status: response.statusCode);
    }
    _mergeCookie(response, cas ? uri : null);
    return KingoResponse(response.statusCode, accept.startsWith('image/') ? '' : _decode(response.bodyBytes, response.headers['content-type']), response.headers, response.bodyBytes);
  }

  // 性能观察项：成绩响应分块累加，没有真机 profile 证据前不要改（见 lib/edu/CLAUDE.md），所以不用内核默认的读法。
  static Future<List<int>> _gradeBody(Stream<List<int>> stream, int limit) async {
    final bytes = <int>[];
    await for (final chunk in stream) {
      if (bytes.length + chunk.length > limit) {
        throw const FormatException('成绩响应超过容量上限');
      }
      bytes.addAll(chunk);
    }
    return bytes;
  }

  void _mergeCookie(http.Response response, Uri? cas) {
    final raw = response.headers['set-cookie'];
    if (raw == null || raw.isEmpty) return;
    for (final part in raw.split(RegExp(r',\s*(?=[^ ;,]+=)'))) {
      final pair = part.split(';').first.trim();
      final index = pair.indexOf('=');
      if (index <= 0) continue;
      final name = pair.substring(0, index);
      final value = pair.substring(index + 1);
      if (cas == null) {
        jar[name] = value;
      } else {
        final dir = cas.path.substring(0, cas.path.lastIndexOf('/'));
        final rawPath = RegExp(r';\s*path=(/[^;]*)', caseSensitive: false).firstMatch(part)?.group(1)?.trim() ?? (dir.isEmpty ? '/' : dir);
        final path = rawPath.length > 1 && rawPath.endsWith('/') ? rawPath.substring(0, rawPath.length - 1) : rawPath;
        final key = (path: path, name: name);
        if (value.isEmpty || RegExp(r';\s*max-age=0\b', caseSensitive: false).hasMatch(part)) {
          _casCookies.remove(key);
        } else {
          _casCookies[key] = value;
        }
      }
    }
  }

  String _decode(List<int> bytes, String? contentType) {
    final head = latin1.decode(bytes.take(1000).toList());
    final charset = RegExp(r'''charset\s*=\s*["']?([\w-]+)''', caseSensitive: false).firstMatch('${contentType ?? ''} $head')?.group(1)?.toLowerCase() ?? '';
    if (charset.contains('gb')) return gbk.decode(bytes);
    try {
      return utf8.decode(bytes);
    } on FormatException catch (error, stack) {
      campusLog('[KingoClient] action=decode charset=gbk_fallback errorType=${error.runtimeType}\n$stack');
      return gbk.decode(bytes);
    }
  }
}

class KingoResponse {
  KingoResponse(this.status, this.body, this.headers, this.bodyBytes);
  final int status;
  final String body;
  final Map<String, String> headers;
  final List<int> bodyBytes;
}

class CaptchaViewData {
  const CaptchaViewData({required this.prompt, required this.hint, required this.contentType, required this.imageBase64});
  final String prompt;
  final String hint;
  final String contentType;
  final String imageBase64;
}

class KingoProfile {
  const KingoProfile({required this.userCode, required this.xn, required this.xq, required this.loginId});
  final String userCode;
  final String xn;
  final String xq;
  final String loginId;
}

class KingoCallException implements Exception {
  KingoCallException(this.failure, {this.status});
  final int? status;
  final LoginFailure failure;
}

class KingoLoginResult {
  const KingoLoginResult({
    required this.ok,
    required this.needsCaptcha,
    this.failure,
    this.captcha,
    this.loginId,
    this.passwordChange,
    this.userCode = '',
    this.currentXn = '',
    this.currentXq = '',
    this.terms = const [],
  });
  final bool ok;
  final bool needsCaptcha;
  final PasswordChangeView? passwordChange;
  bool get needsPasswordChange => passwordChange != null;
  final LoginFailure? failure;
  final CaptchaViewData? captcha;
  final String? loginId;
  final String userCode;
  final String currentXn;
  final String currentXq;
  final List<({String xn, String xq, String label})> terms;
}
