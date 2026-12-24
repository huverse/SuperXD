import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/gateway/anime/anime_syncplay_client.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_syncplay_sheet.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';

const _first = AnimeEpisode(subjectId: 'show', seasonId: 's1', episodeId: 'ep1', title: '第一集');
const _second = AnimeEpisode(subjectId: 'show', seasonId: 's1', episodeId: 'ep2', title: '第二集');
const _identity = (subjectId: 'show', episodeId: 'ep1', cutDurationMs: 60000);

// 组合根拿到 workspace.openSyncPlay 的客户端后可以直接用这组适配。传输层仍只依赖原协议实现。
AnimeSyncplayRoom _adapt(AnimeSyncPlayClient client) => AnimeSyncplayRoom(
  connect: client.connect,
  configureFile: client.configureFile,
  close: client.close,
  sendChat: client.sendChat,
  rttMs: () => client.rttMs,
  updatePlayback: client.updatePlayback,
  setIdentity: (id) => client.setIdentity(
    SyncPlayIdentity(subjectId: id.subjectId, episodeId: id.episodeId, cutDurationMs: id.cutDurationMs),
  ),
  takeInvitation: (title, episode) => SyncPlayInvitation(room: client.room, title: title, episode: episode).take(),
  chats: client.chats.map((chat) => (username: chat.username, message: chat.message)),
  events: client.events.map((e) {
    final id = e.identity;
    return AnimeRoomEvent(
      AnimeRoomSignal.values.byName(e.type.name),
      username: e.username,
      positionMs: e.positionMs,
      paused: e.paused,
      doSeek: e.doSeek,
      speed: e.speed,
      users: e.users,
      identity: id == null ? null : (subjectId: id.subjectId, episodeId: id.episodeId, cutDurationMs: id.cutDurationMs),
    );
  }),
);

class _PlayingRoom {
  final events = StreamController<AnimeRoomEvent>.broadcast(sync: true);
  final chats = StreamController<AnimeRoomChat>.broadcast(sync: true);
  final sent = <String>[];
  final servers = <Uri>[];
  final episodes = <AnimeEpisode>[];
  final updates = <({int ms, bool seek, bool remote, bool paused})>[];
  final announcements = <AnimeRoomIdentity>[];
  Duration duration = const Duration(minutes: 1);
  Duration position = Duration.zero;
  bool playing = false, closed = false;
  double rate = 1;
  double? appliedRate;
  final clocks = <double>[];
  Completer<void>? openWait;
  Completer<void>? seekWait;
  Completer<void>? rateWait;
  Completer<void>? updateWait;
  Completer<void>? identityWait;
  bool asyncEvents = false;

  late final AnimeSyncplayController controller = AnimeSyncplayController(
    open: _open,
    title: '合成番剧',
    episode: _first,
    state: () => CinemaEngineState(duration: duration, position: position, playing: playing, rate: rate),
    seek: (value) async {
      position = value;
      await controller.updatePlayback(doSeek: true);
      await seekWait?.future;
    },
    setPlaying: (value) async {
      playing = value;
      await controller.updatePlayback();
    },
    setRate: (value) async {
      await rateWait?.future;
      rate = appliedRate ?? value;
    },
  );

  Future<AnimeSyncplayRoom> _open({
    required Uri endpoint,
    required String username,
    required String room,
    required AnimeRoomIdentity identity,
    String? password,
  }) async {
    announcements.add(identity);
    servers.add(endpoint);
    await openWait?.future;
    return AnimeSyncplayRoom(
      events: asyncEvents ? events.stream.asyncMap((event) async => event) : events.stream,
      chats: chats.stream,
      rttMs: () => 23.7,
      connect: () async {
        events.add(AnimeRoomEvent(AnimeRoomSignal.connected, username: username));
      },
      close: () async {
        closed = true;
      },
      configureFile: (_, episode) => episodes.add(episode),
      setIdentity: (id) async {
        announcements.add(id);
        await identityWait?.future;
      },
      sendChat: (text) async => sent.add(text),
      updatePlayback:
          ({
            required positionMs,
            required paused,
            required rate,
            required buffering,
            required doSeek,
            required fromRemote,
          }) async {
            clocks.add(rate);
            updates.add((ms: positionMs, paused: paused, seek: doSeek, remote: fromRemote));
            await updateWait?.future;
          },
      takeInvitation: (title, episode) => SyncPlayInvitation(room: room, title: title, episode: episode).take(),
    );
  }

  void correctRate() => events.add(
    const AnimeRoomEvent(AnimeRoomSignal.playback, identity: _identity, positionMs: 500, paused: false, speed: .95),
  );

  Future<void> join({String address = 'syncplay://room.example.org'}) =>
      controller.join(address: address, username: '甲', room: '测试房间', password: 'fixture-only');

  void remote({AnimeRoomIdentity? identity = _identity, int positionMs = 5432, bool paused = false}) {
    events.add(
      AnimeRoomEvent(
        AnimeRoomSignal.playback,
        identity: identity,
        positionMs: positionMs,
        paused: paused,
        doSeek: true,
      ),
    );
  }

  Future<void> dispose() async {
    controller.dispose();
    await events.close();
    await chats.close();
  }
}

void main() => registerSyncplayTests();

void registerSyncplayTests() {
  group('播放页一起看', () {
    late _PlayingRoom fixture;
    setUp(() => fixture = _PlayingRoom());
    tearDown(() => fixture.dispose());

    test('SyncPlay 原客户端可直接适配，工作区拒绝联网时无明文回退', () async {
      final client = AnimeSyncPlayClient(
        endpoint: Uri.parse('tls://room.example.org'),
        username: '甲',
        room: '合成房间',
        identity: SyncPlayIdentity(subjectId: 'show', episodeId: 'ep1', cutDurationMs: 60000),
        onBeforeConnect: () => false,
      );
      final adapter = _adapt(client);
      addTearDown(adapter.close);
      expect(adapter.takeInvitation('番剧', '第一集')['room'], '合成房间');
      await expectLater(adapter.connect(), throwsA(isA<SyncPlayException>()));
      expect(client.connected, isFalse);
    });

    test('拒绝明文、凭据和带路径的地址，允许 TLS 升级握手', () async {
      for (final address in ['tcp://192.168.1.1', 'tls://guest@room.example.org', 'https://room.example.org/x']) {
        await fixture.join(address: address);
        expect(fixture.controller.warning, contains('TLS'));
      }
      expect(fixture.announcements, isEmpty);
      await fixture.join();
      expect(fixture.controller.connected, isTrue);
      expect(fixture.announcements, [_identity]);
      expect(fixture.controller.warning, isNull);
    });

    test('取消连接后迟到的客户端立即关闭，不订阅房间', () async {
      fixture.openWait = Completer<void>();
      final pending = fixture.join();
      await fixture.controller.leave();
      fixture.openWait!.complete();
      await pending;
      expect(fixture.closed, isTrue);
      expect(fixture.events.hasListener, isFalse);
      expect(fixture.controller.connected, isFalse);
    });

    test('剪辑不同、身份缺失和错集均拦截，不能触发跳转或暂停', () async {
      await fixture.join();
      for (final identity in <AnimeRoomIdentity?>[
        (subjectId: 'show', episodeId: 'ep1', cutDurationMs: 59000),
        (subjectId: 'show', episodeId: 'ep2', cutDurationMs: 60000),
        null,
      ]) {
        fixture.remote(identity: identity);
        expect(fixture.controller.warning, contains('剪辑不同'));
      }
      expect(fixture.position, Duration.zero);
      expect(fixture.playing, isFalse);
    });

    test('同片跟播按毫秒跳转，远端操作只回填时钟，本机操作正常发送', () async {
      await fixture.join();
      fixture.remote();
      await Future<void>.delayed(Duration.zero);
      expect(fixture.position.inMilliseconds, 5432);
      expect(fixture.playing, isTrue);
      expect(fixture.updates.every((entry) => entry.remote), isTrue);
      expect(fixture.updates.last, (ms: 5432, paused: false, seek: false, remote: true));
      fixture.position = const Duration(seconds: 21);
      await fixture.controller.updatePlayback(doSeek: true);
      expect(fixture.updates.last, (ms: 21000, paused: false, seek: true, remote: false));
    });

    test('换源期间挂起跟播，同一剪辑保留连接，换集重新声明身份', () async {
      await fixture.join();
      fixture.controller.suspend();
      fixture.remote();
      await fixture.controller.resume(_first);
      expect(fixture.position, Duration.zero);
      expect(fixture.announcements, hasLength(1));
      fixture.controller.suspend();
      fixture.duration = const Duration(seconds: 56);
      await fixture.controller.resume(_second);
      fixture.remote();
      expect(fixture.position, Duration.zero);
      expect(fixture.announcements.last, (subjectId: 'show', episodeId: 'ep2', cutDurationMs: 56000));
      expect(fixture.episodes, [_first, _second]);
      expect(fixture.closed, isFalse);
    });

    test('远端跳转未结束时退出，迟到的完成事件不能再切换播放状态', () async {
      await fixture.join();
      fixture.seekWait = Completer<void>();
      fixture.remote();
      await fixture.controller.leave();
      fixture.seekWait!.complete();
      await Future<void>.delayed(Duration.zero);
      expect(fixture.playing, isFalse);
      expect(fixture.closed, isTrue);
      await expectLater(fixture.controller.sendChat('消息'), throwsStateError);
    });

    test('可反复使用的链接只含公开服务器、连接方式和房间，支持一键加入', () async {
      for (final (address, mode) in [('room.example.org:8999', 'starttls'), ('tls://room.example.org:8999', 'tls')]) {
        await fixture.join(address: address);
        final link = fixture.controller.invitation();
        expect(link, fixture.controller.invitation());
        final uri = Uri.parse(link);
        expect(uri.scheme, 'syncplay');
        expect(uri.host, 'room.example.org');
        expect(uri.port, 8999);
        expect(uri.queryParameters, {'room': '测试房间', if (mode != 'starttls') 'transport': mode});
        expect(link, isNot(contains('fixture-only')));
        await fixture.controller.leave();
        await fixture.controller.join(address: link, username: '乙', room: '');
        expect(fixture.controller.connected, isTrue);
        expect(fixture.servers.last, Uri.parse('$mode://room.example.org:8999'));
        expect(fixture.controller.invitation(), link);
        await fixture.controller.leave();
      }
    });

    test('邀请不能静默降级、夹带密码、重复参数或指向内网', () async {
      for (final address in [
        'syncplay://room.example.org:8999?room=one&transport=tcp',
        'syncplay://room.example.org:8999?room=one&password=fixture',
        'syncplay://room.example.org:8999?room=one&room=two',
        'syncplay://room.example.org:8999?room=%74oken%3Dexample',
        'syncplay://127.0.0.1:8999?room=one',
        'syncplay://room.example.org:9999999999999999999999999999?room=one',
      ]) {
        await fixture.controller.join(address: address, username: '乙', room: '');
        expect(fixture.controller.connected, isFalse, reason: address);
      }
      expect(fixture.servers, isEmpty);
    });

    testWidgets('粘贴明文邀请只预填，显式打开 TCP 后清掉密码并连接', (tester) async {
      const link = 'syncplay://room.example.org:9876?room=one&transport=tcp';
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          home: const Scaffold(body: Text('播放画面')),
        ),
      );
      unawaited(fixture.controller.show(tester.element(find.text('播放画面'))));
      await tester.pumpAndSettle();
      final fields = find.byType(TextField);
      await tester.enterText(fields.at(0), link);
      await tester.enterText(fields.at(1), '乙');
      await tester.enterText(fields.at(2), 'fixture-only');
      expect(tester.widget<TextField>(fields.at(3)).controller!.text, 'one');
      expect(fixture.servers, isEmpty);
      for (final action in ['使用明文 TCP', '加入房间']) {
        final button = find.text(action);
        await tester.ensureVisible(button);
        await tester.pumpAndSettle();
        await tester.tap(button);
        await tester.pumpAndSettle();
      }
      expect(fixture.servers.single, Uri.parse('tcp://room.example.org:9876'));
      expect(fixture.controller.invitation(), link);
      expect(fixture.controller.invitationCard, throwsStateError);
      expect(find.textContaining('明文 TCP 已连接'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    test('重连期间拦截聊天和播放命令，恢复后按新片长纠偏', () async {
      await fixture.join();
      fixture.events.add(const AnimeRoomEvent(AnimeRoomSignal.reconnecting));
      fixture.remote();
      expect(fixture.position, Duration.zero);
      await expectLater(fixture.controller.sendChat('暂存'), throwsStateError);
      fixture.controller.suspend();
      fixture.duration = const Duration(seconds: 58);
      await fixture.controller.resume(_second);
      fixture.events.add(const AnimeRoomEvent(AnimeRoomSignal.connected));
      await Future<void>.delayed(Duration.zero);
      expect(fixture.announcements.last, (subjectId: 'show', episodeId: 'ep2', cutDurationMs: 58000));
      fixture.events.add(
        AnimeRoomEvent(
          AnimeRoomSignal.playback,
          identity: fixture.announcements.last,
          positionMs: 700,
          paused: false,
          speed: 1.05,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(fixture.position, Duration.zero);
      expect(fixture.rate, 1.05);
      expect(fixture.sent, isEmpty);
      await fixture.controller.leave();
      expect(fixture.rate, 1);
    });

    test('跟播跳转等待期间只应用最新建议', () async {
      await fixture.join();
      fixture.seekWait = Completer<void>();
      fixture.remote();
      fixture.remote(positionMs: 10, paused: true);
      fixture.remote(positionMs: 32100);
      fixture.seekWait!.complete();
      await Future<void>.delayed(Duration.zero);
      expect(fixture.position.inMilliseconds, 32100);
      expect(fixture.updates.any((entry) => entry.ms == 10), isFalse);
      expect(fixture.playing, isTrue);
    });

    for (final signal in [
      AnimeRoomSignal.disconnected,
      AnimeRoomSignal.reconnecting,
      AnimeRoomSignal.error,
      AnimeRoomSignal.mismatch,
    ]) {
      test('收到 ${signal.name} 时撤销临时纠偏，恢复用户原倍速', () async {
        fixture.rate = 1.5;
        await fixture.join();
        fixture.correctRate();
        await Future<void>.delayed(Duration.zero);
        expect(fixture.rate, .95);
        fixture.events.add(AnimeRoomEvent(signal));
        await Future<void>.delayed(Duration.zero);
        expect(fixture.rate, 1.5);
      });
    }

    test('断线时纠偏尚在内核排队，迟到也应撤销', () async {
      fixture.rateWait = Completer<void>();
      await fixture.join();
      fixture.correctRate();
      await Future<void>.delayed(Duration.zero);
      fixture.events.add(const AnimeRoomEvent(AnimeRoomSignal.error));
      fixture.rateWait!.complete();
      await Future<void>.delayed(Duration.zero);
      expect(fixture.rate, 1);
    });

    test('离散倍速按内核回读校时，临时纠偏结束恢复原速并静默回填', () async {
      fixture.rate = 2;
      await fixture.join();
      expect(fixture.clocks, [2]);
      fixture.appliedRate = 1;
      fixture.correctRate();
      await Future<void>.delayed(Duration.zero);
      expect(fixture.clocks.last, 1);
      fixture.appliedRate = null;
      fixture.remote();
      await Future<void>.delayed(Duration.zero);
      expect(fixture.rate, 2);
      expect(fixture.clocks.last, 2);
      expect(fixture.updates.every((value) => value.remote), isTrue);
    });

    test('断线前用户手动切到其他倍速，保留选择', () async {
      await fixture.join();
      fixture.correctRate();
      await Future<void>.delayed(Duration.zero);
      fixture.rate = 2;
      fixture.events.add(const AnimeRoomEvent(AnimeRoomSignal.disconnected));
      await Future<void>.delayed(Duration.zero);
      expect(fixture.rate, 2);
    });

    test('恢复同集时丢弃挂起前尚在异步事件流中的跳转', () async {
      fixture.asyncEvents = true;
      await fixture.join();
      await Future<void>.delayed(Duration.zero);
      fixture.remote();
      fixture.controller.suspend();
      await fixture.controller.resume(_first);
      expect(fixture.playing, isFalse);
      expect(fixture.position, Duration.zero);
      fixture.remote(positionMs: 100);
      await Future<void>.delayed(Duration.zero);
      expect(fixture.position.inMilliseconds, 100);
    });

    test('重连后旧进度回执失败不显示错误', () async {
      await fixture.join();
      final old = fixture.updateWait = Completer<void>();
      final pending = fixture.controller.updatePlayback();
      fixture.updateWait = null;
      fixture.events.add(const AnimeRoomEvent(AnimeRoomSignal.reconnecting));
      fixture.events.add(const AnimeRoomEvent(AnimeRoomSignal.connected));
      old.completeError(StateError('旧回执'));
      await pending;
      expect(fixture.controller.connected, isTrue);
      expect(fixture.controller.warning, isNull);
    });

    test('同一房间内新操作已成功，迟到的旧进度错误不再覆盖', () async {
      await fixture.join();
      final old = fixture.updateWait = Completer<void>();
      final pending = fixture.controller.updatePlayback();
      fixture.updateWait = null;
      await fixture.controller.updatePlayback(doSeek: true);
      old.completeError(StateError('旧进度'));
      await pending;
      expect(fixture.controller.warning, isNull);
    });

    test('同一剪辑再次恢复，上一轮身份声明失败不踢出新房间', () async {
      await fixture.join();
      fixture.controller.suspend();
      final old = fixture.identityWait = Completer<void>();
      final pending = fixture.controller.resume(_second);
      await Future<void>.delayed(Duration.zero);
      expect(fixture.announcements.last.episodeId, 'ep2');
      fixture.identityWait = null;
      fixture.controller.suspend();
      await fixture.controller.resume(_second);
      old.completeError(StateError('旧回执'));
      await pending;
      expect(fixture.controller.connected, isTrue);
      expect(fixture.controller.warning, isNull);
    });

    testWidgets('创建房间自动生成房间名，退出再入房不带上次密码', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          home: const Scaffold(body: Text('播放画面')),
        ),
      );
      unawaited(fixture.controller.show(tester.element(find.text('播放画面'))));
      await tester.pumpAndSettle();
      final fields = find.byType(TextField);
      await tester.enterText(fields.at(0), 'tls://room.example.org');
      await tester.enterText(fields.at(1), '甲');
      await tester.enterText(fields.at(2), 'fixture-only');
      await tester.ensureVisible(find.text('创建房间'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('创建房间'));
      await tester.pumpAndSettle();
      expect(fixture.controller.connected, isTrue);
      expect(find.textContaining('房间「SXD-'), findsOneWidget);
      await tester.tap(find.text('退出房间'));
      await tester.pumpAndSettle();
      expect(fixture.closed, isTrue);
      expect(tester.widget<TextField>(fields.at(2)).controller!.text, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('面板展示 RTT、成员与错片，房间聊天与播放指令分离', (tester) async {
      await fixture.join();
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          home: Scaffold(
            body: Builder(
              builder: (context) =>
                  TextButton(onPressed: () => fixture.controller.show(context), child: const Text('面板')),
            ),
          ),
        ),
      );
      await tester.tap(find.text('面板'));
      await tester.pumpAndSettle();
      fixture.events.add(const AnimeRoomEvent(AnimeRoomSignal.users, users: ['乙']));
      fixture.events.add(const AnimeRoomEvent(AnimeRoomSignal.mismatch));
      fixture.chats.add((username: '乙', message: '{"seek":32000}'));
      await tester.pumpAndSettle();
      expect(find.textContaining('RTT 24 ms'), findsOneWidget);
      expect(find.textContaining('甲、乙'), findsOneWidget);
      expect(find.textContaining('剪辑不同'), findsOneWidget);
      expect(find.text('乙'), findsOneWidget);
      expect(find.text('{"seek":32000}'), findsOneWidget);
      expect(fixture.position, Duration.zero);
      await tester.enterText(find.byType(TextField), '只发到房间');
      await tester.tap(find.byTooltip('发送到房间'));
      await tester.pumpAndSettle();
      expect(fixture.sent, ['只发到房间']);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });
}
