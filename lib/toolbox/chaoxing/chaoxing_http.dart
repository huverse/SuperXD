import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'package:superxd/domain/campus_http.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_device.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_models.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_crypto.dart';

// 学习通 Android 客户端的 User-Agent，接口按这个身份分发响应。
const chaoxingUserAgent =
    'Dalvik/2.1.0 (Linux; U; Android 12; SM-N9006 Build/8aba9e4.0) '
    '(schild:2d97f7b9439f21333c946878fc4d6ccb) (device:SM-N9006) Language/zh_CN '
    'com.chaoxing.mobile/ChaoXingStudy_3_6.7.5_android_phone_10941_314 (@Kalimdor)_68f184fd763546c1a04ab3a09b3deebb';

// 模拟的客户端：有的学校用的是定制版学习通（例如学在西电），课程列表只在对应客户端的身份下才对得上。
// 包名用于设备信息（读本机该客户端的版本与签名、报 app_name），UA 用于每个请求。
class ChaoxingClientProfile {
  const ChaoxingClientProfile({required this.id, required this.label, required this.userAgent, required this.packageName});
  final String id;
  final String label;
  final String userAgent;
  final String packageName;

  static const chaoxing = ChaoxingClientProfile(id: 'chaoxing', label: '学习通', userAgent: chaoxingUserAgent, packageName: 'com.chaoxing.mobile');

  static const xuezaixidian = ChaoxingClientProfile(
    id: 'xuezaixidian',
    label: '学在西电',
    userAgent:
        'Mozilla/5.0 (Linux; Android 16; 23113RKC6C Build/BP2A.250605.031.A3; wv) AppleWebKit/537.36 (KHTML, like Gecko) '
        'Version/4.0 Chrome/147.0.7727.137 Mobile Safari/537.36 (schild:be536573b69ec1ae359e359d11f7f3e3) (device:23113RKC6C) '
        'Language/zh_CN com.chaoxing.mobile.xuezaixidian/ChaoXingStudy_1000149_6.3.7_android_phone_6005_249 '
        '(@Kalimdor)_f8777230ca1e45b2831ec7e36a9da1ea',
    packageName: 'com.chaoxing.mobile.xuezaixidian',
  );

  // [人工决策-2026-12-24 17:20:00] 华理在线沿用账号自己的标识和机型。
  static const _hualiProduct = '1000199_${chaoxingHualiVersion}_android_phone_${chaoxingHualiVersionCode}_81';
  static const hualionline = ChaoxingClientProfile(
    id: 'hualionline',
    label: '华理在线',
    userAgent: 'Dalvik/2.1.0 (Linux; U; Android 12; SM-N9006) (device:SM-N9006) '
        'Language/zh_CN $chaoxingHualiPackage/ChaoXingStudy_$_hualiProduct',
    packageName: chaoxingHualiPackage,
  );

  String forDevice(String uniqueId, String model) {
    if (uniqueId.isEmpty || model.isEmpty) return userAgent;
    if (id == customId) {
      return userAgent.replaceAll(RegExp(r'\(device:[^)]*\)'), '(device:$model)').replaceAllMapped(
        RegExp(r'(Android [^;)]*;\s*)[^;)]+?(\s+Build/)'), (match) => '${match[1]}$model${match[2]}');
    }
    final product = switch (id) {
      'xuezaixidian' => '1000149_6.3.7_android_phone_6005_249',
      'hualionline' => _hualiProduct,
      _ => '3_6.7.5_android_phone_10941_314',
    };
    final core = '(device:$model) Language/zh_CN $packageName/ChaoXingStudy_$product (@Kalimdor)_$uniqueId';
    final signature = chaoxingMd5('(schild:${r'ipL$TkeiEmfy1gTXb2XHrdLN0a@7c^vu'}) $core');
    return 'Dalvik/2.1.0 (Linux; U; Android 12; $model) (schild:$signature) $core';
  }

  static const presets = [chaoxing, xuezaixidian, hualionline];
  static const customId = 'custom';

  // 自定义 UA 只能是可打印 ASCII（请求头的限制）；包名可空，空时按学习通的包名算。
  static String? userAgentProblem(String value) {
    final text = value.trim();
    if (text.isEmpty) return '请填写 UserAgent';
    if (text.codeUnits.any((unit) => unit < 0x20 || unit > 0x7e)) return 'UserAgent 只能包含可打印的英文字符';
    return null;
  }

  factory ChaoxingClientProfile.custom({required String userAgent, String packageName = ''}) => ChaoxingClientProfile(
    id: customId,
    label: '自定义',
    userAgent: userAgent.trim(),
    packageName: packageName.trim().isEmpty ? chaoxing.packageName : packageName.trim(),
  );
}

class ChaoxingResponse {
  const ChaoxingResponse(this.statusCode, this.bytes);
  final int statusCode;
  final Uint8List bytes;

  // 验证码底图这类响应要原始字节，其余按 UTF-8 文本读。
  String get body => utf8.decode(bytes, allowMalformed: true);
}

typedef _StoredCookie = ({String value, DateTime? expires});
typedef _CookieChange = ({String name, _StoredCookie? cookie, String? domain});

// 兼容原有按名查询的接口，保存时按原顺序逐条处理，避免同名的域和站点 Cookie 互相覆盖。
class _ParsedCookies extends UnmodifiableMapView<String, String?> {
  _ParsedCookies(this.changes) : super({for (final change in changes) change.name: change.cookie?.value});
  final List<_CookieChange> changes;
}

// [人工决策-2026-12-24 17:20:00] 只有明确发给 chaoxing.com 的域 Cookie 才跨站点共享。
// passport2 与 sso 的站点会话仅在各自站点生效，签到新线路与原站视为同一站点。
class ChaoxingCookieJar {
  ChaoxingCookieJar({Map<String, String>? session, DateTime Function()? now}) : _now = now ?? DateTime.now {
    if (session != null) restore(session);
  }

  final DateTime Function() _now;
  final _chaoxing = <String, _StoredCookie>{};
  final _hosts = <String, Map<String, _StoredCookie>>{};
  static const _protectedSessionKeys = {'UID', '_uid', '_d', 'vc3', 'uf', 'fid', 'lv', '_inke'};
  static final _name = RegExp(r"^[!#$%&'*+.^_`|~0-9A-Za-z-]+$");
  static final _invalidValue = RegExp(r'[;\x00-\x1f\x7f]');

  static bool _isChaoxing(String host) => host == 'chaoxing.com' || host.endsWith('.chaoxing.com');
  static String _host(String host) => host == 'data-xxt.aichaoxing.com' ? 'mobilelearn.chaoxing.com' : host;

  Map<String, String> get session {
    _purge(_chaoxing, _now());
    return Map.unmodifiable(_chaoxing.map((key, cookie) => MapEntry(key, cookie.value)));
  }

  // 安全存储仍用字符串映射。冒号不能出现在 Cookie 名里，单独记录共享范围与绝对过期时间。
  Map<String, String> get snapshot => {
    ...session,
    for (final entry in _chaoxing.entries) ':${entry.key}': entry.value.expires?.toUtc().toIso8601String() ?? '',
  };

  void restore(Map<String, String> session) {
    _hosts.clear();
    _chaoxing.clear();
    final now = _now();
    // 旧快照没有范围标记，只保留已知身份字段，不能把旧 JSESSIONID 或 route 恢复成域 Cookie。
    final legacy = !session.keys.any((key) => key.startsWith(':'));
    for (final entry in session.entries) {
      final name = entry.key;
      if (!_name.hasMatch(name) || _invalidValue.hasMatch(entry.value)) continue;
      final expiry = session[':$name'];
      if (expiry == null && !(legacy && _protectedSessionKeys.contains(name))) continue;
      DateTime? expires;
      if (expiry != null && expiry.isNotEmpty) {
        expires = DateTime.tryParse(expiry);
        if (expires == null || !expires.isAfter(now)) continue;
      }
      _chaoxing[name] = (value: entry.value, expires: expires);
      _evictCookies(_chaoxing, protected: _protectedSessionKeys);
    }
  }

  String? operator [](String name) {
    _purge(_chaoxing, _now());
    return _chaoxing[name]?.value;
  }

  void set(String name, String value) {
    _saveDomain(name, (value: value, expires: _chaoxing[name]?.expires));
  }

  static void _purge(Map<String, _StoredCookie> target, DateTime now) {
    target.removeWhere((_, cookie) => cookie.expires?.isAfter(now) == false);
  }

  static void _evictCookies(Map<String, _StoredCookie> target, {Set<String> protected = const {}}) {
    while (target.length > 64) {
      final candidate = target.keys.where((key) => !protected.contains(key)).firstOrNull ?? target.keys.first;
      target.remove(candidate);
    }
  }

  void _saveDomain(String name, _StoredCookie? cookie) {
    for (final entry in _hosts.entries) {
      if (_isChaoxing(entry.key)) entry.value.remove(name);
    }
    _chaoxing.remove(name);
    if (cookie != null) _chaoxing[name] = cookie;
    _evictCookies(_chaoxing, protected: _protectedSessionKeys);
  }

  void save(Uri url, Map<String, String?> cookies) {
    if (cookies.isEmpty) return;
    final host = _host(url.host);
    final login = host == 'passport2.chaoxing.com' && url.path == '/fanyalogin';
    // 旧调用方直接给登录接口传入已知身份字段。网络响应始终以实际 Domain 为准。
    final identity = login || (_isChaoxing(host) && url.path == '/apis/login/userLogin4Uname.do');
    final changes = cookies is _ParsedCookies ? cookies.changes : [
      for (final entry in cookies.entries)
        (
          name: entry.key,
          cookie: entry.value == null ? null : (value: entry.value!, expires: null),
          domain: identity && _protectedSessionKeys.contains(entry.key) ? 'chaoxing.com' : null,
        ),
    ];
    if (login) {
      _chaoxing.clear();
      _hosts.removeWhere((key, _) => _isChaoxing(key));
    }
    for (final change in changes) {
      final domain = change.domain;
      if (domain != null && host != domain && !host.endsWith('.$domain')) continue;
      if (domain == 'chaoxing.com') {
        _saveDomain(change.name, change.cookie);
        continue;
      }
      final saved = _hosts.remove(host) ?? <String, _StoredCookie>{};
      saved.remove(change.name);
      if (change.cookie case final cookie?) saved[change.name] = cookie;
      if (saved.isNotEmpty) {
        if (_hosts.length >= 32) _hosts.remove(_hosts.keys.first);
        _hosts[host] = saved;
        _evictCookies(saved);
      }
    }
  }

  Map<String, String> load(Uri url) {
    final host = _host(url.host);
    final now = _now();
    _purge(_chaoxing, now);
    final local = _hosts[host];
    if (local != null) _purge(local, now);
    return {
      if (_isChaoxing(host)) for (final entry in _chaoxing.entries) entry.key: entry.value.value,
      if (local != null) for (final entry in local.entries) entry.key: entry.value.value,
    };
  }

  static Map<String, String?> parseSetCookie(List<String> headers, {DateTime? now}) {
    final current = (now ?? DateTime.now()).toUtc();
    final changes = <_CookieChange>[];
    for (final header in headers) {
      final segments = header.split(';');
      final pair = segments.first;
      final index = pair.indexOf('=');
      if (index <= 0) continue;
      final name = pair.substring(0, index).trim();
      final value = pair.substring(index + 1).trim();
      if (!_name.hasMatch(name) || _invalidValue.hasMatch(value)) continue;
      String? domain;
      int? maxAge;
      DateTime? expires;
      for (final attr in segments.skip(1)) {
        final eq = attr.indexOf('=');
        if (eq <= 0) continue;
        final key = attr.substring(0, eq).trim().toLowerCase();
        final raw = attr.substring(eq + 1).trim();
        if (key == 'domain') {
          if (raw.isNotEmpty) domain = _host(raw.toLowerCase().replaceFirst(RegExp(r'^\.'), ''));
        } else if (key == 'max-age') {
          maxAge = int.tryParse(raw, radix: 10) ?? maxAge;
        } else if (key == 'expires') {
          try {
            expires = HttpDate.parse(raw).toUtc();
          } on Object {
            try {
              expires = Cookie.fromSetCookieValue('k=v; Expires=$raw').expires?.toUtc();
            } on Object {
              // 不合法的 Expires 忽略，不丢弃其余有效属性。
            }
          }
        }
      }
      // Max-Age 优先，读完所有属性后再计算，不能因遇到它而跳过后面的 Domain。
      if (maxAge != null) {
        final seconds = maxAge.clamp(0, DateTime.utc(9999, 12, 31, 23, 59, 59).difference(current).inSeconds);
        expires = current.add(Duration(seconds: seconds));
      }
      changes.add((
        name: name,
        cookie: expires != null && !expires.isAfter(current) ? null : (value: value, expires: expires),
        domain: domain,
      ));
    }
    return _ParsedCookies(changes);
  }
}

class ChaoxingHttp {
  ChaoxingHttp({
    http.Client? client,
    ChaoxingCookieJar? cookies,
    this.timeout = const Duration(seconds: 15),
    this.profile = ChaoxingClientProfile.chaoxing,
    this.routeSignRequests = true,
  }) : _http = CampusHttp('chaoxing', client: client),
       cookies = cookies ?? ChaoxingCookieJar();

  static const payloadLimit = 1024 * 1024;

  final CampusHttp _http;
  final bool routeSignRequests;
  String uniqueId = '';
  String deviceModel = '';
  final ChaoxingCookieJar cookies;
  final Duration timeout;
  bool _closed = false;

  // 模拟的客户端在设置里可换，换了之后已开着的会话也跟着换。
  ChaoxingClientProfile profile;

  Future<ChaoxingResponse> get(
    Uri uri, {
    Duration? timeout,
    Map<String, String>? headers,
    String? Function(String)? errorMessage,
  }) => _send('GET', uri, headers: headers, timeout: timeout, errorMessage: errorMessage);

  // payloadLimit 放宽响应上限：人脸照片原图预览这类大文件不受默认 1MB 约束。
  Future<Uint8List> getBytes(Uri uri, {Duration? timeout, int? payloadLimit}) async =>
      (await _send('GET', uri, timeout: timeout, payloadLimit: payloadLimit)).bytes;

  // forbiddenExpired：这个接口回 403 说明会话被学习通拒了（不是服务端出错），按会话过期报，交给自动重登。
  Future<ChaoxingResponse> postForm(
    Uri uri,
    String body, {
    String contentType = 'application/x-www-form-urlencoded; charset=UTF-8',
    Map<String, String>? headers,
    Duration? timeout,
    String? Function(String)? errorMessage,
    bool forbiddenExpired = false,
  }) => _send(
    'POST',
    uri,
    body: body,
    contentType: contentType,
    headers: headers,
    timeout: timeout,
    errorMessage: errorMessage,
    forbiddenExpired: forbiddenExpired,
  );

  Future<ChaoxingResponse> postMultipart(
    Uri uri, {
    required Map<String, String> fields,
    required String filename,
    required List<int> bytes,
    required String contentType,
    Duration? timeout,
  }) => _send(
    'POST',
    uri,
    multipart: (fields: fields, files: [http.MultipartFile.fromBytes('file', bytes, filename: filename, contentType: http.MediaType.parse(contentType))]),
    timeout: timeout,
  );

  // 超时管整个请求（连接、发送与读完响应体）：到点直接中断连接，慢速滴流的响应也拖不过上限（共用内核 CampusHttp）。
  Future<ChaoxingResponse> _send(
    String method,
    Uri uri, {
    String? body,
    String? contentType,
    Map<String, String>? headers,
    ({Map<String, String> fields, List<http.MultipartFile> files})? multipart,
    Duration? timeout,
    int? payloadLimit,
    String? Function(String)? errorMessage,
    bool forbiddenExpired = false,
  }) async {
    final limit = payloadLimit ?? ChaoxingHttp.payloadLimit;
    try {
      Future<http.Response> send(Uri destination, Duration remaining, {bool routed = false}) {
        // 回退原站时，首发携带的 Cookie 可能已过期或被并发请求更新。
        final loaded = cookies.load(uri);
        return _http.send(
          method,
          destination,
          timeout: remaining,
          limit: limit,
          headers: {
            if (body != null && contentType != null) 'Content-Type': contentType,
            'User-Agent': profile.forDevice(uniqueId, deviceModel),
            if (routed) 'Host': 'mobilelearn.chaoxing.com',
            'Accept': '*/*',
            ...?headers,
            if (loaded.isNotEmpty) 'Cookie': loaded.entries.map((entry) => '${entry.key}=${entry.value}').join('; '),
          },
          body: body,
          multipart: multipart,
        );
      }

      // [人工决策-2026-12-01 21:45:28] 同步新线路，保留原 Host/Cookie/Referer；总超时不翻倍。
      // 提交结果未知时绝不重发：只有只读 GET 的网络失败、或明确 404 才回原站一次。
      final budget = timeout ?? this.timeout;
      final watch = Stopwatch()..start();
      final routed = routeSignRequests && uri.host == 'mobilelearn.chaoxing.com';
      var fallback = false;
      http.Response? response;
      try {
        response = await send(routed ? uri.replace(host: 'data-xxt.aichaoxing.com') : uri, budget, routed: routed);
        fallback = routed && response.statusCode == 404;
      } catch (error) {
        if (_closed) rethrow;
        final readOnly = method == 'GET' && !uri.path.endsWith('/stuSignajax');
        fallback = routed && readOnly && (error is SocketException || error is http.ClientException || error is TlsException || error is TimeoutException);
        if (!fallback) rethrow;
      }
      if (fallback) {
        final remaining = budget - watch.elapsed;
        if (remaining <= Duration.zero) throw TimeoutException('request deadline');
        response = await send(uri, remaining);
      }
      final received = response!;
      cookies.save(uri, ChaoxingCookieJar.parseSetCookie(received.headersSplitValues['set-cookie'] ?? const [], now: cookies._now()));
      if (received.statusCode >= 400) {
        campusLog('[Chaoxing] action=http errorType=status path=${uri.path} status=${received.statusCode}');
        if (forbiddenExpired && received.statusCode == 403) {
          throw const ChaoxingFailure(ChaoxingFailureCode.sessionExpired, chaoxingSessionExpiredMessage);
        }
        final message = errorMessage?.call(utf8.decode(received.bodyBytes, allowMalformed: true));
        throw ChaoxingFailure(ChaoxingFailureCode.server, message ?? '学习通返回错误码 ${received.statusCode}');
      }
      return ChaoxingResponse(received.statusCode, received.bodyBytes);
    } on ChaoxingFailure {
      rethrow;
    } on CampusHttpTooLarge {
      campusLog('[Chaoxing] action=http errorType=too_large path=${uri.path} limit=$limit');
      throw const ChaoxingFailure(ChaoxingFailureCode.invalidResponse, '响应过大，已停止读取');
    } on TimeoutException catch (error, stack) {
      _log(uri, 'timeout', error, stack);
      throw const ChaoxingFailure(ChaoxingFailureCode.timeout, '请求超时，请稍后重试');
    } on SocketException catch (error, stack) {
      _log(uri, 'network', error, stack);
      throw const ChaoxingFailure(ChaoxingFailureCode.network, '网络连接失败，请检查网络');
    } on TlsException catch (error, stack) {
      // TLS 握手中断（代理、网络劫持或断网时会出现）也是网络问题；http 包不替它转成 ClientException，以前落成兜底文案。
      _log(uri, 'tls', error, stack);
      throw const ChaoxingFailure(ChaoxingFailureCode.network, '网络连接失败，请检查网络');
    } on http.ClientException catch (error, stack) {
      _log(uri, 'network', error, stack);
      throw const ChaoxingFailure(ChaoxingFailureCode.network, '网络请求未完成，请稍后重试');
    }
  }

  // 只记路径不记查询串：签到参数里有 enc 与坐标；关闭客户端主动中断的在途请求不再刷堆栈日志（避免退出页面时并发活动请求集中格式化堆栈阻塞 UI 线程）。
  void _log(Uri uri, String errorType, Object error, StackTrace stack) {
    if (_closed) return;
    campusLog('[Chaoxing] action=http errorType=$errorType path=${uri.path}\n$stack');
  }

  void close() {
    _closed = true;
    _http.close();
  }
}

// 表单体按标准表单编码：登录的密文里有 + 与 =，签到活动的 ext 是 JSON，都要编码后再拼。
String chaoxingFormBody(Map<String, String> fields) =>
    fields.entries.map((entry) => '${Uri.encodeQueryComponent(entry.key)}=${Uri.encodeQueryComponent(entry.value)}').join('&');

// 学习通改版时最先坏在这里：认不出的格式记一行（只记类型与长度，不记响应内容），排障能定位到哪类接口变了。
Map<String, Object?> chaoxingJson(String body) {
  try {
    final decoded = jsonDecode(body);
    if (decoded is Map) return decoded.cast<String, Object?>();
    campusLog('[Chaoxing] action=json errorType=not_object type=${decoded.runtimeType}');
  } on FormatException catch (error) {
    campusLog('[Chaoxing] action=json errorType=${error.runtimeType} length=${body.length}');
  }
  throw const ChaoxingFailure(ChaoxingFailureCode.invalidResponse, _unknownFormat);
}

// 没有 data 时多记学习通的 result（数字）与顶层字段名，分得清是改版、限流还是这个班没数据（11-09 日志里上课轮询反复报 no_data，
// 只有 type=Null 看不出原因）；不记 msg 这类文字内容。
Map<String, Object?> chaoxingData(String body) {
  final json = chaoxingJson(body);
  final data = json['data'];
  if (data is Map) return data.cast<String, Object?>();
  final result = json['result'];
  campusLog(
    '[Chaoxing] action=json errorType=no_data type=${data.runtimeType} result=${result is num ? result : result.runtimeType} keys=${(json.keys.toList()..sort()).take(12).join(',')}',
  );
  throw const ChaoxingFailure(ChaoxingFailureCode.invalidResponse, _unknownFormat);
}

const _unknownFormat = '学习通返回了未知格式';

int chaoxingInt(Object? value, {int fallback = 0}) => value is num ? value.toInt() : int.tryParse('$value') ?? fallback;

double? chaoxingDouble(Object? value) => value is num ? value.toDouble() : double.tryParse('${value ?? ''}');

String chaoxingString(Object? value, {String fallback = ''}) => value == null ? fallback : '$value';
