part of 'anime_download_syncplay_test.dart';

const _downloadDeadline = Duration(seconds: 5);
const _mediaHost = 'media.example.org';
const _offlineVod =
    '#EXTM3U\n#EXTINF:5,\na.ts\n#EXTINF:3,\nb.ts\n#EXT-X-ENDLIST\n';
const _masterVod =
    '#EXTM3U\n'
    '#EXT-X-STREAM-INF:BANDWIDTH=400,CODECS="v,a"\nsmall.m3u8\n'
    '#EXT-X-STREAM-INF:BANDWIDTH=800\nlarge.m3u8\n';
const _mp4Start = '\x00\x00\x00\x14ftypisom';
const _mp4End = '12345678';

// 只替换连接目标。请求头、流式读取、取消与磁盘写入均经过真实实现。
final class _DownloadOverrides extends HttpOverrides {}

final class _DownloadClient extends http.BaseClient {
  _DownloadClient(this.port, this.sent);
  final int port;
  final List<http.BaseRequest> sent;
  final _client = IOClient(
    HttpOverrides.runWithHttpOverrides<HttpClient>(
      HttpClient.new,
      _DownloadOverrides(),
    )..findProxy = (_) => 'DIRECT',
  );

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    sent.add(request);
    final url = Uri(
      scheme: 'http',
      host: '127.0.0.1',
      port: port,
      path: request.url.path,
      query: request.url.query,
    );
    final local =
        http.AbortableRequest(
            request.method,
            url,
            abortTrigger: (request as http.Abortable).abortTrigger,
          )
          ..headers.addAll(request.headers)
          ..followRedirects = false;
    return _client.send(local);
  }

  @override
  void close() => _client.close();
}

Future<void> _waitDownload(bool Function() ready) async {
  final watch = Stopwatch()..start();
  while (!ready()) {
    if (watch.elapsed >= _downloadDeadline) fail('下载队列未进入预期状态');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void animeDownloadTests() {
  group('动漫离线下载', () {
    late Directory root;
    late HttpServer server;
    late List<http.BaseRequest> sent;
    late FutureOr<void> Function(HttpRequest) reply;
    Iterable<String> paths() => sent.map((r) => r.url.path);

    setUp(() async {
      sent = [];
      root = await Directory.systemTemp.createTemp('anime-offline-');
      addTearDown(() => root.delete(recursive: true));
      reply = (r) => r.response.write(_mp4Start + _mp4End);
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        request.response.done.ignore();
        try {
          await reply(request);
          await request.response.close();
        } on IOException {
          // 测试会主动切断尚未写完的连接。
        }
      });
    });

    Completer<void> hold() {
      final gate = Completer<void>();
      addTearDown(() {
        if (!gate.isCompleted) gate.complete();
      });
      return gate;
    }

    AnimeOfflineId identity({
      String subject = 's1',
      String episode = 'e1',
      String source = 'src',
      String road = 'main',
    }) => AnimeOfflineId(
      subjectId: subject,
      episodeId: episode,
      sourceId: source,
      roadKey: road,
    );

    Uri media(String path) => Uri.https(_mediaHost, '/$path', {'t': 'secret'});

    AnimeDownloadRequest movie({
      AnimeOfflineId? id,
      String path = 'video.mp4',
      bool extras = false,
    }) => AnimeDownloadRequest(
      id: id ?? identity(),
      url: media(path),
      kind: AnimeDownloadKind.mp4,
      danmaku: extras ? media('danmaku') : null,
      subtitle: extras ? media('subtitle') : null,
    );

    AnimeDownloadRequest vod({int? bandwidth}) => AnimeDownloadRequest(
      id: identity(),
      url: media('index.m3u8'),
      kind: AnimeDownloadKind.hls,
      bandwidth: bandwidth,
    );

    late AnimeOfflineStore store;
    late AnimeDownloadQueue queue;
    Future<void> open({
      int episodes = 2,
      int segments = 3,
      int? quota,
      FutureOr<bool> Function()? before,
      FutureOr<bool> Function()? beforeDanmaku,
      AnimeDanDanClient? danDan,
      AnimeSourceCookieJar? cookieJar,
    }) async {
      store = quota == null
          ? AnimeOfflineStore(root)
          : AnimeOfflineStore(root, quotaBytes: quota);
      queue = AnimeDownloadQueue(
        store: store,
        onBeforeRequest: before ?? () => true,
        onBeforeDanmakuRequest: beforeDanmaku,
        danDan: danDan,
        cookieJar: cookieJar,
        client: _DownloadClient(server.port, sent),
        episodeConcurrency: episodes,
        segmentConcurrency: segments,
      );
      addTearDown(queue.close);
      await queue.start();
    }

    Future<void> idle() => queue.waitIdle().timeout(_downloadDeadline);
    Future<Directory> published(AnimeDownloadRequest request) async {
      await idle();
      final key = request.id.taskKey;
      final task = queue.task(key)!;
      expect(
        task.status,
        AnimeDownloadStatus.completed,
        reason: '${task.error}',
      );
      expect(task.error, isNull);
      final directory = await store.readable(key);
      expect(directory, isNotNull);
      expect(directory!.path, '${root.path}/downloads/$key');
      expect(
        directory.listSync().where((e) => e.path.endsWith('.part')),
        isEmpty,
      );
      return directory;
    }

    Future<Directory> download(AnimeDownloadRequest request) async {
      await queue.enqueue(request);
      return published(request);
    }

    Future<void> failed(
      AnimeDownloadRequest request, [
      AnimeDownloadError? error,
    ]) async {
      await queue.enqueue(request);
      await idle();
      final task = queue.task(request.id.taskKey)!;
      expect(task.status, AnimeDownloadStatus.failed);
      expect(task.error, error ?? isNotNull);
      expect(await store.readable(task.taskKey), isNull);
    }

    String read(Directory directory, String name) =>
        File('${directory.path}/$name').readAsStringSync();

    void playlist(String text) {
      reply = (r) =>
          r.response.write(r.uri.path.endsWith('.m3u8') ? text : r.uri.path);
    }

    test('哈希按作品、集、来源、线路逐字段隔离', () {
      final keys = [
        identity(),
        identity(subject: 's2'),
        identity(episode: 'e2'),
        identity(source: 'src2'),
        identity(road: 'alt'),
        identity(subject: 'a-b', episode: 'c'),
        identity(subject: 'a', episode: 'b-c'),
      ].map((id) => id.taskKey);
      expect(keys, everyElement(matches(RegExp(r'^[0-9a-f]{64}$'))));
      expect(keys.toSet(), hasLength(keys.length));
      expect(identity().taskKey, keys.first);
    });

    test('同集两条线路并行入库可独立播放，单集删除不影响另一条线路', () async {
      await open();
      reply = (r) => r.response.write(_mp4Start + r.uri.path);
      final first = movie(path: 'a.mp4');
      final second = movie(
        path: 'b.mp4',
        id: identity(road: 'alt'),
      );
      await Future.wait([queue.enqueue(first), queue.enqueue(second)]);
      final a = await published(first);
      final b = await published(second);
      expect(a.path, isNot(b.path));
      expect(read(a, 'video.mp4'), '$_mp4Start/a.mp4');
      expect(read(b, 'video.mp4'), '$_mp4Start/b.mp4');
      final total = store.usedBytes;
      await store.deleteEpisode(first.id.taskKey);
      expect(a.existsSync(), isFalse);
      expect(store.usedBytes, lessThan(total));
      expect(await store.readable(second.id.taskKey), isNotNull);
    });

    test('删除整番仅释放指定作品的下载', () async {
      await open();
      final one = await download(movie());
      final two = await download(movie(id: identity(episode: 'e2')));
      final other = await download(movie(id: identity(subject: 's2')));
      await store.deleteSubject('s1');
      expect([one, two].any((d) => d.existsSync()), isFalse);
      expect(other.existsSync(), isTrue);
      await store.deleteSubject('s2');
      expect(store.usedBytes, 0);
    });

    test('运行中删除整番阻断等待项，保留其他番且允许立即重新下载', () async {
      await open(episodes: 1);
      final saved = await download(movie(id: identity(subject: 's2')));
      final gate = hold();
      reply = (r) async {
        await gate.future;
        r.response.write(_mp4Start + _mp4End);
      };
      final first = movie();
      await queue.enqueue(first);
      await queue.enqueue(movie(id: identity(episode: 'e2')));
      await _waitDownload(() => sent.length == 2);
      await queue.deleteSubject('s1').timeout(_downloadDeadline);
      expect(queue.tasks.single.id.subjectId, 's2');
      expect(saved.existsSync(), isTrue);
      expect(sent, hasLength(2));
      gate.complete();
      final folder = await download(first);
      await queue.deleteEpisode(first.id.taskKey);
      expect(folder.existsSync(), isFalse);
      expect(queue.task(first.id.taskKey), isNull);
    });

    test('关闭等待已启动的对账，之后拒绝新指令', () async {
      final queue = AnimeDownloadQueue(
        store: AnimeOfflineStore(root),
        client: _DownloadClient(server.port, sent),
        onBeforeRequest: () => true,
      );
      var started = false;
      final startup = queue.start().then((_) => started = true);
      await queue.close();
      expect(started, isTrue);
      await startup;
      await expectLater(queue.enqueue(movie()), throwsStateError);
      await expectLater(queue.start(), throwsStateError);
      expect(sent, isEmpty);
    });

    test('响应声明超过默认 8 GiB 时不等待余下正文也不创建部分文件', () async {
      await open();
      expect(store.quotaBytes, 8 << 30);
      final gate = hold();
      reply = (r) async {
        r.response
          ..contentLength = (8 << 30) + 1
          ..bufferOutput = false
          ..write(_mp4Start);
        await r.response.flush();
        await gate.future;
      };
      await failed(movie(), AnimeDownloadError.quota);
      expect(queue.tasks.single.receivedBytes, 0);
      expect(
        root.listSync(recursive: true).where((e) => e.path.endsWith('.part')),
        isEmpty,
      );
      gate.complete();
    });

    test('缩小配额后分块接收也在写入前拒绝超额媒体', () async {
      await open();
      store.quotaBytes = 1024;
      reply = (r) {
        r.response.headers.chunkedTransferEncoding = true;
        r.response.write(_mp4Start + 'x' * 2048);
      };
      await failed(movie(), AnimeDownloadError.quota);
      expect(store.usedBytes, lessThanOrEqualTo(store.quotaBytes));
      expect(
        root
            .listSync(recursive: true)
            .whereType<File>()
            .any((f) => f.lengthSync() >= 2048),
        isFalse,
      );
      await queue.cancel(identity().taskKey);
      expect(store.usedBytes, 0);
    });

    test('集并发写入共享预扣额度，同一份剩余空间只能用一次', () async {
      await open(quota: 64 << 10);
      final gate = hold();
      reply = (r) async {
        await gate.future;
        final body = _mp4Start + 'x' * (40 << 10);
        r.response
          ..contentLength = body.length
          ..write(body);
      };
      await queue.enqueue(movie());
      await queue.enqueue(movie(id: identity(episode: 'e2')));
      await _waitDownload(() => sent.length == 2);
      gate.complete();
      await idle();
      expect(
        queue.tasks.map((t) => t.status),
        unorderedEquals([
          AnimeDownloadStatus.completed,
          AnimeDownloadStatus.failed,
        ]),
      );
      expect(
        queue.tasks
            .singleWhere((t) => t.status == AnimeDownloadStatus.failed)
            .error,
        AnimeDownloadError.quota,
      );
      expect(store.usedBytes, lessThanOrEqualTo(store.quotaBytes));
    });

    test('在途标记重启后只恢复为暂停，显式继续前无请求', () async {
      final previous = AnimeOfflineStore(root);
      await previous.initialize();
      final req = movie();
      await previous.stage(req.id);
      await open();
      await idle();
      expect(sent, isEmpty);
      expect(queue.tasks.single.status, AnimeDownloadStatus.paused);
      expect(queue.tasks.single.taskKey, req.id.taskKey);
      expect(queue.tasks.single.needsSource, isTrue);
      await queue.resumeAll();
      await idle();
      expect(sent, isEmpty);
      expect(queue.tasks.single.status, AnimeDownloadStatus.paused);
      await queue.resume(req.id.taskKey, request: req);
      await published(req);
      expect(sent, hasLength(1));
    });

    test('重复入队按四元组去重，重启后成品仍计费且不联网', () async {
      await open();
      final req = movie();
      await Future.wait([queue.enqueue(req), queue.enqueue(req)]);
      await published(req);
      final charged = store.usedBytes;
      expect(charged, greaterThan(20));
      await queue.close();
      await open();
      expect(store.usedBytes, charged);
      expect(queue.tasks.single.taskKey, req.id.taskKey);
      expect(queue.tasks.single.status, AnimeDownloadStatus.completed);
      await download(req);
      expect(sent, hasLength(1));
      expect(queue.tasks, hasLength(1));
    });

    test('重启只恢复可核实的成品身份，播放时才校验视频摘要', () async {
      await open();
      final req = movie();
      final folder = await download(req);
      final other = await download(movie(id: identity(episode: 'e2')));
      await queue.close();
      final video = File('${folder.path}/video.mp4');
      video.writeAsStringSync('x' * video.lengthSync());
      File('${other.path}/meta.json').writeAsStringSync('{}');
      await open(before: () => false);
      expect(queue.tasks.single.taskKey, req.id.taskKey);
      expect(queue.tasks.single.status, AnimeDownloadStatus.completed);
      expect(await store.readable(req.id.taskKey), isNull);
      expect(other.existsSync(), isTrue);
      expect(sent, hasLength(2));
    });

    test('旧成品超出容量时不被新任务挤掉，删除后补齐并通知', () async {
      await open();
      final folder = await download(movie());
      await queue.close();
      final metadata =
          jsonDecode(read(folder, 'meta.json')) as Map<String, dynamic>;
      final video = File('${folder.path}/video.mp4');
      for (var i = 0; i < AnimeDownloadQueue.maxTasks; i++) {
        final id = identity(episode: 'legacy_$i');
        final dir = Directory('${folder.parent.path}/${id.taskKey}')
          ..createSync();
        metadata['id'] = [id.subjectId, id.episodeId, id.sourceId, id.roadKey];
        File('${dir.path}/meta.json').writeAsStringSync(jsonEncode(metadata));
        video.copySync('${dir.path}/video.mp4');
      }
      await open();
      final loaded = queue.tasks.map((t) => t.taskKey).toSet();
      expect(loaded, hasLength(AnimeDownloadQueue.maxTasks));
      await expectLater(
        queue.enqueue(movie(id: identity(episode: 'new'))),
        throwsStateError,
      );
      expect(queue.tasks.map((t) => t.taskKey).toSet(), loaded);
      final next = queue.changes.firstWhere(
        (t) => t.status == AnimeDownloadStatus.completed,
      );
      await queue.deleteEpisode(loaded.first);
      final restored = await next.timeout(_downloadDeadline);
      expect(loaded, isNot(contains(restored.taskKey)));
      expect(queue.tasks, hasLength(AnimeDownloadQueue.maxTasks));
      expect(await store.readable(restored.taskKey), isNotNull);
      expect(sent, hasLength(1));
    });

    test('批量清空按状态隔离，完成记录可恢复，失败暂存释放配额', () async {
      await open();
      final req = movie();
      final dir = await download(req);
      final completedBytes = store.usedBytes;
      reply = (r) => r.response.statusCode = 503;
      final broken = movie(id: identity(episode: 'e2'));
      await failed(broken, AnimeDownloadError.http);
      final total = store.usedBytes;
      expect(total, greaterThan(completedBytes));
      await queue.clearCompleted();
      expect(queue.tasks.single.status, AnimeDownloadStatus.failed);
      expect(dir.existsSync(), isTrue);
      expect(store.usedBytes, total);
      await queue.restoreCompleted();
      expect(queue.tasks, hasLength(2));
      expect(queue.task(req.id.taskKey)!.status, AnimeDownloadStatus.completed);
      await queue.clearFailed();
      expect(queue.tasks.single.taskKey, req.id.taskKey);
      expect(store.usedBytes, completedBytes);
      expect(sent, hasLength(2));
    });

    test('清除完成记录不打断在途附件，保留失败附件的单独重试授权', () async {
      await open();
      final req = movie(extras: true);
      final gate = hold();
      reply = (r) async {
        if (r.uri.path == '/danmaku') {
          await gate.future;
          r.response.write('[]');
        } else if (r.uri.path == '/subtitle') {
          r.response.statusCode = 503;
        } else {
          r.response.write(_mp4Start + _mp4End);
        }
      };
      await queue.enqueue(req);
      await _waitDownload(() => paths().contains('/danmaku'));
      await queue.clearCompleted();
      expect(queue.tasks.single.sidecarStatus[AnimeSidecarKind.danmaku], AnimeSidecarStatus.pending);
      gate.complete();
      await idle();
      await queue.clearCompleted();
      expect(queue.tasks.single.sidecarStatus[AnimeSidecarKind.danmaku], AnimeSidecarStatus.completed);
      expect(queue.tasks.single.sidecarStatus[AnimeSidecarKind.subtitle], AnimeSidecarStatus.failed);
      expect(queue.tasks.single.needsSource, isFalse);
      reply = (r) => r.response.write('1\n00:00:01,000 --> 00:00:02,000\nhello\n');
      await queue.retrySidecars(req.id.taskKey);
      await published(req);
      expect(paths(), ['/video.mp4', '/danmaku', '/subtitle', '/subtitle']);
      await queue.clearCompleted();
      expect(queue.tasks, isEmpty);
      expect(await store.readable(req.id.taskKey), isNotNull);
    });

    test('损坏预览含无身份成品，确认后只清理原范围仍损坏的文件', () async {
      await open();
      final first = movie();
      final second = movie(id: identity(episode: 'e2'));
      final third = movie(id: identity(episode: 'e3'));
      final a = await download(first);
      final b = await download(second);
      final c = await download(third);
      File('${a.path}/meta.json').writeAsStringSync('{');
      final damaged = File('${b.path}/video.mp4');
      final original = damaged.readAsBytesSync();
      damaged.writeAsBytesSync([1]);
      await queue.close();
      await open();
      expect(queue.task(first.id.taskKey), isNull);
      final preview = await queue.listCorruptArtifacts();
      final keys = preview.map((item) => item.taskKey).toSet();
      expect(keys, {first.id.taskKey, second.id.taskKey});
      final bytes = preview.singleWhere((item) => item.taskKey == first.id.taskKey).bytes;
      expect(bytes, greaterThan(0));
      final total = store.usedBytes;
      damaged.writeAsBytesSync(original);
      File('${c.path}/video.mp4').deleteSync();
      expect(await queue.cleanCorruptArtifacts(taskKeys: keys), 1);
      expect(a.existsSync(), isFalse);
      expect(store.usedBytes, total - bytes);
      expect(await store.readable(second.id.taskKey), isNotNull);
      expect(c.existsSync(), isTrue);
      expect(await queue.cleanCorruptArtifacts(), 1);
      expect(c.existsSync(), isFalse);
      expect(queue.tasks.single.taskKey, second.id.taskKey);
      expect(await queue.listCorruptArtifacts(), isEmpty);
    });

    for (final damage in ['缺片', '同大小替换', '符号链接']) {
      test('离线校验拒绝$damage，清理仅回收损坏目录', () async {
        await open();
        playlist(_offlineVod);
        final req = vod();
        final folder = await download(req);
        final segment = File('${folder.path}/seg_0.ts');
        final safe = File('${root.path}/safe')
          ..writeAsBytesSync(segment.readAsBytesSync());
        switch (damage) {
          case '缺片':
            segment.deleteSync();
          case '同大小替换':
            segment.writeAsStringSync('X' * segment.lengthSync());
          case '符号链接':
            segment.deleteSync();
            Link(segment.path).createSync(safe.path);
        }
        expect(await store.readable(req.id.taskKey), isNull);
        await store.cleanCorrupt();
        expect(folder.existsSync(), isFalse);
        expect(safe.existsSync(), isTrue);
        expect(store.usedBytes, 0);
      });
    }

    for (final (requested, selected) in [(null, 'large'), (400, 'small')]) {
      test('主清单选择${requested ?? '最高'}码率，只下载 $selected 对应资源', () async {
        await open();
        reply = (r) => r.response.write(switch (r.uri.path) {
          '/index.m3u8' => _masterVod,
          '/large.m3u8' || '/small.m3u8' => _offlineVod,
          _ => r.uri.path,
        });
        final dir = await download(vod(bandwidth: requested));
        expect(paths().take(2), ['/index.m3u8', '/$selected.m3u8']);
        expect(paths().skip(2), unorderedEquals(['/a.ts', '/b.ts']));
        expect(read(dir, 'playlist.m3u8'), isNot(contains('https:')));
      });
    }

    test('观察到的 POST 主清单不重放，子清单导入变量，广告可选过滤，凭据隔离到来源和站点', () async {
      final jar = AnimeSourceCookieJar();
      final edge = Uri.parse('https://edge.example.org:8443/show');
      expect(jar.save('src', edge, cookie: 'edge=example', userAgent: 'Sample'), isTrue);
      await open(cookieJar: jar, segments: 1);
      final request = AnimeDownloadRequest(
        id: identity(),
        url: media('series/manifest'),
        kind: AnimeDownloadKind.hls,
        headers: const {'Cookie': 'source=secret', 'User-Agent': 'Initial'},
        manifestBody: '\uFEFF#EXTM3U\n#EXT-X-DEFINE:NAME="edge",VALUE="http://cdn.example.org:8080/"\n'
            '#EXT-X-STREAM-INF:BANDWIDTH=123\nhttps://edge.example.org:8443/show\n',
        filterAds: true,
      );
      reply = (r) {
        if (r.uri.path == '/show') {
          final bytes = gzip.encode(utf8.encode(
            '#EXTM3U\n#EXT-X-DEFINE:IMPORT="edge"\n'
            '#EXTINF:10,secret\n{\$edge}a.ts\n#EXT-X-CUE-OUT:8\n#EXTINF:8,\nad.ts\n'
            '#EXT-X-CUE-IN\n#EXTINF:5,\nb.ts\n#EXT-X-ENDLIST\n',
          ));
          r.response.headers.set('content-encoding', 'gzip');
          r.response.add(bytes);
        } else {
          r.response.write(r.uri.path);
        }
      };
      final dir = await download(request);
      expect(paths(), ['/show', '/a.ts', '/b.ts']);
      expect(sent.map((r) => r.method), everyElement('GET'));
      expect(sent.map((r) => r.headers['cookie']), ['edge=example', null, 'edge=example']);
      expect(sent.map((r) => r.headers['user-agent']), ['Sample', 'Initial', 'Sample']);
      expect(sent[1].url.toString(), 'http://cdn.example.org:8080/a.ts');
      for (final file in ['playlist.m3u8', 'meta.json']) {
        expect(read(dir, file), isNot(contains('secret')));
        expect(read(dir, file), isNot(contains('example.org')));
      }
    });

    test('POST 清单暂停即丢弃旧会话，续传须重新解析，私网分片禁止下载', () async {
      await open(segments: 1);
      const ref = 'https://site.example.org/detail/123';
      final id = AnimeOfflineId(
        subjectId: 's1', episodeId: 'e1', sourceId: 'src', roadKey: 'main',
        sourceDigest: animeSourceRefDigest(ref), sourceRef: ref, searchAlias: '合成别名',
      );
      AnimeDownloadRequest request(String body) => AnimeDownloadRequest(
        id: id, url: media('post'), kind: AnimeDownloadKind.hls, manifestBody: body,
      );
      final block = hold();
      reply = (r) async {
        if (r.uri.path == '/b.ts') await block.future;
        r.response.write(r.uri.path);
      };
      await queue.enqueue(request(_offlineVod));
      await _waitDownload(() => paths().contains('/b.ts'));
      await queue.pause(id.taskKey);
      block.complete();
      expect(queue.tasks.single.needsSource, isTrue);
      await queue.resumeAll();
      expect(queue.tasks.single.status, AnimeDownloadStatus.paused);
      expect(paths(), ['/a.ts', '/b.ts']);
      await queue.close();
      await open(segments: 1);
      expect(queue.tasks.single.id.sourceRef, ref);
      expect(queue.tasks.single.id.searchAlias, '合成别名');
      await queue.resume(id.taskKey, request: request(_offlineVod.replaceFirst('b.ts', 'http://127.0.0.1/b.ts')));
      await idle();
      expect(queue.tasks.single.error, AnimeDownloadError.restricted);
      expect(paths(), ['/a.ts', '/b.ts']);
      await queue.retry(id.taskKey, request: request(_offlineVod));
      await published(request(_offlineVod));
      expect(paths(), ['/a.ts', '/b.ts', '/b.ts']);
    });

    for (final mime in ['application/vnd.apple.mpegurl', 'application/octet-stream']) {
      test('无后缀 HLS 识别 $mime，沿用跳转目录，不重复请求原地址', () async {
        await open(segments: 1);
        reply = (r) async {
          if (r.uri.path == '/manifest') {
            r.response.statusCode = 302;
            r.response.headers.set('location', '/edge/list');
          } else if (r.uri.path == '/edge/list') {
            r.response.headers.set('content-type', mime);
            r.response.bufferOutput = false;
            r.response.write('#EXT');
            await r.response.flush();
            r.response.write(_offlineVod.substring(4));
          } else {
            r.response.write(r.uri.path);
          }
        };
        final dir = await download(AnimeDownloadRequest(
          id: identity(), url: media('manifest'), kind: AnimeDownloadKind.auto,
        ));
        expect(paths(), ['/manifest', '/edge/list', '/edge/a.ts', '/edge/b.ts']);
        expect(read(dir, 'playlist.m3u8'), contains('seg_1.ts'));
        expect(File('${dir.path}/video.mp4').existsSync(), isFalse);
      });
    }

    test('无后缀的 MP4 按原始字节保存，不重复请求', () async {
      await open();
      final dir = await download(AnimeDownloadRequest(
        id: identity(), url: media('video'), kind: AnimeDownloadKind.auto,
      ));
      expect(paths(), ['/video']);
      expect(read(dir, 'video.mp4'), _mp4Start + _mp4End);
    });

    test('POST 清单预算覆盖等待指令与排队的任务，配额失败后返还', () async {
      await open(quota: 1);
      final body = _offlineVod.padRight(2 << 20);
      AnimeDownloadRequest request(int index) => AnimeDownloadRequest(
        id: identity(episode: 'ep$index'), url: media('post'), kind: AnimeDownloadKind.hls, manifestBody: body,
      );
      final limit = AnimeDownloadQueue.manifestBudgetBytes ~/ (body.length * 2);
      final pending = [for (var i = 0; i < limit; i++) queue.enqueue(request(i))];
      await expectLater(queue.enqueue(request(limit)), throwsStateError);
      await Future.wait(pending);
      expect(queue.tasks, hasLength(limit));
      expect(queue.tasks.map((task) => task.error), everyElement(AnimeDownloadError.quota));
      expect(queue.tasks.map((task) => task.needsSource), everyElement(isTrue));
      await queue.enqueue(request(limit));
      expect(queue.tasks, hasLength(limit + 1));
      expect(sent, isEmpty);
    });

    test('HLS 主清单和密钥不占分片进度，重复引用计入且断点复用不重下', () async {
      await open(segments: 1);
      final gate = hold();
      reply = (r) async {
        if (r.uri.path == '/b.ts') await gate.future;
        r.response.write(switch (r.uri.path) {
          '/index.m3u8' => _masterVod,
          '/large.m3u8' =>
            '#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI="a.key"\n'
            '#EXT-X-MAP:URI="init.mp4"\n'
            '#EXTINF:1,\na.ts\n#EXTINF:2,\nb.ts\n#EXTINF:3,\na.ts\n#EXT-X-ENDLIST\n',
          '/a.key' => '1' * 16,
          _ => r.uri.path,
        });
      };
      final req = vod();
      final mid = queue.changes.firstWhere((task) => task.completedSegments == 2);
      await queue.enqueue(req);
      final task = await mid.timeout(_downloadDeadline);
      expect(task.totalBytes, isNull);
      expect(task.totalSegments, 3);
      expect(task.receivedBytes, '/init.mp4/a.ts'.length);
      await _waitDownload(() => paths().contains('/b.ts'));
      await queue.pauseAll();
      gate.complete();
      await queue.resumeAll();
      await published(req);
      expect(queue.tasks.single.completedSegments, 3);
      expect(queue.tasks.single.totalSegments, 3);
      expect(queue.tasks.single.receivedBytes, '/init.mp4/a.ts/b.ts'.length);
      expect(paths().where((path) => path == '/a.ts'), hasLength(1));
    });

    test('点播保留极短、长、重复与不连续分片，原序落盘', () async {
      await open();
      playlist(
        '#EXTM3U\r\n#EXTINF:0.01,\r\na.ts\r\n'
        '#EXT-X-DISCONTINUITY\r\n#EXTINF:80,\r\nb.ts\r\n'
        '#EXTINF:0.5,\r\na.ts\r\n#EXT-X-ENDLIST\r\n',
      );
      final dir = await download(vod());
      final local = read(dir, 'playlist.m3u8');
      final lines = LineSplitter.split(local);
      expect(lines.where((line) => line.startsWith('#')), [
        '#EXTM3U',
        '#EXTINF:0.01,',
        '#EXT-X-DISCONTINUITY',
        '#EXTINF:80,',
        '#EXTINF:0.5,',
        '#EXT-X-ENDLIST',
      ]);
      expect(
        lines
            .where((line) => !line.startsWith('#'))
            .map((name) => read(dir, name)),
        ['/a.ts', '/b.ts', '/a.ts'],
      );
    });

    test('AES-128 同密钥只请求一次，替换 URI 后仍保留 IV 与明文切换', () async {
      await open();
      const key =
          '#EXT-X-KEY:METHOD=AES-128,URI="k?t=secret",IV=0x00000000000000000000000000000001';
      reply = (r) => r.response.write(switch (r.uri.path) {
        '/index.m3u8' =>
          '#EXTM3U\n$key\n#EXTINF:5,\na.ts\n$key\n#EXTINF:1,\nb.ts\n'
              '#EXT-X-KEY:METHOD=NONE\n#EXTINF:3,\nc.ts\n#EXT-X-ENDLIST\n',
        '/k' => '0123456789abcdef',
        _ => r.uri.path,
      });
      final dir = await download(vod());
      final text = read(dir, 'playlist.m3u8');
      expect(paths().where((p) => p == '/k'), hasLength(1));
      expect(read(dir, 'key_0.key'), '0123456789abcdef');
      expect('URI="key_0.key"'.allMatches(text), hasLength(2));
      expect(
        'IV=0x00000000000000000000000000000001'.allMatches(text),
        hasLength(2),
      );
      expect(text, contains('METHOD=NONE'));
      for (final file in ['meta.json', 'playlist.m3u8']) {
        expect(read(dir, file), isNot(contains('secret')));
      }
    });

    test('短 AES 密钥不能发布离线清单', () async {
      await open();
      playlist(
        '#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI="k"\n#EXTINF:4,\na.ts\n#EXT-X-ENDLIST\n',
      );
      await failed(vod(), AnimeDownloadError.invalidMedia);
    });

    test('无 ENDLIST 的直播直接拒绝，零分片请求', () async {
      await open();
      playlist(_offlineVod.replaceFirst('#EXT-X-ENDLIST', ''));
      await failed(vod(), AnimeDownloadError.invalidMedia);
      expect(paths(), ['/index.m3u8']);
    });

    test('分片命中内网时整单拒绝，不下载此前合法分片', () async {
      await open();
      playlist(_offlineVod.replaceFirst('b.ts', 'https://127.0.0.1/b.ts'));
      await failed(vod(), AnimeDownloadError.restricted);
      expect(paths(), ['/index.m3u8']);
    });

    test('每跳复核网络许可，重定向撤权后不再发请求', () async {
      var calls = 0;
      await open(before: () => ++calls == 1);
      reply = (r) {
        r.response.statusCode = 307;
        r.response.headers.set('location', '/next');
      };
      await failed(movie(), AnimeDownloadError.restricted);
      expect(calls, 2);
      expect(sent.single.followRedirects, isFalse);
    });

    test('重定向后的最终目录用于定位子资源', () async {
      var calls = 0;
      await open(
        before: () {
          calls++;
          return true;
        },
      );
      reply = (r) {
        if (r.uri.path == '/index.m3u8') {
          r.response.statusCode = 302;
          r.response.headers.set('location', '/vod/final.m3u8');
        } else {
          r.response.write(r.uri.path.endsWith('.m3u8') ? _offlineVod : 'data');
        }
      };
      await download(vod());
      expect(calls, 4);
      expect(sent.every((r) => !r.followRedirects), isTrue);
      expect(paths().skip(2), unorderedEquals(['/vod/a.ts', '/vod/b.ts']));
    });

    test('初始网络门禁拒绝产生可重试的受限错误', () async {
      var allowed = false;
      await open(before: () => allowed);
      final req = movie();
      await failed(req, AnimeDownloadError.restricted);
      expect(sent, isEmpty);
      allowed = true;
      await queue.retry(req.id.taskKey);
      await published(req);
      expect(sent, hasLength(1));
    });

    test('网络门禁等待中暂停，迟到的许可不得唤醒旧请求', () async {
      final gate = hold();
      var checks = 0;
      await open(
        before: () async {
          checks++;
          await gate.future;
          return true;
        },
      );
      final request = movie();
      final key = request.id.taskKey;
      await queue.enqueue(request);
      await _waitDownload(() => checks == 1);
      await queue.pause(key).timeout(_downloadDeadline);
      gate.complete();
      await idle();
      expect(queue.task(key)!.status, AnimeDownloadStatus.paused);
      expect(sent, isEmpty);
      await queue.resume(key);
      await published(request);
      expect(checks, 2);
      expect(sent, hasLength(1));
    });

    test('跨站跳转保留防盗链头，查询参数与验证会话仅给原站', () async {
      await open();
      reply = (r) {
        if (r.uri.path == '/video.mp4') {
          r.response.statusCode = 302;
          r.response.headers.set('location', 'https://edge.example.org/file');
        } else {
          r.response.write(_mp4Start + _mp4End);
        }
      };
      await download(
        AnimeDownloadRequest(
          id: identity(),
          url: media('video.mp4'),
          kind: AnimeDownloadKind.mp4,
          headers: const {
            'Referer': 'https://media.example.org/?signed=example',
            'Origin': 'https://source.example.org',
            'Cookie': 'session=example',
            'User-Agent': 'Sample',
          },
        ),
      );
      expect(sent, hasLength(2));
      expect(sent.first.headers['referer'], 'https://media.example.org/?signed=example');
      expect(sent.last.headers['referer'], 'https://media.example.org/');
      expect(sent.last.headers['origin'], 'https://source.example.org');
      expect(sent.last.headers['user-agent'], 'Sample');
      expect(sent.first.headers['cookie'], 'session=example');
      expect(sent.last.headers['cookie'], isNull);
    });

    test('拒绝重定向至私网主机', () async {
      await open();
      reply = (r) {
        r.response.statusCode = 307;
        r.response.headers.set('location', 'https://192.168.1.8:8443/clip');
      };
      await failed(movie(), AnimeDownloadError.restricted);
      expect(sent, hasLength(1));
    });

    test('禁止外部注入授权令牌和续传请求头', () {
      for (final name in ['Authorization', 'Range', 'If-Range']) {
        expect(
          () => AnimeDownloadRequest(
            id: identity(),
            url: media('video.mp4'),
            kind: AnimeDownloadKind.mp4,
            headers: {name: 'fake'},
          ),
          throwsArgumentError,
        );
      }
    });

    for (final levels in [3, 4]) {
      test('主清单嵌套 $levels 层按上限决定是否继续', () async {
        await open();
        var index = 0;
        reply = (r) {
          if (!r.uri.path.endsWith('.m3u8')) {
            r.response.write('segment');
            return;
          }
          index++;
          r.response.write(
            index <= levels
                ? '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\n$index.m3u8\n'
                : _offlineVod,
          );
        };
        if (levels == 3) {
          await download(vod());
          expect(paths(), contains('/b.ts'));
        } else {
          await failed(vod(), AnimeDownloadError.invalidMedia);
          expect(paths(), hasLength(4));
        }
        expect(index, 4);
      });
    }

    test('集并发限制为 2，置顶的等待项在下个空位运行', () async {
      await open();
      final gate = hold();
      reply = (r) async {
        await gate.future;
        r.response.write(_mp4Start + _mp4End);
      };
      for (var i = 0; i < 4; i++) {
        await queue.enqueue(
          movie(
            id: identity(episode: 'e$i'),
            path: '$i.mp4',
          ),
        );
      }
      await _waitDownload(() => sent.length >= 2);
      await queue.prioritize(identity(episode: 'e3').taskKey);
      expect(paths(), unorderedEquals(['/0.mp4', '/1.mp4']));
      // 只释放首集，保证仅一个空位可用。
      await queue.cancel(identity(episode: 'e0').taskKey);
      await _waitDownload(() => sent.length >= 3);
      expect(paths().last, '/3.mp4');
      gate.complete();
      await idle();
      expect(paths().last, '/2.mp4');
      expect(queue.tasks, hasLength(3));
    });

    test('分片同时传输最多三份，未完成前不发布', () async {
      await open();
      final gate = hold();
      var pending = 0, peak = 0;
      reply = (r) async {
        if (r.uri.path == '/index.m3u8') {
          r.response.write(
            '#EXTM3U\n${List.generate(6, (i) => '#EXTINF:1,\n$i.ts\n').join()}#EXT-X-ENDLIST\n',
          );
          return;
        }
        pending++;
        if (pending > peak) peak = pending;
        await gate.future;
        pending--;
        r.response.write('segment');
      };
      final req = vod();
      await queue.enqueue(req);
      await _waitDownload(() => pending >= 3);
      expect(await store.readable(req.id.taskKey), isNull);
      gate.complete();
      await published(req);
      expect(peak, 3);
      expect(sent, hasLength(7));
    });

    test('并发值越界即报错，不建立任何连接', () {
      final local = AnimeOfflineStore(root);
      final client = _DownloadClient(server.port, sent);
      addTearDown(client.close);
      for (final (episodes, segments) in [(0, 3), (6, 3), (2, 0), (2, 9)]) {
        expect(
          () => AnimeDownloadQueue(
            store: local,
            client: client,
            onBeforeRequest: () => true,
            episodeConcurrency: episodes,
            segmentConcurrency: segments,
          ),
          throwsRangeError,
        );
      }
      expect(sent, isEmpty);
    });

    for (final changed in [false, true]) {
      test('分片暂停后${changed ? '清单已变，重取先前片段' : '仅补齐缺失片段'}', () async {
        await open(segments: 1);
        final req = vod();
        final gate = hold();
        var resumed = false;
        reply = (r) async {
          if (r.uri.path == '/index.m3u8') {
            r.response.write(
              resumed && changed
                  ? _offlineVod.replaceFirst('a.ts', 'new.ts')
                  : _offlineVod,
            );
          } else {
            if (!resumed && r.uri.path == '/b.ts') await gate.future;
            r.response.write(r.uri.path);
          }
        };
        await queue.enqueue(req);
        await _waitDownload(() => paths().contains('/b.ts'));
        await queue.pause(req.id.taskKey).timeout(_downloadDeadline);
        expect(queue.task(req.id.taskKey)!.status, AnimeDownloadStatus.paused);
        expect(await store.readable(req.id.taskKey), isNull);
        resumed = true;
        gate.complete();
        await queue.resume(req.id.taskKey);
        final dir = await published(req);
        expect(paths().where((p) => p == '/a.ts'), hasLength(1));
        expect(paths().where((p) => p == '/b.ts'), hasLength(2));
        expect(read(dir, 'seg_0.ts'), changed ? '/new.ts' : '/a.ts');
        expect(read(dir, 'seg_1.ts'), '/b.ts');
      });
    }

    for (final damage in ['缺片', '等长篡改', '加长篡改']) {
      test('同进程暂停后已完成分片$damage，继续时重取并校正配额', () async {
        await open(segments: 1);
        final request = vod();
        final gate = hold();
        var resumed = false;
        reply = (r) async {
          if (r.uri.path == '/index.m3u8') {
            r.response.write(_offlineVod);
          } else if (r.uri.path == '/b.ts' && !resumed) {
            await gate.future;
            r.response.write('/b.ts');
          } else {
            r.response.write(r.uri.path);
          }
        };
        await queue.enqueue(request);
        await _waitDownload(() => paths().contains('/b.ts'));
        await queue.pause(request.id.taskKey).timeout(_downloadDeadline);
        final staging = Directory(
          '${root.path}/downloads/.staging/${request.id.taskKey}',
        );
        final staged = staging
            .listSync(followLinks: false)
            .whereType<File>()
            .firstWhere((file) => file.path.contains('seg_0.ts.'));
        final originalLength = staged.lengthSync();
        if (damage == '缺片') {
          staged.deleteSync();
        } else {
          final length = originalLength + (damage == '加长篡改' ? 1 : 0);
          staged.writeAsBytesSync(List<int>.filled(length, 0x58));
        }
        resumed = true;
        gate.complete();
        await queue.resume(request.id.taskKey);
        final directory = await published(request);
        expect(paths().where((path) => path == '/a.ts'), hasLength(2));
        expect(read(directory, 'seg_0.ts'), '/a.ts');
        expect(
          store.usedBytes,
          directory.listSync().whereType<File>().fold<int>(
            0,
            (total, file) => total + file.lengthSync(),
          ),
        );
      });
    }

    test('下载字幕和弹幕时所有附件同样检查联网许可', () async {
      var calls = 0;
      await open(
        before: () {
          calls++;
          return true;
        },
      );
      const subtitles = '1\n00:00:01,000 --> 00:00:02,000\n字幕测试\n';
      const comments = '[{"time":1,"text":"弹幕测试"}]';
      reply = (r) => r.response.add(
        utf8.encode(switch (r.uri.path) {
          '/danmaku' => comments,
          '/subtitle' => subtitles,
          _ => _mp4Start + _mp4End,
        }),
      );
      final dir = await download(movie(extras: true));
      expect(calls, 5); // 三次请求，两次附件落盘前复核。
      expect(jsonDecode(read(dir, 'danmaku.json')), jsonDecode(comments));
      expect(read(dir, 'subtitle.srt'), subtitles);
      expect(read(dir, 'meta.json'), isNot(contains('secret')));
    });

    test('字幕请求失败仍可播放主视频和已经成功的弹幕', () async {
      await open();
      reply = (r) {
        if (r.uri.path == '/subtitle') {
          r.response.statusCode = 503;
        } else {
          r.response.write(
            r.uri.path == '/danmaku' ? '[]' : _mp4Start + _mp4End,
          );
        }
      };
      final req = movie(extras: true);
      final folder = await download(req);
      expect(read(folder, 'video.mp4'), _mp4Start + _mp4End);
      expect(read(folder, 'danmaku.json'), '[]');
      expect(File('${folder.path}/subtitle.srt').existsSync(), isFalse);
      expect(queue.tasks.single.sidecarStatus, {
        AnimeSidecarKind.danmaku: AnimeSidecarStatus.completed,
        AnimeSidecarKind.subtitle: AnimeSidecarStatus.failed,
      });
      final publication = await store.publication(req.id.taskKey);
      const subtitle = '1\n00:00:01,000 --> 00:00:02,000\nhello\n';
      reply = (r) => r.response.write(subtitle);
      await queue.retrySidecars(req.id.taskKey, kind: AnimeSidecarKind.subtitle);
      await published(req);
      expect(publication!.isCurrent(), isTrue);
      expect(read(folder, 'subtitle.srt'), subtitle);
      expect(paths(), ['/video.mp4', '/danmaku', '/subtitle', '/subtitle']);
      expect(queue.tasks.single.sidecarStatus.values, everyElement(AnimeSidecarStatus.completed));
      expect(read(folder, 'meta.json'), isNot(contains('secret')));
      expect(store.usedBytes, folder.listSync().whereType<File>().fold<int>(0, (sum, file) => sum + file.lengthSync()));
      await queue.deleteEpisode(req.id.taskKey);
      expect(queue.tasks, isEmpty);
      expect(store.usedBytes, 0);
    });

    test('中断附件下载后恢复失败状态，不自动发请求，补授权只重试选中的附件', () async {
      await open();
      final req = movie(extras: true);
      final key = req.id.taskKey;
      final gate = hold();
      reply = (r) async {
        if (r.uri.path == '/danmaku') await gate.future;
        r.response.write(_mp4Start + _mp4End);
      };
      await queue.enqueue(req);
      await _waitDownload(() => paths().contains('/danmaku'));
      expect(queue.task(key)!.status, AnimeDownloadStatus.completed);
      expect(await store.readable(key), isNotNull);
      await queue.close().timeout(_downloadDeadline);
      gate.complete();
      await open();
      expect(paths(), ['/video.mp4', '/danmaku']);
      expect(queue.task(key)!.needsSource, isTrue);
      expect(queue.task(key)!.sidecarStatus, {
        AnimeSidecarKind.danmaku: AnimeSidecarStatus.failed,
        AnimeSidecarKind.subtitle: AnimeSidecarStatus.failed,
      });
      await expectLater(queue.retrySidecars(key), throwsArgumentError);
      await expectLater(
        queue.retrySidecars(key, request: req, expectedId: req.id),
        throwsStateError,
      );
      await expectLater(
        queue.retrySidecars(key, request: movie()),
        throwsStateError,
      );
      await expectLater(
        queue.retrySidecars(key, request: movie(id: identity(road: 'alt'), extras: true)),
        throwsArgumentError,
      );
      reply = (r) => r.response.write('[]');
      await queue.retrySidecars(key, kind: AnimeSidecarKind.danmaku, request: req);
      final folder = await published(req);
      expect(paths(), ['/video.mp4', '/danmaku', '/danmaku']);
      expect(queue.task(key)!.sidecarStatus, {
        AnimeSidecarKind.danmaku: AnimeSidecarStatus.completed,
        AnimeSidecarKind.subtitle: AnimeSidecarStatus.failed,
      });
      // 模拟两次改名之间进程退出，清单已有摘要，附件仍未就位。
      await queue.close();
      await File('${folder.path}/danmaku.json').delete();
      await open();
      expect(await store.readable(key), isNotNull);
      expect(queue.task(key)!.sidecarStatus.values, everyElement(AnimeSidecarStatus.failed));
      await queue.retrySidecars(key, kind: AnimeSidecarKind.danmaku, request: req);
      await published(req);
      expect(read(folder, 'danmaku.json'), '[]');
    });

    test('附件超额和无效地址均不影响 HLS 主清单，失败重试不重取分片', () async {
      await open(quota: 3 << 10);
      final req = AnimeDownloadRequest(
        id: identity(),
        url: media('index.m3u8'),
        kind: AnimeDownloadKind.hls,
        danmaku: Uri.https('127.0.0.1', '/comments'),
        subtitle: media('subtitle'),
      );
      const subtitle = '1\n00:00:01,000 --> 00:00:02,000\nhello\n';
      reply = (r) => r.response.write(switch (r.uri.path) {
        '/index.m3u8' => _offlineVod,
        '/subtitle' => subtitle + ' ' * 4096,
        _ => r.uri.path,
      });
      final folder = await download(req);
      expect(read(folder, 'seg_1.ts'), '/b.ts');
      expect(paths(), isNot(contains('/comments')));
      expect(queue.tasks.single.sidecarStatus.values, everyElement(AnimeSidecarStatus.failed));
      expect(store.usedBytes, lessThanOrEqualTo(store.quotaBytes));
      final count = sent.length;
      reply = (r) => r.response.write(subtitle);
      await queue.retrySidecars(req.id.taskKey, kind: AnimeSidecarKind.subtitle);
      await published(req);
      expect(paths().skip(count), ['/subtitle']);
      expect(read(folder, 'subtitle.srt'), subtitle);
    });

    Future<AnimeDownloadRequest> interrupt({
      String? tag = '"one"',
      String start = _mp4Start,
    }) async {
      final req = movie();
      final gate = hold();
      reply = (r) async {
        if (tag != null) r.response.headers.set('etag', tag);
        r.response
          ..contentLength = 20
          ..bufferOutput = false
          ..write(start);
        await r.response.flush();
        await gate.future;
        r.response.write('x' * (20 - start.length));
      };
      await queue.enqueue(req);
      await _waitDownload(
        () => queue.task(req.id.taskKey)?.receivedBytes == start.length,
      );
      await queue.pause(req.id.taskKey).timeout(_downloadDeadline);
      gate.complete();
      expect(await store.readable(req.id.taskKey), isNull);
      expect(queue.task(req.id.taskKey)!.status, AnimeDownloadStatus.paused);
      return req;
    }

    void partial({
      String range = 'bytes 12-19/20',
      String? tag = '"one"',
      String body = _mp4End,
    }) {
      reply = (r) {
        r.response.statusCode = 206;
        r.response.headers.set('content-range', range);
        if (tag != null) r.response.headers.set('etag', tag);
        r.response.write(body);
      };
    }

    test('MP4 断点跨重启恢复，精确校验 Range 和 If-Range', () async {
      await open();
      final req = await interrupt();
      expect(queue.tasks.single.totalBytes, 20);
      expect(queue.tasks.single.receivedBytes, _mp4Start.length);
      await queue.close();
      await open();
      expect(queue.tasks.single.status, AnimeDownloadStatus.paused);
      expect(sent, hasLength(1));
      partial();
      final prefix = queue.changes.firstWhere(
        (task) => task.totalBytes == 20 && task.receivedBytes == _mp4Start.length,
      );
      await queue.resume(req.id.taskKey, request: req);
      final folder = await published(req);
      expect((await prefix.timeout(_downloadDeadline)).status, AnimeDownloadStatus.running);
      expect(queue.tasks.single.receivedBytes, 20);
      expect(queue.tasks.single.totalBytes, 20);
      expect(queue.tasks.single.totalSegments, isNull);
      expect(sent, hasLength(2));
      expect(sent.last.headers['range'], 'bytes=12-');
      expect(sent.last.headers['if-range'], '"one"');
      expect(read(folder, 'video.mp4'), _mp4Start + _mp4End);
    });

    test('MP4 断点请求返回 200 时重写文件，不拼接旧版前缀', () async {
      await open();
      final req = await interrupt();
      const full = '${_mp4Start}abcdefgh';
      reply = (r) {
        r.response.headers.set('etag', '"two"');
        r.response.write(full);
      };
      await queue.resume(req.id.taskKey);
      final folder = await published(req);
      expect(sent.last.headers['range'], 'bytes=12-');
      expect(read(folder, 'video.mp4'), full);
      expect(queue.tasks.single.receivedBytes, full.length);
    });

    test('同进程暂停后篡改 MP4 暂存正文，继续时放弃 Range 并重取正确视频', () async {
      await open();
      final request = await interrupt();
      final staging = Directory(
        '${root.path}/downloads/.staging/${request.id.taskKey}',
      );
      final part = staging
          .listSync(followLinks: false)
          .whereType<File>()
          .firstWhere((file) => file.path.endsWith('.part'));
      final length = part.lengthSync();
      part.writeAsBytesSync(List<int>.filled(length, 0x58));
      reply = (r) {
        if (r.headers.value('range') != null) {
          r.response.statusCode = 412;
          return;
        }
        r.response.headers.set('etag', '"one"');
        r.response.write(_mp4Start + _mp4End);
      };
      await queue.resume(request.id.taskKey);
      final directory = await published(request);
      expect(sent.last.headers['range'], isNull);
      expect(sent.last.headers['if-range'], isNull);
      expect(read(directory, 'video.mp4'), _mp4Start + _mp4End);
    });

    test('恢复时拒绝跨线路请求，同线路地址改变也不沿用旧验证器', () async {
      await open();
      final req = await interrupt();
      await expectLater(
        queue.resume(
          req.id.taskKey,
          request: movie(id: identity(road: 'alt')),
        ),
        throwsArgumentError,
      );
      expect(sent, hasLength(1));
      final next = movie(path: 'next.mp4');
      reply = (r) => r.response.write(_mp4Start + _mp4End);
      await queue.resume(req.id.taskKey, request: next);
      await published(next);
      expect(paths(), ['/video.mp4', '/next.mp4']);
      expect(sent.last.headers['if-range'], isNull);
      expect(sent.last.headers['range'], isNull);
    });

    test('断点请求重定向至新地址时不转发原始 Range 和 If-Range', () async {
      await open();
      final req = await interrupt();
      reply = (r) {
        if (r.uri.path == '/video.mp4') {
          r.response.statusCode = 302;
          r.response.headers.set('location', '/changed.mp4');
        } else {
          r.response.write(_mp4Start + _mp4End);
        }
      };
      await queue.resume(req.id.taskKey);
      await published(req);
      expect(sent, hasLength(3));
      expect(sent[1].headers['if-range'], '"one"');
      expect(sent.last.headers['range'], isNull);
      expect(sent.last.headers['if-range'], isNull);
    });

    test('206 总长度变小，即使本次响应自洽也不发布截断文件', () async {
      await open();
      final req = await interrupt();
      await queue.close();
      await open();
      partial(range: 'bytes 12-17/18', body: '123456');
      await queue.resume(req.id.taskKey, request: req);
      await idle();
      expect(queue.tasks.single.error, AnimeDownloadError.invalidMedia);
      expect(await store.readable(req.id.taskKey), isNull);
    });

    test('伪装 MP4 的清单头跨越续传断点也拒绝发布', () async {
      await open();
      final req = await interrupt(start: '#EXT');
      partial(range: 'bytes 4-19/20', body: 'M3U\n123456789012');
      await queue.resume(req.id.taskKey);
      await idle();
      expect(queue.tasks.single.error, AnimeDownloadError.invalidMedia);
      expect(await store.readable(req.id.taskKey), isNull);
    });

    for (final tag in ['W/"one"', null]) {
      test('MP4 缺少强 ETag ($tag) 时无条件重新请求', () async {
        await open();
        final req = await interrupt(tag: tag);
        reply = (r) => r.response.write(_mp4Start + _mp4End);
        await queue.resume(req.id.taskKey);
        final folder = await published(req);
        expect(sent.last.headers['range'], isNull);
        expect(sent.last.headers['if-range'], isNull);
        expect(read(folder, 'video.mp4'), _mp4Start + _mp4End);
      });
    }

    for (final (range, tag) in [
      ('bytes 11-19/20', '"one"'),
      ('bytes 12-20/20', '"one"'),
      ('bytes 12-19/21', '"one"'),
      ('bytes 12-19/*', '"one"'),
      ('bytes 12-19/20', '"two"'),
      ('bytes 12-19/20', null),
    ]) {
      test('206 错误范围或验证器拒绝发布 ($range, $tag)', () async {
        await open();
        final req = await interrupt();
        partial(range: range, tag: tag);
        await queue.resume(req.id.taskKey);
        await idle();
        final task = queue.task(req.id.taskKey)!;
        expect(task.status, AnimeDownloadStatus.failed);
        expect(task.error, AnimeDownloadError.invalidMedia);
        expect(sent.last.headers['if-range'], '"one"');
        expect(await store.readable(req.id.taskKey), isNull);
      });
    }

    test('首次请求收到未请求的 206 拒绝发布部分视频', () async {
      await open();
      partial();
      await failed(movie(), AnimeDownloadError.invalidMedia);
      expect(sent.single.headers['range'], isNull);
    });

    test('无后缀的 Range 媒体按文件头区分 MP4 和其它资源', () async {
      await open();
      final directory = await download(movie(path: 'movie'));
      expect(read(directory, 'video.mp4'), _mp4Start + _mp4End);
      reply = (r) => r.response.write('wOFFexample');
      await failed(movie(path: 'font', id: identity(episode: 'e2')), AnimeDownloadError.invalidMedia);
    });

    for (final spaces in [0, 62, 64]) {
      test('标成 MP4 的播放清单不交给离线播放器，前导空格 $spaces 个', () async {
        await open();
        reply = (r) {
          r.response.headers.set('content-type', 'video/mp4');
          r.response.write(' ' * spaces + _offlineVod);
        };
        await failed(movie(), AnimeDownloadError.invalidMedia);
      });
    }

    test('取消时收回在途下载、丢弃暂存并允许重新入队', () async {
      await open();
      final gate = hold();
      reply = (r) async {
        await gate.future;
        r.response.write(_mp4Start + _mp4End);
      };
      final req = movie();
      await queue.enqueue(req);
      await _waitDownload(() => sent.isNotEmpty);
      await queue.cancel(req.id.taskKey).timeout(_downloadDeadline);
      expect(queue.tasks, isEmpty);
      expect(store.usedBytes, 0);
      gate.complete();
      await download(req);
      expect(sent, hasLength(2));
    });

    test('主视频允许动态路径，签名扩展的路径限制仍约束附件重定向', () async {
      await open();
      reply = (r) {
        if (r.uri.path == '/private/video.mp4') {
          r.response.write(_mp4Start + _mp4End);
        } else {
          r.response.statusCode = 302;
          r.response.headers.set('location', '/private/video.mp4');
        }
      };
      await download(
        AnimeDownloadRequest(
          id: identity(),
          url: media('public/video.mp4'),
          kind: AnimeDownloadKind.mp4,
          subtitle: media('public/subtitle'),
          allowTarget: (uri) => uri.path.startsWith('/public/'),
        ),
      );
      expect(paths(), ['/public/video.mp4', '/private/video.mp4', '/public/subtitle']);
      expect(queue.tasks.single.sidecarStatus[AnimeSidecarKind.subtitle], AnimeSidecarStatus.failed);
    });

    test('长视频传输中扩展停用，后续块不能继续写入或交付成品', () async {
      await open();
      final gate = hold();
      var enabled = true;
      reply = (r) async {
        r.response
          ..bufferOutput = false
          ..write(_mp4Start);
        await r.response.flush();
        await gate.future;
        r.response.write(_mp4End);
      };
      final request = AnimeDownloadRequest(
        id: identity(),
        url: media('video.mp4'),
        kind: AnimeDownloadKind.mp4,
        authorized: () => enabled,
      );
      await queue.enqueue(request);
      await _waitDownload(
        () => queue.tasks.single.receivedBytes == _mp4Start.length,
      );
      enabled = false;
      gate.complete();
      await idle();
      final failed = queue.tasks.single;
      expect(failed.error, AnimeDownloadError.restricted);
      expect(failed.needsSource, isTrue);
      expect(failed.receivedBytes, _mp4Start.length);
      expect(await store.readable(failed.taskKey), isNull);
    });

    test('撤回下载许可时暂停活跃与排队任务，清空在途请求后不再调度', () async {
      await open(episodes: 1);
      final gate = hold();
      reply = (r) async {
        await gate.future;
        r.response.write(_mp4Start + _mp4End);
      };
      await queue.enqueue(movie());
      await queue.enqueue(movie(id: identity(episode: 'e2')));
      await _waitDownload(() => sent.isNotEmpty);
      await queue.pauseAll().timeout(_downloadDeadline);
      gate.complete();
      await idle();
      expect(queue.tasks, hasLength(2));
      expect(
        queue.tasks.map((task) => task.status),
        everyElement(AnimeDownloadStatus.paused),
      );
      expect(sent, hasLength(1));
      await queue.resumeAll(current: () => false);
      await idle();
      expect(queue.tasks.map((task) => task.status), everyElement(AnimeDownloadStatus.paused));
      expect(sent, hasLength(1));
      await queue.resumeAll();
      await idle();
      expect(queue.tasks.map((task) => task.status), everyElement(AnimeDownloadStatus.completed));
      expect(sent, hasLength(3));
    });

    for (final cancel in [false, true]) {
      test('导出占用同集读锁期间允许其他集继续下载，附件${cancel ? '可取消' : '待导出结束再发布'}', () async {
        await open();
        final response = hold(), exporting = hold(), release = hold();
        final req = AnimeDownloadRequest(
          id: identity(),
          url: media('video.mp4'),
          kind: AnimeDownloadKind.mp4,
          subtitle: media('subtitle'),
        );
        final key = req.id.taskKey;
        reply = (r) async {
          if (r.uri.path == '/subtitle') {
            await response.future;
            r.response.write('1\n00:00:01,000 --> 00:00:02,000\nhello\n');
          } else {
            r.response.write(_mp4Start + _mp4End);
          }
        };
        await queue.enqueue(req);
        await _waitDownload(() => paths().contains('/subtitle'));
        final export = store.readForExport(key, AnimeExportKind.mp4, (file) async {
          exporting.complete();
          await release.future;
          return true;
        });
        await exporting.future.timeout(_downloadDeadline);
        response.complete();
        final other = movie(id: identity(episode: 'e2'));
        await queue.enqueue(other).timeout(_downloadDeadline);
        await _waitDownload(() => queue.task(other.id.taskKey)?.status == AnimeDownloadStatus.completed);
        expect(queue.task(key)!.sidecarStatus[AnimeSidecarKind.subtitle], AnimeSidecarStatus.pending);
        if (cancel) await queue.pause(key).timeout(_downloadDeadline);
        release.complete();
        expect(await export, isTrue);
        final dir = await published(req);
        expect(File('${dir.path}/subtitle.srt').existsSync(), !cancel);
        expect(queue.task(key)!.sidecarStatus[AnimeSidecarKind.subtitle],
            cancel ? AnimeSidecarStatus.failed : AnimeSidecarStatus.completed);
      });
    }

    test('下载中关闭弹幕立即撤回在途请求，不等待慢请求也不取消字幕', () async {
      await open();
      final req = movie(extras: true);
      final gate = hold();
      reply = (r) async {
        if (r.uri.path == '/danmaku') await gate.future;
        r.response.write(switch (r.uri.path) {
          '/danmaku' => '[]',
          '/subtitle' => '1\n00:00:01,000 --> 00:00:02,000\nhello\n',
          _ => _mp4Start + _mp4End,
        });
      };
      await queue.enqueue(req);
      await _waitDownload(() => paths().contains('/danmaku'));
      queue.cancelDanmaku();
      final folder = await published(req);
      gate.complete();
      expect(File('${folder.path}/danmaku.json').existsSync(), isFalse);
      expect(queue.tasks.single.sidecarStatus, {
        AnimeSidecarKind.danmaku: AnimeSidecarStatus.failed,
        AnimeSidecarKind.subtitle: AnimeSidecarStatus.completed,
      });
    });

    test('字幕 200 前撤回下载许可，拒绝迟到字幕，不影响已完成的弹幕和视频', () async {
      var allowed = true;
      await open(before: () => allowed);
      reply = (r) {
        if (r.uri.path == '/subtitle') allowed = false;
        r.response.write(switch (r.uri.path) {
          '/danmaku' => '[]',
          '/subtitle' => '1\n00:00:01,000 --> 00:00:02,000\nhello\n',
          _ => _mp4Start + _mp4End,
        });
      };
      final folder = await download(movie(extras: true));
      expect(File('${folder.path}/subtitle.srt').existsSync(), isFalse);
      expect(queue.tasks.single.sidecarStatus, {
        AnimeSidecarKind.danmaku: AnimeSidecarStatus.completed,
        AnimeSidecarKind.subtitle: AnimeSidecarStatus.failed,
      });
    });

    test('弹幕返回 200 前撤权，迟到响应不落盘，字幕仍可用', () async {
      var allowed = true;
      await open(beforeDanmaku: () => allowed);
      reply = (r) {
        if (r.uri.path == '/danmaku') allowed = false;
        r.response.write(switch (r.uri.path) {
          '/danmaku' => '[]',
          '/subtitle' => '1\n00:00:01,000 --> 00:00:02,000\nhello\n',
          _ => _mp4Start + _mp4End,
        });
      };
      final folder = await download(movie(extras: true));
      expect(File('${folder.path}/danmaku.json').existsSync(), isFalse);
      expect(queue.tasks.single.sidecarStatus, {
        AnimeSidecarKind.danmaku: AnimeSidecarStatus.failed,
        AnimeSidecarKind.subtitle: AnimeSidecarStatus.completed,
      });
    });

    for (final damage in ['等长替换', '截断', '符号链接', '缺失', '附件清单损坏', '未登记残留']) {
      test('字幕$damage后只剔除损坏附件，清理不删除正常主片，允许单独补齐', () async {
        await open();
        const subtitle = '1\n00:00:01,000 --> 00:00:02,000\nhello\n';
        reply = (r) => r.response.write(switch (r.uri.path) {
          '/danmaku' => '[]',
          '/subtitle' => subtitle,
          _ => _mp4Start + _mp4End,
        });
        final req = movie(extras: true);
        final key = req.id.taskKey;
        final folder = await download(req);
        final path = File('${folder.path}/subtitle.srt');
        final outside = File('${root.path}/outside')..writeAsStringSync('demo');
        switch (damage) {
          case '等长替换':
            await path.writeAsString('x' * subtitle.length);
          case '截断':
            await path.writeAsString('x');
          case '符号链接':
            await path.delete();
            await Link(path.path).create(outside.path);
          case '缺失':
            await path.delete();
          case '附件清单损坏':
          case '未登记残留':
            final meta = jsonDecode(read(folder, 'meta.json')) as Map<String, dynamic>;
            final files = meta['files'] as Map<String, dynamic>;
            if (damage == '附件清单损坏') {
              files['subtitle.srt'] = [0, 'bad'];
            } else {
              files.remove('subtitle.srt');
            }
            await File('${folder.path}/meta.json').writeAsString(jsonEncode(meta));
        }
        expect(await store.readable(key), isNotNull);
        expect(await queue.listCorruptArtifacts(), isEmpty);
        expect(await queue.cleanCorruptArtifacts(), 0);
        expect(await outside.readAsString(), 'demo');
        expect(read(folder, 'video.mp4'), _mp4Start + _mp4End);
        expect(read(folder, 'danmaku.json'), '[]');
        expect(await path.exists(), isFalse);
        expect(queue.tasks.single.sidecarStatus[AnimeSidecarKind.subtitle], AnimeSidecarStatus.failed);
        await queue.retrySidecars(key, kind: AnimeSidecarKind.subtitle, request: req);
        await published(req);
        expect(read(folder, 'subtitle.srt'), subtitle);
        expect(paths(), ['/video.mp4', '/danmaku', '/subtitle', '/subtitle']);
        expect(store.usedBytes, folder.listSync().whereType<File>().fold<int>(0, (sum, file) => sum + file.lengthSync()));
      });
    }

    test('附件重定向前撤回弹幕权限，仅阻止后续弹幕请求和发布', () async {
      var allowed = true;
      await open(beforeDanmaku: () => allowed);
      reply = (r) {
        if (r.uri.path == '/danmaku') {
          allowed = false;
          r.response.statusCode = 302;
          r.response.headers.set('location', '/comments');
        } else if (r.uri.path == '/subtitle') {
          r.response.write('1\n00:00:01,000 --> 00:00:02,000\nhello\n');
        } else {
          r.response.write(_mp4Start + _mp4End);
        }
      };
      final folder = await download(movie(extras: true));
      expect(File('${folder.path}/danmaku.json').existsSync(), isFalse);
      expect(queue.tasks.single.sidecarStatus, {
        AnimeSidecarKind.danmaku: AnimeSidecarStatus.failed,
        AnimeSidecarKind.subtitle: AnimeSidecarStatus.completed,
      });
      expect(paths(), ['/video.mp4', '/danmaku', '/subtitle']);
    });

    test('弹弹play 用映射编号签名取回并发布可供播放器解析的本地缓存', () async {
      final danDan = AnimeDanDanClient(
        appId: 'demo',
        appSecret: 'test-only',
        client: _DownloadClient(server.port, sent),
      );
      addTearDown(danDan.close);
      var allowed = false;
      await open(danDan: danDan, beforeDanmaku: () => allowed);
      reply = (r) {
        if (r.uri.path == '/api/v2/comment/12') {
          r.response.add(
            utf8.encode('{"comments":[{"p":"2.5,5,255,[Gamer]","m":"离线"}]}'),
          );
        } else {
          r.response.write(_mp4Start + _mp4End);
        }
      };
      final request = AnimeDownloadRequest(
        id: identity(),
        url: media('video.mp4'),
        kind: AnimeDownloadKind.mp4,
        danDanEpisodeId: 12,
        chConvert: 1,
      );
      await download(request);
      expect(queue.tasks.single.sidecarStatus[AnimeSidecarKind.danmaku], AnimeSidecarStatus.failed);
      expect(paths(), ['/video.mp4']);
      allowed = true;
      await queue.retrySidecars(request.id.taskKey);
      final dir = await published(request);
      expect(paths(), ['/video.mp4', '/api/v2/comment/12']);
      expect(sent.last.url.queryParameters['chConvert'], '1');
      expect(sent.last.headers['x-signature'], isNotEmpty);
      final item = AnimeDanmakuParser.parseCache(read(dir, 'danmaku.json'))
          .single;
      expect(item.text, '离线');
      expect(item.timeSec, 2.5);
    });
  });
}
