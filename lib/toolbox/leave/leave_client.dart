import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';

import 'package:superxd/domain/campus_http.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/toolbox/leave/leave_crypto.dart';
import 'package:superxd/toolbox/leave/leave_models.dart';

const _baseUrl = 'https://office.chaoxing.com';
const _panBaseUrl = 'https://pan-yz.chaoxing.com';
const _passportLoginUrl = 'https://passport2.chaoxing.com/fanyalogin';

const _leaveFormId = '82987';
const _leavePageEnc = '653d98fb25cfc04e22785a48b9b1765b';
const _cancelFormId = '82988';
const _cancelPageEnc = '9285edf6efc6ff81ab1bca14ab87cc77';
const _state = '214456';
const _fidEnc = 'f03d643e10dbcc06';
const _linkFormId = '753627';
const _linkFormEnc = '4a34437fd4aa17c3ff9e424a038a666e';

const _leaveRequestUrlBody =
    'url=8rC0Ynnzf3EAu5NbMBaFiA%3D%3D'
    '&response=%5B%7B%22compt%22%3A%22editinput%22%2C%22jpath%22%3A%22%24.xh%22%2C%22pcid%22%3A0%2C%22label%22%3A%22%E5%AD%A6%E5%8F%B7%22%2C%22cid%22%3A2%7D%2C%7B%22compt%22%3A%22editinput%22%2C%22jpath%22%3A%22%24.sznj%22%2C%22pcid%22%3A0%2C%22label%22%3A%22%E5%B9%B4%E7%BA%A7%22%2C%22cid%22%3A3%7D%2C%7B%22compt%22%3A%22editinput%22%2C%22jpath%22%3A%22%24.yx%22%2C%22pcid%22%3A0%2C%22label%22%3A%22%E9%99%A2%E7%B3%BB%22%2C%22cid%22%3A4%7D%2C%7B%22compt%22%3A%22editinput%22%2C%22jpath%22%3A%22%24.zy%22%2C%22pcid%22%3A0%2C%22label%22%3A%22%E4%B8%93%E4%B8%9A%22%2C%22cid%22%3A5%7D%2C%7B%22compt%22%3A%22editinput%22%2C%22jpath%22%3A%22%24.bj%22%2C%22pcid%22%3A0%2C%22label%22%3A%22%E7%8F%AD%E7%BA%A7%22%2C%22cid%22%3A6%7D%2C%7B%22compt%22%3A%22editinput%22%2C%22jpath%22%3A%22%24.fdyList%5B0%5D.fdyxm%22%2C%22pcid%22%3A0%2C%22label%22%3A%22%E8%BE%85%E5%AF%BC%E5%91%98%E5%A7%93%E5%90%8D%22%2C%22cid%22%3A7%7D%2C%7B%22compt%22%3A%22editinput%22%2C%22jpath%22%3A%22%24.fdyList%5B0%5D.fdygh%22%2C%22pcid%22%3A0%2C%22label%22%3A%22%E8%BE%85%E5%AF%BC%E5%91%98%E5%B7%A5%E5%8F%B7%22%2C%22cid%22%3A8%7D%5D'
    '&template=00f6d40d58979cba877c06889691bf6502740ffffae7fd8177bff41cf59ca673ef5d34f5042f8a7e8ef2e5622e98c23c95909ff50bb9cce63993492ba229fcdd38685448658e83d04970df6a28fd2fb886c301d1df58a6bbbae8d45b98e5be7b'
    '&id=46061'
    '&urlHeaders=c12642b70ea70fc05b93b1925f7bf6fc'
    '&contactMultipleConfig=%7B%7D';

const _cancelRequestUrlBody =
    'url=8rC0Ynnzf3EAu5NbMBaFiA%3D%3D'
    '&response=%5B%7B%22compt%22%3A%22editinput%22%2C%22jpath%22%3A%22%24.xh%22%2C%22pcid%22%3A0%2C%22label%22%3A%22%E5%AD%A6%E5%8F%B7%22%2C%22cid%22%3A2%7D%2C%7B%22compt%22%3A%22editinput%22%2C%22jpath%22%3A%22%24.sznj%22%2C%22pcid%22%3A0%2C%22label%22%3A%22%E5%B9%B4%E7%BA%A7%22%2C%22cid%22%3A3%7D%2C%7B%22compt%22%3A%22editinput%22%2C%22jpath%22%3A%22%24.yx%22%2C%22pcid%22%3A0%2C%22label%22%3A%22%E9%99%A2%E7%B3%BB%22%2C%22cid%22%3A4%7D%2C%7B%22compt%22%3A%22editinput%22%2C%22jpath%22%3A%22%24.zy%22%2C%22pcid%22%3A0%2C%22label%22%3A%22%E4%B8%93%E4%B8%9A%22%2C%22cid%22%3A5%7D%2C%7B%22compt%22%3A%22editinput%22%2C%22jpath%22%3A%22%24.bj%22%2C%22pcid%22%3A0%2C%22label%22%3A%22%E7%8F%AD%E7%BA%A7%22%2C%22cid%22%3A6%7D%2C%7B%22compt%22%3A%22editinput%22%2C%22jpath%22%3A%22%24.fdyList%5B0%5D.fdyxm%22%2C%22pcid%22%3A0%2C%22label%22%3A%22%E8%BE%85%E5%AF%BC%E5%91%98%E5%A7%93%E5%90%8D%22%2C%22cid%22%3A7%7D%2C%7B%22compt%22%3A%22editinput%22%2C%22jpath%22%3A%22%24.fdyList%5B0%5D.fdygh%22%2C%22pcid%22%3A0%2C%22label%22%3A%22%E8%BE%85%E5%AF%BC%E5%91%98%E5%B7%A5%E5%8F%B7%22%2C%22cid%22%3A8%7D%5D'
    '&template=0153c4a4f9124606bcf161929d6fcbd602740ffffae7fd8177bff41cf59ca673ef5d34f5042f8a7e8ef2e5622e98c23c95909ff50bb9cce63993492ba229fcdd38685448658e83d04970df6a28fd2fb886c301d1df58a6bbbae8d45b98e5be7b'
    '&id=46059'
    '&urlHeaders=e655acf8738691eed30cb011b8067fdf'
    '&contactMultipleConfig=%7B%7D';

const _userAgent =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/149.0.0.0 Safari/537.36';
const _timeout = Duration(seconds: 25);
const _responseLimit = 2 * 1024 * 1024;
const _uuid = Uuid();

final _setCookieSplit = RegExp(r',(?=\s*[^;=,\s]+=[^;,]+)');

/// 从 Cookie 头字符串读取指定字段并做 URL 解码。
String leaveReadCookie(String cookies, String name) {
  for (final part in cookies.split(';')) {
    final trimmed = part.trim();
    final eq = trimmed.indexOf('=');
    if (eq <= 0) continue;
    final key = trimmed.substring(0, eq).trim();
    if (key == name) {
      final raw = trimmed.substring(eq + 1).trim();
      try {
        return Uri.decodeComponent(raw);
      } catch (_) {
        return raw;
      }
    }
  }
  return '';
}

/// 将 Cookie 串规范化为键值对并合并响应头里的 Set-Cookie。
String leaveMergeCookies(String existing, String? setCookieHeader) {
  final map = <String, String>{};
  void put(String pair) {
    final eq = pair.indexOf('=');
    if (eq <= 0) return;
    final k = pair.substring(0, eq).trim();
    final v = pair.substring(eq + 1).trim();
    if (k.isEmpty) return;
    if (v.isEmpty || v.toLowerCase() == 'deleted') {
      map.remove(k);
    } else {
      map[k] = v;
    }
  }

  for (final part in existing.split(';')) {
    put(part.trim());
  }
  if (setCookieHeader != null && setCookieHeader.isNotEmpty) {
    for (final cookie in setCookieHeader.split(_setCookieSplit)) {
      final first = cookie.split(';').first.trim();
      put(first);
    }
  }
  return map.entries.map((e) => '${e.key}=${e.value}').join('; ');
}

/// 清理用户粘贴的 Cookie 文本（去除可选的 `Cookie:` 前缀和换行）。
String leaveNormalizeCookieInput(String raw) {
  var text = raw.replaceAll(RegExp(r'[\r\n]+'), ' ').trim();
  if (text.toLowerCase().startsWith('cookie:')) {
    text = text.substring('cookie:'.length).trim();
  }
  return text;
}

class LeaveClient {
  LeaveClient({http.Client? client}) : _http = CampusHttp('leave', client: client);

  final CampusHttp _http;

  void close() => _http.close();

  Map<String, String> _headers(String cookies, {String? referer, String? origin, String? contentType}) => {
    'Accept': 'application/json, text/plain, */*',
    'User-Agent': _userAgent,
    'Origin': ?origin,
    'Referer': ?referer,
    if (cookies.isNotEmpty) 'Cookie': cookies,
    'Content-Type': ?contentType,
  };

  Future<http.Response> _get(
    Uri uri,
    String cookies, {
    String? referer,
    String origin = _baseUrl,
    bool followRedirects = true,
    Future<void>? cancel,
  }) async {
    try {
      return await _http.send(
        'GET',
        uri,
        timeout: _timeout,
        limit: _responseLimit,
        headers: _headers(cookies, referer: referer, origin: origin),
        followRedirects: followRedirects,
        cancel: cancel,
      );
    } on http.RequestAbortedException {
      throw const LeaveException(LeaveFailureCode.cancelled, '已取消操作');
    } on TimeoutException {
      throw const LeaveException(LeaveFailureCode.network, '请求超时，请检查网络');
    } on CampusHttpTooLarge {
      throw const LeaveException(LeaveFailureCode.server, '响应内容超出限制');
    } on http.ClientException catch (error, stack) {
      campusLog('[Leave] action=http_get errorType=${error.runtimeType}\n$stack');
      throw const LeaveException(LeaveFailureCode.network, '网络连接失败');
    }
  }

  Future<http.Response> _postForm(
    Uri uri,
    String cookies,
    String body, {
    String? referer,
    String origin = _baseUrl,
    Future<void>? cancel,
  }) async {
    try {
      return await _http.send(
        'POST',
        uri,
        timeout: _timeout,
        limit: _responseLimit,
        headers: _headers(
          cookies,
          referer: referer,
          origin: origin,
          contentType: 'application/x-www-form-urlencoded',
        ),
        body: body,
        cancel: cancel,
      );
    } on http.RequestAbortedException {
      throw const LeaveException(LeaveFailureCode.cancelled, '已取消操作');
    } on TimeoutException {
      throw const LeaveException(LeaveFailureCode.network, '请求超时，请检查网络');
    } on CampusHttpTooLarge {
      throw const LeaveException(LeaveFailureCode.server, '响应内容超出限制');
    } on http.ClientException catch (error, stack) {
      campusLog('[Leave] action=http_post errorType=${error.runtimeType}\n$stack');
      throw const LeaveException(LeaveFailureCode.network, '网络连接失败');
    }
  }

  Map<String, Object?> _decodeJsonMap(http.Response response, String step) {
    final text = utf8.decode(response.bodyBytes, allowMalformed: true);
    try {
      final decoded = jsonDecode(text);
      if (decoded is Map) return decoded.cast<String, Object?>();
    } on FormatException {
      // fall through
    }
    if (response.statusCode == 401 || response.statusCode == 403 || response.statusCode == 302) {
      throw const LeaveException(LeaveFailureCode.authExpired, 'Cookie 已失效，请重新登录');
    }
    throw LeaveException(LeaveFailureCode.server, '$step 返回异常（HTTP ${response.statusCode}）');
  }

  String _encodeQueryForm(Map<String, String> params) =>
      params.entries.map((e) => '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}').join('&');

  /// 逐跳手动跟随重定向（限 chaoxing.com 域）并累积每一跳的 Set-Cookie。
  Future<(http.Response, String)> _getFollowCookies(
    Uri startUri,
    String cookies, {
    String? referer,
    int maxHops = 6,
    Future<void>? cancel,
  }) async {
    var currentUri = startUri;
    var currentReferer = referer;
    var merged = cookies;
    for (var hop = 0; hop <= maxHops; hop++) {
      final resp = await _get(
        currentUri,
        merged,
        referer: currentReferer,
        followRedirects: false,
        cancel: cancel,
      );
      merged = leaveMergeCookies(merged, resp.headers['set-cookie']);
      final status = resp.statusCode;
      final location = resp.headers['location'];
      if (status != 301 && status != 302 && status != 303 && status != 307 && status != 308) {
        return (resp, merged);
      }
      if (location == null || location.isEmpty || hop == maxHops) {
        return (resp, merged);
      }
      final nextUri = currentUri.resolve(location);
      final isHttp = nextUri.scheme == 'https' || nextUri.scheme == 'http';
      final isChaoxing = nextUri.host == 'chaoxing.com' || nextUri.host.endsWith('.chaoxing.com');
      if (!isHttp || !isChaoxing) {
        return (resp, merged);
      }
      currentReferer = currentUri.toString();
      currentUri = nextUri;
    }
    throw const LeaveException(LeaveFailureCode.network, '重定向次数过多');
  }

  /// 使用已加密密码（例如来自本机学习通安全存储）直接登录并获取 OA 会话 Cookie。
  Future<String> loginWithEncryptedPassword(
    String phone,
    String encryptedPassword, {
    Future<void>? cancel,
  }) async {
    final trimmedPhone = phone.trim();
    if (trimmedPhone.isEmpty || encryptedPassword.isEmpty) {
      throw const LeaveException(LeaveFailureCode.invalidInput, '缺少账号或密码');
    }
    final encPhone = await leaveEncryptChaoxingLogin(trimmedPhone);
    final body = _encodeQueryForm({
      'fid': '-1',
      'uname': encPhone,
      'password': encryptedPassword,
      'refer': _baseUrl,
      't': 'true',
      'forbidotherlogin': '0',
      'validate': '',
      'doubleFactorLogin': '0',
      'independentId': '0',
      'independentNameId': '0',
    });
    final loginResp = await _postForm(
      Uri.parse(_passportLoginUrl),
      '',
      body,
      origin: 'https://passport2.chaoxing.com',
      referer: 'https://passport2.chaoxing.com/login',
      cancel: cancel,
    );
    final json = _decodeJsonMap(loginResp, '登录');
    if (json['status'] != true) {
      final msg = (json['errorMsg'] ?? json['msg2'])?.toString().trim();
      throw LeaveException(LeaveFailureCode.invalidInput, msg != null && msg.isNotEmpty ? msg : '登录失败，请核对账号密码');
    }
    var cookies = leaveMergeCookies('', loginResp.headers['set-cookie']);
    if (cookies.isEmpty) {
      throw const LeaveException(LeaveFailureCode.server, '登录响应未返回 Cookie');
    }
    // 逐跳访问 OA 首页并调用 cookie/userinfo 补齐 OA 域会话 Cookie
    try {
      final (_, warmedCookies) = await _getFollowCookies(Uri.parse('$_baseUrl/'), cookies, cancel: cancel);
      cookies = warmedCookies;
      final infoResp = await _get(
        Uri.parse('$_baseUrl/data/common/cookie/userinfo'),
        cookies,
        referer: '$_baseUrl/',
        cancel: cancel,
      );
      cookies = leaveMergeCookies(cookies, infoResp.headers['set-cookie']);
    } catch (error, stack) {
      campusLog('[Leave] action=oa_warmup errorType=${error.runtimeType}\n$stack');
    }
    return cookies;
  }

  /// 使用学习通账号密码登录并获取 OA 会话 Cookie。
  Future<String> loginWithPassword(String phone, String password, {Future<void>? cancel}) async {
    final trimmedPhone = phone.trim();
    if (trimmedPhone.isEmpty || password.isEmpty) {
      throw const LeaveException(LeaveFailureCode.invalidInput, '请输入手机号和密码');
    }
    final encPass = await leaveEncryptChaoxingLogin(password);
    return loginWithEncryptedPassword(trimmedPhone, encPass, cancel: cancel);
  }

  /// 获取并解密当前 Cookie 对应的 OA 用户信息与教务基础字段。
  Future<LeaveAccountInfo> fetchUserInfo(
    String rawCookies, {
    String? manualUid,
    String? manualName,
    bool warmup = false,
    Future<void>? cancel,
  }) async {
    var cookies = leaveNormalizeCookieInput(rawCookies);
    if (cookies.isEmpty) {
      throw const LeaveException(LeaveFailureCode.invalidInput, '请先配置 OA Cookie');
    }
    if (warmup) {
      try {
        final (_, warmedCookies) = await _getFollowCookies(Uri.parse('$_baseUrl/'), cookies, cancel: cancel);
        cookies = warmedCookies;
      } catch (error, stack) {
        campusLog('[Leave] action=oa_profile_warmup errorType=${error.runtimeType}\n$stack');
      }
    }
    final (oaUidEnc, oaCookie, mergedCookies) = await _loadCookieUserInfoWithCookies(cookies, cancel: cancel);
    cookies = mergedCookies;
    final (uid, uname) = _resolveUidUname(
      cookies: cookies,
      oaCookie: oaCookie,
      formContact: const {},
      manualUid: manualUid,
      manualName: manualName,
      allowFallbackName: true,
    );
    final webApplyUrl =
        '$_baseUrl/apps/forms/web/apply.html?formType=1&from_type=space&formid=$_leaveFormId'
        '&uuid=${_uuid.v4().replaceAll('-', '')}&pageEnc=$_leavePageEnc&uid=$uid'
        '&aprvAppId=$_leaveFormId&id=$_leaveFormId&state=$_state&fidEnc=$_fidEnc&isManager=false';
    if (warmup) {
      try {
        final (_, formCookies) = await _getFollowCookies(
          Uri.parse(webApplyUrl),
          cookies,
          referer: '$_baseUrl/',
          cancel: cancel,
        );
        cookies = formCookies;
      } catch (error, stack) {
        campusLog('[Leave] action=oa_apply_warmup errorType=${error.runtimeType}\n$stack');
      }
    }
    Map<String, String> userInfo = const {};
    try {
      userInfo = await _loadRequestUrlUserInfo(
        cookies,
        body: _leaveRequestUrlBody,
        referer: webApplyUrl,
        cancel: cancel,
      );
      if (!warmup && userInfo.isEmpty) {
        final (_, formCookies) = await _getFollowCookies(
          Uri.parse(webApplyUrl),
          cookies,
          referer: '$_baseUrl/',
          cancel: cancel,
        );
        cookies = formCookies;
        userInfo = await _loadRequestUrlUserInfo(
          cookies,
          body: _leaveRequestUrlBody,
          referer: webApplyUrl,
          cancel: cancel,
        );
      }
    } catch (error, stack) {
      campusLog('[Leave] action=fetch_profile_ext errorType=${error.runtimeType}\n$stack');
    }
    return LeaveAccountInfo(
      uid: uid,
      uname: uname,
      oaUidEnc: oaUidEnc,
      studentNo: userInfo['2'] ?? '',
      grade: userInfo['3'] ?? '',
      department: userInfo['4'] ?? '',
      major: userInfo['5'] ?? '',
      className: userInfo['6'] ?? '',
      counselorName: userInfo['7'] ?? '',
      counselorId: userInfo['8'] ?? '',
    );
  }

  /// 上传请假面部照片至超星云盘，返回 32 位 objectId。
  Future<String> uploadPhoto(
    String rawCookies, {
    required int uid,
    required Uint8List bytes,
    required String filename,
    Future<void>? cancel,
  }) async {
    final cookies = leaveNormalizeCookieInput(rawCookies);
    if (cookies.isEmpty) {
      throw const LeaveException(LeaveFailureCode.invalidInput, '请先登录或填入 Cookie');
    }
    if (bytes.isEmpty) {
      throw const LeaveException(LeaveFailureCode.invalidInput, '照片文件为空');
    }
    final tokenResp = await _get(
      Uri.parse('$_panBaseUrl/api/token/uservalid'),
      cookies,
      origin: _panBaseUrl,
      referer: '$_panBaseUrl/',
      cancel: cancel,
    );
    final tokenJson = _decodeJsonMap(tokenResp, '获取云盘凭证');
    final token = _extractPanToken(tokenJson);
    if (token.isEmpty) {
      throw const LeaveException(LeaveFailureCode.authExpired, '未获取到云盘凭证，请检查 Cookie');
    }
    final safeName = filename.trim().isEmpty ? leaveDefaultPhotoName : filename.trim();
    try {
      final resp = await _http.send(
        'POST',
        Uri.parse('$_panBaseUrl/upload?_from=mobilelearn&_token=${Uri.encodeQueryComponent(token)}'),
        timeout: const Duration(seconds: 30),
        limit: _responseLimit,
        headers: _headers(cookies, origin: _panBaseUrl, referer: '$_panBaseUrl/'),
        multipart: (
          fields: {'puid': '$uid'},
          files: [
            http.MultipartFile.fromBytes(
              'file',
              bytes,
              filename: safeName,
            ),
          ],
        ),
        cancel: cancel,
      );
      final json = _decodeJsonMap(resp, '上传照片');
      final objectId = (json['objectId'] ?? json['objectid'] ?? '').toString().trim().toLowerCase();
      if (!leaveObjectIdPattern.hasMatch(objectId)) {
        final msg = json['msg']?.toString();
        throw LeaveException(LeaveFailureCode.server, msg != null && msg.isNotEmpty ? msg : '照片上传失败');
      }
      return objectId;
    } on http.RequestAbortedException {
      throw const LeaveException(LeaveFailureCode.cancelled, '已取消上传');
    } on TimeoutException {
      throw const LeaveException(LeaveFailureCode.network, '上传超时，请重试');
    } on http.ClientException catch (error, stack) {
      campusLog('[Leave] action=upload_photo errorType=${error.runtimeType}\n$stack');
      throw const LeaveException(LeaveFailureCode.network, '上传照片时网络连接失败');
    }
  }

  /// 执行请假提交（严格对齐 Leave/leave.sh Step 0 -> Step 8）。
  Future<LeaveSubmitResult> submitLeave({
    required String rawCookies,
    required LeaveDraft draft,
    String? manualUid,
    String? manualName,
    bool secretsMode = false,
    void Function(String step)? onProgress,
    Future<void>? cancel,
  }) async {
    final logs = <String>[];
    void log(String line) => logs.add(line);
    void slog(String line) {
      if (!secretsMode) logs.add(line);
    }

    final cookies = leaveNormalizeCookieInput(rawCookies);
    if (cookies.isEmpty) {
      throw const LeaveException(LeaveFailureCode.invalidInput, '请先登录或填入 Cookie');
    }
    final objectId = draft.photoObjectId.trim().toLowerCase();
    if (!leaveObjectIdPattern.hasMatch(objectId)) {
      throw const LeaveException(LeaveFailureCode.invalidInput, 'PHOTO_OBJECT_ID 须为 32 位十六进制字符');
    }
    var photoFallbackName = draft.photoFileName.trim().split(RegExp(r'[/\\]')).last;
    if (photoFallbackName.isEmpty) photoFallbackName = leaveDefaultPhotoName;
    if (!photoFallbackName.contains('.')) photoFallbackName = '$photoFallbackName.jpg';
    final leavePhotoUrl = 'https://p.cldisk.com/star4/$objectId/origin.jpg';

    final pageUuid = _uuid.v4().replaceAll('-', '');
    final webApplyUrl =
        '$_baseUrl/apps/forms/web/apply.html?formType=1&formType=1&edit=0&backurl='
        '&roleId=&aprvId=0&uuid=$pageUuid&desensitization=&pageEnc=$_leavePageEnc';

    log('开始执行请假提交');
    slog('UUID: $pageUuid');
    slog('请假时间: ${draft.startTime} 至 ${draft.endTime}');
    slog('申请日期: ${draft.applyDate}，时长 ${draft.duration} 天');

    // Step 0: cookie/userinfo
    onProgress?.call('校验登录状态…');
    final (oaUidEnc, oaCookie) = await _loadCookieUserInfo(cookies, cancel: cancel);
    log(oaUidEnc.isNotEmpty ? '已获取 oaUidEnc' : '未返回 oaUidEnc，继续尝试');
    if (oaUidEnc.isNotEmpty) slog('oaUidEnc=${oaUidEnc.substring(0, oaUidEnc.length > 24 ? 24 : oaUidEnc.length)}...');

    // Step 1: Load web apply page
    onProgress?.call('加载请假表单页…');
    final pageResp = await _get(Uri.parse(webApplyUrl), cookies, referer: '$_baseUrl/', cancel: cancel);
    log('表单页面 HTTP ${pageResp.statusCode}');

    // Step 2: verify/info
    onProgress?.call('读取表单结构…');
    final verifyUri = Uri.parse(
      '$_baseUrl/data/approve/apps/forms/fore/user/verify/info'
      '?formId=$_leaveFormId&aprvAppId=$_leaveFormId&formUserId=0'
      '&fidEnc=$_fidEnc&newApply=0&pageEnc=$_leavePageEnc'
      '&manager=1&uuid=$pageUuid&state=$_state',
    );
    final verifyJson = _decodeJsonMap(await _get(verifyUri, cookies, referer: webApplyUrl, cancel: cancel), '读取表单结构');
    final verifyData = _requireMap(verifyJson['data'], '表单结构为空，请检查 Cookie 是否有效');
    final encData = _requireList(verifyData['encData'], '表单 encData 缺失');
    final forms = _requireMap(verifyData['forms'], '表单版本信息缺失');
    final version = forms['version']?.toString() ?? '0';
    final updatetime = forms['updatetime']?.toString() ?? '0';
    log('表单结构已读取（version=$version）');

    final aliasToId = <String, String>{};
    for (final raw in encData) {
      if (raw is Map) {
        final alias = raw['alias']?.toString() ?? '';
        final id = raw['id']?.toString() ?? '';
        if (id.isNotEmpty) aliasToId[alias] = id;
      }
    }
    final formContact = _findContactIdentity(encData);

    // Step 3: signature
    onProgress?.call('获取手写签名…');
    var signatureUrl = '';
    try {
      final signJson = _decodeJsonMap(
        await _get(Uri.parse('$_baseUrl/front/sign/find/user/signature?signType=1'), cookies, referer: webApplyUrl, cancel: cancel),
        '获取签名',
      );
      final signData = signJson['data'];
      final signRaw = signData is Map ? signData['sign'] : null;
      if (signRaw is String && signRaw.isNotEmpty) {
        final parsed = jsonDecode(signRaw);
        if (parsed is Map) signatureUrl = parsed['signature']?.toString() ?? '';
      } else if (signRaw is Map) {
        signatureUrl = signRaw['signature']?.toString() ?? '';
      }
      log(signatureUrl.isNotEmpty ? '已读取用户签名' : '未返回签名地址，跳过');
    } catch (error, stack) {
      campusLog('[Leave] action=signature errorType=${error.runtimeType}\n$stack');
      log('签名读取失败，继续提交');
    }

    // Step 4: requesturl
    onProgress?.call('获取学籍与辅导员信息…');
    final userInfo = await _loadRequestUrlUserInfo(
      cookies,
      body: _leaveRequestUrlBody,
      referer: webApplyUrl,
      cancel: cancel,
    );
    log('用户信息已读取（${userInfo.length} 项）');
    slog('院系: ${userInfo['4'] ?? ''}，班级: ${userInfo['6'] ?? ''}');

    // Step 5: Build formUserData
    final formUserData = _cloneFormUserData(encData);
    for (final item in formUserData) {
      final alias = item['alias']?.toString() ?? '';
      final fields = item['fields'];
      if (fields is! List || fields.isEmpty || fields.first is! Map) continue;
      final firstField = fields.first as Map<String, Object?>;
      final values = firstField['values'];
      if (values is! List || values.isEmpty || values.first is! Map) continue;
      final slot = values.first as Map<String, Object?>;
      switch (alias) {
        case 'qjkssj':
          slot['val'] = draft.startTime;
        case 'qjjssj':
          slot['val'] = draft.endTime;
        case 'qjsqsj':
          slot['val'] = draft.applyDate;
        case 'qjsc':
          slot['val'] = draft.duration;
      }
    }
    final fudEnc = Uri.encodeQueryComponent(jsonEncode(formUserData));
    final (uid, uname) = _resolveUidUname(
      cookies: cookies,
      oaCookie: oaCookie,
      formContact: formContact,
      manualUid: manualUid,
      manualName: manualName,
      allowFallbackName: false,
    );
    final comptEnc = Uri.encodeQueryComponent(
      jsonEncode({
        'contact1': {'name': '姓名', 'value': uid},
      }),
    );

    // Step 5.1: Resolve cloud photo metadata
    onProgress?.call('读取照片元数据…');
    final photoMeta = await _resolvePhotoMetadata(cookies, uid: uid, objectId: objectId, cancel: cancel);
    final photoName = (photoMeta?['name']?.toString().trim().isNotEmpty ?? false)
        ? photoMeta!['name'].toString().trim()
        : photoFallbackName;
    final photoSize = photoMeta?['size'] ?? photoMeta?['byteSize'] ?? 0;
    log(photoMeta != null ? '已读取云盘照片元数据' : '未查到云盘元数据，使用兜底文件名');
    if (photoMeta != null) slog('照片: $photoName（$photoSize 字节）');

    // Step 6: approvers
    onProgress?.call('查询审批流程…');
    final apprvBody =
        'state=$_state&formId=$_leaveFormId&formType=approveForm&aprvAppId=$_leaveFormId'
        '&formUserId=0&fidEnc=$_fidEnc&aprvTypeId=10000'
        '&organizeId=0&regionOrganizeId=0&roleId=0&loadAprvUserCount=2'
        '&formUserData=$fudEnc&comptMatchingJson=$comptEnc'
        '&pageEnc=$_leavePageEnc&formData=&approveLaunchUserId=';
    final apprvJson = _decodeJsonMap(
      await _postForm(Uri.parse('$_baseUrl/data/approve/apps/forms/fore/list/approvers'), cookies, apprvBody, referer: webApplyUrl, cancel: cancel),
      '查询审批人',
    );
    if (apprvJson['success'] == false) {
      final msg = apprvJson['msg']?.toString() ?? '查询审批人失败';
      throw LeaveException(LeaveFailureCode.server, secretsMode ? '查询审批人失败' : msg);
    }
    final apprvData = apprvJson['data'] is Map ? (apprvJson['data'] as Map).cast<String, Object?>() : const <String, Object?>{};
    log('审批流程已加载');

    final userListStr = apprvData['userList']?.toString() ?? '[]';
    final userDeptJsonStr = apprvData['userDeptJson']?.toString() ?? '{}';
    final conditionIdList = apprvData['conditionIdList'] is List ? apprvData['conditionIdList'] as List : const <Object?>[];
    final roleList = apprvData['roleList'] is List ? apprvData['roleList'] as List : const <Object?>[];
    final roleDataStr = roleList.isNotEmpty
        ? jsonEncode(roleList.first)
        : '{"roleId":0,"roleName":"","show":false}';
    final cdtnIdStr = conditionIdList.map((c) => '$c').join(',');

    // Step 7: formIdValueData
    final formIdValue = _buildFormIdValueMap(encData);
    _setFvdVal(formIdValue, aliasToId['qjsqsj'], draft.applyDate);
    _setFvdVal(formIdValue, aliasToId['qjkssj'], draft.startTime);
    _setFvdVal(formIdValue, aliasToId['qjjssj'], draft.endTime);
    final contactFid = aliasToId['xm'] ?? '1';
    _setFvdSlot(formIdValue, contactFid, {
      'puid': uid,
      'uname': uname,
      'uidEnc': oaUidEnc,
    });
    _setFvdVal(formIdValue, aliasToId['qjsc'], draft.duration);
    if (formIdValue.containsKey('25') && signatureUrl.isNotEmpty) {
      formIdValue['25']!['groupValues'] = [
        {
          'values': [
            [
              {'val': signatureUrl},
            ],
          ],
          'isShow': true,
        },
      ];
    }
    if (formIdValue.containsKey('26')) {
      final dotIndex = photoName.lastIndexOf('.');
      final photoSuffix = (photoMeta?['suffix']?.toString().isNotEmpty ?? false)
          ? photoMeta!['suffix'].toString()
          : (dotIndex >= 0 && dotIndex + 1 < photoName.length ? photoName.substring(dotIndex + 1) : 'jpg');
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final photoResource = <String, Object?>{
        'modifyDate': photoMeta?['modifyDate'] ?? photoMeta?['uploadDate'] ?? nowMs,
        'name': photoName,
        'objectId': objectId,
        'size': '$photoSize',
        'thumbnail': photoMeta?['thumbnail'] ?? leavePhotoUrl,
        'suffix': photoSuffix,
        'resid': '${photoMeta?['resid'] ?? ''}',
        'encryptedId': photoMeta?['encryptedId'] ?? '',
        'crc': photoMeta?['crc'] ?? '',
        'puid': photoMeta?['puid'] ?? uid,
        'isfile': photoMeta?['isfile'] ?? true,
        'pantype': photoMeta?['pantype'] ?? 'USER_PAN',
        'restype': photoMeta?['restype'] ?? 'RES_TYPE_NORMAL',
        'uploadDate': photoMeta?['uploadDate'] ?? photoMeta?['modifyDate'] ?? nowMs,
        'uploadDateFormat': photoMeta?['uploadDateFormat'] ?? '',
        'residstr': '${photoMeta?['residstr'] ?? photoMeta?['resid'] ?? ''}',
        'preview': photoMeta?['preview'] ?? '',
        'creator': photoMeta?['creator'] ?? uid,
        'duration': photoMeta?['duration'] ?? 0,
        'isImg': photoMeta?['isImg'] ?? true,
        'isOffice': photoMeta?['isOffice'] ?? false,
        'isMirror': photoMeta?['isMirror'] ?? false,
        'previewUrl': photoMeta?['previewUrl'] ?? leavePhotoUrl,
        'filetype': photoMeta?['filetype'] ?? '',
        'filepath': photoMeta?['filepath'] ?? '',
        'sort': photoMeta?['sort'] ?? 0,
        'topsort': photoMeta?['topsort'] ?? 0,
        'resTypeValue': photoMeta?['resTypeValue'] ?? 3,
        'extinfo': photoMeta?['extinfo'] ?? '',
        'byteSize': photoMeta?['byteSize'] ?? photoSize,
      };
      formIdValue['26']!['groupValues'] = [
        {
          'values': [
            [photoResource],
          ],
          'isShow': true,
        },
      ];
    }

    const userInfoMap = {
      'xh': '2',
      'sznj': '3',
      'yx': '4',
      'zy': '5',
      'bj': '6',
      'fdyxm': '7',
      'fdygh': '8',
    };
    for (final entry in userInfoMap.entries) {
      final val = userInfo[entry.value] ?? '';
      if (val.isNotEmpty) {
        _setFvdVal(formIdValue, aliasToId[entry.key], val);
      }
    }

    _setFvdSlot(formIdValue, aliasToId['qjlx'], {
      'val': draft.leaveType,
      'className': '',
      'color': '',
      'score': 0,
      'valShow': draft.leaveType,
    });
    _setFvdSlot(formIdValue, aliasToId['sfcsheng'], {
      'val': draft.outOfProvince ? '是' : '否',
      'isOther': false,
      'score': 0,
    });
    _setFvdSlot(formIdValue, aliasToId['sfcx'], {
      'val': draft.outOfCampus ? '是' : '否',
      'isOther': false,
      'score': 0,
    });
    _setFvdSlot(formIdValue, aliasToId['sfcshi'], {
      'val': draft.outOfCity ? '是' : '否',
      'isOther': false,
      'score': 0,
    });
    if (formIdValue.containsKey('23')) {
      _setFvdVal(formIdValue, '23', draft.contact.trim().isEmpty ? leaveDefaultContact : draft.contact.trim());
    }

    final fvdEncoded = leaveEncodeFormIdValueData(formIdValue);
    log('提交数据已编码（${fvdEncoded.length} 字符）');

    // Step 8: Save
    onProgress?.call('正在提交请假表单…');
    final saveBody =
        'formId=$_leaveFormId'
        '&aprvAppId=$_leaveFormId'
        '&uniqueCondition=%5B%5D'
        '&version=$version'
        '&approveFlowUserList=${Uri.encodeQueryComponent(userListStr)}'
        '&cdtnIdStr=$cdtnIdStr'
        '&fidEnc=$_fidEnc'
        '&processLeaveId=0'
        '&organizeData=${Uri.encodeQueryComponent('[{"organizeId":0,"organizeName":"","show":false,"type":0},{"organizeId":0,"organizeName":"","show":false,"type":1}]')}'
        '&roleData=${Uri.encodeQueryComponent(roleDataStr)}'
        '&uuid=$pageUuid'
        '&state=$_state'
        '&userDeptJson=${Uri.encodeQueryComponent(userDeptJsonStr)}'
        '&comptMatchingJson=$comptEnc'
        '&submitVersion=$updatetime'
        '&isApprvDeleted=false'
        '&formIdValueData=${Uri.encodeQueryComponent(fvdEncoded)}'
        '&oaUidEnc=${Uri.encodeQueryComponent(oaUidEnc)}';

    final saveResp = await _postForm(
      Uri.parse('$_baseUrl/data/approve/apps/forms/fore/user/save'),
      cookies,
      saveBody,
      referer: webApplyUrl,
      cancel: cancel,
    );
    return _parseSaveResult(saveResp, '请假', secretsMode: secretsMode, logs: logs);
  }

  /// 执行销假提交（严格对齐 Leave/cancel.sh Step 0 -> Step 7）。
  Future<LeaveSubmitResult> submitCancel({
    required String rawCookies,
    required LeaveCancelDraft draft,
    String? manualUid,
    bool secretsMode = false,
    void Function(String step)? onProgress,
    Future<void>? cancel,
  }) async {
    final logs = <String>[];
    void log(String line) => logs.add(line);
    void slog(String line) {
      if (!secretsMode) logs.add(line);
    }

    final cookies = leaveNormalizeCookieInput(rawCookies);
    if (cookies.isEmpty) {
      throw const LeaveException(LeaveFailureCode.invalidInput, '请先登录或填入 Cookie');
    }
    if (draft.lat.trim().isEmpty || draft.lng.trim().isEmpty || draft.address.trim().isEmpty) {
      throw const LeaveException(LeaveFailureCode.invalidInput, '请完整填写销假纬度、经度与地址');
    }

    final pageUuid = _uuid.v4().replaceAll('-', '');
    log('开始执行销假提交');
    slog('UUID: $pageUuid');
    slog('销假时间: ${draft.cancelTime}');

    // Step 0: cookie/userinfo
    onProgress?.call('校验登录状态…');
    final (oaUidEnc, oaCookie) = await _loadCookieUserInfo(cookies, cancel: cancel);
    if (oaUidEnc.isEmpty) {
      throw const LeaveException(LeaveFailureCode.authExpired, '未获取到 oaUidEnc，请重新登录');
    }
    log('已获取 oaUidEnc');

    final (uid, uname) = _resolveUidUname(
      cookies: cookies,
      oaCookie: oaCookie,
      formContact: const {},
      manualUid: manualUid,
      allowFallbackName: true,
    );
    final mobileApplyUrl =
        '$_baseUrl/apps/forms/mobile/apply.html?formType=1&from_type=space&formid=$_cancelFormId'
        '&formType=1&uuid=$pageUuid&pageEnc=$_cancelPageEnc&uid=$uid&aprvAppId=$_cancelFormId'
        '&id=$_cancelFormId&state=$_state&fidEnc=$_fidEnc&isManager=false';

    // Step 1: Load apply page + verify/info
    onProgress?.call('读取销假表单结构…');
    final pageResp = await _get(Uri.parse(mobileApplyUrl), cookies, referer: '$_baseUrl/', cancel: cancel);
    log('销假页面 HTTP ${pageResp.statusCode}');

    final verifyUri = Uri.parse(
      '$_baseUrl/data/approve/apps/forms/fore/user/verify/info'
      '?formId=$_cancelFormId&aprvAppId=$_cancelFormId&formUserId=0'
      '&fidEnc=$_fidEnc&newApply=0&pageEnc=$_cancelPageEnc'
      '&manager=1&uuid=$pageUuid&state=$_state',
    );
    final verifyJson = _decodeJsonMap(await _get(verifyUri, cookies, referer: mobileApplyUrl, cancel: cancel), '读取销假表单');
    final verifyData = _requireMap(verifyJson['data'], '销假表单结构为空');
    final encData = _requireList(verifyData['encData'], '销假表单 encData 缺失');
    final forms = _requireMap(verifyData['forms'], '销假表单版本缺失');
    final version = forms['version']?.toString() ?? '0';
    final updatetime = forms['updatetime']?.toString() ?? '0';
    log('销假表单已读取（version=$version）');

    // Step 2: requesturl
    onProgress?.call('获取学籍与辅导员信息…');
    final userInfo = await _loadRequestUrlUserInfo(
      cookies,
      body: _cancelRequestUrlBody,
      referer: mobileApplyUrl,
      cancel: cancel,
    );
    log('用户信息已读取');

    // Step 3: Link fields (latest leave number & status)
    onProgress?.call('查询最近请假单号…');
    final qjbh = await _callLinkField(
      cookies,
      uid: uid,
      referer: mobileApplyUrl,
      version: version,
      currentFieldId: 12,
      linkValueFieldId: 4,
      linkValueFieldCompt: 'editinput',
      secretsMode: secretsMode,
      cancel: cancel,
    );
    final statusRaw = await _callLinkField(
      cookies,
      uid: uid,
      referer: mobileApplyUrl,
      version: version,
      currentFieldId: 13,
      linkValueFieldId: 3,
      linkValueFieldCompt: 'numberinput',
      secretsMode: secretsMode,
      cancel: cancel,
    );
    final statusVal = int.tryParse(statusRaw) ?? 1;
    log('关联请假编号与状态已读取');
    slog('请假编号: $qjbh，状态: $statusVal');

    final location = {
      'lat': draft.lat.trim(),
      'lng': draft.lng.trim(),
      'address': draft.address.trim(),
    };
    final contactValue = {'puid': uid, 'uname': uname, 'uidEnc': oaUidEnc};

    // Step 4: Build formUserData
    final formUserData = _cloneFormUserData(encData);
    _setListValue(formUserData, 1, contactValue);
    for (final pair in const [(2, '2'), (3, '3'), (4, '4'), (5, '5'), (6, '6'), (7, '7'), (8, '8')]) {
      _setListValue(formUserData, pair.$1, {'val': userInfo[pair.$2] ?? ''});
    }
    _setListValue(formUserData, 10, {'val': draft.cancelTime});
    _setListValue(formUserData, 11, {'val': '否', 'score': 0, 'valShow': '否'});
    _setListValue(formUserData, 12, {'val': qjbh});
    _setListValue(formUserData, 13, {'val': statusVal});
    _setListValue(formUserData, 14, location);

    final fudEnc = Uri.encodeQueryComponent(jsonEncode(formUserData));
    final comptEnc = Uri.encodeQueryComponent(
      jsonEncode({
        'contact1': {'name': '姓名', 'value': uid},
      }),
    );

    // Step 5: Approvers
    onProgress?.call('查询审批流程…');
    final apprvBody =
        'state=$_state&formId=$_cancelFormId&formType=approveForm&aprvAppId=$_cancelFormId'
        '&formUserId=0&fidEnc=$_fidEnc&aprvTypeId=10000'
        '&organizeId=0&regionOrganizeId=0&roleId=0&loadAprvUserCount=1'
        '&formUserData=$fudEnc&comptMatchingJson=$comptEnc'
        '&pageEnc=$_cancelPageEnc&formData=&approveLaunchUserId=';
    final apprvJson = _decodeJsonMap(
      await _postForm(Uri.parse('$_baseUrl/data/approve/apps/forms/fore/list/approvers'), cookies, apprvBody, referer: mobileApplyUrl, cancel: cancel),
      '查询审批人',
    );
    if (apprvJson['success'] != true) {
      final msg = apprvJson['msg']?.toString() ?? '查询审批人失败';
      throw LeaveException(LeaveFailureCode.server, secretsMode ? '查询审批人失败' : msg);
    }
    final apprvData = apprvJson['data'] is Map ? (apprvJson['data'] as Map).cast<String, Object?>() : const <String, Object?>{};
    log('审批流程已加载');

    final userListStr = apprvData['userList']?.toString() ?? '[]';
    final userDeptJsonStr = apprvData['userDeptJson']?.toString() ?? '{}';
    final conditionIdList = apprvData['conditionIdList'] is List ? apprvData['conditionIdList'] as List : const <Object?>[];
    final roleList = apprvData['roleList'] is List ? apprvData['roleList'] as List : const <Object?>[];
    final roleDataStr = roleList.isNotEmpty
        ? jsonEncode(roleList.first)
        : '{"roleId":0,"roleName":"","show":false}';
    final cdtnIdStr = conditionIdList.map((c) => '$c').join(',');

    // Step 6: Build formIdValueData
    final formIdValue = _buildFormIdValueMap(encData);
    _setFvdSlot(formIdValue, '1', contactValue);
    for (final pair in const [('2', '2'), ('3', '3'), ('4', '4'), ('5', '5'), ('6', '6'), ('7', '7'), ('8', '8')]) {
      _setFvdSlot(formIdValue, pair.$1, {'val': userInfo[pair.$2] ?? ''});
    }
    _setFvdSlot(formIdValue, '10', {'val': draft.cancelTime});
    _setFvdSlot(formIdValue, '11', {'val': '否', 'score': 0, 'valShow': '否'});
    _setFvdSlot(formIdValue, '12', {'val': qjbh});
    _setFvdSlot(formIdValue, '13', {'val': statusVal});
    _setFvdSlot(formIdValue, '14', location);

    final fvdEncoded = leaveEncodeFormIdValueData(formIdValue);
    log('销假数据已编码（${fvdEncoded.length} 字符）');

    // Step 7: Save
    onProgress?.call('正在提交销假表单…');
    final saveBody =
        'formId=$_cancelFormId'
        '&aprvAppId=$_cancelFormId'
        '&formData='
        '&version=$version'
        '&cdtnIdStr=$cdtnIdStr'
        '&ext='
        '&fidEnc=$_fidEnc'
        '&organizeData=${Uri.encodeQueryComponent('[{"organizeId":0,"organizeName":"","show":false,"type":0},{"organizeId":0,"organizeName":"","show":false,"type":1}]')}'
        '&roleData=${Uri.encodeQueryComponent(roleDataStr)}'
        '&uuid=$pageUuid'
        '&approveFlowUserList=${Uri.encodeQueryComponent(userListStr)}'
        '&state=$_state'
        '&userDeptJson=${Uri.encodeQueryComponent(userDeptJsonStr)}'
        '&comptMatchingJson=$comptEnc'
        '&processLeaveId=0'
        '&uniqueCondition=%5B%5D'
        '&submitVersion=$updatetime'
        '&isApprvDeleted=false'
        '&approveLaunchUserId='
        '&formIdValueData=${Uri.encodeQueryComponent(fvdEncoded)}'
        '&checkCode='
        '&oaUidEnc=${Uri.encodeQueryComponent(oaUidEnc)}';

    final saveResp = await _postForm(
      Uri.parse('$_baseUrl/data/approve/apps/forms/fore/user/save'),
      cookies,
      saveBody,
      referer: mobileApplyUrl,
      cancel: cancel,
    );
    return _parseSaveResult(saveResp, '销假', secretsMode: secretsMode, logs: logs);
  }

  Future<(String, Map<String, Object?>)> _loadCookieUserInfo(String cookies, {Future<void>? cancel}) async {
    final (oaUidEnc, oaCookie, _) = await _loadCookieUserInfoWithCookies(cookies, cancel: cancel);
    return (oaUidEnc, oaCookie);
  }

  Future<(String, Map<String, Object?>, String)> _loadCookieUserInfoWithCookies(String cookies, {Future<void>? cancel}) async {
    final resp = await _get(
      Uri.parse('$_baseUrl/data/common/cookie/userinfo'),
      cookies,
      referer: '$_baseUrl/',
      cancel: cancel,
    );
    final mergedCookies = leaveMergeCookies(cookies, resp.headers['set-cookie']);
    final json = _decodeJsonMap(resp, '校验 Cookie');
    if (json['success'] != true || json['data'] is! String) {
      throw const LeaveException(LeaveFailureCode.authExpired, 'Cookie 已失效或未登录超星 OA');
    }
    try {
      final info = leaveDecodeCookieUserInfo(json['data'] as String);
      final oaRaw = info['oaCookieUserInfo'];
      final oaCookie = oaRaw is Map ? oaRaw.cast<String, Object?>() : const <String, Object?>{};
      final oaUidEnc = oaCookie['oaUidEnc']?.toString() ?? '';
      return (oaUidEnc, oaCookie, mergedCookies);
    } on FormatException catch (error, stack) {
      campusLog('[Leave] action=decode_userinfo errorType=${error.runtimeType}\n$stack');
      throw const LeaveException(LeaveFailureCode.server, '用户信息解密失败');
    }
  }

  Future<Map<String, String>> _loadRequestUrlUserInfo(
    String cookies, {
    required String body,
    required String referer,
    Future<void>? cancel,
  }) async {
    final resp = await _postForm(
      Uri.parse('$_baseUrl/front/open/share/apps/forms/fore/events/requesturl'),
      cookies,
      body,
      referer: referer,
      cancel: cancel,
    );
    final json = _decodeJsonMap(resp, '获取学籍信息');
    final result = <String, String>{};
    if (json['success'] == true && json['data'] is List) {
      for (final item in json['data'] as List) {
        if (item is! Map) continue;
        final cid = item['cid']?.toString() ?? '';
        if (cid.isEmpty) continue;
        final val = item['val'];
        if (val is List) {
          result[cid] = val.isNotEmpty ? val.first?.toString() ?? '' : '';
        } else {
          result[cid] = val?.toString() ?? '';
        }
      }
    }
    return result;
  }

  Future<String> _callLinkField(
    String cookies, {
    required int uid,
    required String referer,
    required String version,
    required int currentFieldId,
    required int linkValueFieldId,
    required String linkValueFieldCompt,
    required bool secretsMode,
    Future<void>? cancel,
  }) async {
    final filters = {
      'model': 0,
      'filters': [
        {
          'id': 1,
          'compt': 'contact',
          'statusIds': '',
          'express': '===',
          'range': <Object>[],
          'format': '',
          'dynamicDateType': '',
          'val': [uid],
          'target': {
            'field': {'compt': '', 'innerIndex': 0, 'id': 1},
            'type': 0,
          },
          'currFormValueFieldId': currentFieldId,
        },
      ],
    };
    final params = {
      'formId': _linkFormId,
      'enc': _linkFormEnc,
      'linkFormValueFieldId': '$linkValueFieldId',
      'innerIndex': '0',
      'linkFormValueFieldCompt': linkValueFieldCompt,
      'valueFieldId': '$linkValueFieldId',
      'valueFieldCompt': linkValueFieldCompt,
      'filters': leaveEncryptLinkFilter(filters),
      'optionSortId': '-3',
      'optionSort': 'desc',
      'optionSortCompt': '',
      'valueNum': '1',
      'pageSize': '1',
      'currentFormId': _cancelFormId,
      'currentEnc': _cancelPageEnc,
      'currentFieldId': '$currentFieldId',
      'currentFormType': '1',
      'currentAprvId': _cancelFormId,
      'currentVersion': version,
    };
    final resp = await _postForm(
      Uri.parse('$_baseUrl/data/apps/forms/fore/forms/user/link/field/data'),
      cookies,
      _encodeQueryForm(params),
      referer: referer,
      cancel: cancel,
    );
    final json = _decodeJsonMap(resp, '查询关联字段');
    final data = json['data'];
    final detailVal = data is Map ? data['detailVal'] : null;
    if (json['success'] != true || detailVal is! String || detailVal.isEmpty) {
      throw LeaveException(LeaveFailureCode.server, secretsMode ? '未查到关联请假记录' : '关联字段查询失败');
    }
    final vals = leaveDecryptLinkResult(detailVal);
    if (vals.isEmpty || vals.first is! Map) {
      throw const LeaveException(LeaveFailureCode.server, '未查到可销假的请假单');
    }
    return (vals.first as Map)['val']?.toString() ?? '';
  }

  Future<Map<String, Object?>?> _resolvePhotoMetadata(
    String cookies, {
    required int uid,
    required String objectId,
    Future<void>? cancel,
  }) async {
    try {
      final query = _encodeQueryForm({'puid': '$uid', 'objectid': objectId});
      final resp = await _get(
        Uri.parse('$_panBaseUrl/api/objectid2DownloadUrl?$query'),
        cookies,
        origin: _panBaseUrl,
        referer: '$_panBaseUrl/',
        cancel: cancel,
      );
      final json = jsonDecode(utf8.decode(resp.bodyBytes, allowMalformed: true));
      final found = _findPhotoMetadata(json, objectId);
      if (found != null) return found;
    } catch (error, stack) {
      campusLog('[Leave] action=photo_meta_direct errorType=${error.runtimeType}\n$stack');
    }

    // 回退：云盘根目录列表
    try {
      final tokenResp = await _get(
        Uri.parse('$_panBaseUrl/api/token/uservalid'),
        cookies,
        origin: _panBaseUrl,
        referer: '$_panBaseUrl/',
        cancel: cancel,
      );
      final tokenJson = jsonDecode(utf8.decode(tokenResp.bodyBytes, allowMalformed: true));
      final panToken = tokenJson is Map ? _extractPanToken(tokenJson.cast<String, Object?>()) : '';
      if (panToken.isEmpty) return null;
      for (var page = 1; page <= 5; page++) {
        final query = _encodeQueryForm({
          'puid': '$uid',
          'fldid': '',
          'page': '$page',
          'size': '100',
          'addrec': '0',
          'showCollect': '1',
          '_token': panToken,
        });
        final resp = await _get(
          Uri.parse('$_panBaseUrl/api/getMyDirAndFiles?$query'),
          cookies,
          origin: _panBaseUrl,
          referer: '$_panBaseUrl/',
          cancel: cancel,
        );
        final listJson = jsonDecode(utf8.decode(resp.bodyBytes, allowMalformed: true));
        final found = _findPhotoMetadata(listJson, objectId);
        if (found != null) return found;
        final items = listJson is Map && listJson['data'] is List ? listJson['data'] as List : const <Object?>[];
        if (items.isEmpty) break;
      }
    } catch (error, stack) {
      campusLog('[Leave] action=photo_meta_list errorType=${error.runtimeType}\n$stack');
    }
    return null;
  }

  LeaveSubmitResult _parseSaveResult(
    http.Response resp,
    String label, {
    required bool secretsMode,
    required List<String> logs,
  }) {
    final text = utf8.decode(resp.bodyBytes, allowMalformed: true);
    logs.add('提交 HTTP ${resp.statusCode}');
    if (secretsMode) {
      logs.add('响应详情已隐藏（secrets_mode=1）');
    } else {
      final snippet = text.length > 500 ? '${text.substring(0, 500)}…' : text;
      logs.add('响应: $snippet');
    }
    if (text.contains('"success":true')) {
      final aprvIdMatch = RegExp(r'"aprvId":(\d+)').firstMatch(text);
      final aprvId = aprvIdMatch?.group(1);
      if (aprvId != null && !secretsMode) {
        logs.add('审批 ID: $aprvId');
      }
      return LeaveSubmitResult(
        success: true,
        message: '$label提交成功',
        aprvId: aprvId,
        logs: logs,
        httpStatus: resp.statusCode,
      );
    }
    if (text.contains('"success":false')) {
      return LeaveSubmitResult(
        success: false,
        message: '$label提交失败，请查看日志',
        logs: logs,
        httpStatus: resp.statusCode,
      );
    }
    return LeaveSubmitResult(
      success: false,
      message: '无法判断$label结果（HTTP ${resp.statusCode}）',
      logs: logs,
      httpStatus: resp.statusCode,
    );
  }
}

Map<String, Object?> _requireMap(Object? raw, String message) {
  if (raw is Map) return raw.cast<String, Object?>();
  throw LeaveException(LeaveFailureCode.server, message);
}

List<Object?> _requireList(Object? raw, String message) {
  if (raw is List) return raw;
  throw LeaveException(LeaveFailureCode.server, message);
}

String _extractPanToken(Map<String, Object?> json) {
  final direct = json['_token'] ?? json['token'];
  if (direct is String && direct.isNotEmpty) return direct;
  final data = json['data'];
  if (data is Map) {
    final nested = data['_token'] ?? data['token'];
    if (nested is String && nested.isNotEmpty) return nested;
  }
  return '';
}

Map<String, Object?>? _findContactIdentity(List<Object?> encData) {
  Map<String, Object?>? walk(Object? value) {
    if (value is Map) {
      final uidValue = value['puid'] ?? value['uid'];
      final nameValue = value['uname'] ?? value['userName'];
      if (uidValue != null && nameValue != null && '$uidValue'.isNotEmpty && '$nameValue'.isNotEmpty) {
        return {'puid': uidValue, 'uname': nameValue};
      }
      for (final child in value.values) {
        final found = walk(child);
        if (found != null) return found;
      }
    } else if (value is List) {
      for (final child in value) {
        final found = walk(child);
        if (found != null) return found;
      }
    }
    return null;
  }

  for (final item in encData) {
    if (item is Map && item['alias'] == 'xm') return walk(item);
  }
  return null;
}

(int, String) _resolveUidUname({
  required String cookies,
  required Map<String, Object?> oaCookie,
  required Map<String, Object?>? formContact,
  String? manualUid,
  String? manualName,
  required bool allowFallbackName,
}) {
  String firstNonEmpty(List<Object?> candidates) {
    for (final c in candidates) {
      final text = c?.toString().trim() ?? '';
      if (text.isNotEmpty) return text;
    }
    return '';
  }

  final uidRaw = firstNonEmpty([
    manualUid,
    leaveReadCookie(cookies, 'oa_uid'),
    leaveReadCookie(cookies, '_uid'),
    leaveReadCookie(cookies, 'UID'),
    oaCookie['oaUid'],
    oaCookie['puid'],
    oaCookie['uid'],
    formContact?['puid'],
  ]);
  final uid = int.tryParse(uidRaw);
  if (uid == null || uid <= 0) {
    throw const LeaveException(LeaveFailureCode.invalidInput, '无法获取用户 UID，请检查 Cookie 或填写兜底 UID');
  }
  var uname = firstNonEmpty([
    manualName,
    leaveReadCookie(cookies, 'oa_name'),
    leaveReadCookie(cookies, 'uname'),
    oaCookie['oaName'],
    oaCookie['name'],
    oaCookie['uname'],
    formContact?['uname'],
  ]);
  if (uname.isEmpty || uname == '姓名') {
    if (allowFallbackName) {
      uname = '姓名';
    } else {
      throw const LeaveException(LeaveFailureCode.invalidInput, '未获取到真实姓名，请在设置中填写兜底姓名');
    }
  }
  return (uid, uname);
}

Map<String, Object?>? _findPhotoMetadata(Object? value, String objectId) {
  if (value is Map) {
    final cid = (value['objectId'] ?? value['objectid'] ?? '').toString().toLowerCase();
    final name = value['name']?.toString() ?? '';
    if (cid == objectId && name.isNotEmpty) {
      return value.cast<String, Object?>();
    }
    for (final child in value.values) {
      final found = _findPhotoMetadata(child, objectId);
      if (found != null) return found;
    }
  } else if (value is List) {
    for (final child in value) {
      final found = _findPhotoMetadata(child, objectId);
      if (found != null) return found;
    }
  }
  return null;
}

List<Map<String, Object?>> _cloneFormUserData(List<Object?> encData) {
  final result = <Map<String, Object?>>[];
  for (final raw in encData) {
    if (raw is! Map) continue;
    final item = <String, Object?>{};
    for (final entry in raw.entries) {
      if (entry.key == 'fields' || entry.key == 'layoutRatio') continue;
      item['${entry.key}'] = _deepCopy(entry.value);
    }
    final newFields = <Map<String, Object?>>[];
    final rawFields = raw['fields'];
    if (rawFields is List) {
      for (final f in rawFields) {
        if (f is! Map) continue;
        final nf = (_deepCopy(f) as Map).cast<String, Object?>();
        final values = nf['values'];
        if (values is! List || values.isEmpty) {
          nf['values'] = [
            {'val': ''},
          ];
        }
        newFields.add(nf);
      }
    }
    item['fields'] = newFields;
    result.add(item);
  }
  return result;
}

Map<String, Map<String, Object?>> _buildFormIdValueMap(List<Object?> encData) {
  final map = <String, Map<String, Object?>>{};
  for (final raw in encData) {
    if (raw is! Map) continue;
    final fid = raw['id']?.toString() ?? '';
    if (fid.isEmpty) continue;
    final entry = <String, Object?>{};
    for (final key in const ['compt', 'groupValues', 'inDetailGroupIndex', 'id', 'hasAuthority', 'isShow']) {
      if (raw.containsKey(key)) {
        entry[key] = _deepCopy(raw[key]);
      }
    }
    entry.putIfAbsent('hasAuthority', () => true);
    entry.putIfAbsent('inDetailGroupIndex', () => -1);
    final gv = entry['groupValues'];
    if (gv is! List || gv.isEmpty) {
      entry['groupValues'] = [
        {
          'values': [
            [
              {'val': ''},
            ],
          ],
          'isShow': true,
        },
      ];
    }
    map[fid] = entry;
  }
  return map;
}

void _setListValue(List<Map<String, Object?>> container, int fid, Map<String, Object?> value) {
  final target = '$fid';
  for (final item in container) {
    if (item['id']?.toString() == target) {
      final fields = item['fields'];
      if (fields is List && fields.isNotEmpty && fields.first is Map) {
        (fields.first as Map<String, Object?>)['values'] = [value];
      }
      return;
    }
  }
}

void _setFvdVal(Map<String, Map<String, Object?>> map, String? fid, String val) {
  if (fid == null || !map.containsKey(fid)) return;
  final gv = map[fid]!['groupValues'];
  if (gv is List && gv.isNotEmpty && gv.first is Map) {
    final values = (gv.first as Map)['values'];
    if (values is List && values.isNotEmpty && values.first is List) {
      final row = values.first as List;
      if (row.isEmpty) {
        row.add({'val': val});
      } else if (row.first is Map) {
        (row.first as Map)['val'] = val;
      }
    }
  }
}

void _setFvdSlot(Map<String, Map<String, Object?>> map, String? fid, Map<String, Object?> slot) {
  if (fid == null || !map.containsKey(fid)) return;
  map[fid]!['groupValues'] = [
    {
      'values': [
        [slot],
      ],
      'isShow': true,
    },
  ];
}

Object? _deepCopy(Object? value) {
  if (value is Map) {
    return value.map((k, v) => MapEntry('$k', _deepCopy(v)));
  }
  if (value is List) {
    return [for (final item in value) _deepCopy(item)];
  }
  return value;
}
