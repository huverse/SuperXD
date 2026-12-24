import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:superxd/domain/anime_kazumi_rule.dart';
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
       _guard = onBeforeRequest,
       _scripts = AnimeScriptArbiter(
         client: createClient?.call(),
         onBeforeRequest: onBeforeRequest,
         window: window,
       );

  final AnimeExtensionService _service;
  final AnimeRequestWindow _window;
  final AnimeBeforeRequest _guard;
  final http.Client Function()? _createClient;
  final AnimeScriptArbiter _scripts;
  final _pending = <Completer<void>, Completer<void>>{};
  bool _closed = false;

  AnimeSourceSearch<AnimeRuleSearchResult> source(String id) =>
      (query, cancel) => _search(id, query, cancel);

  Future<AnimeRuleSearchResult> _search(
    String id,
    String query,
    Future<void> cancel,
  ) async {
    if (_closed) throw _cancelled;
    if (query.length > 16384 || query.trim().isEmpty) throw _badInput;
    return _withSource(id, cancel, (installed, stop) async {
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
          : await _searchRule(installed.rule!, package?.manifest, query, stop);
    });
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
    return _chapterRule(installed.rule!, package?.manifest, sourceRef, stop);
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

  /// 用户逐次确认的草稿共用无签名规则的请求边界，不安装、启用或借用已装扩展。
  Future<AnimeRuleSearchResult> testSearch(
    AnimeKazumiRule rule,
    String keyword,
    Future<void> cancel,
  ) => _run(cancel, (stop) {
    if (keyword.length > 16384 || keyword.trim().isEmpty) throw _badInput;
    return _searchRule(rule, null, keyword, stop);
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
        _ => AnimeGatewayError.invalidResponse,
      };
      Error.throwWithStackTrace(AnimeGatewayException(code, retryAfter: error.retryAfter), stack);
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
    Completer<void> stop,
  ) async {
    final request = buildSearchRequest(rule, query);
    // 只允许静态声明的搜索来源，禁止在协议、主机或端口中插入搜索词。
    if (animeRuleSearchOrigin(rule) != request.url.origin) throw _denied;
    final text = await _send(request, manifest, stop, 'anime/search');
    return runAnimeParser(
      (rule, text, request.url),
      _parse,
      cancel: stop,
      timeout: const Duration(seconds: 2),
    );
  }

  Future<AnimeRuleChaptersResult> _chapterRule(
    AnimeKazumiRule rule,
    AnimePluginManifest? manifest,
    String sourceRef,
    Completer<void> stop,
  ) async {
    final request = buildChaptersRequest(rule, sourceRef);
    final target = request.url.origin;
    if (rule.chapterMode == 'api') {
      if (animeRuleChapterApiOrigin(rule) != target) {
        throw _denied;
      }
    } else if (manifest == null) {
      // 搜索结果本身没有跨域授权。只接受规则声明的静态来源。
      if (!animeRuleOrigins(rule).contains(target)) throw _denied;
    }
    final text = await _send(request, manifest, stop, 'anime/chapters');
    return runAnimeParser(
      (rule, text, request.url, sourceRef),
      _parseChapters,
      cancel: stop,
      timeout: const Duration(seconds: 2),
    );
  }

  Future<String> _send(
    AnimeRuleRequest request,
    AnimePluginManifest? manifest,
    Completer<void> stop,
    String action,
  ) async {
    final url = request.url;
    if (!animePublicHttps(url)) throw _denied;
    final headers = <String, String>{};
    for (final entry in request.headers.entries) {
      final key = entry.key.toLowerCase();
      final value = entry.value;
      if (headers.containsKey(key) ||
          value.length > 1024 ||
          value.codeUnits.any((unit) => unit < 32 || unit > 126) ||
          manifest == null &&
              !const {
                'accept',
                'accept-language',
                'content-type',
                'user-agent',
                'x-requested-with',
              }.contains(key)) {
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
    if (manifest != null && !manifest.allows(url, request.method, headers)) {
      throw _denied;
    }
    await checkAnimeAccess(_guard, stop.future, const Duration(seconds: 10));
    if (stop.isCompleted) throw _cancelled;
    _window.reserve(manifest, url);

    // 每次操作单独持有可取消的请求内核，关闭时不影响其他源。
    final gateway = AnimeGatewayHttp(
      'AnimeSearch',
      client: _createClient?.call(),
    );
    unawaited(stop.future.then((_) => gateway.cancelPending()));
    final String text;
    try {
      text = await gateway.send(
        request.method,
        url,
        action: action,
        headers: headers,
        bodyBytes: body == null ? null : utf8.encode(body),
      );
    } on AnimeGatewayException catch (error, stack) {
      if (error.statusCode == 429) {
        final wait = _window.coolDown(url, error.retryAfter ?? const Duration(seconds: 30));
        Error.throwWithStackTrace(AnimeGatewayException(error.code, statusCode: 429, retryAfter: wait), stack);
      }
      rethrow;
    } finally {
      gateway.close();
    }
    if (stop.isCompleted) throw _cancelled;
    return text;
  }

  Future<void> close() async {
    _closed = true;
    for (final stop in _pending.keys) {
      if (!stop.isCompleted) stop.complete();
    }
    await Future.wait([
      _scripts.close(),
      for (final task in _pending.values) task.future,
    ]);
  }
}

AnimeRuleSearchResult _parse((AnimeKazumiRule, String, Uri) input) =>
    parseSearchResponse(input.$1, input.$2, input.$3);

AnimeRuleChaptersResult _parseChapters(
  (AnimeKazumiRule, String, Uri, String) input,
) => parseChaptersResponse(input.$1, input.$2, input.$3, sourceRef: input.$4);

final _unsafe = RegExp(r'[\x00-\x1f\x7f]');
bool _validField(String value, int limit) =>
    value.length <= limit &&
    value.trim().isNotEmpty &&
    !_unsafe.hasMatch(value);

/// sourceRef 是扩展内部标识，后续仍须通过同一扩展解析，不授予联网权限。
AnimeRuleSearchResult _scriptResult(Object? value) {
  if (value is! List<Object?> || value.length > 2000) throw _invalid;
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

/// 脚本返回的 url 也可能是只能交回 resolve 的内部标识，不在此步发起请求。
AnimeRuleChaptersResult _scriptRoads(Object? value) {
  if (value is! List<Object?> || value.length > 2000) throw _invalid;
  final roads = <AnimeRuleRoad>[];
  var count = 0;
  for (final road in value) {
    if (road case {'name': String name, 'episodes': List<Object?> items}) {
      if (!_validField(name, 512) || items.length > 2000 - count) {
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
