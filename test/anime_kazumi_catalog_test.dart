import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/app_anime_binding.dart';
import 'package:superxd/domain/anime_kazumi_rule.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/anime/anime_gateway_http.dart';
import 'package:superxd/gateway/anime/anime_gateway_workspace.dart';
import 'package:superxd/gateway/anime/anime_kazumi_catalog.dart';
import 'package:superxd/toolbox/cinema/anime/anime_extensions_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_kazumi_shop.dart';

const _raw = 'https://raw.githubusercontent.com/Predidit/KazumiRules/main/';
const _gitcode = 'https://raw.gitcode.com/gh_mirrors/ka/KazumiRules/raw/main/';
const _record = {
  'name': 'sample',
  'version': '1.10',
  'author': '规则甲',
  'lastUpdate': 1797221594000,
  'useNativePlayer': false,
  'antiCrawlerEnabled': true,
};
const _custom = 'https://catalog.example.test/rules/';
const _rule = AnimeKazumiRule(name: 'sample', version: '1.10', baseUrl: 'https://anime.example.test/');

http.Response _ok(Object value) => http.Response.bytes(utf8.encode(jsonEncode(value)), 200);
Matcher _failure(AnimeGatewayError code) => throwsA(isA<AnimeGatewayException>().having((e) => e.code, '错误', code));

class _Policy implements NetworkPolicy {
  bool allow = true;
  @override
  bool allows(NetworkService service) => allow || service != NetworkService.animeExtensions;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Completer<void> cancel;
  late List<String> requests;

  setUp(() {
    cancel = Completer<void>();
    requests = [];
  });

  AnimeKazumiCatalog client(http.Response Function(Uri uri) respond, {AnimeBeforeRequest? before}) {
    final catalog = AnimeKazumiCatalog(
      onBeforeRequest: before,
      client: MockClient((request) async {
        requests.add(request.url.toString());
        return respond(request.url);
      }),
    );
    addTearDown(catalog.close);
    return catalog;
  }

  test('规则仓库保留反代路径，拒绝私网、凭据与网页地址', () {
    final normalize = AnimeKazumiCatalog.normalize;
    expect(normalize('  '), '');
    expect(normalize('${_raw}index.json'), '');
    expect(normalize(' $_custom%69ndex.JSON/ '), _custom);
    expect(normalize('http://catalog.example.test:8010/rules'), 'http://catalog.example.test:8010/rules/');
    expect(normalize('https://mirror.example.test/$_raw'), 'https://mirror.example.test/$_raw');
    expect(normalize('https://catalog.example.test/0.2/'), 'https://catalog.example.test/0.2/');
    for (final value in [
      'https://127.0.0.1/',
      'http://[::1]/',
      'https://10.0.0.12/',
      'https://catalog.local/',
      'https://user@catalog.example.test',
      'https://github.com/repo/main',
      '${_custom}pack.json',
      '$_custom?key=example',
      '$_custom#example',
      'file:///path',
    ]) {
      expect(() => normalize(value), throwsFormatException, reason: value);
    }
  });

  test('内置索引在离线、无效 JSON 和空白拦截页后回退直连，单文件优先上次成功镜像', () async {
    final catalog = client(
      (uri) => switch (uri.host) {
        'gh-proxy.org' => throw http.ClientException('offline'),
        'ghfast.top' => http.Response('<html>failed</html>', 200),
        'raw.gitcode.com' => http.Response('', 503),
        _ => uri.path.endsWith('index.json') ? _ok([_record]) : _ok(_rule.toJson()),
      },
    );
    final item = (await catalog.index('', cancel.future)).single;
    expect(item.name, 'sample');
    expect(item.version, '1.10');
    expect(item.author, '规则甲');
    expect(item.lastUpdate, DateTime.fromMillisecondsSinceEpoch(1797221594000, isUtc: true));
    expect(item.antiCrawlerEnabled, isTrue);
    expect(item.useNativePlayer, isFalse);
    final body = await catalog.rule('', item.name, item.version, cancel.future);
    expect(importKazumiRules(body).single.name, item.name);
    expect(requests, [
      'https://gh-proxy.org/${_raw}index.json',
      'https://ghfast.top/${_raw}index.json',
      '${_gitcode}index.json',
      '${_raw}index.json',
      '${_raw}sample.json',
    ]);
  });

  test('镜像同名旧版或夹带其他规则时继续查下一站', () async {
    final catalog = client(
      (uri) => switch (uri.host) {
        'gh-proxy.org' => _ok({..._rule.toJson(), 'version': '1.0'}),
        'ghfast.top' => _ok({..._rule.toJson(), 'name': 'other'}),
        'raw.gitcode.com' => _ok([_rule.toJson(), _rule.toJson()]),
        _ => _ok(_rule.toJson()),
      },
    );
    final body = await catalog.rule('', 'sample', '1.10', cancel.future);
    expect(jsonDecode(body), _rule.toJson());
    expect(requests, hasLength(4));
  });

  test('自定义仓库支持中文名与空格，读失败不向默认镜像披露文件名', () async {
    const name = '合成 星轨';
    final catalog = client(
      (uri) => uri.path.endsWith('index.json')
          ? _ok([
              {..._record, 'name': name},
            ])
          : http.Response('', 502),
    );
    final offer = (await catalog.index('${_custom}index.json', cancel.future)).single;
    await expectLater(
      catalog.rule(_custom, offer.name, offer.version, cancel.future),
      _failure(AnimeGatewayError.http),
    );
    expect(requests, ['${_custom}index.json', '$_custom${Uri.encodeComponent(name)}.json']);
  });

  test('不接受目录穿越、大小写重名、格式错误和超出容量的索引', () async {
    Object rows = [];
    final catalog = client((_) => _ok(rows));
    for (final name in ['../sample', r'..\sample', 'nested%2Fsample', 'sample#other', 'sample?link', 'index']) {
      await expectLater(catalog.rule(_custom, name, '1.0', cancel.future), _failure(AnimeGatewayError.invalidInput));
    }
    expect(requests, isEmpty);
    for (final data in [
      [
        {..._record, 'name': '../sample'},
      ],
      [
        _record,
        {..._record, 'name': 'SAMPLE'},
      ],
      [
        {'name': 'sample'},
      ],
      List.filled(AnimeKazumiCatalog.maxOffers + 1, _record),
    ]) {
      rows = data;
      await expectLater(catalog.index(_custom, cancel.future), _failure(AnimeGatewayError.invalidResponse));
    }
  });

  test('策略撤回、取消与关闭后停止轮换', () async {
    final catalog = client((_) => http.Response('', 502), before: () => requests.isEmpty);
    await expectLater(catalog.index('', cancel.future), _failure(AnimeGatewayError.denied));
    expect(requests, hasLength(1));
    cancel.complete();
    await expectLater(catalog.index('', cancel.future), _failure(AnimeGatewayError.cancelled));
    catalog.close();
    await expectLater(catalog.index('', Completer<void>().future), _failure(AnimeGatewayError.cancelled));
    expect(requests, hasLength(1));
  });

  test('名称按目录拼写落库，过高的兼容等级不会替换本地版本', () async {
    final catalog = client((uri) => _ok({..._rule.toJson(), 'api': uri.path.endsWith('Sample.json') ? '10' : '11'}));
    final text = await catalog.rule(_custom, 'Sample', '1.10', cancel.future);
    expect(importKazumiRules(text).single.name, 'Sample');
    await expectLater(catalog.rule(_custom, 'sample', '1.10', cancel.future), throwsUnsupportedError);
  });

  test('组合根绑定规则目录，保存后检查、立即安装和重新打开，撤权时不发请求', () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final root = await Directory.systemTemp.createTemp('kazumi-binding-');
    addTearDown(() => root.delete(recursive: true));
    final network = _Policy();
    Future<AnimeGatewayWorkspace> open() async {
      final workspace = await openAnimeGatewayWorkspace(
        root,
        network: network,
        createClient: () => MockClient((request) async {
          requests.add(request.url.toString());
          return request.url.path.endsWith('/index.json') ? _ok([_record]) : _ok(_rule.toJson());
        }),
      );
      addTearDown(workspace.close);
      return workspace;
    }

    final workspace = await open();
    final extensions = bindAnimeGatewayUi(workspace).extensions!;
    final shop = extensions as AnimeKazumiShopPort;
    await shop.saveKazumiRepository('${_custom}index.json');
    expect(shop.kazumiRepository, _custom);
    await expectLater(shop.saveKazumiRepository('https://127.0.0.1/rules'), throwsFormatException);
    expect(shop.kazumiRepository, _custom);
    final offer = (await shop.kazumiIndex(shop.kazumiRepository, cancel.future)).single;
    final raw = await shop.kazumiRule(shop.kazumiRepository, offer.name, offer.version, cancel.future);
    await extensions.importKazumi(raw, expected: AnimeSourceExpectation.rules([offer.name], const []));
    expect((await extensions.installedSources()).single.enabled, isTrue);
    await workspace.close();
    final next = bindAnimeGatewayUi(await open()).extensions! as AnimeKazumiShopPort;
    expect(next.kazumiRepository, _custom);
    network.allow = false;
    await expectLater(next.kazumiIndex(_custom, cancel.future), _failure(AnimeGatewayError.denied));
    expect(requests, ['${_custom}index.json', '${_custom}sample.json']);
  });
}
