import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart' show ZipDecoder;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/app_anime_binding.dart';
import 'package:superxd/device/anime_external_export.dart';
import 'package:superxd/domain/anime_danmaku_models.dart';
import 'package:superxd/domain/anime_export.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/anime/anime_gateway_workspace.dart';
import 'package:superxd/gateway/anime/anime_webdav_sync.dart';
import 'package:superxd/local/anime_offline_store.dart';
import 'package:superxd/local/anime_sync_vault.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_webdav_port.dart';

const _files = MethodChannel('superxd/toolbox_files');
const _cast = MethodChannel('superxd/anime_cast');
const _resolve = MethodChannel('superxd/anime_resolve');
const _episode = AnimeOfflineId(subjectId: 'bgm:42', episodeId: 'ep:1', sourceId: 'src', roadKey: 'line');
const _video = '\x00\x00\x00\x14ftypisom12345678';
const _vtt = 'WEBVTT\n\n00:00:00.000 --> 00:00:01.000\n测试\n';
const _comments = '{"comments":[{"p":"1.25,5,255,unknown","m":"A < B & C","token":"omit"}],"url":"omit"}';

class _Offline implements NetworkPolicy {
  @override
  bool allows(NetworkService service) => false;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final key = _episode.taskKey;
  late Directory root;
  late Directory anime;
  late Directory episode;
  late AnimeExportPort exporter;
  late AnimeGatewayWorkspace workspace;
  late AnimeBackupPort backup;
  late MemoryAnimeSyncKeyVault keys;
  final sent = <({File file, String mime, Uint8List bytes})>[];
  final names = <String>[];
  var reject = false;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  setUp(() async {
    root = await Directory.systemTemp.createTemp('anime-export-');
    addTearDown(() => root.delete(recursive: true));
    anime = await Directory(p.join(root.path, 'toolbox', 'anime')).create(recursive: true);
    episode = Directory(p.join(anime.path, 'downloads', key));
    sent.clear();
    names.clear();
    for (final channel in [_cast, _resolve]) {
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'renameExport');
        final args = call.arguments as Map<Object?, Object?>;
        expect(args.keys, unorderedEquals(['uri', 'filename', 'displayName']));
        expect(args['filename'], matches(RegExp(r'^Anime_[0-9a-f]{32}\.[a-z0-9]+$')));
        final name = args['displayName']! as String;
        expect(name, isNot(contains(RegExp(r'[/\\:*?"<>|#%\n]'))));
        expect(p.extension(name), p.extension(args['filename']! as String));
        expect(channel, campusIsOhos ? _resolve : _cast);
        names.add(name);
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    }
    reject = false;
    messenger.setMockMethodCallHandler(_files, (call) async {
      expect(call.method, 'publishAnime');
      final args = call.arguments as Map<Object?, Object?>;
      expect(args.keys, unorderedEquals(['source', 'filename', 'mimeType']));
      final file = File(args['source']! as String);
      expect(p.isWithin(anime.path, file.path), isTrue);
      final filename = args['filename']! as String;
      expect(filename, matches(RegExp(r'^Anime_[0-9a-f]{32}\.[a-z0-9]+$')));
      expect(p.extension(filename), p.extension(file.path));
      sent.add((file: file, mime: args['mimeType']! as String, bytes: await file.readAsBytes()));
      if (reject) throw PlatformException(code: 'SAVE_FAILED');
      return 'content://downloads/$filename';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_files, null));
  });

  // 先在磁盘发布真成品，再重开工作区，覆盖重启后仅凭任务键导出的路径。
  Future<void> open([Map<String, String> files = const {}]) async {
    if (files.isNotEmpty) {
      final store = AnimeOfflineStore(anime);
      try {
        await store.initialize();
        await store.stage(_episode);
        for (final entry in files.entries) {
          await store.write(key, entry.key, utf8.encode(entry.value));
        }
        await store.commit(key);
      } finally {
        await store.close();
      }
    }
    keys = MemoryAnimeSyncKeyVault();
    addTearDown(keys.dispose);
    final credentials = MemoryAnimeSyncCredentialVault();
    addTearDown(credentials.dispose);
    workspace = await openAnimeGatewayWorkspace(
      root,
      network: _Offline(),
      syncCredentialVault: credentials,
      syncKeyVault: keys,
    );
    addTearDown(workspace.close);
    final ports = bindAnimeGatewayUi(workspace);
    exporter = ports.downloads! as AnimeExportPort;
    backup = ports.webDav! as AnimeBackupPort;
  }

  Future<bool> export(AnimeExportKind kind) => exporter.exportEpisode(key, kind, current: () => true);

  test('仅本机时可导出已完成的 MP4 和字幕，原件保留', () async {
    await open({'video.mp4': _video, 'subtitle.vtt': _vtt});
    expect(await exporter.exportChoices(key), unorderedEquals([AnimeExportKind.mp4, AnimeExportKind.subtitle]));
    expect(await export(AnimeExportKind.mp4), isTrue);
    expect(await export(AnimeExportKind.subtitle), isTrue);
    expect(sent.map((item) => item.mime), ['video/mp4', 'text/vtt']);
    expect(names, ['动漫 - 第1集.mp4', '动漫 - 第1集.vtt']);
    expect(sent.first.bytes, utf8.encode(_video));
    expect(utf8.decode(sent.last.bytes), _vtt);
    expect(await sent.first.file.exists(), isTrue);
    expect(await sent.last.file.exists(), isTrue);
  });

  test('三端仅按本轮导出的回执改名，番名与集号不能写出文件路径或凭据', () async {
    await open({'video.mp4': _video});
    final file = File(p.join(episode.path, 'video.mp4'));
    final device = AnimeExternalExport(anime);
    addTearDown(() => debugCampusOsOverride = null);
    for (final os in [CampusOs.android, CampusOs.ios, CampusOs.ohos]) {
      debugCampusOsOverride = os;
      await device.episode(
        key,
        AnimeExportKind.mp4,
        file,
        title: '...繁星:远方/日记?',
        episodeLabel: '第12集',
        current: () => true,
      );
      expect(names.last, '繁星 远方 日记 - 第12集.mp4');
      await device.episode(
        key,
        AnimeExportKind.mp4,
        file,
        title: 'https://host.example/token=a',
        episodeLabel: 'Cookie: sample',
        current: () => true,
      );
      expect(names.last, '动漫 - 正片.mp4');
    }
    expect(names, hasLength(sent.length));
  });

  test('改名失败明确区分已落盘的成品，不重发导出请求', () async {
    await open({'video.mp4': _video});
    messenger.setMockMethodCallHandler(_cast, (call) async {
      final args = call.arguments as Map<Object?, Object?>;
      expect(args['uri'], 'content://downloads/${args['filename']}');
      return false;
    });
    await expectLater(export(AnimeExportKind.mp4), throwsA(isA<AnimeExportRenameFailed>()));
    expect(sent, hasLength(1));
  });

  test('弹幕按 XML 和 JSON 往返，文本转义且去掉上游额外字段', () async {
    await open({'video.mp4': _video, 'danmaku.json': _comments});
    expect(await exporter.exportChoices(key), containsAll([AnimeExportKind.danmakuJson, AnimeExportKind.danmakuXml]));
    expect(await export(AnimeExportKind.danmakuJson), isTrue);
    expect(await export(AnimeExportKind.danmakuXml), isTrue);
    expect(sent.map((item) => item.mime), ['application/json', 'application/xml']);
    expect(names, ['动漫 - 第1集.json', '动漫 - 第1集.xml']);
    for (final item in sent) {
      final body = utf8.decode(item.bytes);
      expect(body, isNot(contains('omit')));
      final rows = item.mime == 'application/json'
          ? AnimeDanmakuParser.parseCache(body)
          : AnimeDanmakuParser.parseBilibiliXml(body);
      expect(rows.single.text, 'A < B & C');
      expect(rows.single.mode, AnimeDanmakuMode.top);
      expect(rows.single.timeSec, 1.25);
      expect(rows.single.colorArgb, 0xff0000ff);
      expect(await item.file.parent.exists(), isFalse);
    }
  });

  test('HLS 只打包本地清单及分片，不含任务标签、字幕与上游请求信息', () async {
    const playlist = '#EXTM3U\n#EXTINF:5,https://media.example.test/?token=omit\nseg_0.ts\n#EXT-X-ENDLIST\n';
    await open({'playlist.m3u8': playlist, 'seg_0.ts': 'chunk', 'subtitle.vtt': _vtt});
    expect(await exporter.exportChoices(key), contains(AnimeExportKind.hls));
    expect(await export(AnimeExportKind.hls), isTrue);
    expect(sent.single.mime, 'application/zip');
    final zip = ZipDecoder().decodeBytes(sent.single.bytes, verify: true);
    expect(zip.map((entry) => entry.name), unorderedEquals(['playlist.m3u8', 'seg_0.ts']));
    final clean = utf8.decode(zip.findFile('playlist.m3u8')!.content);
    expect(clean, contains('seg_0.ts'));
    expect(clean, isNot(contains('omit')));
    expect(utf8.decode(zip.findFile('seg_0.ts')!.content), 'chunk');
    expect(await sent.single.file.parent.exists(), isFalse);
  });

  test('HLS 导出拒绝初始化片上游自定义属性，整份不交给原生', () async {
    await open({
      'playlist.m3u8': '#EXTM3U\n#EXT-X-MAP:URI="seg_0.ts",X-API-KEY="sample"\n#EXTINF:5,\nseg_1.ts\n#EXT-X-ENDLIST\n',
      'seg_0.ts': 'init',
      'seg_1.ts': 'chunk',
    });
    expect(await exporter.exportChoices(key), contains(AnimeExportKind.hls));
    await expectLater(export(AnimeExportKind.hls), throwsFormatException);
    expect(sent, isEmpty);
  });

  test('HLS 导出逐标签核对属性，拒绝未知标签、错用属性、重复引用及密钥', () async {
    await episode.create(recursive: true);
    final source = File(p.join(episode.path, 'playlist.m3u8'));
    await File(p.join(episode.path, 'seg_0.ts')).writeAsString('chunk');
    final device = AnimeExternalExport(anime);
    for (final (tag, failure) in [
      ('#EXT-X-PART:DURATION=1,URI="seg_0.ts",X-SECRET="sample"', throwsFormatException),
      ('#EXT-X-MAP:URI="seg_0.ts",IV=0x1234', throwsFormatException),
      ('#EXT-X-MAP:URI="seg_0.ts",URI="seg_0.ts"', throwsFormatException),
      ('#EXT-X-START:TIME-OFFSET=0,PRECISE=YES,X-AUTH="sample"', throwsFormatException),
      ('#EXT-X-CUSTOM:sample', throwsFormatException),
      ('#EXT-X-KEY:METHOD=AES-128,URI="key_0.key"', throwsA(isA<AnimeProtectedMedia>())),
      ('#EXT-X-SESSION-KEY:METHOD=AES-128,URI="key_0.key"', throwsA(isA<AnimeProtectedMedia>())),
    ]) {
      await source.writeAsString('#EXTM3U\n$tag\n#EXTINF:5,\nseg_0.ts\n#EXT-X-ENDLIST\n');
      await expectLater(device.episode(key, AnimeExportKind.hls, source, current: () => true), failure, reason: tag);
    }
    expect(sent, isEmpty);
  });

  test('HLS 导出保留初始化片、局部分片与字节范围，移除注释和标题', () async {
    const tags =
        '#EXT-X-START:TIME-OFFSET=-1.5,PRECISE=YES\n'
        '#EXT-X-MAP:URI="seg_0.ts",BYTERANGE="4@0"\n'
        '#EXT-X-PART:DURATION=1,URI="seg_1.ts",INDEPENDENT=YES\n';
    await open({
      'playlist.m3u8': '#EXTM3U\n# sample\n#EXT-X-KEY:METHOD=NONE\n$tags#EXTINF:5,sample\nseg_2.ts\n#EXT-X-ENDLIST\n',
      'seg_0.ts': 'init',
      'seg_1.ts': 'part',
      'seg_2.ts': 'chunk',
    });
    expect(await export(AnimeExportKind.hls), isTrue);
    final zip = ZipDecoder().decodeBytes(sent.single.bytes, verify: true);
    expect(zip.map((entry) => entry.name), unorderedEquals(['playlist.m3u8', 'seg_0.ts', 'seg_1.ts', 'seg_2.ts']));
    final clean = utf8.decode(zip.findFile('playlist.m3u8')!.content);
    expect(clean, '#EXTM3U\n$tags#EXTINF:5,\nseg_2.ts\n#EXT-X-ENDLIST\n');
  });

  test('受保护 HLS 禁止导出视频及密钥，仍允许单独导出字幕', () async {
    await open({
      'playlist.m3u8': '#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI="key_0.key"\n#EXTINF:5,\nseg_0.ts\n#EXT-X-ENDLIST\n',
      'key_0.key': '0123456789abcdef',
      'seg_0.ts': 'chunk',
      'subtitle.vtt': _vtt,
    });
    expect(await exporter.exportChoices(key), [AnimeExportKind.subtitle]);
    await expectLater(export(AnimeExportKind.hls), throwsA(isA<AnimeProtectedMedia>()));
    expect(sent, isEmpty);
    expect(await export(AnimeExportKind.subtitle), isTrue);
    expect(sent.single.mime, 'text/vtt');
  });

  test('拒绝任意路径、同长篡改和符号链接，不触发原生导出', () async {
    await open({'video.mp4': _video});
    for (final bad in ['../anime.db', 'file://${episode.path}/video.mp4', '$key/../$key', 'a' * 64]) {
      await expectLater(exporter.exportEpisode(bad, AnimeExportKind.mp4, current: () => true), throwsStateError);
    }
    final video = File(p.join(episode.path, 'video.mp4'));
    await video.writeAsString('x' * _video.length);
    await expectLater(export(AnimeExportKind.mp4), throwsFormatException);
    final outside = await File(p.join(root.path, 'outside.mp4')).writeAsString(_video);
    await video.delete();
    await Link(video.path).create(outside.path);
    await expectLater(export(AnimeExportKind.mp4), throwsFormatException);
    expect(sent, isEmpty);
    expect(await outside.readAsString(), _video);
  });

  test('原生回执前不能删除该集，完成后释放读锁', () async {
    await open({'video.mp4': _video});
    final entered = Completer<void>(), release = Completer<void>();
    messenger.setMockMethodCallHandler(_files, (call) async {
      entered.complete();
      await release.future;
      return 'content://downloads/file';
    });
    final pending = export(AnimeExportKind.mp4);
    try {
      await entered.future.timeout(const Duration(seconds: 5));
      await expectLater(workspace.downloads.deleteEpisode(key), throwsStateError);
      expect(await episode.exists(), isTrue);
    } finally {
      release.complete();
    }
    expect(await pending, isTrue);
    await workspace.downloads.deleteEpisode(key);
    expect(await episode.exists(), isFalse);
  });

  test('设备层拒绝同名前缀、路径穿越、非白名单文件和链接缓存', () async {
    await open({'video.mp4': _video, 'danmaku.json': _comments});
    final device = AnimeExternalExport(anime);
    final sibling = await Directory('${episode.path}-other').create();
    final file = await File(p.join(sibling.path, 'video.mp4')).writeAsString(_video);
    for (final unsafe in [file, File('${episode.path}/../$key/video.mp4'), File(p.join(episode.path, 'meta.json'))]) {
      await expectLater(device.episode(key, AnimeExportKind.mp4, unsafe, current: () => true), throwsFormatException);
    }
    final cache = Directory(p.join(anime.path, 'cache'));
    if (await cache.exists()) await cache.rename('${cache.path}-old');
    await Link(cache.path).create(sibling.path);
    await expectLater(export(AnimeExportKind.danmakuJson), throwsFormatException);
    expect(sent, isEmpty);
    expect(await sibling.list().map((entry) => entry.path).toList(), [file.path]);
  });

  test('离开页面后不导出，原生失败不重试并清除临时副本', () async {
    await open({'video.mp4': _video, 'danmaku.json': _comments});
    expect(await exporter.exportEpisode(key, AnimeExportKind.mp4, current: () => false), isFalse);
    expect(sent, isEmpty);
    reject = true;
    await expectLater(export(AnimeExportKind.danmakuXml), throwsA(isA<PlatformException>()));
    expect(await sent.single.file.parent.exists(), isFalse);
    expect(await File(p.join(episode.path, 'danmaku.json')).exists(), isTrue);
  });

  test('未配置 WebDAV 也可导出 SXDW1 加密备份，拒绝过期指纹', () async {
    await open();
    final active = await keys.generate();
    expect(await backup.exportBackupToFile(active.fingerprint, current: () => true), isTrue);
    expect(names, isEmpty);
    expect(sent.single.mime, 'application/zip');
    final entry = ZipDecoder().decodeBytes(sent.single.bytes, verify: true).single;
    expect(entry.name, 'SuperXD/anime/snapshot.sxdw');
    expect(ascii.decode(entry.content.take(5).toList()), 'SXDW1');
    await AnimeLocalBackup.decode(sent.single.bytes, active);
    expect(await sent.single.file.parent.exists(), isFalse);
    await keys.rotate();
    await expectLater(backup.exportBackupToFile(active.fingerprint, current: () => true), throwsStateError);
    expect(sent, hasLength(1));
  });

  test('后台有导出任务时排队到本机备份，换密钥后不得交给原生', () async {
    await open({'video.mp4': _video, 'danmaku.json': _comments});
    final active = await keys.generate();
    final entered = Completer<void>(), release = Completer<void>();
    messenger.setMockMethodCallHandler(_files, (call) async {
      expect((call.arguments as Map<Object?, Object?>)['mimeType'], 'application/xml');
      entered.complete();
      await release.future;
      return 'content://downloads/file';
    });
    final pending = export(AnimeExportKind.danmakuXml);
    await entered.future.timeout(const Duration(seconds: 5));
    final queued = backup.exportBackupToFile(active.fingerprint, current: () => true);
    try {
      await keys.rotate();
    } finally {
      release.complete();
    }
    expect(await pending, isTrue);
    expect(await queued, isFalse);
  });
}
