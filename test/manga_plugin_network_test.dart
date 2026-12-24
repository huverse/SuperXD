import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_remote_models.dart';

MangaPluginManifest _manifest({
  String origin = 'https://example.com',
  String license = 'MIT',
  Object? wildcard,
  Object? allowedHeaders,
  List<Map<String, Object?>> extraRules = const [],
}) =>
    MangaPluginManifest.decode({
      'id': 'example.test',
      'name': '合成目录',
      'version': '1.0.0',
      'apiVersion': 1,
      'license': license,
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

  test('接受 SPDX 标识、许可引用和表达式，拒绝空项和残缺表达式', () {
    for (final license in [
      'Unlicense', 'CC0-1.0', 'GPL-2.0', 'AGPL-3.0', 'GPL-2.0+', 'LicenseRef-sample',
      'DocumentRef-example:LicenseRef-example', '(MIT OR GPL-2.0-only WITH Classpath-exception-2.0) AND BSD-3-Clause',
    ]) {
      expect(_manifest(license: license).license, license);
    }
    for (final license in ['', ' ', 'MIT\n', 'unknown', 'MIT OR', 'MIT + BSD', 'MIT)', '(MIT', '()']) {
      expect(() => _manifest(license: license), throwsFormatException, reason: license);
    }
  });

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
    for (final suffix in ['com.cn', 'co.jp', 'com.tw', 'com.hk', 'co.kr', 'co.uk']) {
      expect(() => _manifest(origin: 'https://$suffix', wildcard: true), throwsFormatException);
      final rule = _manifest(origin: 'https://example.$suffix', wildcard: true).network.single;
      expect(rule.allows(Uri.parse('https://cdn.example.$suffix/image/1'), 'GET', 'image'), isTrue);
      expect(rule.allows(Uri.parse('https://other.$suffix/image/1'), 'GET', 'image'), isFalse);
    }
    for (final suffix in ['github.io', 'pages.dev', 'amazonaws.com', 's3.amazonaws.com']) {
      for (final prefix in ['', 'example.']) {
        expect(() => _manifest(origin: 'https://$prefix$suffix', wildcard: true), throwsFormatException);
      }
      expect(_manifest(origin: 'https://cdn.example.$suffix', wildcard: true).network.single.includeSubdomains, isTrue);
    }
  });

  test('公网上的 HTTP 图片仅按声明或授权重定向使用，保留验证页参数', () {
    final url = Uri.parse('http://img.example.com/image/1?lang=zh#page');
    final manifest = _manifest(origin: 'http://example.com', wildcard: true);
    expect(manifest.decodePage(url.toString()).uri, url);
    expect(manifest.scope.entries, contains('图片 GET http://*.example.com/image'));
    final secure = _manifest(wildcard: true).network.single;
    expect(secure.allows(url, 'GET', 'image'), isFalse);
    expect(secure.allows(url, 'GET', 'image', imageRedirect: true), isTrue);
    expect(secure.allows(url.replace(port: 8080), 'GET', 'image', imageRedirect: true), isFalse);
    expect(secure.allows(url.replace(host: 'cdn.example.org'), 'GET', 'image', imageRedirect: true), isFalse);
    for (final host in ['192.168.2.5', '127.0.0.1', 'localhost', 'nas.local']) {
      expect(() => _manifest(origin: 'http://$host'), throwsFormatException);
    }
    expect(() => _manifest(extraRules: [
      {'origin': 'http://example.com', 'pathPrefix': '/', 'methods': ['GET'], 'purpose': 'metadata'},
    ]), throwsFormatException);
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
    final manifest = _manifest(allowedHeaders: ['origin', 'referer']);
    for (final name in ['origin', 'referer']) {
      final declared = manifest.network.single.allowedHeaders;
      expect(declared, contains(name));
      for (final authorized in [true, false]) {
        final value = {name: authorized ? 'https://example.com' : 'https://foreign.example.org'};
        Map<String, String> validate() => manifest.validateHeaders(value, allowReferer: true, extraHeaders: declared);
        if (authorized) {
          expect(validate(), value);
        } else {
          expect(validate, restricted);
        }
      }
    }
    for (final key in [
      'host', 'cookie', 'set-cookie', 'connection', 'keep-alive', 'te', 'trailer', 'transfer-encoding',
      'upgrade', 'content-length', 'expect', 'forwarded', 'via', 'accept-encoding',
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

  group('逐页解密声明', () {
    final manifest = _manifest();
    const url = 'https://example.com/image/1';
    const cbc = {'algorithm': 'aes-cbc', 'ivPrefixBytes': 16};
    MangaRemotePageItem page(Object? decrypt) => manifest.decodePage({'url': url, 'decrypt': decrypt});

    test('文本密钥按 UTF-8 字节补零或截断，规范 Base64 保留原长度，密钥只读', () {
      final spec = page({...cbc, 'key': '图源'}).decrypt!;
      expect(spec.algorithm, 'aes-cbc');
      expect(spec.ivPrefixBytes, 16);
      expect(spec.keyBytes, [...utf8.encode('图源'), ...List.filled(26, 0)]);
      expect(() => spec.keyBytes[0] = 1, throwsUnsupportedError);
      for (final text in ['页' * 11, '${'a' * 31}📚']) {
        expect(page({...cbc, 'key': text}).decrypt!.keyBytes, utf8.encode(text).take(32));
      }
      for (final length in [16, 24, 32]) {
        final bytes = List.generate(length, (i) => 255 - i);
        expect(page({...cbc, 'keyBase64': base64Encode(bytes)}).decrypt!.keyBytes, bytes);
      }
    });

    test('相同地址按有效密钥区分缓存，未声明解密沿用原键，地址仍按清单授权', () {
      const spec = {...cbc, 'key': 'source-page-key'};
      final encrypted = page(spec);
      final cacheKey = encrypted.cacheKey('source');
      final encoded = base64Encode(encrypted.decrypt!.keyBytes);
      final equivalent = page({...cbc, 'keyBase64': encoded});
      final different = page({...cbc, 'key': 'another-key'});
      expect(encrypted.decrypt, equivalent.decrypt);
      expect(encrypted.decrypt.hashCode, equivalent.decrypt.hashCode);
      expect(encrypted.decrypt, isNot(different.decrypt));
      expect(cacheKey, equivalent.cacheKey('source'));
      expect(cacheKey, isNot(different.cacheKey('source')));
      expect(cacheKey, isNot(manifest.decodePage(url).cacheKey('source')));
      expect(cacheKey, isNot(contains(encoded)));
      expect(cacheKey, isNot(contains(spec['key'])));
      expect(() => manifest.decodePage({'url': 'https://example.com/books', 'decrypt': spec}), restricted);
      final cover = manifest.decodeCover({'url': url, 'decrypt': spec})!;
      expect(cover.decrypt, encrypted.decrypt);
      expect(cover.cacheKey('source'), cacheKey);
      expect(cover.cacheKey('source'), manifest.decodeCover({'uri': url, 'decrypt': {...cbc, 'keyBase64': encoded}})!.cacheKey('source'));
      expect(cover.cacheKey('source'), isNot(manifest.decodeCover({'url': url, 'decrypt': {...cbc, 'key': 'another-key'}})!.cacheKey('source')));
      expect(cover.cacheKey('source'), isNot(manifest.decodeCover(url)!.cacheKey('source')));
      expect(() => manifest.decodeCover({'url': 'https://example.com/books', 'decrypt': spec}), restricted);
      expect(() => manifest.decodeCover({'url': url, 'headers': {'cookie': 'a'}, 'decrypt': null}), restricted);
    });

    test('无效算法、IV 前缀、密钥和非规范 Base64 均按坏页或坏封面拒绝', () {
      final encoded = base64Encode(List.filled(16, 255));
      final corrupt = throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.corrupt));
      for (final invalid in [
        null, 'aes-cbc', cbc,
        {...cbc, 'algorithm': 'aes-ecb', 'key': 'sample'},
        {'algorithm': 'aes-cbc', 'key': 'sample'},
        {...cbc, 'key': 'sample', 'padding': 'none'},
        for (final iv in [0, 15, 17, 16.0, '16']) {...cbc, 'key': 'sample', 'ivPrefixBytes': iv},
        {...cbc, 'key': ''}, {...cbc, 'key': 42}, {...cbc, 'key': 'sample', 'keyBase64': encoded},
        for (final length in [0, 15, 17, 23, 25, 31, 33]) {...cbc, 'keyBase64': base64Encode(List.filled(length, 0))},
        for (final value in [
          '!!!', ' $encoded', encoded.replaceAll('/', '_'), encoded.replaceAll('=', ''), encoded.replaceFirst('w', 'x'),
        ]) {...cbc, 'keyBase64': value},
      ]) {
        expect(() => page(invalid), corrupt, reason: '$invalid');
        expect(() => manifest.decodeCover({'url': url, 'decrypt': invalid}), corrupt, reason: 'cover $invalid');
      }
    });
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
