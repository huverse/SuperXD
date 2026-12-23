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
    cast = DeviceAnimeCast(offlineRoot: offlineRoot);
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

  test('安卓只把回环租约或无凭据的公开地址交给选择器，其他平台不误调', () async {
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

  test('仅鸿蒙离线 MP4 投屏可使用额外回环租约，状态同步和其他平台不下发', () async {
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
