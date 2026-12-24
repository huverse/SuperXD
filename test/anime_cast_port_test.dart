import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:superxd/device/anime_cast.dart';
import 'package:superxd/domain/anime_cast_port.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';

const _channel = MethodChannel('superxd/anime_cast');
final _lease = 'http://127.0.0.1:43210/${'A' * 22}/${'b' * 22}/0.m3u8';
final _hash = '0123456789abcdef' * 4;

AnimeCastMedia _media({
  String? url,
  String? mediaUri,
  Uri? remoteUrl,
  AnimeExternalPlayer player = AnimeExternalPlayer.system,
  Map<String, String> headers = const {},
  bool Function()? isCurrent,
  String? id,
  String title = '合成番剧',
  String subtitle = '第 3 集',
  double rate = 1.5,
}) => AnimeCastMedia(
  assetId: id ?? _hash,
  title: title,
  subtitle: subtitle,
  url: url ?? _lease,
  mediaUri: mediaUri,
  remoteUrl: remoteUrl,
  headers: headers,
  player: player,
  isCurrent: isCurrent,
  position: const Duration(seconds: 2),
  duration: const Duration(minutes: 25),
  playing: true,
  rate: rate,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  late DeviceAnimeCast cast;
  late Directory offlineRoot;
  late Directory temp;
  late String result;
  late List<String> logs;

  Future<void> emit(String method, int id) async {
    await messenger.handlePlatformMessage(_channel.name, _channel.codec.encodeMethodCall(MethodCall(method, id)), null);
    await pumpEventQueue();
  }

  setUp(() async {
    final original = campusLog;
    logs = [];
    campusLog = logs.add;
    addTearDown(() => campusLog = original);
    debugCampusOsOverride = CampusOs.ohos;
    temp = await Directory.systemTemp.createTemp('anime-cast-');
    offlineRoot = Directory(p.join(temp.path, 'toolbox', 'anime', 'downloads'));
    cast = DeviceAnimeCast(
      offlineRoot: offlineRoot,
      lookup: (host) async => [
        InternetAddress('8.8.8.8'),
        if (host == 'mixed.example.org') InternetAddress.loopbackIPv4,
        if (host == 'proxy.example.org') InternetAddress('198.18.0.1'),
      ],
    );
    calls.clear();
    result = 'ok';
    messenger.setMockMethodCallHandler(_channel, (call) async {
      calls.add(call);
      return result;
    });
  });

  tearDown(() async {
    result = 'ok';
    await cast.dispose();
    messenger.setMockMethodCallHandler(_channel, null);
    debugCampusOsOverride = null;
    await temp.delete(recursive: true);
  });

  test('安卓用回环租约或公开直链外播，iOS AirPlay 仍只切换系统输出', () async {
    debugCampusOsOverride = CampusOs.android;
    expect(cast.syncPlayback, isFalse);
    await cast.updatePlayback(_media());
    expect(calls, isEmpty);
    expect(await cast.open(_media()), AnimeCastResult.external);
    expect(calls.single.method, 'openExternalPlayer');
    expect(calls.single.arguments, {'url': _lease});
    const publicVideo = 'https://cdn.example.org/media/part-1.mp4';
    expect(await isAnimePlaybackSource(publicVideo, offlineRoot), isFalse);
    expect(await cast.open(_media(url: publicVideo)), AnimeCastResult.external);
    expect(calls.last.arguments, {'url': publicVideo});
    debugCampusOsOverride = CampusOs.ios;
    expect(await cast.open(_media()), AnimeCastResult.opened);
    expect(calls.last.method, 'openCastPicker');
    expect(calls.last.arguments, isNull);
    debugCampusOsOverride = CampusOs.other;
    expect(await cast.open(_media()), AnimeCastResult.unsupported);
    expect(calls, hasLength(3));
  });

  test('外播保留带签名的公网 URL 与播放头，不向外部应用交出 Cookie 或新增请求头', () async {
    final url = Uri.parse('http://cdn.example.org:8080/live/a%20b.m3u8?token=demo&sig=a+b%26c');
    const headers = {
      'ReFeReR': 'https://player.example.org:8443/video?ep=2#local',
      'user-agent': 'Test Browser/3',
      'Cookie': 'private=demo',
      'Origin': 'https://player.example.org',
      'Authorization': 'sample',
    };
    for (final player in AnimeExternalPlayer.values) {
      final android = player == AnimeExternalPlayer.system;
      debugCampusOsOverride = android ? CampusOs.android : CampusOs.ios;
      expect(await cast.open(_media(remoteUrl: url, headers: headers, player: player)), AnimeCastResult.external);
      expect(calls.last.method, 'openExternalPlayer');
      expect(calls.last.arguments, {
        if (!android) 'player': player.name,
        'url': url.toString(),
        'referer': 'https://player.example.org:8443/video',
        'userAgent': 'Test Browser/3',
      });
    }
    debugCampusOsOverride = CampusOs.android;
    expect(
      await cast.open(
        _media(
          remoteUrl: url,
          headers: const {'Referer': 'http://127.0.0.1/internal', 'User-Agent': 'Agent\r\nCookie: sample'},
        ),
      ),
      AnimeCastResult.external,
    );
    expect(calls.last.arguments, {'url': url.toString()});
    expect(logs, isEmpty);
  });

  test('外播独立检查公网上游和 DNS，解析后会话失效不再打开应用', () async {
    debugCampusOsOverride = CampusOs.android;
    for (final remote in [
      'http://127.0.0.1:8800/private',
      'http://10.11.12.13/media',
      'http://198.18.0.1/media',
      'http://[::1]/private',
      'https://mixed.example.org/a.mp4',
      'file:///private/video.mp4',
      'https://a@cdn.example.org/video',
      'https://cdn.example.org/a.mp4#fragment',
      'https://cdn.example.org:65536/a.mp4',
      'https://cdn.example.org/a%0D%0Ainjection',
      _lease,
    ]) {
      expect(await cast.open(_media(remoteUrl: Uri.parse(remote))), AnimeCastResult.failed);
    }
    final valid = Uri.parse('https://cdn.example.org/a.mp4?sig=x');
    expect(await cast.open(_media(remoteUrl: valid, isCurrent: () => false)), AnimeCastResult.failed);
    expect(calls, isEmpty);
    expect(logs, isEmpty);
    final proxy = Uri.parse('https://proxy.example.org/a.mp4');
    expect(await cast.open(_media(remoteUrl: proxy)), AnimeCastResult.external);
  });

  test('非法协议、私有地址、越权分片和混淆端口不会下发', () async {
    for (final url in [
      'data:text/plain,abc',
      'javascript:alert(1)',
      'content://media/file',
      'file:///tmp/../video.mp4',
      'file:/tmp/video.mp4',
      'fd://4',
      'https://127.0.0.1/private.mp4',
      'https://192.168.1.1/private.mp4',
      'https://0x7f.0.0.1/private.mp4',
      'https://[::1]/private.mp4',
      'https://user@cdn.example.org/a.mp4',
      'https://cdn.example.org/a.mp4?token=demo',
      'https://cdn.example.org/token/demo.mp4',
      'https://cdn.example.org/a.mp4#fragment',
      'https://cdn.example.org/a/../private.mp4',
      'https://cdn.example.org/%2fprivate.mp4',
      'https://local.lan/a.mp4',
      'https://cdn.example.org:65536/a.mp4',
      'http://127.0.0.1:43210/0.m3u8',
      '$_lease\n',
      '$_lease?alt=1',
      _lease.replaceFirst('43210', '65536'),
      _lease.replaceFirst('43210', '0'),
      _lease.replaceFirst('0.m3u8', '0.key'),
      _lease.replaceFirst('0.m3u8', '1.ts'),
      _lease.replaceFirst('127.0.0.1', '127.0.0.1@outside.example.org'),
      _lease.replaceFirst('127.0.0.1', '127.1'),
      _lease.replaceFirst('127.0.0.1', '127.0.0.2'),
    ]) {
      expect(await cast.open(_media(url: url)), AnimeCastResult.failed);
    }
    expect(calls, isEmpty);
    expect(logs, isEmpty);
  });

  test('私有成品文件通过校验，拒绝越界、符号链接、暂存和元数据', () async {
    debugCampusOsOverride = CampusOs.android;
    final folder = await Directory(p.join(offlineRoot.path, _hash)).create(recursive: true);
    final file = await File(p.join(folder.path, 'video.mp4')).writeAsString('data');
    expect(await cast.open(_media(url: file.path)), AnimeCastResult.external);
    expect(calls.single.arguments, {'url': file.path});
    final sidecar = await File(p.join(folder.path, 'meta.json')).writeAsString('{}');
    final outside = await File(p.join(temp.path, 'video.mp4')).writeAsString('data');
    final linked = await Link(p.join(offlineRoot.path, 'b' * 64)).create(folder.path);
    final other = await Directory(p.join(offlineRoot.path, 'c' * 64)).create();
    final link = await Link(p.join(other.path, 'video.mp4')).create(outside.path);
    for (final path in [
      sidecar.path,
      outside.path,
      file.uri.toString(),
      link.path,
      p.join(folder.path, '..', _hash, 'video.mp4'),
      p.join(offlineRoot.path, '.staging', _hash, 'video.mp4'),
      p.join(linked.path, 'video.mp4'),
    ]) {
      expect(await cast.open(_media(url: path)), AnimeCastResult.failed);
    }
    expect(calls, hasLength(1));
  });

  test('鸿蒙投屏和 iOS 外播可使用离线 MP4 租约，状态同步和 AirPlay 不下发', () async {
    final folder = await Directory(p.join(offlineRoot.path, _hash)).create(recursive: true);
    final file = await File(p.join(folder.path, 'video.mp4')).writeAsString('data');
    final lease = _lease.replaceFirst('0.m3u8', '0.mp4');
    final media = _media(url: file.path, mediaUri: lease);
    expect(await cast.open(_media(mediaUri: lease)), AnimeCastResult.failed);
    for (final bad in [
      null,
      _lease,
      file.path,
      'https://cdn.example.org/0.mp4',
      lease.replaceFirst('43210', '65536'),
      lease.replaceFirst('127.0.0.1', '127.0.0.2'),
      lease.replaceFirst('0.mp4', '1.mp4'),
      '$lease?token=demo',
    ]) {
      expect(await cast.open(_media(url: file.path, mediaUri: bad)), AnimeCastResult.failed);
    }
    expect(calls, isEmpty);
    await expectLater(cast.updatePlayback(media), throwsStateError);
    await cast.updatePlayback(_media(url: file.path));
    expect((calls.single.arguments as Map<Object?, Object?>).containsKey('mediaUri'), isFalse);
    expect(await cast.open(media), AnimeCastResult.opened);
    final body = calls.last.arguments as Map<Object?, Object?>;
    expect(body['url'], file.path);
    expect(body['mediaUri'], lease);
    debugCampusOsOverride = CampusOs.android;
    expect(await cast.open(media), AnimeCastResult.external);
    expect(calls.last.arguments, {'url': file.path});
    debugCampusOsOverride = CampusOs.ios;
    expect(await cast.open(media), AnimeCastResult.opened);
    expect(calls.last.arguments, isNull);
    expect(
      await cast.open(_media(url: file.path, mediaUri: lease, player: AnimeExternalPlayer.vlc)),
      AnimeCastResult.external,
    );
    expect(calls.last.arguments, {'url': lease, 'player': 'vlc'});
    expect(await cast.open(_media(url: file.path, player: AnimeExternalPlayer.vlc)), AnimeCastResult.failed);
  });

  test('鸿蒙同步播放器状态并脱敏，切页后不接收旧会话事件', () async {
    expect(cast.syncPlayback, isTrue);
    await cast.updatePlayback(_media(title: 'Cookie: sample', subtitle: _lease));
    expect(calls.single.method, 'updatePlayback');
    final metadata = calls.single.arguments as Map<Object?, Object?>;
    final id = metadata['sessionId'] as int;
    expect(metadata, {
      'sessionId': id,
      'assetId': _hash,
      'title': '动漫',
      'subtitle': '',
      'duration': 1500000,
      'position': 2000,
      'rate': 1.5,
      'playing': true,
      'url': _lease,
    });
    expect(await cast.open(_media()), AnimeCastResult.opened);
    expect(calls.last.method, 'openCastPicker');
    expect((calls.last.arguments as Map<Object?, Object?>)['sessionId'], id);
    final states = cast.casting.toList();
    final failed = cast.failures.length;
    await emit('casting', id);
    await emit('castEnded', id);
    await emit('castFailed', id);
    final next = DeviceAnimeCast(offlineRoot: offlineRoot);
    await next.updatePlayback(_media());
    final nextId = (calls.last.arguments as Map<Object?, Object?>)['sessionId'] as int;
    expect(nextId, greaterThan(id));
    final nextStates = next.casting.toList();
    await emit('casting', id);
    await Future.wait([cast.dispose(), cast.dispose()]);
    expect(calls.last.method, 'dispose');
    expect(calls.last.arguments, {'sessionId': id});
    expect(await states, [true, false, false]);
    expect(await failed, 1);
    await emit('castFailed', id);
    await emit('casting', nextId);
    await next.dispose();
    expect(await nextStates, [true]);
    expect(calls.where((call) => call.method == 'dispose'), hasLength(2));
    expect(logs, isEmpty);
  });

  test('不可用平台、无效状态和通道失败可恢复，日志不含原始信息', () async {
    expect(await cast.open(_media(id: 'raw-cookie')), AnimeCastResult.failed);
    expect(await cast.open(_media(rate: double.nan)), AnimeCastResult.failed);
    expect(calls, isEmpty);
    result = 'unsupported';
    expect(await cast.open(_media()), AnimeCastResult.unsupported);
    result = 'failed';
    expect(await cast.open(_media()), AnimeCastResult.failed);
    await expectLater(cast.updatePlayback(_media()), throwsStateError);
    messenger.setMockMethodCallHandler(_channel, (call) async {
      if (call.method == 'dispose') return 'ok';
      throw PlatformException(code: 'error', message: _lease, details: 'raw-cookie');
    });
    expect(await cast.open(_media()), AnimeCastResult.failed);
    expect(logs.join(), isNot(contains(_lease)));
    expect(logs.join(), isNot(contains('raw-cookie')));
    await cast.dispose();
    expect(await cast.open(_media()), AnimeCastResult.failed);
  });
}
