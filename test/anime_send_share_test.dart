import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/share_card.dart';
import 'package:superxd/gateway/anime/anime_syncplay_client.dart';
import 'package:superxd/theme/native_glass.dart';
import 'package:superxd/toolbox/cinema/anime/anime_follow_view.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_share_sheet.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_syncplay_sheet.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';

import 'anime_ui_support.dart';
import 'text_fit_support.dart';

class _Follows extends FakeAnimeWorkspace implements AnimeWatchListPort {
  int progressReads = 0;

  @override
  Future<AnimeWorkspaceStats> stats() async => const AnimeWorkspaceStats(followCount: 2, watchingCount: 2);

  @override
  Future<List<AnimeFollowRecord>> listFollows([AnimeFollowQuery query = const AnimeFollowQuery()]) async => [
    for (final id in [42, 43])
      AnimeFollowRecord(
        subjectId: 'bgm:$id',
        status: AnimeFollowStatus.watching,
        updatedAt: DateTime.utc(2026),
        comment: '私密短评',
        subject: AnimeSubject(
          subjectId: 'bgm:$id',
          title: '测试番剧$id',
          bangumiId: id,
          totalEpisodes: 12,
          coverUrl: 'https://example.org/poster?token=private',
          updatedAt: DateTime.utc(2026),
        ),
      ),
  ];

  @override
  Future<Map<String, int>> countCompletedEpisodes(Set<String> subjectIds) async {
    progressReads++;
    expect(subjectIds, {'bgm:42'});
    return {'bgm:42': 3};
  }
}

void main() {
  for (final os in [CampusOs.android, CampusOs.ios, CampusOs.ohos]) {
    testWidgets('$os 番单只分享勾选项，私信与系统分享复用预览', (tester) async {
      debugCampusOsOverride = os;
      debugCampusOhosOverride = os == CampusOs.ohos;
      final messenger = tester.binding.defaultBinaryMessenger;
      final channel = MethodChannel(os == CampusOs.ohos ? 'superxd/share_kit' : 'superxd/toolbox_files');
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return true;
      });
      addTearDown(() {
        debugCampusOsOverride = null;
        debugCampusOhosOverride = null;
        messenger.setMockMethodCallHandler(channel, null);
      });
      ShareCard? sent;
      final service = AnimeService(workspace: _Follows(), shareCard: (_, card) async => sent = card);
      await service.load();
      await animePump(tester, AnimeFollowView(service: service));
      await tester.tap(find.byTooltip('更多操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('分享番单'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, '测试番剧42'));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('预览番单'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('面对面蓝牙 / 好友分享'));
      await tester.pumpAndSettle();
      final card = sent! as AnimeWatchListShare;
      expect(card.items.single.watchedEpisodes, 3);
      expect(card.items.single.referenceUrl, 'https://bgm.tv/subject/42');
      final text = card.toPublicShareText();
      expect(text, isNot(contains('私密短评')));
      expect(text, isNot(contains('token')));
      expect(find.text(text), findsOneWidget);
      expect(scanTexts(tester).where((issue) => issue.kind.contains('clip')), isEmpty);
      await tester.tap(find.textContaining('系统分享'));
      await tester.pumpAndSettle();
      if (os == CampusOs.ohos) {
        expect(calls.singleWhere((call) => call.method == 'setKnockPayload').arguments['content'], text);
        expect(calls.singleWhere((call) => call.method == 'share').arguments['content'], text);
      } else {
        expect(calls.single.method, 'shareText');
        expect(calls.single.arguments, {'text': text});
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await service.close();
      if (os == CampusOs.ohos) expect(calls.last.method, 'clearKnockPayload');
    });
  }

  testWidgets('追番长按分享只带入已选记录，退出弹层后仍可接着多选', (tester) async {
    final service = AnimeService(workspace: _Follows());
    expect(await service.load(), isTrue);
    await animePump(tester, AnimeFollowView(service: service));
    await tester.longPress(find.byKey(const ValueKey('bgm:42')));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('分享'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(ListTile, '测试番剧42'), findsOneWidget);
    expect(find.widgetWithText(ListTile, '测试番剧43'), findsNothing);
    expect(find.text('已选 1 / 20 部'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('预览番单'), findsNothing);
    expect(find.text('已选 1 部'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('bgm:43')));
    await tester.pumpAndSettle();
    expect(find.text('已选 2 部'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await service.close();
  });

  testWidgets('多选分享排除没有番剧库编号的条目，无痕时不读取完播集数，撤回关闭两层弹层', (tester) async {
    final workspace = _Follows();
    final service = AnimeService(workspace: workspace);
    expect(await service.load(), isTrue);
    expect(await service.setIncognito(true), isTrue);
    await animePump(tester, const Scaffold());
    final stamp = DateTime.utc(2026);
    unawaited(
      showAnimeWatchListSheet(
        tester.element(find.byType(Scaffold)),
        service,
        selected: [
          service.follows.first,
          AnimeFollowRecord(
            subjectId: 'local:1',
            subject: AnimeSubject(subjectId: 'local:1', title: '手动番剧', updatedAt: stamp),
            status: AnimeFollowStatus.watching,
            updatedAt: stamp,
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('1 部没有番剧库编号，无法分享'), findsOneWidget);
    expect(find.text('已选 1 / 20 部'), findsOneWidget);
    expect(find.text('测试番剧43'), findsNothing);
    expect(find.text('手动番剧'), findsNothing);
    await tester.tap(find.text('预览番单'));
    await tester.pumpAndSettle();
    expect(workspace.progressReads, 0);
    expect(find.textContaining('0/12 集'), findsOneWidget);
    expect(find.textContaining('手动番剧'), findsNothing);
    service.dismissPages();
    await tester.pumpAndSettle();
    expect(find.text('复制番单'), findsNothing);
    expect(find.text('预览番单'), findsNothing);
    await service.close();
  });

  testWidgets('多选分享超过上限时保留全部候选，取消后可换选其他条目', (tester) async {
    final service = AnimeService(workspace: _Follows());
    expect(await service.load(), isTrue);
    await animePump(tester, const Scaffold(), width: 320);
    final stamp = DateTime.utc(2026);
    unawaited(
      showAnimeWatchListSheet(
        tester.element(find.byType(Scaffold)),
        service,
        selected: [
          for (var i = 1; i <= 21; i++)
            AnimeFollowRecord(
              subjectId: 'bgm:$i',
              subject: AnimeSubject(subjectId: 'bgm:$i', title: '番剧$i', bangumiId: i, updatedAt: stamp),
              status: AnimeFollowStatus.watching,
              updatedAt: stamp,
            ),
        ],
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('已预选前 20 部，可调整选择'), findsOneWidget);
    expect(find.text('已选 20 / 20 部'), findsOneWidget);
    await tester.tap(find.text('番剧1'));
    await tester.pumpAndSettle();
    expect(find.text('已选 19 / 20 部'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('番剧21'), 200);
    await tester.pumpAndSettle();
    await tester.tap(find.text('番剧21'));
    await tester.pumpAndSettle();
    expect(find.text('已选 20 / 20 部'), findsOneWidget);
    expect(scanTexts(tester).where((issue) => issue.kind.contains('clip')), isEmpty);
    service.dismissPages();
    await tester.pumpAndSettle();
    await service.close();
  });

  test('一起看邀请来自当前房间，省略密码与昵称，退出后不可再生成', () async {
    final events = StreamController<AnimeRoomEvent>.broadcast(sync: true);
    final controller = AnimeSyncplayController(
      title: '测试番剧',
      episode: const AnimeEpisode(episodeId: 'ep:main:1', subjectId: 'bgm:42', seasonId: 's1', title: '第一集'),
      state: () => const CinemaEngineState(duration: Duration(minutes: 24)),
      seek: (_) async {},
      setPlaying: (_) async {},
      setRate: (_) async {},
      open: ({required endpoint, required username, required room, required identity, password}) async =>
          AnimeSyncplayRoom(
            events: events.stream,
            chats: const Stream.empty(),
            rttMs: () => 5,
            connect: () async => events.add(const AnimeRoomEvent(AnimeRoomSignal.connected)),
            close: () async {},
            sendChat: (_) async {},
            setIdentity: (_) async {},
            updatePlayback: ({
              required positionMs,
              required paused,
              required rate,
              required buffering,
              required doSeek,
              required fromRemote,
            }) async {},
            takeInvitation: (title, episode) => SyncPlayInvitation(room: room, title: title, episode: episode).take(),
          ),
    );
    await controller.join(
      address: 'syncplay://room.example.org',
      username: '合成昵称',
      password: 'fixture-only',
      room: '合成房间',
    );
    final card = controller.invitationCard();
    expect(card.episodeId, 'ep:main:1');
    expect(card.endpoint.toString(), 'starttls://room.example.org:8999');
    expect(card.toPublicShareText(), isNot(contains('fixture-only')));
    expect(card.toPublicShareText(), isNot(contains('合成昵称')));
    await controller.leave();
    expectSync(controller.invitationCard, throwsStateError);
    controller.dispose();
    await events.close();
  });
}
