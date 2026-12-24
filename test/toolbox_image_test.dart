import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;

import 'package:superxd/toolbox/toolbox_image.dart';
import 'package:superxd/toolbox/toolbox_models.dart';

// 百宝箱的小网络图（学习通头像、课程封面）：经请求内核取（超时、上限、逐跳检查公网地址），按显示大小解码（性能审查 P1-4、P2-8）。
void main() {
  final wide = Uint8List.fromList(img.encodePng(img.Image(width: 400, height: 200)..clear(img.ColorRgb8(90, 120, 160))));

  // 取一次：成功给解出来的图，失败给错误。
  Future<Object> load(ToolboxRemoteImage provider) {
    final done = Completer<Object>();
    final stream = provider.resolve(ImageConfiguration.empty);
    late final ImageStreamListener listener;
    listener = ImageStreamListener((info, _) {
      stream.removeListener(listener);
      done.complete(info);
    }, onError: (error, _) {
      stream.removeListener(listener);
      done.complete(error);
    });
    stream.addListener(listener);
    return done.future;
  }

  setUp(() => PaintingBinding.instance.imageCache.clear());

  test('动漫封面同尺寸失败后换备选，命中后复用，撤权后不再补发', () async {
    for (final revoke in [false, true]) {
      var allowed = true;
      final paths = <String>[];
      final provider = ToolboxRemoteImage(
        'https://poster.example.test/medium',
        fallbackUrl: 'https://poster.example.test/large',
        module: 'Anime',
        side: 48,
        publicOnly: true,
        canRequest: () => allowed,
        client: () => MockClient((request) async {
          paths.add(request.url.path);
          if (request.url.path == '/medium') {
            allowed = !revoke;
            return http.Response('', 404);
          }
          return http.Response.bytes(wide, 200);
        }),
      );
      final result = await load(provider);
      if (revoke) {
        expect(result, isA<FormatException>());
        expect(paths, ['/medium']);
      } else {
        (result as ImageInfo).dispose();
        (await load(provider) as ImageInfo).dispose();
        expect(paths, ['/medium', '/large']);
      }
    }
  });

  group('图片磁盘缓存', () {
    late Directory root;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('toolbox_images_');
      ToolboxRemoteImage.useDiskCacheForTesting(root);
    });

    tearDown(() async {
      ToolboxRemoteImage.useDiskCacheForTesting(null);
      if (await root.exists()) await root.delete(recursive: true);
    });

    Future<void> loadCover(String name, {String module = 'Anime', Future<void>? gate}) async {
      final image = await load(ToolboxRemoteImage(
        'https://poster.example.test/$name',
        module: module,
        side: 44,
        client: () => MockClient((_) async {
          await gate;
          return http.Response.bytes(wide, 200);
        }),
      ));
      (image as ImageInfo).dispose();
    }

    test('首次检查未超量，后续写入超过 128 MiB 仍回收到低水位', () async {
      final dir = await Directory('${root.path}/Anime').create();
      final old = File('${dir.path}/old.img');
      final handle = await old.open(mode: FileMode.write);
      await handle.truncate((128 << 20) - wide.length);
      await handle.close();
      await old.setLastModified(DateTime.utc(2020));
      await loadCover('first');
      expect(await ToolboxRemoteImage.diskCacheBytes('Anime'), 128 << 20);
      await loadCover('second');
      expect(await ToolboxRemoteImage.diskCacheBytes('Anime'), wide.length * 2);
      expect(await old.exists(), isFalse);
    });

    test('并发写入越过 1200 个文件，按总目录清理最旧文件，周期复查遗留临时文件', () async {
      final dir = await Directory('${root.path}/Anime').create();
      for (var i = 0; i < 1199; i++) {
        await File('${dir.path}/$i.img').writeAsBytes([1]);
      }
      await loadCover('start');
      expect(await ToolboxRemoteImage.diskCacheBytes('Anime'), 1199 + wide.length);
      await Future.wait([for (var i = 0; i < 4; i++) loadCover('extra$i', module: 'cinema')]);
      expect(await ToolboxRemoteImage.diskCacheBytes('cinema'), 4 * wide.length);
      expect(await dir.list().length, 899);
      final stale = await File('${dir.path}/old.tmp').writeAsBytes([1]);
      for (var i = 0; i < 32; i++) {
        await loadCover('period$i');
      }
      await ToolboxRemoteImage.diskCacheBytes('Anime');
      expect(await stale.exists(), isFalse);
    });

    test('允许 HTTP 的跳转图片不能由仅 HTTPS 的请求从内存或磁盘复用', () async {
      final calls = <String>[];
      ToolboxRemoteImage provider({required bool allowHttp}) => ToolboxRemoteImage(
        'https://poster.example.test/redirect',
        module: 'cinema',
        side: 44,
        allowHttp: allowHttp,
        client: () => MockClient((request) async {
          calls.add(request.url.scheme);
          if (request.url.scheme == 'https') {
            return http.Response('', 302, headers: {'location': 'http://cdn.example.test:8080/cover.png'}, isRedirect: true);
          }
          return http.Response.bytes(wide, 200);
        }),
      );
      (await load(provider(allowHttp: true)) as ImageInfo).dispose();
      expect(await ToolboxRemoteImage.diskCacheBytes('cinema'), wide.length);
      expect(await load(provider(allowHttp: false)), isA<ToolboxException>());
      expect(calls, ['https', 'http', 'https']);
    });

    test('动漫统计和清理不碰普通影院，清理前发起的请求不会回填旧缓存', () async {
      await loadCover('anime');
      await loadCover('cinema', module: 'cinema');
      expect(await ToolboxRemoteImage.diskCacheBytes('Anime'), wide.length);
      final gate = Completer<void>();
      final pending = loadCover('late', gate: gate.future);
      await ToolboxRemoteImage.clearDiskCache('Anime');
      gate.complete();
      await pending;
      expect(await ToolboxRemoteImage.diskCacheBytes('Anime'), 0);
      expect(await ToolboxRemoteImage.diskCacheBytes('cinema'), wide.length);
    });
  });

  // 人工决策见 toolbox_image.dart 的 ToolboxRemoteImage 与 ToolboxImageGate（11-21 总交接第 7.3、7.5 节）。
  test('没注入客户端时一个模块共用一份请求内核（跨图片复用连接），不同模块各一份', () {
    expect(identical(ToolboxRemoteImage.transportFor('cinema'), ToolboxRemoteImage.transportFor('cinema')), isTrue);
    expect(identical(ToolboxRemoteImage.transportFor('cinema'), ToolboxRemoteImage.transportFor('chaoxing_image')), isFalse);
  });

  testWidgets('同时最多取 concurrency 张，其余排队；视频打开或卡住时先等、放开了再取', (tester) async {
    // 在真实时间里建（在假时钟里建的已完成 future，后来才等它的会卡在假时钟的微任务里）。
    final gate = (await tester.runAsync(() async => Completer<void>()))!;
    var running = 0, most = 0, requests = 0;
    // 注入的客户端每张图取完都会关掉，所以每张各给一个。
    Future<http.Response> handler(http.Request request) async {
      requests++;
      running++;
      most = running > most ? running : most;
      await gate.future;
      running--;
      return http.Response.bytes(wide, 200);
    }

    final owner = Object();
    ToolboxImageGate.hold(owner);
    addTearDown(() => ToolboxImageGate.release(owner));
    // 在真实时间里发起（解码要真的异步），之后都在 runAsync 里等。
    final loads = (await tester.runAsync(() async => [for (var index = 0; index < ToolboxRemoteImage.concurrency + 4; index++) load(ToolboxRemoteImage('https://p.example.com/$index.png', module: 'cinema', side: 44, client: () => MockClient(handler)))]))!;
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    expect(requests, 0, reason: '播放在等，图先不取');
    ToolboxImageGate.release(owner);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    expect(most, ToolboxRemoteImage.concurrency);
    final results = await tester.runAsync(() {
      gate.complete();
      return Future.wait(loads);
    });
    expect(results!.whereType<ImageInfo>(), hasLength(ToolboxRemoteImage.concurrency + 4));
    expect(most, ToolboxRemoteImage.concurrency);
  });

  testWidgets('按铺满边长 side 的方块解码：短边就是 side 个像素，不按原图', (tester) async {
    final requests = <Uri>[];
    final client = MockClient((request) async {
      requests.add(request.url);
      return http.Response.bytes(wide, 200);
    });
    final result = await tester.runAsync(() => load(ToolboxRemoteImage('https://p.example.com/a.png', module: 'chaoxing_image', side: 66, client: () => client)));
    final info = result! as ImageInfo;
    expect((info.image.width, info.image.height), (132, 66));
    expect(requests.single.host, 'p.example.com');
    info.dispose();
  });

  testWidgets('公网图片传输独立复用，排队期间撤权不发首跳，首跳后撤权不跟随', (tester) async {
    final public = ToolboxRemoteImage.transportFor('Anime', publicOnly: true);
    expect(ToolboxRemoteImage.transportFor('Anime', publicOnly: true), same(public));
    expect(ToolboxRemoteImage.transportFor('Anime'), isNot(same(public)));
    await tester.runAsync(() async {
      final gate = Completer<void>();
      final full = Completer<void>();
      final requests = <String>[];
      var allowed = true;
      Future<http.Response> handler(http.Request request) async {
        requests.add(request.url.path);
        if (request.url.path == '/redirect') {
          allowed = false;
          return http.Response('', 302, headers: {'location': '/blocked'}, isRedirect: true);
        }
        if (requests.length == ToolboxRemoteImage.concurrency) full.complete();
        await gate.future;
        return http.Response('', 503);
      }
      Future<Object> start(String name) => load(ToolboxRemoteImage(
        'https://poster.example.test/$name', module: 'Anime', side: 44,
        publicOnly: true, canRequest: () => allowed, client: () => MockClient(handler),
      ));
      final running = [for (var i = 0; i < ToolboxRemoteImage.concurrency; i++) start('$i')];
      await full.future.timeout(const Duration(seconds: 3));
      final waiting = start('waiting');
      await Future<void>.delayed(Duration.zero);
      allowed = false;
      gate.complete();
      await Future.wait(running);
      expect(await waiting, isA<FormatException>());
      expect(requests, isNot(contains('/waiting')));
      allowed = true;
      requests.clear();
      expect(await start('redirect'), isA<FormatException>());
      expect(requests, ['/redirect']);
    });
  });

  test('按需接受 HTTP 首跳和备选图片，仍拒绝内网与带凭据的链接', () async {
    final paths = <String>[];
    Future<Object> fetch(String url, {String? fallback}) => load(ToolboxRemoteImage(
      url,
      module: 'cinema',
      side: 44,
      fallbackUrl: fallback,
      allowHttp: true,
      client: () => MockClient((request) async {
        paths.add(request.url.path);
        if (request.url.path == '/broken') return http.Response('', 404);
        if (request.url.path == '/redirect') {
          return http.Response('', 302, headers: {'location': 'http://127.0.0.1/image.png'}, isRedirect: true);
        }
        return http.Response.bytes(wide, 200);
      }),
    ));
    const base = 'http://poster.example.test:8080';
    (await fetch('$base/cover') as ImageInfo).dispose();
    (await fetch('$base/broken', fallback: '$base/other') as ImageInfo).dispose();
    for (final url in ['http://user@poster.example.test/a', 'http://192.168.1.2/b', '$base/redirect']) {
      expect(await fetch(url), isA<ToolboxException>());
    }
    expect(paths, ['/cover', '/broken', '/other', '/redirect']);
  });

  testWidgets('默认只认公网 https，明文、内网与跳到内网的都不取', (tester) async {
    var calls = 0;
    final client = MockClient((request) async {
      calls++;
      return http.Response('', 302, headers: {'location': 'https://192.168.1.2/b.png'}, isRedirect: true);
    });
    for (final url in ['http://p.example.com/a.png', 'https://10.0.0.1/a.png', 'https://localhost/a.png']) {
      final error = await tester.runAsync(() => load(ToolboxRemoteImage(url, module: 'chaoxing_image', side: 66, client: () => client)));
      expect(error, isNot(isA<ImageInfo>()), reason: url);
    }
    expect(calls, 0);
    final error = await tester.runAsync(() => load(ToolboxRemoteImage('https://p.example.com/redirect.png', module: 'chaoxing_image', side: 66, client: () => client)));
    expect(error, isNot(isA<ImageInfo>()));
    expect(calls, 1, reason: '跳到内网的那一跳不发');
  });

  testWidgets('跳到别的公网 https 照常取；失败的不留在缓存里，下次显示重新取', (tester) async {
    var calls = 0;
    final client = MockClient((request) async {
      calls++;
      if (request.url.path == '/old.png') return http.Response('', 302, headers: {'location': '/new.png'}, isRedirect: true);
      return calls < 3 ? http.Response('busy', 503) : http.Response.bytes(wide, 200);
    });
    final provider = ToolboxRemoteImage('https://p.example.com/old.png', module: 'chaoxing_image', side: 44, client: () => client);
    final failed = await tester.runAsync(() => load(provider));
    expect(failed, isNot(isA<ImageInfo>()));
    await tester.pump();
    final info = (await tester.runAsync(() => load(provider)))! as ImageInfo;
    expect(info.image.height, 44);
    expect(calls, 4, reason: '第一次跳一次拿到 503，第二次重新跳一次再取到');
    info.dispose();
  });

  testWidgets('超过上限的不收；一直不回的到时限放弃', (tester) async {
    expect(ToolboxRemoteImage.limit, 10 << 20);
    final huge = MockClient((request) async => http.Response.bytes(Uint8List(ToolboxRemoteImage.limit + 1), 200));
    final error = await tester.runAsync(() => load(ToolboxRemoteImage('https://p.example.com/huge.png', module: 'chaoxing_image', side: 44, client: () => huge)));
    expect(error, isNot(isA<ImageInfo>()));

    final stuck = MockClient((request) => Completer<http.Response>().future);
    Object? outcome;
    unawaited(load(ToolboxRemoteImage('https://p.example.com/stuck.png', module: 'chaoxing_image', side: 44, client: () => stuck)).then((value) => outcome = value));
    await tester.pump(ToolboxRemoteImage.timeout - const Duration(seconds: 1));
    expect(outcome, isNull);
    await tester.pump(const Duration(seconds: 2));
    expect(outcome, isA<TimeoutException>());
  });
}
