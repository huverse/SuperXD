import 'package:flutter_test/flutter_test.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_remote_models.dart';

MangaPluginManifest _manifest({String origin = 'https://example.com', Object? wildcard}) =>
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
        },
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
      {for (var i = 0; i < 9; i++) 'h$i': 'test'},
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
