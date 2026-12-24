import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/manga/manga_remote_connectors.dart';
import 'package:superxd/gateway/manga/manga_remote_http.dart';
import 'package:superxd/local/manga_remote_vault.dart';

const _host = 'books.example.org';
// 保证 Basic 编码不带 =，用于验证仅由字母和数字组成的令牌也不能当成内容 ID。
const _secret = 'syntheticKeyXY';
final _basicToken = base64Encode(utf8.encode('reader:$_secret'));
final _png = File('test/fixtures/manga_native/page.png').readAsBytesSync();
final _remoteFailure = throwsA(isA<MangaRemoteException>());

MangaRemoteServerConfig _config({
  MangaRemoteKind kind = MangaRemoteKind.komga,
  MangaRemoteAuthKind auth = MangaRemoteAuthKind.none,
  bool useRest = false,
}) => MangaRemoteServerConfig(
  instanceId: 'sample',
  displayName: '样本书库',
  kind: kind,
  origin: parseMangaRemoteOrigin('https://$_host', allowPrivateNetwork: false),
  useRest: useRest,
  authKind: auth,
  username: auth == MangaRemoteAuthKind.basic ? 'reader' : '',
  secret: auth == MangaRemoteAuthKind.none ? '' : _secret,
  consentVersion: mangaRemoteConsentVersion,
);

final class _LocalPolicy implements NetworkPolicy {
  final checked = <NetworkService>{};
  NetworkService? blocked;

  @override
  bool allows(NetworkService service) {
    checked.add(service);
    return service != blocked && networkModeAllows(NetworkMode.local, service);
  }
}

final class _Storage extends MapView<String, String> {
  _Storage() : super(<String, String>{});

  bool unavailable = false;

  @override
  String? operator [](Object? key) {
    if (unavailable) throw StateError('暂时不可读');
    return super[key];
  }
}

List<String> _captureDiagnostics() {
  final previous = campusLog;
  final diagnostics = campusDiagnostics;
  final logs = <String>[];
  campusLog = logs.add;
  campusDiagnostics = true;
  addTearDown(() {
    campusLog = previous;
    campusDiagnostics = diagnostics;
  });
  return logs;
}

MangaRemoteHttp _transport(
  MockClientHandler handler, {
  NetworkPolicy network = const OnlineNetworkPolicy(),
  DateTime Function()? now,
}) {
  final transport = MangaRemoteHttp(network: network, client: MockClient(handler), now: now);
  addTearDown(transport.close);
  return transport;
}

http.Response _image() => http.Response.bytes(_png, 200, headers: {'content-type': 'image/png'});

http.Response _json(Object data) =>
    http.Response.bytes(utf8.encode(jsonEncode(data)), 200, headers: {'content-type': 'application/json'});

http.Response _redirect(String location) => http.Response('', 302, headers: {'location': location});

void main() {
  group('自托管地址校验', () {
    test('HTTPS 支持端口，公网服务拒绝明文，默认允许指定回环地址', () {
      Uri parse(String raw) => parseMangaRemoteOrigin(raw, allowPrivateNetwork: false);
      expect(parse(' https://BOOKS.example.org:8443/ ').toString(), 'https://$_host:8443');
      final directory = parseMangaRemoteOrigin(
        'https://$_host/opds/',
        allowPrivateNetwork: false,
        preserveDirectory: true,
      );
      expect(directory.resolve('feed').path, '/opds/feed');
      for (final host in ['127.0.0.1', 'localhost']) {
        expect(parse('http://$host:8910').host, host);
      }
      for (final invalid in [
        '',
        _host,
        'http://$_host',
        'http://localhost.example.org',
        'http://8.8.8.8:25600',
        'file:///tmp/feed.xml',
        'https://user:$_secret@$_host',
        'https://$_host?token=$_secret',
        'https://$_host#fragment',
        'https://$_host:65536',
        'https://$_host:99999999999999999999999',
      ]) {
        for (final allow in [true, false]) {
          expect(() => parseMangaRemoteOrigin(invalid, allowPrivateNetwork: allow), _remoteFailure, reason: invalid);
        }
      }
    });

    test('局域网 HTTP 与 HTTPS 均需开启私网选项，包含 IPv4 映射 IPv6 地址', () {
      for (final host in ['10.0.0.5', '192.168.1.2', 'nas.local', '[fd00::1]', '[::ffff:192.168.1.2]', '[::1]', '127.0.0.2']) {
        for (final scheme in ['http', 'https']) {
          final address = '$scheme://$host:25600';
          expect(() => parseMangaRemoteOrigin(address, allowPrivateNetwork: false), _remoteFailure, reason: address);
          expect(parseMangaRemoteOrigin(address, allowPrivateNetwork: true), Uri.parse(address));
        }
      }
    });
  });

  group('漫画传输', _httpTests);
  group('自托管连接器', _connectorTests);
  group('OPDS', _opdsTests);

  test('旧授权版本不阻止取回有效配置、同源请求和保存', () async {
    final storage = _Storage();
    FlutterSecureStorage.setMockInitialValues(storage);
    addTearDown(() => FlutterSecureStorage.setMockInitialValues({}));
    final vault = SecureMangaRemoteVault();
    final config = _config(auth: MangaRemoteAuthKind.basic);
    await vault.save(config);
    final record = storage.keys.single;
    final old = jsonDecode(storage[record]!) as Map<String, Object?>;
    old['consentVersion'] = mangaRemoteConsentVersion - 1;
    storage[record] = jsonEncode(old);
    final stale = (await vault.read(config.instanceId))!;
    expect(stale.displayName, config.displayName);
    expect(stale.consentVersion, isNot(mangaRemoteConsentVersion));
    await vault.save(stale);
    final requests = <http.Request>[];
    final client = _transport((request) async {
      requests.add(request);
      return _json({});
    });
    await client.send(stale, stale.origin);
    expect(requests.single.headers['authorization'], 'Basic $_basicToken');
    await vault.save(config);
    expect((await vault.read(config.instanceId))!.consentVersion, mangaRemoteConsentVersion);
  });

  test('安全存储读取失败保留原值，重新打开可读取，删除实例清除其签名目录链接', () async {
    final storage = _Storage();
    FlutterSecureStorage.setMockInitialValues(storage);
    addTearDown(() => FlutterSecureStorage.setMockInitialValues({}));
    final vault = SecureMangaRemoteVault();
    final config = _config(kind: MangaRemoteKind.opds, auth: MangaRemoteAuthKind.bearer);
    final id = config.instanceId;
    await vault.save(config);
    final record = storage.keys.single;
    final value = storage[record]!;
    storage.unavailable = true;
    await expectLater(vault.read(id), throwsStateError);
    storage.unavailable = false;
    expect(storage[record], value);
    storage[record] = '{$_secret';
    await expectLater(
      vault.read(id),
      throwsA(
        isA<MangaRemoteException>()
            .having((e) => e.code, 'code', MangaErrorCode.corrupt)
            .having((e) => e.message, 'message', isNot(contains(_secret))),
      ),
    );
    expect(storage[record], '{$_secret');
    storage[record] = value;
    final key = 'a' * 64;
    final feed = config.origin.resolve('/opds?signature=$_secret');
    await vault.saveLink(id, key, feed);
    final restored = SecureMangaRemoteVault();
    expect((await restored.list()).single.displayName, config.displayName);
    expect((await restored.read(id))?.secret, _secret);
    expect(await restored.readLink(id, key), feed);
    expect(await restored.readLink(id, key, cacheId: 'new'), isNull);
    await restored.remove(id);
    expect(await vault.readLink(id, key), isNull);
    expect(await vault.read(id), isNull);
    expect(storage, isEmpty);
    await vault.save(config);
    await vault.saveLink(id, key, feed);
    await vault.deleteAll();
    expect(storage, isEmpty);
  });
}

void _httpTests() {
  final config = _config(auth: MangaRemoteAuthKind.bearer);
  final url = config.origin.resolve('/privateShelf/tile?token=$_secret');

  test('手动浏览、封面和阅读预取共用浏览权限，自动维护单独受限', () async {
    final policy = _LocalPolicy();
    var calls = 0;
    final transport = _transport((request) async {
      calls++;
      return _image();
    }, network: policy);
    await transport.send(config, url);
    expect(policy.checked, containsAll([NetworkService.mangaRemote, NetworkService.mangaBrowse]));
    policy.checked.clear();
    expect(await transport.page(config, url), _png);
    expect(policy.checked, containsAll([NetworkService.mangaRemote, NetworkService.mangaBrowse]));
    policy.checked.clear();
    expect(await transport.page(config, url, purpose: MangaPurpose.download), _png);
    expect(policy.checked, containsAll([NetworkService.mangaRemote, NetworkService.mangaDownload]));
    policy.checked.clear();
    expect(await transport.page(config, url, purpose: MangaPurpose.prefetch), _png);
    expect(await transport.page(config, url, purpose: MangaPurpose.browse), _png);
    expect(policy.checked, contains(NetworkService.mangaBrowse));
    expect(policy.checked, isNot(contains(NetworkService.mangaAuto)));
    policy.blocked = NetworkService.mangaAuto;
    await expectLater(transport.send(config, url, purpose: MangaPurpose.maintenance), _remoteFailure);
    expect(policy.checked, contains(NetworkService.mangaAuto));
    policy.blocked = NetworkService.mangaRemote;
    await expectLater(transport.send(config, url), _remoteFailure);
    await expectLater(transport.page(config, url, purpose: MangaPurpose.download), _remoteFailure);
    policy.blocked = NetworkService.mangaDownload;
    await expectLater(transport.page(config, url, purpose: MangaPurpose.download), _remoteFailure);
    policy.blocked = NetworkService.mangaBrowse;
    await expectLater(transport.page(config, url), _remoteFailure);
    expect(calls, 5);
  });

  test('同源六项下载占满后优先读图，排队时取消的下载不会发出', () async {
    const deadline = Duration(seconds: 5);
    final started = Completer<void>(), release = Completer<void>(), cancel = Completer<void>();
    final order = <String>[];
    final transport = _transport((request) async {
      order.add(request.url.path);
      if (order.length == 6) started.complete();
      await release.future.timeout(deadline);
      return _image();
    });
    Future<void> download(int id, {Future<void>? cancel}) async {
      await transport.page(config, url.resolve('/$id'), purpose: MangaPurpose.download, cancel: cancel);
    }

    final running = [for (var i = 1; i <= 6; i++) download(i)];
    await started.future.timeout(deadline);
    final queued = download(7);
    final cancelled = expectLater(
      download(8, cancel: cancel.future),
      throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.cancelled)),
    );
    final reading = transport.page(config, url.resolve('/9'));
    try {
      cancel.complete();
      await cancelled.timeout(deadline);
      expect(order, ['/1', '/2', '/3', '/4', '/5', '/6']);
    } finally {
      release.complete();
    }
    await Future.wait([...running, queued]).timeout(deadline);
    expect(await reading.timeout(deadline), _png);
    expect(order, ['/1', '/2', '/3', '/4', '/5', '/6', '/9', '/7']);
  });

  test('旧版授权不拦截已保存的实例', () async {
    var calls = 0;
    final transport = _transport((_) async {
      calls++;
      return _image();
    });
    final stale = MangaRemoteServerConfig(
      instanceId: config.instanceId,
      displayName: config.displayName,
      kind: config.kind,
      origin: config.origin,
      consentVersion: 0,
    );
    await transport.send(stale, url);
    expect(await transport.page(stale, url), _png);
    expect(calls, 2);
  });

  for (final reading in [false, true]) {
    test('${reading ? "读页" : "元数据"} 手动逐跳，同源保留认证，跨域或换端口后剥离敏感头', () async {
      final logs = _captureDiagnostics();
      for (final destination in ['https://cdn.example.org', 'https://$_host:8443']) {
        final seen = <http.Request>[];
        final transport = _transport((request) async {
          seen.add(request);
          return switch (seen.length) {
            1 => _redirect('/same'),
            2 => _redirect('$destination/secretPath'),
            3 => _redirect('/last'),
            _ => _image(),
          };
        });
        const headers = {'cOoKiE': 'session=$_secret', 'x-aPi-kEy': _secret};
        if (reading) {
          expect(await transport.page(config, url, headers: headers), _png);
        } else {
          expect((await transport.send(config, url, headers: headers)).bytes, _png);
        }
        expect(seen.map((r) => r.url.origin), [url.origin, url.origin, destination, destination]);
        expect(seen.every((r) => !r.followRedirects), isTrue);
        for (final request in seen.take(2)) {
          expect(request.headers['authorization'], 'Bearer $_secret');
          expect(request.headers['cookie'], 'session=$_secret');
          expect(request.headers['x-api-key'], _secret);
        }
        for (final request in seen.skip(2)) {
          for (final header in ['authorization', 'cookie', 'x-api-key']) {
            expect(request.headers[header], isNull);
          }
        }
      }
      expect(logs.where((l) => l.startsWith('[Http]')), hasLength(8));
      for (final fragment in ['privateShelf', 'secretPath', _secret, _host]) {
        expect(logs.join(), isNot(contains(fragment)));
      }
    });
  }

  test('公网实例的每一跳拒绝内网、回环与带凭据地址', () async {
    for (final destination in [
      'https://10.0.0.1/page',
      'https://localhost/page',
      'http://127.0.0.1/page',
      'http://192.168.1.20/page',
      'https://reader:$_secret@$_host/page',
    ]) {
      var calls = 0;
      final transport = _transport((_) async => ++calls == 1 ? _redirect(destination) : _image());
      await expectLater(transport.page(config, url), _remoteFailure, reason: destination);
      expect(calls, 1);
    }
  });

  test('跨源 307 不重放 POST 请求体，跳转地址携带实例密钥时拒发', () async {
    for (final post in [true, false]) {
      var calls = 0;
      final transport = _transport((_) async {
        calls++;
        final location = post ? 'https://cdn.example.org/graphql' : 'https://cdn.example.org/page?key=$_secret';
        return http.Response('', 307, headers: {'location': location});
      });
      final request = post ? transport.send(config, url, method: 'POST', body: 'query') : transport.send(config, url);
      await expectLater(
        request,
        throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.restricted)),
      );
      expect(calls, 1);
    }
  });

  test('最多四次跳转，第五个重定向响应之后不再发包', () async {
    for (final redirects in [4, 5]) {
      var calls = 0;
      final transport = _transport((_) async => ++calls <= redirects ? _redirect('/next/$calls') : _image());
      if (redirects == 4) {
        expect(await transport.page(config, url), _png);
      } else {
        await expectLater(transport.page(config, url), _remoteFailure);
      }
      expect(calls, 5);
    }
  });

  for (final asDate in [false, true]) {
    test('429 Retry-After ${asDate ? "HTTP 日期" : "秒数"} 在浏览和下载间共享冷却，不自动重放', () async {
      var now = DateTime.utc(2026, 12, 1, 10);
      final until = now.add(const Duration(seconds: 30));
      var calls = 0;
      final transport = _transport((_) async {
        calls++;
        return calls == 1
            ? http.Response('', 429, headers: {'Retry-After': asDate ? HttpDate.format(until) : '30'})
            : _image();
      }, now: () => now);
      final limited = throwsA(
        isA<MangaRemoteException>()
            .having((e) => e.code, 'code', MangaErrorCode.rateLimited)
            .having((e) => e.retryAt, 'retryAt', until),
      );
      if (asDate) {
        await expectLater(transport.page(config, url, purpose: MangaPurpose.download), limited);
      } else {
        await expectLater(transport.send(config, url), limited);
      }
      now = until.subtract(const Duration(seconds: 1));
      if (asDate) {
        await expectLater(transport.send(config, url.resolve('/catalog')), limited);
      } else {
        await expectLater(transport.page(config, url.resolve('/download'), purpose: MangaPurpose.download), limited);
      }
      expect(calls, 1);
      now = until.add(const Duration(seconds: 1));
      expect(await transport.page(config, url), _png);
      expect(calls, 2);
    });
  }

  test('声明长度超过元数据 4 MiB、封面 8 MiB 或原图 32 MiB，接收前中断', () async {
    final cancelled = <int>[];
    final transport = MangaRemoteHttp(
      network: const OnlineNetworkPolicy(),
      client: MockClient.streaming((request, _) async {
        final limit = switch (request.url.path) {
          '/catalog' => 4 << 20,
          '/thumbnail' => 8 << 20,
          _ => 32 << 20,
        };
        final stream = StreamController<List<int>>(onCancel: () => cancelled.add(limit));
        stream.add(_png);
        unawaited(stream.close());
        return http.StreamedResponse(stream.stream, 200, contentLength: limit + 1);
      }),
    );
    addTearDown(transport.close);
    final over = throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.budgetExceeded));
    await expectLater(transport.send(config, url.resolve('/catalog')), over);
    final connector = createMangaRemoteConnector(transport, config);
    addTearDown(connector.close);
    await expectLater(connector.cover(MangaRemoteCoverRef(uri: url.resolve('/thumbnail'))), over);
    await expectLater(transport.page(config, url), over);
    expect(cancelled, [4 << 20, 8 << 20, 32 << 20]);
  });

  test('服务器发完有效 PNG 却比声明长度少一个字节，不能把截断响应交给阅读器', () async {
    final transport = MangaRemoteHttp(
      network: const OnlineNetworkPolicy(),
      client: MockClient.streaming(
        (request, _) async => http.StreamedResponse(
          Stream.value(_png),
          200,
          contentLength: _png.length + 1,
          headers: {'content-type': 'image/png'},
        ),
      ),
    );
    addTearDown(transport.close);
    await expectLater(transport.page(config, url), _remoteFailure);
  });

  test('声称是 PNG 的 HTML 挑战页、401 与 503 均失败且不重试', () async {
    for (final (status, code) in [
      (200, MangaErrorCode.challengeRequired),
      (401, MangaErrorCode.unauthorized),
      (503, MangaErrorCode.challengeRequired),
    ]) {
      var calls = 0;
      final transport = _transport((_) async {
        calls++;
        return http.Response('<html>$_secret</html>', status, headers: {'content-type': 'image/png'});
      });
      await expectLater(
        transport.page(config, url),
        throwsA(
          isA<MangaRemoteException>()
              .having((e) => e.code, 'code', code)
              .having((e) => e.message, 'message', isNot(contains(_secret))),
        ),
      );
      expect(calls, 1);
    }
  });
}

MangaRemoteConnector _connector(
  MangaRemoteKind kind,
  MockClientHandler handler, {
  MangaRemoteAuthKind auth = MangaRemoteAuthKind.none,
  Directory? cache,
  bool useRest = false,
  MangaRemoteVaultPort? vault,
}) {
  final connector = createMangaRemoteConnector(
    _transport(handler),
    _config(kind: kind, auth: auth, useRest: useRest),
    cacheDirectory: cache,
    vault: vault,
  );
  addTearDown(connector.close);
  return connector;
}

Future<void> _readBook(MangaRemoteConnector connector, MangaRemoteMangaItem book) async {
  expect(book.title, '星河');
  final chapter = (await connector.chapters(book.id)).single;
  final page = (await connector.pages(book.id, chapter.id)).single;
  try {
    expect(await connector.page(page), _png);
  } finally {
    await page.releaseArchive?.call();
  }
}

void _connectorTests() {
  test('四种自托管连接器均可按实例使用局域网 HTTP，保留反代目录和同源凭据', () async {
    final logs = _captureDiagnostics();
    for (final kind in MangaRemoteKind.values) {
      final config = MangaRemoteServerConfig(
        instanceId: 'test_${kind.name}',
        displayName: '样本书库',
        kind: kind,
        origin: Uri.parse('http://nas.local:4567/library'),
        allowPrivateNetwork: true,
        authKind: kind == MangaRemoteKind.komga ? MangaRemoteAuthKind.basic : MangaRemoteAuthKind.bearer,
        username: kind == MangaRemoteKind.komga ? 'reader' : '',
        secret: _secret,
      );
      final requests = <http.Request>[];
      final client = _transport((request) async {
        requests.add(request);
        return switch (kind) {
          MangaRemoteKind.komga => _json({'content': <Object>[], 'last': true}),
          MangaRemoteKind.kavita => _json(<Object>[]),
          MangaRemoteKind.suwayomi => _json({
            'data': {
              'mangas': {'nodes': <Object>[], 'pageInfo': {'hasNextPage': false}},
            },
          }),
          MangaRemoteKind.opds => _json({'publications': <Object>[]}),
        };
      });
      final connector = createMangaRemoteConnector(client, config);
      addTearDown(connector.close);
      expect((await connector.browse()).items, isEmpty);
      final request = requests.single;
      expect(request.url.origin, config.origin.origin);
      expect(request.url.path, startsWith('/library'));
      expect(request.headers['authorization'], kind == MangaRemoteKind.komga ? 'Basic $_basicToken' : 'Bearer $_secret');
    }
    for (final fragment in [_secret, _basicToken, 'nas.local', '/library']) {
      expect(logs.join(), isNot(contains(fragment)));
    }
  });

  test('目录检索的重定向不能将检索词交给其他主机', () async {
    var calls = 0;
    final client = _transport((request) async {
      calls++;
      return _redirect('https://cdn.example.org/?search=sample');
    });
    final connector = createMangaRemoteConnector(client, _config());
    addTearDown(connector.close);
    await expectLater(connector.browse(query: 'sample'), _remoteFailure);
    expect(calls, 1);
  });

  for (final auth in [MangaRemoteAuthKind.basic, MangaRemoteAuthKind.apiKey]) {
    test('Komga ${auth.name} 搜索、章节和原图，页码从 1 开始', () async {
      final requests = <http.Request>[];
      final connector = _connector(MangaRemoteKind.komga, (request) async {
        requests.add(request);
        return switch (request.url.path) {
          '/api/v1/series' => _json({
            'content': [
              {'id': 's1', 'name': '星河'},
            ],
            'last': true,
          }),
          '/api/v1/series/s1/books' => _json({
            'content': [
              {
                'id': 'b1',
                'name': '第1话',
                'number': 1,
                'media': {'pagesCount': 1},
              },
            ],
            'last': true,
          }),
          '/api/v1/books/b1/pages' => _json([
            {'number': 1},
          ]),
          '/api/v1/series/s1/thumbnail' || '/api/v1/books/b1/pages/1' => _image(),
          _ => fail('Komga 请求路径错误'),
        };
      }, auth: auth);
      const query = '星河 & 星云';
      final book = (await connector.browse(query: query)).items.single;
      expect(book.cover?.uri.path, '/api/v1/series/s1/thumbnail');
      expect(await connector.cover(book.cover!), _png);
      await _readBook(connector, book);
      expect(requests.first.url.queryParameters['search'], query);
      expect(requests, hasLength(5));
      for (final request in requests) {
        expect(request.method, 'GET');
        expect(request.url.toString(), isNot(contains(_secret)));
        if (auth == MangaRemoteAuthKind.apiKey) {
          expect(request.headers['x-api-key'], _secret);
          expect(request.headers['authorization'], isNull);
        } else {
          expect(request.headers['authorization'], 'Basic $_basicToken');
          expect(request.headers['x-api-key'], isNull);
        }
      }
    });
  }

  test('Basic 令牌被服务端原样回显，实例 ID、书名与内容 ID 均不能携带', () async {
    final unsafe = MangaRemoteServerConfig(
      instanceId: _basicToken,
      displayName: '样本书库',
      kind: MangaRemoteKind.komga,
      origin: Uri.https(_host),
      authKind: MangaRemoteAuthKind.basic,
      username: 'reader',
      secret: _secret,
    );
    expect(unsafe.validate, _remoteFailure);
    var echoId = false;
    final connector = _connector(
      MangaRemoteKind.komga,
      (_) async => _json({
        'content': [
          {'id': echoId ? _basicToken : 's1', 'name': '前缀 $_basicToken'},
        ],
        'last': true,
      }),
      auth: MangaRemoteAuthKind.basic,
    );
    final book = (await connector.browse()).items.single;
    expect(book.title, isNot(contains(_basicToken)));
    echoId = true;
    await expectLater(connector.browse(), _remoteFailure);
  });

  test('Komga 按页推进，响应中的地址和凭据不进入书名，重复章节页中止同步', () async {
    final requests = <Uri>[];
    final connector = _connector(MangaRemoteKind.komga, (request) async {
      requests.add(request.url);
      final catalog = request.url.path == '/api/v1/series';
      final first = request.url.queryParameters['page'] == '0';
      return _json({
        'content': [
          if (catalog)
            {'id': first ? 's1' : 's2', 'name': first ? 'https://$_host/secret' : _secret}
          else
            {'id': 'c1', 'name': '第1话'},
        ],
        'last': catalog && !first,
      });
    }, auth: MangaRemoteAuthKind.apiKey);
    final first = await connector.browse();
    expect(first.nextCursor, isNotNull);
    expect(first.items.single.title, isNot(contains(_host)));
    final second = await connector.browse(cursor: first.nextCursor);
    expect(second.items.single.id, 's2');
    expect(second.items.single.title, isNot(contains(_secret)));
    expect(second.nextCursor, isNull);
    await expectLater(connector.chapters(first.items.single.id), _remoteFailure);
    expect(requests.map((url) => url.queryParameters['page']), ['0', '1', '0', '1']);
  });

  test('Kavita 并发操作只申请一个 JWT，认证与读图日志不含私服凭据', () async {
    final logs = _captureDiagnostics();
    const token = 'syntheticJWT';
    var authentications = 0;
    var lists = 0;
    final connector = _connector(MangaRemoteKind.kavita, (request) async {
      final url = request.url;
      expect(request.headers['x-api-key'], isNull);
      if (url.path == '/api/Plugin/authenticate') {
        authentications++;
        expect(request.method, 'POST');
        expect(url.queryParameters['apiKey'], _secret);
        expect(request.headers['authorization'], isNull);
        return _json({'token': token});
      }
      expect(request.headers['authorization'], 'Bearer $token');
      expect(url.toString(), isNot(contains(_secret)));
      switch (url.path) {
        case '/api/Series/all-v2':
          lists++;
          expect(request.method, 'POST');
          return _json([
            {'id': 1, 'name': '星河'},
          ]);
        case '/api/Series/1':
          expect(request.method, 'GET');
          return _json({'id': 1, 'name': '星河新篇'});
        case '/api/image/series-cover':
          expect(request.method, 'GET');
          expect(url.queryParameters, {'seriesId': '1'});
          return _image();
        case '/api/Series/volumes':
          expect(url.queryParameters['seriesId'], '1');
          return _json([
            {
              'chapters': [
                {'id': 2, 'number': '3', 'title': '第3话', 'pages': 1},
              ],
            },
          ]);
        case '/api/Reader/chapter-info':
          expect(url.queryParameters['chapterId'], '2');
          return _json({'pages': 1});
        case '/api/Reader/image':
          expect(url.queryParameters['chapterId'], '2');
          expect(url.queryParameters['page'], '0');
          return _image();
        default:
          fail('Kavita 请求路径错误');
      }
    }, auth: MangaRemoteAuthKind.apiKey);
    final results = await Future.wait([connector.browse(), connector.browse()]);
    expect(results.first.items.single.id, results.last.items.single.id);
    final cover = results.first.items.single.cover!;
    expect(await connector.cover(cover), _png);
    await _readBook(connector, results.first.items.single);
    final refreshed = await connector.readMetadata('1', const [], MangaPurpose.maintenance, Completer<void>().future);
    expect((refreshed.id, refreshed.title), ('1', '星河新篇'));
    expect(refreshed.cover?.uri, cover.uri);
    expect((authentications, lists), (1, 2));
    expect(logs.where((line) => line.startsWith('[Http]')), hasLength(8));
    for (final fragment in [_secret, _host, token, 'apiKey=']) {
      expect(logs.join(), isNot(contains(fragment)));
    }
  });

  test('Kavita 认证失败时不重放、不泄露异常中的 URL 和密钥', () async {
    final logs = _captureDiagnostics();
    var calls = 0;
    final connector = _connector(MangaRemoteKind.kavita, (request) async {
      calls++;
      throw http.ClientException('invalid $_secret', request.url);
    }, auth: MangaRemoteAuthKind.apiKey);
    await expectLater(
      connector.browse(),
      throwsA(isA<MangaRemoteException>().having((e) => e.toString(), 'message', isNot(contains(_secret)))),
    );
    expect(calls, 1);
    expect(logs.where((line) => line.startsWith('[Http]')), hasLength(1));
    expect(logs.join(), isNot(contains(_secret)));
    expect(logs.join(), isNot(contains(_host)));
  });

  test('Kavita 同时换票，取消首个调用不影响另一个调用', () async {
    const deadline = Duration(seconds: 5);
    final started = Completer<void>(), release = Completer<void>(), cancel = Completer<void>();
    var authentications = 0, browses = 0;
    final connector = _connector(MangaRemoteKind.kavita, (request) async {
      if (request.url.path == '/api/Plugin/authenticate') {
        authentications++;
        if (!started.isCompleted) started.complete();
        await release.future.timeout(deadline);
        return _json({'token': 'sampleJWT'});
      }
      browses++;
      return _json([
        {'id': 1, 'name': '星河'},
      ]);
    }, auth: MangaRemoteAuthKind.apiKey);
    final cancelled = expectLater(
      connector.browse(cancel: cancel.future),
      throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.cancelled)),
    );
    await started.future.timeout(deadline);
    final second = connector.browse();
    try {
      cancel.complete();
      await cancelled.timeout(deadline);
    } finally {
      release.complete();
    }
    expect((await second.timeout(deadline)).items.single.title, '星河');
    expect((authentications, browses), (1, 1));
  });

  test('Kavita 认证失效不原地重放，下一次用户搜索重新获取 JWT', () async {
    var auth = 0, searches = 0;
    final connector = _connector(MangaRemoteKind.kavita, (request) async {
      if (request.url.path == '/api/Plugin/authenticate') {
        return _json({'token': 'jwt${++auth}'});
      }
      expect(request.url.path, '/api/Search/search');
      expect(request.url.queryParameters['queryString'], '星河');
      expect(request.headers['authorization'], 'Bearer jwt${++searches}');
      if (searches == 1) return http.Response('', 401);
      return _json({
        'series': [
          {'seriesId': 1, 'name': '星河'},
        ],
      });
    }, auth: MangaRemoteAuthKind.apiKey);
    await expectLater(
      connector.browse(query: '星河'),
      throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.unauthorized)),
    );
    expect((auth, searches), (1, 1));
    expect((await connector.browse(query: '星河')).items.single.title, '星河');
    expect((auth, searches), (2, 2));
  });

  for (final rest in [false, true]) {
    test('Suwayomi ${rest ? 'REST' : 'GraphQL'} 按绑定书号刷新书名、作者、状态和标签', () async {
      const metadata = {
        'id': 7,
        'title': '星河新篇',
        'thumbnailUrl': '/api/v1/manga/7/thumbnail',
        'author': '合成工作室',
        'status': 'ONGOING',
        'genre': ['冒险', '科幻'],
      };
      final connector = _connector(MangaRemoteKind.suwayomi, (request) async {
        if (rest) {
          expect((request.method, request.url.path), ('GET', '/api/v1/manga/7'));
          return _json(metadata);
        }
        expect((request.method, request.url.path), ('POST', '/api/graphql'));
        final body = jsonDecode(utf8.decode(request.bodyBytes)) as Map<String, Object?>;
        expect(body['query'], contains(r'manga(id: $id)'));
        expect(body['query'], contains('thumbnailUrl'));
        expect(body['variables'], {'id': 7});
        return _json({
          'data': {'manga': metadata},
        });
      }, useRest: rest);
      final book = await connector.readMetadata('7', const [], MangaPurpose.maintenance, Completer<void>().future);
      expect((book.id, book.title, book.author), ('7', '星河新篇', '合成工作室'));
      expect(book.cover?.uri.path, '/api/v1/manga/7/thumbnail');
      expect(book.status, MangaStatus.ongoing);
      expect(book.tags, {'冒险', '科幻'});
    });
  }

  test('Suwayomi GraphQL 读取书架、章节与页面列表，页链接从实例解析', () async {
    final requests = <http.Request>[];
    const pageInfo = {'hasNextPage': false};
    final connector = _connector(MangaRemoteKind.suwayomi, (request) async {
      requests.add(request);
      expect(request.headers['authorization'], 'Bearer $_secret');
      if (request.url.path == '/api/v1/manga/1/chapter/2/page/0' ||
          request.url.path == '/api/v1/manga/1/thumbnail') {
        return _image();
      }
      expect(request.url.path, '/api/graphql');
      expect(request.method, 'POST');
      final body = jsonDecode(utf8.decode(request.bodyBytes)) as Map<String, dynamic>;
      final operation = body['query'] as String;
      if (operation.contains('fetchChapterPages')) {
        return _json({
          'data': {
            'fetchChapterPages': {
              'pages': ['/api/v1/manga/1/chapter/2/page/0'],
            },
          },
        });
      }
      if (operation.contains('chapters')) {
        return _json({
          'data': {
            'chapters': {
              'nodes': [
                {'id': 2, 'name': '第2话', 'chapterNumber': 2, 'pageCount': 1},
              ],
              'pageInfo': pageInfo,
            },
          },
        });
      }
      expect(operation, contains('mangas'));
      expect(operation, contains('thumbnailUrl'));
      return _json({
        'data': {
          'mangas': {
            'nodes': [
              {'id': 1, 'title': '星河', 'thumbnailUrl': 'api/v1/manga/1/thumbnail'},
            ],
            'pageInfo': pageInfo,
          },
        },
      });
    }, auth: MangaRemoteAuthKind.bearer);
    final book = (await connector.browse()).items.single;
    expect(book.cover?.uri, requests.single.url.resolve('/api/v1/manga/1/thumbnail'));
    expect(await connector.cover(book.cover!), _png);
    await _readBook(connector, book);
    expect(requests, hasLength(5));
  });

  test('Suwayomi 忽略跨源或有问题的缩略图，保留书目', () async {
    final connector = _connector(MangaRemoteKind.suwayomi, (request) async {
      if (request.url.path == '/api/v1/category') return _json([{'id': 0}]);
      return _json([
        {'id': 1, 'title': '甲', 'thumbnailUrl': request.url.resolve('/thumbnail').toString()},
        {'id': 2, 'title': '乙', 'thumbnailUrl': '//cdn.example.com/image'},
        {'id': 3, 'title': '丙', 'thumbnailUrl': '/img#fragment'},
        {'id': 4, 'title': '丁', 'thumbnailUrl': 'data:image/png;base64,AAAA'},
        {'id': 5, 'title': '戊', 'thumbnailUrl': 'https://@example.com/img'},
      ]);
    }, useRest: true);
    final books = (await connector.browse()).items;
    expect(books, hasLength(5));
    expect(books.first.cover?.uri.path, '/thumbnail');
    expect(books.skip(1).map((book) => book.cover), everyElement(isNull));
  });

  test('Suwayomi 不能把 GraphQL 业务异常当空书架或静默切换协议', () async {
    var calls = 0;
    final connector = _connector(MangaRemoteKind.suwayomi, (_) async {
      calls++;
      return _json({
        'errors': [
          {'message': 'server error $_secret'},
        ],
      });
    });
    await expectLater(
      connector.browse(),
      throwsA(isA<MangaRemoteException>().having((e) => e.toString(), 'message', isNot(contains(_secret)))),
    );
    expect(calls, 1);
  });

  test('Suwayomi 显式选 REST v1 后只走分类、漫画、章节和页接口', () async {
    final seen = <String>[];
    final connector = _connector(MangaRemoteKind.suwayomi, (request) async {
      seen.add(request.url.path);
      expect(request.method, 'GET');
      return switch (request.url.path) {
        '/api/v1/category' => _json([
          {'id': 0, 'name': '默认'},
        ]),
        '/api/v1/category/0' => _json([
          {'id': 1, 'title': '星河'},
        ]),
        '/api/v1/manga/1/chapters' => _json([
          {'index': 2, 'name': '第2章', 'chapterNumber': 2, 'pageCount': 1},
        ]),
        '/api/v1/manga/1/chapter/2' => _json({'pageCount': 1}),
        '/api/v1/manga/1/chapter/2/page/0' => _image(),
        _ => fail('Suwayomi REST 请求路径错误'),
      };
    }, useRest: true);
    await _readBook(connector, (await connector.browse()).items.single);
    expect(seen, hasLength(5));
  });
}

http.Response _atom(String text, {String type = 'application/atom+xml'}) =>
    http.Response.bytes(utf8.encode(text), 200, headers: {'content-type': type});

void _opdsTests() {
  test('1.2 Atom 解析 OpenSearch，相对地址在当前目录解析，归档按原始字节读回', () async {
    final cache = await Directory.systemTemp.createTemp('manga-opds-test-');
    addTearDown(() => cache.delete(recursive: true));
    final logs = _captureDiagnostics();
    final requests = <Uri>[];
    final connector = _connector(MangaRemoteKind.opds, (request) async {
      final url = request.url;
      requests.add(url);
      return switch (url.path) {
        '' || '/' => _atom('''<feed xmlns="http://www.w3.org/2005/Atom">
          <title>目录</title>
          <link rel="search" type="application/opensearchdescription+xml" href="/search.xml"/>
        </feed>'''),
        '/search.xml' => _atom('''<OpenSearchDescription xmlns="http://a9.com/-/spec/opensearch/1.1/">
          <ShortName>搜索</ShortName>
          <Url type="application/atom+xml" template="https://$_host/results/feed?q={searchTerms}"/>
        </OpenSearchDescription>''', type: 'application/opensearchdescription+xml'),
        '/results/feed' => _atom('''<feed xmlns="http://www.w3.org/2005/Atom">
          <title>搜索结果</title>
          <entry>
            <id>urn:uuid:synthetic</id><title>星河</title>
            <link rel="http://opds-spec.org/image" href="book.png"/>
            <link rel="http://opds-spec.org/image/thumbnail" href="thumb.png"/>
            <link rel="http://opds-spec.org/acquisition" type="application/vnd.comicbook+zip"
              href="./archive.cbz?token=$_secret"/>
          </entry>
        </feed>'''),
        '/results/thumb.png' => _image(),
        '/results/archive.cbz' => http.Response.bytes(
          await File('test/fixtures/manga_native/page.zip').readAsBytes(),
          200,
          headers: {'content-type': 'application/vnd.comicbook+zip'},
        ),
        _ => fail('OPDS 取书地址错误'),
      };
    }, cache: cache);
    const query = '星河 +&?';
    final book = (await connector.browse(query: query)).items.single;
    expect(book.id, isNot(contains(_host)));
    expect(book.id, isNot(contains(_secret)));
    expect(book.cover?.uri.path, '/results/thumb.png');
    expect(await connector.cover(book.cover!), _png);
    await _readBook(connector, book);
    expect(await cache.list().toList(), isEmpty);
    final search = requests.firstWhere((url) => url.path == '/results/feed');
    expect(search.queryParameters, {'q': query});
    expect(requests.last.queryParameters['token'], _secret);
    expect(logs.join(), isNot(contains(_secret)));
  });

  test('2.0 JSON 使用 readingOrder 取原图，跨源图片不带实例凭据', () async {
    final requests = <http.Request>[];
    final connector = _connector(MangaRemoteKind.opds, (request) async {
      requests.add(request);
      if (request.url.host == 'cdn.example.com') return _image();
      return _json({
        'metadata': {'title': '目录'},
        'publications': [
          {
            'metadata': {'title': '星河', 'identifier': 'urn:sample:1'},
            'images': [
              {'href': 'https://cdn.example.com/cover.png', 'type': 'image/png'},
            ],
            'readingOrder': [
              {'href': 'https://cdn.example.com/01.png', 'type': 'image/png'},
            ],
          },
        ],
      });
    }, auth: MangaRemoteAuthKind.bearer);
    final book = (await connector.browse()).items.single;
    expect(book.cover?.uri.path, '/cover.png');
    expect(await connector.cover(book.cover!), _png);
    expect(requests.last.headers['authorization'], isNull);
    await _readBook(connector, book);
    expect(requests.first.headers['authorization'], 'Bearer $_secret');
    expect(requests.last.url.path, '/01.png');
    expect(requests.last.headers['authorization'], isNull);
  });

  test('2.0 忽略错误的可选封面，继续读书并选取后续有效封面', () async {
    final images = [
      false,
      const <Object>[],
      [null, '', <String, Object>{}, {'href': '  '}, {'href': 'file:///bad'}],
      [null, {'href': 0}, {'href': '/cover.png'}],
    ];
    final connector = _connector(MangaRemoteKind.opds, (request) async {
      if (request.url.path == '/page.png') return _image();
      return _json({
        'publications': [
          for (final (index, covers) in images.indexed)
            {
              'metadata': {'title': '星河', 'identifier': 'urn:sample:$index'},
              'images': covers,
              'readingOrder': [{'href': '/page.png', 'type': 'image/png'}],
            },
        ],
      });
    });
    final books = (await connector.browse()).items;
    expect(books.map((book) => book.cover?.uri.path), [null, null, null, '/cover.png']);
    for (final book in books) {
      await _readBook(connector, book);
    }
  });

  test('OpenSearch 描述和搜索结果的跨源跳转被拒绝，未选择的站点收不到检索词', () async {
    for (final path in ['/search.xml', '/search']) {
      final seen = <Uri>[];
      final connector = _connector(MangaRemoteKind.opds, (request) async {
        final url = request.url;
        seen.add(url);
        if (url.path == path) return _redirect('https://other.example.org/results?query=$_secret');
        if (url.path == '/search.xml') {
          return _atom('''<OpenSearchDescription xmlns="http://a9.com/-/spec/opensearch/1.1/">
            <Url type="application/atom+xml" template="/search?q={searchTerms}"/>
          </OpenSearchDescription>''', type: 'application/opensearchdescription+xml');
        }
        return _atom('''<feed xmlns="http://www.w3.org/2005/Atom">
          <link rel="search" type="application/opensearchdescription+xml" href="/search.xml"/>
        </feed>''');
      });
      await expectLater(connector.browse(query: _secret), _remoteFailure);
      expect(seen.last.path, path);
      expect(seen.every((uri) => uri.host == _host), isTrue);
    }
  });

  test('OPDS 搜索结果的 next 不能把检索词转交另一主机', () async {
    final seen = <Uri>[];
    final connector = _connector(MangaRemoteKind.opds, (request) async {
      seen.add(request.url);
      return _json({
        'links': [
          if (request.url.path == '/search')
            {'rel': 'next', 'href': 'https://other.example.org/next?query=$_secret'}
          else
            {'rel': 'search', 'href': '/search{?query}', 'type': 'application/opds+json', 'templated': true},
        ],
        'publications': <Object>[],
      });
    });
    final result = await connector.browse(query: _secret);
    expect(result.nextCursor, isNotNull);
    await expectLater(connector.browse(cursor: result.nextCursor, query: _secret), _remoteFailure);
    expect(seen, hasLength(2));
    expect(seen.every((uri) => uri.host == _host), isTrue);
  });

  test('2.0 目录以模板检索，重开后用已授权目录的 PSE 链接按页取图', () async {
    const query = '星河 + 书';
    final vault = MemoryMangaRemoteVault();
    final config = _config(kind: MangaRemoteKind.opds);
    await vault.save(config);
    final seen = <Uri>[];
    Future<http.Response> handle(http.Request request) async {
      seen.add(request.url);
      return switch (request.url.path) {
        '' || '/' => _json({
          'navigation': [
            {'title': '分区', 'href': '/library', 'type': 'application/opds+json'},
          ],
        }),
        '/library' => _json({
          'links': [
            {'rel': 'search', 'href': '/search{?query}', 'type': 'application/atom+xml', 'templated': true},
          ],
          'publications': <Object>[],
        }),
        '/search' => _atom('''<feed xmlns="http://www.w3.org/2005/Atom" xmlns:pse="http://vaemendis.net/opds-pse/ns">
          <entry>
            <id>urn:example:1</id><title>星河</title>
            <link rel="http://opds-spec.org/image" href="book.png"/>
            <link rel="http://vaemendis.net/opds-pse/stream" type="image/png"
              href="/tiles/{pageNumber}.png" pse:count="2"/>
          </entry>
        </feed>'''),
        '/tiles/1.png' => _image(),
        _ => fail('请求了未选择的目录或图片'),
      };
    }

    final connector = _connector(MangaRemoteKind.opds, handle, vault: vault);
    final directory = (await connector.browse()).items.single;
    expect(directory.navigationCursor, isNotNull);
    final book = (await connector.browse(cursor: directory.navigationCursor, query: query)).items.single;
    expect(book.cover?.uri.path, '/book.png');
    expect(seen.last.queryParameters['query'], query);
    expect(await vault.readLink(config.instanceId, book.id), isNull);
    final chapter = (await connector.chapters(book.id)).single;
    expect(chapter.pageCount, 2);
    expect(await vault.readLink(config.instanceId, book.id), seen.last);
    await connector.close();
    final reopened = _connector(MangaRemoteKind.opds, handle, vault: vault);
    final pages = await reopened.pages(book.id, chapter.id);
    expect(seen.last.queryParameters['query'], query);
    expect(pages.map((p) => p.uri.path), ['/tiles/0.png', '/tiles/1.png']);
    expect(await reopened.page(pages.last), _png);
    expect(seen.last.path, '/tiles/1.png');
  });

  test('拒绝 Atom DTD、外部实体和截断条目，绝不请求实体引用', () async {
    for (final input in [
      '''<!DOCTYPE feed [<!ENTITY external SYSTEM "https://cdn.example.org/test">]>
         <feed xmlns="http://www.w3.org/2005/Atom"><title>&external;</title></feed>''',
      '''<!DOCTYPE feed [<!ENTITY name "示例">]>
         <feed xmlns="http://www.w3.org/2005/Atom"><title>&name;</title></feed>''',
      '<feed xmlns="http://www.w3.org/2005/Atom"><entry><title>星河</title>',
    ]) {
      var calls = 0;
      final connector = _connector(MangaRemoteKind.opds, (_) async {
        calls++;
        return _atom(input);
      });
      await expectLater(connector.browse(), _remoteFailure);
      expect(calls, 1);
    }
  });
}
