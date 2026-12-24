import 'dart:convert';

import 'package:http/http.dart' as http;

import 'package:superxd/domain/anime_kazumi_rule.dart';
import 'package:superxd/gateway/anime/anime_gateway_http.dart';

/// [人工决策-2026-12-24 17:20:00] KazumiRules 是独立的公开数据目录。
/// 仅内置地址轮换镜像。自填目录、目录下的文件名都不发送给镜像。
final class AnimeKazumiCatalog {
  AnimeKazumiCatalog({http.Client? client, AnimeBeforeRequest? onBeforeRequest})
    : _http = AnimeGatewayHttp('AnimeKazumiCatalog', client: client, onBeforeRequest: onBeforeRequest);

  static const _upstream = 'https://raw.githubusercontent.com/Predidit/KazumiRules/main/';
  static const _mirrors = [
    'https://gh-proxy.org/$_upstream',
    'https://ghfast.top/$_upstream',
    'https://raw.gitcode.com/gh_mirrors/ka/KazumiRules/raw/main/',
    _upstream,
  ];
  static const maxOffers = 4096;
  static final _control = RegExp(r'[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]');
  static final _separator = RegExp(r'[/\\%?#]');

  final AnimeGatewayHttp _http;
  int _preferred = 0;

  void cancelPending() => _http.cancelPending();
  void close() => _http.close();

  /// 接受目录和 index.json，保留用户反代路径里 https:// 的空段。
  static String normalize(String raw) {
    const invalid = FormatException('请填写公网规则目录或 index.json 地址');
    final text = raw.trim();
    if (text.isEmpty) return '';
    final uri = animePublicUri(text, allowHttp: true);
    if (uri == null || uri.hasQuery || uri.host == 'github.com') throw invalid;
    final parts = uri.pathSegments.toList();
    while (parts.isNotEmpty && parts.last.isEmpty) {
      parts.removeLast();
    }
    if (parts.isNotEmpty && parts.last.toLowerCase() == 'index.json') {
      parts.removeLast();
    } else if (parts.isNotEmpty && parts.last.contains('.') && !uri.path.endsWith('/')) {
      throw invalid;
    }
    final root = uri.replace(pathSegments: [...parts, '']).toString();
    if (root.length > 2048) throw invalid;
    return root == _upstream ? '' : root;
  }

  Future<List<AnimeKazumiOffer>> index(String repository, Future<void> cancel) =>
      _read(repository, 'index.json', cancel, _decodeIndex);

  Future<String> rule(String repository, String name, String version, Future<void> cancel) async {
    if (!_validName(name)) throw const AnimeGatewayException(AnimeGatewayError.invalidInput);
    return _read(repository, '$name.json', cancel, (body) {
      // 镜像可能尚未同步。防止用同名旧文件降级，也不能让单条安装夹带其他规则。
      if (!body.trimLeft().startsWith('{')) throw const FormatException();
      final item = importKazumiRules(body).single;
      if (item.name.trim().toLowerCase() != name.toLowerCase() || item.version != version) {
        throw const FormatException();
      }
      // 升级不能用不兼容的文件覆盖能用的旧版本。按目录拼写保留文件名。
      if (item.requiresNewerEngine) throw UnsupportedError('请升级应用后再安装此规则');
      return item.name == name ? body : jsonEncode({...item.toJson(), 'name': name});
    });
  }

  static bool _validName(Object? name) =>
      name is String &&
      name.isNotEmpty &&
      name.trim() == name &&
      name.length <= 128 &&
      !const {'.', '..', 'index'}.contains(name.toLowerCase()) &&
      !name.contains(_control) &&
      !name.contains(_separator);

  static List<AnimeKazumiOffer> _decodeIndex(String body) {
    final rows = jsonDecode(body);
    if (rows is! List<Object?> || rows.length > maxOffers) throw const FormatException();
    final seen = <String>{};
    final offers = <AnimeKazumiOffer>[];
    for (final row in rows) {
      if (row is! Map<String, Object?>) throw const FormatException();
      final name = row['name'];
      final version = row['version'];
      final author = row['author'] ?? '';
      if (name is! String ||
          !_validName(name) ||
          !seen.add(name.toLowerCase()) ||
          (version is! String && version is! num) ||
          version.toString().trim().isEmpty ||
          version.toString().length > 64 ||
          version.toString().contains(_control) ||
          author is! String ||
          author.length > 128 ||
          author.contains(_control)) {
        throw const FormatException();
      }
      offers.add((
        name: name,
        version: version.toString().trim(),
        author: author.trim(),
        useNativePlayer: row['useNativePlayer'] != false,
        antiCrawlerEnabled: switch (row['antiCrawlerConfig']) {
          final Map<String, Object?> config => config['enabled'] == true,
          _ => row['antiCrawlerEnabled'] == true,
        },
        lastUpdate: switch (row['lastUpdate']) {
          int ms when ms > 0 && ms < 253402300800000 => DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true),
          _ => null,
        },
      ));
    }
    return List.unmodifiable(offers);
  }

  Future<T> _read<T>(String repository, String file, Future<void> cancel, T Function(String) parse) async {
    final custom = normalize(repository);
    final roots = custom.isEmpty ? _mirrors : [custom];
    final first = _preferred;
    for (var i = 0; i < roots.length; i++) {
      final index = (first + i) % roots.length;
      final base = Uri.parse(roots[index]);
      try {
        final text = await _http.send(
          'GET',
          base.resolve('./${Uri.encodeComponent(file)}'),
          action: file == 'index.json' ? 'rules_index' : 'rule_file',
          cancel: cancel,
          allowHttp: base.isScheme('http'),
          timeout: Duration(seconds: custom.isEmpty ? 6 : 15),
          limit: file == 'index.json' ? 1 << 20 : 128 << 10,
        );
        final result = parse(text);
        // 工作区仅记最近一次成功的入口，避免每个文件都等待失效镜像超时。
        if (custom.isEmpty) _preferred = index;
        return result;
      } on AnimeGatewayException catch (error) {
        if (i + 1 == roots.length ||
            error.code == AnimeGatewayError.denied ||
            error.code == AnimeGatewayError.cancelled) {
          rethrow;
        }
      } on FormatException catch (_, stack) {
        if (i + 1 == roots.length) {
          Error.throwWithStackTrace(const AnimeGatewayException(AnimeGatewayError.invalidResponse), stack);
        }
      }
    }
    throw const AnimeGatewayException(AnimeGatewayError.network);
  }
}
