// [人工决策-2026-12-23 19:05:06] D3 兼容 Level 10 数据规则。
// 此层只计算请求和解析离线响应，网络策略、授权与重定向由调用方处理。
import 'dart:convert';

import 'package:html/dom.dart' show Element, Node, Text;
import 'package:superxd/domain/anime_xpath.dart';

typedef _Json = Map<String, Object?>;

/// [人工决策-2026-12-24 17:20:00] 在线目录和本地批量导入共用容量。
const animeKazumiRuleLimit = 500;
const animeRuleResultLimit = AnimeXPath.maxResults;

typedef AnimeKazumiOffer = ({
  String name,
  String version,
  String author,
  bool useNativePlayer,
  bool antiCrawlerEnabled,
  DateTime? lastUpdate,
});

_Json _object(Object? value) => switch (value) {
  null => const {},
  _Json map => map,
  _ => throw const FormatException('规则字段应为对象'),
};

extension on _Json {
  String string(String key, [String fallback = '']) => switch (this[key]) {
    null => fallback,
    String s => s,
    _ => throw FormatException('$key 应为字符串'),
  };

  bool flag(String key, [bool fallback = false]) => switch (this[key]) {
    null => fallback,
    bool b => b,
    _ => throw FormatException('$key 应为布尔值'),
  };

  int captchaCode(String key) => switch (this[key]) {
    null => 1,
    int n when n >= 1 && n <= 3 => n,
    _ => throw FormatException('$key 应为 1 至 3 的整数'),
  };

  _Json child(String key) => _object(this[key]);
}

class AnimeKazumiRule {
  const AnimeKazumiRule({
    this.api = '10',
    this.type = 'anime',
    this.name = '',
    this.version = '',
    this.muliSources = true,
    this.useWebview = true,
    this.useNativePlayer = true,
    this.usePost = false,
    this.useLegacyParser = false,
    this.adBlocker = false,
    this.userAgent = '',
    this.baseUrl = '',
    this.searchUrl = '',
    this.searchList = '',
    this.searchName = '',
    this.searchResult = '',
    this.chapterRoads = '',
    this.chapterResult = '',
    this.referer = '',
    this.searchMode = 'xpath',
    this.chapterMode = 'xpath',
    this.searchApiConfig = const AnimeSearchApiConfig(),
    this.chapterApiConfig = const AnimeChapterApiConfig(),
    this.antiCrawlerConfig = const AnimeAntiCrawlerConfig(),
  });

  factory AnimeKazumiRule.fromJson(Map<String, Object?> json) {
    final api = _scalar(json['api']);
    final config = AnimeKazumiRule(
      api: api.isEmpty ? '1' : api,
      type: json.string('type', 'anime'),
      name: json.string('name'),
      version: _scalar(json['version']),
      muliSources: json.flag('muliSources', true),
      useWebview: json.flag('useWebview', true),
      useNativePlayer: json.flag('useNativePlayer', true),
      usePost: json.flag('usePost'),
      useLegacyParser: json.flag('useLegacyParser'),
      adBlocker: json.flag('adBlocker'),
      userAgent: json.string('userAgent'),
      baseUrl: json.string('baseURL'),
      searchUrl: json.string('searchURL'),
      searchList: json.string('searchList'),
      searchName: json.string('searchName'),
      searchResult: json.string('searchResult'),
      chapterRoads: json.string('chapterRoads'),
      chapterResult: json.string('chapterResult'),
      referer: json.string('referer'),
      searchMode: json.string('searchMode', 'xpath'),
      chapterMode: json.string('chapterMode', 'xpath'),
      searchApiConfig: AnimeSearchApiConfig.fromJson(
        json.child('searchApiConfig'),
      ),
      chapterApiConfig: AnimeChapterApiConfig.fromJson(
        json.child('chapterApiConfig'),
      ),
      antiCrawlerConfig: AnimeAntiCrawlerConfig.fromJson(
        json.child('antiCrawlerConfig'),
      ),
    );
    if ((int.tryParse(config.api) ?? 0) < 1) {
      throw const FormatException('规则兼容等级无效');
    }
    return config;
  }

  final String api,
      type,
      name,
      version,
      userAgent,
      baseUrl,
      searchUrl,
      searchList,
      searchName,
      searchResult,
      chapterRoads,
      chapterResult,
      referer,
      searchMode,
      chapterMode;
  final bool muliSources,
      useWebview,
      useNativePlayer,
      usePost,
      useLegacyParser,
      adBlocker;
  final AnimeSearchApiConfig searchApiConfig;
  final AnimeChapterApiConfig chapterApiConfig;
  final AnimeAntiCrawlerConfig antiCrawlerConfig;

  bool get requiresNewerEngine => (int.tryParse(api) ?? 11) > 10;

  List<String> get warnings => [
    if (requiresNewerEngine) '规则需要更高的兼容等级',
    if (antiCrawlerConfig.scriptBlocked) '已禁用规则中的验证脚本，请手动验证',
  ];

  void _checkLevel() {
    if (requiresNewerEngine) throw const FormatException('不支持此规则兼容等级');
  }

  Map<String, Object?> toJson() => {
    'api': api,
    'type': type,
    'name': name,
    'version': version,
    'muliSources': muliSources,
    'useWebview': useWebview,
    'useNativePlayer': useNativePlayer,
    'usePost': usePost,
    'useLegacyParser': useLegacyParser,
    'adBlocker': adBlocker,
    'userAgent': userAgent,
    'baseURL': baseUrl,
    'searchURL': searchUrl,
    'searchList': searchList,
    'searchName': searchName,
    'searchResult': searchResult,
    'chapterRoads': chapterRoads,
    'chapterResult': chapterResult,
    'referer': referer,
    'searchMode': searchMode,
    'chapterMode': chapterMode,
    'searchApiConfig': searchApiConfig.toJson(),
    'chapterApiConfig': chapterApiConfig.toJson(),
    'antiCrawlerConfig': antiCrawlerConfig.toJson(),
  };
}

class AnimeApiRequestConfig {
  const AnimeApiRequestConfig({
    this.method = 'GET',
    this.url = '',
    this.headers = const {},
    this.query = const {},
    this.bodyType = 'none',
    this.body,
  });

  factory AnimeApiRequestConfig.fromJson(Map<String, Object?> json) {
    final config = AnimeApiRequestConfig(
      method: json.string('method', 'GET').toUpperCase(),
      url: json.string('url'),
      headers: Map.unmodifiable(json.child('headers')),
      query: Map.unmodifiable(json.child('query')),
      bodyType: json.string('bodyType', 'none'),
      body: json['body'],
    );
    config._validate();
    return config;
  }

  final String method, url, bodyType;
  final Map<String, Object?> headers, query;
  final Object? body;

  void _validate() {
    if (method != 'GET' && method != 'POST') {
      throw const FormatException('请求方法无效');
    }
    if (bodyType != 'none' && bodyType != 'json' && bodyType != 'form') {
      throw const FormatException('请求体类型无效');
    }
  }

  Map<String, Object?> toJson() => {
    'method': method,
    'url': url,
    'headers': headers,
    'query': query,
    'bodyType': bodyType,
    'body': body,
  };
}

class AnimeSearchApiConfig {
  const AnimeSearchApiConfig({
    this.request = const AnimeApiRequestConfig(),
    this.listPath = r'$.data[*]',
    this.namePath = r'$.name',
    this.sourcePath = r'$.url',
    this.sourceTemplate = '',
  });

  factory AnimeSearchApiConfig.fromJson(Map<String, Object?> json) {
    final config = AnimeSearchApiConfig(
      request: AnimeApiRequestConfig.fromJson(json.child('request')),
      listPath: json.string('listPath', r'$.data[*]'),
      namePath: json.string('namePath', r'$.name'),
      sourcePath: json.string('sourcePath', r'$.url'),
      sourceTemplate: json.string('sourceTemplate'),
    );
    config._validate();
    return config;
  }

  final AnimeApiRequestConfig request;
  final String listPath, namePath, sourcePath, sourceTemplate;

  void _validate() {
    for (final path in [listPath, namePath, sourcePath]) {
      _parsePath(path);
    }
    if (sourceTemplate.isNotEmpty && !_hasSource(sourceTemplate)) {
      throw const FormatException('来源模板缺少 @source');
    }
  }

  Map<String, Object?> toJson() => {
    'request': request.toJson(),
    'listPath': listPath,
    'namePath': namePath,
    'sourcePath': sourcePath,
    'sourceTemplate': sourceTemplate,
  };
}

class AnimeChapterApiConfig {
  const AnimeChapterApiConfig({
    this.request = const AnimeApiRequestConfig(),
    this.format = 'nested',
    this.roadsPath = r'$.data.roads[*]',
    this.roadNamePath = r'$.name',
    this.episodesPath = r'$.episodes[*]',
    this.episodeNamePath = r'$.name',
    this.episodeUrlPath = r'$.url',
    this.roadNamesPath = '',
    this.roadEpisodesPath = '',
    this.roadSeparator = r'$$$',
    this.episodeSeparator = '#',
    this.fieldSeparator = r'$',
    this.variables = const {},
    this.episodePage,
  });

  factory AnimeChapterApiConfig.fromJson(Map<String, Object?> json) {
    final variables = json.child('variables');
    final config = AnimeChapterApiConfig(
      request: AnimeApiRequestConfig.fromJson(json.child('request')),
      format: json.string('format', 'nested'),
      roadsPath: json.string('roadsPath', r'$.data.roads[*]'),
      roadNamePath: json.string('roadNamePath', r'$.name'),
      episodesPath: json.string('episodesPath', r'$.episodes[*]'),
      episodeNamePath: json.string('episodeNamePath', r'$.name'),
      episodeUrlPath: json.string('episodeUrlPath', r'$.url'),
      roadNamesPath: json.string('roadNamesPath'),
      roadEpisodesPath: json.string('roadEpisodesPath'),
      roadSeparator: json.string('roadSeparator', r'$$$'),
      episodeSeparator: json.string('episodeSeparator', '#'),
      fieldSeparator: json.string('fieldSeparator', r'$'),
      variables: Map.unmodifiable({
        for (final key in variables.keys) key: variables.string(key),
      }),
      episodePage: json['episodePage'] == null
          ? null
          : AnimeEpisodePageConfig.fromJson(json.child('episodePage')),
    );
    config._validate();
    return config;
  }

  final AnimeApiRequestConfig request;
  final String format,
      roadsPath,
      roadNamePath,
      episodesPath,
      episodeNamePath,
      episodeUrlPath,
      roadNamesPath,
      roadEpisodesPath,
      roadSeparator,
      episodeSeparator,
      fieldSeparator;
  final Map<String, String> variables;
  final AnimeEpisodePageConfig? episodePage;

  void _validate() {
    if (format != 'nested' && format != 'delimited') {
      throw const FormatException('分集格式无效');
    }
    if (format == 'delimited' &&
        (roadSeparator.isEmpty ||
            episodeSeparator.isEmpty ||
            fieldSeparator.isEmpty)) {
      throw const FormatException('分隔符不能为空');
    }
    if ([
      roadSeparator,
      episodeSeparator,
      fieldSeparator,
    ].any((s) => s.length > 64)) {
      throw const FormatException('分隔符过长');
    }
    if (variables.length > 64) throw const FormatException('分集变量过多');
    for (final path in [
      roadsPath,
      roadNamePath,
      episodesPath,
      episodeNamePath,
      episodeUrlPath,
      roadNamesPath,
      roadEpisodesPath,
      ...variables.values,
    ]) {
      if (path.isNotEmpty) _parsePath(path);
    }
  }

  Map<String, Object?> toJson() => {
    'request': request.toJson(),
    'format': format,
    'roadsPath': roadsPath,
    'roadNamePath': roadNamePath,
    'episodesPath': episodesPath,
    'episodeNamePath': episodeNamePath,
    'episodeUrlPath': episodeUrlPath,
    'roadNamesPath': roadNamesPath,
    'roadEpisodesPath': roadEpisodesPath,
    'roadSeparator': roadSeparator,
    'episodeSeparator': episodeSeparator,
    'fieldSeparator': fieldSeparator,
    'variables': variables,
    'episodePage': episodePage?.toJson(),
  };
}

class AnimeEpisodePageConfig {
  const AnimeEpisodePageConfig({this.url = '', this.query = const {}});

  factory AnimeEpisodePageConfig.fromJson(Map<String, Object?> json) {
    final config = AnimeEpisodePageConfig(
      url: json.string('url'),
      query: Map.unmodifiable(json.child('query')),
    );
    return config;
  }

  final String url;
  final Map<String, Object?> query;

  Map<String, Object?> toJson() => {'url': url, 'query': query};
}

class AnimeAntiCrawlerConfig {
  const AnimeAntiCrawlerConfig({
    this.enabled = false,
    this.captchaType = 1,
    this.captchaImage = '',
    this.captchaInput = '',
    this.captchaButton = '',
    this.captchaDetectType = 1,
    this.captchaDetectValue = '',
    this.captchaScript = '',
  });

  factory AnimeAntiCrawlerConfig.fromJson(Map<String, Object?> json) {
    final config = AnimeAntiCrawlerConfig(
      enabled: json.flag('enabled'),
      captchaType: json.captchaCode('captchaType'),
      captchaImage: json.string('captchaImage'),
      captchaInput: json.string('captchaInput'),
      captchaButton: json.string('captchaButton'),
      captchaDetectType: json.captchaCode('captchaDetectType'),
      captchaDetectValue: json.string('captchaDetectValue'),
      captchaScript: json.string('captchaScript'),
    );
    return config;
  }

  final bool enabled;
  final int captchaType, captchaDetectType;
  final String captchaImage,
      captchaInput,
      captchaButton,
      captchaDetectValue,
      captchaScript;

  // [人工决策-2026-12-23 19:05:06] D5 仅作规则往返和告警，禁止执行或传入验证窗口。
  bool get scriptBlocked => captchaScript.isNotEmpty;

  Map<String, Object?> toJson() => {
    'enabled': enabled,
    'captchaType': captchaType,
    'captchaImage': captchaImage,
    'captchaInput': captchaInput,
    'captchaButton': captchaButton,
    'captchaDetectType': captchaDetectType,
    'captchaDetectValue': captchaDetectValue,
    'captchaScript': captchaScript,
  };
}

// 仅识别规则协议的五种路径段。单独解析避免把过滤器、脚本或递归下降
// 传给通用 JSONPath 实现。null 表示数组通配，字符串 '*' 仍为普通键。
final _segment = RegExp(
  r'''\.([A-Za-z_][A-Za-z0-9_]*)|\[(?:(0|[1-9]\d*)|\*|'([^'\\\x00-\x1f]+)'|"([^"\\\x00-\x1f]+)")\]''',
);

List<Object?> _parsePath(String path) {
  const error = FormatException('不支持的 JSONPath');
  if (path.length > 512 || !path.startsWith(r'$')) throw error;
  final steps = <Object?>[];
  for (var i = 1; i < path.length;) {
    final match = _segment.matchAsPrefix(path, i);
    if (match == null || steps.length >= 32) throw error;
    final index = match[2];
    steps.add(
      index == null
          ? match[1] ?? match[3] ?? match[4]
          : int.tryParse(index) ?? (throw error),
    );
    i = match.end;
  }
  return steps;
}

String _scalar(Object? value) => switch (value) {
  String s => s.trim(),
  num n when n.isFinite => n.toString(),
  bool b => b.toString(),
  _ => '',
};

const _maxResponseBytes = 4 * 1024 * 1024;

List<Object?> queryAnimeJsonPath(Object? root, String path) =>
    _Paths().select(root, path);

class _Paths {
  final _compiled = <String, List<Object?>>{};
  int _remaining = 50 * animeRuleResultLimit;

  List<Object?> select(Object? root, String path) {
    final steps = _compiled.putIfAbsent(path, () => _parsePath(path));
    var nodes = [root];
    for (final step in steps) {
      final next = <Object?>[];
      for (final node in nodes) {
        if (--_remaining < 0) throw const FormatException('JSONPath 访问过多');
        if (step is String && node is _Json && node.containsKey(step)) {
          next.add(node[step]);
        } else if (node is List<Object?>) {
          if (step == null) {
            if (node.length > animeRuleResultLimit - next.length) {
              throw const FormatException('JSONPath 结果过多');
            }
            next.addAll(node);
          } else if (step is int && step < node.length) {
            next.add(node[step]);
          }
        }
      }
      nodes = next;
    }
    return nodes;
  }

  String first(Object? root, String path) =>
      path.isEmpty ? '' : _scalar(select(root, path).firstOrNull);
}

/// 预检原文，避免大量空对象、极深的请求体或重编码丢掉的空白绕过上限。
void _checkJsonStructure(String text, {bool rules = false}) {
  var containers = 0, separators = 0;
  var depth = 0;
  var count = 0;
  var start = 0;
  var inString = false;
  final array = text.startsWith('[');
  final itemDepth = array ? 1 : 0;
  for (var i = 0; i < text.length; i++) {
    final c = text.codeUnitAt(i);
    if (inString) {
      if (c == 92) {
        i++;
      } else if (c == 34) {
        inString = false;
      }
      continue;
    }
    if (rules && depth == itemDepth && c > 32 && c != 44 && c != 93) {
      if (c != 123 || ++count > animeKazumiRuleLimit) {
        throw const FormatException('规则应为对象，每批最多 $animeKazumiRuleLimit 条');
      }
      start = i;
    }
    if (c == 34) {
      inString = true;
    } else if (c == 123 || c == 91) {
      if (++depth > 64 || ++containers > 50000) {
        throw const FormatException('JSON 结构过大');
      }
    } else if (c == 44 && ++separators > 200000) {
      throw const FormatException('JSON 条目过多');
    } else if (c == 125 || c == 93) {
      if (--depth == itemDepth && rules) {
        _checkRuleBytes(text.substring(start, i + 1), _maxRuleBytes);
      }
      if (depth < 0) throw const FormatException('JSON 括号不匹配');
    }
  }
}

Object? _decodeResponse(String body) {
  if (body.length > _maxResponseBytes ||
      utf8.encode(body).length > _maxResponseBytes) {
    throw const FormatException('JSON 响应过大');
  }
  _checkJsonStructure(body);
  try {
    return jsonDecode(body);
  } on FormatException {
    throw const FormatException('JSON 响应格式错误');
  }
}

final _variable = RegExp(r'@([a-zA-Z_][a-zA-Z0-9_]*)');
bool _hasSource(String text) =>
    _variable.allMatches(text).any((m) => m[1] == 'source');
final _headerName = RegExp(r"^[!#$%&'*+\-.^_\x60|~0-9a-zA-Z]+$");
final _control = RegExp(r'[\x00-\x1f\x7f]');

/// 模板中的每个占位符只替换一次，替换结果永不再次解释。
/// 单个请求限 128 Ki 字符，整批分集复用总预算，避免小模板放大成大输出。
class _RenderBudget {
  _RenderBudget([this.remaining = 128 * 1024]);
  int remaining;

  void spend(int units) {
    remaining -= units;
    if (remaining < 0) throw const FormatException('规则模板展开过大');
  }
}

class _Render {
  _Render(this.vars, this.budget);
  final _Json vars;
  final _RenderBudget budget;

  Object variable(String name) =>
      vars[name] ?? (throw const FormatException('模板缺少必要变量'));

  String text(String input, {bool url = false}) {
    budget.spend(input.length);
    return input.replaceAllMapped(_variable, (match) {
      final raw = variable(match[1]!).toString();
      budget.spend(raw.length);
      return url ? Uri.encodeComponent(raw) : raw;
    });
  }

  Object? value(Object? input, [int depth = 0]) {
    if (depth > 32) throw const FormatException('规则模板嵌套过深');
    budget.spend(1);
    if (input is String) {
      final match = _variable.matchAsPrefix(input);
      if (match != null && match.end == input.length) {
        final raw = variable(match[1]!);
        budget.spend(raw.toString().length);
        return raw;
      }
      return text(input);
    }
    if (input is List<Object?>) {
      return [for (final item in input) value(item, depth + 1)];
    }
    if (input is _Json) {
      final result = <String, Object?>{};
      for (final entry in input.entries) {
        budget.spend(entry.key.length);
        result[entry.key] = value(entry.value, depth + 1);
      }
      return result;
    }
    return input;
  }

  Map<String, String> fields(_Json template) {
    final rendered = value(template) as _Json;
    return {
      for (final entry in rendered.entries)
        entry.key: switch (entry.value) {
          null => '',
          _Json map => jsonEncode(map),
          List<Object?> list => jsonEncode(list),
          final scalar => scalar.toString(),
        },
    };
  }

  Uri url(String template, _Json query, {Uri? base}) {
    final uri = _webUri(text(template, url: true), base);
    if (uri == null) throw const FormatException('请求地址无效');
    if (query.isEmpty) return uri;
    final extra = fields(query);
    try {
      return uri.replace(
        queryParameters: {...uri.queryParametersAll, ...extra},
      );
    } on FormatException {
      throw const FormatException('查询参数编码无效');
    }
  }
}

Uri? _webUri(String raw, [Uri? base]) {
  if (raw.length > 16384 || _control.hasMatch(raw)) return null;
  raw = raw.trim();
  if (raw.isEmpty || raw == '#') return null;
  try {
    var address = Uri.parse(raw);
    if (base != null) {
      address = base.resolveUri(address);
      if (address.host == base.host &&
          address.scheme == 'http' &&
          base.scheme == 'https' &&
          ((!base.hasPort && !address.hasPort) || address.port == base.port)) {
        address = address.replace(scheme: base.scheme);
      }
    }
    if ((address.scheme != 'http' && address.scheme != 'https') ||
        address.host.isEmpty ||
        address.userInfo.isNotEmpty ||
        address.port < 1 ||
        address.port > 65535) {
      return null;
    }
    if (address.hasFragment && address.fragment.isEmpty) {
      address = address.removeFragment();
    }
    if (address.hasQuery && address.query.isEmpty) {
      address = Uri.parse(address.toString().replaceFirst('?', ''));
    }
    return address;
  } on FormatException {
    return null;
  }
}

/// 请求值保持结构化，交给调用方按 [bodyType] 编码。
class AnimeRuleRequest {
  const AnimeRuleRequest(
    this.url, {
    this.method = 'GET',
    this.headers = const {},
    this.bodyType = 'none',
    this.body,
  });

  final Uri url;
  final String method, bodyType;
  final Map<String, String> headers;
  final Object? body;
}

AnimeRuleRequest _apiRequest(AnimeApiRequestConfig request, _Json vars) {
  request._validate();
  final renderer = _Render(vars, _RenderBudget());
  final url = renderer.url(request.url, request.query);
  final headers = renderer.fields(request.headers);
  for (final header in headers.entries) {
    if (!_headerName.hasMatch(header.key) || _control.hasMatch(header.value)) {
      throw const FormatException('请求头无效');
    }
  }
  final bodyType = request.method == 'POST' ? request.bodyType : 'none';
  final body = switch (bodyType) {
    'json' => renderer.value(request.body),
    'form' => renderer.fields(_object(request.body)),
    _ => null,
  };
  return AnimeRuleRequest(
    url,
    method: request.method,
    headers: headers,
    bodyType: bodyType,
    body: body,
  );
}

AnimeRuleRequest buildSearchRequest(AnimeKazumiRule rule, String keyword) {
  rule._checkLevel();
  if (rule.searchMode == 'api') {
    return _apiRequest(rule.searchApiConfig.request, {'keyword': keyword});
  }
  if (keyword.length > 16384) throw const FormatException('搜索词过长');
  final render = _Render({
    'keyword': Uri.encodeQueryComponent(keyword),
  }, _RenderBudget());
  final raw = render.text(rule.searchUrl);
  final url = _webUri(raw, _webUri(rule.baseUrl));
  if (url == null) throw const FormatException('搜索地址无效');
  if (!rule.usePost) return AnimeRuleRequest(url);
  try {
    return AnimeRuleRequest(
      Uri.parse(url.removeFragment().toString().split('?').first),
      method: 'POST',
      bodyType: 'form',
      body: url.queryParameters,
    );
  } on FormatException {
    throw const FormatException('表单参数编码无效');
  }
}

AnimeRuleRequest buildChaptersRequest(AnimeKazumiRule rule, String sourceRef) {
  rule._checkLevel();
  if (sourceRef.trim().isEmpty) throw const FormatException('缺少来源');
  if (rule.chapterMode == 'api') {
    return _apiRequest(rule.chapterApiConfig.request, {'source': sourceRef});
  }
  final url = _webUri(sourceRef, _webUri(rule.baseUrl));
  if (url == null) throw const FormatException('分集地址无效');
  return AnimeRuleRequest(url);
}

/// 分步诊断不记录响应正文、请求头、用户输入或 URL。
class AnimeRuleTrace {
  const AnimeRuleTrace(this.step, this.count, this.message);

  final String step, message;
  final int count;
}

class AnimeRuleSearchItem {
  const AnimeRuleSearchItem(this.name, this.sourceRef);

  final String name, sourceRef;
}

class AnimeRuleSearchResult {
  const AnimeRuleSearchResult(
    this.items,
    this.trace, {
    this.captchaDetected = false,
  });

  final List<AnimeRuleSearchItem> items;
  final List<AnimeRuleTrace> trace;
  final bool captchaDetected;
}

enum AnimeEpisodeKind { regular, special, ova, movie, trailer, unknown }

class AnimeRuleEpisode {
  const AnimeRuleEpisode(this.name, this.url, this.number, this.kind);

  final String name, url;
  final double? number;
  final AnimeEpisodeKind kind;
}

class AnimeRuleRoad {
  const AnimeRuleRoad(this.name, this.episodes);

  final String name;
  final List<AnimeRuleEpisode> episodes;
}

class AnimeRuleChaptersResult {
  const AnimeRuleChaptersResult(this.roads, this.trace);

  final List<AnimeRuleRoad> roads;
  final List<AnimeRuleTrace> trace;
}

List<AnimeRuleTrace> _trace(
  AnimeKazumiRule rule,
  String stage,
  String mode,
) => [
  AnimeRuleTrace(stage, 1, mode == 'api' ? '解析 JSON' : '解析 HTML'),
  for (final warning in rule.warnings) AnimeRuleTrace('warning', 1, warning),
];

/// 在线网关与离线规则测试共用。只检查 HTML 前缀，不因普通结果提及“验证码”就拦截。
bool animeIsCaptchaPage(String html) {
  final prefix = html
      .substring(0, html.length.clamp(0, 64 << 10))
      .trimLeft()
      .toLowerCase();
  if (prefix.startsWith('{') || prefix.startsWith('[')) return false;
  return prefix.contains('_cf_chl_opt') ||
      prefix.contains('cf-chl-widget') ||
      prefix.contains('/cdn-cgi/challenge-platform/') ||
      prefix.contains('<title>just a moment') ||
      prefix.contains('<title>attention required') ||
      prefix.contains('verify you are human') ||
      prefix.contains('cf-turnstile') ||
      prefix.contains('g-recaptcha') ||
      prefix.contains('h-captcha') ||
      prefix.contains('<title>captcha') ||
      prefix.contains('<title>人机验证') ||
      prefix.contains('<title>安全验证') ||
      prefix.contains('搜索验证') ||
      prefix.contains('输入验证码');
}

/// 错误页和分集页不一定符合搜索协议。只跑规则的验证检测，按需解析 DOM。
bool detectAnimeRuleCaptcha(AnimeKazumiRule rule, String body) =>
    _detectCaptcha(rule.antiCrawlerConfig, AnimeXPath(), null, body, []);

// 转义和字符类是单个原子，不能把其中的括号或星号当成分组和量词。
final _captchaTokens = RegExp(
  r'\\.|\[(?:\\.|[^\]\\])*\]|\(\?:|\(\?|\{(\d+)(?:,(\d*))?\}|.',
  dotAll: true,
);
final _literalBranch = RegExp(r'^[\w\u4e00-\u9fff-]+$');
final _literalGroup = RegExp(r'^\((?:\?:)?[\w\u4e00-\u9fff|-]+\)$');

// 重复分支只接收没有前缀歧义的字面量，例如 verify|valid，拒绝 a|aa。
bool _disjointBranches(String group) {
  final options = group.split('|')..sort();
  for (final (index, option) in options.indexed) {
    if (!_literalBranch.hasMatch(option) ||
        index > 0 && option.startsWith(options[index - 1])) {
      return false;
    }
  }
  return true;
}

// 两个大范围量词之间须有前一个重复项不能吞掉的分隔符。
bool _separatedRepeats(String atom, String separator) {
  if (separator.isEmpty || separator != RegExp.escape(separator)) return false;
  if (_literalBranch.hasMatch(atom) || _literalGroup.hasMatch(atom)) {
    return !atom.contains(separator[0]);
  }
  return const [r'\s', r'\d', r'\w'].contains(atom) &&
      !RegExp(atom).hasMatch(separator[0]);
}

bool _safeCaptchaPattern(String pattern) {
  if (pattern.length > AnimeXPath.maxExprLength) return false;
  final groups = <({int start, int body, int repeats, int branches})>[];
  var repeats = 0, branches = 0, paths = 1, wide = 0;
  var lastWideEnd = -1, atomStart = 0;
  var lastWideAtom = '';
  var repeatable = true;
  for (final match in _captchaTokens.allMatches(pattern)) {
    final token = match[0]!;
    if (token == '(?' ||
        token.startsWith(r'\k') ||
        token.startsWith(r'\') &&
            token.length == 2 &&
            int.tryParse(token[1]) != null) {
      return false;
    }
    if (token == '(' || token == '(?:') {
      groups.add((
        start: match.start,
        body: match.end,
        repeats: repeats,
        branches: branches,
      ));
    } else if (token == ')') {
      if (groups.isEmpty) return false;
      final group = groups.removeLast();
      // 组内已有量词，或分支可在同一位置匹配时，不允许再对整组重复。
      repeatable =
          group.repeats == repeats &&
          (group.branches == branches ||
              _disjointBranches(pattern.substring(group.body, match.start)));
      atomStart = group.start;
      continue;
    } else if (token == '|') {
      branches++;
      paths *= 2;
    } else if (token == '+' ||
        token == '*' ||
        token == '?' ||
        match[1] != null) {
      if (!repeatable) return false;
      repeats++;
      final min = int.tryParse(match[1] ?? '0');
      final max = switch (token) {
        '+' || '*' => null,
        '?' => 1,
        _ when match[2] == '' => null,
        _ => int.tryParse(match[2] ?? match[1]!) ?? -1,
      };
      if (min == null || min > 512 || max != null && (max < min || max > 512)) {
        return false;
      }
      if (max == null || max - min > 8) {
        if (++wide > 2 || atomStart <= lastWideEnd) return false;
        if (wide == 2 &&
            !_separatedRepeats(
              lastWideAtom,
              pattern.substring(lastWideEnd, atomStart),
            )) {
          return false;
        }
        lastWideAtom = pattern.substring(atomStart, match.start);
        lastWideEnd = match.end;
      } else {
        paths *= max - min + 1;
      }
    }
    if (paths > 32) return false;
    atomStart = match.start;
    repeatable = true;
  }
  return groups.isEmpty;
}

bool _detectCaptcha(
  AnimeAntiCrawlerConfig config,
  AnimeXPath xpath,
  Node? document,
  String body,
  List<AnimeRuleTrace> trace,
) {
  if (!config.enabled) return false;
  final pattern = config.captchaDetectValue;
  if (config.captchaDetectType == 1) {
    final paths = pattern.isNotEmpty
        ? [pattern]
        : [config.captchaImage, config.captchaInput, config.captchaButton];
    late final root = document ?? parseAnimeHtml(body);
    return paths.any(
      (path) => path.isNotEmpty && xpath.queryNodes(root, path).isNotEmpty,
    );
  }
  if (pattern.isEmpty) return false;
  if (config.captchaDetectType == 2) {
    if (pattern.length > AnimeXPath.maxExprLength) {
      throw const FormatException('验证文本过长');
    }
    return body.toLowerCase().contains(pattern.toLowerCase());
  }
  // [人工决策-2026-12-24 17:20:00] 允许分组和量词检测验证页，仅提示用户手动完成。
  // 限制表达式及扫描窗口，线上响应另有解析 isolate 限时。
  if (_safeCaptchaPattern(pattern)) {
    try {
      const limit = 128 * 1024;
      return RegExp(pattern)
          .hasMatch(body.length <= limit ? body : body.substring(0, limit));
    } on FormatException {
      // 与不受支持的表达式统一降级为手动检查。
    }
  }
  trace.add(const AnimeRuleTrace('warning', 1, '验证表达式不受支持，请手动检查'));
  return false;
}

AnimeRuleSearchResult parseSearchResponse(
  AnimeKazumiRule rule,
  String body,
  Uri requestUrl,
) {
  rule._checkLevel();
  final trace = _trace(rule, 'search', rule.searchMode);
  final items = <AnimeRuleSearchItem>[];
  final budget = _RenderBudget(_maxResponseBytes);
  var skipped = 0;

  void add(String name, String source) {
    name = name.trim();
    source = source.trim();
    if (name.isEmpty || source.isEmpty) {
      skipped++;
      return;
    }
    final template = rule.searchApiConfig.sourceTemplate;
    if (rule.searchMode == 'api' && template.isNotEmpty) {
      source = _Render({'source': source}, budget).text(template, url: true);
    }
    if (rule.chapterMode != 'api' ||
        (rule.searchMode == 'api' && template.isNotEmpty)) {
      final url = _webUri(source, requestUrl);
      if (url == null) {
        skipped++;
        return;
      }
      source = url.toString();
    }
    budget.spend(name.length + source.length);
    items.add(AnimeRuleSearchItem(name, source));
  }

  final api = rule.searchMode == 'api';
  final xpath = AnimeXPath();
  final document = !api || body.trimLeft().startsWith('<')
      ? parseAnimeHtml(body)
      : null;
  if (document != null &&
      (animeIsCaptchaPage(body) ||
          _detectCaptcha(
            rule.antiCrawlerConfig,
            xpath,
            document,
            body,
            trace,
          ))) {
    trace.add(const AnimeRuleTrace('captcha', 1, '需要手动验证'));
    return AnimeRuleSearchResult(const [], trace, captchaDetected: true);
  }
  if (api) {
    final config = rule.searchApiConfig;
    config._validate();
    final paths = _Paths();
    final rows = paths.select(_decodeResponse(body), config.listPath);
    trace.add(AnimeRuleTrace('listPath', rows.length, '匹配条目'));
    for (final row in rows) {
      add(
        paths.first(row, config.namePath),
        paths.first(row, config.sourcePath),
      );
    }
  } else {
    final rows = xpath.queryNodes(document!, rule.searchList);
    trace.add(AnimeRuleTrace('searchList', rows.length, '匹配条目'));
    for (final row in rows) {
      add(
        xpath.queryText(row, rule.searchName.isEmpty ? '.' : rule.searchName),
        xpath.queryAttr(
          row,
          rule.searchResult.isEmpty ? '.' : rule.searchResult,
          'href',
        ),
      );
    }
  }
  if (skipped > 0) trace.add(AnimeRuleTrace('skip', skipped, '缺少名称或有效来源'));
  trace.add(AnimeRuleTrace('items', items.length, '有效搜索结果'));
  return AnimeRuleSearchResult(items, trace);
}

// 无状态解析器支持从请求路径或查询恢复简单来源。POST 正文等不可逆
// 形式须由调用方把搜索结果的 sourceRef 一并传给 parseChaptersResponse。
String? _sourceFrom(AnimeApiRequestConfig request, Uri url) {
  String? extract(String template, String? value) {
    if (value == null || !_hasSource(template)) return null;
    final parts = template.split('@source');
    if (parts.length != 2 ||
        !value.startsWith(parts.first) ||
        !value.endsWith(parts.last) ||
        value.length <= parts.first.length + parts.last.length) {
      return null;
    }
    return value.substring(
      parts.first.length,
      value.length - parts.last.length,
    );
  }

  if (request.url.isEmpty) return null;
  try {
    final template = Uri.parse(request.url);
    for (final pair in {
      ...template.queryParameters,
      ...request.query,
    }.entries) {
      if (pair.value is! String) continue;
      final source = extract(
        pair.value as String,
        url.queryParameters[pair.key],
      );
      if (source != null) return source;
    }
    final parts = template.pathSegments;
    if (parts.length == url.pathSegments.length) {
      for (var i = 0; i < parts.length; i++) {
        final source = extract(parts[i], url.pathSegments[i]);
        if (source != null) return source;
      }
    }
  } on FormatException {
    return null;
  }
  return null;
}

final _space = RegExp(r'\s+');
final _number = RegExp(
  r'(?:第|(?:ep(?:isode)?|sp|ova|oad)[.-]?|^)(\d{1,6}(?:\.\d+)?)(?!\d)',
  caseSensitive: false,
);
final _special = RegExp(
  r'特别|特別|番外|特典|^sp(?:ecial)?(?:\d|$|[.-])',
  caseSensitive: false,
);
final _preview = RegExp(r'预告|預告|^pv|trailer', caseSensitive: false);
final _ova = RegExp('ova|oad', caseSensitive: false);
final _movie = RegExp('剧场|劇場|电影|電影|movie', caseSensitive: false);

AnimeRuleEpisode _episode(String title, String url, int index) {
  if (title.length > 4096) throw const FormatException('分集标题过长');
  final normalized = title.trim().replaceAll(_space, ' ');
  final name = normalized.isEmpty ? '第${index + 1}集' : normalized;
  // 分类型、认编号时仍兼容“第 2 集”“SP 01”，展示保留词间空格。
  final compact = normalized.replaceAll(' ', '');
  final halfWidth = compact.replaceAllMapped(
    RegExp('[０-９]'),
    (m) => String.fromCharCode(m[0]!.codeUnitAt(0) - 0xfee0),
  );
  // 空标题仅补展示文案，不能按列表下标猜出可同步的分集编号。
  final digits = compact.isEmpty ? null : _number.firstMatch(halfWidth)?[1];
  final number = digits == null ? null : double.tryParse(digits);
  final kind = switch (compact) {
    _ when _preview.hasMatch(compact) => AnimeEpisodeKind.trailer,
    _ when _movie.hasMatch(compact) => AnimeEpisodeKind.movie,
    _ when _ova.hasMatch(compact) => AnimeEpisodeKind.ova,
    _ when _special.hasMatch(compact) => AnimeEpisodeKind.special,
    _ when number != null => AnimeEpisodeKind.regular,
    _ => AnimeEpisodeKind.unknown,
  };
  return AnimeRuleEpisode(name, url, number, kind);
}

/// 按字面量增量拆分，避免把整份响应中的连续分隔符一次展开成一个大数组。
Iterable<String> _split(String input, String separator) sync* {
  var start = 0;
  for (var i = 0; i < animeRuleResultLimit; i++) {
    final end = input.indexOf(separator, start);
    if (end < 0) {
      yield input.substring(start);
      return;
    }
    yield input.substring(start, end);
    start = end + separator.length;
  }
  throw const FormatException('分隔列表过长');
}

typedef _Entry = ({String title, String raw, int index});
typedef _Road = ({String name, Iterable<_Entry> entries});

String _htmlRoadName(AnimeXPath xpath, Node road) {
  if (road is! Element || road.localName == 'a') return '';
  for (final attr in const [
    'data-road-name',
    'data-name',
    'data-title',
    'data-label',
    'title',
    'aria-label',
    'name',
    'data-road',
  ]) {
    final label = road.attributes[attr]?.trim();
    if (label != null && label.isNotEmpty) return label;
  }
  // 只取容器直属标题或文本，避免把整组分集名拼成线路名。
  const headings = {'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'legend'};
  const labels = {'title', 'road-name', 'road-title', 'line-name'};
  for (final node in road.nodes) {
    if (node is Text ||
        node is Element &&
            (headings.contains(node.localName) ||
                node.localName != 'a' && node.classes.any(labels.contains))) {
      final label = xpath.queryText(node, '.').trim();
      if (label.isNotEmpty) return label;
    }
  }
  return '';
}

Iterable<_Road> _htmlRoads(AnimeKazumiRule rule, String body) sync* {
  final xpath = AnimeXPath.chapters();
  final roads = xpath.queryNodes(parseAnimeHtml(body), rule.chapterRoads);
  for (final road in roads) {
    final anchors = xpath.queryNodes(road, rule.chapterResult);
    yield (
      name: _htmlRoadName(xpath, road),
      entries: anchors.indexed.map(
        (pair) => (
          index: pair.$1,
          title: xpath.queryText(pair.$2, '.'),
          raw: xpath.queryAttr(pair.$2, '.', 'href'),
        ),
      ),
    );
  }
}

Iterable<_Road> _apiRoads(
  AnimeChapterApiConfig config,
  Object? root,
  _Paths paths,
) sync* {
  if (config.format == 'nested') {
    final roads = config.roadsPath.isEmpty
        ? [root]
        : paths.select(root, config.roadsPath);
    for (final road in roads) {
      final episodes = paths.select(road, config.episodesPath);
      yield (
        name: paths.first(road, config.roadNamePath),
        entries: episodes.indexed.map(
          (pair) => (
            index: pair.$1,
            title: paths.first(pair.$2, config.episodeNamePath),
            raw: paths.first(pair.$2, config.episodeUrlPath),
          ),
        ),
      );
    }
    return;
  }
  Iterable<_Entry> entries(String text) sync* {
    for (final (index, entry) in _split(
      text,
      config.episodeSeparator,
    ).indexed) {
      final i = entry.indexOf(config.fieldSeparator);
      if (i < 0) continue;
      yield (
        index: index,
        title: entry.substring(0, i),
        raw: entry.substring(i + config.fieldSeparator.length).trim(),
      );
    }
  }

  final names = _split(
    paths.first(root, config.roadNamesPath),
    config.roadSeparator,
  ).iterator;
  final text = paths.first(root, config.roadEpisodesPath);
  for (final line in _split(text, config.roadSeparator)) {
    yield (
      name: names.moveNext() ? names.current.trim() : '',
      entries: entries(line),
    );
  }
}

AnimeRuleChaptersResult parseChaptersResponse(
  AnimeKazumiRule rule,
  String body,
  Uri requestUrl, {
  String? sourceRef,
}) {
  rule._checkLevel();
  final trace = _trace(rule, 'chapters', rule.chapterMode);
  final roads = <AnimeRuleRoad>[];
  final budget = _RenderBudget(_maxResponseBytes);
  final variables = <String, Object?>{};
  final Iterable<_Road> candidates;
  AnimeEpisodePageConfig? page;
  if (rule.chapterMode == 'api') {
    final config = rule.chapterApiConfig;
    config._validate();
    final paths = _Paths();
    final root = _decodeResponse(body);
    candidates = _apiRoads(config, root, paths);
    page = config.episodePage;
    if (page != null) {
      for (final v in config.variables.entries) {
        final value = paths.first(root, v.value);
        budget.spend(value.length);
        if (value.isNotEmpty) {
          variables[v.key.replaceFirst(RegExp('^@'), '')] = value;
        }
      }
      variables['source'] =
          sourceRef ?? _sourceFrom(config.request, requestUrl);
    }
  } else {
    candidates = _htmlRoads(rule, body);
  }
  var count = 0, skipped = 0, emptyRoads = 0;
  for (final (roadIndex, road) in candidates.indexed) {
    final episodes = <AnimeRuleEpisode>[];
    for (final entry in road.entries) {
      // [人工决策-2026-12-24 17:20:00] 逐线路限量，所有线路仍共享响应与模板预算。
      if (entry.index >= animeRuleResultLimit) {
        throw const FormatException('单条线路分集过多');
      }
      count++;
      Uri? url;
      if (page != null && page.url.isNotEmpty) {
        final renderer = _Render({
          ...variables,
          'episodeUrl': entry.raw.isEmpty ? null : entry.raw,
          'roadIndex': roadIndex,
          'roadNumber': roadIndex + 1,
          'episodeIndex': entry.index,
          'episodeNumber': entry.index + 1,
        }, budget);
        url = renderer.url(page.url, page.query, base: requestUrl);
      } else {
        url = _webUri(entry.raw, requestUrl);
      }
      // 此阶段只能确认播放入口，媒体类型由后续嗅探决定。
      if (url == null) {
        skipped++;
        continue;
      }
      final link = url.toString();
      budget.spend(link.length + entry.title.length);
      episodes.add(_episode(entry.title, link, episodes.length));
    }
    if (episodes.isEmpty) {
      emptyRoads++;
      continue;
    }
    final name = road.name.isEmpty ? '播放线路 ${roadIndex + 1}' : road.name;
    roads.add(AnimeRuleRoad(name, episodes));
  }
  trace.add(AnimeRuleTrace('episodes', count - skipped, '有效分集'));
  if (skipped > 0) trace.add(AnimeRuleTrace('skip', skipped, '缺少有效播放入口'));
  if (emptyRoads > 0) trace.add(AnimeRuleTrace('empty', emptyRoads, '跳过空线路'));
  trace.add(AnimeRuleTrace('roads', roads.length, '有效线路'));
  return AnimeRuleChaptersResult(roads, trace);
}

/// 剪贴板和文件共用同一批量限制。链接按解码后的 UTF-8 原文计单条大小。
const _maxRuleBytes = 128 * 1024;
const _maxBatchBytes = 2 * 1024 * 1024;

void _checkRuleBytes(String text, int limit) {
  if (text.length > limit || utf8.encode(text).length > limit) {
    throw const FormatException('规则数据超出大小限制');
  }
}

final _shareScheme = RegExp('kazumi://', caseSensitive: false);
final _escapedOctet = RegExp(r'%([0-9A-Fa-f]{2})');
final _base64Token = RegExp(r'[a-zA-Z0-9_+/\-=]+');

/// 只拼接换行折叠的编码，保留标准 Base64 的 '+'。普通空格分隔的说明不参与解码。
String _decodeRuleLink(String fragment) {
  const maxEncoded = ((_maxRuleBytes + 2) ~/ 3) * 4;
  final payload = StringBuffer();
  var offset = 0;
  var lastLine = 0;
  while (offset < fragment.length) {
    final c = fragment.codeUnitAt(offset);
    if (c == 10 || c == 13 || c == 9 || c == 32) {
      offset++;
      continue;
    }
    final match = _base64Token.matchAsPrefix(fragment, offset);
    if (match == null) break;
    lastLine = payload.length;
    payload.write(match[0]);
    if (payload.length > maxEncoded) {
      throw const FormatException('分享链接超出大小限制');
    }
    offset = match.end;
    if (fragment[offset - 1] == '=' ||
        offset == fragment.length ||
        fragment[offset] != '\r' && fragment[offset] != '\n') {
      break;
    }
  }

  String decode(String value) {
    final bytes = base64.decode(base64.normalize(value));
    if (bytes.length > _maxRuleBytes) {
      throw const FormatException('单条规则超出大小限制');
    }
    final json = utf8.decode(bytes).trim();
    if (!json.endsWith('}')) throw const FormatException('分享内容不是规则');
    return json;
  }

  final value = payload.toString();
  try {
    return decode(value);
  } on FormatException {
    // 无填充的链接后可能另起一行附上英文说明。最多补试一次，不逐前缀重解码。
    if (lastLine == 0) rethrow;
    return decode(value.substring(0, lastLine));
  }
}

/// 接受单条 JSON、JSON 数组或含一至多个分享链接的文本。
/// 同名规则忽略大小写，后者覆盖前者。整批校验通过后才交给调用方。
List<AnimeKazumiRule> importKazumiRules(String input) {
  _checkRuleBytes(input, _maxBatchBytes);
  final rules = <String, AnimeKazumiRule>{};
  void read(String json) {
    _checkJsonStructure(json, rules: true);
    final decoded = jsonDecode(json);
    for (final entry in decoded is List<Object?> ? decoded : [decoded]) {
      if (entry is! _Json ||
          !entry.keys.any(
            const {
              'name',
              'api',
              'baseURL',
              'searchURL',
              'searchApiConfig',
              'chapterApiConfig',
            }.contains,
          )) {
        throw const FormatException('无效的规则对象');
      }
      final rule = AnimeKazumiRule.fromJson(entry);
      rules[rule.name.trim().toLowerCase()] = rule;
    }
  }

  final text = input.trim();
  try {
    if (RegExp(r'^(?:\{\s*["}]|\[\s*[{"\]])').hasMatch(text)) {
      read(text);
    } else {
      final decoded = text.replaceAllMapped(
        _escapedOctet,
        (match) => String.fromCharCode(int.parse(match[1]!, radix: 16)),
      );
      final links = _shareScheme
          .allMatches(decoded)
          .take(animeKazumiRuleLimit + 1)
          .toList();
      if (links.length > animeKazumiRuleLimit) {
        throw const FormatException('导入规则条数超限');
      }
      for (var i = 0; i < links.length; i++) {
        final end = i + 1 < links.length ? links[i + 1].start : decoded.length;
        read(_decodeRuleLink(decoded.substring(links[i].end, end)));
      }
    }
  } on FormatException {
    // jsonDecode 和 Base64 格式异常可能带原文，不能向测试器或日志泄露请求头。
    throw const FormatException('规则格式错误或超出导入上限');
  }
  if (rules.isEmpty) throw const FormatException('没有找到规则');
  return List.unmodifiable(rules.values);
}

/// json 与 link 均只含脱敏副本。warnings 不包含任何请求头值。
final class AnimeRuleShare {
  const AnimeRuleShare._(this.json, this.link, this.warnings);
  final String json;
  final String link;
  final List<String> warnings;
}

// [人工决策-2026-12-24 17:20:00] 公开 API 可以使用明确标为 publishable 的
// 客户端标识。仅接受已知头名和完整格式，其余 Authorization、密钥及 Cookie 仍脱敏。
final _publishable = RegExp(r'^sb_publishable_[a-zA-Z0-9_-]{20,128}$');

bool animePublishableHeader(String name, Object? value) {
  if (value is! String) return false;
  return switch (name.toLowerCase()) {
    'apikey' => _publishable.hasMatch(value),
    'authorization' =>
      value.startsWith('Bearer ') && _publishable.hasMatch(value.substring(7)),
    _ => false,
  };
}

final _standaloneSecret = RegExp(
  r'(?:^|[^a-z])(?:pwd|key)(?:$|[^a-z])',
  caseSensitive: false,
);

/// 分享、入库和脚本响应保留公开自定义头，过滤凭据。
bool animeSensitiveHeader(String name) {
  final key = name.toLowerCase().replaceAll(RegExp('[^a-z0-9]'), '');
  if (_standaloneSecret.hasMatch(name)) return true;
  return const [
    'auth',
    'cookie',
    'apikey',
    'appkey',
    'accesskey',
    'token',
    'secret',
    'credential',
    'session',
    'password',
    'signature',
    'csrf',
    'xsrf',
  ].any(key.contains);
}

/// [人工决策-2026-12-23 19:05:06] 双轨规则中的无签名分享只传数据。
/// 搜索和选集分别去除凭据，即使该阶段暂时未启用也要清理。
AnimeRuleShare exportRuleForShare(AnimeKazumiRule rule) {
  final data = rule.toJson();
  final warnings = <String>[];
  for (final stage in ['searchApiConfig', 'chapterApiConfig']) {
    final config = data[stage] as _Json;
    final request = config['request'] as _Json;
    final headers = request['headers'] as _Json;
    final safe = <String, Object?>{};
    for (final entry in headers.entries) {
      if (animeSensitiveHeader(entry.key) &&
          !animePublishableHeader(entry.key, entry.value)) {
        warnings.add('$stage 已移除敏感请求头 ${entry.key}');
      } else {
        safe[entry.key] = entry.value;
      }
    }
    request['headers'] = safe;
  }
  if (rule.antiCrawlerConfig.scriptBlocked) {
    final config = data['antiCrawlerConfig'] as _Json;
    config['captchaScript'] = '';
    warnings.add('已移除第三方验证脚本');
  }
  final json = jsonEncode(data);
  _checkRuleBytes(json, _maxRuleBytes);
  return AnimeRuleShare._(
    json,
    'kazumi://${base64Encode(utf8.encode(json))}',
    List.unmodifiable(warnings),
  );
}
