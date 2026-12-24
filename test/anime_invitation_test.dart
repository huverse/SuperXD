import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/feature_flags.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/domain/share_card.dart';
import 'package:superxd/page/conversation_page.dart';
import 'package:superxd/social/friend_messaging.dart';
import 'package:superxd/social/social_store.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_page.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_syncplay_sheet.dart';
import 'package:superxd/toolbox/toolbox_catalog.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

import 'anime_player_flow.dart';
import 'anime_ui_support.dart';

final _invite = AnimeSyncPlayShare(
  host: 'sync.example.com',
  port: 8999,
  startTls: true,
  room: '合成房间',
  title: flowSubject.displayTitle,
  episodeId: flowEpisode.episodeId,
  episodeLabel: flowEpisode.title,
);

class _Messages extends Fake with ChangeNotifier implements FriendMessaging {
  @override
  List<SocialFriend> get friends => const [];

  @override
  Future<List<SocialMessage>> conversation(String friendId) async => [
    SocialMessage(
      id: 'test',
      friendId: friendId,
      outgoing: false,
      state: MessageState.received,
      createTime: '2026-12-24T00:00:00Z',
      card: decodeShareCard(encodeShareCard(_invite)),
    ),
  ];
}

class _Library extends FakeAnimeWorkspace implements AnimeGatewayPort {
  bool closed = false;

  @override
  Future<List<AnimeWatchProgress>> listHistory({String keyword = '', int offset = 0, int limit = 50}) async => [
    for (final episode in ['ep2', flowEpisode.episodeId])
      AnimeWatchProgress(
        subjectId: flowSubject.subjectId,
        subject: flowSubject,
        episodeId: episode,
        episodeTitle: episode == flowEpisode.episodeId ? flowEpisode.title : '第二集',
        updatedAt: DateTime.utc(2026),
      ),
  ];

  @override
  Future<void> close() async => closed = true;
}

class _Gate implements FeatureGate {
  bool enabled = false;
  final _events = StreamController<void>.broadcast();
  @override
  Stream<void> get changes => _events.stream;
  @override
  bool isOn(FeatureFlag flag) => flag == animeFlag && enabled;
}

class _Network extends ChangeNotifier implements NetworkPolicy {
  bool local = true;
  @override
  bool allows(NetworkService service) => !local || service != NetworkService.animeSync;
  void online() {
    local = false;
    notifyListeners();
  }
}

void main() {
  testWidgets('好友与面对面会话经动漫门禁打开邀请，仅本机拦截，选择对应历史才启动播放', (tester) async {
    final gate = _Gate();
    final network = _Network();
    final library = _Library();
    final messages = _Messages();
    final requests = <AnimePlayLaunchRequest>[];
    final runtime = ToolboxRuntime(
      catalog: toolboxCatalog,
      features: gate,
      network: network,
      openAnimeGatewayWorkspace: () async => library,
      openAnimePlayer: (_, service, request) async {
        expect(service.invitation?.endpoint, _invite.endpoint);
        requests.add(request);
      },
    );
    addTearDown(gate._events.close);
    addTearDown(runtime.close);
    final open = runtime.module('cinema')!.openShared!;
    expect(open(_invite), isNull);
    gate.enabled = true;
    await animePump(
      tester,
      ConversationPage(
        social: messages,
        friendId: 'friend',
        openAnimeInvite: (context, card) =>
            Navigator.of(context).push(CampusPageRoute<void>(name: 'AnimeShellPage', builder: (_) => open(card)!)),
      ),
    );
    await tester.tap(find.text('打开邀请'));
    await tester.pumpAndSettle();
    expect(find.text('仅本机模式下无法加入房间'), findsOneWidget);
    expect(find.text('搜索番剧'), findsNothing);
    network.online();
    await tester.pumpAndSettle();
    expect(find.text('搜索番剧'), findsOneWidget);
    expect(requests, isEmpty);
    final rows = find.byType(ListTile);
    expect(rows, findsOneWidget);
    await tester.tap(rows);
    await tester.pumpAndSettle();
    expect(requests.single.episode.episodeId, _invite.episodeId);
    gate.enabled = false;
    gate._events.add(null);
    await tester.pumpAndSettle();
    expect(library.closed, isTrue);
    expect(find.text('打开邀请'), findsOneWidget);
  });

  testWidgets('邀请只接受同番同集，其他番相同集号、同番其他集均不会进入播放器', (tester) async {
    final other = AnimeSubject(subjectId: 'other', title: '另一部番剧', updatedAt: DateTime.utc(2026));
    final requests = <AnimePlayLaunchRequest>[];
    final service = AnimeService(
      workspace: _Library(),
      invitation: _invite,
      onOpenPlayer: (value) async => requests.add(value),
    );
    await animePump(tester, const Scaffold(body: Text('选集')));
    final context = tester.element(find.text('选集'));
    for (final (subject, id) in [(other, flowEpisode.episodeId), (flowSubject, 'ep2')]) {
      await service.openPlayer(context, AnimePlayLaunchRequest(subject: subject, episodeId: id, sourceId: 'a'));
      await tester.pump();
    }
    expect(requests, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    await service.close();
  });

  for (final scenario in ['提交实际剧集身份', '剪辑变化拒绝连接', '退后台再回前台拒绝旧确认']) {
    testWidgets('播放器只预填邀请，取消不入房，确认时$scenario', (tester) async {
      final flow = FlowFixture();
      final events = StreamController<AnimeRoomEvent>.broadcast();
      addTearDown(events.close);
      final joined = <AnimeRoomIdentity>[];
      await animePump(
        tester,
        AnimePlayerPage(
          args: flow.args(),
          workspace: flow.workspace,
          createEngine: flow.createEngine,
          setAwake: flow.setAwake,
          invitation: _invite,
          openSyncplay: ({required endpoint, required username, required room, required identity, password}) async {
            expect(endpoint, _invite.endpoint);
            expect(room, _invite.room);
            expect(username, '测试观众');
            expect(password, isNull);
            joined.add(identity);
            return AnimeSyncplayRoom(
              events: events.stream,
              chats: const Stream.empty(),
              rttMs: () => 8,
              connect: () async => events.add(const AnimeRoomEvent(AnimeRoomSignal.connected)),
              close: () async {},
              sendChat: (_) async {},
              setIdentity: (_) async {},
              updatePlayback: ({
                required positionMs,
                required paused,
                required doSeek,
                required fromRemote,
                required rate,
                required buffering,
              }) async {},
              takeInvitation: (_, _) => const {},
            );
          },
        ),
        width: 480,
        height: 960,
        scale: 1,
      );
      final fields = find.byType(TextField);
      expect(tester.widget<TextField>(fields.first).controller!.text, _invite.endpoint.toString());
      expect(tester.widget<TextField>(fields.at(1)).controller!.text, isEmpty);
      expect(tester.widget<TextField>(fields.at(2)).controller!.text, isEmpty);
      expect(tester.widget<TextField>(fields.at(3)).controller!.text, _invite.room);
      expect(joined, isEmpty);
      await tester.enterText(fields.at(1), '测试观众');
      Future<void> join() async {
        final target = find.text('加入房间');
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      await join();
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(joined, isEmpty);
      await join();
      if (scenario == '剪辑变化拒绝连接') {
        flow.engine.correctDuration(const Duration(minutes: 30));
        await tester.pump();
      } else if (scenario == '退后台再回前台拒绝旧确认') {
        for (final state in [
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]) {
          tester.binding.handleAppLifecycleStateChanged(state);
          await tester.pump();
        }
      }
      await tester.tap(find.text('确认加入'));
      await tester.pumpAndSettle();
      if (scenario != '提交实际剧集身份') {
        expect(joined, isEmpty);
      } else {
        expect(joined.single, (
          subjectId: flowSubject.subjectId,
          episodeId: flowEpisode.episodeId,
          cutDurationMs: flow.engine.duration.inMilliseconds,
        ));
        expect(find.text('退出房间'), findsOneWidget);
      }
      await flow.close(tester);
    });
  }
}
