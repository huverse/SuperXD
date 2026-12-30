// 样本与开发调试都运行真实的分步 QuickJS 执行器。只有显式 --live 才放行公网传输。
// 套件、请求、期望值与命令行示例见 docs/manga_source_sdk.md。
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as path;

import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/manga/manga_script_arbiter.dart';
import 'package:superxd/local/manga_native_adapter.dart' show mangaLocalRequest;
import 'package:superxd/local/manga_plugin_package.dart';

import 'edu_runner.dart' show eduSampleDifference, eduSamplePrelude, readJson;
import 'manga_plugin_pack.dart';

typedef _Json = Map<String, Object?>;
const _invalid = MangaRemoteException('图源结果格式无效', code: MangaErrorCode.corrupt);
const _usage = FormatException(
  'manga_runner.dart <插件目录> [--suite 文件] 或 --suite 目录/samples/suite.json\n'
  '或 (--dir 目录 | --pkg 包) --op 操作 [--source 来源] [--fixture 样本 | --live]\n'
  '可选 --query --cursor --url --manga-key --chapter-key --image-url --pref k=v --filter k=v',
);

_Json _json(Object? value) {
  if (value is! _Json) throw const FormatException('应为 JSON 对象');
  return value;
}

List<Object?> _list(Object? value, int limit, {bool allowEmpty = false}) {
  if (value is! List<Object?> || !allowEmpty && value.isEmpty || value.length > limit) {
    throw const FormatException('样本列表格式或数量不合格');
  }
  return value;
}

_Json _read(File file) => _json(readJson(file, 16 << 20));

// 传输层会把样本异常映射为图源错误。保留第一处差异，避免 failure 断言吞掉请求不匹配。
final class _Replay {
  _Replay(_Json fixture) : requests = _list(fixture['requests'] ?? const [], 4096, allowEmpty: true);
  final List<Object?> requests;
  var cursor = 0;
  String? _error;

  Future<http.Response> send(http.Request request) async {
    final path = 'requests[$cursor]';
    Never mismatch(String field) => throw FormatException(_error ??= '$path.$field 不匹配');
    try {
      if (cursor >= requests.length) mismatch('缺少样本');
      final expected = _json(requests[cursor++]);
      if (request.method != expected['method']) mismatch('method');
      if (request.url.toString() != expected['url']) mismatch('url');
      if (request.body != (expected['body'] ?? '')) mismatch('body');
      for (final header in _json(expected['headers'] ?? const <String, String>{}).entries) {
        if (header.value is! String || request.headers[header.key] != header.value) mismatch('headers');
      }
      final response = _json(expected['response']);
      if (response.containsKey('bodyBase64') && response.containsKey('body')) mismatch('response.body');
      final bytes = response.containsKey('bodyBase64')
          ? base64Decode(response['bodyBase64'] as String)
          : utf8.encode(response['body'] as String? ?? '');
      // MockClient 原样保留键名。与实际 HTTP 客户端一致，重定向和脚本都读取小写键。
      final headers = <String, String>{};
      for (final header in _json(response['headers'] ?? const <String, String>{}).entries) {
        final key = header.key.toLowerCase();
        if (headers.containsKey(key)) mismatch('response.headers');
        headers[key] = header.value as String;
      }
      return http.Response.bytes(
        bytes,
        response['status'] as int,
        headers: headers,
      );
    } catch (_) {
      _error ??= '$path 样本格式错误';
      rethrow;
    }
  }

  void check({bool complete = false}) {
    if (_error case final error?) throw FormatException(error);
    if (complete && cursor != requests.length) throw FormatException('requests[$cursor] 未使用');
  }
}

MangaPluginPackage _deterministic(MangaPluginPackage package) => MangaPluginPackage(
  manifest: package.manifest,
  script: eduSamplePrelude + package.script,
  license: package.license,
  sha256: package.sha256,
  bytes: package.bytes,
);

MangaPluginSourceDef _source(MangaPluginManifest manifest, Object? id) {
  if (id == null) return manifest.sources.first;
  return manifest.sources.firstWhere(
    (source) => source.stableId == id,
    orElse: () => throw const FormatException('未知图源 stableId'),
  );
}

const _browse = {'popular', 'latest', 'search'};

Future<Object?> _call(
  MangaScriptExecutor executor,
  MangaPluginPackage package,
  MangaPluginSourceDef source,
  String method,
  _Json input,
) async {
  final manifest = package.manifest;
  final preferences = _json(input['preferences'] ?? const <String, String>{}).cast<String, String>();
  for (final entry in preferences.entries) {
    if (!source.preferences.any((p) => p.id == entry.key && !p.sensitive && p.accepts(entry.value))) {
      throw const FormatException('偏好未声明、值无效或为敏感项');
    }
  }
  final request = mangaLocalRequest(
    method == 'image' || method == 'pages' ? MangaPurpose.read : MangaPurpose.browse,
    timeout: const Duration(seconds: 45),
  );
  if (method == 'image') {
    final page = manifest.decodePage(input);
    final resolved = await executor.resolveImage(request, package, source, page, preferences: preferences);
    final bytes = await executor.image(
      request, package, source, resolved.uri, headers: resolved.headers, decrypt: resolved.decrypt,
    );
    return {'bytes': bytes.length, 'sha256': sha256.convert(bytes).toString()};
  }
  final args = <String, Object?>{'preferences': preferences};
  if (_browse.contains(method)) {
    final filters = _json(input['filters'] ?? const <String, String>{}).cast<String, String>();
    for (final entry in filters.entries) {
      if (!source.filters.any((f) => f.id == entry.key && f.accepts(entry.value))) {
        throw const FormatException('筛选项未声明或值无效');
      }
    }
    args.addAll({'query': input['query'] as String? ?? '', 'cursor': input['cursor'] as String?, 'filters': filters});
  } else if (method == 'resolveLink') {
    final url = input['url'];
    if (url is! String || url.trim().isEmpty) throw const FormatException('缺少图源链接');
    final uri = parseMangaScriptLink(manifest, url.trim());
    if (uri == null) throw const MangaRemoteException('链接超出图源授权', code: MangaErrorCode.restricted);
    args['url'] = uri.toString();
    if (input['cursor'] case final String cursor) args['cursor'] = cursor;
  } else if (const {'details', 'chapters', 'pages'}.contains(method)) {
    for (final name in ['mangaKey', if (method == 'pages') 'chapterKey']) {
      final key = input[name];
      if (key is! String || !validMangaScriptKey(key)) throw FormatException('缺少或无效的 $name');
      args[name] = key;
    }
  } else if (method != 'filters') {
    throw _usage;
  }
  if (method == 'pages') {
    final result = await executor.executePages(
      request, package, source, args['mangaKey'] as String, args['chapterKey'] as String,
      preferences: preferences,
      verifyManhuazhijiaReader: source.pluginId == 'community.zh.manhuazhijia',
    );
    return result.raw;
  }
  final value = await executor.execute(request, package, source, method, args);
  switch (method) {
    case 'popular' || 'latest' || 'search':
      decodeMangaScriptCatalog(manifest, value);
    case 'details':
      if (decodeMangaScriptItem(manifest, value).id != args['mangaKey']) throw _invalid;
    case 'chapters':
      decodeMangaScriptChapters(manifest, value);
    case 'filters':
      try {
        MangaPluginFilterDef.parseList(value, fallback: source.filters);
      } on FormatException {
        throw _invalid;
      }
    case 'resolveLink':
      decodeMangaScriptLink(manifest, value);
  }
  return value;
}

Future<void> runMangaSamples(Directory dir) async =>
    _runSuite(await loadMangaPlugin(dir), File('${dir.path}/samples/suite.json'));

Future<void> _runSuite(MangaPluginPackage original, File file) async {
  final suite = _read(file);
  if (suite['format'] != 1) throw const FormatException('套件版本无效');
  final package = _deterministic(original);
  for (final (index, raw) in _list(suite['scenarios'], 100).indexed) {
    final scenario = _json(raw);
    final source = _source(package.manifest, scenario['source']);
    final replay = _Replay(scenario);
    final calls = _list(scenario['calls'], 100);
    final executor = MangaScriptExecutor(
      network: const OnlineNetworkPolicy(),
      client: MockClient(replay.send),
      now: () => DateTime.fromMillisecondsSinceEpoch(1790000000000, isUtc: true),
    );
    try {
      for (final (step, entry) in calls.indexed) {
        final path = 'scenarios[$index].calls[$step]';
        final call = _json(entry);
        final method = call['method'] as String;
        if (call.containsKey('expect') == call.containsKey('failure')) {
          throw FormatException('$path 要且只要一个 expect 或 failure');
        }
        Object? output;
        MangaRemoteException? failure;
        try {
          output = await _call(executor, package, source, method, _json(call['input'] ?? const <String, String>{}));
        } on MangaRemoteException catch (error) {
          failure = error;
        }
        replay.check();
        if (call.containsKey('failure')) {
          final expected = call['failure'];
          if (expected is! String || (expected == 'NeedInteraction'
              ? failure?.challenge?.handle == null
              : failure?.code.name != expected)) {
            throw FormatException('$path.failure 不匹配');
          }
        } else {
          if (failure != null) throw FormatException('$path $method 失败 ${failure.code.name}');
          final difference = eduSampleDifference(call['expect'], output);
          if (difference != null) throw FormatException('$path.expect$difference 不匹配');
        }
      }
      replay.check(complete: true);
    } finally {
      await executor.close();
    }
  }
}

final class _Options {
  _Options(List<String> arguments) {
    var index = 0;
    if (arguments.isNotEmpty && !arguments.first.startsWith('--')) values['dir'] = arguments[index++];
    while (index < arguments.length) {
      final name = arguments[index++];
      if (name == '--live' && !live) {
        live = true;
        continue;
      }
      if (!name.startsWith('--') || index == arguments.length || arguments[index].startsWith('--')) throw _usage;
      final value = arguments[index++];
      if (name == '--pref' || name == '--filter') {
        final target = name == '--pref' ? preferences : filters;
        final split = value.indexOf('=');
        if (split <= 0 || target.containsKey(value.substring(0, split))) throw _usage;
        target[value.substring(0, split)] = value.substring(split + 1);
      } else {
        final key = name.substring(2);
        if (!const {'dir', 'pkg', 'op', 'suite', 'fixture', 'source', 'query', 'cursor',
          'manga-key', 'chapter-key', 'image-url', 'url'}.contains(key) || values.containsKey(key)) {
          throw _usage;
        }
        values[key] = value;
      }
    }
    if (values.length == 1 && values['suite'] != null) {
      final samples = File(values['suite']!).absolute.parent;
      if (path.basename(samples.path) != 'samples') throw _usage;
      values['dir'] = samples.parent.path;
    }
    if (values.containsKey('dir') == values.containsKey('pkg') ||
        values.containsKey('url') && values['op'] != 'resolveLink' ||
        live && values.containsKey('fixture') ||
        values.containsKey('op') && values.containsKey('suite')) {
      throw _usage;
    }
    if (!values.containsKey('op') && (live || filters.isNotEmpty || preferences.isNotEmpty ||
        values.keys.any((key) => !const {'dir', 'pkg', 'suite'}.contains(key)))) {
      throw _usage;
    }
  }

  final values = <String, String>{};
  final preferences = <String, String>{};
  final filters = <String, String>{};
  bool live = false;
}

Future<MangaPluginPackage> _readPackage(File file) async {
  if (await file.length() > mangaPluginByteLimit) throw const FormatException('漫画扩展包过大');
  return parseMangaPluginPackage(await file.readAsBytes());
}

Future<Map<String, Object?>> runMangaCommand(List<String> arguments) async {
  final options = _Options(arguments);
  final values = options.values;
  final dir = values['dir'];
  final package = dir == null ? await _readPackage(File(values['pkg']!)) : await loadMangaPlugin(Directory(dir));
  final method = values['op'];
  if (method == null) {
    if (dir == null && !values.containsKey('suite')) throw _usage;
    await _runSuite(package, File(values['suite'] ?? '$dir/samples/suite.json'));
    return {'result': 'ok', 'id': package.manifest.id};
  }
  final source = _source(package.manifest, values['source']);
  final fixture = values['fixture'];
  final replay = options.live ? null : _Replay(fixture == null ? const {} : _read(File(fixture)));
  final executor = MangaScriptExecutor(
    network: const OnlineNetworkPolicy(),
    client: replay == null ? null : MockClient(replay.send),
  );
  final stopwatch = Stopwatch()..start();
  try {
    final result = await _call(executor, replay == null ? package : _deterministic(package), source, method, {
      'query': values['query'],
      'cursor': values['cursor'],
      'mangaKey': values['manga-key'],
      'chapterKey': values['chapter-key'],
      'uri': values['image-url'],
      if (method == 'resolveLink') 'url': values['url'],
      'preferences': options.preferences,
      'filters': options.filters,
    });
    replay?.check(complete: true);
    return {
      'op': method,
      'source': source.stableId,
      'elapsedMs': stopwatch.elapsedMilliseconds,
      if (method == 'pages' && result is List<Object?>) ...{
        'pages': result.length,
        'descramble': result.whereType<_Json>().where((page) => page['descramble'] != null).length,
      },
      'result': _redactResult(method, result),
    };
  } on MangaRemoteException {
    replay?.check();
    rethrow;
  } finally {
    await executor.close();
  }
}

Object? _redactResult(String method, Object? result) {
  if (method == 'pages' && result is List<Object?>) {
    return [for (final page in result) _imageSummary(page)];
  }
  if (method == 'details') return _itemSummary(result);
  if (result is _Json && result['items'] is List<Object?>) {
    return {
      ...result,
      'items': [for (final item in result['items'] as List<Object?>) _itemSummary(item)],
    };
  }
  return result;
}

Object? _itemSummary(Object? item) {
  if (item is! _Json) return item;
  final hasCover = item['cover'] is _Json;
  final hasCoverUrl = item['coverUrl'] is _Json;
  if (!hasCover && !hasCoverUrl) return item;
  return {
    ...item,
    if (hasCover) 'cover': _imageSummary(item['cover']),
    if (hasCoverUrl) 'coverUrl': _imageSummary(item['coverUrl']),
  };
}

// 单步命令的结果会写入终端和构建日志。套件仍在内存里比较完整声明。
Object? _imageSummary(Object? image) {
  if (image is! _Json || image['decrypt'] is! _Json) return image;
  final spec = image['decrypt'] as _Json;
  return {
    ...image,
    'decrypt': {'algorithm': spec['algorithm'], 'ivPrefixBytes': spec['ivPrefixBytes']},
  };
}

Future<void> main(List<String> arguments) async {
  try {
    stdout.writeln(const JsonEncoder.withIndent('  ').convert(await runMangaCommand(arguments)));
  } on MangaRemoteException catch (error) {
    stderr.writeln(jsonEncode({'error': error.code.name, if (error.challenge != null) 'interaction': true}));
    exitCode = 1;
  } catch (error) {
    // 不打印原始响应、请求头、签名 URL 或异常附带的文件内容。
    stderr.writeln(error is FormatException && error.source == null ? error.message : '运行失败 ${error.runtimeType}');
    exitCode = identical(error, _usage) ? 64 : 1;
  }
}
