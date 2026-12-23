// 套件与单步都由客户端仲裁器运行。仅显式 --live 的单步操作使用公网传输。
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as path;
import 'package:quiver/collection.dart' show listsEqual, mapsEqual;
import 'package:superxd/domain/anime_kazumi_rule.dart';
import 'package:superxd/domain/anime_xpath.dart';
import 'package:superxd/gateway/anime/anime_gateway_http.dart';
import 'package:superxd/gateway/anime/anime_script_arbiter.dart';
import 'package:superxd/local/anime_plugin_package.dart';

import 'anime_plugin_pack.dart' show loadAnimePlugin, readAnimeFile;
import 'edu_runner.dart' show eduSampleDifference;

typedef _Json = Map<String, Object?>;
const _usage = FormatException(
  'anime_runner.dart <源码目录> [--suite 文件] 或 --suite 目录/samples/suite.json\n'
  '或 (--dir 目录 | --pkg 包) --op 入口 [--input JSON对象 | --query 搜索词] [--fixture 文件 | --live]\n'
  '或 --kazumi-rule 规则.json',
);

_Json _object(Object? value) => value is _Json ? value : throw const FormatException('应为 JSON 对象');

List<Object?> _list(Object? value, {bool requests = false}) {
  if (value is! List<Object?> || (!requests && value.isEmpty) || value.length > (requests ? 4096 : 100)) {
    throw const FormatException('样本列表格式或数量无效');
  }
  return value;
}

Future<_Json> _read(String file) async => _object(jsonDecode(utf8.decode(await readAnimeFile(File(file), 16 << 20))));

Map<String, String> _headers(Object? raw) {
  final result = <String, String>{};
  for (final entry in _object(raw ?? const <String, String>{}).entries) {
    final name = entry.key.toLowerCase();
    if (result.containsKey(name) || entry.value is! String) throw const FormatException('样本请求头或响应头无效');
    result[name] = entry.value as String;
  }
  return result;
}

// 仲裁器会将传输异常映射为脚本错误。单独保留样本差异，不能被预期的 failure 吞掉。
final class _Replay {
  _Replay(_Json fixture, {this.prefix = ''}) : requests = _list(fixture['requests'] ?? const [], requests: true);

  final String prefix;
  final List<Object?> requests;
  int cursor = 0;
  String? _error;

  Future<http.Response> send(http.Request request) async {
    final label = '${prefix}requests[$cursor]';
    Never mismatch(String field) => throw FormatException(_error ??= '$label.$field 不匹配');
    try {
      if (cursor >= requests.length) throw FormatException(_error ??= '$label 缺少样本');
      final expected = _object(requests[cursor++]);
      if (expected['method'] != request.method) mismatch('method');
      if (expected['url'] != request.url.toString()) mismatch('url');
      final body = expected['body'] ?? '';
      if (body is! String || !listsEqual(utf8.encode(body), request.bodyBytes)) mismatch('body');
      if (!mapsEqual(_headers(expected['headers']), _headers(request.headers))) mismatch('headers');
      final response = _object(expected['response']);
      final status = response['status'];
      if (status is! int || status < 100 || status > 599) mismatch('response.status');
      if (response.containsKey('bodyBase64') && response.containsKey('body')) mismatch('response.body');
      final bytes = response.containsKey('bodyBase64')
          ? base64Decode(response['bodyBase64'] as String)
          : utf8.encode(response['body'] as String? ?? '');
      return http.Response.bytes(bytes, status, headers: _headers(response['headers']));
    } catch (_) {
      _error ??= '$label 样本格式错误';
      rethrow;
    }
  }

  void check({bool complete = false}) {
    if (_error case final error?) throw FormatException(error);
    if (complete && cursor != requests.length) throw FormatException('${prefix}requests[$cursor] 未使用');
  }

  AnimeScriptArbiter open() =>
      AnimeScriptArbiter(client: MockClient(send), onBeforeRequest: () => true, now: () => DateTime.utc(2026));
}

// 与 AnimeExtensionSearch 的私有 _scriptResult 保持一致。其他能力尚无统一的返回结构。
void _validateSearch(Object? output) {
  const invalid = AnimeScriptException(AnimeScriptError.invalid);
  final unsafe = RegExp(r'[\x00-\x1f\x7f]');
  bool valid(Object? value, int limit) =>
      value is String && value.length <= limit && value.trim().isNotEmpty && !unsafe.hasMatch(value);
  if (output is! List<Object?> || output.length > 2000) throw invalid;
  for (final item in output) {
    if (item is! _Json || !valid(item['name'], 512) || !valid(item['sourceRef'], 8192)) throw invalid;
  }
}

Future<Object?> _call(AnimeScriptArbiter executor, AnimePluginPackage package, Object? method, _Json input) async {
  if (method is! String || !package.manifest.capabilities.contains(method)) {
    throw const FormatException('未声明此动漫脚本入口');
  }
  if (method == 'search') {
    final keyword = input['keyword'];
    if (input.length != 1 || keyword is! String || keyword.trim().isEmpty || keyword.length > 16384) {
      throw const FormatException('search 需要有效的 keyword');
    }
  }
  final output = await executor.execute(package, method, input);
  if (method == 'search') _validateSearch(output);
  return output;
}

Future<void> _runSuite(AnimePluginPackage package, String file) async {
  final suite = await _read(file);
  if (suite['format'] != 1) throw const FormatException('样本套件版本无效');
  for (final (index, raw) in _list(suite['scenarios']).indexed) {
    final scenario = _object(raw);
    final replay = _Replay(scenario, prefix: 'scenarios[$index].');
    final executor = replay.open();
    try {
      for (final (step, entry) in _list(scenario['calls']).indexed) {
        final label = 'scenarios[$index].calls[$step]';
        final call = _object(entry);
        if (call.containsKey('expect') == call.containsKey('failure')) {
          throw FormatException('$label 必须填写 expect 或 failure 其中一项');
        }
        Object? output;
        AnimeScriptError? failure;
        try {
          output = await _call(executor, package, call['method'], _object(call['input'] ?? const <String, Object?>{}));
        } on AnimeScriptException catch (error) {
          failure = error.code;
        }
        replay.check();
        if (call.containsKey('failure')) {
          if (failure == null || call['failure'] != failure.name) throw FormatException('$label.failure 不匹配');
        } else {
          if (failure != null) throw FormatException('$label 失败 ${failure.name}');
          if (eduSampleDifference(call['expect'], output) != null) throw FormatException('$label.expect 不匹配');
        }
      }
      replay.check(complete: true);
    } finally {
      await executor.close();
    }
  }
}

Future<void> runAnimeSamples(Directory dir) async =>
    _runSuite(await loadAnimePlugin(dir), path.join(dir.path, 'samples', 'suite.json'));

Future<_Json> _checkKazumi(String file) async {
  final rules = importKazumiRules(utf8.decode(await readAnimeFile(File(file), 2 << 20)));
  const modes = {'xpath', 'api'};
  var warnings = 0;
  for (final rule in rules) {
    final name = rule.name.trim().toLowerCase();
    if (name.isEmpty ||
        name.length > 128 ||
        RegExp(r'[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]').hasMatch(name) ||
        rule.type != 'anime' ||
        rule.requiresNewerEngine ||
        !modes.contains(rule.searchMode) ||
        !modes.contains(rule.chapterMode)) {
      throw const FormatException('规则名称、类型、兼容等级或模式无效');
    }
    for (final expression in [
      if (rule.searchMode == 'xpath') ...[rule.searchList, rule.searchName, rule.searchResult],
      if (rule.chapterMode == 'xpath') ...[rule.chapterRoads, rule.chapterResult],
    ]) {
      if (expression.isNotEmpty) validateAnimeXPath(expression);
    }
    // 用合成参数展开已声明的模板，不发送请求，不执行规则附带的脚本。
    final template = rule.searchMode == 'api' ? rule.searchApiConfig.request.url : rule.searchUrl;
    if (template.isNotEmpty) {
      final origin = animePublicUri(Uri.tryParse(template)?.isAbsolute == true ? template : rule.baseUrl);
      final url = buildSearchRequest(rule, 'demo').url;
      if (!animePublicHttps(url) || url.origin != origin?.origin || template.contains('\\')) {
        throw const FormatException('规则搜索地址无效');
      }
    }
    final chapter = rule.chapterApiConfig.request.url;
    if (rule.chapterMode == 'api' && chapter.isNotEmpty) {
      final request = buildChaptersRequest(rule, 'demo');
      if (!animePublicHttps(request.url) || request.url.origin != animePublicUri(chapter)?.origin) {
        throw const FormatException('规则分集地址无效');
      }
    }
    // 客户端入库前也要生成脱敏副本。只汇总数量，避免输出头名或原文。
    warnings += exportRuleForShare(rule).warnings.length;
  }
  return {'result': 'ok', 'rules': rules.length, 'warnings': warnings};
}

Map<String, String> _parse(List<String> arguments) {
  const options = {'--dir', '--pkg', '--suite', '--op', '--query', '--input', '--fixture', '--live'};
  final values = <String, String>{};
  int i = 0;
  if (arguments.isNotEmpty && !arguments.first.startsWith('--')) values['--dir'] = arguments[i++];
  while (i < arguments.length) {
    final key = arguments[i++];
    if (!options.contains(key) || values.containsKey(key)) throw _usage;
    if (key == '--live') {
      values[key] = '';
    } else {
      if (i == arguments.length || arguments[i].startsWith('--') || arguments[i].isEmpty) throw _usage;
      values[key] = arguments[i++];
    }
  }
  if (values.length == 1 && values.containsKey('--suite')) {
    final samples = File(values['--suite']!).absolute.parent;
    if (path.basename(samples.path) != 'samples') throw _usage;
    values['--dir'] = samples.parent.path;
  }
  if (values.containsKey('--dir') == values.containsKey('--pkg')) throw _usage;
  if (values.containsKey('--op')) {
    if (values.containsKey('--suite') ||
        values.containsKey('--fixture') && values.containsKey('--live') ||
        values.containsKey('--query') && (values.containsKey('--input') || values['--op'] != 'search')) {
      throw _usage;
    }
  } else if (values.containsKey('--pkg') && !values.containsKey('--suite') ||
      values.keys.any((key) => !const {'--dir', '--pkg', '--suite'}.contains(key))) {
    throw _usage;
  }
  return values;
}

// 键名也可能来自远端。单步只报告结构，完整结果留在内存中与离线样本核对。
_Json _summary(Object? output) => switch (output) {
  List<Object?> items => {'type': 'array', 'count': items.length},
  _Json map => {'type': 'object', 'count': map.length},
  String text => {'type': 'string', 'length': text.length},
  num() => {'type': 'number'},
  bool() => {'type': 'boolean'},
  _ => {'type': 'null'},
};

Future<Map<String, Object?>> runAnimeCommand(List<String> arguments) async {
  if (arguments case ['--kazumi-rule', final file] when file.isNotEmpty && !file.startsWith('--')) {
    return _checkKazumi(file);
  }
  final values = _parse(arguments);
  final dir = values['--dir'];
  final package = dir == null
      ? parseAnimePluginPackage(await readAnimeFile(File(values['--pkg']!), animePluginByteLimit))
      : await loadAnimePlugin(Directory(dir));
  if (package.script == null) throw const FormatException('此操作需要脚本扩展');
  final method = values['--op'];
  if (method == null) {
    await _runSuite(package, values['--suite'] ?? path.join(dir!, 'samples', 'suite.json'));
    return {'result': 'ok', 'id': package.manifest.id};
  }
  final input = values.containsKey('--query')
      ? {'keyword': values['--query']}
      : _object(jsonDecode(values['--input'] ?? '{}'));
  final fixture = values['--fixture'];
  final replay = values.containsKey('--live') ? null : _Replay(fixture == null ? const {} : await _read(fixture));
  final executor = replay?.open() ?? AnimeScriptArbiter(onBeforeRequest: () => true);
  final watch = Stopwatch()..start();
  try {
    final output = await _call(executor, package, method, input);
    replay?.check(complete: true);
    return {'op': method, 'elapsedMs': watch.elapsedMilliseconds, 'result': _summary(output)};
  } on AnimeScriptException {
    replay?.check();
    rethrow;
  } finally {
    await executor.close();
  }
}

Future<void> main(List<String> arguments) async {
  try {
    stdout.writeln(jsonEncode(await runAnimeCommand(arguments)));
  } on AnimeScriptException catch (error) {
    stderr.writeln(jsonEncode({'error': error.code.name}));
    exitCode = 1;
  } catch (error) {
    stderr.writeln(error is FormatException && error.source == null ? error.message : '运行失败 ${error.runtimeType}');
    exitCode = identical(error, _usage) ? 64 : 1;
  }
}
