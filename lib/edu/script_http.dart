import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:enough_convert/enough_convert.dart';
import 'package:http/http.dart' as http;
import 'package:synchronized/synchronized.dart';

import 'package:superxd/domain/campus_http.dart';
import 'package:superxd/domain/edu_adapter.dart';
import 'package:superxd/domain/edu_plugin.dart';
import 'package:superxd/domain/school_profile.dart';

const scriptBridgeLimit = 4 * 1024 * 1024;
Never scriptResourceLimit() => throw const EduAdapterException(
  EduFailure.failed,
  '教务插件超出运行限制',
  cause: 'RESOURCE_LIMIT',
);
Never scriptInvalidCall() => throw const EduAdapterException(
  EduFailure.failed,
  '教务插件运行失败',
  cause: 'SCRIPT_ERROR',
);

// 只存本次适配的来源 Cookie；清单只读能力只能取当前学校那一份。
class ScriptCookies {
  ScriptCookies({DateTime Function()? now}) : _now = now ?? DateTime.now;
  final DateTime Function() _now;
  final Map<String, Map<String, ({String value, DateTime? expires})>> _origins =
      {};
  void clear() => _origins.clear();
  void merge(String origin, String? raw) {
    if (raw == null) return;
    final jar = _origins.putIfAbsent(origin, () => {});
    for (final part in raw.split(RegExp(r',\s*(?=[^ ;,=]+=)'))) {
      final Cookie cookie;
      try {
        cookie = Cookie.fromSetCookieValue(part);
      } on FormatException {
        continue;
      }
      final expires = cookie.maxAge == null
          ? cookie.expires?.toUtc()
          : _now().toUtc().add(Duration(seconds: cookie.maxAge!));
      if (expires != null && !expires.isAfter(_now().toUtc())) {
        jar.remove(cookie.name);
      } else {
        jar[cookie.name] = (value: cookie.value, expires: expires);
      }
    }
  }

  Map<String, String> values(String origin) {
    final jar = _origins[origin];
    if (jar == null) return {};
    jar.removeWhere(
      (_, cookie) =>
          cookie.expires != null && !cookie.expires!.isAfter(_now().toUtc()),
    );
    return jar.map((name, cookie) => MapEntry(name, cookie.value));
  }

  Map<String, Object?> bridgeSnapshot(String origin) {
    values(origin);
    return {
      for (final entry in (_origins[origin] ?? {}).entries)
        entry.key: {
          'value': entry.value.value,
          'expires': entry.value.expires?.millisecondsSinceEpoch,
        },
    };
  }

  String? read(EduPluginManifest manifest, SchoolProfile school, String name) {
    if (!manifest.readCookies.contains(name)) scriptInvalidCall();
    return values(Uri.parse(school.origin).origin)[name];
  }

  Map<String, Object?> snapshot() => {
    for (final origin in _origins.keys)
      origin: {
        for (final item in _origins[origin]!.entries)
          item.key: {
            'value': item.value.value,
            'expires': item.value.expires?.toIso8601String(),
          },
      },
  };
  void restore(Object? value) {
    clear();
    if (value is! Map) throw const FormatException('cookie snapshot');
    for (final origin in value.entries) {
      if (origin.key is! String || origin.value is! Map) {
        throw const FormatException('cookie origin');
      }
      final jar = <String, ({String value, DateTime? expires})>{};
      for (final item in (origin.value as Map).entries) {
        if (item.key is! String ||
            item.value is! Map ||
            item.value['value'] is! String) {
          throw const FormatException('cookie entry');
        }
        final raw = item.value['expires'];
        final expires = raw == null
            ? null
            : DateTime.tryParse(raw as String)?.toUtc();
        if (raw != null && expires == null) {
          throw const FormatException('cookie expiry');
        }
        jar[item.key as String] = (
          value: item.value['value'] as String,
          expires: expires,
        );
      }
      _origins[origin.key as String] = jar;
    }
  }
}

class ScriptHttp {
  ScriptHttp({
    required this.manifest,
    required this.school,
    required this.cookies,
    http.Client? client,
    int Function()? elapsedMilliseconds,
    this.waitForPacing,
  }) : _http = CampusHttp('EduPlugin', client: client),
       _elapsed = elapsedMilliseconds;
  final EduPluginManifest manifest;
  final SchoolProfile school;
  final ScriptCookies cookies;
  final CampusHttp _http;
  final int Function()? _elapsed;
  final Future<void> Function(Duration)? waitForPacing;
  final _pacingLock = Lock();
  int get _now => _elapsed?.call() ?? _clock.elapsedMilliseconds;
  final Stopwatch _clock = Stopwatch()..start();
  final Map<EduPluginPacing, List<int>> _slots = {};
  Completer<void> _cancel = Completer<void>();
  var _epoch = 0;
  var _count = 0;
  var _closed = false;
  void beginMethod() {
    _count = 0;
    _cancel = Completer<void>();
  }

  void cancel() {
    _epoch++;
    if (!_cancel.isCompleted) _cancel.complete();
  }

  void close() {
    _closed = true;
    cancel();
    _http.close();
  }

  Future<Map<String, Object?>> request(Map<String, Object?> options) async {
    if (_closed || _cancel.isCompleted) scriptInvalidCall();
    if (++_count > 32) scriptResourceLimit();
    if (options.keys.any(
      (key) => !{
        'url',
        'method',
        'purpose',
        'headers',
        'body',
        'charset',
        'responseType',
        'timeoutMs',
        'maxBytes',
      }.contains(key),
    )) {
      scriptInvalidCall();
    }
    final url = options['url'];
    if (url is! String) scriptInvalidCall();
    final Uri uri;
    try {
      uri = Uri.parse(url.startsWith('/') ? '${school.origin}$url' : url)
          .normalizePath();
    } on FormatException {
      scriptInvalidCall();
    }
    if (!{'http', 'https'}.contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment) {
      scriptInvalidCall();
    }
    final method = options['method'];
    final purpose = options['purpose'];
    final allowed = manifest.network.any((rule) {
      final source = Uri.parse(
        rule.origin == r'$school' ? school.origin : rule.origin,
      );
      return uri.origin == source.origin &&
          (source.path.isEmpty ||
              uri.path == source.path ||
              uri.path.startsWith('${source.path}/')) &&
          uri.path.startsWith(rule.pathPrefix) &&
          rule.methods.contains(method) &&
          rule.purposes.contains(purpose);
    });
    if (!allowed) scriptInvalidCall();
    if (RegExp(r'%2f|%5c|%00|%25', caseSensitive: false).hasMatch(uri.path) ||
        uri.path.contains('\\')) {
      scriptInvalidCall();
    }
    final headers = <String, String>{
      'User-Agent': manifest.userAgent ?? 'SuperXD',
    };
    if (options['headers'] case final supplied?) {
      if (supplied is! Map) scriptInvalidCall();
      for (final item in supplied.entries) {
        if (item.key is! String || item.value is! String) scriptInvalidCall();
        final key = item.key as String, value = item.value as String;
        if ({
              'cookie',
              'host',
              'content-length',
              'transfer-encoding',
              'connection',
            }.contains(key.toLowerCase()) ||
            !RegExp(r"^[!#$%&'*+.^_`|~0-9A-Za-z-]+$").hasMatch(key) ||
            value.contains(RegExp(r'[\r\n]'))) {
          scriptInvalidCall();
        }
        headers[key] = value;
      }
    }
    final body = options['body'];
    String? encoded;
    if (body is String) {
      encoded = body;
    } else if (body != null) {
      if (body is! Map ||
          body.keys.any((key) => !{'form', 'charset'}.contains(key)) ||
          body['form'] is! Map) {
        scriptInvalidCall();
      }
      final charset = body['charset'] ?? 'utf-8';
      final parts = <String>[];
      for (final item in (body['form'] as Map).entries) {
        if (item.key is! String || item.value is! String) scriptInvalidCall();
        parts.add(
          '${scriptUrlEncode(item.key as String, charset)}=${scriptUrlEncode(item.value as String, charset)}',
        );
      }
      encoded = parts.join('&');
      headers['Content-Type'] =
          'application/x-www-form-urlencoded; charset=$charset';
    }
    if (encoded != null && utf8.encode(encoded).length > scriptBridgeLimit) {
      scriptResourceLimit();
    }
    final responseType = options['responseType'] ?? 'text';
    if (responseType != 'text' && responseType != 'base64') scriptInvalidCall();
    final charset = options['charset'] ?? manifest.charset;
    if (!{'auto', 'utf-8', 'gbk'}.contains(charset)) scriptInvalidCall();
    final timeout = _smaller(options, 'timeoutMs', 25000),
        limit = _smaller(options, 'maxBytes', scriptBridgeLimit);
    final epoch = _epoch;
    final cancelled = _cancel.future;
    final rules = manifest.pacing
        .where((rule) => rule.pathPrefixes.any(uri.path.startsWith))
        .toList();
    // One atomic reservation across all matching quotas. Count at actual send,
    // so cancellation neither consumes slots nor leaves queues in later methods.
    if (rules.isNotEmpty) {
      await _pacingLock.synchronized(() async {
        while (true) {
          if (epoch != _epoch) scriptInvalidCall();
          final now = _now;
          var delay = 0;
          for (final rule in rules) {
            final slots = _slots.putIfAbsent(rule, () => [])
              ..removeWhere((slot) => slot <= now - rule.windowMs);
            if (slots.length >= rule.max) {
              final wait = slots.first + rule.windowMs - now;
              if (wait > delay) delay = wait;
            }
          }
          if (delay == 0) {
            for (final rule in rules) {
              _slots[rule]!.add(now);
            }
            break;
          }
          await Future.any([
            (waitForPacing ?? Future<void>.delayed)(
              Duration(milliseconds: delay),
            ),
            cancelled,
          ]);
        }
      });
    }
    if (epoch != _epoch) scriptInvalidCall();
    final jar = cookies.values(uri.origin);
    if (jar.isNotEmpty) {
      headers['Cookie'] = jar.entries
          .map((item) => '${item.key}=${item.value}')
          .join('; ');
    }
    try {
      final response = await _http.send(
        method as String,
        uri,
        timeout: Duration(milliseconds: timeout),
        idleTimeout: const Duration(seconds: 10),
        limit: limit,
        headers: headers,
        body: encoded,
        followRedirects: false,
        cancel: _cancel.future,
      );
      if (epoch != _epoch) scriptInvalidCall();
      cookies.merge(uri.origin, response.headers['set-cookie']);
      final result = <String, Object?>{
        'status': response.statusCode,
        'url': uri.toString(),
        'headers': {
          for (final item in response.headers.entries)
            if (item.key.toLowerCase() != 'set-cookie')
              item.key.toLowerCase(): item.value,
        },
      };
      if (response.statusCode >= 300 &&
          response.statusCode < 400 &&
          response.headers['location'] != null) {
        result['location'] = uri
            .resolve(response.headers['location']!)
            .toString();
      }
      if (responseType == 'base64') {
        result['base64'] = base64Encode(response.bodyBytes);
      } else {
        result['text'] = scriptDecode(
          response.bodyBytes,
          charset,
          contentType: response.headers['content-type'],
        );
      }
      if (utf8.encode(jsonEncode(result)).length > scriptBridgeLimit) {
        scriptResourceLimit();
      }
      return result;
    } on TimeoutException {
      throw const EduAdapterException(EduFailure.networkTimeout, '教务请求超时');
    } on CampusHttpTooLarge {
      scriptResourceLimit();
    } on http.ClientException {
      throw const EduAdapterException(EduFailure.networkFailed, '无法连接教务');
    } on SocketException {
      throw const EduAdapterException(EduFailure.networkFailed, '无法连接教务');
    } on HandshakeException {
      throw const EduAdapterException(EduFailure.networkFailed, '无法连接教务');
    } on HttpException {
      throw const EduAdapterException(EduFailure.networkFailed, '无法连接教务');
    }
  }

  int _smaller(Map<String, Object?> options, String key, int upper) {
    if (!options.containsKey(key)) return upper;
    final value = options[key];
    if (value is! int || value < 1 || value >= upper) scriptInvalidCall();
    return value;
  }
}

List<int> scriptEncode(String text, Object? charset) => switch (charset) {
  'utf-8' => utf8.encode(text),
  'gbk' => gbk.encode(text),
  _ => scriptInvalidCall(),
};
String scriptDecode(List<int> bytes, Object? charset, {String? contentType}) {
  if (charset == 'gbk') return gbk.decode(bytes);
  if (charset == 'utf-8') return utf8.decode(bytes);
  if (charset != 'auto') scriptInvalidCall();
  final head = latin1.decode(bytes.take(1000).toList());
  final declared =
      RegExp(
        r'''charset\s*=\s*["']?([\w-]+)''',
        caseSensitive: false,
      ).firstMatch('${contentType ?? ''} $head')?.group(1)?.toLowerCase() ??
      '';
  if (declared.contains('gb')) return gbk.decode(bytes);
  try {
    return utf8.decode(bytes);
  } on FormatException {
    return gbk.decode(bytes);
  }
}

String scriptUrlEncode(String text, Object? charset) =>
    scriptEncode(text, charset).map((byte) {
      if ((byte >= 65 && byte <= 90) ||
          (byte >= 97 && byte <= 122) ||
          (byte >= 48 && byte <= 57) ||
          [45, 46, 95, 126].contains(byte)) {
        return String.fromCharCode(byte);
      }
      return '%${byte.toRadixString(16).padLeft(2, '0').toUpperCase()}';
    }).join();
