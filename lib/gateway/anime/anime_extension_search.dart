import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:superxd/domain/anime_kazumi_rule.dart';
import 'package:superxd/gateway/anime/anime_extension_service.dart';
import 'package:superxd/gateway/anime/anime_gateway_http.dart';
import 'package:superxd/gateway/anime/anime_script_arbiter.dart';
import 'package:superxd/gateway/anime/anime_source_router.dart';
import 'package:superxd/local/anime_plugin_package.dart';

const _denied = AnimeGatewayException(AnimeGatewayError.denied);
const _cancelled = AnimeGatewayException(AnimeGatewayError.cancelled);
const _invalid = AnimeGatewayException(AnimeGatewayError.invalidResponse);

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
    if (query.length > 16384 || query.trim().isEmpty) {
      throw const AnimeGatewayException(AnimeGatewayError.invalidInput);
    }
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
          : await _declarative(installed.rule!, package?.manifest, query, stop);
    });
  }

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
  ) async {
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
      if (changed == id) abort();
    }, onDone: abort);
    try {
      final AnimeInstalledSource installed;
      try {
        installed = await _service.requireEnabled(id);
      } on StateError {
        throw _denied;
      }
      if (stop.isCompleted) throw _cancelled;
      final result = await action(installed, stop);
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
      Error.throwWithStackTrace(AnimeGatewayException(code), stack);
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

  Future<AnimeRuleSearchResult> _declarative(
    AnimeKazumiRule rule,
    AnimePluginManifest? manifest,
    String query,
    Completer<void> stop,
  ) async {
    final request = buildSearchRequest(rule, query);
    final url = request.url;
    // 只允许静态声明的搜索来源，禁止在协议、主机或端口中插入搜索词。
    final template = rule.searchMode == 'api'
        ? rule.searchApiConfig.request.url
        : rule.searchUrl;
    final origin = Uri.tryParse(template)?.isAbsolute == true
        ? animePublicUri(template)
        : animePublicUri(rule.baseUrl);
    if (template.contains('\\') ||
        !animePublicHttps(url) ||
        origin?.origin != url.origin) {
      throw _denied;
    }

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

    // 每个搜索单独持有可取消的请求内核，关闭时不影响其他源。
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
        action: 'anime/search',
        headers: headers,
        bodyBytes: body == null ? null : utf8.encode(body),
      );
    } on AnimeGatewayException catch (error) {
      if (error.statusCode == 429) {
        _window.coolDown(url, error.retryAfter ?? const Duration(seconds: 30));
      }
      rethrow;
    } finally {
      gateway.close();
    }
    if (stop.isCompleted) throw _cancelled;
    return runAnimeParser(
      (rule, text, url),
      _parse,
      cancel: stop,
      timeout: const Duration(seconds: 2),
    );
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

/// sourceRef 是扩展内部标识，后续仍须通过同一扩展解析，不授予联网权限。
AnimeRuleSearchResult _scriptResult(Object? value) {
  if (value is! List<Object?> || value.length > 2000) throw _invalid;
  final items = <AnimeRuleSearchItem>[];
  final unsafe = RegExp(r'[\x00-\x1f\x7f]');
  for (final item in value) {
    if (item case {'name': String name, 'sourceRef': String ref}) {
      if (name.length > 512 ||
          ref.length > 8192 ||
          name.trim().isEmpty ||
          ref.trim().isEmpty ||
          unsafe.hasMatch(name) ||
          unsafe.hasMatch(ref)) {
        throw _invalid;
      }
      items.add(AnimeRuleSearchItem(name.trim(), ref.trim()));
    } else {
      throw _invalid;
    }
  }
  return AnimeRuleSearchResult(List.unmodifiable(items), [
    AnimeRuleTrace('items', items.length, '有效搜索结果'),
  ]);
}
