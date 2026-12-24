import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/device/anime_ohos_media.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_ohos_media_engine.dart';

const _channel = MethodChannel('superxd/anime_ohos_media');
const _events = EventChannel('superxd/anime_ohos_media/events');
final _lease = 'http://127.0.0.1:32123/${'x' * 22}/${'y' * 22}/0.m3u8';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  late MockStreamHandlerEventSink sink;
  int listeners = 0;
  int id(MethodCall call) =>
      (call.arguments as Map<Object?, Object?>)['id'] as int;
  DeviceAnimeOhosMedia createPort() => DeviceAnimeOhosMedia(
    offlineRoot: Directory('/app/toolbox/anime/downloads'),
  );

  setUp(() {
    calls.clear();
    listeners = 0;
    debugCampusOsOverride = CampusOs.ohos;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      calls.add(call);
      return call.method == 'create' ? {'id': id(call), 'textureId': 4} : null;
    });
    messenger.setMockStreamHandler(
      _events,
      MockStreamHandler.inline(
        onListen: (_, events) {
          listeners++;
          sink = events;
        },
        onCancel: (_) => listeners--,
      ),
    );
  });

  tearDown(() {
    debugCampusOsOverride = null;
    messenger.setMockMethodCallHandler(_channel, null);
    messenger.setMockStreamHandler(_events, null);
  });

  test('只放行回环租约和私有 MP4，非鸿蒙不创建播放器', () async {
    for (final url in [
      'https://video.example.org/video.mp4',
      'file:///app/toolbox/anime/downloads/${'b' * 64}/video.mp4',
      '/app/toolbox/anime/downloads/${'b' * 64}/playlist.m3u8',
      '$_lease?token=secret',
      _lease.replaceFirst('127.0.0.1', '127.0.0.2'),
      _lease.replaceFirst('32123', '65536'),
      _lease.replaceFirst('0.m3u8', '1.ts'),
    ]) {
      await expectLater(createPort().create(url), throwsFormatException);
    }
    debugCampusOsOverride = CampusOs.ios;
    await expectLater(createPort().create(_lease), throwsFormatException);
    expect(calls, isEmpty);
    expect(listeners, 0);
  });

  test('换源共用监听，按播放会话隔离事件和指令', () async {
    final a = createPort(), b = createPort();
    final first = await a.create(_lease);
    final next = await b.create(_lease);
    expect(first['id'], isNot(next['id']));
    expect(listeners, 1);
    final aEvents = a.events.toList();
    final bEvents = b.events.toList();
    sink.success({'id': next['id'], 'position': 11});
    sink.success({'id': first['id'], 'position': 42});
    await Future<void>.delayed(Duration.zero);
    await a.dispose();
    expect(listeners, 1);
    expect((await aEvents).single['position'], 42);
    await b.command('setSuperResolution', {'enabled': true, 'id': -1});
    expect(id(calls.last), next['id']);
    await expectLater(b.command('create'), throwsArgumentError);
    await b.dispose();
    await b.dispose();
    await expectLater(b.command('play'), throwsStateError);
    expect((await bEvents).single['position'], 11);
    expect(listeners, 0);
    expect(calls.map((e) => e.method), [
      'create',
      'create',
      'dispose',
      'setSuperResolution',
      'dispose',
    ]);
  });

  test('鸿蒙内核只采用原生倍速回执，回执异常保留上次生效值', () async {
    final engine = AnimeOhosMediaEngine(createPort());
    addTearDown(engine.dispose);
    await engine.open(_lease, const {});
    final currentId = id(calls.first);
    Object? reply;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      expect(id(call), currentId);
      if (call.method == 'dispose') return null;
      expect(call.method, 'setRate');
      calls.add(call);
      return reply;
    });
    for (final (requested, applied) in [(2.5, 3), (1.05, 1), (0.95, 0.95)]) {
      reply = {'appliedRate': applied};
      await engine.setRate(requested);
      expect(
        (calls.last.arguments as Map<Object?, Object?>)['rate'],
        requested,
      );
      expect(engine.state.rate, applied);
    }
    for (final invalid in [null, '1', 0, double.nan, double.infinity, 4.01]) {
      reply = invalid == null ? null : {'appliedRate': invalid};
      await expectLater(engine.setRate(1.5), throwsFormatException);
      expect(engine.state.rate, 0.95);
    }
    final delayed = Completer<Object?>();
    reply = delayed.future;
    final pending = engine.setRate(2);
    final stopped = engine.stream.error.first;
    sink.success({'id': currentId, 'error': true, 'playing': false});
    await stopped;
    delayed.complete({'appliedRate': 2});
    await pending;
    expect(engine.state.rate, 0.95);
  });

  test('只取得纹理或片长时不把占位比例当作已识别的视频尺寸', () async {
    final engine = AnimeOhosMediaEngine(createPort());
    addTearDown(engine.dispose);
    await engine.open(_lease, const {});
    expect(engine.state.width, isNull);
    expect(engine.state.height, isNull);
    final currentId = id(calls.first);
    final size = engine.stream.width.firstWhere((width) => width == 640);
    sink.success({'id': currentId, 'width': 640, 'height': 360});
    await size;
    expect(engine.state.width, 640);
    expect(engine.state.height, 360);
  });

  test('打开期间撤销即释放，不等待迟到的创建回执', () async {
    final pending = Completer<Object?>();
    final started = Completer<void>();
    final player = createPort();
    messenger.setMockMethodCallHandler(_channel, (call) async {
      calls.add(call);
      if (call.method == 'create') {
        started.complete();
        return pending.future;
      }
      return null;
    });
    final check = expectLater(player.create(_lease), throwsStateError);
    await started.future;
    await player.dispose();
    await check;
    expect(calls.map((e) => e.method), ['create', 'dispose']);
    expect(listeners, 0);
    pending.complete({'id': id(calls.first), 'textureId': 2});
  });

  test('原生初始化超时收回会话和事件监听', () async {
    final pending = Completer<Object?>();
    messenger.setMockMethodCallHandler(_channel, (call) async {
      calls.add(call);
      if (call.method == 'create') return pending.future;
      return null;
    });
    await runZoned(
      () => expectLater(
        createPort().create(_lease),
        throwsA(isA<TimeoutException>()),
      ),
      zoneSpecification: ZoneSpecification(
        createTimer: (self, parent, zone, duration, fn) => parent.createTimer(
          zone,
          duration.inSeconds >= 40 ? Duration.zero : duration,
          fn,
        ),
      ),
    );
    expect(calls.map((e) => e.method), ['create', 'dispose']);
    expect(listeners, 0);
    pending.complete(null);
  });

  test('回执属于其他会话时释放原纹理', () async {
    messenger.setMockMethodCallHandler(_channel, (call) async {
      calls.add(call);
      return call.method == 'create' ? {'id': -1, 'textureId': 6} : null;
    });
    await expectLater(createPort().create(_lease), throwsStateError);
    expect(calls.map((e) => e.method), ['create', 'dispose']);
    expect(id(calls.first), id(calls.last));
    expect(listeners, 0);
  });
}
