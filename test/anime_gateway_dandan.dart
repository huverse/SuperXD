import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:superxd/domain/anime_danmaku_models.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/gateway/anime/anime_dandan_client.dart';

http.Response _json(Object data) => http.Response.bytes(
  utf8.encode(jsonEncode(data)),
  200,
  headers: {'content-type': 'application/json'},
);

Matcher _failure(AnimeGatewayError code) =>
    throwsA(isA<AnimeGatewayException>().having((e) => e.code, 'code', code));

const _anime = {
  'animeId': 731,
  'animeTitle': '星空',
  'episodes': [
    {'episodeId': 901, 'episodeTitle': '起点'},
    {'episodeId': 173, 'episodeTitle': '再会'},
  ],
};
const _comments = {
  'comments': [
    {'p': '2.5,5,255,[Gamer]', 'm': '蓝'},
    {'p': 'broken', 'm': '无效'},
    {'p': '1.25,4,16711680,[BiliBili]', 'm': '红'},
  ],
};

void registerDanDanTests() {
  group('弹弹play v2', () {
    late DateTime now;
    late AnimeDanDanClient client;
    late List<http.Request> requests;
    late FutureOr<http.Response> Function() respond;
    late bool denied;

    MockClient transport() => MockClient((request) async {
      requests.add(request);
      return respond();
    });

    setUp(() {
      requests = [];
      now = DateTime.fromMillisecondsSinceEpoch(1700000000000, isUtc: true);
      respond = () => _json(_comments);
      denied = false;
      client = AnimeDanDanClient(
        appId: 'test-app',
        appSecret: 'test-only',
        now: () => now,
        client: transport(),
        onBeforeRequest: () async => !denied,
      );
      addTearDown(client.close);
    });

    test('签名按请求实际路径及 Unix 秒生成，查询参数不参与', () async {
      expect(client.configured, isTrue);
      await client.fetchComments(123);
      final request = requests.single;
      expect(request.method, 'GET');
      expect(request.url.origin, 'https://api.dandanplay.net');
      expect(request.url.path, '/api/v2/comment/123');
      expect(request.url.queryParameters['withRelated'], 'true');
      expect(request.url.queryParameters['chConvert'], '0');
      expect(request.followRedirects, isFalse);
      expect(request.headers['X-Auth'], '1');
      expect(request.headers['X-AppId'], 'test-app');
      expect(request.headers['X-Timestamp'], '1700000000');
      // 与领域测试使用同一合成向量，由 Python hashlib 独立计算。
      expect(
        request.headers['X-Signature'],
        'EyzTjJhfob/+roN3fWpaK+Gsxep6RAqEi9alaNiPj2U=',
      );
      expect(request.headers.values.join(), isNot(contains('test-only')));
    });

    test('自定义源保留路径前缀参与签名，日志不含来源、查询或凭据', () async {
      final previous = campusLog;
      final diagnostics = campusDiagnostics;
      final logs = <String>[];
      campusLog = logs.add;
      campusDiagnostics = true;
      addTearDown(() {
        campusLog = previous;
        campusDiagnostics = diagnostics;
      });
      final custom = AnimeDanDanClient(
        appId: 'test-app',
        appSecret: 'test-only',
        now: () => now,
        // 双斜杠属于路径，不能被签名器当成第二个 authority。
        baseUrl: 'https://anime.example.org//custom-path/v2/',
        client: transport(),
      );
      addTearDown(custom.close);
      respond = () => _json({'animes': <Object>[]});
      expect(await custom.searchEpisodes('syntheticKeyword'), isEmpty);
      final request = requests.single;
      expect(request.url.host, 'anime.example.org');
      expect(request.url.path, '//custom-path/v2/search/episodes');
      const signature = 'P58Vd/oZNJg5qpjoJvXRY3IHqxmIlG8xOIdyVsR2hfs=';
      expect(request.headers['X-Signature'], signature);
      expect(logs, isNotEmpty);
      for (final private in [
        'anime.example.org',
        'custom-path',
        'syntheticKeyword',
        'test-app',
        'test-only',
        signature,
      ]) {
        expect(logs.join(), isNot(contains(private)));
      }
    });

    test('自定义源拒绝明文、回环、私网、凭据或附带查询的基址', () {
      for (final url in [
        'http://anime.example.org/api/v2',
        'https://127.0.0.1/api/v2',
        'https://[::1]/api/v2',
        'https://10.1.2.3/api/v2',
        'https://user@anime.example.org/api/v2',
        'https://@anime.example.org/api/v2',
        'https://anime.example.org:999999/api/v2',
        'https://anime.example.org/api/v2?token=demo',
      ]) {
        expect(
          () => AnimeDanDanClient(baseUrl: url, client: transport()),
          _failure(AnimeGatewayError.invalidInput),
        );
      }
      expect(requests, isEmpty);
    });

    test('凭据不全时四个入口都报告未配置，零请求', () async {
      final missing = throwsA(isA<AnimeDanDanNotConfiguredException>());
      for (final (id, secret) in [
        (null, null),
        ('test-app', ' '),
        ('', 'test-only'),
      ]) {
        final disabled = AnimeDanDanClient(
          appId: id,
          appSecret: secret,
          client: transport(),
        );
        addTearDown(disabled.close);
        expect(disabled.configured, isFalse);
        await expectLater(disabled.resolveByBangumiId(11), missing);
        await expectLater(disabled.searchEpisodes('星空'), missing);
        await expectLater(disabled.fetchAnimeDetail(731), missing);
        await expectLater(disabled.fetchComments(173), missing);
      }
      expect(requests, isEmpty);
    });

    test('联网策略异步拒绝时不发送已签名请求', () async {
      denied = true;
      await expectLater(
        client.fetchComments(1),
        _failure(AnimeGatewayError.denied),
      );
      expect(requests, isEmpty);
    });

    test('非法输入在签名和发送前拒绝', () async {
      final invalid = _failure(AnimeGatewayError.invalidInput);
      await expectLater(client.resolveByBangumiId(0), invalid);
      await expectLater(client.searchEpisodes('  '), invalid);
      await expectLater(client.fetchAnimeDetail(-1), invalid);
      await expectLater(client.fetchComments(0), invalid);
      await expectLater(client.fetchComments(1, chConvert: 3), invalid);
      expect(requests, isEmpty);
    });

    test('鉴权请求遇到重定向直接失败，凭据不转交其他主机', () async {
      respond = () => http.Response(
        '',
        302,
        headers: {'location': 'https://redirect.example.org/comment/1'},
      );
      await expectLater(
        client.fetchComments(1),
        _failure(AnimeGatewayError.http),
      );
      expect(requests.single.followRedirects, isFalse);
    });

    test('bgmtv 无标注剧集按返回顺序选真实 ID，越界不拼接', () async {
      respond = () => _json({'success': true, 'bangumi': _anime});
      final anime = await client.resolveByBangumiId(11);
      expect(requests.single.url.path, '/api/v2/bangumi/bgmtv/11');
      expect(anime.animeId, 731);
      expect(anime.episodes.map((ep) => ep.episodeId), [901, 173]);
      expect(anime.episodeIdFor(1), 901);
      expect(anime.episodeIdFor(2), 173);
      expect(anime.episodeIdFor(3), isNull);
      expect(anime.episodeIdFor(0), isNull);
      expect(anime.episodes.clear, throwsUnsupportedError);
    });

    test('非连续集号按标注匹配，不能用列表下标误取其他集', () async {
      respond = () => _json({
        'bangumi': {
          'animeId': 731,
          'episodes': [
            {'episodeNumber': 6, 'episodeId': 7310011},
            {'episodeNumber': 2, 'episodeId': 7310010},
          ],
        },
      });
      final anime = await client.resolveByBangumiId(11);
      expect(anime.episodeIdFor(6), 7310011);
      expect(anime.episodeIdFor(2), 7310010);
      expect(anime.episodeIdFor(1), isNull);
    });

    test('仅缺失剧集列表时回退四位集号，禁止溢出', () async {
      respond = () => _json({
        'bangumi': {'animeId': 731},
      });
      final anime = await client.resolveByBangumiId(11);
      expect(anime.episodes, isEmpty);
      expect(anime.episodeIdFor(5), 7310005);
      expect(anime.episodeIdFor(9999), 7319999);
      expect(anime.episodeIdFor(10000), isNull);
      expect(anime.episodeIdFor(-1), isNull);
    });

    test('明确的空列表不生成虚构集号', () async {
      respond = () => _json({
        'bangumi': {'animeId': 731, 'episodes': <Object>[]},
      });
      final anime = await client.resolveByBangumiId(11);
      expect(anime.episodeIdFor(1), isNull);
    });

    test('损坏的剧集行导致拒收，后续真实集号不前移', () async {
      respond = () => _json({
        'bangumi': {
          'animeId': 731,
          'episodes': [
            <String, Object>{},
            {'episodeId': 173},
          ],
        },
      });
      await expectLater(
        client.resolveByBangumiId(11),
        _failure(AnimeGatewayError.invalidResponse),
      );
    });

    test('手动搜索保留特殊字符，解析候选番剧和集名', () async {
      respond = () => _json({
        'animes': [_anime],
      });
      const keyword = '星空 & 晨光+#';
      final anime = (await client.searchEpisodes(keyword)).single;
      final request = requests.single;
      expect(request.method, 'GET');
      expect(request.url.path, '/api/v2/search/episodes');
      expect(request.url.queryParameters, {'anime': keyword, 'v2': 'true'});
      expect(
        request.headers['X-Signature'],
        '6SksQRyZkiLfGuVux5DlxYG2VzIig8hfPgKAKguZ+P8=',
      );
      expect(anime.animeTitle, '星空');
      expect(anime.episodes.last.episodeTitle, '再会');
    });

    test('番剧详情使用弹弹play 编号和实际剧集表', () async {
      respond = () => _json({'bangumi': _anime});
      final anime = await client.fetchAnimeDetail(731);
      expect(requests.single.url.path, '/api/v2/bangumi/731');
      expect(anime.animeTitle, '星空');
      expect(anime.episodeIdFor(2), 173);
    });

    test('返回的番剧 ID 与请求不符时不得绑定剧集', () async {
      respond = () => _json({'bangumi': _anime});
      await expectLater(
        client.fetchAnimeDetail(730),
        _failure(AnimeGatewayError.invalidResponse),
      );
    });

    test('弹幕复用领域解析，按时刻排序并保护缓存不受外部修改', () async {
      final items = await client.fetchComments(173);
      expect(items.map((item) => item.text), ['红', '蓝']);
      expect(items.map((item) => item.timeSec), [1.25, 2.5]);
      expect(items.first.mode, AnimeDanmakuMode.bottom);
      expect(items.first.source, AnimeDanmakuSource.bilibili);
      expect(items.last.colorArgb, 0xff0000ff);
      expect(items.clear, throwsUnsupportedError);
      expect(await client.fetchComments(173), hasLength(2));
      expect(requests, hasLength(1));
    });

    test('超过 128 KiB 的弹幕在独立 isolate 解析后仍有序且不可改写', () async {
      final message = '合成' * 256;
      respond = () => _json({
        'comments': [
          for (var i = 299; i >= 0; i--) {'p': '$i,1,255,[]', 'm': message},
        ],
      });
      final items = await client.fetchComments(173);
      expect(items, hasLength(300));
      expect(items.first.timeSec, 0);
      expect(items.last.timeSec, 299);
      expect(items.last.text, message);
      expect(items.clear, throwsUnsupportedError);
    });

    test('同集是否合并关联来源、繁简转换各自缓存', () async {
      await client.fetchComments(173);
      await client.fetchComments(173, withRelated: false);
      await client.fetchComments(173, chConvert: 1);
      await client.fetchComments(173, withRelated: false);
      expect(requests, hasLength(3));
      expect(requests[1].url.queryParameters['withRelated'], 'false');
      expect(requests[2].url.queryParameters['chConvert'], '1');
    });

    test('并发读取同集同参数只发送一次请求', () async {
      final pending = Completer<http.Response>();
      respond = () => pending.future;
      final batch = Future.wait([
        client.fetchComments(173),
        client.fetchComments(173),
      ]);
      pending.complete(_json(_comments));
      expect(await batch, everyElement(hasLength(2)));
      expect(requests, hasLength(1));
    });

    test('缓存从写入起满 15 分钟失效，读取不延长有效期', () async {
      await client.fetchComments(1);
      now = now.add(const Duration(minutes: 14, seconds: 59));
      await client.fetchComments(1);
      expect(requests, hasLength(1));
      now = now.add(const Duration(seconds: 1));
      await client.fetchComments(1);
      expect(requests, hasLength(2));
    });

    test('第 33 集挤出最久未使用项，保留最近回看的一集', () async {
      for (var episode = 1; episode <= 32; episode++) {
        await client.fetchComments(episode);
      }
      await client.fetchComments(1);
      await client.fetchComments(33);
      await client.fetchComments(1);
      expect(requests, hasLength(33));
      await client.fetchComments(2);
      expect(requests, hasLength(34));
      expect(requests.last.url.path, '/api/v2/comment/2');
    });

    test('429 返回重试间隔且只发一次请求', () async {
      respond = () => http.Response('', 429, headers: {'retry-after': '17'});
      await expectLater(
        client.fetchComments(1),
        throwsA(
          isA<AnimeGatewayException>()
              .having((e) => e.code, 'code', AnimeGatewayError.rateLimited)
              .having((e) => e.statusCode, 'statusCode', 429)
              .having(
                (e) => e.retryAfter,
                'retryAfter',
                const Duration(seconds: 17),
              ),
        ),
      );
      expect(requests, hasLength(1));
    });

    test('错误格式不缓存，手动再次拉取可以恢复', () async {
      respond = () => _json({'comments': 'bad'});
      await expectLater(
        client.fetchComments(1),
        _failure(AnimeGatewayError.invalidResponse),
      );
      expect(requests, hasLength(1));
      respond = () => _json(_comments);
      expect(await client.fetchComments(1), hasLength(2));
      expect(requests, hasLength(2));
    });

    test('上游明确失败时不能把空弹幕当作成功缓存', () async {
      respond = () => _json({'success': false, 'comments': <Object>[]});
      await expectLater(
        client.fetchComments(1),
        _failure(AnimeGatewayError.invalidResponse),
      );
      expect(requests, hasLength(1));
      respond = () => _json(_comments);
      expect(await client.fetchComments(1), hasLength(2));
      expect(requests, hasLength(2));
    });

    test('非零错误码和转义的失败字段同样拒收，不缓存空列表', () async {
      for (final reply in [
        '{"errorCode":7,"comments":[]}',
        r'{"succ\u0065ss":false,"comments":[]}',
      ]) {
        respond = () => http.Response(reply, 200);
        await expectLater(
          client.fetchComments(1),
          _failure(AnimeGatewayError.invalidResponse),
        );
      }
      expect(requests, hasLength(2));
    });

    test('取消在途请求后迟到的弹幕不进入新代次缓存', () async {
      final started = Completer<void>();
      final pending = Completer<http.Response>();
      respond = () {
        started.complete();
        return pending.future;
      };
      final result = expectLater(
        client.fetchComments(1),
        _failure(AnimeGatewayError.cancelled),
      );
      await started.future;
      client.cancelPending();
      pending.complete(_json(_comments));
      await result;
      respond = () => _json({'comments': <Object>[]});
      expect(await client.fetchComments(1), isEmpty);
      expect(requests, hasLength(2));
    });
  });
}
