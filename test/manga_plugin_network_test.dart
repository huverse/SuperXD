import 'package:flutter_test/flutter_test.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_remote_models.dart';

MangaPluginManifest _manifest({
  String origin = 'https://example.com',
  Object? wildcard,
  Object? allowedHeaders,
  List<Map<String, Object?>> extraRules = const [],
}) =>
    MangaPluginManifest.decode({
      'id': 'example.test',
      'name': '合成目录',
      'version': '1.0.0',
      'apiVersion': 1,
      'license': 'MIT',
      'network': [
        {
          'origin': origin,
          'includeSubdomains': ?wildcard,
          'pathPrefix': '/image',
          'methods': ['GET'],
          'purpose': 'image',
          'allowedHeaders': ?allowedHeaders,
        },
        ...extraRules,
      ],
      'sources': [
        {
          'stableId': 'test',
          'name': '合成源',
          'language': 'zh',
          'rating': 'everyone',
          'capabilities': ['pages'],
        },
      ],
    });

void main() {
  final restricted = throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.restricted));

  test('子域授权必须重审，不能改变端口、协议、路径段、用途或方法', () {
    const origin = 'https://example.com:8443';
    final old = _manifest(origin: origin);
    final next = _manifest(origin: origin, wildcard: true);
    final rule = next.network.single;
    final uri = Uri.parse('https://CDN.example.com:8443/image/1');
    expect(old.network.single.includeSubdomains, isFalse);
    expect(old.network.single.allows(uri, 'GET', 'image'), isFalse);
    expect(next.scope.difference(old.scope).entries, {'图片 GET https://*.example.com:8443/image'});
    expect(old.scope.difference(next.scope).isEmpty, isTrue);
    expect(rule.allows(Uri.parse('$origin/image'), 'GET', 'image'), isTrue);
    expect(rule.allows(uri, 'GET', 'image'), isTrue);
    expect(rule.allows(uri, 'GET', 'metadata'), isFalse);
    expect(rule.allows(uri, 'POST', 'image'), isFalse);
    for (final bad in [
      uri.replace(port: 443),
      uri.replace(scheme: 'http'),
      uri.replace(userInfo: 'test'),
      uri.replace(fragment: ''),
      uri.replace(host: 'cdn-example.com'),
      uri.replace(host: 'a..example.com'),
      uri.replace(host: '-cdn.example.com'),
      uri.replace(path: '/images'),
      Uri.parse('$origin/image/%252f'),
    ]) {
      expect(rule.allows(bad, 'GET', 'image'), isFalse, reason: bad.toString());
    }
  });

  test('通配主机排除 IP、单标签、非法域名与共享后缀及其直接租户', () {
    expect(() => _manifest(wildcard: 'true'), throwsFormatException);
    for (final host in ['127.0.0.1', '[::1]', 'com', 'example.com.', '.example.com', 'a..example.com', 'cd_n.example.com']) {
      expect(() => _manifest(origin: 'https://$host', wildcard: true), throwsFormatException);
    }
    for (final suffix in ['co.uk', 'com.cn', 'github.io', 'pages.dev', 'amazonaws.com', 's3.amazonaws.com']) {
      for (final prefix in ['', 'example.']) {
        expect(() => _manifest(origin: 'https://$prefix$suffix', wildcard: true), throwsFormatException);
      }
      expect(_manifest(origin: 'https://cdn.example.$suffix', wildcard: true).network.single.includeSubdomains, isTrue);
    }
  });

  test('每条规则最多声明 16 个互异、小写且格式有效的请求头，每次请求最多 20 项', () {
    final names = [
      '0', 'x-${'a' * 46}', 'authorization', 'platform', 'version', 'webp', 'region', 'source', 'dnts',
      'dt', 'sig', 'sec-fetch-dest', 'sec-fetch-mode', 'sec-fetch-site', 'sec-fetch-user', 'upgrade-insecure-requests',
    ];
    final manifest = _manifest(allowedHeaders: names);
    final declared = manifest.network.single.allowedHeaders;
    expect(declared, names.toSet());
    expect(() => declared.clear(), throwsUnsupportedError);
    expect(_manifest().network.single.allowedHeaders, isEmpty);
    expect(_manifest(allowedHeaders: []).network.single.allowedHeaders, isEmpty);
    for (final invalid in [
      'webp', [0], [''], ['Platform'], ['-webp'], ['x_custom'], ['x-头'], ['dt\n'], ['x' * 49],
      ['webp', 'webp'], [...names, 'x-extra'],
    ]) {
      expect(() => _manifest(allowedHeaders: invalid), throwsFormatException, reason: '$invalid');
    }

    final headers = {
      for (final name in names) name: 'v',
      'accept': '*/*', 'accept-language': 'zh', 'content-type': 'application/json', 'user-agent': 'app',
    };
    Map<String, String> validate() =>
        manifest.validateHeaders(headers, allowReferer: true, extraHeaders: declared);
    expect(validate(), headers);
    headers['x-requested-with'] = 'sample';
    expect(validate, restricted);
    headers.remove('x-requested-with');
    headers['platform'] = 'x' * 1025;
    expect(validate, restricted);
    headers['platform'] = 'x\x00y';
    expect(validate, restricted);
  });

  test('清单与运行时都拒绝禁用头，来源头仅能走单独的来源校验', () {
    final manifest = _manifest();
    for (final key in [
      'host', 'cookie', 'set-cookie', 'connection', 'keep-alive', 'te', 'trailer', 'transfer-encoding',
      'upgrade', 'content-length', 'expect', 'forwarded', 'via', 'accept-encoding', 'origin', 'referer',
      'proxy-authenticate', 'proxy-authorization', 'x-forwarded-for', 'x-forwarded-host',
    ]) {
      expect(() => _manifest(allowedHeaders: [key]), throwsFormatException, reason: key);
      expect(
        () => manifest.validateHeaders(
          {key.toUpperCase(): 'https://cdn.example.com'},
          allowReferer: true,
          extraHeaders: {key},
        ),
        restricted,
        reason: key,
      );
    }
  });

  test('安装展示各规则的请求头，升级新增请求头需重审，收窄或改变顺序无需重审', () {
    final old = _manifest(allowedHeaders: ['platform']);
    final next = _manifest(allowedHeaders: ['platform', 'authorization']);
    const permission = '图片 GET https://example.com/image 请求头 authorization, platform';
    expect(next.scope.entries, contains(permission));
    expect(next.scope.difference(old.scope).entries, {permission});
    expect(old.scope.difference(_manifest().scope).entries, {'图片 GET https://example.com/image 请求头 platform'});
    expect(old.scope.difference(next.scope).isEmpty, isTrue);
    expect(_manifest(allowedHeaders: ['authorization', 'platform']).scope.difference(next.scope).isEmpty, isTrue);
  });

  test('请求头仅合并同源、路径、方法和用途匹配的规则，页面与封面共用授权', () {
    final manifest = _manifest(allowedHeaders: ['platform'], extraRules: [
      {
        'origin': 'https://example.com',
        'pathPrefix': '/image/detail',
        'methods': ['GET'],
        'purpose': 'image',
        'allowedHeaders': ['authorization'],
      },
      {
        'origin': 'https://example.com',
        'pathPrefix': '/image',
        'methods': ['POST'],
        'purpose': 'metadata',
        'allowedHeaders': ['version'],
      },
    ]);
    final uri = Uri.https('example.com', '/image/detail/1');
    final image = manifest.allowedHeadersFor(uri, 'GET', 'image');
    expect(image, {'platform', 'authorization'});
    expect(manifest.allowedHeadersFor(uri.replace(host: 'cdn.example.com'), 'GET', 'image'), isEmpty);
    expect(manifest.allowedHeadersFor(uri, 'GET', 'metadata'), isEmpty);
    expect(manifest.allowedHeadersFor(uri, 'POST', 'image'), isEmpty);
    expect(manifest.allowedHeadersFor(uri, 'POST', 'metadata'), {'version'});
    final headers = {'Platform': 'app', 'Authorization': 'sample', 'Accept': 'image/webp'};
    final expected = {'platform': 'app', 'authorization': 'sample', 'accept': 'image/webp'};
    expect(manifest.validateHeaders(headers, allowReferer: true, extraHeaders: image), expected);
    final ref = {'url': uri.toString(), 'headers': headers};
    expect(manifest.decodePage(ref).headers, expected);
    expect(manifest.decodeCover(ref)!.headers, expected);
    ref['url'] = 'https://example.com/image/details/1';
    expect(() => manifest.decodePage(ref), restricted);
    expect(() => manifest.decodeCover(ref), restricted);
  });

  test('请求、页和封面共用请求头授权与小写副本，来源不限定路径', () {
    final manifest = _manifest(wildcard: true);
    final headers = {
      'Accept': 'image/webp',
      'ACCEPT-LANGUAGE': 'zh',
      'Content-Type': 'application/json',
      'User-Agent': 'sample',
      'X-Requested-With': 'XMLHttpRequest',
      'Referer': 'https://example.com/info/1',
      'Origin': 'https://cdn.example.com',
    };
    const url = 'https://cdn.example.com:443/image/1';
    final page = manifest.decodePage({'url': url, 'headers': headers});
    final cover = manifest.decodeCover({'uri': url, 'headers': headers})!;
    final expected = {for (final e in headers.entries) e.key.toLowerCase(): e.value};
    final reordered = MangaRemoteCoverRef(uri: cover.uri, headers: Map.fromEntries(headers.entries.toList().reversed));
    expect(cover.cacheKey('source'), reordered.cacheKey('source'));
    expect(page.cacheKey('source'), cover.cacheKey('source'));
    expect(cover.cacheKey('source'), isNot(cover.cacheKey('other')));
    expect(cover.cacheKey('source'), isNot(manifest.decodeCover(url)!.cacheKey('source')));
    headers.clear();
    expect(page.headers, expected);
    expect(cover.headers, expected);
    expect(() => page.headers.clear(), throwsUnsupportedError);
    expect(() => cover.headers.clear(), throwsUnsupportedError);
    expect(manifest.decodeCover(null), isNull);
    expect(manifest.decodeCover(url)!.headers, isEmpty);
    expect(manifest.decodePage(url).headers, isEmpty);
    expect(() => manifest.decodeCover('https://example.com/read'), restricted);
    expect(() => manifest.decodeCover({'url': url, 'uri': url}), throwsA(isA<MangaRemoteException>()));
    expect(() => manifest.decodeCover({'url': url, 'headers': {'cookie': 'a'}}), restricted);
    expect(() => manifest.decodePage({'uri': url, 'headers': {'host': 'example.com'}}), restricted);
  });

  test('拒绝冒充外部来源、凭据、控制字符、重复名称、过长及非法请求头', () {
    final manifest = _manifest();
    Map<String, String> validate(Object? raw) => manifest.validateHeaders(raw, allowReferer: true);
    expect(validate(null), isEmpty);
    expect(validate({'Accept': 'x' * 1024}), {'accept': 'x' * 1024});
    for (final bad in [
      true, 1, 'Authorization', ['Accept'],
      {'cookie': 'a'}, {'AUTHORIZATION': 'a'}, {'host': 'a'}, {'X-Forwarded-For': 'a'},
      {'accept': 1}, {'Accept': 'a', 'accept': 'b'}, {'Accept': 'x' * 1025},
      {'accept\n': 'ok'}, {'accept': 'ok\r\nhost'}, {'User-Agent': '\x7f'},
    ]) {
      expect(() => validate(bad), restricted);
    }
    for (final key in ['Referer', 'Origin']) {
      expect(() => manifest.validateHeaders({key: 'https://example.com'}, allowReferer: false), restricted);
      for (final value in [
        'http://example.com', 'https://test@example.com', 'https://example.com#',
        'https://cdn.example.com', 'https://example.com:8443', 'https://example.com other',
        r'https://example.com\@cdn.example.com', 'https://%65xample.com',
      ]) {
        expect(() => validate({key: value}), restricted);
      }
    }
  });

  test('HTTP 响应编码仅接受宿主可解码的值', () {
    final uri = Uri.https('example.com', '/');
    expect(MangaHttpPlan(method: 'GET', uri: uri).responseEncoding, 'utf-8');
    for (final encoding in ['utf-8', 'utf-8-lossy', 'latin1', 'base64']) {
      expect(MangaHttpPlan(method: 'GET', uri: uri, responseEncoding: encoding).responseEncoding, encoding);
    }
    expect(() => MangaHttpPlan(method: 'GET', uri: uri, responseEncoding: 'unsupported'), throwsFormatException);
  });
}
