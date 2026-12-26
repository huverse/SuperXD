import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart' show getCrc32;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_reader_geometry.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/gateway/manga/manga_gateway_workspace.dart';
import 'package:superxd/local/manga_local_source.dart';
import 'package:superxd/local/manga_native_adapter.dart';
import 'package:superxd/local/manga_reader_codec.dart';
import 'package:superxd/local/manga_remote_vault.dart';
import 'package:superxd/local/manga_workspace.dart';
import 'package:superxd_manga_native/superxd_manga_native.dart';

import 'manga_native_image_support.dart';
import 'manga_test_plugin_support.dart';

const _native = MangaNativeBridge();
const _pixel = MangaReaderTileSpec(source: (x: 1, y: 1, width: 1, height: 1));
File _fixture(String name) => File('test/fixtures/manga_native/$name').absolute;

// mangaStrip 的绿、蓝通道分别沿行、列渐变。缩小后的边缘块只平均原图范围内的像素。
List<int> _stripPixel(int x, int y, int width, int height, int sample) {
  int average(int start, int end, int period) {
    final count = (end - start).clamp(1, sample);
    var total = 0;
    for (var i = 0; i < count; i++) {
      total += 2 * ((start + i) % period);
    }
    return (total * 128 / (255 * count)).round();
  }
  return [100, average(y, height, 64), average(x, width, 128), 128];
}

Matcher _fails(MangaNativeStatus status) =>
    throwsA(isA<MangaNativeException>().having((e) => e.status, 'status', status));

MangaRequest _request({
  Future<void>? cancel,
  int session = 1,
  int authorization = 1,
  Duration timeout = const Duration(seconds: 20),
}) => MangaRequest(
  requestId: 'reader',
  sessionGeneration: session,
  authorizationGeneration: authorization,
  purpose: MangaPurpose.read,
  userInitiated: true,
  timeout: timeout,
  cancel: cancel ?? Completer<void>().future,
);

// 真实工作 isolate 占位后再发起瓦片解码，省去猜测任务何时开始。
Future<void> _holdSlot(bool giant, SendPort ready) => MangaNativeImageService.run(_request(), (bridge) async {
  final release = ReceivePort();
  try {
    ready.send(release.sendPort);
    await release.first.timeout(const Duration(seconds: 10));
  } finally {
    release.close();
  }
}, giant: giant);

// 原生图像读取会先 close(fd) 再解码，故除文件描述符还要查未 munmap 的映射，包含已删除的副本。
// 只检查本测试的归档和缓存，排除 SQLite 连接与 Flutter 宿主自身常驻的资源。
void _checkNativeFiles(Directory temp) {
  if (!Platform.isLinux) return;
  final paths = ['${temp.path}/manga/local/', '${temp.path}/cache/'];
  for (final link in Directory('/proc/self/fd').listSync(followLinks: false).whereType<Link>()) {
    String target;
    try {
      target = link.targetSync();
    } on FileSystemException {
      if (link.existsSync()) rethrow;
      continue; // 列目录时自身的 fd 可能已关闭。
    }
    expect(paths.any(target.startsWith), isFalse, reason: '遗留原生文件句柄');
  }
  final mappings = File('/proc/self/maps').readAsStringSync();
  expect(paths.any(mappings.contains), isFalse, reason: '遗留文件映射');
}

const _container = '''<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles><rootfile full-path="OPS/book.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>''';

File _epub(
  Directory temp, {
  String container = _container,
  String html = '<html><body><img src="../img/10%20a.png"/></body></html>',
  bool emptySpine = false,
}) {
  final file = File('${temp.path}/book.epub');
  const refs = '<itemref idref="text"/><itemref idref="vector"/><itemref idref="jpg"/>';
  final opf =
      '''<package xmlns="http://www.idpf.org/2007/opf">
    <manifest>
      <item id="jpg" href="img/2.jpg" media-type="image/jpeg"/>
      <item id="text" href="text/p.xhtml" media-type="application/xhtml+xml"/>
      <item id="vector" href="text/s.svg" media-type="image/svg+xml"/>
      <item id="png" href="img/10%20a.png" media-type="image/png"/>
      <item id="webp" href="img/3.webp" media-type="image/webp"/>
    </manifest>
    <spine>${emptySpine ? '' : refs}</spine>
  </package>''';
  const svg = '<svg xmlns:xlink="http://www.w3.org/1999/xlink"><image xlink:href="../img/3.webp"/></svg>';
  _native.writeCbz(file.path, [
    (name: 'mimetype', data: utf8.encode('application/epub+zip')),
    (name: 'META-INF/container.xml', data: utf8.encode(container)),
    (name: 'OPS/book.opf', data: utf8.encode(opf)),
    (name: 'OPS/text/p.xhtml', data: utf8.encode(html)),
    (name: 'OPS/text/s.svg', data: utf8.encode(svg)),
    (name: 'OPS/img/10 a.png', data: _fixture('page.png').readAsBytesSync()),
    (name: 'OPS/img/2.jpg', data: _fixture('page.jpg').readAsBytesSync()),
    (name: 'OPS/img/3.webp', data: _fixture('page.webp').readAsBytesSync()),
    (name: 'OPS/img/1.png', data: _fixture('long.png').readAsBytesSync()),
  ]);
  return file;
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late Directory temp;
  late Directory cache;
  late MangaWorkspacePort workspace;
  Iterable<File> copies() => cache.listSync(recursive: true).whereType<File>();
  Future<int> chapterId() async => (await workspace.chapters((await workspace.library()).single.id)).single.id;
  Future<int> importBook(File archive, {String name = '第1话.cbz'}) async {
    await workspace.importArchive(archive, title: '星河', fileName: name);
    return chapterId();
  }

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('manga-reader-');
    addTearDown(() => temp.delete(recursive: true));
    cache = await Directory('${temp.path}/cache').create();
    workspace = await openLocalMangaWorkspace(Directory('${temp.path}/manga'), cacheDirectory: cache);
    addTearDown(workspace.close);
  });

  test('归档跳过摘要仍校验提取上限，保留图像探测、方向和只读租约', () async {
    final archive = File('${temp.path}/book.cbz');
    final jpeg = await _fixture('page.jpg').readAsBytes();
    _native.writeCbz(archive.path, [(name: '01.jpg', data: jpeg)]);
    final adapter = MangaNativeArchiveAdapter(resolveArchive: (_, _) => archive, temporaryDirectory: cache);
    final request = _request();
    final entry = (await adapter.list(request, 'book')).items.single;
    await expectLater(
      adapter.open(request, 'book', entry.entryId, maxBytes: jpeg.length - 1, computeDigest: false),
      _fails(MangaNativeStatus.limitExceeded),
    );
    final lease = await adapter.open(request, 'book', entry.entryId, maxBytes: jpeg.length, computeDigest: false);
    expect((lease.length, lease.digest, lease.mime), (jpeg.length, '', 'image/jpeg'));
    final info = adapter.imageInfo(request, lease);
    final original = _native.probeFile(_fixture('page.jpg').path);
    expect((info.width, info.height, info.exifOrientation), (original.width, original.height, 6));
    expect(copies().single.statSync().mode & 0x1ff, 0x100);
    await lease.close();
    expect(copies(), isEmpty);
  });

  test('非巨图整页底图可到 2048 方图，超宽整页和大块局部请求仍拒绝', () async {
    final codec = MangaReaderCodec(cache);
    addTearDown(codec.close);
    for (final (width, height, sample) in [(2048, 2048, 1), (2674, 3840, 2), (2049, 1, 1)]) {
      final file = await File('${temp.path}/page.png').writeAsBytes(mangaStrip(width, height));
      final page = await codec.open(MangaLocalPage(file: file, name: 'page.png', revision: '1'), _request());
      final spec = MangaReaderTileSpec(source: (x: 0, y: 0, width: width, height: height), sampleSize: sample);
      if (width == 2049) {
        await expectLater(page.decodeTile(spec, _request()), _fails(MangaNativeStatus.limitExceeded));
      } else {
        final tile = await page.decodeTile(spec, _request());
        expect((tile.width, tile.height), sample == 2 ? (1337, 1920) : (2048, 2048));
        expect(tile.pixels, hasLength(spec.byteLength));
        expect(tile.pixels.sublist(0, 4), _stripPixel(0, 0, width, height, sample));
        final partial = MangaReaderTileSpec(source: (x: 0, y: 0, width: width - 1, height: height), sampleSize: sample);
        await expectLater(page.decodeTile(partial, _request()), _fails(MangaNativeStatus.limitExceeded));
      }
      await page.close();
    }
  });

  test('共享帧只保留最近使用的两页，淘汰后原句柄仍能解码，关闭全部回收', () async {
    final codec = MangaReaderCodec(cache);
    addTearDown(codec.close);
    final local = MangaLocalPage(file: _fixture('interlaced.png'), name: 'page.png', revision: '1');
    final pages = [for (var i = 0; i < 3; i++) await codec.open(local, _request())];
    await pages[0].decodeTile(_pixel, _request());
    final first = codec.debugFrame(pages[0]);
    expect(first, isNotNull);
    await pages[1].decodeTile(_pixel, _request());
    expect(codec.debugFrame(pages[1]), isNotNull);
    await pages[0].decodeTile(_pixel, _request());
    await pages[2].decodeTile(_pixel, _request());
    expect(codec.debugFrame(pages[0]), same(first));
    expect(codec.debugFrame(pages[1]), isNull);
    expect(codec.debugFrame(pages[2]), isNotNull);
    expect((await pages[1].decodeTile(_pixel, _request())).pixels, hasLength(4));
    expect(codec.debugFrame(pages[0]), isNull);
    await codec.close();
    expect(pages.map(codec.debugFrame), everyElement(isNull));
  });

  for (final cbz in [true, false]) {
    test('脚本重组声明经在线、缓存和离线${cbz ? ' CBZ' : '目录'}，长图采样逐像素一致且无原始授权信息', () async {
      final base = Directory('${temp.path}/remote');
      final feed = await MangaTestFeedPlugin.create();
      final source = feed.sourceId;
      final png = mangaStrip(19, 16385);
      var images = 0;
      var disconnected = false;
      var invalid = true;
      const privateValue = 'not-for-storage';
      const uri = 'https://raw.githubusercontent.com/example/sample/main/image.png?auth=$privateValue';
      Future<MangaWorkspacePort> open() async {
        final remote = await openMangaGatewayWorkspace(
          base, network: null, vault: MemoryMangaRemoteVault(),
          envelopeVerifier: feed.verifier,
          client: MockClient((request) async {
            if (disconnected) fail('离线章节触发网络请求');
            if (feed.handle(request) case final response?) return response;
            if (request.url.path.endsWith('.png')) {
              images++;
              return http.Response.bytes(png, 200, headers: {'content-type': 'image/png'});
            }
            final pages = [
              {'url': uri, 'descramble': {
                'mode': 'stripHorizontal', 'slices': 2, 'order': [1, invalid ? 1 : 0],
                'transform': ['flipH', 'flipV'], 'remainder': 'includeInLast',
              }},
              {'uri': uri, 'descramble': {
                'mode': 'grid', 'rows': 5, 'cols': 1,
                'seedShuffle': {'algorithm': 'md5Strip', 'seed': privateValue},
              }},
              uri,
            ];
            return http.Response.bytes(utf8.encode(jsonEncode({
              'items': [
                {
                  'key': 'sample', 'title': '星河',
                  'chapters': [{'key': 'first', 'title': '第一话', 'pages': pages}],
                },
              ],
            })), 200);
          }),
        );
        addTearDown(remote.close);
        return remote;
      }

      var remote = await open();
      await feed.installInto(remote, basePath: 'example/sample/main');
      final id = await remote.syncSourceManga(source, (await remote.browseSource(source)).items.single);
      final chapter = (await remote.chapters(id)).single.id;
      await expectLater(remote.openChapter(chapter),
          throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.corrupt)));
      expect(images, 0);
      invalid = false;
      Future<Uint8List> read(int index, {bool full = false}) async {
        final page = await remote.openReaderPage(chapter, index, _request());
        try {
          expect(page.probe.giant, isTrue);
          if (full) {
            for (final spec in planReaderTiles(width: 19, height: 16385, physicalScale: 0.5)) {
              final tile = await page.decodeTile(spec, _request());
              expect(spec.sampleSize, 2);
              expect(tile.pixels.length, lessThanOrEqualTo(514 * 514 * 4));
              final expected = BytesBuilder();
              for (var j = 0; j < tile.height; j++) {
                final y = spec.source.y + j * 2;
                for (var i = 0; i < tile.width; i++) {
                  final x = spec.source.x + i * 2;
                  expected.add([100, (y < 8192 ? y + 8193 : 16384 - y) % 64, y < 8192 ? 18 - x : x, 128]);
                }
              }
              expect(tile.pixels, expected.takeBytes());
            }
          }
          return (await page.decodeTile(_pixel, _request())).pixels;
        } finally {
          await page.close();
        }
      }

      final online = await remote.openChapter(chapter);
      expect(await read(0, full: true), [100, 2, 17, 128]);
      expect(await read(0), [100, 2, 17, 128]);
      expect(images, 1);
      final seeded = await read(1);
      expect(await read(2), [100, 1, 1, 128]);
      await online.onClose!();
      await remote.saveDownloadPreferences(MangaDownloadPreferences(saveAsCbz: cbz));
      await remote.enqueueDownloads([chapter]);
      final tasks = await remote.watchDownloads().firstWhere((items) =>
          items.single.status == MangaDownloadStatus.published || items.single.status == MangaDownloadStatus.failed)
          .timeout(const Duration(seconds: 10));
      expect(tasks.single.status, MangaDownloadStatus.published, reason: tasks.single.error);
      final path = '${base.path}/offline/$chapter';
      Uint8List file(String name) => cbz
          ? _native.extractEntryToMemory('$path.cbz', _native.listFile('$path.cbz').singleWhere((e) => e.name == name).index)
          : File('$path/$name').readAsBytesSync();
      expect(file('0001.png'), png);
      final data = utf8.decode(file('SuperXD-layout.json'));
      expect(data, isNot(contains(privateValue)));
      expect(data, isNot(contains('https')));
      await remote.close();
      disconnected = true;
      remote = await open();
      final offline = await remote.openChapter(chapter);
      expect(offline.revision, online.revision);
      expect(await read(0, full: true), [100, 2, 17, 128]);
      expect(await read(1), seeded);
      expect(await read(2), [100, 1, 1, 128]);
      await offline.onClose!();
      if (!cbz) {
        // 即使置换仍合法且文件大小没变，也要核对离线记录中的布局摘要。
        await File('$path/SuperXD-layout.json').writeAsString(data.replaceFirst('flipH', 'flipV'));
        await expectLater(remote.openChapter(chapter), throwsFormatException);
      }
      await remote.deleteOfflineChapter(chapter);
      expect(Directory('${base.path}/offline').listSync(), isEmpty);
    });
  }


  for (final height in [16383, 16384, 16385, 60000, 100000]) {
    test('目录非交错 PNG 高 $height，原图不复制，真实逐行解码到最后一行', () async {
      final width = height == 60000 ? 1026 : 17;
      final dir = await Directory('${temp.path}/manga/local/星河/第1话').create(recursive: true);
      final image = await File('${dir.path}/01.png').writeAsBytes(mangaStrip(width, height));
      await workspace.scanLocal();
      final page = await workspace.openReaderPage(await chapterId(), 0, _request());
      expect(copies(), isEmpty);
      final probe = page.probe;
      expect((probe.width, probe.height, probe.mode), (width, height, MangaDecodeMode.scanline));
      expect(probe.giant, height > 16384);
      final tiles = planReaderTiles(width: width, height: height);
      final scaled = planReaderTiles(width: width, height: height, physicalScale: 0.25);
      expect(scaled.last.sampleSize, 4);
      // 三列网格第 2 行第 2 列，四个方向都有保护边。
      if (width == 1026) expect((tiles[4].outputWidth, tiles[4].outputHeight), (514, 514));
      for (final spec in [if (width == 1026) tiles[4], tiles.last, scaled.last]) {
        final tile = await page.decodeTile(spec, _request());
        expect(
          (tile.width, tile.height, tile.stride),
          (spec.outputWidth, spec.outputHeight, spec.outputWidth * 4),
        );
        expect(tile.pixels, hasLength(spec.byteLength));
        expect(tile.pixels.length, lessThanOrEqualTo(514 * 514 * 4));
        final y = spec.source.y + (tile.height - 1) * spec.sampleSize;
        final x = spec.source.x + (tile.width - 1) * spec.sampleSize;
        expect(tile.pixels.sublist(tile.pixels.length - 4), _stripPixel(x, y, width, height, spec.sampleSize));
      }
      await expectLater(
        page.decodeTile(MangaReaderTileSpec(source: (x: 0, y: 0, width: width, height: height)), _request()),
        _fails(MangaNativeStatus.limitExceeded),
      );
      await page.close();
      expect(image.existsSync(), isTrue);
      // 用原生硬上限验证只需要一行 RGBA 工作区，少 1 字节即拒绝。
      MangaDecodedTile last(int budget) => _native.decodeTileFile(
        image.path,
        MangaTileRequest(x: 0, y: height - 1, width: 1, height: 1, maxWorkingBytes: budget, maxOutputBytes: 4),
      );
      expect(last(width * 4).pixels, [200, 2 * ((height - 1) % 64), 0, 128]);
      expect(() => last(width * 4 - 1), _fails(MangaNativeStatus.limitExceeded));
      _checkNativeFiles(temp);
    });
  }

  test('单边未超限时按 2500 万像素分档，窄条瓦片上限为 1024', () async {
    final dir = await Directory('${temp.path}/manga/local/星河/第1话').create(recursive: true);
    for (final h in [5000, 5001]) {
      await File('${dir.path}/$h.png').writeAsBytes(mangaStrip(5000, h));
    }
    await workspace.scanLocal();
    final id = await chapterId();
    for (final index in [0, 1]) {
      final page = await workspace.openReaderPage(id, index, _request());
      expect(page.probe.giant, index == 1);
      for (final rect in [(x: 0, y: 0, width: 1, height: 1024), (x: 0, y: 0, width: 1024, height: 1)]) {
        final tile = await page.decodeTile(MangaReaderTileSpec(source: rect), _request());
        expect(tile.pixels, hasLength(4096));
      }
      for (final rect in [
        (x: 0, y: 0, width: 1, height: 1025),
        (x: 0, y: 0, width: 1025, height: 1),
        (x: 0, y: 0, width: 515, height: 515),
      ]) {
        await expectLater(
          page.decodeTile(MangaReaderTileSpec(source: rect), _request()),
          _fails(MangaNativeStatus.limitExceeded),
        );
      }
      await page.close();
    }
  });

  test('目录原件换成同路径长图后拒绝沿用旧探测结果解码', () async {
    final dir = await Directory('${temp.path}/manga/local/星河/第1话').create(recursive: true);
    final image = await _fixture('page.png').copy('${dir.path}/01.png');
    await workspace.scanLocal();
    final page = await workspace.openReaderPage(await chapterId(), 0, _request());
    expect(page.probe.giant, isFalse);
    await image.writeAsBytes(mangaStrip(17, 16385));
    await expectLater(page.decodeTile(_pixel, _request()), _fails(MangaNativeStatus.notFound));
    await page.close();
    expect(copies(), isEmpty);
    _checkNativeFiles(temp);
  });

  test('长图自动封面与自定义封面均生成有界 PNG，导出保留原件', () async {
    final original = mangaStrip(17, 16385);
    final image = await File('${temp.path}/strip.png').writeAsBytes(original);
    await workspace.importImages([image], title: '星河', chapterName: '第1话');
    final book = (await workspace.library()).single;
    void checkCover(String path) {
      final probe = _native.probeFile(path);
      expect(probe.format, MangaNativeFormat.png);
      expect(probe.width, inInclusiveRange(1, 512));
      expect(probe.height, inInclusiveRange(1, 512));
      const first = MangaTileRequest(x: 0, y: 0, width: 1, height: 1);
      expect(_native.decodeTileFile(path, first).pixels, [closeTo(200, 1), 0, 0, 128]);
    }

    checkCover(book.coverPath!);
    final id = await chapterId();
    await workspace.setCoverFromPage(book.id, id, 0);
    final updated = (await workspace.manga(book.id))!;
    expect(updated.customCover, isTrue);
    checkCover(updated.coverPath!);
    final copy = await workspace.stageReaderPageForExport(id, 0);
    expect(copy.path, endsWith('.png'));
    expect(await copy.readAsBytes(), original);
    await copy.delete();
    expect(copies(), isEmpty);
  });

  test('超长交错 PNG 即使只请求一个像素也在整帧解码前拒绝', () async {
    // 只修改 IHDR 并重算 CRC。若越过保护进入整帧读取，数据行不足会报 corrupt。
    final png = await _fixture('interlaced.png').readAsBytes();
    ByteData.sublistView(png)
      ..setUint32(20, 16385)
      ..setUint32(29, getCrc32(Uint8List.sublistView(png, 12, 29)));
    final image = await File('${temp.path}/long.png').writeAsBytes(png);
    await workspace.importImages([image], title: '星河', chapterName: '第1话');
    final page = await workspace.openReaderPage(await chapterId(), 0, _request());
    expect(page.probe.mode, MangaDecodeMode.boundedFull);
    expect(page.probe.height, 16385);
    await expectLater(page.decodeTile(_pixel, _request()), _fails(MangaNativeStatus.limitExceeded));
    await page.close();
  });

  test('图片 EPUB 依 spine 解析 XHTML、SVG 和直接图片，重扫后页序与内容一致', () async {
    final id = await importBook(_epub(temp), name: '第1话.EPUB');
    final book = (await workspace.library()).single;
    expect(await File(book.coverPath!).readAsBytes(), await _fixture('page.png').readAsBytes());
    await workspace.scanLocal();
    final session = await workspace.openChapter(id);
    const names = ['OPS/img/10 a.png', 'OPS/img/3.webp', 'OPS/img/2.jpg'];
    expect(session.chapter.pageNames, names);
    expect(session.pages.map((p) => p.name), names);
    for (final (index, extension) in ['png', 'webp', 'jpg'].indexed) {
      final page = await workspace.openReaderPage(id, index, _request());
      expect(copies().single.readAsBytesSync(), await _fixture('page.$extension').readAsBytes());
      expect(page.probe.exifOrientation, extension == 'jpg' ? 6 : 1);
      final tile = await page.decodeTile(_pixel, _request());
      if (index == 0) expect(tile.pixels, [100, 50, 25, 128]);
      await page.close();
      expect(copies(), isEmpty);
    }
  });

  test('系统选择器把 EPUB 后缀改为 bin，导入和重开仍用 spine 顺序', () async {
    final opaque = await _epub(temp).rename('${temp.path}/opaque.bin');
    final id = await importBook(opaque, name: '第1话.bin');
    final session = await workspace.openChapter(id);
    expect(session.pages.map((p) => p.name), ['OPS/img/10 a.png', 'OPS/img/3.webp', 'OPS/img/2.jpg']);
    final page = await workspace.openReaderPage(id, 2, _request());
    expect(page.probe.exifOrientation, 6);
    await page.close();
    expect(copies(), isEmpty);
  });

  test('八种归档后缀均可从章节清单进入真实原生解码，依次收回租约', () async {
    final dir = await Directory('${temp.path}/manga/local/星河').create();
    const archives = {
      '01.cbz': 'page.zip',
      '02.zip': 'page.zip',
      '03.cbr': 'legacy.rar',
      '04.rar': 'page.rar',
      '05.cb7': 'page.7z',
      '06.7z': 'page.7z',
      '07.cbt': 'page.tar',
      '08.tar': 'page.tar',
    };
    for (final entry in archives.entries) {
      await _fixture(entry.value).copy('${dir.path}/${entry.key}');
    }
    await workspace.scanLocal();
    final chapters = await workspace.chapters((await workspace.library()).single.id);
    expect(chapters, hasLength(archives.length));
    for (final chapter in chapters) {
      final session = await workspace.openChapter(chapter.id);
      expect(session.pages.single.name, 'page.png');
      final page = await workspace.openReaderPage(chapter.id, 0, _request());
      expect((await page.decodeTile(_pixel, _request())).pixels, [100, 50, 25, 128]);
      await page.close();
      expect(copies(), isEmpty);
    }
    _checkNativeFiles(temp);
  });

  test('归档首页为伪图时沿用扫描后的实际页序，解码与封面一致', () async {
    final archive = File('${temp.path}/mixed.cbz');
    _native.writeCbz(archive.path, [
      (name: '01.png', data: utf8.encode('bad')),
      (name: '02.png', data: _fixture('page.png').readAsBytesSync()),
    ]);
    final id = await importBook(archive);
    final session = await workspace.openChapter(id);
    expect(session.chapter.pageCount, 1);
    expect(session.pages.single.name, '02.png');
    final page = await workspace.openReaderPage(id, 0, _request());
    expect((await page.decodeTile(_pixel, _request())).pixels, [100, 50, 25, 128]);
    await page.close();
    expect(copies(), isEmpty);
  });

  test('图片 EPUB 无 spine 图片时回退自然排序，不受 ZIP 和 manifest 顺序影响', () async {
    final id = await importBook(_epub(temp, emptySpine: true), name: '第1话.epub');
    final session = await workspace.openChapter(id);
    expect(session.pages.map((p) => p.name), [
      'OPS/img/1.png',
      'OPS/img/2.jpg',
      'OPS/img/3.webp',
      'OPS/img/10 a.png',
    ]);
    final page = await workspace.openReaderPage(id, 0, _request());
    expect(page.probe.height, 4096);
    await page.close();
    expect(copies(), isEmpty);
  });

  for (final (name, html) in [
    ('越出归档根目录', '<html><img src="../../../outside.png"/></html>'),
    ('编码穿越', '<html><img src="%2e%2e/%2E%2E/%2e%2e/out.png"/></html>'),
    ('外部资源', '<html><img src="https://example.invalid/test.png"/></html>'),
    ('DTD', '<!DOCTYPE html><html/>'),
    ('单个 XML 超过 1 MiB', '<html>${' ' * (1 << 20)}</html>'),
  ]) {
    test('图片 EPUB 拒绝$name，导入失败不残留书目或租约', () async {
      await expectLater(importBook(_epub(temp, html: html), name: '第1话.epub'), throwsFormatException);
      expect(await workspace.library(), isEmpty);
      expect(copies(), isEmpty);
      expect(Directory('${temp.path}/manga/local_import').listSync(), isEmpty);
    });
  }

  test('图片 EPUB 拒绝 container 根文件越界，即使包内另有图片也不回退', () async {
    final invalid = _container.replaceFirst('OPS/book.opf', '../OPS/book.opf');
    await expectLater(importBook(_epub(temp, container: invalid), name: '第1话.epub'), throwsFormatException);
    expect(await workspace.library(), isEmpty);
    expect(copies(), isEmpty);
  });

  test('巨图仅一槽、普通页四槽，一组满载时另一组仍能解码，排队超时后槽可复用', () async {
    final archive = File('${temp.path}/mixed.cbz');
    _native.writeCbz(archive.path, [
      (name: '01.png', data: _fixture('page.png').readAsBytesSync()),
      (name: '02.png', data: mangaStrip(17, 16385)),
    ]);
    final id = await importBook(archive);
    final normal = await workspace.openReaderPage(id, 0, _request());
    final large = await workspace.openReaderPage(id, 1, _request());
    for (final giant in [true, false]) {
      final busy = giant ? large : normal;
      final free = giant ? normal : large;
      final slots = [for (var i = 0; i < (giant ? 1 : 4); i++) ReceivePort()];
      final jobs = [for (final slot in slots) _holdSlot(giant, slot.sendPort)];
      final releases = await Future.wait([for (final slot in slots) slot.cast<SendPort>().first]);
      try {
        final queued = _request(timeout: const Duration(milliseconds: 250));
        await Future.wait([
          expectLater(busy.decodeTile(_pixel, queued), throwsA(isA<TimeoutException>())),
          expectLater(free.decodeTile(_pixel, _request()), completes),
        ]);
      } finally {
        for (final release in releases) {
          release.send(null);
        }
        for (final slot in slots) {
          slot.close();
        }
        await Future.wait(jobs);
      }
      expect((await busy.decodeTile(_pixel, _request())).pixels, hasLength(4));
    }
    await Future.wait([normal.close(), large.close()]);
    expect(copies(), isEmpty);
  });

  test('巨图关页中断在途与排队的原生解码，释放映射和只读副本', () async {
    final archive = File('${temp.path}/strip.cbz');
    _native.writeCbz(archive.path, [(name: 'strip.png', data: mangaStrip(1026, 60000))]);
    final id = await importBook(archive);
    final cancel = Completer<void>();
    final page = await workspace.openReaderPage(id, 0, _request(cancel: cancel.future));
    final path = copies().single.path;
    final tile = planReaderTiles(width: 1026, height: 60000).last;
    final results = [
      for (var i = 0; i < 3; i++)
        expectLater(page.decodeTile(tile, _request()), _fails(MangaNativeStatus.cancelled)),
    ];
    if (Platform.isLinux) {
      // 用真实原生映射作为同步信号，避免恰好测到进 worker 之前的取消。
      final timer = Stopwatch()..start();
      final maps = File('/proc/self/maps');
      while (!maps.readAsStringSync().contains(path)) {
        if (timer.elapsed > const Duration(seconds: 5)) fail('未进入原生解码');
        await Future<void>.delayed(Duration.zero);
      }
    }
    cancel.complete();
    await Future.wait(results);
    await page.close();
    expect(copies(), isEmpty);
    _checkNativeFiles(temp);
  });

  test('取消单块不终止同页，跨代次不可复用，取消开页请求后自动收回租约', () async {
    final id = await importBook(_fixture('page.zip'));
    final cancelPage = Completer<void>();
    final page = await workspace.openReaderPage(id, 0, _request(cancel: cancelPage.future));
    for (final request in [_request(session: 2), _request(authorization: 2)]) {
      await expectLater(page.decodeTile(_pixel, request), _fails(MangaNativeStatus.notFound));
    }
    final cancelTile = Completer<void>();
    final pending = page.decodeTile(_pixel, _request(cancel: cancelTile.future));
    cancelTile.complete();
    await expectLater(pending, _fails(MangaNativeStatus.cancelled));
    expect((await page.decodeTile(_pixel, _request())).pixels, [100, 50, 25, 128]);
    expect(copies(), hasLength(1));
    cancelPage.complete();
    await cancelPage.future;
    await expectLater(page.decodeTile(_pixel, _request()), _fails(MangaNativeStatus.cancelled));
    await page.close();
    expect(copies(), isEmpty);
    _checkNativeFiles(temp);
  });

  test('关闭工作区收回遗留句柄，已取消的开页不交付副本', () async {
    final id = await importBook(_fixture('page.zip'));
    final page = await workspace.openReaderPage(id, 0, _request());
    await expectLater(
      workspace.openReaderPage(id, 0, _request(cancel: Future<void>.value())),
      _fails(MangaNativeStatus.cancelled),
    );
    expect(copies(), hasLength(1));
    await workspace.close();
    await expectLater(page.decodeTile(_pixel, _request()), _fails(MangaNativeStatus.cancelled));
    await page.close();
    expect(cache.listSync(), isEmpty);
    _checkNativeFiles(temp);
  });

  test('iOS 发布前拒绝会被整图转码的巨型 WebP，普通 WebP 可原样暂存', () async {
    final dir = await Directory('${temp.path}/manga/local/星河/第1话').create(recursive: true);
    await _fixture('page.webp').copy('${dir.path}/1.webp');
    // 仅模拟 VP8L 图片头声明 6000 × 6000，发布前必须依探测结果拦截，不能尝试解整图。
    final header = await _fixture('page.webp').readAsBytes();
    ByteData.sublistView(header).setUint32(21, (1 << 28) | (5999 << 14) | 5999, Endian.little);
    await File('${dir.path}/2.webp').writeAsBytes(header);
    await workspace.scanLocal();
    final id = await chapterId();
    final previous = debugCampusOsOverride;
    debugCampusOsOverride = CampusOs.ios;
    try {
      await expectLater(workspace.stageReaderPageForExport(id, 1), throwsFormatException);
      expect(copies(), isEmpty);
      final image = await workspace.stageReaderPageForExport(id, 0);
      expect(await image.readAsBytes(), await _fixture('page.webp').readAsBytes());
      await image.delete();
    } finally {
      debugCampusOsOverride = previous;
    }
  });

  test('重扫使并行预读的 EPUB 清单失效，关闭工作区等待在途开章收尾', () async {
    final id = await importBook(_epub(temp), name: '第1话.epub');
    final stale = expectLater(workspace.openChapter(id), _fails(MangaNativeStatus.cancelled));
    await workspace.scanLocal();
    await stale;
    expect((await workspace.openChapter(id)).pages, hasLength(3));

    final pending = expectLater(workspace.openChapter(id), _fails(MangaNativeStatus.cancelled));
    await workspace.close();
    await pending;
    expect(cache.listSync(), isEmpty);
    _checkNativeFiles(temp);
  });

  test('阅读器退出时主动取消在途 EPUB 预读，不影响后续重开', () async {
    final id = await importBook(_epub(temp), name: '第1话.epub');
    final cancel = Completer<void>();
    final pending = expectLater(
      workspace.openChapter(id, cancel: cancel.future),
      _fails(MangaNativeStatus.cancelled),
    );
    // 数据库队列屏障保证已进入预读，枚举归档在队列外，可独立取消。
    await workspace.readerPreferences();
    cancel.complete();
    await pending;
    expect(copies(), isEmpty);
    expect((await workspace.openChapter(id)).pages, hasLength(3));
    _checkNativeFiles(temp);
  });

  test('同一工作区连续 30 次开章、解压、解码和关闭，逐次检查临时副本与原生句柄', () async {
    final id = await importBook(_fixture('multi.zip'));
    final cacheRoot = cache.listSync().whereType<Directory>().single;
    for (var i = 0; i < 30; i++) {
      final session = await workspace.openChapter(id);
      final index = i % 2;
      final page = await workspace.openReaderPage(session.chapter.id, index, _request());
      expect(copies().single.statSync().mode & 0x1ff, 0x100);
      final tile = await page.decodeTile(_pixel, _request());
      if (index == 0) {
        expect(tile.pixels, [100, 50, 25, 128]);
      } else {
        expect(tile.pixels, [closeTo(200, 2), closeTo(100, 2), closeTo(50, 2), 255]);
      }
      await Future.wait([page.close(), page.close()]);
      await expectLater(page.decodeTile(_pixel, _request()), _fails(MangaNativeStatus.cancelled));
      expect(cacheRoot.listSync(), isEmpty, reason: '第 ${i + 1} 轮');
      _checkNativeFiles(temp);
    }
  });
}
