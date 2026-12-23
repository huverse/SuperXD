import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import 'package:superxd/gateway/anime/anime_offline_lease.dart';
import 'package:superxd/local/anime_offline_store.dart';

const _id = AnimeOfflineId(
  subjectId: 'a',
  episodeId: '1',
  sourceId: 'source',
  roadKey: 'r',
);
const _playlist =
    '#EXTM3U\n'
    '#EXT-X-MAP:URI="seg_0.ts"\n'
    '#EXT-X-KEY:METHOD=AES-128,URI="key_0.key"\n'
    '#EXTINF:5,https://example.org/private?token=hidden\n'
    'seg_1.ts\n#EXT-X-ENDLIST\n';
const _deadline = Duration(seconds: 3);

final class _Loopback extends HttpOverrides {}

void main() {
  late Directory root, downloads, episode;
  late File playlist;
  late IOClient player;
  late AnimeOfflineStore store;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('anime-lease-');
    addTearDown(() => root.delete(recursive: true));
    final base = await Directory('${root.path}/toolbox/anime')
        .create(recursive: true);
    store = AnimeOfflineStore(base);
    addTearDown(store.close);
    await store.initialize();
    await store.stage(_id);
    final key = _id.taskKey;
    await store.write(key, 'seg_0.ts', [0, 1, 2]);
    await store.write(key, 'seg_1.ts', [3, 4, 5, 6, 7]);
    await store.write(key, 'key_0.key', List.filled(16, 8));
    await store.write(key, 'playlist.m3u8', utf8.encode(_playlist));
    await store.commit(key);
    episode = (await store.readable(key))!;
    downloads = episode.parent;
    playlist = File('${episode.path}/playlist.m3u8');
    player = IOClient(
      HttpOverrides.runWithHttpOverrides<HttpClient>(
        HttpClient.new,
        _Loopback(),
      )..findProxy = (_) => 'DIRECT',
    );
    addTearDown(player.close);
  });

  Future<AnimeOfflineLease> open([String? path]) async {
    final lease = await AnimeOfflineLease.open(
      downloads,
      path ?? playlist.path,
    );
    addTearDown(lease.close);
    return lease;
  }

  Future<http.Response> read(
    Uri uri, {
    String method = 'GET',
    String? range,
  }) async {
    expect(uri.host, '127.0.0.1');
    expect(uri.scheme, 'http');
    final request = http.Request(method, uri)..followRedirects = false;
    if (range != null) request.headers['range'] = range;
    final response = await player.send(request).timeout(_deadline);
    return http.Response.fromStream(response).timeout(_deadline);
  }

  Future<Uri> segment(AnimeOfflineLease lease) async {
    final response = await read(lease.url);
    expect(response.statusCode, 200);
    return Uri.parse(
      LineSplitter.split(response.body)
          .singleWhere((line) => !line.startsWith('#')),
    );
  }

  test('MP4 成品独立回环租约支持完整读取、跳转、收回与路径检查', () async {
    const movie = AnimeOfflineId(
      subjectId: 'a',
      episodeId: '2',
      sourceId: 'source',
      roadKey: 'r',
    );
    final key = movie.taskKey;
    final bytes = [0, 0, 0, 20, ...ascii.encode('ftypisom')];
    await store.stage(movie);
    await store.write(key, 'video.mp4', bytes);
    await store.commit(key);
    final dir = (await store.readable(key))!;
    final file = File('${dir.path}/video.mp4');
    final lease = await AnimeOfflineLease.openMp4(downloads, file.path);
    addTearDown(lease.close);
    expect(lease.canCast, isTrue);
    expect(lease.url.path, matches(RegExp(r'^/[\w-]{22}/[\w-]{22}/0\.mp4$')));
    final response = await read(lease.url);
    expect(response.headers['content-type'], 'video/mp4');
    expect(response.bodyBytes, bytes);
    final part = await read(lease.url, range: 'bytes=4-7');
    expect(part.statusCode, 206);
    expect(part.body, 'ftyp');
    expect((await read(lease.url.resolve('meta.json'))).statusCode, 404);
    final outside = await file.rename('${root.path}/video.mp4');
    await Link(file.path).create(outside.path);
    expect((await read(lease.url)).statusCode, greaterThanOrEqualTo(400));
    for (final bad in [
      file.path,
      outside.path,
      playlist.path,
      '${dir.path}/../$key/video.mp4',
      file.uri.toString(),
    ]) {
      await expectLater(
        AnimeOfflineLease.openMp4(downloads, bad),
        throwsFormatException,
      );
    }
    await lease.close();
    await expectLater(read(lease.url), throwsA(isA<http.ClientException>()));
  });

  test('离线成品只把回环资源编号交给播放器，保留初始化片、密钥与分片', () async {
    final lease = await open();
    expect(lease.url.path, matches(RegExp(r'^/[\w-]{22}/[\w-]{22}/0\.m3u8$')));
    final response = await read(lease.url);
    expect(response.headers['cache-control'], 'no-store');
    expect(response.headers['content-type'], contains('mpegurl'));
    final body = response.body;
    expect(body, contains('#EXTINF:5,\n'));
    expect(body, isNot(contains('token=hidden')));
    for (final name in [
      _id.taskKey,
      'seg_0.ts',
      'seg_1.ts',
      'key_0.key',
      'file:',
    ]) {
      expect(body, isNot(contains(name)));
    }
    final attributes = RegExp(r'URI="([^"]+)"')
        .allMatches(body)
        .map((m) => Uri.parse(m[1]!));
    expect(attributes, hasLength(2));
    final video = await segment(lease);
    for (final uri in [...attributes, video]) {
      expect(uri.origin, lease.url.origin);
      expect(uri.pathSegments.take(2), lease.url.pathSegments.take(2));
    }
    expect((await read(attributes.first)).bodyBytes, [0, 1, 2]);
    expect((await read(attributes.last)).bodyBytes, List.filled(16, 8));
    expect((await read(video)).bodyBytes, [3, 4, 5, 6, 7]);
  });

  test('含本地密钥的清单只能在本机播放，普通分片清单允许外播', () async {
    expect((await open()).canCast, isFalse);
    await playlist.writeAsString(
      _playlist.replaceFirst(RegExp(r'#EXT-X-KEY:[^\n]+\n'), ''),
    );
    expect((await open()).canCast, isTrue);
  });

  test('离线分片响应 HEAD、单段 Range 与越界请求', () async {
    final uri = await segment(await open());
    final head = await read(uri, method: 'HEAD');
    expect(head.statusCode, 200);
    expect(head.headers['content-length'], '5');
    expect(head.bodyBytes, isEmpty);
    final part = await read(uri, range: 'bytes=1-3');
    expect(part.statusCode, 206);
    expect(part.headers['content-range'], 'bytes 1-3/5');
    expect(part.bodyBytes, [4, 5, 6]);
    expect((await read(uri, range: 'bytes=3-')).bodyBytes, [6, 7]);
    expect((await read(uri, range: 'bytes=-2')).bodyBytes, [6, 7]);
    for (final range in ['bytes=5-', 'bytes=3-2', 'bytes=0-1,3-4']) {
      expect((await read(uri, range: range)).statusCode, 416);
    }
  });

  test('伪造令牌、跨租约及直读私有文件均拒绝，重复关闭仅影响目标端口', () async {
    final first = await open();
    final second = await open();
    final uri = await segment(first);
    for (final forged in [
      uri.replace(pathSegments: [...uri.pathSegments]..first = 'forged'),
      uri.replace(
        pathSegments: [...uri.pathSegments]..[1] = second.url.pathSegments[1],
      ),
      uri.replace(query: 'file=seg_1.ts'),
      uri.resolve('seg_1.ts'),
      uri.resolve('meta.json'),
    ]) {
      expect((await read(forged)).statusCode, isIn([403, 404]));
    }
    expect((await read(uri, method: 'POST')).statusCode, 405);
    await Future.wait([first.close(), first.close()]).timeout(_deadline);
    await expectLater(read(uri), throwsA(isA<http.ClientException>()));
    expect((await read(second.url)).statusCode, 200);
  });

  test('只接受成品目录下的规范清单路径，拒绝同名外部文件与符号链接', () async {
    final outside = await playlist.copy('${root.path}/playlist.m3u8');
    final alias = '${downloads.path}/${'b' * 64}';
    await Link(alias).create(episode.path);
    for (final path in [
      outside.path,
      '${episode.path}/../${_id.taskKey}/playlist.m3u8',
      '${episode.path}/seg_0.ts',
      '$alias/playlist.m3u8',
      playlist.uri.toString(),
    ]) {
      await expectLater(open(path), throwsFormatException);
    }
    await playlist.delete();
    await Link(playlist.path).create(outside.path);
    await expectLater(open(), throwsFormatException);
  });

  test('拒绝外部清单指令、越界分片与密钥引用', () async {
    for (final media in [
      '../seg_1.ts',
      'file:///seg_1.ts',
      'https://example.org/seg_1.ts',
      'meta.json',
      'seg_1.ts?extra=1',
      '#EXT-X-MAP:URI="../seg_0.ts"\nseg_1.ts',
      '#EXT-X-KEY:METHOD=AES-128,URI="https://example.org/k"\nseg_1.ts',
      '#EXT-X-KEY:METHOD=AES-128,URI="key_0.key",TOKEN="private"\nseg_1.ts',
      '#EXT-X-MAP:COOKIE="private",URI="seg_0.ts"\nseg_1.ts',
      '#EXT-X-PART:URI="seg_0.ts",AUTHORIZATION="private"\nseg_1.ts',
      '#EXT-X-CONTENT-STEERING:SERVER-URI="https://example.org/list"\nseg_1.ts',
      '#EXTVLCOPT:http-referrer=https://example.org\nseg_1.ts',
    ]) {
      await playlist.writeAsString(_playlist.replaceFirst('seg_1.ts', media));
      await expectLater(open(), throwsFormatException, reason: media);
    }
  });

  test('播放中分片被替换为符号链接时拒绝交付', () async {
    final uri = await segment(await open());
    final file = File('${episode.path}/seg_1.ts');
    final outside = await file.rename('${root.path}/outside.ts');
    await Link(file.path).create(outside.path);
    final response = await read(uri);
    expect(response.statusCode, greaterThanOrEqualTo(400));
    expect(response.bodyBytes, isEmpty);
  });
}
