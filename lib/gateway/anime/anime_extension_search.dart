import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:superxd/domain/anime_kazumi_rule.dart';
import 'package:superxd/domain/anime_media_resolve.dart';
import 'package:superxd/domain/anime_rule_origins.dart';
import 'package:superxd/gateway/anime/anime_extension_service.dart';
import 'package:superxd/gateway/anime/anime_gateway_http.dart';
import 'package:superxd/gateway/anime/anime_script_arbiter.dart';
import 'package:superxd/gateway/anime/anime_source_router.dart';
import 'package:superxd/local/anime_plugin_package.dart';

const _denied = AnimeGatewayException(AnimeGatewayError.denied);
const _cancelled = AnimeGatewayException(AnimeGatewayError.cancelled);
const _invalid = AnimeGatewayException(AnimeGatewayError.invalidResponse);
const _badInput = AnimeGatewayException(AnimeGatewayError.invalidInput);
const _verification = AnimeRuleSearchResult([], [
  AnimeRuleTrace('captcha', 1, '需要手动验证'),
], captchaDetected: true);

/// [人工决策-2026-12-23 19:05:06] 两轨使用同一搜索接口。回调仅保留来源标识，
/// 每次调度或单源重试时重新检查启用状态。变更立即中止旧授权下的请求。
final class AnimeExtensionSearch {
  AnimeExtensionSearch({
    required this._service,
    required AnimeBeforeRequest onBeforeRequest,
    required AnimeRequestWindow window,
    http.Client Function()? createClient,
  }) : _window = window,
       _createClient = createClient,
       _guard = onBeforeRequest {
    _changes = _service.changes.listen((id) {
      _challenges.removeWhere((key) => key == id);
      _redirects.removeWhere((key) => key == id);
    });
    _scripts = AnimeScriptArbiter(
      sourceHeaders: cookieJar.headersFor,
      onChallenge: _rememberChallenge,
      client: createClient?.call(),
      onBeforeRequest: onBeforeRequest,
      window: window,
    );
  }

  final AnimeExtensionService _service;
  final AnimeRequestWindow _window;
  final AnimeBeforeRequest _guard;
  final http.Client Function()? _createClient;
  late final AnimeScriptArbiter _scripts;
  late final StreamSubscription<String> _changes;
  AnimeSourceCookieJar get cookieJar => _service.cookieJar;
  late final _challenges = AnimeTtlCache<String, Uri>(
    capacity: 256,
    ttl: const Duration(minutes: 15),
    maxWeight: 512 << 10,
    now: _window.nowUtc,
  );
  final _redirects = AnimeTtlCache<String, String>(
    capacity: 256,
    ttl: const Duration(hours: 1),
    maxWeight: 128 << 10,
  );
  final _pending = <Completer<void>, Completer<void>>{};
  bool _closed = false;

  void _rememberChallenge(String id, Uri url) {
    if (!_closed && animePublicHttp(url)) {
      // 冷却中界面不显示验证按钮，保留时间从冷却结束起算。
      _challenges.put(id, url, weight: url.toString().length, retainFrom: _window.cooldownUntil(url));
    }
  }

  /// [人工决策-2026-12-24 17:20:00] 必须由用户点击，且只访问最近实际返回验证页的地址。
  /// 地址、Cookie 和 UA 都不进脚本、UI 状态、数据库或日志。
  Future<bool> verifySource(
    String id,
    AnimeMediaResolvePort bridge, {
    required Future<void> cancel,
    void Function()? onBackground,
  }) => _withSource(id, cancel, (installed, stop) async {
    final url = _challenges.get(id);
    if (url == null || !bridge.isSupported) throw _denied;
    await checkAnimeAccess(_guard, stop.future, const Duration(seconds: 10));
    if (stop.isCompleted) throw _cancelled;
    final session = newAnimeResolveSessionId();
    final AnimeSourceVerification? result;
    try {
      result = await Future.any([
        bridge.verifySource(url, sessionId: session, onBackground: onBackground),
        stop.future.then<AnimeSourceVerification?>((_) => throw _cancelled),
      ]).timeout(const Duration(minutes: 5));
    } on TimeoutException {
      await bridge.cancel(session);
      throw const AnimeGatewayException(AnimeGatewayError.timeout);
    } on AnimeGatewayException {
      await bridge.cancel(session);
      rethrow;
    }
    if (stop.isCompleted) throw _cancelled;
    if (result == null) return false;
    if (!cookieJar.save(
      id,
      url,
      cookie: result.cookie,
      userAgent: result.userAgent,
    )) {
      throw _invalid;
    }
    return true;
  });

  AnimeSourceSearch<AnimeRuleSearchResult> source(String id) =>
      (query, cancel) => _search(id, query, cancel);

  Future<AnimeRuleSearchResult> _search(
    String id,
    String query,
    Future<void> cancel,
  ) async {
    if (_closed) throw _cancelled;
    if (query.length > 16384 || query.trim().isEmpty) throw _badInput;
    try {
      return await _withSource(id, cancel, (installed, stop) async {
        final package = installed.package;
        if (package != null &&
            !package.manifest.capabilities.contains('search')) {
          throw _denied;
        }
        return package?.script != null
            ? _scriptResult(
                await _scripts.execute(package!, 'search', {
                  'keyword': query,
                }, cancel: stop.future),
              )
            : await _searchRule(
                installed.rule!,
                package?.manifest,
                query,
                stop,
                id: id,
              );
      });
    } on AnimeGatewayException catch (error) {
      // 只有实际登记的 429 冷却才推迟验证，其他验证页可立即手动打开。
      if (!error.requiresVerification || error.code == AnimeGatewayError.rateLimited) rethrow;
      return _verification;
    }
  }

  Future<AnimeRuleChaptersResult> chapters(
    String id,
    String sourceRef,
    Future<void> cancel,
  ) => _withSource(id, cancel, (installed, stop) async {
    if (!_validField(sourceRef, 8192)) throw _badInput;
    final package = installed.package;
    if (package != null &&
        !package.manifest.capabilities.contains('episodes')) {
      throw _denied;
    }
    if (package?.script != null) {
      return _scriptRoads(
        await _scripts.execute(package!, 'episodes', {
          'sourceRef': sourceRef,
        }, cancel: stop.future),
      );
    }
    return _chapterRule(
      installed.rule!,
      package?.manifest,
      sourceRef,
      stop,
      id: id,
    );
  });

  /// 解析入口的输出仍是非可信数据，取流前须复核媒体地址与当前清单授权。
  Future<Object?> resolve(
    String id,
    Map<String, Object?> input,
    Future<void> cancel,
  ) => _withSource(id, cancel, (installed, stop) {
    final package = installed.package;
    if (package == null || package.script == null) throw _denied;
    return _scripts.execute(package, 'resolve', input, cancel: stop.future);
  });

  /// 草稿共用无签名规则的请求边界，不安装、启用或借用已装扩展的验证会话。
  Future<AnimeRuleSearchResult> testSearch(
    AnimeKazumiRule rule,
    String keyword,
    Future<void> cancel,
  ) => _run(cancel, (stop) async {
    if (keyword.length > 16384 || keyword.trim().isEmpty) throw _badInput;
    try {
      return await _searchRule(rule, null, keyword, stop);
    } on AnimeGatewayException catch (error) {
      if (!error.requiresVerification) rethrow;
      return _verification;
    }
  });

  Future<AnimeRuleChaptersResult> testChapters(
    AnimeKazumiRule rule,
    String sourceRef,
    Future<void> cancel,
  ) => _run(cancel, (stop) {
    if (!_validField(sourceRef, 8192)) throw _badInput;
    return _chapterRule(rule, null, sourceRef, stop);
  });

  Future<AnimeRouteResult> probeKazumi(
    String id,
    AnimeSourceRouter router, {
    required Future<void> cancel,
  }) => _withSource(id, cancel, (installed, stop) {
    if (!installed.isKazumi) throw _denied;
    final origin = animeRuleSearchOrigin(installed.rule!);
    if (origin == null) throw _denied;
    return router.probeOrigin(id, Uri.parse(origin), cancel: stop.future);
  });

  /// 仅体检当前启用的签名清单。停用、卸载或变更版本时中止旧线路的测速。
  Future<AnimeRouteReport> probeEnabled(
    String id,
    AnimeSourceRouter router, {
    Future<void>? cancel,
  }) => _withSource(id, cancel, (installed, stop) {
    final manifest = installed.package?.manifest;
    if (manifest == null || !manifest.capabilities.contains('routes')) {
      throw _denied;
    }
    return router.probeRoutes(manifest, cancel: stop.future);
  });

  Future<T> _withSource<T>(
    String id,
    Future<void>? cancel,
    Future<T> Function(AnimeInstalledSource, Completer<void>) action,
  ) => _run(cancel, (stop) async {
    final AnimeInstalledSource installed;
    try {
      installed = await _service.requireEnabled(id);
    } on StateError {
      throw _denied;
    }
    if (stop.isCompleted) throw _cancelled;
    return action(installed, stop);
  }, sourceId: id);

  Future<T> _run<T>(
    Future<void>? cancel,
    Future<T> Function(Completer<void>) action, {
    String? sourceId,
  }) async {
    if (_closed) throw _cancelled;
    final stop = Completer<void>();
    final done = _pending[stop] = Completer<void>();
    void abort() {
      if (!stop.isCompleted) stop.complete();
    }

    final external = cancel?.asStream().listen(
      (_) => abort(),
      onError: (Object _) => abort(),
    );
    final changes = _service.changes.listen((changed) {
      if (changed == sourceId) abort();
    }, onDone: abort);
    try {
      final result = await action(stop);
      if (stop.isCompleted) throw _cancelled;
      return result;
    } on AnimeScriptException catch (error, stack) {
      final code = switch (error.code) {
        AnimeScriptError.restricted => AnimeGatewayError.denied,
        AnimeScriptError.rateLimited => AnimeGatewayError.rateLimited,
        AnimeScriptError.timeout ||
        AnimeScriptError.budgetExceeded => AnimeGatewayError.timeout,
        AnimeScriptError.cancelled => AnimeGatewayError.cancelled,
        AnimeScriptError.network => AnimeGatewayError.network,
        AnimeScriptError.needVerify => error.retryAfter == null
            ? AnimeGatewayError.http
            : AnimeGatewayError.rateLimited,
        _ => AnimeGatewayError.invalidResponse,
      };
      Error.throwWithStackTrace(
        AnimeGatewayException(
          code,
          retryAfter: error.retryAfter,
          requiresVerification: error.code == AnimeScriptError.needVerify,
        ),
        stack,
      );
    } on AnimeGatewayException {
      rethrow;
    } catch (_, stack) {
      Error.throwWithStackTrace(
        stop.isCompleted ? _cancelled : _invalid,
        stack,
      );
    } finally {
      await changes.cancel();
      await external?.cancel();
      _pending.remove(stop);
      done.complete();
    }
  }

  Future<AnimeRuleSearchResult> _searchRule(
    AnimeKazumiRule rule,
    AnimePluginManifest? manifest,
    String query,
    Completer<void> stop, {
    String? id,
  }) async {
    final request = buildSearchRequest(rule, query);
    // 只允许静态声明的搜索来源，禁止在协议、主机或端口中插入搜索词。
    if (animeRuleSearchOrigin(rule) != request.url.origin) throw _denied;
    final (text, effective) = await _send(
      rule,
      request,
      manifest,
      stop,
      'anime/search',
      id,
    );
    final result = await runAnimeParser(
      (rule, text, effective),
      _parse,
      cancel: stop,
      timeout: const Duration(seconds: 2),
    );
    if (id != null && !stop.isCompleted) {
      if (result.captchaDetected) {
        _rememberChallenge(id, effective);
      } else if (manifest == null && effective.origin != request.url.origin) {
        _redirects.put(id, effective.origin, weight: effective.origin.length);
      }
    }
    return result;
  }

  Future<AnimeRuleChaptersResult> _chapterRule(
    AnimeKazumiRule rule,
    AnimePluginManifest? manifest,
    String sourceRef,
    Completer<void> stop, {
    String? id,
  }) async {
    final request = buildChaptersRequest(rule, sourceRef);
    final target = request.url.origin;
    if (rule.chapterMode == 'api') {
      if (animeRuleChapterApiOrigin(rule) != target) {
        throw _denied;
      }
    } else if (manifest == null) {
      // 只接受静态来源与本次已启用规则实际跳转到的站点，不信任任意结果链接。
      if (!animeRuleOrigins(rule).contains(target) &&
          (id == null || _redirects.get(id) != target)) {
        throw _denied;
      }
    }
    final (text, effective) = await _send(
      rule,
      request,
      manifest,
      stop,
      'anime/chapters',
      id,
    );
    try {
      return await runAnimeParser(
        (rule, text, effective, sourceRef),
        _parseChapters,
        cancel: stop,
        timeout: const Duration(seconds: 2),
      );
    } on AnimeScriptException catch (error) {
      if (id != null &&
          error.code == AnimeScriptError.needVerify &&
          !stop.isCompleted) {
        _rememberChallenge(id, effective);
      }
      rethrow;
    }
  }

  Future<(String, Uri)> _send(
    AnimeKazumiRule rule,
    AnimeRuleRequest request,
    AnimePluginManifest? manifest,
    Completer<void> stop,
    String action,
    String? id,
  ) async {
    final url = request.url;
    if (!animePublicHttp(url)) throw _denied;
    final headers = <String, String>{};
    for (final entry in request.headers.entries) {
      final key = entry.key.toLowerCase();
      final value = entry.value;
      if (headers.containsKey(key) ||
          !animePluginHeaderAllowed(key, value) ||
          value.length > (key == 'cookie' ? 8192 : 2048) ||
          value.codeUnits.any((unit) => unit < 32 || unit > 126)) {
        throw _denied;
      }
      headers[key] = value;
    }
    final body = switch (request.bodyType) {
      'json' => jsonEncode(request.body),
      'form' => Uri(queryParameters: request.body as Map<String, String>).query,
      _ => null,
    };
    if (body != null) {
      headers['content-type'] = request.bodyType == 'json'
          ? 'application/json; charset=utf-8'
          : 'application/x-www-form-urlencoded; charset=utf-8';
    }
    // 逐跳只将规则声明的头交给清单核对。宿主附加的浏览器头和站点会话不交回脚本。
    final defaults = animeBrowserHeaders(rule, url);
    final gateway = AnimeGatewayHttp(
      'AnimeSearch',
      client: _createClient?.call(),
      onBeforeRequest: _guard,
    );
    var effective = url;
    String? restricted;
    final String text;
    try {
      text = await gateway.send(
        request.method,
        url,
        action: action,
        cancel: stop.future,
        allowHttp: manifest == null,
        beforeSend: (target, method) {
          if (stop.isCompleted) throw _cancelled;
          final fields = {
            if (target.origin == url.origin)
              for (final entry in headers.entries)
                if (entry.key != 'content-type' || method == request.method)
                  entry.key: entry.value,
          };
          if (manifest != null && !manifest.allows(target, method, fields)) {
            throw _denied;
          }
          _window.reserve(manifest, target);
          return {
            ...defaults,
            if (target.origin != url.origin) 'referer': '${url.origin}/',
            ...fields,
            if (id != null) ...cookieJar.headersFor(id, target, action: action),
          };
        },
        onResponseUri: (target) => effective = target,
        onRestrictedBody: (body) => restricted = body,
        onRateLimit: _window.coolDown,
        bodyBytes: body == null ? null : utf8.encode(body),
      );
    } on AnimeGatewayException catch (error, stack) {
      // 草稿也在独立线程检测规则标记，但不保存验证入口。
      var challenge = error.requiresVerification;
      if (restricted case final body? when rule.antiCrawlerConfig.enabled) {
        challenge = await runAnimeParser(
          (rule, body),
          _ruleChallenge,
          cancel: stop,
          timeout: const Duration(seconds: 2),
        );
      }
      if (challenge && id != null && !stop.isCompleted) {
        _rememberChallenge(id, effective);
      }
      if (challenge != error.requiresVerification) {
        Error.throwWithStackTrace(
          AnimeGatewayException(
            error.code,
            statusCode: error.statusCode,
            retryAfter: error.retryAfter,
            requiresVerification: challenge,
          ),
          stack,
        );
      }
      rethrow;
    } finally {
      gateway.close();
    }
    if (stop.isCompleted) throw _cancelled;
    return (text, effective);
  }

  Future<void> close() async {
    _closed = true;
    _challenges.clear();
    _redirects.clear();
    cookieJar.clear();
    for (final stop in _pending.keys) {
      if (!stop.isCompleted) stop.complete();
    }
    await Future.wait([
      _scripts.close(),
      _changes.cancel(),
      for (final task in _pending.values) task.future,
    ]);
  }
}

AnimeRuleSearchResult _parse((AnimeKazumiRule, String, Uri) input) =>
    parseSearchResponse(input.$1, input.$2, input.$3);

bool _ruleChallenge((AnimeKazumiRule, String) input) {
  try {
    return detectAnimeRuleCaptcha(input.$1, input.$2);
  } on FormatException {
    // 自定义检测无效时，沿用原来的 HTTP 分类。
    return false;
  }
}

AnimeRuleChaptersResult _parseChapters(
  (AnimeKazumiRule, String, Uri, String) input,
) {
  final (rule, body, url, sourceRef) = input;
  // 正常 XPath 选集页可能也加载验证组件，仅在没有有效线路时补查自定义标记。
  // API 收到 HTML 时要在 JSON 解析前识别验证页。
  late final result = parseChaptersResponse(rule, body, url, sourceRef: sourceRef);
  if (rule.antiCrawlerConfig.enabled &&
      (rule.chapterMode == 'xpath' ? result.roads.isEmpty : body.trimLeft().startsWith('<')) &&
      _ruleChallenge((rule, body))) {
    throw const AnimeScriptException(AnimeScriptError.needVerify);
  }
  return result;
}

final _unsafe = RegExp(r'[\x00-\x1f\x7f]');
bool _validField(String value, int limit) =>
    value.length <= limit &&
    value.trim().isNotEmpty &&
    !_unsafe.hasMatch(value);

/// sourceRef 是扩展内部标识，后续仍须通过同一扩展解析，不授予联网权限。
AnimeRuleSearchResult _scriptResult(Object? value) {
  if (value is! List<Object?> || value.length > animeRuleResultLimit) {
    throw _invalid;
  }
  final items = <AnimeRuleSearchItem>[];
  for (final item in value) {
    if (item case {'name': String name, 'sourceRef': String ref}) {
      if (!_validField(name, 512) || !_validField(ref, 8192)) throw _invalid;
      items.add(AnimeRuleSearchItem(name.trim(), ref.trim()));
    } else {
      throw _invalid;
    }
  }
  return AnimeRuleSearchResult(List.unmodifiable(items), [
    AnimeRuleTrace('items', items.length, '有效搜索结果'),
  ]);
}

/// [人工决策-2026-12-24 17:20:00] 每条线路独立计算分集上限。
/// 脚本返回的 url 也可能是只能交回 resolve 的内部标识，不在此步发起请求。
AnimeRuleChaptersResult _scriptRoads(Object? value) {
  if (value is! List<Object?> || value.length > animeRuleResultLimit) {
    throw _invalid;
  }
  final roads = <AnimeRuleRoad>[];
  var count = 0;
  for (final road in value) {
    if (road case {'name': String name, 'episodes': List<Object?> items}) {
      if (!_validField(name, 512) || items.length > animeRuleResultLimit) {
        throw _invalid;
      }
      if (items.isEmpty) continue;
      count += items.length;
      final episodes = <AnimeRuleEpisode>[];
      for (final item in items) {
        if (item case {'name': String title, 'url': String url}) {
          if (!_validField(title, 512) || !_validField(url, 8192)) {
            throw _invalid;
          }
          final number = switch (item['number']) {
            null => null,
            num n when n >= 0 && n < 1000000 => n.toDouble(),
            _ => throw _invalid,
          };
          final kind = switch (item['kind']) {
            null =>
              number == null
                  ? AnimeEpisodeKind.unknown
                  : AnimeEpisodeKind.regular,
            String label => AnimeEpisodeKind.values.byName(label),
            _ => throw _invalid,
          };
          episodes.add(
            AnimeRuleEpisode(title.trim(), url.trim(), number, kind),
          );
        } else {
          throw _invalid;
        }
      }
      roads.add(AnimeRuleRoad(name.trim(), List.unmodifiable(episodes)));
    } else {
      throw _invalid;
    }
  }
  return AnimeRuleChaptersResult(List.unmodifiable(roads), [
    AnimeRuleTrace('episodes', count, '有效分集'),
    AnimeRuleTrace('roads', roads.length, '有效线路'),
  ]);
}
