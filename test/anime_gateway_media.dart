import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:http/testing.dart';

import 'package:superxd/domain/anime_models.dart' show AnimeSidecarKind;
import 'package:superxd/domain/anime_subtitle_parser.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/gateway/anime/anime_gateway_http.dart';
import 'package:superxd/gateway/anime/anime_media_gateway.dart';

const _hosts = {'cdn.example.com'};
final _manifest = Uri.parse(
  'https://cdn.example.com/path/private.m3u8?s=secret',
);
final _movie = Uri.parse('https://cdn.example.com/path/movie.mp4?s=secret');
const _vod = '#EXTM3U\n#EXTINF:4,\nvideo.ts\n#EXT-X-ENDLIST\n';
const _keyed =
    '#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI="key.bin"\n'
    '#EXTINF:4,\nvideo.ts\n#EXT-X-ENDLIST\n';
const _deadline = Duration(seconds: 3);

List<Uri> _lines(String playlist) => [
  for (final line in const LineSplitter().convert(playlist))
    if (line.trim().isNotEmpty && !line.startsWith('#')) Uri.parse(line),
];

List<Uri> _attributes(String playlist) => [
  for (final match in RegExp(r'URI="([^"]+)"').allMatches(playlist))
    Uri.parse(match[1]!),
];

// 只有回环地址可以连接真实套接字，播放器禁止跟随重定向。
class _Loopback extends HttpOverrides {}

void registerMediaTests() {
  group('AnimeMediaGateway', () {
    late IOClient player;
    late List<http.Request> requests;
    late List<String> logs;

    setUp(() {
      player = IOClient(
        HttpOverrides.runWithHttpOverrides<HttpClient>(
          HttpClient.new,
          _Loopback(),
        )..findProxy = (_) => 'DIRECT',
      );
      addTearDown(player.close);
      requests = [];
      logs = [];
      final previous = campusLog;
      final diagnostics = campusDiagnostics;
      campusLog = logs.add;
      campusDiagnostics = true;
      addTearDown(() {
        campusLog = previous;
        campusDiagnostics = diagnostics;
      });
    });

    AnimeMediaGateway open({
      MockClientHandler? reply,
      MockClientStreamHandler? stream,
      FutureOr<bool> Function()? before,
      bool Function(int)? current,
      AnimeSourceCookieJar? cookieJar,
    }) {
      final gateway = AnimeMediaGateway(
        client: stream != null
            ? MockClient.streaming(stream)
            : MockClient((request) async {
                requests.add(request);
                return reply != null
                    ? reply(request)
                    : http.Response('data', 200);
              }),
        onBeforeRequest: before,
        isGenerationCurrent: current,
        cookieJar: cookieJar,
      );
      addTearDown(gateway.close);
      return gateway;
    }

    Future<http.StreamedResponse> send(
      Uri url, {
      String method = 'GET',
      Map<String, String> headers = const {},
    }) {
      expect(url.host, '127.0.0.1');
      expect(url.scheme, 'http');
      return player
          .send(
            http.Request(method, url)
              ..followRedirects = false
              ..headers.addAll(headers),
          )
          .timeout(_deadline);
    }

    Future<http.Response> get(
      Uri url, {
      Map<String, String> headers = const {},
      String method = 'GET',
    }) async => http.Response.fromStream(
      await send(url, headers: headers, method: method),
    ).timeout(_deadline);

    Future<AnimeMediaLease> hls(AnimeMediaGateway gateway, {String? body}) =>
        gateway.registerHls(
          _manifest,
          allowedHosts: _hosts,
          generation: 1,
          body: body,
        );

    Future<AnimeMediaLease> movie(AnimeMediaGateway gateway) =>
        gateway.registerStream(_movie, allowedHosts: _hosts, generation: 1);

    final subtitle = _movie.resolve('video.srt');
    Matcher sidecarError(AnimeGatewayError code) => throwsA(
      isA<AnimeGatewayException>().having((error) => error.code, 'code', code),
    );

    test('附属文件沿用媒体租约和请求头，每跳复核授权，不暴露额外回环入口', () async {
      var allowed = true;
      final gateway = open(
        reply: (request) async {
          expect(request.followRedirects, isFalse);
          expect(request.headers['user-agent'], 'test/1');
          return http.Response(
            '',
            302,
            headers: {'location': '/denied/file.srt'},
          );
        },
      );
      final lease = await gateway.registerStream(
        _movie,
        allowedHosts: _hosts,
        generation: 1,
        headers: {'user-agent': 'test/1'},
        allowTarget: (uri) => uri.path.startsWith('/path/'),
      );
      final stop = Completer<void>();
      Future<void> read() => gateway.readSidecar(
        lease,
        subtitle,
        AnimeSidecarKind.subtitle,
        authorized: () => allowed,
        cancel: stop.future,
      );
      await expectLater(
        read(),
        sidecarError(AnimeGatewayError.invalidResponse),
      );
      expect(requests.single.url, subtitle);
      expect((await get(lease.url.resolve('1.srt'))).statusCode, 404);
      allowed = false;
      await expectLater(read(), sidecarError(AnimeGatewayError.denied));
      allowed = true;
      await gateway.releaseLease(lease.leaseId);
      await expectLater(read(), sidecarError(AnimeGatewayError.denied));
      expect(requests, hasLength(1));
      expect(logs.join(), isNot(contains(subtitle.path)));
    });

    test('附属文件跨来源直取和重定向均不转发原片源的请求头', () async {
      final other = Uri.https('subtitle.example.org', '/subtitle.srt');
      final gateway = open(
        reply: (request) async {
          if (request.url == subtitle) {
            return http.Response(
              '',
              302,
              headers: {'location': other.toString()},
            );
          }
          if (request.url == other) {
            return http.Response(
              '',
              302,
              headers: {'location': _movie.resolve('again.srt').toString()},
            );
          }
          return http.Response('text', 200);
        },
      );
      final lease = await gateway.registerStream(
        _movie,
        allowedHosts: {..._hosts, other.host},
        generation: 1,
        headers: {'referer': _movie.toString(), 'user-agent': 'test/1'},
      );
      for (final target in [subtitle, other]) {
        await gateway.readSidecar(
          lease,
          target,
          AnimeSidecarKind.subtitle,
          authorized: () => true,
          cancel: Completer<void>().future,
        );
      }
      expect(requests, hasLength(5));
      expect(requests.first.headers['referer'], _movie.toString());
      for (final request in requests.skip(1)) {
        expect(request.headers['referer'], isNull);
        expect(request.headers['user-agent'], isNull);
      }
    });

    test('在线播放字幕按字幕上限拒收过大的响应头，不占用媒体正文预算', () async {
      final gateway = open(
        stream: (request, body) async => http.StreamedResponse(
          const Stream.empty(),
          200,
          contentLength: AnimeSubtitleParser.maxBytes + 1,
        ),
      );
      final lease = await movie(gateway);
      await expectLater(
        gateway.readSidecar(
          lease,
          subtitle,
          AnimeSidecarKind.subtitle,
          authorized: () => true,
          cancel: Completer<void>().future,
        ),
        sidecarError(AnimeGatewayError.tooLarge),
      );
    });

    test('已取消的附属请求不发出，截断的字幕不交给解析器', () async {
      var sent = 0;
      final gateway = open(
        stream: (request, body) async {
          sent++;
          return http.StreamedResponse(
            Stream.value(utf8.encode('partial')),
            200,
            contentLength: 20,
          );
        },
      );
      final lease = await movie(gateway);
      Future<void> read(Future<void> cancel) => gateway.readSidecar(
        lease,
        subtitle,
        AnimeSidecarKind.subtitle,
        authorized: () => true,
        cancel: cancel,
      );
      await expectLater(
        read(Future.value()),
        sidecarError(AnimeGatewayError.cancelled),
      );
      expect(sent, 0);
      await expectLater(
        read(Completer<void>().future),
        sidecarError(AnimeGatewayError.invalidResponse),
      );
      expect(sent, 1);
    });

    for (final action in ['关闭弹幕', '撤权', '释放媒体']) {
      test('$action 会取消仍在等待响应的在线弹幕', () async {
        var allowed = true;
        final started = Completer<void>();
        final stop = Completer<void>();
        final response = Completer<http.Response>();
        final gateway = open(
          reply: (request) async {
            if (request.url == _movie) return http.Response('video', 200);
            started.complete();
            return response.future;
          },
        );
        final lease = await movie(gateway);
        final pending = expectLater(
          gateway.readSidecar(
            lease,
            _movie.resolve('comments.json'),
            AnimeSidecarKind.danmaku,
            authorized: () => allowed,
            cancel: stop.future,
          ),
          sidecarError(AnimeGatewayError.cancelled),
        );
        await started.future.timeout(_deadline);
        switch (action) {
          case '关闭弹幕':
            stop.complete();
          case '撤权':
            allowed = false;
            gateway.cancelDeniedSidecars();
          case '释放媒体':
            await gateway.releaseLease(lease.leaseId).timeout(_deadline);
        }
        await pending.timeout(_deadline);
        response.complete(http.Response('[]', 200));
        if (action != '释放媒体') expect((await get(lease.url)).body, 'video');
      });
    }

    test('并发注册共享回环端口，令牌与独立租约均不泄露上游地址', () async {
      final gateway = open();
      final leases = await Future.wait([movie(gateway), movie(gateway)]);
      final first = leases.first;
      expect(first.url.host, '127.0.0.1');
      expect(first.url.port, isPositive);
      expect(first.url.port, leases.last.url.port);
      expect(first.url.pathSegments.first.length, greaterThanOrEqualTo(22));
      expect(first.leaseId, isNot(leases.last.leaseId));
      expect(first.generation, 1);
      expect(first.url.pathSegments[1], first.leaseId);
      expect(first.url.hasQuery, isFalse);
      expect(first.url.toString(), isNot(contains('secret')));
      expect(first.url.toString(), isNot(contains(_movie.host)));
      expect(requests, isEmpty);
    });

    test('错令牌 403，伪造租约或资源 404，非读取方法 405，均不访问上游', () async {
      final url = (await movie(open())).url;
      Uri forge(int index) =>
          url.replace(pathSegments: [...url.pathSegments]..[index] = 'wrong');
      expect((await get(forge(0))).statusCode, 403);
      expect((await get(forge(1))).statusCode, 404);
      expect((await get(forge(url.pathSegments.length - 1))).statusCode, 404);
      expect((await get(url, method: 'POST')).statusCode, 405);
      expect(requests, isEmpty);
    });

    test('注册拒绝非 HTTP(S)、用户信息、私有地址与本机主机名', () async {
      final gateway = open();
      for (final address in [
        'file:///private/a',
        'https://user@cdn.example.com/a',
        'https://127.0.0.1/a',
        'https://[::1]/a',
        'https://10.0.0.4/a',
        'http://localhost:8080/a',
      ]) {
        final url = Uri.parse(address);
        await expectLater(
          gateway.registerStream(
            url,
            allowedHosts: {
              ..._hosts,
              if (InternetAddress.tryParse(url.host) != null) url.host,
            },
            generation: 1,
          ),
          throwsArgumentError,
        );
      }
      expect(requests, isEmpty);
    });

    test('注册拒绝注入头及非公网 Referer 和 Origin', () async {
      final gateway = open();
      for (final headers in [
        {'Authorization': 'token'},
        {'User-Agent': 'first\r\nX-Extra: hidden'},
        {'Referer': 'https://localhost/private'},
        {'Origin': 'http://10.0.0.1:80/'},
        {'Cookie': 'a=b\r\nX-Extra: hidden'},
      ]) {
        await expectLater(
          gateway.registerStream(
            _movie,
            allowedHosts: _hosts,
            generation: 1,
            headers: headers,
          ),
          throwsArgumentError,
        );
      }
      expect(requests, isEmpty);
    });

    test('动态 CDN 可跨域跳转，沿用冻结的 UA、Origin 和 Referer，隔离 Cookie 与参数', () async {
      final hosts = {..._hosts};
      final headers = {
        'User-Agent': 'player/1',
        'Referer': 'https://page.example.com/watch?token=private',
        'Origin': 'https://page.example.com',
        'Cookie': 'session=first',
      };
      final gateway = open(
        reply: (r) async => r.url == _movie
            ? http.Response(
                '',
                302,
                headers: {'location': 'http://edge.example.com:8080/next'},
              )
            : http.Response('media', 200),
      );
      final lease = await gateway.registerStream(
        _movie,
        allowedHosts: hosts,
        generation: 9,
        headers: headers,
      );
      hosts.clear();
      headers['User-Agent'] = 'changed';
      final result = await get(
        lease.url,
        headers: {'user-agent': 'override', 'cookie': 'local=secret'},
      );
      expect(result.body, 'media');
      expect(requests.length, 2);
      final initial = requests.first.headers;
      expect(initial['user-agent'], 'player/1');
      expect(initial['cookie'], 'session=first');
      expect(initial['referer'], 'https://page.example.com/watch');
      final seen = requests.last.headers;
      expect(seen['user-agent'], 'player/1');
      expect(seen['origin'], 'https://page.example.com');
      expect(seen['referer'], 'https://page.example.com/watch');
      expect(seen, isNot(contains('cookie')));
      expect(logs.join(), isNot(contains('session=')));
      expect(lease.lastRequest, (
        stage: '视频流',
        host: 'edge.example.com',
        status: 200,
      ));
    });

    test('跨站清单、密钥和分片逐跳按来源与端口匹配验证会话', () async {
      final edge = Uri.parse('http://edge.example.com:8080/master.m3u8');
      final key = Uri.parse('https://keys.example.com:8443/k');
      final chunk = Uri.parse('http://edge.example.com:9090/clip.ts');
      final jar = AnimeSourceCookieJar()
        ..save('a', edge, cookie: 'edge=1', userAgent: 'edge-agent')
        ..save('b', key, cookie: 'key=b', userAgent: 'other-agent')
        ..save('a', key, cookie: 'key=a', userAgent: 'key-agent');
      final gateway = open(
        cookieJar: jar,
        reply: (r) async {
          if (r.url == edge) {
            return http.Response(
              '#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI="$key"\n'
              '#EXTINF:4,\n$chunk\n#EXT-X-ENDLIST\n',
              200,
            );
          }
          return http.Response(r.url == key ? 'k' * 16 : 'media', 200);
        },
      );
      final lease = await gateway.registerHls(
        edge,
        allowedHosts: _hosts,
        generation: 1,
        sourceId: 'a',
        headers: {'user-agent': 'ordinary-agent'},
        allowTarget: (uri) => _hosts.contains(uri.host),
      );
      final body = (await get(lease.url)).body;
      expect(body, isNot(contains('.example.com')));
      expect((await get(_attributes(body).single)).body, 'k' * 16);
      expect((await get(_lines(body).single)).body, 'media');
      expect(requests.map((r) => r.url), [edge, key, chunk]);
      expect(requests.map((r) => r.headers['cookie']), [
        'edge=1',
        'key=a',
        null,
      ]);
      expect(requests.map((r) => r.headers['user-agent']), [
        'edge-agent',
        'key-agent',
        'ordinary-agent',
      ]);
      expect(lease.lastRequest?.stage, '分片');
    });

    test('主清单变量与原始查询值传入子清单，修复转义符并忽略外部调度', () async {
      const master = r'''#EXTM3U
#EXT-X-DEFINE:NAME="cdn",VALUE="https:\/\/edge.example.com:8443"
#EXT-X-DEFINE:QUERYPARAM="s"
#EXT-X-CONTENT-STEERING:SERVER-URI="https://127.0.0.1/injected"
#EXT-X-CUSTOM:VALUE="metadata"
#EXT-X-STREAM-INF:BANDWIDTH=42
{$cdn}/child.m3u8
''';
      const variant = r'''#EXTM3U
#EXT-X-DEFINE:IMPORT="s"
#EXT-X-MAP:URI="data\init.m4s"
#EXTINF:5,
data\part.m4s?s={$s}
#EXT-X-ENDLIST
''';
      final gateway = open(
        reply: (r) async => http.Response(
          r.url.path.endsWith('.m3u8') ? variant : 'media',
          200,
        ),
      );
      final lease = await gateway.registerHls(
        Uri.parse('https://cdn.example.com/show.m3u8?s=sig%2Fpart+tail'),
        allowedHosts: _hosts,
        generation: 1,
        body: master,
      );
      final body = (await get(lease.url)).body;
      expect(body, contains('#EXT-X-CUSTOM:VALUE="metadata"'));
      expect(body, isNot(contains('DEFINE')));
      expect(body, isNot(contains('injected')));
      final child = (await get(_lines(body).single)).body;
      expect(child, isNot(contains('sig')));
      expect((await get(_attributes(child).single)).body, 'media');
      expect((await get(_lines(child).single)).body, 'media');
      expect(requests.map((r) => r.url.toString()), [
        'https://edge.example.com:8443/child.m3u8',
        'https://edge.example.com:8443/data/init.m4s',
        'https://edge.example.com:8443/data/part.m4s?s=sig%2Fpart+tail',
      ]);
    });

    test('手动开启过滤只移除普通点播中的插播组，保留正片、直播和加密上下文', () async {
      const raw =
          '#EXTM3U\n#EXT-X-TARGETDURATION:60\n'
          '#EXTINF:60,\na.ts\n'
          '#EXT-X-DISCONTINUITY\n#EXTINF:5,\nad.ts\n'
          '#EXT-X-DISCONTINUITY\n#EXTINF:50,\nb.ts\n#EXT-X-ENDLIST\n';
      final gateway = open();
      Future<List<Uri>> rewrite(String body) async {
        final lease = await gateway.registerHls(
          _manifest,
          allowedHosts: _hosts,
          generation: 1,
          body: body,
          filterAds: true,
        );
        final response = await get(lease.url);
        expect(response.statusCode, 200);
        return _lines(response.body);
      }

      final source = await rewrite(raw);
      expect(source, hasLength(2));
      for (final url in source) {
        expect((await get(url)).body, 'data');
      }
      expect(requests.map((r) => r.url.path), ['/path/a.ts', '/path/b.ts']);
      expect(
        await rewrite(raw.replaceFirst('#EXT-X-ENDLIST', '')),
        hasLength(3),
      );
      expect(
        await rewrite(
          raw.replaceFirst(
            '#EXTM3U',
            '#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI="key"',
          ),
        ),
        hasLength(3),
      );
      expect(
        await rewrite(
          raw
              .replaceFirst('#EXT-X-DISCONTINUITY', '#EXT-X-CUE-OUT:30')
              .replaceFirst('#EXT-X-DISCONTINUITY', '#EXT-X-CUE-IN')
              .replaceFirst('#EXTINF:5,', '#EXTINF:30,'),
        ),
        hasLength(2),
      );
    });

    test('流式响应支持分块 gzip、deflate 和已经由网络层解压的内容', () async {
      final raw = utf8.encode('video' * 2000);
      for (final (encoding, payload) in [
        ('gzip', gzip.encode(raw)),
        ('deflate', zlib.encode(raw)),
        ('gzip', raw),
      ]) {
        final gateway = open(
          stream: (_, _) async => http.StreamedResponse(
            Stream.fromIterable([payload.sublist(0, 1), payload.sublist(1)]),
            200,
            headers: {'Content-Encoding': encoding},
            contentLength: 123,
          ),
        );
        final response = await get((await movie(gateway)).url);
        expect(response.statusCode, 200);
        expect(response.headers, isNot(contains('content-encoding')));
        expect(response.bodyBytes, raw);
      }
    });

    test('压缩清单解码后仍经过改写和字节上限检查', () async {
      final gateway = open(
        reply: (r) async => http.Response.bytes(
          gzip.encode(
            utf8.encode(
              requests.length == 1 ? _vod : '#EXTM3U\n${'x' * (2 << 20)}',
            ),
          ),
          200,
          headers: {'content-encoding': 'gzip'},
        ),
      );
      expect(
        _lines((await get((await hls(gateway)).url)).body).single.host,
        '127.0.0.1',
      );
      expect((await get((await hls(gateway)).url)).statusCode, 502);
    });

    test('上游失败只交付主机、阶段与真实 HTTP 状态', () async {
      final gateway = open(reply: (r) async => http.Response('private', 403));
      final lease = await hls(gateway);
      final response = await get(lease.url);
      expect(response.statusCode, 502);
      expect(response.body, isEmpty);
      expect(lease.lastRequest, (
        stage: '清单',
        host: _manifest.host,
        status: 403,
      ));
      expect(logs.join(), isNot(contains('secret')));
    });

    test('非 GET 原文仅留内存，按原 URL 改写初始段、部分分片与完整分片', () async {
      final lease = await hls(
        open(),
        body:
            '#EXTM3U\n'
            '#EXT-X-MAP:URI="../init.mp4"\n'
            '#EXT-X-PART:DURATION=0.5,URI="part.m4s"\n'
            '#EXTINF:5,\nvideo.m4s?t=secure\n#EXT-X-ENDLIST\n',
      );
      final response = await get(lease.url);
      expect(response.statusCode, 200);
      expect(response.body, isNot(contains('secure')));
      expect(requests, isEmpty);
      final targets = [..._attributes(response.body), ..._lines(response.body)];
      expect(targets, hasLength(3));
      for (final url in targets) {
        expect(url.origin, lease.url.origin);
        expect((await get(url)).body, 'data');
      }
      expect(requests.map((r) => r.url), [
        _manifest.resolve('../init.mp4'),
        _manifest.resolve('part.m4s'),
        _manifest.resolve('video.m4s?t=secure'),
      ]);
    });

    test('在线主清单、音轨和无扩展名子清单均回到网关，点播按地址缓存', () async {
      final gateway = open(
        reply: (r) async => http.Response(
          r.url == _manifest
              ? '#EXTM3U\n'
                    '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="x,y",URI="audio/index"\n'
                    '#EXT-X-STREAM-INF:BANDWIDTH=20,AUDIO="a"\nvariant\n'
              : _vod,
          200,
        ),
      );
      final lease = await hls(gateway);
      final master = (await get(lease.url)).body;
      expect((await get(lease.url)).body, master);
      final targets = [_attributes(master).single, _lines(master).single];
      for (final target in targets) {
        final playlist = (await get(target)).body;
        expect(_lines(playlist).single.origin, lease.url.origin);
        expect((await get(target)).body, playlist);
      }
      expect(requests.map((r) => r.url.path), [
        '/path/private.m3u8',
        '/path/audio/index',
        '/path/variant',
      ]);
    });

    test('不连续标记、时长和每一个分片原序保留，含重复短片段', () async {
      const text =
          '#EXTM3U\r\n#EXTINF:60,\r\na.ts\r\n'
          '#EXT-X-DISCONTINUITY\r\n#EXTINF:1,\r\nb.ts\r\n'
          '#EXT-X-DISCONTINUITY\r\n#EXTINF:30,\r\na.ts\r\n#EXT-X-ENDLIST\r\n';
      final url = (await hls(
        open(
          reply: (r) async =>
              http.Response(r.url == _manifest ? text : 'data', 200),
        ),
      )).url;
      final body = (await get(url)).body;
      Iterable<String> tags(String data) => const LineSplitter()
          .convert(data)
          .where((line) => line.startsWith('#'));
      expect(tags(body), tags(text));
      final segments = _lines(body);
      expect(segments, hasLength(3));
      for (final segment in segments) {
        expect((await get(segment)).statusCode, 200);
      }
      expect(requests.skip(1).map((r) => r.url.path), [
        '/path/a.ts',
        '/path/b.ts',
        '/path/a.ts',
      ]);
    });

    test('直播清单逐次更新，不复用上一份分片表', () async {
      final gateway = open(
        reply: (_) async => http.Response(
          '#EXTM3U\n#EXT-X-MEDIA-SEQUENCE:${requests.length}\n#EXTINF:10,\nseg.ts\n',
          200,
        ),
      );
      final lease = await hls(gateway);
      expect((await get(lease.url)).body, contains('#EXT-X-MEDIA-SEQUENCE:1'));
      expect((await get(lease.url)).body, contains('#EXT-X-MEDIA-SEQUENCE:2'));
      expect(requests, hasLength(2));
    });

    test('同地址同请求头的清单与 AES 密钥也按租约分开，释放仅撤销对应缓存', () async {
      var keyCalls = 0;
      final gateway = open(
        reply: (r) async => http.Response(
          r.url == _manifest ? _keyed : (++keyCalls == 1 ? 'A' : 'B') * 16,
          200,
        ),
      );
      final first = await hls(gateway);
      final second = await hls(gateway);
      final keyA = _attributes((await get(first.url)).body).single;
      final keyB = _attributes((await get(second.url)).body).single;
      expect(keyA, isNot(keyB));
      expect((await get(keyA)).body, 'A' * 16);
      expect((await get(keyA)).body, 'A' * 16);
      expect((await get(keyB)).body, 'B' * 16);
      await gateway.releaseLease(first.leaseId);
      expect((await get(keyA)).statusCode, 404);
      expect((await get(first.url)).statusCode, 404);
      expect((await get(keyB)).body, 'B' * 16);
      expect(requests.map((r) => r.url), [
        _manifest,
        _manifest,
        _manifest.resolve('key.bin'),
        _manifest.resolve('key.bin'),
      ]);
    });

    test('AES 密钥长度错误时拒收且不缓存，下一次显式请求可恢复', () async {
      final gateway = open(
        reply: (_) async =>
            http.Response('A' * (requests.length == 1 ? 15 : 16), 200),
      );
      final key = _attributes(
        (await get((await hls(gateway, body: _keyed)).url)).body,
      ).single;
      expect((await get(key)).statusCode, 502);
      expect((await get(key)).body, 'A' * 16);
      expect(requests, hasLength(2));
    });

    test('清单中的违规密钥、初始化段、分片或子清单均整份拒绝', () async {
      const malformed = [
        '#EXT-X-KEY:METHOD=AES-128,URI="https://127.0.0.1/key"',
        '#EXT-X-MAP:URI="http://10.0.0.1:8080/init"',
        '#EXTINF:5,\n//[::ffff:127.0.0.1]/seg.ts',
        '#EXT-X-STREAM-INF:BANDWIDTH=1\nhttps://[::1]/variant',
        '#EXT-X-DEFINE:NAME="root",VALUE="http://localhost/"\n'
            r'{$root}seg.ts',
        '#EXT-X-KEY:METHOD=AES-128,URI="a",URI="b"',
        '#EXT-X-KEY:METHOD=AES-128,URI="key',
      ];
      final gateway = open(
        reply: (_) async =>
            http.Response('#EXTM3U\n${malformed[requests.length - 1]}\n', 200),
      );
      for (final line in malformed) {
        final result = await get((await hls(gateway)).url);
        expect(result.statusCode, 502, reason: line);
        expect(result.body, isNot(contains('#EXTM3U')));
      }
      expect(
        requests.map((r) => r.url),
        List.filled(malformed.length, _manifest),
      );
    });

    test('清单后半段越权时回滚前半段已分配的资源编号', () async {
      const invalid =
          '#EXTM3U\n#EXTINF:1,\nfirst.ts\n'
          '#EXTINF:2,\nhttps://localhost/blocked.ts\n';
      final gateway = open(reply: (_) async => http.Response(invalid, 200));
      final lease = await hls(gateway);
      expect((await get(lease.url)).statusCode, 502);
      expect((await get(lease.url.resolve('1.ts'))).statusCode, 404);
      expect(requests, hasLength(1));
    });

    test('声明超大清单立即取消上游订阅，无需等正文', () async {
      final stopped = Completer<void>();
      final body = StreamController<List<int>>(onCancel: stopped.complete);
      final gateway = open(
        stream: (_, _) async =>
            http.StreamedResponse(body.stream, 200, contentLength: 128 << 20),
      );
      expect((await get((await hls(gateway)).url)).statusCode, 502);
      await stopped.future.timeout(_deadline);
      await body.close();
    });

    test('每跳重验联网策略，跳转后按最终地址解析相对分片', () async {
      var checked = 0;
      final gateway = open(
        before: () {
          checked++;
          return true;
        },
        reply: (r) async => switch (r.url.path) {
          '/path/private.m3u8' => http.Response(
            '',
            302,
            headers: {'location': '../live/index'},
          ),
          '/live/index' => http.Response(_vod, 200),
          _ => http.Response('video', 200),
        },
      );
      final segment = _lines((await get((await hls(gateway)).url)).body).single;
      expect((await get(segment)).body, 'video');
      expect(requests.map((r) => r.url.path), [
        '/path/private.m3u8',
        '/live/index',
        '/live/video.ts',
      ]);
      expect(requests.every((r) => !r.followRedirects), isTrue);
      expect(checked, 3);
    });

    test('策略在重定向途中撤回，下一跳零请求', () async {
      var checked = 0;
      final gateway = open(
        before: () async => ++checked == 1,
        reply: (_) async =>
            http.Response('', 307, headers: {'location': '/redirect'}),
      );
      expect((await get((await movie(gateway)).url)).statusCode, 502);
      expect(requests, hasLength(1));
      expect(checked, 2);
    });

    test('重定向回到已访问地址时不重复发出请求', () async {
      final gateway = open(
        reply: (r) async => http.Response(
          '',
          302,
          headers: {'Location': r.url == _movie ? '/next' : _movie.toString()},
        ),
      );
      expect((await get((await movie(gateway)).url)).statusCode, 502);
      expect(requests.map((r) => r.url), [_movie, _movie.resolve('/next')]);
    });

    test('直链重定向仍禁止回环、内网、链路本地与非 HTTP(S)', () async {
      final redirects = [
        'https://127.0.0.1/target',
        'https://[::1]/target',
        'https://192.168.3.4/target',
        'http://169.254.169.254/target',
        'file:///private/target',
      ];
      final gateway = open(
        reply: (_) async => http.Response(
          '',
          302,
          headers: {'location': redirects[requests.length - 1]},
        ),
      );
      final lease = await movie(gateway);
      for (final target in redirects) {
        expect((await get(lease.url)).statusCode, 502, reason: target);
      }
      expect(requests.map((r) => r.url), List.filled(redirects.length, _movie));
    });

    test('播放器 HEAD 探测只交回元数据，后续可请求末尾字节', () async {
      final gateway = open(
        stream: (r, _) async => r.method == 'HEAD'
            ? http.StreamedResponse(
                const Stream.empty(),
                200,
                contentLength: 10,
                headers: {'Accept-Ranges': 'bytes'},
              )
            : http.StreamedResponse(
                Stream.value([8, 9]),
                206,
                headers: {'Content-Range': 'bytes 8-9/10'},
              ),
      );
      final url = (await movie(gateway)).url;
      final info = await get(url, method: 'HEAD');
      expect(info.statusCode, 200);
      expect(info.bodyBytes, isEmpty);
      expect(info.headers['content-length'], '10');
      expect(info.headers['accept-ranges'], 'bytes');
      final tail = await get(url, headers: {'Range': 'bytes=-2'});
      expect(tail.statusCode, 206);
      expect(tail.bodyBytes, [8, 9]);
      expect(tail.headers['content-range'], 'bytes 8-9/10');
    });

    test('Range 逐跳转发并保留 206 与字节范围，只交回播放所需的头', () async {
      final gateway = open(
        reply: (r) async => r.url == _movie
            ? http.Response('', 307, headers: {'Location': 'new.mp4'})
            : http.Response.bytes(
                [4, 5, 6],
                206,
                headers: {
                  'Content-Range': 'bytes 4-6/10',
                  'accept-ranges': 'bytes',
                  'Content-Type': 'video/mp4',
                  'set-cookie': 'upstream=hidden',
                },
              ),
      );
      final result = await get(
        (await movie(gateway)).url,
        headers: {'Range': 'bytes=4-6'},
      );
      expect(requests.map((r) => r.headers['range']), [
        'bytes=4-6',
        'bytes=4-6',
      ]);
      expect(result.statusCode, 206);
      expect(result.bodyBytes, [4, 5, 6]);
      expect(result.headers['content-range'], 'bytes 4-6/10');
      expect(result.headers['accept-ranges'], 'bytes');
      expect(result.headers['content-type'], contains('video/mp4'));
      expect(result.headers, isNot(contains('set-cookie')));
    });

    test('206 接受 CDN 调整范围，保留响应实际区间，拒收损坏范围并透传 416 总长', () async {
      final gateway = open(
        reply: (_) async => switch (requests.length) {
          1 => http.Response('abc', 206),
          2 => http.Response(
            'abc',
            206,
            headers: {'content-range': 'bytes 0-2/100'},
          ),
          3 => http.Response(
            'abc',
            206,
            headers: {'content-range': 'bytes 4-5/100'},
          ),
          _ => http.Response(
            '',
            416,
            headers: {'content-range': 'bytes */123'},
          ),
        },
      );
      final url = (await movie(gateway)).url;
      for (var i = 0; i < 3; i++) {
        final result = await get(url, headers: {'range': 'bytes=4-6'});
        if (i == 1) {
          expect(result.statusCode, 206);
          expect(result.headers['content-range'], 'bytes 0-2/100');
          expect(result.body, 'abc');
        } else {
          expect(result.statusCode, 502);
          expect(result.headers, isNot(contains('content-range')));
        }
      }
      final result = await get(url, headers: {'range': 'bytes=123-'});
      expect(result.statusCode, 416);
      expect(result.headers['content-range'], 'bytes */123');
      expect(requests, hasLength(4));
    });

    test('多个范围和无效 Range 先回 416', () async {
      final url = (await movie(open())).url;
      for (final value in ['bytes=1-3,6-8', 'bytes=no', 'items=0-5']) {
        expect((await get(url, headers: {'Range': value})).statusCode, 416);
      }
      expect(requests, isEmpty);
    });

    test('429 传递重试等待秒数，无自动重试', () async {
      final gateway = open(
        reply: (_) async =>
            http.Response('private', 429, headers: {'Retry-After': '37'}),
      );
      final result = await get((await movie(gateway)).url);
      expect(result.statusCode, 429);
      expect(result.headers['retry-after'], '37');
      expect(result.body, isNot(contains('private')));
      expect(requests, hasLength(1));
    });

    test('首块只有 0xef 时，后续超出探测长度的媒体数据逐字节保留', () async {
      final next = List.generate(128, (index) => index);
      final gateway = open(
        stream: (_, _) async => http.StreamedResponse(
          Stream.fromIterable([
            [0xef],
            next,
          ]),
          200,
        ),
      );
      final result = await get((await movie(gateway)).url);
      expect(result.statusCode, 200);
      expect(result.bodyBytes, [0xef, ...next]);
    });

    test('无后缀的直连按响应类型和跨块文件头识别 HLS，所有分片必须回到租约', () async {
      var calls = 0;
      final gateway = open(
        stream: (_, _) async => http.StreamedResponse(
          Stream.fromIterable([
            utf8.encode('#EXT'),
            utf8.encode(_vod.substring(4)),
          ]),
          200,
          contentLength: _vod.length,
          headers: {
            'content-type': ++calls == 1
                ? 'application/x-mpegURL'
                : 'video/mp4',
          },
        ),
      );
      for (var i = 0; i < 2; i++) {
        final lease = await gateway.registerStream(
          _movie.resolve('play?credential=temporary'),
          allowedHosts: _hosts,
          generation: 2,
        );
        expect(lease.detectedPlaylist, isNull);
        expect((await get(lease.url.resolve('0.m3u8'))).statusCode, 404);
        final response = await get(lease.url);
        expect(response.statusCode, 200);
        expect(response.headers['content-type'], contains('mpegurl'));
        expect(_lines(response.body).single.origin, lease.url.origin);
        expect(lease.lastRequest?.stage, '清单');
        final playlist = lease.detectedPlaylist!;
        expect(playlist.origin, lease.url.origin);
        expect(playlist.path, endsWith('/0.m3u8'));
        expect((await get(lease.url.resolve('0.mp4'))).statusCode, 404);
        expect((await get(playlist)).body, response.body);
        expect((await get(lease.url)).body, response.body);
        expect(calls, i + 1);
        await gateway.releaseLease(lease.leaseId);
        expect(lease.detectedPlaylist, isNull);
        expect((await get(playlist)).statusCode, 404);
      }
    });

    test('直连直播的格式交接只复用一份首帧清单，后续请求可读到最新序号', () async {
      final gateway = open(
        reply: (_) async => http.Response(
          '#EXTM3U\n#EXT-X-MEDIA-SEQUENCE:${requests.length}\n#EXTINF:2,\nseg.ts\n',
          200,
        ),
      );
      final lease = await movie(gateway);
      final initial = await get(lease.url);
      final playlist = lease.detectedPlaylist!;
      expect((await get(playlist)).body, initial.body);
      expect((await get(playlist)).body, contains('#EXT-X-MEDIA-SEQUENCE:2'));
      expect(requests, hasLength(2));
    });

    test('拒绝伪装成直链的清单，覆盖 MIME 与跨块文件头', () async {
      var calls = 0;
      final gateway = open(
        stream: (_, _) async {
          if (++calls == 1) {
            return http.StreamedResponse(
              Stream.value([1]),
              200,
              headers: {'content-type': 'application/vnd.apple.mpegurl'},
            );
          }
          return http.StreamedResponse(
            Stream.fromIterable([
              utf8.encode('#EXT'),
              utf8.encode('M3U\nhttps://127.0.0.1/seg.ts\n'),
            ]),
            200,
          );
        },
      );
      final lease = await movie(gateway);
      expect((await get(lease.url)).statusCode, 502);
      expect((await get(lease.url)).statusCode, 502);
      expect(lease.detectedPlaylist, isNull);
    });

    test('授权代次改变时旧缓存与租约立即失效', () async {
      var generation = 1;
      final gateway = open(
        current: (value) => value == generation,
        reply: (_) async => http.Response(_vod, 200),
      );
      final url = (await hls(gateway)).url;
      final segment = _lines((await get(url)).body).single;
      generation++;
      expect((await get(url)).statusCode, 404);
      expect((await get(segment)).statusCode, 404);
      expect(requests, hasLength(1));
    });

    test('端口仍在绑定时取消，不签发已失效租约', () async {
      final gateway = open();
      final cancel = Completer<void>();
      final lease = gateway.registerStream(
        _movie,
        allowedHosts: _hosts,
        generation: 1,
        cancel: cancel.future,
      );
      cancel.complete();
      await expectLater(lease, throwsStateError);
      expect(requests, isEmpty);
    });

    test('外部取消信号只终止该租约', () async {
      final gateway = open();
      final cancel = Completer<void>();
      final stopped = await gateway.registerStream(
        _movie,
        allowedHosts: _hosts,
        generation: 1,
        cancel: cancel.future,
      );
      final active = await movie(gateway);
      cancel.complete();
      await cancel.future;
      expect((await get(stopped.url)).statusCode, 404);
      expect((await get(active.url)).body, 'data');
      expect(requests, hasLength(1));
    });

    test('联网检查阻塞期间撤销租约，迟到的授权不能发出请求', () async {
      final entered = Completer<void>();
      final decision = Completer<bool>();
      final gateway = open(
        before: () {
          entered.complete();
          return decision.future;
        },
      );
      final lease = await movie(gateway);
      final pending = get(lease.url);
      await entered.future.timeout(_deadline);
      await gateway.releaseLease(lease.leaseId).timeout(_deadline);
      decision.complete(true);
      expect((await pending).statusCode, 502);
      expect(requests, isEmpty);
    });

    test('releaseLease 同时中断多个未返回响应头的请求，不等待慢上游', () async {
      final entered = Completer<void>();
      final stopped = <Future<void>>[];
      final gateway = open(
        stream: (request, _) async {
          stopped.add((request as http.Abortable).abortTrigger!);
          if (stopped.length == 2) entered.complete();
          return Completer<http.StreamedResponse>().future;
        },
      );
      final lease = await movie(gateway);
      Future<int> read() async {
        try {
          return (await get(lease.url)).statusCode;
        } on http.ClientException {
          return -1;
        }
      }

      final pending = Future.wait([read(), read()]);
      await entered.future.timeout(_deadline);
      await gateway.releaseLease(lease.leaseId).timeout(_deadline);
      await Future.wait(stopped).timeout(_deadline);
      expect(await pending, everyElement(isIn([-1, 502])));
      expect((await get(lease.url)).statusCode, 404);
    });

    test('首块先到播放器，releaseLease 立即取消后续流订阅', () async {
      final stopped = Completer<void>();
      final chunks = StreamController<List<int>>(onCancel: stopped.complete);
      final first = List.filled(8192, 71);
      final gateway = open(
        stream: (_, _) async => http.StreamedResponse(chunks.stream, 200),
      );
      final lease = await movie(gateway);
      chunks.add(first);
      final response = await send(lease.url);
      final received = Completer<int>();
      final subscription = response.stream.listen((chunk) {
        if (!received.isCompleted && chunk.isNotEmpty) {
          received.complete(chunk.first);
        }
      }, onError: (Object _) {});
      addTearDown(subscription.cancel);
      expect(await received.future.timeout(_deadline), 71);
      await gateway.releaseLease(lease.leaseId).timeout(_deadline);
      await stopped.future.timeout(_deadline);
      await chunks.close();
    });

    test('长视频已传首块后撤权，停止交付后续内容并撤销租约', () async {
      var authorized = true;
      final stopped = Completer<void>();
      final chunks = StreamController<List<int>>(onCancel: stopped.complete);
      final gateway = open(
        stream: (_, _) async => http.StreamedResponse(chunks.stream, 200),
      );
      final lease = await gateway.registerStream(
        _movie,
        allowedHosts: _hosts,
        generation: 1,
        isAuthorized: () => authorized,
      );
      chunks.add(List.filled(8192, 71));
      final response = await send(lease.url);
      final first = Completer<void>();
      final done = Completer<void>();
      final received = <int>[];
      final subscription = response.stream.listen(
        (chunk) {
          received.addAll(chunk);
          if (!first.isCompleted) first.complete();
        },
        onError: (Object _) {},
        onDone: done.complete,
      );
      addTearDown(subscription.cancel);
      await first.future.timeout(_deadline);
      authorized = false;
      chunks.add(List.filled(8192, 72));
      await stopped.future.timeout(_deadline);
      await chunks.close();
      await done.future.timeout(_deadline);
      expect(received, everyElement(71));
      expect((await get(lease.url)).statusCode, 404);
    });

    test('close 可重复调用，回环端口关闭且无法再注册', () async {
      final gateway = open();
      final lease = await movie(gateway);
      await gateway.close();
      await gateway.close();
      await expectLater(get(lease.url), throwsA(isA<http.ClientException>()));
      await expectLater(movie(gateway), throwsStateError);
      expect(requests, isEmpty);
    });

    test('日志仅记录固定逻辑路径，异常不得带出来源、查询、令牌或租约', () async {
      final gateway = open(
        reply: (r) async =>
            throw http.ClientException('failure ${r.url}', r.url),
      );
      final lease = await hls(gateway);
      expect((await get(lease.url)).statusCode, 502);
      final text = logs.join('\n');
      expect(text, contains('[Http]'));
      for (final sensitive in [
        _manifest.host,
        'private.m3u8',
        'secret',
        lease.leaseId,
        lease.url.pathSegments.first,
      ]) {
        expect(text, isNot(contains(sensitive)));
      }
    });
  });
}
