import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/toolbox/short_video/media_json.dart';
import 'package:superxd/toolbox/short_video/media_resource.dart';
import 'package:superxd/toolbox/short_video/svparse_video_parser.dart';
import 'package:superxd/toolbox/short_video/parse_coordinator.dart';
import 'package:superxd/toolbox/short_video/parse_http.dart';
import 'package:superxd/toolbox/short_video/parse_result.dart';
import 'package:superxd/toolbox/short_video/parse_source.dart';
import 'package:superxd/toolbox/short_video/short_video_controller.dart';
import 'package:superxd/toolbox/short_video/short_video_service.dart';
import 'package:superxd/toolbox/toolbox_models.dart';
import 'package:superxd/toolbox/toolbox_url.dart';

import 'toolbox_test_support.dart';

void main() {
  final input = Uri.parse('https://v.douyin.com/example/');
  test('分享只提取单一公开链接', () {
    expect(
      shortVideoInput('分享 https://v.douyin.com/example/，看看').host,
      'v.douyin.com',
    );
    expect(shortVideoInput('https://example.com:8080/a').port, 8080);
    for (final value in [
      '无链接',
      'https://example.com/a https://example.org/b',
      'http://127.0.0.1/a',
      'https://10.1.1.1/a',
      'https://user:pass@example.com/a',
      'https://localhost/a',
      'http://192.168.0.10:8080/a',
      'file:///etc/passwd',
    ]) {
      expect(() => shortVideoInput(value), throwsA(isA<ToolboxException>()));
    }
  });
  test('图集、作者对象、实况配对与音乐契约归一化', () {
    final result = normalizeMediaJson({
      'type': 'live',
      'author': {'name': '测试'},
      'images': ['https://cdn.example.com/a.jpg'],
      'live_photo': [
        {
          'image': 'https://cdn.example.com/a.jpg',
          'video': 'https://cdn.example.com/a.mp4',
        },
      ],
      'music': {'url': 'https://cdn.example.com/music.mp3'},
      'time': 1780000000,
    }, input, 'svparse');
    expect(result.author, '测试');
    expect(result.images, hasLength(1));
    expect(result.videos.single.pairedImageId, result.images.single.id);
    expect(result.audio, hasLength(1));
  });
  test('主视频带上来源给的原画、大小、时长与分辨率，越界或类型不对的当没给', () {
    final result = normalizeMediaJson({
      'type': 'video',
      'url': 'https://cdn.example.com/a.mp4',
      'video_backup': ['https://cdn.example.com/b.mp4'],
      'quality': 'original',
      'size': 1238455,
      'duration': 12.736,
      'width': 1080,
      'height': 1920,
    }, input, 'svparse');
    final [main, backup] = result.videos.toList();
    expect((main.quality, main.bytes, main.duration, main.width, main.height), ('原画', 1238455, const Duration(milliseconds: 12736), 1080, 1920));
    expect((backup.quality, backup.bytes, backup.duration, backup.width), (null, null, null, null), reason: '顶层字段只说主视频');
    final odd = normalizeMediaJson({
      'type': 'video',
      'url': 'https://cdn.example.com/a.mp4',
      'quality': 'normal_720_0',
      'size': -1,
      'duration': '12',
      'width': 0,
      'height': 99999,
    }, input, 'svparse').videos.single;
    expect((odd.quality, odd.bytes, odd.duration, odd.width, odd.height), (null, null, null, null, null));
  });
  test('备用视频各带自己的画质、大小与宽高；画质只认原画、1080p 这类与 2K/4K', () {
    final result = normalizeMediaJson({
      'type': 'video',
      'url': 'https://cdn.example.com/a.mp4',
      'quality': '4k',
      'video_backup': [
        {'url': 'https://cdn.example.com/b.mp4', 'label': '1080P高清', 'quality': '1080P', 'size': 1238455, 'width': 1080, 'height': 1920},
        {'url': 'https://cdn.example.com/c.mp4', 'quality': 'normal_720_0', 'size': 0},
      ],
    }, input, 'svparse');
    final [main, first, second] = result.videos.toList();
    expect(main.quality, '4K');
    expect((first.label, first.quality, first.bytes, first.width, first.height), ('备用1', '1080p', 1238455, 1080, 1920));
    expect((second.quality, second.bytes), (null, null));
    expect(result.providerId, 'svparse');
  });
  test('BugPK 新版带密钥请求 svparse，业务成功看 JSON 里的 code', () async {
    late Uri requested;
    final parser = SvparseVideoParser(
      key: 'test-key',
      client: MockClient((request) async {
        requested = request.url;
        expect(request.headers.containsKey('cookie'), isFalse);
        return http.Response(jsonEncode({'code': 200, 'data': {'type': 'video', 'url': 'https://cdn.example.com/a.mp4', 'quality': 'original'}}), 200);
      }),
    );
    final result = await parser.resolve(input, ToolboxCancellation());
    expect((requested.host, requested.path), ('api-new.ifphp.com', '/api/svparse'));
    expect(requested.queryParameters, {'key': 'test-key', 'url': input.toString()});
    expect((result.providerId, result.videos.single.quality), ('svparse', '原画'));
    parser.close();
  });
  test('BugPK 新版 HTTP 200 里的业务失败不当成功：429 退避，其余提示无法解析，日志只记业务码', () async {
    final logs = <String>[];
    final previousLog = campusLog;
    campusLog = logs.add;
    addTearDown(() => campusLog = previousLog);
    Future<ParseFailure> failure(Object code) async {
      final parser = SvparseVideoParser(
        key: 'test-key',
        client: MockClient((_) async => http.Response.bytes(utf8.encode(jsonEncode({'code': code, 'msg': '没有找到有效内容', 'data': <Object?>[]})), 200)),
      );
      try {
        await parser.resolve(input, ToolboxCancellation());
        fail('业务失败不该当成功');
      } on ParseFailure catch (error) {
        return error;
      } finally {
        parser.close();
      }
    }

    final limited = await failure(429);
    expect((limited.code, limited.retryAfter), (ParseFailureCode.rateLimited, const Duration(seconds: 30)));
    expect((await failure(404)).code, ParseFailureCode.provider);
    expect(logs, ['[Svparse] action=resolve errorType=BusinessCode code=429', '[Svparse] action=resolve errorType=BusinessCode code=404']);
    expect((await failure('401?key=test-key')).message, isNot(contains('test-key')));
    expect(logs.join(), isNot(contains('test-key')));
  });
  test('仅保留 BugPK 新版来源：带密钥时登记 svparse，没带时不登记', () {
    final withKey = ShortVideoService.providers('test-key');
    final withoutKey = ShortVideoService.providers('');
    expect([for (final provider in withKey) provider.source.id], ['svparse']);
    expect(withoutKey, isEmpty);
    for (final provider in withKey) {
      provider.close();
    }
  });
  test('HTTP 视频和 HLS 清单带非标准端口，封面、音频、备用视频同样支持', () {
    final media = normalizeMediaJson({
      'url': 'http://cdn.example.com:8080/a.M3U8?quality=high',
      'video_backup': ['http://cdn.example.com/a.mp4'],
      'cover': 'http://cdn.example.com:8080/cover.jpg',
      'music': {'url': 'http://cdn.example.com:8080/music.mp3'},
    }, input, 'svparse');
    expect(media.videos.first.isHls, isTrue);
    expect(media.videos.first.url.query, 'quality=high');
    expect(media.videos.last.isHls, isFalse);
    expect(media.cover!.url.port, 8080);
    expect(media.audio.single.url.scheme, 'http');
  });
  test('陌生响应、业务错误、凭据、内网及 DASH 清单拒绝', () async {
    for (final body in [
      '<html>blocked</html>',
      '[]',
      '{"code":500}',
      for (final url in [
        'http://user:pass@cdn.example.com/a.mp4',
        'https://127.0.0.1/a.mp4',
        'http://10.1.0.2:8080/a.m3u8',
        'https://cdn.example.com/a.mpd',
      ])
        jsonEncode({
          'code': 200,
          'data': {'url': url},
        }),
    ]) {
      final parser = SvparseVideoParser(
        key: 'test-key',
        client: MockClient((_) async => http.Response(body, 200)),
      );
      await expectLater(
        parser.resolve(input, ToolboxCancellation()),
        throwsA(anyOf(isA<ParseFailure>(), isA<ToolboxException>())),
      );
      parser.close();
    }
  });
  test('显示真实 HTTP 状态，响应正文及密钥不进入提示', () async {
    final parser = SvparseVideoParser(
      key: 'test-key',
      client: MockClient((_) async => http.Response('key=test-key', 503)),
    );
    addTearDown(parser.close);
    await expectLater(
      parser.resolve(input, ToolboxCancellation()),
      throwsA(isA<ParseFailure>().having(
        (error) => error.message,
        'message',
        allOf(contains('HTTP 503'), isNot(contains('test-key'))),
      )),
    );
  });
  test('429携带有界冷却，JSON体容量不超过1MiB', () async {
    for (final response in [
      http.Response('', 429, headers: {'retry-after': '99999'}),
      http.Response('x' * (ParseHttp.payloadLimit + 1), 200),
    ]) {
      final parser = SvparseVideoParser(
        key: 'test-key',
        client: MockClient((_) async => response),
      );
      await expectLater(
        parser.resolve(input, ToolboxCancellation()),
        throwsA(isA<ParseFailure>()),
      );
      parser.close();
    }
  });
  test('超时覆盖响应体并abort，取消无需等超时', () async {
    for (final cancel in [false, true]) {
      final transport = _StalledClient();
      final parser = SvparseVideoParser(
        key: 'test-key',
        client: transport,
        timeout: const Duration(milliseconds: 30),
      );
      final token = ToolboxCancellation();
      final result = parser.resolve(input, token);
      final assertion = expectLater(result, throwsA(isA<ParseFailure>()));
      await transport.started.future;
      if (cancel) token.cancel();
      await assertion;
      await transport.aborted.future.timeout(const Duration(seconds: 1));
      await transport.body.close();
      parser.close();
    }
  });
  test('并发解析首个有效结果胜出，取消慢来源，迟到结果不回填缓存', () async {
    var now = DateTime.utc(2026);
    final slow = _Provider('slow')..pending = Completer<ParseResult>();
    final fast = _Provider('fast')..pending = Completer<ParseResult>();
    final coordinator = ParseCoordinator([slow, fast], clock: () => now);
    final parsing = coordinator.parse(
      input,
      selected: 'auto',
      enabled: {'slow', 'fast'},
      cancellation: ToolboxCancellation(),
    );
    expect((slow.calls, fast.calls), (1, 1));
    fast.pending!.complete(fast.result(input));
    final winner = await parsing.timeout(const Duration(seconds: 1));
    expect(winner.result.providerId, 'fast');
    expect(slow.token!.isCancelled, isTrue);
    slow.pending!.complete(slow.result(input));
    await Future<void>.delayed(Duration.zero);
    expect(coordinator.statuses.keys, ['fast']);
    now = now.add(const Duration(seconds: 2));
    final cached = await coordinator.parse(
      input,
      selected: 'auto',
      enabled: {'slow', 'fast'},
      cancellation: ToolboxCancellation(),
    );
    expect(cached.fromCache, isTrue);
    expect(cached.result.providerId, 'fast');
    expect((slow.calls, fast.calls), (1, 1));
    await coordinator.parse(
      input,
      selected: 'slow',
      enabled: {'fast'},
      cancellation: ToolboxCancellation(),
    );
    expect(slow.calls, 2, reason: '迟到结果没有成为慢来源自己的缓存');
  });
  test('自动模式仅请求已启用来源，单源失败不影响其他来源；手动不回退', () async {
    final first = _Provider('first')
      ..failure = const ParseFailure(ParseFailureCode.provider, '失败');
    final second = _Provider('second');
    final hidden = _Provider('hidden');
    final coordinator = ParseCoordinator([first, second, hidden]);
    final outcome = await coordinator.parse(
      input,
      selected: 'auto',
      enabled: {'first', 'second'},
      cancellation: ToolboxCancellation(),
    );
    expect(outcome.result.providerId, 'second');
    expect(outcome.attempts, hasLength(2));
    expect(hidden.calls, 0);
    final manual = ParseCoordinator([
      _Provider('first')
        ..failure = const ParseFailure(ParseFailureCode.provider, '失败'),
      second,
    ]);
    await expectLater(
      manual.parse(
        input,
        selected: 'first',
        enabled: {'first', 'second'},
        cancellation: ToolboxCancellation(),
      ),
      throwsA(isA<ParseFailure>()),
    );
    expect(second.calls, 1);
  });
  test('未启用不调用，来源冷却及缓存不串源，刷新绕缓存', () async {
    var now = DateTime.utc(2026);
    final first = _Provider('first');
    final second = _Provider('second');
    final coordinator = ParseCoordinator([first, second], clock: () => now);
    await expectLater(
      coordinator.parse(
        input,
        selected: 'auto',
        enabled: {},
        cancellation: ToolboxCancellation(),
      ),
      throwsA(isA<ParseFailure>()),
    );
    expect(first.calls, 0);
    await coordinator.parse(
      input,
      selected: 'first',
      enabled: {'first'},
      cancellation: ToolboxCancellation(),
    );
    expect(
      (await coordinator.parse(
        input,
        selected: 'first',
        enabled: {'first'},
        cancellation: ToolboxCancellation(),
      )).fromCache,
      isTrue,
    );
    await coordinator.parse(
      input,
      selected: 'second',
      enabled: {'second'},
      cancellation: ToolboxCancellation(),
    );
    expect(second.calls, 1);
    now = now.add(const Duration(seconds: 1));
    await coordinator.parse(
      input,
      selected: 'first',
      enabled: {'first'},
      cancellation: ToolboxCancellation(),
      refresh: true,
    );
    expect(first.calls, 2);
  });
  test('总预算或手动取消中断所有竞速请求', () async {
    for (final cancel in [false, true]) {
      final first = _Provider('first')..pending = Completer<ParseResult>();
      final second = _Provider('second')..pending = Completer<ParseResult>();
      final coordinator = ParseCoordinator([
        first,
        second,
      ], budget: const Duration(milliseconds: 100));
      final token = ToolboxCancellation();
      final parsing = coordinator.parse(
        input,
        selected: 'auto',
        enabled: {'first', 'second'},
        cancellation: token,
      );
      if (cancel) token.cancel();
      await expectLater(
        parsing,
        throwsA(isA<ParseFailure>().having(
          (error) => error.code,
          'code',
          cancel ? ParseFailureCode.cancelled : ParseFailureCode.timeout,
        )),
      );
      expect((first.calls, second.calls), (1, 1));
      expect(first.token!.isCancelled, isTrue);
      expect(second.token!.isCancelled, isTrue);
    }
  });
  test('输入清空后迟到结果不能写回', () async {
    final fixture = ToolboxFixture();
    await fixture.initialize();
    final provider = _Provider('first')..pending = Completer<ParseResult>();
    final coordinator = ParseCoordinator([provider]);
    final controller = ShortVideoController(
      ShortVideoService(coordinator: coordinator, store: fixture.shortVideo.store, downloads: fixture.manager, consents: fixture.store),
    );
    await controller.initialize();
    final parsing = controller.parse(input.toString());
    expect(provider.calls, 1);
    controller.invalidate();
    provider.pending!.complete(provider.result(input));
    await parsing;
    expect(controller.outcome, isNull);
    expect(controller.busy, isFalse);
    controller.dispose();
    await fixture.close();
  });
}

class _Provider implements ParseProvider {
  _Provider(String id)
    : source = ParseSource(
        id: id,
        name: id,
        host: 'example.com',
        version: '1',
      );
  @override
  final ParseSource source;
  int calls = 0;
  ParseFailure? failure;
  Completer<ParseResult>? pending;
  ToolboxCancellation? token;
  ParseResult result(Uri uri) => ParseResult(
    sourceUrl: uri,
    providerId: source.id,
    title: 'test',
    author: '',
    resources: [
      MediaResource(
        id: 'video',
        kind: MediaKind.video,
        url: Uri.parse('https://cdn.example.com/video.mp4'),
        label: '视频',
      ),
    ],
  );
  @override
  bool supports(Uri uri) => true;
  @override
  Future<ParseResult> resolve(Uri uri, ToolboxCancellation cancellation) async {
    calls++;
    token = cancellation;
    if (failure != null) throw failure!;
    return pending == null ? result(uri) : await pending!.future;
  }

  @override
  void close() {}
}

class _StalledClient extends http.BaseClient {
  final body = StreamController<List<int>>();
  final aborted = Completer<void>();
  final started = Completer<void>();
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    unawaited((request as http.AbortableRequest).abortTrigger!.then((_) {
      if (!aborted.isCompleted) aborted.complete();
    }));
    started.complete();
    return http.StreamedResponse(body.stream, 200);
  }
}
